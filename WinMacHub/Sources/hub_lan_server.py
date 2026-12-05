#!/usr/bin/env python3
import hashlib
import http.server
import json
import mimetypes
import os
import re
import socketserver
import subprocess
import sys
import tempfile
import time
import urllib.parse

HOME = os.path.expanduser("~")
CLIPSYNC_DIR = os.path.join(HOME, ".local", "share", "win-mac-clipsync")
SYNC_FILES_DIR = os.path.join(HOME, ".local", "share", "win-mac-files")
HISTORY_JSON = os.path.join(CLIPSYNC_DIR, "history.json")
HISTORY_IMGS = os.path.join(CLIPSYNC_DIR, "history_imgs")
TOKEN_FILE = os.path.join(CLIPSYNC_DIR, "lan_token.txt")
MOBILE_HTML = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "Resources", "mobile.html")
APK_PATH = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "Resources", "WinMacHub.apk")
USB_EXE = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "Resources", "WinMac_USB_Connect.exe")
RESCUE_EXE = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "Resources", "WinMac_USB_Rescue.exe")
USB_CS = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "Sources", "WinMacUsbClient.cs")

PORT = 18765
MAX_TEXT_BYTES = 2 * 1024 * 1024
MAX_IMAGE_BYTES = 15 * 1024 * 1024
CHUNK_SIZE = 65536


def load_token() -> str:
    with open(TOKEN_FILE, "r", encoding="utf-8") as f:
        return f.read().strip()


def atomic_write(path: str, data: bytes) -> None:
    tmp = path + ".tmp"
    with open(tmp, "wb") as f:
        f.write(data)
        f.flush()
        os.fsync(f.fileno())
    os.replace(tmp, path)


def safe_filename(raw_name: str) -> str:
    name = os.path.basename(raw_name.replace("\\", "/")).strip()
    if not name or name in (".", "..") or name.startswith("."):
        return ""
    if "/" in name or "\\" in name or "\x00" in name:
        return ""
    return name


def unique_sync_path(name: str) -> str:
    target = os.path.join(SYNC_FILES_DIR, name)
    if not os.path.exists(target):
        return target
    stem, ext = os.path.splitext(name)
    suffix = str(int(time.time() * 1000) % 1000000)
    return os.path.join(SYNC_FILES_DIR, f"{stem}_{suffix}{ext}")


def read_history() -> list:
    if os.path.exists(HISTORY_JSON):
        try:
            with open(HISTORY_JSON, "r", encoding="utf-8") as f:
                items = json.load(f)
            if isinstance(items, list):
                items.sort(key=lambda x: (1 if x.get("pinned") else 0, x.get("ts", 0)), reverse=True)
                return items[:80]
        except Exception:
            pass
    fallback = []
    for fname, default_origin in (("from_win.json", "win"), ("from_mac.json", "mac")):
        p = os.path.join(CLIPSYNC_DIR, fname)
        if os.path.exists(p):
            try:
                with open(p, "r", encoding="utf-8") as f:
                    d = json.load(f)
                fallback.append({
                    "id": d.get("sha256", fname),
                    "origin": d.get("origin", default_origin),
                    "ts": d.get("ts", 0),
                    "kind": d.get("kind", "text"),
                    "sha256": d.get("sha256", ""),
                    "text": d.get("text"),
                    "imageFile": (d.get("sha256", "") + ".png") if d.get("kind") == "image" else None,
                    "byteCount": len((d.get("text") or "").encode("utf-8")),
                    "pinned": False,
                })
            except Exception:
                pass
    fallback.sort(key=lambda x: x.get("ts", 0), reverse=True)
    return fallback


