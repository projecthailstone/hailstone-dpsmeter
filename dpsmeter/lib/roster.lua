-- Resolve chat names against one snapshot. A name is only an alias when all its matches agree on credit.
local parse = require('lib.parse')
local roster = {}
roster.__index = roster

local UNKNOWN = { side = "other", reason = "unknown" }
local AMBIGUOUS = { side = "other", reason = "ambiguous" }

function roster.new(mq, hs)
  local self = setmetatable({ mq = mq, hs = hs, raid_available = type(hs.raid) == "function" }, roster)
  self:reset()
  return self
end

function roster:reset()
  self.me, self.scope, self.raid_active = "", "group", false
  self.raid, self.raid_at = nil, -math.huge
  self.player, self.requested, self.scans, self.scanned = nil, nil, 0, -math.huge
  self.pet_id = 0
  self.names, self.aliases, self.players, self.previous = {}, {}, {}, nil
end

-- Equal-named enemies still count under one name. Distinct owners or conflicting player/NPC roles do not.
local function index(map, key, entry)
  if key == "" then return end
  local old = map[key]
  if not old then
    map[key] = entry
  elseif old.name ~= entry.name or old.side ~= entry.side or old.owner ~= entry.owner or old.reason ~= entry.reason then
    map[key] = AMBIGUOUS
  elseif old.id ~= entry.id then
    old.id = nil
    old.shared = true
  end
end

local function pet(name, owner, attribution)
  if owner == AMBIGUOUS then return AMBIGUOUS end
  if not owner then return { side = "other", name = name, reason = "unresolved_pet" } end
  if owner.side == "enemy" then return { side = "enemy", name = name } end
  if owner.side == "other" then return { side = "other", name = name, reason = "scope" } end
  return { side = "friend", name = name, owner = owner.name, attribution = attribution or "Pet name" }
end

-- Some servers name a swarm instead of sending an owner id. Do not turn every possessive NPC into a pet.
local PET_SUFFIXES = { ["pet"] = true, ["warder"] = true, ["swarm pet"] = true }
-- EQEmu builds a temporary pet's name from its owner's with a backtick: "Soandso`s Animated Corpse" (Wake the
-- Dead, Army of the Dead), "Soandso`s Doppelganger", or a swarm named for its spell.
local BUILT_NAME_MARK = "`"

local function named_pet(name, players)
  local owner, mark, suffix = name:lower():match("^(.-)([`'])s (.+)$")
  if not owner then return end
  if PET_SUFFIXES[suffix] then return pet(name, players[owner]) end
  -- Any other suffix counts only behind a known player's name: "Tunare`s Chosen" stays an NPC.
  if mark == BUILT_NAME_MARK and players[owner] then return pet(name, players[owner]) end
end

local function raid_snapshot(self)
  if not self.raid_available or self.requested ~= "raid" then return end
  local r = self.hs.raid()
  if r and r.active and type(r.name) == "table" and #r.name > 0 then return r end
end

local function scan(self, now)
  self.scanned, self.scans = now, self.scans + 1
  local p = self.player or {}
  local raid = self.raid
  local scope = self.requested
  if scope == "raid" and not raid then scope = "group" end
  self.raid_active = raid ~= nil
  -- Keep the last snapshot for late lines after a death. Never reuse sides across scope changes.
  self.previous = self.scope == scope and self.names or nil
  self.scope = scope
  local members, ids, pets, players, names, aliases = {}, {}, {}, {}, {}, {}
  local me = self.me:lower()
  local function player(name, class, id, member)
    if not name or name == "" then return end
    name = parse.display_name(name)
    local key = name:lower()
    if member then members[key] = true end
    local side = key == me and "me" or (members[key] or scope == "everyone") and "friend" or "other"
    local entry = { name = name, id = id, side = side, class = class, reason = side == "other" and "scope" or nil }
    players[key] = entry
    if id and id > 0 then ids[id] = entry end
    return entry
  end
  player(self.me, p.class, p.spawn_id, true)
  if raid then
    for i, name in ipairs(raid.name) do
      local e = player(name, raid.class and raid.class[i], raid.spawn_id and raid.spawn_id[i], true)
      local pet_id = raid.pet_spawn_id and raid.pet_spawn_id[i]
      if e and pet_id and pet_id > 0 then index(pets, pet_id, e) end
    end
  elseif scope == "group" then
    local group = self.mq.TLO.Group
    for i = 1, tonumber(group.Members()) or 0 do player(group.Member(i).Name(), nil, nil, true) end
  end
  if p.pet_id and p.pet_id > 0 and me ~= "" then index(pets, p.pet_id, players[me]) end

  -- Fetch owners first. hs.spawns() is ordered by spawn id, which says nothing about ownership order.
  local all = self.hs.spawns() or {}
  for _, s in pairs(all) do
    if not s.corpse then
      if not s.npc or s.mercenary then
        player(s.name, s.class, s.id)
      else
        ids[s.id] = { side = "enemy", id = s.id, name = parse.display_name(s.name) }
      end
    end
  end
  for key, e in pairs(players) do index(names, key, e) end
  for _, s in pairs(all) do
    if not s.corpse and s.npc and not s.mercenary then
      local e = ids[s.id]
      local key = e.name:lower()
      local owner = pets[s.id]
      if s.owner and s.owner > 0 then
        local by_id = ids[s.owner]
        if owner and by_id and owner.name ~= by_id.name then owner = AMBIGUOUS end
        e = pet(e.name, owner or by_id, by_id and "Spawn owner" or "Roster pet")
      elseif owner then
        e = pet(e.name, owner, "Roster pet")
      else
        e = named_pet(e.name, players) or e
      end
      if e ~= AMBIGUOUS then e.id = s.id end
      index(names, key, e)
    end
  end
  for key, e in pairs(names) do index(aliases, parse.squash(key), e) end
  self.names, self.aliases, self.players = names, aliases, players
end

function roster:tick(now, p, scope)
  local pet_id = p and p.pet_id or 0
  local pet_changed = self.pet_id ~= pet_id
  self.pet_id = pet_id
  self.player, self.me = p, (p and p.name) or self.me
  -- A cache miss may refresh spawns halfway through classifying a hit. Keep the raid and effective
  -- scope stable for the whole batch so the script can finish the previous segment before a switch.
  if self.requested ~= scope or now - self.raid_at >= 1000 or (pet_changed and scope == "raid") then
    self.requested = scope
    self.raid, self.raid_at = raid_snapshot(self), now
    if scope == "raid" or scope ~= self.scope then return scan(self, now) end
  end
  -- A charmed NPC can turn hostile before the next periodic refresh.
  if pet_changed or now - self.scanned >= 1000 then scan(self, now) end
end

function roster:classify(name, now)
  if not name or name == "" then return UNKNOWN end
  if name == parse.ME then name = self.me end
  local key = name:lower()
  local known = self.names[key] or self.aliases[parse.squash(key)]
  if known then return known end
  local inferred = named_pet(name, self.players)
  if inferred and not inferred.reason then return inferred end
  now = now or self.mq.gettime()
  if now - self.scanned >= 250 and self.requested then
    scan(self, now)
    known = self.names[key] or self.aliases[parse.squash(key)]
    if known then return known end
    inferred = named_pet(name, self.players)
  end
  return (self.previous and self.previous[key]) or inferred or UNKNOWN
end

return roster
