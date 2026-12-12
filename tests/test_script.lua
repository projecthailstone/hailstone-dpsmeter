-- Drive the real event registration, command bind, settings, timer and UI functions offline.
local function constant(v) return function() return v end end
local function host(files, old)
  local h = { now = 0, ui = {}, files = files or {}, messages = {}, queue = {}, char = "Aria", zone = 1 }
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
    player = function() return { name = h.char, zone_id = h.zone, target_id = h.target } end,
    spawns = constant(spawns), spawn = function(i) return spawns[i] end,
    ui_function = function(name, fn) h.ui[name] = fn end,
    chat = function(line) h.messages[#h.messages + 1] = line end, menu = function() end,
  }
  if not old then
    hs.raid = function() return { active = not h.solo, name = { "Aria", "Friend", "Raider" } } end
  end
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
