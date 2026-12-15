-- Spectator camera grid: one camera per agent tiled over the spectator's window.
local H = HANDS
local ORDER = { "Foreman", "Miner", "Builder", "Researcher", "Logistics", "Defense" }
local COLOR = { Foreman = "#ffd166", Miner = "#ff9f1c", Builder = "#4ea8de", Researcher = "#b388eb",
  Logistics = "#52b788", Defense = "#ef476f" }
local GAP, CAP = 2, 22

local function remove(p)
  local f = p.gui.screen.hands_grid
  if f then f.destroy() end
  p.game_view_settings.show_minimap = true
  p.game_view_settings.show_research_info = true
end

local function build(p)
  remove(p)
  local res, sc = p.display_resolution, p.display_scale
  local tw, th = math.floor(res.width / 3), math.floor(res.height / 2)
  local f = p.gui.screen.add { type = "flow", name = "hands_grid", direction = "vertical" }
  f.location = { 0, 0 }
  f.style.vertical_spacing = GAP
  local w = math.floor((tw - GAP) / sc)
  local i = 0
  for row = 1, 2 do
    local r = f.add { type = "flow", direction = "horizontal" }
    r.style.horizontal_spacing = GAP
    for col = 1, 3 do
      i = i + 1
      local t = r.add { type = "flow", name = ORDER[i], direction = "vertical" }
      t.style.vertical_spacing = 0
      local cap = t.add { type = "label", name = "cap" }
      cap.style.font = "default-bold"
      cap.style.width = w
      cap.style.height = CAP
      cap.style.left_padding = 4
      local cam = t.add { type = "camera", name = "cam", position = { 0, 0 }, surface_index = 1, zoom = 0.6 }
      cam.style.width = w
      cam.style.height = math.floor((th - GAP) / sc) - CAP
    end
  end
  p.game_view_settings.show_minimap = false
  p.game_view_settings.show_research_info = false
  f.tags = { w = res.width, h = res.height, s = sc }
end

local function sync(p)
  local f = p.gui.screen.hands_grid
  local res, sc = p.display_resolution, p.display_scale
  if not f or f.tags.w ~= res.width or f.tags.h ~= res.height or f.tags.s ~= sc then build(p); f = p.gui.screen.hands_grid end
  local agents = storage.hands.agents
  for _, r in pairs(f.children) do
    for _, t in pairs(r.children) do
      local a, cam = agents[t.name], t.cam
      local ch = a and a.character
      t.cap.caption = "[color=" .. COLOR[t.name] .. "]" .. t.name .. "[/color]  " .. ((a and a.task) or "")
      if ch and ch.valid then
        if cam.entity ~= ch then cam.entity = ch end
        a.last_cam_pos = { x = ch.position.x, y = ch.position.y }
      elseif a and a.last_cam_pos then
        cam.entity = nil
        cam.position = a.last_cam_pos
      end
    end
  end
end

local function apply_all()
  local mode = storage.hands.spectator_view or "single"
  for _, p in pairs(game.connected_players) do
    if p.controller_type == defines.controllers.spectator then
      if mode == "grid" then sync(p) elseif p.gui.screen.hands_grid then remove(p) end
    end
  end
end

local API = H.api
function API.spectator_view(args)
  if args.mode ~= "grid" and args.mode ~= "single" then error("mode must be grid or single", 0) end
  storage.hands.spectator_view = args.mode
  apply_all()
  local n = 0
  for _, p in pairs(game.connected_players) do
    if p.controller_type == defines.controllers.spectator then n = n + 1 end
  end
  return { mode = args.mode, players = n }
end

local tick_before = H.base_tick_view or H.on_tick or H.default_on_tick
H.base_tick_view = tick_before
H.on_tick = function(e)
  tick_before(e)
  if e.tick % 30 == 23 then
    local ok, err = pcall(apply_all)
    if not ok and H.view_err ~= err then H.view_err = err; H.event("system", "error", "spectator view: " .. tostring(err)) end
  end
end
