-- Local summaries only. Never send chat commands, copy raw combat lines or accept a filename from a command.
local fights = require('lib.fights')
local recap = require('lib.recap')
local observations = require('lib.observations')
local compare = require('lib.compare')
local evidence = require('lib.evidence')
local library = require('lib.library')
local report = {}

local text = compare.labels({})
local metrics = {
  damage = { unit = "DPS", label = "damage", sum = "total" },
  healing = { unit = "HPS", label = "healed", sum = "healing" },
  received = { unit = "HPS", label = "received", sum = "healing" },
  taken = { unit = "DTPS", label = "taken", sum = "taken" },
}

function report.recap(d)
  local gap = d.last_heal and ("last heal %.1fs before death"):format(d.last_heal) or "no heal seen"
  return ("%s slain by %s | last %ds%s | %d taken, %d healed | %s"):format(
    text(d.victim), text(d.killer or "unknown"), d.seconds, d.truncated and " (partial)" or "",
    d.damage, d.healing, gap)
end

local function pet_policy(f, opts)
  if opts.pets == "merged" or opts.pets == "separate" then return opts.pets end
  if f.evidence and f.evidence.changed and f.evidence.outgoing_partial then
    return "as captured (owner corrections unavailable)"
  end
  if f.mixed_pets then return "mixed" end
  if f.merge_pets == nil then return "as captured" end
  return f.merge_pets and "merged" or "separate"
end

local function key(id)
  if id >= library.BASE then return "S" .. (id - library.BASE) end
  return "#" .. id
end

