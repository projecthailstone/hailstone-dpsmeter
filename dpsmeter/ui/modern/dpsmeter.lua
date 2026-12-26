-- Modern meter and details. The script owns the capture, history, rates and report data.
-- A positive id selects one fight. Login (-1) and History (0) are views over retained fights.
local hud = dofile("lib/hud.lua")
local review = dofile("lib/dps_review.lua")
local T = hud.T
local C = T.color
local DETAILS_KEY = "DpsMeterDetailsWnd"

local P, visible, tick, state
-- The script is read when its tick (a 0.1 s count) moves, or at once after a command. The window reads no clock
-- for that: the kept answers of visible, tick and state say when it draws again.
local seen = {}
local function command(action, ...)
  seen.tick = nil
  return P.command(action, ...)
end
local function change(key, value)
  seen.tick = nil
  return P.set(key, value)
end
-- Clock reads. ui.Clock and ui.RedrawIn come together. A client with neither reads ui.GetTime, which draws the window
-- on every refresh, as it did before they existed. Otherwise the window draws again only when RedrawIn asks for it.
local function timed() return ui.Clock ~= nil and ui.RedrawIn ~= nil end
local function clockNow()
  if timed() then return ui.Clock() end
  return ui.GetTime()
end
local function wakeIn(seconds)
  if timed() then ui.RedrawIn(seconds) end
end
-- An animation's clock: it steps every 0.1 s, so a kept window is drawn between the steps.
local function animClock()
  wakeIn(0.1)
  return clockNow()
end
-- A confirm that lapses after a few seconds. It asks for the draw that lapses it, so the window need not draw
-- meanwhile.
local function armedUntil(untilTime)
  if not untilTime then return false end
  local now = clockNow()
  if now >= untilTime then return false end
  wakeIn(untilTime - now)
  return true
end
-- The script's state is refreshed while visible. Keep it in a field so minor collections can reclaim old snapshots.
local latest = { st = {} }
local DOT = "  \xC2\xB7  "

local LIVE = { 0.40, 0.88, 0.55, 1 }
local METRICS = {
  { "damage", "Damage", "Damage dealt per second" },
  { "healing", "Healing", "Healing done per second" },
  { "received", "Received", "Healing received per second" },
  { "taken", "Taken", "Damage taken per second" },
}
local STAT = {
  damage = { tab = "done", sum = "total", mine = "my_damage", unit = "DPS", label = "Damage" },
  healing = { tab = "healing", sum = "healing", mine = "my_healing", unit = "HPS", label = "Healing" },
  received = { tab = "received", sum = "healing", mine = "my_received", unit = "HPS", label = "Healing received" },
  taken = { tab = "taken", sum = "taken", mine = "my_taken", unit = "DTPS", label = "Damage taken" },
}
local function metric() return latest.st.settings.metric or "damage" end
local function rate(f, key) return (f[key] or 0) / math.max(1, f.duration) end
local function healingNote(f, stat)
  if stat.sum ~= "healing" then return end
  if not f.healing then return "Healing was not recorded for this fight." end
  local late = (f.late_healing or 0) > 0
  local note = f.healing_partial and "Partial healing data. Older fights lack healing records." or ""
  if late then
    return note .. (note ~= "" and " " or "") .. T.Thousands(f.late_healing) .. " healed after last damage. HPS uses combat time."
  end
  if note ~= "" then return note end
end
local SCOPE = { group = "Group", raid = "Raid", everyone = "Everyone", mixed = "Mixed", unknown = "Legacy" }
local function capturing()
  if latest.st.settings.who == "raid" and latest.st.scope == "group" then return "Group (raid unavailable)" end
  return SCOPE[latest.st.scope] or SCOPE[latest.st.settings.who] or "Group"
end
local function scope(f)
  return SCOPE[f.scope] or (f.id <= 0 and "All scopes" or "Legacy")
end

-- ---------------------------------------------------------------- formats and colours

local function fmt(n)
  n = tonumber(n) or 0
  local a = math.abs(n)
  if a >= 1e6 then return string.format("%.2fM", n / 1e6) end
  if a >= 1e4 then return string.format("%.1fk", n / 1e3) end
  return T.Thousands(n)
end

