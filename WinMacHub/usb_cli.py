#!/usr/bin/env python3
"""Terminal CLI bridge for active WinMac USB/LAN connection session."""
import base64
import json
import os
import sys
import urllib.error
import urllib.request

USB_SESSION_PATH = os.path.expanduser("~/.local/share/win-mac-clipsync/usb_session.json")
RESCUE_SESSION_PATH = os.path.expanduser("~/.local/share/win-mac-clipsync/rescue_session.json")
OPENER = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def load_session() -> dict:
    path = USB_SESSION_PATH if os.path.isfile(USB_SESSION_PATH) else RESCUE_SESSION_PATH
    if not os.path.isfile(path):
        raise SystemExit("未发现活跃的 USB 连接会话 (~/.local/share/win-mac-clipsync/usb_session.json)。请先在 WinMacHub「USB 连接」中点击连接。")
    with open(path, "r", encoding="utf-8") as f:
        return json.load(f)


def call_api(sess: dict, path: str, method: str = "GET", body: dict = None, timeout: int = 30) -> dict:
    ip = sess["ip"]
    port = int(sess.get("port", 18890))
    pin = sess["pin"]
    url = f"http://{ip}:{port}{path}"
    headers = {"X-Usb-Pin": pin, "X-Rescue-Pin": pin}
    data = None
    if body is not None:
        data = json.dumps(body).encode("utf-8")
        headers["Content-Type"] = "application/json"
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    try:
        with OPENER.open(req, timeout=timeout) as resp:
            return json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as e:
        err_body = e.read().decode("utf-8", errors="replace")
        raise SystemExit(f"HTTP {e.code}: {err_body}")
    except Exception as e:
        raise SystemExit(f"请求 USB 连接端失败 ({url}): {e}")


def main():
    if len(sys.argv) < 2:
        print("用法: usb_cli.py <status|sysinfo|exec <cmd>|screen [out.jpg]|click <x> <y> [left|right|double]|type <text>>")
        sys.exit(2)

    sub = sys.argv[1]
    sess = load_session()

    if sub == "status":
        url = f"http://{sess['ip']}:{int(sess.get('port', 18890))}/ping"
        try:
            with OPENER.open(url, timeout=4) as r:
                ping = json.loads(r.read().decode("utf-8"))
        except Exception as e:
            print(json.dumps({"connected": False, "session": sess, "error": str(e)}, ensure_ascii=False, indent=2))
            sys.exit(1)
        print(json.dumps({"connected": True, "session": sess, "ping": ping}, ensure_ascii=False, indent=2))
        return

    if sub == "sysinfo":
        print(json.dumps(call_api(sess, "/sysinfo"), ensure_ascii=False, indent=2))
        return

    if sub == "exec":
        if len(sys.argv) < 3:
            raise SystemExit("缺少要执行的 PowerShell 命令")
        cmd = " ".join(sys.argv[2:])
        res = call_api(sess, "/exec", method="POST", body={"command": cmd, "timeoutSec": 30}, timeout=35)
        if res.get("stdout"):
            print(res["stdout"])
        if res.get("stderr"):
            print("[stderr]\n" + res.get("stderr", ""), file=sys.stderr)
        sys.exit(0 if res.get("ok") else int(res.get("exitCode", 1) or 1))

    if sub == "screen":
        out_path = sys.argv[2] if len(sys.argv) >= 3 else os.path.expanduser("~/.local/share/win-mac-clipsync/usb_screen.jpg")
        res = call_api(sess, "/screen?maxWidth=1600&quality=78", timeout=15)
        raw = base64.b64decode(res["imageBase64"])
        with open(out_path, "wb") as f:
            f.write(raw)
        print(json.dumps({
            "saved": out_path,
            "bytes": len(raw),
            "screenWidth": res.get("screenWidth"),
            "screenHeight": res.get("screenHeight"),
            "windows": res.get("windows", []),
        }, ensure_ascii=False, indent=2))
        return

    if sub == "click":
        if len(sys.argv) < 4:
            raise SystemExit("用法: usb_cli.py click <x> <y> [left|right|double]")
        x = int(sys.argv[2])
        y = int(sys.argv[3])
        btn = sys.argv[4] if len(sys.argv) >= 5 else "left"
        act = "rightclick" if btn == "right" else ("dblclick" if btn == "double" else "click")
        res = call_api(sess, "/input", method="POST", body={"action": act, "x": x, "y": y})
        print(json.dumps(res, ensure_ascii=False))
        return

    if sub == "type":
        if len(sys.argv) < 3:
            raise SystemExit("缺少输入文本")
        txt = " ".join(sys.argv[2:])
        res = call_api(sess, "/input", method="POST", body={"action": "type", "text": txt})
        print(json.dumps(res, ensure_ascii=False))
        return

    raise SystemExit(f"未知子命令: {sub}")


if __name__ == "__main__":
    main()
