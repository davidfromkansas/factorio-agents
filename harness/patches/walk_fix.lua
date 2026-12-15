-- Live patch: a character sliding against an obstacle moves a little every tick, so the
-- per-tick stuck check never fires and the action stays "running" forever.
-- Fail any action whose walk gets no closer to its goal for 30s, with a reason.
local H = HANDS
local A = H.actions
local wrapped = H.walk_fix_wrapped or {}
H.walk_fix_wrapped = wrapped

local function wrap(base)
  local f = function(a, act)
    local r = base(a, act)
    local nav = act.close_nav or act.nav
    if r ~= nil or not (nav and nav.goal) then return r end
    local c = a.character
    local p = c.position
    local d = math.sqrt((p.x - nav.goal.x) ^ 2 + (p.y - nav.goal.y) ^ 2)
    if not nav.best_d or d < nav.best_d - 0.5 then
      nav.best_d, nav.best_tick = d, game.tick
    elseif game.tick - nav.best_tick > 1800 then
      c.walking_state = { walking = false, direction = defines.direction.north }
      error(string.format("walk made no progress for 30s: stuck at {x = %.1f, y = %.1f}, %.1f tiles from {x = %.1f, y = %.1f}",
        p.x, p.y, d, nav.goal.x, nav.goal.y), 0)
    end
  end
  wrapped[f] = base
  return f
end

for name, fn in pairs(A) do
  A[name] = wrap(wrapped[fn] or fn)
end
