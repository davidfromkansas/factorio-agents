-- Fair-play "hands" layer: each agent is a real character with no player attached.
-- Agents queue actions; each action runs over game ticks at normal speed with normal reach.
-- Nothing here spawns items, teleports, or edits the map beyond what a player could do.

local H = {}
_G.HANDS = H

local MAX_EVENTS = 3000
local MAX_DONE = 60
local DIRS = defines.direction

local function S() return storage.hands end

local function dist(a, b)
  local dx, dy = a.x - b.x, a.y - b.y
  return math.sqrt(dx * dx + dy * dy)
end

local function pos(p)
  if not p then return nil end
  return { x = p.x or p[1], y = p.y or p[2] }
end

local function r2(n) return math.floor(n * 100 + 0.5) / 100 end
local function rpos(p) return { x = r2(p.x), y = r2(p.y) } end

local function event(agent, kind, text, data)
  local s = S()
  s.event_seq = s.event_seq + 1
  local e = { id = s.event_seq, tick = game.tick, agent = agent, kind = kind, text = text, data = data }
  s.events[#s.events + 1] = e
  if #s.events > MAX_EVENTS then table.remove(s.events, 1) end
  return e
end
H.event = event

local function color_tag(c)
  return string.format("%.2f,%.2f,%.2f", c.r, c.g, c.b)
end

local function say(agent, text)
  local a = S().agents[agent]
  local c = (a and a.color) or { r = 1, g = 1, b = 1 }
  game.print("[color=" .. color_tag(c) .. "][" .. agent .. "][/color] " .. text, { color = { 1, 1, 1 } })
  event(agent, "chat", text)
end
H.say = say

local function inv_of(a) return a.character.get_main_inventory() end

local function contents(inv)
  local out = {}
  if not inv then return out end
  for _, it in pairs(inv.get_contents()) do
    out[it.name] = (out[it.name] or 0) + it.count
  end
  return out
end

-- zones ------------------------------------------------------------------
local function in_area(p, z) return p.x >= z[1] and p.y >= z[2] and p.x <= z[3] and p.y <= z[4] end

local function zone_owner(p, me)
  for name, zones in pairs(S().zones) do
    if name ~= me then
      for _, z in pairs(zones) do
        if in_area(p, z) then
          local mine = false
          for _, mz in pairs(S().zones[me] or {}) do if in_area(p, mz) then mine = true end end
          if not mine then return name end
        end
      end
    end
  end
  return nil
end

-- agents ------------------------------------------------------------------
local START_ITEMS = {
  ["iron-plate"] = 8, ["wood"] = 1, ["pistol"] = 1, ["firearm-magazine"] = 10,
  ["burner-mining-drill"] = 1, ["stone-furnace"] = 1,
}
local RESPAWN_ITEMS = { ["pistol"] = 1, ["firearm-magazine"] = 10 }

local function spawn_character(a, items)
  local surface = game.surfaces[1]
  local force = game.forces.player
  local spawn = force.get_spawn_position(surface)
  local p = surface.find_non_colliding_position("character", spawn, 30, 0.5) or spawn
  local c = surface.create_entity { name = "character", position = p, force = force }
  c.color = a.color
  for name, count in pairs(items) do c.insert { name = name, count = count } end
  a.character = c
  a.label = rendering.draw_text {
    text = a.name, surface = surface, target = { entity = c, offset = { 0, -2.6 } },
    color = a.color, scale = 1.4, alignment = "center", use_rich_text = false,
  }
  return c
end

function H.create_agent(name, color)
  local s = S()
  local a = s.agents[name]
  if a and a.character and a.character.valid then return a end
  if not a then
    a = { name = name, color = color or { r = 1, g = 1, b = 1 }, queue = {}, done = {}, task = "",
          next_id = 1, dead_until = nil }
    s.agents[name] = a
    s.agent_order[#s.agent_order + 1] = name
    spawn_character(a, START_ITEMS)
    event(name, "milestone", name .. " joined the map")
  else
    spawn_character(a, RESPAWN_ITEMS)
  end
  return a
end

local function get_agent(name)
  local a = S().agents[name]
  if not a then error("unknown agent " .. tostring(name)) end
  return a
end

-- navigation --------------------------------------------------------------
local function dir_to(dx, dy)
  local t = 0.2
  local h = (dx > t and 1) or (dx < -t and -1) or 0
  local v = (dy > t and 1) or (dy < -t and -1) or 0
  if h == 0 and v == 0 then return nil end
  if v == -1 and h == 0 then return DIRS.north end
  if v == -1 and h == 1 then return DIRS.northeast end
  if v == 0 and h == 1 then return DIRS.east end
  if v == 1 and h == 1 then return DIRS.southeast end
  if v == 1 and h == 0 then return DIRS.south end
  if v == 1 and h == -1 then return DIRS.southwest end
  if v == 0 and h == -1 then return DIRS.west end
  return DIRS.northwest
end

local function stop_walking(c)
  c.walking_state = { walking = false, direction = DIRS.north }
end

local function request_path(a, nav)
  local c = a.character
  local proto = c.prototype
  local bb = proto.collision_box
  local pad = 0.15
  nav.req = c.surface.request_path {
    bounding_box = { { bb.left_top.x - pad, bb.left_top.y - pad }, { bb.right_bottom.x + pad, bb.right_bottom.y + pad } },
    collision_mask = proto.collision_mask,
    start = c.position,
    goal = nav.goal,
    force = c.force,
    radius = nav.radius,
    entity_to_ignore = c,
    can_open_gates = true,
    path_resolution_modifier = 0,
    pathfind_flags = { cache = false, prefer_straight_paths = false, low_priority = false },
  }
  S().path_requests[nav.req] = { agent = a.name }
  nav.path = nil
  nav.idx = 1
  nav.waiting = true
end

-- returns "arrived" | "walking" | "failed", err
local function nav_tick(a, nav)
  local c = a.character
  local p = c.position
  if dist(p, nav.goal) <= nav.radius + 0.05 then
    stop_walking(c)
    return "arrived"
  end
  if not nav.path and not nav.waiting then
    if dist(p, nav.goal) <= nav.radius + 2.5 then
      nav.path = { { position = nav.goal } }
      nav.idx = 1
    else
      request_path(a, nav)
    end
  end
  if nav.waiting then
    local res = S().path_results[nav.req]
    if not res then return "walking" end
    S().path_results[nav.req] = nil
    nav.waiting = false
    if res.retry then
      nav.retry_at = game.tick + 30
      nav.path = nil
      return "walking"
    end
    if not res.path then
      nav.fails = (nav.fails or 0) + 1
      if nav.fails >= 3 then return "failed", "no path to " .. serpent.line(rpos(nav.goal)) end
      nav.path = nil
      return "walking"
    end
    nav.path = res.path
    nav.idx = 1
  end
  if nav.retry_at then
    if game.tick < nav.retry_at then return "walking" end
    nav.retry_at = nil
    return "walking"
  end
  if not nav.path then return "walking" end
  local wp = nav.path[nav.idx]
  while wp do
    local d = dir_to(wp.position.x - p.x, wp.position.y - p.y)
    if d then break end
    nav.idx = nav.idx + 1
    wp = nav.path[nav.idx]
  end
  if not wp then
    -- end of path but not within radius: walk straight at goal
    local d = dir_to(nav.goal.x - p.x, nav.goal.y - p.y)
    if not d then stop_walking(c); return "arrived" end
    c.walking_state = { walking = true, direction = d }
  else
    local d = dir_to(wp.position.x - p.x, wp.position.y - p.y)
    c.walking_state = { walking = true, direction = d }
  end
  -- stuck detection
  if nav.last_pos and dist(nav.last_pos, p) < 0.01 then
    nav.stuck = (nav.stuck or 0) + 1
    if nav.stuck > 45 then
      nav.stuck = 0
      nav.repaths = (nav.repaths or 0) + 1
      if nav.repaths > 5 then stop_walking(c); return "failed", "stuck at " .. serpent.line(rpos(p)) end
      nav.path = nil
    end
  else
    nav.stuck = 0
  end
  nav.last_pos = { x = p.x, y = p.y }
  return "walking"
end

-- go within `reach` of target; returns true when there
local function ensure_near(a, act, target, reach)
  if dist(a.character.position, target) <= reach then
    if act.nav then stop_walking(a.character); act.nav = nil end
    return true
  end
  if not act.nav then act.nav = { goal = target, radius = math.max(0.5, reach - 0.6) } end
  local st, err = nav_tick(a, act.nav)
  if st == "failed" then error(err) end
  if st == "arrived" then act.nav = nil; return dist(a.character.position, target) <= reach end
  return false
end

-- entity lookup -----------------------------------------------------------
local function find_entity(surface, p, name, opts)
  opts = opts or {}
  local filter = { position = p, radius = opts.radius or 0.8 }
  if name then filter.name = name end
  if opts.type then filter.type = opts.type end
  if opts.force then filter.force = opts.force end
  local best, bd
  for _, e in pairs(surface.find_entities_filtered(filter)) do
    if e.valid and e.type ~= "character" and (not opts.minable or e.minable) then
      local d = dist(e.position, p)
      if not bd or d < bd then best, bd = e, d end
    end
  end
  return best
end

local function entity_at(a, act, opts)
  opts = opts or {}
  local p = pos(act)
  local e = find_entity(a.character.surface, p, act.name, opts)
  if not e then
    -- also accept entities whose bounding box covers the point
    for _, cand in pairs(a.character.surface.find_entities_filtered { area = { { p.x - 0.01, p.y - 0.01 }, { p.x + 0.01, p.y + 0.01 } }, name = act.name }) do
      if cand.type ~= "character" and (not opts.force or cand.force.name == opts.force) then e = cand break end
    end
  end
  if not e then error("no " .. (act.name or "entity") .. " at " .. serpent.line(rpos(p))) end
  return e
end

-- actions -----------------------------------------------------------------
local A = {}
H.actions = A

A.walk = function(a, act)
  if not act.nav then act.nav = { goal = pos(act), radius = act.radius or 0.5 } end
  local st, err = nav_tick(a, act.nav)
  if st == "failed" then error(err) end
  if st == "arrived" then return { position = rpos(a.character.position) } end
end

A.wait = function(a, act)
  act.until_tick = act.until_tick or (game.tick + math.floor((act.seconds or 1) * 60))
  if game.tick >= act.until_tick then return {} end
end

A.say = function(a, act)
  say(a.name, tostring(act.text or ""))
  return {}
end

local function product_of(e)
  local mp = e.prototype.mineable_properties
  if mp and mp.products and mp.products[1] then return mp.products[1].name end
end

A.mine = function(a, act)
  local c = a.character
  if not act.target then
    local e = entity_at(a, act, { minable = true })
    if e.type ~= "resource" and e.type ~= "tree" and e.type ~= "simple-entity" and e.type ~= "fish" then
      if e.force ~= c.force then error("cannot mine " .. e.name .. ": not ours") end
      local owner = zone_owner(e.position, a.name)
      if owner then error("cannot remove " .. e.name .. ": inside " .. owner .. "'s zone") end
    end
    act.target = e
    act.target_pos = { x = e.position.x, y = e.position.y }
    act.kind = e.type
    act.product = product_of(e)
    act.start = act.product and inv_of(a).get_item_count(act.product) or 0
    act.count = act.count or 1
    act.started_mining = nil
  end
  local e = act.target
  if not e.valid then
    c.mining_state = { mining = false }
    return { mined = act.kind, items = act.product and (inv_of(a).get_item_count(act.product) - act.start) or nil }
  end
  local reach = (act.kind == "resource") and (c.resource_reach_distance - 0.3) or (c.reach_distance - 0.5)
  if not ensure_near(a, act, act.target_pos, reach) then return end
  if act.product then
    local got = inv_of(a).get_item_count(act.product) - act.start
    if act.kind == "resource" and got >= act.count then
      c.mining_state = { mining = false }
      return { mined = e.name, items = got, remaining = e.amount }
    end
    if not inv_of(a).can_insert { name = act.product, count = 1 } then
      c.mining_state = { mining = false }
      error("inventory full (" .. act.product .. "), mined " .. got)
    end
  end
  c.update_selected_entity(act.target_pos)
  c.mining_state = { mining = true, position = act.target_pos }
end

A.craft = function(a, act)
  local c = a.character
  local recipe = act.recipe or act.name
  if not prototypes.recipe[recipe] then error("unknown recipe " .. tostring(recipe)) end
  local r = c.force.recipes[recipe]
  if not r.enabled then error("recipe " .. recipe .. " not unlocked") end
  if not act.queued then
    local count = act.count or 1
    local can = c.get_craftable_count(recipe)
    if can < 1 then error("missing ingredients for " .. recipe) end
    local n = c.begin_crafting { recipe = recipe, count = math.min(count, can), silent = true }
    if n < 1 then error("could not start crafting " .. recipe) end
    act.queued = n
    if not act.wait then return { queued = n, requested = count } end
  end
  if c.crafting_queue_size == 0 then return { crafted = act.queued } end
end

local function item_place_result(item)
  local ip = prototypes.item[item]
  if not ip then error("unknown item " .. tostring(item)) end
  if not ip.place_result then error(item .. " cannot be placed") end
  return ip.place_result.name, ip.place_result
end

local function parse_dir(d)
  if d == nil then return DIRS.north end
  if type(d) == "number" then return d end
  local v = DIRS[d]
  if v == nil then error("bad direction " .. tostring(d)) end
  return v
end

A.place = function(a, act)
  local c = a.character
  local item = act.item or act.name
  local ename, eproto = item_place_result(item)
  local p = pos(act)
  if inv_of(a).get_item_count(item) < 1 then error("no " .. item .. " in inventory") end
  local owner = zone_owner(p, a.name)
  if owner then error("cannot build at " .. serpent.line(rpos(p)) .. ": " .. owner .. "'s zone") end
  if not ensure_near(a, act, p, c.build_distance - 1) then return end
  local dir = parse_dir(act.direction)
  local surface = c.surface
  local args = { name = ename, position = p, direction = dir, force = c.force, build_check_type = defines.build_check_type.manual }
  if not surface.can_place_entity(args) then
    -- maybe our own character is in the way: step aside
    local bb = eproto.collision_box
    local half = math.max(bb.right_bottom.x - bb.left_top.x, bb.right_bottom.y - bb.left_top.y) / 2
    local cp = c.position
    if math.abs(cp.x - p.x) < half + 0.6 and math.abs(cp.y - p.y) < half + 0.6 and not act.stepped then
      act.stepped = true
      act.nav = { goal = { x = p.x, y = p.y + half + 1.6 }, radius = 0.4 }
    end
    if act.nav then
      local st = nav_tick(a, act.nav)
      if st == "walking" then return end
      act.nav = nil
      if surface.can_place_entity(args) then goto ok end
    end
    error("cannot place " .. ename .. " at " .. serpent.line(rpos(p)) .. " (blocked or invalid)")
  end
  ::ok::
  local create = { name = ename, position = p, direction = dir, force = c.force, raise_built = true,
                   create_build_effect_smoke = false, character = c }
  if eproto.type == "underground-belt" then create.type = act.belt_type or "input" end
  local e = surface.create_entity(create)
  if not e then error("create_entity failed for " .. ename) end
  c.remove_item { name = item, count = 1 }
  if act.recipe and e.type == "assembling-machine" then e.set_recipe(act.recipe) end
  return { placed = ename, position = rpos(e.position), direction = e.direction }
end

local function reach_entity(a, act, e)
  if a.character.can_reach_entity(e) then
    if act.nav then stop_walking(a.character); act.nav = nil end
    return true
  end
  return ensure_near(a, act, e.position, a.character.reach_distance - 1.5)
end

A.insert = function(a, act)
  local c = a.character
  local e = act.entity_ref
  if not e then
    e = entity_at(a, act, { force = c.force.name })
    act.entity_ref = e
  end
  if not e.valid then error("target gone") end
  if not reach_entity(a, act, e) then return end
  local have = inv_of(a).get_item_count(act.item)
  if have < 1 then error("no " .. act.item .. " in inventory") end
  local want = math.min(act.count or have, have)
  local moved = e.insert { name = act.item, count = want }
  if moved > 0 then c.remove_item { name = act.item, count = moved } end
  if moved == 0 then error(e.name .. " does not accept " .. act.item) end
  return { inserted = moved, into = e.name }
end

local function entity_inventories(e)
  local out = {}
  for i = 1, e.get_max_inventory_index() do
    local inv = e.get_inventory(i)
    if inv and #inv > 0 then out[#out + 1] = { idx = i, inv = inv } end
  end
  return out
end

A.take = function(a, act)
  local c = a.character
  local e = act.entity_ref
  if not e then
    e = entity_at(a, act, { force = c.force.name })
    act.entity_ref = e
  end
  if not e.valid then error("target gone") end
  if not reach_entity(a, act, e) then return end
  local taken = {}
  local invs
  if act.item then invs = entity_inventories(e) else
    local out = e.get_output_inventory()
    invs = out and { { inv = out } } or entity_inventories(e)
  end
  local left = act.count or math.huge
  for _, rec in pairs(invs) do
    local inv = rec.inv
    for _, it in pairs(inv.get_contents()) do
      if left <= 0 then break end
      if not act.item or it.name == act.item then
        local n = math.min(it.count, left)
        local ins = c.insert { name = it.name, count = n, quality = it.quality }
        if ins > 0 then
          inv.remove { name = it.name, count = ins, quality = it.quality }
          taken[it.name] = (taken[it.name] or 0) + ins
          left = left - ins
        end
      end
    end
  end
  return { taken = taken, from = e.name }
end

A.set_recipe = function(a, act)
  local c = a.character
  local e = act.entity_ref
  if not e then
    e = entity_at(a, act, { force = c.force.name })
    act.entity_ref = e
  end
  if not reach_entity(a, act, e) then return end
  if e.type ~= "assembling-machine" then error(e.name .. " has no recipe") end
  local r = act.recipe
  if r and not c.force.recipes[r].enabled then error("recipe " .. r .. " not unlocked") end
  local returned = e.set_recipe(r)
  for _, it in pairs(returned or {}) do
    local n = c.insert { name = it.name, count = it.count, quality = it.quality }
    if n < it.count then
      c.surface.spill_item_stack { position = c.position, allow_belts = false,
                                   stack = { name = it.name, count = it.count - n, quality = it.quality } }
    end
  end
  return { recipe = r, entity = e.name }
end

A.rotate = function(a, act)
  local c = a.character
  local e = act.entity_ref or entity_at(a, act, { force = c.force.name })
  act.entity_ref = e
  if not reach_entity(a, act, e) then return end
  local owner = zone_owner(e.position, a.name)
  if owner then error("inside " .. owner .. "'s zone") end
  if not e.rotate { reverse = act.reverse or false } then error("cannot rotate " .. e.name) end
  return { direction = e.direction }
end

A.research = function(a, act)
  local f = a.character.force
  local t = f.technologies[act.tech or act.name]
  if not t then error("unknown technology " .. tostring(act.tech)) end
  if t.researched then error(t.name .. " already researched") end
  if not f.add_research(t) then error("could not queue " .. t.name .. " (prerequisites missing?)") end
  event(a.name, "task", "queued research " .. t.name)
  return { queued = t.name }
end

-- engine ------------------------------------------------------------------
local function finish(a, act, ok, result)
  act.state = ok and "done" or "failed"
  act.finished_tick = game.tick
  if ok then act.result = result else act.error = result end
  act.nav = nil; act.target = nil; act.entity_ref = nil
  a.current = nil
  a.done[#a.done + 1] = act
  if #a.done > MAX_DONE then table.remove(a.done, 1) end
  if not ok then
    a.character.mining_state = { mining = false }
    stop_walking(a.character)
    event(a.name, "action", act.type .. " failed: " .. tostring(result), { id = act.id })
    if act.stop_on_fail ~= false then
      -- drop the rest of the batch that depended on this action
      local keep = {}
      for _, q in ipairs(a.queue) do
        if q.batch == act.batch then
          q.state = "skipped"; q.error = "earlier action " .. act.id .. " failed"; q.finished_tick = game.tick
          a.done[#a.done + 1] = q
        else keep[#keep + 1] = q end
      end
      a.queue = keep
      while #a.done > MAX_DONE do table.remove(a.done, 1) end
    end
  end
end

local function tick_agent(a)
  local c = a.character
  if not (c and c.valid) then
    if a.dead_until and game.tick >= a.dead_until then
      a.dead_until = nil
      spawn_character(a, RESPAWN_ITEMS)
      event(a.name, "milestone", a.name .. " respawned")
    end
    return
  end
  if S().estop then
    stop_walking(c); c.mining_state = { mining = false }
    return
  end
  if not a.current then
    if #a.queue == 0 then return end
    a.current = table.remove(a.queue, 1)
    a.current.state = "running"
    a.current.started_tick = game.tick
  end
  local act = a.current
  local fn = A[act.type]
  if not fn then finish(a, act, false, "unknown action type " .. tostring(act.type)) return end
  local ok, res = pcall(fn, a, act)
  if not ok then
    local msg = tostring(res):gsub("^.-:%d+: ", "")
    finish(a, act, false, msg)
  elseif res ~= nil then
    finish(a, act, true, res)
  elseif act.timeout and game.tick - act.started_tick > act.timeout * 60 then
    finish(a, act, false, "timed out after " .. act.timeout .. "s")
  end
end

local function on_tick()
  local s = S()
  for _, name in ipairs(s.agent_order) do
    local a = s.agents[name]
    if a then tick_agent(a) end
  end
end

local function on_path(e)
  local s = S()
  local r = s.path_requests[e.id]
  if not r then return end
  s.path_requests[e.id] = nil
  local res = { retry = e.try_again_later }
  if e.path then
    local path = {}
    for i, w in ipairs(e.path) do path[i] = { position = { x = w.position.x, y = w.position.y } } end
    res.path = path
  end
  s.path_results[e.id] = res
end

-- queries -----------------------------------------------------------------
local function action_view(act)
  return { id = act.id, type = act.type, state = act.state, result = act.result, error = act.error,
           started_tick = act.started_tick, finished_tick = act.finished_tick }
end

local function agent_view(a, full)
  local c = a.character
  local v = { name = a.name, task = a.task, alive = c and c.valid or false, queue_length = #a.queue,
              zones = S().zones[a.name] }
  if a.current then v.current = action_view(a.current) end
  if c and c.valid then
    v.position = rpos(c.position)
    v.health = c.health
    v.crafting_queue = {}
    for _, q in pairs(c.crafting_queue or {}) do v.crafting_queue[#v.crafting_queue + 1] = { recipe = q.recipe, count = q.count } end
    if full then
      v.inventory = contents(inv_of(a))
      v.reach = { build = c.build_distance, entity = c.reach_distance, resource = c.resource_reach_distance }
      local guns = c.get_inventory(defines.inventory.character_guns)
      local ammo = c.get_inventory(defines.inventory.character_ammo)
      v.guns = contents(guns); v.ammo = contents(ammo)
    end
  else
    v.respawn_in_ticks = a.dead_until and (a.dead_until - game.tick) or nil
  end
  return v
end

local API = {}
H.api = API

function API.ping() return { tick = game.tick, estop = S().estop } end

function API.create_agent(args)
  local a = H.create_agent(args.name, args.color)
  return agent_view(a, true)
end

function API.agents()
  local out = {}
  for _, name in ipairs(S().agent_order) do out[#out + 1] = agent_view(S().agents[name], false) end
  return { tick = game.tick, agents = out }
end

function API.status(args)
  local a = get_agent(args.agent)
  local v = agent_view(a, true)
  v.tick = game.tick
  v.recent = {}
  local n = args.recent or 8
  for i = math.max(1, #a.done - n + 1), #a.done do v.recent[#v.recent + 1] = action_view(a.done[i]) end
  v.queued = {}
  for i, q in ipairs(a.queue) do if i <= 20 then v.queued[#v.queued + 1] = { id = q.id, type = q.type } end end
  return v
end

-- per-action engine state; never taken from callers
local INTERNAL = {}
for _, k in ipairs { "id", "batch", "state", "result", "error", "started_tick", "finished_tick", "target", "target_pos",
                     "kind", "product", "start", "started_mining", "entity_ref", "nav", "close_nav", "queued", "stepped",
                     "until_tick", "progress_tick", "last_n", "last_hp" } do INTERNAL[k] = true end
H.INTERNAL = INTERNAL

function API.enqueue(args)
  local a = get_agent(args.agent)
  for _, spec in ipairs(args.actions) do
    if not A[spec.type] then error("unknown action type " .. tostring(spec.type)) end
  end
  if args.replace then
    a.queue = {}
    if a.current then finish(a, a.current, false, "cancelled") end
  end
  local ids = {}
  local batch = a.next_id
  for _, spec in ipairs(args.actions) do
    local act = {}
    for k, v in pairs(spec) do if not INTERNAL[k] then act[k] = v end end
    act.id = a.next_id
    act.batch = batch
    a.next_id = a.next_id + 1
    act.state = "queued"
    act.timeout = act.timeout or 300
    a.queue[#a.queue + 1] = act
    ids[#ids + 1] = act.id
  end
  return { ids = ids, tick = game.tick }
end

function API.actions(args)
  local a = get_agent(args.agent)
  local want = {}
  for _, id in ipairs(args.ids or {}) do want[id] = true end
  local out = {}
  for _, act in ipairs(a.done) do if want[act.id] then out[#out + 1] = action_view(act) end end
  if a.current and want[a.current.id] then out[#out + 1] = action_view(a.current) end
  for _, act in ipairs(a.queue) do if want[act.id] then out[#out + 1] = action_view(act) end end
  return { tick = game.tick, actions = out, busy = (a.current ~= nil) or #a.queue > 0 }
end

function API.cancel(args)
  local a = get_agent(args.agent)
  local n = #a.queue
  a.queue = {}
  if a.current then finish(a, a.current, false, "cancelled"); n = n + 1 end
  if a.character and a.character.valid then stop_walking(a.character); a.character.mining_state = { mining = false } end
  return { cancelled = n }
end

function API.set_task(args)
  local a = get_agent(args.agent)
  a.task = args.text or ""
  event(a.name, "task", a.task)
  return { ok = true }
end

function API.say(args)
  get_agent(args.agent)
  say(args.agent, args.text)
  return { ok = true }
end

function API.think(args)
  if not S().agents[args.agent] then error("unknown agent " .. tostring(args.agent)) end
  local text = tostring(args.text or ""):sub(1, 400)
  event(args.agent, "thought", text)
  return { ok = true }
end

function API.events(args)
  local since = args.since or 0
  local out = {}
  for _, e in ipairs(S().events) do if e.id > since then out[#out + 1] = e end end
  return { events = out, last = S().event_seq }
end

function API.estop(args)
  S().estop = args.on and true or false
  event("system", "milestone", S().estop and "EMERGENCY STOP: all agents halted" or "Emergency stop released")
  game.print(S().estop and "[color=red]EMERGENCY STOP: all agents halted[/color]" or "[color=green]Agents resumed[/color]")
  return { estop = S().estop }
end

local function norm_zone(z)
  if z.left_top then return { z.left_top.x, z.left_top.y, z.right_bottom.x, z.right_bottom.y } end
  if z[1] and z[2] and z[3] and z[4] then return { z[1], z[2], z[3], z[4] } end
  error("zone must be {left_top={x,y}, right_bottom={x,y}} or {x1,y1,x2,y2}")
end
H.norm_zone = norm_zone

function API.set_zones(args)
  get_agent(args.agent)
  local zs = {}
  for i, z in ipairs(args.zones or {}) do zs[i] = norm_zone(z) end
  S().zones[args.agent] = zs
  event(args.agent, "task", "zone assigned: " .. serpent.line(args.zones))
  return { zones = S().zones }
end

local function summarize_entity(e, detail)
  local v = { name = e.name, position = rpos(e.position), type = e.type }
  if e.supports_direction then v.direction = e.direction end
  if e.status then
    for k, n in pairs(defines.entity_status) do if n == e.status then v.status = k break end end
  end
  if e.type == "assembling-machine" or e.type == "furnace" then
    local r = e.get_recipe()
    if r then v.recipe = r.name end
  end
  if e.type == "resource" then v.amount = e.amount end
  if detail then
    v.inventories = {}
    for i = 1, e.get_max_inventory_index() do
      local inv = e.get_inventory(i)
      if inv and #inv > 0 then
        local cts = contents(inv)
        if next(cts) then v.inventories[tostring(i)] = cts end
      end
    end
    if e.burner then v.fuel = contents(e.burner.inventory) end
    if e.energy then v.energy = e.energy end
    if e.type == "transport-belt" or e.type == "underground-belt" then
      v.belt = {}
      for i = 1, e.get_max_transport_line_index() do v.belt[i] = contents(e.get_transport_line(i)) end
    end
  end
  return v
end

local function area_around(p, r) return { { p.x - r, p.y - r }, { p.x + r, p.y + r } } end

local function center_of(args)
  if args.x then return { x = args.x, y = args.y } end
  if args.agent then
    local a = get_agent(args.agent)
    if a.character and a.character.valid then return a.character.position end
  end
  return game.forces.player.get_spawn_position(game.surfaces[1])
end

-- Nearby summary: resources (patches), buildings, trees/rocks, enemies.
function API.scan(args)
  local surface = game.surfaces[1]
  local c = center_of(args)
  local r = math.min(args.radius or 32, 128)
  local area = area_around(c, r)
  local res = {}
  for _, e in pairs(surface.find_entities_filtered { area = area, type = "resource" }) do
    local t = res[e.name]
    if not t then t = { tiles = 0, amount = 0, min_x = e.position.x, min_y = e.position.y, max_x = e.position.x, max_y = e.position.y }; res[e.name] = t end
    t.tiles = t.tiles + 1; t.amount = t.amount + e.amount
    t.min_x = math.min(t.min_x, e.position.x); t.min_y = math.min(t.min_y, e.position.y)
    t.max_x = math.max(t.max_x, e.position.x); t.max_y = math.max(t.max_y, e.position.y)
    local d = dist(e.position, c)
    if not t.nearest_d or d < t.nearest_d then t.nearest_d = d; t.nearest = rpos(e.position) end
  end
  for _, t in pairs(res) do t.nearest_d = r2(t.nearest_d) end
  local function nearest_of(filter, n)
    filter.area = area
    local list = surface.find_entities_filtered(filter)
    table.sort(list, function(x, y) return dist(x.position, c) < dist(y.position, c) end)
    local out = {}
    for i = 1, math.min(n, #list) do out[i] = { name = list[i].name, position = rpos(list[i].position) } end
    return out, #list
  end
  local trees, ntrees = nearest_of({ type = "tree" }, args.n or 5)
  local rocks, nrocks = nearest_of({ type = "simple-entity" }, args.n or 5)
  local buildings = {}
  local nb = 0
  for _, e in pairs(surface.find_entities_filtered { area = area, force = "player" }) do
    if e.type ~= "character" then
      nb = nb + 1
      if nb <= (args.max_buildings or 150) then buildings[#buildings + 1] = summarize_entity(e, false) end
    end
  end
  local enemies = {}
  for _, e in pairs(surface.find_entities_filtered { area = area, force = "enemy" }) do
    enemies[e.name] = (enemies[e.name] or 0) + 1
  end
  local water = surface.count_tiles_filtered { area = area, name = { "water", "deepwater", "water-green", "deepwater-green", "water-shallow", "water-mud" } }
  local nearest_water
  if water > 0 then
    local tiles = surface.find_tiles_filtered { area = area, name = { "water", "deepwater", "water-shallow", "water-mud" }, limit = 2000 }
    local bd
    for _, t in pairs(tiles) do local d = dist(t.position, c) if not bd or d < bd then bd = d; nearest_water = rpos(t.position) end end
  end
  return { center = rpos(c), radius = r, resources = res, trees = { count = ntrees, nearest = trees },
           rocks = { count = nrocks, nearest = rocks }, buildings = buildings, building_count = nb,
           enemies = enemies, water_tiles = water, nearest_water = nearest_water }
end

-- Coarse resource map over a large radius, aggregated per 8x8 cell.
function API.resource_map(args)
  local surface = game.surfaces[1]
  local c = center_of(args)
  local r = math.min(args.radius or 150, 400)
  local cells = {}
  for _, e in pairs(surface.find_entities_filtered { area = area_around(c, r), type = "resource" }) do
    local cx, cy = math.floor(e.position.x / 8), math.floor(e.position.y / 8)
    local key = e.name .. ":" .. cx .. ":" .. cy
    local t = cells[key]
    if not t then t = { name = e.name, cx = cx, cy = cy, amount = 0, tiles = 0 }; cells[key] = t end
    t.amount = t.amount + e.amount; t.tiles = t.tiles + 1
  end
  local out = {}
  for _, t in pairs(cells) do out[#out + 1] = t end
  local nests = {}
  for _, e in pairs(surface.find_entities_filtered { area = area_around(c, r), type = { "unit-spawner", "turret" }, force = "enemy" }) do
    nests[#nests + 1] = { name = e.name, position = rpos(e.position) }
  end
  return { center = rpos(c), radius = r, cell_size = 8, cells = out, enemy_structures = nests }
end

-- Tile grid for spatial reasoning. One char per tile.
function API.grid(args)
  local surface = game.surfaces[1]
  local c = center_of(args)
  local r = math.min(args.radius or 15, 40)
  local x0, y0 = math.floor(c.x) - r, math.floor(c.y) - r
  local w = 2 * r + 1
  local rows = {}
  for j = 1, w do local row = {} for i = 1, w do row[i] = "." end rows[j] = row end
  local function put(x, y, ch)
    local i, j = math.floor(x) - x0 + 1, math.floor(y) - y0 + 1
    if i >= 1 and j >= 1 and i <= w and j <= w then rows[j][i] = ch end
  end
  for _, t in pairs(surface.find_tiles_filtered { area = { { x0, y0 }, { x0 + w, y0 + w } }, collision_mask = "water_tile" }) do
    put(t.position.x, t.position.y, "~")
  end
  local legend = {}
  local RES = { ["iron-ore"] = "i", ["copper-ore"] = "c", coal = "k", stone = "s", ["uranium-ore"] = "u", ["crude-oil"] = "o" }
  for _, e in pairs(surface.find_entities_filtered { area = { { x0, y0 }, { x0 + w, y0 + w } } }) do
    local ch
    if e.type == "resource" then ch = RES[e.name] or "r"
    elseif e.type == "tree" then ch = "T"
    elseif e.type == "simple-entity" then ch = "R"
    elseif e.type == "cliff" then ch = "#"
    elseif e.type == "character" then ch = "@"
    elseif e.force.name == "enemy" then ch = "E"
    else
      ch = nil
      local bb = e.bounding_box
      local key = e.name
      if not legend[key] then
        local n = 0 for _ in pairs(legend) do n = n + 1 end
        local syms = "ABCDFGHJLMNPQSUVWXYZabdefghjlmnpqtvwxyz0123456789"
        legend[key] = syms:sub(n % #syms + 1, n % #syms + 1)
      end
      for x = math.floor(bb.left_top.x + 0.01), math.ceil(bb.right_bottom.x - 0.01) - 1 do
        for y = math.floor(bb.left_top.y + 0.01), math.ceil(bb.right_bottom.y - 0.01) - 1 do
          put(x, y, legend[key])
        end
      end
    end
    if ch then
      local i, j = math.floor(e.position.x) - x0 + 1, math.floor(e.position.y) - y0 + 1
      if i >= 1 and j >= 1 and i <= w and j <= w then
        local cur = rows[j][i]
        if ch == "@" or cur == "." or cur == "~" or (ch ~= "i" and ch ~= "c" and ch ~= "k" and ch ~= "s" and ch ~= "u") then
          if not (ch == "T" or ch == "R") or cur == "." or cur:match("[ickus]") then rows[j][i] = ch end
        end
      end
    end
  end
  local lines = {}
  for j = 1, w do lines[j] = table.concat(rows[j]) end
  local inv = {}
  for k, v in pairs(legend) do inv[v] = k end
  return { top_left = { x = x0, y = y0 }, width = w, rows = lines, legend = inv,
           key = { ["."] = "empty", ["~"] = "water", T = "tree", R = "rock", ["#"] = "cliff", ["@"] = "character", E = "enemy",
                   i = "iron-ore", c = "copper-ore", k = "coal", s = "stone", u = "uranium-ore", o = "crude-oil" } }
end

function API.entity(args)
  local surface = game.surfaces[1]
  local e = find_entity(surface, { x = args.x, y = args.y }, args.name, { radius = args.radius or 0.8 })
  if not e then return { found = false } end
  local v = summarize_entity(e, true)
  v.found = true
  return v
end

function API.entities(args)
  local surface = game.surfaces[1]
  local c = center_of(args)
  local r = math.min(args.radius or 20, 200)
  local filter = { area = area_around(c, r), force = args.force or "player" }
  if args.name then filter.name = args.name end
  if args.type then filter.type = args.type end
  local out = {}
  for _, e in pairs(surface.find_entities_filtered(filter)) do
    if e.type ~= "character" and #out < (args.limit or 300) then out[#out + 1] = summarize_entity(e, args.detail) end
  end
  return { entities = out }
end

function API.can_place(args)
  local surface = game.surfaces[1]
  local ename = item_place_result(args.item)
  local p = { x = args.x, y = args.y }
  local ok = surface.can_place_entity { name = ename, position = p, direction = parse_dir(args.direction), force = "player",
                                        build_check_type = defines.build_check_type.manual }
  local owner = args.agent and zone_owner(p, args.agent)
  return { can_place = ok and not owner, zone_owner = owner }
end

function API.find_place(args)
  local surface = game.surfaces[1]
  local ename = item_place_result(args.item)
  local p = surface.find_non_colliding_position(ename, { x = args.x, y = args.y }, args.radius or 20, args.precision or 1, true)
  return { position = p and rpos(p) }
end

function API.recipe(args)
  local r = prototypes.recipe[args.name]
  if not r then
    -- find recipes producing the item
    local out = {}
    for name, rp in pairs(prototypes.recipe) do
      for _, p in pairs(rp.products) do if p.name == args.name then out[#out + 1] = name end end
    end
    return { found = false, recipes_producing = out }
  end
  local fr = game.forces.player.recipes[args.name]
  local ing, prod = {}, {}
  for _, i in pairs(r.ingredients) do ing[#ing + 1] = { name = i.name, amount = i.amount, type = i.type } end
  for _, p in pairs(r.products) do prod[#prod + 1] = { name = p.name, amount = p.amount, type = p.type } end
  local cats, hand = r.categories or {}, false
  for _, cat in pairs(cats) do
    if cat == "crafting" or cat == "basic-crafting" or cat == "pressing" then hand = true end
  end
  return { found = true, name = r.name, category = cats[1], categories = cats, energy = r.energy, ingredients = ing,
           products = prod, enabled = fr.enabled, handcraftable = hand }
end

function API.research(args)
  local f = game.forces.player
  local cur = f.current_research
  local q = {}
  for _, t in pairs(f.research_queue or {}) do q[#q + 1] = t.name end
  local available = {}
  if args.available ~= false then
    for name, t in pairs(f.technologies) do
      if t.enabled and not t.researched then
        local ok = true
        for _, p in pairs(t.prerequisites) do if not p.researched then ok = false break end end
        if ok then
          local ings = {}
          for _, i in pairs(t.research_unit_ingredients) do ings[#ings + 1] = i.name end
          available[#available + 1] = { name = name, count = t.research_unit_count, ingredients = ings }
        end
      end
    end
  end
  local done = {}
  if args.researched then for name, t in pairs(f.technologies) do if t.researched then done[#done + 1] = name end end end
  return { current = cur and cur.name, progress = f.research_progress, queue = q, available = available, researched = done,
           rockets_launched = f.rockets_launched }
end

function API.production(args)
  local f = game.forces.player
  local st = f.get_item_production_statistics(game.surfaces[1])
  local fl = f.get_fluid_production_statistics(game.surfaces[1])
  return { tick = game.tick, produced = st.input_counts, consumed = st.output_counts,
           fluids_produced = fl.input_counts, fluids_consumed = fl.output_counts }
end

function API.factory(args)
  -- building counts by name and status
  local surface = game.surfaces[1]
  local out = {}
  for _, e in pairs(surface.find_entities_filtered { force = "player" }) do
    if e.type ~= "character" and e.type ~= "transport-belt" and e.type ~= "pipe" and e.type ~= "electric-pole" then
      local t = out[e.name] or { count = 0, status = {} }
      out[e.name] = t
      t.count = t.count + 1
      if e.status then
        local k = "other"
        for name, n in pairs(defines.entity_status) do if n == e.status then k = name break end end
        t.status[k] = (t.status[k] or 0) + 1
      end
    end
  end
  local power = {}
  local seen = {}
  for _, p in pairs(surface.find_entities_filtered { type = "electric-pole", force = "player" }) do
    local id = p.electric_network_id
    if id and not seen[id] then
      seen[id] = true
      local stats = p.electric_network_statistics
      local prod, cons = 0, 0
      for name, _ in pairs(stats.input_counts) do
        prod = prod + stats.get_flow_count { name = name, category = "input", precision_index = defines.flow_precision_index.five_seconds, count = false }
      end
      for name, _ in pairs(stats.output_counts) do
        cons = cons + stats.get_flow_count { name = name, category = "output", precision_index = defines.flow_precision_index.five_seconds, count = false }
      end
      power[#power + 1] = { network = id, production_watts = prod * 60, consumption_watts = cons * 60, example_pole = rpos(p.position) }
    end
  end
  local belts = surface.count_entities_filtered { force = "player", type = { "transport-belt", "underground-belt", "splitter" } }
  return { buildings = out, belts = belts, power = power, pollution = surface.get_total_pollution(),
           evolution = game.forces.enemy.get_evolution_factor(surface) }
end

function API.patch(args)
  local s = S()
  local fn, err = load(args.code, "=patch:" .. args.name, "t", _G)
  if not fn then error("compile error: " .. err) end
  fn()
  if not s.patches[args.name] then s.patch_order[#s.patch_order + 1] = args.name end
  s.patches[args.name] = args.code
  event("system", "milestone", "harness patch installed: " .. args.name)
  return { installed = args.name, patches = s.patch_order }
end

function API.patches() return { patches = S().patch_order } end

local SCIENCE = { "automation-science-pack", "logistic-science-pack", "military-science-pack", "chemical-science-pack",
                  "production-science-pack", "utility-science-pack", "space-science-pack" }

local function silo_prereqs(f)
  local seen, n, done = {}, 0, 0
  local function walk(t)
    for name, pt in pairs(t.prerequisites) do
      if not seen[name] then
        seen[name] = true; n = n + 1
        if pt.researched then done = done + 1 end
        walk(pt)
      end
    end
  end
  local silo = f.technologies["rocket-silo"]
  if silo then
    walk(silo); n = n + 1
    if silo.researched then done = done + 1 end
  end
  return done, n
end

-- One call with everything the stream overlay shows.
function API.game(args)
  local s = S()
  local f = game.forces.player
  local st = f.get_item_production_statistics(game.surfaces[1])
  local sci = 0
  for _, n in ipairs(SCIENCE) do sci = sci + st.get_output_count(n) end
  local silos = {}
  for _, e in pairs(game.surfaces[1].find_entities_filtered { name = "rocket-silo" }) do
    silos[#silos + 1] = { position = rpos(e.position), rocket_parts = e.rocket_parts, status = e.status }
  end
  local done, total = silo_prereqs(f)
  local spect = false
  for _, p in pairs(game.connected_players) do spect = true end
  local cur = f.current_research
  local agents = {}
  for _, name in ipairs(s.agent_order) do
    local a = s.agents[name]
    local c = a.character
    agents[#agents + 1] = { name = name, task = a.task, alive = c and c.valid or false,
      position = c and c.valid and rpos(c.position) or nil, current = a.current and a.current.type or nil }
  end
  return {
    tick = game.tick, run_start_tick = s.run_start_tick,
    run_seconds = s.run_start_tick and math.floor((game.tick - s.run_start_tick) / 60) or nil,
    estop = s.estop,
    research = cur and cur.name or nil, research_progress = f.research_progress,
    silo_tech_done = done, silo_tech_total = total,
    rocket_silos = silos, rocket_parts = silos[1] and silos[1].rocket_parts or 0,
    rockets_launched = f.rockets_launched,
    production = { iron_plate = st.get_input_count("iron-plate"), copper_plate = st.get_input_count("copper-plate"),
                   electronic_circuit = st.get_input_count("electronic-circuit") },
    science_consumed = sci,
    spectator_connected = spect,
    last_event = s.event_seq,
    agents = agents,
  }
end

function API.run_start(args)
  local s = S()
  if s.run_start_tick and not args.force then return { run_start_tick = s.run_start_tick, already = true } end
  s.run_start_tick = game.tick
  event("system", "milestone", "RUN STARTED: agents go!")
  game.print("[color=green]RUN STARTED[/color]")
  return { run_start_tick = s.run_start_tick }
end

-- Moves every connected spectator's camera (spectators are free-moving, this is not an agent action).
function API.spectator_center(args)
  local target
  if args.agent then
    local a = S().agents[args.agent]
    if not a or not (a.character and a.character.valid) then error("no live agent " .. tostring(args.agent)) end
    target = a.character.position
  else
    target = { x = args.x, y = args.y }
  end
  local moved = 0
  for _, p in pairs(game.connected_players) do
    if p.controller_type == defines.controllers.spectator then
      p.teleport(target); moved = moved + 1
      if args.zoom then p.zoom = args.zoom end
    end
  end
  return { position = rpos(target), players = moved }
end

-- Dispatcher used over RCON: remote.call("hands","api", json) -> json
local function api(json)
  local ok, res = pcall(function()
    local req = helpers.json_to_table(json)
    local f = API[req.fn]
    if not f then error("unknown fn " .. tostring(req.fn)) end
    return f(req.args or {})
  end)
  if ok then return helpers.table_to_json({ ok = true, result = res }) end
  return helpers.table_to_json({ ok = false, error = tostring(res):gsub("^.-:%d+: ", "") })
end

local function run_patches()
  local s = S()
  for _, name in ipairs(s.patch_order) do
    local fn = load(s.patches[name], "=patch:" .. name, "t", _G)
    if fn then pcall(fn) end
  end
end

remote.add_interface("hands", {
  api = api,
  agents = function() return API.agents() end,
})

-- lifecycle ---------------------------------------------------------------
local lib = {}

local function init_storage()
  storage.hands = storage.hands or {}
  local s = storage.hands
  s.agents = s.agents or {}
  s.agent_order = s.agent_order or {}
  s.events = s.events or {}
  s.event_seq = s.event_seq or 0
  s.zones = s.zones or {}
  s.patches = s.patches or {}
  s.patch_order = s.patch_order or {}
  s.path_requests = s.path_requests or {}
  s.path_results = s.path_results or {}
  if s.estop == nil then s.estop = false end
  storage.agents = s.agents -- convenience alias for /sc readers
end

lib.on_init = function()
  init_storage()
  if remote.interfaces["freeplay"] then
    remote.call("freeplay", "set_skip_intro", true)
    remote.call("freeplay", "set_disable_crashsite", true)
  end
  event("system", "milestone", "Map created")
end

lib.on_configuration_changed = function() init_storage() end
lib.on_load = function() run_patches() end

local function on_player_joined(e)
  local p = game.get_player(e.player_index)
  if not p then return end
  if p.character then p.character.destroy() end
  p.set_controller { type = defines.controllers.spectator }
  event("system", "spectator", p.name .. " joined as spectator")
end

local function on_entity_died(e)
  local ent = e.entity
  if not ent.valid then return end
  if ent.type == "character" then
    for name, a in pairs(S().agents) do
      if a.character == ent then
        a.dead_until = game.tick + 600
        a.queue = {}; a.current = nil
        event(name, "milestone", name .. " died" .. (e.cause and e.cause.valid and (" to " .. e.cause.name) or "") .. ", respawning in 10s")
        game.print(name .. " died!")
      end
    end
  elseif ent.force.name == "player" and e.force and e.force.name == "enemy" then
    event("system", "attack", ent.name .. " destroyed by biters at " .. serpent.line(rpos(ent.position)), { position = rpos(ent.position) })
  end
end

local function on_research_finished(e)
  event("system", "milestone", "Research complete: " .. e.research.name)
end

local function on_rocket_launched(e)
  event("system", "milestone", "ROCKET LAUNCHED!")
end

lib.events = {
  [defines.events.on_tick] = function(e)
    -- patches may wrap this
    (H.on_tick or on_tick)(e)
  end,
  [defines.events.on_script_path_request_finished] = on_path,
  [defines.events.on_player_joined_game] = on_player_joined,
  [defines.events.on_entity_died] = on_entity_died,
  [defines.events.on_research_finished] = on_research_finished,
  [defines.events.on_rocket_launched] = on_rocket_launched,
}

H.default_on_tick = on_tick
H.tick_agent = tick_agent
H.nav_tick = nav_tick
H.ensure_near = ensure_near
H.entity_at = entity_at
H.finish = finish
H.agent_view = agent_view
H.summarize_entity = summarize_entity

return lib
