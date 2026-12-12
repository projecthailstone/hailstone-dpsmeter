-- Session counters are deliberately independent of kept fights. Never retain the original chat.
local capture = {}
local categories = {
  { "melee", "Melee" }, { "spell", "Direct / procs" }, { "dot", "DoT ticks" }, { "ds", "Shield" },
  { "incoming", "Taken" }, { "resist", "Resist notices" },
  { "unpaired", "Unpaired crit notices" },
  { "outside", "Outside scope" }, { "other_target", "Other target" },
  { "unknown_source", "Unknown source" }, { "unknown_target", "Unknown target" },
  { "unresolved_pet", "Unknown pet owner" }, { "unrecognized", "Unreadable damage" },
}

function capture.new()
  local c = { rows = {} }
  for i, def in ipairs(categories) do
    local row = { name = def[2], count = 0, damage = 0 }
    c[def[1]], c.rows[i] = row, row
  end
  return c
end

function capture.record(c, ev, ok, reason, direction, paired)
  -- Count a notice until a corresponding hit arrives. A notice never contributes damage.
  if paired then c.unpaired.count = c.unpaired.count - 1 end
  if ev and ev.kind == "crit" then
    if reason == "pending" then c.unpaired.count = c.unpaired.count + 1 end
    return
  end
  if ev and (ev.kind == "miss" or ev.kind == "death") then return end
  local key = reason
  if ev and ev.kind == "resist" then key = "resist"
  elseif ok then key = direction == "incoming" and "incoming" or ev.kind end
  local row = c[key]
  if row then
    row.count = row.count + 1
    row.damage = row.damage + (ev and ev.amount or 0)
  end
end

return capture
