-- Pure fight bookkeeping. The host supplies a monotonic millisecond clock and a classifier for chat names.
local parse = require('lib.parse')
local fights = { TIMELINE_MAX = 900 }

local hit_field = { melee = "melee_hits", spell = "spell_hits", dot = "dot_ticks", ds = "shield_hits" }
local sums = { "damage", "taken", "pet", "hits", "misses", "crits", "melee_hits", "spell_hits",
  "dot_ticks", "shield_hits", "resists", "melee_crits", "spell_crits" }

function fights.new(opts)
  opts = opts or {}
  return {
    idle_ms = opts.idle_ms or 6000,
    after_kill_ms = opts.after_kill_ms or 2500,
    max_history = opts.max_history or 40,
    merge_pets = opts.merge_pets ~= false,
    history = {},   -- finished fights, newest first
    next_id = 1,
    rev = 1,
    pending = {},   -- notices and attempts before the hit, never saved on disk
    incoming = {},  -- opposite forms of an incoming spell report can describe the same damage
    rollups = {},
  }
end

local function actor(f, name, class)
  local a = f.actors[name]
  if not a then
    a = { name = name, max = 0, abilities = {}, timeline = {} }
    for _, k in ipairs(sums) do a[k] = 0 end
    f.actors[name] = a
  end
  if class and class ~= 0 then a.class = class end
  return a
end

local function mob(f, name)
  local m = f.mobs[name]
  if not m then
    m = { name = name, taken = 0, dealt = 0, kills = 0, killed = false }
    f.mobs[name] = m
  end
  return m
end

local function empty(id)
  return { id = id, total = 0, taken = 0, kills = 0, deaths = {}, actors = {}, mobs = {}, timeline = {}, offset = 0 }
end

local function start(F, now, ctx)
  local f = empty(F.next_id)
  f.start, f.last, f.wall, f.zone, f.me = now, now, ctx.wall, ctx.zone, ctx.me
  f.scope, f.target, f.login, f.merge_pets = ctx.scope or "group", ctx.target, true, F.merge_pets
  F.current, F.next_id = f, F.next_id + 1
  return f
end

-- Retain a rolling graph, shifting in chunks so crossing 15 minutes doesn't copy every actor every second.
local function slide(list, n)
  local size = #list
  if size > n then table.move(list, n + 1, size, 1) end
  for i = math.max(1, size - n + 1), size do list[i] = nil end
end

local function second(f, now)
  local i = math.floor((now - f.start) / 1000) + 1 - f.offset
  if i > fights.TIMELINE_MAX then
    local n = math.max(180, i - fights.TIMELINE_MAX)
    slide(f.timeline, n)
    for _, a in pairs(f.actors) do slide(a.timeline, n) end
    f.offset, i = f.offset + n, i - n
  end
  return i
end

local function bucket(list, i, amount)
  for k = #list + 1, i - 1 do list[k] = 0 end
  list[i] = (list[i] or 0) + amount
end

function fights.duration(f)
  return math.max(1, (f.last - f.start) / 1000)
end

function fights.title(f)
  local best, n = nil, 0
  for _, m in pairs(f.mobs) do
    n = n + 1
    if not best or m.taken > best.taken or (m.taken == best.taken and
        (m.dealt > best.dealt or (m.dealt == best.dealt and m.name < best.name))) then best = m end
  end
  if not best then return "Fight", 0 end
  return best.name, n - 1
end

local function changed_history(F)
  while #F.history > F.max_history do table.remove(F.history) end
  F.rollups = {}
  F.rev = F.rev + 1
end

local function ours(info) return info.side == "me" or info.side == "friend" end
local function credit(F, name, info)
  if info.owner and F.merge_pets then return info.owner, true end
  return name, false
end

local function rejection(si, di)
  if si.reason == "unresolved_pet" or (di and di.reason == "unresolved_pet") then return "unresolved_pet" end
  if si.reason == "unknown" or si.reason == "ambiguous" then return "unknown_source" end
  if di and (di.reason == "unknown" or di.reason == "ambiguous") then return "unknown_target" end
  if si.side == "other" or (di and di.side == "other") then return "outside" end
  return "ignored"
end

local function name(n, ctx)
  if n == parse.ME then return ctx.me end
  return n
end

