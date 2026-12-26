-- Exercise the actual Modern window with a small mock of the HUD and script bridge.
-- To print script-only warmed callback costs as well, run lua tests/run.lua --bench-ui.
local root = arg[0]:match("^(.*)/tests/run%.lua$") or "."

local fixture = dofile(root .. "/tests/ui_fixture.lua")

case("Modern settings are reachable directly, through Details and by command", function()
  local st, calls, draw = fixture()
  draw()
  eq(calls.state, 0, "hidden windows skip state")
  st.open = true
  draw("##dpssettings")
  local page = draw()
  check(page.Settings and page["Who counts"] and page["Focus target"] and page["Fights kept"])
  draw("##dpswhoraid")
  eq(st.settings.who, "raid")
  check(draw()["No raid roster available. Counting your group."], "show effective fallback")
  draw("##dpsfocus")
  eq(calls.action, "focus")
  st.target = "Monster"
  draw("##dpsunfocus")
  eq(calls.action, "unfocus")
  draw("##dpsmodelogin")
  eq(st.settings.view, "login")
  draw("##dpsback")
  check(draw("##dpsopts")["Who counts"])
  draw("##dpsback")
  st.open, st.settings_request = false, 1
  check(draw()["Who counts"], "settings request works with meter closed")
  draw("##dpsback")
  check(not draw()["Who counts"], "command is consumed once")
  check(draw("##dpsdiag")["Outside scope"], "diagnostics are visible")
  eq(calls.diagnostics, 1)
  st.details_open = false
  draw()
  st.details_open, st.settings_request = true, 2
  check(draw()["Who counts"], "settings command reopens hidden details")
end)

case("Modern compact selection follows a new pull before the next list refresh", function()
  local st, calls, draw, _, list, head = fixture()
  st.open, st.details_open = true, true
  draw()
  eq(calls.id, 3)
  table.insert(list, 1, head(4, true))
  st.fight, st.list_rev = list[1], st.list_rev + 1
  draw("##dpsrow1", nil, 0.12)
  eq(calls.id, 4)
  draw()
  eq(calls.id, 4)
end)

case("Modern meter and Details use the selected range, actor and fight", function()
  local st, calls, draw, render = fixture()
  st.open, st.details_open = true, true
  local page = draw(nil, "##dpsdoner1")
  check(page["Unknown direct / proc"] and page["DPS FROM 1:00"], "unknown spell and graph offset")
  check(page.tip and page.tip:find("1 spell crit") and not page.tip:find("100.0%%"), "no false melee accuracy")
  check(page["CRIT DAMAGE"] and page["CRIT RATE"] and page["AVG CRIT"], "crit tiles for the chosen player")
  check(page["100.0% of damage"] and page["1 of 1 hits"] and page["Critical 100"], "crit share, rate and split")
  check(page["CRIT DMG %"] and page["100%"] and page["-"], "crit damage share, and a dash for a DoT")
  render()
  eq(calls.fight, 1, "unchanged fight stays cached")
  eq(calls.state, 1, "no repeated full state read on a warm draw")
  draw("##dpsmerge")
  check(calls.action ~= "merge", "merge needs confirmation")
  draw("##dpsmerge")
  eq(calls.action, "merge")
  eq(calls.arg, 3)
  local login = draw("##dpsfight-1")
  eq(calls.id, -1)
  check(login["##dpssg2"] and not login["##dpssg1"], "login excludes earlier fights")
  draw("##dpsexport")
  eq(calls.action, "export")
  eq(calls.arg, -1)
  check(draw("##dpsfight0")["##dpssg1"], "history includes earlier fights")
  draw("##dpsreport")
  eq(calls.action, "report")
  eq(calls.arg, 0)
  draw("##dpstabtaken")
  draw("##dpstabmobs")
  draw("##dpsviewlogin")
  eq(st.settings.view, "login")
  draw("##dpsviewsession")
  eq(st.settings.view, "session")
  draw("##dpsrow1")
  eq(calls.id, 3)
  local count = calls.fight
  st.epoch = "two"
  draw()
  eq(calls.fight, count + 1, "same-id fight is reloaded when script changes")
  st.fight.graph_omitted = true
  st.list_rev = st.list_rev + 1
  check(draw()["Graph omitted to fit saved history"], "explain missing graph data")
  draw("##dpstabdone") -- the abilities sit on the Damage done tab
  check(draw(nil, "##dpsabr1").tip:find("100%% of this damage was critical"), "ability tooltip")
  check(draw(nil, "##dpsabr2").tip:find("no crits for this kind"), "DoT tooltip")
  check(draw(nil, "##dpsabr3").tip:find("Kick, Flying Kick and Round Kick as one damage type"), "shared skill type")
end)

