local Window <const> = hs.window
local Screen <const> = hs.screen
local Spaces <const> = hs.spaces
local Fnutils <const> = hs.fnutils

local Tiling = {}
Tiling._index = Tiling


---initialize module with reference to PaperWM
---@param paperwm PaperWM
function Tiling.init(paperwm)
    Tiling.PaperWM = paperwm
end

local function debug_log(message)
    if not _G.paperwm_debug_focus then return end

    local path = _G.paperwm_debug_log_path or ((os.getenv("HOME") or "/tmp") .. "/.paperwm-debug.log")
    local f = io.open(path, "a")
    if not f then return end

    f:write(string.format("%s tiling %s\n", os.date("!%Y-%m-%dT%H:%M:%SZ"), message))
    f:close()
end

local function frame_debug(frame)
    if not frame then return "frame=nil" end

    return string.format("x=%.0f x2=%.0f y=%.0f y2=%.0f w=%.0f h=%.0f",
        frame.x or 0, frame.x2 or ((frame.x or 0) + (frame.w or 0)),
        frame.y or 0, frame.y2 or ((frame.y or 0) + (frame.h or 0)),
        frame.w or 0, frame.h or 0)
end

local function screen_debug(screen)
    if not screen then return "screen=nil" end

    local name = screen.name and screen:name() or ""
    local id = screen.id and screen:id() or (screen.getUUID and screen:getUUID() or "")

    return string.format("%s#%s %s", tostring(name), tostring(id), frame_debug(screen:frame()))
end

local function window_debug(window)
    if not window then return "window=nil" end

    local title = tostring(window:title() or ""):gsub("[%c|]", " ")
    local screen = window:screen()
    local screen_id = screen and (screen.id and screen:id() or (screen.getUUID and screen:getUUID() or "")) or "nil"

    return string.format("%s#%s screen=%s %s",
        title, tostring(window:id()), tostring(screen_id), frame_debug(window:frame()))
end

local function columns_debug(space)
    local columns = Tiling.PaperWM.state.windowList(space)
    if not columns then return "columns=nil" end

    local out = {}
    for col, column in ipairs(columns) do
        local windows = {}
        for _, window in ipairs(column) do
            table.insert(windows, window_debug(window))
        end
        table.insert(out, string.format("c%s[%s]", tostring(col), table.concat(windows, ", ")))
    end

    return table.concat(out, " | ")
end

---update the virtual x position for a table of windows on the specified space
---@param space Space
---@param windows Window[]
local function update_virtual_positions(space, windows, x)
    local x_positions = Tiling.PaperWM.state.xPositions(space)
    for _, window in ipairs(windows) do
        x_positions[window:id()] = x
    end
end

local function column_frame(windows)
    local x, y, x2, y2
    for _, window in ipairs(windows) do
        local frame = window:frame()
        x = x and math.min(x, frame.x) or frame.x
        y = y and math.min(y, frame.y) or frame.y
        x2 = x2 and math.max(x2, frame.x2) or frame.x2
        y2 = y2 and math.max(y2, frame.y2) or frame.y2
    end
    return { x = x, y = y, x2 = x2, y2 = y2, w = x2 - x, h = y2 - y }
end

local function shift_columns(space, first_col, last_col, dx)
    if dx == 0 then return end

    debug_log(string.format("shift_columns space=%s first=%s last=%s dx=%.0f before=%s",
        tostring(space), tostring(first_col), tostring(last_col), dx, columns_debug(space)))

    local columns = Tiling.PaperWM.state.windowList(space)
    for col = first_col, last_col do
        local column = columns[col]
        local column_x = nil
        for _, window in ipairs(column) do
            local frame = window:frame()
            frame.x = frame.x + dx
            column_x = column_x or frame.x
            Tiling.PaperWM.windows.moveWindow(window, frame)
        end
        update_virtual_positions(space, column, column_x)
    end

    debug_log(string.format("shift_columns after space=%s columns=%s", tostring(space), columns_debug(space)))
