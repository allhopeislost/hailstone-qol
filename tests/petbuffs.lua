-- Pet buffs: the option, the /petbuffs command, the tick state machine (targeting, readiness, casting and
-- landing), the maybe_self rule, blind mode and target restore. Run from qol/.
local functions, bound, menu, commands, chats, options = {}, {}, {}, {}, {}, {}
local now = 1000000
local me = 1
local target = 0
local populated = true
local dead = false
local playerBuffs = {}   -- {id =, name =}
local spawnDefs = {}     -- [id] = {type=, dead=, distance=, buffs={spell ids}}
local pets = {}
local gems = {}          -- array of spell definitions, in spell-bar order

local castingUntil, castingSpell, castingTarget = 0, nil, 0
local pendingApply = nil -- {spell =, at =, target =}: a cast whose buff the pet comes to show later

local function has(list, value)
  for _, item in ipairs(list or {}) do
    if item == value then return true end
  end
  return false
end

local function finish_cast_if_due()
  if castingSpell and now >= castingUntil then castingSpell = nil end
  if pendingApply and now >= pendingApply.at then
    local spell, targetId = pendingApply.spell, pendingApply.target
    pendingApply = nil
    if spell.landsOnPlayer then
      playerBuffs[#playerBuffs + 1] = {id = spell.id, name = spell.name}
    else
      local def = spawnDefs[targetId]
      if def then
        def.buffs = def.buffs or {}
        if not has(def.buffs, spell.id) then def.buffs[#def.buffs + 1] = spell.id end
      end
    end
  end
end

local function spell_object(def)
  if not def then return function() return nil end end
  return setmetatable({
    ID = function() return def.id end,
    Name = function() return def.name end,
    Beneficial = function() return def.beneficial end,
    TargetType = function() return def.target end,
    Range = function() return def.range end,
    Mana = function() return def.mana end,
    CastTime = function() return (def.castMs or 0) / 1000 end,
    Duration = def.durationMs,
  }, {__call = function() return def end})
end

local function buff_object(id)
  return setmetatable({Spell = {ID = function() return id end}}, {__call = function() return id end})
end

local function spawn_proxy(selector)
  local id = tonumber(tostring(selector):match('id (%d+)'))
  local def = id and spawnDefs[id]
  return setmetatable({}, {
    __call = function() return def and def.id or nil end,
    __index = function(_, key)
      if key == 'Dead' then return function() return def and def.dead end end
      if key == 'Type' then return function() return def and def.type end end
      if key == 'Distance' then return function() return def and def.distance end end
      return function() return def and def[key] end
    end,
  })
end

local Me
Me = setmetatable({
  ID = function() return me end,
  Dead = function() return dead end,
  Sitting = function() return false end,
  CurrentMana = function() return 10000 end,
  NumGems = function() return #gems end,
  Gem = function(gem) return spell_object(gems[gem]) end,
  SpellReady = function() return function() return true end end,
  Buff = function(name)
    return function()
      for _, buff in ipairs(playerBuffs) do
        if buff.name == name then return buff.id end
      end
      return nil
    end
  end,
  Casting = {ID = function()
    finish_cast_if_due()
    return castingSpell and 1 or 0
  end},
  Pet = {ID = function() return pets[1] and pets[1].id or 0 end},
}, {__call = function() return true end})

local function target_def() return spawnDefs[target] end

local Target = {
  ID = function() return target end,
  Distance = function() return target_def() and target_def().distance or nil end,
  BuffsPopulated = function() return populated end,
  BuffCount = function()
    local def = target_def()
    return def and def.buffs and #def.buffs or 0
  end,
  Buff = function(index)
    local def = target_def()
    local id = def and def.buffs and def.buffs[index]
    if not id then return function() return nil end end
    return buff_object(id)
  end,
}

local hs = {
  option = function(o) options[o.name] = o end,
  ui_function = function(name, fn) functions[name] = fn end,
  menu = function(label, command) menu[#menu + 1] = {label, command} end,
  hooks = function() end,
  chat = function(text) chats[#chats + 1] = text end,
  on_packet = function() end,
  spawns = function() return pets end,
  player = function() return {spawn_id = me, in_zone = true} end,
  spawn = function() end,
  zone_name = function() return nil end,
}

package.preload.hailstone = function() return hs end
package.preload.mq = function()
  return {
    pickle = function() end,
    bind = function(name, fn) bound[name] = fn end,
    cmd = function(line)
      commands[#commands + 1] = line
      local targetId = line:match('^/target id (%d+)$')
      if targetId then target = tonumber(targetId) end
      if line == '/target clear' then target = 0 end
      local gem = line:match('^/cast (%d+)$')
      if gem then
        local spell = gems[tonumber(gem)]
        if spell then
          castingSpell, castingUntil, castingTarget = spell, now + (spell.castMs or 0), target
          pendingApply = {spell = spell, at = now + (spell.landMs or spell.castMs or 0),
            target = target}
        end
      end
    end,
    gettime = function() return now end,
    TLO = {
      EverQuest = {GameState = function() return 'INGAME' end},
      Target = Target,
      Me = Me,
      Spawn = spawn_proxy,
    },
  }
end

dofile('init.lua')

-- The option, the command, the menu entry and the frame tick.
assert(options.pet_buffs and options.pet_buffs.label == 'Pet buffs (/petbuffs)',
  'pet buffs are an option in Options -> Plugins')
assert(options.pet_buffs.get() == 1, 'pet buffs are on by default')
assert(bound['/petbuffs'], '/petbuffs is bound')
local menuHasBuffs
for _, entry in ipairs(menu) do
  if entry[1] == 'Pet buffs' and entry[2] == '/petbuffs' then menuHasBuffs = true end
end
assert(menuHasBuffs, 'the Plugins menu entry Pet buffs runs /petbuffs')
bound['/petbuffs']('status')
assert(chats[#chats]:find('idle', 1, true), 'status says idle before a pass: ' .. chats[#chats])

local function tick(dt)
  now = now + (dt or 300)
  finish_cast_if_due()
  functions.frame()
end

local function casts()
  local list = {}
  for _, line in ipairs(commands) do
    if line:find('^/cast ') then list[#list + 1] = line end
  end
  return list
end

local function reset(spellList)
  chats, commands = {}, {}
  playerBuffs = {}
  gems = spellList
  populated = true
  target = 50
  spawnDefs = {
    [50] = {id = 50, type = 'NPC', distance = 40, buffs = {}},
    [10] = {id = 10, type = 'Pet', distance = 10, buffs = {}},
    [11] = {id = 11, type = 'Pet', distance = 12, buffs = {}},
    [12] = {id = 12, type = 'Pet', distance = 14, buffs = {}},
  }
  pets = {
    {id = 10, name = 'Ania', owner = me},
    {id = 11, name = 'Boru', owner = me},
    {id = 12, name = 'Cael', owner = me},
  }
end

local FORTIFY = {id = 101, name = 'Fortify', beneficial = true, target = 'Single',
  range = 100, mana = 10, castMs = 1000, durationMs = 600000}
local SPIRIT = {id = 102, name = 'Spirit', beneficial = true, target = 'Self',
  range = 50, mana = 10, castMs = 1000, durationMs = 600000, landsOnPlayer = true}
local SPIRIT2 = {id = 202, name = 'Spirit II', beneficial = true, target = 'Self',
  range = 50, mana = 10, castMs = 1000, durationMs = 600000, landsOnPlayer = true}
local ENDURE = {id = 103, name = 'Endure', beneficial = true, target = 'Single',
  range = 100, mana = 10, castMs = 1000, durationMs = 300000}
local HEAL = {id = 104, name = 'Heal', beneficial = true, target = 'Single',
  range = 100, mana = 10, castMs = 1000, durationMs = 0}
local GROUP = {id = 105, name = 'Group Ward', beneficial = true, target = 'Group v1',
  range = 100, mana = 10, castMs = 1000, durationMs = 600000}
-- Shows up on the pet only after the first try gave up: the cast ends at +1000 ms, its buff list
-- wait ends around +3200 ms, the retry would start around +3900 ms, and the buff lands at +3600 ms.
local LATE = {id = 106, name = 'Late', beneficial = true, target = 'Single',
  range = 100, mana = 10, castMs = 1000, durationMs = 600000, landMs = 3600}

-- One pass visits every pet in id order, casts the buffs it lacks, and restores the target.
reset({FORTIFY, ENDURE, HEAL, GROUP})
bound['/petbuffs']('start')
for _ = 1, 150 do tick() end
for _, id in ipairs({10, 11, 12}) do
  assert(has(spawnDefs[id].buffs, FORTIFY.id) and has(spawnDefs[id].buffs, ENDURE.id),
    'pet ' .. id .. ' got every missing buff')
end
assert(not has(spawnDefs[10].buffs, HEAL.id) and not has(spawnDefs[10].buffs, GROUP.id),
  'a heal and a group spell are not pet buffs')
assert(commands[#commands] == '/target id 50', 'the original target is restored: ' .. tostring(commands[#commands]))
local sawOrder = false
for i = 1, #commands do
  if commands[i] == '/target id 10' then sawOrder = true end
end
assert(sawOrder, 'the pass targets the pets itself')
local buffedLine
for _, line in ipairs(chats) do
  if line:find('Ania: 2 buffed, 0 already', 1, true) then buffedLine = line end
end
assert(buffedLine, 'the report says what was buffed: ' .. tostring(chats[#chats]))

-- A buff that is already on the pet is counted, not cast.
reset({FORTIFY, ENDURE})
spawnDefs[10].buffs = {ENDURE.id}
bound['/petbuffs']('start')
for _ = 1, 150 do tick() end
local alreadyLine
for _, line in ipairs(chats) do
  if line:find('Ania: 1 buffed, 1 already', 1, true) then alreadyLine = line end
end
assert(alreadyLine, 'an existing buff is reported as already there')
assert(spawnDefs[10].buffs[1] == ENDURE.id, 'the existing buff is not cast again')

-- A Self-labelled spell with a range that lands on the player is remembered as "goes on you" and
-- skipped by the next pass.
reset({SPIRIT})
bound['/petbuffs']('start')
for _ = 1, 150 do tick() end
local goesLine
for _, line in ipairs(chats) do
  if line:find('goes on you', 1, true) then goesLine = line end
end
assert(goesLine, 'a Self spell landing on the player is reported: ' .. tostring(chats[#chats]))
assert(#casts() == 1, 'the Self spell is tried once')
assert(not has(spawnDefs[10].buffs, SPIRIT.id), 'the pet did not get the player buff')
chats, commands = {}, {}
bound['/petbuffs']('start')
for _ = 1, 150 do tick() end
assert(#casts() == 0, 'the next pass does not cast a Self spell that goes on you')
local skippedLine
for _, line in ipairs(chats) do
  if line:find('1 skipped (Spirit: goes on you)', 1, true) then skippedLine = line end
end
assert(skippedLine, 'the skip reason is in the report: ' .. tostring(chats[#chats]))

-- A buff that lands during the retry gap is counted as buffed and not cast a second time.
reset({LATE})
pets = {{id = 10, name = 'Ania', owner = me}}
bound['/petbuffs']('start')
for _ = 1, 150 do tick() end
assert(#casts() == 1, 'a late buff is not cast again: ' .. #casts())
assert(has(spawnDefs[10].buffs, LATE.id), 'the late buff is on the pet')
local lateBuffed
for _, line in ipairs(chats) do
  if line:find('Ania: 1 buffed, 0 already', 1, true) then lateBuffed = line end
end
assert(lateBuffed, 'the late buff is counted as buffed: ' .. tostring(chats[#chats]))

-- Blind mode (no target buffs) never casts a Self-labelled spell, because nothing can confirm where it went.
reset({SPIRIT2})
populated = false
bound['/petbuffs']('start')
for _ = 1, 150 do tick() end
assert(#casts() == 0, 'a maybe_self gem is never cast blind')
local blindLine
for _, line in ipairs(chats) do
  if line:find('self or pet (no buff data)', 1, true) then blindLine = line end
end
assert(blindLine, 'blind mode says why the Self spell was skipped: ' .. tostring(chats[#chats]))

-- /petbuffs stop ends the pass at its next tick and puts the target back.
reset({FORTIFY, ENDURE})
bound['/petbuffs']('start')
for _ = 1, 40 do
  tick()
  if target ~= 50 then break end
end
assert(target == 10, 'the pass targeted the first pet')
bound['/petbuffs']('stop')
tick()
assert(chats[#chats]:find('pass stopped early: stopped.', 1, true),
  'the stop is reported: ' .. tostring(chats[#chats]))
assert(commands[#commands] == '/target id 50', 'a stop restores the original target: ' .. tostring(commands[#commands]))

-- Turning the option off during a pass stops it at the next tick, like /petbuffs stop.
reset({FORTIFY, ENDURE})
bound['/petbuffs']('start')
for _ = 1, 40 do
  tick()
  if target ~= 50 then break end
end
options.pet_buffs.set(0)
tick()
assert(chats[#chats]:find('pass stopped early: stopped.', 1, true),
  'turning the option off stops the pass: ' .. tostring(chats[#chats]))
assert(commands[#commands] == '/target id 50', 'the option-off stop restores the target')
options.pet_buffs.set(1)

-- A stop before the first pet still accounts for every pet and restores the target.
reset({FORTIFY, ENDURE})
bound['/petbuffs']('start')
bound['/petbuffs']('stop')
tick()
local unprocessed = 0
for _, line in ipairs(chats) do
  if line:find(': not processed', 1, true) then unprocessed = unprocessed + 1 end
end
assert(unprocessed == 3, 'an early stop reports every pet as not processed: ' .. unprocessed)
assert(chats[#chats]:find('pass stopped early: stopped.', 1, true), 'the early stop is reported')
assert(target == 50, 'an early stop leaves the original target alone')

-- With no target before the pass, only the pet the pass targeted is cleared.
reset({FORTIFY, ENDURE})
target = 0
bound['/petbuffs']('start')
for _ = 1, 40 do
  tick()
  if target ~= 0 then break end
end
assert(target == 10, 'the pass targeted the first pet with no original target')
bound['/petbuffs']('stop')
tick()
assert(commands[#commands] == '/target clear', 'a stop clears the pet target: ' .. tostring(commands[#commands]))

-- /petbuffs check reports the missing buffs without casting, and restores the target.
reset({FORTIFY, ENDURE})
spawnDefs[10].buffs = {FORTIFY.id}
bound['/petbuffs']('check')
local done
for _ = 1, 150 do
  tick()
  for _, line in ipairs(chats) do
    if line:find('check done.', 1, true) then done = true end
  end
  if done then break end
end
assert(done, 'the check finishes')
assert(#casts() == 0, 'a check casts nothing')
local missing
for _, line in ipairs(chats) do
  if line:find('Ania: 1 missing (Endure), 1 present.', 1, true) then missing = line end
end
assert(missing, 'the check lists the missing buff: ' .. tostring(chats[#chats]))
assert(commands[#commands] == '/target id 50', 'a check restores the original target')

print('petbuffs ok')
