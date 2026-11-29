#!/usr/bin/env python3
"""Generate core/named_data.lua from the NMS / Project Triune release database dump.

Source: https://github.com/tunaria/NMS-Release
        Release-NMS-Server/database/release-peq.zip  ->  release-peq.sql (one big MySQL dump)

Usage:
    python3 tools/gen_named_data.py --dump /path/to/release-peq.sql
    python3 tools/gen_named_data.py --dump /path/to/release-peq.sql --out core/named_data.lua

The dump is streamed (no database server needed) into a temporary SQLite file; the named rule
itself is the SQL in tools/named_query.sql. The output is deterministic apart from the
`generated` date line: zones, named and drops are sorted, so re-running on a new dump gives a
clean diff. Only zones with at least one named NPC are written.

Named detection (tools/named_query.sql, docs/decisions.md D058):
    the database has no "named" field, so a name is named when it looks like one in the world:
    it has loot, a hostile faction, and is a rare spawn sharing its point with placeholders, a
    fixed single spawn with gear almost nothing else drops, a spawn with a respawn far longer
    than the zone's usual one, a script spawn (no spawn point, npc id in the zone's id range),
    or spawn_limit = 1 with a loot signal. Service NPCs are excluded. Names keep their database
    spelling minus a leading '#' and trailing '_'.

Drops: loottable -> loottable_entries(probability) -> lootdrop -> lootdrop_entries(item_id, chance);
effective chance = probability * chance / 100, kept when > 0, the best chance over the npc ids
behind a name. Item ids are kept as the database lists them (Fabled 9000xx included).

Besides the named zones, a `loot` index maps every placeholder-style spawned name (a_.../an_...,
letters, no trailing digit) to its drops (effective chance >= 5%, at most 12 per name, keyed like
Lua's nameKey: lowercase, underscores read as spaces). The /named window's drop list falls back to
it for names a player tracks by hand that are not in a zone's named list.
"""

from __future__ import annotations

import argparse
import datetime
import re
import sqlite3
import sys
import tempfile
from pathlib import Path

# Class ids of service NPCs (same sets as core/findwalk.lua): not "named".
TRAINER_FIRST, TRAINER_LAST = 20, 35
BANKERS = {40, 66}
MERCHANTS = {41, 59, 61, 67, 68, 70}

# Names never listed as named, whatever their flags (server-specific NPCs, see docs/decisions.md D033):
# compared by name key (lowercase, underscores read as spaces).
EXCLUDED_NAMES = {"echo of the past"}

# Tables (and the columns of them) loaded into SQLite; None keeps every column.
TABLES = {
    "zone": ("short_name", "long_name", "zoneidnumber", "version"),
    "spawn2": ("id", "spawngroupID", "zone", "respawntime"),
    "spawnentry": ("spawngroupID", "npcID", "chance"),
    "npc_types": ("id", "name", "level", "class", "loottable_id", "spawn_limit", "npc_faction_id"),
    "loottable_entries": ("loottable_id", "lootdrop_id", "mindrop", "probability"),
    "lootdrop_entries": ("lootdrop_id", "item_id", "chance"),
    "items": ("id", "Name", "slots"),
    "npc_faction": ("id", "primaryfaction"),
    "faction_list": ("id", "base"),
    "faction_list_mod": ("faction_id", "mod", "mod_name"),
}

QUERY = Path(__file__).resolve().parent / "named_query.sql"


def split_tuples(values: str):
    """Split a MySQL VALUES body into top-level row tuples (quote/escape aware)."""
    rows, cur, tok = [], None, []
    i, n = 0, len(values)
    in_str = False
    while i < n:
        c = values[i]
        if in_str:
            tok.append(c)
            if c == "\\" and i + 1 < n:
                tok.append(values[i + 1])
                i += 2
                continue
            if c == "'":
                in_str = False
            i += 1
            continue
        if c == "'":
            in_str = True
            tok.append(c)
        elif c == "(":
            cur, tok = [], []
        elif c == ")":
            if cur is not None:
                cur.append("".join(tok).strip())
                tok = []
                rows.append(cur)
                cur = None
        elif c == "," and cur is not None:
            cur.append("".join(tok).strip())
            tok = []
        else:
            tok.append(c)
        i += 1
    return rows


def unq(v: str):
    if v == "NULL":
        return None
    if v.startswith("'") and v.endswith("'"):
        return v[1:-1].replace("\\'", "'").replace('\\"', '"').replace("\\\\", "\\")
    try:
        return int(v)
    except ValueError:
        try:
            return float(v)
        except ValueError:
            return v


def columns_of(create_body: str):
    cols = []
    for line in create_body.splitlines():
        m = re.match(r"\s*`(\w+)`", line)
        if m:
            cols.append(m.group(1))
    return cols


