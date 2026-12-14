"""Carry the game's UDP over a websocket (Cloudflare tunnels only pass HTTP/websockets).

Server (game host): python3 udp_ws.py server --port 8083 --udp 127.0.0.1:34197
Client (spectator): python3 udp_ws.py client --url wss://<api-host>/game --listen 127.0.0.1:34197
then connect Factorio to 127.0.0.1:34197. Each websocket is one UDP peer; each binary message is one datagram.
Requires: pip install websockets
"""
import argparse
import asyncio

import websockets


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
    loop = asyncio.get_running_loop()

    async def handle(ws):
        q = asyncio.Queue(maxsize=4096)
        t, _ = await loop.create_datagram_endpoint(lambda: Udp(lambda d, a: q.full() or q.put_nowait(d)),
                                                   remote_addr=target)

        async def down():
            while True:
                await ws.send(await q.get())

        dt = asyncio.create_task(down())
        try:
            async for m in ws:
                if isinstance(m, bytes):
                    t.sendto(m)
        except websockets.ConnectionClosed:
            pass
        finally:
            dt.cancel()
            t.close()

    async with websockets.serve(handle, "127.0.0.1", port, max_size=65536, compression=None):
        await asyncio.Future()


async def client(url, listen):
    loop = asyncio.get_running_loop()
    state = {"peer": None, "ws": None}
    q = asyncio.Queue(maxsize=4096)

    def on_local(d, addr):
        if state["peer"] and addr != state["peer"] and state["ws"]:
            # a restarted game client is a new peer: give it a fresh server-side socket
            while not q.empty():
                q.get_nowait()
            asyncio.ensure_future(state["ws"].close())
        state["peer"] = addr
        if not q.full():
            q.put_nowait(d)

    t, proto = await loop.create_datagram_endpoint(lambda: Udp(on_local), local_addr=listen)
    print(f"listening udp {listen}, tunnel {url}", flush=True)
    while True:
        try:
            async with websockets.connect(url, max_size=None, compression=None, ping_interval=15) as ws:
                print("tunnel connected", flush=True)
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
        except Exception as e:  # reconnect forever; the game client rides out short gaps
            print("tunnel dropped:", repr(e), flush=True)
            await asyncio.sleep(1)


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
