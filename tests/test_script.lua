-- Drive the real event registration, command bind, settings, timer and UI functions offline.
local function constant(v) return function() return v end end
local function host(files, old)
  local h = { now = 0, ui = {}, keeps = {}, files = files or {}, messages = {}, queue = {}, char = "Aria", zone = 1 }
  local group = { Members = constant(1), Member = function() return { Name = constant("Friend") } end }
  local mq = {
    gettime = function() return h.now end, delay = coroutine.yield,
    bind = function(name, fn) assert(name == "/dps") h.cmd = fn end,
    event = function(_, pattern, fn) assert(pattern == "#*#") h.receive = fn end,
    doevents = function()
      for _, line in ipairs(h.queue) do h.receive(line) end
      h.queue = {}
    end,
    pickle = function(path, data)
      if h.full then error("config directory is full") end
      local copy = {}
      for k, v in pairs(data) do copy[k] = v end
      h.files[path] = copy
    end,
    _write_config = function(path, data) h.files[path] = data end,
    TLO = {
      EverQuest = { Server = constant("Test") }, Zone = { Name = function() return "Zone" .. h.zone end },
      Me = { Name = function() return h.char end, AAPoints = constant(0), PctAAExp = constant(0) },
      Group = group,
    },
  }
  local spawns = {
    { name = "Aria", id = 1, npc = false }, { name = "Friend", id = 2, npc = false },
    { name = "Raider", id = 3, npc = false }, { name = "Other", id = 4, npc = false },
    { name = "#A_wisp00", id = 5, npc = true }, { name = "a_rat01", id = 6, npc = true },
    { name = "Friend's_Pet00", id = 7, npc = true, owner = 0 },
  }
  local hs = {
    chat_group = function() if h.bad_report then error("report unavailable") end return false end,
    player = function()
      return { name = h.char, zone_id = h.zone, target_id = h.target, spawn_id = 1, pet_id = h.pet }
    end,
    spawns = constant(spawns), spawn = function(i) return spawns[i] end,
    ui_function = function(name, fn, opts)
      h.ui[name] = fn
      h.keeps[name] = opts and opts.keep
    end,
    chat = function(line) h.messages[#h.messages + 1] = line end, menu = function() end,
  }
  if not old then
    h.hooks = {}
    hs.on_packet = function(stream, direction, opcode, fn)
      assert(stream == "zone" and direction == "in" and (opcode == 0x6f15 or opcode == 0x6517))
      h.hooks[opcode] = function(data) fn(opcode, data) end
    end
  end
  if not old then
    hs.raid = function() return { active = not h.solo, name = { "Aria", "Friend", "Raider" } } end
  end
  h.spawns, h.mq = spawns, mq
  local env = setmetatable({
    require = function(name)
      if name == "mq" then return mq end
      if name == "hailstone" then return hs end
      return require(name)
    end,
    os = { date = os.date, time = function() return 1700000000 + h.now // 1000 end },
    loadfile = function(path) if h.files[path] then return constant(h.files[path]) end end,
  }, { __index = _G })
  local script = assert(loadfile(assert(package.searchpath("init", package.path)), "t", env))
  local thread = coroutine.create(script)
  function h.step(dt, ...)
    h.now, h.queue = h.now + dt, { ... }
    local ok, delay = coroutine.resume(thread)
    assert(ok, delay)
    assert(delay == 50)
  end
  h.step(0)
  return h
end

local base = "dpsmeter/Test_Aria"
local mine = "You slash A wisp for 31 points of damage."
local friend = "Friend hit A wisp for 77 points of non-melee damage."
local raider = "A wisp has taken 40 damage from Raider by Poison."
local other = "Other hit A wisp for 100 points of non-melee damage."

case("script: named non-melee hits with punctuation and hit inside an NPC name reach the right fight", function()
  local h = host()
  h.spawns[8] = { name = "#Tris,_the_Hunter00", id = 8, npc = true }
  h.spawns[9] = { name = "a_hit_squad_leader00", id = 9, npc = true }
  h.step(1000, "Friend hit Tris, the Hunter for 500 points of non-melee damage. (Ice Comet)",
    "Friend hit a hit squad leader for 50 points of non-melee damage. (Ice Comet)",
    "a hit squad leader hit YOU for 20 points of non-melee damage. (Frost)",
    "Friend tells you, Friend hit Tris, the Hunter for 9000 points of non-melee damage. (Ice Comet)")
  local f = h.ui.state().fight
  eq(f.total, 550) eq(f.taken, 20)
  local targets = h.ui.targets(f.id, "Friend", "Ice Comet")
  eq(#targets, 2) eq(targets[1].name, "Tris, the Hunter") eq(targets[1].damage, 500)
  eq(targets[2].name, "a hit squad leader") eq(targets[2].damage, 50)
end)

local function diag(h, name)
  for _, r in ipairs(h.ui.diagnostics()) do if r.name == name then return r end end
  error("missing diagnostic " .. name)
end

case("script: caster and observer agree on shared damage, never infer a missing spell from a crit", function()
  local caster, observer = host(), host()
  caster.char = "Friend"
  local proc = "Friend's Pet hit A wisp for 25 points of non-melee damage. (Shock)"
  local melee = "Friend's Pet bites A wisp for 5 points of damage."
  caster.step(50, "You deliver a critical blast! (77)", friend, proc, melee,
    "A wisp has taken 11 damage from your Poison.", "Your target resisted the Flame spell.")
  observer.step(50, "Friend delivers a critical blast! (77)", friend, proc, melee,
    "A wisp has taken 11 damage from Friend by Poison.")
  for _, h in ipairs({ caster, observer }) do
    local row = h.ui.state().rows[1]
    eq(row.name, "Friend")
    eq(row.damage, 118)
    eq(row.pet, 30)
    eq(row.resists, h == caster and 1 or 0)
    eq(row.spell_crits, 1)
    eq(row.dot_ticks, 1)
  end
  caster.step(1000, "You deliver a critical blast! (77)", friend)
  observer.step(1000, "Friend delivers a critical blast! (77)")
  observer.step(1100)
  eq(caster.ui.state().fight.total, 195)
  eq(observer.ui.state().fight.total, 118)
  eq(diag(observer, "Unpaired crit notices").count, 1)
end)

case("script: scope transitions keep separate fights and raid falls back to group", function()
  local h = host()
  h.step(50, mine, friend, raider, other)
  local ui = h.ui
  eq(ui.state().fight.total, 108)
  eq(diag(h, "Outside scope").damage, 140)
  h.cmd("raid")
  h.step(50, mine, raider, other)
  eq(ui.state().scope, "raid")
  eq(ui.state().fight.total, 71)
  eq(ui.list()[2].scope, "group")
  eq(ui.fight(-1).head.total, 179)
  h.solo = true
  h.step(1100, friend, raider)
  eq(ui.state().scope, "group")
  eq(ui.state().fight.total, 77)
  h.cmd("everyone")
  h.step(50, other)
  eq(ui.state().fight.total, 100)
  eq(ui.fight(0).head.total, 356)
  eq(ui.command("merge", 3), false, "incompatible scopes")
  local legacy = host(nil, true)
  legacy.cmd("raid")
  legacy.step(50, friend, raider)
  eq(legacy.ui.state().raid_available, false)
  eq(legacy.ui.state().fight.total, 77)
end)

case("script: focus, diagnostics and zoning never assign unrelated damage", function()
  local h = host()
  h.target = 2
  eq(h.ui.command("focus"), false)
  h.target = 5
  h.cmd("focus")
  h.step(50, mine, "You slash a rat for 123 points of damage.", "Your target resisted the Flame spell.")
  eq(h.ui.state().target, "A wisp")
  eq(h.ui.state().fight.total, 31)
  eq(diag(h, "Other target").damage, 123)
  eq(diag(h, "Resist notices").count, 1)
  h.zone = 2
  h.step(50, "You slash a rat for 10 points of damage.", "An orc hit A wisp for 7 points of non-melee damage.",
    "Friend hit an unknown target for 21 points of non-melee damage.", "You whirl A wisp for 19 points of damage.",
    "You have taken 128 points of damage.", "A rat hits YOU for 75 points of damage. (Rampage)")
  eq(h.ui.state().target, "")
  eq(h.ui.state().fight.total, 10)
  eq(h.ui.state().fight.taken, 203)
  eq(diag(h, "Unknown source").damage, 7)
  eq(diag(h, "Unknown target").damage, 21)
  eq(diag(h, "Unreadable damage").count, 1)
  eq(diag(h, "Taken").damage, 203)
  eq(diag(h, "Melee").damage, 41)
end)

case("script: new login, old settings, character isolation and persistence", function()
  local h = host({ [base .. ".lua"] = { rows = 120, view = "session", show_rates = false, who = "bogus" } })
  eq(h.ui.state().settings.rows, 12)
  eq(h.ui.state().settings.show_rates, false)
  eq(h.ui.state().settings.who, "group")
  eq(h.ui.set("who", "bad"), false)
  h.step(50, mine)
  h.cmd("end")
  h.step(3100)
  eq(h.ui.state().saved, 1)
  local r = host(h.files)
  eq(r.ui.state().fight.total, 31)
  eq(r.ui.fight(-1).head.count, 0)
  r.cmd("login")
  r.step(50, friend)
  eq(r.ui.state().fight.total, 77)
  eq(r.ui.fight(0).head.total, 108)
  r.char = "Other"
  r.step(100)
  eq(#r.ui.list(), 0)
  eq(diag(r, "Melee").count, 0)
  eq(r.ui.state().settings.view, "fight")
  eq(#h.files[base .. "_fights.lua"], 2)
  r.char = "Aria"
  r.step(50)
  eq(r.ui.state().settings.view, "login")
  eq(r.ui.fight(0).head.total, 108)
  eq(r.ui.fight(-1).head.total, 0)
end)

case("script: one settings destination, clean visibility, local report and CSV", function()
  local h = host()
  local ui = h.ui
  eq(ui.visible(), true)
  ui.command("close")
  eq(ui.visible(), false)
  h.cmd("settings")
  eq(ui.visible(), true)
  eq(ui.state().settings_request, 1)
  eq(ui.state().details_open, true)
  ui.command("close_details")
  h.cmd("settings")
  eq(ui.state().settings_request, 2)
  h.step(50, mine, "You receive 2 platinum from the corpse.", "A private message")
  eq(ui.state().rates.plat, 2)
  local st = ui.state()
  eq(ui.state(), st, "unchanged script state reuses the view")
  h.cmd("reset")
  eq(ui.state().rates.plat, 0)
  eq(ui.state().fight.total, 31)
  h.cmd("export")
  h.step(50)
  local csv = h.files[base .. "_report.csv"]
  check(csv:find('"Aria"', 1, true))
  eq(csv:find("private", 1, true), nil)
  eq(ui.command("report", -1), true)
  h.step(50)
  check(h.messages[#h.messages]:find("local chat", 1, true))
  h.cmd("end")
  h.step(9000, friend)
  h.cmd("end")
  h.cmd("merge", "invalid")
  eq(#ui.list(), 2, "invalid merge argument must leave history untouched")
  eq(ui.command("merge", 2), true)
  eq(#ui.list(), 1)
  eq(ui.fight(2).head.total, 108)
  eq(ui.command("delete", 2), true)
  eq(#ui.list(), 0)
  h.step(50, mine)
  h.cmd("clear")
  eq(ui.fight(0).head.total, 0)
end)

case("script: a late melee notice cannot give the next fight a crit", function()
  for _, boundary in ipairs({ "end", "clear" }) do
    local h = host()
    h.step(50, mine)
    h.cmd(boundary)
    h.step(50, "Aria scores a critical hit! (31)")
    h.step(50, "You crush A wisp for 31 points of damage.")
    eq(h.ui.state().rows[1].crits, 0, boundary)
    eq(diag(h, "Unpaired crit notices").count, 1)
    h.step(50, "Aria's holy blade cleanses her target!(31)")
    eq(h.ui.state().rows[1].crits, 1)
    eq(h.ui.state().fight.total, 31)
    eq(diag(h, "Unpaired crit notices").count, 1)
  end
end)

case("script: unpaired notices remain visible without ever adding damage", function()
  local h = host()
  h.step(50, "Friend delivers a critical blast! (77)", "Friend delivers a critical blast! (81)")
  eq(diag(h, "Unpaired crit notices").count, 2)
  h.step(50, friend)
  eq(diag(h, "Unpaired crit notices").count, 1)
  eq(diag(h, "Unpaired crit notices").damage, 0)
  eq(diag(h, "Direct / procs").damage, 77)
  h.step(1100, "Friend hit A wisp for 81 points of non-melee damage.")
  eq(diag(h, "Unpaired crit notices").count, 1)
  eq(h.ui.state().fight.total, 158)
end)

case("script: a failed report keeps capture running and explicit edits save on the next tick", function()
  local h = host()
  h.step(50, mine)
  h.bad_report = true
  h.cmd("report")
  h.step(50)
  check(h.ui.state().notice:find("Could not create report", 1, true))
  h.step(50, friend)
  eq(h.ui.state().fight.total, 108)
  h.cmd("end")
  h.step(50)
  eq(#h.files[base .. "_fights.lua"], 1)
  h.cmd("clear")
  h.step(50)
  eq(#h.files[base .. "_fights.lua"], 0)
  h.step(6100)
  eq(h.ui.state().notice, nil)
end)

case("script: save refusal never stops capture", function()
  local h = host()
  h.full = true
  h.cmd("raid")
  h.step(50, mine)
  h.cmd("end")
  h.step(3500)
  check(h.ui.state().error)
  eq(h.ui.state().saved, 0)
  h.full = false
  h.step(50, mine)
  h.cmd("end")
  h.step(3500)
  eq(h.ui.state().error, nil)
  eq(h.ui.state().saved, 2)
end)

case("script: switch metrics, inspect a heal and restore a death from the same pull", function()
  local h = host()
  local ui = h.ui
  h.cmd("healing")
  eq(ui.state().settings.metric, "healing")
  eq(ui.set("metric", "invalid"), false)
  ui.set("recap_seconds", 90)
  eq(ui.state().settings.recap_seconds, 60)
  h.step(50, mine, "A wisp hits YOU for 75 points of damage.")
  h.step(1000, "Friend has healed you for 30 points of damage. (Mend)", "You have cured your target of Poison!")
  eq(ui.state().rows[1].name, "Friend")
  eq(ui.state().spark[2], 30)
  eq(ui.heal_spells(1, "Friend", "healing")[1].name, "Mend")
  eq(ui.heal_targets(1, "Aria", "received")[1].name, "Friend")
  eq(ui.support(1).cures, 1)
  h.cmd("received")
  eq(ui.state().rows[1].name, "Aria")
  eq(ui.fight(1, "received").series[1].timeline[2], 30)
  h.step(750, "A wisp hits YOU for 125 points of damage.", "You have been slain by A wisp!")
  h.cmd("taken")
  eq(ui.state().rows[1].value, 200)
  local wisp = ui.mob_attacks(1, ui.fight(1, "taken").mobs[1].name)
  eq(wisp.rows[1].name, "Hit") eq(wisp.rows[1].damage, 200, "every hit by the wisp")
  for _, page in ipairs({ "effects", "support", "mobs", "charm", "deaths" }) do
    h.cmd(page)
    eq(ui.state().metric_request, page)
    eq(ui.state().details_open, true)
  end
  local death = ui.recaps(1)[1]
  eq(death.victim, "Aria") eq(death.killer, "A wisp")
  eq(death.seconds, 60) eq(death.healing, 30) eq(death.last_heal, 0.75)
  eq(ui.command("recap", 1, 1, "Stale", 1, death.age), false)
  eq(ui.command("recap", 1, 1, death.victim, 1, death.age), true)
  check(h.messages[#h.messages]:find("200 taken, 30 healed", 1, true))
  h.cmd("end")
  h.step(3500)
  local saved = host(h.files)
  eq(saved.ui.state().settings.metric, "taken")
  eq(saved.ui.recaps(0)[1].damage, 200)
  eq(saved.ui.support(1).cures, 1)
  eq(saved.ui.fight(1, "healing").timeline[2], 30)
  saved.cmd("export", "1")
  saved.step(50)
  local csv = saved.files[base .. "_report.csv"]
  check(csv:find("direct_or_unspecified_healing,hot_healing,critical_healing", 1, true))
  local _, matches = csv:gsub(",30,0,0\r\n", "")
  eq(matches, 2, "generic healing appears on the healer and spell rows")
  saved.cmd("recap", "1")
  check(saved.messages[#saved.messages]:find("Aria slain by A wisp", 1, true))
end)

case("script: charm changes ownership immediately and saves only completed records per character", function()
  local h = host()
  h.cmd("show")
  eq(h.ui.visible(), false)
  h.ui.set("charm_timer", true)
  h.spawns[7] = { name = "a_beast04", id = 7, npc = true, owner = 1, incarnation = 11 }
  h.mq.TLO.Pet = { ID = function() return h.pet end, Charmed = {
    Spell = { ID = constant(101), Name = constant("Beguile") }, Duration = constant(20000) } }
  h.pet = 7
  h.step(50, "a beast bites A wisp for 45 points of damage.", "A wisp hits a beast for 22 points of damage.")
  eq(h.ui.visible(), true)
  eq(h.ui.state().charm.remaining, 20)
  eq(h.ui.charm().current.damage, 45)
  eq(h.ui.charm().current.taken, 22)
  h.pet, h.spawns[7].owner = nil, 0
  h.step(200, "a beast bites YOU for 60 points of damage.")
  eq(h.ui.visible(), false)
  eq(h.ui.state().fight.taken, 82)
  eq(h.ui.charm().breaks, 1)
  eq(h.ui.charm().history[1].duration, 0.2)
  h.char = "Bard"
  h.step(50)
  eq(h.ui.charm().count, 0)
  h.char = "Aria"
  h.step(50)
  eq(h.ui.charm().current, nil)
  eq(h.ui.charm().groups[1].spell, "Beguile")
  h.cmd("clear")
  h.step(50)
  h.step(2000)
  eq(host(h.files).ui.charm().count, 0)
end)

case("script: a packet names the player's kick, and nothing changes without one", function()
  local h = host()
  -- target 5 (A wisp), source 1 (Aria), damage type 26 (Flying Kick), no spell, 40 damage
  h.step(50)
  -- the 13-byte head, padded to the 30-byte CombatDamage_Struct
  h.hooks[0x6f15](string.pack("<I2I2BI4i4", 5, 1, 26, 0, 40) .. string.rep("\0", 17))
  -- a killing blow: OP_Death (dead 5, killer 1, corpse, bind zone, spell, type 23, damage 90, unknown)
  h.hooks[0x6517](string.pack("<I4I4I4I4I4I4I4I4", 5, 1, 0, 0, 0xffffffff, 23, 90, 0))
  h.step(50, "You kick A wisp for 40 points of damage.", "You kick A wisp for 41 points of damage.",
    "You strike A wisp for 90 points of damage.")
  local names = {}
  for _, ab in ipairs(h.ui.abilities(h.ui.state().fight.id, "Aria")) do names[ab.name] = ab.damage end
  eq(names["Flying Kick"], 40) eq(names.Kick, 41, "an unmatched kick keeps the verb")
  eq(names["Eagle Strike / Tiger Claw"], 90, "a killing blow is named from OP_Death")
  local old = host(nil, true)
  old.step(50, "You kick A wisp for 40 points of damage.")
  eq(old.ui.abilities(old.ui.state().fight.id, "Aria")[1].name, "Kick", "no packet permission, no change")
end)

case("script: the window's answers are kept, and the tick counts 0.1 s", function()
  local h = host()
  eq(h.keeps.visible, 0.1, "visible is kept 0.1 s")
  eq(h.keeps.tick, 0.1, "tick is kept 0.1 s")
  eq(h.keeps.state, 0.1, "state is kept 0.1 s")
  check(h.keeps.list == nil and h.keeps.command == nil and h.keeps.set == nil, "lists and actions are not kept")
  check(type(h.ui.visible()) == "boolean", "visible answers a boolean, never nil (nil would draw every refresh)")
  h.now = 1234
  eq(h.ui.tick(), 12, "tick is the 0.1 s count")
end)

return host
