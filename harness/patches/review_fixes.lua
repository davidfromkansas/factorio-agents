-- Live patch from PR review: documented zone format, underground-belt default, atomic enqueue without caller-set engine state.
local H = HANDS
local API = H.api
local A = H.actions

local function norm_zone(z)
  if z.left_top then return { z.left_top.x, z.left_top.y, z.right_bottom.x, z.right_bottom.y } end
  if z[1] and z[2] and z[3] and z[4] then return { z[1], z[2], z[3], z[4] } end
  error("zone must be {left_top={x,y}, right_bottom={x,y}} or {x1,y1,x2,y2}")
end

API.set_zones = function(args)
  if not storage.hands.agents[args.agent] then error("unknown agent " .. tostring(args.agent)) end
  local zs = {}
  for i, z in ipairs(args.zones or {}) do zs[i] = norm_zone(z) end
  storage.hands.zones[args.agent] = zs
  H.event(args.agent, "task", "zone assigned: " .. serpent.line(zs))
  return { zones = storage.hands.zones }
end

local base_place = H.base_place or A.place
H.base_place = base_place
A.place = function(a, act)
  local item = act.item or act.name
  local p = item and prototypes.item[item] and prototypes.item[item].place_result
  if p and p.type == "underground-belt" and not act.belt_type then act.belt_type = "input" end
  return base_place(a, act)
end

local INTERNAL = {}
for _, k in ipairs { "id", "batch", "state", "result", "error", "started_tick", "finished_tick", "target", "target_pos",
                     "kind", "product", "start", "started_mining", "entity_ref", "nav", "close_nav", "queued", "stepped",
                     "until_tick", "progress_tick", "last_n", "last_hp" } do INTERNAL[k] = true end

API.enqueue = function(args)
  local a = storage.hands.agents[args.agent]
  if not a then error("unknown agent " .. tostring(args.agent)) end
  for _, spec in ipairs(args.actions) do
    if not A[spec.type] then error("unknown action type " .. tostring(spec.type)) end
  end
  if args.replace then
    a.queue = {}
    if a.current then H.finish(a, a.current, false, "cancelled") end
  end
  local ids, batch = {}, a.next_id
  for _, spec in ipairs(args.actions) do
    local act = {}
    for k, v in pairs(spec) do if not INTERNAL[k] then act[k] = v end end
    act.id, act.batch, act.state = a.next_id, batch, "queued"
    act.timeout = act.timeout or 300
    a.next_id = a.next_id + 1
    a.queue[#a.queue + 1] = act
    ids[#ids + 1] = act.id
  end
  return { ids = ids, tick = game.tick }
end
