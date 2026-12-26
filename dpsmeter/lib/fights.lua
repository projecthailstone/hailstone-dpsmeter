-- Pure fight bookkeeping. The host supplies a monotonic millisecond clock and a classifier for chat names.
local parse = require('lib.parse')
local healing = require('lib.healing')
local recap = require('lib.recap')
local observations = require('lib.observations')
local support = require('lib.support')
local inbound = require('lib.incoming')
local evidence = require('lib.evidence')
local capture = require('lib.capture')
local fights = { TIMELINE_MAX = 900, POINT_LIMIT = 5000000 }
fights.cast = evidence.cast

local hit_field = { melee = "melee_hits", spell = "spell_hits", dot = "dot_ticks", ds = "shield_hits" }
-- Only these kinds pair with a crit notice (match_crit); DoT ticks and shields never report one.
local can_crit = { melee = true, spell = true }
-- A crit notice and its hit arrive within this many milliseconds of each other, in either order.
local CRIT_PAIR_MS = 1000
-- A riposte's counterattack and the riposte report come from one server call; this allows for a late poll.
local RIPOSTE_PAIR_MS = 1000
-- The ability a counterattack is moved to, and its lower-case form for an actor's largest hit.
local RIPOSTE, RIPOSTE_VERB = "Riposte", "riposte"
-- The verbs of a weapon swing, the only kind of counterattack (the client's damage_verb: slashing, blunt, piercing,
-- hand to hand). A riposte can add special attacks after it (zone/attack.cpp DoRiposte: a return special attack such
-- as a monk's Return Kick, which can trigger more, like Technique of Master Wu's extra kicks): kick, strike (Dragon
-- Punch, Eagle Strike, Tiger Claw), bash, backstab, frenzy. Those, and ranged hits, are passed over. Under an
-- illusion of a non-player race, hand to hand takes that race's verb (claw, bite ...): such a counterattack is not
-- recognised, so it stays where it is.
local WEAPON_VERBS = { slash = true, crush = true, pierce = true, punch = true }
-- The swings kept for one riposte: the counterattack, a second one, a return special attack and its extra attacks.
-- Only the latest weapon swing is moved; a second counterattack can't be told apart from the player's own round.
local RIPOSTE_CHAIN_MAX = 8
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
    recent = {},    -- hits without a crit yet, for a notice that follows its hit; never saved on disk
    swings = {},    -- the player's latest melee swings on one NPC, for a riposte report; never saved on disk
    incoming = {},  -- opposite forms of an incoming spell report can describe the same damage
    rollups = {},
  }
end

local function actor(f, name, class)
  local a = f.actors[name]
  if not a then
    -- crit_damage is kept apart from sums: nil marks a restored fight that predates it (unknown, not zero).
    a = { name = name, max = 0, abilities = {}, timeline = {}, crit_damage = 0,
      healing = 0, received = 0, heal_timeline = {}, received_timeline = {}, taken_timeline = {} }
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
  return { id = id, total = 0, taken = 0, healing = 0, kills = 0, deaths = {}, actors = {}, mobs = {},
    timeline = {}, heal_timeline = {}, taken_timeline = {}, offset = 0 }
end

local function start(F, now, ctx)
  local f = empty(F.next_id)
  f.start, f.last, f.wall, f.zone, f.me = now, now, ctx.wall, ctx.zone, ctx.me
  f.scope, f.target, f.login, f.merge_pets = ctx.scope or "group", ctx.target, true, F.merge_pets
  f.resists_available, f.grace_healing = not ctx.target, 0
  evidence.start(F, f)
  local counters = capture.new()
  f.diagnostics = counters.rows
  for _, p in ipairs(F.pending) do
    if p.what and p.expires >= now then counters.unpaired.count = counters.unpaired.count + 1 end
    if p.field == "resists" and p.expires >= now then counters.resist.count = counters.resist.count + 1 end
  end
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
    slide(f.taken_timeline, n)
    slide(f.heal_timeline, n)
    for _, a in pairs(f.actors) do
      slide(a.timeline, n)
      slide(a.taken_timeline, n)
      slide(a.heal_timeline, n)
      slide(a.received_timeline, n)
    end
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

local function copy(t)
  local out = {}
  for k, v in pairs(t) do out[k] = v end
  return out
end

