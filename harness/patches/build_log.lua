-- Live patch: log successful builds and removals of player-built entities (actor, entity, position).
local H = HANDS
local A = H.actions
local NATURAL = { resource = true, tree = true, ["simple-entity"] = true, fish = true, ["item-entity"] = true }
local base_mine = H.base_mine_log or A.mine
local base_place = H.base_place_log or A.place
H.base_mine_log, H.base_place_log = base_mine, base_place

local function at(p) return string.format("{x = %.1f, y = %.1f}", p.x, p.y) end

A.mine = function(a, act)
  local r = base_mine(a, act)
  local e = act.target
  if e and e.valid and not act.log_name then
    act.log_name, act.log_type = e.name, e.type
    act.log_pos = { x = e.position.x, y = e.position.y }
  end
  if r ~= nil and r.mined and act.log_name and not NATURAL[act.log_type] and not (e and e.valid) then
    H.event(a.name, "action", "removed " .. act.log_name .. " at " .. at(act.log_pos),
      { removed = act.log_name, position = act.log_pos })
  end
  return r
end

A.place = function(a, act)
  local r = base_place(a, act)
  if r ~= nil and (r.placed or r.rotated or r.replaced) then
    local name = r.placed or r.rotated or r.replaced
    local p = r.position or { x = act.x or act.position.x, y = act.y or act.position.y }
    local verb = r.rotated and "rotated " or "built "
    H.event(a.name, "action", verb .. name .. " at " .. at(p), { built = name, position = p })
  end
  return r
end