local function clock(sec)
  sec = math.floor((tonumber(sec) or 0) + 0.5)
  if sec >= 3600 then return string.format("%d:%02d:%02d", sec // 3600, (sec % 3600) // 60, sec % 60) end
  return string.format("%d:%02d", sec // 60, sec % 60)
end

local function dps(v)
  if v and v > 0 and v < 100 then return string.format("%.1f", v) end
  return fmt(v)
end

local function pct(v) return string.format("%.0f%%", tonumber(v) or 0) end

-- Platinum: tenths while it is small. AA: hundredths.
local function plat(v)
  v = tonumber(v) or 0
  if v < 100 then return (string.format("%.1f", v):gsub("%.0$", "")) end
  return fmt(v)
end
local function aa(v) return string.format("%.2f", tonumber(v) or 0) end

-- A colour and a short name per class (by class id), for bars, lines and the class tags.
local CLASS = {
  [1] = { "WAR", { 0.82, 0.58, 0.40 } }, [2] = { "CLR", { 0.92, 0.90, 0.80 } }, [3] = { "PAL", { 0.98, 0.80, 0.40 } },
  [4] = { "RNG", { 0.48, 0.80, 0.40 } }, [5] = { "SHD", { 0.62, 0.40, 0.86 } }, [6] = { "DRU", { 0.98, 0.58, 0.22 } },
  [7] = { "MNK", { 0.30, 0.86, 0.74 } }, [8] = { "BRD", { 0.96, 0.48, 0.68 } }, [9] = { "ROG", { 0.96, 0.92, 0.48 } },
  [10] = { "SHM", { 0.32, 0.60, 0.98 } }, [11] = { "NEC", { 0.62, 0.82, 0.36 } }, [12] = { "WIZ", { 0.42, 0.82, 1.00 } },
  [13] = { "MAG", { 1.00, 0.44, 0.34 } }, [14] = { "ENC", { 0.78, 0.60, 1.00 } }, [15] = { "BST", { 0.74, 0.54, 0.34 } },
  [16] = { "BER", { 0.92, 0.28, 0.34 } },
}
local function classColor(id)
  local c = CLASS[tonumber(id) or 0]
  return c and c[2] or C.accent
end
local function className(id)
  local c = CLASS[tonumber(id) or 0]
  return c and c[1] or nil
end

local KIND_COLOR = { melee = { 0.95, 0.70, 0.40 }, spell = { 0.48, 0.70, 1.00 }, dot = { 0.62, 0.86, 0.40 },
  ds = { 0.86, 0.60, 1.00 } }

-- ---------------------------------------------------------------- pieces

-- A bar in a colour, as the HUD's bars are drawn: a darker body, a lighter top, a sheen.
local function fillBar(x0, y0, x1, y1, col, s, alpha)
  alpha = alpha or 1
  if x1 - x0 < 1 then return end
  local h = y1 - y0
  local rad = math.min(4 * s, h / 2, (x1 - x0) / 2)
  ui.DrawRectFilled(x0, y0, x1, y1, col[1] * 0.55, col[2] * 0.55, col[3] * 0.55, 0.92 * alpha, rad)
  ui.DrawRectFilled(x0, y0, x1, y0 + h * 0.6, col[1] * 0.85, col[2] * 0.85, col[3] * 0.85, 0.92 * alpha, rad)
  ui.DrawRectFilled(x0 + 1, y0 + 1, x1 - 1, y0 + math.max(1, h * 0.2), 1, 1, 1, 0.16 * alpha, rad)
end

-- A small rounded tag, as a class short name: its colour, text in it. Returns its width.
local function tag(x, y, text, col, s)
  local tw, th = T.TextSize(text, T.font.tiny)
  local w, h = tw + 8 * s, th + 2 * s
  ui.DrawRectFilled(x, y, x + w, y + h, col[1], col[2], col[3], 0.20, 3 * s)
  ui.DrawRect(x, y, x + w, y + h, col[1], col[2], col[3], 0.45, 3 * s, 1)
  T.Text(x + 4 * s, y + 1 * s, text, col, T.font.tiny)
  return w
end

-- A row of pills, one chosen (list = { {id, label}, ... }). Returns the id clicked.
local function segmented(id, x0, y0, x1, y1, s, list, current, font)
  local n = #list
  local gap = 3 * s
  local w = (x1 - x0 - gap * (n - 1)) / n
  local rad = (y1 - y0) / 2
  local clicked = nil
  ui.DrawRectFilled(x0 - 2 * s, y0 - 2 * s, x1 + 2 * s, y1 + 2 * s, C.inset[1], C.inset[2], C.inset[3], C.inset[4],
    rad + 2 * s)
  font = font or T.font.small
  local _, th = T.TextSize("Ag", font)
  for i, e in ipairs(list) do
    local bx0 = x0 + (i - 1) * (w + gap)
    local bx1 = bx0 + w
    local hit = T.Hit(id .. e[1], bx0, y0, bx1, y1)
    local hovered = ui.IsItemHovered()
    local on = e[1] == current
    local a = C.accent
    if on then
      ui.DrawRectFilled(bx0, y0, bx1, y1, a[1], a[2], a[3], 0.28, rad)
      ui.DrawRect(bx0, y0, bx1, y1, a[1], a[2], a[3], 0.80, rad, 1.2 * s)
    elseif hovered then
      ui.DrawRectFilled(bx0, y0, bx1, y1, C.ink[1], C.ink[2], C.ink[3], 0.07, rad)
    end
    T.Text((bx0 + bx1) / 2, y0 + (y1 - y0 - th) / 2, e[2], on and C.text or C.muted, font, "center")
    if hovered and e[3] then ui.SetTooltip(e[3]) end
    if hit and not on then clicked = e[1] end
  end
  return clicked
end

-- An icon button (a square with a hover fill). draw(cx, cy, size, colour) draws the icon. Returns clicked.
local function iconButton(id, x, y, size, s, lit, tipText, draw)
  local clicked = T.Hit(id, x, y, x + size, y + size)
  local hovered, active = ui.IsItemHovered(), ui.IsItemActive()
  if hovered or lit then
    local a = lit and C.accent or C.ink
    ui.DrawRectFilled(x, y, x + size, y + size, a[1], a[2], a[3],
      lit and (hovered and 0.35 or 0.25) or (active and 0.16 or 0.10), size / 4)
  end
  draw(x + size / 2, y + size / 2, size, (hovered or lit) and C.text or C.muted)
  if hovered and tipText then ui.SetTooltip(tipText) end
  return clicked
end

local function listIcon(cx, cy, size, c)
  local w, g = size * 0.30, size * 0.20
  for k = -1, 1 do
    local y = cy + k * g
    ui.DrawCircleFilled(cx - w - size * 0.06, y, size * 0.055, c[1], c[2], c[3], 1)
    ui.DrawLine(cx - w + size * 0.08, y, cx + w, y, c[1], c[2], c[3], 1, size * 0.09)
  end
end

-- A soft pulsing dot: live (green) or idle (faint).
local function liveDot(cx, cy, s, live)
  local c = live and LIVE or C.faint
  if live then
    local glow = 0.25 + 0.20 * math.sin(animClock() * 4)
    ui.DrawCircleFilled(cx, cy, 7 * s, c[1], c[2], c[3], glow)
  end
  ui.DrawCircleFilled(cx, cy, 3.5 * s, c[1], c[2], c[3], 1)
end

-- Damage per second, second by second, as columns with a smoothed line over them. values: damage per second.
local function sparkline(x0, y0, x1, y1, values, s, slots)
  local n = #values
  ui.DrawRectFilled(x0, y0, x1, y1, C.inset[1], C.inset[2], C.inset[3], C.inset[4] * 0.7, 4 * s)
  if n == 0 then return end
  slots = slots or n
  local top = 1
  for _, v in ipairs(values) do if v > top then top = v end end
  local pad = 2 * s
  local h = y1 - y0 - pad * 2
  local cw = (x1 - x0 - pad * 2) / slots
  local a = C.accent
  local start = x1 - pad - n * cw
  local prevX, prevY
  for i, v in ipairs(values) do
    local bx = start + (i - 1) * cw
    local by = y1 - pad - (v / top) * h
    if v > 0 then
      ui.DrawRectGradient(bx + 0.5, by, bx + math.max(1, cw - 1), y1 - pad, a[1], a[2], a[3], 0.55, a[1], a[2], a[3], 0.10)
    end
    -- three-second average, for the line
    local sum, k = 0, 0
    for j = math.max(1, i - 2), i do sum, k = sum + values[j], k + 1 end
    local cx, cy = bx + cw / 2, y1 - pad - (sum / k / top) * h
    if prevX then ui.DrawLine(prevX, prevY, cx, cy, a[1], a[2], a[3], 0.95, 1.5 * s) end
    prevX, prevY = cx, cy
  end
end

-- ---------------------------------------------------------------- the details' selection (shared with the meter)

local sel = {}
local function detailMetric() return STAT[sel.tab] and sel.tab or "damage" end
local cache
local function reset()
  cache = { list = {}, rev = -1, at = -1, abilities = {}, diagnostics = {}, diagnosticAt = -1 }
  sel = { tab = "done", page = "fight", heal = "spells", charm = "history" }
end

local function openDetails(fightId, actor, by)
  if not latest.st.details_open and not command("details") then return end
  sel.page = "fight"
  if fightId then sel.fight = fightId end
  sel.actor, sel.tab = actor, STAT[by or metric()].tab
  sel.target, sel.pets, sel.ability, sel.mob, sel.healOther, sel.allVictims = nil, nil, nil, nil, nil, nil
  sel.link, sel.death, sel.from, sel.to, sel.victimsOpen, sel.targetList = nil, nil, nil, nil, nil, nil
  if not actor then cache.fightKey = nil end
end

-- ---------------------------------------------------------------- the meter

local ROW_H = 22

-- The meter's height follows what it shows: no empty space under the bars, room for each new player. It eases to a
-- new height (the bars are clipped to the panel meanwhile) instead of jumping.
local ease = {} -- h: the height shown; t: the clock at the last step (nil at rest, so the next step starts from 0)

local RATES_H = 28 -- the platinum and AA strip under the bars

local function targetHeight()
  local extra = (latest.st.settings and latest.st.settings.show_rates ~= false) and RATES_H or 0
  if not latest.st.fight then return 118 + extra end
  return 130 + #(latest.st.rows or {}) * (ROW_H + 3) + extra
end

local function compactSize(s)
  local want = targetHeight()
  if not ease.h then ease.h = want end
  -- At rest (shown at its value) no clock is read; the easing reads it only while it is moving.
  if ease.h == want then
    ease.t = nil
    return 300, want
  end
  local t = clockNow()
  wakeIn(0)
  local dt = ease.t and math.max(0, math.min(t - ease.t, 0.1)) or 0
  ease.t = t
  ease.h = ease.h + (want - ease.h) * math.min(1, dt * 12)
  if math.abs(want - ease.h) < 0.5 then ease.h = want end
  return 300, ease.h
end

local VIEWS = {
  { "fight", "Fight", "The current or most recent fight" },
  { "login", "Login", "Retained fights from this login" },
  { "session", "History", "All fights kept across logins" },
}

-- Show the denominator for each DPS figure. Rates for one swing use a minimum of one second.
local function notices(r, f, actor)
  if actor ~= latest.st.me or f.target and f.target ~= "" or f.resists_available == false
      or r.resists_available == false or (f.resists_available == nil and not r.resists) then
    return "Unavailable"
  end
  return tostring(r.resists or 0)
end

local function damageTip(r, f, label)
  local lines = {
    (label or r.name) .. (className(r.class) and ("  " .. className(r.class)) or "") .. DOT .. T.Thousands(r.damage) .. " damage",
    string.format("%.2f DPS over %.2f s of fighting", r.dps, f.duration),
  }
  if f.id <= 0 and (r.participation_dps or 0) > 0 then
    lines[#lines + 1] = string.format("%.2f DPS over %.2f s in fights with damage", r.participation_dps,
      r.damage / r.participation_dps)
  end
  if (r.active_dps or 0) > 0 then
    lines[#lines + 1] = string.format("%.2f DPS over %.2f s from first to last hit per fight", r.active_dps,
      r.damage / r.active_dps)
  end
  local accuracy = r.accuracy and string.format(" (%.1f%%)", r.accuracy) or ""
  local misses = f.all_total and "misses unavailable" or (r.misses or 0) .. " misses"
  lines[#lines + 1] = string.format("Melee   %d hits, %s%s", r.melee_hits or 0, misses, accuracy)
  lines[#lines + 1] = string.format("Direct   %d hits     DoT   %d ticks     Shield   %d hits",
    r.spell_hits or 0, r.dot_ticks or 0, r.shield_hits or 0)
  lines[#lines + 1] = string.format("%d melee crits, %d spell crits", r.melee_crits or 0, r.spell_crits or 0)
  lines[#lines + 1] = "Personal resist notices  " .. notices(r, f, r.name)
  local oldCrits = (r.crits or 0) - (r.melee_crits or 0) - (r.spell_crits or 0)
  if oldCrits > 0 then lines[#lines + 1] = oldCrits .. " legacy critical notices without a type" end
  lines[#lines + 1] = "Biggest hit   " .. T.Thousands(r.max) .. (r.max_ability and (" (" .. r.max_ability .. ")") or "")
  if (r.pet or 0) > 0 then lines[#lines + 1] = "Pet damage   " .. T.Thousands(r.pet) end
  return table.concat(lines, "\n")
end

local function healTip(r, f, label)
  local lines = {
    (label or r.name) .. DOT .. T.Thousands(r.value) .. " healing",
    string.format("%.2f HPS over %.2f s of fighting", r.hps, f.duration),
    string.format("%d heals%s%d HoT ticks%s%d critical", r.hits, DOT, r.hot_ticks, DOT, r.crits),
    "Direct or unspecified " .. T.Thousands(r.other_amount) .. DOT .. "HoT " .. T.Thousands(r.hot_amount),
    string.format("Critical healing %s (%s of total)", T.Thousands(r.crit_amount),
      pct(100 * r.crit_amount / math.max(1, r.value))),
    "Average " .. fmt(r.avg) .. DOT .. "Largest " .. T.Thousands(r.max)
      .. (r.max_ability and (" (" .. r.max_ability .. ")") or ""),
  }
  if (r.active_hps or 0) > 0 then
    lines[#lines + 1] = string.format("%.2f HPS from first to last heal per fight", r.active_hps)
  end
  return table.concat(lines, "\n")
end

-- Mask the compact bar AND its tooltip. Details still identifies the selected player.
local function meterRow(i, r, x0, y0, x1, y1, s, top, f, by, prefix)
  local hit = prefix and T.Hit(prefix .. i, x0, y0, x1, y1)
  local hovered = prefix and ui.IsItemHovered()
  local col = classColor(r.class)
  local rad = 4 * s
  local S, rank, mine = latest.st.settings, r.rank or i, r.name == latest.st.me
  if rank > i then
    ui.DrawLine(x0, y0 - 2 * s, x1, y0 - 2 * s, C.accent[1], C.accent[2], C.accent[3], 0.7, s)
  end
  ui.DrawRectFilled(x0, y0, x1, y1, C.inset[1], C.inset[2], C.inset[3], C.inset[4] * 0.8, rad)
  if r.value > 0 then
    fillBar(x0, y0, x0 + (x1 - x0) * math.max(0.012, r.value / top), y1, col, s, hovered and 1 or 0.9)
  end
  if mine then ui.DrawRect(x0, y0, x1, y1, C.accent[1], C.accent[2], C.accent[3], 0.85, rad, 1.2 * s) end
  if hovered then ui.DrawRect(x0, y0, x1, y1, C.ink[1], C.ink[2], C.ink[3], 0.35, rad, 1) end
  local font = T.font[S.meter_font or "small"] or T.font.small
  local _, th = T.TextSize("Ag", font)
  local ty = y0 + (y1 - y0 - th) / 2
  local name = r.name
  if S.meter_names == "class" then name = className(r.class) or "Unknown"
  elseif S.meter_names == "masked" then name = "Player " .. rank end
  if mine and (rank > i or S.meter_names == "masked") then name = "You" end
  local columns = (S.meter_rate ~= false and 1 or 0) + (S.meter_amount ~= false and 2 or 0)
    + (S.meter_share ~= false and 4 or 0)
  if r.columns ~= columns then
    local right = (columns & 1 ~= 0 or columns == 0) and dps(r.value / math.max(1, f.duration)) or ""
    if columns & 2 ~= 0 then right = right .. "  " .. fmt(r.value) end
    if columns & 4 ~= 0 then right = right .. "  " .. pct(r.pct) end
    r.label, r.columns = right, columns
  end
  local right = T.Fit(r.label, x1 - x0 - 76 * s, font)
  local rw = T.TextSize(right, font)
  T.Text(x0 + 6 * s, ty, tostring(rank), C.barText, T.font.tiny, nil, 0.8, C.barShadow)
  T.Text(x0 + 30 * s, ty, T.Fit(name, x1 - x0 - rw - 44 * s, font), C.barText, font, nil, 1, C.barShadow)
  T.Text(x1 - 6 * s, ty, right, C.barText, font, "right", 1, C.barShadow)
  if hovered then
    local tip
    if by == "damage" then tip = damageTip(r, f, name)
    elseif by == "taken" then
      tip = name .. DOT .. T.Thousands(r.value) .. " damage taken\n"
        .. dps(r.value / math.max(1, f.duration)) .. " DTPS over " .. clock(f.duration)
    else tip = healTip(r, f, name) end
    ui.SetTooltip(tip .. "\nClick for details")
  end
  if hit then openDetails(f.id, r.name, by) end
end

-- A coin: platinum's colour, a rim and a glint.
local function coinIcon(cx, cy, r)
  local c = C.platinum or { 0.85, 0.88, 0.95, 1 }
  ui.DrawCircleFilled(cx, cy, r, c[1] * 0.55, c[2] * 0.55, c[3] * 0.6, 1)
  ui.DrawCircleFilled(cx, cy, r * 0.78, c[1], c[2], c[3], 1)
  ui.DrawCircleFilled(cx - r * 0.25, cy - r * 0.25, r * 0.22, 1, 1, 1, 0.75)
end

-- Platinum and AA per hour, in a strip at the meter's foot. Its tooltip has the totals and since when.
local function ratesStrip(x0, y0, x1, y1, s)
  local r = latest.st.rates
  if not r then return end
  ui.DrawRectFilled(x0, y0, x1, y1, C.inset[1], C.inset[2], C.inset[3], C.inset[4] * 0.7, 4 * s)
  local mid = (x0 + x1) / 2
  ui.DrawLine(mid, y0 + 5 * s, mid, y1 - 5 * s, C.ink[1], C.ink[2], C.ink[3], 0.08, 1)
  local _, th = T.TextSize("Ag", T.font.small)
  local ty = y0 + (y1 - y0 - th) / 2
  local cy = (y0 + y1) / 2
  coinIcon(x0 + 14 * s, cy, 6 * s)
  local pw = T.Text(x0 + 26 * s, ty, r.plat_hour and plat(r.plat_hour) or plat(r.plat), r.plat_hour and C.text or C.muted,
    T.font.small)
  T.Text(x0 + 30 * s + pw, ty + 1 * s, r.plat_hour and "pp / hour" or "pp so far", C.faint, T.font.tiny)
  local aac = C.aa or C.gold
  local tw = tag(mid + 10 * s, cy - 7 * s, "AA", aac, s)
  local aw = T.Text(mid + 16 * s + tw, ty, r.aa_hour and aa(r.aa_hour) or aa(r.aa), r.aa_hour and C.text or C.muted,
    T.font.small)
  T.Text(mid + 20 * s + tw + aw, ty + 1 * s, r.aa_hour and "AA / hour" or "AA so far", C.faint, T.font.tiny)
  if ui.IsMouseHoveringRect(x0, y0, x1, y1) then
    local coin = string.format("%s platinum: %s looted (%d corpses and splits)", plat(r.plat), plat(r.looted), r.loots)
    if (r.sales or 0) > 0 then coin = coin .. string.format(", %s sold by NMSloot (%d items)", plat(r.sold), r.sales) end
    ui.SetTooltip(string.format("Since %s (%s)\n%s\n%s AA gained%s\n/dps reset starts again from now", r.since,
      clock(r.seconds), coin, aa(r.aa), r.plat_hour and "" or "\n(a rate per hour after the first minute)"))
  end
end

local function settings()
  if latest.st.details_open or command("settings") then sel.page = "settings" end
end

local function meter(x, y, w, h, s)
  local pad = 10 * s
  local f = latest.st.fight
  -- Keep settings one click away even before the first fight.
  if T.Button("##dpssettings", x + 6 * s, y + 4 * s, x + 73 * s, y + 24 * s, s, "Settings") then settings() end
  if iconButton("##dpsdetails", x + w - 44 * s, y + 4 * s, 18 * s, s, latest.st.details_open, "Fights and details (/dps details)",
        listIcon) then
    if latest.st.details_open then command("details") else openDetails(f and f.id) end
  end
  local v = segmented("##dpsview", x + 81 * s, y + 6 * s, x + w - 52 * s, y + 22 * s, s, VIEWS,
    latest.st.settings and latest.st.settings.view or "fight", T.font.tiny)
  if v then change("view", v) end
  local selected = metric()
  local stat = STAT[selected]
  local choice = segmented("##dpsmetric", x + pad, y + 31 * s, x + w - pad, y + 49 * s, s, METRICS,
    selected, T.font.tiny)
  if choice then change("metric", choice) end

  -- the rate, and what the fight is
  local yy = y + 54 * s
  if not f or f.count == 0 then
    T.Text(x + w / 2, yy + 8 * s, "No fights yet", C.muted, T.font.normal, "center")
    T.Text(x + w / 2, yy + 28 * s, "Capturing " .. capturing(), C.faint, T.font.small, "center")
    if latest.st.settings and latest.st.settings.show_rates ~= false then
      ratesStrip(x + pad, y + h - pad - (RATES_H - 6) * s, x + w - pad, y + h - pad, s)
    end
    return
  end
  local total = f[stat.sum]
  local amount = total and fmt(total) or "Unknown"
  local big = f[stat.sum] and dps(rate(f, stat.sum)) or "-"
  local bw, bh = T.TextSize(big, T.font.large)
  liveDot(x + pad + 3 * s, yy + bh / 2, s, latest.st.fighting)
  T.Text(x + pad + 14 * s, yy, big, C.text, T.font.large)
  bw = bw + 14 * s
  T.Text(x + pad + bw + 4 * s, yy + bh - 13 * s, stat.unit, C.muted, T.font.small)
  local nameW = math.max(1, w - pad * 2 - bw - 48 * s)
  local name = f.name .. ((f.extra or 0) > 0 and (" +" .. f.extra) or "")
  T.Text(x + w - pad, yy, T.Fit(name, nameW, T.font.normal), C.text, T.font.normal, "right")
  local sub
  if f.id <= 0 then
    sub = scope(f) .. DOT .. (f.count or 0) .. " fights" .. DOT .. clock(f.duration) .. DOT .. amount
  else
    sub = scope(f) .. DOT .. clock(f.duration) .. DOT .. amount
      .. ((f.kills or 0) > 0 and (DOT .. f.kills .. (f.kills == 1 and " kill" or " kills")) or "")
  end
  T.Text(x + w - pad, yy + 18 * s, T.Fit(sub, nameW, T.font.small), f.live and LIVE or C.faint, T.font.small, "right")

  if ui.IsMouseHoveringRect(x, yy, x + w, yy + 37 * s) then
    local target = latest.st.target and latest.st.target ~= "" and latest.st.target or "All targets"
    ui.SetTooltip(string.format("Capturing %s%s%s\n%s%s%s %s over %.2f s",
      capturing(), DOT, target, scope(f), DOT, total and T.Thousands(total) or "Unknown", stat.label:lower(), f.duration))
  end

  -- The last 40 seconds, or your average across the selected fights.
  yy = yy + 40 * s
  local note = healingNote(f, stat)
  if note then
    T.Text(x + w / 2, yy + 5 * s, T.Fit(note, w - 2 * pad, T.font.small), C.gold, T.font.small, "center")
    if ui.IsMouseHoveringRect(x, yy, x + w, yy + 22 * s) then ui.SetTooltip(note) end
  elseif latest.st.spark and #latest.st.spark > 0 then
    sparkline(x + pad, yy, x + w - pad, yy + 22 * s, latest.st.spark, s, 40)
  else
    ui.DrawRectFilled(x + pad, yy, x + w - pad, yy + 22 * s, C.inset[1], C.inset[2], C.inset[3], C.inset[4] * 0.7, 4 * s)
    local you = rate(f, stat.mine)
    T.Text(x + w / 2, yy + 5 * s, "Your average " .. dps(you) .. " " .. stat.unit .. " over " .. clock(f.duration),
      C.muted, T.font.small, "center")
  end
  yy = yy + 30 * s

  -- a bar per player
  local rows = latest.st.rows or {}
  local top = rows[1] and math.max(1, rows[1].value) or 1
  local showRates = latest.st.settings and latest.st.settings.show_rates ~= false
  local barsEnd = y + h - (showRates and RATES_H * s or 0)
  ui.PushClipRect(x, y, x + w, barsEnd, true) -- (while the window grows to a new bar)
  for i, r in ipairs(rows) do
    if yy < barsEnd then meterRow(i, r, x + pad, yy, x + w - pad, yy + ROW_H * s, s, top, f, selected, "##dpsrow") end
    yy = yy + (ROW_H + 3) * s
  end
  ui.PopClipRect()
  if showRates then ratesStrip(x + pad, y + h - pad - (RATES_H - 6) * s, x + w - pad, y + h - pad, s) end
end

-- The companion window follows the primary scope and clock. Its own HUD key makes moving and scaling independent.
local function companion(x, y, w, h, s)
  local f, rows, by = latest.st.fight, latest.st.secondary_rows or {}, latest.st.settings.secondary
  local stat = STAT[by]
  if not stat then return end
  local pad = 10 * s
  liveDot(x + pad + 4 * s, y + 13 * s, s, latest.st.fighting)
  T.Text(x + pad + 14 * s, y + 5 * s, stat.label, C.text, T.font.normal)
  local yy = y + 28 * s
  if not f or f.count == 0 then
    T.Text(x + pad, yy, "No fights yet", C.muted, T.font.small)
    return
  end
  local amount = f[stat.sum] and dps(rate(f, stat.sum)) .. " " .. stat.unit or "Unknown"
  T.Text(x + w - 28 * s, y + 6 * s, amount, C.accent, T.font.small, "right")
  local note = healingNote(f, stat)
  local line = note or (scope(f) .. DOT .. clock(f.duration) .. DOT .. f.name)
  T.Text(x + pad, yy, T.Fit(line, w - pad * 2, T.font.small), note and C.gold or C.muted, T.font.small)
  if note and ui.IsMouseHoveringRect(x, yy, x + w, yy + 18 * s) then ui.SetTooltip(note) end
  yy = yy + 20 * s
  local top = rows[1] and math.max(1, rows[1].value) or 1
  for i, r in ipairs(rows) do
    meterRow(i, r, x + pad, yy, x + w - pad, yy + ROW_H * s, s, top, f, by, "##dpssecond")
    yy = yy + (ROW_H + 3) * s
  end
end

-- ---------------------------------------------------------------- the details: tables

-- A table drawn in the meter's look. cols = { {title, width (0: takes the rest), align, cell(row) -> text, colour} };
-- opts: selected(row) -> bool, onClick(row), bar(row) -> fraction and colour, tip(row) -> text, empty. Scrolls.
local function table_(id, x, y, w, h, s, rows, cols, opts)
  opts = opts or {}
  local headH, rowH = 20 * s, 24 * s
  local fixed, flex = 0, 0
  for _, c in ipairs(cols) do
    if c[2] > 0 then fixed = fixed + c[2] * s else flex = flex + 1 end
  end
  local xs, cx = {}, x + 8 * s
  for i, c in ipairs(cols) do
    local cw = c[2] > 0 and c[2] * s or math.max(40 * s, (w - 16 * s - fixed) / math.max(1, flex))
    xs[i] = { cx, cx + cw }
    cx = cx + cw
  end
  -- the header
  ui.DrawRectFilled(x, y, x + w, y + h, C.inset[1], C.inset[2], C.inset[3], C.inset[4] * 0.5, 6 * s)
  local _, th = T.TextSize("Ag", T.font.tiny)
  for i, c in ipairs(cols) do
    local tx = c[3] == "right" and xs[i][2] - 4 * s or xs[i][1] + 4 * s
    T.Text(tx, y + (headH - th) / 2, c[1]:upper(), C.faint, T.font.tiny, c[3] == "right" and "right" or nil)
  end
  ui.DrawLine(x + 6 * s, y + headH, x + w - 6 * s, y + headH, C.ink[1], C.ink[2], C.ink[3], 0.08, 1)
  -- the rows, in a child that scrolls
  ui.SetCursorScreenPos(x, y + headH + 1)
  ui.BeginChild(id, w, h - headH - 2, false, ui.WindowFlags.NoBackground)
  local top = select(2, ui.GetCursorScreenPos())
  local _, rth = T.TextSize("Ag", T.font.small)
  if #rows == 0 and opts.empty then
    T.Text(x + w / 2, top + 16 * s, opts.empty, C.faint, T.font.small, "center")
  end
  local first = math.max(1, math.floor((y + headH - top) / rowH) + 1)
  local last = math.min(#rows, math.ceil((y + h - top) / rowH))
  for i = first, last do
    local r = rows[i]
    local y0 = top + (i - 1) * rowH
    local y1 = y0 + rowH
    local clicked = T.Hit(id .. "r" .. i, x + 2 * s, y0, x + w - 2 * s, y1 - 1)
    local hovered = ui.IsItemHovered()
    local on = opts.selected and opts.selected(r)
    if i % 2 == 0 then ui.DrawRectFilled(x + 2 * s, y0, x + w - 2 * s, y1, C.ink[1], C.ink[2], C.ink[3], 0.025, 4 * s) end
    if opts.bar then
      -- part: the share of the bar drawn at its end in partCol (an ability's critical damage)
      local frac, col, part, partCol = opts.bar(r)
      if frac and frac > 0 then
        local bx1 = x + 2 * s + (w - 4 * s) * math.min(1, frac)
        ui.DrawRectGradient(x + 2 * s, y0 + 2 * s, bx1, y1 - 2 * s,
          col[1], col[2], col[3], 0.22, col[1], col[2], col[3], 0.10)
        if part and part > 0 and partCol then
          local px0 = bx1 - (bx1 - x - 2 * s) * math.min(1, part)
          ui.DrawRectGradient(px0, y0 + 2 * s, bx1, y1 - 2 * s,
            partCol[1], partCol[2], partCol[3], 0.34, partCol[1], partCol[2], partCol[3], 0.16)
        end
      end
    end
    if on then
      local a = C.accent
      ui.DrawRectFilled(x + 2 * s, y0, x + w - 2 * s, y1, a[1], a[2], a[3], 0.12, 4 * s)
      ui.DrawRectFilled(x + 2 * s, y0 + 4 * s, x + 5 * s, y1 - 4 * s, a[1], a[2], a[3], 1, 2 * s)
    elseif hovered and opts.onClick then
      ui.DrawRectFilled(x + 2 * s, y0, x + w - 2 * s, y1, C.ink[1], C.ink[2], C.ink[3], 0.06, 4 * s)
    end
    local ty = y0 + (rowH - rth) / 2
    for k, c in ipairs(cols) do
      local x0, x1 = xs[k][1] + 4 * s, xs[k][2] - 4 * s
      local text, col, pre = c[4](r)
      if pre and x1 - x0 >= 78 * s then x0 = x0 + pre(x0, y0, rowH) end
      text = T.Fit(tostring(text or ""), x1 - x0, T.font.small)
      T.Text(c[3] == "right" and x1 or x0, ty, text, col or (k == 1 and C.text or C.muted), T.font.small,
        c[3] == "right" and "right" or nil)
    end
    if hovered and opts.tip then
      local t = opts.tip(r)
      if t then ui.SetTooltip(t) end
    end
    if clicked and opts.onClick then opts.onClick(r, i) end
  end
  ui.SetCursorScreenPos(x, top + #rows * rowH)
  ui.Dummy(1, 4 * s)
  ui.EndChild()
end

local scale = 1 -- the details' scale this frame (for cells, which are not given it)

-- The name cell: a class tag before the name.
local function nameCell(r)
  local cls = className(r.class)
  return r.name, r.name == latest.st.me and C.accent or C.text, cls and function(x0, y0, rowH)
    local _, th = T.TextSize("Ag", T.font.tiny)
    return tag(x0, y0 + (rowH - th - 2 * scale) / 2, cls, classColor(r.class), scale) + 6 * scale
  end or nil
end

-- ---------------------------------------------------------------- the details: graph

-- Only one graph is visible. Refill its six arrays instead of allocating 5,400 samples on every raid update.
-- plot.n is the sole extent, including when switching to a shorter fight.
local function smooth(list, n, k, slot)
  if not cache.buffers then cache.buffers = {} end
  local out = cache.buffers[slot] or {}
  cache.buffers[slot] = out
  local sum = 0
  for i = 1, n do
    sum = sum + (list[i] or 0)
    if i > k then sum = sum - (list[i - k] or 0) end
    out[i] = sum / math.min(i, k)
  end
  return out
end

-- The selected line is always gold. Other lines differ by both hue and pattern, even for same-class actors.
local SERIES = { { 0.40, 0.88, 0.55 }, { 0.96, 0.48, 0.68 }, { 0.78, 0.60, 1.00 }, { 1, 0.55, 0.30 }, { 0.75, 0.88, 1 } }

local function graphFrame(x0, y0, x1, y1, s)
  ui.DrawRectFilled(x0, y0, x1, y1, C.inset[1], C.inset[2], C.inset[3], C.inset[4] * 0.6, 6 * s)
  ui.DrawRect(x0, y0, x1, y1, C.ink[1], C.ink[2], C.ink[3], 0.06, 6 * s, 1)
end

-- A snapshot carries the leading five series. Only request an extra one when selecting someone outside them.
local function graphData(fd)
  local n, by = #fd.timeline, detailMetric()
  local k = sel.raw and 1 or n > 120 and 10 or 5
  if fd.plot and fd.plot.k == k and fd.plot.actor == sel.actor then return fd.plot end
  local total = smooth(fd.timeline, n, k, 0)
  local top = 1
  for i = 1, n do if total[i] > top then top = total[i] end end
  local lines, selected = {}
  for _, series in ipairs(fd.series or {}) do
    if series.name == sel.actor then
      selected = series
    else
      local slot = #lines + 1
      lines[slot] = { name = series.name, col = SERIES[slot], line = smooth(series.timeline, n, k, slot) }
    end
  end
  if not selected and n > 0 and sel.actor and P.series then selected = P.series(fd.head.id, by, sel.actor) end
  if selected and selected.timeline then
    if #lines >= 5 then lines[5] = nil end
    local slot = #lines + 1
    lines[slot] = { name = selected.name, col = C.gold, selected = true, line = smooth(selected.timeline, n, k, slot) }
  end
  local offset = fd.head.offset or 0
  local stat = STAT[by]
  local title = offset > 0 and (stat.unit .. " FROM " .. clock(offset)) or (stat.label:upper() .. " PER SECOND")
  fd.plot = { n = n, k = k, total = total, top = top * 1.1, lines = lines, offset = offset,
    title = title, actor = sel.actor, selected = selected }
  return fd.plot
end

local function showDeath(d)
  sel.tab, sel.actor = "deaths", d.victim
  sel.death = { fight = d.fight, victim = d.victim, age = d.age }
  sel.link = d.victim
  sel.allVictims, sel.healOther, sel.effectTarget, sel.mob = nil, nil, nil, nil
end

-- Keep a victim selected even if there are no heals or effects. Never silently show another player's details.
local function follow(tab, name)
  sel.tab, sel.actor, sel.link = tab, name, name
  sel.mob, sel.target, sel.ability, sel.pets, sel.targetList = nil, nil, nil, nil, nil
  sel.allVictims, sel.victimsOpen, sel.healOther, sel.heal = nil, nil, nil, "spells"
  sel.effectTarget = tab == "effects" and name or nil
  if sel.death and sel.death.victim ~= name then sel.death = nil end
  sel.from, sel.to = nil, nil
end

local function related(x, y, s, name, active)
  local function link(tab, text, width)
    if tab == active then return end
    if T.Button("##dpslink" .. tab, x, y, x + width * s, y + 21 * s, s, text,
        { tooltip = "Inspect " .. name .. (sel.death and (" at " .. clock(sel.death.age)) or "") }) then
      follow(tab, name)
    end
    x = x + (width + 5) * s
  end
  link("taken", "Taken", 56)
  link("received", "Received", 76)
  link("effects", "Effects", 62)
  link("deaths", "Deaths", 64)
end

-- Ranges include both end buckets. The table still describes the full pull, including any earlier trimmed data.
local function rangeText(fd, plot)
  if not sel.from then return end
  if not sel.to then return "Start " .. clock(sel.from) .. DOT .. "Click the last second" end
  if plot.from == sel.from and plot.to == sel.to then return plot.range end
  local total, actor = 0, 0
  for i = sel.from - plot.offset + 1, sel.to - plot.offset + 1 do
    total = total + (fd.timeline[i] or 0)
    if plot.selected then actor = actor + (plot.selected.timeline[i] or 0) end
  end
  local summary = clock(sel.from) .. " to " .. clock(sel.to) .. DOT .. "Total " .. fmt(total)
  if plot.selected then summary = summary .. DOT .. plot.selected.name .. " " .. fmt(actor) end
  plot.from, plot.to, plot.range = sel.from, sel.to, summary
  return summary
end

-- The filled area is the group. Click two seconds for an inclusive range, or a red marker for a death.
local function fightGraph(fd, x0, y0, x1, y1, s)
  graphFrame(x0, y0, x1, y1, s)
  local plot = graphData(fd)
  local n, total, top, K = plot.n, plot.total, plot.top, plot.k
  if n < 2 or fd.head.graph_omitted then
    local label = fd.head.graph_omitted and "Graph omitted to fit saved history"
      or fd.head.live and "The graph fills in as the fight goes on" or "No timeline available"
    T.Text((x0 + x1) / 2, (y0 + y1) / 2 - 7 * s, label, C.faint, T.font.small, "center")
    return
  end
  local gx0, gy0, gx1, gy1 = x0 + 10 * s, y0 + 22 * s, x1 - 50 * s, y1 - 18 * s
  local function px(i) return gx0 + (i - 1) / (n - 1) * (gx1 - gx0) end
  local function py(v) return gy1 - v / top * (gy1 - gy0) end
  if sel.from and (sel.from < plot.offset or (sel.to or sel.from) >= plot.offset + n) then
    sel.from, sel.to = nil, nil
  end
  if sel.from then
    local x = px(sel.from - plot.offset + 1)
    local stop = px((sel.to or sel.from) - plot.offset + 1)
    ui.DrawRectFilled(x - s, gy0, stop + s, gy1, C.gold[1], C.gold[2], C.gold[3], 0.20)
  end
  -- grid and labels
  for k = 0, 3 do
    local v = top * k / 3
    local y = py(v)
    ui.DrawLine(gx0, y, gx1, y, C.ink[1], C.ink[2], C.ink[3], k == 0 and 0.12 or 0.05, 1)
    if k > 0 then T.Text(gx1 + 6 * s, y - 6 * s, fmt(v), C.faint, T.font.tiny) end
  end
  local divisions = math.min(4, n - 1)
  for k = 0, divisions do
    local i = 1 + math.floor((n - 1) * k / divisions + 0.5)
    T.Text(px(i), gy1 + 3 * s, clock(i - 1 + plot.offset), C.faint, T.font.tiny, k == divisions and "right" or "center")
  end
  -- At most one segment per two design pixels. Include the final partial segment.
  local a = C.accent
  local step = K == 1 and 1 or math.max(1, math.ceil((n - 1) * 2 * s / math.max(1, gx1 - gx0)))
  local smoothed = plot.lines
  for series = 0, #smoothed do
    local line = series == 0 and total or smoothed[series].line
    local col = series == 0 and a or smoothed[series].col
    local chosen = series > 0 and smoothed[series].selected
    local alpha = (series == 0 or chosen) and 1 or 0.80
    local width = (chosen and 2.6 or series == 0 and 2 or 1.4) * s
    local xa, ya = gx0, py(line[1])
    for i = 1, n - 1, step do
      local j = math.min(n, i + step)
      local xb, yb = px(j), py(line[j])
      if series == 0 then
        ui.DrawRectGradient(xa, math.min(ya, yb), xb + 0.5, gy1, a[1], a[2], a[3], 0.30, a[1], a[2], a[3], 0.03)
      end
      ui.DrawLine(xa, ya, xb, yb, col[1], col[2], col[3], alpha, width)
      if series > 0 and not chosen and math.floor((xb - gx0) / (36 * s)) > math.floor((xa - gx0) / (36 * s)) then
        if series % 2 == 0 then ui.DrawCircleFilled(xb, yb, 2.5 * s, col[1], col[2], col[3], 1)
        else ui.DrawRectFilled(xb - 2 * s, yb - 2 * s, xb + 2 * s, yb + 2 * s, col[1], col[2], col[3], 1) end
      end
      xa, ya = xb, yb
    end
  end
  -- Always label the selected series. The tooltip holds all five names on narrow windows.
  local lx = x0 + 10 * s
  T.Text(lx, y0 + 5 * s, plot.title, C.faint, T.font.tiny)
  lx = lx + T.TextSize(plot.title, T.font.tiny) + 14 * s
  local rawX = x1 - 88 * s
  if T.Button("##dpsraw", rawX, y0 + s, x1 - 4 * s, gy0 - 2 * s, s,
      K == 1 and "Raw 1 s" or K .. " s average", { tooltip = "Switch between raw one-second totals and a moving average" }) then
    sel.raw = not sel.raw
  end
  local summary = rangeText(fd, plot)
  local right = rawX - 6 * s
  if summary then
    if T.Button("##dpsunrange", right - 47 * s, y0 + s, right, gy0 - 2 * s, s, "Clear") then sel.from, sel.to = nil, nil end
    T.Text(lx, y0 + 4 * s, T.Fit(summary, right - lx - 54 * s, T.font.tiny), C.gold, T.font.tiny)
    if ui.IsMouseHoveringRect(lx, y0, right - 48 * s, gy0) then
      ui.SetTooltip(summary .. "\nInclusive seconds, unsmoothed totals. Tables still cover the full fight.")
    end
  else
    local function key(name, col, index)
      if not index then
        ui.DrawRectFilled(lx, y0 + 9 * s, lx + 10 * s, y0 + 11 * s, col[1], col[2], col[3], 1, s)
      elseif index % 2 == 0 then
        ui.DrawCircleFilled(lx + 5 * s, y0 + 10 * s, 3 * s, col[1], col[2], col[3], 1)
      else
        ui.DrawRectFilled(lx + 2 * s, y0 + 7 * s, lx + 8 * s, y0 + 13 * s, col[1], col[2], col[3], 1)
      end
      local tw = T.Text(lx + 14 * s, y0 + 4 * s, name, C.muted, T.font.tiny)
      lx = lx + tw + 26 * s
    end
    if plot.selected then key(T.Fit(plot.selected.name, 115 * s, T.font.tiny), C.gold) end
    if lx < right - 68 * s then key("Total", C.accent) end
    for i, sm in ipairs(smoothed) do
      if not sm.selected and lx < right - 70 * s then key(T.Fit(sm.name, right - lx - 24 * s, T.font.tiny), sm.col, i) end
    end
  end
  local markerY = gy0
  for index, d in ipairs(fd.markers or {}) do
    local i = math.floor(d.age) - plot.offset + 1
    if i >= 1 and i <= n then
      local mx = px(i)
      ui.DrawLine(mx, gy0, mx, gy1, C.danger[1], C.danger[2], C.danger[3], 0.5, s)
      ui.DrawCircleFilled(mx, gy0 + 5 * s, 4 * s, C.danger[1], C.danger[2], C.danger[3], 1)
      markerY = gy0 + 11 * s
      if T.Hit("##dpsmarker" .. index, mx - 6 * s, gy0, mx + 6 * s, markerY) then showDeath(d) end
      if ui.IsItemHovered() then ui.SetTooltip(d.victim .. DOT .. clock(d.age) .. "\nOpen death recap") end
    end
  end
  -- hover: the second under the mouse
  local hit = T.Hit("##dpsrange", gx0, markerY, gx1, gy1)
  if hit or ui.IsItemHovered() then
    local mx = ui.GetMousePos()
    local i = math.max(1, math.min(n, math.floor((mx - gx0) / (gx1 - gx0) * (n - 1) + 1.5)))
    if hit then
      local sec = i - 1 + plot.offset
      if sel.from and not sel.to then sel.from, sel.to = math.min(sel.from, sec), math.max(sel.from, sec)
      else sel.from, sel.to = sec, nil end
    end
    local hx = px(i)
    ui.DrawLine(hx, gy0, hx, gy1, C.ink[1], C.ink[2], C.ink[3], 0.35, 1)
    ui.DrawCircleFilled(hx, py(total[i]), 3.5 * s, a[1], a[2], a[3], 1)
    local lines = { clock(i - 1 + plot.offset) .. "   total " .. fmt(total[i]) .. " " .. STAT[detailMetric()].unit }
    for _, sm in ipairs(smoothed) do
      ui.DrawCircleFilled(hx, py(sm.line[i]), 2.5 * s, sm.col[1], sm.col[2], sm.col[3], 1)
      lines[#lines + 1] = sm.name .. "   " .. fmt(sm.line[i])
    end
    ui.SetTooltip(table.concat(lines, "\n") .. "\n" .. (K == 1 and "Raw one-second values" or K .. "-second average")
      .. "\nClick two seconds to total the interval")
  end
end

-- The session: a bar per fight, oldest at the left; a click opens that fight.
local function sessionGraph(list, x0, y0, x1, y1, s)
  graphFrame(x0, y0, x1, y1, s)
  local stat = STAT[detailMetric()]
  T.Text(x0 + 10 * s, y0 + 5 * s, stat.unit .. " PER FIGHT", C.faint, T.font.tiny)
  local fs = list
  if #fs == 0 then return end
  local top = 1
  for _, f in ipairs(fs) do top = math.max(top, rate(f, stat.sum)) end
  top = top * 1.1
  local gx0, gy0, gx1, gy1 = x0 + 10 * s, y0 + 22 * s, x1 - 50 * s, y1 - 10 * s
  for k = 1, 3 do
    local y = gy1 - (gy1 - gy0) * k / 3
    ui.DrawLine(gx0, y, gx1, y, C.ink[1], C.ink[2], C.ink[3], 0.05, 1)
    T.Text(gx1 + 6 * s, y - 6 * s, fmt(top * k / 3), C.faint, T.font.tiny)
  end
  local slot = (gx1 - gx0) / math.max(#fs, 8)
  local bw = math.max(3 * s, math.min(slot * 0.7, 28 * s))
  for i, f in ipairs(fs) do
    local cx = gx0 + (i - 0.5) * slot
    local value = rate(f, stat.sum)
    local by = gy1 - value / top * (gy1 - gy0)
    local hit = T.Hit("##dpssg" .. f.id, cx - slot / 2, gy0, cx + slot / 2, gy1)
    local hovered = ui.IsItemHovered()
    local col = f.live and LIVE or C.accent
    if f[stat.sum] then
      ui.DrawRectGradient(cx - bw / 2, by, cx + bw / 2, gy1, col[1], col[2], col[3], hovered and 0.95 or 0.70,
        col[1], col[2], col[3], 0.20)
      ui.DrawRectFilled(cx - bw / 2, by, cx + bw / 2, by + 2 * s, col[1], col[2], col[3], 1, 1 * s)
    else
      T.Text(cx, gy1 - 14 * s, "?", C.gold, T.font.tiny, "center")
    end
    if hovered then
      ui.SetTooltip(string.format("%s%s\n%s %s%s%s%s%s\nClick to open it", f.name,
        (f.extra or 0) > 0 and (" +" .. f.extra) or "", f[stat.sum] and dps(value) or "Unknown",
        stat.unit, DOT, clock(f.duration), DOT, f.when))
    end
    if hit then
      if sel.fight == -2 then P.review("recall", { id = f.id })
      else sel.fight = f.id end
    end
  end
end

-- ---------------------------------------------------------------- the details: pages

local TABS = { { "done", "Damage" }, { "healing", "Healing", "Healing by caster" },
  { "received", "Received", "Healing by recipient" }, { "taken", "Taken", "Damage taken, by attacker and attack type" },
  { "effects", "Effects", "Observed effect uptime" }, { "support", "Support", "Cures, dispels and resurrection" },
  { "mobs", "Mobs" }, { "deaths", "Deaths", "Death Recap" } }

-- A totals tile: a caption, a big number, a line under it.
local function tile(x0, y0, x1, y1, s, caption, value, sub, col)
  ui.DrawRectFilled(x0, y0, x1, y1, C.inset[1], C.inset[2], C.inset[3], C.inset[4] * 0.6, 6 * s)
  if col then ui.DrawRectFilled(x0, y0 + 8 * s, x0 + 3 * s, y1 - 8 * s, col[1], col[2], col[3], 0.9, 2 * s) end
  T.Text(x0 + 12 * s, y0 + 7 * s, caption, C.faint, T.font.tiny)
  T.Text(x0 + 12 * s, y0 + 19 * s, value, C.text, T.font.large)
  if sub then
    local space = x1 - x0 - 28 * s - T.TextSize(caption, T.font.tiny)
    if space > 24 * s then T.Text(x1 - 10 * s, y0 + 9 * s, T.Fit(sub, space, T.font.tiny), C.muted, T.font.tiny, "right") end
  end
end

local function refreshAbilities()
  if cache.fight and cache.actor ~= sel.actor then
    cache.abilities = sel.actor and review.complete(P, P.abilities(sel.fight, sel.actor, sel.target, sel.pets)) or {}
    for _, a in ipairs(cache.abilities) do
      a.label = a.name
      if a.kind == "spell" then
        if a.name == "Spells" then a.label = "Unknown direct / proc"
        elseif a.name == "Pet: Spells" then a.label = "Pet: Unknown direct / proc" end
      end
      a.dps = a.dps or a.damage / cache.fight.head.duration
    end
    cache.actor = sel.actor
  end
end

local KINDS = { melee = "Melee", spell = "Direct", dot = "DoT", ds = "Shield" }

-- ---------------------------------------------------------------- the details: crits

local UNKNOWN = "-"
local CRIT_TILE_H, CRIT_SPLIT_H, CRIT_GAP = 50, 22, 6
local CRIT_BLOCK_H = CRIT_TILE_H + CRIT_GAP + CRIT_SPLIT_H + CRIT_GAP
local MIN_TABLE_H = 72 -- the header and two rows (table_) stay; below that the crit block gives way first

-- One player's crit figures: nil fields are unknown (a fight saved before crit damage was kept).
local function critFacts(r)
  local crits = (r.melee_crits or 0) + (r.spell_crits or 0)
  local hits = (r.melee_hits or 0) + (r.spell_hits or 0)
  local cd = r.crit_damage
  local out = { crits = crits, hits = hits, damage = cd, rate = hits > 0 and crits / hits * 100 or nil }
  if cd and r.damage > 0 then out.share = cd / r.damage * 100 end
  if cd and crits > 0 then
    out.avg = cd / crits
    local normalHits = hits - crits
    local normal = (r.crit_able_damage or 0) - cd
    if normalHits > 0 and normal > 0 then out.ratio = out.avg / (normal / normalHits) end
  end
  return out
end

local function critTile(x0, y0, x1, s, caption, value, sub, valueCol)
  ui.DrawRectFilled(x0, y0, x1, y0 + CRIT_TILE_H * s, C.ink[1], C.ink[2], C.ink[3], 0.03, 6 * s)
  ui.DrawRect(x0, y0, x1, y0 + CRIT_TILE_H * s, C.ink[1], C.ink[2], C.ink[3], 0.08, 6 * s, 1)
  local inner = x1 - x0 - 16 * s
  T.Text(x0 + 8 * s, y0 + 5 * s, T.Fit(caption, inner, T.font.tiny), C.faint, T.font.tiny)
  T.Text(x0 + 8 * s, y0 + 16 * s, T.Fit(value, inner, T.font.normal), valueCol or C.text, T.font.normal)
  if sub then T.Text(x0 + 8 * s, y0 + 34 * s, T.Fit(sub, inner, T.font.tiny), C.muted, T.font.tiny) end
end

-- Three tiles (crit damage, crit rate, average crit) and the damage split into normal and critical.
local function critBlock(x, y, w, s, r)
  local c = critFacts(r)
  local gap = CRIT_GAP * s
  local tw = (w - 2 * gap) / 3
  local known = c.damage ~= nil
  critTile(x, y, x + tw, s, "CRIT DAMAGE", known and fmt(c.damage) or UNKNOWN,
    c.share and (string.format("%.1f%%", c.share) .. " of damage") or "not kept for older fights", C.gold)
  critTile(x + tw + gap, y, x + 2 * tw + gap, s, "CRIT RATE", c.rate and string.format("%.1f%%", c.rate) or UNKNOWN,
    c.hits > 0 and (T.Thousands(c.crits) .. " of " .. T.Thousands(c.hits) .. " hits") or "no melee or direct hits")
  critTile(x + 2 * tw + 2 * gap, y, x + w, s, "AVG CRIT", c.avg and fmt(c.avg) or UNKNOWN,
    c.ratio and string.format("x%.1f a normal hit", c.ratio) or nil)
  -- the split bar
  local by = y + (CRIT_TILE_H + CRIT_GAP) * s
  local normal = known and r.damage - c.damage or nil
  T.Text(x, by, known and ("Normal " .. T.Thousands(normal)) or "Normal and critical", C.muted, T.font.tiny)
  if known then T.Text(x + w, by, "Critical " .. T.Thousands(c.damage), C.gold, T.font.tiny, "right") end
  local y0, y1 = by + 13 * s, by + CRIT_SPLIT_H * s
  ui.DrawRectFilled(x, y0, x + w, y1, C.ink[1], C.ink[2], C.ink[3], 0.05, 4 * s)
  if known and r.damage > 0 then
    local split = x + w * (normal / r.damage)
    fillBar(x, y0, split, y1, C.accent, s, 0.8)
    fillBar(split, y0, x + w, y1, C.gold, s)
  end
end

-- Group names lib/skills.lua gives a damage type that the server shares between skills.
local SHARED_SKILLS = {
  ["Eagle Strike / Tiger Claw"] = "The server reports Eagle Strike and Tiger Claw as one damage type",
  ["Kick (any)"] = "The server reports Kick, Flying Kick and Round Kick as one damage type",
}

local function abilityTip(r, hd)
  local text = string.format("%s\n%s damage (%s) in %d hits, %s on average, %s at most\n%.2f DPS over %.2f s",
    (KINDS[r.kind] or "Damage") .. DOT .. r.label, T.Thousands(r.damage), pct(r.pct), r.hits, fmt(r.avg), T.Thousands(r.max),
    r.dps, hd.duration)
  if r.crit_pct then
    text = text .. string.format("\n%s of this damage was critical (%s)", pct(r.crit_pct), T.Thousands(r.crit_damage))
  elseif r.kind == "dot" or r.kind == "ds" then
    text = text .. "\nThe server reports no crits for this kind"
  else
    text = text .. "\nCrit damage was not kept for older fights"
  end
  if r.kind == "spell" then text = text .. "\nPersonal resist notices  " .. notices(r, hd, sel.actor) end
  if SHARED_SKILLS[r.name] then text = text .. "\n" .. SHARED_SKILLS[r.name] end
  if hd.has_evidence and not hd.outgoing_partial then text = text .. "\nClick to inspect targets across this selection" end
  return text
end

local function inspectTarget(name)
  sel.target, sel.tab = name, "done"
  sel.ability, sel.targetList, sel.healOther, sel.allVictims, sel.link = nil, nil, nil, nil, nil
end

local function targetTable(x, y, w, h, s, fd, who)
  if fd.targetActor ~= sel.actor or fd.targetAbility ~= sel.ability then
    fd.targets = review.complete(P, P.targets(sel.fight, sel.actor, sel.ability, sel.pets)) or {}
    fd.targetActor, fd.targetAbility = sel.actor, sel.ability
  end
  local label = (sel.ability or "All abilities") .. DOT .. "All targets"
  T.Text(x, y, T.Fit(label, w, T.font.tiny), C.muted, T.font.tiny)
  local top = fd.targets[1] and math.max(1, fd.targets[1].damage) or 1
  table_("##dpstargets", x, y + 20 * s, w, h - 20 * s, s, fd.targets, {
    { "Target", 0, nil, function(r) return r.name end },
    { "Damage", 65, "right", function(r) return fmt(r.damage) end },
    { "Actor %", 60, "right", function(r) return pct(r.pct) end },
    { "Mob %", 55, "right", function(r) return pct(r.target_pct) end },
  }, {
    bar = function(r) return r.damage / top, C.accent end,
    tip = function(r)
      return r.name .. DOT .. fmt(r.damage) .. " damage in " .. r.hits .. " hits\n"
        .. pct(r.pct) .. " of all damage by " .. who.name .. "\n" .. pct(r.target_pct)
        .. " of all damage to " .. r.name .. "\nClick to rank players on this target"
    end,
    onClick = function(r) inspectTarget(r.name) end,
    empty = "No matching target records",
  })
end

local function abilityPanel(x, y, w, h, s, fd)
  local who
  for _, r in ipairs(fd.damage) do if r.name == sel.actor then who = r end end
  ui.DrawRectFilled(x, y, x + w, y + h, C.inset[1], C.inset[2], C.inset[3], C.inset[4] * 0.5, 6 * s)
  if not who then
    T.Text(x + w / 2, y + h / 2 - 7 * s, "Pick a player to see their abilities", C.faint, T.font.small, "center")
    return
  end
  local col = classColor(who.class)
  ui.DrawRectFilled(x + 10 * s, y + 12 * s, x + 13 * s, y + 40 * s, col[1], col[2], col[3], 1, 2 * s)
  local label = who.name .. ((who.pet or 0) > 0 and (DOT .. "Pet " .. pct(who.pet / math.max(1, who.damage) * 100)) or "")
  local links = fd.head.has_evidence and not fd.head.outgoing_partial
  T.Text(x + 20 * s, y + 6 * s, T.Fit(label, w - (links and 114 or 30) * s, T.font.normal), C.text, T.font.normal)
  if links and T.Button("##dpstargettoggle", x + w - 88 * s, y + 4 * s, x + w - 6 * s, y + 24 * s, s,
      sel.targetList and "Abilities" or "Targets") then
    sel.targetList, sel.ability = not sel.targetList, nil
  end
  if links and sel.targetList then
    return targetTable(x + 6 * s, y + 28 * s, w - 12 * s, h - 34 * s, s, fd, who)
  end
  local melee = who.accuracy and string.format("%.1f%% melee", who.accuracy)
    or (fd.head.all_total or (who.melee_hits or 0) > 0) and "Accuracy unavailable" or "No swings"
  local facts = string.format("%s%s%d crits%sPersonal resist notices  %s", melee, DOT, who.crits or 0, DOT, notices(who, fd.head, who.name))
  T.Text(x + 20 * s, y + 27 * s, T.Fit(facts, w - 30 * s, T.font.tiny), C.muted, T.font.tiny)
  if ui.IsMouseHoveringRect(x, y, x + w, y + 46 * s) then ui.SetTooltip(damageTip(who, fd.head)) end
  local tableY = y + 48 * s
  -- Crits need melee or direct hits to mean anything; a narrow panel keeps its rows instead.
  local hasHits = (who.melee_hits or 0) + (who.spell_hits or 0) > 0
  if hasHits and h - 52 * s - CRIT_BLOCK_H * s >= MIN_TABLE_H * s then
    critBlock(x + 10 * s, tableY, w - 20 * s, s, who)
    tableY = tableY + CRIT_BLOCK_H * s
  end
  local ab = cache.abilities
  local topAb = ab[1] and math.max(1, ab[1].damage) or 1
  local cols = {
    { "Ability", 0, nil, function(r) return r.label, C.text end },
    { "Damage", 54, "right", function(r) return fmt(r.damage), C.text end },
    { "DPS", 44, "right", function(r) return dps(r.dps) end },
    { "Hits", 38, "right", function(r) return tostring(r.hits) end },
    { "Crit dmg %", 76, "right", function(r)
      if r.crit_pct then return pct(r.crit_pct), C.gold end
      return UNKNOWN, C.faint
    end },
  }
  if w >= 366 * s then
    table.insert(cols, 4, { "%", 38, "right", function(r) return pct(r.pct) end })
  end
  if w >= 410 * s and notices(who, fd.head, who.name) ~= "Unavailable" then
    table.insert(cols, 4, { "Notices", 55, "right", function(r)
      return r.kind == "spell" and notices(r, fd.head, who.name) or UNKNOWN
    end })
  end
  table_("##dpsab", x + 4 * s, tableY, w - 8 * s, y + h - 4 * s - tableY, s, ab, cols, {
    bar = function(r)
      return r.damage / topAb, KIND_COLOR[r.kind] or C.accent, r.crit_pct and r.crit_pct / 100, C.gold
    end,
    tip = function(r) return abilityTip(r, fd.head) end,
    onClick = links and function(r) sel.targetList, sel.ability = true, r.name end,
    empty = "No damage",
  })
end

local HEAL_VIEW = { { "spells", "Abilities" }, { "targets", "Recipients" } }
local RECEIVED_VIEW = { { "spells", "Abilities" }, { "targets", "Healers" } }
local function heals(x, y, w, h, s, fd)
  local rows = fd[sel.tab] or {}
  local received = sel.tab == "received"
  local lw = math.floor(w * 0.46)
  local top = rows[1] and math.max(1, rows[1].value) or 1
  local function tip(r) return healTip(r, fd.head) end
  table_("##dps" .. sel.tab, x, y, lw, h, s, rows, {
    { received and "Recipient" or "Healer", 0, nil, nameCell },
    { "Heals", 55, "right", function(r) return fmt(r.value), C.text end },
    { "%", 44, "right", function(r) return pct(r.pct) end },
    { "HPS", 54, "right", function(r) return dps(r.hps), LIVE end },
  }, {
    selected = function(r) return r.name == sel.actor end,
    onClick = function(r) sel.actor, sel.healOther, sel.link, sel.death = r.name, nil, nil, nil end,
    bar = function(r) return r.value / top, classColor(r.class) end,
    tip = tip, empty = "No healing observed",
  })
  local who
  for _, r in ipairs(rows) do if r.name == sel.actor then who = r break end end
  x, w = x + lw + 10 * s, w - lw - 10 * s
  if not who then
    local empty = sel.link and "No observed healing for " .. sel.link or "Only reported heals are counted."
    T.Text(x + w / 2, y + 12 * s, T.Fit(empty, w, T.font.small), C.faint, T.font.small, "center")
    return
  end
  local info = who.name .. DOT .. who.hits .. " heals" .. DOT .. who.hot_ticks .. " HoT ticks" .. DOT .. who.crits .. " crits"
  if sel.healOther then
    info = who.name .. (received and " from " or " to ") .. sel.healOther
    if T.Button("##dpsallheals", x + w - 65 * s, y - 2 * s, x + w, y + 17 * s, s, "Show all") then
      sel.healOther = nil
    end
  end
  local labelEnd = w - (sel.healOther and 70 * s or 0)
  T.Text(x, y, T.Fit(info, labelEnd, T.font.small), C.text, T.font.small)
  if ui.IsMouseHoveringRect(x, y, x + labelEnd, y + 19 * s) then ui.SetTooltip(tip(who)) end
  local changeView = segmented("##dpshealby", x + 2 * s, y + 22 * s, x + w - 2 * s, y + 42 * s, s,
    received and RECEIVED_VIEW or HEAL_VIEW, sel.heal)
  if changeView then sel.heal, sel.healOther = changeView, nil end
  if cache.actor ~= who.name or cache.healView ~= sel.heal or cache.partner ~= sel.healOther then
    local read = sel.heal == "targets" and P.heal_targets or P.heal_spells
    cache.heals = review.complete(P, read(sel.fight, who.name, sel.tab, sel.healOther)) or {}
    cache.actor, cache.healView, cache.partner = who.name, sel.heal, sel.healOther
  end
  local sub = cache.heals
  local peak = sub[1] and math.max(1, sub[1].value) or 1
  table_("##dpsheal" .. sel.heal, x, y + 50 * s, w, h - 50 * s, s, sub, {
    { sel.heal == "spells" and "Ability" or received and "Healer" or "Recipient", 0, nil, nameCell },
    { "Total", 56, "right", function(r) return fmt(r.value), LIVE end },
    { "%", 40, "right", function(r) return pct(r.pct) end },
    { "Count", 46, "right", function(r) return tostring(r.hits) end },
    { "Max", 50, "right", function(r) return fmt(r.max) end },
  }, { bar = function(r) return r.value / peak, LIVE end, empty = "No breakdown available",
    tip = function(r) return tip(r) .. (sel.heal == "targets" and "\nClick to show spells between these two" or "") end,
    onClick = sel.heal == "targets" and function(r) sel.heal, sel.healOther = "spells", r.name end,
  })
end

-- The attackers that dealt damage, most first; cached on the fight data until it is refetched.
local function byDealt(fd)
  if not fd.by_dealt then
    fd.by_dealt = {}
    for _, m in ipairs(fd.mobs) do if (m.dealt or 0) > 0 then fd.by_dealt[#fd.by_dealt + 1] = m end end
    table.sort(fd.by_dealt, function(a, b) return a.dealt > b.dealt end)
  end
  return fd.by_dealt
end

local RESULT_LABEL = { miss = "Miss", rune = "Rune", block = "Block", parry = "Parry", dodge = "Dodge",
  riposte = "Riposte", invulnerable = "Invulnerable", other = "Other" }
local ATTACK_KIND = { melee = "Melee", spell = "Spell", dot = "DoT" }

-- The type cell: a tag for its kind, then the attack.
local function attackCell(r)
  local kind = ATTACK_KIND[r.kind] or r.kind
  return r.name .. (r.specials and #r.specials > 0 and " +" or ""), C.text, function(x0, y0, rowH)
    local _, th = T.TextSize("Ag", T.font.tiny)
    return tag(x0, y0 + (rowH - th - 2 * scale) / 2, kind, KIND_COLOR[r.kind] or C.muted, scale) + 6 * scale
  end
end

-- One attacker's damage by type and its avoided attacks. Counts only: nothing here estimates prevented damage.
local function attackers(x, y, w, h, s, fd)
  local hd, victim = fd.head, not sel.allVictims and sel.actor or nil
  local linked = hd.has_evidence and not hd.incoming_partial
  if not fd.tanks then fd.tanks = P.tanks and review.complete(P, P.tanks(hd.id)) or {} end
  local tank
  for _, r in ipairs(fd.tanks) do if r.name == victim then tank = r break end end
  local name = victim or "All victims"
  local left = x + math.min(176 * s, w * 0.29)
  if T.Button("##dpsvictim", x, y, left, y + 22 * s, s, T.Fit(name, left - x - 24 * s, T.font.small) .. "  v",
      { tooltip = "Select the actual victim, including pets" }) then sel.victimsOpen = not sel.victimsOpen end
  if T.Button("##dpsallvictims", left + 6 * s, y, left + 100 * s, y + 22 * s, s, "All victims") then
    sel.allVictims, sel.victimsOpen, sel.link, sel.death, sel.mob, victim = true, false, nil, nil, nil, nil
  end
  if victim then related(left + 108 * s, y, s, victim, "taken") end
  y, h = y + 28 * s, h - 28 * s
  if sel.victimsOpen then
    table_("##dpsvictims", x, y, w, h, s, fd.tanks, {
      { "Victim", 0, nil, function(r) return r.name end },
      { "Taken", 76, "right", function(r) return fmt(r.taken) end },
      { "3 s peak", 80, "right", function(r) return fmt(r.spike or r.peak) end },
      { "Max hit", 70, "right", function(r) return fmt(r.max) end },
      { "Failed swings", 96, "right", function(r) return fmt(r.misses) end },
    }, { empty = "No individual victim records available", selected = function(r) return victim == r.name end,
      onClick = function(r) follow("taken", r.name) end })
    return
  end
  local details
  if tank then
    local when = sel.death and (DOT .. "Death at " .. clock(sel.death.age)) or ""
    details = name .. when .. DOT .. fmt(tank.taken) .. " taken" .. DOT .. "3 s peak " .. fmt(tank.spike or tank.peak)
      .. DOT .. "Max hit " .. fmt(tank.max) .. DOT .. fmt(tank.misses) .. " failed swings"
  elseif victim then
    details = "No individual victim record for " .. victim .. ". Ranking may include pets."
  end
  if details then
    T.Text(x, y, T.Fit(details, w, T.font.small), C.text, T.font.small)
    if ui.IsMouseHoveringRect(x, y, x + w, y + 17 * s) then
      ui.SetTooltip(details .. "\nThis breakdown uses actual victims. The ranking can include merged pets.")
    end
    y, h = y + 20 * s, h - 20 * s
  end
  local list, total = byDealt(fd), hd.taken
  if victim and linked then
    if not fd.attackers or fd.victim ~= victim then
      fd.attackers, fd.victim = review.complete(P, P.attackers(hd.id, victim)) or {}, victim
    end
    list, total = fd.attackers, tank and tank.taken or 0
  elseif victim then
    T.Text(x, y, "Per-player breakdown unavailable" .. DOT .. "All victims shown below", C.gold, T.font.small)
    y, h, victim = y + 19 * s, h - 19 * s, nil
  end
  local present = false
  for _, m in ipairs(list) do if m.name == sel.mob then present = true end end
  if not present then sel.mob = list[1] and list[1].name end
  local lw = math.floor(w * 0.30)
  local top = list[1] and math.max(1, list[1].dealt) or 1
  table_("##dpsbymob", x, y, lw, h, s, list, {
    { "Attacker", 0, nil, function(r) return r.name, C.text end },
    { "Dealt", 62, "right", function(r) return fmt(r.dealt), C.text end },
    { "%", 40, "right", function(r) return pct(r.dealt / math.max(1, total) * 100) end },
  }, {
    bar = function(r) return r.dealt / top, C.danger end, empty = "No attackers",
    selected = function(r) return r.name == sel.mob end,
    onClick = function(r) sel.mob = r.name end,
  })
  x, w = x + lw + 10 * s, w - lw - 10 * s
  if not sel.mob then return end
  if cache.attacksFight ~= cache.fight or cache.attacksMob ~= sel.mob or cache.attacksVictim ~= victim then
    cache.attacks = review.complete(P, P.mob_attacks(sel.fight, sel.mob, victim)) or {}
    cache.attacksFight, cache.attacksMob, cache.attacksVictim = cache.fight, sel.mob, victim
    cache.special = nil
  end
  local rows, results = cache.attacks.rows or {}, cache.attacks.results or {}
  local hits, avoided, tries = 0, 0, 0
  for _, r in ipairs(rows) do
    hits, avoided = hits + r.hits, avoided + r.avoided
    if r.kind == "melee" then tries = tries + r.hits + r.avoided end
  end
  local info = sel.mob .. DOT .. hits .. " hits" .. DOT .. avoided .. " avoided"
  if tries > 0 then info = info .. " (" .. pct(avoided / tries * 100) .. " of melee)" end
  T.Text(x, y, T.Fit(info, w, T.font.small), C.text, T.font.small)
  local cx = x
  for _, r in ipairs(results) do
    local text = (RESULT_LABEL[r.name] or r.name) .. " " .. r.count
    local tw = T.TextSize(text, T.font.tiny) + 8 * s
    if cx + tw > x + w then break end
    cx = cx + tag(cx, y + 22 * s, text, C.muted, s) + 4 * s
  end
  local peak = rows[1] and math.max(1, rows[1].damage) or 1
  local split = cache.special
  if split then
    if T.Button("##dpsbackattacks", x, y + 44 * s, x + 96 * s, y + 64 * s, s, "All attacks") then
      cache.special = nil
    end
    T.Text(x + 104 * s, y + 48 * s, T.Fit(split.name .. DOT .. fmt(split.damage) .. " damage", w - 104 * s, T.font.small),
      C.text, T.font.small)
    table_("##dpsspecial", x, y + 70 * s, w, h - 70 * s, s, split.specials, {
      { "Attack", 0, nil, function(r) return r.name end },
      { "Damage", 70, "right", function(r) return fmt(r.damage) end },
      { "Hits", 44, "right", function(r) return tostring(r.hits) end },
      { "Max", 58, "right", function(r) return fmt(r.max) end },
    }, { bar = function(r) return r.damage / math.max(1, split.damage), C.hp end })
    return
  end
  table_("##dpsattacks", x, y + 44 * s, w, h - 44 * s, s, rows, {
    { "Type", 0, nil, attackCell },
    { "Damage", 58, "right", function(r) return fmt(r.damage), C.text end },
    { "Hits", 40, "right", function(r) return tostring(r.hits) end },
    { "Avg", 46, "right", function(r) return r.avg and fmt(math.floor(r.avg + 0.5)) or UNKNOWN end },
    { "Max", 46, "right", function(r) return fmt(r.max) end },
    { "Avoided", 56, "right", function(r) return r.kind == "melee" and tostring(r.avoided) or UNKNOWN end },
    { "Avoid %", 54, "right", function(r) return r.avoid_pct and pct(r.avoid_pct) or UNKNOWN end },
  }, {
    bar = function(r) return r.damage / peak, C.hp end, empty = "No attacks recorded",
    onClick = function(r) if r.specials and #r.specials > 0 then cache.special = r end end,
    tip = function(r)
      return r.name .. DOT .. T.Thousands(r.damage) .. " damage in " .. r.hits .. " hits" .. DOT .. pct(r.pct)
        .. " of this attacker's damage"
        .. (r.kind == "melee" and ("\nAvoided  " .. r.avoided) or "")
        .. (r.specials and #r.specials > 0 and "\nClick for special attacks" or "")
    end,
  })
end

local function effects(x, y, w, h, s, fd)
  local rows = fd.effects or {}
  if sel.effectTarget then
    if fd.effectTarget ~= sel.effectTarget then
      fd.effectTarget, fd.linkedEffects = sel.effectTarget, {}
      for _, effect in ipairs(rows) do
        if effect.target == sel.effectTarget then fd.linkedEffects[#fd.linkedEffects + 1] = effect end
      end
    end
    rows = fd.linkedEffects
    local label = sel.effectTarget .. (sel.death and (DOT .. "Death at " .. clock(sel.death.age)) or "")
    T.Text(x, y + 3 * s, T.Fit(label, w - 336 * s, T.font.small), C.text, T.font.small)
    related(x + w - 324 * s, y, s, sel.effectTarget, "effects")
    if T.Button("##dpseffectsall", x + w - 102 * s, y, x + w, y + 21 * s, s, "All targets") then
      sel.effectTarget, sel.link = nil, nil
    end
    y, h = y + 28 * s, h - 28 * s
    if sel.death then
      fd.recaps = fd.recaps or P.recaps(fd.head.id) or {}
      for _, d in ipairs(fd.recaps) do
        if d.victim == sel.death.victim and d.age == sel.death.age and d.fight == sel.death.fight then
          local fades = {}
          for _, e in ipairs(d.events) do
            if e.kind == "fade" then fades[#fades + 1] = ("%s (%.1f s before)"):format(e.ability, e.ago) end
          end
          local text = #fades > 0 and "Observed fades  " .. table.concat(fades, ", ") or "No fades observed in this recap"
          T.Text(x, y, T.Fit(text, w, T.font.small), C.gold, T.font.small)
          if ui.IsMouseHoveringRect(x, y, x + w, y + 20 * s) then ui.SetTooltip(text) end
          y, h = y + 22 * s, h - 22 * s
          break
        end
      end
    end
  end
  T.Text(x, y, "Uptime counts only the time the effect slots were visible.", C.muted, T.font.small)
  table_("##dpseffects", x, y + 24 * s, w, h - 24 * s, s, rows, {
    { "Effect", 0, nil, function(r) return r.name, C.text end },
    { "Type", 74, nil, function(r) return r.kind end },
    { "Target", 0, nil, function(r) return r.target end },
    { "Active", 74, "right", function(r) return clock(r.seconds) end },
    { "Observed", 82, "right", function(r) return clock(r.observed) end },
    { "Uptime", 62, "right", function(r) return r.pct and pct(r.pct) or UNKNOWN, LIVE end },
  }, {
    bar = function(r) return (r.pct or 0) / 100, LIVE end,
    tip = function(r)
      return string.format("%s%s%s\n%.1f of %.1f seconds observed", r.name, DOT, r.target, r.seconds, r.observed)
    end,
    empty = "No effect samples available",
  })
end

-- Recap timestamps are relative to the death. Keep the newest combat events at the top of the scroll area.
local EVENT = { hit = "Hit", heal = "Heal", fade = "Faded", gain = "Gained" }
local EVENT_COLOR = { hit = C.danger, heal = LIVE, fade = C.gold, gain = C.accent }
local function relative(ago) return ago == 0 and "0.0 s" or string.format("-%.1f s", ago) end

local function recapGraph(x, y, w, h, s, death)
  local samples = death.samples
  local pad = 10 * s
  local gx, gy = x + pad, y + 23 * s
  local gw, gh = w - 2 * pad, h - 44 * s
  graphFrame(x, y, x + w, y + h, s)
  T.Text(gx, y + 4 * s, "OBSERVED HP", C.faint, T.font.tiny)
  T.Text(gx, y + h - 17 * s, relative(death.seconds), C.muted, T.font.tiny)
  T.Text(gx + gw, y + h - 17 * s, "Death", C.muted, T.font.tiny, "right")
  ui.DrawLine(gx, gy + gh / 2, gx + gw, gy + gh / 2, C.ink[1], C.ink[2], C.ink[3], 0.12, 1)
  local mouse = ui.IsMouseHoveringRect(x, y, x + w, y + h) and ui.GetMousePos()
  local prevX, prevY, prevTime, closest, distance
  for _, sample in ipairs(samples) do
    local px = gx + gw * (1 - math.min(1, sample.ago / math.max(1, death.seconds)))
    local py = gy + gh * (1 - sample.hp / 100)
    -- Never interpolate across a gap in observation, or assume the last HP read was zero.
    if prevX and prevTime - sample.ago <= 2 then
      ui.DrawLine(prevX, prevY, px, py, LIVE[1], LIVE[2], LIVE[3], 0.85, 1.5 * s)
    end
    ui.DrawCircleFilled(px, py, 2 * s, LIVE[1], LIVE[2], LIVE[3], 1)
    if mouse and (not distance or math.abs(px - mouse) < distance) then
      distance, closest = math.abs(px - mouse), sample
    end
    prevX, prevY, prevTime = px, py, sample.ago
  end
  if closest then ui.SetTooltip(relative(closest.ago) .. DOT .. pct(closest.hp) .. " HP") end
  T.Text(gx + gw, y + 4 * s, "Last sample " .. pct(samples[#samples].hp), LIVE, T.font.tiny, "right")
end

local function recap(x, y, w, h, s, fd)
  if not fd.index or fd.deathKey ~= sel.death or fd.deathVictim ~= sel.link then
    fd.recaps = fd.recaps or P.recaps(fd.head.id) or {}
    fd.index, fd.deathKey, fd.deathVictim = not sel.link and 1 or nil, sel.death, sel.link
    -- A new death can move the selected record down in a live fight or login summary.
    if sel.death or sel.link then
      for i, d in ipairs(fd.recaps) do
        if not sel.death and d.victim == sel.link or sel.death and d.fight == sel.death.fight
            and d.victim == sel.death.victim and d.age == sel.death.age then
          fd.index = i
          break
        end
      end
    end
  end
  local deaths = fd.recaps
  T.Text(x, y + 2 * s, "Death Recap", C.text, T.font.normal)
  if #deaths == 0 or not fd.index then
    local label = sel.link and ("No death recap for " .. sel.link .. " in this selection.") or "No death recaps recorded for this selection."
    T.Text(x, y + 32 * s, label, C.faint, T.font.small)
    if sel.link and T.Button("##dpsalldeaths", x, y + 59 * s, x + 132 * s, y + 82 * s, s, "Show all deaths") then
      sel.link, sel.death = nil, nil
    end
    return
  end
  local lw = math.min(220 * s, w * 0.29)
  table_("##dpsdeaths", x, y + 31 * s, lw, h - 31 * s, s, deaths, {
    { "Victim", 0, nil, function(d) return d.victim end },
    { "Time", 55, "right", function(d) return clock(d.age) end },
  }, {
    selected = function(d) return d == deaths[fd.index] end,
    onClick = function(d, index)
      fd.index = index
      showDeath(d)
    end,
    tip = function(d) return d.victim .. DOT .. "Fight #" .. d.fight .. DOT .. clock(d.age)
      .. "\nKiller  " .. (d.killer or "Unknown") end,
  })
  local d = deaths[fd.index]
  sel.death = sel.death or { fight = d.fight, victim = d.victim, age = d.age }
  related(x + 126 * s, y, s, d.victim, "deaths")
  if T.Button("##dpsrecap", x + w - 118 * s, y, x + w, y + 24 * s, s, "Local summary",
      { tooltip = "Print this death summary in your own chat" }) then
    command("recap", fd.head.id, fd.index, d.victim, d.fight, d.age)
  end
  x, w = x + lw + 10 * s, w - lw - 10 * s
  local name = d.victim .. DOT .. "#" .. d.fight .. DOT .. clock(d.age) .. DOT .. "Killer " .. (d.killer or "unknown")
  T.Text(x, y + 3 * s, T.Fit(name, w - 126 * s, T.font.small), C.text, T.font.small)
  if ui.IsMouseHoveringRect(x, y, x + w - 126 * s, y + 24 * s) then ui.SetTooltip(name) end
  local gap = d.last_heal and string.format("Last heal %.1f s before death", d.last_heal) or "No heal in this window"
  local stats = fmt(d.damage) .. " damage" .. DOT .. fmt(d.healing) .. " healing" .. DOT .. gap
  T.Text(x, y + 32 * s, T.Fit(stats, w, T.font.small), C.muted, T.font.small)
  if ui.IsMouseHoveringRect(x, y + 28 * s, x + w, y + 50 * s) then ui.SetTooltip(stats) end
  local range = string.format("Final %.0f seconds", d.seconds) .. DOT .. "Latest first"
    .. (d.truncated and (DOT .. "Some earlier events omitted") or "")
  T.Text(x, y + 51 * s, T.Fit(range, w, T.font.tiny), d.truncated and C.gold or C.faint, T.font.tiny)
  if not d.lines then
    d.lines, d.samples = {}, {}
    local hits, first, running = {}, 1, 0
    d.peak = 0
    for _, e in ipairs(d.events) do
      if e.kind == "hit" and e.amount then
        while first <= #hits and hits[first].ago - e.ago >= 3 do
          running, first = running - hits[first].amount, first + 1
        end
        hits[#hits + 1], running = e, running + e.amount
        d.peak = math.max(d.peak, running)
      end
    end
    for _, ev in ipairs(d.events) do if ev.hp ~= nil then d.samples[#d.samples + 1] = ev end end
    for i = #d.events, 1, -1 do
      local ev = d.events[i]
      if ev.kind ~= "hp" then d.lines[#d.lines + 1] = ev end
    end
  end
  T.Text(x, y + 70 * s, "3 s peak in recap  " .. fmt(d.peak), C.gold, T.font.tiny)
  local by = y + 90 * s
  if #d.samples > 0 then
    local gh = math.min(h * 0.32, 144 * s)
    recapGraph(x, by, w, gh, s, d)
    by = by + gh + 8 * s
  end
  table_("##dpsevents" .. d.fight .. "_" .. d.age, x, by, w, y + h - by, s, d.lines, {
    { "Before", 60, nil, function(e) return relative(e.ago) end },
    { "Event", 56, nil, function(e) return EVENT[e.kind], EVENT_COLOR[e.kind] end },
    { "Source", 0, nil, function(e) return e.src or UNKNOWN end },
    { "Ability", 0, nil, function(e) return e.ability or UNKNOWN end },
    { "Amount", 70, "right", function(e) return e.amount and e.amount > 0 and fmt(e.amount) or UNKNOWN,
      EVENT_COLOR[e.kind] end },
  }, {
    empty = "No combat events observed",
    tip = function(e)
      return relative(e.ago) .. DOT .. EVENT[e.kind] .. DOT .. (e.src or UNKNOWN) .. "\n"
        .. (e.ability or UNKNOWN) .. (e.amount and e.amount > 0 and (DOT .. T.Thousands(e.amount)) or "")
    end,
  })
end

local SUPPORT_VIEWS = { { "fight", "Selection" }, { "all", "Since start" } }
local function support(x, y, w, h, s, fd)
  local view = fd and (sel.support or "fight") or "all"
  if fd then
    local choice = segmented("##dpssupport", x + 2 * s, y, x + 244 * s, y + 22 * s, s, SUPPORT_VIEWS, view)
    if choice then view, sel.support = choice, choice end
  else
    T.Text(x, y, "Support since start", C.text, T.font.normal)
  end
  local u
  if view == "all" then
    if not cache.support or cache.supportRev ~= latest.st.list_rev then
      cache.support, cache.supportRev = P.support(), latest.st.list_rev
    end
    u = cache.support
  else
    if not fd.support then fd.support = P.support(fd.head.id) end
    u = fd.support
  end
  if not u then
    T.Text(x, y + 36 * s, "No support observations recorded.", C.faint, T.font.small)
    return
  end
  local tw = (w - 16 * s) / 3
  local function stat(i, title, value, sub)
    local tx = x + (i % 3) * (tw + 8 * s)
    critTile(tx, y + (36 + (i // 3) * 58) * s, tx + tw, s, title, value, sub)
  end
  stat(0, "CURES", fmt(u.cures), "Effects removed")
  stat(1, "CAST STARTS", fmt(u.dispel_starts) .. " dispel", fmt(u.rez_starts) .. " resurrection")
  local xp = fmt(u.rez_xp) .. " XP regained"
  if u.rez_values < u.rez_regains then xp = u.rez_values == 0 and "XP unknown" or fmt(u.rez_xp) .. " XP shown" end
  stat(2, "RESURRECTION", fmt(u.rez_regains) .. " XP returns", xp)
  stat(3, "OBSERVED MANA DROP", u.mana_drop and fmt(u.mana_drop) or UNKNOWN, "Net decreases observed")
  stat(4, "DAMAGE / MANA", u.damage_per_mana and string.format("%.2f", u.damage_per_mana) or UNKNOWN)
  stat(5, "HEALING / MANA", u.healing_per_mana and string.format("%.2f", u.healing_per_mana) or UNKNOWN)
  T.Text(x, y + 159 * s, "A cast may fail. Mana readings include regeneration.", C.muted, T.font.small)
  table_("##dpssupportcasts", x, y + 188 * s, w, h - 188 * s, s, u.attempts or {}, {
    { "Ability", 0, nil, function(a) return a.name end },
    { "Type", 135, nil, function(a) return a.kind == "rez" and "Resurrection" or "Dispel" end },
    { "Cast starts", 96, "right", function(a) return fmt(a.count) end },
  }, { empty = "No cast starts observed" })
end

local refreshFight
local PET_MODES = { { "saved", "As saved" }, { "merged", "Owners" }, { "separate", "Split pets" } }
local function fightPage(x, y, w, h, s)
  local fd = cache.fight
  if not fd then
    if sel.tab == "support" then return support(x, y, w, h, s) end
    T.Text(x + w / 2, y + h / 2 - 20 * s, "No fights yet", C.muted, T.font.large, "center")
    T.Text(x + w / 2, y + h / 2 + 6 * s, "Fights show here as you have them, newest first.", C.faint, T.font.small, "center")
    return
  end
  local hd = fd.head
  local _, th = T.TextSize("Ag", T.font.large)
  local title = hd.name .. ((hd.extra or 0) > 0 and ("  +" .. hd.extra .. " more") or "")
  local right = x + w
  local function action(id, label, width, hint)
    local left = right - width * s
    local hit = T.Button(id, left, y, right, y + 24 * s, s, label, { tooltip = hint })
    right = left - 6 * s
    return hit
  end
  local prefs = cache.review and cache.review.prefs or {}
  if action("##dpsexport", "Export", 66, "Save this selection locally with your report options") then
    command("export", hd.id, review.options(sel, detailMetric(), prefs.focus, prefs))
  end
  if action("##dpsreport", "Report", 66, "Print this selection in your own chat") then
    command("report", hd.id, review.options(sel, detailMetric(), prefs.focus, prefs))
  end
  if hd.live then
    if action("##dpsend", "End fight", 82, "End this fight now (/dps end)") then command("end") end
  elseif hd.archived or hd.id == -2 then
    if action("##dpsbrowse", "Library", 72, "Browse saved fights and compare pulls") then sel.page = "library" end
  elseif hd.id <= 0 then
    if action("##dpsreset", "Reset rates", 92, "Count platinum and AA from now (/dps reset)") then
      command("reset_rates")
    end
  else
    local confirm = cache.deleting == hd.id and armedUntil(cache.deleteUntil)
    if action("##dpsdel", confirm and "Confirm" or "Delete", 70, "Forget this recent fight") then
      if confirm then
        if command("delete", hd.id) then sel.fight = nil end
        cache.deleting = nil
      else
        cache.deleting, cache.deleteUntil = hd.id, clockNow() + 5
      end
    end
    if action("##dpssave", "Save", 56, "Keep a separate snapshot in Library, even after Clear history") then
      P.review("save", { id = hd.id })
    end
    local older = cache.older[hd.id]
    if older and older.login and hd.login then
      local armed = cache.merge == hd.id and cache.with == older.id and armedUntil(cache.untilTime)
      local duration = hd.last_ms and older.start_ms and math.max(1, (hd.last_ms - older.start_ms) / 1000)
      local timing = duration and ("Merge time " .. clock(duration) .. " including gap") or "Includes the gap"
      if armed then title = timing end
      if action("##dpsmerge", armed and "Confirm" or "Merge", 72,
          timing .. "\n" .. older.name .. DOT .. older.when) then
        if armed then
          command("merge", hd.id)
          cache.merge = nil
        else
          cache.merge, cache.with, cache.untilTime = hd.id, older.id, clockNow() + 5
        end
      end
    end
  end
  T.Text(x, y, T.Fit(title, right - x, T.font.large), C.text, T.font.large)
  local bits = { scope(hd) }
  if hd.id <= 0 then
    bits[#bits + 1] = (hd.count or 0) .. " fights"
    bits[#bits + 1] = clock(hd.duration) .. " of fighting"
  else
    bits[#bits + 1] = hd.archived and hd.key or "#" .. hd.id
    bits[#bits + 1] = clock(hd.duration)
    if hd.target and hd.target ~= "" then bits[#bits + 1] = "Focus " .. hd.target end
    if hd.zone and hd.zone ~= "" then bits[#bits + 1] = hd.zone end
    if hd.when and hd.when ~= "" then bits[#bits + 1] = hd.when end
  end
  if (hd.kills or 0) > 0 then bits[#bits + 1] = hd.kills .. (hd.kills == 1 and " kill" or " kills") end
  if (hd.deaths or 0) > 0 then bits[#bits + 1] = hd.deaths .. (hd.deaths == 1 and " death" or " deaths") end
  local subtitle = table.concat(bits, DOT)
  T.Text(x, y + th + 3 * s, T.Fit(subtitle, w, T.font.small), hd.live and LIVE or C.muted, T.font.small)
  if ui.IsMouseHoveringRect(x, y + th + 3 * s, x + w, y + th + 22 * s) then
    ui.SetTooltip(title .. "\n" .. subtitle)
  end

  local tabY = y + th + 26 * s
  local tab = segmented("##dpstab", x + 2 * s, tabY, x + w - 2 * s, tabY + 22 * s, s, TABS, sel.tab,
    w < 660 * s and T.font.tiny or T.font.small)
  if tab then
    sel.tab = tab
    sel.link, sel.death, sel.target, sel.pets, sel.ability, sel.targetList = nil, nil, nil, nil, nil, nil
    sel.allVictims, sel.victimsOpen, sel.effectTarget, sel.healOther = nil, nil, nil, nil
    sel.from, sel.to = nil, nil
    refreshFight()
    fd = cache.fight
    if not fd then return end
    hd = fd.head
  end
  local ty = tabY + 34 * s
  if sel.tab == "deaths" then return recap(x, ty, w, y + h - ty, s, fd) end
  if sel.tab == "effects" then return effects(x, ty, w, y + h - ty, s, fd) end
  if sel.tab == "support" then return support(x, ty, w, y + h - ty, s, fd) end

  local stat = STAT[detailMetric()]
  local note = healingNote(hd, stat)
  if note then
    T.Text(x, ty, T.Fit(note, w, T.font.small), C.gold, T.font.small)
    if ui.IsMouseHoveringRect(x, ty, x + w, ty + 18 * s) then ui.SetTooltip(note) end
    if not hd.healing then return end
    ty = ty + 22 * s
  end
  if sel.tab == "done" and (hd.has_evidence or sel.target or sel.pets) then
    local filtered = sel.target or sel.pets
    local label = sel.target and ("View  " .. sel.target) or "View target"
    if T.Button("##dpsviewtarget", x, ty, x + 158 * s, ty + 22 * s, s, T.Fit(label, 138 * s, T.font.small),
        { tooltip = label .. "\nChange the damage view without changing capture" }) then
      sel.tab, sel.pets, sel.target = "mobs", nil, nil
      sel.targetList, sel.ability = nil, nil
      return
    end
    if filtered and T.Button("##dpsresetview", x + 164 * s, ty, x + 244 * s, ty + 22 * s, s, "Reset view") then
      inspectTarget(nil)
      sel.pets = nil
      return
    end
    if hd.has_evidence and not hd.outgoing_partial then
      local mode = segmented("##dpspetby", x + w - 307 * s, ty + s, x + w - 2 * s, ty + 21 * s, s,
        PET_MODES, sel.pets or "saved")
      if mode then
        sel.pets, sel.targetList, sel.ability = mode ~= "saved" and mode or nil, nil, nil
        return
      end
    else
      T.Text(x + w, ty + 4 * s, "Per-target breakdown unavailable", C.gold, T.font.small, "right")
    end
    ty = ty + 29 * s
    if hd.projection_error then
      T.Text(x, ty, hd.projection_error, C.gold, T.font.small)
      return
    end
  elseif sel.tab == "received" and sel.actor then
    local label = sel.actor .. (sel.death and (DOT .. "Death at " .. clock(sel.death.age)) or "")
    T.Text(x, ty + 2 * s, T.Fit(label, w - 220 * s, T.font.small), C.text, T.font.small)
    related(x + w - 210 * s, ty, s, sel.actor, "received")
    ty = ty + 28 * s
  elseif sel.tab == "mobs" then
    local canFilter = hd.has_evidence and not hd.outgoing_partial
    T.Text(x, ty, canFilter and "Select a mob to rank damage against it. Capture stays unchanged."
      or "Per-target breakdown unavailable", canFilter and C.muted or C.gold, T.font.small)
    ty = ty + 22 * s
  end
  local total, mine = hd[stat.sum] or 0, hd[stat.mine] or 0
  local tw = (w - 3 * 10 * s) / 4
  local tiles = {
    { stat.label:upper(), fmt(total), nil, C.accent },
    { "TOTAL " .. stat.unit, dps(rate(hd, stat.sum)), nil, C.accent },
    { "YOUR " .. stat.unit, dps(rate(hd, stat.mine)), total > 0 and pct(mine / total * 100) or nil, C.gold },
    sel.tab == "taken" and { "HEALING", hd.healing and fmt(hd.healing) or UNKNOWN, hd.healing_partial and "Partial", LIVE }
      or { "DAMAGE TAKEN", fmt(hd.taken), nil, C.hp },
  }
  for i, t in ipairs(tiles) do
    local x0 = x + (i - 1) * (tw + 10 * s)
    tile(x0, ty, x0 + tw, ty + 50 * s, s, t[1], t[2], t[3], t[4])
  end

  -- for the session: platinum and AA, per hour
  if (hd.id == 0 or hd.id == -1) and latest.st.rates and not hd.all_total then
    local r = latest.st.rates
    ty = ty + 60 * s
    local since = "since " .. r.since
    local more = {
      { "PLATINUM", plat(r.plat), (r.sales or 0) > 0 and (plat(r.looted) .. " loot" .. DOT .. plat(r.sold) .. " sold")
        or (r.loots .. (r.loots == 1 and " loot" or " loots")), C.platinum },
      { "PLATINUM / HOUR", r.plat_hour and plat(r.plat_hour) or "-", since, C.platinum },
      { "AA GAINED", aa(r.aa), clock(r.seconds), C.aa or C.gold },
      { "AA / HOUR", r.aa_hour and aa(r.aa_hour) or "-", since, C.aa or C.gold },
    }
    for i, t in ipairs(more) do
      local x0 = x + (i - 1) * (tw + 10 * s)
      tile(x0, ty, x0 + tw, ty + 50 * s, s, t[1], t[2], t[3], t[4])
    end
  end

  -- the graph
  local gy = ty + 60 * s
  local gh = math.max(84 * s, math.min(170 * s, h * 0.30, y + h - gy - (sel.tab == "taken" and 230 or 210) * s))
  if hd.all_total then
    gh = 21 * s
    local info = "All targets " .. fmt(hd.all_total) .. DOT .. "Timeline unavailable for this view"
    T.Text(x, gy + 2 * s, info, C.muted, T.font.small)
  elseif hd.id <= 0 then sessionGraph(cache.groups[hd.id].fights, x, gy, x + w, gy + gh, s)
  else fightGraph(fd, x, gy, x + w, gy + gh, s) end

  -- the tables
  local by = gy + gh + 12 * s
  local bh = y + h - by
  if sel.tab == "done" then
    local lw = w * 0.46
    local topV = fd.damage[1] and math.max(1, fd.damage[1].damage) or 1
    table_("##dpsdone", x, by, lw, bh, s, fd.damage, {
      { "Name", 0, nil, nameCell },
      { "Damage", 70, "right", function(r) return fmt(r.damage), C.text end },
      { "%", 44, "right", function(r) return pct(r.pct) end },
      { "DPS", 62, "right", function(r) return dps(r.dps), C.text end },
    }, {
      selected = function(r) return r.name == sel.actor end,
      onClick = function(r)
        sel.actor, sel.ability = r.name, nil
        refreshAbilities()
      end,
      bar = function(r) return r.damage / topV, classColor(r.class) end,
      tip = function(r) return damageTip(r, hd) end,
      empty = "No damage done",
    })
    abilityPanel(x + lw + 10 * s, by, w - lw - 10 * s, bh, s, fd)
  elseif sel.tab == "healing" or sel.tab == "received" then
    heals(x, by, w, bh, s, fd)
  elseif sel.tab == "taken" then
    attackers(x, by, w, bh, s, fd)
  else
    local topM = fd.mobs[1] and math.max(1, fd.mobs[1].taken) or 1
    table_("##dpsmobs", x, by, w, bh, s, fd.mobs, {
      { "Mob", 0, nil, function(r) return r.name, C.text end },
      { "Damage taken", 100, "right", function(r) return fmt(r.taken), C.text end },
      { "%", 50, "right", function(r) return pct(hd.total > 0 and r.taken / hd.total * 100 or 0) end },
      { "Dealt", 80, "right", function(r) return fmt(r.dealt) end },
      { hd.id <= 0 and "Kills" or "Status", 150, "right", function(r)
        if r.ambiguous then return (r.kills or 0) .. " kills (same name)", C.gold end
        if hd.id <= 0 then return tostring(r.kills or 0), (r.kills or 0) > 0 and C.text or C.faint end
        if r.killed then return r.killer and ("Slain by " .. r.killer) or "Slain", { 0.40, 0.88, 0.55, 1 } end
        return "No kill seen", C.faint
      end },
    }, { bar = function(r) return r.taken / topM, C.accent end, empty = "No mobs",
      onClick = hd.has_evidence and not hd.outgoing_partial and function(r) inspectTarget(r.name) end,
      tip = function(r) return r.name .. (r.ambiguous and "\nEnemies with the same name are grouped." or "") end,
    })
  end
end

local SCOPES = {
  { "group", "Group", "You and your group" },
  { "raid", "Raid", "You and the members of your raid" },
  { "everyone", "Everyone", "All visible players, including bystanders" },
}

local function sectionHeader(x, y, w, s, title)
  T.Text(x, y, title, C.text, T.font.large)
  if T.Button("##dpsback", x + w - 108 * s, y, x + w, y + 24 * s, s, "Back to fights") then
    sel.page = "fight"
  end
end

local PRESETS = {
  { "compact", "Compact", "Damage, six rows and the hourly rates" },
  { "tank", "Tank", "Incoming damage alongside healing received" },
  { "healer", "Healer", "Healing alongside damage taken" },
}
local SECOND = { { "off", "Off" }, table.unpack(METRICS) }
local FONTS = { { "tiny", "Small" }, { "small", "Default" }, { "normal", "Large" } }
local NAMES = { { "name", "Names" }, { "class", "Class only" }, { "masked", "Masked" } }
local SAMPLE = {
  { name = "Windward", class = 6, value = 82300, pct = 23, rank = 1 },
  { name = "Brook", class = 6, value = 68400, pct = 19, rank = 2 },
  { name = "Cairn", class = 1, value = 12500, pct = 3, rank = 17 },
}
local SAMPLE_HEAD = { duration = 30 }

local function settingsPage(x, y, w, h, s)
  local S = latest.st.settings
  sectionHeader(x, y, w, s, "Settings")
  if latest.st.version then T.Text(x + 105 * s, y + 4 * s, latest.st.version, C.muted, T.font.small) end
  ui.SetCursorScreenPos(x, y + 32 * s)
  ui.BeginChild("##dpssettingsbody", w, h - 32 * s, false, ui.WindowFlags.NoBackground)
  local yy = select(2, ui.GetCursorScreenPos())
  local cx, edge = x + 158 * s, x + w - 20 * s
  local function section(label)
    T.Text(x, yy + 3 * s, label, C.accent, T.font.tiny)
    ui.DrawLine(cx, yy + 9 * s, edge, yy + 9 * s, C.ink[1], C.ink[2], C.ink[3], 0.12, 1)
    yy = yy + 22 * s
  end
  local function row(label)
    T.Text(x, yy + 3 * s, label, C.text, T.font.small)
    ui.SetCursorScreenPos(cx, yy)
  end
  local function slider(label, key, lo, hi, units)
    row(label)
    ui.SetNextItemWidth(math.min(280 * s, edge - cx))
    local v, changed = ui.SliderInt("##dps" .. key, S[key], lo, hi, S[key] .. " " .. units)
    if changed then change(key, v) end
    yy = yy + 31 * s
  end
  section("CAPTURE")
  row("Who counts")
  local who = segmented("##dpswho", cx, yy, edge, yy + 21 * s, s, SCOPES, S.who)
  if who then change("who", who) end
  yy = yy + 29 * s
  if S.who == "raid" and (latest.st.scope ~= "raid" or not latest.st.raid_available) then
    T.Text(cx, yy, "No raid roster available. Counting your group.", C.gold, T.font.small)
    yy = yy + 21 * s
  end
  row("Target filter")
  local focused = latest.st.target and latest.st.target ~= ""
  if T.Button("##dpsfocus", cx, yy, cx + 114 * s, yy + 23 * s, s, "Focus target",
      { tooltip = "Count fights against your currently targeted NPC" }) then command("focus") end
  if T.Button("##dpsunfocus", cx + 120 * s, yy, cx + 214 * s, yy + 23 * s, s, "All targets",
      { enabled = focused }) then command("unfocus") end
  T.Text(cx + 223 * s, yy + 4 * s, T.Fit(focused and latest.st.target or "All targets", edge - cx - 223 * s, T.font.small),
    focused and C.gold or C.muted, T.font.small)
  yy = yy + 31 * s
  row("Pets")
  local v, changed = ui.Checkbox("Merge pets into their owners##dpspets", S.merge_pets == true)
  if changed then change("merge_pets", v) end
  yy = yy + 31 * s
  slider("Idle timeout", "idle", 2, 60, "seconds")
  if S.recap_seconds then slider("Death recap", "recap_seconds", 10, 60, "seconds") end
  section("METER")
  row("Role preset")
  local preset = segmented("##dpspreset", cx, yy, edge, yy + 21 * s, s, PRESETS)
  if preset then
    change("metric", preset == "tank" and "taken" or preset == "healer" and "healing" or "damage")
    change("secondary", preset == "tank" and "received" or preset == "healer" and "taken" or "off")
    change("show_rates", preset == "compact")
    change("pin_me", true)
    change("rows", 6)
  end
  yy = yy + 31 * s
  row("Second meter")
  local second = segmented("##dpssecondmetric", cx, yy, edge, yy + 21 * s, s, SECOND, S.secondary or "off", T.font.tiny)
  if second then change("secondary", second) end
  yy = yy + 31 * s
  if S.secondary == S.metric then
    T.Text(cx, yy, "Hidden while both meters show the same metric.", C.gold, T.font.small)
    yy = yy + 22 * s
  end
  row("Show")
  local view = segmented("##dpsmode", cx, yy, edge, yy + 21 * s, s, VIEWS, S.view)
  if view then change("view", view) end
  yy = yy + 31 * s
  slider("Maximum bars", "rows", 3, 12, "players")
  row("My rank")
  v, changed = ui.Checkbox("Always show me##dpspin", S.pin_me ~= false)
  if changed then change("pin_me", v) end
  yy = yy + 31 * s
  row("Bar text size")
  local font = segmented("##dpsfont", cx, yy, edge, yy + 21 * s, s, FONTS, S.meter_font or "small")
  if font then change("meter_font", font) end
  yy = yy + 31 * s
  row("Compact names")
  local names = segmented("##dpsnames", cx, yy, edge, yy + 21 * s, s, NAMES, S.meter_names or "name")
  if names then change("meter_names", names) end
  yy = yy + 31 * s
  row("Columns")
  local function column(key, title, i, another)
    ui.SetCursorScreenPos(cx + (edge - cx) * i / 3, yy)
    local value, edited = ui.Checkbox(title .. "##dps" .. key, S[key] ~= false)
    if edited and (value or another) then change(key, value) end
  end
  column("meter_rate", "Rate", 0, S.meter_amount ~= false or S.meter_share ~= false)
  column("meter_amount", "Total", 1, S.meter_rate ~= false or S.meter_share ~= false)
  column("meter_share", "Share", 2, S.meter_rate ~= false or S.meter_amount ~= false)
  yy = yy + 31 * s
  row("Raid preview")
  -- The sample does not enter the fight model or handle clicks. Reflect pinning even with no real data.
  SAMPLE[3].name = latest.st.me or "You"
  for i, sample in ipairs(SAMPLE) do
    if i ~= 3 or S.pin_me ~= false then
      meterRow(i, sample, cx, yy, math.min(edge, cx + 280 * s), yy + ROW_H * s, s, SAMPLE[1].value, SAMPLE_HEAD)
      yy = yy + (ROW_H + 3) * s
    end
  end
  yy = yy + 5 * s
  row("Hourly rates")
  v, changed = ui.Checkbox("Show platinum and AA per hour##dpsrates", S.show_rates ~= false)
  if changed then change("show_rates", v) end
  yy = yy + 31 * s
  row("Charm")
  v, changed = ui.Checkbox("Show a floating timer while a charm is active##dpscharmtimer", S.charm_timer == true)
  if changed then change("charm_timer", v) end
  yy = yy + 31 * s
  section("HISTORY")
  slider("Fights kept", "history", 5, 60, "fights")
  row("Reset")
  if T.Button("##dpsresetrates", cx, yy, cx + 126 * s, yy + 24 * s, s, "Reset hourly rates",
      { tooltip = "Restart platinum and AA only" }) then command("reset_rates") end
  local armed = armedUntil(cache.clearAt)
  if T.Button("##dpsclear", cx + 136 * s, yy, cx + 278 * s, yy + 24 * s, s,
      armed and "Confirm clear" or "Clear history",
      { danger = true, tooltip = "Forget fights, charm history and support observations" }) then
    if armed then
      command("clear")
      sel.fight, cache.clearAt, cache.charm, cache.support = nil, nil, nil, nil
    else
      cache.clearAt = clockNow() + 5
    end
  end
  yy = yy + 34 * s
  ui.SetCursorScreenPos(x, yy)
  ui.PushTextWrapPos(edge - ui.GetWindowPos())
  ui.TextColored(C.faint[1], C.faint[2], C.faint[3], 1,
    "Changing the roster scope or target starts a new segment. Login includes retained fights from this login. "
    .. "History includes earlier logins. The oldest fights drop off first.\n"
    .. "Capture depends on combat messages the server sends, range and filters. Hailstone supplies full hit "
    .. "sentences before shortening them for display. Pet spells and procs count when reported.")
  ui.PopTextWrapPos()
  ui.EndChild()
end

local function capturePage(x, y, w, h, s)
  sectionHeader(x, y, w, s, "Capture")
  local now = clockNow()
  if now - cache.diagnosticAt >= 0.5 then
    cache.diagnostics = P.diagnostics() or {}
    cache.diagnosticAt = now
  end
  wakeIn(cache.diagnosticAt + 0.5 - now) -- draw again when the next poll is due
  local focus = latest.st.target and latest.st.target ~= "" and latest.st.target or "All targets"
  local info = "Since script start" .. DOT .. "Now counting " .. capturing() .. DOT .. focus
  T.Text(x, y + 34 * s, T.Fit(info, w, T.font.normal), C.text, T.font.normal)
  T.Text(x, y + 58 * s, "Only messages received by this client can appear here.", C.muted, T.font.small)
  table_("##dpsdiagnostics", x, y + 84 * s, w, h - 84 * s, s, cache.diagnostics, {
    { "Category", 0, nil, function(r) return r.name, C.text end },
    { "Events", 88, "right", function(r) return T.Thousands(r.count) end },
    { "Amount", 120, "right", function(r) return T.Thousands(r.damage) end },
  }, { empty = "No combat lines yet" })
end

-- ---------------------------------------------------------------- the details: charm observations

local CHARM_VIEWS = { { "history", "History" }, { "groups", "By pet and spell" } }
local ENDS = { ["break"] = "Broke", death = "Died", zone = "Zoned", logout = "Logout",
  unknown = "Unknown", refresh = "Replaced" }

local function charmTime(r)
  return clock(r.duration) .. " elapsed" .. DOT .. (r.remaining and clock(r.remaining) .. " left" or "Time left unknown")
end

local function charmTip(r)
  local label = r.name .. DOT .. r.spell
  if r.count then
    label = label .. string.format("\n%d observed charms%s%d breaks\nShortest %s%sLongest %s",
      r.count, DOT, r.breaks, clock(r.shortest), DOT, clock(r.longest))
  else
    label = label .. "\n" .. (r.zone or "") .. DOT .. (ENDS[r.reason] or "Active")
      .. DOT .. clock(r.duration) .. " observed"
  end
  return label .. "\n" .. T.Thousands(r.damage) .. " damage" .. DOT .. dps(r.dps) .. " DPS"
    .. DOT .. T.Thousands(r.taken) .. " taken\n" .. clock(r.downtime) .. " observed downtime"
end

local function charmPage(x, y, w, h, s)
  sectionHeader(x, y, w, s, "Charm tracker")
  local now = clockNow()
  if not cache.charm or now - cache.charmAt >= 0.5 then
    cache.charm, cache.charmAt = P.charm(), now
  end
  wakeIn(cache.charmAt + 0.5 - now) -- draw again when the next poll is due
  local c = cache.charm
  if not c then return end
  local r = c.current
  local cy = y + 36 * s
  graphFrame(x, cy, x + w, cy + 72 * s, s)
  liveDot(x + 15 * s, cy + 17 * s, s, r ~= nil)
  local title = r and (r.name .. DOT .. r.spell) or "No active charm observed"
  T.Text(x + 28 * s, cy + 8 * s, T.Fit(title, w - 184 * s, T.font.normal), r and LIVE or C.text, T.font.normal)
  local times = r and charmTime(r) or c.gap and ("Since the last break or death  " .. clock(c.gap))
    or "Tracking starts when the client sees your pet's charm effect."
  T.Text(x + 28 * s, cy + 29 * s, T.Fit(times, w - 40 * s, T.font.small), C.text, T.font.small)
  if r then
    local stats = fmt(r.damage) .. " damage" .. DOT .. dps(r.dps) .. " DPS" .. DOT .. fmt(r.taken) .. " taken"
    T.Text(x + 28 * s, cy + 49 * s, stats, C.muted, T.font.small)
    if ui.IsMouseHoveringRect(x, cy, x + w - 160 * s, cy + 72 * s) then ui.SetTooltip(charmTip(r)) end
  end
  local timer = latest.st.settings.charm_timer
  if T.Button("##dpstimer", x + w - 148 * s, cy + 6 * s, x + w - 8 * s, cy + 30 * s, s,
      timer and "Timer on" or "Timer off", { primary = timer, tooltip = "Float a timer while your pet is charmed" }) then
    change("charm_timer", not timer)
  end
  T.Text(x, y + 120 * s, "FINISHED CHARMS" .. DOT .. "Across retained observations", C.faint, T.font.tiny)
  local gap, tw = 8 * s, (w - 24 * s) / 4
  local function stat(i, label, value, sub)
    local tx = x + (i % 4) * (tw + gap)
    critTile(tx, y + (140 + (i // 4) * 58) * s, tx + tw, s, label, value, sub)
  end
  stat(0, "CHARMS", tostring(c.count), c.breaks .. " breaks")
  stat(1, "AVERAGE", c.count > 0 and clock(c.average) or UNKNOWN)
  stat(2, "SHORTEST", c.count > 0 and clock(c.shortest) or UNKNOWN)
  stat(3, "LONGEST", c.count > 0 and clock(c.longest) or UNKNOWN)
  stat(4, "UPTIME", clock(c.uptime))
  stat(5, "DOWNTIME", clock(c.downtime), "Between charms")
  stat(6, "DAMAGE", fmt(c.damage), dps(c.dps) .. " DPS")
  stat(7, "TAKEN", fmt(c.taken))
  local v = segmented("##dpscharmby", x + 2 * s, y + 262 * s, x + 276 * s, y + 284 * s, s, CHARM_VIEWS, sel.charm)
  if v then sel.charm = v end
  local groups = sel.charm == "groups"
  table_("##dpscharm" .. sel.charm, x, y + 298 * s, w, h - 298 * s, s, c[sel.charm], {
    { "Pet", 0, nil, function(a) return a.name, C.text end },
    { "Spell", 0, nil, function(a) return a.spell end },
    { groups and "Count" or "End", 66, "right", function(a) return a.count or ENDS[a.reason] end },
    { groups and "Breaks" or "Gap", 60, "right", function(a) return a.breaks or clock(a.downtime) end },
    { groups and "Avg" or "Held", 60, "right", function(a) return clock(a.average or a.duration), LIVE end },
    { "Damage", 68, "right", function(a) return fmt(a.damage), C.text end },
    { "DPS", 54, "right", function(a) return dps(a.dps) end },
    { "Taken", 60, "right", function(a) return fmt(a.taken) end },
  }, { tip = charmTip, empty = "Finished charms will appear here." })
end

-- ---------------------------------------------------------------- the details: the list down the left

local function card(f, x0, y0, x1, y1, s, on)
  local hit = T.Hit("##dpsfight" .. f.id, x0, y0, x1, y1)
  local hovered = ui.IsItemHovered()
  local a = C.accent
  if on then
    ui.DrawRectFilled(x0, y0, x1, y1, a[1], a[2], a[3], 0.16, 6 * s)
    ui.DrawRectFilled(x0, y0 + 8 * s, x0 + 3 * s, y1 - 8 * s, a[1], a[2], a[3], 1, 2 * s)
  elseif hovered then
    ui.DrawRectFilled(x0, y0, x1, y1, C.ink[1], C.ink[2], C.ink[3], 0.06, 6 * s)
  end
  local px = x0 + 12 * s
  local right = f.id <= 0 and ((f.count or 0) .. " fights") or clock(f.duration)
  local rw = T.TextSize(right, T.font.tiny)
  local name = f.name .. ((f.extra or 0) > 0 and (" +" .. f.extra) or "")
  T.Text(px, y0 + 7 * s, T.Fit(name, x1 - px - rw - 14 * s, T.font.normal), on and C.text or C.text, T.font.normal)
  T.Text(x1 - 8 * s, y0 + 9 * s, right, C.faint, T.font.tiny, "right")
  local stat = STAT[detailMetric()]
  local info = sel.tab == "deaths" and (tostring(f.deaths or 0) .. " deaths")
    or not f[stat.sum] and "Not recorded"
    or fmt(f[stat.sum]) .. DOT .. dps(rate(f, stat.sum)) .. " " .. stat.unit
  T.Text(px, y0 + 26 * s, T.Fit(info, x1 - px - 62 * s, T.font.small), C.muted, T.font.small)
  if f.live then
    local p = 0.6 + 0.4 * math.sin(animClock() * 4)
    T.Text(x1 - 8 * s, y0 + 27 * s, "LIVE", { 0.40, 0.88, 0.55, 1 }, T.font.tiny, "right", p)
  elseif f.id > 0 then
    T.Text(x1 - 8 * s, y0 + 27 * s, f.ago, C.faint, T.font.tiny, "right")
  end
  if hovered and f.id <= 0 then
    ui.SetTooltip((f.id == -1 and VIEWS[2][3] or VIEWS[3][3]) .. "\n" .. clock(f.duration) .. " of fighting")
  elseif hovered then
    ui.SetTooltip(string.format("%s%s\n%s%s%s%s%s", f.name, (f.extra or 0) > 0 and (" and " .. f.extra
      .. " more") or "", f.zone ~= "" and (f.zone .. DOT) or "", f.when, DOT, clock(f.duration) .. DOT, info))
  end
  return hit
end

local function sidebar(x, y, w, h, s)
  ui.DrawRectFilled(x, y, x + w, y + h, C.inset[1], C.inset[2], C.inset[3], C.inset[4] * 0.6, 8 * s)
  T.Text(x + 12 * s, y + 9 * s, "FIGHTS", C.faint, T.font.tiny)
  T.Text(x + w - 12 * s, y + 9 * s, tostring(latest.st.saved or 0) .. " recent on disk", C.faint, T.font.tiny, "right")
  local cardH = 46 * s
  local yy = y + 26 * s
  for id = -1, 0 do
    if card(cache.groups[id], x + 6 * s, yy, x + w - 6 * s, yy + cardH, s,
        sel.page == "fight" and sel.fight == id) then
      sel.fight, sel.page = id, "fight"
    end
    yy = yy + cardH + 6 * s
  end
  ui.DrawLine(x + 12 * s, yy - 3 * s, x + w - 12 * s, yy - 3 * s, C.ink[1], C.ink[2], C.ink[3], 0.08, 1)
  local footH = 160 * s
  ui.SetCursorScreenPos(x, yy)
  ui.BeginChild("##dpsfights", w, y + h - footH - yy, false, ui.WindowFlags.NoBackground)
  local top = select(2, ui.GetCursorScreenPos())
  local step = cardH + 4 * s
  local first = math.max(1, math.floor((yy - top) / step) + 1)
  local last = math.min(#cache.list, math.ceil((y + h - footH - top) / step))
  for i = first, last do
    local f = cache.list[i]
    local cy = top + (i - 1) * step
    if card(f, x + 6 * s, cy, x + w - 6 * s, cy + cardH, s, sel.page == "fight" and sel.fight == f.id) then
      sel.fight, sel.page = f.id, "fight"
    end
  end
  ui.SetCursorScreenPos(x, top + #cache.list * (cardH + 4 * s))
  ui.Dummy(1, 2 * s)
  ui.EndChild()
  if #cache.list == 0 then
    T.Text(x + w / 2, yy + 20 * s, "None yet", C.faint, T.font.small, "center")
  end
  -- Persistent shortcuts, including when there are no fights.
  local fy = y + h - footH + 6 * s
  ui.DrawLine(x + 12 * s, fy - 4 * s, x + w - 12 * s, fy - 4 * s, C.ink[1], C.ink[2], C.ink[3], 0.08, 1)
  local msg = latest.st.error or latest.st.notice or ("Counting " .. capturing())
  T.Text(x + 10 * s, fy + 2 * s, T.Fit(msg, w - 20 * s, T.font.small), latest.st.error and C.gold or C.muted, T.font.small)
  if ui.IsMouseHoveringRect(x, fy, x + w, fy + 20 * s) then ui.SetTooltip(msg) end
  local mid = x + w / 2
  if T.Button("##dpsopts", x + 8 * s, fy + 24 * s, mid - 3 * s, fy + 51 * s, s, "Settings",
      { primary = sel.page == "settings" }) then settings() end
  if T.Button("##dpsdiag", mid + 3 * s, fy + 24 * s, x + w - 8 * s, fy + 51 * s, s, "Capture",
      { primary = sel.page == "capture", tooltip = "Check counted and excluded combat lines" }) then
    sel.page = "capture"
  end
  if T.Button("##dpsdeath", x + 8 * s, fy + 56 * s, mid - 3 * s, fy + 83 * s, s, "Death Recap",
      { primary = sel.page == "fight" and sel.tab == "deaths" }) then
    sel.page, sel.tab = "fight", "deaths"
  end
  if T.Button("##dpscharm", mid + 3 * s, fy + 56 * s, x + w - 8 * s, fy + 83 * s, s, "Charm",
      { primary = sel.page == "charm" }) then sel.page = "charm" end
  local savedCount = cache.library and cache.library.entries and #cache.library.entries or 0
  if T.Button("##dpslibrary", x + 8 * s, fy + 88 * s, x + w - 8 * s, fy + 115 * s, s,
      "Library & compare (" .. savedCount .. ")", { primary = sel.page == "library" or sel.page == "compare",
        tooltip = "Inspect, rename, compare or remove your saved fights" }) then sel.page = "library" end
  if T.Button("##dpsanalysis", x + 8 * s, fy + 120 * s, mid - 3 * s, fy + 147 * s, s, "Analysis",
      { primary = sel.page == "analysis", tooltip = "This fight's capture, pet credit and spell order" }) then
    sel.page = "analysis"
  end
  if T.Button("##dpsreports", mid + 3 * s, fy + 120 * s, x + w - 8 * s, fy + 147 * s, s, "Reports",
      { primary = sel.page == "reports", tooltip = "Choose a format and preview before saving" }) then
    sel.page = "reports"
    if cache.review then cache.review.reportId = nil end
  end
end

-- Build both summary cards from the same retained list. Their graphs run oldest first.
local function summary(id, name)
  local out = { id = id, name = name, total = 0, duration = 0, taken = 0, healing = 0, deaths = 0, fights = {} }
  for i = #cache.list, 1, -1 do
    local f = cache.list[i]
    if id == 0 or f.login then
      out.fights[#out.fights + 1] = f
      out.total = out.total + f.total
      out.taken = out.taken + (f.taken or 0)
      out.healing = out.healing + (f.healing or 0)
      out.deaths = out.deaths + (f.deaths or 0)
      out.duration = out.duration + f.duration
    end
  end
  out.count = #out.fights
  return out
end

local function refreshList()
  local changed = latest.st.review_rev ~= cache.reviewRev
  if cache.groups and latest.st.list_rev == cache.rev and not changed then return end
  local now = clockNow()
  if cache.groups and not changed then
    -- The compact window can select a new pull before the throttled sidebar has seen it.
    local id = latest.st.fight and latest.st.fight.id
    if now - cache.at < 0.25 and (not id or id <= 0 or cache.byId[id]) then return end
  end
  cache.list = P.list() or {}
  cache.groups = { [-1] = summary(-1, "This login"), [0] = summary(0, "History") }
  cache.older, cache.byId = {}, {}
  for i, f in ipairs(cache.list) do
    cache.byId[f.id] = f
    cache.older[f.id] = cache.list[i + 1]
  end
  cache.rev, cache.at = latest.st.list_rev, now
  if changed then
    cache.reviewRev, cache.library, cache.fightKey = latest.st.review_rev, P.library() or {}, nil
  end
  local lib = cache.library
  if lib and lib.loaded then cache.byId[lib.loaded.id] = lib.loaded end
  if lib and lib.combined then
    cache.groups[-2] = lib.combined
    cache.groups[-2].fights = lib.members
  end
  -- A live update to another fight need not invalidate the historical graph being inspected.
  local old = cache.fight and cache.fight.head
  local nextHead = old and cache.byId[old.id]
  if not nextHead or old.live or nextHead.live or old.duration ~= nextHead.duration or old.graph_omitted ~= nextHead.graph_omitted
      or old.has_evidence ~= nextHead.has_evidence
      or old.total ~= nextHead.total or old.taken ~= nextHead.taken or old.healing ~= nextHead.healing
      or old.deaths ~= nextHead.deaths then
    cache.fightKey = nil
  end
end

refreshFight = function()
  if not sel.fight then sel.fight = latest.st.fight and latest.st.fight.id end
  if not cache.groups[sel.fight] and not cache.byId[sel.fight] then
    sel.fight = cache.list[1] and cache.list[1].id or 0
  end
  local by = detailMetric()
  if cache.selectedId ~= sel.fight then
    sel.target, sel.pets, sel.ability, sel.targetList = nil, nil, nil, nil
    sel.mob, sel.allVictims, sel.victimsOpen, sel.healOther = nil, nil, nil, nil
    sel.link, sel.death, sel.effectTarget = nil, nil, nil
    cache.selectedId = sel.fight
    sel.from, sel.to = nil, nil
  end
  if cache.metric ~= by or sel.target or sel.pets then sel.from, sel.to = nil, nil end
  if cache.fightKey ~= sel.fight or cache.metric ~= by or cache.target ~= sel.target or cache.pets ~= sel.pets then
    local group = cache.groups[sel.fight]
    cache.fight = (not group or group.count > 0) and
      review.complete(P, P.fight(sel.fight, by, sel.target, sel.pets)) or nil
    cache.target, cache.pets = sel.target, sel.pets
    cache.fightKey, cache.actor, cache.metric = sel.fight, nil, by
    if cache.merge ~= sel.fight then cache.merge = nil end
    local fd = cache.fight
    if fd then
      local present, mine = false, nil
      local rows = fd[by] or {}
      for _, r in ipairs(rows) do
        if r.name == sel.actor then present = true end
        if r.name == latest.st.me then mine = r.name end
      end
      if not present and not sel.link then sel.actor = mine or (rows[1] and rows[1].name) end
    end
  end
  if sel.tab == "done" then refreshAbilities() end
end

local function details(x, y, w, h, s)
  scale = s
  refreshList()
  local sideW = 230 * s
  sidebar(x, y, sideW, h, s)
  local cx = x + sideW + 16 * s
  local cw = w - sideW - 16 * s
  if review.draw(sel.page, cx, y, cw, h, s, T, P, latest.st, cache, sel, detailMetric(), table_, clock, fmt,
      className, armedUntil, clockNow) then return end
  if sel.page == "settings" then
    settingsPage(cx, y, cw, h, s)
  elseif sel.page == "capture" then
    capturePage(cx, y, cw, h, s)
  elseif sel.page == "charm" then
    charmPage(cx, y, cw, h, s)
  else
    refreshFight()
    fightPage(cx, y, cw, h, s)
  end
end

local meterOptions = {
  shown = function() return latest.st.open end,
  size = compactSize,
  place = function(W, H, w, h) return W - w - 40, H * 0.55 end,
  onClose = function() command("close") end,
}
local secondOptions = {
  shown = function() return latest.st.open end,
  size = function() return 300, 56 + #(latest.st.secondary_rows or {}) * (ROW_H + 3) end,
  place = function(W, H, w, h) return W - 2 * w - 52, H * 0.55 end,
  onClose = function() change("secondary", "off") end,
}
local dialogOptions = {
  keepTitle = true,
  size = function() return 1000, 680 end,
  resizable = { 860, 560 },
  place = function(W, H, w, h) return (W - w) / 2, (H - h) / 2 end,
  onClose = function() command("close_details") end,
}

local timerOptions = {
  shown = function() return latest.st.settings.charm_timer and latest.st.charm ~= nil end,
  size = function() return 252, 69 end,
  place = function(W, H, w, h) return W - w - 40, H * 0.55 - h - 12 end,
  onClose = function() change("charm_timer", false) end,
}
local function timer(x, y, w, _, s)
  local r = latest.st.charm
  liveDot(x + 14 * s, y + 15 * s, s, true)
  T.Text(x + 24 * s, y + 6 * s, T.Fit(r.name, w - 52 * s, T.font.normal), LIVE, T.font.normal)
  T.Text(x + 10 * s, y + 27 * s, T.Fit(charmTime(r), w - 20 * s, T.font.small), C.text, T.font.small)
  T.Text(x + 10 * s, y + 47 * s, T.Fit(r.spell, w - 20 * s, T.font.tiny), C.muted, T.font.tiny)
  if ui.IsMouseHoveringRect(x, y, x + w, y + 69 * s) then ui.SetTooltip(charmTip(r)) end
end

-- The original registration and HUD key retain window visibility, position and scale across the rename.
ui.window("DPS Meter", function()
  if not hs.InGame() then
    P, cache = nil, nil
    seen.tick = nil
    return
  end
  if not P then
    P = hs.Plugin("dpsmeter")
    if not P then return end
    -- The host creates a closure per plugin member lookup. Reuse the hot calls.
    visible, tick, state = P.visible, P.tick, P.state
  end
  local shown = visible and visible()
  if shown == false then
    seen.tick = nil
    return
  end
  -- visible and tick are kept, so at rest the window draws about ten times a second. The script is read when the
  -- tick moves. An older script answers nil for tick: then the window counts the clock itself in 0.1 s steps, so
  -- it is read at most ten times a second, as before.
  local t = tick and tick()
  if t == nil then t = math.floor(clockNow() * 10) end
  if t ~= seen.tick or shown == nil then
    seen.tick = t
    local data = state()
    if not data then
      P, cache = nil, nil
      seen.tick = nil
      return
    end
    if not cache or data.epoch ~= cache.epoch then
      reset()
      cache.epoch = data.epoch
      sel.tab = STAT[data.settings.metric or "damage"].tab
      ease.h, ease.t = nil, nil
    end
    if data.metric_serial and data.metric_serial ~= (cache.metricSerial or 0) then
      cache.metricSerial = data.metric_serial
      local request = data.metric_request
      sel.page = request == "charm" and "charm" or "fight"
      if request ~= "charm" then sel.tab = STAT[request] and STAT[request].tab or request or "done" end
      sel.fight, sel.actor, sel.death = request == "deaths" and 0 or nil, nil, nil
      cache.fightKey, cache.selectedId = nil, nil
    end
    if data.settings_request and data.settings_request ~= (cache.settingsRequest or 0) then
      sel.page = "settings"
      cache.settingsRequest = data.settings_request
    end
    if data.review_serial and data.review_serial ~= (cache.reviewSerial or 0) then
      cache.reviewSerial, sel.page = data.review_serial, data.review_page
      if data.review_id then
        sel.fight, cache.fightKey, sel.actor = data.review_id, nil, nil
        sel.target, sel.pets, sel.mob, sel.ability, sel.healOther, sel.allVictims = nil, nil, nil, nil, nil, nil
        sel.link, sel.death, sel.from, sel.to = nil, nil, nil, nil
      end
    end
    latest.st = data
  end
  if latest.st.settings.charm_timer and latest.st.charm then hud.Window(nil, "Charm timer", timerOptions, timer) end
  if not latest.st.open and not latest.st.details_open then return end
  hud.Window(nil, "DPS Meter", meterOptions, meter)
  local other = latest.st.settings.secondary
  if STAT[other] and other ~= metric() then hud.Window(nil, "Combat Meter 2", secondOptions, companion) end
  dialogOptions.shown = latest.st.details_open == true
  hud.Dialog(DETAILS_KEY, "Combat Meter", dialogOptions, details)
end)