-- One raid member can have four independent graphs. Bound their combined allocation even
-- when long runs of zeros fit easily on disk. A replacement preserves the history cache's
-- invariant that a finished fight never changes under its key.
local function without_graphs(old)
  local f = copy(old)
  f.graph_omitted, f.actors = true, {}
  f.timeline, f.heal_timeline, f.taken_timeline = {}, {}, {}
  for name, actor_row in pairs(old.actors) do
    local a = copy(actor_row)
    a.timeline, a.taken_timeline, a.heal_timeline, a.received_timeline = {}, {}, {}, {}
    f.actors[name] = a
  end
  return f
end

-- Dense raids retain thousands of extra Lua tables. Reserve some of the
-- five-million-sample memory allowance for those summaries before keeping
-- graphs. Finished entries are immutable, so count the detailed rows once.
local costs = setmetatable({}, { __mode = "k" })
local function detail_cost(f)
  if costs[f] then return costs[f] end
  local n = f.recap_size or 0
  for _, a in pairs(f.actors) do
    for _ in pairs(a.abilities) do n = n + 1 end
    if a.heals then
      for _, spells in pairs(a.heals) do
        for _ in pairs(spells) do n = n + 1 end
      end
    end
  end
  costs[f] = 16 * n
  return costs[f]
end

local function changed_history(F)
  while #F.history > F.max_history do table.remove(F.history) end
  local remaining, links = fights.POINT_LIMIT, evidence.HISTORY_LIMIT
  for i, f in ipairs(F.history) do
    remaining = remaining - detail_cost(f)
    if f.evidence then
      local e = f.evidence
      local records = #e.outgoing + #e.incoming + #e.casts + #e.rejected
      links = links - records
      if links < 0 then
        f = copy(f)
        f.evidence, f.evidence_omitted = nil, true
        F.history[i] = f
      else
        remaining = remaining - 24 * records
      end
    end
  end
  for i, f in ipairs(F.history) do
    local n = #f.timeline + #f.heal_timeline + #f.taken_timeline
    for _, a in pairs(f.actors) do
      n = n + #a.timeline + #a.taken_timeline + #a.heal_timeline + #a.received_timeline
    end
    remaining = remaining - n
    if remaining < 0 and n > 0 then F.history[i] = without_graphs(f) end
  end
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
    recap.death(F, f, now, victim, name(ev.killer, ctx))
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

-- The notice type ("melee", "blast" or "heal") that can mark a hit of this kind as critical.
local function crit_what(kind) return kind == "spell" and "blast" or kind end

-- Crit notices arrive separately, sometimes without a matching hit. Never add the banner amount.
-- Match the unmerged actor so a pet's crit can't attach to a hit by its owner.
-- Most notices come before their hit; the player's own melee hit comes first and its notice after (recall_crit).
local function match_crit(F, src, ev, now)
  if ev.kind ~= "melee" and ev.kind ~= "spell" and ev.kind ~= "heal" then return false end
  local what = crit_what(ev.kind)
  local label = ev.kind == "spell" and ev.ability ~= "Spells" and ev.ability or nil
  local fallback
  for i, p in ipairs(F.pending) do
    if p.what == what and p.src == src and p.amount == ev.amount and p.expires >= now then
      -- Keep a conflicting named notice for the right spell, even at identical damage.
      if p.ability == label then table.remove(F.pending, i) return true end
      if not label or not p.ability then fallback = fallback or i end
    end
  end
  if fallback then table.remove(F.pending, fallback) return true end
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

local function ability(a, label, kind)
  local key = ability_key(a.abilities, label, kind)
  local ab = a.abilities[key]
  if not ab then
    ab = { name = label, kind = kind, damage = 0, hits = 0, max = 0, crit_damage = 0 }
    a.abilities[key] = ab
  end
  return ab
end

local function count_attempt(a, field, spell)
  a[field] = a[field] + 1
  if spell then
    local ab = ability(a, spell, "spell")
    ab.resists = (ab.resists or 0) + 1
  end
end

local function attempt(F, now, field, who, class, target, spell)
  local f = F.current
  if not f or (target and (not f.mobs[target] or f.mobs[target].killed)) then
    enqueue(F.pending, { expires = now + F.idle_ms, field = field, who = who, class = class, target = target,
      spell = spell })
    return false, "pending"
  end
  count_attempt(actor(f, who, class), field, spell)
  F.rev = F.rev + 1
  return true, "counted"
end

