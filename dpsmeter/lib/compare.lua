-- A comparison is a read-only view. The two clocks are independent, even for adjacent pulls.
local fights = require('lib.fights')
local evidence = require('lib.evidence')
local compare = {}

local function clean(value)
  return (tostring(value or ""):gsub("%c", " "):gsub("\194[\128-\159]", " "))
end

-- Assign once across both sides, including pets credited to an owner and victims who never dealt damage.
-- Rewrite embedded names too (e.g. a possessive pet name in a target or an effect). Keep raw identifiers
-- only on the interactive player selection, never in printed lines or in the exported cells.
function compare.labels(opts, ...)
  if not opts.anonymous then return clean end
  local seen, names, aliases = {}, {}, {}
  local function add(name)
    if type(name) ~= "string" or name == "" then return end
    local key = clean(name):lower()
    if not seen[key] then
      seen[key] = true
      names[#names + 1] = key
    end
  end
  add(opts.me)
  for i = 1, select("#", ...) do
    local f = select(i, ...)
    add(f.me)
    for name in pairs(f.actors) do add(name) end
    for name in pairs(f.tanks or {}) do add(name) end
    for _, name in ipairs(f.deaths or {}) do add(name) end
    for _, death in ipairs(f.recaps or {}) do
      add(death.victim)
      if not f.mobs[death.killer] then add(death.killer) end
    end
    for target in pairs(f.effects or {}) do if not f.mobs[target] then add(target) end end
    local e = f.evidence or {}
    for _, r in ipairs(e.outgoing or {}) do
      add(r.actor)
      add(r.owner)
      add(r.override)
      add(r.source)
    end
    for _, r in ipairs(e.incoming or {}) do add(r.victim) end
    for _, r in ipairs(e.rejected or {}) do add(r.source) end
  end
  table.sort(names)
  for i, name in ipairs(names) do aliases[name] = "Player " .. i end
  local cache = {}
  return function(value)
    local s = clean(value)
    if not cache[s] then
      cache[s] = aliases[s:lower()] or s:gsub("%w+", function(word) return aliases[word:lower()] end)
    end
    return cache[s]
  end
end

local function state(missing, partial)
  if missing then return "unavailable" end
  return partial and "partial" or "recorded"
end

-- Intentional exclusions (another roster, another target) are not uncertainty.
local uncertain = { ["Ambiguous identity"] = true, ["Unknown source"] = true, ["Unknown target"] = true,
  ["Unknown pet owner"] = true, ["Unpaired crit notices"] = true, ["Unreadable heals"] = true,
  ["Unreadable damage"] = true }

function compare.quality(f)
  local n
  if f.diagnostics then
    n = 0
    for _, r in ipairs(f.diagnostics) do
      if uncertain[r.name] then n = n + r.count end
    end
  end
  local e = f.evidence or {}
  return {
    links = state(not f.evidence, e.partial or e.outgoing_partial or e.incoming_partial),
    outgoing = state(not f.evidence, e.outgoing_partial),
    incoming = state(not f.evidence, e.incoming_partial),
    casts = state(not e.casts, e.casts_partial),
    diagnostics = state(not f.diagnostics, f.diagnostics_partial),
    unresolved = n,
    healing_data = state(f.healing == nil, f.healing_partial),
    grace_healing = f.grace_healing,
  }
end

-- Saved labels are arbitrary player-written text. Anonymous views use the encounter's original title.
function compare.title(f, label, anonymous)
  if f.saved_label and not anonymous then return label(f.saved_label) end
  return label(f.name or fights.title(f))
end

local function side(f, label, anonymous)
  local t = compare.quality(f)
  t.name, t.id, t.duration = compare.title(f, label, anonymous), f.id, f.duration or fights.duration(f)
  t.encounter = label(f.name or fights.title(f))
  if not anonymous and f.saved_label then t.saved_label = label(f.saved_label) end
  t.scope, t.zone, t.target = label(f.scope or "unknown"), label(f.zone), f.target and label(f.target)
  t.merge_pets, t.kills, t.deaths = f.merge_pets, f.kills, #f.deaths
  t.damage, t.taken, t.healing, t.received = f.total, f.taken, f.healing, f.healing
  t.dps, t.dtps, t.hps = t.damage / t.duration, t.taken / t.duration, t.healing and t.healing / t.duration
  local deaths, rows = {}, {}
  for _, name in ipairs(f.deaths) do deaths[name] = (deaths[name] or 0) + 1 end
  t.hits = 0
  for name, actor in pairs(f.actors) do
    t.hits = t.hits + actor.hits
    local healing, received
    if t.healing then healing, received = actor.healing, actor.received end
    rows[name] = {
      damage = actor.damage, dps = actor.damage / t.duration, hits = actor.hits, class = actor.class,
      taken = actor.taken, dtps = actor.taken / t.duration, deaths = deaths[name] or 0,
      healing = healing, hps = healing and healing / t.duration, received = received,
      pct = t.damage > 0 and 100 * actor.damage / t.damage or nil,
    }
  end
  for name, count in pairs(deaths) do
    if not rows[name] then rows[name] = { deaths = count } end
  end
  return t, rows
end

local function diff(a, b)
  local delta = {}
  if a and b then
    for _, k in ipairs({ "duration", "damage", "dps", "hits", "taken", "dtps", "deaths", "healing", "hps",
        "received", "pct", "kills", "unresolved", "grace_healing" }) do
      if a[k] and b[k] then delta[k] = b[k] - a[k] end
    end
  end
  return delta
end

-- A missing row is not a recorded zero. Keep new and missing rows so a changed composition is visible.
local function join(left, right, metric, include)
  local rows = {}
  local function add(key, a, b)
    if include and not include(a, b) then return end
    local item = b or a
    rows[#rows + 1] = { name = item.name or key, kind = item.kind, a = a, b = b, delta = diff(a, b),
      status = (not left or not right) and "unknown" or not a and "new" or not b and "missing" or "both" }
  end
  for key, a in pairs(left or {}) do add(key, a, right and right[key]) end
  for key, b in pairs(right or {}) do if not left or not left[key] then add(key, nil, b) end end
  table.sort(rows, function(x, y)
    local bx, by = x.b and x.b[metric] or -1, y.b and y.b[metric] or -1
    if bx ~= by then return bx > by end
    local ax, ay = x.a and x.a[metric] or -1, y.a and y.a[metric] or -1
    if ax ~= ay then return ax > ay end
    if x.name ~= y.name then return x.name < y.name end
    return (x.kind or "") < (y.kind or "")
  end)
  return rows
end

local function spells(f, actor, label, metric)
  local result = {}
  if not actor then return result end
  if metric == "healing" or metric == "received" then
    if f.healing == nil then return nil end
    for _, r in ipairs(fights.heal_spells(f, actor, metric)) do
      result[r.name] = { name = label(r.name), kind = "heal", hits = r.hits, pct = r.pct,
        [metric] = r.amount, hps = r.hps }
    end
  elseif metric == "taken" then
    -- Keep the actual victim's spells separate from attacks on pets credited to their owner.
    if not f.evidence or f.evidence.incoming_partial then return nil end
    local total = 0
    for _, r in ipairs(f.evidence.incoming) do
      if r.victim == actor and r.hits > 0 then
        local key = table.concat({ r.kind, r.ability, r.special or "" }, "\0")
        local name = r.special and (r.ability .. " (" .. r.special .. ")") or r.ability
        local row = result[key] or { name = label(name), kind = r.kind, hits = 0, taken = 0 }
        row.hits, row.taken = row.hits + r.hits, row.taken + r.damage
        result[key], total = row, total + r.damage
      end
    end
    for _, row in pairs(result) do
      row.dtps, row.pct = row.taken / (f.duration or fights.duration(f)), 100 * row.taken / math.max(1, total)
    end
  else
    -- Ability table keys disambiguate like-named attacks by order of arrival. Match the underlying
    -- label and kind instead, so reversing the order of a DoT and nuke does not exchange their stats.
    local a = f.actors[actor]
    for _, r in pairs(a and a.abilities or {}) do
      result[r.kind .. ":" .. r.name] = { name = label(r.name), kind = r.kind, hits = r.hits,
        pct = a.damage > 0 and 100 * r.damage / a.damage or nil,
        damage = r.damage, dps = r.damage / (f.duration or fights.duration(f)) }
    end
  end
  return result
end

local function warnings(a, b, fa, fb)
  local list = {}
  local function warn(test, message)
    if test then list[#list + 1] = message end
  end
  warn(a.scope ~= b.scope or a.scope == "mixed", "Mixed roster scopes")
  warn(a.scope == "unknown" or b.scope == "unknown", "Unknown roster scope")
  warn(fa.target ~= fb.target, "Different capture targets")
  warn(a.zone ~= b.zone, "Different zones")
  warn(a.merge_pets ~= b.merge_pets, "Different pet credit")
  warn(a.merge_pets == nil or b.merge_pets == nil, "Pet credit unknown")
  warn(a.links ~= "recorded" or b.links ~= "recorded", "Limited target or victim detail")
  warn(a.diagnostics ~= "recorded" or b.diagnostics ~= "recorded", "Incomplete capture diagnostics")
  warn((a.unresolved or 0) + (b.unresolved or 0) > 0, "Unresolved combat messages")
  warn(a.healing_data ~= "recorded" or b.healing_data ~= "recorded", "Incomplete healing data")
  warn((a.grace_healing or 0) + (b.grace_healing or 0) > 0, "Healing after last damage uses the fight clock")
  return list
end

function compare.build(first, second, opts)
  opts = opts or {}
  if not first or not second or first == second or first.id == second.id then
    return nil, "Choose two different fights."
  end
  local fa, err = evidence.project(first, opts)
  if not fa then return nil, err end
  local fb, why = evidence.project(second, opts)
  if not fb then return nil, why end
  local label = compare.labels(opts, first, second)
  local a, left = side(fa, label, opts.anonymous)
  local b, right = side(fb, label, opts.anonymous)
  local class = tonumber(opts.class) or 0
  local rows = join(left, right, opts.metric or "damage", function(x, y)
    return class == 0 or (x and x.class == class) or (y and y.class == class)
  end)
  local actor
  for _, r in ipairs(rows) do
    r.label = label(r.name)
    if r.name == opts.actor then actor = r.name end
  end
  actor = actor or (rows[1] and rows[1].name)
  return {
    a = a, b = b, delta = diff(a, b), warnings = warnings(a, b, first, second),
    actor = actor, actor_label = actor and label(actor), rows = rows,
    target = opts.target and label(opts.target), pets = opts.pets, anonymous = opts.anonymous,
    abilities = join(spells(fa, actor, label), spells(fb, actor, label), "damage"),
    heals = join(spells(fa, actor, label, "healing"), spells(fb, actor, label, "healing"), "healing"),
    received = join(spells(fa, actor, label, "received"), spells(fb, actor, label, "received"), "received"),
    taken = join(spells(fa, actor, label, "taken"), spells(fb, actor, label, "taken"), "taken"),
  }
end

return compare
