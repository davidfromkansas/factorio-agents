-- Live patch: research {"tech":..., "front":true} puts a tech (queued or not) at the front of the research queue.
local H = HANDS
local A = H.actions
local base_research = H.base_research2 or A.research
H.base_research2 = base_research

A.research = function(a, act)
  local f = a.character.force
  local t = f.technologies[act.tech or act.name]
  local queued = false
  if t then for _, q in pairs(f.research_queue or {}) do if q.name == t.name then queued = true end end end
  local res = queued and { queued = t.name } or base_research(a, act)
  if act.front and t then
    local old, q = {}, { t }
    for _, x in pairs(f.research_queue or {}) do
      old[#old + 1] = x
      if x.name ~= t.name then q[#q + 1] = x end
    end
    f.research_queue = q
    local first = f.research_queue[1]
    if not first or first.name ~= t.name then
      f.research_queue = old
      error(t.name .. " queued but could not go first (its unresearched prerequisites must come before it)")
    end
    H.event(a.name, "task", "moved research " .. t.name .. " to the front")
    res.front = true
  end
  return res
end