-- A miss alone must not create a fight or a mob. Keep opening avoids in the
-- bounded attempt queue until that attacker first deals or takes damage.
local function flush_attempts(F, f, target, now)
  for i = #F.pending, 1, -1 do
    local p = F.pending[i]
    if p.avoid and p.target == target and p.expires >= now then
      inbound.avoid(f.mobs[target], p.avoid)
      evidence.incoming(F, p.victim, target, p.avoid)
      if p.opening then recap.miss(F, f, p.victim) end
      table.remove(F.pending, i)
    elseif p.field and (not p.target or p.target == target) and p.expires >= now then
      count_attempt(actor(f, p.who, p.class), p.field, p.spell)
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
        -- Each unnamed report remembers the largest hit before it. Replay
        -- later reports in the bounded pairing window, since they too can move.
        local largest = p.previous_max
        for j = i, #F.incoming do
          local later = F.incoming[j]
          if later.unknown then
            later.previous_max = largest
            largest = math.max(largest, later.amount)
          end
        end
        inbound.unhit(m, ev.amount, largest)
        m.dealt = m.dealt - ev.amount
        if m.dealt == 0 then f.mobs[p.src] = nil end
        local named = mob(f, src)
        named.dealt, named.last = named.dealt + ev.amount, now
        inbound.hit(named, ev)
        evidence.rename_spell(F, src, ev, largest)
        flush_attempts(F, f, src, now)
        F.rev = F.rev + 1
      end
      return true
    end
  end
  local previous = unknown and inbound.unknown_max(F.current and F.current.mobs[src])
  enqueue(F.incoming, { amount = ev.amount, src = src, unknown = unknown, previous_max = previous, expires = now + 200 })
  return false
end

local function mark_crit(a, ab, kind, amount)
  a.crits = a.crits + 1
  local key = kind == "spell" and "spell_crits" or "melee_crits"
  a[key] = a[key] + 1
  a.crit_damage = a.crit_damage + amount
  ab.crit_damage = ab.crit_damage + amount
end

-- Keep the player's uncritical melee hit briefly, so a crit notice that follows it can still mark it.
-- seen.a and seen.ab stay nil for a hit that was not counted (another target); the notice is still consumed.
local function remember_hit(F, src, ev, now)
  local seen = { expires = now + CRIT_PAIR_MS, src = src, amount = ev.amount, what = crit_what(ev.kind),
    kind = ev.kind }
  enqueue(F.recent, seen)
  return seen
end

-- Keep the match keys until their original expiry, without retaining a finished or cleared fight.
-- A late notice for one of these hits must not get queued for the next fight.
local function detach_hits(F)
  for _, h in ipairs(F.recent) do
    h.f, h.a, h.ab, h.swing, h.link, h.closed = nil, nil, nil, nil, nil, true
  end
end

-- A notice after its hit: prefer the closest earlier match, including a hit on a filtered target.
local function recall_crit(F, src, ev, now)
  for i = #F.recent, 1, -1 do
    local h = F.recent[i]
    if h.what == ev.what and h.src == src and h.amount == ev.amount and h.expires >= now then
      table.remove(F.recent, i)
      if h.closed then return "unpaired" end
      if h.a and h.f == F.current then
        mark_crit(h.a, h.ab, h.kind, h.amount)
        evidence.critical(h.link, h.amount)
        if h.swing then h.swing.critical = true end
        F.rev = F.rev + 1
      end
      return "paired"
    end
  end
end

