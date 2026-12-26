-- One mq.pickle file, newest first, at the old character path. Each finished fight is immutable.
-- Cache its data string, so mq.pickle sorts and formats one short list instead of every actor and second.
local fights = require('lib.fights')
local history = {}
local cache = setmetatable({}, { __mode = "k" })
local FILE_LIMIT = 8 * 1024 * 1024
local PREFIX = "DPS1"
local GRAPHS = { timeline = true, heal_timeline = true, received_timeline = true, taken_timeline = true }

local function record(data, points)
  -- Account for the host's %q escaping, array key and indentation before attempting an oversized write.
  return { data = data, bytes = #string.format("%q", data) + 20, points = points }
end

-- A plain data format. Strings carry their byte length (names can contain separators), numbers end in ';',
-- t/f are booleans, braces hold key/value pairs, and brackets hold seconds with negative numbers for zero runs.
local function pack(f, omit, summary)
  local out, points = { PREFIX }, 0
  local function timeline(t)
    if omit then out[#out + 1] = "[]" return end
    points = points + #t
    out[#out + 1] = "["
    local zeros = 0
    for _, n in ipairs(t) do
      if n == 0 then
        zeros = zeros + 1
      else
        if zeros > 0 then out[#out + 1], zeros = "-" .. zeros .. ";", 0 end
        out[#out + 1] = n .. ";"
      end
    end
    if zeros > 0 then out[#out + 1] = "-" .. zeros .. ";" end
    out[#out + 1] = "]"
  end
  local function put(v, depth, section)
    local kind = type(v)
    if kind == "number" then
      out[#out + 1] = "n" .. v .. ";"
    elseif kind == "string" then
      out[#out + 1] = #v .. ":" .. v
    elseif kind == "boolean" then
      out[#out + 1] = v and "t" or "f"
    else
      assert(kind == "table" and depth < 16, "invalid fight data")
      out[#out + 1] = "{"
      if depth == 0 and omit then put("graph_omitted", 1) put(true, 1) end
      if depth == 0 and summary then put("evidence_omitted", 1) put(true, 1) end
      for k, value in pairs(v) do
        if depth > 0 or (k ~= "login" and not (omit and k == "graph_omitted")
            and not (summary and (k == "evidence" or k == "evidence_omitted"))) then
          put(k, depth + 1)
          if GRAPHS[k] and (depth == 0 or depth == 2 and section == "actors") then
            timeline(value)
          else
            put(value, depth + 1, section or k)
          end
        end
      end
      out[#out + 1] = "}"
    end
  end
  put(f, 0)
  return record(table.concat(out), points)
end

local function unpack_fight(data, remaining, skip_graphs)
  assert(data:sub(1, #PREFIX) == PREFIX)
  local pos, points = #PREFIX + 1, 0
  local function number()
    local stop = assert(data:find(";", pos, true))
    assert(stop - pos <= 32)
    local n = assert(tonumber(data:sub(pos, stop - 1)))
    assert(n > -math.huge and n < math.huge)
    pos = stop + 1
    return n
  end
  local function get(depth)
    assert(depth <= 16)
    local tag = data:sub(pos, pos)
    pos = pos + 1
    if tag == "t" then return true end
    if tag == "f" then return false end
    if tag == "n" then return number() end
    if tag == "{" then
      local t = {}
      while data:sub(pos, pos) ~= "}" do
        local k = get(depth + 1)
        assert((type(k) == "number" or type(k) == "string") and t[k] == nil)
        t[k] = get(depth + 1)
      end
      pos = pos + 1
      return t
    end
    if tag == "[" then
      local stop = assert(data:find("]", pos, true))
      assert(stop - pos <= fights.TIMELINE_MAX * 32)
      local text, t, size = data:sub(pos, stop - 1), {}, 0
      pos = stop + 1
      if text == "" then return t end
      assert(text:sub(-1) == ";" and text:sub(1, 1) ~= ";" and not text:find(";;", 1, true))
      for token in text:gmatch("([^;]+);") do
        local n = tonumber(token)
        assert(n and n % 1 == 0 and n ~= 0 and n >= -fights.TIMELINE_MAX)
        if n < 0 then
          assert(size - n <= fights.TIMELINE_MAX)
          if not skip_graphs then for i = size + 1, size - n do t[i] = 0 end end
          size = size - n
        else
          size = size + 1
          if not skip_graphs then t[size] = n end
        end
      end
      points = points + size
      assert(size <= fights.TIMELINE_MAX and points <= remaining)
      return t
    end
    local len, start = data:match("^(%d+):()", pos - 1)
    assert(len and #len <= 7) -- an empty field (0:) is legal, sizes never exceed the file limit
    len = tonumber(len)
    assert(len <= #data - start + 1)
    pos = start + len
    return data:sub(start, pos - 1)
  end
  local f = get(0)
  assert(type(f) == "table" and pos == #data + 1)
  if not skip_graphs then cache[f] = record(data, points) end
  return f, points
end

-- A small history remains the original single array. Larger histories can use up to three
-- continuation files. Ignore stale pages from a different save, and only ever use fixed slots.
local EXTRA = 3
function history.restore(F, saved, store)
  local list = {}
  local warning
  -- Bound expansion even when a damaged file contains huge runs of empty seconds.
  local remaining = fights.POINT_LIMIT
  local function consume(saved)
    for _, record in ipairs(saved) do
      if #list >= F.max_history then break end
      if type(record) == "table" then
        list[#list + 1] = record -- pre-DPS1
      elseif type(record) == "string" and #record <= FILE_LIMIT then
        local ok, f, points = pcall(unpack_fight, record, remaining)
        if ok then
          list[#list + 1] = f
          remaining = remaining - points
        end
      end
    end
  end
  if type(saved) == "table" then
    consume(saved)
    if store and saved.parts then
      local seq, parts = saved.generation, saved.parts
      if math.type(seq) == "integer" and seq > 0 and math.type(parts) == "integer" and parts > 0 and parts <= EXTRA then
        store.generation, store.parts = seq, parts
        for part = 1, parts do
          if #list >= F.max_history then break end
          local ok, data = pcall(store.read, seq % 2, part)
          if ok and type(data) == "table" and data.generation == seq and data.part == part then
            consume(data)
          else
            warning = "A recent history file is missing or damaged. Only readable fights were loaded."
          end
        end
      else
        warning = "Invalid recent history file list. Only the first file was loaded."
      end
    end
  end
  fights.restore(F, list)
  for _, f in ipairs(F.history) do f.login = false end
  return warning
end

-- A saved fight is an independent snapshot. Never silently discard its graph to fit a write.
function history.snapshot(f)
  local entry = cache[f] or pack(f)
  if entry.bytes + 256 > FILE_LIMIT or entry.points > fights.POINT_LIMIT then
    return nil, "Fight exceeds the single-file limit. No saved fight was replaced."
  end
  return entry.data
end

function history.decode(data, skip_graphs)
  if type(data) ~= "string" or #data > FILE_LIMIT then return nil end
  local one = fights.new()
  local ok, f = pcall(unpack_fight, data, fights.POINT_LIMIT, skip_graphs)
  if not ok then return nil end
  fights.restore(one, { f })
  if one.history[1] then one.history[1].login = false end
  return one.history[1]
end

-- Preserve the whole history before preserving graphs. The oldest lose their timelines first on disk only.
local function records(fights_list)
  local list, sizes, bytes, points, omitted = {}, {}, 16, 0, 0
  for i, f in ipairs(fights_list) do
    local e = cache[f] or pack(f)
    cache[f], list[i] = e, e.data
    sizes[i] = e.bytes
    bytes, points = bytes + e.bytes, points + e.points
  end
  for i = #list, 1, -1 do
    if bytes <= FILE_LIMIT and points <= fights.POINT_LIMIT then break end
    local f = fights_list[i]
    local e = cache[f]
    if e.points > 0 then
      local trimmed = pack(f, true)
      list[i], sizes[i] = trimmed.data, trimmed.bytes
      bytes, points, omitted = bytes - e.bytes + trimmed.bytes, points - e.points, omitted + 1
    end
  end
  local reduced = 0
  for i = #list, 1, -1 do
    if bytes <= FILE_LIMIT then break end
    local f = fights_list[i]
    if f.evidence then
      local trimmed = pack(f, true, true)
      bytes, reduced = bytes - sizes[i] + trimmed.bytes, reduced + 1
      list[i], sizes[i] = trimmed.data, trimmed.bytes
    end
  end
  if bytes > FILE_LIMIT then
    while bytes > FILE_LIMIT and #list > 0 do
      bytes, list[#list] = bytes - sizes[#list], nil
    end
    return list, "history would be over 8 MiB even without graphs"
  end
  if reduced > 0 then return list, ("omitted %d graphs and %d breakdowns to fit history"):format(omitted, reduced) end
  return list, omitted > 0 and ("omitted %d older graphs to fit the history file"):format(omitted) or nil
end

local function reclaim(store, seq, n)
  for part = 1, n do pcall(store.write, seq % 2, part, {}) end
end

-- Publish the newest page last. Alternate slots so a failed continuation write cannot
-- corrupt the previous generation. The host has no unlink operation, so retire old pages in place.
local function segmented(list, write, store)
  local pages, bytes = { {} }, 256
  for _, f in ipairs(list) do
    local e = cache[f] or pack(f)
    cache[f] = e
    if e.bytes + 256 > FILE_LIMIT then return end
    if bytes + e.bytes > FILE_LIMIT then
      if #pages > EXTRA then return end
      pages[#pages + 1], bytes = {}, 256
    end
    local current = pages[#pages]
    current[#current + 1], bytes = e.data, bytes + e.bytes
  end
  if #pages == 1 then return end
  local seq, written = (store.generation or 0) + 1, 0
  local function publish()
    for i = 2, #pages do
      local page = pages[i]
      page.generation, page.part = seq, i - 1
      store.write(seq % 2, i - 1, page)
      written = i - 1
    end
    pages[1].generation, pages[1].parts = seq, written
    write(pages[1])
  end
  local ok, err = pcall(publish)
  if not ok then
    reclaim(store, seq, written)
    if tostring(err):find("config directory is full", 1, true) then return end
    return 0, tostring(err)
  end
  if store.generation then reclaim(store, store.generation, store.parts) end
  store.generation, store.parts = seq, written
  return #list
end

-- A separate directory quota can still refuse the file. Keep a newest prefix and never retry an I/O failure.
function history.save(F, write, store)
  if store then
    local ok, count, err = pcall(segmented, F.history, write, store)
    if not ok then return 0, count end
    if count then return count, err end
  end
  local packed, list, warning = pcall(records, F.history)
  if not packed then return 0, list end
  if #list == 0 and warning then return 0, warning end
  while true do
    local ok, err = pcall(write, list)
    if ok then
      if store and store.generation then
        reclaim(store, store.generation, store.parts)
        store.generation, store.parts = nil, nil
      end
      return #list, warning
    end
    local why = tostring(err)
    if #list <= 1 or not (why:find("would be over", 1, true) or why:find("config directory is full", 1, true)) then
      return 0, why
    end
    warning = why
    list = table.move(list, 1, #list // 2, 1, {})
  end
end

return history
