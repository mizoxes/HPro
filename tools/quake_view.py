#!/usr/bin/env python3
"""quake_view.py OUT_DIR [PORT]: the board's screen live in a browser, while tools/quake_board.tcl runs with
FRAME "live" into OUT_DIR. Serves http://localhost:PORT/ (default 8320; this machine only): a page whose picture
is reloaded five times a second, made from OUT_DIR's vram.bin and palette.bin each time they change (WSL's
localhost reaches a Windows browser)."""
import http.server
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from quake_board import save_screen_png  # noqa: E402

PAGE = b"""<!DOCTYPE html><title>HPro: Quake on the ZCU104</title>
<body style="margin:0;background:#000;display:flex;justify-content:center;align-items:center;height:100vh">
<img id="screen" style="height:90vh;image-rendering:pixelated" alt="">
<script>
const screen = document.getElementById('screen');
setInterval(() => { screen.src = 'screen.png?' + Date.now(); }, 200);
</script>"""

out = sys.argv[1]
port = int(sys.argv[2]) if len(sys.argv) > 2 else 8320
png = os.path.join(out, 'live.png')
made_from = None    # the vram.bin modification time live.png was made from


class Viewer(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        global made_from
        if self.path.startswith('/screen.png'):
            try:
                changed = os.stat(os.path.join(out, 'vram.bin')).st_mtime_ns
            except FileNotFoundError:
                self.send_error(404, 'no screen yet')
                return
            if changed != made_from:
                save_screen_png(out, png, 1)
                made_from = changed
            body, kind = open(png, 'rb').read(), 'image/png'
        else:
            body, kind = PAGE, 'text/html'
        self.send_response(200)
        self.send_header('Content-Type', kind)
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *arguments):
        pass


print('quake_view.py: http://localhost:%d/' % port)
http.server.HTTPServer(('127.0.0.1', port), Viewer).serve_forever()