local function contains(page, part)
  for text in pairs(page) do
    if type(text) == "string" and text:find(part, 1, true) then return true end
  end
end

case("Modern meter switches datasets, links healing details and keeps received heals distinct", function()
  local st, calls, draw, render = fixture()
  st.open = true
  draw("##dpsmetrichealing")
  eq(st.settings.metric, "healing")
  st.rows = st.healing
  local page = draw("##dpsrow1", "##dpsrow1")
  check(page.HPS and page.tip:find("2 HoT ticks"), "compact heal tooltip")
  check(page.tip:find("Direct or unspecified 160") and page.tip:find("HoT 80") and page.tip:find("Critical healing 120"))
  page = draw()
  check(page["Combat Meter"] and page["HPS FROM 1:00"] and page["Test heal"], "healing graph and spell")
  eq(calls.metric, "healing")
  eq(calls.by, "healing")
  eq(calls.name, "Healer")
  eq(calls.healId, 3)
  render()
  eq(calls.spells, 1, "cache spell breakdown")
  page = draw("##dpshealbytargets")
  check(page.Tank and page.RECIPIENT, "heal recipient")
  page = draw("##dpstabreceived")
  eq(calls.metric, "received")
  eq(calls.name, "Tank")
  eq(calls.by, "received")
  check(page.Healer and page.HEALER and page["YOUR HPS"], "healers of selected player")
  draw("##dpsmetricreceived")
  st.rows = st.received
  draw("##dpsrow1")
  eq(st.settings.metric, "received")
  page = draw("##dpsfight0")
  check(contains(page, "Partial healing data") and page["HPS PER FIGHT"], "mixed history warning and graph")
  page = draw("##dpsfight1")
  check(contains(page, "Healing was not recorded") and not page["TOTAL HPS"], "unrecorded heals are unknown")
  draw("##dpsmetrictaken")
  st.rows = st.taken
  page = draw("##dpsrow1", "##dpsrow1")
  check(page.DTPS and page.tip:find("1.8 DTPS"), "incoming rate uses damage taken")
  eq(calls.metric, "taken")
  check(page.ATTACKER and page["DTPS FROM 1:00"], "incoming graph and attackers")
  check(contains(page, "Per-player breakdown unavailable") and page["All victims"], "legacy all-victims fallback")
  page = draw(nil, "##dpsattacksr1")
  eq(calls.attacksMob, "Goblin", "the first attacker is chosen")
  check(page.ATTACKER and page["AVOID %"] and page.Hit and page.Venom, "attacks by type")
  check(page.Melee and page.DoT and page["62%"] and page["Miss 3"] and page["Rune 2"], "kinds, avoid share and results")
  check(contains(page, "5 avoided (62% of melee)"), "avoided melee in the header")
  check(page.tip:find("150 damage in 3 hits") and page.tip:find("Avoided  5"), "attack tooltip")
  check(not contains(page, "Prevented") and not contains(page, "mitigated"), "counts only, no estimate")
  draw("##dpsmetricdamage")
  eq(st.settings.metric, "damage")
end)

case("Modern death recap selection, timeline and local summary stay aligned as deaths arrive", function()
  local st, calls, draw, render = fixture()
  st.details_open = true
  st.metric_serial, st.metric_request = 1, "deaths"
  local page = draw()
  eq(calls.id, 0, "death command opens all retained fights")
  check(page["Death Recap"] and page["OBSERVED HP"] and page["Last sample 30%"])
  check(page["-2.5 s"] and page.Heal and page.Hit and page.Faded and page.Gained, "timestamped event types")
  check(page.Goblin and page.Guard and page.Mend and page.Slash and contains(page, "Last heal 2.5 s"))
  render()
  eq(calls.recaps, 1, "no repeat read of an unchanged timeline")
  page = draw("##dpsdeathsr2")
  check(not page["OBSERVED HP"] and contains(page, "Killer unknown") and contains(page, "No heal in this window"))
  check(contains(page, "omitted") and page["No combat events observed"], "limited capture")
  table.insert(st.deaths, 1, st.deaths[1])
  st.list_rev = st.list_rev + 1
  draw("##dpsrecap")
  eq(calls.action, "recap")
  eq(calls.arg, 0)
  eq(calls.index, 3)
  eq(calls.victim, "Tank")
  eq(calls.fightId, 3)
  eq(calls.age, 10)
  check(contains(draw("##dpsfight1"), "No death recaps recorded"), "empty old fight")
  draw("##dpstabdone")
  check(draw()["CRIT DAMAGE"], "slash command is consumed once")
  st.metric_serial = 2
  check(draw()["OBSERVED HP"], "repeating the command reselects latest death")
end)

