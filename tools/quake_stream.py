#!/usr/bin/env python3
"""quake_stream.py [HTTP_PORT [BOARD_BROADCAST]]: Quake on the board from this computer: its frames from the
board's network, live in a browser, and this computer's keyboard and mouse sent back to it. Run it on the computer
whose Ethernet port is cabled to the ZCU104's (Windows's own Python will do: the standard library alone), then
open http://localhost:HTTP_PORT/ (default 8321). docs/arm_bridge.md has the whole path.

The frames: the QUAKE_STREAM build's UDP broadcasts to port 29050 (tests/quake/net_board.c), each "HPRO", then
little-endian the frame's number, the piece's offset and the whole's size (768 bytes of palette, RGB, then 320x200
pixels), then the piece. The page draws the newest whole frame through its palette, with the rate it sees.

The keys and the mouse: the page turns each key's press and release into PS/2 scan codes (set 2, a keyboard's
own) and, once a click has locked the pointer to it, the mouse's movement and buttons into PS/2 mouse packets;
this server sends them in UDP broadcasts to port 29051 ("HKEY" or "HMOU", then the bytes) to BOARD_BROADCAST
(default 169.254.255.255: the link-local network a cable between the two makes), where the board's relay pushes
them down the PS/2 wires of the board's keyboard and mouse controllers."""
import http.server
import socket
import struct
import sys
import threading
import time

STREAM_PORT, INPUT_PORT = 29050, 29051
WIDTH, HEIGHT = 320, 200
WHOLE = 768 + WIDTH * HEIGHT

PAGE = b"""<!DOCTYPE html><title>HPro: Quake from the ZCU104</title>
<body style="margin:0;background:#000;color:#8c8;font:14px monospace">
<div style="display:flex;justify-content:center;align-items:center;height:96vh">
<canvas id="screen" width="320" height="200" style="height:90vh;image-rendering:pixelated"></canvas></div>
<div id="rate" style="position:fixed;left:8px;top:6px"></div>
<div style="position:fixed;left:8px;bottom:6px">keys go to the board; click the screen for the mouse (Esc frees it)</div>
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
  sendMouse();
  requestAnimationFrame(show);
}
show();

// ---- the keyboard: set 2 scan codes, E0h before an extended key's, F0h before a release's ----
const SET2 = {
  KeyA: 0x1C, KeyB: 0x32, KeyC: 0x21, KeyD: 0x23, KeyE: 0x24, KeyF: 0x2B, KeyG: 0x34, KeyH: 0x33, KeyI: 0x43,
  KeyJ: 0x3B, KeyK: 0x42, KeyL: 0x4B, KeyM: 0x3A, KeyN: 0x31, KeyO: 0x44, KeyP: 0x4D, KeyQ: 0x15, KeyR: 0x2D,
  KeyS: 0x1B, KeyT: 0x2C, KeyU: 0x3C, KeyV: 0x2A, KeyW: 0x1D, KeyX: 0x22, KeyY: 0x35, KeyZ: 0x1A,
  Digit0: 0x45, Digit1: 0x16, Digit2: 0x1E, Digit3: 0x26, Digit4: 0x25, Digit5: 0x2E, Digit6: 0x36, Digit7: 0x3D,
  Digit8: 0x3E, Digit9: 0x46, Backquote: 0x0E, Minus: 0x4E, Equal: 0x55, Backslash: 0x5D, Backspace: 0x66,
  Space: 0x29, Tab: 0x0D, CapsLock: 0x58, ShiftLeft: 0x12, ControlLeft: 0x14, AltLeft: 0x11, ShiftRight: 0x59,
  Enter: 0x5A, Escape: 0x76, BracketLeft: 0x54, BracketRight: 0x5B, Semicolon: 0x4C, Quote: 0x52, Comma: 0x41,
  Period: 0x49, Slash: 0x4A, F1: 0x05, F2: 0x06, F3: 0x04, F4: 0x0C, F5: 0x03, F6: 0x0B, F7: 0x83, F8: 0x0A,
  F9: 0x01, F10: 0x09, F11: 0x78, F12: 0x07};
const EXTENDED = {ControlRight: 0x14, AltRight: 0x11, Insert: 0x70, Home: 0x6C, PageUp: 0x7D, Delete: 0x71,
  End: 0x69, PageDown: 0x7A, ArrowUp: 0x75, ArrowLeft: 0x6B, ArrowDown: 0x72, ArrowRight: 0x74};
function send(device, bytes) { fetch(device + '?' + bytes.join(','), {method: 'POST', keepalive: true}); }
function key(event, down) {
  const code = SET2[event.code], extended = EXTENDED[event.code];
  if (code === undefined && extended === undefined) return;
  event.preventDefault();
  const bytes = extended === undefined ? [] : [0xE0];
  if (!down) bytes.push(0xF0);
  bytes.push(extended === undefined ? code : extended);
  send('key', bytes);
}
addEventListener('keydown', e => key(e, true));
addEventListener('keyup', e => key(e, false));

// ---- the mouse: once locked, each frame's movement and the buttons as one PS/2 packet (Y up) ----
let dx = 0, dy = 0, buttons = 0, sentButtons = 0;
canvas.addEventListener('click', () => canvas.requestPointerLock());
addEventListener('mousemove', e => { if (document.pointerLockElement) { dx += e.movementX; dy -= e.movementY; } });
const BUTTON = [1, 4, 2];   // (the browser's left, middle, right as PS/2's bits 0, 2, 1)
addEventListener('mousedown', e => { if (document.pointerLockElement) buttons |= BUTTON[e.button] || 0; });
addEventListener('mouseup', e => { buttons &= ~(BUTTON[e.button] || 0); });
addEventListener('contextmenu', e => e.preventDefault());
function sendMouse() {
  if (!document.pointerLockElement || (dx === 0 && dy === 0 && buttons === sentButtons)) return;
  const x = Math.max(-255, Math.min(255, Math.round(dx))), y = Math.max(-255, Math.min(255, Math.round(dy)));
  send('mouse', [0x08 | buttons | (x < 0 ? 0x10 : 0) | (y < 0 ? 0x20 : 0), x & 0xFF, y & 0xFF]);
  dx = 0; dy = 0; sentButtons = buttons;
}
</script>"""

