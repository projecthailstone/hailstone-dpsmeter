local parse = require('lib.parse')
local ME = parse.ME

local function ev(line) return parse.line(line) or {} end

case("parse: melee hits by the player, on the player, between others, by pets", function()
  local e = ev("You slash a gnoll pup for 12 points of damage.")
  eq(e.kind, "melee") eq(e.src, ME) eq(e.dst, "a gnoll pup") eq(e.amount, 12) eq(e.ability, "slash")
  e = ev("A large rat bites YOU for 1 point of damage.")
  eq(e.src, "A large rat") eq(e.dst, ME) eq(e.amount, 1) eq(e.ability, "bite")
  e = ev("Soandso crushes a decaying skeleton for 31 points of damage.")
  eq(e.src, "Soandso") eq(e.dst, "a decaying skeleton") eq(e.ability, "crush", "third person to base form")
  e = ev("Soandso`s warder claws a gnoll for 8 points of damage.")
  eq(e.src, "Soandso`s warder") eq(e.dst, "a gnoll") eq(e.ability, "claw")
  e = ev("Gobaner frenzies on a gnoll for 40 points of damage.")
  eq(e.src, "Gobaner") eq(e.ability, "frenzy on") eq(e.dst, "a gnoll", "two-word verb")
  e = ev("You hit a fire beetle for 1,204 points of damage.")
  eq(e.amount, 1204, "thousands separators")
  e = ev("Soandso hits a hit squad leader for 5 points of damage.")
  eq(e.src, "Soandso") eq(e.dst, "a hit squad leader", "the first verb splits")
end)

case("parse: misses, blocks and parries", function()
  local e = ev("You try to hit a rat, but miss!")
  eq(e.kind, "miss") eq(e.src, ME) eq(e.dst, "a rat") eq(e.how, "miss")
  e = ev("A rat tries to bite YOU, but YOU parry!")
  eq(e.kind, "miss") eq(e.src, "A rat") eq(e.dst, ME) eq(e.how, "parry")
  e = ev("Soandso tries to frenzy on a gnoll, but a gnoll dodges!")
  eq(e.src, "Soandso") eq(e.dst, "a gnoll") eq(e.ability, "frenzy on")
end)

case("parse: spells, damage shields and damage over time", function()
  local e = ev("Soandso hit a gnoll for 520 points of non-melee damage.")
  eq(e.kind, "spell") eq(e.src, "Soandso") eq(e.dst, "a gnoll") eq(e.amount, 520)
  e = ev("A gnoll was hit by non-melee for 6 points of damage.")
  eq(e.kind, "ds", "434 before the melee shape") eq(e.src, ME) eq(e.dst, "A gnoll") eq(e.amount, 6)
  e = ev("A gnoll has taken 44 damage from your Poison Bolt.")
  eq(e.kind, "dot") eq(e.src, ME) eq(e.dst, "A gnoll") eq(e.ability, "Poison Bolt") eq(e.amount, 44)
  e = ev("A gnoll has taken 30 damage from Soandso by Heat Blood.")
  eq(e.src, "Soandso") eq(e.ability, "Heat Blood")
  e = ev("You have taken 12 damage from A gnoll shaman by Tainted Breath")
  eq(e.kind, "dot") eq(e.dst, ME) eq(e.src, "A gnoll shaman") eq(e.ability, "Tainted Breath")
end)

