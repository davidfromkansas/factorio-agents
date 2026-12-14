-- Live patch: say what blocks a placement (agents kept re-placing belts that were already there).
local H = HANDS
local A = H.actions
local base_place = H.base_place_msg or A.place
H.base_place_msg = base_place
local DIRS = { [0] = "north", [4] = "east", [8] = "south", [12] = "west" }

local function collides(p1, p2)
  local l1, l2 = p1.collision_mask and p1.collision_mask.layers, p2.collision_mask and p2.collision_mask.layers
  if not (l1 and l2) then return true end
  for k in pairs(l1) do if l2[k] then return true end end
  return false
end

A.place = function(a, act)
  local ok, res = pcall(base_place, a, act)
  if ok then return res end
  if not tostring(res):find("cannot place") then error(res, 0) end
  local item = act.item or act.name
  local proto = item and prototypes.item[item] and prototypes.item[item].place_result
  local x, y = act.x or (act.position and act.position.x), act.y or (act.position and act.position.y)
  if not (proto and x and y) then error(res, 0) end
  local bb = proto.collision_box
  local area = { { x + bb.left_top.x, y + bb.left_top.y }, { x + bb.right_bottom.x, y + bb.right_bottom.y } }
  local found = {}
  for _, e in pairs(a.character.surface.find_entities_filtered { area = area }) do
    if e.name == proto.name then
      error("already a " .. e.name .. " at " .. serpent.line({ x = e.position.x, y = e.position.y }) .. " facing " ..
        (DIRS[e.direction] or e.direction) .. " (use rotate to change direction)", 0)
    end
    if e.type ~= "resource" and e.name ~= "character" and collides(e.prototype, proto) then found[#found + 1] = e.name end
  end
  if #found > 0 then error(tostring(res):gsub(" %(blocked or invalid%)", "") .. ": blocked by " .. table.concat(found, ", "), 0) end
  error((tostring(res):gsub("%(blocked or invalid%)", "(blocked: water, cliff, out of map, or a character in the way)")), 0)
end

local API = H.api
local base_can_place = H.base_can_place or API.can_place
H.base_can_place = base_can_place
API.can_place = function(args)
  local r = base_can_place(args)
  local proto = prototypes.item[args.item] and prototypes.item[args.item].place_result
  if proto and args.x and args.y then
    for _, e in pairs(game.surfaces[1].find_entities_filtered { position = { args.x, args.y }, radius = 0.4 }) do
      if e.type ~= "resource" and e.name ~= "character" then
        r.existing = { name = e.name, direction = DIRS[e.direction] or e.direction }
        local want = type(args.direction) == "number" and args.direction or defines.direction[args.direction or "north"]
        if e.name == proto.name and e.direction == want then r.can_place = false end
      end
    end
  end
  return r
end
