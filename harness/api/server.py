"""HTTP Agent API: the only way agents and the stream touch the game.

Every game action goes through the fair-play hands layer over RCON; nothing here edits the map.
Tokens: AGENT_TOKEN (agent sessions), STREAM_TOKEN (overlay, read-only + camera), ADMIN_TOKEN (run control, patches).
"""
import json
import os
import threading
import time
from pathlib import Path

from fastapi import Body, Depends, FastAPI, Header, HTTPException, Query, Request
from fastapi.middleware.cors import CORSMiddleware

from rcon import Rcon

LOG_DIR = Path(os.environ.get("LOG_DIR", Path(__file__).resolve().parent.parent / "logs"))
LOG_DIR.mkdir(parents=True, exist_ok=True)
AGENT_TOKEN = os.environ["AGENT_TOKEN"]
STREAM_TOKEN = os.environ["STREAM_TOKEN"]
ADMIN_TOKEN = os.environ["ADMIN_TOKEN"]

READ_FNS = {"ping", "agents", "status", "actions", "events", "scan", "resource_map", "grid", "entity", "entities",
            "can_place", "find_place", "recipe", "research", "production", "factory", "game", "patches"}

rcon = Rcon(os.environ.get("RCON_HOST", "127.0.0.1"), int(os.environ.get("RCON_PORT", "27015")),
            os.environ["RCON_PASSWORD"])
_warm = threading.Lock()
_warmed = False
_log_lock = threading.Lock()


def log(kind: str, **data):
    with _log_lock, open(LOG_DIR / "api.jsonl", "a") as f:
        f.write(json.dumps({"t": time.time(), "kind": kind, **data}) + "\n")


def call(fn: str, **args):
    """Run one hands API function inside the game and return its result."""
    global _warmed
    payload = json.dumps({"fn": fn, "args": args}).encode().hex()
    cmd = ('/sc rcon.print(remote.call("hands","api",(("' + payload +
           '"):gsub("..",function(h) return string.char(tonumber(h,16)) end))))')
    with _warm:
        if not _warmed:
            # Factorio swallows the first /sc of a session (achievement warning).
            rcon.command("/sc rcon.print(1)")
            rcon.command("/sc rcon.print(1)")
            _warmed = True
    out = rcon.command(cmd).strip()
    if not out.startswith("{"):
        rcon.command("/sc rcon.print(1)")
        out = rcon.command(cmd).strip()
    try:
        res = json.loads(out)
    except json.JSONDecodeError:
        raise HTTPException(502, f"bad game reply: {out[:300]}")
    if not res.get("ok"):
        log("game_error", fn=fn, args=args, error=res.get("error"))
        raise HTTPException(400, res.get("error", "game error"))
    return res["result"]


def role(authorization: str = Header(default="")) -> str:
    tok = authorization.removeprefix("Bearer ").strip()
    if tok and tok == ADMIN_TOKEN:
        return "admin"
    if tok and tok == AGENT_TOKEN:
        return "agent"
    if tok and tok == STREAM_TOKEN:
        return "stream"
    raise HTTPException(401, "missing or bad bearer token")


def need(*roles):
    def dep(r: str = Depends(role)):
        if r != "admin" and r not in roles:
            raise HTTPException(403, f"{r} token cannot do this")
        return r
    return dep


app = FastAPI(title="Factorio hands Agent API")
app.add_middleware(CORSMiddleware, allow_origins=["*"], allow_methods=["*"], allow_headers=["*"])

ANY = Depends(need("agent", "stream"))
AGENT = Depends(need("agent"))
ADMIN = Depends(need())


@app.get("/health")
def health():
    return call("ping")


# --- stream / overlay -----------------------------------------------------
@app.get("/api/game", dependencies=[ANY])
def game():
    return call("game")


@app.get("/api/events", dependencies=[ANY])
def events(since: int = 0, kinds: str = ""):
    res = call("events", since=since)
    if kinds:
        keep = set(kinds.split(","))
        res["events"] = [e for e in res["events"] if e.get("kind") in keep]
    return res


@app.get("/api/agents", dependencies=[ANY])
def agents():
    return call("agents")


@app.post("/api/spectator/center", dependencies=[ANY])
def spectator_center(body: dict = Body(...)):
    return call("spectator_center", **{k: body[k] for k in ("agent", "x", "y", "zoom") if k in body})


@app.post("/api/spectator/view", dependencies=[ANY])
def spectator_view(body: dict = Body(...)):
    return call("spectator_view", mode=body.get("mode"))


# --- agents -----------------------------------------------------------------
@app.post("/api/agents", dependencies=[ADMIN])
def create_agent(body: dict = Body(...)):
    log("create_agent", body=body)
    return call("create_agent", name=body["name"], color=body.get("color"))


@app.get("/api/agents/{name}", dependencies=[ANY])
def agent_status(name: str, recent: int = 5):
    return call("status", agent=name, recent=recent)


@app.post("/api/agents/{name}/actions", dependencies=[AGENT])
def enqueue(name: str, body: dict = Body(...)):
    actions = body.get("actions") or [body]
    log("enqueue", agent=name, actions=actions)
    return call("enqueue", agent=name, actions=actions, replace=bool(body.get("replace")))


