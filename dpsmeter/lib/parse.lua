-- One chat line as a combat event, or nil. An optional roster lookup disambiguates names in spell reports.
--
-- Hailstone forwards full combat sentences to chat hooks before applying display modes.
-- Templates, by eqstr id (the server's zone/string_ids.h names):
--   melee   12162 "%1 %2 %3 %4" with 12160 / 12161 "for %1 point(s) of damage."   the client, from OP_Damage
--           12158 / 12159 "%1 try / tries to %2 %3, but %4!"                     a miss, block, parry ...
--   spells  9073  HIT_NON_MELEE       "%1 hit %2 for %3 points of non-melee damage."
--           434   OTHER_HIT_NONMELEE  "%1 was hit by non-melee for %2 points of damage."   self/pet shield
--           12481 legacy non-melee damage on the player, without an attacker or spell
--           12203 / 12204 "%1  You have taken %2 point(s) of damage."   no attacker
--   DoTs    9072  YOUR_HIT_DOT        "%1 has taken %2 damage from your %3."
--           13327 OTHER_HIT_DOT       "%1 has taken %2 damage from %3 by %4."
--           12954 YOU_TAKE_DOT        "You have taken %1 damage from %2 by %3"
--   healing 9068 / 419 direct, 4600 / 4601 landing, 12976 / 12997 / 12998 HoT, 427 / 1039 exceptional heal
--   crits   1023 CRITICAL_HIT, 1021 CRIPPLING_BLOW, 1024 DEADLY_STRIKE, 1009 SLAY_UNDEAD, 428 YOU_CRIT_BLAST,
--           1040 OTHER_CRIT_BLAST;
--           Triune / NMS: a blast with the spell name after it, and their own critical DoT lines (CRITS below)
--   deaths  12113 "You have slain %1!", 12114 "%1 has been slain by %2!", 12107 "You have been slain by %1!"
--
-- Every event names its actors as the line does, except the player, who is parse.ME ("You", "YOU", "yourself").
-- A short hit display mode (the number alone, or "hit a rat for 5") is not read: those lines carry no attacker.
local parse = {}

parse.ME = "\1me"

-- The melee verbs (eqstr 12163..12202, 5838 / 5839), first and third person.
local VERBS = {
  "frenzy on", "frenzies on",
  "hit", "hits", "slash", "slashes", "crush", "crushes", "pierce", "pierces", "kick", "kicks", "strike", "strikes",
  "backstab", "backstabs", "bash", "bashes", "punch", "punches", "bite", "bites", "claw", "claws", "maul", "mauls",
  "sting", "stings", "slice", "slices", "gore", "gores", "smash", "smashes", "rend", "rends",
}
local VERB_SET = {}
for _, v in ipairs(VERBS) do VERB_SET[v] = true end

-- The base form for a verb, so "slash" and "slashes" count as one attack ("frenzies on" -> "frenzy on").
local BASE = {
  hits = "hit", slashes = "slash", crushes = "crush", pierces = "pierce", kicks = "kick", strikes = "strike",
  backstabs = "backstab", bashes = "bash", punches = "punch", bites = "bite", claws = "claw", mauls = "maul",
  stings = "sting", slices = "slice", gores = "gore", smashes = "smash", rends = "rend",
  ["frenzies on"] = "frenzy on",
}
function parse.base_verb(v) return BASE[v] or v end

local function who(name)
  if name == "You" or name == "YOU" or name == "you" or name == "yourself" or name == "Yourself" then return parse.ME end
  return name
end

-- "a gnoll pup slashes a rat" -> "a gnoll pup", "slashes", "a rat": the first verb that has a name on both sides.
local function split_attack(s)
  local left = s:find(" ", 1, true)
  while left do
    local right = s:find(" ", left + 1, true)
    if not right or right == #s then break end
    local verb = s:sub(left + 1, right - 1)
    if (verb == "frenzy" or verb == "frenzies") and s:sub(right, right + 3) == " on " then
      verb, right = verb .. " on", right + 3
    end
    if VERB_SET[verb] and right < #s then return s:sub(1, left - 1), verb, s:sub(right + 1) end
    left = right
  end
  return nil
end

local function num(s)
  if s:find(",", 1, true) then
    local first = s:match("^(%d%d?%d?),")
    if not first or (#s - #first) % 4 ~= 0 then return end
    for i = #first + 1, #s, 4 do
      if not s:find("^,%d%d%d", i) then return end
    end
    s = s:gsub(",", "")
  end
  local n = tonumber(s)
  if n and n >= 0 and n <= 9007199254740991 then return n end
end

-- A chat hook has no message colour. Check for a speaker on the source side
-- of a spell report. NPC titles such as "Tris, the Hunter" can occur on either side.
local function speech(s)
  return s:find(" says", 1, true) or s:find(" tells", 1, true) or s:find(" shouts", 1, true)
    or s:find(" auctions", 1, true) or s:find(" whispers", 1, true)
end

local function combat_name(s)
  return s and s ~= "" and not s:find('[":%c]') and not s:find("^[ ,]") and not s:find("[ ,]$") and
    not s:find(",[^ ]")
end

local function heal_name(s)
  return combat_name(s) and not speech(s) and not s:find(" hit ", 1, true)
end

local function valid_label(label)
  return #label > 2 and label:sub(2, 2) ~= " " and label:sub(-2, -2) ~= " " and not label:find("%c")
end

local function spell_pair(s, t, classify)
  local pet, owner = s:match("^(.+) %(Owner: (.+)%)$")
  if not combat_name(pet or s) or not combat_name(t) or (owner and not combat_name(owner)) then return end
  if speech(s) then
    -- An NPC can itself have a speech verb in its title. Require the whole prefix to match its spawn.
    local npc = classify and classify(s)
    if not npc or npc.side ~= "enemy" or npc.name ~= s then return end
  end
  return who(pet or s), who(t), owner and who(owner)
end

local function known(entry)
  return entry and (entry.side ~= "other" or entry.reason == "scope")
end

-- "hit" can also be part of a name. Without a roster, use the same first
-- verb convention as melee unless the last target explicitly names the player.
local function spell_actors(s, t, classify)
  local at = t:find(" hit ", 1, true)
  if not at then return spell_pair(s, t, classify) end
  if not classify then
    local rest, target = t:match("^(.+) hit (.+)$")
    if rest and who(target) == parse.ME then return spell_pair(s .. " hit " .. rest, target) end
    return spell_pair(s, t)
  end
  local src, dst, owner
  -- Bound roster lookups on malformed lines. Never choose between two valid pairs.
  for _ = 1, 8 do
    local a, b, o = spell_pair(s, t, classify)
    if a and known(classify(o or a)) and known(classify(b)) then
      if src then return end
      src, dst, owner = a, b, o
    end
    if not at then return src, dst, owner end
    s, t = s .. " hit " .. t:sub(1, at - 1), t:sub(at + 5)
    at = t:find(" hit ", 1, true)
  end
end

-- Triune adds an owner to pet sources and a spell name after the stock damage sentence.
local function spell(s, t, n, ability, classify)
  local src, dst, owner = spell_actors(s, t, classify)
  if not src then return end
  if ability then
    if not valid_label(ability) then return end
    ability = ability:sub(2, -2)
  end
  return { kind = "spell", src = src, owner = owner, dst = dst,
    amount = num(n), ability = ability or "Spells" }
end

local function melee(head, n, special)
  if special and special ~= "Rampage" and special ~= "Wild Rampage" then return end
  local s, v, t = split_attack(head)
  if s then
    return { kind = "melee", src = who(s), dst = who(t), amount = num(n), ability = parse.base_verb(v),
      special = special }
  end
end

-- OP_Damage on the player can include a spell landing message, but never identifies the attacker here.
local function incoming(n)
  return { kind = "spell", unknown = true, src = "Unknown spell source", dst = parse.ME, amount = num(n) }
end

local function heal(src, dst, n, ability, hot)
  local amount = num(n)
  if not amount or not heal_name(dst) then return end
  local caster, owner
  if src then
    caster, owner = src:match("^(.+) %(Owner: (.+)%)$")
    caster = caster or src
    if not heal_name(caster) or (owner and not heal_name(owner)) then return end
    caster = who(caster)
    if dst == "himself" or dst == "herself" or dst == "itself" then dst = caster end
  end
  return { kind = "heal", src = caster or "Unknown healer", unknown = not caster, owner = owner and who(owner),
    dst = who(dst), amount = amount, ability = ability or "Unknown heal", hot = hot }
end

local function parse_heal(text)
  if text:find("%c") then return end
  -- Only these three HoT reports actually say that the amount is periodic.
  local n, spell_name = text:match("^You have been healed for ([%d,]+) hit points? by your (.+)%.$")
  if n then return heal("You", "you", n, spell_name, true) end
  local target, amount, sp = text:match("^You have healed (.+) for ([%d,]+) hit points? with your (.+)%.$")
  if target then return heal("You", target, amount, sp, true) end
  local caster, value, effect = text:match("^(.+) healed you for ([%d,]+) hit points? by (.+)%.$")
  if caster then return heal(caster, "you", value, effect, true) end

  -- Generic reports may append a parenthesised spell, including its own rank in parentheses.
  if text:sub(-1) == ")" then
    local sentence, label = text:match("^(.*%.) (%b())$")
    if not sentence or not valid_label(label) then return end
    text, spell_name = sentence, label:sub(2, -2)
  end
  text = text:gsub(" of damage%.$", ".")
  local pair, points = text:match("^(.+) for ([%d,]+) points?%.$")
  if not pair then return end
  if pair == "You have been healed" or (pair:find(" You have been healed$") and heal_name(pair)) then
    return heal(nil, "you", points, spell_name)
  end
  local s, t = pair:match("^(.+) has healed (.+)$")
  if not s then s, t = pair:match("^(.+) have healed (.+)$") end
  if s and not s:find(" healed ") and not t:find(" healed ") then return heal(s, t, points, spell_name) end
end

-- Each rule: a Lua pattern and what to make of its captures. Tried in order; the first match wins, so the specific
-- shapes come before the melee one (434 also ends "for %2 points of damage.").
local NOTICES = {
  { "^Your target resisted the (.+) spell%.$", function(sp)
    return { kind = "resist", src = parse.ME, ability = sp }
  end },
  -- The server's answer when the player's swing, a riposte's counterattack too, cannot reach a target it is not facing.
  { "^You cannot see your target%.$", function() return { kind = "noface" } end },
  { "^You have slain (.+)!$", function(v) return { kind = "death", victim = v, killer = parse.ME } end },
  { "^You have been slain by (.+)!$", function(k)
    if k == "an unseen hand" then k = nil end
    return { kind = "death", victim = parse.ME, killer = k and who(k) }
  end },
  { "^(.+) has been slain by (.+)!$", function(v, k)
    if k == "an unseen hand" then k = nil end
    return { kind = "death", victim = who(v), killer = k and who(k) }
  end },
}
local DOT = {
  { "^(.+) has taken ([%d,]+) damage from your (.+)%.$", function(t, n, sp)
    return { kind = "dot", src = parse.ME, dst = who(t), amount = num(n), ability = sp }
  end },
  { "^(.+) has taken ([%d,]+) damage from (.+) by (.+)%.$", function(t, n, s, sp)
    return { kind = "dot", src = who(s), dst = who(t), amount = num(n), ability = sp }
  end },
  { "^You have taken ([%d,]+) damage from (.+) by (.+)$", function(n, s, sp)
    return { kind = "dot", src = who(s), dst = parse.ME, amount = num(n), ability = (sp:gsub("%.$", "")) }
  end },
}
local HITS = {
  { "^You were hit by non%-melee for ([%d,]+) damage%.$", incoming },
  { "^You have taken ([%d,]+) points? of damage%.$", incoming },
  { "^(.+)%sYou have taken ([%d,]+) points? of damage%.$", function(prefix, n)
    if not speech(prefix) and not prefix:find('[":%c]') then return incoming(n) end
  end },
  { "^(.+) was hit by non%-melee for ([%d,]+) points? of damage%.$", function(t, n)
    return { kind = "ds", src = parse.ME, dst = who(t), amount = num(n), ability = "Damage shield" }
  end },
  { "^(.+) for ([%d,]+) points? of damage%.$", melee },
  { "^(.+) for ([%d,]+) points? of damage%. %((.+)%)$", melee },
}
local SPELLS = {
  { "^(.-) hit (.+) for ([%d,]+) points? of non%-melee damage%. (%b())$", spell },
  { "^(.-) hit (.+) for ([%d,]+) points? of non%-melee damage%.$", spell },
}
-- Triune and NMS add the spell name after a blast's amount: "You deliver a critical blast! (3514) (Lava Bolt)".
local function blast(src, n, rest)
  local label = rest:match("^ (%b())$")
  if rest ~= "" and (not label or not valid_label(label)) then return nil end
  return { kind = "crit", src = src, amount = num(n), what = "blast", ability = label and label:sub(2, -2) }
end

-- Triune and NMS also announce a critical DoT tick in words of their own, one pair per resist type
-- (zone/effects.cpp GetActDoTDamage). The tick itself comes as a named non-melee hit, so it pairs as a blast.
local AFFLICTIONS = { fiery = true, freezing = true, toxic = true, vile = true, arcane = true }
local function affliction(src, kind, n, label)
  if not AFFLICTIONS[kind] or not valid_label(label) then return nil end
  return { kind = "crit", src = src, amount = num(n), what = "blast", ability = label:sub(2, -2) }
end

local CRITS = {
  { "^You perform an exceptional heal! %(([%d,]+)%)$", function(n)
    return { kind = "crit", src = parse.ME, what = "heal", amount = num(n) }
  end },
  { "^(.+) performs an exceptional heal! %(([%d,]+)%)$", function(s, n)
    if heal_name(s) then return { kind = "crit", src = who(s), what = "heal", amount = num(n) } end
  end },
  { "^You deliver a critical blast! %(([%d,]+)%)(.*)$", function(n, rest) return blast(parse.ME, n, rest) end },
  { "^(.+) delivers a critical blast! %(([%d,]+)%)(.*)$", function(s, n, rest) return blast(who(s), n, rest) end },
  { "^Your (%a+) affliction .+! %(([%d,]+)%) (%b())$", function(k, n, label)
    return affliction(parse.ME, k, n, label)
  end },
  { "^(.-)'s (%a+) affliction .+! %(([%d,]+)%) (%b())$", function(s, k, n, label)
    return affliction(who(s), k, n, label)
  end },
  { "^(.+) scores a critical hit! %(([%d,]+)%)$", function(s, n)
    return { kind = "crit", src = who(s), amount = num(n), what = "melee" }
  end },
  { "^(.+) lands a Crippling Blow! ?%(([%d,]+)%)$", function(s, n)
    return { kind = "crit", src = who(s), amount = num(n), what = "melee" }
  end },
  { "^(.+) scores a Deadly Strike! ?%(([%d,]+)%)$", function(s, n)
    return { kind = "crit", src = who(s), amount = num(n), what = "melee" }
  end },
  -- A paladin's Slay Undead (1009 SLAY_UNDEAD): "Tharic's holy blade cleanses his target!(8850)".
  { "^(.-)'s holy blade cleanses %a+ target! ?%(([%d,]+)%)$", function(s, n)
    return { kind = "crit", src = who(s), amount = num(n), what = "melee" }
  end },
}
local MISSES = {
  { "^(.+) tr[iy]e?s? to (.+), but (.+)!$", function(s, rest, how)
    -- "You try to hit a rat, but miss!" / "A rat tries to bite YOU, but YOU parry!"
    local verb, t = rest:match("^(%S+) (.+)$")
    if verb == "frenzy" and t:sub(1, 3) == "on " then verb, t = "frenzy on", t:sub(4) end
    if not VERB_SET[verb] or BASE[verb] or t == "" then return nil end
    local word = how:match("(%S+)$") or how
    return { kind = "miss", src = who(s), dst = who(t), ability = verb, how = word:lower() }
  end },
}

-- Avoid running every pattern on every line in a busy raid.
local function rules(text)
  if text:find("^You were hit by non%-melee for ") then return HITS end
  if text:find("of damage.", 1, true) then return HITS end
  if text:find("non-melee damage.", 1, true) then return SPELLS end
  if text:find(" damage from ", 1, true) then return DOT end
  if text:find(", but ", 1, true) then return MISSES end
  if text:sub(-1) == ")" then return CRITS end
  return NOTICES
end

function parse.line(text, classify)
  if type(text) ~= "string" or text == "" then return nil end
  if text:find(" healed ", 1, true) and (text:find(" has healed ", 1, true) or
      text:find(" have healed ", 1, true) or text:find(" been healed ", 1, true) or
      text:find(" healed you for ", 1, true)) then
    local ev = parse_heal(text)
    if ev then return ev end
    if text:sub(-1) ~= "'" and text:find(" for [%d,]+ ") then return nil, "unreadable_heal" end
  end
  for _, r in ipairs(rules(text)) do
    local a, b, c, d = text:match(r[1])
    if a then
      local ev = r[2](a, b, c, d, classify)
      if ev and (ev.amount or ev.kind == "death" or ev.kind == "miss" or ev.kind == "resist" or
          ev.kind == "noface") then return ev end
      break
    end
  end
  if text:sub(-1) ~= "'" and text:find("damage", 1, true) and
      (text:find("%d points? of damage") or text:find("%d points? of non%-melee damage") or
       text:find("%d damage from") or text:find("^You were hit by non%-melee for ")) then return nil, "unrecognized" end
  return nil
end

-- Spawn names as the chat shows them: "a_rat01" -> "a rat" (the client's game::display_name).
function parse.display_name(name)
  return (tostring(name or ""):gsub("^#+", ""):gsub("%d+$", ""):gsub("_", " "))
end

-- A name as the server's legacy CleanMobName leaves it in some lines (the spell damage sentence, eqstr 9073, takes
-- both names from GetCleanName): only letters and backticks are kept, so a name stored with spaces instead of
-- underscores loses them ("a withered caretaker" -> "awitheredcaretaker"). The key both forms meet at, lower case.
function parse.squash(name)
  return (tostring(name or ""):lower():gsub("[^%a`]", ""))
end

return parse
