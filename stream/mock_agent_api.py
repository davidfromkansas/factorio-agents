"""Fake Agent API for local stream testing: /api/agents from real characters over RCON, scripted /api/events."""
import json, os, random, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from rcon import Rcon

R = Rcon(os.environ.get("RCON_HOST", "127.0.0.1"), int(os.environ.get("RCON_PORT", "27015")), os.environ.get("RCON_PASSWORD", ""))
NAMES = ["Foreman", "Miner", "Builder", "Researcher", "Logistics", "Defense"]
LINES = {
    "thought": ["Iron is the bottleneck; I'll add two more burner drills before smelting.",
                "Coal patch is 40 tiles east, close enough for a belt.",
                "Red science needs 1 copper + 1 gear; gears are the slow part.",
                "Biters spotted to the north-west, I should wall that side first."],
    "chat": ["iron column 2 online, 45/min", "need 20 stone furnaces at the bus", "labs are starving, send red science"],
    "task": ["Mine iron ore", "Build smelting column", "Place labs", "Set up steam power", "Wall the north side"],
}
EVENTS, START = [], time.time()


def agents():
    R.command("/sc rcon.print(1)")
    out = R.command('/sc local o={} for i,c in pairs(game.surfaces[1].find_entities_filtered{type="character"}) do o[#o+1]={x=c.position.x,y=c.position.y} end rcon.print(helpers.table_to_json(o))')
    pos = json.loads(out or "[]")
    return [{"name": NAMES[i], "position": p, "task": random.choice(LINES["task"])} for i, p in enumerate(pos[:6])]


class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass

    def do_GET(self):
        if self.path.startswith("/api/agents"):
            body = agents()
        else:
            while len(EVENTS) < (time.time() - START) / 3:
                kind = random.choice(["thought", "thought", "chat", "task", "action"])
                text = random.choice(LINES.get(kind, ["walk_to(12, -4)"]))
                EVENTS.append({"id": len(EVENTS) + 1, "tick": None, "agent": random.choice(NAMES[:3]), "kind": kind, "text": text})
            since = int(self.path.split("since=")[1]) if "since=" in self.path else 0
            body = [e for e in EVENTS if e["id"] > since]
        data = json.dumps(body).encode()
        self.send_response(200); self.send_header("Content-Type", "application/json"); self.end_headers(); self.wfile.write(data)


ThreadingHTTPServer(("0.0.0.0", int(os.environ.get("PORT", "8090"))), H).serve_forever()
