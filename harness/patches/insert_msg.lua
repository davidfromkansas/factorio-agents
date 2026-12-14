-- Live patch: "does not accept" was misleading when the slot already holds a different item (e.g. 1 fuel slot with wood).
local H = HANDS
local A = H.actions
local base_insert = H.base_insert or A.insert
H.base_insert = base_insert

A.insert = function(a, act)
  local ok, res = pcall(base_insert, a, act)
  if ok then return res end
  local e = act.entity_ref
  if e and e.valid and tostring(res):find("does not accept") then
    local held, seen = {}, {}
    for _, id in pairs({ defines.inventory.fuel, defines.inventory.furnace_source, defines.inventory.assembling_machine_input,
                         defines.inventory.chest }) do
      local inv = not seen[id] and e.get_inventory(id)
      seen[id] = true
      if inv then
        for _, it in pairs(inv.get_contents()) do held[#held + 1] = it.count .. " " .. it.name end
      end
    end
    error(e.name .. " did not take " .. act.item .. (#held > 0 and ("; its slots hold " .. table.concat(held, ", ") ..
      " (one item type per slot: take that out first or use another entity)") or " (wrong item for this entity)"))
  end
  error(res, 0)
end
