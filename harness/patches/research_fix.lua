-- Live patch: 2.x techs with a research_trigger (craft/mine/build X) can't be queued in labs; say what unlocks them.
local H = HANDS
local A = H.actions
local base_research = H.base_research or A.research
H.base_research = base_research

local function trig_text(t)
  local tr = t.prototype.research_trigger
  if not tr then return nil end
  local item = tr.item and (type(tr.item) == "table" and tr.item.name or tr.item)
  local ent = tr.entity and (type(tr.entity) == "table" and tr.entity.name or tr.entity)
  return tr.type .. " " .. (tr.count or 1) .. " " .. tostring(item or ent or "")
end

A.research = function(a, act)
  local ok, res = pcall(base_research, a, act)
  if ok then return res end
  local t = a.character.force.technologies[act.tech or act.name]
  if not t then error(res) end
  local missing = {}
  for name, p in pairs(t.prerequisites) do
    if not p.researched then
      local tt = trig_text(p)
      missing[#missing + 1] = name .. (tt and (" (unlocks by: " .. tt .. ")") or " (lab research)")
    end
  end
  local tt = trig_text(t)
  if tt then error(t.name .. " is not lab research; it unlocks by: " .. tt) end
  if #missing > 0 then error("could not queue " .. t.name .. "; missing prerequisites: " .. table.concat(missing, ", ")) end
  error(res)
end
