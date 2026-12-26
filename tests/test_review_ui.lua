-- Run the real script behind the Modern window. Advance the simulated client before each render
-- so a queued action can be completed and its data sent to the window on the next refresh.
local fixture = require("ui_fixture")
local host = require("test_script")
local mine = "You slash A wisp for 31 points of damage."
local function setup()
  local h = host()
  h.step(200, mine)
  h.cmd("end")
  h.step(1000, mine, "A wisp hits YOU for 12 points of damage.")
  h.cmd("end")
  h.cmd("details")
  local _, calls, render = fixture(nil, nil, h.ui)
  local function draw(action)
    h.step(200)
    return render(action)
  end
  draw()
  return h, draw, calls
end

case("review window: order of picks, compare both directions, anonymous comparison, combine", function()
  local h, draw = setup()
  draw("##dpslibrary")
  draw("##dpsrevlibraryr2")
  draw("##dpsrevlibraryr1")
  draw("##dpsrevcompare")
  draw()
  local c = h.ui.comparison()
  eq(c.a.id, 1) eq(c.b.id, 2)
  eq(c.delta.taken, 12)
  for i = 1, 7 do draw("##dpsrevfield" .. i) draw() end
  draw("##dpsrevanonymous")
  draw()
  eq(h.ui.comparison().anonymous, true)
  draw("##dpsrevback")
  draw("##dpsrevcombine")
  draw()
  eq(h.ui.fight(-2).head.total, 62)
  eq(#h.ui.list(), 2)
end)

case("review window: preview merge time, then confirm before removing recent history", function()
  local h, draw = setup()
  draw("##dpsmerge")
  local rendered = draw()
  local timing = false
  for label in pairs(rendered) do
    if type(label) == "string" and label:find("Merge time") and label:find("including gap") then timing = true end
  end
  check(timing)
  eq(#h.ui.list(), 2)
  draw("##dpsdel")
  eq(#h.ui.list(), 2)
  draw("##dpsdel")
  eq(#h.ui.list(), 1)
end)

case("review window: save, locate, recall and remove only the saved copy", function()
  local h, draw, calls = setup()
  draw("##dpssave")
  draw("##dpslibrary")
  eq(#h.ui.library().entries, 1)
  calls.input = "S1"
  draw()
  draw("##dpsrevlibraryr1")
  draw("##dpsrevinspect")
  draw()
  eq(h.ui.library().loaded.id, 1000000001)
  draw("##dpsanalysis")
  draw()
  draw("##dpslibrary")
  draw("##dpsrevforget")
  eq(#h.ui.library().entries, 1)
  draw("##dpsrevforget")
  draw()
  eq(#h.ui.library().entries, 0)
  eq(#h.ui.list(), 2)
end)

case("review window: report options survive navigation and apply to quick actions", function()
  local h, draw = setup()
  draw("##dpsreports")
  draw()
  draw()
  check(h.ui.preview())
  draw("##dpsrevanonymous")
  draw()
  eq(h.ui.preview().anonymous, true)
  draw("##dpsrevtext")
  draw()
  check(not h.files["dpsmeter/Test_Aria_report.txt"]:find("Aria"))
  draw("##dpsrevreturn")
  draw("##dpsexport")
  draw()
  check(not h.files["dpsmeter/Test_Aria_report.csv"]:find("Aria"))
end)

case("review window: large history rows are paged across the host bridge without losing anyone", function()
  local fights, history = require("lib.fights"), require("lib.history")
  local root = arg[0]:match("^(.*)/tests/run%.lua$") or "."
  local review = dofile(root .. "/dpsmeter/ui/modern/lib/dps_review.lua")
  local F = fights.new()
  local ctx = { me = "Aria", wall = 1234, zone = "Test", scope = "raid", classify = function(name)
    return { side = name == "Aria" and "me" or name:find("Hero") and "friend" or "enemy" }
  end }
  for j = 1, 8 do
    for i = 1, 270 do
      local n = (j - 1) * 270 + i
      local hero, mob = "Hero" .. n, "Enemy " .. n
      fights.event(F, { kind = "spell", amount = 10, src = "Aria", dst = mob, ability = "Flame" }, j * 1000, ctx)
      fights.event(F, { kind = "spell", amount = 1, src = hero, dst = mob, ability = "Frost" }, j * 1000, ctx)
      fights.event(F, { kind = "melee", amount = 2, src = mob, dst = hero, ability = "Hit" }, j * 1000, ctx)
    end
    fights.finish(F)
  end
  local files = {}
  eq(history.save(F, function(t) files["dpsmeter/Test_Aria_fights.lua"] = t end), 8)
  local p = host(files).ui
  local first = p.fight(0)
  eq(#first.damage, 256)
  local all = review.complete(p, first)
  eq(#all.damage, 2161) eq(#all.taken, 2160) eq(#all.mobs, 2160)
  eq(all.head.total, 2160 * 11) eq(all.damage[1].name, "Aria")
  local targets = review.complete(p, p.targets(0, "Aria"))
  eq(#targets, 2160) eq(targets[2160].damage, 10)
end)
