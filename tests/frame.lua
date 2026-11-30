-- The frame poll (ui/modern/petchain.lua) and what it saves: all window scripts together call the plugin once a
-- frame while their windows are closed, an open window asks for its own state, and the named tracker reads the
-- zone, the zone picker and the drops only when they can have changed. Run from qol/.
local now, frameNo, inGame = 0, 0, true
local clicks = {}

-- A stand-in for the client's `ui`: only what these scripts read back matters; drawing is ignored.
local ui = {
  window = nil, -- set below
  GetTime = function() return now end,
  GetFrameCount = function() return frameNo end,
  GetSetting = function() return '1' end,
  SetSetting = function() end,
  BeginCombo = function() return false end,
  IsItemHovered = function() return false end,
  IsItemActive = function() return false end,
  IsMouseDragging = function() return false end,
  IsMouseDoubleClicked = function() return false end,
  IsMouseClicked = function() return false end,
  IsWindowHovered = function() return false end,
  IsKeyPressed = function() return false end,
  Checkbox = function(_, value) return value, false end,
  InputTextWithHint = function(_, _, text) return text end,
  HoveredFlags = {ChildWindows = 1},
  Mouse = {Left = 0, Right = 1},
  Key = {Escape = 'Escape'},
}
setmetatable(ui, {__index = function() return function() return 0, 0 end end})

local T = {
  font = {tiny = 1, small = 2, normal = 3, large = 4},
  color = setmetatable({}, {__index = function() return {1, 1, 1, 1} end}),
  Hit = function(id) return clicks[id] == true end,
  Button = function() return false end,
  TextSize = function() return 10, 10 end,
  Fit = function(text) return text end,
  Text = function() return 0 end,
}
local hud = {T = T, Dialog = function(_, _, _, body) body(0, 0, 400, 400, 1) end}

-- The plugin: every function counts its calls.
local calls = {}
local flags, here = 0, 'gukbottom'
local plugin = {
  frame = function() return flags end,
  findwalk_state = function() return {open = true, search = '', serial = 0} end,
  findwalk_rows = function() return {rows = {}, total = 0, has_role = false} end,
  named_state = function() return {open = flags & 2 ~= 0, edit = flags & 4 ~= 0, zone = 'gukbottom', serial = 1} end,
  named_split = function() return 160 end,
  named_list = function(zone)
    return {zone = zone, current = true, here = here,
      rows = {{name = 'a_rat', display = 'a rat', tracked = false, custom = false, spawned = false}}}
  end,
  named_zones = function() return {current = here, zones = {{short = 'gukbottom', long = 'Old Guk'}}} end,
  named_drops = function() return {drops = {{id = 1365, chance = 20, item = 'A Mask'}}} end,
  named_hide = function() return {ok = true} end,
  named_tracked = function() return {names = {}, suggestions = {}} end,
}
local havePlugin = true
local qol = setmetatable({}, {__index = function(_, name)
  local fn = plugin[name]
  if not fn then return nil end
  return function(...)
    calls[name] = (calls[name] or 0) + 1
    return fn(...)
  end
end})
local function count(name) return calls[name] or 0 end