newest = None                     # the newest whole frame: its number (4 bytes, little-endian), then its bytes
newest_lock = threading.Lock()
board_broadcast = '169.254.255.255'
sender = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
sender.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)


def receive():
    """the datagrams into frames: a frame is whole when its pieces cover it (each counted once, as a datagram may
    come twice); a newer frame drops an older one.
    Every 2 seconds it prints what came: the datagrams, the stream's, those refused, the frames made whole"""
    global newest
    listener = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    listener.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 4 << 20)
    listener.bind(('', STREAM_PORT))
    frame, data, have, pieces = None, bytearray(WHOLE), 0, set()
    datagrams = ours = refused = whole = 0
    since = time.monotonic()
    while True:
        datagram = listener.recv(2048)
        datagrams += 1
        if time.monotonic() - since >= 2:
            print(f'quake_stream: {datagrams} datagrams, {ours} the stream\'s, {refused} refused, {whole} frames whole', flush=True)
            datagrams = ours = refused = whole = 0
            since = time.monotonic()
        if len(datagram) < 16 or datagram[:4] != b'HPRO':
            continue
        ours += 1
        number, offset, size = struct.unpack_from('<III', datagram, 4)
        piece = datagram[16:]
        if size != WHOLE or offset + len(piece) > WHOLE:
            refused += 1
            continue
        if number != frame:
            frame, have, pieces = number, 0, set()
        if offset in pieces:
            continue
        pieces.add(offset)
        data[offset:offset + len(piece)] = piece
        have += len(piece)
        if have == WHOLE:
            whole += 1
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

    def do_POST(self):
        """/key?28,240,28 or /mouse?41,5,251: the bytes, decimal, to the board's keyboard or mouse"""
        device, _, numbers = self.path.partition('?')
        magic = {'/key': b'HKEY', '/mouse': b'HMOU'}.get(device)
        try:
            payload = bytes(int(n) & 0xFF for n in numbers.split(',') if n)
        except ValueError:
            magic = None
        if magic and payload:
            sender.sendto(magic + payload, (board_broadcast, INPUT_PORT))
        self.send_response(204 if magic else 400)
        self.end_headers()

    def log_message(self, *args):
        pass


if __name__ == '__main__':
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8321
    if len(sys.argv) > 2:
        board_broadcast = sys.argv[2]
    threading.Thread(target=receive, daemon=True).start()
    print(f'quake_stream: frames from UDP {STREAM_PORT}, keys and mouse to {board_broadcast}:{INPUT_PORT}; '
          f'open http://localhost:{port}/')
    http.server.ThreadingHTTPServer(('127.0.0.1', port), Viewer).serve_forever()
