-- Live patch: a path request fails outright when the character starts overlapping another character,
-- and long searches can fail too. On a failed result, retry from a free spot next to the agent, then in legs.
local H = HANDS
local LEGS = { false, 30, 12 }

local function toward(p, g, len)
  local dx, dy = g.x - p.x, g.y - p.y
  local d = math.sqrt(dx * dx + dy * dy)
  if d <= len then return { x = g.x, y = g.y } end
  return { x = p.x + dx / d * len, y = p.y + dy / d * len }
end

-- nearest spot where the 0.15-padded body the pathfinder plans with is clear (an agent standing
-- beside an inserter overlaps it with the padded body even though its real body fits)
H.free_start = function(c, rings)
  local s, p = c.surface, c.position
  local layers = {}
  for k in pairs(c.prototype.collision_mask.layers) do layers[#layers + 1] = k end
  local function free(x, y)
    local box = { { x - 0.35, y - 0.35 }, { x + 0.35, y + 0.35 } }
    if s.count_tiles_filtered { area = box, collision_mask = layers, limit = 1 } > 0 then return false end
    for _, e in pairs(s.find_entities_filtered { area = box, collision_mask = layers }) do
      if e.type ~= "character" then return false end
    end
    return true
  end
  for r = 0, rings or 8 do
    local best
    for i = -r, r do
      for j = -r, r do
        if math.max(math.abs(i), math.abs(j)) == r and (not best or i * i + j * j < best[1]) and free(p.x + i * 0.25, p.y + j * 0.25) then
          best = { i * i + j * j, { x = p.x + i * 0.25, y = p.y + j * 0.25 } }
        end
      end
    end
    if best then return best[2] end
  end
end

local function rerequest(a, nav, stage)
  local c = a.character
  local surface = c.surface
  local start = surface.find_non_colliding_position("character", c.position, 6, 0.25) or c.position
  local leg = LEGS[stage]
  local goal = leg and toward(start, nav.goal, leg) or nav.goal
  local bb = c.prototype.collision_box
  local id = surface.request_path {
    bounding_box = { { bb.left_top.x - 0.15, bb.left_top.y - 0.15 }, { bb.right_bottom.x + 0.15, bb.right_bottom.y + 0.15 } },
    collision_mask = c.prototype.collision_mask,
    start = start, goal = goal, force = c.force,
    radius = leg and 3 or nav.radius,
    entity_to_ignore = c, can_open_gates = true, path_resolution_modifier = 0,
    pathfind_flags = { cache = false, prefer_straight_paths = false, low_priority = false },
  }
  storage.hands.path_requests[id] = { agent = a.name }
  nav.req, nav.waiting, nav.path, nav.idx = id, true, nil, 1
  nav.fix_stage, nav.leg_req = stage, leg and id or nil
  storage.hands.path_fixes = (storage.hands.path_fixes or 0) + 1
end

H.on_tick = function(e)
  local s = storage.hands
  for _, name in ipairs(s.agent_order) do
    local a = s.agents[name]
    local nav = a.current and a.current.nav
    if nav and a.character and a.character.valid then
      if nav.waiting and nav.req then
        local res = s.path_results[nav.req]
        if res and not res.retry then
          if res.path then
            if nav.req == nav.leg_req then nav.leg = true end
            nav.fix_stage = nil
          else
            local stage = (nav.fix_stage or 0) + 1
            if LEGS[stage] ~= nil then
              s.path_results[nav.req] = nil
              rerequest(a, nav, stage)
            end
          end
        end
      elseif nav.leg and nav.path and nav.idx > #nav.path then
        nav.leg, nav.leg_req, nav.path = nil, nil, nil
      end
    end
  end
  H.default_on_tick(e)
  for _, name in ipairs(s.agent_order) do
    local a = s.agents[name]
    local c = a.character
    if c and c.valid then
      -- never coast in the last direction while there is no path to follow (caused a 300-tile runaway)
      local nav = a.current and a.current.nav
      if c.walking_state.walking and (not a.current or (nav and (nav.waiting or nav.retry_at or not nav.path))) then
        c.walking_state = { walking = false, direction = defines.direction.north }
      end
      -- unattached characters don't generate map around them like a player does; the pathfinder needs it
      if (e.tick + _) % 120 == 0 then c.surface.request_to_generate_chunks(c.position, 3) end
    end
  end
end

local API = H.api
local base_recipe = API.recipe
API.recipe = function(args)
  local r = prototypes.recipe[args.name]
  if not r then return base_recipe(args) end
  local fr = game.forces.player.recipes[args.name]
  local ing, prod = {}, {}
  for _, i in pairs(r.ingredients) do ing[#ing + 1] = { name = i.name, amount = i.amount, type = i.type } end
  for _, p in pairs(r.products) do prod[#prod + 1] = { name = p.name, amount = p.amount, type = p.type } end
  local okc, cats = pcall(function() return r.categories end)
  cats = okc and cats or {}
  local oke, energy = pcall(function() return r.energy end)
  local hand = false
  for _, cat in pairs(cats) do
    if cat == "crafting" or cat == "basic-crafting" or cat == "pressing" then hand = true end
  end
  return { found = true, name = r.name, category = cats[1], categories = cats, energy = oke and energy or nil, ingredients = ing,
           products = prod, enabled = fr.enabled, handcraftable = hand }
end