-- The add-on's window scripts share one set of globals, as in the client (its _G is that table).
local windows, order = {}, {}
local function newEnv()
  windows, order = {}, {}
  local env = setmetatable({}, {__index = _G})
  env._G = env
  env.ui = setmetatable({window = function(name, fn)
    windows[name] = fn
    order[#order + 1] = name
  end}, {__index = ui})
  env.eq = {
    Plugin = function() return havePlugin and qol or nil end,
    InGame = function() return inGame end,
  }
  env.dofile = function(path)
    if path == 'lib/hud.lua' then return hud end
    return dofile(path)
  end
  return env
end
local function load(env, name) assert(loadfile('ui/modern/' .. name .. '.lua', 't', env))() end

-- One frame: every window callback, in the order the scripts registered them.
local function frame(dt)
  now, frameNo = now + (dt or 0.01), frameNo + 1
  for _, name in ipairs(order) do windows[name]() end
  clicks = {}
end

-- ---------------------------------------------------------------- everything closed: one call a frame
local env = newEnv()
load(env, 'findwalk')
load(env, 'named')
load(env, 'petchain')
assert(type(rawget(env, 'qolFrameFlags')) == 'function', 'petchain.lua shares the poll in the add-on\'s globals')

for _ = 1, 5 do frame() end
assert(count('frame') == 5, 'five frames, five calls: ' .. count('frame'))
assert(count('findwalk_state') == 0 and count('named_state') == 0, 'closed windows ask nothing of their own')

-- not in game: no call at all
inGame = false
frame()
assert(count('frame') == 5, 'nothing is asked outside the game')
inGame = true

-- the plugin is not there yet: nothing is open, and the poll finds it once it is
calls, havePlugin = {}, false
env = newEnv()
load(env, 'findwalk')
load(env, 'named')
load(env, 'petchain')
frame()
assert(count('frame') == 0 and count('findwalk_state') == 0, 'no plugin: no calls')
havePlugin = true
frame()
assert(count('frame') == 1, 'the plugin is found on a later frame')

-- an answer that is not a whole number counts as nothing open
plugin.frame = function() return 'broken' end
frame()
assert(count('findwalk_state') == 0 and count('named_state') == 0)
plugin.frame = function() return flags end

-- ---------------------------------------------------------------- an open window asks for its own state
calls, flags = {}, 1 -- Find open
frame()
assert(count('frame') == 1 and count('findwalk_state') == 1 and count('named_state') == 0,
  'only the Find window asks for its state')
calls, flags = {}, 4 -- the Named editor open, the tracker closed
frame()
assert(count('named_state') == 1 and count('findwalk_state') == 0, 'only the editor asks for the named state')
assert(count('named_list') == 0, 'the tracker stays closed')

-- without the poll (petchain.lua did not load) a window asks for its state every frame, as it always did
calls, flags = {}, 0
env = newEnv()
load(env, 'findwalk')
load(env, 'named')
frame()
assert(count('frame') == 0 and count('findwalk_state') == 1 and count('named_state') == 2,
  'no poll: every window asks for itself')

-- ---------------------------------------------------------------- the named tracker's reads
calls, flags, now = {}, 2, 100
env = newEnv()
load(env, 'named')
load(env, 'petchain')
frame()
assert(count('named_list') == 1 and count('named_zones') == 1 and count('named_split') == 1,
  'opening reads the list, the zones and the divider')
assert(count('named_drops') == 0, 'nothing selected: no drops asked')
for _ = 1, 9 do frame(0.1) end -- 0.9 s later
assert(count('named_list') == 1, 'the list is not read again within a second')
frame(0.2)
assert(count('named_list') == 2, 'and is after a second')
assert(count('named_zones') == 1 and count('named_split') == 1, 'the zones and the divider are not read again')

-- the player changes zone: the zone picker follows at the next read of the list
here = 'befallen'
frame(1.1)
assert(count('named_list') == 3 and count('named_zones') == 2, 'another zone: the zones are read again')
frame(1.1)
assert(count('named_zones') == 2, 'and then no more')
here = nil -- outside a zone
frame(1.1)
frame(1.1)
assert(count('named_zones') == 3, 'outside a zone: once')

-- a selected row: its drops are read once, not every frame and not at every read of the list
clicks['##nmr1'] = true
frame()
assert(count('named_drops') == 0, 'the click is seen while drawing')
frame()
assert(count('named_drops') == 1, 'the drops follow on the next frame')
for _ = 1, 30 do frame(0.1) end
assert(count('named_list') >= 5, 'the list went on being read')
assert(count('named_drops') == 1, 'the drops were read once')

-- removing a row reads the list at once and the drops of what is still selected
local lists = count('named_list')
clicks['##nmx1'] = true
frame()
assert(count('named_hide') == 1 and count('named_list') == lists + 1, 'the list follows the removal at once')
frame()
assert(count('named_drops') == 2, 'and the drops are read again')

print('frame ok')
