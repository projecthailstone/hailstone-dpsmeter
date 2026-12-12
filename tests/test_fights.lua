local parse = require('lib.parse')
local fights = require('lib.fights')

-- Me (Bard), a group member Soandso, her pet, a stranger and two gnolls.
local WHO = {
  Me = { side = "me", class = 8 },
  Soandso = { side = "friend", class = 13 },
  ["Soandso`s warder"] = { side = "friend", owner = "Soandso" },
  Stranger = { side = "other" },
  ["a gnoll"] = { side = "enemy" },
  ["a gnoll scout"] = { side = "enemy" },
}
local ctx = { me = "Me", wall = 1000, zone = "qeynos2",
  classify = function(name)
    -- as the script does: a name at a sentence's start may be capitalised
    local w = WHO[name]
    if w then return w end
    local low = name:sub(1, 1):lower() .. name:sub(2)
    if WHO[low] then
      local c = {}
      for k, v in pairs(WHO[low]) do c[k] = v end
      c.name = low
      return c
    end
    return { side = "other" }
  end }

local function feed(F, now, line)
  return fights.event(F, parse.line(line), now, ctx)
end

case("fights: a fight starts with our first hit, adds up damage and ends when quiet", function()
  local F = fights.new({ idle_ms = 5000 })
  eq(feed(F, 0, "You try to hit a gnoll, but miss!"), false, "a miss starts nothing")
  eq(F.current, nil)
  eq(feed(F, 1000, "You slash a gnoll for 100 points of damage."), true)
  check(F.current ~= nil, "started")
  feed(F, 1500, "You try to hit a gnoll, but miss!")
  feed(F, 2500, "Soandso hit a gnoll for 300 points of non-melee damage.")
  feed(F, 3000, "Soandso`s warder bites a gnoll scout for 50 points of damage.")
  feed(F, 3200, "A gnoll hits YOU for 40 points of damage.")
  feed(F, 3300, "Stranger slashes a gnoll for 999 points of damage.")
  feed(F, 3400, "Soandso scores a critical hit! (77)")
  local f = F.current
  eq(f.total, 450, "the stranger is not counted")
  eq(f.actors.Soandso.damage, 350, "the pet's damage goes to its owner")
  eq(f.actors.Soandso.pet, 50)
  eq(f.actors.Soandso.crits, 0, "no matching hit for the notice")
  eq(f.actors.Me.misses, 2, "include the opening miss")
  eq(f.actors.Me.taken, 40)
  eq(f.taken, 40)
  eq(f.mobs["a gnoll"].dealt, 40)
  eq(f.timeline[1], 100, "second 1") eq(f.timeline[2], 300, "second 2") eq(f.timeline[3], 50, "second 3")
  eq(fights.duration(f), 2.2, "first to last hit, taken ones too")
  eq(fights.tick(F, 7000), nil, "not yet quiet")
  local done = fights.tick(F, 8300)
  check(done ~= nil, "ended")
  eq(F.current, nil)
  eq(done.name, "a gnoll", "named after the mob that took the most")
  eq(done.extra, 1)
  eq(#F.history, 1)

  local r = fights.ranked(done)
  eq(r[1].name, "Soandso") eq(r[2].name, "Me")
  eq(r[2].accuracy, 1 / 3 * 100, "one melee hit, two misses")
  eq(math.floor(r[1].pct + 0.5), 78)
  local ab = fights.abilities(done, "Soandso")
  eq(ab[1].name, "Spells") eq(ab[2].name, "Pet: Bite")
  local taken = fights.ranked(done, "taken")
  eq(#taken, 1) eq(taken[1].name, "Me")
end)

case("fights: a kill ends the fight sooner; pets kept apart when asked", function()
  local F = fights.new({ idle_ms = 6000, after_kill_ms = 2000, merge_pets = false })
  feed(F, 0, "Soandso`s warder bites a gnoll for 50 points of damage.")
  feed(F, 500, "You have slain a gnoll!")
  eq(F.current.kills, 1)
  check(F.current.mobs["a gnoll"].killed, "killed")
  eq(F.current.actors["Soandso`s warder"].damage, 50, "the pet on its own")
  eq(fights.tick(F, 2000), nil)
  check(fights.tick(F, 2600) ~= nil, "ended after the kill")
end)

case("fights: Triune pet proc and player spells count with their spell names", function()
  -- Pet spawn data may not have arrived yet. The server's owner annotation still identifies our pet.
  local triune = { me = "Tripet", wall = 1000, zone = "gukbottom",
    classify = function(name)
      if name == "Tripet" then return { side = "me", name = name } end
      if name == "a wan ghoul knight" then return { side = "enemy", name = name } end
      return { side = "other" }
    end }
  local proc = "Frost (Owner: Tripet) hit a wan ghoul knight for 108 points of non-melee damage. (Spirit of Inferno Strike)"
  local bolt = "Tripet hit a wan ghoul knight for 59 points of non-melee damage. (Bolt of Flame)"
  local F = fights.new()
  eq(fights.event(F, parse.line(proc), 1000, triune), true)
  eq(fights.event(F, parse.line(bolt), 2000, triune), true)
  local f = F.current
  check(f ~= nil)
  eq(f.total, 167) eq(f.actors.Tripet.damage, 167) eq(f.actors.Tripet.pet, 108)
  eq(f.actors.Tripet.hits, 2)
  eq(f.actors.Tripet.abilities["Pet: Spirit of Inferno Strike"].damage, 108)
  eq(f.actors.Tripet.abilities["Bolt of Flame"].damage, 59)
  eq(fights.event(F, parse.line("Frost begins to cast a spell."), 2500, triune), false)
  eq(f.total, 167, "cast starts do not add estimated damage")

  local G = fights.new({ merge_pets = false })
  eq(fights.event(G, parse.line(proc), 1000, triune), true)
  eq(G.current.actors.Frost.damage, 108)
  eq(G.current.actors.Tripet, nil)
  eq(G.current.actors.Frost.abilities["Spirit of Inferno Strike"].damage, 108)
end)

case("fights: Triune ownership respects group scope", function()
  local F = fights.new()
  eq(feed(F, 0, "Unknown Pet (Owner: Soandso) hit a gnoll for 20 points of non-melee damage. (Test Proc)"), true)
  eq(F.current.actors.Soandso.pet, 20)
  eq(feed(F, 1, "Unknown Pet (Owner: Stranger) hit a gnoll for 99 points of non-melee damage. (Test Proc)"), false)
  eq(F.current.total, 20, "strangers' pets are not part of the group")
  eq(feed(F, 2, "Unknown Pet (Owner: You) hit a gnoll for 10 points of non-melee damage. (Test Proc)"), true)
  eq(F.current.actors.Me.pet, 10)
end)

case("fights: Triune ownership follows everyone scope without changing spawn data", function()
  local pet = { side = "enemy", name = "Unknown Pet" }
  local everyone = { me = ctx.me, wall = ctx.wall, zone = ctx.zone,
    classify = function(name)
      if name == "Unknown Pet" then return pet end
      if name == "Stranger" then return { side = "friend", name = "Stranger" } end
      return ctx.classify(name)
    end }
  local F = fights.new()
  local e = parse.line("Unknown Pet (Owner: Stranger) hit a gnoll for 99 points of non-melee damage. (Test Proc)")
  eq(fights.event(F, e, 0, everyone), true)
  eq(F.current.actors.Stranger.pet, 99)
  eq(pet.side, "enemy", "classification data is not mutated")
  eq(pet.owner, nil)
end)

case("fights: history is capped, sessions add up, restore renumbers", function()
  local F = fights.new({ max_history = 2 })
  for i = 1, 3 do
    feed(F, i * 100000, "You slash a gnoll for " .. (i * 10) .. " points of damage.")
    fights.finish(F)
  end
  eq(#F.history, 2)
  eq(F.history[1].total, 30, "newest first")
  local s = fights.session(F)
  eq(s.total, 50) eq(s.count, 2) eq(s.actors.Me.hits, 2)
  eq(fights.remove(F, F.history[2].id), true)
  eq(#F.history, 1)

  local G = fights.new()
  G.next_id = 1
  fights.restore(G, { { id = 41, total = 5, actors = {}, mobs = {}, start = 0, last = 0 }, "junk" })
  eq(#G.history, 1)
  eq(G.next_id, 42)
  feed(G, 0, "You slash a gnoll for 1 point of damage.")
  eq(G.current.id, 42)
  check(fights.find(G, 41) ~= nil, "found")
end)

case("fights: an incoming-only fight retains its totals and attacker", function()
  local F = fights.new()
  feed(F, 0, "A gnoll hits YOU for 40 points of damage.")
  check(F.current ~= nil, "a hit on us starts one")
  local f = fights.finish(F)
  eq(#F.history, 1) eq(f.total, 0) eq(f.taken, 40) eq(f.name, "a gnoll")
  eq(fights.ranked(f, "taken")[1].value, 40)
  eq(fights.session(F).taken, 40)
end)

case("fights: critical banners pair once with the following hit, including openers", function()
  local F = fights.new()
  local ok, reason = feed(F, 0, "You deliver a critical blast! (111)")
  eq(ok, false) eq(reason, "pending") eq(F.current, nil)
  feed(F, 10, "Soandso hit a gnoll for 111 points of non-melee damage.")
  feed(F, 20, "You slash a gnoll for 111 points of damage.")
  feed(F, 30, "You hit a gnoll for 112 points of non-melee damage.")
  feed(F, 40, "You hit a gnoll for 111 points of non-melee damage.")
  feed(F, 50, "You hit a gnoll for 111 points of non-melee damage.")
  local a = F.current.actors.Me
  eq(a.crits, 1) eq(a.spell_crits, 1) eq(a.melee_crits, 0)
  eq(F.current.actors.Soandso.crits, 0)
  eq(a.damage, 445, "the banner is never damage")
  feed(F, 60, "Soandso scores a critical hit! (5)")
  feed(F, 61, "Soandso`s warder bites a gnoll for 5 points of damage.")
  eq(F.current.actors.Soandso.crits, 0, "a merged pet is still a distinct source")
  feed(F, 62, "Soandso slashes a gnoll for 5 points of damage.")
  eq(F.current.actors.Soandso.melee_crits, 1)
  feed(F, 63, "You deliver a critical blast! (111)")
  fights.tick(F, 1200)
  feed(F, 1201, "You hit a gnoll for 111 points of non-melee damage.")
  eq(a.crits, 1, "unmatched notices expire")
  fights.finish(F)
  feed(F, 1300, "You deliver a critical blast! (111)")
  fights.finish(F)
  feed(F, 1310, "You hit a gnoll for 111 points of non-melee damage.")
  eq(F.current.actors.Me.spell_crits, 0, "zone transitions clear pending messages")
end)

case("fights: melee-only accuracy and distinct ability types including resisted casts", function()
  local F = fights.new()
  feed(F, 0, "Your target resisted the Cold spell.")
  feed(F, 5, "You try to hit a gnoll scout, but miss!")
  feed(F, 10, "You slash a gnoll for 120 points of damage.")
  feed(F, 20, "You hit a gnoll for 30 points of non-melee damage. (Slash)")
  feed(F, 30, "A gnoll has taken 20 damage from your Slash.")
  feed(F, 40, "A gnoll was hit by non-melee for 12 points of damage.")
  feed(F, 50, "Soandso hit a gnoll for 12 points of non-melee damage.")
  local rev = F.rev
  feed(F, 60, "You try to hit a gnoll, but miss!")
  feed(F, 70, "Your target resisted the Ice spell.")
  eq(F.rev, rev + 2)
  local rows = fights.ranked(F.current)
  local r = rows[1]
  eq(r.hits, 4) eq(r.melee_hits, 1) eq(r.spell_hits, 1) eq(r.dot_ticks, 1) eq(r.shield_hits, 1)
  eq(r.misses, 1) eq(r.accuracy, 50) eq(r.resists, 2) eq(rows[2].accuracy, nil)
  local abilities = fights.abilities(F.current, "Me")
  eq(#abilities, 4) eq(abilities[1].kind, "melee") eq(abilities[2].kind, "spell") eq(abilities[3].kind, "dot")
  eq(abilities[1].dps, 120)
  fights.finish(F)
  feed(F, 80, "You hit a gnoll for 30 points of non-melee damage. (Slash)")
  local all = fights.abilities(fights.session(F), "Me")
  eq(#all, 4) eq(all[2].damage, 60) eq(all[2].kind, "spell")
  local G = fights.new()
  feed(G, 0, "You try to hit a gnoll, but miss!")
  fights.tick(G, 6001)
  feed(G, 6002, "You slash a gnoll for 2 points of damage.")
  eq(G.current.actors.Me.misses, 0, "an expired opener doesn't follow the next fight")
end)

case("fights: a pair of spell reports counts once, equal real hits count twice", function()
  for _, anonymous_first in ipairs({ true, false }) do
    local F = fights.new()
    local anonymous = "Cold chills you.  You have taken 30 points of damage."
    local named = "A gnoll hit YOU for 30 points of non-melee damage."
    local ok, reason, direction = feed(F, 0, anonymous_first and anonymous or named)
    eq(ok, true) eq(reason, "counted") eq(direction, "incoming")
    eq(feed(F, 20, anonymous_first and named or anonymous), false)
    eq(F.current.actors.Me.taken, 30)
    eq(F.current.mobs["a gnoll"].dealt, 30)
    eq(F.current.mobs["Unknown spell source"], nil)
    feed(F, 1000, anonymous)
    feed(F, 1001, anonymous)
    feed(F, 2000, named)
    eq(F.current.mobs["Unknown spell source"].dealt, 60)
    eq(F.current.taken, 120)
    eq(F.current.total, 0)
  end
end)

case("fights: attack continuity is scoped to engaged mobs and bounded in time", function()
  local F = fights.new()
  feed(F, 0, "You slash a gnoll for 100 points of damage.")
  local ok, reason = feed(F, 5500, "Stranger slashes a gnoll for 220 points of damage.")
  eq(ok, false) eq(reason, "outside") eq(fights.tick(F, 9000), nil)
  eq(F.current.total, 100) eq(F.current.last, 0)
  feed(F, 9100, "You slash a gnoll for 100 points of damage.")
  eq(fights.duration(F.current), 9.1)
  feed(F, 15000, "Stranger slashes a gnoll for 220 points of damage.")
  feed(F, 20000, "Stranger slashes a gnoll for 220 points of damage.")
  check(fights.tick(F, 21100) ~= nil, "bystanders cannot hold a fight open indefinitely")
  feed(F, 22000, "You slash a gnoll for 100 points of damage.")
  feed(F, 27000, "Stranger slashes a gnoll scout for 220 points of damage.")
  check(fights.tick(F, 28000) ~= nil, "unrelated damage cannot extend a fight")
end)

case("fights: a poll of DoT jitter does not split a six-second encounter", function()
  local F = fights.new()
  for t = 0, 30000, 50 do
    if t % 6050 == 0 and t < 24000 then feed(F, t, "A gnoll has taken 100 damage from your Ice.") end
    fights.tick(F, t)
  end
  eq(#F.history, 1) eq(F.history[1].duration, 18.15) eq(F.history[1].total, 400)
  local G = fights.new({ idle_ms = 4000 })
  feed(G, 0, "A gnoll has taken 100 damage from your Ice.")
  check(fights.tick(G, 4000) ~= nil, "respect an explicitly short timeout")
end)

case("fights: unrelated, duplicate and same-name mob deaths", function()
  local F = fights.new()
  feed(F, 0, "You slash a gnoll for 10 points of damage.")
  eq(feed(F, 100, "A gnoll scout has been slain by Stranger!"), false)
  eq(F.current.kills, 0) eq(fights.tick(F, 3000), nil)
  feed(F, 3100, "You have slain a gnoll!")
  eq(feed(F, 3200, "A gnoll has been slain by Me!"), false)
  eq(F.current.kills, 1)
  feed(F, 3400, "You slash a gnoll for 5 points of damage.")
  feed(F, 3500, "You slash a gnoll scout for 10 points of damage.")
  feed(F, 3600, "You have slain a gnoll!")
  eq(F.current.kills, 2) eq(F.current.mobs["a gnoll"].kills, 2)
  eq(F.current.mobs["a gnoll"].ambiguous, true)
  eq(fights.tick(F, 6200), nil, "a kill doesn't close over a live mob")
  feed(F, 6400, "You have slain a gnoll scout!")
  eq(fights.tick(F, 8900).kills, 3)
end)

case("fights: target filter excludes unrelated pulls and untargeted notices", function()
  local F = fights.new()
  local focus = { me = "Me", scope = "raid", target = "a gnoll", classify = ctx.classify }
  local function send(text)
    return fights.event(F, parse.line(text), 0, focus)
  end
  local ok, reason = send("You slash a gnoll scout for 20 points of damage.")
  eq(ok, false) eq(reason, "other_target") eq(F.current, nil)
  eq(send("You have taken 20 points of damage."), false)
  eq(send("Your target resisted the Cold spell."), false)
  eq(send("A gnoll hits YOU for 17 points of damage."), true)
  eq(send("A gnoll scout hits YOU for 5 points of damage."), false)
  eq(send("You slash a gnoll for 30 points of damage."), true)
  eq(send("You have slain a gnoll scout!"), false)
  eq(send("You have slain a gnoll!"), true)
  eq(F.current.target, "a gnoll") eq(F.current.scope, "raid")
  eq(F.current.kills, 1) eq(F.current.total, 30) eq(F.current.taken, 17)
end)

case("fights: a known different spawn cannot end or extend an engagement by name", function()
  local F, id = fights.new(), 501
  local scoped = { me = ctx.me, classify = function(n)
    if n == "a gnoll" then return { name = n, side = "enemy", id = id } end
    return ctx.classify(n)
  end }
  fights.event(F, parse.line("You slash a gnoll for 15 points of damage."), 0, scoped)
  id = 502
  eq(fights.event(F, parse.line("You have slain a gnoll!"), 100, scoped), false)
  fights.event(F, parse.line("Stranger slashes a gnoll for 20 points of damage."), 5100, scoped)
  check(fights.tick(F, 6000) ~= nil)
end)

case("fights: audit categories distinguish ambiguity, unknowns, owners and scope", function()
  local F = fights.new()
  local audit = { me = ctx.me, classify = function(n)
    if n == "Fog" then return { side = "other", reason = "ambiguous" } end
    if n == "Ghost" then return { side = "other", reason = "unknown" } end
    if n == "Pet" then return { side = "other", reason = "unresolved_pet" } end
    return ctx.classify(n)
  end }
  for text, reason in pairs({
    ["Fog hits a gnoll for 10 points of damage."] = "unknown_source",
    ["Ghost hits a gnoll for 10 points of damage."] = "unknown_source",
    ["You hit Fog for 10 points of damage."] = "unknown_target",
    ["You hit Ghost for 10 points of damage."] = "unknown_target",
    ["Pet hits a gnoll for 10 points of damage."] = "unresolved_pet",
    ["Stranger hits a gnoll for 10 points of damage."] = "outside",
    ["Ghost hits a gnoll for 0 points of damage."] = "ignored",
  }) do
    local ok, why = fights.event(F, parse.line(text), 0, audit)
    eq(ok, false) eq(why, reason)
  end
  eq(F.current, nil)
end)

case("fights: this login, saved history and time participating are distinct", function()
  local F = fights.new()
  feed(F, 0, "You slash a gnoll for 10 points of damage.")
  feed(F, 10000, "You slash a gnoll for 10 points of damage.")
  local previous = fights.finish(F)
  local G = fights.new()
  fights.restore(G, { previous })
  eq(fights.session(G, true).count, 0) eq(fights.session(G).total, 20)
  feed(G, 20000, "You slash a gnoll for 120 points of damage.")
  feed(G, 22000, "Soandso hit a gnoll for 100 points of non-melee damage.")
  feed(G, 25000, "Soandso hit a gnoll for 20 points of non-melee damage.")
  feed(G, 30000, "You slash a gnoll for 20 points of damage.")
  local f = fights.finish(G)
  eq(f.login, true)
  local closed = fights.session(G)
  eq(closed, fights.session(G), "reuse immutable completed totals")
  eq(closed.total, 280) eq(closed.duration, 20)
  eq(fights.session(G, true).id, -1) eq(fights.session(G, true).count, 1)
  local r = fights.ranked(closed)[2]
  eq(r.name, "Soandso") eq(r.dps, 6) eq(r.participation_dps, 12) eq(r.active_dps, 40)
  feed(G, 35000, "Soandso hit a gnoll for 60 points of non-melee damage.")
  eq(fights.session(G).total, 340) eq(fights.session(G, true).total, 320)
  eq(fights.session(G).actors.Soandso.abilities.Spells.damage, 180)
  eq(closed.actors.Soandso.abilities.Spells.damage, 120, "live overlays leave the baseline untouched")
  eq(fights.session(G).actors.Soandso.active_seconds, 4)
  eq(fights.session(G).actors.Soandso.participation_seconds, 11)
  fights.finish(G)
  eq(fights.remove(G, f.id), true)
  eq(fights.session(G, true).total, 60)
  fights.configure(G, { max_history = 1 })
  eq(fights.session(G).total, 60)
  fights.clear(G)
  eq(fights.session(G).count, 0)
end)

case("fights: manual merge preserves gaps and overlapping second buckets", function()
  local F = fights.new()
  feed(F, 1000, "You slash a gnoll for 12 points of damage.")
  feed(F, 2250, "You slash a gnoll for 9 points of damage.")
  local older = fights.finish(F)
  feed(F, 10250, "You slash a gnoll for 15 points of damage.")
  feed(F, 12500, "A gnoll hits YOU for 7 points of damage.")
  local newer = fights.finish(F)
  eq(fights.merge(F, older.id), nil)
  local f = fights.merge(F, newer.id)
  eq(f.id, newer.id) eq(f.start, 1000) eq(f.last, 12500) eq(f.duration, 11.5)
  eq(f.actors.Me.first, 1000) eq(f.actors.Me.last, 10250)
  eq(f.total, 36) eq(f.taken, 7) eq(f.timeline[1], 12) eq(f.timeline[10], 15)
  eq(f.timeline[7], 0) eq(f.actors.Me.timeline[10], 15)
  eq(#F.history, 1) eq(fights.session(F).duration, 11.5)
  eq(fights.session(F).actors.Me.melee_hits, 3)
  eq(older.total, 21) eq(newer.total, 15)
  for key, value in pairs({ zone = "elsewhere", scope = "raid", merge_pets = false, target = "a gnoll", login = false }) do
    feed(F, 13000, "You slash a gnoll for 3 points of damage.")
    local next_fight = fights.finish(F)
    next_fight[key] = value
    local merged, reason = fights.merge(F, next_fight.id)
    eq(merged, nil) check(reason ~= nil) eq(#F.history, 2)
    fights.remove(F, next_fight.id)
  end
end)

case("fights: graphs keep the newest seconds of long fights, with synchronized offsets", function()
  local F = fights.new()
  feed(F, 0, "You slash a gnoll for 11 points of damage.")
  feed(F, 899000, "You slash a gnoll for 17 points of damage.")
  feed(F, 941000, "Soandso hit a gnoll for 42 points of non-melee damage.")
  local f = F.current
  check(f.offset > 0) check(#f.timeline <= fights.TIMELINE_MAX)
  eq(f.timeline[900 - f.offset], 17) eq(f.actors.Me.timeline[900 - f.offset], 17)
  eq(f.timeline[942 - f.offset], 42) eq(f.actors.Soandso.timeline[942 - f.offset], 42)
  eq(f.total, 70)
  fights.finish(F)
  feed(F, 946000, "You slash a gnoll for 5 points of damage.")
  local merged = fights.merge(F, fights.finish(F).id)
  eq(merged.total, 75) eq(merged.timeline[947 - merged.offset], 5)
  eq(merged.timeline[942 - merged.offset], 42)
  feed(F, 951000, "You slash a gnoll for 6 points of damage.")
  feed(F, 1851000, "You slash a gnoll for 12 points of damage.")
  local latest = fights.finish(F)
  local long = fights.merge(F, latest.id)
  eq(long.total, 93) eq(long.offset, 951 + latest.offset)
  eq(long.timeline[1852 - long.offset], 12)
  feed(F, 1851750, "You slash a gnoll for 6 points of damage.")
  feed(F, 3852500, "You slash a gnoll for 5 points of damage.")
  local fractional = fights.merge(F, fights.finish(F).id)
  eq(#fractional.timeline, fights.TIMELINE_MAX)
end)

case("fights: old counters migrate and malformed nested records are skipped", function()
  local F = fights.new()
  feed(F, 0, "You slash a gnoll for 12 points of damage.")
  feed(F, 1, "You hit a gnoll for 7 points of non-melee damage.")
  local old = fights.finish(F)
  old.actors.Me.melee_hits, old.actors.Me.spell_hits, old.scope = nil, nil, nil
  local G = fights.new()
  fights.restore(G, {
    { id = 42, actors = { Bad = { abilities = { Bad = false } } }, mobs = {}, total = 50, duration = 1 },
    { id = 43, actors = {}, mobs = { bad = {} }, total = 50, duration = 1 },
    old,
  })
  eq(#G.history, 1) eq(G.history[1].scope, "unknown")
  local r = fights.ranked(fights.session(G))[1]
  eq(r.melee_hits, 1) eq(r.spell_hits, 1) eq(r.accuracy, 100)
end)

case("fights: malformed numeric history cannot break integer reports or exhaust ids", function()
  local function restore(change)
    local F = fights.new()
    feed(F, 0, "You slash a gnoll for 12 points of damage.")
    feed(F, 1500, "You slash a gnoll for 3 points of damage.")
    local f = fights.finish(F)
    change(f, f.actors.Me, f.actors.Me.abilities.Slash, f.mobs["a gnoll"])
    local G = fights.new()
    fights.restore(G, { f })
    return G
  end
  local bad = fights.new()
  fights.restore(bad, { { id = 1, total = 1.5, start = 1, last = 2, actors = {}, mobs = {}, wall = 0 } })
  eq(#bad.history, 0)
  for _, value in ipairs({ 0.5, -1, 0/0, math.huge, math.maxinteger, 1e100 }) do
    local invalid = restore(function(f) f.id = value end)
    eq(invalid.next_id, 1)
    eq(#invalid.history, 0)
    eq(#restore(function(f) f.total = value end).history, 0)
    eq(#restore(function(f) f.taken = value end).history, 0)
    eq(#restore(function(_, a) a.melee_hits = value end).history, 0)
    eq(#restore(function(_, a) a.damage = value end).history, 0)
    eq(#restore(function(_, _, ab) ab.hits = value end).history, 0)
    eq(#restore(function(_, _, _, m) m.dealt = value end).history, 0)
    local G = restore(function(f)
      f.extra, f.wall, f.offset, f.timeline = value, value, value, { value }
    end)
    local f = G.history[1]
    eq(f.extra, 0) eq(f.wall, nil) eq(f.offset, 0) eq(#f.timeline, 0)
    eq(f.duration, 1.5, "fractional seconds remain valid")
    eq(string.format("%d", fights.session(G).total), "15")
  end
end)