case("Modern support, effects and resist details distinguish counts from estimates", function()
  local st, calls, draw = fixture()
  st.details_open = true
  check(draw(nil, "##dpsabr1").tip:find("Personal resist notices  2"))
  local page = draw("##dpstabeffects")
  check(page.Grasp and page.Root and page.Goblin and page["25%"], "effect uptime")
  page = draw("##dpstabsupport")
  eq(calls.supportId, 3)
  check(page["OBSERVED MANA DROP"] and page["12.00"] and page["CAST STARTS"] and page.Dispel)
  check(contains(page, "XP unknown"), "unknown resurrection XP amount")
  page = draw("##dpssupportall")
  eq(calls.supportId, nil)
  check(not page["12.00"], "no unsupported per-mana ratio")
  check(draw("##dpsdiag").AMOUNT, "capture includes damage and healing")
end)

case("Modern charm tracker keeps observed durations separate from an optional remaining timer", function()
  local st, calls, draw, render = fixture()
  st.details_open = true
  local page = draw("##dpscharm")
  check(page["No active charm observed"] and page.Wolf and page.Broke and page.DOWNTIME)
  render()
  eq(calls.charm, 1)
  check(draw("##dpscharmbygroups").BREAKS)
  st.charm = { name = "Young bear", spell = "Charm", duration = 25, damage = 120, dps = 4.8, taken = 35 }
  page = draw("##dpstimer")
  check(st.settings.charm_timer and contains(page, "Time left unknown"), "never guess charm time")
  st.details_open = false
  st.charm.remaining = 30
  page = draw()
  check(page["Charm timer"] and page["Young bear"] and contains(page, "0:30 left"), "independent timer")
  st.charm = nil
  check(not draw()["Charm timer"], "inactive timer hides")
end)

case("Modern meter at rest reads no clock and calls no volatile function", function()
  local st, calls, draw, render = fixture()
  st.open = true
  draw()
  local time, clock = calls.time, calls.clock
  for _ = 1, 30 do render() end
  eq(calls.time, time, "no ui.GetTime while nothing moves")
  eq(calls.clock, clock, "no ui.Clock while nothing moves")
  eq(calls.state, 1, "no script read while the tick stands")
end)

case("Modern meter eases to its new height exactly, then reads no clock", function()
  local st, calls, draw = fixture()
  st.open = true
  draw()
  eq(calls.height, 183, "one row and the rates strip")
  st.rows = { st.rows[1], st.rows[1], st.rows[1], st.rows[1] }
  local between = 0
  for _ = 1, 300 do
    draw(nil, nil, 0.03)
    if calls.height > 183 and calls.height < 258 then between = between + 1 end
    if calls.height == 258 then break end
  end
  eq(calls.height, 258, "ends exactly at the new height")
  check(between > 0, "moves in between")
  local reads = calls.time + calls.clock
  draw(nil, nil, 0.03)
  eq(calls.time + calls.clock, reads, "settled: no clock read")
  eq(calls.height, 258)
end)

case("A window drawn on every refresh reads the script once per tick", function()
  local st, calls, draw, render = fixture()
  st.open = true
  draw(nil, nil, 0)
  local before = calls.state
  for _ = 1, 60 do render() end
  eq(calls.state, before, "sixty refreshes inside one tick read nothing")
  draw(nil, nil, 0.15)
  eq(calls.state, before + 1, "one read when the tick moves")
end)

case("A script without a tick is read at most once per 0.1 s, as before", function()
  local st, calls, draw, render = fixture(true)
  st.open = true
  draw(nil, nil, 0)
  local before = calls.state
  render()
  render()
  eq(calls.state, before, "no extra read within 0.1 s")
  draw(nil, nil, 0.15)
  eq(calls.state, before + 1, "one read after 0.1 s")
end)

