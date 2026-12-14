-- Live patch: /api/q/entity includes each fluid storage's fluid, amount, capacity, filter and its pipe segment's fluid.
local H = HANDS
local base_entity = H.base_entity_fluids or H.api.entity
H.base_entity_fluids = base_entity

local function r1(x) return math.floor(x * 10 + 0.5) / 10 end

H.api.entity = function(args)
  local v = base_entity(args)
  if not v.found then return v end
  local e = game.surfaces[1].find_entities_filtered { position = v.position, name = v.name, limit = 1 }[1]
  local n = e and e.fluids_count or 0
  if n == 0 then return v end
  v.fluids = {}
  for i = 1, n do
    local f = e.get_fluid(i)
    local box = { index = i, fluid = f and f.name or nil, amount = f and r1(f.amount) or 0 }
    pcall(function() box.capacity = r1(e.get_fluid_capacity(i)) end)
    pcall(function() local flt = e.get_fluid_filter(i); box.filter = flt and flt.name end)
    pcall(function()
      if e.has_fluid_segment(i) then
        local s = e.get_fluid_segment_fluid(i)
        box.segment = { fluid = s and s.name or nil, amount = s and r1(s.amount) or 0,
          capacity = r1(e.get_fluid_segment_capacity(i)) }
      end
    end)
    v.fluids[i] = box
  end
  return v
end
