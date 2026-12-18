#!/usr/bin/env python3
"""quake_stream.py [HTTP_PORT]: Quake's frames from the board's network, live in a browser. Run it on the computer
whose Ethernet port is cabled to the ZCU104's (Windows's own Python will do: the standard library alone). It
listens for the QUAKE_STREAM build's UDP broadcasts (port 5050: tests/quake/net_board.c), puts each frame's
pieces together, and serves http://localhost:HTTP_PORT/ (default 8321): a page that draws the newest whole frame
through its palette, as fast as they come, with the rate it sees.

Each datagram: "HPRO", then little-endian the frame's number, the piece's offset and the whole's size (768 bytes
of palette, RGB, then 320x200 pixels), then the piece."""
import http.server
import socket
import struct
import sys
import threading

STREAM_PORT = 5050
WIDTH, HEIGHT = 320, 200
WHOLE = 768 + WIDTH * HEIGHT

PAGE = b"""<!DOCTYPE html><title>HPro: Quake from the ZCU104</title>
<body style="margin:0;background:#000;color:#8c8;font:14px monospace">
<div style="display:flex;justify-content:center;align-items:center;height:96vh">
<canvas id="screen" width="320" height="200" style="height:90vh;image-rendering:pixelated"></canvas></div>
<div id="rate" style="position:fixed;left:8px;top:6px"></div>
<script>
const canvas = document.getElementById('screen'), context = canvas.getContext('2d');
const image = context.createImageData(320, 200), rate = document.getElementById('rate');
let last = -1, shown = 0, since = performance.now();
async function show() {
  try {
    const answer = await fetch('frame?' + last);
    if (answer.status === 200) {
      const bytes = new Uint8Array(await answer.arrayBuffer());
      last = new DataView(bytes.buffer).getUint32(0, true);
      const palette = bytes.subarray(4, 772), pixels = bytes.subarray(772);
      for (let i = 0; i < pixels.length; i++) {
        const c = 3 * pixels[i];
        image.data.set([palette[c], palette[c + 1], palette[c + 2], 255], 4 * i);
      }
      context.putImageData(image, 0, 0);
      shown++;
    }
  } catch (e) {}
  const now = performance.now();
  if (now - since > 1000) {
    rate.textContent = (shown * 1000 / (now - since)).toFixed(1) + ' fps, frame ' + last;
    shown = 0; since = now;
  }
  requestAnimationFrame(show);
}
show();
</script>"""

newest = None                     # the newest whole frame: its number (4 bytes, little-endian), then its bytes
newest_lock = threading.Lock()


def receive():
    """the datagrams into frames: a frame is whole when its pieces cover it; a newer frame drops an older one"""
    global newest
    listener = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    listener.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 4 << 20)
    listener.bind(('', STREAM_PORT))
    frame, data, have = None, bytearray(WHOLE), 0
    while True:
        datagram = listener.recv(2048)
        if len(datagram) < 16 or datagram[:4] != b'HPRO':
            continue
        number, offset, size = struct.unpack_from('<III', datagram, 4)
        piece = datagram[16:]
        if size != WHOLE or offset + len(piece) > WHOLE:
            continue
        if number != frame:
            frame, have = number, 0
        data[offset:offset + len(piece)] = piece
        have += len(piece)
        if have == WHOLE:
            with newest_lock:
                newest = struct.pack('<I', frame) + bytes(data)


class Viewer(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path.startswith('/frame'):
            seen = self.path.partition('?')[2]
            with newest_lock:
                frame = newest
            if frame is None or (seen.lstrip('-').isdigit() and struct.unpack_from('<I', frame)[0] == int(seen)):
                self.send_response(204)
                self.end_headers()
                return
            self.send_response(200)
            self.send_header('Content-Type', 'application/octet-stream')
            self.send_header('Content-Length', str(len(frame)))
            self.send_header('Cache-Control', 'no-store')
            self.end_headers()
            self.wfile.write(frame)
        else:
            self.send_response(200)
            self.send_header('Content-Type', 'text/html')
            self.end_headers()
            self.wfile.write(PAGE)

    def log_message(self, *args):
        pass


if __name__ == '__main__':
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8321
    threading.Thread(target=receive, daemon=True).start()
    print(f'quake_stream: listening on UDP {STREAM_PORT}; open http://localhost:{port}/')
    http.server.ThreadingHTTPServer(('127.0.0.1', port), Viewer).serve_forever()
