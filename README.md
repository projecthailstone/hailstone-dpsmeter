# Combat Meter for Hailstone

Track damage, healing, deaths and charmed pets in the [Hailstone](https://github.com/projecthailstone)
EverQuest client. Combat Meter is an update to DPS Meter. It keeps the same `dpsmeter` script,
`/dps` commands, saved window position and fight history.

## Set up the meter

Click **Settings** on the meter or in the details sidebar, or type `/dps settings`. All options are on one page,
available even before your first fight.

- **Capture** selects **Group** (the default), **Raid** or **Everyone**, the target filter, pet credit and idle
  timeout. Raid uses the client's raid roster. When no roster is available the meter shows that it is counting
  Group instead. Everyone includes nearby players outside your raid.
- **Meter** selects **Fight**, **Login** or **History**, the bar limit (3–12, initially 6) and the hourly rates strip.
  The buttons on the compact meter switch between damage, healing, healing received and damage taken.
- Try a role preset. **Tank** pairs damage taken with healing received. **Healer** pairs healing done with
  damage taken. **Compact** returns to one damage meter and the hourly strip. Both meters follow the same
  fight. **Always show me** keeps your actual rank in the final visible slot if you fall below the cutoff.
  Adjust the bar text size, columns and names using the sample raid. Class and masked labels apply to the
  compact bars and their tips. The investigation screens still identify players. Reports have their own anonymity option.
- Check the build in Settings. Packaged releases show the release tag and a source checkout shows a development label.
- Set the **Death recap** window to 10–60 seconds. The default is 15 seconds. Changes apply to future deaths.
  Enable the optional floating **Charm** timer here or in the Charm tracker.
- **History** sets how many finished fights to keep (5–60, initially 40). Lowering it drops the oldest fights.
  **Reset hourly rates** restarts the platinum and AA counters. **Clear history** asks for confirmation and
  removes the active fight, recent history, charm history and current support observations. Library saves survive.

For a single boss, choose the roster before the pull, target the NPC and press **Focus target**. Changing your
in-game target leaves the filter in place. **All targets** or zoning releases it. Focus matches the NPC's
display name, so two enemies with the same name can overlap. It skips damage with no identifiable opponent.
Changing scope, focus or pet credit starts a new segment. It cannot reclassify earlier damage.

## Read the numbers

**The meter** opens when the script starts. It shows the selected rate, elapsed combat time, total, a 40-second
graph for a fight and class-coloured bars with each player's rate, amount and share. Your own bar is outlined. The
window grows and shrinks with the number of rows. Drag an empty area to move it or the bottom-right corner
to scale it. Click a player to inspect their abilities.

| View | Included fights and time |
|---|---|
| Fight | Current fight or most recent one. Time runs from first to last counted damage, at least one second. |
| Login | Retained fights since the script started for this character, including the current fight. Restarting the script starts a new login view. |
| History | All retained fights across logins, including the current fight. This is the original Session view. |

Both combined views divide by the sum of fight durations. A late joiner can have low overall DPS because earlier
fights are included. Hover a player to compare **participation DPS** (only fights where they dealt damage) and
**active DPS** (their first to last damage in each such fight, at least a second each). Active time includes gaps
between hits. Ability DPS uses the full selected duration. A combined view can include different roster scopes.

**Details** opens from the list button or `/dps details`. Select a fight, Login or History on the left.
Each fight shows its number beside the scope. Use this number for the optional command ID.

- Inspect damage done and taken, individual abilities, pets, mobs, deaths and kills. Melee accuracy uses melee
  hits and misses alone. A riposte report moves your latest matching weapon counterattack to Riposte.
  Each ability’s largest hit counts only hits still in its row. Direct hits, DoT ticks, shields, spell and melee crits and your resist notices are separate.
  A missing swing count leaves the percentage blank. Personal resist notices are only available for you,
  without a target filter. They cannot establish total casts or a resist percentage.
- A chosen player shows their **crit damage** and its share of their damage, their **crit rate** over melee and
  direct hits, the **average crit** against a normal hit, and a bar of normal against critical damage. The ability
  table's **Crit dmg %** column is the share of that ability's damage that was critical. Only hits paired with a crit
  notice count, so DoT ticks and damage shields show `-`. Triune shows DoT ticks as named spell hits and
  announces their crits, and puts the spell name after a critical blast. Those ticks can therefore show a
  crit damage share. An older record with a crit count but no amount shows `-`.
- The graph labels its averaging window (5 seconds, or 10 for more than 120 samples). Select a player to
  keep their line highlighted in gold even below the top five. Switch to one-second samples to inspect a burst.
  Click twice to measure an inclusive interval using the recorded seconds for the total and selected player.
  Tables and reports still cover the full fight. Click a red death marker to open its recap. The graph keeps
  up to 900 recent seconds. In a combined view, click a bar to inspect that fight.
- Use **Mobs** to restrict the displayed damage to one enemy after the fight. Inspect an ability to see its
  targets, its share of the player's damage and its contribution to each enemy. Try showing pets separately
  or together. These views leave capture untouched. The links hold totals, so a target or pet regrouping
  cannot reconstruct a second-by-second graph or a new activity clock.
- **End fight** closes a fight. **Delete** asks for confirmation. **Merge** joins a finished fight to its
  next older neighbour, including the gap in elapsed time. Both must be from this script run, with the same
  zone, scope, focus and pet setting. Merged graphs use whole seconds.

## Save, recall and compare

Open **Plugins > Combat Meter saved fights**, choose **Library & compare** in Details, or type
`/dps library`. The number on the library button counts long-term saves. The sidebar's **recent on disk**
count belongs to rolling history. Switch between **Saved only** and **All finished** to include recent pulls.

1. End a pull and press **Save**. For a custom label, open **Library & compare**, select one finished
   fight, enter a label (up to 80 UTF-8 bytes) and press **Save fight**. The command
   `/dps save 12 First attempt` saves recent fight 12. The confirmation gives it an independent ID such as **S1**.
2. Search the library by ID, encounter, label, date, zone or scope. Select **Inspect** or type
   `/dps recall S1` after a restart. A saved fight keeps the available details at save time. It does
   not count again toward Login or History. Rename it in the library or confirm **Remove** to free its slot.
3. Pick two rows in order and choose **Compare**, for example `/dps compare S1 S2`. A is the baseline.
   You can also compare a saved pull to a recent one with `/dps compare S1 27`.
   A positive change means B had more. Each rate uses that pull's own duration. Check the warnings about
   scope, focus, pet credit and incomplete data before interpreting changes. Select a player for ability,
   healing, received and incoming breakdowns. A missing side is distinguished from a measured zero.
4. **Combine** selects 2–12 finished fights, including non-adjacent pulls, and excludes time between them.
   Two 3,000-damage pulls of 30 seconds each give 100 DPS. **Merge** across a 60-second break gives
   50 DPS and replaces the originals in recent history. Combine and Compare leave both originals intact.

Saved fights have a separate index and individually loaded files under `scripts/config/dpsmeter/dpsmeter/`.
Back up the entire directory together, including the `saved_*.lua` index and records. IDs are local to the
server and character. There are up to 128 slots per character, subject to the host's shared quota of
64 MiB or 1,000 files across this script's characters. A single file can hold 8 MiB. Selecting several
saved fights is limited to 16 MiB of serialized data. A failed save is reported. A missing or damaged
record can be removed separately. If a failed write or removal leaves an unindexed file, the library
leaves it untouched and tries the next available slot. A damaged index disables library writes until restored.

## Reports

Open **Reports** on the selected fight. Choose the meter, player or opponent, class, rank limit,
detail level and anonymity, then check **Preview**. Selection only follows the chosen player and
ability, healing partner, or victim and attacker where available. Shares keep the full denominator.
The shortcut Report and Export buttons reuse the Modern report options. A live export refreshes the totals.
The slash commands use the meter metric and named output. Local chat never sends to other players.

Text and CSV saves replace the previous file of that type under `scripts/config/dpsmeter/dpsmeter/`.
Look for `<server>_<character>_report.txt`, `_report.csv`, `_comparison.txt` and `_comparison.csv`.
Anonymous output substitutes aliases for known participants, omits private saved labels and uses
`anonymous_report.txt`, `anonymous_report.csv`, `anonymous_comparison.txt` or `anonymous_comparison.csv`.
These four files are shared across characters and servers. Copy a file before saving another anonymous
export of the same type. Named exports stay separate. Check the contents before sharing. Raw chat is excluded.

The CSV includes actor ranks, timing, ability and healing breakdowns, attackers, avoided swings,
specials, source and target links, deaths, effect coverage, casts, capture diagnostics and data availability.
Sum only actor rows for the displayed roster. Ability and attack rows describe parts of the same damage.
Comparison CSV places A, B and the change on one row per metric. A blank change means at least one value
was unavailable.

## Healing and damage taken

**Healing** ranks casters. Pick a recipient to see which spells reached them. **Received** ranks recipients and
shows which spells and healers reached them. Both views show HPS, periodic ticks, exceptional heals, averages
and largest heals. Hover a row to compare explicit HoT ticks with direct or unspecified healing. Generic
messages can describe either kind of heal. Critical healing is a share
of the same total and can include both types. The graph uses the same fight clock as damage.

**Taken** opens on the clicked victim. Check the three-second peak, largest hit and failed swings,
then inspect the attackers, healing received or deaths. Switch to all victims for the roster total.
Older records can lack per-victim links. Expand a melee attack to separate ordinary hits, Rampage,
Wild Rampage and other observed specials. The parent already includes those amounts.
Select an attacker to see its damage by attack type (the melee verb as the chat names it, or the spell
or DoT), with hits, average, largest hit and how many of its melee attacks were avoided, and its avoided attacks
by result (miss, rune, block, parry, dodge, riposte, invulnerable and others). Opening misses count if the attacker joins
the fight within the idle timeout. A miss alone does not start a fight or add an attacker. When a spell report
identifies a previously unknown source, the remaining hits determine the largest unnamed hit.
These are counts only. Armor mitigation is not in the chat,
and the meter does not estimate damage that did not land. The compact meter ranks damage taken per player.

- Heals count only while a fight is open, including its idle grace period. They do not start or extend fights.
  The meter flags healing after the last damaging hit. A short fight can therefore show a high HPS value.
  Focus requires the recipient to have participated in the fight. The roster filter applies to both ends of
  a heal when the caster is known.
- The meter records the amounts the server reports. Range, filters and messages visible only to a caster or
  recipient can leave gaps. Unnamed heals keep an unknown source or spell. An exceptional heal notice needs
  a matching heal from the same caster for the same amount within one second.
- Overhealing cannot be calculated from the restored HP alone. Older fights without healing data are marked
  as unavailable. A combined view including them shows partial healing over the full selected time.

## Death recap, effects and support

Use **Death Recap** to select a death, see the killer, review damage and healing in order and find the last
heal. The HP graph uses actual samples. Buff gains and fades require consecutive visible snapshots. A local
summary is available from the selection or with `/dps recap`. The meter keeps up to 256 recent events per
victim and marks shortened recaps. A fight or combined selection keeps up to 96 recaps and 4,096 events.

**Effects** tracks visible DoTs, HoTs, defensive effects, mez, root and charm on you and your current
target. Each percentage uses the time that character's buff slots were observable. Switching targets or
losing the buff list interrupts sampling. The script never changes your target to gather data.

**Support** shows your cure notices, dispel and resurrection cast starts, and resurrection experience
regained. Cast starts cannot confirm success. Damage and healing per mana use your observed mana decreases.
Recovery between samples, drains, non-healing spells and pet credit can all affect those ratios.

## Charm tracker

Open `/dps charm` to see your current charmed pet, spell, elapsed time and remaining duration when the client
reports it. The optional floating timer works with the main meter hidden. Tracking begins when the client
confirms both ownership and a charm effect. A charm can break before the timer expires.

The tracker follows a charm across fights. It records damage dealt and taken from the same scoped events as
the meter, even with pet credit enabled. Review completed charms by NPC and spell, duration, breaks, DPS and
the gap from a break or death to the next charm. A surviving NPC losing its owner counts as a break.
If death chat arrives before the pet window updates, the stale pet cannot restart the timer or count twice.
Despawn or ambiguous loss stays unknown. Zoning ends the observation. Only completed records survive a restart.

## What counts

The first damaging exchange between your side and an NPC starts a fight. Incoming-only encounters are kept.
The default idle timeout is six seconds. At settings of six seconds or more, periodic damage gets at least
eight seconds after the last tick. Others hitting the same enemy can extend the wait by up to six seconds
without adding their damage or idle time to your DPS. When the last active enemy dies, the wait shortens
to 2.5 seconds. An unrelated death does not end the fight. Repeated same-name kills can be ambiguous.

**Capture** in the details sidebar shows counts and amounts since the script started on this character, across
scope changes. Check outside-scope hits, other targets, unknown sources or targets, unresolved pet owners,
unpaired crit notices and unreadable damage lines here. These counters only see messages reaching your client.

**Analysis** shows the selected fight's counters and amounts. Separate intended exclusions from unknown
identities and unpaired notices. **Ownership** explains source credit. Select a recorded pet and enter
an existing participant's name to reassign that pet and owner pair on one finished recent fight. Undo
restores captured credit. Save a new snapshot after a correction. Archived fights remain unchanged.
**Cast order** shows your observed cast starts and counts during combat. Sampling can miss short casts
and back-to-back casts. A start alone establishes neither a hit nor a completed cast.

- Server message range and filters can hide other players' hits, spells, pet damage or DoTs. Hailstone supplies
  full combat sentences to the script before shortening them for display. For a missing spell, compare the same
  target, amount and time in the caster's own log and the observer's log.
- Direct non-melee hits without a spell name appear as **Unknown direct / proc**. Named spells and DoT ticks
  retain their labels. Casting and crit notices add no damage. Each crit notice matches at most one hit from
  the same source with the same type and amount within one second. Named notices reject conflicting spell names.
  When the hit is unnamed a match can still be ambiguous. For your own melee attacks, including Slay
  Undead, the meter checks the most recent matching hit first. Other notices match a following hit.
  If the matching hit belongs to a fight you ended or cleared, the late notice stays unpaired and gives
  no credit to the next fight.
- By default pets count toward their owners. The meter uses explicit ownership, roster and spawn IDs and
  recognisable pet, swarm pet and warder names with a known owner. A temporary pet the server names for a known
  player with a backtick (``Soandso`s Animated Corpse`` from Wake the Dead or Army of the Dead, a doppelganger, a
  swarm named for its spell) counts for that player too. Triune's `(Owner: <name>)` and trailing
  `(spell name)` are supported. On Triune, Spellhold can block pet procs. `#petcmd spellhold off all` allows them.
- A numeric shield message can belong to you or your pet. The meter credits your row when the message does
  not distinguish them. Anonymous incoming spells appear under an unknown source. A named and an anonymous
  incoming spell of the same amount within 200 ms are paired once. Two independent hits can coincide in that window.
- NPC names with a leading `#`, spawn numbers or missing spaces are matched where the name resolves unambiguously.

## Platinum and AA per hour

These count from when the script starts (or `/dps reset`), over the whole time, in and out of fights. Each needs
a minute of time behind it before it shows a rate per hour. Until then the meter shows what you have so far.

- **Platinum** counts loot from the "You receive ... from the corpse." and "... as your split." lines. Coin
  from merchants, trades or the bank does not count.
- On a server with **NMSloot**, the coin it gets you for the items it sells counts too (the
  "[NMS] <item> sold for ..." lines). The meter's tooltip and the Platinum tile show loot and sales apart.
- **AA** includes each point gained and the progress toward the next. Spending points does not
  lower it. Your AA experience slider decides how much of your experience goes there.

## Installing

1. On Hailstone's login screen, click **Add-ons**, paste `https://github.com/projecthailstone/hailstone-dpsmeter`,
   press Look, then Install. The card lists what it asks to do, and it gets no more than that. (To install by hand,
   copy the `dpsmeter` folder into the `scripts/lua` folder of your Hailstone folder, so that you have
   `scripts/lua/dpsmeter/init.lua`. Hailstone 0.7.4 and older use `scripts/dpsmeter/init.lua`.)
2. In the game, type `/lua run dpsmeter`. To start it at every login, tick Autorun in the Lua Scripts window, or add
   it to `hailstone.ini` with `scripts.autoload = dpsmeter`.
3. Hide or show the meter with `/dps`, or choose **Plugins > Combat Meter** from the EQ menu.

Modern has the full investigation screens. Gamepad has a passive meter and a menu for fight details,
library browsing, saving, comparison, reports and settings. Use Modern for chart ranges, ownership
corrections and library management.

Settings, fights and completed charms are kept per server and character under `scripts/config/dpsmeter/`. Previous settings
and fights load automatically. Old fights have no recorded scope and their unpaired crit notices stay separate.

**Before downgrading, back up the whole configuration directory.** When recent history spills into
extra files, an older Combat Meter without multi-file support shows only the newest fights in the first
`_fights.lua` file. Saving in that version can lose the references to the other files. Versions predating
compact fight records cannot read them at all.

Finished fights share up to five million graph samples. Dense records reduce the graph
budget. A fight keeps up to 1,536 distinct outgoing links and 1,536 incoming links, 256 cast starts
and counts for 128 spell names. The history budget for these extra records is 32,768 rows. Totals
continue when a breakdown fills, and partial or unavailable detail is marked. The oldest graphs go first, with
totals and recaps retained. Merging with a fight whose graph was omitted keeps the combined totals and leaves
the graph blank. When the first file fills, recent history can use up to three extra 8 MiB files.
If that space or the shared quota runs out, the meter falls back to a smaller history and warns you.
Save important pulls individually while their detail is available. The details window
shows the saved count and warns if space runs out. End a fight before stopping the script and let the save finish.

## Commands

| Command | Action |
|---|---|
| `/dps`, `/dps show` | Toggle the meter |
| `/dps details`, `/dps history` | Toggle details |
| `/dps settings` | Open Settings |
| `/dps damage`, `/dps taken` | Select damage dealt or taken and open its details |
| `/dps healing`, `/dps received` | Select healing by caster or recipient and open its details |
| `/dps deaths`, `/dps recap [id]` | Browse deaths or print the newest recorded death in the chosen view locally |
| `/dps charm` | Inspect your live timer and completed charms |
| `/dps effects`, `/dps support`, `/dps mobs` | Inspect effect coverage, personal support or enemies |
| `/dps group`, `/dps raid`, `/dps everyone` | Choose who counts |
| `/dps focus`, `/dps unfocus` | Track the targeted NPC or all targets |
| `/dps fight`, `/dps login`, `/dps session` | Show Fight, Login or History on the meter |
| `/dps end` | Finish the current fight |
| `/dps merge [id]` | Immediately merge this finished fight (default newest) with the next older one |
| `/dps library`, `/dps save [id] [label]`, `/dps recall S1` | Browse, save a finished pull (default newest), or view a saved fight |
| `/dps compare S1 27`, `/dps combine 1 3 S2` | Compare B against A or total the selected combat seconds |
| `/dps analysis`, `/dps reports` | Inspect capture or preview a report |
| `/dps report [id]`, `/dps text [id]`, `/dps export [id]` | Print locally, save text or save CSV. Defaults to the meter view. Use 0 for History, -1 for Login, -2 for a combined selection or S1 for a saved fight |
| `/dps clear` | Immediately clear recent fights, charm history and support observations. Keeps library saves |
| `/dps rates` | Print platinum and AA totals and hourly rates locally |
| `/dps reset` | Restart platinum and AA rates only |

## For server owners

Combat Meter is an ordinary player script, so your `hailstone.cfg` decides whether it runs at all
(`[scripts] player = on` and the capabilities in `player_caps`). It needs `read`, `commands` (for its `/dps`
command), `events` and `ui`. It never targets, casts, moves or sends chat.

The release does not ask for `packets`. A copy that has it (a hand install where `player_caps` allows it) also
reads the zone's OP_Damage and OP_Death packets, only to name the player's kicks and strikes, killing blows
included. An EQEmu server sends one damage type for every kick and one for Eagle Strike and Tiger Claw, so those
show as "Kick (any)" and "Eagle Strike / Tiger Claw"; Dragon Punch has its own. It never drops, changes or sends a
packet. Without it those hits show as Kick and Strike, as the chat names them.

## Releasing

```sh
tools/release.sh 1.0.0             # runs the tests, packs and signs into release/v1.0.0/
tools/release.sh 1.0.0 --publish   # the same, then a GitHub release of this repository
```

The script needs a client checkout with `hailstone_sign` built and the add-on key. See its header for details.
Keep signing with the same key. A player's client pins the first key and refuses an update signed with another.

## Licence

MIT (see `LICENSE`).

## Development

Run the offline parser, roster, fight, healing, recap, charm, support, persistence, report, rates, script
and Modern and Gamepad UI tests with Lua 5.5 or 5.4.

```sh
lua5.5 tests/run.lua
lua5.5 tests/run.lua --bench-ui
lua5.5 tests/run.lua --bench-capture 40
```

The offline tests use mock host functions and synthetic combat. The optional benchmark measures Lua work
with drawing calls stubbed out. Check layout, frame time and chat delivery separately in the client.
