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
for _, name in ipairs({'findwalk', 'named_tracker', 'pet_chain', 'pet_buffs'}) do
  assert(settings.get(name) == true)
end
assert(settings.get('item_preview') == false, 'the tier preview defaults to off')

assert(settings.set('findwalk', false))
assert(saved.version == 1 and saved.findwalk == false)
assert(saved.named_tracker and saved.pet_chain and saved.pet_buffs)
settings = Settings.new(mq, readSaved)
assert(settings.get('findwalk') == false and settings.get('named_tracker') == true)

settings = Settings.new(mq, function()
  return {version = 1, named_tracker = false}
end)
assert(settings.get('named_tracker') == false, 'explicit named_tracker=false is honored')
assert(settings.get('findwalk') == true, 'a missing key defaults to on')

settings = Settings.new(mq, function() return nil end)
assert(settings.set('named_tracker', false))
settings = Settings.new(mq, readSaved)
assert(settings.get('named_tracker') == false, 'named_tracker=false persists')
assert(settings.set('named_tracker', true))
settings = Settings.new(mq, readSaved)
assert(settings.get('named_tracker') == true)

-- Switches that went to the client (map_npcs D066, map_target_line D067, the displays and levels D071): an old saved
-- key is ignored, cannot be set and is not written back.
local gone = {'map_npcs', 'map_target_line', 'target_level', 'npc_class', 'spell_info', 'item_info'}
settings = Settings.new(mq, function()
  local old = {version = 1}
  for _, name in ipairs(gone) do old[name] = false end
  return old
end)
for _, name in ipairs(gone) do
  assert(settings.get(name) == nil, name)
  assert(not settings.set(name, true), name)
end
assert(settings.set('findwalk', false))
for _, name in ipairs(gone) do assert(saved[name] == nil, name) end

settings = Settings.new(mq, function() return nil end)
assert(settings.set('item_preview', true))
assert(saved.item_preview == true and saved.version == 1)
settings = Settings.new(mq, readSaved)
assert(settings.get('item_preview') == true, 'item_preview=true persists')
assert(settings.set('item_preview', false))
settings = Settings.new(mq, readSaved)
assert(settings.get('item_preview') == false)

settings = Settings.new(mq, function() return 'not a settings table' end)
assert(settings.get('findwalk') == true)
settings = Settings.new(mq, function() return {version = 99, findwalk = false} end)
assert(settings.get('findwalk') == true)
settings = Settings.new(mq, function()
  return {version = 1, findwalk = false, named_tracker = 0, pet_chain = 'false'}
end)
assert(settings.get('findwalk') == false)
assert(settings.get('named_tracker') == true and settings.get('pet_chain') == true)
assert(settings.get('item_preview') == false, 'a missing item_preview key defaults to off')
settings = Settings.new(mq, function() error('bad config') end)
assert(settings.get('findwalk') == true)

local reported
settings = Settings.new(mq, function() return nil end, function(err) reported = err end)
failSave = true
assert(not settings.set('pet_chain', false))
assert(settings.get('pet_chain') == false)
assert(reported:find('disk unavailable', 1, true))
failSave = false

print('settings: ok')
