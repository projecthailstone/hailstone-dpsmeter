-- A passive HUD while fighting. Only opening Details takes the pad's menu focus.
local W = dofile("lib/window.lua")
local T, C = W.T, W.T.C
local P, st, tick
local nav = {}
local function complete(view)
  if not view or not view.pages then return view end
  for k, n in pairs(view.pages) do
    local rows = view[k]
    while #rows < n do
      local part = P.more(k, #rows + 1)
      if not part or #part == 0 then return nil end
      table.move(part, 1, #part, #rows + 1, rows)
    end
  end
  view.pages = nil
  return view.items or view
end
local stats = {
  damage = { name = "Damage", sum = "total", unit = "DPS" },
  healing = { name = "Healing", sum = "healing", unit = "HPS" },
  received = { name = "Received", sum = "healing", unit = "HPS" },
  taken = { name = "Taken", sum = "taken", unit = "DTPS" },
}
local metrics = { "damage", "healing", "received", "taken" }
local classes = { "WAR", "CLR", "PAL", "RNG", "SHD", "DRU", "MNK", "BRD", "ROG", "SHM", "NEC", "WIZ", "MAG", "ENC", "BST", "BER" }
local flags = ui.WindowFlags.NoDecoration | ui.WindowFlags.NoBackground | ui.WindowFlags.NoSavedSettings
  | ui.WindowFlags.NoMove | ui.WindowFlags.NoFocusOnAppearing | ui.WindowFlags.NoInputs | W.NoNav

local function number(n)
  if not n then return "-" end
  if math.abs(n) >= 1000000 then return ("%.2fM"):format(n / 1000000) end
  if math.abs(n) >= 10000 then return ("%.1fk"):format(n / 1000) end
  return ("%.0f"):format(n)
end

local function overlay(metric, rows, index)
  local f, cfg, stat = st.fight, st.settings, stats[metric]
  local px = T.px
  local width = px(366)
  local x = math.max(0, T.W - px(20) - width - index * (width + px(8)))
  local h = px(48 + #rows * 29)
  local y = math.max(0, math.min(px(446), T.H - h - px(24)))
  ui.SetNextWindowPos(x, y, ui.Cond.Always)
  ui.SetNextWindowSize(width, h, ui.Cond.Always)
  if ui.Begin("##combat_meter" .. index, nil, flags) then
    T.resetFonts()
    T.font(19)
    T.panel(x, y, x + width, y + h, 0.86)
    local total = f and f[stat.sum]
    local text = total and (number(total / f.duration) .. " " .. stat.unit) or f and "Unavailable" or "Waiting for combat"
    T.textIn(x + px(12), y, x + width - px(12), y + px(38), stat.name, C.text, 0)
    T.textIn(x + px(12), y, x + width - px(12), y + px(38), text, C.accent, 1)
    T.unfont()
    T.font(cfg.meter_font == "normal" and 21 or cfg.meter_font == "tiny" and 16 or 18)
    local top = math.max(1, rows[1] and rows[1].value or 0)
    for i, r in ipairs(rows) do
      local rank, name = r.rank or i, r.name
      if cfg.meter_names == "masked" then name = "Player " .. rank
      elseif cfg.meter_names == "class" then name = classes[r.class] or "Unknown" end
      if r.name == st.me then name = "You" end
      local yy = y + px(38 + (i - 1) * 29)
      local values = cfg.meter_rate ~= false and number(r.value / f.duration) or ""
      if cfg.meter_amount ~= false then values = values .. "   " .. number(r.value) end
      if cfg.meter_share ~= false then values = values .. "   " .. number(r.pct) .. "%" end
      T.bar(x + px(8), yy, x + width - px(8), yy + px(26), r.value / top, T.classColor(r.class) or C.accent,
        T.fit(rank .. "   " .. name, width - px(42) - ui.CalcTextSize(values)), values, 0.86)
    end
    T.unfont()
  end
  ui.End()
end

local function page(key, id)
  nav.page, nav.id = key, id or nav.id
  nav.rows, nav.list = nil, { focusNext = 1 }
end

local function set(k, v)
  P.set(k, v)
  nav.rows, tick = nil, nil
end

local function request(kind, data)
  if P.review(kind, data) then
    nav.rows, tick = nil, nil
    return true
  end
end

local function reportData()
  local opts = { id = nav.id, metric = st.settings.metric, anonymous = nav.anon, detailed = nav.detail, top = nav.top or 6 }
  if opts.metric == "taken" then opts.victim = nav.actor else opts.actor = nav.actor end
  return opts
end

local function preview()
  if request("preview", reportData()) then
    nav.waitRev = st.review_rev
    page("reports")
  end
end

local function row(rows, title, value, action, key, color)
  rows[#rows + 1] = { title = title, value = value, action = action, key = key, color = color }
end

local function selectMetric(rows)
  local current = st.settings.metric
  row(rows, "Metric", stats[current].name .. "   ·   change", function()
    for i, by in ipairs(metrics) do
      if by == current then set("metric", metrics[i % #metrics + 1]) break end
    end
    nav.actor = nil
  end)
end

local function fightKey(id)
  if not id then return "" end
  return (id >= 1000000000 and "S" .. (id - 1000000000) or "#" .. id) .. "   "
end

local function library(rows)
  local list, lib = P.list() or {}, P.library() or {}
  if nav.first then
    row(rows, "Comparing to " .. nav.first.label, "Clear first choice", function() nav.first = nil page("library") end)
  end
  local function fight(f, saved)
    local label = fightKey(f.id) .. (saved and f.label or f.name)
    if f.live then label = label .. "   ·   Live" end
    local value = (f.date or f.when or "") .. "   ·   " .. number(f.duration) .. "s"
    row(rows, label, value, function()
      nav.chosen = { id = f.id, label = label, saved = saved, live = f.live }
      page("actions")
    end, "pull" .. f.id, saved and C.accent or C.text)
  end
  for _, f in ipairs(lib.entries or {}) do fight(f, true) end
  for _, f in ipairs(list) do fight(f, false) end
  if lib.error then row(rows, lib.error, "", nil, nil, C.bad) end
  if #rows == 0 then row(rows, "No recent or saved fights yet") end
end

local function actions(rows)
  local f = nav.chosen
  row(rows, "Inspect", f.label, function()
    nav.actor = nil
    if f.saved then request("recall", { id = f.id }) else page("fight", f.id) end
  end)
  if f.live then return end
  if not f.saved then row(rows, "Save a copy", "Keep beyond recent history", function()
    request("save", { id = f.id, label = "" })
    page("library")
  end) end
  row(rows, "Use as first fight", f.label, function()
    nav.first = f
    page("library")
  end)
  if nav.first and nav.first.id ~= f.id then
    for _, kind in ipairs({ "compare", "combine" }) do
      row(rows, kind == "compare" and "Compare against first" or "Combine without gaps", nav.first.label, function()
        request(kind, { ids = { nav.first.id, f.id }, metric = st.settings.metric, anonymous = nav.anon })
      end)
    end
  end
end

local function comparison(rows)
  local cmp = complete(P.comparison())
  if not cmp then row(rows, "Select two finished fights in Saved and recent") return end
  row(rows, "A   " .. fightKey(cmp.a.id) .. cmp.a.name, ("%.1fs   ·   %.1f DPS"):format(cmp.a.duration, cmp.a.dps))
  row(rows, "B   " .. fightKey(cmp.b.id) .. cmp.b.name, ("%.1fs   ·   %.1f DPS"):format(cmp.b.duration, cmp.b.dps))
  row(rows, "Local comparison report", "B minus A", function() request("compare_report", {}) end)
  row(rows, "Save comparison text", "Local file", function() request("compare_text", {}) end)
  row(rows, "Save comparison CSV", "Local file", function() request("compare_csv", {}) end)
  for _, warning in ipairs(cmp.warnings or {}) do row(rows, warning, "", nil, nil, C.bad) end
  local function deltas(list)
    for _, r in ipairs(list) do
      local delta = r.delta or {}
      local dmg = delta.dps and ("%+.1f DPS"):format(delta.dps) or ""
      local heal = delta.hps and ("%+.1f HPS"):format(delta.hps) or ""
      local taken = delta.dtps and ("%+.1f DTPS"):format(delta.dtps) or ""
      local value = r.status == "both" and (dmg .. "   " .. heal .. "   " .. taken) or r.status
      row(rows, r.label or r.name, value)
    end
  end
  deltas(cmp.rows)
  if cmp.actor_label then
    row(rows, cmp.actor_label .. "   ·   Ability changes", "", nil, nil, C.accent)
    deltas(cmp.abilities)
    deltas(cmp.heals)
    if cmp.received and #cmp.received > 0 then row(rows, "Healing received") deltas(cmp.received) end
    if cmp.taken and #cmp.taken > 0 then row(rows, "Damage taken") deltas(cmp.taken) end
  end
end

local function reports(rows)
  if not nav.id then row(rows, "Choose a fight first") return end
  row(rows, "Update preview", stats[st.settings.metric].name, preview)
  row(rows, "Anonymous names", nav.anon and "On" or "Off", function() nav.anon = not nav.anon preview() end)
  row(rows, "Detailed report", nav.detail and "On" or "Off", function() nav.detail = not nav.detail preview() end)
  row(rows, "Players", nav.actor and (nav.anon and "Selected player" or nav.actor) or (nav.top == 0 and "All" or "Top 6"), function()
    nav.actor, nav.top = nil, nav.top == 0 and 6 or 0
    preview()
  end)
  local p = nav.waitRev ~= st.review_rev and P.preview()
  if not p or (p.anonymous == true) ~= (nav.anon == true) then return end
  for _, kind in ipairs({ "report", "text", "export" }) do
    local label = kind == "report" and "Local chat" or kind == "text" and "Save text" or "Save CSV"
    row(rows, label, "Local only", function() request(kind, reportData()) end)
  end
  row(rows, p.title, "", nil, nil, C.accent)
  for _, line in ipairs(p.lines) do row(rows, line) end
end

local function fightRows(rows)
  local by = st.settings.metric
  local f = nav.id and complete(P.fight(nav.id, by))
  if not f then row(rows, "Fight no longer retained") return end
  local h = f.head
  row(rows, h.name, h.scope .. "   ·   " .. number(h.duration) .. "s")
  selectMetric(rows)
  row(rows, "Report preview", "This selection", function() nav.actor = nil preview() end)
  row(rows, "Death recaps", tostring(h.deaths), function() page("deaths") end)
  row(rows, "Mobs", "Taken and dealt", function() page("mobs") end)
  row(rows, "Effects", "Observed coverage", function() page("effects") end)
  row(rows, "Support", "Notices and cast starts", function() page("support") end)
  if (by == "healing" or by == "received") and h.healing == nil then row(rows, "Healing unavailable") return end
  for i, r in ipairs(f[by]) do
    row(rows, i .. "   " .. r.name, ("%s %s    %s    %.1f%%"):format(number(r.value / h.duration),
      stats[by].unit, number(r.value), r.pct), function() nav.actor = r.name page("actor") end,
      "player" .. r.name, T.classColor(r.class))
  end
end

local function actorRows(rows)
  local by = st.settings.metric
  row(rows, nav.actor, "Report preview", preview)
  if by == "taken" then
    local list = complete(P.attackers(nav.id, nav.actor)) or {}
    if #list == 0 then row(rows, "No individual attacker records available") end
    for _, r in ipairs(list) do row(rows, r.name, number(r.dealt) .. " damage") end
  else
    local list = complete(by == "damage" and P.abilities(nav.id, nav.actor) or P.heal_spells(nav.id, nav.actor, by))
    for _, r in ipairs(list or {}) do
      row(rows, r.name, ("%s   ·   %d hits   ·   %s max"):format(number(r.damage or r.value), r.hits, number(r.max)))
    end
  end
end

local function analysis(rows)
  local data = nav.id and complete(P.insights(nav.id))
  if not data then row(rows, "Choose a fight first") return end
  for _, r in ipairs(data.diagnostics or {}) do
    row(rows, r.name, r.count .. " events   ·   " .. number(r.damage))
  end
  for _, r in ipairs(data.casts or {}) do row(rows, r.name, ("Cast started at %.1fs"):format(r.age)) end
  if #rows == 0 then row(rows, "No capture details recorded") end
end

local function deaths(rows)
  for i, d in ipairs(P.recaps(nav.id) or {}) do
    row(rows, d.victim .. "   ·   " .. (d.killer or "Unknown killer"), ("%.1fs   ·   Local recap"):format(d.age),
      function() P.command("recap", nav.id, i, d.victim, d.fight, d.age) end)
  end
  if #rows == 0 then row(rows, "No deaths recorded") end
end

local function observations(rows)
  if nav.page == "charm" then
    local data = P.charm() or {}
    local current = data.current
    if current then
      row(rows, current.name .. "   ·   " .. current.spell, current.remaining
        and number(current.remaining) .. "s remaining" or "Time left unknown")
    end
    for _, r in ipairs(data.history or {}) do
      row(rows, r.name .. "   ·   " .. r.spell, number(r.duration) .. "s   ·   " .. r.reason)
    end
  elseif nav.page == "support" then
    local data = P.support(nav.id)
    if data then
      row(rows, "Cure notices", number(data.cures))
      for _, r in ipairs(data.attempts or {}) do row(rows, r.name, r.count .. " cast starts") end
    end
  elseif nav.id then
    local f = complete(P.fight(nav.id, "damage"))
    if f and nav.page == "effects" then
      for _, r in ipairs(f.effects) do
        row(rows, r.target .. "   ·   " .. r.name, number(r.seconds) .. "s of " .. number(r.observed) .. "s observed")
      end
    elseif f then
      for _, r in ipairs(f.mobs) do
        row(rows, r.name, number(r.taken) .. " taken   ·   " .. number(r.dealt) .. " dealt")
      end
    end
  end
  if #rows == 0 then row(rows, "No observations available") end
end

local function settings(rows)
  selectMetric(rows)
  local cfg = st.settings
  row(rows, "Capture", cfg.who, function()
    set("who", cfg.who == "group" and "raid" or cfg.who == "raid" and "everyone" or "group")
  end)
  row(rows, "Always show me", cfg.pin_me and "On" or "Off", function() set("pin_me", not cfg.pin_me) end)
  row(rows, "Mask compact names", cfg.meter_names, function()
    set("meter_names", cfg.meter_names == "name" and "masked" or cfg.meter_names == "masked" and "class" or "name")
  end)
  row(rows, "Second meter", cfg.secondary, function()
    local nextMetric = { off = "damage", damage = "healing", healing = "received", received = "taken", taken = "off" }
    local key = nextMetric[cfg.secondary]
    if key == cfg.metric then key = nextMetric[key] end
    set("secondary", key)
  end)
  row(rows, "Version", st.version)
end

local function home(rows)
  row(rows, "Saved and recent", "Inspect, save or compare", function() page("library") end)
  selectMetric(rows)
  if st.fight then
    row(rows, "Meter selection", st.fight.name, function() page("fight", st.fight.id) end)
    row(rows, "Report preview", stats[st.settings.metric].name, function()
      nav.id, nav.actor = st.fight.id, nil
      preview()
    end)
    row(rows, "Capture and casts", st.fight.name, function() page("analysis", st.fight.id) end)
  end
  row(rows, "Settings", "", function() page("settings") end)
  row(rows, "Charm", "Current and recent pets", function() page("charm") end)
end

local pages = { home = home, library = library, actions = actions, compare = comparison, reports = reports,
  fight = fightRows, actor = actorRows, settings = settings, analysis = analysis, deaths = deaths,
  charm = observations, mobs = observations, effects = observations, support = observations }
local back = { actions = "library", actor = "fight", fight = "library", deaths = "fight", compare = "library",
  effects = "fight", mobs = "fight", support = "fight" }
local hints = { { "a", "Select" }, { "x", "Fights" }, { "y", "Home" }, { "b", "Back" } }

local function details()
  local title = "Combat Meter   /   " .. nav.page
  if W.begin("Combat Meter", { title = title, w = 1200, h = 810, hints = hints, subtitle = "Local combat records" }) then
    local x, _, _, y1, width, h = W.area()
    if not nav.rows or nav.rev ~= st.rev or nav.listRev ~= st.list_rev or nav.review ~= st.review_rev
        or nav.page == "charm" and nav.second ~= st.second then
      nav.rows, nav.rev, nav.listRev, nav.review = {}, st.rev, st.list_rev, st.review_rev
      nav.second = st.second
      pages[nav.page](nav.rows)
    end
    local rows = nav.rows
    local visible = math.max(1, math.floor((h - T.px(40)) / T.px(56)))
    W.list("CombatMeter." .. nav.page, nav.list, #rows, visible, 46, width, function(i, x0, y0, x1, bottom)
      local r = rows[i]
      local endTitle = r.value and r.value ~= "" and (x0 + (x1 - x0) * 0.52) or x1
      local pad = T.px(14)
      T.textIn(x0 + pad, y0, endTitle - pad, bottom, T.fit(r.title, endTitle - x0 - pad * 2), r.color or C.text, 0)
      if r.value and r.value ~= "" then T.textIn(endTitle, y0, x1 - pad, bottom, r.value, C.accent, 1) end
    end, function(i) if rows[i].action then rows[i].action() end end, function(i) return rows[i].key or tostring(i) end)
    if W.pressed("x") then page("library") elseif W.pressed("y") then page("home") end
    if st.notice then T.draw(x, y1 - T.px(32), T.fit(st.notice, width), C.dim) end
  end
  if W.finish() then
    if nav.page == "home" then P.command("close_details")
    else page(back[nav.page] or "home") end
  end
end

ui.window("DPS Meter", function()
  if not hs.InGame() then P, st, tick = nil, nil, nil return end
  P = P or hs.Plugin("dpsmeter")
  if not P or not P.visible() then tick = nil return end
  local t = P.tick()
  if not st or not t or t ~= tick then
    st, tick = P.state(), t
    if not st then return end
    if nav.epoch ~= st.epoch then
      nav = { epoch = st.epoch }
      page("home")
    end
    if (st.review_serial or 0) ~= (nav.serial or 0) then
      nav.serial, nav.actor = st.review_serial, nil
      page(pages[st.review_page] and st.review_page or "library", st.review_id)
      if nav.page == "reports" then preview() end
    elseif (st.settings_request or 0) ~= (nav.settings or 0) then
      nav.settings = st.settings_request
      page("settings")
    elseif (st.metric_serial or 0) ~= (nav.metric or 0) then
      nav.metric, nav.actor = st.metric_serial, nil
      local by = st.metric_request
      nav.id = by == "deaths" and 0 or st.fight and st.fight.id
      page(pages[by] and by or "fight")
    end
  end
  if st.open then
    T.frame()
    overlay(st.settings.metric, st.rows or {}, 0)
    if st.secondary_rows then overlay(st.settings.secondary, st.secondary_rows, 1) end
  end
  if st.details_open then details() end
end)
