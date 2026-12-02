local Settings = require('core.settings')

local saved
local failSave = false
local mq = {
  pickle = function(path, value)
    assert(path == 'qol.lua')
    if failSave then error('disk unavailable') end
    saved = value
  end,
}
local function readSaved()
  return saved
end

local settings = Settings.new(mq, function() return nil end)
for _, name in ipairs({'target_level', 'npc_class', 'spell_info', 'item_info', 'findwalk', 'named_tracker'}) do
  assert(settings.get(name) == true)
end
assert(settings.get('item_preview') == false, 'the experimental tier preview defaults to off')

assert(settings.set('target_level', false))
assert(saved.version == 1 and saved.target_level == false)
assert(saved.npc_class and saved.spell_info and saved.item_info
  and saved.named_tracker)
settings = Settings.new(mq, readSaved)
assert(settings.get('target_level') == false and settings.get('spell_info') == true)
assert(settings.get('named_tracker') == true)

settings = Settings.new(mq, function()
  return {version = 1, npc_class = false, item_info = false}
end)
assert(settings.get('npc_class') == false and settings.get('item_info') == false)
assert(settings.get('named_tracker') == true, 'missing named_tracker key defaults to on')
assert(settings.get('target_level') == true, 'missing target_level key defaults to on')
assert(settings.set('target_level', false))
assert(saved.npc_class == false and saved.item_info == false)
assert(saved.named_tracker == true)

settings = Settings.new(mq, function()
  return {version = 1, named_tracker = false}
end)
assert(settings.get('named_tracker') == false, 'explicit named_tracker=false is honored')
assert(settings.get('target_level') == true)
assert(settings.get('spell_info') == true and settings.get('item_info') == true)

settings = Settings.new(mq, function() return nil end)
assert(settings.set('named_tracker', false))
assert(saved.named_tracker == false and saved.version == 1)
settings = Settings.new(mq, readSaved)
assert(settings.get('named_tracker') == false, 'named_tracker=false persists')
assert(settings.set('named_tracker', true))
assert(saved.named_tracker == true)
settings = Settings.new(mq, readSaved)
assert(settings.get('named_tracker') == true)

-- map_npcs (D066) and map_target_line (D067) are gone: an old saved key is ignored, cannot be set and is not
-- written back.
settings = Settings.new(mq, function() return {version = 1, map_npcs = false, map_target_line = false} end)
for _, name in ipairs({'map_npcs', 'map_target_line'}) do
  assert(settings.get(name) == nil)
  assert(not settings.set(name, true))
end
assert(settings.set('target_level', false))
assert(saved.map_npcs == nil and saved.map_target_line == nil)

settings = Settings.new(mq, function() return nil end)
assert(settings.set('npc_class', false))
assert(saved.npc_class == false and saved.version == 1)
settings = Settings.new(mq, readSaved)
assert(settings.get('npc_class') == false, 'npc_class=false persists')
assert(settings.set('npc_class', true))
assert(saved.npc_class == true)
settings = Settings.new(mq, readSaved)
assert(settings.get('npc_class') == true)

settings = Settings.new(mq, function() return nil end)
assert(settings.set('item_preview', true))
assert(saved.item_preview == true and saved.version == 1)
settings = Settings.new(mq, readSaved)
assert(settings.get('item_preview') == true, 'item_preview=true persists')
assert(settings.set('item_preview', false))
assert(saved.item_preview == false)
settings = Settings.new(mq, readSaved)
assert(settings.get('item_preview') == false)

settings = Settings.new(mq, function() return 'not a settings table' end)
assert(settings.get('target_level') == true)
settings = Settings.new(mq, function() return {version = 99, target_level = false} end)
assert(settings.get('target_level') == true)
settings = Settings.new(mq, function()
  return {version = 1, target_level = false, spell_info = 'false', item_info = 0, named_tracker = 0}
end)
assert(settings.get('target_level') == false)
assert(settings.get('spell_info') == true and settings.get('item_info') == true)
assert(settings.get('named_tracker') == true)
assert(settings.get('item_preview') == false, 'a missing item_preview key defaults to off')
settings = Settings.new(mq, function() error('bad config') end)
assert(settings.get('target_level') == true)

local reported
settings = Settings.new(mq, function() return nil end, function(err) reported = err end)
failSave = true
assert(not settings.set('npc_class', false))
assert(settings.get('npc_class') == false)
assert(reported:find('disk unavailable', 1, true))
failSave = false

print('settings: ok')