local function death(F, ev, now, ctx)
  local f = F.current
  if not f then return false, "ignored" end
  local victim = name(ev.victim, ctx)
  local vi = ctx.classify(victim)
  victim = vi.name or victim
  if ours(vi) then
    if ctx.target and not f.actors[credit(F, victim, vi)] then return false, "other_target" end
    f.deaths[#f.deaths + 1] = victim
  else
    if ctx.target and victim ~= ctx.target then return false, "other_target" end
    local m = f.mobs[victim]
    if not m or m.killed then return false, "ignored" end
    if m.id and vi.id and vi.id ~= m.id then return false, "ignored" end
    m.killer, m.killed = name(ev.killer, ctx), true
    m.kills, f.kills = m.kills + 1, f.kills + 1
    -- Killing an add shouldn't shorten the encounter while another participant is still active.
    f.kill_at = now
    for _, other in pairs(f.mobs) do
      if not other.killed and other.last and now - other.last < F.idle_ms then f.kill_at = nil break end
    end
  end
  F.rev = F.rev + 1
  return true, "counted"
end

local function expire(queue, now)
  for i = #queue, 1, -1 do
    if queue[i].expires < now then table.remove(queue, i) end
  end
end

local function enqueue(queue, item)
  if #queue >= 256 then table.remove(queue, 1) end
  queue[#queue + 1] = item
end

-- Crit notices arrive separately, sometimes without a matching hit. Never add the banner amount.
-- Match the unmerged actor so a pet's crit can't attach to a hit by its owner.
local function match_crit(F, src, ev, now)
  if ev.kind ~= "melee" and ev.kind ~= "spell" then return false end
  local what = ev.kind == "melee" and "melee" or "blast"
  for i, p in ipairs(F.pending) do
    if p.what == what and p.src == src and p.amount == ev.amount and p.expires >= now then
      table.remove(F.pending, i)
      return true
    end
  end
  return false
end

local function attempt(F, now, field, who, class, target)
  local f = F.current
  if not f or (target and (not f.mobs[target] or f.mobs[target].killed)) then
    enqueue(F.pending, { expires = now + F.idle_ms, field = field, who = who, class = class, target = target })
    return false, "pending"
  end
  local a = actor(f, who, class)
  a[field] = a[field] + 1
  F.rev = F.rev + 1
  return true, "counted"
end

local function flush_attempts(F, f, target, now)
  for i = #F.pending, 1, -1 do
    local p = F.pending[i]
    if p.field and (not p.target or p.target == target) and p.expires >= now then
      local a = actor(f, p.who, p.class)
      a[p.field] = a[p.field] + 1
      table.remove(F.pending, i)
    end
  end
end

-- If the server supplies both the named report and OP_Damage on us, prefer the named one.
-- Pair opposite forms one-to-one only. Two equal hits in the same format are two hits.
local function duplicate(F, ev, src, now)
  local unknown = ev.unknown == true
  for i, p in ipairs(F.incoming) do
    if p.amount == ev.amount and p.unknown ~= unknown and p.expires >= now then
      table.remove(F.incoming, i)
      if not unknown then
        local f = F.current
        local m = f.mobs[p.src]
        m.dealt = m.dealt - ev.amount
        if m.dealt == 0 then f.mobs[p.src] = nil end
        local named = mob(f, src)
        named.dealt, named.last = named.dealt + ev.amount, now
        F.rev = F.rev + 1
      end
      return true
    end
  end
  enqueue(F.incoming, { amount = ev.amount, src = src, unknown = unknown, expires = now + 200 })
  return false
end

-- Preserve the customary keys unless two different kinds actually share a label.
local function ability_key(abilities, label, kind)
  local key = label
  while abilities[key] and (abilities[key].kind ~= kind or abilities[key].name ~= label) do
    key = key .. " (" .. kind .. ")"
  end
  return key
end

local function outgoing_hit(f, a, pet, ev, sec, now, critical)
  local amount, field = ev.amount, hit_field[ev.kind]
  a.damage, a.hits, a[field] = a.damage + amount, a.hits + 1, a[field] + 1
  if critical then
    a.crits = a.crits + 1
    local key = ev.kind == "spell" and "spell_crits" or "melee_crits"
    a[key] = a[key] + 1
  end
  if amount > a.max then a.max, a.max_ability = amount, ev.ability end
  a.first, a.last = a.first or now, now
  if pet then a.pet = a.pet + amount end
  local key = ev.ability or "?"
  if ev.kind == "melee" then key = key:sub(1, 1):upper() .. key:sub(2) end
  if pet then key = "Pet: " .. key end
  local label = key
  key = ability_key(a.abilities, label, ev.kind)
  local ab = a.abilities[key]
  if not ab then
    ab = { name = label, kind = ev.kind, damage = 0, hits = 0, max = 0 }
    a.abilities[key] = ab
  end
  ab.damage, ab.hits, ab.max = ab.damage + amount, ab.hits + 1, math.max(ab.max, amount)
  bucket(a.timeline, sec, amount)
  bucket(f.timeline, sec, amount)
  f.total = f.total + amount
end

local anonymous = { side = "enemy" }

-- A locked target is the canonical NPC name. Never infer it for a line missing the opponent.
-- Report why a line was skipped for the capture audit; only a counted hit has a direction.
function fights.event(F, ev, now, ctx)
  if not ev then return false, "ignored" end
  if ev.amount and ev.amount <= 0 then return false, "ignored" end
  if ev.kind == "death" then return death(F, ev, now, ctx) end
  if ev.kind == "resist" then
    if ctx.target then return false, "other_target" end
    return attempt(F, now, "resists", ctx.me, ctx.classify(ctx.me).class)
  end
  local src = name(ev.src, ctx)
  local si = ev.unknown and anonymous or ctx.classify(src)
  if ev.owner then
    local owner = name(ev.owner, ctx)
    local oi = ctx.classify(owner)
    si = { side = oi.side, name = src, owner = oi.name or owner, reason = oi.reason }
  end
  src = si.name or src
  if ev.kind == "crit" then
    if not ours(si) then return false, rejection(si) end
    enqueue(F.pending, { expires = now + 1000, src = src, amount = ev.amount, what = ev.what })
    return false, "pending"
  end
  local dst = name(ev.dst, ctx)
  local di = ctx.classify(dst)
  dst = di.name or dst
  local outgoing = ours(si) and di.side == "enemy"
  local incoming = si.side == "enemy" and ours(di)
  local target = di.side == "enemy" and dst or src
  local f = F.current
  local critical = outgoing and match_crit(F, src, ev, now)
  if ctx.target and (ev.unknown or target ~= ctx.target) then return false, "other_target", nil, critical end
  if not outgoing and not incoming then
    local reason = rejection(si, di)
    -- Continuing damage by outsiders on the same tracked NPC can bridge a short group pause.
    -- Never start a fight, add time to its DPS denominator or give credit for the outsider's damage.
    local m = f and f.mobs[dst]
    if m and reason == "outside" and hit_field[ev.kind] and ev.amount and
        di.side == "enemy" and not m.killed and not (m.id and di.id and m.id ~= di.id) then
      f.observed = now
    end
    return false, reason
  end
  local who, pet, class
  if outgoing then
    who, pet = credit(F, src, si)
    if not pet then class = si.class end
  else
    who, pet = credit(F, dst, di)
    if not pet then class = di.class end
  end
  if ev.kind == "miss" then
    if not outgoing then return false, "ignored" end
    return attempt(F, now, "misses", who, class, target)
  end
  if not hit_field[ev.kind] or not ev.amount then return false, "ignored" end
  if incoming and ev.kind == "spell" and di.side == "me" and duplicate(F, ev, src, now) then
    return false, "ignored"
  end
  f = f or start(F, now, ctx)
  f.last, f.kill_at, f.observed = now, nil, nil
  if ev.kind == "dot" then f.last_dot = now end
  local m = mob(f, target)
  local opponent = outgoing and di or si
  if m.id and opponent.id and m.id ~= opponent.id then m.ambiguous = true end
  m.id = opponent.id
  if m.killed then
    -- A new damaging exchange after death is evidence for another lifetime, not a second death notice.
    m.killed, m.killer, m.ambiguous = false, nil, true
  end
  if not ev.unknown then m.last = now end
  flush_attempts(F, f, target, now)
  local a, sec = actor(f, who, class), second(f, now)
  if outgoing then
    outgoing_hit(f, a, pet, ev, sec, now, critical)
    m.taken = m.taken + ev.amount
  else
    a.taken, f.taken, m.dealt = a.taken + ev.amount, f.taken + ev.amount, m.dealt + ev.amount
    bucket(f.timeline, sec, 0)
  end
  F.rev = F.rev + 1
  return true, "counted", outgoing and "outgoing" or "incoming", critical
end

function fights.tick(F, now)
  expire(F.pending, now)
  expire(F.incoming, now)
  local f = F.current
  if not f then return nil end
  local deadline = f.last + F.idle_ms
  -- Six-second periodic ticks can arrive a poll or two late. Respect a deliberately shorter idle setting.
  if f.last_dot and F.idle_ms >= 6000 then deadline = math.max(deadline, f.last_dot + 8000) end
  if f.observed then deadline = math.max(deadline, math.min(f.observed + F.idle_ms, f.last + F.idle_ms + 6000)) end
  if f.kill_at then deadline = math.min(deadline, f.kill_at + F.after_kill_ms) end
  if now >= deadline then return fights.finish(F) end
end

function fights.finish(F)
  local f = F.current
  F.current, F.pending, F.incoming = nil, {}, {}
  if not f then return nil end
  f.name, f.extra = fights.title(f)
  f.duration = fights.duration(f)
  f.kill_at, f.last_dot, f.observed = nil, nil, nil
  for _, m in pairs(f.mobs) do m.last, m.id = nil, nil end
  table.insert(F.history, 1, f)
  changed_history(F)
  return f
end

local function active_seconds(a)
  if a.active_seconds then return a.active_seconds end
  if a.first and a.last then return math.max(1, (a.last - a.first) / 1000) end
end

local function by_value(x, y)
  if x.value ~= y.value then return x.value > y.value end
  return x.name < y.name
end

function fights.ranked(f, by)
  by = by or "damage"
  local dur = f.duration or fights.duration(f)
  local list = {}
  local total = by == "taken" and f.taken or f.total
  for _, a in pairs(f.actors) do
    if (a[by] or 0) > 0 or (by == "damage" and (a.misses > 0 or a.resists > 0)) then
      local swings = a.melee_hits + a.misses
      local row = {
        name = a.name, class = a.class, value = a[by], pct = total > 0 and a[by] / total * 100 or 0,
        dps = a.damage / dur, active_dps = a.damage / (active_seconds(a) or dur),
        participation_dps = a.damage / (a.participation_seconds or dur),
        max = a.max, max_ability = a.max_ability,
        accuracy = swings > 0 and a.melee_hits / swings * 100 or nil,
      }
      for _, k in ipairs(sums) do row[k] = a[k] end
      list[#list + 1] = row
    end
  end
  table.sort(list, by_value)
  return list
end

function fights.abilities(f, name)
  local a = f.actors[name]
  if not a then return {} end
  local list = {}
  local duration = f.duration or fights.duration(f)
  for key, ab in pairs(a.abilities) do
    list[#list + 1] = { name = key, kind = ab.kind, damage = ab.damage, hits = ab.hits, max = ab.max,
      avg = ab.hits > 0 and ab.damage / ab.hits or 0, pct = a.damage > 0 and ab.damage / a.damage * 100 or 0,
      dps = ab.damage / duration }
  end
  table.sort(list, function(x, y)
    if x.damage ~= y.damage then return x.damage > y.damage end
    return x.name < y.name
  end)
  return list
end

function fights.mobs(f)
  local list = {}
  for _, m in pairs(f.mobs) do list[#list + 1] = m end
  table.sort(list, function(x, y)
    if x.taken ~= y.taken then return x.taken > y.taken end
    return x.name < y.name
  end)
  return list
end

local function copy(t)
  local out = {}
  for k, v in pairs(t) do out[k] = v end
  return out
end

-- Completed rollups never change between fights. When overlaying a live fight, copy only rows it touches.
local function add(s, f, live, merging)
  local duration = f.duration or fights.duration(f)
  s.total, s.taken, s.kills = s.total + f.total, s.taken + f.taken, s.kills + f.kills
  if not merging then
    local scope = f.scope or "unknown"
    s.scope = s.scope and s.scope ~= scope and "mixed" or scope
    s.duration, s.count = s.duration + duration, s.count + 1
  end
  for _, victim in ipairs(f.deaths) do s.deaths[#s.deaths + 1] = victim end
  for name, a in pairs(f.actors) do
    if live and s.actors[name] then
      local b = copy(s.actors[name])
      b.abilities = copy(b.abilities)
      s.actors[name] = b
    end
    local b = actor(s, name, a.class)
    for _, k in ipairs(sums) do b[k] = b[k] + a[k] end
    if a.max > b.max then b.max, b.max_ability = a.max, a.max_ability end
    if a.damage > 0 then
      if merging then
        b.first, b.last = b.first or a.first, a.last or b.last
      else
        b.participation_seconds = (b.participation_seconds or 0) + duration
        b.active_seconds = (b.active_seconds or 0) + (active_seconds(a) or duration)
      end
    end
    for _, ab in pairs(a.abilities) do
      local key = ability_key(b.abilities, ab.name, ab.kind)
      local c = b.abilities[key]
      if not c then
        b.abilities[key] = copy(ab)
      else
        if live then c = copy(c) b.abilities[key] = c end
        c.damage, c.hits, c.max = c.damage + ab.damage, c.hits + ab.hits, math.max(c.max, ab.max)
      end
    end
  end
  for name, m in pairs(f.mobs) do
    if live and s.mobs[name] then s.mobs[name] = copy(s.mobs[name]) end
    local n = mob(s, name)
    n.taken, n.dealt, n.kills = n.taken + m.taken, n.dealt + m.dealt, n.kills + m.kills
    n.killed, n.killer = m.killed, m.killer
    n.ambiguous = m.ambiguous or n.ambiguous or n.kills > 1 or nil
  end
end

-- Both ranges include the live fight. The login view excludes fights restored from an earlier run.
function fights.session(F, login_only)
  local id = login_only and -1 or 0
  local base = F.rollups[id]
  if not base then
    base = empty(id)
    base.name, base.extra = login_only and "This Login" or "Saved History", 0
    base.count, base.duration = 0, 0
    for i = #F.history, 1, -1 do
      local f = F.history[i]
      if not login_only or f.login then add(base, f) end
    end
    F.rollups[id] = base
  end
  if not F.current and base.count > 0 then return base end
  local s = copy(base)
  if F.current then
    s.actors, s.mobs, s.deaths = copy(base.actors), copy(base.mobs), copy(base.deaths)
    add(s, F.current, true)
  end
  s.duration = math.max(1, s.duration)
  return s
end

-- Shift the existing whole-second buckets into the older segment's timebase. Durations still use milliseconds.
local function add_timeline(dst, src, shift)
  for i = math.max(1, 1 - shift), math.min(#src, fights.TIMELINE_MAX - shift) do
    if src[i] ~= 0 then bucket(dst, i + shift, src[i]) end
  end
end

function fights.merge(F, id)
  local at
  for i, f in ipairs(F.history) do if f.id == id then at = i break end end
  if not at or not F.history[at + 1] then return nil, "Select a finished fight with an older neighbor." end
  local newer, older = F.history[at], F.history[at + 1]
  if not older.login or not newer.login then return nil, "Only fights from this login can be merged." end
  if older.zone ~= newer.zone or older.me ~= newer.me then return nil, "Different zone or character." end
  if older.scope ~= newer.scope or older.target ~= newer.target or older.merge_pets ~= newer.merge_pets then
    return nil, "Different scope, target or pet settings."
  end
  if older.last > newer.start then return nil, "Fight clocks overlap." end
  local f = empty(newer.id)
  f.scope, f.target, f.login, f.merge_pets = newer.scope, newer.target, true, newer.merge_pets
  f.start, f.last, f.wall, f.zone, f.me = older.start, newer.last, older.wall, newer.zone, newer.me
  f.duration = fights.duration(f)
  local size = math.floor((f.last - f.start) / 1000) + 1
  f.offset = math.max(older.offset, size - fights.TIMELINE_MAX)
  if newer.offset > 0 then
    -- Don't fill already-discarded seconds of the newer graph with invented zeroes.
    f.offset = math.max(f.offset, math.floor((newer.start - f.start) / 1000) + newer.offset)
  end
  for _, part in ipairs({ older, newer }) do
    add(f, part, false, true)
    local shift = math.floor((part.start - f.start) / 1000) + part.offset - f.offset
    add_timeline(f.timeline, part.timeline, shift)
    for name, a in pairs(part.actors) do add_timeline(f.actors[name].timeline, a.timeline, shift) end
  end
  bucket(f.timeline, size - f.offset, 0)
  f.name, f.extra = fights.title(f)
  F.history[at] = f
  table.remove(F.history, at + 1)
  changed_history(F)
  return f
end

function fights.configure(F, opts)
  if opts.idle_ms then F.idle_ms = opts.idle_ms end
  if opts.max_history then F.max_history = opts.max_history end
  if opts.merge_pets ~= nil then F.merge_pets = opts.merge_pets end
  if #F.history > F.max_history then changed_history(F) else F.rev = F.rev + 1 end
end

function fights.clear(F)
  F.history, F.current, F.pending, F.incoming = {}, nil, {}, {}
  changed_history(F)
end

function fights.remove(F, id)
  for i, f in ipairs(F.history) do
    if f.id == id then
      table.remove(F.history, i)
      changed_history(F)
      return true
    end
  end
  return false
end

function fights.find(F, id)
  if F.current and F.current.id == id then return F.current end
  for _, f in ipairs(F.history) do if f.id == id then return f end end
  return nil
end

-- Saved numbers can be floats. Keep integer fields exact even after decoding as doubles, with room to
-- sum all 60 fights in a Lua integer. In particular %d throws on fractional values and infinity.
local MAX_EXACT = 9007199254740991
local function number(n)
  return type(n) == "number" and n >= 0 and n <= MAX_EXACT
end

local function whole(n)
  return number(n) and n % 1 == 0
end

local function timeline(t)
  if type(t) ~= "table" or #t > fights.TIMELINE_MAX then return {} end
  for i = 1, #t do if not whole(t[i]) then return {} end end
  return t
end

-- Legacy fights have total hits and typed abilities, but no split counts or scope.
-- Recover what those records prove, without reclassifying old unpaired critical notices.
local function restore_fight(f)
  if type(f) ~= "table" or type(f.actors) ~= "table" or type(f.mobs) ~= "table" or
      not whole(f.total) or not whole(f.id) or f.id < 1 then return false end
  f.id = math.floor(f.id)
  if f.taken == nil then f.taken = 0 end
  if f.kills == nil then f.kills = 0 end
  if not whole(f.taken) or not whole(f.kills) then return false end
  if not number(f.duration) or f.duration > MAX_EXACT / 1000 then f.duration = nil end
  if not number(f.start) or not number(f.last) or f.last < f.start then
    if not f.duration then return false end
    f.start, f.last = 0, f.duration * 1000
  end
  if not f.duration or f.duration < 1 then f.duration = fights.duration(f) end
  -- os.date on Windows rejects out-of-range dates when loading damaged records.
  if not whole(f.wall) or f.wall >= 32503680000 then f.wall = nil end
  if not whole(f.offset) then f.offset = 0 end
  f.count = nil
  f.login, f.timeline = false, timeline(f.timeline)
  if type(f.scope) ~= "string" then f.scope = "unknown" end
  if type(f.target) ~= "string" then f.target = nil end
  if type(f.zone) ~= "string" then f.zone = "" end
  if type(f.deaths) ~= "table" then f.deaths = {} end
  for _, victim in ipairs(f.deaths) do if type(victim) ~= "string" then return false end end
  for key, m in pairs(f.mobs) do
    if type(key) ~= "string" or type(m) ~= "table" or not whole(m.taken) or not whole(m.dealt) then return false end
    m.name = key
    if not whole(m.kills) then m.kills = m.killed and 1 or 0 end
    if type(m.killer) ~= "string" then m.killer = nil end
  end
  for key, a in pairs(f.actors) do
    if type(key) ~= "string" or type(a) ~= "table" or type(a.abilities) ~= "table" then return false end
    local legacy = a.melee_hits == nil
    for _, k in ipairs(sums) do
      if a[k] == nil then a[k] = 0 end
      if not whole(a[k]) then return false end
    end
    if not whole(a.max) then a.max = 0 end
    if not whole(a.class) then a.class = nil end
    if type(a.max_ability) ~= "string" then a.max_ability = nil end
    if not number(a.first) or not number(a.last) or a.first > a.last then a.first, a.last = nil, nil end
    a.active_seconds, a.participation_seconds = nil, nil
    a.timeline, a.name = timeline(a.timeline), key
    for label, ab in pairs(a.abilities) do
      if type(label) ~= "string" or type(ab) ~= "table" or not hit_field[ab.kind] or
          not whole(ab.damage) or not whole(ab.hits) or not whole(ab.max) then return false end
      if type(ab.name) ~= "string" then ab.name = label end
      local field = hit_field[ab.kind]
      if legacy then
        a[field] = a[field] + ab.hits
        if not whole(a[field]) then return false end
      end
    end
  end
  if type(f.name) ~= "string" or not whole(f.extra) then f.name, f.extra = fights.title(f) end
  return true
end

function fights.restore(F, saved)
  if type(saved) ~= "table" then return end
  local out, seen = {}, {}
  for _, f in ipairs(saved) do
    if restore_fight(f) and not seen[f.id] then
      seen[f.id] = true
      out[#out + 1] = f
      F.next_id = math.max(F.next_id, f.id + 1)
      if #out == F.max_history then break end
    end
  end
  F.history = out
  changed_history(F)
end

return fights
