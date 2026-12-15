# Game harness

Headless Factorio 2.1.25 (base game only) + fair-play "hands" scenario + HTTP Agent API.

```
agents / stream ──HTTPS──> cloudflared ──> router.py :8080 ─┬─> server.py (FastAPI) :8090 ──RCON──> factorio
                                                             └─ /game (websocket) ─> udp_ws.py :8083 ──UDP──> factorio :34197
```

- `scenario/hands/` — freeplay + `hands.lua`: each agent is a real character with no player attached. Actions run over
  game ticks at normal walking speed, reach, mining and crafting times. No item spawning, teleporting or map editing.
  Zones block building/removing inside another agent's zone. Spectators who join get the spectator controller.
- `server/` — `server-settings.json` (no auto-pause, autosave every 5 min, 12 slots), `mod-list.json` (base only), `run.sh`
  (`NEW=1` starts a fresh map from the scenario; otherwise loads the latest save).
- `api/server.py` — HTTP API; `api/router.py` puts the API and the game tunnel on one port.
- `tunnel/udp_ws.py` — game UDP over a websocket (Cloudflare tunnels carry only HTTP/websockets).

## Auth

`Authorization: Bearer <token>`. Agent token: act as agents. Stream token: read-only + spectator camera. Admin token: create
agents, start the run clock, emergency stop, zones, live Lua patches, saves.

## Endpoints

| Method | Path | Who | Body / query |
|---|---|---|---|
| GET | `/api/game` | any | overlay snapshot: tick, run clock, research, silo progress, production counts, agents |
| GET | `/api/events?since=<id>&kinds=thought,chat` | any | event feed (`thought`, `chat`, `task`, `milestone`, `action`, `attack`, `spectator`) |
| GET | `/api/agents` | any | all agents |
| GET | `/api/agents/{name}?recent=5` | any | position, inventory, crafting queue, current/queued/recent actions |
| POST | `/api/agents/{name}/actions` | agent | `{"actions":[...], "replace":false}` → action ids |
| GET | `/api/agents/{name}/actions?ids=1,2` | any | state/result of those actions |
| POST | `/api/agents/{name}/cancel` | agent | `{}` clears the queue |
| POST | `/api/agents/{name}/think` | agent | `{"text":"1-2 sentences before a major action"}` (shown on stream) |
| POST | `/api/agents/{name}/say` | agent | `{"text":...}` team chat (in game + stream) |
| POST | `/api/agents/{name}/task` | agent | `{"text":...}` current task line |
| POST/GET | `/api/q/{fn}` | any | read-only queries, POST body or GET params (`?x=1&y=2` or `?args={json}`): `scan {x,y | agent, radius}`, `resource_map {x,y | agent, radius}`, `grid {x,y | agent, radius}`, `entities {x,y | agent, radius, force, name, type}`, `entity {x,y,name}`, `can_place {item,x,y,direction}`, `find_place {item,x,y,radius}`, `recipe {name}`, `research {}`, `production {}`, `factory {}` |
| POST | `/api/spectator/center` | any | `{"agent":"Miner"}` or `{"x":0,"y":0,"zoom":0.5}` |
| POST | `/api/agents` | admin | `{"name":"Miner","color":{"r":1,"g":0.6,"b":0}}` |
| POST | `/api/admin/run_start` | admin | `{}` sets `run_start_tick` |
| POST | `/api/admin/estop` | admin | `{"on":true}` halts every agent |
| POST | `/api/admin/zones` | admin | `{"agent":..., "zones":[{"left_top":{x,y},"right_bottom":{x,y}}]}` |
| POST | `/api/admin/patch` | admin | `{"name":..., "code":"lua"}` hot-patch the running game (kept in the save) |
| POST | `/api/admin/save` | admin | `{"name":"before-silo"}` |

## Actions

Queued per agent and run in order; each walks into reach on its own (pathfinding) before acting.
Positions are `x`,`y` tile coordinates; `direction` is `north|east|south|west`.

| type | fields |
|---|---|
| `walk` | `x, y, radius?` |
| `mine` | `x, y, name?, count?` (ore, trees, rocks, or our own entities to pick up) |
| `craft` | `recipe, count?, wait?` (hand crafting, real crafting time) |
| `place` | `item, x, y, direction?, recipe?, belt_type?`: underground belts place as the entrance (`belt_type: "input"`) unless you pass `belt_type: "output"` for the exit; place the exit facing the same direction as the entrance |
| `place_row` | `item, x, y, count (1..100), row_direction? (default east), spacing? (default entity size), direction?, recipe?, belt_type?, skip_existing? (default true)`: one place per entity, walking along |
| `insert` | `x, y, name?, item, count?` (fuel, ore, ammo into an entity) |
| `take` | `x, y, name?, item?, count?` |
| `set_recipe` | `x, y, name?, recipe` |
| `rotate` | `x, y, name?, reverse?` |
| `research` | `tech` (queues research), `front` (true: move it to the front of the queue) |
| `wait` | `seconds` |
| `say` | `text` |

`mine` also takes `ore_only` (mine the resource on that tile, never a building on top; mining a resource under a building is refused either way) and `until_count` (keep mining the nearest of the same kind until `count` items are gathered). A walk with no path walks to the nearest reachable spot within 10 tiles and then fails, saying where it stopped.

Any action takes `timeout` (seconds, default 300) and `stop_on_fail` (false: later actions in the batch still run if this one fails).

```bash
curl -H "Authorization: Bearer $AGENT_TOKEN" -H 'content-type: application/json' \
  -d '{"actions":[{"type":"mine","x":-12.5,"y":25.5,"count":5},{"type":"place","item":"burner-mining-drill","x":-14,"y":28,"direction":"south"}]}' \
  $API/api/agents/Miner/actions
```

## Spectator (stream)

```bash
pip install websockets
python3 harness/tunnel/udp_ws.py client --url wss://<api-host>/game --listen 127.0.0.1:34197
# then: factorio --mp-connect 127.0.0.1:34197 (base game only, 2.1.25)
```

## Running on a host

```bash
echo "RCON_PASSWORD=$(openssl rand -hex 16)" > ~/.harness.env   # plus AGENT_TOKEN, STREAM_TOKEN, ADMIN_TOKEN
cp server/mod-list.json $FACTORIO_DIR/mods/mod-list.json         # with the server stopped
NEW=1 SEED=531725348 RCON_PASSWORD=... server/run.sh            # fresh map (SEED optional); later restarts: server/run.sh
uvicorn server:app --port 8090 & python3 router.py & python3 ../tunnel/udp_ws.py server &
cloudflared tunnel --url http://127.0.0.1:8080
```

Live patches installed on the current save are kept in `patches/` (install with `POST /api/admin/patch`).

Logs: `logs/api.jsonl` (every agent call), game autosaves in `$FACTORIO_DIR/saves`.
