-- FindWalk: which spawns and zone lines the find window lists, in what order, and what its role column says.
-- Pure functions over the spawn records `hs.spawns()` returns and the zone exits the window reads from
-- `hs.UI.map.ZoneExits()`; init.lua wires them to the client and the window (ui/modern/findwalk.lua) only draws the rows.
local M = {}

-- Class ids of the NPCs that serve players (client: game/eq_names.cpp, game/clicks.h). Other NPC-only ids
-- (recruiters, tribute masters, mercenary liaisons, ...) stay plain NPCs. A merchant is one class for all of them,
-- so what a merchant sells is not known from the spawn.
local TRAINER_FIRST, TRAINER_LAST = 20, 35 -- guildmasters of the 16 player classes, in class order
local BANKERS = {[40] = true, [66] = true}
local MERCHANTS = {[41] = true, [59] = true, [61] = true, [67] = true, [68] = true, [70] = true}

local TRAINS = {
  'Warriors', 'Clerics', 'Paladins', 'Rangers', 'Shadow Knights', 'Druids', 'Monks', 'Bards',
  'Rogues', 'Shamans', 'Necromancers', 'Wizards', 'Magicians', 'Enchanters', 'Beastlords', 'Berserkers',
}

M.SORT_KEYS = {name = true, role = true, level = true, dist = true}
M.MAX_TEXT = 64
M.DEFAULT_SORT = 'name' -- A to Z, ascending
M.ZONE_ROLE = 'Zone line'
M.MAX_EXITS = 64 -- more exits than any zone has; the rest of a longer list is ignored
M.MAX_ZONE_TEXT = 64 -- longest zone short or long name taken from the window

local function integer(value)
  return type(value) == 'number' and value == value and value % 1 == 0
end

local function finite(value)
  return type(value) == 'number' and value == value and value > -math.huge and value < math.huge
end

-- The role of a living NPC with this class id ('Trainer', 'Banker' or 'Merchant') and, for a trainer, who it trains.
function M.role(classId)
  if not integer(classId) then return nil end
  if classId >= TRAINER_FIRST and classId <= TRAINER_LAST then
    return 'Trainer', TRAINS[classId - TRAINER_FIRST + 1]
  end
  if BANKERS[classId] then return 'Banker' end
  if MERCHANTS[classId] then return 'Merchant' end
  return nil
end

-- 'npc', 'pc' or 'corpse'.
function M.kind(spawn)
  if spawn.corpse then return 'corpse' end
  if spawn.npc then return 'npc' end
  return 'pc'
end

-- The name as the game shows it: NPC names carry digits the server appends ("a_rat01") and underscores for spaces.
function M.displayName(spawn)
  local name = type(spawn.name) == 'string' and spawn.name or ''
  if spawn.npc and not spawn.corpse then name = name:gsub('%d+$', '') end
  return (name:gsub('_', ' '))
end

local function distance(a, b)
  if not a or not b or not (finite(a.x) and finite(a.y) and finite(b.x) and finite(b.y)) then return nil end
  local dz = (finite(a.z) and finite(b.z)) and (a.z - b.z) or 0
  return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2 + dz ^ 2)
end

-- A zone line's distance on the map: from the player to the nearest point of the box round its lines, flat (the
-- exit has no height). Spawns are in world coordinates and exits in map units: map x is -world y, map y is -world x.
local function exitDistance(me, exit)
  if not me or not (finite(me.x) and finite(me.y)) then return nil end
  local mx, my = -me.y, -me.x
  local dx = math.max(exit.x0 - mx, 0, mx - exit.x1)
  local dy = math.max(exit.y0 - my, 0, my - exit.y1)
  return math.sqrt(dx * dx + dy * dy)
end

local function zoneText(value)
  return type(value) == 'string' and value ~= '' and value:sub(1, M.MAX_ZONE_TEXT) or nil
end

