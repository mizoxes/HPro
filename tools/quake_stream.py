#!/usr/bin/env python3
"""quake_stream.py: Quake on the board from this computer: its frames from the board's network, live in a browser,
and one player's keyboard and mouse sent back to it. Run it on the computer whose Ethernet port is cabled to the
ZCU104's (Windows's own Python will do: the standard library alone), then open http://localhost:8321/.
docs/arm_bridge.md has the whole path.

    python quake_stream.py [--port 8321] [--bind 127.0.0.1] [--broadcast 169.254.255.255] [--users FILE]
    python quake_stream.py --add-user NAME        (asks for the password; again to change it)
    python quake_stream.py --remove-user NAME

The people: everyone signs in with a name and a password from the users file (default ~/.quake_stream_users:
each line a name, a salt and the password's PBKDF2-SHA256, never the password itself; read at each sign-in, so a
user added or removed counts at once). Everyone signed in sees the frames; one at a time has control, the first
to take it, and only that one's keys and mouse reach the board (this server refuses the others'). The others see
who has it. Control ends when its holder releases it, closes the page, or is silent CONTROL_TIMEOUT seconds; the
keys and the mouse buttons the holder left down are then released, so the game is not left running. To let others
on the network in, --bind 0.0.0.0; the page is plain HTTP, so past a network you trust, put it behind a tunnel
that gives HTTPS (its passwords otherwise cross the network as they are typed).

The frames: the relay's UDP broadcasts to port 29050 (tools/relay/relay.c: the display, 60 times a second, whatever
Quake is doing; Quake's own rate is its console's, timedemo's), each "HPRO", then little-endian the frame's number,
the piece's offset and the whole's size (768 bytes of palette, RGB, then 320x200 pixels), then the piece. The page
draws the newest whole frame through its palette.

The keys and the mouse: the page turns each key's press and release into PS/2 scan codes (set 2, a keyboard's
own) and, once a click has locked the pointer to it, the mouse's movement and buttons into PS/2 mouse packets;
this server sends the holder's in UDP broadcasts to port 29051 ("HKEY" or "HMOU", then the bytes) to the board's
broadcast address (default 169.254.255.255: the link-local network a cable between the two makes), where the
board's relay pushes them down the PS/2 wires of the board's keyboard and mouse controllers."""
import argparse
import getpass
import hashlib
import hmac
import http.cookies
import http.server
import json
import os
import re
import secrets
import socket
import struct
import threading
import time
import urllib.parse

STREAM_PORT, INPUT_PORT = 29050, 29051
WIDTH, HEIGHT = 320, 200
WHOLE = 768 + WIDTH * HEIGHT
CONTROL_TIMEOUT = 15              # seconds without a request from the holder's page that end its control
NAME = re.compile(r'[A-Za-z0-9_.-]{1,32}')

PAGE = """<!DOCTYPE html><title>HPro: Quake from the ZCU104</title>
<body style="margin:0;background:#000;color:#8c8;font:14px monospace">
<form id="signin" style="display:none;position:fixed;inset:0;margin:auto;width:260px;height:150px">
  <div>name <input id="name" autocomplete="username" style="width:100%"></div>
  <div>password <input id="password" type="password" autocomplete="current-password" style="width:100%"></div>
  <p><button>Enter</button> <span id="refused"></span></p>
</form>
<div id="viewer" style="display:none">
<div style="display:flex;justify-content:center;align-items:center;height:96vh">
<canvas id="screen" width="320" height="200" style="height:90vh;image-rendering:pixelated"></canvas></div>
<div style="position:fixed;left:8px;bottom:6px"><span id="status"></span> <button id="control"></button></div>
</div>
<script>
const canvas = document.getElementById('screen'), context = canvas.getContext('2d');
const image = context.createImageData(320, 200);
const signin = document.getElementById('signin'), viewer = document.getElementById('viewer');
const statusLine = document.getElementById('status'), control = document.getElementById('control');
let last = -1, me = null, holder = null;
const controlling = () => me !== null && holder === me;

// ---- signing in, and who has control (asked every second: the asking keeps the holder's control) ----
function show(signedIn) {
  signin.style.display = signedIn ? 'none' : 'block';
  viewer.style.display = signedIn ? 'block' : 'none';
}
signin.addEventListener('submit', async e => {
  e.preventDefault();
  const body = new URLSearchParams({name: document.getElementById('name').value,
                                    password: document.getElementById('password').value});
  const answer = await fetch('signin', {method: 'POST', body});
  document.getElementById('refused').textContent = answer.ok ? '' : 'refused';
  if (answer.ok) { document.getElementById('password').value = ''; ask(); }
});
async function ask() {
  try {
    const answer = await fetch('state');
    if (answer.status === 401) { me = holder = null; show(false); return; }
    ({you: me, holder} = await answer.json());
    show(true);
    statusLine.textContent = controlling() ? 'you have control: keys go to the board; click the screen for the mouse (Esc frees it)'
                       : holder ? holder + ' has control' : 'no one has control';
    control.textContent = controlling() ? 'Release control' : 'Take control';
    control.style.display = controlling() || !holder ? 'inline' : 'none';
    if (!controlling() && document.pointerLockElement) document.exitPointerLock();
  } catch (e) {}
}
control.addEventListener('click', async () => { await fetch(controlling() ? 'release' : 'take', {method: 'POST'}); ask(); });
addEventListener('pagehide', () => { if (controlling()) navigator.sendBeacon('release'); });
ask();
setInterval(ask, 1000);

// ---- the frames ----
async function draw() {
  try {
    if (me !== null) {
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
      }
    }
  } catch (e) {}
  sendMouse();
  requestAnimationFrame(draw);
}
draw();

// ---- the keyboard, the holder's alone: set 2 scan codes, E0h before an extended key's, F0h before a release's ----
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
  if (!controlling() || (code === undefined && extended === undefined)) return;
  event.preventDefault();
  const bytes = extended === undefined ? [] : [0xE0];
  if (!down) bytes.push(0xF0);
  bytes.push(extended === undefined ? code : extended);
  send('key', bytes);
}
addEventListener('keydown', e => key(e, true));
addEventListener('keyup', e => key(e, false));

// ---- the mouse, the holder's alone: once locked, each frame's movement and the buttons as one PS/2 packet (Y up) ----
let dx = 0, dy = 0, buttons = 0, sentButtons = 0;
canvas.addEventListener('click', () => { if (controlling()) canvas.requestPointerLock(); });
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
</script>""".encode()