-- A victim is the creature hit, before any pet credit. Never split a mob total proportionally.
local function victims(f, attacker)
  local e = f.evidence
  if not e or e.incoming_partial then return nil, "Per-victim breakdown unavailable." end
  local by, rows, total = {}, {}, 0
  for _, hit in ipairs(e.incoming) do
    if hit.hits + hit.avoided > 0 and (not attacker or hit.attacker == attacker) then
      local r = by[hit.victim]
      if not r then
        r = { name = hit.victim, value = 0, hits = 0, avoided = 0,
          class = f.actors[hit.victim] and f.actors[hit.victim].class }
        by[hit.victim], rows[#rows + 1] = r, r
      end
      r.value, total = r.value + hit.damage, total + hit.damage
      r.hits, r.avoided = r.hits + hit.hits, r.avoided + hit.avoided
    end
  end
  table.sort(rows, function(a, b)
    if a.value ~= b.value then return a.value > b.value end
    return a.name < b.name
  end)
  return rows, total
end

-- Retain the rank and denominator of the whole view when showing a class, one actor or the first N.
local function view(raw, opts)
  local metric = opts.metric or "damage"
  local stat = metrics[metric]
  if not stat then return nil, "Choose damage, healing, received or taken." end
  local f, err = evidence.project(raw, metric == "damage" and opts or {})
  if not f then return nil, err end
  local v = {
    f = f, opts = opts, metric = metric, stat = stat, total = f[stat.sum],
    actor = metric == "taken" and opts.victim or opts.actor,
    seconds = f.duration or fights.duration(f), label = compare.labels(opts, raw),
    rows = {}, selected = {}, quality = compare.quality(f), pets = pet_policy(f, metric == "damage" and opts or {}),
    healing = metric == "healing" or metric == "received",
    damage_only = metric == "damage" and (opts.target or opts.ability),
  }
  if (opts.ability or opts.partner) and not v.actor then return nil, "Choose a player first." end
  local rows
  if metric == "taken" and (opts.victim or opts.attacker) then
    rows, v.total = victims(f, opts.attacker)
    if not rows then return nil, v.total end
    v.actual, v.pets = true, "actual victims"
  else
    rows = fights.ranked(f, metric)
  end
  local class = tonumber(opts.class) or 0
  local top = math.max(0, math.floor(tonumber(opts.top) or 0))
  v.filtered = v.actor or top > 0 or class > 0 or v.actual or v.damage_only or opts.partner
  for i, r in ipairs(rows) do
    if (not v.actor or r.name == v.actor) and (class == 0 or r.class == class) then
      r.rank = i
      if metric == "damage" and opts.ability then
        for _, ab in ipairs(fights.abilities(f, r.name)) do
          if ab.name == opts.ability then r.detail = ab break end
        end
        if not r.detail then return nil, "Selected ability unavailable." end
        r.value, r.hits = r.detail.damage, r.detail.hits
      elseif v.healing and opts.partner then
        r.spells = fights.heal_spells(f, r.name, metric, opts.partner)
        if #r.spells == 0 then return nil, "No recorded heals for this pair." end
        r.value, r.hits = 0, 0
        for _, spell in ipairs(r.spells) do
          r.value, r.hits = r.value + spell.amount, r.hits + spell.hits
        end
      end
      r.pct = v.total and v.total > 0 and 100 * r.value / v.total or nil
      v.rows[#v.rows + 1], v.selected[r.name] = r, r
      if top > 0 and #v.rows == top then break end
    end
  end
  if #v.rows == 0 and v.actor then return nil, "No records for this player in the selected view." end
  return v
end

local function details(v, r, lines)
  local f, name = v.f, r.name
  if v.metric == "taken" then
    local tank = f.tanks and f.tanks[name]
    if tank and not v.opts.attacker then
      lines[#lines + 1] = ("    Actual victim · %d peak in 3s · %d max hit · %d avoided"):format(
        tank.spike, tank.max, tank.misses)
    end
    if v.quality.incoming ~= "recorded" then
      lines[#lines + 1] = "    Per-victim breakdown unavailable"
      return
    end
    for _, m in ipairs(evidence.attackers(f, name)) do
      if not v.opts.attacker or m.name == v.opts.attacker then
        lines[#lines + 1] = ("    %s · %d taken"):format(v.label(m.name), m.dealt)
        if v.actor then
          local attacks, results = fights.mob_attacks(f, m.name, name)
          for _, a in ipairs(attacks) do
            lines[#lines + 1] = ("      %s · %d taken · %d hits · %d avoided"):format(
              v.label(a.name), a.damage, a.hits, a.avoided)
            for _, part in ipairs(a.specials or {}) do
              if part.name ~= "Ordinary" then
                lines[#lines + 1] = ("          %s · %d of %d"):format(part.name, part.damage, a.damage)
              end
            end
          end
          for _, result in ipairs(results) do
            lines[#lines + 1] = ("      %s · %d"):format(result.name, result.count)
          end
        end
      end
    end
    return
  end
  local list = v.healing and (r.spells or fights.heal_spells(f, name, v.metric))
    or (r.detail and { r.detail } or fights.abilities(f, name))
  for _, ab in ipairs(list) do
    local crit = ab.crit_pct and (" · %.1f%% crit dmg"):format(ab.crit_pct) or ""
    lines[#lines + 1] = ("    %s · %d %s · %d hits · %d max%s"):format(
      v.label(ab.name), ab.amount or ab.damage, v.stat.label, ab.hits, ab.max, crit)
  end
end

function report.preview(f, head, opts)
  opts = opts or {}
  local v, err = view(f, opts)
  if not v then return nil, err end
  local label, stat, q = v.label, v.stat, v.quality
  local total = v.total and ("%.0f %s · %.1f %s"):format(v.total, stat.label, v.total / v.seconds, stat.unit)
    or stat.label .. " unavailable"
  local title = ("Combat Meter · %.1fs · %s"):format(v.seconds, total)
  local title_name = f.saved_label and compare.title(f, label, opts.anonymous) or label(head.name)
  local name = f.id > 0 and (key(f.id) .. " " .. title_name) or title_name
  local scope = { name, label(head.scope or "unknown"), v.actual and v.pets or "pets " .. v.pets,
    ("%d deaths"):format(#f.deaths), f.id > 0 and "full fight time" or "summed combat time" }
  local function note(s) scope[#scope + 1] = s end
  if f.count then note(f.count .. " fights") end
  if f.mixed_targets then note("mixed capture targets")
  elseif head.target then note("focus " .. label(head.target)) end
  if f.mixed_pets and opts.pets then note("mixed captured pet settings") end
  if opts.target then note("target " .. label(opts.target)) end
  if opts.attacker then note("from " .. label(opts.attacker)) end
  if opts.ability then note(label(opts.ability)) end
  if opts.partner then note((v.metric == "received" and "from " or "to ") .. label(opts.partner)) end
  if (tonumber(opts.class) or 0) > 0 then note("class " .. opts.class) end
  if v.actor then note("selected " .. label(v.actor))
  elseif (tonumber(opts.top) or 0) > 0 then note("top " .. opts.top) end
  if opts.anonymous then note("anonymous") end
  if v.healing and q.healing_data ~= "recorded" then note("heals " .. q.healing_data) end
  if v.healing and (q.grace_healing or 0) > 0 then note(q.grace_healing .. " healed after last damage") end
  if q.diagnostics ~= "recorded" then note("diagnostics " .. q.diagnostics) end
  if q.links ~= "recorded" then note("linked detail " .. q.links) end
  if (q.unresolved or 0) > 0 then note(q.unresolved .. " unresolved messages") end
  local lines = { table.concat(scope, " · ") }
  for _, r in ipairs(v.rows) do
    local pct = r.pct and (" · %.1f%%"):format(r.pct) or ""
    lines[#lines + 1] = ("%d. %s    %.1f %s    %d %s%s"):format(
      r.rank, label(r.name), r.value / v.seconds, stat.unit, r.value, stat.label, pct)
    if opts.detailed then details(v, r, lines) end
  end
  if #v.rows == 0 then lines[#lines + 1] = "No matching records" end
  return { title = title, lines = lines, count = #v.rows, anonymous = opts.anonymous }
end

local function show(hs, preview, err)
  if not preview then return false, err end
  local title, page = preview.title, {}
  if #title > 80 then page[1], title = title, "Combat Meter" end
  local function flush()
    if not (hs.chat_group and hs.chat_group(title, page)) then
      hs.chat(title, 15)
      for _, line in ipairs(page) do hs.chat(line, 15) end
    end
    page = {}
  end
  for _, line in ipairs(preview.lines) do
    -- Group limits are in bytes. A long compound name must not split a UTF-8 character.
    local start = 1
    while start <= #line do
      local next_byte = math.min(start + 1024, #line + 1)
      while next_byte > start and next_byte <= #line and line:byte(next_byte) & 192 == 128 do
        next_byte = next_byte - 1
      end
      if next_byte == start then next_byte = start + 1024 end
      page[#page + 1] = line:sub(start, next_byte - 1)
      start = next_byte
      if #page == 32 then flush() end
    end
  end
  if #page > 0 then flush() end
  return true, "Report shown in local chat."
end

function report.show(hs, f, head, opts)
  return show(hs, report.preview(f, head, opts))
end

-- A quoted spreadsheet cell can still be evaluated. Remove chat controls, then escape formula prefixes.
local function field(v)
  if v == nil or v == "" then return '""' end
  if type(v) == "number" then return tostring(v) end
  local s = text(v)
  if s:find("^%s*[=+@%-]") then s = "'" .. s end
  return '"' .. s:gsub('"', '""') .. '"'
end

local LIMIT = 8 * 1024 * 1024
local TOO_LARGE = "Report exceeds 8 MiB. Choose fewer fights or players."
local function csv_writer(columns)
  local lines = { table.concat(columns, ",") }
  local bytes = #lines[1] + 2
  local function write(values)
    if bytes > LIMIT then return end
    local cells = {}
    for i, name in ipairs(columns) do cells[i] = field(values[name]) end
    local line = table.concat(cells, ",")
    bytes = bytes + #line + 2
    lines[#lines + 1] = line
  end
  local function finish()
    if bytes > LIMIT then return nil, TOO_LARGE end
    return table.concat(lines, "\r\n") .. "\r\n"
  end
  return write, finish
end

local columns = {
  "row", "encounter", "start_local", "zone", "scope", "focus", "seconds", "actor", "kind", "ability",
  "damage", "dps", "hits", "misses", "melee_hit_pct", "melee_crits", "spell_crits", "resists", "pet_damage",
  "taken", "active_dps", "participation_dps", "healing", "hps", "received", "recipient", "heal_crits", "hot_ticks",
  "largest_heal", "death_at_s", "killer", "last_heal_before_s", "coverage_s", "observed_s", "coverage_pct",
  "peak_taken_3s", "failed_swings", "fight_id", "metric", "rank", "share_pct", "view_target", "pets", "opponent",
  "source", "owner", "attribution", "special", "max_hit", "avoided", "avoid_pct", "crit_damage", "crit_damage_pct",
  "dtps", "received_hps", "class_id", "deaths", "capture_owner", "fight_count",
  "resist_data", "healing_data", "outgoing_data", "incoming_data", "diagnostics_data", "cast_data",
  "grace_healing", "events", "amount", "cast_at_s", "direct_or_unspecified_healing", "hot_healing", "critical_healing",
}

local function keys(t)
  local list = {}
  for k in pairs(t or {}) do list[#list + 1] = k end
  table.sort(list)
  return list
end

local function heal_rows(v, write)
  local opts, label, received = v.opts, v.label, v.metric == "received"
  for _, caster in ipairs(keys(v.f.actors)) do
    local heals = v.f.actors[caster].heals
    for _, recipient in ipairs(keys(heals)) do
      local name, partner = received and recipient or caster, received and caster or recipient
      if (not v.filtered or v.selected[name]) and (not opts.partner or opts.partner == partner) then
        local spells = heals[recipient]
        for _, spell in ipairs(keys(spells)) do
          local h = spells[spell]
          write("heal", caster, { kind = "heal", ability = label(spell), healing = h.amount, hits = h.hits,
            hps = h.amount / v.seconds, recipient = label(recipient), heal_crits = h.crits or 0,
            hot_ticks = h.hot_ticks or 0, largest_heal = h.max, direct_or_unspecified_healing = h.amount - (h.hot_amount or 0),
            hot_healing = h.hot_amount or 0, critical_healing = h.crit_amount or 0 })
        end
      end
    end
  end
end

local function actor_rows(v, write)
  local opts, f, label = v.opts, v.f, v.label
  local healers, ranks, order, deaths = {}, {}, {}, {}
  for _, name in ipairs(f.deaths) do deaths[name] = (deaths[name] or 0) + 1 end
  for _, r in ipairs(fights.ranked(f, "healing")) do healers[r.name] = r end
  for _, r in ipairs(fights.ranked(f, "damage")) do ranks[r.name] = r end
  for _, r in ipairs(v.rows) do order[#order + 1] = r.name end
  -- Keep players who only took damage or healed in an unrestricted export.
  if not v.filtered then
    for _, name in ipairs(keys(f.actors)) do
      if not v.selected[name] then order[#order + 1] = name end
    end
  end
  for _, name in ipairs(order) do
    local r, a = v.selected[name], f.actors[name]
    local cols = { rank = r and r.rank, share_pct = r and r.pct, class_id = a and a.class }
    if not v.damage_only then cols.deaths = deaths[name] or 0 end
    if v.actual then
      cols.taken, cols.hits, cols.avoided = r.value, r.hits, r.avoided
      cols.opponent = opts.attacker and label(opts.attacker)
    elseif v.healing and opts.partner then
      cols[v.metric], cols.hits = r.value, r.hits
      if v.metric == "received" then cols.source = label(opts.partner) else cols.recipient = label(opts.partner) end
    else
      local d, h, tank = ranks[name] or {}, healers[name], f.tanks and f.tanks[name]
      local ab = r and r.detail
      local resists = d.resists_available and (not ab or ab.resists_available)
      cols.damage = ab and ab.damage or a.damage
      cols.dps, cols.hits = cols.damage / v.seconds, ab and ab.hits or a.hits
      cols.resist_data = resists and "personal notices" or "unavailable"
      if resists then cols.resists = ab and ab.resists or a.resists end
      if ab then
        cols.kind, cols.ability, cols.max_hit = ab.kind, label(ab.name), ab.max
        cols.crit_damage, cols.crit_damage_pct = ab.crit_damage, ab.crit_pct
      else
        if not f.projected then cols.misses = a.misses end
        cols.melee_hit_pct, cols.pet_damage = d.accuracy, a.pet
        cols.melee_crits, cols.spell_crits, cols.crit_damage = a.melee_crits, a.spell_crits, a.crit_damage
        cols.crit_damage_pct = a.crit_damage and a.damage > 0 and 100 * a.crit_damage / a.damage or nil
        cols.max_hit = a.max
        if not v.damage_only then cols.taken = a.taken end
        cols.active_dps, cols.participation_dps = d.active_dps, d.participation_dps
        if f.healing ~= nil and not v.damage_only then
          cols.healing, cols.received = a.healing, a.received
          if h then
            cols.heal_crits, cols.hot_ticks, cols.largest_heal = h.crits, h.hot_ticks, h.max
            cols.direct_or_unspecified_healing, cols.hot_healing, cols.critical_healing =
              h.other_amount, h.hot_amount, h.crit_amount
          end
        end
      end
      if tank and not v.damage_only then cols.peak_taken_3s, cols.failed_swings = tank.spike, tank.misses end
    end
    cols.dtps = cols.taken and cols.taken / v.seconds
    cols.received_hps = cols.received and cols.received / v.seconds
    cols.hps = cols.healing and cols.healing / v.seconds
    write("actor", name, cols)
    if not v.filtered or v.metric == "damage" then
      for _, ab in ipairs(fights.abilities(f, name)) do
        if not opts.ability or ab.name == opts.ability then
          write("ability", name, { kind = ab.kind, ability = label(ab.name), damage = ab.damage,
            dps = ab.dps, hits = ab.hits, max_hit = ab.max, share_pct = ab.pct, crit_damage = ab.crit_damage,
            crit_damage_pct = ab.crit_pct, resist_data = ab.resists_available and "personal notices" or "unavailable",
            resists = ab.resists_available and ab.resists or nil })
        end
      end
    end
  end
end

-- These summaries belong to a whole mob, not to the selected tank. Keep parent and component rows distinct.
local function attack_rows(v, write)
  for _, m in ipairs(fights.mobs(v.f)) do
    if m.dealt > 0 or v.f.mobs[m.name].avoided then
      local attacks, results = fights.mob_attacks(v.f, m.name)
      write("attacker", m.name, { taken = m.dealt, kind = #attacks > 0 and "all victims" or "detail unavailable" })
      for _, r in ipairs(attacks) do
        write("attack", m.name, { kind = r.kind, ability = v.label(r.name), taken = r.damage, hits = r.hits,
          max_hit = r.max, avoided = r.avoided, avoid_pct = r.avoid_pct, share_pct = r.pct })
        for _, p in ipairs(r.specials or {}) do
          write("special", m.name, { kind = r.kind, ability = v.label(r.name), special = p.name,
            taken = p.damage, hits = p.hits, max_hit = p.max })
        end
      end
      for _, result in ipairs(results) do
        write("avoid", m.name, { kind = result.name, avoided = result.count })
      end
    end
  end
end

local function linked_rows(v, write)
  local e, opts, label = v.f.evidence, v.opts, v.label
  if not e then return end
  if not v.filtered or v.metric == "damage" then
    for _, r in ipairs(e.outgoing) do
      local ab = opts.ability and v.selected[r.actor] and v.selected[r.actor].detail
      if r.hits > 0 and (not v.filtered or v.selected[r.actor]) and (not opts.ability or (ab and ab.kind == r.kind
          and v.f.actors[r.actor].abilities[ab.name].name == (r.actor ~= r.source and "Pet: " or "") .. r.ability)) then
        write("outgoing", r.actor, { source = label(r.source), owner = label(r.override or r.owner), capture_owner = label(r.owner),
          opponent = label(r.target), ability = label(r.ability), kind = r.kind, attribution = label(r.reason),
          damage = r.damage, hits = r.hits, max_hit = r.max, crit_damage = r.crit_damage })
      end
    end
  end
  if not v.filtered or v.metric == "taken" then
    for _, r in ipairs(e.incoming) do
      if r.hits + r.avoided > 0 and (not v.filtered or v.selected[r.victim])
          and (not opts.attacker or r.attacker == opts.attacker) then
        local attacker, ability = label(r.attacker), label(r.ability)
        write("incoming", r.victim, { opponent = attacker, kind = r.kind, ability = ability, special = r.special,
          taken = r.damage, hits = r.hits, max_hit = r.max, avoided = r.avoided })
        for _, result in ipairs(keys(r.results)) do
          write("incoming_avoid", r.victim, { opponent = attacker, kind = result, ability = ability,
            avoided = r.results[result] })
        end
      end
    end
  end
  if not v.filtered then
    for _, cast in ipairs(e.casts or {}) do
      write("cast", v.f.me or opts.me, { kind = "observed start", ability = label(cast.name),
        cast_at_s = cast.age, fight_id = cast.fight })
    end
  end
end

-- Sum actor rows only. A linked event, its parent ability and the actor all describe the same amount.
function report.csv(raw, head, opts)
  opts = opts or {}
  local v, err = view(raw, opts)
  if not v then return nil, err end
  local f, q, label = v.f, v.quality, v.label
  local append, finish = csv_writer(columns)
  local wall = f.wall and os.date("%Y-%m-%d %H:%M:%S", f.wall) or ""
  local encounter = f.saved_label and compare.title(f, label, opts.anonymous) or label(head.name)
  local function write(kind, name, cols)
    cols.row, cols.encounter, cols.start_local, cols.zone = kind, encounter, wall, label(head.zone)
    cols.scope, cols.focus = label(head.scope), f.mixed_targets and "mixed" or label(head.target)
    cols.seconds, cols.actor, cols.fight_count = v.seconds, label(name), f.count or 1
    cols.fight_id, cols.metric, cols.view_target, cols.pets = cols.fight_id or f.id, v.metric, label(opts.target), v.pets
    cols.healing_data, cols.outgoing_data, cols.incoming_data = q.healing_data, q.outgoing, q.incoming
    cols.diagnostics_data, cols.cast_data = q.diagnostics, q.casts
    append(cols)
  end
  actor_rows(v, write)
  if not v.filtered or v.healing then heal_rows(v, write) end
  if not v.filtered then attack_rows(v, write) end
  linked_rows(v, write)
  for _, d in ipairs(recap.list(f)) do
    if not v.damage_only and (not v.filtered or v.selected[d.victim]) then
      write("death", d.victim, { kind = d.truncated and "partial" or "recap", death_at_s = d.age,
        killer = label(d.killer), last_heal_before_s = d.last_heal, taken = d.damage,
        received = d.healing, observed_s = d.seconds, fight_id = d.fight })
    end
  end
  for _, e in ipairs(observations.list(f)) do
    if not v.damage_only and (not v.filtered or v.selected[e.target]) then
      write("effect", e.target, { kind = e.kind, ability = label(e.name), coverage_s = e.seconds,
        observed_s = e.observed, coverage_pct = e.pct })
    end
  end
  write("capture", nil, { kind = "entire fight", events = q.unresolved, grace_healing = q.grace_healing })
  for _, r in ipairs(f.diagnostics or {}) do
    if r.count > 0 then write("diagnostic", nil, { kind = r.name, events = r.count, amount = r.damage }) end
  end
  return finish()
end

-- Long form keeps each metric and its units together. An empty delta means a side was unobserved.
local totals = { "duration", "damage", "dps", "hits", "taken", "dtps", "healing", "hps", "received",
  "kills", "deaths", "grace_healing", "unresolved" }
local players = { "damage", "dps", "hits", "pct", "taken", "dtps", "healing", "hps", "received", "deaths" }
local spells = { "damage", "dps", "hits", "pct" }
local heals = { "healing", "hps", "hits", "pct" }
local received = { "received", "hps", "hits", "pct" }
local taken = { "taken", "dtps", "hits", "pct" }

function report.compare_csv(c)
  local write, finish = csv_writer({ "row", "actor", "kind", "ability", "status", "metric", "a", "b", "delta_b_minus_a" })
  local function group(kind, r, actor, fields)
    for _, field_name in ipairs(fields) do
      write({ row = kind, actor = actor, kind = r.kind, ability = r.kind and r.name, status = r.status,
        metric = field_name, a = r.a and r.a[field_name], b = r.b and r.b[field_name], delta_b_minus_a = r.delta[field_name] })
    end
  end
  group("pull", c, nil, { "id", "name", "encounter", "zone", "scope", "target", "links", "diagnostics", "healing_data" })
  write({ row = "pull", metric = "pets", a = pet_policy(c.a, {}), b = pet_policy(c.b, {}) })
  if c.target then write({ row = "view", metric = "target", a = c.target, b = c.target }) end
  if c.pets then write({ row = "view", metric = "pets", a = c.pets, b = c.pets }) end
  group("total", c, nil, totals)
  for _, s in ipairs(c.warnings) do write({ row = "warning", status = s }) end
  for _, r in ipairs(c.rows) do group("actor", r, r.label, players) end
  for _, r in ipairs(c.abilities) do group("ability", r, c.actor_label, spells) end
  for _, r in ipairs(c.heals) do group("heal", r, c.actor_label, heals) end
  for _, r in ipairs(c.received) do group("received", r, c.actor_label, received) end
  for _, r in ipairs(c.taken) do group("victim", r, c.actor_label, taken) end
  return finish()
end

local function fmt(n, sign)
  if not n then return "-" end
  return (sign and "%+.1f" or "%.1f"):format(n)
end

local function change(r, metric)
  return ("%s to %s (%s)"):format(fmt(r.a and r.a[metric]), fmt(r.b and r.b[metric]), fmt(r.delta[metric], true))
end

function report.compare_preview(c)
  local lines = {}
  local function describe(id, t)
    lines[#lines + 1] = ("%s · %s %s · %s · %s · %.1fs · focus %s · pets %s"):format(
      id, key(t.id), t.name, t.zone, t.scope, t.duration, t.target or "all", pet_policy(t, {}))
  end
  describe("A", c.a)
  describe("B", c.b)
  if c.target then lines[#lines + 1] = "Damage to " .. c.target end
  if c.pets then lines[#lines + 1] = "Pet view · " .. c.pets end
  for _, warning in ipairs(c.warnings) do lines[#lines + 1] = warning end
  local function summary(name, r)
    lines[#lines + 1] = ("%s · DPS %s · hits %s · HPS %s · deaths %s"):format(
      name, change(r, "dps"), change(r, "hits"), change(r, "hps"), change(r, "deaths"))
  end
  summary("Total", c)
  for _, r in ipairs(c.rows) do summary(r.label, r) end
  local function breakdown(list, metric, title)
    if #list == 0 then return end
    lines[#lines + 1] = c.actor_label .. " · " .. title
    for _, r in ipairs(list) do
      lines[#lines + 1] = ("%s (%s) · %s %s · hits %s · share %% %s"):format(
        r.name, r.kind, metric:upper(), change(r, metric), change(r, "hits"), change(r, "pct"))
    end
  end
  breakdown(c.abilities, "dps", "Damage abilities")
  breakdown(c.heals, "hps", "Healing spells")
  breakdown(c.received, "hps", "Healing received")
  breakdown(c.taken, "dtps", "Damage taken · actual victim")
  return { title = "Combat Meter · Comparing A to B (B minus A)", lines = lines, count = #c.rows,
    anonymous = c.anonymous, comparison = true }
end

function report.show_compare(hs, c)
  return show(hs, report.compare_preview(c))
end

-- Anonymous exports must never pass a character or server name to the writer, even on failure.
local function save(mq, path, anonymous_file, contents, why)
  if not contents then return false, why end
  if #contents > LIMIT then return false, TOO_LARGE end
  if type(mq._write_config) ~= "function" then return false, "This client has no report writer." end
  if anonymous_file then path = "dpsmeter/anonymous_" .. anonymous_file end
  local ok, result = pcall(mq._write_config, path, contents)
  if anonymous_file and not ok then return false, "Could not save anonymous report." end
  if not ok then return false, "Could not save report (" .. tostring(result) .. ")" end
  if result == false then return false, "Could not save report." end
  return true, "Saved " .. path .. " under scripts/config/dpsmeter/."
end

function report.export(mq, path, f, head, opts)
  return save(mq, path, opts and opts.anonymous and "report.csv", report.csv(f, head, opts))
end

function report.export_compare(mq, path, c)
  return save(mq, path, c.anonymous and "comparison.csv", report.compare_csv(c))
end

function report.export_text(mq, path, preview, err)
  if not preview then return false, err end
  local file = preview.anonymous and (preview.comparison and "comparison.txt" or "report.txt")
  return save(mq, path, file, preview.title .. "\r\n" .. table.concat(preview.lines, "\r\n") .. "\r\n")
end

return report
