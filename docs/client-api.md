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
| `hs.ui_function(name, fn)`, `eq.Plugin('script:qol')` | the windows call into `init.lua` | source |
| `hs.hooks{nameplate = ...}` | level/class on nameplates | custom |
| `hs.hooks{map_spawn = ...}` | NPCs on the map | source (client side in `lua_eq_map.cpp`) |
| `eq.DisplaySpellId(instance)` | which spell a spell window shows | custom |
| `eq.DisplayItemData(instance)` | which item record an item window shows | custom |
| `hs.spell(id)` | spell record | source (see fields) |
| `hs.spawn(id)`, `hs.player()` | target and map data | source |
| `hs.spawns()` | every spawn in the zone, by id (FindWalk) | ingame |
| `hs.zone_name(id)` | a zone's short name by id (the named tracker's zone key) | source |
| `hs.xtarget(i)` | extended target slot i, 1-based: `{type, status, spawn_id, name}` (pet chain) | source; `hs.player()` also carries `xtarget_slots` |
| `hs.on_packet(stream, dir, opcode, fn)` | watch packets (`zone`/`world`, `in`/`out`); fn(opcode, data); needs the `packets` capability (pet chain) | source |
| Incoming zone `OP_Death` (`0x6517`) | pet chain detects the current mob's death from the first little-endian uint32 (spawn ID); hook runs before the client handles the packet | source (reference client); ingame behavior unverified |
| `mq.TLO.*`, `mq.cmdf`, `mq.gettime` | TLO access (Spawn/Target/Me/Zone), formatted commands, ms clock (pet chain, ported from the standalone script); TLO needs `read` | source |
| `hs.menu(label, command)` | the Plugins menu entry that runs `/findW` | ingame (hand install; the manifest's ceiling is not tested) |
| `mq.bind('/findW', fn)` | the command that opens FindWalk | ingame |
| `mq.cmd(line)` | `/target id N`, `/nav id N` (Travel to) | ingame (a hand-installed script runs with player rights) |
| `hs.server()` | detect Project Triune | source; `nil` before the world login |
| `hs.inspect_item(id)` | open another item version | source |
| `hs.UI.map.DrawZone` (the pack's name for `eq.DrawZoneMap`) | the map line wraps it; the installed Modern map draws through this | source |
| `hs.UI.map.DrawMinimap(cx, cy, r, range, rotate)` (the pack's name for `eq.DrawMinimap`) | the minimap line wraps it; returns north's screen direction `(sin, -cos)` of the heading, then the player's map point and `r / range` (the player is the circle's centre) | ingame |
| `mq.pickle`, `mq.configDir` | save settings (`qol.lua`) and the named tracker's per-zone lists (`qol_named.lua`) | source |

`hs.UI` is a facade the client builds at start-up over the same functions the flat `eq`/`hs` names give
(`hs.DrawZoneMap` becomes `hs.UI.map.DrawZone`). The map and minimap adapters therefore shadow both the pack's
`hs.UI.map` entry and the flat `eq` name in their own script environment; shadowing `eq.DrawZoneMap` alone does not
reach a pack that calls the facade, because it captured the original function.

The host keeps a plugin folder's globals across a hot reload of one of its files (`lua_host.cpp`), so on a reload
`eq` and `hs` are the adapter's own shadows. The adapters keep the client's functions in `qol_map_hooks` and replace
only their own hook; reading the current globals as the client's views would wrap the previous wrapper. Code from
before D055 (no `qol_map_hooks`) therefore needs one restart (`/lua stop qol`, `/lua run qol`) instead of a reload.

In a script, `dofile`/`loadfile` read from the **config directory** (so `dofile('qol.lua')` reads the settings),
while `require` loads module files **next to the script** (`require('core.named_data')` for the generated
database). The UI scripts (`ui/modern/*.lua`) are the other way round: their `dofile` reads from the plugin's
folder, falling back to the client's own `ui/modern` (that is where `lib/hud.lua` comes from). |

Two `ui` bindings are easy to combine wrongly: `ui.InvisibleButton` (the modern pack's `T.Hit`) returns true when
the mouse goes **up**, while `ui.IsMouseDoubleClicked` is true on the frame it goes **down**. A double click therefore
never shares a frame with the hit box's click; ask for it on its own, on the hovered item (`ui.IsItemHovered()`), as
the client's own list windows do (`ui/modern/spellbook.lua`, `abilitybook.lua`). FindWalk's rows do this.

### Display option bridge (add-on API)

`eq.Plugin('script:qol').display_options()` is registered through `hs.ui_function` by this add-on, not a new
client binding. It returns a fresh `{spell_info = boolean, item_info = boolean}` snapshot of the persisted
options, with no writes or spell/item reads. Mutating the returned table cannot change settings.
Each display script reads it at most once per rendered frame (`ui.GetFrameCount`), shared by its six windows,
before accessing per-ID caches. Missing, failing or malformed results hide additional details, not the base UI.
`spell_info` and `spell_view` follow `spell_info`; `item_info` and `item_spell_info` follow only `item_info`.
The custom `eq.DisplaySpellId(instance)` / `eq.DisplayItemData(instance)` routes remain unchanged.

### Frame poll (add-on API)

`eq.Plugin('script:qol').frame()` is registered through `hs.ui_function` by this add-on. It ticks the pet chain
and returns which QoL windows are open as an integer of bit flags: 1 Find, 2 Named, 4 the Named editor. An option
that is off closes its windows in the same call. `ui/modern/petchain.lua` calls it at most once a rendered frame
(`ui.GetFrameCount`), in game only, and publishes the answer as the function `qolFrameFlags` in the add-on's UI
globals; the window scripts of one add-on folder share those globals (reference client `ui/lua/lua_host.cpp`,
`make_env`). The object `eq.Plugin` returns only names the plugin, so the `frame` function taken from it is kept;
a call to a stopped plugin returns nil, which counts as nothing open.

`hs.hooks{...}` keeps a reference to the table it is given and reads the hook from it at every call (reference
client `mq/lua_hailstone.cpp`, `l_hooks` and `LuaExtension::hook`). The add-on therefore takes the `nameplate` and
`map_spawn` entries out of its table while their options are off, and the client then builds no spawn record for
them. Unverified against the custom client: if a client copied the table instead, the entries would stay and
the hooks' own option checks still answer nil.

## `hs.spell(id)` fields

The reference source returns only: `id`, `name`, `class_level`, `timer_id`, `cast_time`, `recovery_time`,
`recast_time`, `mana`, `target_type`, `skill`, `is_skill`, `gem_icon`.

The add-on also reads these, which come from the custom client's extended record and are **unverified field by
field** (the spell window works ingame, `name` is confirmed): `level`, `endurance`, `range`, `ae_range`,
`push_back`, `spell_type`, `resist`, `resist_adj`, `effects`, `duration_cap`, `spell_icon`, `cast_on_you`,
`wear_off`.

`skillName` is read by `info.lua`, but the reference source does not return it from `hs.spell`. Unverified, and
probably not provided. To check: run a script that prints every key of `hs.spell(<id>)`.

## Item record (`eq.DisplayItemData`)

Read: `id`, `name`, `req_level`, `stack`, `charges`, `bag_slots`, `weight`, `ac`, `hp`, `mana`, `clickSpell`,
`scrollSpell`, `value`, `favor`, `damage`, `delay`, `lore`, `magic`. Custom; **unverified field by field**
(the item window works ingame).

Also read, by the `item_spell_info(item)` plugin function: `focusSpell`, `procSpell`, `wornSpell` (spell ids,
next to `clickSpell` and `scrollSpell`). These five spell-id fields were added to the custom client by PR #101
(commit 66758e7), now merged to main, and use camelCase like the rest of the record. A missing effect returns `0`
or `-1`, which counts as "no spell".

Optional: `procRate`, the proc effect's rate modifier (0 = normal, 50 = 50% more often). Added by a separate
custom-client change; **unverified ingame**. Older clients do not send it, and then no proc rate line is shown.

Optional: `procLevel`, the proc effect's required level (the packet's `level2`, MacroQuest's `RequiredLevel`; EQEmu
does not fire the proc below it). `level` is the proc's caster level and is not the right field. Added by a separate
custom-client change; **unverified ingame**. Older clients do not send it, and then no level line is shown.

`hs.player().level` (source) is read by the `player_level` plugin function.

## Spawn fields

From `hs.spawn(id)` (source): `id`, `name`, `level`, `class`, `race`, `owner`, `guild`, `npc`, `corpse`, `x`, `y`,
`z`, `heading`, `hp_percent`, `rider`, `mercenary`, `gm`, `body_type`. The add-on uses `npc`, `corpse`, `level`,
`class`, `name`, `x`, `y`, `z`, `id`. Names are the raw ones (`a_rat01`); FindWalk cleans them for display.
`hs.player()` additionally carries `zone_id` (source), which the named tracker turns into a zone short name via
`hs.zone_name(id)`.

Class ids FindWalk reads (reference client `game/eq_names.cpp`; unverified against the custom client): 20 to 35
guildmasters (class `id - 19`), 40 and 66 bankers, 41, 59, 61, 67, 68 and 70 merchants. `world().spawns` holds players
and corpses as well as NPCs (`npc`, `corpse`).

Zone lines are not available: the client has them (zone regions, `OP_SendZonepoints`) but no Lua function returns them.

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
the client, "Capabilities"); every command is checked against the running code's bits.
