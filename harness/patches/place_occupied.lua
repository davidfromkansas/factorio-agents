-- Live patch: don't build on top of an agent character. Another agent there: refuse with their name.
-- The placer itself there: step out of the footprint first.
local H = HANDS
local A = H.actions
local base_place = H.base_place_occupied or A.place
H.base_place_occupied = base_place
local DIR = { north = 0, east = 4, south = 8, west = 12 }

A.place = function(a, act)
  local c = a.character
  local item = act.item or act.name
  local proto = item and prototypes.item[item] and prototypes.item[item].place_result
  local x = act.x or (act.position and (act.position.x or act.position[1]))
  local y = act.y or (act.position and (act.position.y or act.position[2]))
  if not (proto and x and y) or c.get_item_count(item) < 1 then return base_place(a, act) end
  if act.aside then
    local st, err = H.nav_tick(a, act.aside)
    if st == "failed" then error(err, 0) end
    if st ~= "arrived" then return end
    act.aside = nil
  end
  local bb = proto.collision_box
  local lx, ly, rx, ry = bb.left_top.x, bb.left_top.y, bb.right_bottom.x, bb.right_bottom.y
  local d = type(act.direction) == "string" and DIR[act.direction] or act.direction or 0
  if d == 4 or d == 12 then lx, ly, rx, ry = ly, lx, ry, rx end
  local area = { { x + lx, y + ly }, { x + rx, y + ry } }
  for _, ch in pairs(c.surface.find_entities_filtered { area = area, type = "character" }) do
    if ch ~= c then
      local who = "a character"
      for name, ag in pairs(storage.hands.agents) do
        if ag.character == ch then who = name end
      end
      error(string.format("cannot place %s at {x = %.1f, y = %.1f}: %s is standing there",
        proto.name, x, y, who), 0)
    end
    for _, g in ipairs { { x, y + ry + 1.2 }, { x, y + ly - 1.2 }, { x + rx + 1.2, y }, { x + lx - 1.2, y } } do
      if c.surface.can_place_entity { name = "character", position = g } then
        act.aside = { goal = { x = g[1], y = g[2] }, radius = 0.4 }
        return
      end
    end
    error(string.format("cannot place %s at {x = %.1f, y = %.1f}: you are standing there with no free side to step to",
      proto.name, x, y), 0)
  end
  return base_place(a, act)
end
