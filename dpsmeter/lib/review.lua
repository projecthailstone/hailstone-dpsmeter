-- All file operations and large reports run on the script's yielding loop.
-- Archive IDs are stable across logins. -2 is a temporary selection, separate from the two session totals.
local fights = require('lib.fights')
local library = require('lib.library')
local compare = require('lib.compare')
local report = require('lib.report')
local review = {}

function review.new(paths, mq, load)
  return { paths = paths, lib = library.open(paths.server, paths.char, load, mq.pickle), rev = 0, serial = 0 }
end

function review.id(s)
  if type(s) == "string" then
    local serial = s:match("^[Ss](%d+)$")
    if serial then return library.BASE + tonumber(serial) end
  end
  return tonumber(s)
end

function review.key(id)
  return id >= library.BASE and ("S" .. (id - library.BASE)) or tostring(id)
end

function review.open(R, page, id)
  R.page, R.id, R.serial = page, id, R.serial + 1
end

local function resolve(R, F, id, skip_graphs)
  if not id or id <= 0 then return nil, "Choose an individual fight." end
  if id >= library.BASE then
    if R.loaded and R.loaded.id == id then return R.loaded end
    return library.load(R.lib, id, skip_graphs)
  end
  local f = fights.find(F, id)
  if not f or f == F.current then return nil, "Choose a finished fight still in history." end
  return f
end

