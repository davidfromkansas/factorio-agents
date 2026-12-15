-- Live patch: hand crafts by characters with no player don't fire 2.x research triggers (or production stats).
-- Count agents' hand crafts ourselves and complete trigger techs whose trigger is met (logged as such on the run log).
local H = HANDS
local A = H.actions
local base_craft = H.base_craft or A.craft
H.base_craft = base_craft

local function credit(recipe, n)
  local s = storage.hands
  s.crafted = s.crafted or {}
  local stats = game.forces.player.get_item_production_statistics(game.surfaces[1])
  for _, p in pairs(prototypes.recipe[recipe].products) do
    if p.type == "item" then
      local k = (p.amount or 1) * n
      s.crafted[p.name] = (s.crafted[p.name] or 0) + k
      pcall(stats.on_flow, p.name, k)
    end
  end
end

A.craft = function(a, act)
  local was = act.queued
  local r = base_craft(a, act)
  if act.queued and not was then credit(act.recipe or act.name, act.queued) end
  return r
end

local s = storage.hands
if not s.crafted then
  s.crafted = {}
  for _, name in ipairs(s.agent_order) do
    for _, d in ipairs(s.agents[name].done) do
      if d.type == "craft" and d.queued and (d.state == "done" or d.state == "ok" or d.result) then credit(d.recipe or d.name, d.queued) end
    end
  end
end

local function met(tr)
  local f = game.forces.player
  local surf = game.surfaces[1]
  local items = f.get_item_production_statistics(surf)
  local fluids = f.get_fluid_production_statistics(surf)
  if tr.type == "craft-item" then
    local n = tr.item.name
    return math.max(items.get_input_count(n), storage.hands.crafted[n] or 0) >= (tr.count or 1)
  elseif tr.type == "craft-fluid" then
    return fluids.get_input_count(tr.fluid.name or tr.fluid) >= (tr.amount or 1)
  elseif tr.type == "mine-entity" then
    for _, e in pairs(tr.entities or {}) do
      local n = type(e) == "table" and e.name or e
      if (prototypes.item[n] and items.get_input_count(n) > 0)
          or (prototypes.fluid[n] and fluids.get_input_count(n) > 0) then return true end
    end
  elseif tr.type == "build-entity" then
    local n = type(tr.entity) == "table" and tr.entity.name or tr.entity
    return surf.count_entities_filtered { name = n, force = f } > 0
  end
  return false
end

local function check_triggers()
  local f = game.forces.player
  for name, t in pairs(f.technologies) do
    local tr = not t.researched and t.prototype.research_trigger
    if tr then
      local ready = true
      for _, p in pairs(t.prerequisites) do if not p.researched then ready = false break end end
      if ready and met(tr) then
        t.researched = true
        H.event("system", "milestone", "Research unlocked: " .. name .. " (trigger met: " .. tr.type .. ")")
      end
    end
  end
end
H.check_triggers = check_triggers

local tick_before = H.base_tick_trigger or H.on_tick or H.default_on_tick
H.base_tick_trigger = tick_before
H.on_tick = function(e)
  tick_before(e)
  if e.tick % 60 == 17 then check_triggers() end
end