-- A riposte's counterattack is a plain melee line. The server swings back first and reports the riposte after it
-- (zone/attack.cpp DoAttack, then DoRiposte): the weapon counterattack, then any return special attack. So the
-- player's last weapon swing on that NPC before the report, past any special attacks, with no other attack on the
-- player in between, was the counterattack. A miss is remembered too (s.ab nil), so it is never taken for an
-- earlier hit; "You cannot see your target." means there was no counterattack at all.
local function remember_swing(F, now, target, verb, hit)
  local list = F.swings
  if list[1] and list[1].target ~= target then list = {} end
  if #list >= RIPOSTE_CHAIN_MAX then table.remove(list, 1) end
  local s = { expires = now + RIPOSTE_PAIR_MS, target = target, verb = verb }
  if hit then
    for k, v in pairs(hit) do s[k] = v end
    if hit.seen then hit.seen.swing = s end
  end
  list[#list + 1] = s
  F.swings = list
end

-- The weapon counterattack for a riposte report: the latest weapon swing, past any special attacks after it.
local function counterattack(F)
  for i = #F.swings, 1, -1 do
    local s = F.swings[i]
    if WEAPON_VERBS[s.verb] then return s end
  end
end

local function ability_slot(a, ab)
  for key, v in pairs(a.abilities) do
    if v == ab then return key end
  end
end

-- Only the latest weapon swing can move. No later swing of that ability can
-- have landed, so its previous maximum is still exact, including ties.
local function move_to_riposte(s)
  local a, from, amount = s.a, s.ab, s.amount
  local to = ability(a, RIPOSTE, "melee")
  from.damage, from.hits, from.max = from.damage - amount, from.hits - 1, s.previous_max
  to.damage, to.hits, to.max = to.damage + amount, to.hits + 1, math.max(to.max, amount)
  if s.critical then
    from.crit_damage, to.crit_damage = from.crit_damage - amount, to.crit_damage + amount
  end
  if from.hits == 0 then
    local key = ability_slot(a, from)
    if key then a.abilities[key] = nil end
  end
  if s.set_max and a.max == amount then a.max_ability = RIPOSTE_VERB end
  if s.seen then s.seen.ab = to end
end

-- The player riposted an attack by target: relabel the counterattack that came just before, if it hit.
local function riposte(F, target, now)
  local s = counterattack(F)
  F.swings = {}
  if not (s and s.ab and s.target == target and s.expires >= now and s.f == F.current) then return end
  move_to_riposte(s)
  evidence.riposte(F, s)
  F.rev = F.rev + 1
end

local function outgoing_hit(f, a, pet, ev, sec, now, critical)
  local amount, field = ev.amount, hit_field[ev.kind]
  a.damage, a.hits, a[field] = a.damage + amount, a.hits + 1, a[field] + 1
  if amount > a.max then a.max, a.max_ability = amount, ev.skill or ev.ability end
  a.first, a.last = a.first or now, now
  if pet then a.pet = a.pet + amount end
  -- ev.skill: the exact special attack, when the script could read it from the packet (lib/skills.lua).
  local key = ev.skill or ev.ability or "?"
  if ev.kind == "melee" and not ev.skill then key = key:sub(1, 1):upper() .. key:sub(2) end
  if pet then key = "Pet: " .. key end
  local ab = ability(a, key, ev.kind)
  local previous_max = ab.max
  ab.damage, ab.hits, ab.max = ab.damage + amount, ab.hits + 1, math.max(ab.max, amount)
  if critical then mark_crit(a, ab, ev.kind, amount) end
  bucket(a.timeline, sec, amount)
  bucket(f.timeline, sec, amount)
  f.total = f.total + amount
  return ab, previous_max
end

local anonymous = { side = "enemy" }
local unknown_healer = { side = "friend" }

-- Healing can land between exchanges or during the idle grace period. It never starts a pull, prolongs
-- one or moves its damage clock. With focus set, a recipient must already be in the selected encounter.
local function heal(F, ev, now, ctx, src, si, dst, di)
  local f = F.current
  if not f or not ev.amount then return false, "ignored" end
  if not ours(si) or not ours(di) then return false, rejection(si, di) end
  local recipient, target_pet = credit(F, dst, di)
  local caster, pet = credit(F, src, si)
  local paired = match_crit(F, src, ev, now)
  if ctx.target and not f.actors[recipient] then return false, "other_target", nil, paired end
  local a = actor(f, caster, not pet and si.class)
  local b = actor(f, recipient, not target_pet and di.class)
  local sec = second(f, now)
  healing.record(f, a, b, ev, now, paired)
  bucket(f.heal_timeline, sec, ev.amount)
  bucket(a.heal_timeline, sec, ev.amount)
  bucket(b.received_timeline, sec, ev.amount)
  recap.heal(F, now, dst, src, ev)
  F.rev = F.rev + 1
  return true, "counted", "healing", paired, dst
end

-- A locked target is the canonical NPC name. Never infer it for a line missing the opponent.
-- Report why a line was skipped for the capture audit; only a counted hit has a direction.
local function process_event(F, ev, now, ctx)
  if not ev then return false, "ignored" end
  ev.ambiguous = nil
  if ev.amount and ev.amount <= 0 then return false, "ignored" end
  if ev.kind == "death" then return death(F, ev, now, ctx) end
  if ev.kind == "noface" then
    F.swings = {}
    return false, "ignored"
  end
  if ev.kind == "resist" then
    if ctx.target then return false, "other_target" end
    return attempt(F, now, "resists", ctx.me, ctx.classify(ctx.me).class, nil, ev.ability)
  end
  local src = name(ev.src, ctx)
  local si = ev.unknown and (ev.kind == "heal" and unknown_healer or anonymous) or ctx.classify(src)
  if ev.owner then
    local owner = name(ev.owner, ctx)
    local oi = ctx.classify(owner)
    si = { side = oi.side, name = src, owner = oi.name or owner, reason = oi.reason,
      attribution = "Explicit owner" }
  end
  src = si.name or src
  if ev.kind == "crit" then
    if ev.what == "heal" and not F.current then return false, "ignored" end
    if not ours(si) then return false, rejection(si) end
    local reason = recall_crit(F, src, ev, now)
    if reason then return false, reason end
    enqueue(F.pending, { expires = now + CRIT_PAIR_MS, src = src, amount = ev.amount, what = ev.what,
      ability = ev.ability })
    return false, "pending"
  end
  local dst = name(ev.dst, ctx)
  local di
  if ev.kind == "heal" and dst == "your pet" then
    di = { side = "friend", owner = ctx.me }
  else
    di = ctx.classify(dst)
  end
  dst = di.name or dst
  if ev.kind == "heal" then return heal(F, ev, now, ctx, src, si, dst, di) end
  local outgoing = ours(si) and di.side == "enemy"
  local incoming = si.side == "enemy" and ours(di)
  local target = di.side == "enemy" and dst or src
  local f = F.current
  local critical = outgoing and match_crit(F, src, ev, now)
  -- Only the player's own melee hit comes before its notice; the client draws it from OP_Damage.
  local seen = outgoing and not critical and ev.kind == "melee" and src == ctx.me and remember_hit(F, src, ev, now)
  -- Any other attack on the player ends the counterattack window; a riposte report closes it.
  if incoming and di.side == "me" and (ev.kind == "melee" or ev.kind == "miss") then
    if ev.kind == "miss" and ev.how == RIPOSTE_VERB then riposte(F, src, now) else F.swings = {} end
  end
  if ctx.target and (ev.unknown or target ~= ctx.target) then
    -- A swing at an unfocused NPC is still the player's latest; an older one must not take its riposte.
    if outgoing and src == ctx.me and (ev.kind == "melee" or ev.kind == "miss") then F.swings = {} end
    return false, "other_target", nil, critical
  end
  if not outgoing and not incoming then
    local reason = rejection(si, di)
    if si.reason == "ambiguous" or di.reason == "ambiguous" then
      ev.ambiguous = true
      evidence.reject(f, si.reason == "ambiguous" and src or dst, "Ambiguous identity", ev.amount)
    elseif reason == "unresolved_pet" then
      evidence.reject(f, si.reason == "unresolved_pet" and src or dst, "Unknown pet owner", ev.amount)
    end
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
    if incoming then
      if f then recap.miss(F, f, dst) end
      if f and f.mobs[target] then
        inbound.avoid(f.mobs[target], ev)
        evidence.incoming(F, dst, target, ev)
      else
        enqueue(F.pending, { expires = now + F.idle_ms, target = target, avoid = ev, victim = dst, opening = not f })
      end
    end
    if not outgoing then return false, "ignored" end
    if src == ctx.me then remember_swing(F, now, target, ev.ability) end
    return attempt(F, now, "misses", who, class, target)
  end
  if not hit_field[ev.kind] or not ev.amount then return false, "ignored" end
  if incoming and ev.kind == "spell" and di.side == "me" and duplicate(F, ev, src, now) then
    if not ev.unknown then recap.hit(F, now, dst, src, ev, true) end
    return false, "ignored"
  end
  f = f or start(F, now, ctx)
  f.last, f.kill_at, f.observed = now, nil, nil
  f.grace_healing = 0
  if ev.kind == "dot" then f.last_dot = now end
  local m = mob(f, target)
  local opponent = outgoing and di or si
  if opponent.shared or (m.id and opponent.id and m.id ~= opponent.id) then m.ambiguous = true end
  m.id = opponent.id
  if m.killed then
    -- A new damaging exchange after death is evidence for another lifetime, not a second death notice.
    m.killed, m.killer, m.ambiguous = false, nil, true
  end
  if not ev.unknown then m.last = now end
  flush_attempts(F, f, target, now)
  local a, sec = actor(f, who, class), second(f, now)
  bucket(f.heal_timeline, sec, 0)
  bucket(f.taken_timeline, sec, incoming and ev.amount or 0)
  if outgoing then
    local set_max = ev.amount > a.max
    local ab, previous_max = outgoing_hit(f, a, pet, ev, sec, now, critical)
    local link, link_max = evidence.outgoing(F, src, si, who, target, ab, ev.amount, critical)
    if seen then seen.f, seen.a, seen.ab, seen.link = f, a, ab, link end
    if ev.kind == "melee" and src == ctx.me then
      remember_swing(F, now, target, ev.ability, { f = f, a = a, ab = ab, amount = ev.amount, critical = critical,
        set_max = set_max, previous_max = previous_max, seen = seen or nil, link = link, link_max = link_max })
    end
    m.taken = m.taken + ev.amount
  else
    a.taken, f.taken, m.dealt = a.taken + ev.amount, f.taken + ev.amount, m.dealt + ev.amount
    inbound.hit(m, ev)
    evidence.incoming(F, dst, src, ev)
    bucket(f.timeline, sec, 0)
    bucket(a.taken_timeline, sec, ev.amount)
    recap.hit(F, now, dst, src, ev, false)
  end
  F.rev = F.rev + 1
  return true, "counted", outgoing and "outgoing" or "incoming", critical, incoming and dst or nil
end

function fights.event(F, ev, now, ctx)
  local before, rev = F.current, F.rev
  local ok, reason, direction, paired, victim = process_event(F, ev, now, ctx)
  if F.current then
    -- An opening paired notice was already removed before start() counted the queue.
    local changed = capture.record(F.current.diagnostics, ev, ok, reason, direction, before and paired)
    if changed and F.rev == rev then F.rev = rev + 1 end
  end
  return ok, reason, direction, paired, victim
end

function fights.tick(F, now)
  expire(F.pending, now)
  expire(F.recent, now)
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
  recap.reset(F)
  detach_hits(F)
  F.current, F.pending, F.incoming, F.swings = nil, {}, {}, {}
  F.links = nil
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

-- Damage from the kinds that can crit, the base for "how much bigger is a crit than a normal hit".
local function crit_able_damage(a)
  local sum = 0
  for _, ab in pairs(a.abilities) do
    if can_crit[ab.kind] then sum = sum + ab.damage end
  end
  return sum
end

function fights.ranked(f, by)
  by = by or "damage"
  local dur = f.duration or fights.duration(f)
  if by == "healing" or by == "received" then return healing.rows(f, by, dur) end
  local list = {}
  local total = by == "taken" and f.taken or f.total
  for _, a in pairs(f.actors) do
    if (a[by] or 0) > 0 or (by == "damage" and (a.misses > 0 or a.resists > 0)) then
      local swings = a.melee_hits + a.misses
      local row = {
        name = a.name, class = a.class, value = a[by], pct = total > 0 and a[by] / total * 100 or 0,
        healing = a.healing, received = a.received,
        dps = a.damage / dur, active_dps = a.damage / (active_seconds(a) or dur),
        participation_dps = a.damage / (a.participation_seconds or dur),
        max = a.max, max_ability = a.max_ability,
        accuracy = not f.projected and swings > 0 and a.melee_hits / swings * 100 or nil,
        resists_available = f.resists_available == true and a.name == f.me,
      }
      for _, k in ipairs(sums) do row[k] = a[k] end
      if f.projected then row.active_dps, row.participation_dps = nil, nil end
      row.crit_damage = a.crit_damage
      if by == "damage" then row.crit_able_damage = crit_able_damage(a) end
      list[#list + 1] = row
    end
  end
  table.sort(list, by_value)
  return list
end

function fights.heal_spells(f, name, by, partner)
  return healing.rows(f, by or "healing", f.duration or fights.duration(f), name, "spells", partner)
end

function fights.heal_targets(f, name, by)
  return healing.rows(f, by or "healing", f.duration or fights.duration(f), name, "targets")
end

-- One NPC's attacks on our side by type, and its avoided attacks by result.
function fights.mob_attacks(f, name, victim)
  if victim then return inbound.list(inbound.victim(f, name, victim)) end
  return inbound.list(f.mobs[name])
end

function fights.abilities(f, name)
  local a = f.actors[name]
  if not a then return {} end
  local list = {}
  local duration = f.duration or fights.duration(f)
  for key, ab in pairs(a.abilities) do
    -- crit_pct stays nil for a kind that cannot crit and for a restored ability that predates crit damage.
    local known = can_crit[ab.kind] and ab.crit_damage
    list[#list + 1] = { name = key, kind = ab.kind, damage = ab.damage, hits = ab.hits, max = ab.max,
      resists = ab.resists or 0, resists_available = f.resists_available == true and name == f.me
        and ab.kind == "spell" and ab.name ~= "Spells" and not key:find("^Pet: "),
      avg = ab.hits > 0 and ab.damage / ab.hits or 0, pct = a.damage > 0 and ab.damage / a.damage * 100 or 0,
      dps = ab.damage / duration, crit_damage = known or nil,
      crit_pct = known and ab.damage > 0 and known / ab.damage * 100 or nil }
  end
  table.sort(list, function(x, y)
    if x.damage ~= y.damage then return x.damage > y.damage end
    return x.name < y.name
  end)
  return list
end

-- The NPC rows without their attack breakdowns, which the window reads one NPC at a time (fights.mob_attacks).
function fights.mobs(f)
  local list = {}
  for _, m in pairs(f.mobs) do
    local row = copy(m)
    row.attacks, row.avoided = nil, nil
    list[#list + 1] = row
  end
  table.sort(list, function(x, y)
    if x.taken ~= y.taken then return x.taken > y.taken end
    return x.name < y.name
  end)
  return list
end

-- A sum stays unknown (nil) once any part predates crit damage tracking.
local function add_known(x, y)
  if x and y then return x + y end
end

-- Completed rollups never change between fights. When overlaying a live fight, copy only rows it touches.
local function add(s, f, live, merging)
  local duration = f.duration or fights.duration(f)
  s.total, s.taken, s.kills = s.total + f.total, s.taken + f.taken, s.kills + f.kills
  s.healing = s.healing + (f.healing or 0)
  if merging then
    s.grace_healing = f.grace_healing
  elseif f.grace_healing ~= nil then
    s.grace_healing = (s.grace_healing or 0) + f.grace_healing
  end
  if not s.me then s.me = f.me end
  s.resists_available = s.resists_available ~= false and f.resists_available == true and s.me == f.me
  evidence.rollup(s, f, live, merging)
  capture.rollup(s, f, live)
  if f.healing == nil then s.healing_partial = true end
  recap.rollup(s, f, live, merging)
  observations.rollup(s, f, live)
  support.rollup(s, f, live)
  if not merging then
    local scope = f.scope or "unknown"
    s.scope = s.scope and s.scope ~= scope and "mixed" or scope
    if s.count == 0 then
      s.merge_pets, s.target = f.merge_pets, f.target
    else
      if s.merge_pets ~= f.merge_pets then s.mixed_pets, s.merge_pets = true, nil end
      if s.target ~= f.target then s.mixed_targets, s.target = true, nil end
    end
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
    healing.rollup(b, a, live, merging, copy)
    for _, k in ipairs(sums) do b[k] = b[k] + a[k] end
    b.crit_damage = add_known(b.crit_damage, a.crit_damage)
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
        if ab.resists then c.resists = (c.resists or 0) + ab.resists end
        c.crit_damage = add_known(c.crit_damage, ab.crit_damage)
      end
    end
  end
  for name, m in pairs(f.mobs) do
    if live and s.mobs[name] then s.mobs[name] = copy(s.mobs[name]) end
    local n = mob(s, name)
    n.taken, n.dealt, n.kills = n.taken + m.taken, n.dealt + m.dealt, n.kills + m.kills
    n.killed, n.killer = m.killed, m.killer
    n.ambiguous = m.ambiguous or n.ambiguous or n.kills > 1 or nil
    inbound.rollup(n, m, live, copy)
  end
end

-- Selections exclude the gaps and leave all history entries intact.
function fights.combine(list)
  local s = empty(-2)
  s.count, s.duration, s.name, s.extra = 0, 0, "Selected fights", 0
  for _, f in ipairs(list) do add(s, f) end
  s.duration = math.max(1, s.duration)
  return s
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
  f.graph_omitted = older.graph_omitted or newer.graph_omitted
  local size = math.floor((f.last - f.start) / 1000) + 1
  -- A tail heal may land after the last damage while the fight is still open.
  local graph_size = math.max(size, math.floor((newer.start - f.start) / 1000) + newer.offset + #newer.heal_timeline)
  f.offset = math.max(older.offset, graph_size - fights.TIMELINE_MAX)
  if newer.offset > 0 then
    -- Don't fill already-discarded seconds of the newer graph with invented zeroes.
    f.offset = math.max(f.offset, math.floor((newer.start - f.start) / 1000) + newer.offset)
  end
  add(f, older, false, true)
  add(f, newer, false, true)
  if not f.graph_omitted then
    for _, part in ipairs({ older, newer }) do
      local shift = math.floor((part.start - f.start) / 1000) + part.offset - f.offset
      add_timeline(f.timeline, part.timeline, shift)
      add_timeline(f.taken_timeline, part.taken_timeline, shift)
      add_timeline(f.heal_timeline, part.heal_timeline, shift)
      for name, a in pairs(part.actors) do
        local dst = f.actors[name]
        add_timeline(dst.timeline, a.timeline, shift)
        add_timeline(dst.heal_timeline, a.heal_timeline, shift)
        add_timeline(dst.received_timeline, a.received_timeline, shift)
        add_timeline(dst.taken_timeline, a.taken_timeline, shift)
      end
    end
    bucket(f.timeline, size - f.offset, 0)
    bucket(f.taken_timeline, size - f.offset, 0)
    bucket(f.heal_timeline, graph_size - f.offset, 0)
  end
  f.name, f.extra = fights.title(f)
  F.history[at] = f
  table.remove(F.history, at + 1)
  changed_history(F)
  return F.history[at]
end

function fights.configure(F, opts)
  if opts.idle_ms then F.idle_ms = opts.idle_ms end
  if opts.max_history then F.max_history = opts.max_history end
  if opts.merge_pets ~= nil then F.merge_pets = opts.merge_pets end
  if #F.history > F.max_history then changed_history(F) else F.rev = F.rev + 1 end
end

function fights.clear(F)
  recap.reset(F)
  detach_hits(F)
  F.history, F.current, F.pending, F.incoming, F.swings = {}, nil, {}, {}, {}
  F.links = nil
  changed_history(F)
end

function fights.correct_owner(F, id, source, owner, replacement)
  for i, f in ipairs(F.history) do
    if f.id == id then
      local next_fight, err = evidence.correct(f, source, owner, replacement)
      if not next_fight then return nil, err end
      F.history[i] = next_fight
      changed_history(F)
      return F.history[i]
    end
  end
  return nil, "Choose a finished fight."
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
  f.taken_timeline, f.heal_timeline = timeline(f.taken_timeline), timeline(f.heal_timeline)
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
    inbound.restore(m)
  end
  for key, a in pairs(f.actors) do
    if type(key) ~= "string" or type(a) ~= "table" or type(a.abilities) ~= "table" then return false end
    local legacy = a.melee_hits == nil
    for _, k in ipairs(sums) do
      if a[k] == nil then a[k] = 0 end
      if not whole(a[k]) then return false end
    end
    -- Older fights kept crit counts without crit damage. With no crit it is zero, otherwise unknown.
    if a.crit_damage == nil and a.crits == 0 then a.crit_damage = 0 end
    if a.crit_damage ~= nil and (not whole(a.crit_damage) or a.crit_damage > a.damage) then return false end
    if not whole(a.max) then a.max = 0 end
    if not whole(a.class) then a.class = nil end
    if type(a.max_ability) ~= "string" then a.max_ability = nil end
    if not number(a.first) or not number(a.last) or a.first > a.last then a.first, a.last = nil, nil end
    a.active_seconds, a.participation_seconds = nil, nil
    a.timeline, a.name = timeline(a.timeline), key
    a.heal_timeline, a.received_timeline = timeline(a.heal_timeline), timeline(a.received_timeline)
    a.taken_timeline = timeline(a.taken_timeline)
    for label, ab in pairs(a.abilities) do
      if type(label) ~= "string" or type(ab) ~= "table" or not hit_field[ab.kind] or
          not whole(ab.damage) or not whole(ab.hits) or not whole(ab.max) then return false end
      if type(ab.name) ~= "string" then ab.name = label end
      if ab.resists ~= nil and (not whole(ab.resists) or ab.resists > a.resists) then return false end
      if ab.crit_damage == nil and a.crits == 0 then ab.crit_damage = 0 end
      if ab.crit_damage ~= nil and (not whole(ab.crit_damage) or ab.crit_damage > ab.damage) then return false end
      local field = hit_field[ab.kind]
      if legacy then
        a[field] = a[field] + ab.hits
        if not whole(a[field]) then return false end
      end
    end
  end
  if not healing.valid(f, whole, number) or not recap.valid(f) then return false end
  if not observations.valid(f) or not support.valid(f) then return false end
  if not whole(f.grace_healing) or f.grace_healing > (f.healing or 0) then f.grace_healing = nil end
  if type(f.me) ~= "string" or f.target or f.resists_available ~= true then f.resists_available = false end
  if f.evidence ~= nil and not evidence.valid(f, whole, number) then f.evidence, f.evidence_omitted = nil, true end
  if not capture.valid(f.diagnostics, whole) then f.diagnostics = nil end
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
