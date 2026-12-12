-- The script owns capture and saved fights. Both Modern windows read the same views and settings.
local mq = require('mq')
local hs = require('hailstone')
local parse = require('lib.parse')
local fights = require('lib.fights')
local rates = require('lib.rates')
local roster = require('lib.roster').new(mq, hs)
local history = require('lib.history')
local report = require('lib.report')
local capture = require('lib.capture')

local TICK_MS = 50
local DEFAULTS = { idle = 6, who = "group", merge_pets = true, history = 40, rows = 6, view = "fight", show_rates = true }
local LIMITS = { idle = { 2, 60 }, history = { 5, 60 }, rows = { 3, 12 } }
local SCOPES = { group = true, raid = true, everyone = true }
local VIEWS = { fight = true, login = true, session = true } -- session is the original saved-history view
local function setting(k, value)
  if DEFAULTS[k] == nil or type(value) ~= type(DEFAULTS[k]) then return nil end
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
local R, counters = rates.new(mq.gettime(), os.time()), capture.new()
local ctx = { classify = function(n) return roster:classify(n) end }
local zone, aa_at = 0, -1e9
local open, details_open, settings_request = true, false, 0
local paths, settings_dirty, history_dirty
local saved_count, save_error, notice, notice_until = 0, nil, nil, 0
local rev, epoch = 1, tostring(mq.gettime())
local sessions, state_cache = {}, nil

local function say(text) hs.chat('[DPS Meter] ' .. text, 15) end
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
  if settings_dirty and (force or now - settings_dirty >= 1500) then
    settings_dirty = nil
    local ok, err = pcall(mq.pickle, paths.settings, S)
    if not ok then say("Could not save settings (" .. tostring(err) .. ")") end
  end
  if history_dirty and (force or now >= history_dirty) then
    history_dirty = nil
    local path = paths.fights
    local n, err = history.save(F, function(data) mq.pickle(path, data) end)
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
    finish()
    save_due(now, true)
    R, counters = rates.new(now, os.time()), capture.new()
    roster:reset()
    zone, aa_at, ctx.target, ctx.scope = 0, -1e9, nil, nil
    settings_request, notice, save_error = 0, nil, nil
  end
  local base = "dpsmeter/" .. clean(server) .. "_" .. clean(char)
  paths = { server = server, char = char, settings = base .. ".lua", fights = base .. "_fights.lua",
    csv = base .. "_report.csv" }
  S, F = settings(read(paths.settings)), fights.new()
  apply()
  history.restore(F, read(paths.fights))
  saved_count = #F.history
  sessions, state_cache = {}, nil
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
    scope = f.scope or "legacy", target = f.target, login = f.login == true, offset = f.offset or 0,
    graph_omitted = f.graph_omitted,
    dps = f.total / dur, kills = f.kills, deaths = #(f.deaths or {}), zone = f.zone or "",
    when = f.wall and os.date("%H:%M", f.wall) or "", ago = ago(f.wall), count = f.count,
    my_damage = mine and mine.damage or 0, my_dps = mine and mine.damage / dur or 0,
  }
end

local function find(id)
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

local function view_fight()
  if S.view == "session" then return find(0) end
  if S.view == "login" then return find(-1) end
  return F.current or F.history[1]
end