case("A command reads the script on the next draw, with the clock standing", function()
  local st, calls, draw = fixture()
  st.open = true
  draw(nil, nil, 0)
  local before = calls.state
  draw("##dpsmetrichealing", nil, 0)
  eq(st.settings.metric, "healing")
  eq(calls.state, before, "the click's own draw reads nothing new")
  draw(nil, nil, 0)
  eq(calls.state, before + 1, "the change shows on the next draw")
end)

case("Clear history asks for a second click, lapses after five seconds, and asks for that draw", function()
  local st, calls, draw = fixture()
  st.details_open, st.settings_request = true, 2
  draw()
  local page = draw("##dpsclear", nil, 0)
  check(page["Clear history"], "the first click shows the button before it arms")
  page = draw(nil, nil, 0)
  check(page["Confirm clear"], "armed on the next draw")
  check(calls.wake and math.abs(calls.wake - 5) < 0.001, "asks for the draw that lapses it")
  page = draw(nil, nil, 5.1)
  check(page["Clear history"] and not page["Confirm clear"], "lapses after five seconds")
  eq(calls.action, nil, "nothing cleared")
end)

case("Charm page polls twice a second and asks for the next poll", function()
  local st, calls, draw = fixture()
  st.details_open = true
  draw("##dpscharm", nil, 0)
  local before = calls.charm
  draw(nil, nil, 0.2)
  eq(calls.charm, before, "no poll inside half a second")
  check(calls.wake and math.abs(calls.wake - 0.3) < 0.001, "asks for the next poll")
  draw(nil, nil, 0.4)
  eq(calls.charm, before + 1, "polls again when due")
end)

case("A live fight at rest reads no ui.GetTime, and its glow steps every 0.1 s", function()
  local st, calls, draw = fixture()
  st.open, st.fighting = true, true
  draw(nil, nil, 0)
  local time, clock = calls.time, calls.clock
  for _ = 1, 10 do draw(nil, nil, 0.1) end
  eq(calls.time, time, "no ui.GetTime while the fight is live and steady")
  check(calls.clock > clock, "the glow reads ui.Clock")
  check(calls.wake and math.abs(calls.wake - 0.1) < 0.001, "asks for the next glow step at 0.1 s")
  eq(calls.fight, 0, "no fight read on a steady draw")
  eq(calls.diagnostics, 0, "no capture poll outside Details")
end)

case("A live fight in Details at rest reads no ui.GetTime, and the LIVE pulse steps every 0.1 s", function()
  local st, calls, draw, _, list = fixture()
  st.details_open, st.fighting = true, true
  list[1].live = true
  draw(nil, nil, 0)
  local page = draw(nil, nil, 0.1)
  check(page.LIVE, "the LIVE tag shows")
  local time = calls.time
  for _ = 1, 10 do draw(nil, nil, 0.1) end
  eq(calls.time, time, "no ui.GetTime while the fight is live and steady")
  check(calls.wake and math.abs(calls.wake - 0.1) < 0.001, "asks for the next pulse step at 0.1 s")
end)

case("A client without ui.Clock or ui.RedrawIn reads ui.GetTime for the live glow, as before", function()
  local st, calls, draw = fixture(false, true)
  st.open, st.fighting = true, true
  draw(nil, nil, 0)
  local time = calls.time
  draw(nil, nil, 0.1)
  check(calls.time > time, "the glow reads ui.GetTime")
  eq(calls.clock, 0, "no ui.Clock on this client")
  eq(calls.wake, nil, "no RedrawIn on this client")
end)

case("Compact presets, pinned ranks, masked tooltips and synced secondary rows", function()
  local st, calls, draw = fixture()
  st.open, st.details_open, st.settings_request = true, true, 1
  st.version = "Sample build"
  st.rows[1].rank = 17
  local page = draw("##dpspresettank")
  check(page["Sample build"] and page["Raid preview"] and page["Role preset"])
  eq(st.settings.metric, "taken")
  eq(st.settings.secondary, "received")
  eq(st.settings.pin_me, true)
  eq(st.settings.show_rates, false)
  st.rows, st.secondary_rows = st.taken, st.received
  draw("##dpsnamesmasked")
  draw("##dpsfontnormal")
  eq(st.settings.meter_font, "normal")
  page = draw("##dpssecond1", "##dpssecond1")
  check(page["Combat Meter 2"] and page["Player 1"] and not page.tip:find("Tank"), "mask compact tip")
  eq(calls.metric, "received")
  draw("##dpsopts")
  draw("##dpspresetcompact")
  st.rows, st.secondary_rows = { { name = "Mage", rank = 17, class = 13, value = 5, pct = 2, dps = 1, damage = 5, max = 5 } }, nil
  page = draw(nil, "##dpsrow1")
  check(page["17"] and page.You and not page["Combat Meter 2"], "true self position remains visible")
  check(not page.tip:find("Mage"), "compact tooltip also masked")
end)

