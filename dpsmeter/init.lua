-- The script owns capture and saved fights. Both UI packs read the same views and settings.
local mq = require('mq')
local hs = require('hailstone')
local parse = require('lib.parse')
local fights = require('lib.fights')
local rates = require('lib.rates')
local roster = require('lib.roster').new(mq, hs)
local history = require('lib.history')
local report = require('lib.report')
local review = require('lib.review')
local library = require('lib.library')
local evidence = require('lib.evidence')
local VERSION = require('lib.version')
local capture = require('lib.capture')
local recap = require('lib.recap')
local observations = require('lib.observations')
local charm = require('lib.charm')
local support = require('lib.support')
local skills = require('lib.skills')

local TICK_MS = 50
local DEFAULTS = { idle = 6, who = "group", merge_pets = true, history = 40, rows = 6, view = "fight",
  show_rates = true, metric = "damage", recap_seconds = 15, charm_timer = false,
  pin_me = true, secondary = "off", meter_font = "small", meter_names = "name",
  meter_amount = true, meter_share = true, meter_rate = true }
local LIMITS = { idle = { 2, 60 }, history = { 5, 60 }, rows = { 3, 12 }, recap_seconds = { 10, 60 } }
local GRAPHS = { damage = "timeline", taken = "taken_timeline", healing = "heal_timeline", received = "received_timeline" }
local PAGES = { deaths = true, charm = true, effects = true, support = true, mobs = true }
local SCOPES = { group = true, raid = true, everyone = true }
local VIEWS = { fight = true, login = true, session = true } -- session is the original saved-history view
local function setting(k, value)
  if DEFAULTS[k] == nil or type(value) ~= type(DEFAULTS[k]) then return nil end
  if k == "metric" and not GRAPHS[value] then return nil end
  if k == "secondary" and value ~= "off" and not GRAPHS[value] then return nil end
  if k == "meter_font" and value ~= "tiny" and value ~= "small" and value ~= "normal" then return nil end
  if k == "meter_names" and value ~= "name" and value ~= "class" and value ~= "masked" then return nil end
  if k == "who" and not SCOPES[value] or k == "view" and not VIEWS[value] then return nil end
  local lim = LIMITS[k]
  if lim then return math.max(lim[1], math.min(lim[2], math.floor(value))) end
  return value
end

local function settings(saved)
  local s = {}
  for k, v in pairs(DEFAULTS) do
    local x = setting(k, saved[k])
    if x == nil then x = v end
    s[k] = x
  end
  return s
end

local S, F = settings({}), fights.new()
local C, U = charm.new(mq, hs), support.new()
local charm_due, metric_request, metric_serial = nil, nil, 0
local R, counters = rates.new(mq.gettime(), os.time()), capture.new()
local ctx = { classify = function(n) return roster:classify(n) end }
local zone, aa_at = 0, -1e9
local open, details_open, settings_request = true, false, 0
local paths, settings_dirty, history_dirty
local desk, pending
local saved_count, save_error, notice, notice_until = 0, nil, nil, 0
local rev, epoch = 1, tostring(mq.gettime())
local sessions = {}
local cached = { state = nil } -- Keep transient state in a field for Lua's generational collector.

local function say(text) hs.chat('[Combat Meter] ' .. text, 15) end
local function feedback(ok, message)
  notice, notice_until = message, mq.gettime() + 6000
  rev = rev + 1
  say(message)
  return ok
end

local function finish()
  local done = fights.finish(F)
  -- Explicit edits and segment boundaries save on the next script tick. Only idle fights debounce.
  if done then history_dirty = 0 end
  return done
end

-- ---------------------------------------------------------------- settings and the fights kept

local function clean(s) return (tostring(s or ""):gsub("[^%w_%-]", "_")) end

local function apply()
  fights.configure(F, { idle_ms = S.idle * 1000, max_history = S.history, merge_pets = S.merge_pets })
  F.recap_seconds = S.recap_seconds
  charm.configure(C, S.history)
end

local function read(path)
  local chunk = loadfile(path)
  if chunk then
    local ok, data = pcall(chunk)
    if ok and type(data) == "table" then return data end
  end
  return {}
end

