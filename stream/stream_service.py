"""Stream service: polls the game over RCON and the Agent API event feed,
serves the overlay page, and drives the spectator camera."""
from datetime import datetime
import json
import os
import threading
import time
import traceback
import urllib.request
from collections import deque
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

from rcon import Rcon

ENV = os.environ.get
RCON_HOST = ENV("RCON_HOST", "127.0.0.1")
RCON_PORT = int(ENV("RCON_PORT", "27015"))
RCON_PASSWORD = ENV("RCON_PASSWORD", "")
AGENT_API_URL = ENV("AGENT_API_URL", "").rstrip("/")
AGENT_API_TOKEN = ENV("AGENT_API_TOKEN", "")
SPECTATOR_NAME = ENV("SPECTATOR_NAME", "spectator")
RUN_START_TICK = ENV("RUN_START_TICK")
TARGET_HOURS = float(ENV("TARGET_HOURS", "8"))
DEADLINE = ENV("DEADLINE")  # ISO time the run must finish by, e.g. 2026-12-15T05:00:00Z
DEADLINE_TS = datetime.fromisoformat(DEADLINE.replace("Z", "+00:00")).timestamp() if DEADLINE else None  # bad value fails at startup
GOAL = ENV("GOAL", "Launch a rocket from a fresh map")
SHOT_SECONDS = float(ENV("SHOT_SECONDS", "120"))
CUT_SECONDS = float(ENV("CUT_SECONDS", "30"))
CAMERA_ZOOM = float(ENV("CAMERA_ZOOM", "0.75"))
VIEW_MODE = ENV("VIEW_MODE", "single")  # "grid": the harness shows one camera per agent
PORT = int(ENV("PORT", "8080"))
GAME_SOURCE = ENV("GAME_SOURCE") or ("rcon" if RCON_PASSWORD else "api")
OVERLAY_DIR = Path(__file__).parent / "overlay"

SCIENCE = ["automation-science-pack", "logistic-science-pack", "military-science-pack",
           "chemical-science-pack", "production-science-pack", "utility-science-pack",
           "space-science-pack"]

STATE_LUA = """/sc local f=game.forces.player local s=game.surfaces[1]
local r=f.current_research
local need={} local function walk(t) if need[t.name] then return end need[t.name]=t for _,p in pairs(t.prerequisites) do walk(p) end end
if f.technologies["rocket-silo"] then walk(f.technologies["rocket-silo"]) end
local done,total=0,0 for _,t in pairs(need) do total=total+1 if t.researched then done=done+1 end end
local researched=0 for _,t in pairs(f.technologies) do if t.researched then researched=researched+1 end end
local parts,silos=0,0 for _,e in pairs(s.find_entities_filtered{type="rocket-silo"}) do silos=silos+1 parts=math.max(parts,e.rocket_parts) end
local ps=f.get_item_production_statistics(s)
local sci_made,sci_used={}, {} for _,n in pairs(SCIENCE) do if prototypes.item[n] then sci_made[n]=ps.get_input_count(n) sci_used[n]=ps.get_output_count(n) end end
local enemies=0 for _,c in pairs(s.find_entities_filtered{type="character",force="player"}) do enemies=enemies+s.count_entities_filtered{force="enemy",type="unit",position=c.position,radius=40} end
rcon.print(helpers.table_to_json{tick=game.tick,research=r and r.name or "",progress=f.research_progress,silo_done=done,silo_total=total,researched=researched,
rocket_parts=parts,silos=silos,launched=f.rockets_launched,iron=ps.get_input_count("iron-plate"),copper=ps.get_input_count("copper-plate"),
circuits=ps.get_input_count("electronic-circuit"),sci_made=sci_made,sci_used=sci_used,enemies_near=enemies,
players=#game.connected_players,spectator=(game.get_player(SPECTATOR) and game.get_player(SPECTATOR).connected) or false})""".replace("SCIENCE", "{" + ",".join(f'"{n}"' for n in SCIENCE) + "}").replace("SPECTATOR", json.dumps(SPECTATOR_NAME)).replace("\n", " ")

AGENTS_LUA = """/sc local ok,a=pcall(remote.call,"hands","agents") if ok then rcon.print(helpers.table_to_json(a)) else
local out={} for i,c in pairs(game.surfaces[1].find_entities_filtered{type="character",force="player"}) do
if not c.player then out[#out+1]={name="agent"..i,position=c.position} end end rcon.print(helpers.table_to_json(out)) end"""

CAMERA_LUA = """/sc local s=game.surfaces[1] local tx,ty,z=%f,%f,%f
local c=s.find_entities_filtered{type="character",position={tx,ty},radius=6,limit=1}[1]
for _,p in pairs(game.connected_players) do if p.name=="%s" then
local g=p.game_view_settings g.show_controller_gui=false g.show_minimap=false g.show_research_info=false
g.show_side_menu=false g.show_quickbar=false g.show_shortcut_bar=false g.show_alert_gui=false
g.show_crafting_queue=false g.show_tool_bar=false g.show_hotkey_suggestions=false g.show_surface_list=false g.show_map_view_options=false p.game_view_settings=g
if c then if p.centered_on~=c then p.centered_on=c end else p.teleport({tx,ty}) end p.zoom=z end end"""