case("parse: Triune spells and pet procs retain spell and ownership", function()
  local e = ev("Frost (Owner: Tripet) hit a wan ghoul knight for 108 points of non-melee damage. (Spirit of Inferno Strike)")
  eq(e.kind, "spell") eq(e.src, "Frost") eq(e.owner, "Tripet")
  eq(e.dst, "a wan ghoul knight") eq(e.amount, 108) eq(e.ability, "Spirit of Inferno Strike")
  e = ev("Tripet hit a zol ghoul knight for 59 points of non-melee damage. (Bolt of Flame)")
  eq(e.kind, "spell") eq(e.src, "Tripet") eq(e.owner, nil) eq(e.amount, 59) eq(e.ability, "Bolt of Flame")
  e = ev("Zuloran (Owner: Tripet) hit a wan ghoul knight for 1,113 points of non-melee damage.")
  eq(e.src, "Zuloran") eq(e.owner, "Tripet") eq(e.amount, 1113) eq(e.ability, "Spells")
  e = ev("Pet (Owner: You) hit a rat for 1 point of non-melee damage. (Test Proc (Rank II))")
  eq(e.owner, ME) eq(e.amount, 1) eq(e.ability, "Test Proc (Rank II)")
  eq(parse.line("Frost begins to cast a spell."), nil, "a cast is not damage")
  e = ev("Tripet has healed Frost for 296 points of damage. (Herikol's Soothing)")
  eq(e.kind, "heal") eq(e.amount, 296) eq(e.ability, "Herikol's Soothing")
  eq(parse.line("Frost tells you, 'Pet hit a rat for 100 points of non-melee damage. (Test Proc)'"), nil)
end)

case("parse: direct heals, anonymous landings, HoTs and critical notices", function()
  local e = ev("You have healed Soandso for 200 points.")
  eq(e.kind, "heal") eq(e.src, ME) eq(e.dst, "Soandso") eq(e.amount, 200)
  eq(e.ability, "Unknown heal") eq(e.hot, nil)
  e = ev("Soandso has healed you for 2,345 points.")
  eq(e.src, "Soandso") eq(e.dst, ME) eq(e.amount, 2345)
  e = ev("Soandso has healed herself for 315 points of damage. (Killing Spree)")
  eq(e.src, "Soandso") eq(e.dst, "Soandso") eq(e.ability, "Killing Spree")
  e = ev("Frost (Owner: Me) has healed YOU for 1 point of damage. (Ward (Rank II))")
  eq(e.src, "Frost") eq(e.owner, "Me") eq(e.dst, ME) eq(e.amount, 1) eq(e.ability, "Ward (Rank II)")
  e = ev("You have been healed for 42 points of damage.")
  eq(e.unknown, true) eq(e.dst, ME) eq(e.amount, 42) eq(e.hot, nil)
  e = ev("You feel better. You have been healed for 1 point.")
  eq(e.src, "Unknown healer") eq(e.amount, 1)
  e = ev("You have been healed for 65 hit points by your Renewal.")
  eq(e.hot, true) eq(e.src, ME) eq(e.dst, ME) eq(e.ability, "Renewal")
  e = ev("You have healed Soandso for 66 hit points with your Renewal.")
  eq(e.hot, true) eq(e.src, ME) eq(e.dst, "Soandso") eq(e.amount, 66)
  e = ev("Soandso healed you for 67 hit points by Renewal.")
  eq(e.hot, true) eq(e.src, "Soandso") eq(e.dst, ME) eq(e.ability, "Renewal")
  e = ev("You perform an exceptional heal! (1,111)")
  eq(e.kind, "crit") eq(e.what, "heal") eq(e.src, ME) eq(e.amount, 1111)
  e = ev("Soandso performs an exceptional heal! (20)")
  eq(e.kind, "crit") eq(e.what, "heal") eq(e.src, "Soandso") eq(e.amount, 20)
  eq(ev("You have been slain by an unseen hand!").killer, nil)
  eq(ev("A healed soldier hits YOU for 20 points of damage.").kind, "melee")
end)

case("parse: no quoted, malformed or inferred heals", function()
  for _, line in ipairs({
    "Someone says, You have healed Me for 90 points.",
    "Someone tells you, 'You have healed Me for 90 points.'",
    "Speaker: You have been healed for 20 points.",
    "Jill has healed Bob says for 50 points of damage.",
    "Jill has healed Bob for 11,11 points.",
    "Jill has healed Bob for 12345678901234567890 points of damage.",
    "You have been healed for 10 hit points.",
    "You have been healed for 10 points. (Ward) more",
    "You have been healed for 10 points. (Ward (I)",
    "You have been healed for 10 points. ()",
    "You perform an exceptional heal! (bad)",
    "You begin casting Complete Heal.",
  }) do eq(parse.line(line), nil, line) end
  local _, why = parse.line("Jill has healed Bob for 1,2 points.")
  eq(why, "unreadable_heal")
end)