@app.get("/api/agents/{name}/actions", dependencies=[ANY])
def actions(name: str, ids: str = ""):
    args = {"agent": name}
    if ids:
        args["ids"] = [int(i) for i in ids.split(",")]
    return call("actions", **args)


@app.post("/api/agents/{name}/cancel", dependencies=[AGENT])
def cancel(name: str, body: dict = Body(default={})):
    log("cancel", agent=name, body=body)
    return call("cancel", agent=name, **body)


@app.post("/api/agents/{name}/think", dependencies=[AGENT])
def think(name: str, body: dict = Body(...)):
    log("think", agent=name, text=body.get("text"))
    return call("think", agent=name, text=body.get("text", ""))


@app.post("/api/agents/{name}/say", dependencies=[AGENT])
def say(name: str, body: dict = Body(...)):
    log("say", agent=name, text=body.get("text"))
    return call("say", agent=name, text=body.get("text", ""))


@app.post("/api/agents/{name}/task", dependencies=[AGENT])
def task(name: str, body: dict = Body(...)):
    log("task", agent=name, text=body.get("text"))
    return call("set_task", agent=name, text=body.get("text", ""))


@app.get("/api/q/{fn}", dependencies=[ANY])
def query_get(fn: str, request: Request, args: str = Query(default="{}")):
    if fn not in READ_FNS:
        raise HTTPException(404, f"unknown query {fn}; one of {sorted(READ_FNS)}")
    kw = json.loads(args)
    # plain ?x=1&y=2&force=enemy params count too (numbers/booleans parsed as JSON, the rest as strings)
    for k, v in request.query_params.items():
        if k == "args":
            continue
        try:
            kw[k] = json.loads(v)
        except ValueError:
            kw[k] = v
    return call(fn, **kw)


@app.post("/api/q/{fn}", dependencies=[ANY])
def query(fn: str, body: dict = Body(default={})):
    if fn not in READ_FNS:
        raise HTTPException(404, f"unknown query {fn}; one of {sorted(READ_FNS)}")
    return call(fn, **body)


# --- run control (admin) -----------------------------------------------------
@app.post("/api/admin/run_start", dependencies=[ADMIN])
def run_start(body: dict = Body(default={})):
    log("run_start", body=body)
    return call("run_start", force=bool(body.get("force")))


@app.post("/api/admin/estop", dependencies=[ADMIN])
def estop(body: dict = Body(...)):
    log("estop", body=body)
    return call("estop", on=bool(body.get("on")))


@app.post("/api/admin/zones", dependencies=[ADMIN])
def zones(body: dict = Body(...)):
    log("zones", body=body)
    return call("set_zones", agent=body["agent"], zones=body["zones"])


@app.post("/api/admin/patch", dependencies=[ADMIN])
def patch(body: dict = Body(...)):
    log("patch", name=body.get("name"), code=body.get("code"))
    return call("patch", **body)


@app.post("/api/admin/save", dependencies=[ADMIN])
def save(body: dict = Body(default={})):
    name = "".join(c for c in body.get("name", "manual") if c.isalnum() or c in "-_") or "manual"
    log("save", name=name)
    return {"reply": rcon.command(f"/server-save {name}")}


# --- game tunnel: wstunnel websocket bridged through this API's hostname -------
import asyncio  # noqa: E402

import websockets  # noqa: E402
from fastapi import WebSocket, WebSocketDisconnect  # noqa: E402

WSTUNNEL_URL = os.environ.get("WSTUNNEL_URL", "ws://127.0.0.1:8081")


@app.websocket("/v1/{rest:path}")
async def game_tunnel(ws: WebSocket, rest: str):
    """Forwards wstunnel clients (game UDP for the spectator) to the local wstunnel server."""
    protos = [p.strip() for p in ws.headers.get("sec-websocket-protocol", "").split(",") if p.strip()]
    url = f"{WSTUNNEL_URL}/v1/{rest}" + (f"?{ws.url.query}" if ws.url.query else "")
    try:
        up = await websockets.connect(url, subprotocols=protos or None, max_size=None, ping_interval=None)
    except Exception:
        await ws.close(code=1011)
        return
    await ws.accept(subprotocol=up.subprotocol)

    async def down():
        async for msg in up:
            if isinstance(msg, bytes):
                await ws.send_bytes(msg)
            else:
                await ws.send_text(msg)

    async def upward():
        while True:
            m = await ws.receive()
            if m["type"] == "websocket.disconnect":
                return
            if m.get("bytes") is not None:
                await up.send(m["bytes"])
            elif m.get("text") is not None:
                await up.send(m["text"])

    tasks = [asyncio.create_task(down()), asyncio.create_task(upward())]
    try:
        done, _ = await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
        for t in done:
            if t.exception():
                print("tunnel ended:", repr(t.exception()), flush=True)
    except WebSocketDisconnect:
        pass
    finally:
        for t in tasks:
            t.cancel()
        await up.close()
        try:
            await ws.close()
        except Exception:
            pass
