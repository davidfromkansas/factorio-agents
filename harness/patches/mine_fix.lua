-- Live patch: mining a tree/rock from the edge of build reach never starts, so the action hung until its timeout.
-- Walk into mining range first, and fail after 30s with no progress instead of hanging.
local H = HANDS
local A = H.actions
local base_mine = H.base_mine or A.mine
H.base_mine = base_mine

A.mine = function(a, act)
  local r = base_mine(a, act)
  if r ~= nil then return r end
  local c = a.character
  local e = act.target
  if not (e and e.valid) or act.nav then return end
  local reach = c.resource_reach_distance - 0.3
  local d = math.sqrt((c.position.x - act.target_pos.x) ^ 2 + (c.position.y - act.target_pos.y) ^ 2)
  if act.kind ~= "resource" and d > reach then
    act.close_nav = act.close_nav or { goal = act.target_pos, radius = math.max(0.5, reach - 0.6) }
    local st, err = H.nav_tick(a, act.close_nav)
    if st == "failed" then error(err) end
    if st == "arrived" then act.close_nav = nil end
    act.progress_tick = game.tick
    return
  end
  act.close_nav = nil
  local inv = c.get_main_inventory()
  local n = act.product and inv and inv.get_item_count(act.product) or 0
  local hp = e.valid and (e.type == "resource" and e.amount or e.health) or 0
  if n ~= act.last_n or hp ~= act.last_hp or not act.progress_tick then
    act.last_n, act.last_hp, act.progress_tick = n, hp, game.tick
  elseif game.tick - act.progress_tick > 1800 then
    c.mining_state = { mining = false }
    local why = ""
    if act.product and inv and not inv.can_insert { name = act.product } then
      why = ": inventory full, no room for " .. act.product
    elseif e.type == "resource" then
      for _, o in pairs(c.surface.find_entities_filtered { area = { { act.target_pos.x - 0.1, act.target_pos.y - 0.1 },
                                                                  { act.target_pos.x + 0.1, act.target_pos.y + 0.1 } } }) do
        if o.type ~= "resource" and o.name ~= "character" and o.type ~= "item-entity" then why = ": covered by " .. o.name end
      end
    end
    error("mining " .. e.name .. " made no progress for 30s (distance " .. string.format("%.1f", d) .. ")" .. why)
  end
end
