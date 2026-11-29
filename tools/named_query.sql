-- Named detection for tools/gen_named_data.py (docs/decisions.md D058).
--
-- Runs on a SQLite copy of the release database tables the generator loads:
-- zone, spawn2, spawnentry, npc_types, loottable_entries, lootdrop_entries, items,
-- npc_faction, faction_list, faction_list_mod.
--
-- The database has no "named" field, so a name is named when it looks like one in the world:
-- it has loot, a hostile faction, and one of these signals:
--   P  a rare spawn: it shares its spawn point with placeholders, appears at most ~1.5 times
--      in the zone, and has a guaranteed drop on a small loottable or gear only it drops
--   S  a fixed single spawn with gear (or a guaranteed drop) almost nothing else drops
--   C  a respawn timer far longer than the zone's usual one
--   X  a script spawn: no spawn point, but its npc id belongs to the zone (id / 1000)
--   B  spawn_limit = 1 together with a loot signal
-- Names keep their database spelling, minus a leading '#' and trailing '_'.
--
-- Output: the view `named` (zone, name, level) and the table `named_loot`
-- (zone, name, item, chance).

-- ------------------------------------------------------------------ cleaned npcs
CREATE TABLE nn AS
SELECT id, rtrim(ltrim(name, '#'), '_') name, level, class cls, loottable_id lt,
       spawn_limit sl, npc_faction_id fac,
       (SELECT max(mindrop) FROM loottable_entries WHERE loottable_id = npc_types.loottable_id) md
FROM npc_types;
CREATE INDEX nn_id ON nn(id);
CREATE INDEX nn_name ON nn(name);
CREATE INDEX nn_lt ON nn(lt);

-- every spawn point with the npcs that can appear there and their chance
CREATE TABLE zn AS
SELECT lower(s.zone) zone, s.id sp, s.spawngroupID sg, s.respawntime rt,
       e.npcID nid, e.chance ch, n.name name
FROM spawn2 s
JOIN spawnentry e ON e.spawngroupID = s.spawngroupID
JOIN nn n ON n.id = e.npcID;
CREATE INDEX zn_zone ON zn(zone, name);
CREATE INDEX zn_sg ON zn(sg);
CREATE INDEX zn_nid ON zn(nid);

-- ------------------------------------------------------------------ loot signals
-- name -> item with its best effective chance
CREATE TABLE npc_item AS
SELECT n.name name, de.item_id item, max(le.probability * de.chance / 100.0) eff
FROM nn n
JOIN loottable_entries le ON le.loottable_id = n.lt
JOIN lootdrop_entries de ON de.lootdrop_id = le.lootdrop_id
WHERE n.lt > 0 AND de.chance > 0 AND le.probability > 0
GROUP BY n.name, de.item_id;
CREATE INDEX ni_item ON npc_item(item);
CREATE INDEX ni_name ON npc_item(name);

-- item -> how many names drop it
CREATE TABLE item_src AS SELECT item, count(*) srcs FROM npc_item GROUP BY item;
CREATE INDEX is_item ON item_src(item);

-- loottable -> how many names share it
CREATE TABLE lt_names AS SELECT lt, count(DISTINCT name) names FROM nn WHERE lt > 0 GROUP BY lt;
CREATE INDEX ltn_lt ON lt_names(lt);

-- the zone's most common respawn time
CREATE TABLE zmode AS
SELECT zone, rt moderts FROM (
  SELECT lower(zone) zone, respawntime rt,
         row_number() OVER (PARTITION BY lower(zone) ORDER BY count(*) DESC) r
  FROM spawn2 GROUP BY 1, 2)
WHERE r = 1;

-- ------------------------------------------------------------------ candidates
-- spawned names per zone, plus never-spawned npcs placed by their id range (script spawns)
CREATE TABLE cand AS
WITH tot AS (SELECT sg, sum(ch) total FROM (SELECT DISTINCT sg, nid, ch FROM zn) GROUP BY sg),
per AS (SELECT z.zone, z.name, z.sp, sum(z.ch * 1.0 / t.total) share
        FROM zn z JOIN tot t ON t.sg = z.sg WHERE t.total > 0 GROUP BY 1, 2, 3),
ep AS (SELECT zone, name, count(*) points, round(sum(share), 2) epop, max(share) maxshare
       FROM per GROUP BY 1, 2),
sp AS (SELECT z.zone, z.name, max(z.rt) maxrt, max(n.level) lvl, max(n.cls) cls, max(n.lt) lt,
              max(n.sl) sl, max(n.md) md, 1 spawned
       FROM zn z JOIN nn n ON n.id = z.nid GROUP BY 1, 2),
un AS (SELECT lower(zo.short_name) zone, n.name, NULL maxrt, max(n.level) lvl, max(n.cls) cls,
              max(n.lt) lt, max(n.sl) sl, max(n.md) md, 0 spawned
       FROM nn n
       JOIN (SELECT zoneidnumber, min(short_name) short_name FROM zone WHERE version = 0 GROUP BY 1) zo
         ON zo.zoneidnumber = n.id / 1000
       WHERE NOT EXISTS (SELECT 1 FROM spawnentry e WHERE e.npcID = n.id)
       GROUP BY 1, 2),
al AS (SELECT * FROM sp
       UNION ALL
       SELECT * FROM un u WHERE NOT EXISTS (SELECT 1 FROM sp WHERE sp.zone = u.zone AND sp.name = u.name))
