"""Minimal Source RCON client for the Factorio server."""
import socket
import struct
import threading


class Rcon:
    def __init__(self, host, port, password, timeout=10):
        self.host, self.port, self.password, self.timeout = host, int(port), password, timeout
        self.sock = None
        self.req = 0
        self.lock = threading.Lock()

    def _send(self, kind, body):
        self.req += 1
        data = struct.pack("<ii", self.req, kind) + body.encode() + b"\x00\x00"
        self.sock.sendall(struct.pack("<i", len(data)) + data)
        return self.req

    def _recv_exact(self, n):
        buf = b""
        while len(buf) < n:
            chunk = self.sock.recv(n - len(buf))
            if not chunk:
                raise ConnectionError("rcon connection closed")
            buf += chunk
        return buf

    def _recv(self):
        (length,) = struct.unpack("<i", self._recv_exact(4))
        payload = self._recv_exact(length)
        req, kind = struct.unpack("<ii", payload[:8])
        return req, kind, payload[8:-2].decode(errors="replace")

    def connect(self):
        self.close()
        self.sock = socket.create_connection((self.host, self.port), timeout=self.timeout)
        rid = self._send(3, self.password)
        while True:
            req, kind, _ = self._recv()
            if kind == 2:
                if req == -1:
                    raise PermissionError("rcon auth failed")
                return
            if req == rid and kind == 2:
                return

    def close(self):
        if self.sock:
            try:
                self.sock.close()
            except OSError:
                pass
        self.sock = None

    def command(self, cmd):
        with self.lock:
            for attempt in range(2):
                try:
                    if self.sock is None:
                        self.connect()
                    rid = self._send(2, cmd)
                    while True:
                        req, _, body = self._recv()
                        if req == rid:
                            return body
                except (OSError, ConnectionError):
                    self.close()
                    if attempt:
                        raise
