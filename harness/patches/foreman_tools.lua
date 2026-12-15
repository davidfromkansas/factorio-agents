-- Live patch: tools the Foreman asked for. All still go through the normal place/mine/walk actions.
-- place_row: place `count` entities in a line, walking along; one placement per action step.
-- mine ore_only: mine the resource on a tile, never a building on top of it.
-- mine until_count: keep mining the nearest same kind until `count` items are gathered.
-- walk: on "no path", walk to the nearest reachable spot and say where that is.
local H = HANDS
local A = H.actions
local DV = { north = { 0, -1 }, east = { 1, 0 }, south = { 0, 1 }, west = { -1, 0 } }
local NATURAL = { resource = true, tree = true, ["simple-entity"] = true, fish = true }
local function at(p) return string.format("{x = %.1f, y = %.1f}", p.x, p.y) end
local function dist(p, q) return math.sqrt((p.x - q.x) ^ 2 + (p.y - q.y) ^ 2) end

A.place_row = function(a, act)
  if not act.row then
    local item = act.item or act.name
    local ip = item and prototypes.item[item]
    if not (ip and ip.place_result) then error("unknown placeable item " .. tostring(item), 0) end
    local v = DV[act.row_direction or "east"]
    if not v then error("row_direction must be north/east/south/west", 0) end
    local n = math.floor(tonumber(act.count) or 0)
    if n < 1 or n > 100 then error("count must be 1..100", 0) end
    local x = act.x or (act.position and act.position.x)
    local y = act.y or (act.position and act.position.y)
    if not (x and y) then error("place_row needs x, y", 0) end
    local bb = ip.place_result.collision_box
    local fd = type(act.direction) == "string" and ({ north = 0, east = 4, south = 8, west = 12 })[act.direction] or act.direction or 0
    if fd == 4 or fd == 12 then
      bb = { left_top = { x = bb.left_top.y, y = bb.left_top.x }, right_bottom = { x = bb.right_bottom.y, y = bb.right_bottom.x } }
    end
    local size = v[1] ~= 0 and (bb.right_bottom.x - bb.left_top.x) or (bb.right_bottom.y - bb.left_top.y)
    act.timeout = math.max(act.timeout or 300, 20 * n)
    act.row = { item = item, x = x, y = y, v = v, n = n, step = act.spacing or math.ceil(size - 0.01), i = 1, placed = {}, skipped = 0, ename = ip.place_result.name, fd = fd }
  end
  local row = act.row
  if not act.sub then
    local k = row.i - 1
    local px, py = row.x + row.v[1] * row.step * k, row.y + row.v[2] * row.step * k
    local ex = act.skip_existing ~= false and a.character.surface.find_entities_filtered {
          area = { { px - 0.05, py - 0.05 }, { px + 0.05, py + 0.05 } }, name = row.ename, limit = 1 }[1]
    if ex and ex.type:find("rail") and ex.direction ~= row.fd then ex = nil end
    if ex then
      row.skipped = row.skipped + 1
      row.i = row.i + 1
      if row.i > row.n then
        return { placed = #row.placed, skipped_existing = row.skipped, first = row.placed[1], last = row.placed[#row.placed] }
      end
      return
    end
    act.sub = { type = "place", item = row.item, x = row.x + row.v[1] * row.step * k, y = row.y + row.v[2] * row.step * k,
                direction = act.direction, recipe = act.recipe, belt_type = act.belt_type }
  end
  local ok, r = pcall(A.place, a, act.sub)
  if not ok then
    local msg = tostring(r):gsub("^.-:%d+: ", "")
    a.character.walking_state = { walking = false, direction = defines.direction.north }
    error(string.format("placed %d of %d, stopped at #%d %s: %s", #row.placed, row.n, row.i,
      at(act.sub), msg), 0)
  elseif r == nil then
    return
  else
    row.placed[#row.placed + 1] = r.position
  end
  act.sub = nil
  row.i = row.i + 1
  if row.i > row.n then
    return { placed = #row.placed, skipped_existing = row.skipped, first = row.placed[1], last = row.placed[#row.placed] }
  end
end

local function covering(c, p)
  for _, o in pairs(c.surface.find_entities_filtered { area = { { p.x - 0.1, p.y - 0.1 }, { p.x + 0.1, p.y + 0.1 } } }) do
    if o.force == c.force and not NATURAL[o.type] and o.type ~= "character" and o.type ~= "item-entity" and o.minable then return o end
  end
end

local base_mine = H.base_mine_tools or A.mine
H.base_mine_tools = base_mine
A.mine = function(a, act)
  local c = a.character
  if not act.target and act.ore_only then
    local x = act.x or (act.position and act.position.x)
    local y = act.y or (act.position and act.position.y)
    if not (x and y) then error("mine needs x, y", 0) end
    local p = { x = x, y = y }
    local res = c.surface.find_entities_filtered { position = p, type = "resource", limit = 1 }[1]
    if not res then error("no ore at " .. at(p), 0) end
    act.name = res.name
  end
  if act.until_count and not act.until_start then
    act.until_start = true
    act.until_want = act.count or 1
  end
  local first = not act.target
  local r = base_mine(a, act)
  local e = act.target
  if (first or r == nil) and e and e.valid and e.type == "resource" then
    local o = covering(c, act.target_pos)
    if o then
      c.mining_state = { mining = false }
      if first then
        error(e.name .. " at " .. at(act.target_pos) .. " is under " .. o.name ..
          "; mine the " .. o.name .. " by name first if you really mean to remove it", 0)
      end
      local got = act.product and (c.get_main_inventory().get_item_count(act.product) - (act.until_base or act.start)) or 0
      error(string.format("stopped after %d %s: %s was built over %s at %s; mine the %s by name if you really mean to remove it",
        got, act.product or e.name, o.name, e.name, at(act.target_pos), o.name), 0)
    end
  end
  if first and act.until_want and act.product and not act.until_base then
    act.until_base = act.start
    if act.kind ~= "resource" then act.count = 1 end
  end
  if r == nil or not act.until_want or not act.product then return r end
  local got = c.get_main_inventory().get_item_count(act.product) - act.until_base
  if got >= act.until_want then r.items = got; return r end
  local kind, product, pos0 = act.kind, act.product, c.position
  local best, bd
  for _, o in pairs(c.surface.find_entities_filtered { position = pos0, radius = 32, type = kind }) do
    local mp = o.prototype.mineable_properties
    if o.valid and mp and mp.minable and mp.products and mp.products[1] and mp.products[1].name == product
      and not covering(c, o.position) then
      local d = dist(pos0, o.position)
      if not bd or d < bd then best, bd = o, d end
    end
  end
  if not best then error(string.format("gathered %d of %d %s; no more %s within 32 tiles", got, act.until_want, product, kind), 0) end
  act.target, act.nav, act.close_nav, act.progress_tick, act.last_n, act.last_hp = nil, nil, nil, nil, nil, nil
  act.x, act.y, act.position, act.name = best.position.x, best.position.y, nil, best.name
  act.count = kind == "resource" and (act.until_want - got) or 1
end

local WALKABLE = { ["transport-belt"] = true, ["underground-belt"] = true, splitter = true, resource = true,
  ["item-entity"] = true, character = true, ["entity-ghost"] = true, corpse = true, ["character-corpse"] = true }
local function boxed(c)
  -- only nudge 0.5 tiles: real and padded bodies still overlap, so the seed can't be across a wall
  local s, p = c.surface, (H.free_start and H.free_start(c, 2)) or c.position
  local layers = {}
  for k in pairs(c.prototype.collision_mask.layers) do layers[#layers + 1] = k end
  -- same 0.15-padded body the pathfinder plans with (path_fix), so gaps it won't use don't count as exits
  local function free(x, y)
    local box = { { x - 0.35, y - 0.35 }, { x + 0.35, y + 0.35 } }
    if s.count_tiles_filtered { area = box, collision_mask = layers, limit = 1 } > 0 then return false end
    for _, e in pairs(s.find_entities_filtered { area = box, collision_mask = layers }) do
      if e.type ~= "character" then return false end
    end
    return true
  end
  local seen, q, h, far = {}, { { 0, 0 } }, 1, 0
  seen["0,0"] = true
  while h <= #q do
    local i, j = q[h][1], q[h][2]
    h = h + 1
    if i * i + j * j >= 1024 then return nil end
    far = math.max(far, math.sqrt(i * i + j * j) * 0.25)
    for _, d in ipairs { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } } do
      local ni, nj = i + d[1], j + d[2]
      local k = ni .. "," .. nj
      if not seen[k] then
        seen[k] = true
        if free(p.x + ni * 0.25, p.y + nj * 0.25) then q[#q + 1] = { ni, nj } end
      end
    end
  end
  local list = {}
  for _, e in pairs(s.find_entities_filtered { position = p, radius = far + 1.5 }) do
    if e ~= c and not WALKABLE[e.type] then list[#list + 1] = e end
  end
  table.sort(list, function(x, y) return dist(x.position, p) < dist(y.position, p) end)
  local names, dup = {}, {}
  for _, e in ipairs(list) do
    local k = e.name .. " " .. at(e.position)
    if not dup[k] and #names < 8 then dup[k] = true; names[#names + 1] = k end
  end
  return string.format("you are boxed in at %s (paths can't leave an area at most %.1f tiles across; gaps under 0.7 tiles are too narrow)", at(p), far * 2) ..
    (#names > 0 and ("; nearest blockers: " .. table.concat(names, ", ")) or "") .. "; mine one of these to get out"
end

local NEAR = { 2, 5, 10 }
local base_walk = H.base_walk_tools or A.walk
H.base_walk_tools = base_walk
A.walk = function(a, act)
  local c = a.character
  local ok, r = pcall(base_walk, a, act)
  local msg = not ok and tostring(r):gsub("^.-:%d+: ", "") or nil
  if act.near_msg then
    if ok and r == nil then return end
    if not ok and act.near_stage < #NEAR then
      act.near_stage = act.near_stage + 1
      act.nav = { goal = act.nav and act.nav.goal or act.near_goal, radius = NEAR[act.near_stage] }
      return
    end
    c.walking_state = { walking = false, direction = defines.direction.north }
    if not ok then error(boxed(c) or (act.near_msg .. "; nothing reachable within 10 tiles of it either"), 0) end
    local box = boxed(c)
    if box then error(act.near_msg .. "; " .. box, 0) end
    error(string.format("%s; walked to the nearest reachable spot %s, %.1f tiles from the goal", act.near_msg,
      at(c.position), dist(c.position, act.near_goal)), 0)
  end
  if ok then return r end
  if not msg:find("no path") then error(msg, 0) end
  local box = boxed(c)
  if box then error(box, 0) end
  local g = act.nav and act.nav.goal or { x = act.x, y = act.y }
  if not (g and g.x) then error(msg, 0) end
  local free
  if not c.surface.can_place_entity { name = "character", position = g } then
    local o = c.surface.find_entities_filtered { position = g, radius = 0.8, limit = 1 }[1]
    free = c.surface.find_non_colliding_position("character", g, 10, 0.5)
    msg = msg .. " (the goal is blocked by " .. (o and o.name or "water or a cliff") ..
      (free and ("; nearest free tile " .. at(free)) or "") .. ")"
  end
  act.near_msg, act.near_goal, act.near_stage = msg, { x = g.x, y = g.y }, 1
  act.nav = { goal = free or act.near_goal, radius = NEAR[1] }
end

-- mine/insert/take/place/rotate: a "no path" from a trapped agent says it is boxed in and by what
-- unwrap only our own previous wrapper, so patches installed after this one stay in the chain
H.reach_wrap, H.reach_inner = H.reach_wrap or {}, H.reach_inner or {}
for _, n in ipairs { "mine", "insert", "take", "place", "rotate" } do
  local base = (A[n] == H.reach_wrap[n] and H.reach_inner[n]) or A[n]
  if base then
    H.reach_inner[n] = base
    A[n] = function(a, act)
      local ok, r = pcall(base, a, act)
      if ok then return r end
      local msg = tostring(r):gsub("^.-:%d+: ", "")
      if msg:find("^no path") and not msg:find("boxed in") and a.character and a.character.valid then
        local box = boxed(a.character)
        if box then msg = msg .. "; " .. box end
      end
      error(msg, 0)
    end
    H.reach_wrap[n] = A[n]
  end
end
