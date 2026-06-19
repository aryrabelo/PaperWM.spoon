--- === PaperWM.spoon ===
---
--- Tile windows horizontally. Inspired by PaperWM Gnome extension.
---
--- # Usage
---
--- `PaperWM:start()` will begin automatically tiling new and existing windows.
--- `PaperWM:stop()` will release control over windows.
---
--- Set window gaps using `PaperWM.window_gap`:
--- - As a single number: same gap for all sides
--- - As a table with specific sides: `{top=8, bottom=8, left=8, right=8}`
---
--- For example:
--- ```
--- PaperWM.window_gap = 10  -- 10px gap on all sides
--- -- or
--- PaperWM.window_gap = {top=10, bottom=8, left=12, right=12}
--- ```
---
--- Overwrite `PaperWM.window_filter` to ignore specific applications. For example:
---
--- ```
--- PaperWM.window_filter = PaperWM.window_filter:setAppFilter("Finder", false)
--- PaperWM:start() -- restart for new window filter to take effect
--- ```
---
--- # Limitations
---
--- MacOS does not allow a window to be moved fully off-screen. Windows that would
--- be tiled off-screen are placed in a margin on the left and right edge of the
--- screen. They are still visible and clickable.
---
--- It's difficult to detect when a window is dragged from one space or screen to
--- another. Use the move_window_N commands to move windows between spaces and
--- screens.
---
--- Arrange screens vertically to prevent windows from bleeding into other screens.
---
---
--- Download: [https://github.com/mogenson/PaperWM.spoon](https://github.com/mogenson/PaperWM.spoon)
local Spaces <const> = hs.spaces
local Geometry <const> = hs.geometry
local Screen <const> = hs.screen

local PaperWM = {}
PaperWM.__index = PaperWM

-- Metadata
PaperWM.name = "PaperWM"
PaperWM.version = "1.0"
PaperWM.author = "Michael Mogenson"
PaperWM.homepage = "https://github.com/mogenson/PaperWM.spoon"
PaperWM.license = "MIT - https://opensource.org/licenses/MIT"

-- Types

---@alias PaperWM table PaperWM module object
---@alias Window userdata a ui.window
---@alias Frame table hs.geometry.rect
---@alias Index { row: number, col: number, space: number }
---@alias Space number a Mission Control space ID
---@alias Screen userdata hs.screen
---@alias Mapping { [string]: (table | string)[]}

-- logger
PaperWM.logger = hs.logger.new(PaperWM.name)

-- Load modules
PaperWM.config = dofile(hs.spoons.resourcePath("config.lua"))
PaperWM.state = dofile(hs.spoons.resourcePath("state.lua"))
PaperWM.windows = dofile(hs.spoons.resourcePath("windows.lua"))
PaperWM.space = dofile(hs.spoons.resourcePath("space.lua"))
PaperWM.events = dofile(hs.spoons.resourcePath("events.lua"))
PaperWM.actions = dofile(hs.spoons.resourcePath("actions.lua"))
PaperWM.floating = dofile(hs.spoons.resourcePath("floating.lua"))
PaperWM.tiling = dofile(hs.spoons.resourcePath("tiling.lua"))

-- Initialize modules
PaperWM.windows.init(PaperWM)
PaperWM.space.init(PaperWM)
PaperWM.events.init(PaperWM)
PaperWM.actions.init(PaperWM)
PaperWM.state.init(PaperWM)
PaperWM.floating.init(PaperWM)
PaperWM.tiling.init(PaperWM)

-- Apply config
for k, v in pairs(PaperWM.config) do
    PaperWM[k] = v
end

local function screen_matches(screen, spec)
    return screen and spec and (
        screen:name() == spec or
        screen:getUUID() == spec or
        tostring(screen:id()) == tostring(spec)
    )
end

local function screen_for_spec(spec)
    for _, screen in ipairs(Screen.allScreens()) do
        if screen_matches(screen, spec) then return screen end
    end
end

local function group_screens(group)
    local screens = {}
    for _, spec in ipairs(group.screens or group) do
        local screen = screen_for_spec(spec)
        if not screen then return {} end
        table.insert(screens, screen)
    end

    table.sort(screens, function(a, b) return a:frame().x < b:frame().x end)
    return screens
end

local function group_is_horizontal(screens)
    if #screens < 2 then return false end

    local first_frame = screens[1]:frame()
    for index = 2, #screens do
        local frame = screens[index]:frame()
        if math.abs(frame.y - first_frame.y) > 20 or math.abs(frame.h - first_frame.h) > 20 then
            return false
        end
        if frame.x < screens[index - 1]:frame().x2 - 20 then
            return false
        end
    end

    return true
end

local function active_group_screens(group)
    local screens = group_screens(group)
    if not group_is_horizontal(screens) then return {} end
    return screens
end

local function union_frame(screens, frame_name)
    local x1, y1, x2, y2
    for _, screen in ipairs(screens) do
        local frame = screen[frame_name](screen)
        x1 = x1 and math.min(x1, frame.x) or frame.x
        y1 = y1 and math.min(y1, frame.y) or frame.y
        x2 = x2 and math.max(x2, frame.x2) or frame.x2
        y2 = y2 and math.max(y2, frame.y2) or frame.y2
    end
    return Geometry.rect(x1, y1, x2 - x1, y2 - y1)
end

function PaperWM:logicalGroupForScreen(screen)
    if type(self.logical_screen_groups) ~= "table" then return end

    for _, group in ipairs(self.logical_screen_groups) do
        for _, grouped_screen in ipairs(active_group_screens(group)) do
            if screen and screen:id() == grouped_screen:id() then
                return group
            end
        end
    end
end

function PaperWM:canonicalScreenForGroup(group)
    return active_group_screens(group)[1]
end

function PaperWM:logicalScreenForSpace(space)
    local screen = space and Screen(Spaces.spaceDisplay(space))
    local group = self:logicalGroupForScreen(screen)
    if not group then return screen end

    local screens = active_group_screens(group)
    if #screens == 0 then return screen end
    local canonical = screens[1]
    local frame = union_frame(screens, "frame")
    local full_frame = union_frame(screens, "fullFrame")

    return {
        id = function() return canonical:id() end,
        getUUID = function() return canonical:getUUID() end,
        name = function() return group.name or canonical:name() end,
        frame = function() return frame end,
        fullFrame = function() return full_frame end,
    }
end

function PaperWM:spaceKey(space)
    local screen = space and Screen(Spaces.spaceDisplay(space))
    local group = self:logicalGroupForScreen(screen)
    if not group then return space end

    local canonical = self:canonicalScreenForGroup(group)
    return canonical and Spaces.activeSpaces()[canonical:getUUID()] or space
end

function PaperWM:windowSpace(window)
    return self:spaceKey((Spaces.windowSpaces(window) or {})[1])
end

function PaperWM:activeSpaceForScreen(screen)
    return self:spaceKey(screen and Spaces.activeSpaces()[screen:getUUID()])
end

function PaperWM:focusedSpace()
    return self:spaceKey(Spaces.focusedSpace())
end

---start automatic window tiling
---@return PaperWM
function PaperWM:start()
    -- check for some settings
    if not Spaces.screensHaveSeparateSpaces() then
        self.logger.e(
            "please check 'Displays have separate Spaces' in System Preferences -> Mission Control")
    end

    -- clear state
    self.state.clear();

    -- restore floating windows
    self.floating.restoreFloating()

    -- populate window list, index table, ui_watchers, and set initial layout
    self.windows.refreshWindows()

    -- start event listeners
    self.events.start()

    return self
end

---stop automatic window tiling
---@return PaperWM
function PaperWM:stop()
    -- stop events
    self.events.stop()

    -- fit all windows within the bounds of the screen
    for _, window in ipairs(self.window_filter:getWindows()) do
        window:setFrameInScreenBounds()
    end

    return self
end

---tile windows for a space
---optionally starting with anchor_window and moving out
---@param space Space
---@param anchor_window Window
function PaperWM:tileSpace(space, anchor_window)
    self.tiling.tileSpace(self:spaceKey(space), anchor_window)
end

function PaperWM:bindHotkeys(mapping)
    self.actions.bindHotkeys(mapping)
end

return PaperWM
