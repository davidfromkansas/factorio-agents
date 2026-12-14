-- Live patch: 2.x techs with a research_trigger (craft/mine/build X) can't be queued in labs; say what unlocks them.
local H = HANDS
local A = H.actions
local base_research = H.base_research or A.research
H.base_research = base_research

local function trig_text(t)
  local tr = t.prototype.research_trigger
  if not tr then return nil end
  local item = tr.item and (type(tr.item) == "table" and tr.item.name or tr.item)
  local function nm(x) return type(x) == "table" and x.name or x end
  local ent = tr.entity and nm(tr.entity)
  if not ent and tr.entities then
    local l = {}
    for _, x in pairs(tr.entities) do l[#l + 1] = nm(x) end
    ent = table.concat(l, "/")
  end
  local fluid = tr.fluid and nm(tr.fluid)
  return tr.type .. " " .. (tr.count or tr.amount or 1) .. " " .. tostring(item or ent or fluid or "")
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
  if tt then
    error(t.name .. " is not lab research; it unlocks by: " .. tt ..
      (#missing > 0 and ("; first research: " .. table.concat(missing, ", ")) or ""))
  end
  if #missing > 0 then error("could not queue " .. t.name .. "; missing prerequisites: " .. table.concat(missing, ", ")) end
  error(res)
end
