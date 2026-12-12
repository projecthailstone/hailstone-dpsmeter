-- Exercise the actual Modern window with a small mock of the HUD and script bridge.
-- To print script-only warmed callback costs as well, run lua tests/run.lua --bench-ui.
local root = arg[0]:match("^(.*)/tests/run%.lua$") or "."

local function fixture()
  local clock, click, hover, item, x, y, render = 0
  local seen, color = {}, { 1, 1, 1, 1 }
  local function noop() end
  local function hit(id, x0, y0, x1, y1)
    assert(x1 > x0 and y1 > y0, "invalid hit area " .. id)
    seen[id], item = true, id
    if click == id then click = nil return true end
  end
  local function measure(text) return #text * 6, 14 end
  local theme = {
    color = setmetatable({}, { __index = function() return color end }), font = {},
    TextSize = measure, Thousands = tostring, Hit = hit,
    Text = function(_, _, text) seen[text] = true return measure(text) end,
    Fit = function(text, width) assert(width > 0, "negative space for " .. text) return text end,
    Button = function(id, x0, y0, x1, y1, _, label, opts)
      seen[label] = true
      return hit(id, x0, y0, x1, y1) and (not opts or opts.enabled ~= false)
    end,
  }
  local hud = {
    T = theme,
    Window = function(_, _, opts, body)
      if opts.shown() then
        local w, h = opts.size(1)
        body(0, 0, w, h, 1)
      end
    end,
    Dialog = function(_, _, opts, body)
      if opts.shown then body(0, 0, opts.resizable[1] - 20, opts.resizable[2] - 48, 1) end
    end,
  }
  local ui = {
    window = function(_, fn) render = fn end,
    GetTime = function() return clock end, GetWindowPos = function() return 0, 0 end,
    GetCursorScreenPos = function() return x, y end, SetCursorScreenPos = function(a, b) x, y = a, b end,
    IsItemHovered = function() return item == hover end, IsMouseHoveringRect = noop, IsItemActive = noop,
    SetTooltip = function(text) seen.tip = text end, WindowFlags = {},
    BeginChild = function(id, w, h) assert(w > 0 and h > 0, "invalid child size " .. id) end, EndChild = noop,
    DrawRect = noop, DrawRectFilled = noop, DrawRectGradient = noop, DrawCircle = noop, DrawLine = noop,
    DrawCircleFilled = noop, PushClipRect = noop, PopClipRect = noop, Dummy = noop, SetNextItemWidth = noop,
    PushTextWrapPos = noop, PopTextWrapPos = noop, TextColored = noop, Checkbox = noop, SliderInt = noop,
  }
  local row = { name = "Mage", class = 13, damage = 100, value = 100, pct = 100, dps = 1, max = 100,
    hits = 1, melee_hits = 0, spell_hits = 1, active_dps = 100, participation_dps = 2, crits = 1, spell_crits = 1 }
  local function head(id, login)
    return { id = id, login = login, name = "Monster", scope = "group", total = 100, dps = 1, duration = 100,
      when = "12:34", ago = "just now", zone = "Arena", taken = 0, my_damage = 100, my_dps = 1, offset = 60 }
  end
  local list = { head(3, true), head(2, true), head(1, false) }
  local data = {
    open = false, details_open = false, settings_request = 0, list_rev = 1, epoch = "one", me = "Mage",
    rows = { row }, fight = list[1], scope = "group", target = "", saved = 3,
    settings = { who = "group", view = "fight", rows = 6, history = 40, idle = 8, merge_pets = true },
    rates = { since = "12:00", seconds = 1, plat = 0, loots = 0, aa = 0 },
  }
  local timeline, series = {}, {}
  for i = 1, 900 do timeline[i] = i end
  for i = 1, 5 do series[i] = { name = "Actor" .. i, timeline = timeline } end
  local calls = { state = 0, fight = 0, diagnostics = 0 }
  local plugin = {
    visible = function() return data.open or data.details_open end,
    state = function() calls.state = calls.state + 1 return data end,
    list = function() return list end,
    fight = function(id)
      calls.id, calls.fight = id, calls.fight + 1
      local hd = head(id, true)
      hd.graph_omitted = list[1].graph_omitted
      return { head = hd, damage = { row }, taken = {}, mobs = {}, timeline = hd.graph_omitted and {} or timeline,
        series = series }
    end,
    abilities = function()
      return { { name = "Spells", kind = "spell", damage = 100, dps = 1, hits = 1, avg = 100, max = 100, pct = 100 } }
    end,
    set = function(k, v) data.settings[k] = v end,
    command = function(action, id)
      calls.action, calls.arg = action, id
      if action == "details" then data.details_open = not data.details_open end
      if action == "settings" then data.details_open = true end
      return true
    end,
    diagnostics = function()
      calls.diagnostics = calls.diagnostics + 1
      return { { name = "Outside scope", count = 1, damage = 45 } }
    end,
  }
  local env = setmetatable({
    ui = ui, dofile = function() return hud end,
    eq = { Plugin = function() return plugin end, InGame = function() return true end },
  }, { __index = _G })
  assert(loadfile(root .. "/dpsmeter/ui/modern/dpsmeter.lua", "t", env))()
  local function draw(id, over)
    clock, click, hover, seen = clock + 0.3, id, over, {}
    render()
    assert(not click, "control unavailable " .. tostring(click))
    return seen
  end
  return data, calls, draw, render
end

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

case("Modern meter and Details use the selected range, actor and fight", function()
  local st, calls, draw, render = fixture()
  st.open, st.details_open = true, true
  local page = draw(nil, "##dpsdoner1")
  check(page["Unknown direct / proc"] and page["DPS FROM 1:00"], "unknown spell and graph offset")
  check(page.tip and page.tip:find("1 spell crit") and not page.tip:find("100.0%%"), "no false melee accuracy")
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
end)

if arg[1] == "--bench-ui" then
  local st, _, draw, render = fixture()
  local function bench(name)
    draw()
    for _ = 1, 30 do render() end
    collectgarbage("collect")
    collectgarbage("stop")
    local kb, start = collectgarbage("count"), os.clock()
    for _ = 1, 500 do render() end
    local us = (os.clock() - start) * 2000
    local alloc = (collectgarbage("count") - kb) / 500
    collectgarbage("restart")
    print(string.format("Modern %s (mocked host, static snapshot): %.2f KiB/draw, %.1f us/draw", name, alloc, us))
  end
  bench("hidden")
  st.open = true
  bench("compact")
  st.open, st.details_open = false, true
  bench("details, 900 s and 5 series")
end
