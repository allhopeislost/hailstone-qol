# Client API contract

What the add-on relies on from the Hailstone client. The reference client source (`Hailstone-dev`) is only a
reference; the add-on targets the custom client, which has extras the reference does not.

Status:
- **source**: present in the reference client source
- **custom**: not in the reference source; provided by the custom client
- **ingame**: seen working in the game
- **unverified**: used, but not confirmed against a client

Update this file whenever the add-on starts using, or stops using, a client function or record field.

## Functions and hooks

| Name | Used for | Status |
|---|---|---|
| `hs.option{...}` | the options in Options → Plugins | source |
| `ui.GetSetting(name)`, `ui.SetSetting(name, value)` | read/write the client's settings; QoL windows default `hud.esc.<screen>` on for Esc-to-close (plugin namespace) | source |
| `ui.IsKeyPressed(ui.Key.Escape)`, `ui.GetFrameCount()`, `ui.IsWindowHovered()` | Esc-to-close in the QoL windows themselves; the pack's escape library cannot see a plugin's screens | source |
| `hs.ui_function(name, fn)`, `hs.Plugin('script:qol')`, `hs.InGame()` | the windows call into `init.lua`. Client main removed the `eq` alias from client Lua (client PR #453, before 0.8); `hs` also works on 0.7.x, so the windows use only `hs` | source |
| `hs.DisplayItemData(instance)` (falls back to `eq.DisplayItemData`) | the id of the item an item window shows (Other versions) | source |
| `hs.UI.*` (UI script) | everything else in `ui/modern/itemdisplay.lua`, a copy of the client's stock item window (D071) | source |
| `hs.spawn(id)`, `hs.player()` | target data | source |
| `hs.spawns()` | every spawn in the zone, by id (FindWalk) | ingame |
| `hs.zone_name(id)` | a zone's short name by id (the named tracker's zone key) | source |
| `hs.xtarget(i)` | extended target slot i, 1-based: `{type, status, spawn_id, name}` (pet chain) | source; `hs.player()` also carries `xtarget_slots` |
| `hs.on_packet(stream, dir, opcode, fn)` | watch packets (`zone`/`world`, `in`/`out`); fn(opcode, data); needs the `packets` capability (pet chain) | source |
| Incoming zone `OP_Death` (`0x6517`) | pet chain detects the current mob's death from the first little-endian uint32 (spawn ID); hook runs before the client handles the packet | source (reference client); ingame behavior unverified |
| `mq.TLO.*`, `mq.cmdf`, `mq.gettime` | TLO access (Spawn/Target/Me/Zone), formatted commands, ms clock (pet chain, ported from the standalone script); TLO needs `read` | source |
| `hs.menu(label, command)` | the Plugins menu entry that runs `/findW` | ingame (hand install; the manifest's ceiling is not tested) |
| `mq.bind('/findW', fn)` | the command that opens FindWalk | ingame |
| `hs.UI.map.ZoneExits()` (UI script) | the current zone's zone lines in FindWalk: `{{id, zone, name, expansion, x, y, x0, y0, x1, y1}}` in map units; empty before the zone points arrive | source; ingame unverified |
| `hs.UI.map.ZoneExitWalk(zone)` (UI script) | Travel to on a zone line: a `/nav` walk through the nearest line to that zone (short name); returns map x, y or nil; needs `move` | source; ingame unverified |
| `mq.cmd(line)` | `/target id N`, `/nav id N` (Travel to) | ingame (a hand-installed script runs with player rights) |
| `hs.server()` | detect Project Triune | source; `nil` before the world login |
| `hs.inspect_item(id)` | open another item version | source |
| `mq.pickle`, `mq.configDir` | save settings (`qol.lua`) and the named tracker's per-zone lists (`qol_named.lua`) | source |

In a script, `dofile`/`loadfile` read from the **config directory** (so `dofile('qol.lua')` reads the settings),
while `require` loads module files **next to the script** (`require('core.named_data')` for the generated
database). The UI scripts (`ui/modern/*.lua`) are the other way round: their `dofile` reads from the plugin's
folder, falling back to the client's own `ui/modern` (that is where `lib/hud.lua` comes from). |

Two `ui` bindings are easy to combine wrongly: `ui.InvisibleButton` (the modern pack's `T.Hit`) returns true when
the mouse goes **up**, while `ui.IsMouseDoubleClicked` is true on the frame it goes **down**. A double click therefore
never shares a frame with the hit box's click; ask for it on its own, on the hovered item (`ui.IsItemHovered()`), as
the client's own list windows do (`ui/modern/spellbook.lua`, `abilitybook.lua`). FindWalk's rows do this.

### Frame poll (add-on API)

`hs.Plugin('script:qol').frame()` is registered through `hs.ui_function` by this add-on. It ticks the pet chain
and returns which QoL windows are open as an integer of bit flags: 1 Find, 2 Named, 4 the Named editor. An option
that is off closes its windows in the same call. `ui/modern/petchain.lua` calls it at most once a rendered frame
(`ui.GetFrameCount`), in game only, and publishes the answer as the function `qolFrameFlags` in the add-on's UI
globals; the window scripts of one add-on folder share those globals (reference client `ui/lua/lua_host.cpp`,
`make_env`). The object `hs.Plugin` returns only names the plugin, so the `frame` function taken from it is kept;
a call to a stopped plugin returns nil, which counts as nothing open.

Since D071 the add-on sets no hooks: levels and class on nameplates are the client's own, as NPCs on the map
(`/mapfilter`, D066) are.

### TLO members (pet chain, pet buffs)

Read through `mq.TLO` (needs `read`); pet chain and the ported pet buffs pass use the Spawn, Target and Me reads
below. Pet buffs was verified in game as the standalone script, so these are **ingame**:

- `EverQuest.GameState()`, `Me()`, `Me.ID()`, `Me.Dead()`, `Me.Sitting()`, `Me.CurrentMana()`, `Me.NumGems()`,
  `Me.SpellReady(i)`, `Me.Buff(name)` (`nil` when the player does not have it), `Me.Casting.ID()`, `Me.Pet.ID()`.
- `Me.Gem(i)`: the spell in gem slot `i`; called it is the record or `nil`. Fields read: `ID`, `Name`, `Mana`,
  `CastTime` (seconds), `Range`, `Duration` (seconds, a timestamp over the spell file's cap), `Beneficial()`,
  `TargetType()`.
- `Target.ID()`, `Target.Distance()`, `Target.BuffsPopulated()` (the server sent `OP_TargetBuffs`),
  `Target.BuffCount()`, `Target.Buff(i)` (a slot's buff; its spell id is `Buff(i).Spell.ID()`).
- `Spawn('id N')`: the spawn selector used by pet chain; called it is the spawn or `nil`, with `Dead()`, `Type()`
  and `Distance()`.

Commands: `/cast n` (`n` is the gem's bar number), `/target id N` and `/target clear` through `mq.cmd`. The
manifest already carries `commands`, `actions`, `target` and `chat`, so no capability is added for pet buffs.

## Item record (`hs.DisplayItemData`)

Only `id` is read, by the Other versions controls in the item window. Spell and item details (D071) and the
spell, item and nameplate fields they read are the client's own now.

## Spawn fields

From `hs.spawn(id)` (source): `id`, `name`, `level`, `class`, `race`, `owner`, `guild`, `npc`, `corpse`, `x`, `y`,
`z`, `heading`, `hp_percent`, `rider`, `mercenary`, `gm`, `body_type`. The add-on uses `npc`, `corpse`, `level`, `class`,
`name`, `x`, `y`, `z`, `id` (FindWalk and the named tracker). Names are the raw ones (`a_rat01`); FindWalk cleans them for display.
`hs.player()` additionally carries `zone_id` (source), which the named tracker turns into a zone short name via
`hs.zone_name(id)`.

Class ids FindWalk reads (reference client `game/eq_names.cpp`; unverified against the custom client): 20 to 35
guildmasters (class `id - 19`), 40 and 66 bankers, 41, 59, 61, 67, 68 and 70 merchants. `world().spawns` holds players
and corpses as well as NPCs (`npc`, `corpse`).

Zone lines: only UI scripts have them (`hs.UI.map.ZoneExits`, client `src/app/lua_ui_map.cpp`), so FindWalk's window
reads them and sends them to `findwalk_rows` as `query.exits`. The exits are in map units and spawns in world (zone
file) coordinates: map x is -world y, map y is -world x (client `game/map_data.h` `world_to_map`). An exit has no
height, so its distance is flat, to the nearest edge of the box round its lines.
A plugin window's globals only inherit `hs` and `ui` (through `__index`; client `src/ui/lua/lua_host.cpp`; `eq` too before client PR #453), so
read them as plain globals: `rawget(_G, "hs")` is nil there. The first zone-line build did that and listed none.
Known client limit (seen ingame 2026-12-05, ecommons → Nektulos): `ZoneExitWalk` takes the goal's height from the
player's, clamped into the line's box, not from the floor there. From a spot whose height differs a lot (a tunnel),
`/nav` then answers "no path to ..."; from outside the tunnel the same line works. The fix belongs in the client
(put the goal on the navigation mesh); the add-on only reports what `/nav` says.

## Esc-to-close

`hud.Dialog` calls `lib/escape.lua`, which closes the frontmost escapable window on the client's
CLOSE_TOP_WINDOW key (Escape unless rebound). Whether a screen is escapable is saved as `hud.esc.<screen>`
("1"/"0"); while it is empty the client uses its own default-on list. The spell and item displays use the
game's `SpellDisplayWindow` / `ItemDisplayWindow` screens and are in that list, so the client closes them.
A plugin cannot use that path: `ui.SetSetting("hud.esc.<screen>", ...)` writes
`plugin.script:qol.hud.esc.<screen>` in the plugin's own namespace (docs/plugins.md, "Settings"), which the
pack's escape library never reads, and a pack window can consume the one-shot `eq.TakeCloseTopWindow()` press
before a plugin window draws. FindWalk and the named windows therefore read `ui.IsKeyPressed(ui.Key.Escape)`
from ImGui in their own draw body and close themselves; the front/open stamps are shared in the UI Lua globals
so one press closes only the window opened or clicked last. They still write "1" while `hud.esc.<screen>` is
empty, so the client's "Close with Esc" menu item shows on; its explicit "0" turns the plugin's handler off.
No new capability is needed.

## Capabilities

The manifest declares `read, ui, extend, commands, actions, target, move, packets, chat`. `packets` lets pet chain
observe pet orders; `chat` lets it send the Triune `#petcmd` orders through `/say`. The server must also allow these
capabilities. `commands` and `actions` are needed for the
windows' close box, icon chat-link, sockets and description links; without them those clicks silently do nothing.
`target` and `move` are for FindWalk's Travel to: `/target` needs `target` and `/nav` needs `move` (docs/plugins.md in
the client, "Capabilities"); every command is checked against the running code's bits. Pet buffs also uses `target`
for its `/target id` calls and `chat` for its report lines; it adds no capability.
