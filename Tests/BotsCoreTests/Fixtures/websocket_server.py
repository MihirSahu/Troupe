"""Loopback-only Hermes wire fixture; Python standard library, no packages."""

import base64
import hashlib
import json
import struct
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

frames = []
lock = threading.Lock()


class Handler(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def log_message(self, *_args):
        pass

    def reply(self, value, cookie=False):
        data = json.dumps(value).encode()
        self.send_response(200)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(data)))
        if cookie:
            self.send_header('Set-Cookie', 'fixture_session=local-only; Path=/; HttpOnly')
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        self.rfile.read(int(self.headers.get('Content-Length', 0)))
        if self.path == '/auth/password-login':
            self.reply({'ok': True}, cookie=True)
        elif self.path == '/api/auth/ws-ticket':
            self.reply({'ticket': 'local-fixture-ticket'})
        else:
            self.send_error(404)

    def do_GET(self):
        if self.path == '/api/auth/providers':
            self.reply({'providers': [{'name': 'basic', 'supports_password': True}]})
        elif self.path == '/frames':
            with lock:
                captured = list(frames)
            self.reply({'frames': captured})
        elif self.path == '/api/ws?ticket=local-fixture-ticket':
            self.upgrade()
        else:
            self.send_error(404)

    def exact(self, count):
        data = self.rfile.read(count)
        if len(data) != count:
            raise EOFError()
        return data

    def send_frame(self, opcode, payload):
        length = len(payload)
        header = bytes([0x80 | opcode])
        if length < 126:
            header += bytes([length])
        elif length < 65536:
            header += bytes([126]) + struct.pack('!H', length)
        else:
            header += bytes([127]) + struct.pack('!Q', length)
        self.wfile.write(header + payload)
        self.wfile.flush()

    def upgrade(self):
        key = self.headers['Sec-WebSocket-Key'] + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11'
        accept = base64.b64encode(hashlib.sha1(key.encode()).digest()).decode()
        self.send_response(101)
        self.send_header('Upgrade', 'websocket')
        self.send_header('Connection', 'Upgrade')
        self.send_header('Sec-WebSocket-Accept', accept)
        self.end_headers()
        self.connection.settimeout(8)
        try:
            while True:
                first, second = self.exact(2)
                opcode, masked, length = first & 15, bool(second & 128), second & 127
                if length == 126:
                    length = struct.unpack('!H', self.exact(2))[0]
                elif length == 127:
                    length = struct.unpack('!Q', self.exact(8))[0]
                if length > 65536:
                    raise ValueError('Fixture message too large')
                mask = self.exact(4) if masked else b''
                payload = self.exact(length)
                if masked:
                    payload = bytes(value ^ mask[i % 4] for i, value in enumerate(payload))
                if opcode == 8:
                    break
                if opcode == 9:
                    self.send_frame(10, payload)
                    continue
                # Match Hermes receive_text(): binary JSON is not a text request.
                if opcode != 1:
                    self.send_frame(8, struct.pack('!H', 1003))
                    break
                value = json.loads(payload)
                with lock:
                    frames.append({'opcode': opcode, 'masked': masked, 'packet': value})
                if isinstance(value.get('id'), int):
                    reply = {'jsonrpc': '2.0', 'id': value['id'], 'result': {'echo': value['params']}}
                    self.send_frame(1, json.dumps(reply).encode())
        except (EOFError, OSError, ValueError):
            pass
        self.close_connection = True


server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
server.daemon_threads = True
print(server.server_port, flush=True)
server.serve_forever()