class Hub:
    def __init__(self):
        self.lock = threading.Lock()
        self.state = {}
        self.agents = []
        self.events = deque(maxlen=400)
        self.last_event_id = None
        self.camera = {"agent": None, "reason": "", "since": 0}
        self.rates = {}
        self.samples = deque(maxlen=200)
        self.errors = deque(maxlen=20)
        self.rcon = Rcon(RCON_HOST, RCON_PORT, RCON_PASSWORD)
        self.warmed = False

    def err(self, where, e):
        msg = f"{time.strftime('%H:%M:%S')} {where}: {e}"
        print(msg, flush=True)
        with self.lock:
            self.errors.append(msg)

    def lua(self, cmd):
        if not self.warmed:
            self.rcon.command("/sc rcon.print('warmup')")
            self.warmed = True
        out = self.rcon.command(cmd)
        if "Please repeat the command" in out or out.strip() == "":
            out = self.rcon.command(cmd)
        return out

    def api(self, path, body=None):
        data = json.dumps(body).encode() if body is not None else None
        req = urllib.request.Request(AGENT_API_URL + path, data=data)
        if data is not None:
            req.add_header("Content-Type", "application/json")
        if AGENT_API_TOKEN:
            req.add_header("Authorization", f"Bearer {AGENT_API_TOKEN}")
        with urllib.request.urlopen(req, timeout=10) as r:
            return json.loads(r.read())

    def game_from_api(self):
        g = self.api("/api/game")
        res = g.get("research")
        if isinstance(res, dict):
            name, prog = res.get("name") or "", res.get("progress", g.get("research_progress", 0))
        else:
            name, prog = res or "", g.get("research_progress", g.get("progress", 0))
        prod = g.get("production") or {}
        sci = g.get("science_consumed", 0)
        return {
            "tick": g.get("tick", 0), "run_start_tick": g.get("run_start_tick"),
            "research": name, "progress": prog or 0,
            "silo_done": g.get("silo_tech_done"), "silo_total": g.get("silo_tech_total"),
            "researched": g.get("researched", g.get("techs_researched")),
            "rocket_parts": g.get("rocket_parts", 0), "silos": len(g["rocket_silos"]) if isinstance(g.get("rocket_silos"), (dict, list)) else (g.get("rocket_silos") or 0),
            "launched": g.get("rockets_launched", 0),
            "iron": prod.get("iron_plate", prod.get("iron-plate", 0)),
            "copper": prod.get("copper_plate", prod.get("copper-plate", 0)),
            "circuits": prod.get("electronic_circuit", prod.get("electronic-circuit", 0)),
            "sci_used": {"all": sci if isinstance(sci, (int, float)) else sum(sci.values())},
            "spectator": g.get("spectator_connected", True),
        }

    # ---- pollers ----
    def poll_state(self):
        while True:
            try:
                st = self.game_from_api() if GAME_SOURCE == "api" else json.loads(self.lua(STATE_LUA))
                now = time.time()
                with self.lock:
                    if st.get("tick", 0) + 600 < (self.state or {}).get("tick", 0):
                        self.new_game(st.get("tick", 0))
                    self.samples.append((now, st))
                    old = next((s for t, s in self.samples if now - t <= 65), st)
                    old_t = next((t for t, s in self.samples if now - t <= 65), now)
                    dt_min = max((now - old_t) / 60, 1e-6)

                    def rate(f):
                        return round((f(st) - f(old)) / dt_min) if now - old_t > 5 else 0
                    self.rates = {
                        "iron": rate(lambda s: s.get("iron", 0)),
                        "copper": rate(lambda s: s.get("copper", 0)),
                        "circuits": rate(lambda s: s.get("circuits", 0)),
                        "science": rate(lambda s: sum((s.get("sci_used") or {}).values())),
                    }
                    self.state = st
            except Exception as e:
                self.err("state", e)
                self.warmed = False
            time.sleep(2)

    def poll_agents(self):
        while True:
            try:
                if AGENT_API_URL:
                    data = self.api("/api/agents")
                else:
                    data = json.loads(self.lua(AGENTS_LUA))
                if isinstance(data, dict):
                    data = data.get("agents", [dict(v, name=v.get("name", k)) for k, v in data.items()]
                                    if all(isinstance(v, dict) for v in data.values()) else [])
                with self.lock:
                    self.agents = data
            except Exception as e:
                self.err("agents", e)
            time.sleep(2)

    def poll_events(self):
        while True:
            if not AGENT_API_URL:
                time.sleep(5)
                continue
            try:
                q = f"?since={self.last_event_id}" if self.last_event_id is not None else ""
                data = self.api("/api/events" + q)
                last = None
                if isinstance(data, dict):
                    last, data = data.get("last"), data.get("events", [])
                with self.lock:
                    if isinstance(last, int) and isinstance(self.last_event_id, int) and last < self.last_event_id:
                        self.last_event_id = None
                        self.events.clear()
                        continue
                    for ev in data:
                        ev.setdefault("ts", time.time())
                        self.events.append(ev)
                        self.last_event_id = ev.get("id", self.last_event_id)
                        if ev.get("kind") == "milestone" and ev.get("agent"):
                            self.camera = {"agent": ev["agent"], "reason": "milestone",
                                           "since": time.time(), "hold": CUT_SECONDS}
            except Exception as e:
                self.err("events", e)
            time.sleep(1)

    def new_game(self, tick):
        # map was regenerated: drop the old run's samples and its feed
        self.samples.clear()
        kept = [e for e in self.events if e.get("tick", 0) <= tick]
        self.events.clear()
        self.events.extend(kept)

    def grid(self):
        return VIEW_MODE == "grid" and GAME_SOURCE == "api"

    # ---- director ----
    def pick_shot(self):
        now = time.time()
        with self.lock:
            agents = [a for a in self.agents if a.get("position")]
            cam = dict(self.camera)
            recent = [e for e in self.events if now - e.get("ts", 0) < 120]
        if not agents:
            return None
        names = [a.get("name") for a in agents]
        hold = cam.get("hold", SHOT_SECONDS)
        if cam["agent"] in names and now - cam["since"] < hold:
            return cam["agent"]
        activity = {n: 0 for n in names}
        for e in recent:
            if e.get("agent") in activity:
                activity[e["agent"]] += 1
        order = sorted(names, key=lambda n: (-activity[n], names.index(n)))
        if cam["agent"] in order and len(order) > 1:
            order.remove(cam["agent"])
            order.append(cam["agent"])
        nxt = order[0]
        with self.lock:
            self.camera = {"agent": nxt, "reason": "rotation", "since": now, "hold": SHOT_SECONDS}
        return nxt

    def direct(self):
        last, last_at, view_at = None, 0, 0
        while True:
            try:
                if GAME_SOURCE == "api" and time.time() - view_at > 60:
                    view_at = time.time()
                    self.api("/api/spectator/view", {"mode": VIEW_MODE})
                if self.grid():
                    time.sleep(1)
                    continue
                name = self.pick_shot()
                with self.lock:
                    agent = next((a for a in self.agents if a.get("name") == name), None)
                if agent and GAME_SOURCE == "api":
                    if name != last or time.time() - last_at > 10:
                        self.api("/api/spectator/center", {"agent": name})
                        last, last_at = name, time.time()
                elif agent:
                    p = agent["position"]
                    x, y = (p["x"], p["y"]) if isinstance(p, dict) else (p[0], p[1])
                    self.lua(CAMERA_LUA % (x, y, CAMERA_ZOOM, SPECTATOR_NAME))
            except Exception as e:
                self.err("camera", e)
            time.sleep(1)

    def snapshot(self):
        with self.lock:
            st = dict(self.state)
            start = st.get("run_start_tick")
            started = start is not None or bool(RUN_START_TICK)
            start = int(RUN_START_TICK) if RUN_START_TICK else (start or 0)
            return {
                "state": st,
                "rates": self.rates,
                "run_seconds": max(0, (st.get("tick", 0) - start) / 60) if started or GAME_SOURCE == "rcon" else 0,
                "started": started or GAME_SOURCE == "rcon",
                "target_seconds": TARGET_HOURS * 3600,
                "deadline": DEADLINE_TS,
                "goal": GOAL,
                "agents": self.agents,
                "events": list(self.events)[-150:],
                "camera": None if self.grid() else self.camera.get("agent"),
                "view": "grid" if self.grid() else "single",
                "errors": list(self.errors)[-5:],
                "server_time": time.time(),
                "overlay_version": max(int(f.stat().st_mtime) for f in OVERLAY_DIR.rglob("*") if f.is_file()),
            }


HUB = Hub()


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def _send(self, code, body, ctype):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Access-Control-Allow-Origin", "*")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        path = self.path.split("?")[0]
        if path == "/api/state":
            return self._send(200, json.dumps(HUB.snapshot()).encode(), "application/json")
        if path == "/health":
            return self._send(200, b"ok", "text/plain")
        f = OVERLAY_DIR / ("index.html" if path == "/" else path.lstrip("/"))
        if f.is_file() and OVERLAY_DIR in f.resolve().parents:
            ctype = {".html": "text/html", ".js": "application/javascript", ".css": "text/css",
                     ".png": "image/png", ".svg": "image/svg+xml"}.get(f.suffix, "application/octet-stream")
            return self._send(200, f.read_bytes(), ctype)
        self._send(404, b"not found", "text/plain")


def main():
    for fn in (HUB.poll_state, HUB.poll_agents, HUB.poll_events, HUB.direct):
        threading.Thread(target=fn, daemon=True).start()
    print(f"stream service on :{PORT}", flush=True)
    ThreadingHTTPServer(("0.0.0.0", PORT), Handler).serve_forever()


if __name__ == "__main__":
    try:
        main()
    except Exception:
        traceback.print_exc()
        raise