def stream(path: str):
    """Yield (table, columns, rows) for each INSERT of a wanted table. Multi-line aware."""
    table, cols, buf = None, None, []
    with open(path, "r", encoding="utf-8", errors="replace") as f:
        for line in f:
            if line.startswith("CREATE TABLE `"):
                name = line.split("`")[1]
                if name in TABLES:
                    table, cols, buf = name, None, [line]
                else:
                    table = None
                continue
            if table is not None and cols is None:
                buf.append(line)
                if line.startswith(")"):
                    cols = columns_of("".join(buf))
                    buf = []
                continue
            if table is not None and line.startswith("INSERT INTO `") and line.split("`")[1] == table:
                stmt = line
                while not stmt.rstrip().endswith(";"):
                    stmt += next(f)
                body = stmt[stmt.index("VALUES") + 6:].rstrip().rstrip(";")
                yield table, cols, [[unq(v) for v in row] for row in split_tuples(body)]
            elif line.startswith("DROP TABLE") or line.startswith("CREATE TABLE"):
                table = None


def is_service(class_id) -> bool:
    if not isinstance(class_id, int):
        return False
    return (TRAINER_FIRST <= class_id <= TRAINER_LAST
            or class_id in BANKERS or class_id in MERCHANTS)


def lua_str(s: str) -> str:
    return ('"' + s.replace("\\", "\\\\").replace('"', '\\"')
            .replace("\n", "\\n").replace("\r", "\\r").replace("\t", "\\t") + '"')


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dump", required=True, help="path to release-peq.sql (unzipped)")
    parser.add_argument("--out", default=str(Path(__file__).resolve().parents[1] / "core" / "named_data.lua"))
    parser.add_argument("--source", default="https://github.com/tunaria/NMS-Release "
                        "(Release-NMS-Server/database/release-peq.zip)")
    parser.add_argument("--max-drops", type=int, default=200, help="cap drops per named (default 200)")
    args = parser.parse_args()

    with tempfile.TemporaryDirectory(prefix="named-") as tmp:
        db = sqlite3.connect(str(Path(tmp) / "release.sqlite"))
        load(db, args.dump)
        db.executescript(QUERY.read_text(encoding="utf-8"))
        return write(db, args)


def load(db: sqlite3.Connection, dump: str) -> None:
    """Copy the TABLES columns of the dump into SQLite."""
    made, counts = set(), {}
    for table, cols, rows in stream(dump):
        want = [c for c in (TABLES[table] or cols) if c in cols]
        idx = [cols.index(c) for c in want]
        if table not in made:
            db.execute(f'CREATE TABLE "{table}" (' + ", ".join(f'"{c}"' for c in want) + ")")
            made.add(table)
        db.executemany(f'INSERT INTO "{table}" VALUES (' + ",".join("?" * len(want)) + ")",
                       ([r[i] for i in idx] for r in rows if len(r) == len(cols)))
        counts[table] = counts.get(table, 0) + len(rows)
    missing = set(TABLES) - made
    if missing:
        raise SystemExit(f"tables missing from the dump: {', '.join(sorted(missing))}")
    db.commit()
    print("loaded " + ", ".join(f"{t} {n}" for t, n in sorted(counts.items())), file=sys.stderr)


def by_chance(drops) -> list:
    return sorted(drops, key=lambda x: (-x[1], x[0]))


