local roster = require('lib.roster')
local parse = require('lib.parse')

local me = { name = "Sage", class = 8, spawn_id = 11, pet_id = 9 }
local function fixture(all, raid)
  local client = { spawns = function() return all end, raid = raid }
  local group = {
    Members = function() return 1 end,
    Member = function(i) return { Name = function() return i == 1 and "Bard" end } end,
  }
  return roster.new({ TLO = { Group = group }, gettime = function() return 10 end }, client)
end

case("roster: player, group, mercenaries, named pets and outsiders", function()
  local r = fixture({
    { id = 9, npc = true, name = "Scout" },
    { id = 10, npc = true, name = "Wolf", owner = 15 },
    { id = 12, npc = true, name = "An_Ogre01" },
    { id = 13, npc = true, name = "An_Ogre02", corpse = true },
    { id = 14, npc = true, name = "Outrider", mercenary = true },
    { id = 15, name = "Stranger" },
    { id = 16, npc = true, name = "Bard`s_Warder00" },
    { id = 17, npc = true, name = "Sage's_Challenge" },
  })
  r:tick(0, me, "group")
  eq(r:classify(parse.ME).side, "me")
  eq(r:classify("SAGE").class, 8)
  eq(r:classify("bard").side, "friend", "the roster also covers a member between spawns")
  eq(r:classify("Scout").owner, "Sage")
  eq(r:classify("Bard`s Warder").owner, "Bard")
  eq(r:classify("Bard`s Warder").attribution, "Pet name")
  eq(r:classify("Sage's Pet").owner, "Sage")
  eq(r:classify("Sage's Challenge").side, "enemy")
  eq(r:classify("an ogre").id, 12, "the corpse cannot make the live target ambiguous")
  eq(r:classify("Outrider").reason, "scope")
  eq(r:classify("Wolf").reason, "scope")
  eq(r:classify("Stranger").name, "Stranger")
  r:tick(1, me, "everyone")
  eq(r:classify("Wolf").owner, "Stranger")
  eq(r:classify("Outrider").side, "friend")
  eq(r:classify("Absent").reason, "unknown")
end)

case("roster: a charm break refreshes both the raid pet list and the spawn list", function()
  local player = { name = "Sage", spawn_id = 11, pet_id = 9 }
  local r = fixture({ { id = 9, name = "a_wisp03", npc = true } }, function()
    return { active = true, name = { "Sage" }, pet_spawn_id = { player.pet_id } }
  end)
  r:tick(0, player, "raid")
  eq(r:classify("a wisp").owner, "Sage")
  player.pet_id = 0
  r:tick(50, player, "raid")
  eq(r:classify("a wisp").side, "enemy")
  r:tick(100, player, "raid")
  eq(r.scans, 2)
end)

case("roster: temporary pets named for a known player count for that player", function()
  local r = fixture({
    { id = 15, name = "Stranger" },
    { id = 30, npc = true, name = "Sage`s_Animated_Corpse000" },
    { id = 31, npc = true, name = "Sage`s_Animated_Corpse001" },
    { id = 32, npc = true, name = "Bard`s_Swarm_of_Decay00" },
    { id = 33, npc = true, name = "Stranger`s_Doppelganger00" },
    { id = 34, npc = true, name = "Tunare`s_Chosen00" },
    { id = 35, npc = true, name = "Sage's_Challenge" },
  })
  r:tick(0, me, "group")
  eq(r:classify("Sage`s Animated Corpse").side, "friend", "several of one name are still one pet name")
  eq(r:classify("Sage`s Animated Corpse").owner, "Sage")
  eq(r:classify("Bard`s Swarm of Decay").owner, "Bard")
  eq(r:classify("Stranger`s Doppelganger").reason, "scope", "an outsider's pet is not an enemy")
  eq(r:classify("Tunare`s Chosen").side, "enemy", "no player of that name")
  eq(r:classify("Sage's Challenge").side, "enemy", "an apostrophe is not a built name")
  eq(r:classify("Sage`s Doppelganger").owner, "Sage", "summoned since the last scan")
  eq(r:classify("Absent`s Doppelganger").reason, "unknown")
  r:tick(1, me, "everyone")
  eq(r:classify("Stranger`s Doppelganger").owner, "Stranger")
end)

