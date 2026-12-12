-- Local summaries only. Never send chat commands, copy raw combat lines or accept a filename from a command.
local fights = require('lib.fights')
local report = {}

local function text(s)
  return (tostring(s or ""):gsub("%c", " "))
end

-- Quoting commas and quotes alone does not stop a spreadsheet evaluating an untrusted cell.
local function field(v)
  if type(v) == "number" then return tostring(v) end
  local s = text(v)
  if s:find("^%s*[=+@%-]") then s = "'" .. s end
  return '"' .. s:gsub('"', '""') .. '"'
end

local function row(lines, ...)
  local cells = {}
  for i = 1, select("#", ...) do cells[i] = field((select(i, ...))) end
  lines[#lines + 1] = table.concat(cells, ",")
end

local function ordered(f)
  local rows = fights.ranked(f)
  for _, r in ipairs(fights.ranked(f, "taken")) do
    if r.damage == 0 and r.misses == 0 and r.resists == 0 then rows[#rows + 1] = r end
  end
  return rows
end

-- One summary line per actor and separate ability rows. Pet damage is already included in the summary.
function report.csv(f, head)
  local lines = { "row,encounter,start_local,zone,scope,focus,seconds,actor,kind,ability,damage,dps,hits," ..
    "misses,melee_hit_pct,melee_crits,spell_crits,resists,pet_damage,taken,active_dps,participation_dps" }
  local wall = f.wall and os.date("%Y-%m-%d %H:%M:%S", f.wall) or ""
  local function write(kind, name, ...)
    row(lines, kind, head.name, wall, head.zone, head.scope, head.target, head.duration, name, ...)
  end
  for _, a in ipairs(ordered(f)) do
    write("actor", a.name, "", "", a.damage, a.dps, a.hits, a.misses, a.accuracy, a.melee_crits,
      a.spell_crits, a.resists, a.pet, a.taken, a.active_dps, a.participation_dps)
    for _, ab in ipairs(fights.abilities(f, a.name)) do
      write("ability", a.name, ab.kind, ab.name, ab.damage, ab.dps, ab.hits, "", "", "", "", "", "", "", "", "")
    end
  end
  return table.concat(lines, "\r\n") .. "\r\n"
end

function report.export(mq, path, f, head)
  -- The same sandboxed writer used by mq.pickle. A Lua table wrapper would invalidate a CSV.
  if type(mq._write_config) ~= "function" then return false, "This client has no CSV writer." end
  local ok, err = pcall(mq._write_config, path, report.csv(f, head))
  if not ok then return false, "Could not save CSV (" .. tostring(err) .. ")" end
  return true, "Saved " .. path .. " under scripts/config/dpsmeter/."
end

function report.show(hs, f, head)
  local title = ("DPS Meter · %.1fs · %d damage · %.1f DPS"):format(head.duration, head.total, head.dps)
  local lines = { ("%s (%s)"):format(text(head.name), text(head.scope)) }
  local function flush()
    if not (hs.chat_group and hs.chat_group(title, lines)) then
      hs.chat(title, 15)
      for _, line in ipairs(lines) do hs.chat(line, 15) end
    end
    lines = {}
  end
  for i, a in ipairs(ordered(f)) do
    if #lines >= 32 then flush() end
    lines[#lines + 1] = ("%d. %s    %.1f DPS    %d done    %d taken"):format(i, text(a.name), a.dps, a.damage, a.taken)
  end
  flush()
  return true, "Report shown in local chat."
end

return report
