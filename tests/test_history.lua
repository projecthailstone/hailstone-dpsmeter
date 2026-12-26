local history = require('lib.history')
local fights = require('lib.fights')

local function fight(F, n)
  local context = { me = "Aria", wall = 123, zone = "Test", classify = function(name)
    return { name = name, side = name == "Aria" and "me" or "enemy" }
  end }
  local ev = { kind = "spell", amount = n, src = "Aria", dst = "a wisp", ability = "Charm: []{};'\" ~" }
  fights.event(F, ev, 0, context)
  fights.event(F, ev, 4333, context)
  fights.finish(F)
  return F.history[1]
end

case("history: compact round trip keeps counters, strings, timeline gaps and no login membership", function()
  local F = fights.new()
  local f = fight(F, 41)
  f.login = true
  f.offset = 3
  f.actors.Aria.timeline = { 0, 0, 41, 41, 0 }
  f.actors.Aria.extra_counter = 1234567890123
  f.evidence.counts.timeline = 2 -- a spell whose name collides with a graph key
  local disk
  local n, err = history.save(F, function(t) disk = t end)
  eq(n, 1)
  eq(err, nil)
  eq(type(disk[1]), "string")
  eq(f.login, true, "saving leaves the current login alone")
  local G = fights.new()
  history.restore(G, disk)
  eq(#G.history, 1)
  local copy = G.history[1]
  eq(copy.login, false)
  eq(copy.offset, 3)
  eq(copy.duration, f.duration)
  eq(table.concat(copy.timeline, ","), "41,0,0,0,41")
  eq(table.concat(copy.actors.Aria.timeline, ","), "0,0,41,41,0")
  eq(copy.actors.Aria.extra_counter, 1234567890123)
  eq(copy.evidence.counts.timeline, 2)
  eq(copy.actors.Aria.abilities["Charm: []{};'\" ~"].damage, 82)
  eq(copy.mobs["a wisp"].killed, false)
  eq(G.next_id, f.id + 1)
end)

case("history: safe migration and a corrupt record cannot hide the following fight", function()
  local F = fights.new()
  local legacy = fight(F, 5)
  legacy.login = true
  local disk
  history.save(F, function(t) disk = t end)
  local G = fights.new()
  history.restore(G, { legacy })
  eq(#G.history, 1)
  eq(G.history[1].login, false)
  eq(G.history[1].total, 10)
  local raw = disk[1]
  local invalid = { "return {}", raw:sub(1, -2), raw .. "!", "DPS1{9999999:x}" }
  for _, key in ipairs({ "9999999999999999999999999:", "-3:", "0.1:" }) do
    invalid[#invalid + 1] = raw:gsub("8:timeline", key .. "timeline", 1)
  end
  for _, run in ipairs({ "-99999;", "-9223372036854775808;", "-0.5;", "0;", "2;;", "2;n" }) do
    invalid[#invalid + 1] = raw:gsub("8:timeline%[[^%]]*%]", "8:timeline[" .. run .. "]", 1)
  end
  invalid[#invalid + 1] = raw
  history.restore(G, invalid)
  eq(#G.history, 1)
  eq(G.history[1].total, 10)
  history.restore(G, nil)
  eq(#G.history, 0)
end)

case("history: dense raids lose the oldest graphs on disk before any actor or fight totals", function()
  local F = fights.new()
  local series, totals = {}, {}
  for j = 1, 900 do series[j], totals[j] = 1234, 66636 end
  for i = 1, 40 do
    local f = fight(F, 1234)
    local a = f.actors.Aria
    a.hits, a.spell_hits, a.damage, a.timeline = 900, 900, 900 * 1234, series
    f.actors = {}
    for j = 1, 54 do f.actors["Player" .. j] = a end
    f.scope, f.timeline, f.total, f.mobs["a wisp"].taken = "raid", totals, 900 * 66636, 900 * 66636
  end
  local disk
  local n, err = history.save(F, function(t) disk = t end)
  eq(n, 40)
  check(err and err:find("graphs"))
  eq(#F.history[40].timeline, 900)
  eq(F.history[40].graph_omitted, nil)
  local G = fights.new()
  history.restore(G, disk)
  eq(#G.history, 40)
  eq(G.history[40].graph_omitted, true)
  eq(#G.history[40].timeline, 0)
  eq(#G.history[40].actors.Player54.timeline, 0)
  eq(G.history[40].actors.Player54.damage, 1234 * 900)
  eq(#G.history[1].timeline, 900)
  eq(#G.history[1].actors.Player54.timeline, 900)
  eq(fights.session(G).total, 2398896000)
end)

case("history: four dense series per actor share one budget across saved fights and merges", function()
  local F, disk, series = fights.new(), nil, {}
  for i = 1, 900 do series[i] = 0 end
  local first = fight(F, 3)
  eq(history.save(F, function(t) disk = t end), 1)
  for i = 2, 28 do
    local f = fight(F, i)
    f.start, f.last = 10000 * i, 10000 * i + 4333
    local a = f.actors.Aria
    a.timeline, a.taken_timeline, a.heal_timeline, a.received_timeline = series, series, series, series
    for j = 2, 54 do f.actors["Member" .. j] = a end
  end
  eq(#first.timeline, 5, "the previous cache key remains immutable")
  eq(F.history[28].graph_omitted, true)
  eq(#F.history[27].actors.Aria.received_timeline, 0)
  eq(#F.history[2].actors.Aria.heal_timeline, 900)
  for i = 28, 3, -1 do fights.remove(F, i) end
  eq(history.save(F, function(t) disk = t end), 2)
  local G = fights.new()
  history.restore(G, disk)
  eq(G.history[2].graph_omitted, true)
  eq(#G.history[2].timeline, 0)
  eq(fights.session(G).total, 10)
  local merged = assert(fights.merge(F, 2))
  eq(merged.total, 10) eq(merged.graph_omitted, true)
  eq(#merged.timeline, 0) eq(#merged.actors.Aria.timeline, 0)
end)

case("history: memoize completed fights, bound the file, newest first", function()
  local F = fights.new()
  local f = fight(F, 1)
  local disk
  local function write(t) disk = t end
  setmetatable(f, { __pairs = function(t) return next, t, nil end })
  eq(history.save(F, write), 1)
  setmetatable(f, { __pairs = function() error("unchanged fight packed twice") end })
  for i = 2, 6 do fight(F, i) end
  eq(history.save(F, write), 6)
  local G = fights.new()
  history.restore(G, disk)
  eq(G.history[1].total, 12)
  eq(G.history[6].total, 2)
  local n, err = history.save(F, function(t)
    if #t > 3 then error("mq.pickle: the config directory is full (1000 files or 64 MiB)") end
    disk = t
  end)
  eq(n, 3)
  check(err and err:find("full"))
  eq(#F.history, 6)
  history.restore(G, disk)
  eq(#G.history, 3)
  eq(G.history[1].total, 12)
  eq(G.history[3].total, 8)
  fights.clear(F)
  eq(history.save(F, write), 0)
  eq(#disk, 0)
end)

case("history: avoid an oversized write and preserve the prior file if even the newest cannot fit", function()
  local F = fights.new()
  local f = fight(F, 1)
  f.zone = string.rep('"', 4 * 1024 * 1024) -- %q doubles these
  local disk
  local function write(t) disk = t end
  local n, err = history.save(F, write)
  eq(n, 0)
  check(err and err:find("8 MiB"))
  eq(disk, nil)
  fight(F, 2)
  n, err = history.save(F, write)
  eq(n, 1)
  eq(#disk, 1)
  check(err ~= nil)
  eq(#F.history, 2)
end)

case("history: an I/O failure does not trigger destructive retries", function()
  local F, attempts = fights.new(), 0
  for i = 1, 4 do fight(F, i) end
  local n, err = history.save(F, function() attempts = attempts + 1 error("mq.pickle: cannot write 'test'") end)
  eq(n, 0)
  eq(attempts, 1)
  check(err and err:find("cannot write"))
  eq(#F.history, 4)
end)

case("history: large saves publish the newest page last and reject stale continuation pages", function()
  local F = fights.new()
  local payload = ("x"):rep(4200000)
  for i = 1, 2 do fight(F, i).test_payload = payload end
  local disk, main, failed = { [0] = {}, [1] = {} }
  local function open()
    return { read = function(bank, p) return disk[bank][p] end,
      write = function(bank, p, t) disk[bank][p] = t end }
  end
  local function write(t)
    if failed then error("cannot write") end
    main = t
  end
  local store = open()
  eq(history.save(F, write, store), 2)
  eq(#main, 1) eq(main.parts, 1)
  local old = main.generation
  failed = true
  eq(history.save(F, write, store), 0)
  eq(main.generation, old)
  failed = false
  local other, restored = open(), fights.new()
  eq(history.restore(restored, main, other), nil)
  eq(#restored.history, 2) eq(restored.history[2].test_payload, payload)
  eq(fights.session(restored).total, 6)
  eq(history.save(restored, write, other), 2)
  eq(next(disk[old % 2][1]), nil)
  local part = disk[main.generation % 2][1]
  part.generation = old
  local next_store, partial = open(), fights.new()
  check(history.restore(partial, main, next_store))
  eq(#partial.history, 1) eq(partial.history[1].total, 4)
  fights.clear(partial)
  eq(history.save(partial, write, next_store), 0)
  eq(main.parts, nil) eq(next(disk[1 - old % 2][1]), nil)
end)