case("parse: crits and deaths", function()
  eq(ev("You cannot see your target.").kind, "noface")
  local r = ev("A gnoll tries to hit YOU, but YOU riposte!")
  eq(r.kind, "miss") eq(r.how, "riposte") eq(r.dst, ME)
  local e = ev("Soandso scores a critical hit! (88)")
  eq(e.kind, "crit") eq(e.src, "Soandso") eq(e.amount, 88)
  e = ev("You deliver a critical blast! (1200)")
  eq(e.kind, "crit") eq(e.src, ME)
  e = ev("Soandso lands a Crippling Blow!(150)")
  eq(e.kind, "crit")
  -- Triune / NMS: the spell name after a blast, and critical DoT ticks in words of their own
  e = ev("You deliver a critical blast! (3,514) (Lava Bolt)")
  eq(e.kind, "crit") eq(e.src, ME) eq(e.amount, 3514) eq(e.what, "blast")
  eq(e.ability, "Lava Bolt")
  e = ev("Frost delivers a critical blast! (450) (Spirit of Storm Strike)")
  eq(e.src, "Frost") eq(e.amount, 450) eq(e.what, "blast")
  eq(parse.line("You deliver a critical blast! (100) extra)"), nil, "only a spell name may follow")
  e = ev("Your arcane affliction tears through Echo of Sebilis with critical force! (1635) (Bite of the Asp)")
  eq(e.kind, "crit") eq(e.src, ME) eq(e.amount, 1635) eq(e.what, "blast")
  eq(e.ability, "Bite of the Asp")
  e = ev("Your toxic affliction reaches critical toxicity in a gnoll! (80) (Venom)")
  eq(e.src, ME) eq(e.amount, 80)
  e = ev("Soandso's toxic affliction courses through a gnoll's veins with lethal potency! (90) (Venom)")
  eq(e.src, "Soandso") eq(e.amount, 90)
  e = ev("Soandso's fiery affliction consumes a gnoll with devastating intensity! (70) (Pyre)")
  eq(e.src, "Soandso") eq(e.what, "blast")
  eq(parse.line("Your necromantic mastery intensifies a critical affliction on a gnoll!"), nil, "no amount, no event")
  eq(parse.line("Your strange affliction does something! (5) (Spell)"), nil, "only the server's five kinds")
  -- A paladin's Slay Undead, with no space before the amount
  e = ev("Tharic's holy blade cleanses his target!(8,850)")
  eq(e.kind, "crit") eq(e.src, "Tharic") eq(e.amount, 8850) eq(e.what, "melee")
  e = ev("Soandso's holy blade cleanses her target! (40)")
  eq(e.src, "Soandso") eq(e.amount, 40)
  eq(parse.line("Tharic's holy blade cleanses his target!"), nil, "no amount, no event")
  e = ev("You have slain a gnoll!")
  eq(e.kind, "death") eq(e.victim, "a gnoll") eq(e.killer, ME)
  e = ev("A gnoll has been slain by Soandso!")
  eq(e.victim, "A gnoll") eq(e.killer, "Soandso")
  e = ev("A gnoll has been slain by an unseen hand!")
  eq(e.victim, "A gnoll") eq(e.killer, nil)
  e = ev("You have been slain by a gnoll!")
  eq(e.victim, ME) eq(e.killer, "a gnoll")
end)

