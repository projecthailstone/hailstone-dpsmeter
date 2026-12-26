local parse = require('lib.parse')
local fights = require('lib.fights')
local capture = require('lib.capture')
local history = require('lib.history')

local names = {
  Me = { side = "me", class = 2 },
  Tank = { side = "friend", class = 1 },
  Medic = { side = "friend", class = 6 },
  Pet = { side = "friend", owner = "Tank" },
  Stranger = { side = "other", reason = "scope" },
  Gnoll = { side = "enemy" },
}
local ctx = { me = "Me", zone = "Test", scope = "raid",
  classify = function(n) return names[n] or { side = "other", reason = "unknown" } end }
local function feed(F, now, text, audit)
  local ev, why = parse.line(text)
  local ok, reason, direction, paired, victim = fights.event(F, ev, now, ctx)
  if audit then capture.record(audit, ev, ok, why or reason, direction, paired) end
  return ok, reason, direction, paired, victim
end

local hit = "Gnoll hits Tank for 120 points of damage."
local restore = "You have healed Tank for 80 points of damage. (Restore)"
local tick = "You have healed Tank for 20 hit points with your Renewal."

case("healing: observe only in combat, respect scope and avoid prolonging pulls", function()
  local F = fights.new()
  eq(feed(F, 0, restore), false)
  eq(feed(F, 10, "You perform an exceptional heal! (80)"), false)
  eq(F.current, nil)
  feed(F, 1000, hit)
  local f = F.current
  eq(feed(F, 1050, "Stranger has healed Tank for 10 points."), false)
  eq(feed(F, 1100, "You have healed Gnoll for 10 points."), false)
  eq(feed(F, 1150, "Missing has healed you for 12 points."), false)
  eq(feed(F, 1200, "You have healed Tank for 0 points."), false)
  eq(feed(F, 1210, "You have healed Tank for 1,23 points."), false)
  eq(f.healing, 0)
  local ok, reason, direction, paired, victim = feed(F, 2000, restore)
  eq(ok, true) eq(reason, "counted") eq(direction, "healing") eq(paired, false) eq(victim, "Tank")
  feed(F, 6500, tick)
  eq(f.healing, 100) eq(f.total, 0) eq(f.taken, 120) eq(f.last, 1000)
  eq(f.grace_healing, 100, "heals after the final hit remain visible")
  eq(f.actors.Me.healing, 100) eq(f.actors.Tank.received, 100)
  eq(f.actors.Me.hits, 0) eq(#fights.ranked(f, "damage"), 0)
  eq(fights.tick(F, 7000), f)
  eq(f.duration, 1)
  eq(#fights.heal_spells(f, "Absent"), 0)
end)

case("healing: rank either direction and inspect spells, recipients and casters", function()
  local F, audit = fights.new(), capture.new()
  feed(F, 0, hit)
  feed(F, 10, "You perform an exceptional heal! (80)", audit)
  feed(F, 11, "Medic has healed Tank for 80 points.", audit)
  feed(F, 12, "You hit Gnoll for 80 points of non-melee damage.", audit)
  feed(F, 13, restore, audit)
  feed(F, 14, restore, audit)
  feed(F, 2000, "You perform an exceptional heal! (70)", audit)
  feed(F, 2013, tick, audit)
  feed(F, 2400, "Medic performs an exceptional heal! (50)", audit)
  feed(F, 2500, "Medic healed you for 50 hit points by Renewal.", audit)
  feed(F, 3013, "You have been healed for 30 hit points by your Renewal.", audit)
  feed(F, 4000, hit)
  local f = F.current
  eq(f.total, 80) eq(f.healing, 340)
  eq(f.grace_healing, 0, "later damage moves the end of combat")
  eq(f.actors.Me.crits, 0, "an exceptional heal cannot pair with a blast")
  eq(audit.unpaired.count, 1, "the 70 point notice has no matching amount")
  eq(audit.heal.count, 3) eq(audit.heal.damage, 240)
  eq(audit.hot.count, 3) eq(audit.hot.damage, 100)
  local r = fights.ranked(f, "healing")
  eq(#r, 2) eq(r[1].name, "Me") eq(r[1].class, 2) eq(r[1].healing, 210) eq(r[1].received, 80)
  eq(r[1].value, 210) eq(r[1].avg, 52.5) eq(r[1].pct, 210 / 340 * 100)
  eq(r[1].hps, 52.5) eq(r[1].active_hps, 70)
  eq(r[1].hits, 4) eq(r[1].crits, 1) eq(r[1].hot_ticks, 2)
  eq(r[1].other_amount, 160) eq(r[1].hot_amount, 50) eq(r[1].crit_amount, 80)
  eq(r[1].max, 80) eq(r[1].max_ability, "Restore") eq(r[2].crits, 1)
  local spells = fights.heal_spells(f, "Me", "healing")
  eq(spells[1].name, "Restore") eq(spells[1].hits, 2) eq(spells[1].crits, 1)
  eq(spells[2].name, "Renewal") eq(spells[2].value, 50) eq(spells[2].avg, 25)
  local to = fights.heal_targets(f, "Me", "healing")
  eq(to[1].name, "Tank") eq(to[1].value, 180) eq(to[2].name, "Me") eq(to[2].value, 30)
  local partner = fights.heal_spells(f, "Me", "healing", "Tank")
  eq(#partner, 2) eq(partner[2].value, 20) eq(partner[2].pct, 20 / 180 * 100)
  eq(fights.heal_spells(f, "Tank", "received", "Me")[1].value, 160)
  eq(fights.heal_spells(f, "Tank", "received", "Medic")[1].value, 80)
  eq(#fights.heal_spells(f, "Tank", "received", "Absent"), 0)
  local received = fights.ranked(f, "received")
  eq(received[1].name, "Tank") eq(received[1].value, 260) eq(received[1].hps, 65)
  eq(received[1].active_hps, 260 / 2.002) eq(received[1].hits, 4)
  local from = fights.heal_targets(f, "Tank", "received")
  eq(from[1].name, "Me") eq(from[1].value, 180) eq(from[2].name, "Medic")
  local incoming = fights.heal_spells(f, "Me", "received")
  eq(#incoming, 1) eq(incoming[1].value, 80) eq(incoming[1].crits, 1)
  eq(incoming[1].other_amount, 0) eq(incoming[1].hot_amount, 80) eq(incoming[1].crit_amount, 50)
end)

case("healing: anonymous heals have no invented caster, pet merging leaves recaps on the victim", function()
  for _, merge in ipairs({ true, false }) do
    local F = fights.new({ merge_pets = merge })
    feed(F, 0, hit)
    feed(F, 10, "You have been healed for 19 points of damage.")
    feed(F, 100, "Pet has healed himself for 20 points.")
    feed(F, 200, "You have healed Pet for 20 points.")
    feed(F, 300, "Pet has been slain by Gnoll!")
    local f = F.current
    local key = merge and "Tank" or "Pet"
    eq(f.actors[key].healing, 20) eq(f.actors[key].received, 40)
    eq(f.actors["Unknown healer"].healing, 19) eq(f.actors.Me.received, 19)
    eq(f.recaps[1].victim, "Pet") eq(f.recaps[1].healing, 40)
    eq(f.recaps[1].events[1].src, "Pet") eq(f.recaps[1].events[2].src, "Me")
  end
end)

case("healing: an exceptional heal notice is consumed at most once and expires", function()
  local F = fights.new()
  feed(F, 0, hit)
  feed(F, 20, "You perform an exceptional heal! (80)")
  local event = parse.line(restore)
  fights.event(F, event, 21, ctx)
  fights.event(F, event, 22, ctx)
  feed(F, 100, "You perform an exceptional heal! (80)")
  fights.event(F, event, 1101, ctx)
  local r = fights.ranked(F.current, "healing")[1]
  eq(r.crits, 1) eq(r.hits, 3) eq(r.value, 240)
end)

case("healing: a focused encounter counts only heals on tracked participants", function()
  local F = fights.new()
  local focus = { me = ctx.me, target = "Gnoll", classify = ctx.classify }
  fights.event(F, parse.line(hit), 0, focus)
  eq(fights.event(F, parse.line("You have healed Medic for 40 points."), 100, focus), false)
  eq(fights.event(F, parse.line(restore), 200, focus), true)
  eq(F.current.healing, 80)
end)

case("healing: session overlay, merge, graphs and compact restore", function()
  local F = fights.new()
  feed(F, 0, hit)
  feed(F, 1000, restore)
  feed(F, 2000, hit)
  local older = fights.finish(F)
  local cached = fights.session(F)
  feed(F, 5000, hit)
  feed(F, 6000, restore)
  feed(F, 7000, tick)
  feed(F, 8000, hit)
  for _ = 1, 2 do
    local session = fights.session(F)
    eq(session.healing, 180) eq(session.duration, 5)
    local r = fights.ranked(session, "healing")[1]
    eq(r.hps, 36) eq(r.active_hps, 90)
    eq(fights.heal_spells(session, "Me")[1].value, 160)
  end
  eq(fights.ranked(cached, "healing")[1].value, 80)
  eq(fights.heal_spells(older, "Me")[1].value, 80)
  local merged = fights.merge(F, fights.finish(F).id)
  eq(merged.healing, 180) eq(merged.duration, 8)
  eq(fights.ranked(merged, "received")[1].active_hps, 30)
  eq(merged.heal_timeline[2], 80) eq(merged.heal_timeline[7], 80) eq(merged.heal_timeline[8], 20)
  eq(merged.actors.Me.heal_timeline[8], 20) eq(merged.actors.Tank.received_timeline[8], 20)
  eq(merged.taken_timeline[1], 120) eq(merged.actors.Tank.taken_timeline[9], 120)
  local disk, G = nil, fights.new()
  eq(history.save(F, function(t) disk = t end), 1)
  history.restore(G, disk)
  eq(#G.history, 1)
  eq(fights.ranked(G.history[1], "healing")[1].avg, 60)
  eq(fights.ranked(G.history[1], "received")[1].hot_amount, 20)
  eq(G.history[1].actors.Tank.received_timeline[8], 20)
  eq(#fights.ranked(fights.session(G, true), "healing"), 0)
  eq(fights.session(G).healing, 180)
end)

case("healing: graphs move with combat and retain a heal after the last damage", function()
  local F = fights.new()
  feed(F, 0, hit)
  feed(F, 895000, restore)
  feed(F, 900000, hit)
  feed(F, 901000, tick)
  local f = fights.finish(F)
  check(f.offset > 0)
  eq(f.actors.Me.heal_timeline[896 - f.offset], 80)
  eq(f.actors.Tank.received_timeline[902 - f.offset], 20)
  eq(f.actors.Tank.taken_timeline[901 - f.offset], 120)
  feed(F, 910000, hit)
  feed(F, 913000, tick)
  local m = fights.merge(F, fights.finish(F).id)
  eq(m.heal_timeline[914 - m.offset], 20)
  check(#m.heal_timeline <= fights.TIMELINE_MAX)
end)

case("healing: legacy history stays unknown and invalid detail rows are discarded", function()
  local F = fights.new()
  fights.restore(F, { { id = 1, actors = {}, mobs = {}, total = 0, duration = 1 } })
  eq(F.history[1].healing, nil)
  eq(#fights.ranked(F.history[1], "healing"), 0)
  feed(F, 0, hit)
  feed(F, 1, restore)
  local s = fights.session(F)
  eq(s.healing_partial, true) eq(s.healing, 80)
  for _, corrupt in ipairs({
    function(f) f.healing = 0 end,
    function(_, a) a.healing_first = "bad" end,
    function(_, a) a.heals.Tank = false end,
    function(_, a) a.heals.Missing = a.heals.Tank end,
    function(_, _, r) r.hits = 0 end,
    function(_, _, r) r.amount = math.huge end,
    function(_, _, r) r.crits = 2 end,
    function(_, _, r) r.hot_ticks = 1.5 end,
    function(_, _, r) r.hot_amount = r.amount + 1 end,
    function(_, _, r) r.crit_amount = -3 end,
    function(_, _, r) r.max = 81 end,
  }) do
    local X, Y = fights.new(), fights.new()
    feed(X, 0, hit)
    feed(X, 10, restore)
    local f = fights.finish(X)
    local a = f.actors.Me
    corrupt(f, a, a.heals.Tank.Restore)
    fights.restore(Y, { f })
    eq(#Y.history, 0)
  end
end)
