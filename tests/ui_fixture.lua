-- Exercise the actual Modern window with a small mock of the HUD and script bridge.
-- To print script-only warmed callback costs as well, run lua tests/run.lua --bench-ui.
local root = arg[0]:match("^(.*)/tests/run%.lua$") or "."

-- oldScript: a script without a tick (its tick answers nil; the window then counts the clock in 0.1 s steps).
-- oldUi: a client without ui.Clock and ui.RedrawIn (the window then reads ui.GetTime, as it did before them).
local function fixture(oldScript, oldUi, bridge)
  local clock, click, hover, item, x, y, render = 0
  -- time and clock count the clock reads (ui.GetTime makes the window volatile, ui.Clock does not); wake is the
  -- earliest RedrawIn asked for this draw; height is the meter's height this draw; tick counts the tick reads.
  local calls = { time = 0, clock = 0, tick = 0 }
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
    Window = function(_, title, opts, body)
      if opts.shown() then
        seen[title] = true
        local w, h = opts.size(1)
        if title == "DPS Meter" then calls.height = h end
        body(0, 0, w, h, 1)
      end
    end,
    Dialog = function(_, title, opts, body)
      if opts.shown then
        seen[title] = true
        body(0, 0, opts.resizable[1] - 20, opts.resizable[2] - 48, 1)
      end
    end,
  }
  local ui = {
    window = function(_, fn) render = fn end,
    GetTime = function() calls.time = calls.time + 1 return clock end,
    Clock = function() calls.clock = calls.clock + 1 return clock end,
    RedrawIn = function(s) calls.wake = math.min(calls.wake or math.huge, s) end,
    GetWindowPos = function() return 0, 0 end,
    GetMousePos = function() return calls.mouse or 0, 0 end,
    GetCursorScreenPos = function() return x, y end, SetCursorScreenPos = function(a, b) x, y = a, b end,
    IsItemHovered = function() return item == hover end, IsMouseHoveringRect = noop, IsItemActive = noop,
    SetTooltip = function(text) seen.tip = text end, WindowFlags = {},
    BeginChild = function(id, w, h) assert(w > 0 and h > 0, "invalid child size " .. id) end, EndChild = noop,
    DrawRect = noop, DrawRectFilled = noop, DrawRectGradient = noop, DrawCircle = noop, DrawLine = noop,
    DrawCircleFilled = noop, PushClipRect = noop, PopClipRect = noop, Dummy = noop, SetNextItemWidth = noop,
    PushTextWrapPos = noop, PopTextWrapPos = noop, TextColored = noop, Checkbox = noop, SliderInt = noop,
  }
  if oldUi then ui.Clock, ui.RedrawIn = nil, nil end
  local row = { name = "Mage", class = 13, damage = 100, value = 100, pct = 100, dps = 1, max = 100,
    hits = 1, melee_hits = 0, spell_hits = 1, active_dps = 100, participation_dps = 2, crits = 1, spell_crits = 1,
    crit_damage = 100, crit_able_damage = 100 }
  local function head(id, login)
    return { id = id, login = login, name = "Monster", scope = "group", total = 100, dps = 1, duration = 100,
      when = "12:34", ago = "just now", zone = "Arena", taken = 180, my_damage = 100, my_dps = 1, offset = 60,
      healing = 240, my_healing = 240, my_received = 0, my_taken = 0, deaths = 2 }
  end
  local list = { head(3, true), head(2, true), head(1, false) }
  local data = {
    open = false, details_open = false, settings_request = 0, list_rev = 1, epoch = "one", me = "Mage",
    rows = { row }, fight = list[1], scope = "group", target = "", saved = 3,
    settings = { who = "group", view = "fight", rows = 6, history = 40, idle = 8, merge_pets = true,
      metric = "damage", recap_seconds = 15, charm_timer = false },
    rates = { since = "12:00", seconds = 1, plat = 0, loots = 0, aa = 0 },
  }
  local timeline, series = {}, {}
  for i = 1, 900 do timeline[i] = i end
  for i = 1, 5 do series[i] = { name = "Actor" .. i, timeline = timeline } end
  calls.state, calls.fight, calls.diagnostics = 0, 0, 0
  calls.spells, calls.targets, calls.recaps, calls.charm = 0, 0, 0, 0
  local function heal(name)
    return { name = name, value = 240, pct = 100, hps = 2.4, active_hps = 24, hits = 3, avg = 80, max = 110,
      max_ability = "Test heal", crits = 1, hot_ticks = 2, other_amount = 160, hot_amount = 80, crit_amount = 120 }
  end
  data.healing, data.received = { heal("Healer") }, { heal("Tank") }
  data.taken = { { name = "Tank", class = 1, taken = 180, value = 180, dps = 0, pct = 100 } }
  data.deaths = {
    { victim = "Mage", killer = "Goblin", age = 41, fight = 3, seconds = 15, damage = 180, healing = 120, last_heal = 2.5,
      events = {
        { ago = 5, kind = "hp", hp = 70 }, { ago = 4.8, kind = "gain", ability = "Barrier" },
        { ago = 3, kind = "hp", hp = 30 }, { ago = 2.5, kind = "heal", src = "Healer", ability = "Mend", amount = 120 },
        { ago = 1, kind = "fade", ability = "Guard" },
        { ago = 0.2, kind = "hit", src = "Goblin", ability = "Slash", amount = 180 },
      } },
    { victim = "Tank", age = 10, fight = 3, seconds = 15, damage = 10, healing = 0, truncated = true, events = {} },
  }
  data.charmSummary = { count = 1, breaks = 1, average = 20, shortest = 20, longest = 20, uptime = 20, downtime = 5,
    damage = 100, taken = 25, dps = 5,
    history = { { name = "Wolf", spell = "Charm", zone = "Arena", damage = 100, taken = 25, dps = 5,
      downtime = 5, duration = 20, reason = "break" } },
    groups = { { name = "Wolf", spell = "Charm", count = 1, breaks = 1, average = 20, shortest = 20, longest = 20,
      damage = 100, taken = 25, dps = 5, downtime = 5 } } }
  local plugin = {
    visible = function() return data.open or data.details_open or (data.settings.charm_timer and data.charm ~= nil) end,
    state = function() calls.state = calls.state + 1 return data end,
    -- An older script has no tick: the client's call answers nil, as here.
    tick = function()
      calls.tick = calls.tick + 1
      if oldScript then return nil end
      return math.floor(clock * 10)
    end,
    list = function() return { table.unpack(list) } end, -- the real bridge returns a snapshot
    fight = function(id, metric)
      calls.id, calls.fight, calls.metric = id, calls.fight + 1, metric
      local hd = head(id, true)
      hd.graph_omitted = list[1].graph_omitted
      if id == 1 then hd.healing = nil end
      if id == 0 then hd.healing_partial = true end
      return { head = hd, damage = { row }, taken = data.taken, healing = data.healing, received = data.received,
        effects = { { name = "Grasp", kind = "Root", target = "Goblin", seconds = 10, observed = 40, pct = 25 } },
        mobs = { { name = "Goblin", taken = 100, dealt = 180 } }, timeline = hd.graph_omitted and {} or timeline,
        series = series }
    end,
    heal_spells = function(id, name, by, partner)
      calls.partner = partner
      calls.spells, calls.by, calls.name, calls.healId = calls.spells + 1, by, name, id
      return { heal("Test heal") }
    end,
    mob_attacks = function(id, name)
      calls.attacksId, calls.attacksMob = id, name
      return { rows = {
        { name = "Hit", kind = "melee", damage = 150, hits = 3, max = 60, avoided = 5, pct = 150 / 180 * 100,
          avg = 50, avoid_pct = 62.5 },
        { name = "Venom", kind = "dot", damage = 30, hits = 2, max = 15, avoided = 0, pct = 30 / 180 * 100, avg = 15 },
      }, results = { { name = "miss", count = 3 }, { name = "rune", count = 2 } } }
    end,
    heal_targets = function(id, name, by)
      calls.targets, calls.by, calls.name, calls.healId = calls.targets + 1, by, name, id
      return by == "received" and data.healing or data.received
    end,
    recaps = function(id)
      calls.recaps = calls.recaps + 1
      return id == 1 and {} or data.deaths
    end,
    charm = function()
      calls.charm = calls.charm + 1
      data.charmSummary.current = data.charm
      return data.charmSummary
    end,
    support = function(id)
      calls.supportId = id
      return { cures = 2, rez_regains = 1, rez_values = 0, rez_xp = 0, dispel_starts = 3, rez_starts = 1,
        mana_drop = 20, damage_per_mana = id and 5, healing_per_mana = id and 12,
        attempts = { { name = "Dispel", kind = "dispel", count = 3 } } }
    end,
    abilities = function()
      return { { name = "Spells", kind = "spell", damage = 100, dps = 1, hits = 1, avg = 100, max = 100, pct = 100,
        crit_damage = 100, crit_pct = 100, resists = 2 }, { name = "Pyre", kind = "dot", damage = 50, dps = 1, hits = 1, avg = 50,
        max = 50, pct = 50 }, { name = "Kick (any)", kind = "melee", damage = 30, dps = 1, hits = 1, avg = 30, max = 30,
        pct = 30, crit_damage = 0, crit_pct = 0 } }
    end,
    set = function(k, v) data.settings[k] = v end,
    command = function(action, id, index, victim, fight, age)
      calls.action, calls.arg = action, id
      calls.index, calls.victim, calls.fightId, calls.age = index, victim, fight, age
      if action == "details" then data.details_open = not data.details_open end
      if action == "settings" then data.details_open = true end
      return true
    end,
    diagnostics = function()
      calls.diagnostics = calls.diagnostics + 1
      return { { name = "Outside scope", count = 1, damage = 45 } }
    end,
  }
  ui.InputText = function(id, old)
    if calls.inputId and calls.inputId ~= id then return old end
    local v = calls.input or old
    calls.input, calls.inputId = nil, nil
    return v
  end
  local env = setmetatable({
    ui = ui,
    hs = { Plugin = function() return bridge or plugin end, InGame = function() return true end },
  }, { __index = _G })
  env.dofile = function(path)
    if path == "lib/hud.lua" then return hud end
    return assert(loadfile(root .. "/dpsmeter/ui/modern/" .. path, "t", env))()
  end
  assert(loadfile(root .. "/dpsmeter/ui/modern/dpsmeter.lua", "t", env))()
  local function draw(id, over, dt)
    clock, click, hover, seen = clock + (dt or 0.3), id, over, {}
    calls.wake = nil
    render()
    assert(not click, "control unavailable " .. tostring(click))
    return seen
  end
  return data, calls, draw, render, list, head, plugin, ui
end

return fixture