case("parse: other lines are not events", function()
  eq(parse.line("Soandso tells you, 'I hit a rat for 5 points of damage.'"), nil, "a tell quoting a hit")
  local _, reason = parse.line("Soandso tells you, 'I hit a rat for 5 points of damage.'")
  eq(reason, nil, "a quoted hit isn't unreadable combat")
  eq(parse.line("You begin casting Poison Bolt."), nil)
  eq(parse.line(""), nil)
  eq(parse.line(nil), nil)
  eq(parse.display_name("a_gnoll_pup01"), "a gnoll pup")
  eq(parse.display_name("##The_Old_Guard01"), "The Old Guard")
end)

case("parse: incoming spells without caster, rampage variants and personal resists", function()
  local e = ev("You have taken 1 point of damage.")
  eq(e.kind, "spell") eq(e.amount, 1) eq(e.dst, ME) eq(e.unknown, true)
  e = ev("Cold bites at you.  You have taken 1,000 points of damage.")
  eq(e.src, "Unknown spell source") eq(e.amount, 1000) eq(e.unknown, true)
  e = ev("You were hit by non-melee for 1,250 damage.")
  eq(e.kind, "spell") eq(e.amount, 1250) eq(e.unknown, true) eq(e.dst, ME)
  e = ev("A rat hits YOU for 75 points of damage. (Rampage)")
  eq(e.kind, "melee") eq(e.ability, "hit") eq(e.dst, ME) eq(e.amount, 75) eq(e.special, "Rampage")
  e = ev("A wolf bites Soandso for 6 points of damage. (Wild Rampage)")
  eq(e.src, "A wolf") eq(e.special, "Wild Rampage")
  e = ev("Your target resisted the Flame of Light spell.")
  eq(e.kind, "resist") eq(e.src, ME) eq(e.amount, nil) eq(e.ability, "Flame of Light")
  eq(parse.line("You resist the Flame of Light spell!"), nil)
  eq(parse.line("A rat tells you, 'You have taken 35 points of damage.'"), nil)
end)

case("parse: non-melee hits preserve commas, chat verbs and attack verbs in names", function()
  local e = ev("Bob hit Tris, the Hunter for 500 points of non-melee damage. (Ice Comet)")
  eq(e.kind, "spell") eq(e.src, "Bob") eq(e.dst, "Tris, the Hunter")
  eq(e.amount, 500) eq(e.ability, "Ice Comet")
  e = ev("Tris, the Hunter hit YOU for 101 points of non-melee damage.")
  eq(e.src, "Tris, the Hunter") eq(e.dst, ME) eq(e.amount, 101)
  e = ev("Bob hit the one who says no for 50 points of non-melee damage.")
  eq(e.dst, "the one who says no")
  e = ev("Bob hit a hit squad leader for 50 points of non-melee damage.")
  eq(e.src, "Bob") eq(e.dst, "a hit squad leader")
  e = ev("a hit squad leader hit YOU for 50 points of non-melee damage.")
  eq(e.src, "a hit squad leader") eq(e.dst, ME)
  e = ev("Frost, the Swift (Owner: Bob) hit Tris, the Hunter for 50 points of non-melee damage. (Frost)")
  eq(e.src, "Frost, the Swift") eq(e.owner, "Bob") eq(e.dst, "Tris, the Hunter")
end)