-- The zone exits as the window sent them, every field checked: {id, zone, name, x0, y0, x1, y1}. An exit row's id is
-- the zone id made negative, so it never meets a spawn id and stays the same between refreshes.
function M.exits(raw)
  local out = {}
  if type(raw) ~= 'table' then return out end
  for i = 1, math.min(#raw, M.MAX_EXITS) do
    local e = raw[i]
    if type(e) == 'table' and integer(e.id) and e.id > 0 and zoneText(e.zone)
        and finite(e.x0) and finite(e.y0) and finite(e.x1) and finite(e.y1) then
      out[#out + 1] = {
        id = e.id, zone = zoneText(e.zone), name = zoneText(e.name) or zoneText(e.zone),
        x0 = math.min(e.x0, e.x1), x1 = math.max(e.x0, e.x1), y0 = math.min(e.y0, e.y1), y1 = math.max(e.y0, e.y1),
      }
    end
  end
  return out
end

-- Every query field checked: the window is a different script and its table is not trusted.
function M.query(raw)
  raw = type(raw) == 'table' and raw or {}
  local types = type(raw.types) == 'table' and raw.types or {}
  local text = type(raw.text) == 'string' and raw.text:sub(1, M.MAX_TEXT) or ''
  return {
    types = {npc = types.npc == true, pc = types.pc == true, corpse = types.corpse == true, zone = types.zone == true},
    text = text:match('^%s*(.-)%s*$'):lower(),
    sort = M.SORT_KEYS[raw.sort] and raw.sort or M.DEFAULT_SORT,
    desc = raw.desc == true,
  }
end

-- A click on a column head: the same column reverses, another one starts ascending.
function M.nextSort(sort, desc, clicked)
  if clicked == sort then return sort, not desc end
  return clicked, false
end

-- The row field each column sorts on. `nameKey` is the lowercase name and `exact` the unrounded distance.
local SORT_FIELD = {name = 'nameKey', role = 'role', level = 'level', dist = 'exact'}

-- The order of the rows on `field`. Rows without the sorted value (no role, no level, no distance) always come
-- last; ties fall back to distance, then name, then id, so the order never jumps between refreshes.
local function ordering(field, desc)
  return function(a, b)
    local x, y = a[field], b[field]
    if x ~= y then
      if x == nil then return false end
      if y == nil then return true end
      if desc then return x > y end
      return x < y
    end
    local da, db = a.exact, b.exact
    if da ~= db then
      if da == nil then return false end
      if db == nil then return true end
      return da < db
    end
    if a.nameKey ~= b.nameKey then return a.nameKey < b.nameKey end
    return a.id < b.id
  end
end

-- A spawn's display name and its lowercase form depend only on its raw name and on whether its digits are
-- stripped (a living NPC), and a zone shows the same names at every refresh, so they are kept by raw name.
-- The memo starts again when it holds NAME_MEMO_MAX names.
local NAME_MEMO_MAX = 4096
local strippedNames, plainNames, nameMemoCount = {}, {}, 0

local function displayNames(spawn)
  local raw = type(spawn.name) == 'string' and spawn.name or ''
  local memo = (spawn.npc and not spawn.corpse) and strippedNames or plainNames
  local entry = memo[raw]
  if not entry then
    if nameMemoCount >= NAME_MEMO_MAX then
      strippedNames, plainNames, nameMemoCount = {}, {}, 0
      memo = (spawn.npc and not spawn.corpse) and strippedNames or plainNames
    end
    local name = M.displayName(spawn)
    entry = {name, name:lower()}
    memo[raw], nameMemoCount = entry, nameMemoCount + 1
  end
  return entry[1], entry[2]
end

-- The zone lines that match the search, added to `rows` (only while the Zone filter is on).
local function addExits(rows, rawExits, me, text)
  for _, exit in ipairs(M.exits(rawExits)) do
    local name = exit.name
    local haystack = (name .. '\n' .. exit.zone .. '\n' .. M.ZONE_ROLE):lower()
    if text == '' or haystack:find(text, 1, true) then
      local exact = exitDistance(me, exit)
      rows[#rows + 1] = {
        id = -exit.id, name = name, kind = 'zone', zone = exit.zone, role = M.ZONE_ROLE,
        dist = exact and math.floor(exact + 0.5) or nil, exact = exact, nameKey = name:lower(),
      }
    end
  end
end

-- The rows to list, sorted, and how many spawns there were before filtering. `me` is the player's spawn record and
-- `exits` the current zone's exits (M.exits). Each row: id, name, kind ('npc', 'pc', 'corpse' or 'zone'), role,
-- trains, level (nil for roles and unknown levels), dist (whole number or nil) and, for a zone line, zone (its short
-- name); `exact` and `nameKey` are for the sort and do not cross to the window (M.plain).
function M.rows(spawns, me, rawQuery, exits)
  local query = M.query(rawQuery)
  local rows, total = {}, 0
  local types, text = query.types, query.text
  if types.zone then addExits(rows, exits, me, text) end
  if type(spawns) ~= 'table' then
    table.sort(rows, ordering(SORT_FIELD[query.sort], query.desc))
    return rows, total
  end
  local searching = text ~= ''
  for _, spawn in ipairs(spawns) do
    if type(spawn) == 'table' and integer(spawn.id) and spawn.id > 0 and not (me and spawn.id == me.id) then
      total = total + 1
      local kind = M.kind(spawn)
      if types[kind] then
        local role, trains
        if kind == 'npc' then role, trains = M.role(spawn.class) end
        local name, nameKey = displayNames(spawn)
        local listed = true
        if searching then
          local haystack = (name .. '\n' .. (type(spawn.name) == 'string' and spawn.name or '')
            .. '\n' .. (role or '')):lower()
          listed = haystack:find(text, 1, true) ~= nil
        end
        if listed then
          local exact = distance(me, spawn)
          local level = (not role and finite(spawn.level) and spawn.level > 0) and spawn.level or nil
          rows[#rows + 1] = {
            id = spawn.id, name = name, kind = kind, role = role, trains = trains, level = level,
            dist = exact and math.floor(exact + 0.5) or nil, exact = exact, nameKey = nameKey,
          }
        end
      end
    end
  end
  table.sort(rows, ordering(SORT_FIELD[query.sort], query.desc))
  return rows, total
end

-- Whether any row has a role: only then does the window show its Role column.
function M.hasRole(rows)
  for _, row in ipairs(rows) do
    if row.role then return true end
  end
  return false
end

-- The rows as plain records for the window (no sort helpers).
function M.plain(rows)
  local out = {}
  for i, row in ipairs(rows) do
    out[i] = {id = row.id, name = row.name, kind = row.kind, role = row.role, trains = row.trains,
      level = row.level, dist = row.dist, zone = row.zone}
  end
  return out
end

return M
