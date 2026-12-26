local fights = require('lib.fights')
local parse = require('lib.parse')
local capture = require('lib.capture')
local evidence = require('lib.evidence')
local history = require('lib.history')

local roster = {
  Me = { side = "me", class = 2 }, Tank = { side = "friend", class = 1 },
  Pet = { side = "friend", owner = "Tank", attribution = "Roster pet" },
  Wolf = { side = "friend", owner = "Tank", attribution = "Spawn owner" },
  Fog = { side = "other", reason = "ambiguous" }, Lost = { side = "other", reason = "unresolved_pet" },
  Boss = { side = "enemy" }, Add = { side = "enemy" },
}
local ctx = { me = "Me", scope = "group", zone = "Arena", wall = 12345,
  classify = function(name) return roster[name] or { side = "other", reason = "unknown" } end }

local function feed(F, at, line)
  return fights.event(F, assert(parse.line(line), line), at, ctx)
end

local function by(rows, name)
  for _, r in ipairs(rows) do if r.name == name then return r end end
  error("Missing row " .. name)
end

local function saved(F)
  local disk
  local count, err = history.save(F, function(t) disk = t end)
  eq(count, #F.history, err)
  local G = fights.new()
  history.restore(G, disk)
  return G
end

case("evidence: named crits beat anonymous notices and never pair with a conflicting spell", function()
  local F = fights.new()
  feed(F, 0, "You deliver a critical blast! (100) (Fire)")
  feed(F, 10, "You hit Boss for 100 points of non-melee damage. (Ice)")
  eq(by(F.current.diagnostics, "Unpaired crit notices").count, 1)
  feed(F, 20, "You hit Boss for 100 points of non-melee damage. (Fire)")
  eq(F.current.total, 200)
  eq(F.current.actors.Me.abilities.Ice.crit_damage, 0)
  eq(F.current.actors.Me.abilities.Fire.crit_damage, 100)
  eq(by(F.current.diagnostics, "Unpaired crit notices").count, 0)
  feed(F, 30, "You deliver a critical blast! (80)")
  feed(F, 35, "Your toxic affliction reaches critical toxicity in Boss! (80) (Venom)")
  feed(F, 40, "You hit Boss for 80 points of non-melee damage. (Venom)")
  feed(F, 45, "You hit Boss for 80 points of non-melee damage. (Arc)")
  eq(F.current.actors.Me.abilities.Venom.crit_damage, 80)
  eq(F.current.actors.Me.abilities.Arc.crit_damage, 80)
  feed(F, 50, "You deliver a critical blast! (70) (Bolt)")
  feed(F, 55, "You hit Boss for 70 points of non-melee damage.")
  eq(F.current.actors.Me.abilities.Spells.crit_damage, 70)
  feed(F, 60, "You deliver a critical blast! (60) (Flare)")
  feed(F, 1061, "You hit Boss for 60 points of non-melee damage. (Flare)")
  eq(F.current.actors.Me.abilities.Flare.crit_damage, 0)
  eq(by(F.current.diagnostics, "Unpaired crit notices").count, 1)
end)

case("evidence: actor, target and attack keep their intersections with separate or merged pets", function()
  local F = fights.new()
  feed(F, 0, "You slash Boss for 75 points of damage.")
  feed(F, 50, "You slash Add for 25 points of damage.")
  feed(F, 60, "Tank hits Add for 5 points of damage.")
  feed(F, 70, "Pet bites Boss for 15 points of damage.")
  feed(F, 80, "Wolf bites Boss for 10 points of damage.")
  feed(F, 90, "Pet (Owner: Tank) hit Add for 20 points of non-melee damage. (Spark)")
  local f = fights.finish(F)
  local boss = by(evidence.targets(f, "Me", "Slash"), "Boss")
  eq(boss.damage, 75) eq(boss.hits, 1) eq(boss.pct, 75) eq(boss.target_pct, 75)
  eq(#evidence.targets(f, "Tank", "Pet: Bite"), 1)
  eq(by(evidence.targets(f, "Tank", "Pet: Bite"), "Boss").pct, 50)
  eq(by(evidence.targets(f, "Pet", "Bite", "separate"), "Boss").damage, 15)
  local owners = evidence.identities(f)
  local seen = {}
  for _, row in ipairs(owners) do seen[row.reason] = true end
  check(seen["Explicit owner"] and seen["Roster pet"] and seen["Spawn owner"] and seen.Roster)
  local selected = assert(evidence.project(f, { pets = "separate", target = "Boss" }))
  eq(selected.total, 100) eq(selected.actors.Pet.damage, 15) eq(selected.actors.Wolf.damage, 10)
  eq(selected.actors.Me.damage, 75) eq(#fights.ranked(selected), 3)
  eq(fights.ranked(selected)[1].accuracy, nil, "no target-specific misses")
  eq(fights.ranked(selected)[1].active_dps, nil, "no target-specific clock")
  eq(selected.graph_omitted, true)
  eq(f.total, 150) eq(f.actors.Tank.damage, 50) eq(f.actors.Pet, nil)
  eq(evidence.project(f, { target = "Not present" }), nil)
  local G = saved(F)
  local g = G.history[1]
  eq(evidence.project(g, { pets = "separate" }).actors.Pet.damage, 35)
  eq(by(evidence.targets(g, "Tank"), "Boss").damage, 25)
end)

case("evidence: one pet-owner pair can be corrected and restored without changing other history", function()
  local F = fights.new({ merge_pets = false })
  feed(F, 0, "Pet bites Boss for 10 points of damage.")
  local prior = fights.finish(F)
  feed(F, 8000, "Pet bites Boss for 40 points of damage.")
  feed(F, 8010, "Pet (Owner: Me) hit Boss for 60 points of non-melee damage. (Shock)")
  eq(fights.correct_owner(F, F.current.id, "Pet", "Tank", "Me"), nil, "active fight")
  local f = fights.finish(F)
  eq(fights.correct_owner(F, f.id, "Pet", "Tank", "Absent"), nil)
  eq(fights.correct_owner(F, f.id, "Pet", "Absent", "Me"), nil)
  local g = assert(fights.correct_owner(F, f.id, "Pet", "Tank", "Me"))
  check(f ~= g and g.evidence.changed)
  eq(f.evidence.outgoing[1].override, nil)
  eq(evidence.project(g, { pets = "merged" }).actors.Me.damage, 100)
  eq(evidence.project(g, { pets = "separate" }).actors.Pet.damage, 100)
  eq(evidence.project(prior, { pets = "merged" }).actors.Tank.damage, 10)
  local G = saved(F)
  eq(evidence.project(fights.session(G), { pets = "merged" }).actors.Tank.damage, 10)
  local restored = assert(fights.correct_owner(G, g.id, "Pet", "Tank", nil))
  eq(restored.evidence.changed, nil)
  eq(evidence.project(restored, { pets = "merged" }).actors.Tank.damage, 40)
  eq(evidence.project(restored, { pets = "merged" }).actors.Me.damage, 60)
  eq(fights.session(G).total, 110)
end)

case("evidence: a late critical notice and a riposte move the same hit between ability rows", function()
  for _, first in ipairs({ false, true }) do
    local F = fights.new()
    feed(F, 0, "You slash Boss for 10 points of damage.")
    feed(F, 10, "You slash Boss for 70 points of damage.")
    feed(F, 15, first and "Me scores a critical hit! (70)" or "Boss tries to hit YOU, but YOU riposte!")
    feed(F, 20, first and "Boss tries to hit YOU, but YOU riposte!" or "Me scores a critical hit! (70)")
    local f = evidence.project(fights.finish(F), { target = "Boss" })
    eq(f.total, 80) eq(f.actors.Me.crit_damage, 70) eq(f.actors.Me.abilities.Slash.max, 10)
    eq(f.actors.Me.abilities.Riposte.crit_damage, 70)
    eq(evidence.targets(f, "Me", "Riposte")[1].damage, 70)
  end
end)

case("evidence: two tanks, grouped pets, all avoid forms, and special damage by actual victim", function()
  local F = fights.new()
  feed(F, 0, "Boss tries to hit Tank, but Tank dodges!")
  feed(F, 1, "Boss hits Tank for 10 points of damage.")
  feed(F, 2, "Boss hits Tank for 20 points of damage. (Rampage)")
  feed(F, 3, "Boss hits Tank for 30 points of damage. (Wild Rampage)")
  feed(F, 4, "Boss hits YOU for 20 points of damage.")
  feed(F, 5, "Add hits Tank for 15 points of damage.")
  feed(F, 6, "Boss hits Pet for 5 points of damage.")
  for i, word in ipairs({ "parries", "blocks", "ripostes" }) do
    feed(F, i + 10, "Boss tries to hit Tank, but Tank " .. word .. "!")
  end
  for i, word in ipairs({ "dodge", "parry", "block", "riposte" }) do
    feed(F, i + 20, "Boss tries to hit YOU, but YOU " .. word .. "!")
  end
  local f = fights.finish(F)
  eq(f.taken, 100) eq(f.actors.Tank.taken, 80)
  local tanks = evidence.victims(f)
  eq(#tanks, 3) eq(tanks[1].spike, 75) eq(tanks[1].max, 30) eq(tanks[1].misses, 4)
  eq(tanks[3].name, "Pet") eq(tanks[3].taken, 5)
  eq(#evidence.attackers(f, "Me"), 1)
  eq(evidence.attackers(f, "Me")[1].dealt, 20)
  eq(evidence.attackers(f, "Tank")[1].dealt, 60)
  local all, avoided = fights.mob_attacks(f, "Boss")
  eq(all[1].damage, 85) eq(all[1].avoided, 8)
  eq(#avoided, 4)
  for _, r in ipairs(avoided) do eq(r.count, 2) end
  local rows, results = fights.mob_attacks(f, "Boss", "Tank")
  eq(#rows, 1) eq(rows[1].damage, 60) eq(rows[1].hits, 3) eq(rows[1].avoided, 4)
  eq(#results, 4)
  local parts = rows[1].specials
  eq(by(parts, "Ordinary").damage, 10) eq(by(parts, "Rampage").damage, 20)
  eq(by(parts, "Wild Rampage").damage, 30)
  eq(#fights.mob_attacks(f, "Add", "Me"), 0)
  local g = saved(F).history[1]
  eq(fights.mob_attacks(g, "Boss", "Tank")[1].specials[3].damage, 30)
  eq(fights.mob_attacks(g, "Boss")[1].specials[1].damage, 35)
end)

case("evidence: old melee totals do not become ordinary hits in a mixed Rampage breakdown", function()
  local F = fights.new()
  feed(F, 0, "Boss hits Tank for 10 points of damage. (Rampage)")
  local legacy = fights.finish(F)
  local hit = legacy.mobs.Boss.attacks["melee:Hit"]
  hit.classified, hit.specials, legacy.evidence = nil, nil, nil
  local G = saved(F)
  eq(fights.mob_attacks(G.history[1], "Boss")[1].specials, nil)
  feed(G, 0, "Boss hits Tank for 20 points of damage.")
  feed(G, 1, "Boss hits Tank for 30 points of damage. (Rampage)")
  local s = fights.mob_attacks(fights.session(G), "Boss")[1]
  eq(s.damage, 60) eq(s.hits, 3)
  eq(by(s.specials, "Ordinary").damage, 20) eq(by(s.specials, "Rampage").damage, 30)
  eq(by(s.specials, "Unclassified").damage, 10)
  eq(fights.mob_attacks(G.history[1], "Boss")[1].specials, nil)
end)

case("evidence: an anonymous spell relabels its victim intersection exactly once", function()
  local F = fights.new()
  feed(F, 0, "You were hit by non-melee for 80 damage.")
  feed(F, 10, "You have taken 20 points of damage.")
  feed(F, 20, "Boss hit YOU for 80 points of non-melee damage. (Ice)")
  feed(F, 30, "Boss hit Tank for 80 points of non-melee damage. (Ice)")
  local f = fights.finish(F)
  eq(f.taken, 180)
  local unknown = fights.mob_attacks(f, "Unknown spell source", "Me")
  eq(unknown[1].max, 20) eq(unknown[1].hits, 1)
  eq(fights.mob_attacks(f, "Boss", "Me")[1].damage, 80)
  eq(fights.mob_attacks(f, "Boss", "Tank")[1].damage, 80)
  eq(by(f.diagnostics, "Taken").damage, 180)
end)

case("evidence: malformed links drop optional detail without reassigning summary damage", function()
  for _, damage in ipairs({
    function(e) e.outgoing[1].target = "Add" end,
    function(e) e.outgoing[1].actor = "Ghost" end,
    function(e) e.incoming[1].attacker = "Ghost" end,
    function(e) e.incoming[1].victim = "Ghost" end,
    function(e) e.outgoing[123456] = e.outgoing[1] end,
  }) do
    local F = fights.new()
    feed(F, 0, "You slash Boss for 50 points of damage.")
    feed(F, 1, "Add hits Tank for 10 points of damage.")
    local f = fights.finish(F)
    damage(f.evidence)
    local g = saved(F).history[1]
    eq(g.total, 50) eq(g.taken, 10) eq(g.evidence, nil) eq(g.evidence_omitted, true)
  end
end)

case("evidence: mixed selection keeps legacy totals and flags incompatible target and pet policies", function()
  local F = fights.new()
  feed(F, 0, "Pet bites Boss for 10 points of damage.")
  local one = assert(fights.correct_owner(F, fights.finish(F).id, "Pet", "Tank", "Me"))
  F.merge_pets = false
  local focused = { me = "Me", scope = "raid", target = "Boss", classify = ctx.classify }
  fights.event(F, parse.line("You hit Boss for 35 points of damage."), 3000, focused)
  local two = fights.finish(F)
  eq(two.resists_available, false)
  local same = fights.combine({ two })
  eq(same.target, "Boss") eq(same.merge_pets, false)
  two.evidence = nil
  local mixed = fights.combine({ one, two })
  eq(mixed.mixed_targets, true) eq(mixed.mixed_pets, true) eq(mixed.scope, "mixed")
  eq(mixed.target, nil) eq(mixed.merge_pets, nil)
  eq(mixed.resists_available, false)
  eq(evidence.project(mixed, {}).total, 45, "an unsupported correction does not remove old damage")
  eq(evidence.project(mixed, { pets = "merged" }), nil)
end)

case("evidence: diagnostics stay with their encounter through saving, live overlays, selection and merge", function()
  local F = fights.new()
  feed(F, 0, "You slash Boss for 10 points of damage.")
  local rev = F.rev
  feed(F, 10, "Lost hits Boss for 25 points of damage.")
  check(F.rev > rev, "rejected damage updates the live audit")
  rev = F.rev
  feed(F, 15, "Boss tries to hit YOU, but YOU block!")
  check(F.rev > rev, "avoids update live defense")
  feed(F, 20, "Fog hits Boss for 33 points of damage.")
  feed(F, 30, "Someone hits Boss for 100 points of damage.")
  feed(F, 40, "Your target resisted the Ice spell.")
  feed(F, 50, "You deliver a critical blast! (150)")
  check(capture.unreadable(F.current, "unrecognized"))
  local old = fights.finish(F)
  eq(by(old.diagnostics, "Unknown pet owner").damage, 25)
  eq(by(old.diagnostics, "Ambiguous identity").damage, 33)
  eq(by(old.diagnostics, "Unknown source").damage, 100)
  eq(by(old.diagnostics, "Unreadable damage").count, 1)
  eq(by(old.diagnostics, "Unpaired crit notices").count, 1)
  eq(#old.evidence.rejected, 2)
  eq(fights.ranked(old)[1].resists_available, true)
  eq(by(fights.abilities(old, "Me"), "Ice").resists_available, true)
  local prev = fights.session(F)
  feed(F, 10000, "Tank hits Boss for 90 points of damage.")
  eq(fights.ranked(F.current)[1].resists_available, false)
  eq(by(fights.session(F).diagnostics, "Melee").damage, 100)
  eq(#fights.session(F).evidence.outgoing, 2)
  eq(by(prev.diagnostics, "Melee").damage, 10) eq(#prev.evidence.outgoing, 1)
  local recent = fights.finish(F)
  eq(by(recent.diagnostics, "Unknown source").count, 0)
  local s = fights.combine({ old, recent })
  eq(s.duration, 2) eq(s.total, 100) eq(by(s.diagnostics, "Melee").damage, 100)
  eq(#F.history, 2)
  local merged = assert(fights.merge(F, recent.id))
  eq(merged.duration, 10) eq(evidence.targets(merged, "Me")[1].damage, 10)
  eq(by(saved(F).history[1].diagnostics, "Melee").damage, 100)
  feed(F, 11000, "You slash Boss for 10 points of damage.")
  local f = fights.finish(F)
  f.evidence, f.diagnostics = nil, nil
  eq(evidence.attackers(f, "Me"), nil)
  eq(evidence.targets(f, "Me"), nil)
  eq(evidence.project(f, { target = "Boss" }), nil)
  local mixed = fights.combine({ merged, f })
  check(mixed.evidence.partial and mixed.diagnostics_partial)
  eq(evidence.targets(mixed, "Me"), nil)
end)

case("evidence: observed personal casts and bounded linked detail leave hit totals intact", function()
  local F = fights.new()
  local p = { casting_spell_id = 0xffffffff, zone_id = 1, spawn_id = 1 }
  local hs = { spell = function(id) return id == 1 and { name = "Ice" } or nil end }
  local function sample(t, id)
    p.casting_spell_id = id
    return fights.cast(F, p, hs, t)
  end
  eq(sample(0, 0xffffffff), false)
  feed(F, 100, "You slash Boss for 5 points of damage.")
  eq(sample(200, 1), true)
  eq(sample(300, 1), false)
  eq(sample(400, 0), false)
  eq(sample(500, 2), true)
  local f = fights.finish(F)
  eq(f.total, 5) eq(#f.evidence.casts, 2) eq(f.evidence.casts[1].age, 0.1)
  eq(f.evidence.casts[2].name, "Spell 2") eq(f.evidence.counts.Ice, 1)
  feed(F, 1100, "You slash Boss for 10 points of damage.")
  sample(1200, 1)
  local g = fights.merge(F, fights.finish(F).id)
  eq(g.evidence.casts[3].age, 1.1) eq(g.evidence.counts.Ice, 2)
  eq(saved(F).history[1].evidence.casts[1].fight, g.id)
  feed(F, 2000, "You slash Boss for 10 points of damage.")
  for i = 1, evidence.CAST_LIMIT + 10 do sample(2000 + i, i + 1) end
  eq(#F.current.evidence.casts, evidence.CAST_LIMIT)
  check(F.current.evidence.casts_partial)
  for i = 1, evidence.ROW_LIMIT do
    feed(F, 3000 + i, "You hit Boss for 1 point of non-melee damage. (Proc " .. i .. ")")
  end
  local full = fights.finish(F)
  eq(full.total, evidence.ROW_LIMIT + 10)
  eq(#full.evidence.outgoing, evidence.ROW_LIMIT)
  eq(full.evidence.outgoing_partial, true) eq(evidence.project(full, { target = "Boss" }), nil)
  full.evidence.outgoing[1].damage = -1
  local G = fights.new()
  fights.restore(G, { full })
  eq(G.history[1].evidence, nil) eq(G.history[1].total, full.total)
end)

-- Optional desktop stress run: lua tests/run.lua --bench-capture [40]
-- 60 synthetic 15-minute raid pulls with 20 (or 40) abilities per player.
-- No I/O. These are sampled Lua heap sizes, not a process peak or a live frame-time measurement.
if arg[1] == "--bench-capture" then
  local F = fights.new({ max_history = 60 })
  local spawn = { Boss = { side = "enemy" }, Add = { side = "enemy" } }
  local raid = { me = "Hero01", scope = "raid", zone = "Test", wall = 1234,
    classify = function(n) return spawn[n] or { side = "other" } end }
  local abilities, lines, total = arg[2] == "40" and 40 or 20, {}, 0
  for i = 1, 72 do
    local player = ("Hero%02d"):format(i)
    spawn[player] = { side = i == 1 and "me" or "friend", class = i % 16 + 1 }
    for j = 1, abilities do
      local target = j > 9 and "Add" or "Boss"
      lines[#lines + 1] = ("%s hit %s for %d points of non-melee damage. (Spell %d)"):format(player, target, i+j, j)
      total = total + i + j
    end
    lines[#lines + 1] = ("Boss hits %s for 123 points of damage."):format(player)
    lines[#lines + 1] = ("Boss tries to hit %s, but %s dodges!"):format(player, player)
    lines[#lines + 1] = ("Hero01 has healed %s for 54 points of damage. (Restoration)"):format(player)
  end
  local function sample(label)
    local before = collectgarbage("count")
    collectgarbage("collect")
    print(("%s heap before/after full GC: %.2f / %.2f MiB"):format(label, before/1024, collectgarbage("count")/1024))
  end
  sample("Setup")
  local start = os.clock()
  for pull = 1, 60 do
    for i, line in ipairs(lines) do
      local now = (pull - 1) * 1000000 + (i - 1) * 899000 // (#lines - 1)
      fights.event(F, assert(parse.line(line)), now, raid)
    end
    fights.finish(F)
    if pull % 10 == 0 then sample(pull .. " completed") end
  end
  print(("%d events including GC: %.1f us/event"):format(#lines * 60, (os.clock() - start) * 1e6 / (#lines * 60)))
  local linked, graphs = 0, 0
  for _, f in ipairs(F.history) do
    if f.evidence then linked = linked + 1 end
    if not f.graph_omitted then graphs = graphs + 1 end
  end
  print(("Retained %d graphs and %d linked fights"):format(graphs, linked))
  local prior = fights.session(F)
  eq(prior.total, 60 * total)
  eq(prior.taken, 60 * 72 * 123)
  eq(prior.healing, 60 * 72 * 54)
  fights.event(F, parse.line(lines[1]), 1000000000, raid)
  collectgarbage("stop")
  local kib, live = collectgarbage("count")
  start = os.clock()
  for _ = 1, 100 do live = fights.session(F) end
  local us, alloc = (os.clock() - start) * 10000, (collectgarbage("count") - kib) / 100
  collectgarbage("restart")
  print(("Live session: %.1f us, %.1f KiB/query"):format(us, alloc))
  eq(live.total, prior.total + 2)
  sample("After live session")
  local pages = {}
  local n, err = history.save(F, function(t) pages[0] = t end, {
    write = function(_, i, t) pages[i] = t end })
  print(("Simulated save: %d fights, %s"):format(n, err or "complete"))
  eq(n, 60)
  sample("After save")
  F, prior, live = nil, nil, nil
  collectgarbage("collect")
  local restored = fights.new({ max_history = 60 })
  history.restore(restored, pages[0], { read = function(_, i) return pages[i] end })
  eq(#restored.history, 60)
  eq(fights.session(restored).total, 60 * total)
  eq(fights.session(restored).taken, 60 * 72 * 123)
  eq(fights.session(restored).healing, 60 * 72 * 54)
  sample("After reload")
end