local function select_fights(R, F, ids, limit)
  if type(ids) ~= "table" or #ids < 2 or #ids > limit then
    return nil, limit == 2 and "Pick two fights in order." or "Pick 2 to 12 finished fights."
  end
  local seen, list, bytes = {}, {}, 0
  for _, key in ipairs(ids) do
    local id = review.id(key)
    if seen[id] then return nil, "Select different fights." end
    local row = id and id >= library.BASE and library.entry(R.lib, id)
    bytes = bytes + (row and row.bytes or 0)
    if bytes > 16 * 1024 * 1024 then return nil, "Choose fewer large saved pulls." end
    local f, why = resolve(R, F, id, true)
    if not f then return nil, why end
    seen[id] = true
    -- A pull may appear under both its recent number and one or more archive IDs.
    if limit > 2 then
      for _, other in ipairs(list) do
        if (other.original or other.id) == (f.original or f.id) and other.wall == f.wall
            and other.start == f.start and other.duration == f.duration and other.total == f.total then
          return nil, "This selection includes a copy of the same fight."
        end
      end
    end
    list[#list + 1] = f
  end
  return list
end

local function options(data, me)
  local metric = data.metric
  if metric ~= "healing" and metric ~= "received" and metric ~= "taken" then metric = "damage" end
  local out = { metric = metric, anonymous = data.anonymous == true, detailed = data.detailed == true,
    top = math.max(0, math.min(1000, math.floor(tonumber(data.top) or 0))), me = me }
  for _, k in ipairs({ "actor", "target", "victim", "partner", "attacker", "ability" }) do
    if type(data[k]) == "string" and data[k] ~= "" then out[k] = data[k] end
  end
  if data.pets == "merged" or data.pets == "separate" then out.pets = data.pets end
  if type(data.class) == "number" and data.class >= 1 and data.class <= 16 then out.class = data.class end
  return out
end

local function print_comparison(R, kind, hs, mq)
  local c = R.comparison
  if not c then return false, "Compare two fights first." end
  if kind == "compare_csv" then return report.export_compare(mq, R.paths.base .. "_comparison.csv", c) end
  if kind == "compare_text" then
    return report.export_text(mq, R.paths.base .. "_comparison.txt", report.compare_preview(c))
  end
  return report.show_compare(hs, c)
end

function review.run(R, job, F, hs, mq, find, head)
  local kind, data = job.kind, job.data
  local lib, id = R.lib, review.id(data.id)
  if kind == "save" then
    local f, why = resolve(R, F, id)
    if not f then return false, why end
    local row, err = library.save(lib, f, data.label)
    if not row then return false, err end
    R.rev = R.rev + 1
    return true, "Saved " .. review.key(row.id) .. " · " .. row.label ..
      (row.graph_omitted and " (graph previously omitted)" or "") ..
      (row.evidence_omitted and " (limited breakdown)" or "")
  elseif kind == "rename" or kind == "forget" then
    local ok, err
    if kind == "rename" then ok, err = library.rename(lib, id, data.label)
    elseif data.confirm == true then ok, err = library.remove(lib, id)
    else return false, "Confirm removal in Saved fights." end
    if not ok then return false, err end
    if kind == "rename" then
      local label = library.entry(lib, id).label
      if R.loaded and R.loaded.id == id then R.loaded.saved_label = label end
      for _, member in ipairs(R.members or {}) do
        if member.id == id then member.name = label end
      end
      local c = R.comparison
      if c and not c.anonymous then
        local clean = compare.labels({})
        for _, side in ipairs({ c.a, c.b }) do
          if side.id == id then side.name, side.saved_label = clean(label), clean(label) end
        end
      end
      R.preview = nil
    else
      if R.loaded and R.loaded.id == id then R.loaded = nil end
      R.comparison, R.combined, R.members, R.preview = nil, nil, nil, nil
      review.open(R, "library")
    end
    R.rev = R.rev + 1
    return true, err or (kind == "rename" and "Saved fight renamed." or "Saved fight removed.")
  elseif kind == "recall" then
    local f, why = resolve(R, F, id)
    if not f then return false, why end
    if id >= library.BASE then R.loaded = f end
    R.rev = R.rev + 1
    review.open(R, "fight", id)
    return true, "Viewing " .. review.key(id) .. " · " .. (f.saved_label or f.name)
  elseif kind == "compare" or kind == "combine" then
    local list, why = select_fights(R, F, data.ids, kind == "compare" and 2 or 12)
    if not list then return false, why end
    if kind == "compare" then
      local result, err = compare.build(list[1], list[2], options(data, R.paths.char))
      if not result then return false, err end
      R.comparison = result
      review.open(R, "compare")
    else
      table.sort(list, function(a, b)
        if a.wall == b.wall then return a.id < b.id end
        return (a.wall or 0) < (b.wall or 0)
      end)
      local f = fights.combine(list)
      f.id, f.name = -2, "Selected fights"
      R.combined, R.members = f, {}
      for i, m in ipairs(list) do R.members[i] = head(m) end
      review.open(R, "fight", -2)
    end
    R.rev = R.rev + 1
    return true, kind == "compare" and "Comparing B against A." or "Selected combat time excludes gaps."
  elseif kind == "compare_csv" or kind == "compare_text" or kind == "compare_report" then
    return print_comparison(R, kind, hs, mq)
  elseif kind == "owner" then
    if not id or id <= 0 or id >= library.BASE or type(data.source) ~= "string" then
      return false, "Correct ownership on a finished recent fight."
    end
    local owner = type(data.owner) == "string" and data.owner or nil
    local f, err = fights.correct_owner(F, id, data.source, data.old_owner, owner)
    if not f then return false, err end
    R.rev = R.rev + 1
    return true, owner and "Corrected this fight only." or "Restored captured ownership."
  end
  local f = find(id)
  if not f and id and id >= library.BASE then
    local saved, err = resolve(R, F, id, true)
    if not saved then return false, err end
    f = saved
  end
  if not f or f.count == 0 then return false, "No fight to report." end
  local opts = options(data, R.paths.char)
  if kind == "export" then return report.export(mq, R.paths.csv, f, head(f), opts) end
  if kind == "report" then return report.show(hs, f, head(f), opts) end
  if kind == "preview" or kind == "text" then
    local preview, err = report.preview(f, head(f), opts)
    if not preview then return false, err end
    if kind == "text" then return report.export_text(mq, R.paths.base .. "_report.txt", preview) end
    R.preview, R.rev = preview, R.rev + 1
    return true
  end
  return false, "Unknown review action."
end
return review