end

local function group_screens(group)
    local screens = {}
    for _, screen in ipairs(Screen.allScreens()) do
        if Tiling.PaperWM:logicalGroupForScreen(screen) == group then
            table.insert(screens, screen)
        end
    end

    table.sort(screens, function(a, b) return a:frame().x < b:frame().x end)
    return screens
end

local function screen_for_frame_in_group(group, frame)
    local screens = group_screens(group)
    if #screens == 0 then return end

    local center_x = frame.x + (frame.w / 2)
    for _, screen in ipairs(screens) do
        local screen_frame = screen:frame()
        if center_x >= screen_frame.x and center_x <= screen_frame.x2 then
            return screen
        end
    end

    if center_x < screens[1]:frame().x then
        return screens[1]
    end
    return screens[#screens]
end

local function keyboard_focus_crossed_screen()
    local from_screen_id = _G.paperwm_focus_from_screen_id
    local to_screen_id = _G.paperwm_focus_to_screen_id

    if not from_screen_id or not to_screen_id then return true end

    return tostring(from_screen_id) ~= tostring(to_screen_id)
end

local function anchor_straddles_seam(anchor_frame, group)
    if not group then return false end
    local screens = group_screens(group)
    for s = 1, #screens - 1 do
        local seam = screens[s]:frame().x2
        if anchor_frame.x < seam and anchor_frame.x2 > seam then
            return true
        end
    end
    return false
end

local function clamp_anchor_to_physical_screen(anchor_window, anchor_frame)
    local screen = anchor_window and anchor_window:screen()
    if not screen then return false, "no-anchor-screen" end
    if not Tiling.PaperWM:logicalGroupForScreen(screen) then return false, "not-grouped-screen" end

    local physical_canvas = Tiling.PaperWM.windows.getCanvas(screen)
    if anchor_frame.w > physical_canvas.w then return false, "anchor-too-wide-physical" end

    local clamped_x = math.max(physical_canvas.x, math.min(anchor_frame.x, physical_canvas.x2 - anchor_frame.w))
    if math.abs(clamped_x - anchor_frame.x) <= 0.5 then return false, "already-in-physical-screen" end

    anchor_frame.x = clamped_x
    return true, "physical-screen-clamp"
end

local function snap_columns_around_screen_seams(space, group, anchor_col)
    local screens = group_screens(group)
    if #screens < 2 then return end

    local columns = Tiling.PaperWM.state.windowList(space)
    for _ = 1, #columns do
        local adjusted = false

        for screen_idx = 1, #screens - 1 do
            local left_screen = screens[screen_idx]
            local right_screen = screens[screen_idx + 1]
            local seam = left_screen:frame().x2
            local left_canvas = Tiling.PaperWM.windows.getCanvas(left_screen)
            local right_canvas = Tiling.PaperWM.windows.getCanvas(right_screen)

            for col, column in ipairs(columns) do
                local frame = column_frame(column)
                if frame.x < seam and frame.x2 > seam then
                    if col < anchor_col and frame.w <= left_canvas.w then
                        shift_columns(space, 1, col, left_canvas.x2 - frame.x2)
                    elseif col > anchor_col and frame.w <= right_canvas.w then
                        shift_columns(space, col, #columns, right_canvas.x - frame.x)
                    elseif frame.w <= left_canvas.w and (frame.x + (frame.w / 2)) <= seam then
                        shift_columns(space, 1, col, left_canvas.x2 - frame.x2)
                    elseif frame.w <= right_canvas.w then
                        shift_columns(space, col, #columns, right_canvas.x - frame.x)
                    end
                    adjusted = true
                    break
                end
            end

            if adjusted then break end
        end

        if not adjusted then break end
    end
end

---tile a column of window by moving and resizing
---@param windows Window[] column of windows
---@param bounds Frame bounds to constrain column of tiled windows
---@param h number|nil set windows to specified height
---@param w number|nil set windows to specified width
---@param id number|nil id of window to set specific height
---@param h4id number|nil specific height for provided window id
---@return number width of tiled column
function Tiling.tileColumn(windows, bounds, h, w, id, h4id)
    local last_window, frame
    local bottom_gap = Tiling.PaperWM.windows.getGap("bottom")

    for _, window in ipairs(windows) do
        frame = window:frame()
        w = w or frame.w -- take given width or width of first window
        if bounds.x then -- set either left or right x coord
            frame.x = bounds.x
        elseif bounds.x2 then
            frame.x = bounds.x2 - w
        end
        if h then              -- set height if given
            if id and h4id and window:id() == id then
                frame.h = h4id -- use this height for window with id
            else
                frame.h = h    -- use this height for all other windows
            end
        end
        frame.y = bounds.y
        frame.w = w
        frame.y2 = math.min(frame.y2, bounds.y2) -- don't overflow bottom of bounds
        Tiling.PaperWM.windows.moveWindow(window, frame)
        bounds.y = math.min(frame.y2 + bottom_gap, bounds.y2)
        last_window = window
    end
    -- expand last window height to bottom
    if frame.y2 ~= bounds.y2 then
        frame.y2 = bounds.y2
        Tiling.PaperWM.windows.moveWindow(last_window, frame)
    end
    return w -- return width of column
end

---tile all column in a space by moving and resizing windows
---optionally starting with anchor_window and moving out
---@param space Space
---@param anchor_window Window
function Tiling.tileSpace(space, anchor_window)
    if not space or Spaces.spaceType(space) ~= "user" then
        Tiling.PaperWM.logger.e("current space invalid")
        return
    end

    -- find screen for space
    local screen = Tiling.PaperWM:logicalScreenForSpace(space)
    if not screen then
        Tiling.PaperWM.logger.e("no screen for space")
        return
    end

    local function windowOnSpace(window)
        return Tiling.PaperWM:windowSpace(window) == space
    end

    -- if anchor window is in space, tile from that. otherwise use focused window
    local focused_window = Window.focusedWindow()
    anchor_window = anchor_window or (function()
        if focused_window and not Tiling.PaperWM.floating.isFloating(focused_window) and windowOnSpace(focused_window) then
            return focused_window
        else
            return Tiling.PaperWM.windows.getFirstVisibleWindow(space, screen:frame())
        end
    end)()

    if not anchor_window or not windowOnSpace(anchor_window) then
        Tiling.PaperWM.logger.e("no anchor window in space")
        return
    end

    Tiling.PaperWM.logger.df("tiling from anchor window: %s (%d)", anchor_window:title(), anchor_window:id())

    local anchor_index = Tiling.PaperWM.state.windowIndex(anchor_window)
    if not anchor_index then
        Tiling.PaperWM.logger.e("anchor index not found, refreshing windows")
        Tiling.PaperWM.windows.refreshWindows() -- try refreshing the windows
        return                                  -- bail
    end

    -- get some global coordinates
    local screen_frame <const> = screen:frame()
    local left_margin <const> = screen_frame.x + Tiling.PaperWM.screen_margin
    local right_margin <const> = screen_frame.x2 - Tiling.PaperWM.screen_margin
    local canvas <const> = Tiling.PaperWM.windows.getCanvas(screen)

    -- make sure anchor window is on screen
    local anchor_frame = anchor_window:frame()
    anchor_frame.x = math.max(anchor_frame.x, canvas.x)
    anchor_frame.w = math.min(anchor_frame.w, canvas.w)
    anchor_frame.h = math.min(anchor_frame.h, canvas.h)
    if anchor_frame.x2 > canvas.x2 then
        anchor_frame.x = canvas.x2 - anchor_frame.w
    end

    local space_screen = Screen(Spaces.spaceDisplay(space))
    local group = Tiling.PaperWM:logicalGroupForScreen(space_screen)
    local crossed_screen = keyboard_focus_crossed_screen()
    local anchor_x_before_pin = anchor_frame.x
    local pin_applied = false
    local pin_reason = "not-keyboard-focus"

    local anchor_id = anchor_window and anchor_window:id()
    local focus_changed = anchor_id ~= nil and anchor_id ~= _G.paperwm_last_anchor_id

    debug_log(string.format("tileSpace start space=%s kbd=%s focus_changed=%s last_anchor=%s anchor_id=%s dir=%s from=%s to=%s crossed=%s logical_screen=%s space_screen=%s canvas=%s focused=%s anchor_index=%s/%s/%s anchor=%s columns_before=%s",
        tostring(space), tostring(_G.paperwm_kbd_focus), tostring(focus_changed),
        tostring(_G.paperwm_last_anchor_id), tostring(anchor_id),
        tostring(_G.paperwm_focus_dir),
        tostring(_G.paperwm_focus_from_screen_id), tostring(_G.paperwm_focus_to_screen_id),
        tostring(crossed_screen), screen_debug(screen), screen_debug(space_screen), frame_debug(canvas),
        window_debug(focused_window), tostring(anchor_index.space), tostring(anchor_index.col),
        tostring(anchor_index.row), window_debug(anchor_window), columns_debug(space)))

    -- Carousel pin only when keyboard focus_left/right crosses a physical
    -- screen. Keyboard same-screen always clamps. Mouse focus clamps only
    -- when anchor actually straddles a seam — otherwise leave columns alone.
    if not group then
        pin_reason = "no-logical-group"
    elseif not _G.paperwm_kbd_focus and not focus_changed then
        pin_reason = "no-focus-event"
    elseif not _G.paperwm_kbd_focus then
        if anchor_straddles_seam(anchor_frame, group) then
            pin_applied, pin_reason = clamp_anchor_to_physical_screen(anchor_window, anchor_frame)
        else
            pin_reason = "mouse-focus-no-straddle"
        end
    elseif not crossed_screen then
        pin_applied, pin_reason = clamp_anchor_to_physical_screen(anchor_window, anchor_frame)
    elseif group and _G.paperwm_kbd_focus and crossed_screen then
        local screens = group_screens(group)
        if #screens >= 2 then
            local dir = _G.paperwm_focus_dir or "left"
            if dir == "right" then
                local right_canvas = Tiling.PaperWM.windows.getCanvas(screens[#screens])
                if anchor_frame.w <= right_canvas.w then
                    anchor_frame.x = right_canvas.x
                    pin_applied = true
                    pin_reason = "right-screen-edge"
                else
                    pin_reason = "anchor-too-wide-right"
                end
            else
                local left_canvas = Tiling.PaperWM.windows.getCanvas(screens[1])
                if anchor_frame.w <= left_canvas.w then
                    anchor_frame.x = left_canvas.x2 - anchor_frame.w
                    pin_applied = true
                    pin_reason = "left-screen-edge"
                else
                    pin_reason = "anchor-too-wide-left"
                end
            end
        else
            pin_reason = "not-enough-group-screens"
        end
    end
    debug_log(string.format("tileSpace pin space=%s applied=%s reason=%s anchor_x_before=%.0f anchor_after=%s",
        tostring(space), tostring(pin_applied), pin_reason, anchor_x_before_pin, frame_debug(anchor_frame)))

    -- adjust anchor window column
    local column = Tiling.PaperWM.state.windowList(space, anchor_index.col)
    if not column then
        Tiling.PaperWM.logger.e("no anchor window column")
        return
    end

    -- TODO: need a minimum window height
    if #column == 1 then
        anchor_frame.y, anchor_frame.h = canvas.y, canvas.h
        Tiling.PaperWM.windows.moveWindow(anchor_window, anchor_frame)
    else
        local n = #column - 1 -- number of other windows in column
        local bottom_gap = Tiling.PaperWM.windows.getGap("bottom")
        local h =
            math.max(0, canvas.h - anchor_frame.h - (n * bottom_gap)) // n
        local bounds = {
            x = anchor_frame.x,
            x2 = nil,
            y = canvas.y,
            y2 = canvas.y2,
        }
        Tiling.tileColumn(column, bounds, h, anchor_frame.w, anchor_window:id(), anchor_frame.h)
    end
    update_virtual_positions(space, column, anchor_frame.x)

    local right_gap = Tiling.PaperWM.windows.getGap("right")
    local left_gap = Tiling.PaperWM.windows.getGap("left")

    -- tile windows from anchor right
    local x = anchor_frame.x2 + right_gap
    for col = anchor_index.col + 1, #(Tiling.PaperWM.state.windowList(space)) do
        local column = Tiling.PaperWM.state.windowList(space, col)
        local bounds = {
            x = math.min(x, right_margin),
            x2 = nil,
            y = canvas.y,
            y2 = canvas.y2,
        }
        local width = Tiling.tileColumn(column, bounds)
        update_virtual_positions(space, column, x)
        x = x + width + right_gap
    end

    -- tile windows from anchor left
    local x2 = anchor_frame.x - left_gap
    for col = anchor_index.col - 1, 1, -1 do
        local column = Tiling.PaperWM.state.windowList(space, col)
        local bounds = {
            x = nil,
            x2 = math.max(x2, left_margin),
            y = canvas.y,
            y2 = canvas.y2,
        }
        local width = Tiling.tileColumn(column, bounds)
        update_virtual_positions(space, column, x2 - width)
        x2 = x2 - width - left_gap
    end

    debug_log(string.format("tileSpace post-tile space=%s columns=%s", tostring(space), columns_debug(space)))

    -- Post-tile seam snap: for each screen seam in a multi-screen group,
    -- pull the boundary columns flush against the seam so the rightmost
    -- column on the left screen and the leftmost column on the right screen
    -- never leave a gap or cross the seam. Anchor stays put; the side away
    -- from the anchor is shifted to close the gap. Keyboard focus only —
    -- mouse focus must not yank columns around.
    if group and _G.paperwm_kbd_focus then
        local screens = group_screens(group)
        if #screens >= 2 then
            local columns = Tiling.PaperWM.state.windowList(space)
            local anchor_center = anchor_frame.x + (anchor_frame.w / 2)
            for s = 1, #screens - 1 do
                local seam = screens[s]:frame().x2
                local L_idx, R_idx
                for col = 1, #columns do
                    local cf = column_frame(columns[col])
                    local center = cf.x + (cf.w / 2)
                    if center <= seam then
                        L_idx = col
                    elseif not R_idx then
                        R_idx = col
                    end
                end
                if L_idx and R_idx then
                    local L_x2 = column_frame(columns[L_idx]).x2
                    local R_x  = column_frame(columns[R_idx]).x
                    local gap  = R_x - L_x2
                    debug_log(string.format("tileSpace seam space=%s seam=%.0f anchor_center=%.0f L_idx=%s L_x2=%.0f R_idx=%s R_x=%.0f gap=%.0f columns=%s",
                        tostring(space), seam, anchor_center, tostring(L_idx), L_x2,
                        tostring(R_idx), R_x, gap, columns_debug(space)))
                    if math.abs(gap) > 0.5 then
                        if anchor_center <= seam then
                            -- anchor on left side: shift right group toward seam
                            if R_idx > anchor_index.col then
                                shift_columns(space, R_idx, #columns, -gap)
                            end
                        else
                            -- anchor on right side: shift left group toward seam
                            if L_idx < anchor_index.col then
                                shift_columns(space, 1, L_idx, gap)
                            end
                        end
                    end
                end
            end
        end
    end

    debug_log(string.format("tileSpace end space=%s columns=%s", tostring(space), columns_debug(space)))

    _G.paperwm_last_anchor_id = anchor_id
end

return Tiling