def list_sync_files() -> list:
    os.makedirs(SYNC_FILES_DIR, exist_ok=True)
    out = []
    for name in os.listdir(SYNC_FILES_DIR):
        if name.startswith(".") or name.endswith(".winmachub_tmp"):
            continue
        full = os.path.join(SYNC_FILES_DIR, name)
        try:
            st = os.stat(full)
            is_dir = os.path.isdir(full)
            out.append({
                "name": name,
                "size": st.st_size,
                "mtimeMs": int(st.st_mtime * 1000),
                "isDir": is_dir,
            })
        except Exception:
            pass
    out.sort(key=lambda x: x["mtimeMs"], reverse=True)
    return out


class ThreadingHTTPServer(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True


class HubHandler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        sys.stderr.write(f"[{time.strftime('%Y-%m-%d %H:%M:%S')}] {self.address_string()} - {fmt % args}\n")
        sys.stderr.flush()

    def _send_json(self, code: int, obj: dict) -> None:
        raw = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(raw)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(raw)

    def _check_auth(self, query: dict) -> bool:
        expected = load_token()
        got = (query.get("t") or [""])[0] or self.headers.get("X-Hub-Token", "")
        return bool(expected) and got == expected

    def do_GET(self):
        parsed = urllib.parse.urlparse(self.path)
        path = parsed.path
        query = urllib.parse.parse_qs(parsed.query)

        if path == "/health":
            self._send_json(200, {"status": "ok"})
            return

        if path in ("/usb", "/rescue"):
            host_hdr = self.headers.get("Host", f"127.0.0.1:{PORT}")
            safe_host = re.sub(r"[^A-Za-z0-9.:\[\]-]", "", host_hdr) or f"127.0.0.1:{PORT}"
            one_liner = f"irm http://{safe_host}/usb.ps1 | iex"
            page = f"""<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="UTF-8" />
<meta name="viewport" content="width=device-width, initial-scale=1.0" />
<title>WinMac 办公套件 · USB 连接端</title>
<style>
  * {{ box-sizing: border-box; }}
  body {{ margin: 0; font-family: "Microsoft YaHei UI", "Segoe UI", -apple-system, sans-serif; background: #F5F6F8; color: #0F172A; display: flex; justify-content: center; align-items: flex-start; min-height: 100vh; padding: 40px 16px; }}
  .card {{ width: 100%; max-width: 580px; background: #FFFFFF; border: 1px solid rgba(15,23,42,0.08); border-radius: 18px; padding: 28px; box-shadow: 0 2px 6px rgba(15,23,42,0.04), 0 12px 30px rgba(15,23,42,0.06); }}
  .brand-row {{ display: flex; align-items: center; gap: 11px; margin-bottom: 16px; }}
  .brand-mark {{ width: 38px; height: 38px; border-radius: 10px; background: linear-gradient(180deg, #5B7BFF 0%, #3352EC 100%); display: flex; align-items: center; justify-content: center; box-shadow: 0 4px 12px rgba(59,91,255,0.28); flex-shrink: 0; }}
  .badge {{ display: inline-block; padding: 3px 9px; border-radius: 99px; background: rgba(59,91,255,0.10); color: #3B5BFF; font-size: 12px; font-weight: 600; }}
  h1 {{ margin: 0 0 8px; font-size: 21px; font-weight: 650; letter-spacing: -0.02em; }}
  p {{ margin: 0 0 18px; color: #475569; font-size: 13.5px; line-height: 1.65; }}
  .btn {{ display: inline-flex; align-items: center; justify-content: center; gap: 8px; background: #3B5BFF; color: #fff; text-decoration: none; padding: 10px 18px; border-radius: 10px; font-weight: 600; font-size: 13.5px; border: none; cursor: pointer; box-shadow: 0 2px 6px rgba(59,91,255,0.25); }}
  .btn:hover {{ background: #2C4AE8; }}
  .btn.sm {{ padding: 6px 12px; font-size: 12px; border-radius: 8px; background: #FFFFFF; color: #334155; border: 1px solid rgba(15,23,42,0.14); box-shadow: none; }}
  .btn.sm:hover {{ background: #F8FAFC; }}
  .sec-title {{ margin-top: 22px; font-weight: 600; font-size: 13px; color: #1E293B; }}
  .cmd-wrap {{ margin-top: 8px; display: flex; align-items: center; justify-content: space-between; gap: 10px; background: #F1F4F9; border: 1px solid rgba(15,23,42,0.09); border-radius: 11px; padding: 10px 12px; }}
  .cmd-code {{ font-family: Consolas, "SF Mono", monospace; font-size: 12.5px; color: #0F172A; word-break: break-all; user-select: all; }}
  .steps {{ margin-top: 18px; padding-top: 16px; border-top: 1px solid rgba(15,23,42,0.08); display: flex; flex-direction: column; gap: 8px; font-size: 12.5px; color: #475569; }}
  .step {{ display: flex; align-items: flex-start; gap: 8px; }}
  .num {{ width: 18px; height: 18px; border-radius: 50%; background: rgba(59,91,255,0.10); color: #3B5BFF; font-size: 11px; font-weight: 700; display: inline-flex; align-items: center; justify-content: center; flex-shrink: 0; margin-top: 1px; }}
</style>
</head>
<body>
  <div class="card">
    <div class="brand-row">
      <div class="brand-mark">
        <svg width="20" height="20" viewBox="0 0 24 24" fill="none">
          <rect x="9.5" y="3.5" width="11" height="11" rx="3" stroke="rgba(255,255,255,0.88)" stroke-width="1.65" fill="rgba(255,255,255,0.16)"/>
          <rect x="3.5" y="9.5" width="11" height="11" rx="3" fill="#FFFFFF"/>
          <path d="M6.5 13.6h5m0 0-1.6-1.5m1.6 1.5-1.6 1.5" stroke="#2D4BF0" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"/>
          <path d="M11.5 16.6h-5m0 0 1.6-1.5m-1.6 1.5 1.6 1.5" stroke="#2D4BF0" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"/>
        </svg>
      </div>
      <span class="badge">WinMac 办公套件 · USB / 局域网直连</span>
    </div>
    <h1>在 Windows 上启动 USB 连接端</h1>
    <p>绿色单文件工具，即插即用、零安装、不写注册表。关闭连接端窗口后立即断开连接并自动清理临时防火墙规则。</p>
    <a class="btn" href="/usb.exe">下载连接端 (WinMac_USB_Connect.exe)</a>
    <div class="sec-title">或按 Win + X 打开「终端 / PowerShell」，粘贴运行下方命令：</div>
    <div class="cmd-wrap">
      <code class="cmd-code" id="cmdText">{one_liner}</code>
      <button class="btn sm" id="copyBtn" onclick="copyCmd()">复制命令</button>
    </div>
    <div class="steps">
      <div class="step"><span class="num">1</span><span>运行连接端后，窗口会显示本机 <b>6 位配对 PIN 码</b> 与 USB / 局域网 IP 地址。</span></div>
      <div class="step"><span class="num">2</span><span>在 Mac 端 WinMacHub 的「USB 连接」页点击「扫描设备」或输入 IP 与 PIN，点击<b>连接</b>即可开始协同。</span></div>
    </div>
  </div>
  <script>
    function copyCmd() {{
      var txt = document.getElementById('cmdText').textContent;
      if (navigator.clipboard && navigator.clipboard.writeText) {{
        navigator.clipboard.writeText(txt).then(function() {{
          var b = document.getElementById('copyBtn');
          b.textContent = '已复制';
          setTimeout(function() {{ b.textContent = '复制命令'; }}, 1800);
        }});
      }}
    }}
  </script>
</body>
</html>""".encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(page)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(page)
            return

        if path in ("/usb.exe", "/rescue.exe"):
            exe_file = USB_EXE if os.path.isfile(USB_EXE) else RESCUE_EXE
            if not os.path.isfile(exe_file):
                self._send_json(404, {"error": "WinMac_USB_Connect.exe not found"})
                return
            with open(exe_file, "rb") as f:
                data = f.read()
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Content-Disposition", 'attachment; filename="WinMac_USB_Connect.exe"')
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(data)
            return

        if path == "/usb_client.cs":
            if not os.path.isfile(USB_CS):
                self._send_json(404, {"error": "WinMacUsbClient.cs not found"})
                return
            with open(USB_CS, "rb") as f:
                cs_data = f.read()
            self.send_response(200)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.send_header("Content-Length", str(len(cs_data)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(cs_data)
            return

        if path in ("/usb.ps1", "/rescue.ps1"):
            host_hdr = self.headers.get("Host", f"127.0.0.1:{PORT}")
            safe_host = re.sub(r"[^A-Za-z0-9.:\[\]-]", "", host_hdr) or f"127.0.0.1:{PORT}"
            ps_lines = [
                '$exe = Join-Path $env:TEMP ("WinMac_USB_Connect_" + $PID + ".exe")',
                '$cs = Join-Path $env:TEMP ("WinMac_USB_Connect_" + $PID + ".cs")',
                '$csc = "C:\\Windows\\Microsoft.NET\\Framework64\\v4.0.30319\\csc.exe"',
                'if (-not (Test-Path $csc)) { $csc = "C:\\Windows\\Microsoft.NET\\Framework\\v4.0.30319\\csc.exe" }',
                '$compiled = $false',
                'if (Test-Path $csc) {',
                '  try {',
                f'    Invoke-WebRequest -UseBasicParsing -Uri "http://{safe_host}/usb_client.cs" -OutFile $cs',
                '    & $csc /nologo /optimize /target:exe /out:$exe /r:System.dll /r:System.Core.dll /r:System.Drawing.dll /r:System.Management.dll /r:System.Web.Extensions.dll /r:System.Windows.Forms.dll $cs | Out-Null',
                '    if (Test-Path $exe) { $compiled = $true }',
                '  } catch {}',
                '}',
                'if (-not $compiled) {',
                f'  Invoke-WebRequest -UseBasicParsing -Uri "http://{safe_host}/usb.exe" -OutFile $exe',
                '}',
                '& $exe',
                'Remove-Item -Force -ErrorAction SilentlyContinue $exe, $cs',
            ]
            ps_boot = ("\n".join(ps_lines) + "\n").encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.send_header("Content-Length", str(len(ps_boot)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(ps_boot)
            return

        if not self._check_auth(query):
            self._send_json(401, {"error": "Unauthorized"})
            return

        if path in ("/", "/m"):
            try:
                with open(MOBILE_HTML, "rb") as f:
                    html = f.read()
                self.send_response(200)
                self.send_header("Content-Type", "text/html; charset=utf-8")
                self.send_header("Content-Length", str(len(html)))
                self.send_header("Cache-Control", "no-store")
                self.end_headers()
                self.wfile.write(html)
            except Exception as e:
                self._send_json(500, {"error": str(e)})
            return

        if path == "/api/state":
            self._send_json(200, {
                "history": read_history(),
                "files": list_sync_files(),
            })
            return

        if path == "/api/poll":
            try:
                since = int((query.get("since") or ["0"])[0])
            except ValueError:
                since = 0
            deadline = time.time() + 25.0
            while True:
                items = read_history()
                non_phone = [it for it in items if it.get("origin") != "phone" and int(it.get("ts", 0)) > since]
                if non_phone:
                    newest = max(non_phone, key=lambda x: int(x.get("ts", 0)))
                    self._send_json(200, {"changed": True, "item": newest})
                    return
                if time.time() >= deadline:
                    self._send_json(200, {"changed": False, "ts": since})
                    return
                time.sleep(0.25)

        if path == "/download-apk":
            if not os.path.isfile(APK_PATH):
                self._send_json(404, {"error": "APK not built yet"})
                return
            size = os.path.getsize(APK_PATH)
            self.send_response(200)
            self.send_header("Content-Type", "application/vnd.android.package-archive")
            self.send_header("Content-Length", str(size))
            self.send_header("Content-Disposition", 'attachment; filename="WinMacHub.apk"')
            self.end_headers()
            with open(APK_PATH, "rb") as f:
                while True:
                    chunk = f.read(CHUNK_SIZE)
                    if not chunk:
                        break
                    self.wfile.write(chunk)
            return

        if path.startswith("/api/img/"):
            fname = urllib.parse.unquote(path[len("/api/img/"):])
            if not re.fullmatch(r"[A-Za-z0-9._-]+", fname) or ".." in fname:
                self._send_json(400, {"error": "Invalid image name"})
                return
            img_path = os.path.join(HISTORY_IMGS, fname)
            if not os.path.isfile(img_path):
                self._send_json(404, {"error": "Image not found"})
                return
            size = os.path.getsize(img_path)
            self.send_response(200)
            self.send_header("Content-Type", "image/png")
            self.send_header("Content-Length", str(size))
            self.send_header("Cache-Control", "max-age=3600")
            self.end_headers()
            with open(img_path, "rb") as f:
                while True:
                    chunk = f.read(CHUNK_SIZE)
                    if not chunk:
                        break
                    self.wfile.write(chunk)
            return

        if path == "/api/download":
            raw_name = (query.get("name") or [""])[0]
            name = safe_filename(urllib.parse.unquote(raw_name))
            if not name:
                self._send_json(400, {"error": "Invalid filename"})
                return
            target = os.path.join(SYNC_FILES_DIR, name)
            if not os.path.isfile(target):
                self._send_json(404, {"error": "File not found or is directory"})
                return
            size = os.path.getsize(target)
            ctype, _ = mimetypes.guess_type(target)
            self.send_response(200)
            self.send_header("Content-Type", ctype or "application/octet-stream")
            self.send_header("Content-Length", str(size))
            self.send_header("Content-Disposition", f"attachment; filename*=UTF-8''{urllib.parse.quote(name)}")
            self.end_headers()
            with open(target, "rb") as f:
                while True:
                    chunk = f.read(CHUNK_SIZE)
                    if not chunk:
                        break
                    self.wfile.write(chunk)
            return

        self._send_json(404, {"error": "Not found"})

    def do_POST(self):
        parsed = urllib.parse.urlparse(self.path)
        path = parsed.path
        query = urllib.parse.parse_qs(parsed.query)

        if not self._check_auth(query):
            self._send_json(401, {"error": "Unauthorized"})
            return

        try:
            content_len = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            self._send_json(400, {"error": "Invalid Content-Length"})
            return

        if path == "/api/clip/text":
            if content_len <= 0 or content_len > MAX_TEXT_BYTES + 4096:
                self._send_json(400, {"error": "Invalid text size"})
                return
            raw = self.rfile.read(content_len)
            try:
                body = json.loads(raw.decode("utf-8"))
                text = body.get("text", "")
            except Exception:
                self._send_json(400, {"error": "Invalid JSON"})
                return
            if not isinstance(text, str) or not text:
                self._send_json(400, {"error": "Empty text"})
                return
            utf8 = text.encode("utf-8")
            if len(utf8) > MAX_TEXT_BYTES:
                self._send_json(413, {"error": "Text too large (>2MB)"})
                return

            sha = hashlib.sha256(utf8).hexdigest()
            ts = int(time.time() * 1000)
            payload = {
                "origin": "phone",
                "ts": ts,
                "kind": "text",
                "sha256": sha,
                "text": text,
            }
            atomic_write(os.path.join(CLIPSYNC_DIR, "from_phone.json"), json.dumps(payload, ensure_ascii=False).encode("utf-8"))

            env = os.environ.copy()
            env["LANG"] = "en_US.UTF-8"
            env["LC_ALL"] = "en_US.UTF-8"
            subprocess.run(["/usr/bin/pbcopy"], input=utf8, env=env, check=True)
            self._send_json(200, {"ok": True, "ts": ts, "sha256": sha})
            return

        if path == "/api/clip/image":
            if content_len <= 0 or content_len > MAX_IMAGE_BYTES:
                self._send_json(413 if content_len > MAX_IMAGE_BYTES else 400, {"error": "Image size must be 1B..15MB"})
                return
            with tempfile.NamedTemporaryFile(prefix="hub_img_", delete=False) as tf:
                tmp_in = tf.name
                rem = content_len
                while rem > 0:
                    chunk = self.rfile.read(min(CHUNK_SIZE, rem))
                    if not chunk:
                        break
                    tf.write(chunk)
                    rem -= len(chunk)
            tmp_png = tmp_in + ".png"
            try:
                with open(tmp_in, "rb") as f:
                    header = f.read(8)
                if header == b"\x89PNG\r\n\x1a\n":
                    with open(tmp_in, "rb") as f:
                        png_bytes = f.read()
                else:
                    subprocess.run(["/usr/bin/sips", "-s", "format", "png", tmp_in, "--out", tmp_png],
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True)
                    with open(tmp_png, "rb") as f:
                        png_bytes = f.read()
                if not png_bytes or len(png_bytes) > MAX_IMAGE_BYTES:
                    self._send_json(400, {"error": "Invalid or oversized PNG"})
                    return
                sha = hashlib.sha256(png_bytes).hexdigest()
                ts = int(time.time() * 1000)
                atomic_write(os.path.join(CLIPSYNC_DIR, "from_phone.png"), png_bytes)
                payload = {
                    "origin": "phone",
                    "ts": ts,
                    "kind": "image",
                    "sha256": sha,
                    "file": "from_phone.png",
                }
                atomic_write(os.path.join(CLIPSYNC_DIR, "from_phone.json"), json.dumps(payload, ensure_ascii=False).encode("utf-8"))
                self._send_json(200, {"ok": True, "ts": ts, "sha256": sha, "bytes": len(png_bytes)})
            except Exception as e:
                self._send_json(500, {"error": str(e)})
            finally:
                for p in (tmp_in, tmp_png):
                    if os.path.exists(p):
                        try:
                            os.remove(p)
                        except Exception:
                            pass
            return

        if path == "/api/upload":
            raw_name = (query.get("name") or [""])[0]
            name = safe_filename(urllib.parse.unquote(raw_name))
            if not name:
                self._send_json(400, {"error": "Invalid filename"})
                return
            os.makedirs(SYNC_FILES_DIR, exist_ok=True)
            final_path = unique_sync_path(name)
            tmp_path = final_path + ".winmachub_tmp"
            written = 0
            try:
                with open(tmp_path, "wb") as f:
                    rem = content_len
                    while rem > 0:
                        chunk = self.rfile.read(min(CHUNK_SIZE, rem))
                        if not chunk:
                            break
                        f.write(chunk)
                        written += len(chunk)
                        rem -= len(chunk)
                    f.flush()
                    os.fsync(f.fileno())
                os.replace(tmp_path, final_path)
                self._send_json(200, {"ok": True, "name": os.path.basename(final_path), "bytes": written})
            except Exception as e:
                if os.path.exists(tmp_path):
                    try:
                        os.remove(tmp_path)
                    except Exception:
                        pass
                self._send_json(500, {"error": str(e)})
            return

        self._send_json(404, {"error": "Not found"})


def main():
    os.makedirs(CLIPSYNC_DIR, exist_ok=True)
    os.makedirs(HISTORY_IMGS, exist_ok=True)
    os.makedirs(SYNC_FILES_DIR, exist_ok=True)
    server = ThreadingHTTPServer(("0.0.0.0", PORT), HubHandler)
    sys.stderr.write(f"WinMacHub LAN Server listening on 0.0.0.0:{PORT}\n")
    sys.stderr.flush()
    server.serve_forever()


if __name__ == "__main__":
    main()
