-- Frame driver: the add-on's one plugin call a frame. `frame()` in init.lua ticks the pet chain (core/petchain.lua
-- throttles itself to its tick rate) and answers which QoL windows are open as bit flags: 1 Find, 2 Named,
-- 4 the Named editor. The window scripts of this add-on share one set of globals, so the answer is kept here for the
-- frame and handed out through the global qolFrameFlags: a closed window costs no plugin call of its own, and however
-- many scripts ask, the plugin is called once a frame.
local FRAME_FLAGS = "qolFrameFlags"

local polledFrame, flags, frameFn = -1, 0, nil

local function frameFlags()
  local frame = ui.GetFrameCount()
  if frame ~= polledFrame then
    polledFrame = frame
    if not frameFn then
      -- kept once found: the object only names the plugin, and a call to a stopped plugin answers nil
      local qol = eq.Plugin("script:qol")
      frameFn = qol and qol.frame
    end
    flags = math.tointeger(frameFn and frameFn()) or 0
  end
  return flags
end
rawset(_G, FRAME_FLAGS, frameFlags)

-- The chain only matters in game; this hidden callback makes sure the call is made on a frame no window asks.
ui.window("PetChain", function()
  if eq.InGame() then frameFlags() end
end)
