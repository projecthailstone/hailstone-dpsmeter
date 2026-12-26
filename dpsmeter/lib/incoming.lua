-- What each NPC did to our side: its damage by attack type, and how many of its attacks were avoided.
-- Kept on the NPC's record (m.attacks by type, m.avoided by result). Counts only: the meter never estimates
-- damage that did not land, and armor mitigation is not in the chat.
local incoming = {}

-- A miss line's last word, as the result it reports ("YOUR magical skin absorbs the blow!" is a rune).
local RESULTS = { miss = "miss", misses = "miss", block = "block", blocks = "block", parry = "parry",
  parries = "parry", dodge = "dodge", dodges = "dodge", riposte = "riposte", ripostes = "riposte",
  blow = "rune", invulnerable = "invulnerable" }
local OTHER = "other"
-- The type of a hit whose report names no ability (a spell on the player without a source).
local UNKNOWN = "Unknown"
-- The order results are listed in.
incoming.ORDER = { "miss", "rune", "block", "parry", "dodge", "riposte", "invulnerable", OTHER }

local function label(kind, ability)
  if kind == "melee" then return ability:sub(1, 1):upper() .. ability:sub(2) end
  return ability
end

function incoming.result(ev) return RESULTS[ev.how] or OTHER end
function incoming.label(ev) return label(ev.kind == "miss" and "melee" or ev.kind, ev.ability or UNKNOWN) end

local function attack(m, kind, name)
  m.attacks = m.attacks or {}
  local key = kind .. ":" .. name
  local r = m.attacks[key]
  if not r then
    r = { name = name, kind = kind, damage = 0, hits = 0, max = 0, avoided = 0,
      classified = kind == "melee" or nil }
    m.attacks[key] = r
  end
  return r
end

-- A counted hit on our side by this NPC: a melee verb, a spell or a DoT.
local function add(r, damage, hits, largest)
  r.damage, r.hits, r.max = r.damage + damage, r.hits + hits, math.max(r.max, largest)
end

-- The verb remains the parent. Never add a special a second time to its attacker's totals.
local function add_hit(r, damage, hits, largest, special)
  if special or r.specials then
    if not r.specials then
      r.specials = { Ordinary = { damage = r.damage, hits = r.hits, max = r.max } }
    end
    local name = special or "Ordinary"
    local s = r.specials[name] or { damage = 0, hits = 0, max = 0 }
    r.specials[name] = s
    add(s, damage, hits, largest)
  end
  add(r, damage, hits, largest)
end

function incoming.hit(m, ev)
  add_hit(attack(m, ev.kind, incoming.label(ev)), ev.amount, 1, ev.amount, ev.special)
end

local UNKNOWN_SPELL = "spell:" .. UNKNOWN

function incoming.unknown_max(m)
  local r = m and m.attacks and m.attacks[UNKNOWN_SPELL]
  return r and r.max or 0
end

-- A named report supersedes one of the unnamed spell hits.
function incoming.unhit(m, amount, largest)
  local r = m.attacks and m.attacks[UNKNOWN_SPELL]
  if not r then return end
  r.damage, r.hits, r.max = r.damage - amount, r.hits - 1, largest
  if r.hits == 0 then m.attacks[UNKNOWN_SPELL] = nil end
end

-- One of this NPC's melee attacks on our side that did not land.
function incoming.avoid(m, ev)
  local r = attack(m, "melee", label("melee", ev.ability or UNKNOWN))
  r.avoided = r.avoided + 1
  local result = incoming.result(ev)
  m.avoided = m.avoided or {}
  m.avoided[result] = (m.avoided[result] or 0) + 1
end

-- Reuse the all-victims presentation for a single actual victim, including pets.
function incoming.victim(f, attacker, victim)
  local m = { avoided = {} }
  local e = f.evidence
  if not e or e.incoming_partial then return m end
  for _, r in ipairs(e.incoming) do
    if r.attacker == attacker and r.victim == victim and r.hits + r.avoided > 0 then
      local a = attack(m, r.kind, r.ability)
      add_hit(a, r.damage, r.hits, r.max, r.special)
      a.avoided = a.avoided + r.avoided
      for k, n in pairs(r.results or {}) do m.avoided[k] = (m.avoided[k] or 0) + n end
    end
  end
  return m
end

local function copy_attack(r, copy)
  local c = copy(r)
  if r.specials then
    c.specials = {}
    for name, s in pairs(r.specials) do c.specials[name] = copy(s) end
  end
  return c
end

