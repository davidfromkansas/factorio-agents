"""Front door on one port: websocket upgrades for /game (udp_ws) and /v1/ (wstunnel) go raw to their bridges, everything else to the API.

Lets one Cloudflare quick tunnel carry both the Agent API and the spectator's game UDP (wstunnel)."""
import asyncio
import os

LISTEN = int(os.environ.get("ROUTER_PORT", "8080"))
API = ("127.0.0.1", int(os.environ.get("API_PORT", "8090")))
WST = ("127.0.0.1", int(os.environ.get("WSTUNNEL_PORT", "8081")))
GAME = ("127.0.0.1", int(os.environ.get("GAME_WS_PORT", "8083")))


async def pipe(r, w):
    try:
        while data := await r.read(65536):
            w.write(data)
            await w.drain()
    except (ConnectionError, asyncio.CancelledError):
        pass
    finally:
        try:
            w.close()
        except Exception:
            pass


async def handle(cr, cw):
    try:
        head = await asyncio.wait_for(cr.readuntil(b"\r\n\r\n"), 30)
    except Exception:
        cw.close()
        return
    path = head.split(b" ", 2)[1] if head.count(b" ") >= 2 else b"/"
    if path.startswith(b"/v1/"):
        target = WST
    elif path.startswith(b"/game"):
        target = GAME
    else:
        target = API
        # one request per connection so a pooled connection never crosses backends
        lines = [l for l in head[:-4].split(b"\r\n") if not l.lower().startswith(b"connection:")]
        head = b"\r\n".join(lines + [b"Connection: close"]) + b"\r\n\r\n"
    try:
        ur, uw = await asyncio.open_connection(*target)
    except OSError:
        cw.write(b"HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
        cw.close()
        return
    uw.write(head)
    await asyncio.gather(pipe(cr, uw), pipe(ur, cw))


async def main():
    srv = await asyncio.start_server(handle, "127.0.0.1", LISTEN)
    async with srv:
        await srv.serve_forever()


if __name__ == "__main__":
    asyncio.run(main())
