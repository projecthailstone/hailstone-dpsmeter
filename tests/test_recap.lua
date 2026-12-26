local fights = require('lib.fights')
local parse = require('lib.parse')
local recap = require('lib.recap')
local history = require('lib.history')
local observations = require('lib.observations')
local report = require('lib.report')

local ctx = { me = "Ari", zone = "Caverns", scope = "group", wall = 111, classify = function(n)
  if n == "Ari" then return { side = "me" } end
  if n == "Medic" then return { side = "friend" } end
  if n == "Pup" then return { side = "friend", owner = "Ari" } end
  return { side = "enemy" }
end }
local function feed(F, now, text)
  return fights.event(F, assert(parse.line(text)), now, ctx)
end
local hit = "Biter bites YOU for 19 points of damage."
local heal = "Medic has healed you for 14 points."
local dead = "You have been slain by Biter!"

case("recap: one victim, one life, elapsed window, paired reports, HP samples and burst damage", function()
  local F = fights.new({ idle_ms = 60000 })
  F.recap_seconds = 10
  feed(F, 0, hit)
  feed(F, 1000, hit)
  feed(F, 2000, "Biter tries to bite YOU, but YOU parry!")
  feed(F, 3000, "Biter bites Pup for 120 points of damage.")
  feed(F, 4000, "You have healed Pup for 30 points.")
  feed(F, 4200, "Pup has been slain by Biter!")
  feed(F, 7000, "You have taken 41 points of damage.")
  feed(F, 7050, "Biter hit YOU for 41 points of non-melee damage. (Freeze)")
  recap.hp(F, 7100, "Ari", 35.3)
  feed(F, 7150, heal)
  feed(F, 7200, hit)
  feed(F, 11000, dead)
  local deaths = recap.list(F.current)
  eq(#deaths, 2)
  local d = deaths[1]
  eq(d.killer, "Biter") eq(d.victim, "Ari") eq(d.age, 11) eq(d.seconds, 10)
  eq(d.damage, 79) eq(d.healing, 14) eq(d.last_heal, 3.85)
  eq(#d.events, 5) eq(d.events[1].ago, 10) eq(d.events[2].src, "Biter")
  eq(d.events[2].ability, "Freeze") eq(d.events[3].hp, 35) eq(d.events[4].kind, "heal")
  eq(deaths[2].victim, "Pup") eq(deaths[2].damage, 120) eq(deaths[2].healing, 30)
  local ari, pup = F.current.tanks.Ari, F.current.tanks.Pup
  check(pup.taken > ari.taken, "the pet took the most") eq(ari.spike, 60) eq(ari.max, 41)
  eq(ari.melee_hits, 3) eq(ari.misses, 1)
  feed(F, 11500, hit)
  feed(F, 11600, dead)
  eq(recap.list(F.current)[1].damage, 19)
  eq(recap.list(F.current)[1].last_heal, nil)
  check(report.recap(d):find("slain by Biter", 1, true))
end)

case("recap: bound heavy traffic, clear before the next pull and preserve reported death counts", function()
  local F = fights.new()
  for i = 1, 300 do feed(F, i, hit) end
  feed(F, 500, dead)
  local first = recap.list(F.current)[1]
  eq(#first.events, 256) eq(first.truncated, true) eq(first.damage, 256 * 19)
  eq(first.events[1].ago, 0.455)
  eq(F.current.tanks.Ari.spike, 5700)
  for i = 1, 100 do feed(F, 500 + i * 2, hit) feed(F, 501 + i * 2, dead) end
  eq(#F.current.deaths, 101) eq(#recap.list(F.current), 96)
  feed(F, 900, hit)
  fights.finish(F)
  eq(F.trails, nil)
  feed(F, 910, hit)
  feed(F, 930, dead)
  eq(recap.list(F.current)[1].damage, 19)
  fights.clear(F)
  eq(#recap.list(fights.session(F)), 0)
end)

case("recap: only count consecutive observed intervals, isolate target changes and missing data", function()
  local F = fights.new()
  local p = { name = "Ari", spawn_id = 2, target_id = 7, buff_slots = 2, cur_hp = 750, max_hp = 1000 }
  local shield, visible, b, incarnation = true, true, 2, 1
  local hs = {
    buff = function(i) if i == 2 and shield then return { spell_id = 1 } end end,
    spawn = function(id) return { id = id, incarnation = incarnation, name = "Biter" } end,
    spell = function(id)
      return { name = "Spell" .. id, effects = { { effect = ({ 55, 31, 0, 100, 99, 22 })[id], base = -10 } } }
    end,
  }
  local mq = { TLO = { Target = {
    BuffsPopulated = function() return visible end, BuffCount = function() return 1 end,
    Buff = function() return { Spell = { ID = function() return b end } } end,
  } } }
  local roster = { classify = function() return { side = "enemy" } end, players = {} }
  local function sample(t) observations.tick(F, t, p, mq, hs, roster, recap) end
  feed(F, 0, hit)
  sample(0)
  sample(200)
  eq(F.current.effects, nil)
  shield, b = false, 3
  sample(500)
  visible = false
  sample(750)
  visible = true
  sample(1000)
  incarnation = 2
  sample(1250)
  b = 4
  sample(1750)
  b = 5
  sample(2250)
  b = 6
  sample(2750)
  shield = true
  sample(3250)
  sample(8000)
  feed(F, 8001, dead)
  local f = fights.finish(F)
  local rows = observations.list(f)
  eq(#rows, 6)
  eq(f.effects.Biter.observed, 2500)
  eq(f.effects.Ari.observed, 3250)
  eq(f.effects.Biter.spells[3].ms, 500)
  eq(f.effects.Biter.spells[3].kind, "DoT")
  eq(f.effects.Biter.spells[4].kind, "HoT")
  eq(f.effects.Biter.spells[5].kind, "Root")
  eq(f.effects.Biter.spells[6].kind, "Charm")
  local d = recap.list(f)[1]
  eq(d.events[2].hp, 75)
  eq(d.events[3].kind, "fade") eq(d.events[3].ability, "Spell1")
  eq(d.events[5].kind, "gain")
  local disk
  history.save(F, function(list) disk = list end)
  local B = fights.new()
  history.restore(B, disk)
  eq(#observations.list(fights.session(B)), 6)
  local saved = B.history[1]
  saved.effects.Biter.spells[3].ms = 5000
  eq(observations.valid(saved), false)
  saved.recaps[1].events[1].amount = -1
  eq(recap.valid(saved), false)
end)

case("recap: immutable login rollups, merged times, restored history, healing and death export", function()
  local F = fights.new()
  for _, t in ipairs({ 0, 10000 }) do
    feed(F, t, hit)
    feed(F, t + 1000, heal)
    feed(F, t + 2000, hit)
    feed(F, t + 2001, dead)
    local s = fights.session(F)
    eq(#s.recaps, t == 0 and 1 or 2)
    eq(s.tanks.Ari.taken, t == 0 and 38 or 76)
    local second = fights.session(F)
    eq(#second.recaps, #s.recaps) eq(second.tanks.Ari.taken, s.tanks.Ari.taken)
    fights.finish(F)
  end
  local f = fights.merge(F, 2)
  local list = recap.list(f)
  eq(#list, 2) eq(list[1].fight, 2) check(math.abs(list[1].age - 12.001) < 0.001)
  eq(list[2].age, 2.001) eq(f.tanks.Ari.taken, 76)
  local disk
  history.save(F, function(data) disk = data end)
  local B = fights.new()
  history.restore(B, disk)
  local g = B.history[1]
  eq(#recap.list(g), 2) eq(g.tanks.Ari.taken, 76)
  eq(#recap.list(fights.session(B, true)), 0)
  local csv = report.csv(g, { name = "Biter", zone = "Test", duration = 12 })
  check(csv:find('"heal",', 1, true)) check(csv:find('"death",', 1, true))
  check(csv:find('"Medic","","",0,0', 1, true), "healers with no damage are included")
  local _, width = csv:match("^[^\r\n]+"):gsub(",", "")
  check(width >= 39, "all original columns retained")
  for line in csv:gmatch("[^\r\n]+") do
    local _, commas = line:gsub(",", "")
    eq(commas, width, "stable export width")
  end
end)
