local report = require('lib.report')
local fights = require('lib.fights')
local parse = require('lib.parse')

local function fixture()
  local F = fights.new()
  local ctx = { me = "Aria", scope = "group", wall = 1700000000, zone = "Test", classify = function(name)
    return { side = name == "Aria" and "me" or name == "Ranger" and "friend" or "enemy" }
  end }
  fights.event(F, parse.line("A rat hits Ranger for 12 points of damage."), 0, ctx)
  fights.event(F, parse.line("You slash a rat for 5 points of damage."), 1000, ctx)
  fights.event(F, parse.line('Aria hit a rat for 25 points of non-melee damage. (=Bad,"label")'), 2000, ctx)
  local f = fights.finish(F)
  return f, { name = f.name, zone = f.zone, scope = f.scope, duration = f.duration, total = f.total, dps = 15 }
end

case("report: CSV preserves totals, separate ability rows and safe spreadsheet cells", function()
  local f, head = fixture()
  head.zone = " +Test\r\nZone"
  local csv = report.csv(f, head)
  check(csv:find("row,encounter,start_local", 1, true) == 1)
  check(csv:find('"Aria","","",30,15', 1, true))
  check(csv:find('"Ranger","","",0,0', 1, true))
  check(csv:find([["'=Bad,""label"""]], 1, true), "quoted formula and embedded quotes")
  check(csv:find([["' +Test  Zone"]], 1, true))
  local _, n = csv:gsub("\r\n", "")
  eq(n, 5, "header, two players, two abilities")
  local target, contents
  local mq = { _write_config = function(path, s) target, contents = path, s end }
  eq(report.export(mq, "report.csv", f, head), true)
  eq(target, "report.csv")
  eq(contents, csv)
  eq(report.export({}, "report.csv", f, head), false)
  mq._write_config = function() error("config directory is full") end
  local ok, why = report.export(mq, "report.csv", f, head)
  eq(ok, false)
  check(why:find("directory is full", 1, true))
end)

case("report: large local reports stay within group limits with a plain chat fallback", function()
  local f, head = fixture()
  for i = 1, 70 do
    local a = {}
    for k, v in pairs(f.actors.Aria) do a[k] = v end
    a.name = "Member" .. i
    f.actors[a.name] = a
  end
  local pages, count = 0, 0
  local hs = { chat_group = function(title, rows)
    check(#title <= 80 and #rows > 0 and #rows <= 32)
    pages, count = pages + 1, count + #rows
    return true
  end }
  eq(report.show(hs, f, head), true)
  eq(pages, 3)
  eq(count, 73)
  local lines = 0
  eq(report.show({ chat = function() lines = lines + 1 end }, f, head), true)
  eq(lines, 76)
end)