case("roster: raid names and owner ids survive missing spawns, only while in the raid", function()
  local raid = { active = true, name = { "Sage", "Mage" }, spawn_id = { 11, 22 }, class = { 8, 13 },
    pet_spawn_id = { 9, 23 }, group = { 1, 2 } }
  local r = fixture({
    { id = 23, name = "Tiger", npc = true },
    { id = 24, name = "Wisp", npc = true, owner = 22 },
    { id = 25, name = "Bard" },
  }, function() return raid end)
  r:tick(0, me, "raid")
  check(r.raid_available and r.raid_active)
  eq(r.scope, "raid")
  eq(r:classify("Mage").class, 13)
  eq(r:classify("Mage").id, 22)
  eq(r:classify("Tiger").owner, "Mage")
  eq(r:classify("Tiger").attribution, "Roster pet")
  eq(r:classify("Wisp").owner, "Mage")
  eq(r:classify("Wisp").attribution, "Spawn owner")
  eq(r:classify("Bard").reason, "scope", "not on this raid list")
  raid.active = false
  eq(r:classify("a new spawn", 500).reason, "unknown")
  eq(r.scope, "raid", "a mid-hit refresh must not mix two scopes")
  eq(r:classify("Mage").side, "friend")
  r:tick(1000, me, "raid")
  eq(r.scope, "group")
  eq(r.raid_active, false)
  eq(r:classify("Mage").reason, "unknown")
  eq(r:classify("Bard").side, "friend")
  eq(r:classify("Wisp").reason, "unresolved_pet")
end)

case("roster: a missing, empty or offline raid API falls back to the group", function()
  local r = fixture({})
  r:tick(0, me, "raid")
  eq(r.raid_available, false)
  eq(r.scope, "group")
  eq(r:classify("Bard").side, "friend")
  for _, fn in ipairs({ function() return nil end, function() return { active = true, name = {} } end }) do
    r = fixture({}, fn)
    r:tick(0, me, "raid")
    eq(r.raid_available, true)
    eq(r.scope, "group")
    eq(r:classify("Bard").side, "friend")
  end
end)

case("roster: ambiguity never depends on spawn enumeration order", function()
  local all = {
    { id = 1, name = "an_old_wolf00", npc = true },
    { id = 2, name = "an_oldwolf00", npc = true },
    { id = 3, name = "Hawk", npc = true, owner = 11 },
    { id = 4, name = "Hawk", npc = true, owner = 5 },
    { id = 5, name = "Bard" },
    { id = 6, name = "a_rat00", npc = true },
    { id = 7, name = "a_rat01", npc = true },
    { id = 8, name = "Echo", npc = true, owner = 999 },
  }
  local r = fixture(all)
  for t = 0, 1000, 1000 do
    r:tick(t, me, "group")
    eq(r:classify("An old wolf").id, 1)
    eq(r:classify("anoldwolf").reason, "ambiguous")
    eq(r:classify("Hawk").reason, "ambiguous")
    eq(r:classify("a rat").side, "enemy")
    eq(r:classify("a rat").id, nil, "same-name NPCs cannot identify a single spawn")
    eq(r:classify("a rat").shared, true)
    eq(r:classify("Echo").reason, "unresolved_pet")
    all[1], all[2], all[3], all[4] = all[2], all[1], all[4], all[3]
  end
end)

case("roster: known # names and collapsed aliases take no extra spawn scans", function()
  local all = { { id = 4, name = "##An_old_drake03", npc = true } }
  local r = fixture(all)
  r:tick(0, me, "group")
  for now = 50, 950, 50 do
    r:tick(now, me, "group")
    eq(r:classify("An old drake", now).name, "An old drake")
    eq(r:classify("anolddrake", now).id, 4)
  end
  eq(r.scans, 1)
  all[2] = { id = 5, name = "a_wisp01", npc = true }
  eq(r:classify("a wisp", 970).id, 5)
  eq(r.scans, 2)
  eq(r:classify("another", 1000).reason, "unknown")
  eq(r.scans, 2)
  all[2] = nil
  r:tick(2000, me, "group")
  eq(r:classify("a wisp", 2010).id, 5, "late line")
  r:reset()
  r:tick(2100, me, "group")
  eq(r:classify("a wisp", 2110).reason, "unknown", "zone boundary")
end)