case("Graph follows selected player, exposes its sampling interval, ranges and death links", function()
  local st, calls, draw, _, _, _, plugin = fixture()
  local fight, reads = plugin.fight, 0
  plugin.fight = function(id, metric)
    local fd = fight(id, metric)
    fd.markers = { { age = 78, victim = "Mage", fight = 3 } }
    return fd
  end
  plugin.series = function(id, metric, name)
    reads = reads + 1
    return { name = name, timeline = { 2, 4, 5 } }
  end
  st.deaths[1].age = 78
  st.details_open = true
  local page = draw()
  check(page["10 s average"] and page["##dpsmarker1"] and page.Mage)
  draw()
  eq(reads, 1, "extra series fetched once")
  draw("##dpsraw")
  check(draw()["Raw 1 s"])
  calls.mouse = 0
  draw("##dpsrange")
  check(contains(draw(), "Click the last second"))
  draw("##dpsrange")
  check(contains(draw(), "Total 1") and contains(draw(), "Mage 2"), "raw, inclusive one-second range")
  draw("##dpsunrange")
  draw("##dpsmarker1")
  check(draw()["OBSERVED HP"], "death marker opens matching recap")
  draw("##dpslinkeffects")
  page = draw()
  check(contains(page, "Observed fades") and contains(page, "Guard") and contains(page, "No effect samples"))
  draw("##dpslinkreceived")
  check(contains(draw(), "No observed healing for Mage"), "empty victim does not switch to another player")
end)

case("Taken preserves actual victim, failed swings and split attacks across links", function()
  local st, calls, draw, _, _, _, plugin = fixture()
  local fight, attacks = plugin.fight, plugin.mob_attacks
  plugin.fight = function(id, metric)
    local fd = fight(id, metric)
    fd.head.has_evidence = true
    return fd
  end
  plugin.tanks = function() return { { name = "Tank", taken = 20, max = 12, spike = 20, misses = 3 } } end
  plugin.attackers = function(id, victim)
    eq(victim, "Tank")
    return { { name = "An add", dealt = 20 } }
  end
  plugin.mob_attacks = function(id, name, victim)
    calls.attackVictim = victim
    local result = attacks(id, name)
    if victim then
      result.rows[1].specials = { { name = "Ordinary", damage = 8, hits = 1, max = 8 },
        { name = "Rampage", damage = 12, hits = 1, max = 12 } }
    end
    return result
  end
  st.open, st.settings.metric, st.rows = true, "taken", st.taken
  draw("##dpsrow1")
  local page = draw()
  check(contains(page, "3 s peak 20") and contains(page, "3 failed swings"))
  eq(calls.attackVictim, "Tank")
  eq(calls.attacksMob, "An add")
  draw("##dpsattacksr1")
  page = draw()
  check(page.Ordinary and page.Rampage and not page.Venom)
  draw("##dpsbackattacks")
  draw("##dpsallvictims")
  draw()
  eq(calls.attackVictim, nil)
  eq(calls.attacksMob, "Goblin")
  draw("##dpsvictim")
  draw("##dpsvictimsr1")
  draw("##dpslinkdeaths")
  check(contains(draw(), "Killer unknown"), "selected Tank's death despite another death on top")
end)