SELECT a.*, e.points, e.epop, e.maxshare, m.moderts,
  (SELECT names FROM lt_names WHERE lt = a.lt) ltnames,
  (SELECT count(*) FROM npc_item i JOIN item_src s ON s.item = i.item
    WHERE i.name = a.name AND s.srcs <= 2 AND i.eff >= 5) sig,
  (SELECT count(*) FROM npc_item i JOIN item_src s ON s.item = i.item JOIN items it ON it.id = i.item
    WHERE i.name = a.name AND s.srcs <= 2 AND i.eff >= 5 AND it.slots > 0) sigeq,
  (SELECT min(s.srcs) FROM npc_item i JOIN item_src s ON s.item = i.item
    WHERE i.name = a.name AND i.eff >= 5) minsrc,
  (SELECT count(*) FROM npc_item i WHERE i.name = a.name) nitems
FROM al a
LEFT JOIN ep e ON e.zone = a.zone AND e.name = a.name
LEFT JOIN zmode m ON m.zone = a.zone;
CREATE INDEX cand_zone ON cand(zone, name);

-- how often a name appears over all zones together
CREATE TABLE gep AS SELECT name, sum(epop) gepop FROM cand WHERE spawned = 1 GROUP BY name;
CREATE INDEX gep_name ON gep(name);

-- ------------------------------------------------------------------ friendly factions
-- best and worst starting standing of a faction over the player races
CREATE TABLE facbest AS
WITH races(r) AS (VALUES ('r1'),('r2'),('r3'),('r4'),('r5'),('r6'),('r7'),('r8'),('r9'),('r10'),
                         ('r11'),('r12'),('r128'),('r130'),('r330'),('r522')),
m AS (SELECT f.id, f.base,
             coalesce((SELECT max(mod) FROM faction_list_mod x
                       WHERE x.faction_id = f.id AND x.mod_name = r.r), 0) mod
      FROM faction_list f, races r)
SELECT id, base + max(mod) best FROM m GROUP BY id;
CREATE INDEX fb_id ON facbest(id);

-- a name is friendly when its primary faction starts at indifferent or better for some race
CREATE TABLE friendly AS
SELECT DISTINCT n.name FROM nn n
JOIN npc_faction nf ON nf.id = n.fac
JOIN facbest fb ON fb.id = nf.primaryfaction
WHERE fb.best >= 0 AND EXISTS (SELECT 1 FROM faction_list_mod x WHERE x.faction_id = fb.id);
CREATE INDEX fr_name ON friendly(name);

-- ------------------------------------------------------------------ the rule
CREATE VIEW named AS
WITH c AS (
  SELECT cand.*, g.gepop,
         ((md >= 1 AND ltnames <= 3) OR sigeq >= 1) loot_ok,
         EXISTS (SELECT 1 FROM friendly f WHERE f.name = cand.name) friendly
  FROM cand LEFT JOIN gep g ON g.name = cand.name
  WHERE lt > 0 AND nitems > 0
    AND cand.name GLOB '*[a-zA-Z]*'
    AND lower(cand.name) NOT LIKE '%corpse%'
    AND NOT (cls BETWEEN 20 AND 35 OR cls IN (40, 66, 41, 59, 61, 67, 68, 70)))
SELECT zone, name, lvl level FROM c
WHERE (NOT friendly AND spawned = 1 AND epop <= 1.5 AND maxshare < 0.99 AND loot_ok AND gepop <= 4)
   OR (NOT friendly AND spawned = 1 AND epop <= 1.5 AND maxshare >= 0.99 AND gepop <= 4
       AND (sigeq >= 1 OR (md >= 1 AND ltnames <= 3 AND minsrc <= 5)))
   -- the long respawn rule also lists friendly names: some raid targets sit in friendly factions
   OR (spawned = 1 AND epop <= 3 AND maxrt >= 4 * moderts
       AND (maxrt >= 21600 OR (maxrt >= 3600 AND (md >= 1 OR sig >= 1))))
   OR (NOT friendly AND spawned = 0 AND loot_ok)
   OR (NOT friendly AND spawned = 1 AND sl = 1 AND epop <= 3 AND ltnames <= 3 AND (md >= 1 OR sig >= 1));

-- ------------------------------------------------------------------ loot per named
-- every npc id behind a (zone, name)
CREATE TABLE cand_npc AS
SELECT DISTINCT zone, name, nid FROM zn
UNION
SELECT lower(zo.short_name), n.name, n.id
FROM nn n
JOIN (SELECT zoneidnumber, min(short_name) short_name FROM zone WHERE version = 0 GROUP BY 1) zo
  ON zo.zoneidnumber = n.id / 1000
WHERE NOT EXISTS (SELECT 1 FROM spawnentry e WHERE e.npcID = n.id);
CREATE INDEX cn_zone ON cand_npc(zone, name);

CREATE TABLE named_loot AS
SELECT r.zone, r.name, de.item_id item,
       round(min(100.0, max(le.probability * de.chance / 100.0)), 2) chance
FROM named r
JOIN cand_npc c ON c.zone = r.zone AND c.name = r.name
JOIN nn n ON n.id = c.nid
JOIN loottable_entries le ON le.loottable_id = n.lt
JOIN lootdrop_entries de ON de.lootdrop_id = le.lootdrop_id
WHERE n.lt > 0 AND de.chance > 0 AND le.probability > 0
GROUP BY r.zone, r.name, de.item_id
HAVING chance > 0;
CREATE INDEX nl_zone ON named_loot(zone, name);