-- Add one fight's records to a combined view. A live view starts from shallow copies of the completed
-- records, so copy a table before changing it.
function incoming.rollup(n, m, live, copy)
  if m.attacks then
    n.attacks = n.attacks and live and copy(n.attacks) or n.attacks or {}
    for key, r in pairs(m.attacks) do
      local c = n.attacks[key]
      if not c then
        n.attacks[key] = copy_attack(r, copy)
      else
        if live then c = copy_attack(c, copy) n.attacks[key] = c end
        c.avoided = c.avoided + r.avoided
        if r.specials then
          for name, s in pairs(r.specials) do add_hit(c, s.damage, s.hits, s.max, name) end
        else
          add_hit(c, r.damage, r.hits, r.max)
        end
      end
    end
  end
  if m.avoided then
    n.avoided = n.avoided and live and copy(n.avoided) or n.avoided or {}
    for result, count in pairs(m.avoided) do n.avoided[result] = (n.avoided[result] or 0) + count end
  end
end

-- The largest integer a double holds exactly, as fights.lua checks saved numbers.
local MAX_EXACT = 9007199254740991
local function whole(n) return type(n) == "number" and n >= 0 and n <= MAX_EXACT and n % 1 == 0 end

local function valid_attack(key, r)
  if type(r) == "table" and r.specials ~= nil then
    if type(r.specials) ~= "table" then return false end
    local hits, damage = 0, 0
    for name, s in pairs(r.specials) do
      if name ~= "Ordinary" and name ~= "Rampage" and name ~= "Wild Rampage" and name ~= "Unclassified" then
        return false
      end
      if type(s) ~= "table" or not whole(s.damage) or not whole(s.hits) or not whole(s.max)
          or s.max > s.damage then return false end
      hits, damage = hits + s.hits, damage + s.damage
    end
    if hits ~= r.hits or damage ~= r.damage then return false end
  end
  return type(key) == "string" and type(r) == "table" and type(r.name) == "string" and type(r.kind) == "string" and
    whole(r.damage) and whole(r.hits) and whole(r.max) and whole(r.avoided) and r.max <= r.damage
end

-- A saved record: keep what reads, drop a damaged breakdown without rejecting the fight.
function incoming.restore(m)
  if m.attacks ~= nil then
    local ok = type(m.attacks) == "table"
    if ok then
      for key, r in pairs(m.attacks) do
        if not valid_attack(key, r) then ok = false break end
        -- Old records folded Rampage into the parent verb. A later rollup
        -- with classified swings must not report those hits as ordinary.
        if r.kind == "melee" and r.hits > 0 and not r.specials and r.classified ~= true then
          r.specials = { Unclassified = { damage = r.damage, hits = r.hits, max = r.max } }
        end
      end
    end
    if not ok then m.attacks = nil end
  end
  if m.avoided ~= nil then
    local ok = type(m.avoided) == "table"
    if ok then
      for result, count in pairs(m.avoided) do
        if type(result) ~= "string" or not whole(count) then ok = false break end
      end
    end
    if not ok then m.avoided = nil end
  end
end

-- The rows for one NPC, most damage first, and its avoided attacks by result in a fixed order.
function incoming.list(m)
  local rows, total = {}, 0
  for _, r in pairs(m and m.attacks or {}) do
    local tries = r.hits + r.avoided
    total = total + r.damage
    rows[#rows + 1] = { name = r.name, kind = r.kind, damage = r.damage, hits = r.hits, max = r.max,
      avoided = r.avoided, avg = r.hits > 0 and r.damage / r.hits or nil,
      avoid_pct = r.kind == "melee" and tries > 0 and r.avoided / tries * 100 or nil }
    if r.specials and (not r.specials.Unclassified or r.specials.Unclassified.hits ~= r.hits) then
      local parts = {}
      for _, name in ipairs({ "Ordinary", "Rampage", "Wild Rampage", "Unclassified" }) do
        local s = r.specials[name]
        if s and s.hits > 0 then
          parts[#parts + 1] = { name = name, damage = s.damage, hits = s.hits, max = s.max }
        end
      end
      rows[#rows].specials = parts
    end
  end
  for _, row in ipairs(rows) do row.pct = total > 0 and row.damage / total * 100 or 0 end
  table.sort(rows, function(x, y)
    if x.damage ~= y.damage then return x.damage > y.damage end
    if x.avoided ~= y.avoided then return x.avoided > y.avoided end
    return x.kind .. x.name < y.kind .. y.name
  end)
  local results = {}
  for _, result in ipairs(incoming.ORDER) do
    local count = m and m.avoided and m.avoided[result]
    if count and count > 0 then results[#results + 1] = { name = result, count = count } end
  end
  return rows, results
end

return incoming