case("Target and ability views preserve the denominator and never change capture", function()
  local st, calls, draw, _, _, _, plugin = fixture()
  local fight = plugin.fight
  plugin.fight = function(id, metric, target, pets)
    local fd = fight(id, metric)
    fd.head.has_evidence = true
    if target or pets then fd.head.all_total = 100 end
    calls.filter, calls.pets = target, pets
    return fd
  end
  plugin.targets = function(id, actor, ability, pets)
    calls.ability = ability
    return { { name = "Goblin", damage = 30, hits = 3, pct = 30, target_pct = 60 } }
  end
  st.details_open = true
  draw("##dpsabr1")
  local page = draw(nil, "##dpstargetsr1")
  eq(calls.ability, "Spells")
  check(page["ACTOR %"] and page["MOB %"] and page.tip:find("30%% of all damage by Mage")
    and page.tip:find("60%% of all damage to Goblin"))
  draw("##dpstargetsr1")
  check(contains(draw(), "Timeline unavailable for this view"))
  eq(calls.filter, "Goblin")
  draw("##dpspetbyseparate")
  draw()
  eq(calls.pets, "separate")
  draw("##dpsresetview")
  draw()
  eq(calls.filter, nil)
  eq(calls.pets, nil)
  draw("##dpstabmobs")
  draw("##dpsmobsr1")
  draw()
  eq(calls.filter, "Goblin")
  eq(st.target, "")
  eq(calls.action, nil)
end)

case("Healing partner narrows spell rows and late heals are labelled", function()
  local st, calls, draw, _, _, _, plugin = fixture()
  local fight = plugin.fight
  plugin.fight = function(id, metric)
    local fd = fight(id, metric)
    fd.head.late_healing, fd.head.resists_available = 45, false
    return fd
  end
  st.details_open = true
  check(draw(nil, "##dpsabr1").tip:find("Personal resist notices  Unavailable"))
  check(contains(draw("##dpstabhealing"), "45 healed after last damage"))
  draw("##dpshealbytargets")
  draw("##dpshealtargetsr1")
  check(draw()["Healer to Tank"])
  eq(calls.partner, "Tank")
  draw("##dpsallheals")
  eq(calls.partner, nil)
end)

case("Modern synthetic combat reaches real victim, spell and target views through the script bridge", function()
  local h = require("test_script")()
  local _, _, paint, _, _, _, plugin = fixture()
  for key, fn in pairs(h.ui) do plugin[key] = fn end
  local function draw(id, hover)
    h.step(300)
    return paint(id, hover)
  end
  h.step(50, "A wisp hits Friend for 50 points of damage.", "A rat hits Friend for 15 points of damage.",
    "A wisp hits YOU for 20 points of damage. (Rampage)", "You slash A wisp for 31 points of damage.")
  h.step(1200, "You slash a rat for 11 points of damage.")
  h.step(200, "You have healed Friend for 80 points of damage. (Restore)")
  h.cmd("taken")
  draw("##dpsrow2")
  local page = draw()
  check(contains(page, "Aria") and contains(page, "3 s peak 20"))
  check(contains(page, "A wisp") and not page["a rat"], "the second tank never took rat damage")
  draw("##dpsattacksr1")
  check(draw().Rampage)
  draw("##dpstabhealing")
  check(contains(draw(), "80 healed after last damage"))
  draw("##dpshealbytargets")
  draw("##dpshealtargetsr1")
  check(draw().Restore)
  draw("##dpstabdone")
  draw("##dpsabr1")
  page = draw()
  check(page["A wisp"] and page["a rat"] and page["ACTOR %"])
  draw("##dpstargetsr2")
  page = draw(nil, "##dpsdoner1")
  check(page.tip and page.tip:find("11 damage") and page.tip:find("Unavailable"))
  eq(h.ui.state().fight.total, 42, "capture stays unchanged")
end)

