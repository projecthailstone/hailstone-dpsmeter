-- Script-wide and per-fight counters share categories, never the original chat.
local capture = {}
local categories = {
  { "melee", "Melee" }, { "spell", "Direct / procs" }, { "dot", "DoT ticks" }, { "ds", "Shield" },
  { "incoming", "Taken" }, { "resist", "Resist notices" },
  { "heal", "Heals" }, { "hot", "HoT ticks" }, { "unreadable_heal", "Unreadable heals" },
  { "unpaired", "Unpaired crit notices" },
  { "outside", "Outside scope" }, { "other_target", "Other target" },
  { "unknown_source", "Unknown source" }, { "unknown_target", "Unknown target" },
  { "unresolved_pet", "Unknown pet owner" }, { "unrecognized", "Unreadable damage" },
  { "ambiguous", "Ambiguous identity" },
}

local slots = {}
for i, def in ipairs(categories) do slots[def[1]] = i end

function capture.new()
  local c = { rows = {} }
  for i, def in ipairs(categories) do
    local row = { name = def[2], count = 0, damage = 0 }
    c[def[1]], c.rows[i] = row, row
  end
  return c
end

function capture.record(c, ev, ok, reason, direction, paired)
  local rows = c.rows or c
  -- Count a notice until a corresponding hit arrives. A notice never contributes damage.
  local notices = rows[slots.unpaired]
  if paired then notices.count = math.max(0, notices.count - 1) end
  if ev and ev.kind == "crit" then
    if reason == "pending" or reason == "unpaired" then
      notices.count = notices.count + 1
      return true
    end
    return
  end
  if ev and (ev.kind == "miss" or ev.kind == "death") then return end
  local key = ev and ev.ambiguous and "ambiguous" or reason
  if ev and ev.kind == "resist" then key = "resist"
  elseif ok and ev.kind == "heal" then key = ev.hot and "hot" or "heal"
  elseif ok then key = direction == "incoming" and "incoming" or ev.kind end
  local row = rows[slots[key]]
  if row then
    row.count = row.count + 1
    row.damage = row.damage + (ev and ev.amount or 0)
    return true
  end
  return paired
end

function capture.unreadable(f, problem)
  if f and f.diagnostics then return capture.record(f.diagnostics, nil, false, problem) end
end

function capture.rollup(s, f, live)
  if not f.diagnostics then s.diagnostics_partial = true return end
  if f.diagnostics_partial then s.diagnostics_partial = true end
  if live or not s.diagnostics then
    local previous = s.diagnostics
    s.diagnostics = capture.new().rows
    if previous then
      for i, row in ipairs(previous) do
        local dest = s.diagnostics[i]
        dest.count, dest.damage = row.count, row.damage
      end
    end
  end
  for i, row in ipairs(f.diagnostics) do
    local dest = s.diagnostics[i]
    dest.count, dest.damage = dest.count + row.count, dest.damage + row.damage
  end
end

function capture.valid(rows, whole)
  if type(rows) ~= "table" or #rows ~= #categories then return false end
  for i, def in ipairs(categories) do
    local row = rows[i]
    if type(row) ~= "table" or row.name ~= def[2] or not whole(row.count) or not whole(row.damage) then return false end
  end
  return true
end

return capture
