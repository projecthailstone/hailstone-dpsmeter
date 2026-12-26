local compare = require('lib.compare')
local report = require('lib.report')
local fights = require('lib.fights')
local parse = require('lib.parse')

-- Two non-adjacent fights. In B the same direct hit and DoT arrive in reverse order, the
-- second caster is absent, and the first player heals twice as much in twice the time.
local function pulls()
  local F = fights.new()
  local ctx = { me = "Aria", scope = "group", zone = "Test", classify = function(name)
    if name == "Aria" then return { side = "me", class = 2 } end
    if name == "Friend" then return { side = "friend", class = 4 } end
    if name == "Newbie" then return { side = "friend", class = 5 } end
    return { side = "enemy" }
  end }
  local function feed(at, s)
    fights.event(F, assert(parse.line(s), s), at, ctx)
  end
  feed(0, "Aria hit Boss for 75 points of non-melee damage. (Fire)")
  feed(250, "Boss has taken 25 damage from your Fire.")
  feed(500, "You have healed yourself for 20 points of damage. (Renew)")
  feed(2000, "Friend hits Add for 40 points of damage.")
  local first = fights.finish(F)
  feed(10000, "You hit Trash for 40000 points of damage.")
  fights.finish(F)
  ctx.scope = "raid"
  feed(20000, "Boss has taken 60 damage from your Fire.")
  feed(21000, "Aria hit Boss for 120 points of non-melee damage. (Fire)")
  feed(22000, "You have healed yourself for 40 points of damage. (Renew)")
  feed(23500, "Newbie hits Add for 40 points of damage.")
  feed(24000, "Boss hits YOU for 30 points of damage.")
  feed(24001, "You have been slain by Boss!")
  local last = fights.finish(F)
  return first, last, F
end

local function find(rows, key, value)
  for _, r in ipairs(rows) do if r[key] == value then return r end end
end

