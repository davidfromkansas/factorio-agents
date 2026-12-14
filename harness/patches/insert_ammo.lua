-- Live patch: crafted ammo/guns/armor go to the character's ammo/gun/armor slots, but insert
-- only counted the main inventory ("no firearm-magazine in inventory" with 62 in the ammo slots).
local H = HANDS
local A = H.actions
local base_insert = H.base_insert_ammo or A.insert
H.base_insert_ammo = base_insert
local INVS = { defines.inventory.character_main, defines.inventory.character_ammo,
               defines.inventory.character_guns, defines.inventory.character_armor }

A.insert = function(a, act)
  local ok, res = pcall(base_insert, a, act)
  if ok then return res end
  local c, e = a.character, act.entity_ref
  if not (tostring(res):find("in inventory") and e and e.valid) then error(res, 0) end
  local have = 0
  for _, id in pairs(INVS) do
    local inv = c.get_inventory(id)
    if inv then have = have + inv.get_item_count(act.item) end
  end
  if have < 1 then error(res, 0) end
  local moved = e.insert { name = act.item, count = math.min(act.count or have, have) }
  if moved == 0 then error(e.name .. " does not accept " .. act.item, 0) end
  local left = moved
  for _, id in pairs(INVS) do
    local inv = c.get_inventory(id)
    if inv and left > 0 then left = left - inv.remove { name = act.item, count = left } end
  end
  return { inserted = moved, into = e.name }
end
