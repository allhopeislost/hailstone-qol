# Hailstone QoL

A Hailstone add-on with small quality-of-life improvements for the **Modern UI**.

## Install

In Hailstone's login-screen **Add-ons** panel, paste `https://github.com/allhopeislost/hailstone-qol` and choose **Install**.

## Features

- **Other item versions** (Project Triune only, off by default): buttons in the item window to open the Enchanted or Legendary version of an item. QoL's item window is the client's own, with only these buttons added.
- **FindWalk**: `/findW` (or Plugins → Find in the menu) opens a window that lists the spawns and the zone lines in the zone and you can navigate to them (Travel to on a zone line walks through it)
- **Named tracker**: `/named` (or Plugins → Named in the menu) opens a window with the named NPCs of the zone you are in
- **Pet chain**: Keeps sending your pets down your extended
  target list after a pet attack, until the list is empty or you order them back.
- **Pet buffs**: `/petbuffs` (or Plugins → Pet buffs) casts the lasting beneficial spells on your spell bar on every pet you own that lacks them.
  
Every feature can be switched on or off under **Options → Plugins**.

Target levels and class, the spell window and the item details (values, delay/damage ratio, the item's spell, proc rate and level) are built into the Hailstone client now, so QoL no longer has them.

The map and minimap marks are the client's own map filters now:
- `/mapfilter target show` and then `/mapfilter targetline show` draw a line to your target.
- `/mapfilter npc show` shows the living NPCs, and `/mapfilter npcconcolor show` gives them their consider colours.

### Pet buffs

`/petbuffs` makes one pass over your pets: it targets each pet in turn and casts every buff gem the pet lacks,
three tries at most. Heals, group and area spells, and gems without a duration are left out. A pet buff the spell
file calls "self" but gives a range is tried once; if it lands on you, later passes skip it.

- `/petbuffs` or `/petbuffs start` — run one pass.
- `/petbuffs stop` — stop the pass at its next step and put your target back.
- `/petbuffs status` — say whether it is idle or where the pass is.
- `/petbuffs list` — show your pets, the buff gems, and why a gem is or is not a buff.
- `/petbuffs check` (or `dry`) — report each pet's missing buffs without casting.

The switch is **Pet buffs** under Options → Plugins (on by default). For full checks the server has to send target
buffs; without them the add-on casts blind and remembers what it cast. In blind mode a fizzle cannot be told from a
landed cast, so a cast that was seen counts as done. If the old standalone Pet Buffs script is still running, stop it
with `/lua stop petbuffs`: both answer to `/petbuffs`.

Every QoL window closes with **Esc**, like the client's own windows. Right-click a window's title bar to switch
"Close with Esc" off for that window.



## License

MIT
