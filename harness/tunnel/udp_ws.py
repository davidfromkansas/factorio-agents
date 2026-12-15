"""Carry the game's UDP over a websocket (Cloudflare tunnels only pass HTTP/websockets).

Server (game host): python3 udp_ws.py server --port 8083 --udp 127.0.0.1:34197
Client (spectator): python3 udp_ws.py client --url wss://<api-host>/game --listen 127.0.0.1:34197
then connect Factorio to 127.0.0.1:34197. Each binary message is one datagram. The client tags its websocket with
?sid=<id>, so a dropped websocket that reconnects within 60 s keeps the same server-side UDP socket and Factorio never sees it.
Requires: pip install websockets
"""
import argparse
import asyncio
import time
import uuid
from urllib.parse import parse_qs, urlsplit

import websockets

GRACE = 60  # seconds a session's server-side UDP socket outlives a dropped websocket
MAX_SESSIONS = 16


def log(*a):
    print(time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), *a, flush=True)


def hostport(s):
    h, p = s.rsplit(":", 1)
    return h, int(p)


class Udp(asyncio.DatagramProtocol):
    def __init__(self, on_data):
        self.on_data = on_data
        self.transport = None

    def connection_made(self, t):
        self.transport = t

    def datagram_received(self, data, addr):
        self.on_data(data, addr)


async def server(port, target):
    """Each websocket is one UDP peer. A client that sends ?sid=<id> keeps its UDP socket
    (and so its address as Factorio sees it) across websocket reconnects within GRACE seconds."""
    loop = asyncio.get_running_loop()
    sessions = {}

    async def open_session():
        q = asyncio.Queue(maxsize=4096)
        t, _ = await loop.create_datagram_endpoint(lambda: Udp(lambda d, a: q.full() or q.put_nowait(d)),
                                                   remote_addr=target)
        return {"t": t, "q": q, "ws": None, "reaper": None}

    def close_session(sid):
        sess = sessions.pop(sid, None)
        if sess:
            sess["t"].close()
            log("session closed", sid)

    async def reap(sid):
        await asyncio.sleep(GRACE)
        close_session(sid)

    async def handle(ws):
        path = ws.request.path if getattr(ws, "request", None) else getattr(ws, "path", "")
        sid = (parse_qs(urlsplit(path).query).get("sid") or [None])[0]
        sess = sessions.get(sid) if sid else None
        if sess:
            old, sess["ws"] = sess["ws"], ws
            if sess["reaper"]:
                sess["reaper"].cancel()
                sess["reaper"] = None
            log("session resumed", sid)
            if old:
                await old.close()
        else:
            if sid and len(sessions) >= MAX_SESSIONS:
                log("refused session", sid, "(too many)")
                await ws.close(1013, "too many sessions")
                return
            sess = await open_session()
            sess["ws"] = ws
            if sid:
                sessions[sid] = sess
            log("session opened", sid or "(no sid)")
        q, t = sess["q"], sess["t"]

        async def down():
            while True:
                d = await q.get()
                try:
                    await ws.send(d)
                except websockets.ConnectionClosed:
                    return

        dt = asyncio.create_task(down())
        try:
            async for m in ws:
                if isinstance(m, bytes):
                    t.sendto(m)
        except websockets.ConnectionClosed as e:
            log("websocket dropped", sid or "(no sid)", repr(e))
        finally:
            dt.cancel()
            if not sid:
                t.close()
            elif sess["ws"] is ws:
                sess["ws"] = None
                sess["reaper"] = asyncio.create_task(reap(sid))

    async with websockets.serve(handle, "127.0.0.1", port, max_size=65536, compression=None):
        log(f"serving ws :{port} -> udp {target}")
        await asyncio.Future()


async def client(url, listen):
    loop = asyncio.get_running_loop()
    state = {"peer": None, "ws": None, "sid": uuid.uuid4().hex}
    q = asyncio.Queue(maxsize=4096)

    def on_local(d, addr):
        if state["peer"] and addr != state["peer"]:
            # a restarted game client is a new peer: give it a fresh server-side socket
            while not q.empty():
                q.get_nowait()
            state["sid"] = uuid.uuid4().hex
            if state["ws"]:
                asyncio.ensure_future(state["ws"].close())
        state["peer"] = addr
        if not q.full():
            q.put_nowait(d)

    t, proto = await loop.create_datagram_endpoint(lambda: Udp(on_local), local_addr=listen)
    log(f"listening udp {listen}, tunnel {url}")
    while True:
        sid = state["sid"]
        try:
            u = url + ("&" if "?" in url else "?") + "sid=" + sid
            async with websockets.connect(u, max_size=None, compression=None, ping_interval=15) as ws:
                log("tunnel connected, session", sid)
                state["ws"] = ws

                async def up():
                    while True:
                        await ws.send(await q.get())

                ut = asyncio.create_task(up())
                try:
                    async for m in ws:
                        if state["peer"] and isinstance(m, bytes):
                            t.sendto(m, state["peer"])
                finally:
                    ut.cancel()
        except Exception as e:  # reconnect forever; the server keeps our session for GRACE seconds
            log("tunnel dropped:", repr(e))
            await asyncio.sleep(0.5)


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="mode", required=True)
    s = sub.add_parser("server")
    s.add_argument("--port", type=int, default=8083)
    s.add_argument("--udp", default="127.0.0.1:34197")
    c = sub.add_parser("client")
    c.add_argument("--url", required=True)
    c.add_argument("--listen", default="127.0.0.1:34197")
    a = ap.parse_args()
    asyncio.run(server(a.port, hostport(a.udp)) if a.mode == "server" else client(a.url, hostport(a.listen)))