local function save_due(now, force)
  if not paths then return end
  if C.dirty then
    charm_due = charm_due or now + 1500
    if force or now >= charm_due then
      local ok, err = pcall(mq.pickle, paths.charms, charm.save(C))
      if ok then
        C.dirty, charm_due = false, nil
      else
        say("Could not save charm history (" .. tostring(err) .. ")")
        charm_due = now + 30000
      end
    end
  end
  if settings_dirty and (force or now - settings_dirty >= 1500) then
    settings_dirty = nil
    local ok, err = pcall(mq.pickle, paths.settings, S)
    if not ok then say("Could not save settings (" .. tostring(err) .. ")") end
  end
  if history_dirty and (force or now >= history_dirty) then
    history_dirty = nil
    local path = paths.fights
    local n, err = history.save(F, function(data) mq.pickle(path, data) end, paths.store)
    saved_count = n
    local warning
    if err then
      warning = ("Saved %d of %d fights (%s)"):format(n, #F.history, tostring(err))
      if not save_error then say(warning) end
    end
    save_error = warning
    rev = rev + 1
  end
end

local function load_all(now)
  local server = mq.TLO.EverQuest.Server() or ""
  local char = mq.TLO.Me.Name() or ""
  if server == "" or char == "" then return end
  if paths and paths.server == server and paths.char == char then return end
  if paths then
    charm.finish(C, now, "logout")
    finish()
    save_due(now, true)
    R, counters = rates.new(now, os.time()), capture.new()
    roster:reset()
    zone, aa_at, ctx.target, ctx.scope = 0, -1e9, nil, nil
    settings_request, notice, save_error = 0, nil, nil
  end
  local base = "dpsmeter/" .. clean(server) .. "_" .. clean(char)
  paths = { server = server, char = char, base = base, settings = base .. ".lua", fights = base .. "_fights.lua",
    csv = base .. "_report.csv", charms = base .. "_charms.lua" }
  desk, pending = review.new(paths, mq, loadfile), nil
  S, F = settings(read(paths.settings)), fights.new()
  C, U = charm.new(mq, hs, read(paths.charms), S.history), support.new()
  charm_due, metric_request, metric_serial = nil, nil, 0
  apply()
  local function part(bank, index) return base .. "_fights_" .. bank .. "_" .. index .. ".lua" end
  paths.store = { read = function(bank, index) return read(part(bank, index)) end,
    write = function(bank, index, data) mq.pickle(part(bank, index), data) end }
  local warning = history.restore(F, read(paths.fights), paths.store)
  if warning then save_error = warning say(warning) end
  saved_count = #F.history
  sessions, cached = {}, {}
  rev, epoch = rev + 1, tostring(now) .. "/" .. tostring(rev)
end

local function set(key, value)
  value = setting(key, value)
  if value == nil then return false end
  if value == S[key] then return true end
  if key == "who" or key == "merge_pets" then finish() end
  S[key] = value
  apply()
  settings_dirty = mq.gettime()
  if key == "history" then history_dirty = settings_dirty end
  rev = rev + 1
  return true
end

-- A focus is deliberately a zone-local name. Chat identifies neither a spawn id nor an incarnation.
local function focus(on)
  local name
  if on then
    local p = hs.player()
    local s = p and (p.target_id or 0) > 0 and hs.spawn and hs.spawn(p.target_id)
    if not s or s.corpse or not s.npc or s.mercenary or (s.owner or 0) > 0 then
      return feedback(false, "Target a live NPC first.")
    end
    name = parse.display_name(s.name)
    if name == "" then return feedback(false, "Target has no combat name.") end
  end
  if name ~= ctx.target then finish() end
  ctx.target = name
  return feedback(true, name and ("Tracking " .. name .. " only.") or "Tracking all NPCs.")
end

-- ---------------------------------------------------------------- what the windows see

local function reset_rates()
  rates.reset(R, mq.gettime(), os.time())
  rev = rev + 1
end

local function rates_view()
  local r = rates.summary(R, mq.gettime())
  r.since = os.date("%H:%M", r.wall)
  return r
end

local function ago(wall)
  if not wall then return "" end
  local d = os.time() - wall
  if d < 60 then return "just now" end
  if d < 3600 then return math.floor(d / 60) .. "m ago" end
  if d < 86400 then return math.floor(d / 3600) .. "h ago" end
  return math.floor(d / 86400) .. "d ago"
end

local function title(f)
  if f.saved_label then return f.saved_label, 0 end
  if f.id == 0 then return "History", 0 end
  if f.id == -1 then return "This login", 0 end
  if f.name then return f.name, f.extra or 0 end
  return fights.title(f)
end

local function head(f)
  local name, extra = title(f)
  local dur = f.duration or fights.duration(f)
  local mine = f.actors[roster.me]
  return {
    id = f.id, name = name, extra = extra, live = f == F.current, duration = dur, total = f.total, taken = f.taken,
    start_ms = f.login and f.start, last_ms = f.login and f.last,
    scope = f.scope or "legacy", target = f.target, login = f.login == true, offset = f.offset or 0,
    graph_omitted = f.graph_omitted,
    key = review.key(f.id), archived = f.saved_label ~= nil, merge_pets = f.merge_pets,
    has_evidence = f.evidence ~= nil, evidence_partial = f.evidence and f.evidence.partial or false,
    incoming_partial = f.evidence and f.evidence.incoming_partial or false,
    outgoing_partial = f.evidence and f.evidence.outgoing_partial or false,
    late_healing = f.grace_healing or 0, resists_available = f.resists_available == true,
    date = f.wall and os.date("%Y-%m-%d %H:%M", f.wall) or "",
    dps = f.total / dur, kills = f.kills, deaths = #(f.deaths or {}), zone = f.zone or "",
    healing = f.healing, received = f.healing, hps = f.healing and f.healing / dur,
    healing_partial = f.healing_partial, my_taken = mine and mine.taken or 0,
    my_healing = f.healing and (mine and mine.healing or 0),
    my_received = f.healing and (mine and mine.received or 0),
    when = f.wall and os.date("%H:%M", f.wall) or "", ago = ago(f.wall), count = f.count,
    my_damage = mine and mine.damage or 0, my_dps = mine and mine.damage / dur or 0,
  }
end

local function find(id)
  if not id then return nil end
  if id == -2 then return desk and desk.combined end
  if id >= library.BASE then return desk and desk.loaded and desk.loaded.id == id and desk.loaded or nil end
  if id == -1 or id == 0 then
    local cache = sessions[id]
    if not cache or cache.rev ~= F.rev then
      cache = { rev = F.rev, data = fights.session(F, id == -1) }
      sessions[id] = cache
    end
    return cache.data
  end
  return fights.find(F, id)
end

local function compact(f, metric)
  if metric == "damage" and f.evidence and f.evidence.changed then f = evidence.project(f, {}) or f end
  local rows = fights.ranked(f, metric)
  local mine
  for i, row in ipairs(rows) do
    row.rank = i
    if row.name == roster.me then mine = row end
  end
  while #rows > S.rows do table.remove(rows) end
  if S.pin_me and mine and mine.rank > S.rows then rows[S.rows] = mine end
  return rows
end

local function view_fight()
  if S.view == "session" then return find(0) end
  if S.view == "login" then return find(-1) end
  return F.current or F.history[1]
end

local function graph(f, metric)
  -- Every credited heal has one recipient. The two directions share the encounter graph.
  return f[metric == "received" and "heal_timeline" or GRAPHS[metric]] or {}
end

local function spark(f, n)
  local out = {}
  local tl = graph(f, S.metric)
  local last = #tl
  if f == F.current then
    last = math.max(last, math.floor((mq.gettime() - f.start) / 1000) + 1 - (f.offset or 0))
  end
  for i = math.max(1, last - n + 1), last do out[#out + 1] = tl[i] or 0 end
  return out
end

-- Kept 0.1 s: the window asks about ten times a second, as it did when it read the clock itself. A nil answer
-- would draw the window on every refresh, so the answer is always a boolean.
hs.ui_function("visible", function() return (open or details_open or (S.charm_timer and C.active ~= nil)) == true end,
  { keep = 0.1 })
-- The 0.1 s count the window reads the state by. It reads no clock itself, so at rest the window draws only when
-- a kept answer is due.
hs.ui_function("tick", function() return math.floor(mq.gettime() / 100) end, { keep = 0.1 })
hs.ui_function("diagnostics", function() return counters.rows end)
hs.ui_function("library", function()
  if desk then
    return { entries = desk.lib.entries, error = desk.lib.error, loaded = desk.loaded and head(desk.loaded),
      combined = desk.combined and head(desk.combined), members = desk.members }
  end
end)
-- The host refuses an entire answer above 100,000 values. Split very large rankings into
-- synchronous reads from one snapshot. No additional sorting, filtering or rank changes.
local PAGE = 256
local function paged(view, fields)
  if not view then return end
  local result
  for _, k in ipairs(fields) do
    if view[k] and #view[k] > PAGE then
      if not result then
        result = {}
        for key, v in pairs(view) do result[key] = v end
        result.pages, cached.pages = {}, {}
      end
      result[k] = table.move(view[k], 1, PAGE, 1, {})
      result.pages[k], cached.pages[k] = #view[k], view[k]
    end
  end
  return result or view
end
hs.ui_function("more", function(k, first)
  local rows = cached.pages and cached.pages[k]
  if not rows or type(first) ~= "number" or first < 1 or first > #rows or first % 1 ~= 0 then return end
  local last = math.min(first + PAGE - 1, #rows)
  if last == #rows then cached.pages[k] = nil end
  return table.move(rows, first, last, 1, {})
end)
local function list_page(rows)
  if #rows <= 2048 then return rows end
  return paged({ items = rows }, { "items" })
end
hs.ui_function("comparison", function()
  return paged(desk and desk.comparison, { "rows", "abilities", "heals", "received", "taken" })
end)
hs.ui_function("preview", function() return desk and desk.preview end)
hs.ui_function("insights", function(id)
  local f = find(tonumber(id))
  if not f then return nil end
  local e = f.evidence
  return paged({ diagnostics = f.diagnostics, partial = f.diagnostics_partial, title = title(f),
    identities = e and evidence.identities(f), casts = e and e.casts, counts = e and e.counts,
    casts_partial = e and e.casts_partial, links_partial = e and e.partial, late = f.grace_healing,
    editable = f ~= F.current and f.id > 0 and f.id < library.BASE }, { "identities" })
end)
hs.ui_function("charm", function() return charm.summary(C, mq.gettime()) end)
hs.ui_function("support", function(id)
  if id == nil then return support.summary(U) end
  local f = find(tonumber(id))
  if f then return support.summary(U, f) end
end)
hs.ui_function("recaps", function(id) return recap.list(find(tonumber(id) or 0)) end)

hs.ui_function("state", function()
  -- Keep sorting and formatting off unchanged draws. Time affects rates, age and the live sparkline.
  local second = math.floor(mq.gettime() / 1000)
  local old = cached.state
  if old and old.rev == rev and old.list_rev == F.rev and old.second == second and old.charm_rev == C.rev then
    return old
  end
  local f = view_fight()
  local out = {
    open = open, details_open = details_open, rev = rev, list_rev = F.rev, me = roster.me,
    fighting = F.current ~= nil, settings = S, rates = rates_view(), epoch = epoch, second = second,
    settings_request = settings_request, raid_available = roster.raid_available, scope = roster.scope,
    target = ctx.target or "", saved = saved_count, error = save_error, notice = notice,
    metric_request = metric_request, metric_serial = metric_serial,
    version = VERSION, review_rev = desk and desk.rev, review_serial = desk and desk.serial,
    has_comparison = desk and desk.comparison ~= nil,
    review_page = desk and desk.page, review_id = desk and desk.id, library_error = desk and desk.lib.error,
    charm_rev = C.rev, charm = charm.current(C, mq.gettime()),
  }
  if f then
    out.fight = head(f)
    out.rows = compact(f, S.metric)
    if S.secondary ~= "off" and S.secondary ~= S.metric then out.secondary_rows = compact(f, S.secondary) end
    if f.id > 0 then out.spark = spark(f, 40) end
  end
  cached.state = out
  return out
end, { keep = 0.1 })

hs.ui_function("list", function()
  local out = {}
  if F.current then out[1] = head(F.current) end
  for _, f in ipairs(F.history) do out[#out + 1] = head(f) end
  return out
end)

local function projection(f, target, pets)
  if type(target) ~= "string" or target == "" then target = nil end
  if pets ~= "separate" and pets ~= "merged" then pets = nil end
  if not target and not pets and not (f.evidence and f.evidence.changed) then return f end
  local prev = cached.projection
  if prev and prev.original == f and prev.rev == F.rev and prev.target == target and prev.pets == pets then
    return prev.fight, prev.error
  end
  local result, err = evidence.project(f, { target = target, pets = pets })
  cached.projection = { original = f, rev = F.rev, target = target, pets = pets, fight = result, error = err }
  return result, err
end

hs.ui_function("fight", function(id, metric, target, pets)
  local original = find(tonumber(id) or 0)
  if not original then return nil end
  if not GRAPHS[metric] then metric = "damage" end
  if metric ~= "damage" then target, pets = nil, nil end
  local f, err = original
  if metric == "damage" then f, err = projection(original, target, pets) end
  f = f or original
  local out = {
    head = head(f), damage = fights.ranked(f, "damage"), taken = fights.ranked(f, "taken"),
    healing = fights.ranked(f, "healing"), received = fights.ranked(f, "received"),
    mobs = fights.mobs(original), timeline = graph(f, metric), series = {}, markers = {},
    effects = observations.list(original),
  }
  out.head.live, out.head.projection_error = original == F.current, err
  if target or pets or f.projected then
    out.head.all_total, out.head.resists_available = original.total, false
    out.timeline = {}
    if err then out.damage = {} end
  elseif f.id > 0 then
    for _, d in ipairs(f.recaps or {}) do
      out.markers[#out.markers + 1] = { age = d.age, victim = d.victim, fight = d.fight }
    end
    for i = 1, math.min(5, #out[metric]) do
      local a = f.actors[out[metric][i].name]
      out.series[i] = { name = a.name, class = a.class, timeline = a[GRAPHS[metric]] or {} }
    end
  end
  return paged(out, { "damage", "taken", "healing", "received", "mobs", "effects" })
end)

hs.ui_function("series", function(id, metric, name)
  local f = find(tonumber(id))
  local actor = f and f.actors[name]
  if actor and GRAPHS[metric] then
    return { name = name, class = actor.class, timeline = actor[GRAPHS[metric]] or {} }
  end
end)
hs.ui_function("targets", function(id, actor, ability, pets)
  local f = find(tonumber(id))
  if not f then return {} end
  return list_page(evidence.targets(f, actor, ability, pets) or {})
end)
hs.ui_function("attackers", function(id, victim)
  local f = find(tonumber(id))
  return list_page(f and evidence.attackers(f, victim) or {})
end)
hs.ui_function("tanks", function(id)
  local f = find(tonumber(id))
  local rows = f and evidence.victims(f) or {}
  for _, r in ipairs(rows) do r.peak = r.spike end
  return list_page(rows)
end)
hs.ui_function("mob_attacks", function(id, name, victim)
  local f = find(tonumber(id) or 0)
  if not f or type(name) ~= "string" then return { rows = {}, results = {} } end
  local rows, results = fights.mob_attacks(f, name, victim)
  return paged({ rows = rows, results = results }, { "rows" })
end)

for _, method in ipairs({ "heal_spells", "heal_targets" }) do
  hs.ui_function(method, function(id, name, by, partner)
    local f = find(tonumber(id) or 0)
    if not f or type(name) ~= "string" or (by ~= "healing" and by ~= "received") then return {} end
    return list_page(fights[method](f, name, by, partner) or {})
  end)
end

hs.ui_function("abilities", function(id, name, target, pets)
  local f = find(tonumber(id) or 0)
  if not f or type(name) ~= "string" then return {} end
  local selected = projection(f, target, pets)
  return list_page(selected and fights.abilities(selected, name) or {})
end)

-- ---------------------------------------------------------------- actions shared by the windows and /dps

-- Never deserialize a saved pull in the UI callback. A queued request belongs to just this character.
local function enqueue(kind, data)
  if not paths or type(data) ~= "table" then return false end
  if pending then return feedback(false, "Still processing the previous request.") end
  if kind == "preview" then desk.preview, desk.rev = nil, desk.rev + 1 end
  pending = { kind = kind, data = data, paths = paths }
  return true
end

hs.ui_function("review", enqueue)

local function output()
  if not pending then return end
  local job = pending
  pending = nil
  if paths ~= job.paths then return end
  local serial = desk.serial
  local ok, result, message = pcall(review.run, desk, job, F, hs, mq, find, head)
  if not ok then return feedback(false, "Could not create report or review fight (" .. tostring(result) .. ")") end
  if result and job.kind == "owner" then history_dirty = 0 end
  if serial ~= desk.serial then details_open = true end
  if message then return feedback(result, message) end
  rev = rev + 1
end

local function command(what, arg, index, victim, fight, age)
  if what == "close" then open = false
  elseif what == "details" then details_open = not details_open
  elseif what == "close_details" then details_open = false
  elseif what == "settings" then
    details_open = true
    settings_request = settings_request + 1
  elseif what == "end" then
    if not finish() then return feedback(false, "No fight going on.") end
  elseif what == "clear" then
    fights.clear(F)
    if desk then
      desk.combined, desk.comparison, desk.members, desk.preview = nil, nil, nil, nil
      desk.rev = desk.rev + 1
    end
    charm.clear(C)
    U = support.new()
    history_dirty = 0
  elseif what == "recap" then
    local f = find(tonumber(arg) or 0)
    local death = recap.list(f)[tonumber(index) or 1]
    if not death or (victim and (death.victim ~= victim or death.fight ~= fight or death.age ~= age)) then
      return feedback(false, "Choose a recorded death first.")
    end
    say(report.recap(death))
  elseif what == "reset_rates" then reset_rates()
  elseif what == "delete" then
    if not fights.remove(F, tonumber(arg) or -1) then return false end
    history_dirty = 0
  elseif what == "focus" or what == "unfocus" then
    return focus(what == "focus")
  elseif what == "merge" then
    local id = tonumber(arg)
    if arg == nil and F.history[1] then id = F.history[1].id end
    if arg ~= nil and not id then return feedback(false, "Choose a numeric fight id.") end
    local merged, err = fights.merge(F, id)
    if not merged then return feedback(false, err or "Choose a finished fight with an older neighbor.") end
    history_dirty = 0
    return feedback(true, "Merged fights including the time between them.")
  elseif what == "export" or what == "report" or what == "text" then
    local id = review.id(arg)
    if arg == nil then
      local f = view_fight()
      id = f and f.id
    end
    if not paths or not id then return feedback(false, "Choose a fight first.") end
    local data = type(index) == "table" and index or { metric = S.metric }
    data.id = id
    return enqueue(what, data)
  else return false end
  rev = rev + 1
  return true
end

hs.ui_function("set", set)
hs.ui_function("command", command)
hs.menu("Combat Meter", "/dps show")
hs.menu("Combat Meter details", "/dps details")
hs.menu("Combat Meter saved fights", "/dps library")

mq.bind('/dps', function(a, arg, ...)
  a = (a or ""):lower()
  if a == "" or a == "show" then
    open = not open
    rev = rev + 1
  elseif a == "details" or a == "history" then command("details")
  elseif a == "end" then
    if command("end") then say("fight ended.") end
  elseif a == "clear" then
    command("clear")
    say("Recent fights, charm history and support observations cleared. Saved fights kept.")
  elseif a == "reset" then
    reset_rates()
    say("platinum and AA per hour start again from now.")
  elseif a == "rates" then
    local r = rates_view()
    say(string.format("since %s: %.1f platinum (%.1f looted, %.1f sold; %s/hour), %.2f AA (%s/hour).", r.since,
      r.plat, r.looted, r.sold, r.plat_hour and string.format("%.0f", r.plat_hour) or "-", r.aa,
      r.aa_hour and string.format("%.2f", r.aa_hour) or "-"))
  elseif SCOPES[a] then
    set("who", a)
    say(a == "raid" and "Counting the raid, or your group without a roster." or
        a == "everyone" and "Counting every player." or "Counting you, your group and pets.")
  elseif VIEWS[a] then
    set("view", a)
  elseif a == "save" then
    local id = arg and tonumber(arg) or (not arg and F.history[1] and F.history[1].id)
    if not id then return feedback(false, "Use /dps save [finished fight number] [name].") end
    enqueue("save", { id = id, label = table.concat({ ... }, " ") })
  elseif a == "recall" then
    local serial = type(arg) == "string" and arg:match("^[Ss]?(%d+)$")
    if not serial then return feedback(false, "Use /dps recall S1, or /dps library to browse.") end
    enqueue("recall", { id = "S" .. serial })
  elseif a == "compare" or a == "combine" then
    enqueue(a, { ids = { arg, ... }, metric = S.metric })
  elseif a == "library" or a == "analysis" or a == "reports" then
    if desk then
      local selected = view_fight()
      review.open(desk, a, selected and selected.id)
      details_open, rev = true, rev + 1
    end
  elseif GRAPHS[a] or PAGES[a] then
    if GRAPHS[a] then set("metric", a) end
    metric_request, metric_serial = a, metric_serial + 1
    details_open, rev = true, rev + 1
  elseif a == "recap" then
    local f = view_fight()
    command("recap", arg or (f and f.id))
  elseif a == "settings" or a == "focus" or a == "unfocus" or a == "merge" or a == "export" or a == "report" or a == "text" then
    command(a, arg)
  else
    say("/dps [show | details | settings | end | clear | rates | reset | group | raid | everyone | " ..
        "fight | login | session | focus | unfocus | merge | report | export]")
    say("/dps [damage | healing | received | taken | deaths | recap | charm | effects | support | mobs]")
    say("/dps [library | save [id] [label] | recall S1 | compare S1 2 | combine 1 2 | analysis | reports | text]")
  end
end)

-- ---------------------------------------------------------------- incoming chat and the script tick

-- The player's spawn id, kept by the main loop for the packet hook. Just after a zone-in, packets can arrive before
-- the next tick sets the new id; those few hits keep the chat's verb.
local my_id
-- Name the player's kicks and strikes from OP_Damage when the script may read packets; otherwise skip it.
local K = skills.new()
if type(hs.on_packet) == "function" then
  pcall(hs.on_packet, "zone", "in", skills.OPCODE, function(_, data)
    skills.packet(K, data, my_id, mq.gettime())
  end)
  pcall(hs.on_packet, "zone", "in", skills.DEATH_OPCODE, function(_, data)
    skills.death(K, data, my_id, mq.gettime())
  end)
end

mq.event('dpsmeter', '#*#', function(line)
  if rates.line(R, line) then return end
  if support.line(U, line, F.current) then F.rev = F.rev + 1 end
  local ev, problem = parse.line(line, ctx.classify)
  if not ev then
    if problem then
      capture.record(counters, nil, false, problem)
      if capture.unreadable(F.current, problem) then F.rev = F.rev + 1 end
    end
    return
  end
  local now = mq.gettime()
  if ev.kind == "melee" and ev.src == parse.ME then ev.skill = skills.take(K, ev.ability, ev.amount, now) end
  local ok, reason, direction, paired = fights.event(F, ev, now, ctx)
  charm.event(C, ev, now, ctx, ok, direction)
  capture.record(counters, ev, ok, reason, direction, paired)
end)

while true do
  local now = mq.gettime()
  load_all(now)
  local p = hs.player()
  my_id = p and p.spawn_id
  local z = p and p.zone_id or 0
  if z ~= zone then
    charm.finish(C, now, "zone")
    support.reset(U)
    finish()
    zone, ctx.target = z, nil
    roster:reset()
    rev = rev + 1
  end
  roster:tick(now, p, S.who)
  if ctx.scope ~= roster.scope then
    finish()
    ctx.scope = roster.scope
    rev = rev + 1
  end
  ctx.me, ctx.wall, ctx.zone = roster.me, os.time(), mq.TLO.Zone.Name() or ""
  if now - aa_at > 1000 then
    aa_at = now
    rates.aa_sample(R, mq.TLO.Me.AAPoints(), mq.TLO.Me.PctAAExp())
  end
  charm.tick(C, now, p, ctx)
  mq.doevents()
  fights.cast(F, p, hs, now)
  observations.tick(F, now, p, mq, hs, roster, recap)
  if support.tick(U, now, p, hs, F.current) then F.rev = F.rev + 1 end
  if fights.tick(F, mq.gettime()) and not history_dirty then history_dirty = mq.gettime() + 3000 end
  if notice and now >= notice_until then notice, rev = nil, rev + 1 end
  output()
  save_due(now)
  mq.delay(TICK_MS)
end
