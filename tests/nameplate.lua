local options, functions, hooks = {}, {}, nil

package.preload.hailstone = function()
  return {
    option = function(option) options[option.name] = option end,
    ui_function = function(name, fn) functions[name] = fn end,
    hooks = function(value) hooks = value end,
    chat = function() end,
    spell = function() end,
    spawn = function() end,
  }
end
package.preload.mq = function()
  return {TLO = {Target = {ID = function() return nil end}}, pickle = function() end}
end
dofile('init.lua')

assert(hooks and hooks.nameplate)
assert(options.target_level.get() == 1)
assert(functions.target_name and functions.spell_info and functions.item_info)
assert(options.target_level and options.spell_info)
assert(options.item_info.get() == 1)

local nameplate = hooks.nameplate
assert(nameplate({npc = true, level = 12}, 'a rat') == 'a rat [12]')
for _, spawn in ipairs({{}, {npc = false, level = 12}, {npc = true, corpse = true, level = 12},
    {npc = true, level = 0}, {npc = true, level = -1}, {npc = true}}) do
  assert(nameplate(spawn, 'unchanged') == nil)
end
assert(nameplate(nil, 'unchanged') == nil)
options.target_level.set(0)
assert(nameplate({npc = true, level = 12}, 'a rat') == nil)
assert(options.target_level.get() == 0)
options.target_level.set(1)
assert(nameplate({npc = true, level = 12}, 'a rat') == 'a rat [12]')

-- The class rides along with the level; each switch also works alone.
local rat = {npc = true, level = 12, class = 9}
assert(options.npc_class.get() == 1)
assert(nameplate(rat, 'a rat') == 'a rat [12 ROG]')
options.target_level.set(0)
assert(nameplate(rat, 'a rat') == 'a rat [ROG]')
assert(hooks.nameplate == nameplate, 'one of the two switches on: the client still has the hook')
options.npc_class.set(0)
assert(nameplate(rat, 'a rat') == nil)
-- both switches off: the hook leaves the table the client reads, so the client makes no call for a name plate
assert(hooks.nameplate == nil, 'no hook while neither level nor class shows')
options.target_level.set(1)
assert(hooks.nameplate == nameplate, 'and it is back with the first switch')
assert(nameplate(rat, 'a rat') == 'a rat [12]')
options.npc_class.set(1)

-- Merchants, bankers and trainers (class ids past the playable ones) get neither level nor class.
for _, id in ipairs({17, 20, 40, 41}) do
  assert(nameplate({npc = true, level = 50, class = id}, 'a merchant') == nil, id)
end

-- No class tag for malformed ids or a missing field; the level stays., malformed ids or a missing field.
for _, case in ipairs({
    {{npc = true, level = 12, class = 'wizard'}, 'a rat [12]'},
    {{npc = true, level = 12, class = 1.5}, 'a rat [12]'},
    {{npc = true, level = 12, class = 0}, 'a rat [12]'},
    {{npc = true, class = 2}, 'a rat [CLR]'},
  }) do
  assert(nameplate(case[1], 'a rat') == case[2], case[2])
end

-- The suffix is kept by level, class and the two switches: a second ask gives the same text, another level
-- or class its own, and a switch flipped in between is seen at once.
for _ = 1, 2 do
  assert(nameplate({npc = true, level = 30, class = 2}, 'a bat') == 'a bat [30 CLR]')
  assert(nameplate({npc = true, level = 31, class = 2}, 'a bat') == 'a bat [31 CLR]')
  assert(nameplate({npc = true, level = 30, class = 3}, 'a bat') == 'a bat [30 PAL]')
  assert(nameplate({npc = true, level = 30, class = 41}, 'a merchant') == nil, 'a service NPC stays bare')
end
options.npc_class.set(0)
assert(nameplate({npc = true, level = 30, class = 2}, 'a bat') == 'a bat [30]')
options.npc_class.set(1)
options.target_level.set(0)
assert(nameplate({npc = true, level = 30, class = 2}, 'a bat') == 'a bat [CLR]')
options.target_level.set(1)
assert(nameplate({npc = true, level = 30, class = 2}, 'a bat') == 'a bat [30 CLR]')
-- a level that is not a whole number is not kept, and reads as it always did
assert(nameplate({npc = true, level = 12.5, class = 2}, 'a bat') == 'a bat [12.5 CLR]')
-- more distinct pairs than the memo holds: it starts again and still answers right
for level = 1, 300 do
  for class = 1, 16 do
    local expected = ('a bat [%d %s]'):format(level, ({'WAR', 'CLR', 'PAL', 'RNG', 'SHD', 'DRU', 'MNK', 'BRD',
      'ROG', 'SHM', 'NEC', 'WIZ', 'MAG', 'ENC', 'BST', 'BER'})[class])
    assert(nameplate({npc = true, level = level, class = class}, 'a bat') == expected, expected)
  end
end
assert(nameplate({npc = true, level = 30, class = 2}, 'a bat') == 'a bat [30 CLR]')

local Settings = require('core.settings')
local stored = Settings.new({pickle = function() end}, function() return nil end)
assert(stored.get('target_level') == true and stored.get('item_info') == true,
  'all supported features default to enabled')
assert(stored.get('npc_class') == true)

-- Missing optional APIs on other clients must not prevent remaining helpers loading.
package.loaded.hailstone.hooks = nil
package.loaded.hailstone.option = nil
dofile('init.lua')
assert(functions.target_name('unchanged') == 'unchanged')

print('nameplate custom client contract: ok')