case("compare: the clocks exclude gaps and intermediate fights, preserving A and B", function()
  local a, b, F = pulls()
  local c = compare.build(a, b, { actor = "Aria" })
  eq(c.a.damage, 140) eq(c.b.damage, 220)
  eq(c.a.duration, 2) eq(c.b.duration, 4) eq(c.delta.duration, 2)
  eq(c.delta.damage, 80) eq(c.delta.dps, -15)
  eq(c.delta.healing, 20) eq(c.delta.hps, 0)
  eq(c.delta.taken, 30) eq(c.delta.deaths, 1)
  check(table.concat(c.warnings, "\n"):find("Mixed roster scopes", 1, true))
  eq(c.actor, "Aria") eq(#c.rows, 3)
  local aria = find(c.rows, "name", "Aria")
  eq(aria.delta.hits, 0) eq(aria.delta.dps, -5) eq(aria.delta.deaths, 1)
  local old, new = find(c.rows, "name", "Friend"), find(c.rows, "name", "Newbie")
  eq(old.b, nil) eq(new.a, nil) eq(old.status, "missing") eq(new.status, "new")
  eq(old.delta.damage, nil) eq(new.delta.healing, nil)
  eq(F.history[1], b) eq(F.history[3], a) eq(#F.history, 3)
  eq(F.history[2].total, 40000)
  eq(compare.build(a, a), nil)
  eq(compare.build(a, nil), nil)
end)

case("compare: match spells by kind and label across reversed record order", function()
  local a, b = pulls()
  local c = compare.build(a, b, { actor = "Aria", target = "Boss" })
  eq(c.a.damage, 100) eq(c.b.damage, 180) eq(c.delta.dps, -5)
  local spell, dot = find(c.abilities, "kind", "spell"), find(c.abilities, "kind", "dot")
  eq(spell.name, "Fire") eq(dot.name, "Fire")
  eq(spell.delta.damage, 45) eq(dot.delta.damage, 35)
  eq(spell.a.pct, 75) eq(dot.a.pct, 25)
  check(math.abs(dot.delta.pct - 25 / 3) < 1e-9)
  eq(c.heals[1].name, "Renew") eq(c.heals[1].delta.healing, 20) eq(c.heals[1].delta.hps, 0)
  eq(c.received[1].name, "Renew") eq(c.received[1].delta.received, 20)
  eq(c.taken[1].name, "Hit") eq(c.taken[1].b.taken, 30) eq(c.taken[1].b.dtps, 7.5)
  eq(c.taken[1].b.pct, 100) eq(c.taken[1].status, "new")
  eq(a.total, 140) eq(b.total, 220)
  eq(compare.build(a, b, { target = "Unknown mob" }), nil)
  local filtered = compare.build(b, a, { class = 2, actor = "Friend" })
  eq(#filtered.rows, 1) eq(filtered.rows[1].name, "Aria")
  eq(filtered.a.damage, 220) eq(filtered.delta.damage, -80)
end)

case("compare: missing evidence raises warnings and unavailable healing cannot become zero", function()
  local a, b = pulls()
  a.evidence, a.diagnostics, a.healing, a.merge_pets = nil, nil, nil, nil
  b.diagnostics_partial = true
  b.evidence.partial, b.evidence.incoming_partial = true, true
  local c = compare.build(a, b)
  eq(c.a.links, "unavailable") eq(c.b.links, "partial")
  eq(c.a.healing_data, "unavailable") eq(c.b.diagnostics, "partial")
  eq(c.a.healing, nil) eq(c.delta.healing, nil)
  eq(c.rows[1].delta.hps, nil)
  eq(c.heals[1].status, "unknown") eq(c.received[1].status, "unknown")
  eq(#c.taken, 0)
  check(#c.warnings >= 4)
  eq(compare.build(a, b, { target = "Boss" }), nil)
end)

case("compare: report, CSV and plain text share aliases, reject unsafe spreadsheet labels", function()
  local a, b = pulls()
  a.zone, b.zone = " +Aria\r\nZone", "@Newbie"
  local c = compare.build(a, b, { actor = "Aria", anonymous = true })
  local p, csv = report.compare_preview(c), report.compare_csv(c)
  local preview = table.concat(p.lines, "\n")
  for _, name in ipairs({ "Aria", "Friend", "Newbie" }) do
    eq(csv:find(name, 1, true), nil) eq(preview:find(name, 1, true), nil)
  end
  check(csv:find([["' +Player]], 1, true)) check(csv:find([["'@Player]], 1, true))
  check(csv:find([["dps",70.0,55.0,-15.0]], 1, true))
  check(csv:find('"heal","' .. c.actor_label .. '"', 1, true))
  check(csv:find('"victim","' .. c.actor_label .. '"', 1, true))
  check(csv:find('"received","' .. c.actor_label .. '"', 1, true))
  check(preview:find(c.actor_label, 1, true))
  local files = {}
  local writer = { _write_config = function(path, contents) files[path] = contents end }
  eq(report.export_compare(writer, "c.csv", c), true)
  eq(report.export_text(writer, "c.txt", p), true)
  eq(files["c.csv"], nil) eq(files["c.txt"], nil)
  eq(files["dpsmeter/anonymous_comparison.csv"], csv)
  check(files["dpsmeter/anonymous_comparison.txt"]:find(c.actor_label, 1, true))
  eq(report.show_compare({ chat_group = function(title, lines)
    eq(title, p.title) eq(table.concat(lines, "\n"), preview) return true
  end }, c), true)
end)

case("compare: saved pull labels distinguish repeated names but never enter anonymous output", function()
  local a, b = pulls()
  a.saved_label, b.saved_label = "Raid leader personal notes", "=Private label"
  local c = compare.build(a, b)
  eq(c.a.name, a.saved_label) eq(c.b.name, b.saved_label) eq(c.b.encounter, b.name)
  check(report.compare_csv(c):find([["'=Private label"]], 1, true))
  local anon = { anonymous = true }
  c = compare.build(a, b, anon)
  eq(c.a.name, a.name) eq(c.b.name, b.name) eq(c.a.saved_label, nil)
  local csv = report.compare_csv(c)
  eq(csv:find(a.saved_label, 1, true), nil) eq(csv:find(b.saved_label, 1, true), nil)
  local head = { name = b.saved_label, scope = b.scope, zone = b.zone }
  eq(report.csv(b, head, anon):find(b.saved_label, 1, true), nil)
  eq(table.concat(report.preview(b, head, anon).lines):find(b.saved_label, 1, true), nil)
end)

case("report: mixed pull selection preserves the common clock and flags incomplete observations", function()
  local a, b = pulls()
  a.healing, a.diagnostics, a.evidence = nil, nil, nil
  a.target, a.merge_pets = "Boss", false
  a.actors.Aria.healing, a.actors.Aria.received, a.actors.Aria.heals = 0, 0, nil
  local f = fights.combine({ a, b })
  local head = { name = "Selected fights", scope = f.scope }
  local p = report.preview(f, head, { metric = "healing" })
  eq(f.duration, 6)
  check(p.title:find("6.7 HPS", 1, true))
  check(p.lines[2]:find("6.7 HPS", 1, true))
  check(p.lines[1]:find("mixed", 1, true))
  check(p.lines[1]:find("mixed capture targets", 1, true))
  check(p.lines[1]:find("pets mixed", 1, true))
  check(p.lines[1]:find("2 fights", 1, true))
  check(p.lines[1]:find("heals partial", 1, true))
  check(p.lines[1]:find("diagnostics partial", 1, true))
  check(p.lines[1]:find("linked detail partial", 1, true))
  eq(report.preview(f, head, { target = "Boss" }), nil)
end)
