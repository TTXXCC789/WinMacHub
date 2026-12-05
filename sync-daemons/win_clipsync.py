import ctypes
from ctypes import wintypes
import hashlib
import io
import json
import os
import sys
import time
from PIL import Image, ImageGrab

BASE_DIR = os.path.join(os.path.expanduser("~"), ".winmachub")
SYNC_DIR = sys.argv[1] if len(sys.argv) > 1 else (os.environ.get("WINMACHUB_SYNC_DIR") or os.path.join(BASE_DIR, "clipsync"))
LOG_PATH = os.environ.get("WINMACHUB_LOG_PATH") or os.path.join(os.path.dirname(os.path.abspath(SYNC_DIR)), "clipsync_win.log")

REMOTE_JSON = os.path.join(SYNC_DIR, "from_mac.json")
REMOTE_PNG = os.path.join(SYNC_DIR, "from_mac.png")
LOCAL_JSON = os.path.join(SYNC_DIR, "from_win.json")
LOCAL_PNG = os.path.join(SYNC_DIR, "from_win.png")

CF_DIB = 8
CF_UNICODETEXT = 13
CF_HDROP = 15
GMEM_MOVEABLE = 0x0002

MAX_TEXT_BYTES = 2 * 1024 * 1024
MAX_IMAGE_BYTES = 15 * 1024 * 1024

user32 = ctypes.WinDLL("user32", use_last_error=True)
kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)

user32.OpenClipboard.argtypes = [wintypes.HWND]
user32.OpenClipboard.restype = wintypes.BOOL
user32.CloseClipboard.argtypes = []
user32.CloseClipboard.restype = wintypes.BOOL
user32.EmptyClipboard.argtypes = []
user32.EmptyClipboard.restype = wintypes.BOOL
user32.GetClipboardData.argtypes = [wintypes.UINT]
user32.GetClipboardData.restype = ctypes.c_void_p
user32.SetClipboardData.argtypes = [wintypes.UINT, ctypes.c_void_p]
user32.SetClipboardData.restype = ctypes.c_void_p
user32.IsClipboardFormatAvailable.argtypes = [wintypes.UINT]
user32.IsClipboardFormatAvailable.restype = wintypes.BOOL
user32.GetClipboardSequenceNumber.argtypes = []
user32.GetClipboardSequenceNumber.restype = wintypes.DWORD

kernel32.GlobalAlloc.argtypes = [wintypes.UINT, ctypes.c_size_t]
kernel32.GlobalAlloc.restype = ctypes.c_void_p
kernel32.GlobalLock.argtypes = [ctypes.c_void_p]
kernel32.GlobalLock.restype = ctypes.c_void_p
kernel32.GlobalUnlock.argtypes = [ctypes.c_void_p]
kernel32.GlobalUnlock.restype = wintypes.BOOL
kernel32.GlobalSize.argtypes = [ctypes.c_void_p]
kernel32.GlobalSize.restype = ctypes.c_size_t
kernel32.GlobalFree.argtypes = [ctypes.c_void_p]
kernel32.GlobalFree.restype = ctypes.c_void_p


def log_msg(msg: str) -> None:
    ts = time.strftime("%Y-%m-%d %H:%M:%S")
    line = f"[{ts}] {msg}\n"
    try:
        with open(LOG_PATH, "a", encoding="utf-8") as f:
            f.write(line)
    except Exception:
        pass