newest = None                     # the newest whole frame: its number (4 bytes, little-endian), then its bytes
newest_lock = threading.Lock()
board_broadcast = '169.254.255.255'
users_path = os.path.expanduser('~/.quake_stream_users')
sender = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
sender.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)


# ---- the users file: "name salt hash" a line, the salt and PBKDF2-SHA256's hash in hex ----
def password_hash(password, salt):
    return hashlib.pbkdf2_hmac('sha256', password.encode(), salt, 200_000)


def read_users():
    try:
        with open(users_path) as file:
            return {name: (bytes.fromhex(salt), bytes.fromhex(hashed))
                    for name, salt, hashed in (line.split() for line in file if line.strip())}
    except FileNotFoundError:
        return {}


def write_users(users):
    with open(users_path, 'w') as file:
        for name, (salt, hashed) in sorted(users.items()):
            file.write(f'{name} {salt.hex()} {hashed.hex()}\n')
    os.chmod(users_path, 0o600)


def password_matches(name, password):
    stored = read_users().get(name)
    return stored is not None and hmac.compare_digest(password_hash(password, stored[0]), stored[1])


# ---- who is signed in, and who has control (all under control_lock) ----
class Session:
    def __init__(self, name):
        self.name, self.heard = name, time.monotonic()


sessions = {}                     # a cookie's token: its Session
holder = None                     # the token whose session has control, or None
held_keys = set()                 # the holder's keys down on the board: (extended, code)
held_buttons = 0                  # the holder's mouse buttons down on the board: PS/2's bits 0-2
control_lock = threading.Lock()


def to_board(magic, payload):
    sender.sendto(magic + bytes(payload), (board_broadcast, INPUT_PORT))


def note_input(device, payload):
    """the holder's keys and buttons down, from what goes to the board"""
    global held_buttons
    if device == '/mouse':
        held_buttons = payload[0] & 0x07
        return
    extended, released, code = payload[0] == 0xE0, 0xF0 in payload, payload[-1]
    (held_keys.discard if released else held_keys.add)((extended, code))


def end_control():
    """control ended: the keys and buttons the holder left down released on the board"""
    global holder, held_buttons
    for extended, code in held_keys:
        to_board(b'HKEY', ([0xE0] if extended else []) + [0xF0, code])
    if held_buttons:
        to_board(b'HMOU', [0x08, 0, 0])
    holder, held_buttons = None, 0
    held_keys.clear()