case("parse: a second hit delimiter requires a unique roster match when available", function()
  local names = { Bob = "friend", [ME] = "me", ["a hit squad leader"] = "enemy", ["the one who says no"] = "enemy" }
  local calls = 0
  local function classify(name)
    calls = calls + 1
    if names[name] then return { name = name, side = names[name] } end
    return { side = "other", reason = "unknown" }
  end
  local function report(pair)
    return parse.line(pair .. " for 50 points of non-melee damage. (Ice Comet)", classify)
  end
  eq(report("Bob hit Tris, the Hunter").dst, "Tris, the Hunter")
  eq(calls, 0)
  eq(report("the one who says no hit YOU").src, "the one who says no")
  eq(report("the one who says no tells you, Bob hit YOU"), nil)
  local e = report("Bob hit a hit squad leader")
  eq(e.src, "Bob") eq(e.dst, "a hit squad leader")
  e = report("a hit squad leader hit YOU")
  eq(e.src, "a hit squad leader") eq(e.dst, ME)
  e = report("a hit squad leader hit Bob")
  eq(e.src, "a hit squad leader") eq(e.dst, "Bob")
  e = report("Frost (Owner: Bob) hit a hit squad leader")
  eq(e.src, "Frost") eq(e.owner, "Bob") eq(e.dst, "a hit squad leader")
  eq(report("Wizard hit Someone hit Boss"), nil, "no recognized split")
  names["Bob hit a"], names["squad leader"] = "friend", "enemy"
  eq(report("Bob hit a hit squad leader"), nil, "two recognized splits")
  eq(report("Wizard says, Bob hit a hit squad leader"), nil)
  calls = 0
  eq(report(("Unknown hit "):rep(100) .. "Boss"), nil)
  check(calls <= 8, "bounded roster lookups on malformed input")
end)

case("parse: full spell reports reject speech, malformed names and unbalanced labels", function()
  local e = ev("A guard hit the knight for 1 point of non-melee damage. (Frost (Rank II))")
  eq(e.ability, "Frost (Rank II)") eq(e.amount, 1)
  for _, line in ipairs({
    "A guard says, Wizard hit Mage for 50 points of non-melee damage.",
    "Wizard tells you Mage hit Boss for 50 points of non-melee damage.",
    "Wizard tells you, Bob hit Tris, the Hunter for 50 points of non-melee damage. (Ice Comet)",
    "Wizard hit Boss, for 50 points of non-melee damage.",
    "Wizard hit Boss,Other for 50 points of non-melee damage.",
    "Wizard hit Boss:Other for 50 points of non-melee damage.",
    "Wizard hit Boss\tOther for 50 points of non-melee damage.",
    "Wizard hit Boss  for 50 points of non-melee damage.",
    "Wizard hit Boss for 50 points of non-melee damage. (Frost (Rank II)",
    "Wizard hit Boss for 50 points of non-melee damage. ( Frost)",
    "Wizard hit Boss for 50 points of non-melee damage. (Frost) more (spell)",
    "A guard shouts, You have taken 500 points of damage.",
    "Speaker: You have taken 500 points of damage.",
    "You were hit by non-melee for 3,22 damage.",
    "You deliver a critical blast! (50) (Frost) extra (Rank II)",
    "Your toxic affliction reaches critical toxicity in Boss! (80) (Venom) (Rank II)",
  }) do eq(parse.line(line), nil, line) end
end)

case("parse: diagnose unreadable numeric damage without inventing hits", function()
  for _, text in ipairs({
    "A rat hits YOU for 15 points of damage. (Unknown)",
    "You hit a rat for 1,2,3 points of damage.",
    "You hit a rat for ,500 points of non-melee damage.",
    "You hit a rat for 1234,567 points of non-melee damage.",
    "You hit a rat for 12345678901234567890123 points of non-melee damage.",
    "You whack a rat for 45 points of damage.",
  }) do
    local e, reason = parse.line(text)
    eq(e, nil) eq(reason, "unrecognized")
  end
  eq(ev("You hit a rat for 12,345,678 points of non-melee damage.").amount, 12345678)
  local _, reason = parse.line("You begin casting Fire.")
  eq(reason, nil)
end)

case("parse: squash meets the server's CleanMobName", function()
  -- a spell line names a mob stored with spaces as "awitheredcaretaker"; the spawn shows "a withered caretaker"
  local e = ev("Havre hit awitheredcaretaker for 1488 points of non-melee damage.")
  eq(e.kind, "spell") eq(e.dst, "awitheredcaretaker")
  eq(parse.squash(e.dst), parse.squash("a withered caretaker"))
  eq(parse.squash("a withered caretaker"), parse.squash(parse.display_name("a_withered_caretaker01")))
  eq(parse.squash("Soandso`s warder"), "soandso`swarder")
end)