case("Gamepad HUD leaves focus alone, navigates saved fights, compares and previews locally", function()
  local st, _, _, _, _, _, plugin = fixture()
  local render, click, back, shown, reviewed, arguments, t
  local function noop() end
  local T = {
    W = 1920, H = 1080, C = {}, px = function(v) return v end,
    frame = noop, resetFonts = noop, font = noop, unfont = noop, panel = noop, draw = noop, classColor = noop,
    textIn = function(_, _, _, _, text) shown[text] = true end,
    bar = function(_, _, _, _, _, _, label) shown[label] = true end,
    fit = function(v, width) assert(width > 0) return v end,
  }
  local W = {
    T = T, NoNav = 1,
    begin = function(name) shown.focused = name return true end,
    finish = function() return back end, pressed = noop, area = function() return 0, 0, 1100, 680, 1100, 680 end,
    list = function(_, _, n, _, _, _, draw, selectRow)
      for i = 1, n do draw(i, 0, 0, 1080, 48) end
      if click then assert(click <= n, "unexpected list length") selectRow(click) end
    end,
  }
  local ui = {
    window = function(_, draw) render = draw end,
    WindowFlags = setmetatable({}, { __index = function() return 1 end }), Cond = {},
    SetNextWindowPos = noop, SetNextWindowSize = noop, CalcTextSize = function(text) return #text * 8 end,
    Begin = function() return true end, End = noop,
  }
  local env = setmetatable({ ui = ui, dofile = function() return W end,
    hs = { InGame = function() return true end, Plugin = function() return plugin end } }, { __index = _G })
  plugin.tick = function() return t end
  plugin.library = function() return { entries = { { id = 1000000001, label = "Training", duration = 20 } } } end
  plugin.review = function(kind, data) reviewed, arguments = kind, data return true end
  plugin.comparison = function()
    local side = { name = "Training", duration = 40, dps = 100 }
    return { a = side, b = side, rows = { { label = "Druid", status = "both", delta = { dps = 20 } } } }
  end
  plugin.preview = function() return { title = "Local result", lines = { "Player 1" } } end
  st.open, st.review_rev, st.review_serial = true, 0, 0
  assert(loadfile(root .. "/dpsmeter/ui/gamepad/dpsmeter.lua", "t", env))()
  local function draw(i, close)
    t, click, back, shown = (t or 0) + 1, i, close, {}
    render()
    return shown
  end
  check(draw()["1   You"] and not shown.focused)
  st.details_open = true
  check(draw(1)["Saved and recent"])
  check(draw(1)["Saved   Training"])
  draw(2)
  draw(3)
  check(draw(4)["Compare against first"])
  eq(reviewed, "compare")
  eq(arguments.ids[1], 1000000001)
  eq(arguments.ids[2], 3)
  st.review_serial, st.review_page = 1, "compare"
  check(draw(nil, true).Druid)
  draw(2)
  draw(1)
  eq(reviewed, "recall")
  st.review_serial, st.review_page, st.review_id = 2, "fight", 1000000001
  check(draw(3)["Report preview"])
  eq(reviewed, "preview")
  eq(arguments.id, 1000000001)
  st.review_rev = 1
  check(draw(5)["Local result"])
  eq(reviewed, "report")
  eq(arguments.id, 1000000001)
  st.fight.id = 3
  st.metric_serial, st.metric_request = 1, "effects"
  check(draw()["Goblin   ·   Grasp"])
  st.metric_serial, st.metric_request = 2, "mobs"
  check(draw().Goblin)
  st.metric_serial, st.metric_request = 3, "charm"
  check(draw()["Wolf   ·   Charm"])
  st.metric_serial, st.metric_request = 4, "support"
  check(draw().Dispel)
end)

if arg[1] == "--bench-ui" then
  local st, _, draw, render, list, _, plugin = fixture()
  local function bench(name, update)
    draw()
    for _ = 1, 30 do render() end
    collectgarbage("collect")
    collectgarbage("stop")
    local kb, start = collectgarbage("count"), os.clock()
    for _ = 1, 500 do
      if update then update() else render() end
    end
    local us = (os.clock() - start) * 2000
    local alloc = (collectgarbage("count") - kb) / 500
    collectgarbage("restart")
    local mode = update and "changing snapshot" or "static snapshot"
    print(string.format("Modern %s (mocked host, %s): %.2f KiB/draw, %.1f us/draw", name, mode, alloc, us))
  end
  bench("hidden")
  st.open = true
  bench("compact")
  st.open, st.details_open = false, true
  bench("details, 900 s and 5 series")
  local actors = {}
  for i = 1, 72 do
    local r = {}
    for k, v in pairs(st.rows[1]) do r[k] = v end
    r.name, r.class, r.rank = "Actor" .. i, i % 16 + 1, i
    actors[i] = r
  end
  local fight = plugin.fight
  plugin.fight = function(id, by)
    local fd = fight(id, by)
    fd.damage, fd.head.live, fd.head.has_evidence = actors, true, true
    return fd
  end
  st.open, st.fighting, list[1].live, st.epoch = true, true, true, "raid"
  st.rows, st.secondary_rows, st.settings.secondary = { table.unpack(actors, 1, 6) }, st.taken, "taken"
  bench("72 actors, two meters and details", function()
    st.list_rev = st.list_rev + 1
    draw(nil, nil, 0.3)
  end)
end
