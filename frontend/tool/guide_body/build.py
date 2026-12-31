"""Prepares the body of the exercise guides: assets/guide/body.bin.

    python tool/guide_body/build.py

Needs only Python and Chrome (or Edge). Run it after changing body_shape.js;
the app never runs any of this. Set CHROME if the browser is not found.
"""

import gzip
import os
import shutil
import subprocess
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

HERE = Path(__file__).resolve().parent
OUTPUT = HERE.parents[1] / "assets" / "guide" / "body.bin"
TIMEOUT = 120
PAGE = b'<!DOCTYPE html><script src="body_shape.js"></script><script src="pack.js"></script>'


def find_browser() -> str:
    candidates = [os.environ.get("CHROME")]
    for name in ("google-chrome", "chromium", "chrome", "msedge"):
        candidates.append(shutil.which(name))
    for root in ("PROGRAMFILES", "PROGRAMFILES(X86)", "LOCALAPPDATA"):
        for app in ("Google/Chrome/Application/chrome.exe", "Microsoft/Edge/Application/msedge.exe"):
            candidates.append(os.path.join(os.environ.get(root, ""), app))
    candidates.append("/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
    for path in candidates:
        if path and Path(path).is_file():
            return path
    sys.exit("Chrome was not found. Set CHROME to its full path.")


def main() -> None:
    result: dict[str, bytes] = {}
    finished = threading.Event()

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self) -> None:
            pages = {"/": PAGE}
            if self.path in ("/body_shape.js", "/pack.js"):
                pages[self.path] = (HERE / self.path[1:]).read_bytes()
            body = pages.get(self.path)
            self.send_response(200 if body else 404)
            self.send_header("Content-Type", "text/javascript" if self.path.endswith(".js") else "text/html")
            self.end_headers()
            self.wfile.write(body or b"")

        def do_POST(self) -> None:
            result[self.path] = self.rfile.read(int(self.headers["Content-Length"]))
            self.send_response(204)
            self.end_headers()
            finished.set()

        def log_message(self, *args: object) -> None:
            pass

    server = HTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as profile:
        browser = subprocess.Popen(
            [
                find_browser(),
                "--headless=new",
                "--no-first-run",
                "--disable-extensions",
                f"--user-data-dir={profile}",
                f"http://127.0.0.1:{server.server_port}/",
            ],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        try:
            finished.wait(TIMEOUT)
        finally:
            browser.terminate()
            browser.wait()
            server.shutdown()
    if "/failed" in result:
        sys.exit("The body could not be built:\n" + result["/failed"].decode())
    if "/done" not in result:
        sys.exit(f"The browser gave no answer within {TIMEOUT} seconds.")
    # No date inside, so the same body always gives the same file.
    packed = gzip.compress(result["/done"], 9, mtime=0)
    OUTPUT.write_bytes(packed)
    print(f"{OUTPUT.name}: {len(packed) / 1024:.0f} KB ({len(result['/done']) / 1024:.0f} KB unpacked)")


if __name__ == "__main__":
    main()
