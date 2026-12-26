-- Browsing a pull never changes capture. The script loads large snapshots and prepares exports
-- between event batches. Only the selected comparison or preview crosses the UI bridge.
local pages = {}
local BASE = 1000000000

-- Read the remainder of very large sessions before drawing the first table.
function pages.complete(p, view)
  if not view or not view.pages then return view end
  for k, n in pairs(view.pages) do
    local rows = view[k]
    while #rows < n do
      local part = p.more(k, #rows + 1)
      if not part or #part == 0 then return nil end
      table.move(part, 1, #part, #rows + 1, rows)
    end
  end
  view.pages = nil
  return view.items or view
end

local function key(id)
  if id == 0 then return "History" end
  if id == -1 then return "Login" end
  if id == -2 then return "Selection" end
  return id >= BASE and ("S" .. (id - BASE)) or ("#" .. id)
end

function pages.options(sel, metric, filter, prefs)
  prefs = prefs or {}
  local opts = { id = sel.fight, metric = metric, top = prefs.top or 0,
    anonymous = prefs.anonymous, detailed = prefs.detailed, class = prefs.class }
  if metric == "damage" then opts.target, opts.pets = sel.target, sel.pets end
  if filter then
    if metric == "taken" then
      if not sel.allVictims then opts.victim = sel.actor end
      opts.attacker = sel.mob
    else
      opts.actor = sel.actor
      if metric == "damage" then opts.ability = sel.ability else opts.partner = sel.healOther end
    end
  end
  return opts
end

local function library(v)
  local a, data, sel = v.a, v.cache.library or {}, v.sel
  local list = data.entries or {}
  v.label(0, "Fight library   ·   " .. #list .. " saved", v.C.text, true)
  if data.error then v.label(30, data.error, v.C.gold) return end
  local rows, available = {}, {}
  local function add(f)
    if f.live then return end
    available[f.id] = f
    if a.saved and f.id < BASE then return end
    if a.search == "" or table.concat({ key(f.id), f.label or "", f.name or "", f.zone or "", f.date or "", f.scope or "" },
        " "):lower():find(a.search:lower(), 1, true) then rows[#rows + 1] = f end
  end
  if v.button("all", 0, 34, 108, "All finished", not a.saved) then a.saved = false end
  if v.button("saved", 114, 34, 112, "Saved only", a.saved) then
    a.saved = true
    for i = #a.ids, 1, -1 do if a.ids[i] < BASE then table.remove(a.ids, i) end end
    a.name, a.forget = "", nil
  end
  a.search = v.input("find", 236, 34, v.w - 236, a.search)
  for _, f in ipairs(list) do add(f) end
  for _, f in ipairs(v.cache.list) do add(f) end
  for i = #a.ids, 1, -1 do if not available[a.ids[i]] then table.remove(a.ids, i) end end
  local function position(id)
    for i, k in ipairs(a.ids) do if k == id then return i end end
  end
  local function pick(r)
    local i = position(r.id)
    if i then table.remove(a.ids, i)
    elseif #a.ids < 12 then a.ids[#a.ids + 1] = r.id end
    a.name, a.forget = "", nil
  end
  v.table("library", 92, v.h - 198, rows, {
    { "Pick", 44, nil, function(r) return position(r.id) or "-", v.C.accent end },
    { "ID", 53, nil, function(r) return key(r.id) end },
    { "Encounter", 0, nil, function(r) return r.label or r.name, r.label and v.C.gold or v.C.text end },
    { "Date", 129, nil, function(r) return r.date or r.when end },
    { "Scope", 74, nil, function(r) return r.scope end },
    { "Time", 54, "right", function(r) return v.clock(r.duration) end },
    { "DPS", 65, "right", function(r) return v.fmt(r.total / math.max(1, r.duration)) end },
  }, { onClick = pick, selected = function(r) return position(r.id) end,
    empty = "No matching fights", tip = function(r)
      return (r.label or r.name) .. "  ·  " .. r.name .. "\n" .. (r.zone or "") ..
        "  " .. (r.date or "") .. (r.graph_omitted and "\nGraph unavailable" or "") ..
        (r.evidence_omitted and "\nLimited breakdown" or "")
    end })
  -- The table can change the selection in this draw, including removing the last row.
  local y, n = v.h - 94, #a.ids
  if v.button("unpick", 302, y, 100, "Clear picks", false, n > 0) then
    a.ids, a.name, a.forget, n = {}, "", nil, 0
  end
  local chosen, secs = {}, 0
  for i, selected in ipairs(a.ids) do
    chosen[i], secs = key(selected), secs + available[selected].duration
  end
  local summary = "Search by name, date or zone. Select one fight to inspect or two to compare."
  if n == 1 then
    local f = available[a.ids[1]]
    summary = chosen[1] .. "   ·   " .. (f.label or f.name) .. "   ·   Pick another fight to compare"
  elseif n == 2 then
    summary = "A   " .. chosen[1] .. "     B   " .. chosen[2] .. "   ·   Compare B minus A   ·   Combine " ..
      v.clock(secs) .. " without gaps"
  elseif n > 2 then
    summary = table.concat(chosen, " + ") .. "   ·   " .. v.clock(secs) .. " fighting, gaps excluded"
  end
  v.label(66, summary, v.C.muted)
  local id = a.ids[1]
  if v.button("inspect", 0, y, 86, "Inspect", false, n == 1) then v.send("recall", { id = id }) end
  if v.button("compare", 94, y, 96, "Compare", false, n == 2) then
    v.send("compare", { ids = a.ids, metric = v.metric, anonymous = a.prefs.anonymous })
  end
  if v.button("combine", 198, y, 96, "Combine", false, n >= 2) then v.send("combine", { ids = a.ids }) end
  if v.button("last", v.w - 140, y, 140, "Last comparison", false, v.st.has_comparison) then sel.page = "compare" end
  if n ~= 1 then
    v.label(y + 45, n == 0 and "Saved fights survive restarts and Clear history. Select one to rename or remove it."
      or "Combine up to 12 fights. The originals stay in the library.")
    return
  end
  local saved = id >= BASE
  v.label(y + 31, saved and "New label" or "Label (optional)   ·   Saves an independent snapshot")
  a.name = v.input("name", 0, y + 55, v.w - 240, a.name)
  if v.button("save", v.w - 230, y + 55, 114, saved and "Rename" or "Save fight", false,
      not saved or #a.name > 0) then
    v.send(saved and "rename" or "save", { id = id, label = a.name })
    a.name = ""
  end
  if saved then
    local armed = a.forget == id and v.armed(a.untilTime)
    if v.button("forget", v.w - 108, y + 55, 108, armed and "Confirm" or "Remove") then
      if armed then
        v.send("forget", { id = id, confirm = true })
        a.forget = nil
      else
        a.forget, a.untilTime = id, v.now() + 5
      end
    end
  end
end

local function reports(v)
  local a, sel = v.a, v.sel
  local prefs = a.prefs
  local hd = v.cache.byId[sel.fight] or v.cache.groups[sel.fight]
  if not hd then v.label(0, "Choose a fight to report.") return end
  local function options() return pages.options(sel, v.metric, prefs.focus, prefs) end
  local changed = a.reportId ~= sel.fight or a.reportMetric ~= v.metric
  a.reportId, a.reportMetric = sel.fight, v.metric
  v.label(0, "Report   ·   " .. (prefs.anonymous and "Anonymous" or hd.name), v.C.text, true)
  local opt = options()
  v.label(32, key(sel.fight) .. "   ·   " .. v.metric .. "   ·   " .. v.clock(hd.duration) .. "   ·   " ..
    (prefs.anonymous and (opt.target or hd.target) and "Selected target" or opt.target or hd.target or "All targets") ..
    "   ·   " .. (opt.pets or "Captured pet credit"))
  local function toggle(k, x, w, on, off)
    if v.button(k, x, 61, w, prefs[k] and on or off, prefs[k]) then
      prefs[k], changed = not prefs[k], true
    end
  end
  toggle("focus", 0, 125, "Selection only", "All players")
  toggle("anonymous", 133, 116, "Anonymous", "Show names")
  toggle("detailed", 257, 110, "Detailed", "Compact")
  if v.button("top", 375, 61, 93, prefs.top > 0 and ("Top " .. prefs.top) or "All ranks") then
    prefs.top, changed = ({ [0] = 3, [3] = 5, [5] = 10, [10] = 20, [20] = 0 })[prefs.top], true
  end
  if v.button("class", 476, 61, v.w - 476, prefs.class and ("Only " .. (v.className(prefs.class) or "class"))
      or "All classes") then
    prefs.class = ((prefs.class or 0) + 1) % 17
    if prefs.class == 0 then prefs.class = nil end
    changed = true
  end
  if prefs.focus then
    local focus = prefs.anonymous and "Selected actor" or (sel.actor or "All players")
    v.label(97, "Selection   ·   " .. focus .. (prefs.anonymous and "" or "   ·   " ..
      (v.metric == "taken" and sel.mob or v.metric == "damage" and sel.ability or sel.healOther or "All")))
  else v.label(97, "Rates use full combat seconds. Percentages keep the full denominator.") end
  if v.button("preview", 0, 126, 106, "Preview", true) then changed = true end
  if changed then
    a.preview, a.previewRev = nil, v.st.review_rev
    v.send("preview", options())
  end
  if a.previewRev ~= v.st.review_rev then
    a.preview, a.previewRev = v.p.preview(), v.st.review_rev
    if a.preview and (a.preview.anonymous == true) ~= (prefs.anonymous == true) then a.preview = nil end
    a.lines = {}
    for i, line in ipairs(a.preview and a.preview.lines or {}) do a.lines[i] = { line = line } end
  end
  local p = a.preview
  if v.button("local", 114, 126, 108, "Local chat", false, p ~= nil) then v.send("report", options()) end
  if v.button("text", 230, 126, 108, "Save text", false, p ~= nil) then v.send("text", options()) end
  if v.button("csv", 346, 126, 108, "Save CSV", false, p ~= nil) then v.send("export", options()) end
  if v.button("return", v.w - 86, 126, 86, "Back") then sel.page = "fight" end
  v.label(164, p and p.title or v.st.notice or "Preparing preview…", v.C.text)
  v.table("preview", 191, v.h - 225, p and a.lines or {}, {
    { "Report preview", 0, nil, function(r) return r.line end },
  }, { tip = function(r) return r.line end })
  v.label(v.h - 24, prefs.anonymous and "Anonymous files are shared across characters. Saving replaces the last anonymous report of this type."
    or "Local only. Saving replaces the previous report of this type. Live totals update at export.")
end

local function analysis(v)
  local a, sel = v.a, v.sel
  if not sel.fight then v.label(0, "Select a fight first.") return end
  if a.insightId ~= sel.fight or a.insightRev ~= v.st.review_rev or a.insightList ~= v.cache.rev then
    a.insights = pages.complete(v.p, v.p.insights(sel.fight))
    a.insightId, a.insightRev, a.insightList = sel.fight, v.st.review_rev, v.cache.rev
    a.castrows = {}
    for _, cast in ipairs(a.insights and a.insights.casts or {}) do
      a.castrows[#a.castrows + 1] = { name = cast.name, age = cast.age, fight = cast.fight,
        count = a.insights.counts[cast.name] }
    end
  end
  local d = a.insights
  if not d then v.label(0, "This fight is no longer available.") return end
  v.label(0, "Analysis   ·   " .. key(sel.fight) .. "   ·   " .. d.title, v.C.text, true)
  for i, tab in ipairs({ "Capture", "Ownership", "Cast order" }) do
    if v.button("analysis" .. i, (i - 1) * 122, 37, 114, tab, a.tab == i) then a.tab = i end
  end
  if v.button("return", v.w - 86, 37, 86, "Back") then sel.page = "fight" end
  local y = 112
  if a.tab == 1 then
    v.label(79, d.partial and "Partial capture diagnostics" or "Only observed events within this fight. Exclusions are separate from unknowns.")
    v.table("counts", y, v.h - y - 34, d.diagnostics or {}, {
      { "Capture category", 0, nil, function(r) return r.name end },
      { "Events", 94, "right", function(r) return r.count end },
      { "Amount", 124, "right", function(r) return v.fmt(r.damage) end },
    }, { empty = "No per-fight diagnostics in this record" })
    v.label(v.h - 24, "Healing after last damage   ·   " .. (d.late and v.fmt(d.late) or "Unavailable") ..
      "   ·   Included in fight HPS")
  elseif a.tab == 2 then
    v.label(79, d.links_partial and "Some records are missing. Only confirmed links are shown."
      or "Select a pet to change outgoing credit on this finished pull. Undo restores the captured owner.")
    v.table("identities", y, v.h - y - 82, d.identities or {}, {
      { "Source", 0, nil, function(r) return r.source end },
      { "Owner", 0, nil, function(r) return r.override or r.owner or "-", r.override and v.C.gold end },
      { "Reason", 0, nil, function(r) return r.reason end },
      { "Damage", 84, "right", function(r) return v.fmt(r.damage) end },
    }, { empty = "No identity records", selected = function(r) return a.identity == r end,
      tip = function(r) return r.source .. "   ·   " .. r.reason .. (r.owner and "   ·   " .. r.owner or "") end,
      onClick = function(r) a.identity, a.owner, a.identityFight = r, "", sel.fight end })
    local r = a.identity
    if d.editable and r and r.correctable and a.identityFight == sel.fight then
      v.label(v.h - 70, r.source .. "   ·   Enter the new participant name")
      a.owner = v.input("owner", 0, v.h - 42, v.w - 210, a.owner)
      local apply = v.button("assign", v.w - 200, v.h - 42, 94, "Assign", false, #a.owner > 0)
      if apply or v.button("undo", v.w - 98, v.h - 42, 98, "Undo") then
        v.send("owner", { id = sel.fight, source = r.source, old_owner = r.owner, owner = apply and a.owner or nil })
        a.identity = nil
      end
    else v.label(v.h - 57, "Ownership edits require a recorded pet and owner on a finished recent fight.") end
  else
    v.label(79, "Your observed cast starts   ·   Outcomes unknown" .. (d.casts_partial and "   ·   Partial" or ""))
    v.table("casts", y, v.h - y, a.castrows, {
      { "Fight", 80, nil, function(r) return key(r.fight) end },
      { "Elapsed", 100, nil, function(r) return ("%.2f s"):format(r.age) end },
      { "Spell", 0, nil, function(r) return r.name end },
      { "Starts", 90, "right", function(r) return r.count or "-" end },
    }, { empty = d.casts and "No personal starts observed" or "Cast starts unavailable for this fight" })
  end
end

local function comparison(v)
  local a = v.a
  if a.comparisonRev ~= v.st.review_rev then
    a.comparisonRev, a.comparison = v.st.review_rev, pages.complete(v.p, v.p.comparison())
  end
  local c = a.comparison
  if not c then v.label(0, "Select two finished pulls in Library.") return end
  local function number(n)
    if n == nil then return "-" end
    if n % 1 == 0 then return v.fmt(n) end
    return ("%.1f"):format(n)
  end
  local function line(side, m)
    return side .. "   " .. key(m.id) .. "   " .. m.name .. "   ·   " .. v.clock(m.duration) ..
      "   ·   " .. m.scope .. "   ·   " .. (m.target or "All targets") .. "   ·   " ..
      (m.merge_pets == nil and "Pets unknown" or m.merge_pets and "Merged pets" or "Separate pets") ..
      "   ·   " .. m.deaths .. " deaths   ·   " .. m.links .. " links   ·   " .. number(m.unresolved) .. " unresolved"
  end
  v.label(0, "Compare pulls   ·   B minus A", v.C.text, true)
  v.label(38, line("A", c.a))
  v.label(60, line("B", c.b))
  v.label(84, #c.warnings > 0 and table.concat(c.warnings, "   ·   ") or "Matching fight settings. Each pull uses its own duration.",
    #c.warnings > 0 and v.C.gold or v.C.muted)
  local fields = { { "dps", "DPS" }, { "damage", "Damage" }, { "hits", "Hits" }, { "hps", "HPS" },
    { "received", "Received" }, { "taken", "Taken" }, { "deaths", "Deaths" } }
  local function update(actor, anon)
    v.send("compare", { ids = { c.a.id, c.b.id }, actor = actor,
      metric = ({ dps = "damage", hps = "healing", received = "received", taken = "taken" })[a.field] or "damage",
      anonymous = anon })
  end
  local bw = (v.w + 5) / #fields
  for i, field in ipairs(fields) do
    if v.button("field" .. i, (i - 1) * bw, 114, bw - 5, field[2], a.field == field[1]) then
      a.field = field[1]
      update(c.actor, c.anonymous)
    end
  end
  local function delta(n)
    return n and n > 0 and "+" .. number(n) or number(n)
  end
  local function columns(label, k, part)
    local function read(r, side)
      local entry = r[side]
      if not entry then return "-" end
      return number(entry[k])
    end
    local cols = {
      { label, 0, nil, function(r) return r.label or r.name end },
      { "A", 80, "right", function(r) return read(r, "a") end },
      { "B", 80, "right", function(r) return read(r, "b") end },
      { "B - A", 90, "right", function(r)
        return r.status ~= "both" and r.status or delta(r.delta[k]), v.C.accent
      end },
    }
    if part then
      cols[5] = { "Hits +/-", 69, "right", function(r) return delta(r.delta.hits) end }
      cols[6] = { "Share +/-", 80, "right", function(r) return delta(r.delta.pct) end }
    end
    return cols
  end
  local field = a.field
  v.label(150, "Total " .. field:upper() .. "     A  " .. number(c.a[field]) .. "     B  " .. number(c.b[field]) ..
    "     Change  " .. delta(c.delta[field]), v.C.text)
  local height = math.floor((v.h - 265) / 2)
  v.table("people", 176, height, c.rows, columns("Player", field), {
    selected = function(r) return c.actor == r.name end,
    onClick = function(r) update(r.name, c.anonymous) end,
    empty = "No participants" })
  local keyField = { hps = "hps", received = "hps", taken = "dtps", damage = "damage", hits = "hits" }
  local k = keyField[field] or "dps"
  local breakdown, title = c.abilities, "Damage done"
  if field == "hps" then breakdown, title = c.heals, "Healing done"
  elseif field == "received" then breakdown, title = c.received, "Healing received"
  elseif field == "taken" or field == "deaths" then breakdown, title, k = c.taken, "Damage taken by victim", "dtps" end
  local caption = (c.actor_label or "-") .. "   ·   " .. title ..
    "   ·   " .. k:upper() .. "   ·   Share change in percentage points"
  v.label(183 + height, caption)
  v.table("abilities", 209 + height, height, breakdown or {}, columns("Ability", k, true),
    { empty = "No observed abilities", tip = function(r) return r.name .. "   ·   " .. r.kind end })
  local y = v.h - 38
  if v.button("back", 0, y, 90, "Library") then v.sel.page = "library" end
  if v.button("anonymous", 98, y, 122, c.anonymous and "Anonymous" or "Show names", c.anonymous) then
    update(c.actor, not c.anonymous)
  end
  if v.button("chat", 228, y, 102, "Local chat") then v.send("compare_report", {}) end
  if v.button("txt", 338, y, 104, "Save text") then v.send("compare_text", {}) end
  if v.button("csv", 450, y, 104, "Save CSV") then v.send("compare_csv", {}) end
end

local draw = { library = library, compare = comparison, reports = reports, analysis = analysis }

function pages.draw(page, x, y, w, h, s, T, p, st, cache, sel, metric, table_, clock, fmt, className, armed, now)
  if not draw[page] then return false end
  if not cache.review then
    cache.review = { ids = {}, name = "", search = "", field = "dps", tab = 1, prefs = { top = 0 } }
  end
  local v = { a = cache.review, w = w / s, h = h / s, C = T.color, p = p, st = st, cache = cache,
    sel = sel, metric = metric, fmt = fmt, clock = clock, className = className, armed = armed, now = now }
  function v.send(kind, data) return p.review(kind, data) end
  function v.label(dy, text, col, big)
    local font = big and T.font.large or T.font.small
    local clipped = T.Fit(text, w, font)
    T.Text(x, y + dy * s, clipped, col or T.color.muted, font)
    if clipped ~= text and ui.IsMouseHoveringRect(x, y + dy * s, x + w, y + (dy + 19) * s) then
      ui.SetTooltip(text)
    end
  end
  function v.table(id, dy, height, rows, cols, options)
    table_("##dpsrev" .. id, x, y + dy * s, w, height * s, s, rows, cols, options)
  end
  function v.button(id, dx, dy, width, text, active, enabled)
    return T.Button("##dpsrev" .. id, x + dx * s, y + dy * s, x + (dx + width) * s, y + (dy + 26) * s,
      s, text, { primary = active == true, enabled = enabled ~= false }) and enabled ~= false
  end
  function v.input(id, dx, dy, width, value)
    ui.SetCursorScreenPos(x + dx * s, y + dy * s)
    ui.SetNextItemWidth(width * s)
    return ui.InputText("##dpsrev" .. id, value, 81) or value
  end
  draw[page](v)
  return true
end

return pages