def watch_control():
    """every second: a holder silent CONTROL_TIMEOUT seconds (its page closed or gone) loses control"""
    while True:
        time.sleep(1)
        with control_lock:
            if holder is not None and time.monotonic() - sessions[holder].heard > CONTROL_TIMEOUT:
                end_control()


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
    def session(self):
        """the signed-in session's token, its time heard renewed; None if the cookie names none"""
        cookie = http.cookies.SimpleCookie(self.headers.get('Cookie', ''))
        token = cookie['session'].value if 'session' in cookie else None
        with control_lock:
            if token not in sessions:
                return None
            sessions[token].heard = time.monotonic()
        return token

    def answer(self, status, body=b'', kind=None, headers=()):
        self.send_response(status)
        for header in headers:
            self.send_header(*header)
        if kind:
            self.send_header('Content-Type', kind)
            self.send_header('Content-Length', str(len(body)))
            self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        """/: the page; /state: who you are and who has control; /frame?N: the newest whole frame, if not N"""
        if self.path in ('/', '/index.html'):
            return self.answer(200, PAGE, 'text/html')
        token = self.session()
        if token is None:
            return self.answer(401)
        if self.path == '/state':
            with control_lock:
                state = {'you': sessions[token].name, 'holder': sessions[holder].name if holder else None}
            return self.answer(200, json.dumps(state).encode(), 'application/json')
        if self.path.startswith('/frame'):
            seen = self.path.partition('?')[2]
            with newest_lock:
                frame = newest
            if frame is None or (seen.lstrip('-').isdigit() and struct.unpack_from('<I', frame)[0] == int(seen)):
                return self.answer(204)
            return self.answer(200, frame, 'application/octet-stream')
        self.answer(404)

    def do_POST(self):
        """/signin (a form's name and password); /take, /release: control; /key?28,240,28 or /mouse?41,5,251: the
        bytes, decimal, to the board's keyboard or mouse, the holder's alone"""
        path, _, numbers = self.path.partition('?')
        if path == '/signin':
            return self.sign_in()
        token = self.session()
        self.answer(401 if token is None else self.control(token, path, numbers))

    def control(self, token, path, numbers):
        """a signed-in session's /take, /release, /key or /mouse: the status to answer"""
        global holder
        with control_lock:
            if path == '/take':
                holder = holder or token
                return 204 if holder == token else 409
            if path == '/release':
                if holder == token:
                    end_control()
                return 204
            magic = {'/key': b'HKEY', '/mouse': b'HMOU'}.get(path)
            if magic is None:
                return 404
            if holder != token:
                return 403
            try:
                payload = bytes(int(n) & 0xFF for n in numbers.split(',') if n)
            except ValueError:
                return 400
            if not payload:
                return 400
            note_input(path, payload)
            to_board(magic, payload)
            return 204

    def sign_in(self):
        """a name and password that match the users file's: a new session, its token the cookie's; a refusal
        waits a second, so that passwords cannot be tried quickly"""
        length = int(self.headers.get('Content-Length', 0))
        form = urllib.parse.parse_qs(self.rfile.read(min(length, 1024)).decode(errors='replace'))
        name, password = form.get('name', [''])[0], form.get('password', [''])[0]
        if not (NAME.fullmatch(name) and password_matches(name, password)):
            time.sleep(1)
            return self.answer(401)
        token = secrets.token_urlsafe(32)
        with control_lock:
            sessions[token] = Session(name)
        self.answer(204, headers=[('Set-Cookie', f'session={token}; Path=/; HttpOnly; SameSite=Strict')])

    def log_message(self, *args):
        pass


def set_user(name):
    if not NAME.fullmatch(name):
        raise SystemExit('quake_stream: a name is 1 to 32 letters, digits, _, . or -')
    password = getpass.getpass(f'password for {name}: ')
    if not password or password != getpass.getpass('again: '):
        raise SystemExit('quake_stream: the passwords differ or are empty; nothing changed')
    users, salt = read_users(), os.urandom(16)
    users[name] = (salt, password_hash(password, salt))
    write_users(users)
    print(f'quake_stream: {name} can sign in ({users_path})')


def remove_user(name):
    users = read_users()
    if users.pop(name, None) is None:
        raise SystemExit(f'quake_stream: no user {name}')
    write_users(users)
    print(f'quake_stream: {name} removed (a session already signed in lasts until this server stops)')


if __name__ == '__main__':
    options = argparse.ArgumentParser(description='Quake on the board in a browser (the script\'s text has it all)')
    options.add_argument('--port', type=int, default=8321, help='the page\'s HTTP port (8321)')
    options.add_argument('--bind', default='127.0.0.1',
                         help='the address the page is served on: 0.0.0.0 lets others in (127.0.0.1: this computer alone)')
    options.add_argument('--broadcast', default=board_broadcast, help=f'the board\'s broadcast address ({board_broadcast})')
    options.add_argument('--users', default=users_path, help=f'the users file ({users_path})')
    options.add_argument('--add-user', metavar='NAME', help='add NAME, or change its password, then stop')
    options.add_argument('--remove-user', metavar='NAME', help='remove NAME, then stop')
    arguments = options.parse_args()
    board_broadcast, users_path = arguments.broadcast, arguments.users
    if arguments.add_user:
        set_user(arguments.add_user)
    elif arguments.remove_user:
        remove_user(arguments.remove_user)
    else:
        if not read_users():
            raise SystemExit(f'quake_stream: no users in {users_path}: add one with --add-user NAME')
        threading.Thread(target=receive, daemon=True).start()
        threading.Thread(target=watch_control, daemon=True).start()
        print(f'quake_stream: frames from UDP {STREAM_PORT}, the holder\'s keys and mouse to '
              f'{board_broadcast}:{INPUT_PORT}; open http://localhost:{arguments.port}/')
        http.server.ThreadingHTTPServer((arguments.bind, arguments.port), Viewer).serve_forever()