def write(db: sqlite3.Connection, args) -> int:
    items = dict(db.execute("SELECT id, Name FROM items"))
    zone_long = {}
    for short, long_name in db.execute("SELECT short_name, long_name FROM zone ORDER BY version DESC"):
        if isinstance(short, str) and short:
            zone_long[short.lower()] = long_name or short

    # per zone: the named of the query with their loot
    loot_of = {}
    for zone, name, item, chance in db.execute("SELECT zone, name, item, chance FROM named_loot"):
        loot_of.setdefault((zone, name), []).append((item, chance))
    zones = {}  # zone -> lower(name) -> entry; names differing only in case are one named
    for zone, name, level in db.execute("SELECT zone, name, level FROM named ORDER BY zone, name"):
        if re.sub(r"\s+", " ", name.replace("_", " ").strip().lower()) in EXCLUDED_NAMES:
            continue
        entry = zones.setdefault(zone, {}).setdefault(name.lower(), {"name": name, "level": 0, "drops": {}})
        entry["level"] = max(entry["level"], level or 0)
        for iid, chance in loot_of.get((zone, name), []):
            entry["drops"][iid] = max(entry["drops"].get(iid, 0), chance)
    for by_name in zones.values():
        for entry in by_name.values():
            entry["drops"] = by_chance(entry["drops"].items())[:args.max_drops]
    zones = {z: {"long": zone_long.get(z, z), "named": [n[k] for k in sorted(n)]}
             for z, n in zones.items()}

    used_items = sorted({iid for z in zones.values() for n in z["named"] for iid, _ in n["drops"]})

    lte = {}
    for lt, ld, prob in db.execute("SELECT loottable_id, lootdrop_id, probability FROM loottable_entries"):
        lte.setdefault(lt, []).append((ld, prob))
    lde = {}
    for ld, iid, chance in db.execute("SELECT lootdrop_id, item_id, chance FROM lootdrop_entries"):
        lde.setdefault(ld, []).append((iid, chance))

    def drops_of(loottable_id):
        out = {}
        for ldid, prob in lte.get(loottable_id, []):
            for item_id, chance in lde.get(ldid, []):
                if not isinstance(item_id, int) or not isinstance(chance, (int, float)):
                    continue
                eff = round(min(100.0, (prob if isinstance(prob, (int, float)) else 100) * chance / 100.0), 2)
                if eff > 0:
                    out[item_id] = max(out.get(item_id, 0), eff)
        return by_chance(out.items())

    npcs = {nid: {"name": name, "class": cls, "loottable_id": lt} for nid, name, cls, lt in db.execute(
        "SELECT id, name, class, loottable_id FROM npc_types WHERE id IN (SELECT npcID FROM spawnentry)")}

    # Loot index for placeholder-style names the named rule excludes (hand-tracked names get
    # their drops through this): a_.../an_..., letters, no trailing digit, not a corpse, not #.
    def loot_key(name: str):
        k = re.sub(r"\s+", " ", name.replace("_", " ").strip().lower())
        return k or None

    loot = {}
    for _nid, npc in npcs.items():
        name = npc.get("name")
        if not isinstance(name, str) or not name:
            continue
        if is_service(npc.get("class")):
            continue
        low = name.lower()
        if not (low.startswith("a_") or low.startswith("an_")):
            continue
        if not re.search(r"[a-z]", low) or low[-1].isdigit() or "corpse" in low or low.startswith("#"):
            continue
        lt = npc.get("loottable_id")
        if not isinstance(lt, int) or not lt:
            continue
        key = loot_key(name)
        if not key:
            continue
        drops = [(iid, c) for iid, c in drops_of(lt) if c >= 5.0][:12]
        if not drops:
            continue
        if key not in loot:
            loot[key] = drops
        else:
            merged = {iid: c for iid, c in loot[key]}
            for iid, c in drops:
                merged[iid] = max(merged.get(iid, 0), c)
            loot[key] = sorted(merged.items(), key=lambda x: (-x[1], x[0]))[:12]

    used_items = sorted(set(used_items) | {iid for drops in loot.values() for iid, _ in drops})
    item_names = {iid: (items.get(iid) or str(iid)) for iid in used_items}

    today = datetime.date.today().isoformat()
    lines = [
        "-- Generated by tools/gen_named_data.py -- do not edit; regenerate instead.",
        f"-- Source: {args.source}",
        f"-- Generated: {today}",
        "-- zones[short] = { long = ..., named = { { name, level, drops = { {itemId, chance}, ... } }, ... } }",
        "-- items[itemId] = display name. Only zones with at least one named NPC are listed.",
        "-- loot[nameKey] = drops of a placeholder-style spawned name (for hand-tracked names):",
        "--   nameKey is lowercase with underscores read as spaces; drops are { {itemId, chance}, ... }.",
        "return {",
        f"  source = {lua_str(args.source)},",
        f"  generated = {lua_str(today)},",
        "  items = {",
    ]
    for iid in used_items:
        lines.append(f"    [{iid}] = {lua_str(item_names[iid])},")
    lines.append("  },")
    lines.append("  loot = {")
    for key in sorted(loot):
        drops = ", ".join(f"{{{iid}, {c}}}" for iid, c in loot[key])
        lines.append(f"    [{lua_str(key)}] = {{ {drops} }},")
    lines.append("  },")
    lines.append("  zones = {")
    for zshort in sorted(zones):
        z = zones[zshort]
        lines.append(f"    [{lua_str(zshort)}] = {{ long = {lua_str(z['long'])}, named = {{")
        for n in z["named"]:
            drops = ", ".join(f"{{{iid}, {c}}}" for iid, c in n["drops"])
            lines.append(f"      {{ name = {lua_str(n['name'])}, level = {n['level']}, "
                         f"drops = {{ {drops} }} }},")
        lines.append("    } },")
    lines.append("  },")
    lines.append("}")
    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text("\n".join(lines) + "\n", encoding="utf-8")
    n_named = sum(len(z["named"]) for z in zones.values())
    n_drops = sum(len(n["drops"]) for z in zones.values() for n in z["named"])
    print(f"wrote {out} ({out.stat().st_size / 1e6:.2f} MB): "
          f"{len(zones)} zones, {n_named} named, {n_drops} drops, {len(loot)} loot-index names, "
          f"{len(used_items)} items", file=sys.stderr)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
