"""Minimal Source RCON client for Factorio (thread-safe, auto-reconnect)."""
import socket
import struct
import threading


class RconError(Exception):
    pass


class Rcon:
    def __init__(self, host: str, port: int, password: str, timeout: float = 15.0):
        self.host, self.port, self.password, self.timeout = host, port, password, timeout
        self.sock = None
        self.lock = threading.Lock()
        self.req_id = 0

    def _send(self, ptype: int, body: str) -> int:
        self.req_id = (self.req_id + 1) % 2_000_000_000
        data = struct.pack("<ii", self.req_id, ptype) + body.encode("utf-8") + b"\x00\x00"
        self.sock.sendall(struct.pack("<i", len(data)) + data)
        return self.req_id

    def _recv_exact(self, n: int) -> bytes:
        buf = b""
        while len(buf) < n:
            chunk = self.sock.recv(n - len(buf))
            if not chunk:
                raise RconError("connection closed")
            buf += chunk
        return buf

    def _recv(self):
        (length,) = struct.unpack("<i", self._recv_exact(4))
        data = self._recv_exact(length)
        rid, ptype = struct.unpack("<ii", data[:8])
        return rid, ptype, data[8:-2].decode("utf-8", errors="replace")

    def connect(self):
        self.close()
        s = socket.create_connection((self.host, self.port), timeout=self.timeout)
        self.sock = s
        rid = self._send(3, self.password)
        while True:
            got, ptype, _ = self._recv()
            if ptype == 2:
                if got == -1:
                    raise RconError("auth failed")
                break

    def close(self):
        if self.sock:
            try:
                self.sock.close()
            except OSError:
                pass
        self.sock = None

    def command(self, cmd: str) -> str:
        with self.lock:
            for attempt in range(2):
                try:
                    if not self.sock:
                        self.connect()
                    rid = self._send(2, cmd)
                    # Factorio answers each command with one response packet (any size)
                    while True:
                        got, _, body = self._recv()
                        if got == rid:
                            return body
                except (OSError, RconError, struct.error):
                    self.close()
                    if attempt == 1:
                        raise
        raise RconError("unreachable")