def sha256_hex(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def now_ms() -> int:
    return int(time.time() * 1000)


def atomic_write_bytes(path: str, data: bytes) -> None:
    tmp_path = path + ".tmp"
    with open(tmp_path, "wb") as f:
        f.write(data)
        f.flush()
        os.fsync(f.fileno())
    os.replace(tmp_path, path)


def open_clipboard_retry() -> bool:
    for _ in range(8):
        if user32.OpenClipboard(None):
            return True
        time.sleep(0.03)
    return False


def read_local_clipboard():
    """Return (kind, bytes_for_hash, text_or_none, sha) or None."""
    if not open_clipboard_retry():
        return None
    has_hdrop = False
    has_text = False
    has_dib = False
    text_val = None
    try:
        has_hdrop = bool(user32.IsClipboardFormatAvailable(CF_HDROP))
        if has_hdrop:
            return None
        has_text = bool(user32.IsClipboardFormatAvailable(CF_UNICODETEXT))
        if has_text:
            h = user32.GetClipboardData(CF_UNICODETEXT)
            if h:
                ptr = kernel32.GlobalLock(h)
                if ptr:
                    try:
                        text_val = ctypes.wstring_at(ptr)
                    finally:
                        kernel32.GlobalUnlock(h)
        has_dib = bool(user32.IsClipboardFormatAvailable(CF_DIB))
    finally:
        user32.CloseClipboard()

    if text_val:
        utf8 = text_val.encode("utf-8")
        if len(utf8) <= MAX_TEXT_BYTES:
            return ("text", utf8, text_val, sha256_hex(utf8))
        return None

    if has_dib:
        try:
            img = ImageGrab.grabclipboard()
            if isinstance(img, Image.Image):
                buf = io.BytesIO()
                img.save(buf, format="PNG")
                png_bytes = buf.getvalue()
                if 0 < len(png_bytes) <= MAX_IMAGE_BYTES:
                    return ("image", png_bytes, None, sha256_hex(png_bytes))
        except Exception as e:
            log_msg(f"ImageGrab error: {e}")
    return None


def set_clipboard_bytes(fmt: int, raw: bytes) -> bool:
    hglobal = kernel32.GlobalAlloc(GMEM_MOVEABLE, len(raw))
    if not hglobal:
        return False
    ptr = kernel32.GlobalLock(hglobal)
    if not ptr:
        kernel32.GlobalFree(hglobal)
        return False
    try:
        ctypes.memmove(ptr, raw, len(raw))
    finally:
        kernel32.GlobalUnlock(hglobal)

    if not open_clipboard_retry():
        kernel32.GlobalFree(hglobal)
        return False
    try:
        user32.EmptyClipboard()
        res = user32.SetClipboardData(fmt, hglobal)
        if not res:
            kernel32.GlobalFree(hglobal)
            return False
        return True
    finally:
        user32.CloseClipboard()


def write_local_text(text: str) -> bool:
    raw = text.encode("utf-16-le") + b"\x00\x00"
    return set_clipboard_bytes(CF_UNICODETEXT, raw)


def write_local_image(png_bytes: bytes) -> bool:
    img = Image.open(io.BytesIO(png_bytes))
    if img.mode != "RGB":
        img = img.convert("RGB")
    buf = io.BytesIO()
    img.save(buf, format="BMP")
    bmp = buf.getvalue()
    if len(bmp) <= 14:
        return False
    dib = bmp[14:]
    return set_clipboard_bytes(CF_DIB, dib)


def read_remote_json():
    if not os.path.exists(REMOTE_JSON):
        return None
    try:
        with open(REMOTE_JSON, "r", encoding="utf-8") as f:
            return json.load(f)
    except Exception:
        return None


def main() -> None:
    os.makedirs(SYNC_DIR, exist_ok=True)
    last_seq = user32.GetClipboardSequenceNumber()
    last_local_sha = ""
    init_item = read_local_clipboard()
    if init_item:
        last_local_sha = init_item[3]

    last_applied_remote_ts = 0
    init_remote = read_remote_json()
    if isinstance(init_remote, dict) and isinstance(init_remote.get("ts"), int):
        last_applied_remote_ts = init_remote["ts"]

    log_msg(f"win_clipsync started, sync_dir={SYNC_DIR}, init_seq={last_seq}, init_remote_ts={last_applied_remote_ts}")

    while True:
        try:
            # 1. Check incoming from Mac
            payload = read_remote_json()
            if isinstance(payload, dict):
                ts = payload.get("ts", 0)
                sha = payload.get("sha256", "")
                kind = payload.get("kind", "")
                if isinstance(ts, int) and ts > last_applied_remote_ts:
                    if sha == last_local_sha:
                        last_applied_remote_ts = ts
                    elif kind == "text":
                        text = payload.get("text")
                        if isinstance(text, str) and text:
                            if write_local_text(text):
                                last_local_sha = sha
                                last_seq = user32.GetClipboardSequenceNumber()
                                last_applied_remote_ts = ts
                                log_msg(f"Applied remote text ts={ts} len={len(text)}")
                    elif kind == "image":
                        matched = None
                        for attempt in range(5):
                            if os.path.exists(REMOTE_PNG):
                                try:
                                    with open(REMOTE_PNG, "rb") as f:
                                        img_bytes = f.read()
                                    if sha256_hex(img_bytes) == sha:
                                        matched = img_bytes
                                        break
                                except Exception:
                                    pass
                            if attempt < 4:
                                time.sleep(0.1)
                        if matched is not None:
                            if write_local_image(matched):
                                last_local_sha = sha
                                last_seq = user32.GetClipboardSequenceNumber()
                                last_applied_remote_ts = ts
                                log_msg(f"Applied remote image ts={ts} bytes={len(matched)}")
                        else:
                            log_msg(f"Waiting for from_mac.png to match sha256 for ts={ts}")
                    else:
                        last_applied_remote_ts = ts

            # 2. Check local Windows clipboard changes
            cur_seq = user32.GetClipboardSequenceNumber()
            if cur_seq != last_seq:
                last_seq = cur_seq
                item = read_local_clipboard()
                if item and item[3] != last_local_sha:
                    kind, raw_bytes, text_val, sha = item
                    last_local_sha = sha
                    ts = now_ms()
                    if kind == "text" and text_val is not None:
                        out = {
                            "origin": "win",
                            "ts": ts,
                            "kind": "text",
                            "sha256": sha,
                            "text": text_val,
                        }
                        atomic_write_bytes(LOCAL_JSON, json.dumps(out, ensure_ascii=False).encode("utf-8"))
                        log_msg(f"Published local text ts={ts} len={len(text_val)}")
                    elif kind == "image":
                        atomic_write_bytes(LOCAL_PNG, raw_bytes)
                        out = {
                            "origin": "win",
                            "ts": ts,
                            "kind": "image",
                            "sha256": sha,
                            "file": "from_win.png",
                        }
                        atomic_write_bytes(LOCAL_JSON, json.dumps(out, ensure_ascii=False).encode("utf-8"))
                        log_msg(f"Published local image ts={ts} bytes={len(raw_bytes)}")
        except Exception as e:
            log_msg(f"Loop error: {e}")
        time.sleep(0.25)


if __name__ == "__main__":
    main()
