-- The catalogue stays small. Only an explicit inspect/compare reads a saved fight.
-- Slot numbers are private to a character, never supplied by a label or command.
local history = require("lib.history")
local library = { BASE = 1000000000, MAX = 128 }
local function token(value)
  return (value:gsub("[^%w]", function(c) return ("_%02x"):format(c:byte()) end))
end

local function integer(n, lo, hi)
  return type(n) == "number" and n % 1 == 0 and n >= lo and n <= hi
end

local function title(s)
  if type(s) ~= "string" then return nil end
  s = s:gsub("%c", " "):match("^%s*(.-)%s*$")
  if #s > 80 or #s == 0 or not utf8.len(s) then return nil end
  return s
end

local function valid(c)
  if type(c) ~= "table" or c.version ~= 1 or not integer(c.next, 1, library.BASE)
      or type(c.entries) ~= "table" or #c.entries > library.MAX then return false end
  local slots, ids = {}, {}
  for i, r in pairs(c.entries) do
    if not integer(i, 1, #c.entries) or type(r) ~= "table" or not integer(r.slot, 1, library.MAX)
        or not integer(r.id, library.BASE + 1, library.BASE + c.next - 1)
        or slots[r.slot] or ids[r.id] or not title(r.label) or type(r.name) ~= "string"
        or type(r.zone) ~= "string" or type(r.scope) ~= "string" or type(r.date) ~= "string"
        or not integer(r.bytes, 1, 8 * 1024 * 1024) or not integer(r.original, 1, library.BASE - 1)
        or type(r.duration) ~= "number" or not (r.duration >= 1 and r.duration < math.huge)
        or not integer(r.total, 0, 9007199254740991) then return false end
    slots[r.slot], ids[r.id] = true, true
  end
  return true
end

local function read(lib, path)
  local fn, err = lib.load(path)
  if not fn then
    if err and not tostring(err):find("cannot open", 1, true) then error("Unreadable saved fight data.") end
    return nil
  end
  return assert(fn(), "Empty saved fight data.")
end

function library.open(server, char, load, write)
  local prefix = "dpsmeter/saved_" .. token(server) .. "__" .. token(char)
  local lib = { path = prefix .. ".lua", prefix = prefix, load = load, write = write, rev = 0 }
  local ok, c = pcall(read, lib, lib.path)
  if ok and c == nil then c = { version = 1, next = 1, entries = {} } end
  if not ok or not valid(c) then
    lib.error = "Saved fight index is damaged. Restore it from backup before saving."
    lib.entries = {}
  else
    lib.entries, lib.next = c.entries, c.next
  end
  return lib
end

function library.entry(lib, id)
  for i, row in ipairs(lib.entries) do if row.id == id then return row, i end end
end

local function file(lib, slot)
  return lib.prefix .. "_" .. slot .. ".lua"
end

-- A failed removal or rollback can leave data behind in a slot the index calls free.
-- Only an absent file or our exact removal marker is safe to reuse.
local function free_slot(lib)
  local used = {}
  for _, row in ipairs(lib.entries) do used[row.slot] = true end
  for slot = 1, library.MAX do
    if not used[slot] then
      local ok, record = pcall(read, lib, file(lib, slot))
      if ok and (record == nil or (type(record) == "table" and record.id == 1
          and next(record) == "id" and next(record, "id") == nil)) then
        return slot
      end
    end
  end
end

local function publish(lib, entries, serial)
  local ok, err = pcall(lib.write, lib.path, { version = 1, next = serial, entries = entries })
  if not ok then return nil, "Could not save fight index (" .. tostring(err) .. ")." end
  lib.entries, lib.next, lib.rev = entries, serial, lib.rev + 1
  return true
end

function library.save(lib, f, label)
  if lib.error then return nil, lib.error end
  if not f or not f.duration or f.id <= 0 or f.id >= library.BASE then
    return nil, "Choose a finished fight from recent history."
  end
  if #lib.entries >= library.MAX or lib.next >= library.BASE then return nil, "Saved fights full. Remove one first." end
  if label == nil or label == "" then label = title(f.name) or ("Fight " .. f.id) end
  label = title(label)
  if not label then return nil, "Give this fight a name of 1 to 80 bytes." end
  local data, err = history.snapshot(f)
  if not data then return nil, err end
  local slot = free_slot(lib)
  if not slot then return nil, "No safe slot available. Check unindexed or unreadable saved fights." end
  local id = library.BASE + lib.next
  local path = file(lib, slot)
  local wrote, why = pcall(lib.write, path, { id = id, data = data })
  if not wrote then return nil, "Could not save fight (" .. tostring(why) .. ")." end
  local entry = { id = id, slot = slot, label = label, name = f.name or "Fight", scope = f.scope or "legacy",
    zone = f.zone or "", date = f.wall and os.date("%Y-%m-%d %H:%M", f.wall) or "Unknown date",
    duration = f.duration, total = f.total, graph_omitted = f.graph_omitted, original = f.id, bytes = #data,
    evidence_omitted = not f.evidence or f.evidence.partial }
  local entries = { entry, table.unpack(lib.entries) }
  local committed, problem = publish(lib, entries, lib.next + 1)
  if not committed then
    -- The slot was unused. Roll back only this write, never a previous snapshot.
    pcall(lib.write, path, { id = 1 })
    return nil, problem
  end
  return entry
end

function library.load(lib, id, skip_graphs)
  local row = library.entry(lib, id)
  if not row then return nil, lib.error or "Saved fight not found." end
  local ok, record = pcall(read, lib, file(lib, row.slot))
  if ok and type(record) == "table" and record.id == id and type(record.data) == "string" and #record.data == row.bytes then
    local decoded, f = pcall(history.decode, record.data, skip_graphs)
    if decoded and f and f.id == row.original and f.total == row.total and f.duration == row.duration then
      f.id, f.saved_label, f.original = id, row.label, row.original
      for _, d in ipairs(f.recaps or {}) do d.fight = id end
      for _, c in ipairs(f.evidence and f.evidence.casts or {}) do c.fight = id end
      return f
    end
  end
  return nil, "Saved fight missing or damaged. Other fights are unaffected."
end

function library.rename(lib, id, label)
  local r, index = library.entry(lib, id)
  if not r then return nil, "Saved fight not found." end
  label = title(label)
  if not label then return nil, "Give this fight a name of 1 to 80 bytes." end
  local rows, copy = { table.unpack(lib.entries) }, {}
  for k, v in pairs(r) do copy[k] = v end
  rows[index], copy.label = copy, label
  return publish(lib, rows, lib.next)
end

function library.remove(lib, id)
  local row, index = library.entry(lib, id)
  if not row then return nil, "Saved fight not found." end
  local rows = { table.unpack(lib.entries) }
  table.remove(rows, index)
  local ok, err = publish(lib, rows, lib.next)
  if not ok then return nil, err end
  -- mq.pickle cannot unlink a file. Reuse the slot with a different ID after removal.
  local cleared = pcall(lib.write, file(lib, row.slot), { id = 1 })
  return true, not cleared and "Removed from index. Could not reclaim the saved file." or nil
end

return library
