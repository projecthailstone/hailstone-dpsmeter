-- Store one summary per caster, recipient and reported spell. The two directions share those records,
-- so neither a long HoT nor a raid heal keeps a list of events or a second set of spell breakdowns.
local healing = {}

local function count(a, by, amount, now)
  a[by] = a[by] + amount
  a[by .. "_first"] = a[by .. "_first"] or now
  a[by .. "_last"] = now
end

function healing.record(f, caster, recipient, ev, now, paired)
  local amount, ability = ev.amount, ev.ability or "Unknown heal"
  f.healing = f.healing + amount
  -- This amount remains part of combat HPS. The next hit moves the endpoint and clears the flag.
  if now > f.last then f.grace_healing = (f.grace_healing or 0) + amount end
  count(caster, "healing", amount, now)
  count(recipient, "received", amount, now)
  caster.heals = caster.heals or {}
  local spells = caster.heals[recipient.name] or {}
  caster.heals[recipient.name] = spells
  local r = spells[ability] or { amount = 0, hits = 0, max = 0 }
  spells[ability] = r
  r.amount, r.hits, r.max = r.amount + amount, r.hits + 1, math.max(r.max, amount)
  if ev.hot then
    r.hot_ticks, r.hot_amount = (r.hot_ticks or 0) + 1, (r.hot_amount or 0) + amount
  end
  if paired or ev.critical then
    r.crits, r.crit_amount = (r.crits or 0) + 1, (r.crit_amount or 0) + amount
  end
end

local function active(a, by)
  if a[by .. "_seconds"] then return a[by .. "_seconds"] end
  local first, last = a[by .. "_first"], a[by .. "_last"]
  if first and last then return math.max(1, (last - first) / 1000) end
end

local function combine(r, x, label)
  r.amount, r.hits = r.amount + x.amount, r.hits + x.hits
  r.crits, r.hot_ticks = (r.crits or 0) + (x.crits or 0), (r.hot_ticks or 0) + (x.hot_ticks or 0)
  r.hot_amount = (r.hot_amount or 0) + (x.hot_amount or 0)
  r.crit_amount = (r.crit_amount or 0) + (x.crit_amount or 0)
  if x.max > r.max or (x.max == r.max and label and label < r.max_ability) then
    r.max, r.max_ability = x.max, label
  end
end

-- A live session starts with shallow copies of the completed actors. Only copy branches the current
-- fight changes, including a new spell for a target the caster healed in an earlier fight.
local directions = { "healing", "received" }
function healing.rollup(b, a, live, merging, copy)
  for _, by in ipairs(directions) do
    if a[by] > 0 then
      b[by] = b[by] + a[by]
      if merging then
        local first, last = by .. "_first", by .. "_last"
        b[first], b[last] = b[first] or a[first], a[last]
      else
        local seconds = by .. "_seconds"
        b[seconds] = (b[seconds] or 0) + active(a, by)
      end
    end
  end
  if not a.heals then return end
  b.heals = live and b.heals and copy(b.heals) or b.heals or {}
  for target, spells in pairs(a.heals) do
    local dst = b.heals[target]
    dst = live and dst and copy(dst) or dst or {}
    b.heals[target] = dst
    for label, r in pairs(spells) do
      local row = dst[label]
      if row then
        if live then row = copy(row) dst[label] = row end
        combine(row, r)
      else
        dst[label] = copy(r)
      end
    end
  end
end

-- A ranked row names an actor. A drill-down instead names a spell or the opposite end of the heal.
function healing.rows(f, by, duration, name, detail, partner)
  local received = by == "received"
  local list, rows = {}, {}
  if name and not f.actors[name] then return list end
  local total = name and f.actors[name][by] or f.healing
  if not total or total == 0 then return list end
  for src, a in pairs(f.actors) do
    if a.heals and (not name or received or src == name) then
      for dst, spells in pairs(a.heals) do
        local other = received and src or dst
        if (not name or not received or dst == name) and (not partner or partner == other) then
          local actor = received and dst or src
          for label, x in pairs(spells) do
            local key = actor
            if detail == "spells" then key = label
            elseif detail == "targets" then key = other end
            local r = rows[key]
            if not r then
              r = { name = key, amount = 0, hits = 0, max = 0 }
              list[#list + 1], rows[key] = r, r
            end
            combine(r, x, label)
          end
        end
      end
    end
  end
  if partner then
    total = 0
    for _, r in ipairs(list) do total = total + r.amount end
  end
  for _, r in ipairs(list) do
    -- A generic report may describe a direct heal or a periodic tick.
    r.other_amount = r.amount - r.hot_amount
    r.value, r.pct, r.hps, r.avg = r.amount, r.amount / total * 100, r.amount / duration, r.amount / r.hits
    if not name then
      local a = f.actors[r.name]
      r.class, r.healing, r.received = a.class, a.healing, a.received
      r.active_hps = r.amount / active(a, by)
    else
      r[by] = r.amount
    end
  end
  table.sort(list, function(x, y)
    if x.value ~= y.value then return x.value > y.value end
    return x.name < y.name
  end)
  return list
end

local function valid_part(r, count, amount, whole)
  if count == nil then count = 0 end
  if amount == nil then amount = 0 end
  return whole(count) and whole(amount) and count <= r.hits and amount <= r.amount and amount >= count
    and (count > 0 or amount == 0) and (count ~= r.hits or amount == r.amount)
end

function healing.valid(f, whole, number)
  if f.healing ~= nil and not whole(f.healing) then return false end
  local received, total = {}, 0
  for _, a in pairs(f.actors) do
    for _, by in ipairs(directions) do
      if a[by] == nil then a[by] = 0 end
      if not whole(a[by]) then return false end
      a[by .. "_seconds"] = nil
      local first, last = a[by .. "_first"], a[by .. "_last"]
      if a[by] > 0 and (not number(first) or not number(last) or last < first) then return false end
    end
    local sent = 0
    if a.heals ~= nil then
      if type(a.heals) ~= "table" then return false end
      for target, spells in pairs(a.heals) do
        if not f.actors[target] or type(spells) ~= "table" then return false end
        for label, r in pairs(spells) do
          if type(label) ~= "string" or type(r) ~= "table" or not whole(r.amount) or
              not whole(r.hits) or r.hits < 1 or r.hits > r.amount or not whole(r.max) or
              r.max < 1 or r.max > r.amount or
              not valid_part(r, r.hot_ticks, r.hot_amount, whole) or
              not valid_part(r, r.crits, r.crit_amount, whole) then return false end
          received[target] = (received[target] or 0) + r.amount
          sent = sent + r.amount
          if not whole(sent) then return false end
        end
      end
    end
    if sent ~= a.healing then return false end
    total = total + sent
    if not whole(total) then return false end
  end
  for name, a in pairs(f.actors) do if (received[name] or 0) ~= a.received then return false end end
  return total == (f.healing or 0)
end

return healing
