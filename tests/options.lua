local options, functions = {}, {}
local hooksSet = false
local failSave = false
local saved, warning

package.preload.hailstone = function()
  return {
    option = function(option) options[option.name] = option end,
    ui_function = function(name, fn) functions[name] = fn end,
    hooks = function() hooksSet = true end,
    chat = function(text, color) warning = {text, color} end,
  }
end
package.preload.mq = function()
  return {
    pickle = function(path, value)
      assert(path == 'qol.lua')
      if failSave then error('disk unavailable') end
      saved = value
    end,
  }
end
dofile('init.lua')

-- Target levels and class, the spell display and the item details are the client's own now (D071).
for _, gone in ipairs({'target_level', 'npc_class', 'spell_info', 'item_info'}) do
  assert(options[gone] == nil, gone .. ' is the client\'s now')
end
for _, gone in ipairs({'target_name', 'spell_info', 'spell_view', 'item_info', 'item_spell_info',
    'display_options', 'player_level'}) do
  assert(functions[gone] == nil, gone .. ' is gone with the displays')
end
assert(not hooksSet, 'no nameplate hook: the client shows levels itself')
assert(options.map_npcs == nil, 'NPCs on the map are the client\'s /mapfilter (D066)')
assert(options.map_target_line == nil and functions.map_target == nil, 'the target line is the client\'s /mapfilter (D067)')

local names = {}
for name, option in pairs(options) do
  names[#names + 1] = name
  assert(option.min == 0 and option.max == 1)
  assert(option.get() == (name == 'item_preview' and 0 or 1))
end
table.sort(names)
assert(table.concat(names, ',') == 'findwalk,item_preview,named_tracker,pet_buffs,pet_chain', table.concat(names, ','))
assert(options.item_preview.label == 'Item version windows')

-- The tier preview is opt-in: off by default, refused while off, available once enabled.
local denied = functions.request_item_preview(51907)
assert(denied.ok == false and denied.kind == 'disabled')
options.item_preview.set(1)
assert(options.item_preview.get() == 1 and saved.item_preview == true)
assert(saved.target_level == nil and saved.item_info == nil, 'removed switches are not saved')
options.item_preview.set(0)
assert(options.item_preview.get() == 0)

failSave = true
options.findwalk.set(0)
assert(options.findwalk.get() == 0)
assert(warning and warning[1]:find('disk unavailable', 1, true) and warning[2] == 15)

print('options: ok')
