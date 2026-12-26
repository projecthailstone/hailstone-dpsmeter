local report = require('lib.report')
local fights = require('lib.fights')
local parse = require('lib.parse')

-- Preserve empty cells, doubled quotes and embedded commas so a shifted column fails the assertion.
local function records(csv, kind)
  local header, rows = {}, {}
  for name in csv:match("^[^\r\n]+"):gmatch("[^,]+") do header[#header + 1] = name end
  for line in csv:gmatch("\r\n([^\r\n]+)") do
    local i, row = 1, {}
    for _, name in ipairs(header) do
      if line:sub(i, i) == '"' then
        local j = i
        repeat
          j = line:find('"', j + 1, true)
          local doubled = line:sub(j + 1, j + 1) == '"'
          if doubled then j = j + 1 end
        until not doubled
        row[name], i = line:sub(i + 1, j - 1):gsub('""', '"'), j + 2
      else
        local j = line:find(",", i, true) or #line + 1
        row[name], i = line:sub(i, j - 1), j + 1
      end
    end
    assert(i == #line + 2, "CSV row width")
    if row.row == kind then rows[#rows + 1] = row end
  end
  return rows
end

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
  eq(#records(csv, "actor"), 2)
  eq(#records(csv, "ability"), 2)
  eq(records(csv, "attacker")[1].taken, "12")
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
  eq(count, 72, "scope and 71 damage dealers, excluding a player who only took damage")
  local lines = 0
  eq(report.show({ chat = function() lines = lines + 1 end }, f, head), true)
  eq(lines, 75)
end)

local function raid()
  local F = fights.new()
  local roster = {
    Aria = { side = "me", class = 3 }, Ranger = { side = "friend", class = 4 },
    Cleric = { side = "friend", class = 2 }, Fluffy = { side = "friend", owner = "Aria" },
  }
  local ctx = { me = "Aria", scope = "raid", wall = 1700000000, zone = "Test", classify = function(name)
    return roster[name] or { side = "enemy" }
  end }
  local function feed(at, s)
    fights.event(F, assert(parse.line(s), s), at, ctx)
  end
  feed(0, "Boss hits Ranger for 12 points of damage.")
  feed(1, "Boss hits Ranger for 22 points of damage. (Rampage)")
  feed(2, "Boss hits Ranger for 32 points of damage. (Wild Rampage)")
  feed(3, "Boss hits YOU for 15 points of damage.")
  feed(4, "Boss tries to hit YOU, but YOU parry!")
  feed(5, "Add hits YOU for 5 points of damage.")
  feed(10, "You deliver a critical blast! (25) (Flare)")
  feed(11, "Aria hit Boss for 25 points of non-melee damage. (Flare)")
  feed(12, "Your target resisted the Flare spell.")
  feed(13, "Fluffy hits Boss for 7 points of damage.")
  feed(20, "Cleric has healed Ranger for 80 points of damage. (Renew)")
  feed(21, "Cleric has healed you for 40 points of damage. (Small Heal)")
  feed(22, "You have healed Ranger for 30 points of damage. (Mercy)")
  feed(30, "Ranger hits Boss for 48 points of damage.")
  feed(2000, "You slash Add for 100 points of damage.")
  feed(2250, "You have healed Ranger for 10 points of damage. (Mercy)")
  local f = fights.finish(F)
  return f, { name = f.name, zone = f.zone, scope = f.scope, duration = f.duration, total = f.total }
end

case("report: preview, grouped chat and the text file agree on healing rank, grace and top N", function()
  local f, h = raid()
  local opts = { metric = "healing", top = 1, detailed = true }
  local p = report.preview(f, h, opts)
  eq(p.count, 1)
  check(p.title:find("80.0 HPS", 1, true))
  check(p.lines[1]:find("10 healed after last damage", 1, true))
  check(p.lines[2]:find("1. Cleric", 1, true))
  check(p.lines[2]:find("75.0%", 1, true), "denominator is all healing")
  check(p.lines[3]:find("Renew", 1, true))
  eq(report.show({ chat_group = function(title, lines)
    eq(title, p.title) eq(table.concat(lines), table.concat(p.lines)) return true
  end }, f, h, opts), true)
  local saved
  eq(report.export_text({ _write_config = function(_, s) saved = s end }, "local.txt", p), true)
  eq(saved, p.title .. "\r\n" .. table.concat(p.lines, "\r\n") .. "\r\n")
  local csv = report.csv(f, h, opts)
  local rows = records(csv, "actor")
  eq(#rows, 1) eq(rows[1].actor, "Cleric") eq(tonumber(rows[1].hps), 60)
  eq(#records(csv, "heal"), 2)
  local selected = report.preview(f, h, { metric = "healing", class = 3 })
  check(selected.lines[2]:find("2. Aria", 1, true), "class filter preserves global rank")
end)

case("report: recipient and caster each restrict the other end of the heal", function()
  local f, h = raid()
  for _, opts in ipairs({ { metric = "received", actor = "Ranger", partner = "Cleric" },
      { metric = "healing", actor = "Cleric", partner = "Ranger" } }) do
    opts.detailed = true
    local p = report.preview(f, h, opts)
    check(p.lines[2]:find("40.0 HPS", 1, true))
    check(p.lines[3]:find("Renew", 1, true))
    eq(#p.lines, 3)
    local rows = records(report.csv(f, h, opts), "heal")
    eq(#rows, 1) eq(rows[1].actor, "Cleric") eq(rows[1].recipient, "Ranger")
  end
end)

case("report: target and pet views are reversible, with unavailable clocks and resisted casts blank", function()
  local f, h = raid()
  local opts = { target = "Boss", pets = "separate", actor = "Aria", ability = "Flare" }
  local p = report.preview(f, h, opts)
  check(p.title:find("80 damage", 1, true))
  check(p.lines[2]:find("2. Aria", 1, true))
  check(p.lines[2]:find("25 damage", 1, true))
  local csv = report.csv(f, h, opts)
  local a = records(csv, "actor")[1]
  eq(a.damage, "25") eq(a.resists, "") eq(a.active_dps, "") eq(a.misses, "")
  eq(a.taken, "") eq(a.healing, "") eq(a.deaths, "")
  eq(tonumber(a.crit_damage_pct), 100)
  local rows = records(csv, "outgoing")
  eq(#rows, 1) eq(rows[1].opponent, "Boss") eq(rows[1].source, "Aria")
  local merged = records(report.csv(f, h, { target = "Boss", pets = "merged" }), "actor")
  eq(#merged, 2) eq(merged[2].damage, "32")
  eq(f.actors.Aria.damage, 132) eq(f.total, 180)
  local seen = {}
  for _, r in ipairs(records(report.csv(f, h), "ability")) do seen[r.ability] = r end
  eq(seen.Flare.resists, "1") eq(seen.Slash.resists, "")
  eq(seen["Pet: Hit"].resists, "")
end)

case("report: per-victim and attacker totals reconcile without assigning another player's damage", function()
  local f, h = raid()
  local opts = { metric = "taken", victim = "Aria", attacker = "Boss", detailed = true }
  local p = report.preview(f, h, opts)
  check(p.lines[2]:find("15 taken", 1, true))
  check(p.lines[3]:find("Boss", 1, true))
  check(p.lines[4]:find("Hit", 1, true)) check(p.lines[5]:find("parry", 1, true))
  eq(#p.lines, 5)
  local csv = report.csv(f, h, opts)
  local r = records(csv, "incoming")[1]
  eq(r.actor, "Aria") eq(r.taken, "15") eq(r.opponent, "Boss")
  eq(records(csv, "incoming_avoid")[1].kind, "parry")
  eq(#records(csv, "attacker"), 0)
  csv = report.csv(f, h)
  local damage = {}
  for _, row in ipairs(records(csv, "special")) do
    if row.actor == "Boss" then damage[row.special] = tonumber(row.taken) end
  end
  eq(damage.Ordinary, 27) eq(damage.Rampage, 22) eq(damage["Wild Rampage"], 32)
  eq(records(csv, "avoid")[1].kind, "parry")
  check(#records(csv, "diagnostic") > 0)
  f.evidence = nil
  eq(report.preview(f, h, opts), nil)
  eq(report.export({ _write_config = function() error("unexpected write") end }, "x", f, h, opts), false)
  eq(records(report.csv(f, h), "actor")[1].incoming_data, "unavailable")
end)

case("report: mask actors consistently across role, owner, recipient, effect and contextual fields", function()
  local f, h = raid()
  h.name = "Aria's nemesis"
  f.effects = { Ranger = { observed = 2000, spells = { { name = "Aria's spell", kind = "hot", ms = 1000 } } } }
  f.evidence.casts[1] = { age = 1, name = "RANGER blessing", fight = 1 }
  f.recaps = { { victim = "Ranger", killer = "Stranger", fight = f.id, age = 1, damage = 0,
    seconds = 15, healing = 0, events = {} } }
  f.deaths = { "Ranger" }
  f.evidence.rejected = { { source = "Unplaced", reason = "unknown", damage = 1 } }
  h.zone = "Unplaced_Aria’s grove"
  local opts = { anonymous = true, detailed = true }
  local p = report.preview(f, h, opts)
  local csv = report.csv(f, h, opts)
  local output = (csv .. p.title .. table.concat(p.lines)):lower()
  for _, name in ipairs({ "aria", "ranger", "cleric", "fluffy", "stranger", "unplaced" }) do
    eq(output:find(name, 1, true), nil)
  end
  local owner
  for _, row in ipairs(records(csv, "outgoing")) do
    if row.owner ~= "" then owner = row.owner eq(row.actor, owner) check(row.source ~= owner) end
  end
  check(owner and p.lines[2]:find(owner, 1, true))
  local writer = { _write_config = function(path) eq(path, "dpsmeter/anonymous_report.csv") end }
  local ok, message = report.export(writer, "Aria.csv", f, h, opts)
  check(ok) eq(message:find("Aria", 1, true), nil)
  writer._write_config = function() error("failed to write Aria.csv") end
  ok, message = report.export(writer, "Aria.csv", f, h, opts)
  eq(ok, false) eq(message:find("Aria", 1, true), nil)
  check(report.csv(f, h):find("Aria", 1, true), "mask did not change the source")
end)

case("report: UTF-8 chat chunks respect the host's per-line byte limit", function()
  local f, h = fixture()
  h.name = string.rep("é", 1050)
  local p = report.preview(f, h)
  local rows
  eq(report.show({ chat_group = function(_, lines) rows = lines return true end }, f, h), true)
  for _, line in ipairs(rows) do
    check(#line <= 1024 and #line > 0 and utf8.len(line) ~= nil)
  end
  eq(table.concat(rows), table.concat(p.lines))
end)
