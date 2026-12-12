# DPS Meter for Hailstone

A Lua damage meter for the [Hailstone](https://github.com/projecthailstone) EverQuest client.
See your group's DPS as you play, check what counted and compare fights after a pull.

## Set up the meter

Click **Settings** on the meter or in the details sidebar, or type `/dps settings`. All options are on one page,
available even before your first fight.

- **Capture** selects **Group** (the default), **Raid** or **Everyone**, the target filter, pet credit and idle
  timeout. Raid uses the client's raid roster. When no roster is available the meter shows that it is counting
  Group instead. Everyone includes nearby players outside your raid.
- **Meter** selects **Fight**, **Login** or **History**, the bar limit (3–12, initially 6) and the hourly rates strip.
  The bar limit only affects the compact display.
- **History** sets how many finished fights to keep (5–60, initially 40). Lowering it drops the oldest fights.
  **Reset hourly rates** restarts the platinum and AA counters. **Clear all fights** asks for confirmation and
  removes the active fight and history.

For a single boss, choose the roster before the pull, target the NPC and press **Focus target**. Changing your
in-game target leaves the filter in place. **All targets** or zoning releases it. Focus matches the NPC's
display name, so two enemies with the same name can overlap. It skips damage with no identifiable opponent.
Changing scope, focus or pet credit starts a new segment. It cannot reclassify earlier damage.

## Read the numbers

**The meter** opens when the script starts. It shows DPS, elapsed combat time, total damage, a 40-second graph
for a fight and class-coloured bars with each player's DPS, damage and share. Your own bar is outlined. The
window grows and shrinks with the number of rows. Drag an empty area to move it or the bottom-right corner
to scale it. Click a player to inspect their abilities.

| View | Included damage and time |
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
  hits and misses alone. Direct hits, DoT ticks, shields, spell and melee crits and your resist notices are separate.
  A missing swing count leaves the percentage blank. A resist notice alone cannot establish total casts.
- Hover the graph to see the five-second average for the group and top five players. Long fights keep up to
  900 recent seconds, moving forward in chunks. Totals still cover the whole fight. In a combined view,
  click a bar to inspect that fight.
- **End fight** closes a fight. **Delete** removes a finished fight. **Merge** joins a finished fight to its
  next older neighbour, including the gap in elapsed time. Both must be from this script run, with the same
  zone, scope, focus and pet setting. Merged graphs use whole seconds.
- **Report** prints the selection in your own chat. **Export** replaces the character's local
  `scripts/config/dpsmeter/dpsmeter/<server>_<character>_report.csv` on clients with a config writer.
  It contains player names, totals, timing, scope and ability rows. Sum only the actor rows for the grand total.
  No raw chat is exported. Neither action sends a message to another player.

## What counts

The first damaging exchange between your side and an NPC starts a fight. Incoming-only encounters are kept.
The default idle timeout is six seconds. At settings of six seconds or more, periodic damage gets at least
eight seconds after the last tick. Others hitting the same enemy can extend the wait by up to six seconds
without adding their damage or idle time to your DPS. When the last active enemy dies, the wait shortens
to 2.5 seconds. An unrelated death does not end the fight. Repeated same-name kills can be ambiguous.

**Capture** in the details sidebar shows counts and amounts since the script started on this character, across
scope changes. Check outside-scope hits, other targets, unknown sources or targets, unresolved pet owners,
unpaired crit notices and unreadable damage lines here. These counters only see messages reaching your client.

- Server message range and filters can hide other players' hits, spells, pet damage or DoTs. Hailstone supplies
  full combat sentences to the script before shortening them for display. For a missing spell, compare the same
  target, amount and time in the caster's own log and the observer's log.
- Direct non-melee hits without a spell name appear as **Unknown direct / proc**. Named spells and DoT ticks
  retain their labels. Casting and crit notices add no damage. A crit is matched once to a subsequent hit from
  the same source with the same type and amount within one second.
- By default pets count toward their owners. The meter uses explicit ownership, roster and spawn IDs and
  recognisable pet, swarm pet and warder names with a known owner. Triune's `(Owner: <name>)` and trailing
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
3. Hide or show the meter with `/dps`, or choose **Plugins > DPS Meter** from the EQ menu.

The windows are drawn for the Modern UI.

Settings and fights are kept per server and character under `scripts/config/dpsmeter/`. Previous settings
and fights load automatically. Old fights have no recorded scope and their unpaired crit notices stay separate.
**Back up your history before upgrading if you may downgrade.** Older versions cannot read the new compact
fight records. To fit the 8 MiB file limit, older graphs are omitted before any summaries. The details window
shows the saved count and warns if space runs out. End a fight before stopping the script and let the save finish.

## Commands

| Command | Action |
|---|---|
| `/dps`, `/dps show` | Toggle the meter |
| `/dps details`, `/dps history` | Toggle details |
| `/dps settings` | Open Settings |
| `/dps group`, `/dps raid`, `/dps everyone` | Choose who counts |
| `/dps focus`, `/dps unfocus` | Track the targeted NPC or all targets |
| `/dps fight`, `/dps login`, `/dps session` | Show Fight, Login or History on the meter |
| `/dps end` | Finish the current fight |
| `/dps merge [id]` | Immediately merge this finished fight (default newest) with the next older one |
| `/dps report [id]`, `/dps export [id]` | Report locally or save CSV. Defaults to the meter view. Use 0 for History or -1 for Login |
| `/dps clear` | Immediately forget all fights |
| `/dps rates` | Print platinum and AA totals and hourly rates locally |
| `/dps reset` | Restart platinum and AA rates only |

## For server owners

DPS Meter is an ordinary player script, so your `hailstone.cfg` decides whether it runs at all
(`[scripts] player = on` and the capabilities in `player_caps`). It needs `read`, `commands` (for its `/dps`
command), `events` and `ui`. It never targets, casts, moves or sends chat.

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

Run the parser, roster, fight, persistence, report, rates, script and Modern UI tests with Lua 5.5 or 5.4.

```sh
lua5.5 tests/run.lua
lua5.5 tests/run.lua --bench-ui
```

The offline tests use mock host functions and synthetic combat. The optional benchmark measures Lua work
with drawing calls stubbed out. Check layout, frame time and chat delivery separately in the client.