local function spark(f, n)
  local out = {}
  local tl = f.timeline or {}
  local last = #tl
  if f == F.current then
    last = math.max(last, math.floor((mq.gettime() - f.start) / 1000) + 1 - (f.offset or 0))
  end
  for i = math.max(1, last - n + 1), last do out[#out + 1] = tl[i] or 0 end
  return out
end

hs.ui_function("visible", function() return open or details_open end)
hs.ui_function("diagnostics", function() return counters.rows end)

hs.ui_function("state", function()
  -- Keep sorting and formatting off unchanged draws. Time affects rates, age and the live sparkline.
  local second = math.floor(mq.gettime() / 1000)
  local old = state_cache
  if old and old.rev == rev and old.list_rev == F.rev and old.second == second then return old end
  local f = view_fight()
  local out = {
    open = open, details_open = details_open, rev = rev, list_rev = F.rev, me = roster.me,
    fighting = F.current ~= nil, settings = S, rates = rates_view(), epoch = epoch, second = second,
    settings_request = settings_request, raid_available = roster.raid_available, scope = roster.scope,
    target = ctx.target or "", saved = saved_count, error = save_error, notice = notice,
  }
  if f then
    out.fight = head(f)
    out.rows = fights.ranked(f)
    while #out.rows > S.rows do table.remove(out.rows) end
    if f.id > 0 then out.spark = spark(f, 40) end
  end
  state_cache = out
  return out
end)

hs.ui_function("list", function()
  local out = {}
  if F.current then out[1] = head(F.current) end
  for _, f in ipairs(F.history) do out[#out + 1] = head(f) end
  return out
end)

hs.ui_function("fight", function(id)
  local f = find(tonumber(id) or 0)
  if not f then return nil end
  local out = {
    head = head(f), damage = fights.ranked(f, "damage"), taken = fights.ranked(f, "taken"),
    mobs = fights.mobs(f), timeline = f.timeline or {}, series = {},
  }
  if f.id > 0 then
    for i = 1, math.min(5, #out.damage) do
      local a = f.actors[out.damage[i].name]
      out.series[i] = { name = a.name, class = a.class, timeline = a.timeline or {} }
    end
  end
  return out
end)

hs.ui_function("abilities", function(id, name)
  local f = find(tonumber(id) or 0)
  if not f or type(name) ~= "string" then return {} end
  return fights.abilities(f, name)
end)

-- ---------------------------------------------------------------- actions shared by the windows and /dps

-- Build large exports in the script loop so they can yield outside the UI callback.
local pending
local function run_report(job)
  local f = find(job.id)
  if not f or f.count == 0 then return false, "No fight to report." end
  if job.csv then return report.export(mq, paths.csv, f, head(f)) end
  return report.show(hs, f, head(f))
end

local function output()
  if not pending then return end
  local job = pending
  pending = nil
  if paths ~= job.paths then return end
  local ok, result, message = pcall(run_report, job)
  if not ok then return feedback(false, "Could not create report (" .. tostring(result) .. ")") end
  return feedback(result, message)
end

local function command(what, arg)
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
    history_dirty = 0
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
  elseif what == "export" or what == "report" then
    local id = tonumber(arg)
    if arg == nil then
      local f = view_fight()
      id = f and f.id
    end
    if not paths or not id then return feedback(false, "Choose a fight first.") end
    if pending then return feedback(false, "A report is already pending.") end
    pending = { csv = what == "export", paths = paths, id = id }
  else return false end
  rev = rev + 1
  return true
end

hs.ui_function("set", set)
hs.ui_function("command", command)
hs.menu("DPS Meter", "/dps show")

mq.bind('/dps', function(a, arg)
  a = (a or ""):lower()
  if a == "" or a == "show" then
    open = not open
    rev = rev + 1
  elseif a == "details" or a == "history" then command("details")
  elseif a == "end" then
    if command("end") then say("fight ended.") end
  elseif a == "clear" then
    command("clear")
    say("fights cleared.")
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
  elseif a == "settings" or a == "focus" or a == "unfocus" or a == "merge" or a == "export" or a == "report" then
    command(a, arg)
  else
    say("/dps [show | details | settings | end | clear | rates | reset | group | raid | everyone | " ..
        "fight | login | session | focus | unfocus | merge | report | export]")
  end
end)

-- ---------------------------------------------------------------- incoming chat and the script tick

mq.event('dpsmeter', '#*#', function(line)
  if rates.line(R, line) then return end
  local ev, problem = parse.line(line)
  if not ev then
    if problem then capture.record(counters, nil, false, problem) end
    return
  end
  local ok, reason, direction, paired = fights.event(F, ev, mq.gettime(), ctx)
  capture.record(counters, ev, ok, reason, direction, paired)
end)

while true do
  local now = mq.gettime()
  load_all(now)
  local p = hs.player()
  local z = p and p.zone_id or 0
  if z ~= zone then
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
  mq.doevents()
  if fights.tick(F, mq.gettime()) and not history_dirty then history_dirty = mq.gettime() + 3000 end
  if notice and now >= notice_until then notice, rev = nil, rev + 1 end
  output()
  save_due(now)
  mq.delay(TICK_MS)
end
