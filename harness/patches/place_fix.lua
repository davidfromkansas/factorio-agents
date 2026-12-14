-- Live patch: placing over an existing entity (a belt facing another way, or an upgrade like
-- burner -> electric drill) passed the manual build check but create_entity returned nil.
-- Do what a player's click does: turn a same-name entity to the new direction, else fast-replace.
local H = HANDS
local A = H.actions
local base_place = H.base_place_fix or A.place
H.base_place_fix = base_place

A.place = function(a, act)
  local ok, res = pcall(base_place, a, act)
  if ok then return res end
  if not tostring(res):find("create_entity failed") then error(res, 0) end
  local c = a.character
  local item = act.item or act.name
  local proto = prototypes.item[item].place_result
  local p = { x = act.x or (act.position and (act.position.x or act.position[1])),
              y = act.y or (act.position and (act.position.y or act.position[2])) }
  local d = act.direction
  local dir = type(d) == "number" and d or defines.direction[d or "north"]
  for _, e in pairs(c.surface.find_entities_filtered { position = p, name = proto.name }) do
    e.direction = dir
    return { rotated = e.name, position = { x = e.position.x, y = e.position.y }, direction = e.direction }
  end
  local create = { name = proto.name, position = p, direction = dir, force = c.force, raise_built = true,
                   create_build_effect_smoke = false, character = c, fast_replace = true, spill = true }
  if proto.type == "underground-belt" then create.type = act.belt_type or "input" end
  local e = c.surface.create_entity(create)
  if not e then error(res, 0) end
  c.remove_item { name = item, count = 1 }
  if act.recipe and e.type == "assembling-machine" then
    for _, st in pairs(e.set_recipe(act.recipe) or {}) do
      local n = c.insert(st)
      if n < st.count then
        c.surface.spill_item_stack { position = c.position, stack = { name = st.name, count = st.count - n, quality = st.quality }, allow_belts = false }
      end
    end
  end
  return { placed = e.name, replaced = true, position = { x = e.position.x, y = e.position.y }, direction = e.direction }
end
