-- Bounded combat summaries. Only cast starts keep an event order. The
-- mutable indexes belong to the active pull and are never written into history.
local incoming = require('lib.incoming')
local evidence = { ROW_LIMIT = 1536, CAST_LIMIT = 256, SPELL_LIMIT = 128, HISTORY_LIMIT = 32768 }
local hit_field = { melee = "melee_hits", spell = "spell_hits", dot = "dot_ticks", ds = "shield_hits" }

local function copy(t)
  local out = {}
  for k, v in pairs(t) do out[k] = v end
  return out
end

local function new()
  return { outgoing = {}, incoming = {}, casts = {}, counts = {}, rejected = {} }
end

function evidence.start(F, f)
  f.evidence = new()
  F.links = { outgoing = {}, incoming = {}, spells = 0 }
end

local function partial(e, field)
  e.partial, e[field .. "_partial"] = true, true
end

local function index(e, field, map, key)
  if map[key] then return map[key] end
  local list = e[field]
  if #list >= evidence.ROW_LIMIT then partial(e, field) return end
  local row = { damage = 0, max = 0, hits = 0 }
  map[key], list[#list + 1] = row, row
  return row
end

local function hit(r, amount)
  r.damage, r.hits, r.max = r.damage + amount, r.hits + 1, math.max(r.max, amount)
end

function evidence.critical(r, amount)
  if r then r.crits, r.crit_damage = r.crits + 1, r.crit_damage + amount end
end

local function damage(F, src, owner, actor, reason, target, ability, kind, amount, critical)
  local key = table.concat({ src, owner or "", actor, reason, target, ability, kind }, "\0")
  local r = index(F.current.evidence, "outgoing", F.links.outgoing, key)
  if not r then return end
  if not r.source then
    r.source, r.owner, r.actor, r.reason = src, owner, actor, reason
    r.target, r.ability, r.kind = target, ability, kind
    r.crits, r.crit_damage = 0, 0
  end
  local previous = r.max
  hit(r, amount)
  if critical then evidence.critical(r, amount) end
  return r, previous
end

function evidence.outgoing(F, src, si, actor, target, ab, amount, critical)
  local label = actor ~= src and ab.name:sub(6) or ab.name
  local reason = si.attribution or (si.owner and "Pet owner" or "Roster")
  return damage(F, src, si.owner, actor, reason, target, label, ab.kind, amount, critical)
end

-- A later crit notice must follow the same counterattack to the new row.
function evidence.riposte(F, s)
  local r = s.link
  if not r then return end
  r.damage, r.hits, r.max = r.damage - s.amount, r.hits - 1, s.link_max
  if s.critical then r.crits, r.crit_damage = r.crits - 1, r.crit_damage - s.amount end
  local to = damage(F, r.source, r.owner, r.actor, r.reason, r.target, "Riposte", "melee", s.amount, s.critical)
  if s.seen then s.seen.link = to end
end

function evidence.incoming(F, victim, attacker, ev)
  local kind, special = ev.kind == "miss" and "melee" or ev.kind, ev.special
  local label = incoming.label(ev)
  local key = table.concat({ victim, attacker, kind, label, special or "" }, "\0")
  local r = index(F.current.evidence, "incoming", F.links.incoming, key)
  if not r then return end
  if not r.victim then
    r.victim, r.attacker, r.kind, r.ability, r.special = victim, attacker, kind, label, special
    r.avoided = 0
    if ev.unknown then F.links.anonymous = r end
  end
  if ev.kind == "miss" then
    local result = incoming.result(ev)
    r.avoided = r.avoided + 1
    r.results = r.results or {}
    r.results[result] = (r.results[result] or 0) + 1
  else
    hit(r, ev.amount)
  end
end

function evidence.rename_spell(F, src, ev, largest)
  -- The duplicate detector pairs anonymous spells only on the player.
  local r = F.links.anonymous
  if r then r.hits, r.damage, r.max = r.hits - 1, r.damage - ev.amount, largest end
  evidence.incoming(F, F.current.me, src, ev)
end

function evidence.reject(f, name, reason, amount)
  if not f or not name then return end
  local list = f.evidence.rejected
  for _, r in ipairs(list) do
    if r.source == name and r.reason == reason then
      r.damage = r.damage + (amount or 0)
      return
    end
  end
  if #list < 64 then
    list[#list + 1] = { source = name, reason = reason, damage = amount or 0 }
  else
    f.evidence.rejected_partial = true
  end
end

-- Sample the player's casting state, never derive a hit from it. A cast already in
-- progress on the first observation is not a witnessed start.
function evidence.cast(F, p, hs, now)
  if not p or p.in_zone == false or (p.cur_hp and p.cur_hp <= 0) then
    F.cast, F.cast_spawn, F.cast_zone = nil, nil, nil
    return false
  end
  local id, previous = p.casting_spell_id, F.cast
  local same = F.cast_spawn == p.spawn_id and F.cast_zone == p.zone_id
  F.cast, F.cast_spawn, F.cast_zone = id, p.spawn_id, p.zone_id
  local f = F.current
  if not f or not same or not previous or type(id) ~= "number" or id <= 0 or id >= 0xffffffff
      or id == previous then return false end
  local spell = hs.spell and hs.spell(id)
  local name = spell and spell.name
  if not name or name == "" then name = "Spell " .. id end
  local e = f.evidence
  if not e.counts[name] and F.links.spells < evidence.SPELL_LIMIT then
    F.links.spells, e.counts[name] = F.links.spells + 1, 0
  end
  if e.counts[name] then e.counts[name] = e.counts[name] + 1 else e.casts_partial = true end
  if #e.casts < evidence.CAST_LIMIT then
    e.casts[#e.casts + 1] = { age = math.max(0, (now - f.start) / 1000), name = name, fight = f.id }
  else
    e.casts_partial = true
  end
  F.rev = F.rev + 1
  return true
end

local function append(dst, src, limit)
  local n = math.min(limit - #dst, #src)
  if n > 0 then table.move(src, 1, n, #dst + 1, dst) end
  return n < #src
end

-- A live session refreshes as often as the meter. Most reads need only the
-- totals and availability flags. Materialize the two large lists on demand
-- for inspection or export, leaving the completed-session cache untouched.
local function live_lists(e, base, from, limit)
  e.incoming, e.outgoing = nil, nil
  for _, field in ipairs({ "incoming", "outgoing" }) do
    if not from or from[field .. "_partial"] or #base[field] + #from[field] > limit then
      partial(e, field)
    end
  end
  return setmetatable(e, { __index = function(t, k)
    if k ~= "incoming" and k ~= "outgoing" then return nil end
    local list = table.move(base[k], 1, #base[k], 1, {})
    if from then append(list, from[k], limit) end
    t[k] = list
    return list
  end })
end

function evidence.rollup(s, f, live, merging)
  local from, e = f.evidence, s.evidence
  local limit = merging and evidence.ROW_LIMIT or evidence.HISTORY_LIMIT
  local overlay = live and e
  if not e then
    e = new()
  elseif live then
    e = live_lists(copy(e), e, from, limit)
    for _, k in ipairs({ "casts", "rejected" }) do
      e[k] = table.move(e[k], 1, #e[k], 1, {})
    end
    e.counts = copy(e.counts)
  end
  s.evidence = e
  if not from then
    partial(e, "outgoing")
    partial(e, "incoming")
    e.casts_partial = true
    return
  end
  if not overlay then
    for _, field in ipairs({ "incoming", "outgoing" }) do
      if append(e[field], from[field], limit) or from[field .. "_partial"] then partial(e, field) end
    end
  end
  if append(e.rejected, from.rejected, 64) or from.rejected_partial then e.rejected_partial = true end
  if from.changed then e.changed = true end
  local count = 0
  for _ in pairs(e.counts) do count = count + 1 end
  for name, n in pairs(from.counts) do
    if not e.counts[name] and count >= evidence.SPELL_LIMIT then
      e.casts_partial = true
    else
      if not e.counts[name] then count = count + 1 end
      e.counts[name] = (e.counts[name] or 0) + n
    end
  end
  local at = #e.casts
  if append(e.casts, from.casts, evidence.CAST_LIMIT) or from.casts_partial then e.casts_partial = true end
  if merging then
    for i = at + 1, #e.casts do
      local c = e.casts[i]
      e.casts[i] = { fight = s.id, age = c.age + (f.start - s.start) / 1000, name = c.name }
    end
  end
end

function evidence.victims(f)
  local list = {}
  for name, a in pairs(f.tanks or {}) do
    local row = copy(a)
    row.name = name
    list[#list + 1] = row
  end
  table.sort(list, function(a, b)
    if a.taken ~= b.taken then return a.taken > b.taken end
    return a.name < b.name
  end)
  return list
end

function evidence.attackers(f, victim)
  local e, list, by = f.evidence, {}, {}
  if not victim then
    for name, m in pairs(f.mobs) do
      if m.dealt > 0 then list[#list + 1] = { name = name, dealt = m.dealt } end
    end
  else
    if not e or e.incoming_partial then return nil, "Per-player breakdown unavailable" end
    for _, r in ipairs(e.incoming) do
      if r.victim == victim and r.hits + r.avoided > 0 then
        local row = by[r.attacker]
        if not row then
          row = { name = r.attacker, dealt = 0, avoided = 0 }
          by[r.attacker], list[#list + 1] = row, row
        end
        row.dealt, row.avoided = row.dealt + r.damage, row.avoided + r.avoided
      end
    end
  end
  table.sort(list, function(a, b)
    if a.dealt ~= b.dealt then return a.dealt > b.dealt end
    return a.name < b.name
  end)
  return list
end

local function label(r)
  return r.actor ~= r.source and "Pet: " .. r.ability or r.ability
end

function evidence.targets(f, actor, ability, pets)
  if not f.projected and (pets == "merged" or pets == "separate" or (f.evidence and f.evidence.changed)) then
    local view, problem = evidence.project(f, { pets = pets })
    if not view then return nil, problem end
    f = view
  end
  local e, list, by = f.evidence, {}, {}
  if not e or e.outgoing_partial then return nil, "Per-target breakdown unavailable" end
  local total = actor and f.actors[actor] and f.actors[actor].damage or f.total
  local ab = ability and actor and f.actors[actor] and f.actors[actor].abilities[ability]
  for _, r in ipairs(e.outgoing) do
    local matches = not ability or (ab and ab.kind == r.kind and ab.name == label(r))
        or (not ab and label(r) == ability)
    if r.damage > 0 and (not actor or r.actor == actor) and matches then
      local row = by[r.target]
      if not row then
        row = { name = r.target, damage = 0, hits = 0 }
        by[r.target], list[#list + 1] = row, row
      end
      row.damage, row.hits = row.damage + r.damage, row.hits + r.hits
    end
  end
  for _, r in ipairs(list) do
    r.pct = 100 * r.damage / math.max(1, total)
    r.target_pct = 100 * r.damage / math.max(1, f.mobs[r.name].taken)
  end
  table.sort(list, function(a, b)
    if a.damage ~= b.damage then return a.damage > b.damage end
    return a.name < b.name
  end)
  return list
end

function evidence.identities(f)
  local e, list, by = f.evidence, {}, {}
  if not e then return list end
  for _, r in ipairs(e.outgoing) do
    if r.hits > 0 then
      local key = table.concat({ r.source, r.owner or "", r.reason, r.override or "" }, "\0")
      local x = by[key]
      if not x then
        x = { source = r.source, owner = r.owner, override = r.override, reason = r.reason,
          correctable = r.owner ~= nil and not e.outgoing_partial and f.id > 0 and f.duration ~= nil,
          damage = 0 }
        by[key], list[#list + 1] = x, x
      end
      x.damage = x.damage + r.damage
    end
  end
  for _, r in ipairs(e.rejected) do list[#list + 1] = copy(r) end
  table.sort(list, function(a, b)
    if a.damage ~= b.damage then return a.damage > b.damage end
    if a.source ~= b.source then return a.source < b.source end
    return (a.owner or "") < (b.owner or "")
  end)
  return list
end

-- Corrections are view metadata on a replacement record. The immutable original
-- credit, targets, healing, defense and graph samples remain available for undo.
function evidence.correct(f, source, owner, replacement)
  local e = f.evidence
  if not e or e.outgoing_partial or not owner then return nil, "No complete pet record." end
  if replacement == owner or replacement == "" then replacement = nil end
  if replacement and (type(replacement) ~= "string" or replacement == source or
      (replacement ~= f.me and not f.actors[replacement])) then
    return nil, "Choose a participant in this fight."
  end
  local found, out = false, copy(e)
  out.outgoing, out.changed = {}, nil
  for i, r in ipairs(e.outgoing) do
    if replacement and r.source == replacement and r.owner then return nil, "Choose a player, not a pet." end
    if r.source == source and r.owner == owner then
      found, r = true, copy(r)
      r.override = replacement
    end
    if r.override then out.changed = true end
    out.outgoing[i] = r
  end
  if not found then return nil, "That pet and owner are not in this fight." end
  local next_fight = copy(f)
  next_fight.evidence = out
  return next_fight
end

-- The view can reconstruct damage and hit counts, but not a target-specific
-- graph, missed swings or per-player activity clocks from aggregate rows.
local function blank_actor(name, old)
  local a = old and copy(old) or { name = name, taken = 0, healing = 0, received = 0,
    heal_timeline = {}, received_timeline = {}, taken_timeline = {} }
  a.damage, a.hits, a.max, a.pet, a.crits, a.crit_damage = 0, 0, 0, 0, 0, 0
  a.melee_hits, a.spell_hits, a.dot_ticks, a.shield_hits, a.melee_crits, a.spell_crits = 0, 0, 0, 0, 0, 0
  a.abilities, a.timeline, a.misses, a.resists = {}, {}, 0, 0
  a.first, a.last, a.active_seconds, a.participation_seconds, a.max_ability = nil, nil, nil, nil, nil
  return a
end

local function include(a, r)
  local field, name = hit_field[r.kind], label(r)
  local key = name
  while a.abilities[key] and (a.abilities[key].kind ~= r.kind or a.abilities[key].name ~= name) do
    key = key .. " (" .. r.kind .. ")"
  end
  local ab = a.abilities[key] or { name = name, kind = r.kind, damage = 0, hits = 0, max = 0, crit_damage = 0 }
  a.abilities[key] = ab
  ab.damage, ab.hits, ab.max = ab.damage + r.damage, ab.hits + r.hits, math.max(ab.max, r.max)
  ab.crit_damage = ab.crit_damage + r.crit_damage
  a.damage, a.hits, a[field] = a.damage + r.damage, a.hits + r.hits, a[field] + r.hits
  if r.max > a.max then a.max, a.max_ability = r.max, name end
  if r.source ~= r.actor then a.pet = a.pet + r.damage end
  a.crit_damage, a.crits = a.crit_damage + r.crit_damage, a.crits + r.crits
  if r.kind == "melee" then a.melee_crits = a.melee_crits + r.crits
  elseif r.kind == "spell" then a.spell_crits = a.spell_crits + r.crits end
end

function evidence.project(f, opts)
  opts = opts or {}
  local e = f.evidence
  if not opts.target and opts.pets ~= "merged" and opts.pets ~= "separate"
      and (not e or not e.changed or e.outgoing_partial) then return f end
  if not e or e.outgoing_partial then return nil, "Per-target breakdown unavailable" end
  if opts.target and not f.mobs[opts.target] then return nil, "Unknown target." end
  local out = copy(f)
  out.total, out.actors, out.evidence, out.timeline = 0, {}, copy(e), {}
  out.evidence.outgoing, out.evidence.incoming = {}, e.incoming
  out.projected, out.resists_available, out.graph_omitted = true, false, true
  for name, a in pairs(f.actors) do out.actors[name] = blank_actor(name, a) end
  for _, r in ipairs(e.outgoing) do
    if r.hits > 0 and (not opts.target or r.target == opts.target) then
      local actor = r.actor
      if opts.pets == "separate" then actor = r.source
      elseif opts.pets == "merged" or actor ~= r.source then actor = r.override or r.owner or r.source end
      if actor ~= r.actor then r = copy(r) r.actor = actor end
      local a = out.actors[actor] or blank_actor(actor)
      out.actors[actor] = a
      include(a, r)
      out.total = out.total + r.damage
      out.evidence.outgoing[#out.evidence.outgoing + 1] = r
    end
  end
  return out
end

local function text(s) return type(s) == "string" and #s > 0 and #s <= 2048 end
local function optional(s) return s == nil or text(s) end
local function array(t, limit)
  if type(t) ~= "table" or #t > limit then return false end
  for k in pairs(t) do
    if type(k) ~= "number" or k < 1 or k > #t or k % 1 ~= 0 then return false end
  end
  return true
end

-- A malformed optional detail must not hide an otherwise sound historical summary.
function evidence.valid(f, whole, number)
  local e = f.evidence
  if type(e) ~= "table" or not array(e.outgoing, evidence.ROW_LIMIT) or not array(e.incoming, evidence.ROW_LIMIT)
      or not array(e.casts, evidence.CAST_LIMIT) or not array(e.rejected, 64) or type(e.counts) ~= "table" then
    return false
  end
  local total, taken, actors, targets, attackers = 0, 0, {}, {}, {}
  e.changed = nil
  for _, field in ipairs({ "outgoing", "incoming" }) do
    for i = 1, #e[field] do
      local r = e[field][i]
      if type(r) ~= "table" or not hit_field[r.kind] or not text(r.ability) or not whole(r.damage)
          or not whole(r.hits) or not whole(r.max) or r.max > r.damage then return false end
      if field == "outgoing" then
        if not text(r.source) or not text(r.actor) or not f.actors[r.actor] or not text(r.target) or not f.mobs[r.target]
            or not optional(r.owner) or not optional(r.override) or not text(r.reason)
            or (r.actor ~= r.source and r.actor ~= r.owner)
            or (r.override and (not r.owner or (r.override ~= f.me and not f.actors[r.override])))
            or not whole(r.crits) or r.crits > r.hits or not whole(r.crit_damage)
            or r.crit_damage > r.damage then return false end
        if r.override then e.changed = true end
        actors[r.actor] = (actors[r.actor] or 0) + r.damage
        targets[r.target] = (targets[r.target] or 0) + r.damage
        if actors[r.actor] > f.actors[r.actor].damage or targets[r.target] > f.mobs[r.target].taken then return false end
        total = total + r.damage
      else
        if not text(r.victim) or not text(r.attacker) or not whole(r.avoided)
            or (r.special and (r.kind ~= "melee" or (r.special ~= "Rampage" and r.special ~= "Wild Rampage")))
            or (r.results ~= nil and type(r.results) ~= "table") then return false end
        -- A relabeled anonymous report can leave a zero row after its mob is removed.
        if r.hits + r.avoided > 0 then
          local m = f.mobs[r.attacker]
          attackers[r.attacker] = (attackers[r.attacker] or 0) + r.damage
          if not m or attackers[r.attacker] > m.dealt or not f.tanks or not f.tanks[r.victim] then return false end
        end
        local avoided = 0
        for name, n in pairs(r.results or {}) do
          if not text(name) or not whole(n) then return false end
          avoided = avoided + n
        end
        if r.avoided ~= avoided then return false end
        taken = taken + r.damage
      end
    end
  end
  if total > f.total or taken > f.taken or (not e.outgoing_partial and total ~= f.total)
      or (not e.incoming_partial and taken ~= f.taken) then
    return false
  end
  for i = 1, #e.casts do
    local c = e.casts[i]
    if type(c) ~= "table" or not text(c.name) or not number(c.age) or not whole(c.fight) then return false end
  end
  local count = 0
  for k, n in pairs(e.counts) do
    count = count + 1
    if not text(k) or not whole(n) or count > evidence.SPELL_LIMIT then return false end
  end
  for i = 1, #e.rejected do
    local r = e.rejected[i]
    if type(r) ~= "table" or not text(r.source) or not text(r.reason) or not whole(r.damage) then return false end
  end
  return true
end

return evidence
