-- Does what Hyprland only provides through its IPC socket (the one of hyprctl), because Wayland has no requests for it, or because Hyprland
-- doesn't support them. This only reads windows, monitors and workspaces, and only changes the windows of this program, never Hyprland's
-- settings. If Hyprland doesn't understand a command, that is logged once and has no other effect.
--
-- The commands changed in 0.53 and 0.55, so most of them exist in several variants here.
local desktop_windows = require("window.desktop_window_positions")
local display_lists = require("draw.display_list")
local json = require("web.json")
local saved_positions = require("window.saved_position")
local values = require("web.json_validation")
local windows = require("window.window")

-- DESKTOP_NAME: Identifies Hyprland in saved placements.
local M = { DESKTOP_NAME = "hyprland" }

local abs, floor, max = math.abs, math.floor, math.max

--: local DesktopSnapshot = desktop_windows.DesktopSnapshot
--: local Json = json.Json
--: local LogicalRect = display_lists.LogicalRect
--: local MonitorGeometry = saved_positions.MonitorGeometry
--: local WindowPlacement = saved_positions.WindowPlacement
-- Receives a request, and a callback that is called once, with nil if there was no answer.
--: HyprlandRequestFunction = Function({ String, Function({ Optional(String) }, {}) }, {})
-- process_id: This program's.
-- subscribe_to_window_changes: As in window.desktop_window_positions.
--: HyprlandOptions = {
--:   send_request = HyprlandRequestFunction, process_id = Number, log = Function({ String }, {}),
--:   subscribe_to_window_changes = Optional(Function({ Function({}, {}) }, {})),
--: }
--: is_data_type(HyprlandOptions)
-- A window that is hidden now.
-- workspace: The one to return it to, as commands name it.
-- screen_name: The monitor of that workspace.
-- was_visible: Whether the workspace was visible.
-- recency: 0 for the window that was focused last, 1 for the one before it, and so on.
--: HiddenWindow = {
--:   address = String, workspace = String, screen_name = Optional(String), was_visible = Boolean, recency = Number,
--: }
--: HyprlandWindow = { address = String, x = Number, y = Number, width = Number, height = Number, is_floating = Boolean }
--: extends(HyprlandWindow, LogicalRect)
-- update(): Call this when the pointer has moved.
--: PointerFollower = { update = Function({}, {}), stop = Function({}, {}) }
-- aspect_ratio: Width divided by height.
--: AspectRatioLimits = { aspect_ratio = Number, min_width = Number, min_height = Number }
-- edge: The one that follows the pointer.
-- on_tiled: Called instead of resizing if the window is tiled, because then Hyprland determines its size.
--: PointerResizing = { edge = windows.ResizeEdge, limits = AspectRatioLimits, on_tiled = Function({}, {}) }
-- window_x, window_y: The position after the window's current animation.
--: PointerAndWindowPosition = {
--:   pointer_x = Number, pointer_y = Number, window_x = Number, window_y = Number, workspace = String, is_floating = Boolean,
--: }
-- Workspaces have the names that commands use.
--: HyprlandLayout = {
--:   screens = List(MonitorGeometry), screen_by_id = Map(Number, MonitorGeometry), screen_name_by_workspace = Map(String, String),
--:   visible_workspaces = Set(String),
--: }
-- Controls one window.
-- read_pointer_position(callback): callback receives the position relative to the window in logical pixels, also if the pointer is outside
--   the window. It receives nil if that can't be read.
-- follow_pointer(): Moves the window with the pointer. A tiled window swaps places with its neighbors. This is needed because
--   xdg_toplevel.move only works for a press on the window or its subsurfaces (0.57.2, SeatManager.cpp, surfaceInTree). A press on a popup
--   beside the window can't move it, and beside a window, only its popups receive the pointer (ViewHitTester.cpp).
-- pass_pointer_through(x, y, accepts_pointer, on_done): Call this if the pointer is at a position in the window where the window doesn't
--   want it. Passes it to the window behind until accepts_pointer(x, y) returns true for its position, and then calls on_done. Also ends if
--   the window moves, is hidden, or can't be found. Call update() regularly, because Hyprland has no event for pointer motion outside the
--   window. This is needed because Hyprland ignores the input region of floating windows (ViewHitTester.cpp, windowAtInternal), so that no
--   window gets the pointer there.
-- resize_with_pointer(edge, limits, on_tiled): Moves the edge "n", "e", "s" or "w" with the pointer, and keeps the aspect ratio. The
--   opposite edge stays in place. This is needed because Hyprland's own option uses the larger of both sizes, so dragging an edge inward
--   has no effect.
-- set_aspect_ratio_lock(is_locked): Also applies to Hyprland's own shortcuts.
-- set_borderless(is_borderless): Removes Hyprland's border, shadow, blur and rounded corners.
-- read_placement(callback), read_covered_work_areas(callback), switch_to_window(): As in wayland.window_positions.
-- set_target_placement(placement): Reads the monitors and workspaces before the window is shown, so that apply_target_placement is fast and
--   the window isn't visible elsewhere first.
-- apply_target_placement(on_done, on_placed): As in wayland.window_positions.
-- move_and_resize(compute_rect, on_unsupported): As in window.window. Hyprland doesn't animate the window until end_resizing(), because it
--   follows the mouse wheel.
--: HyprlandWindowController = {
--:   read_pointer_position = Function({ Function({ Optional(Number), Number }, {}) }, {}),
--:   follow_pointer = Function({}, { PointerFollower }),
--:   pass_pointer_through = Function({ Number, Number, Function({ Number, Number }, { Boolean }), Function({}, {}) }, { PointerFollower }),
--:   resize_with_pointer = Function({ windows.ResizeEdge, AspectRatioLimits, Function({}, {}) }, { PointerFollower }),
--:   set_aspect_ratio_lock = Function({ Boolean }, {}),
--:   set_borderless = Function({ Boolean }, {}),
--:   read_placement = Function({ Function({ Optional(WindowPlacement) }, {}) }, {}),
--:   set_target_placement = Function({ WindowPlacement }, {}),
--:   apply_target_placement = Function({ Function({}, {}), Function({ Optional(String) }, {}) }, {}),
--:   move_and_resize = Function({ windows.WindowRectCallback, Function({}, {}) }, {}),
--:   end_resizing = Function({}, {}),
--:   switch_to_window = Function({}, {}),
--:   read_covered_work_areas = Function({ Function({ Optional(List(LogicalRect)) }, {}) }, {}),
--: }
-- desktop_window_service: Its set_windows_hidden moves the windows to a special workspace of this program, and back to their workspaces.
-- create_window_controller(tag): For the window with this tag (xdg-toplevel-tag-v1).
--: HyprlandClient = {
--:   desktop_window_service = desktop_windows.DesktopWindowService,
--:   create_window_controller = Function({ String }, { HyprlandWindowController }),
--: }

-- The special workspace for hidden windows. Hyprland only shows a special workspace on request, and this program never requests that.
local HIDDEN_WORKSPACE = "special:pdog"
-- These apply while the pointer is passed through: how many updates there are between two checks of whether the window's workspace is
-- visible, and after how many updates without movement only every third one asks Hyprland.
local WORKSPACE_CHECK_INTERVAL, UPDATES_BEFORE_SLOWDOWN = 30, 60
-- How much the window's position may differ from the one that Wayland's pointer event implies, in logical pixels. The pointer moves
-- between the event and the answer.
local POSITION_TOLERANCE = 40

local function round(number)
	--: is(number, Number)
	--: returns(Number)
	return floor(number + 0.5)
end

local function do_nothing()
	--: returns()
end

local function parse_window_rect(client_fields)
	--: is(client_fields, Map(String, Json))
	--: returns(Number, Number, Number, Number)
	local position, size = values.expect_items(client_fields.at), values.expect_items(client_fields.size)
	return values.expect_number(position[1]), values.expect_number(position[2]), values.expect_number(size[1]), values.expect_number(size[2])
end

-- The field was a boolean before 0.42.
local function is_fullscreen(client_fields)
	--: is(client_fields, Map(String, Json))
	--: returns(Boolean)
	return client_fields.fullscreen ~= 0 and client_fields.fullscreen ~= false
end

-- Returns the name of a workspace as commands use it, or nil if the name contains characters that separate commands.
local function parse_workspace_name(workspace_fields)
	--: is(workspace_fields, Map(String, Json))
	--: returns(Optional(String))
	-- Since 0.57, only numbered workspaces have an id. Before that, the others had negative ids.
	local id, name = workspace_fields.id, values.expect_text(workspace_fields.name)
	if type(id) == "number" and id > 0 then return ("%d"):format(id) end
	if name:find("[;,%c]") then return nil end
	return name:find("^special") and name or "name:" .. name
end

-- Returns the monitor and its id.
local function parse_monitor(monitor)
	--: is(monitor, Json)
	--: returns(MonitorGeometry, Number)
	local fields = values.expect_fields(monitor)
	local scale, is_rotated = values.expect_number(fields.scale), values.expect_number(fields.transform) % 2 == 1
	local reserved = values.expect_items(fields.reserved)
	local exact_width, exact_height = values.expect_number(fields.width) / scale, values.expect_number(fields.height) / scale
	if is_rotated then exact_width, exact_height = exact_height, exact_width end
	local x, y, width, height = values.expect_number(fields.x), values.expect_number(fields.y), round(exact_width), round(exact_height)
	local left, top = values.expect_number(reserved[1]), values.expect_number(reserved[2])
	local right, bottom = values.expect_number(reserved[3]), values.expect_number(reserved[4])
	local geometry = { name = values.expect_text(fields.name), monitor_description = values.expect_text(fields.description), x = x, y = y,
		width = width, height = height, work_area = { x = x + left, y = y + top, width = width - left - right, height = height - top - bottom },
		is_active = values.expect_boolean(fields.focused) }
	--: is(geometry, MonitorGeometry)
	return geometry, values.expect_number(fields.id)
end

-- Returns which layer a window is in: 0: tiled, 1: floating, 2: fullscreen, 3: above a fullscreen window, 4: pinned. Windows on a special
-- workspace are 5 layers higher.
local function get_window_layer(client_fields, has_fullscreen_window)
	--: is(client_fields, Map(String, Json)); is(has_fullscreen_window, Boolean)
	--: returns(Number)
	local layer = is_fullscreen(client_fields) and 2 or client_fields.pinned == true and 4
		or has_fullscreen_window and client_fields.allowedOverFullscreen == true and 3 or client_fields.floating == true and 1 or 0
	local workspace = values.expect_text(values.expect_fields(client_fields.workspace).name)
	return layer + (workspace:find("^special") and 5 or 0)
end

-- Returns the side of the window on which the pointer is outside of it, or nil if it's inside.
local function find_exit_direction(window, x, y)
	--: is(window, HyprlandWindow); is(x, Number); is(y, Number)
	--: returns(Optional(String))
	local distance_x = x < window.x and x - window.x or x > window.x + window.width and x - window.x - window.width or 0
	local distance_y = y < window.y and y - window.y or y > window.y + window.height and y - window.y - window.height or 0
	if distance_x == 0 and distance_y == 0 then return nil end
	if abs(distance_x) >= abs(distance_y) then return distance_x < 0 and "left" or "right" end
	return distance_y < 0 and "up" or "down"
end

function M.create_hyprland_client(options)
	--: is(options, HyprlandOptions)
	--: returns(HyprlandClient)
	local logged_messages = {} --: is(logged_messages, Set(String))
	local function log_once(message)
		--: is(message, String)
		--: returns()
		if logged_messages[message] then return end
		logged_messages[message] = true
		options.log("Hyprland: " .. message)
	end

	-- callback receives nil if there is no valid answer.
	local function read_json(name, callback)
		--: is(name, String); is(callback, Function({ Optional(Json) }, {}))
		--: returns()
		options.send_request("j/" .. name, function(answer)
			--: is(answer, Optional(String))
			local value = answer and json.is_utf8(answer) and json.parse(answer) or nil
			if value == nil then log_once(name .. " can't be read") end
			callback(value)
		end)
	end

	-- Reads two values in one batch, so that they are from the same moment. callback receives nil for what can't be read.
	local function read_json_pair(first_name, second_name, callback)
		--: is(first_name, String); is(second_name, String); is(callback, Function({ Optional(Json), Optional(Json) }, {}))
		--: returns()
		options.send_request("[[BATCH]]j/" .. first_name .. ";j/" .. second_name, function(answer)
			--: is(answer, Optional(String))
			-- Line breaks in strings are escaped, so the values contain no empty lines.
			local first, second = (answer or ""):match("^(.-)\n\n\n(.*)$")
			callback(first and json.is_utf8(first) and json.parse(first) or nil,
				second and json.is_utf8(second) and json.parse((second:gsub("%s+$", ""))) or nil)
		end)
	end

	-- The index of the variant of each command that this version of Hyprland understands.
	local known_variant_by_command = {} --: is(known_variant_by_command, Map(String, Number))
	-- Runs the first variant of a command that Hyprland understands. callback receives whether there was one.
	-- description: Identifies the command in known_variant_by_command and in the log.
	local function run_command(description, variants, callback)
		--: is(description, String); is(variants, List(String)); is(callback, Function({ Boolean }, {}))
		--: returns()
		local function try_variant(index)
			--: is(index, Number)
			--: returns()
			local command = variants[index]
			if not command then
				log_once(description .. " isn't understood")
				return callback(false)
			end
			options.send_request(command, function(answer)
				--: is(answer, Optional(String))
				-- The answer to a batch has one "ok" for each command.
				if answer and (answer:gsub("%s*ok", "")):match("^%s*$") and answer:find("ok", 1, true) then
					known_variant_by_command[description] = index
					return callback(true)
				end
				if known_variant_by_command[description] or not answer then return callback(false) end
				try_variant(index + 1)
			end)
		end
		try_variant(known_variant_by_command[description] or 1)
	end

	-- Returns the window if it belongs to this program and has the tag.
	local function parse_window(client, tag)
		--: is(client, Json); is(tag, String)
		--: returns(Optional(HyprlandWindow))
		local is_valid, window = pcall(function()
			local fields = values.expect_fields(client)
			if fields.pid ~= options.process_id then return nil end
			-- Older versions of Hyprland have no tags, so the program's windows can't be told apart.
			if fields.xdgTag ~= tag then return nil end
			local x, y, width, height = parse_window_rect(fields)
			local new_window = { address = values.expect_text(fields.address), x = x, y = y, width = width, height = height,
				is_floating = values.expect_boolean(fields.floating) }
			--: is(new_window, HyprlandWindow)
			return new_window
		end)
		return is_valid and window or nil
	end

	-- callback receives nil if the window doesn't exist.
	local function find_window(tag, callback)
		--: is(tag, String); is(callback, Function({ Optional(HyprlandWindow) }, {}))
		--: returns()
		read_json("activewindow", function(active_client)
			--: is(active_client, Optional(Json))
			local active_window = active_client ~= nil and parse_window(active_client, tag) or nil
			if active_window then return callback(active_window) end
			read_json("clients", function(clients)
				--: is(clients, Optional(Json))
				if type(clients) ~= "table" or clients.discriminator ~= "list" then return callback(nil) end
				for _, client in ipairs(clients.items) do
					local window = parse_window(client, tag)
					if window then return callback(window) end
				end
				log_once("a window of this program isn't in its list, or has no tag there")
				callback(nil)
			end)
		end)
	end

	-- callback receives the position in the space of all monitors, or nil if it can't be read.
	local function read_pointer_position(callback)
		--: is(callback, Function({ Optional(Number), Number }, {}))
		--: returns()
		read_json("cursorpos", function(position)
			--: is(position, Optional(Json))
			local is_valid, point = pcall(function()
				local fields = values.expect_fields(position)
				return { x = values.expect_number(fields.x), y = values.expect_number(fields.y) }
			end)
			if is_valid and point then callback(point.x, point.y) else callback(nil, 0) end
		end)
	end

	local function read_pointer_position_in_window(tag, callback)
		--: is(tag, String); is(callback, Function({ Optional(Number), Number }, {}))
		--: returns()
		read_json_pair("cursorpos", "clients", function(position, clients)
			--: is(position, Optional(Json)); is(clients, Optional(Json))
			local x, y = nil, 0 --: is(x, Optional(Number))
			pcall(function()
				local fields = values.expect_fields(position)
				for _, client in ipairs(values.expect_items(clients)) do
					local window = parse_window(client, tag)
					if window then x, y = values.expect_number(fields.x) - window.x, values.expect_number(fields.y) - window.y end
				end
			end)
			if not x then log_once("where the pointer is in a window can't be read") end
			callback(x, y)
		end)
	end

	-- old_property: The name before 0.53.
	local function set_window_property(window, property, old_property, value, callback)
		--: is(window, HyprlandWindow); is(property, String); is(old_property, String); is(value, String)
		--: is(callback, Function({ Boolean }, {}))
		--: returns()
		local address = window.address
		run_command(property, {
			("/dispatch hl.dsp.window.set_prop({ prop = %q, value = %q, window = \"address:%s\" })"):format(property, value, address),
			("/dispatch setprop address:%s %s %s"):format(address, property, value),
			("/dispatch setprop address:%s %s %s"):format(address, old_property, value),
			("/setprop address:%s %s %s"):format(address, old_property, value),
		}, callback)
	end

	local function set_animated(window, is_animated, callback)
		--: is(window, HyprlandWindow); is(is_animated, Boolean); is(callback, Function({ Boolean }, {}))
		--: returns()
		set_window_property(window, "no_anim", "noanim", is_animated and "unset" or "1", callback)
	end

	local function move_window(window, x, y, callback)
		--: is(window, HyprlandWindow); is(x, Number); is(y, Number); is(callback, Function({ Boolean }, {}))
		--: returns()
		run_command("moving a window", {
			("/dispatch hl.dsp.window.move({ x = %d, y = %d, window = \"address:%s\" })"):format(round(x), round(y), window.address),
			("/dispatch movewindowpixel exact %d %d,address:%s"):format(round(x), round(y), window.address),
		}, callback)
	end

	local function set_window_rect(window, x, y, width, height, callback)
		--: is(window, HyprlandWindow); is(x, Number); is(y, Number); is(width, Number); is(height, Number)
		--: is(callback, Function({ Boolean }, {}))
		--: returns()
		local address = window.address
		x, y, width, height = round(x), round(y), round(width), round(height)
		run_command("resizing a window", {
			("[[BATCH]]/dispatch hl.dsp.window.resize({ x = %d, y = %d, window = \"address:%s\" });"):format(width, height, address)
				.. ("/dispatch hl.dsp.window.move({ x = %d, y = %d, window = \"address:%s\" })"):format(x, y, address),
			("[[BATCH]]/dispatch resizewindowpixel exact %d %d,address:%s;"):format(width, height, address)
				.. ("/dispatch movewindowpixel exact %d %d,address:%s"):format(x, y, address),
		}, callback)
	end

	-- Swaps a tiled window with its neighbor. The command for older versions does that with the focused window.
	local function move_tiled_window(window, direction, callback)
		--: is(window, HyprlandWindow); is(direction, String); is(callback, Function({ Boolean }, {}))
		--: returns()
		run_command("moving a window among others", {
			("/dispatch hl.dsp.window.move({ direction = %q, window = \"address:%s\" })"):format(direction, window.address),
			"/dispatch movewindow " .. direction:sub(1, 1),
		}, callback)
	end

	-- Focuses a window and keeps the pointer at this position. Without that, Hyprland would move it to the center of the window, unless
	-- cursor:no_warps is set. Hyprland doesn't change the focus again until the pointer really moves.
	local function focus_window(address, pointer_x, pointer_y)
		--: is(address, String); is(pointer_x, Number); is(pointer_y, Number)
		--: returns()
		local x, y = round(pointer_x), round(pointer_y)
		run_command("giving a window the keyboard", {
			("[[BATCH]]/dispatch hl.dsp.focus({ window = \"address:%s\" });/dispatch hl.dsp.cursor.move({ x = %d, y = %d })"):format(address, x, y),
			("[[BATCH]]/dispatch focuswindow address:%s;/dispatch movecursor %d %d"):format(address, x, y),
		}, do_nothing)
	end

	-- Moves the window with the pointer, or resizes it if `resizing` is given. Each step starts after the answers to the one before it, so
	-- updates in between are combined.
	local function follow_pointer(tag, resizing)
		--: is(tag, String); is(resizing, Optional(PointerResizing))
		--: returns(PointerFollower)
		-- start_x, start_y: Where the pointer was at first.
		-- last_direction: The side on which the pointer left the tiled window.
		local window, start_x, start_y, is_busy, has_pending_update, is_stopped, last_direction = nil, 0, 0, true, false, false, nil
		--: is(window, Optional(HyprlandWindow)); is(last_direction, Optional(String))
		local follow = function() end --: is(follow, Function({}, {}))
		local function finish_step()
			--: returns()
			is_busy = false
			local moved_window = window
			if has_pending_update then return follow() end
			if is_stopped and moved_window and moved_window.is_floating then set_animated(moved_window, true, do_nothing) end
		end
		local function resize(resized_window, edge, limits, x, y)
			--: is(resized_window, HyprlandWindow); is(edge, windows.ResizeEdge); is(limits, AspectRatioLimits); is(x, Number); is(y, Number)
			--: returns()
			local delta_x, delta_y, aspect_ratio = x - start_x, y - start_y, limits.aspect_ratio
			local width = edge == "e" and resized_window.width + delta_x or edge == "w" and resized_window.width - delta_x
				or (edge == "s" and resized_window.height + delta_y or resized_window.height - delta_y) * aspect_ratio
			width = max(width, limits.min_width, limits.min_height * aspect_ratio)
			local height = width / aspect_ratio
			local left = edge == "w" and resized_window.x + resized_window.width - width or resized_window.x
			local top = edge == "n" and resized_window.y + resized_window.height - height or resized_window.y
			set_window_rect(resized_window, left, top, width, height, finish_step)
		end
		follow = function()
			is_busy, has_pending_update = true, false
			local moved_window = window
			if not moved_window then return finish_step() end
			read_pointer_position(function(x, y)
				if not x then return finish_step() end
				if resizing then return resize(moved_window, resizing.edge, resizing.limits, x, y) end
				if moved_window.is_floating then
					return move_window(moved_window, moved_window.x + x - start_x, moved_window.y + y - start_y, finish_step)
				end
				find_window(tag, function(current_window)
					local direction = current_window and find_exit_direction(current_window, x, y)
					-- This moves only once per side. If there is no neighbor, the window stays where it is.
					if not current_window or not direction or direction == last_direction then
						if not direction then last_direction = nil end
						return finish_step()
					end
					last_direction = direction
					move_tiled_window(current_window, direction, finish_step)
				end)
			end)
		end
		find_window(tag, function(found_window)
			if found_window and not found_window.is_floating and resizing then
				resizing.on_tiled()
				return finish_step()
			end
			window = found_window
			if not found_window then return finish_step() end
			read_pointer_position(function(x, y)
				if not x then
					window = nil
					return finish_step()
				end
				start_x, start_y = x, y
				-- With animations, the window would lag behind the pointer.
				if found_window.is_floating then set_animated(found_window, false, finish_step) else finish_step() end
			end)
		end)
		return { update = function()
			if is_busy then has_pending_update = true else follow() end
		end, stop = function()
			is_stopped = true
			if not is_busy then finish_step() end
		end }
	end

	-- callback receives nil if the window doesn't exist or if the answer can't be read.
	local function read_pointer_and_window_position(address, callback)
		--: is(address, String); is(callback, Function({ Optional(PointerAndWindowPosition) }, {}))
		--: returns()
		options.send_request("[[BATCH]]j/cursorpos;j/clients", function(answer)
			--: is(answer, Optional(String))
			if not answer then return callback(nil) end
			-- This is called often, so it uses patterns instead of parsing the JSON. Quotes in titles are escaped, so a title can't match.
			local pointer_x, pointer_y = answer:match('"x":%s*(-?%d+),%s*"y":%s*(-?%d+)')
			local _, client_start = answer:find('"address": "' .. address .. '"', 1, true)
			if not client_start then return callback(nil) end
			local window_x, window_y = answer:match('"at":%s*%[(-?%d+),%s*(-?%d+)%]', client_start)
			local workspace = answer:match('"workspace":%s*{.-"name":%s*"(.-)"%s*}', client_start)
			local position = { pointer_x = tonumber(pointer_x), pointer_y = tonumber(pointer_y), window_x = tonumber(window_x),
				window_y = tonumber(window_y) }
			if not position.pointer_x or not position.pointer_y or not position.window_x or not position.window_y or not workspace then
				log_once("where a window is can't be read")
				return callback(nil)
			end
			callback({ pointer_x = position.pointer_x, pointer_y = position.pointer_y, window_x = position.window_x, window_y = position.window_y,
				workspace = workspace, is_floating = answer:match('"floating":%s*(%a+)', client_start) == "true" })
		end)
	end

	-- callback receives whether the workspace is visible on a monitor, or false if that can't be read.
	local function read_workspace_visibility(workspace_name, callback)
		--: is(workspace_name, String); is(callback, Function({ Boolean }, {}))
		--: returns()
		options.send_request("j/monitors", function(answer)
			--: is(answer, Optional(String))
			for name in (answer or ""):gmatch('Workspace":%s*{.-"name":%s*"(.-)"%s*}') do
				if name == workspace_name then return callback(true) end
			end
			callback(false)
		end)
	end

	-- Makes Hyprland look again for the window under the pointer, which it otherwise only does when the pointer moves. 0.49 ignores a move to
	-- the same pixel, so its variant moves by one pixel and back. This doesn't change the focus until the pointer really moves.
	local function refresh_pointer_target(position)
		--: is(position, PointerAndWindowPosition)
		--: returns()
		local x, y = position.pointer_x, position.pointer_y
		run_command("moving the pointer", { ("/dispatch hl.dsp.cursor.move({ x = %d, y = %d })"):format(x, y),
			("[[BATCH]]/dispatch movecursor %d %d;/dispatch movecursor %d %d"):format(x + 1, y, x, y) }, do_nothing)
	end

	local function pass_pointer_through(tag, x, y, accepts_pointer, on_done)
		--: is(tag, String); is(x, Number); is(y, Number); is(accepts_pointer, Function({ Number, Number }, { Boolean }))
		--: is(on_done, Function({}, {}))
		--: returns(PointerFollower)
		-- is_passing: Whether no_focus is set, so that the window behind gets the pointer.
		-- needs_refresh: Whether is_passing has changed and the pointer hasn't moved since.
		local window, last_position = nil, nil --: is(window, Optional(HyprlandWindow)); is(last_position, Optional(PointerAndWindowPosition))
		local is_busy, is_finished, is_tiled, is_passing, needs_refresh = true, false, false, false, false
		local update_count, unmoved_update_count = 0, 0
		local function finish()
			--: returns()
			if is_finished then return end
			is_finished = true
			local passed_window = window
			if passed_window and is_passing then set_window_property(passed_window, "no_focus", "nofocus", "unset", do_nothing) end
			on_done()
		end
		local function set_passing(passed_window, should_pass)
			--: is(passed_window, HyprlandWindow); is(should_pass, Boolean)
			--: returns()
			is_passing, needs_refresh = should_pass, true
			set_window_property(passed_window, "no_focus", "nofocus", should_pass and "1" or "unset", function(has_succeeded)
				is_busy = false
				if not has_succeeded then finish() end
			end)
		end
		find_window(tag, function(found_window)
			if is_finished then return end
			if not found_window then return finish() end
			window = found_window
			-- There is nothing behind a tiled window.
			if not found_window.is_floating then
				is_tiled, is_busy = true, false
				return
			end
			read_pointer_and_window_position(found_window.address, function(position)
				if is_finished then return end
				-- Hyprland reports the position after the current animation. If that doesn't match the pointer's position in the window, the window is
				-- still moving, so this does nothing.
				if not position or abs(position.pointer_x - x - position.window_x) > POSITION_TOLERANCE
					or abs(position.pointer_y - y - position.window_y) > POSITION_TOLERANCE then
					return finish()
				end
				last_position = position
				set_passing(found_window, true)
			end)
		end)
		local function update()
			--: returns()
			local passed_window = window
			if is_busy or is_finished or not passed_window then return end
			update_count = update_count + 1
			if is_tiled then
				-- The window may be floating by now, so the caller should start again.
				if update_count >= WORKSPACE_CHECK_INTERVAL then finish() end
				return
			end
			if unmoved_update_count > UPDATES_BEFORE_SLOWDOWN and update_count % 3 ~= 0 then return end
			is_busy = true
			read_pointer_and_window_position(passed_window.address, function(position)
				is_busy = false
				local previous = last_position
				if is_finished then return end
				if not position or not position.is_floating or not previous then return finish() end
				last_position = position
				local has_window_moved = position.window_x ~= previous.window_x or position.window_y ~= previous.window_y
				local has_pointer_moved = position.pointer_x ~= previous.pointer_x or position.pointer_y ~= previous.pointer_y
				unmoved_update_count = (has_window_moved or has_pointer_moved) and 0 or unmoved_update_count + 1
				-- A window that moves takes the pointer, and decides again when it receives the next pointer event.
				local should_pass = not has_window_moved
					and not accepts_pointer(position.pointer_x - position.window_x, position.pointer_y - position.window_y)
				if should_pass ~= is_passing then
					is_busy = true
					return set_passing(passed_window, should_pass)
				end
				if needs_refresh then
					needs_refresh = false
					if not has_pointer_moved then refresh_pointer_target(position) end
				end
				if not is_passing then return finish() end
				-- The user may have switched to another workspace.
				if update_count % WORKSPACE_CHECK_INTERVAL == 0 then
					read_workspace_visibility(position.workspace, function(is_visible)
						if not is_visible then finish() end
					end)
				end
			end)
		end
		return { update = update, stop = finish }
	end

	local function set_borderless(tag, is_borderless)
		--: is(tag, String); is(is_borderless, Boolean)
		--: returns()
		find_window(tag, function(window)
			if not window then return end
			set_window_property(window, "border_size", "bordersize", is_borderless and "0" or "unset", do_nothing)
			set_window_property(window, "rounding", "rounding", is_borderless and "0" or "unset", do_nothing)
			set_window_property(window, "no_shadow", "noshadow", is_borderless and "1" or "unset", do_nothing)
			-- Before 0.53, there is no protocol that controls which areas are blurred.
			set_window_property(window, "no_blur", "noblur", is_borderless and "1" or "unset", do_nothing)
		end)
	end

	local function set_aspect_ratio_lock(tag, is_locked)
		--: is(tag, String); is(is_locked, Boolean)
		--: returns()
		find_window(tag, function(window)
			if window then set_window_property(window, "keep_aspect_ratio", "keepaspectratio", is_locked and "1" or "unset", do_nothing) end
		end)
	end

	-- callback receives nil if the layout can't be read.
	local function read_layout(callback)
		--: is(callback, Function({ Optional(HyprlandLayout) }, {}))
		--: returns()
		read_json("monitors", function(monitors)
			--: is(monitors, Optional(Json))
			read_json("workspaces", function(workspaces)
				--: is(workspaces, Optional(Json))
				local is_valid, layout = pcall(function()
					if monitors == nil or workspaces == nil then return nil end
					local new_layout = { screens = {}, screen_by_id = {}, screen_name_by_workspace = {}, visible_workspaces = {} }
					--: is(new_layout, HyprlandLayout)
					for _, monitor in ipairs(values.expect_items(monitors)) do
						local screen, id = parse_monitor(monitor)
						new_layout.screens[#new_layout.screens + 1], new_layout.screen_by_id[id] = screen, screen
						local fields = values.expect_fields(monitor)
						for _, visible_workspace in ipairs({ fields.activeWorkspace, fields.specialWorkspace }) do
							local workspace_fields = values.expect_fields(visible_workspace)
							local workspace = workspace_fields.name ~= "" and parse_workspace_name(workspace_fields)
							if workspace then new_layout.visible_workspaces[workspace] = true end
						end
					end
					for _, workspace_json in ipairs(values.expect_items(workspaces)) do
						local fields = values.expect_fields(workspace_json)
						local workspace = parse_workspace_name(fields)
						if workspace then new_layout.screen_name_by_workspace[workspace] = values.expect_text(fields.monitor) end
					end
					return new_layout
				end)
				layout = is_valid and layout or nil
				if not layout then log_once("its monitors and workspaces can't be read") end
				callback(layout)
			end)
		end)
	end

	-- Returns nil if it's another window, or if its current position isn't its normal one.
	local function parse_placement(client, tag, layout)
		--: is(client, Json); is(tag, String); is(layout, HyprlandLayout)
		--: returns(Optional(WindowPlacement))
		local is_valid, placement = pcall(function()
			local window, fields = parse_window(client, tag), values.expect_fields(client)
			local screen = window and layout.screen_by_id[values.expect_number(fields.monitor)]
			if not window or not screen or is_fullscreen(fields) then return nil end
			local workspace_fields = values.expect_fields(fields.workspace)
			-- The window is hidden and returns to another workspace.
			if values.expect_text(workspace_fields.name) == HIDDEN_WORKSPACE then return nil end
			return saved_positions.placement_from_box(window, layout.screens, screen, { desktop_name = M.DESKTOP_NAME,
				workspace = parse_workspace_name(workspace_fields), is_floating = window.is_floating,
				is_sticky = values.expect_boolean(fields.pinned) })
		end)
		return is_valid and placement or nil
	end

	local function read_placement(tag, layout, callback)
		--: is(tag, String); is(layout, HyprlandLayout); is(callback, Function({ Optional(WindowPlacement) }, {}))
		--: returns()
		read_json("clients", function(clients)
			--: is(clients, Optional(Json))
			if type(clients) ~= "table" or clients.discriminator ~= "list" then return callback(nil) end
			for _, client in ipairs(clients.items) do
				local placement = parse_placement(client, tag, layout)
				if placement then return callback(placement) end
			end
			callback(nil)
		end)
	end

	-- layout: From before the window was shown.
	local function apply_placement(tag, target_placement, layout, on_done, on_placed)
		--: is(tag, String); is(target_placement, WindowPlacement); is(layout, HyprlandLayout); is(on_done, Function({}, {}))
		--: is(on_placed, Function({ Optional(String) }, {}))
		--: returns()
		find_window(tag, function(window)
			if not window then return on_done() end
			local placement = saved_positions.with_size_if_missing(target_placement, window.width, window.height)
			local address, workspace, workspace_screen, active_screen = window.address, placement.workspace, nil, nil
			--: is(workspace_screen, Optional(MonitorGeometry)); is(active_screen, Optional(MonitorGeometry))
			for _, screen in ipairs(layout.screens) do
				if workspace and layout.screen_name_by_workspace[workspace] == screen.name then workspace_screen = screen end
				if screen.is_active then active_screen = screen end
			end
			local screen = workspace_screen or saved_positions.find_screen(placement, layout.screens) or active_screen or layout.screens[1]
			if not screen then return on_done() end
			local box = saved_positions.compute_target_box(placement, layout.screens, screen)
			local x, y, width, height = round(box.x), round(box.y), round(box.width), round(box.height)
			-- The commands for 0.55 and later, and for earlier versions. They start with turning animations off, so that the user doesn't see the
			-- window move.
			local commands = { ("/dispatch hl.dsp.window.set_prop({ prop = \"no_anim\", value = \"1\", window = \"address:%s\" })"):format(address) }
			local old_commands = {} --: is(commands, List(String)); is(old_commands, List(String))
			local function add_window_command(command_start, old_command_start)
				--: is(command_start, String); is(old_command_start, String)
				--: returns()
				commands[#commands + 1] = ("/dispatch hl.dsp.window.%s, window = \"address:%s\" })"):format(command_start, address)
				old_commands[#old_commands + 1] = ("/dispatch %saddress:%s"):format(old_command_start, address)
			end
			-- The workspace comes first, because Hyprland changes the window's position if the workspace is on another monitor.
			if workspace then
				add_window_command(("move({ workspace = %q, follow = false"):format(workspace), ("movetoworkspacesilent %s,"):format(workspace))
				-- Hyprland has created the workspace on the active monitor, and only this window is on it.
				if not workspace_screen then
					commands[#commands + 1] = ("/dispatch hl.dsp.workspace.move({ workspace = %q, monitor = %q })"):format(workspace, screen.name)
					old_commands[#old_commands + 1] = ("/dispatch moveworkspacetomonitor %s %s"):format(workspace, screen.name)
				end
			end
			if placement.is_floating and (width ~= window.width or height ~= window.height) then
				add_window_command(("resize({ x = %d, y = %d"):format(width, height), ("resizewindowpixel exact %d %d,"):format(width, height))
			end
			add_window_command(("move({ x = %d, y = %d"):format(x, y), ("movewindowpixel exact %d %d,"):format(x, y))
			-- The window is shown as a floating one first, so that the tiled windows of the current workspace don't make space for it.
			if not placement.is_floating then add_window_command("float({ action = \"off\"", "settiled ") end
			local joined_old_commands = table.concat(old_commands, ";")
			local function create_old_variant(no_animation_property)
				--: is(no_animation_property, String)
				--: returns(String)
				return ("[[BATCH]]/dispatch setprop address:%s %s 1;%s"):format(address, no_animation_property, joined_old_commands)
			end
			run_command("putting a window where it was", { "[[BATCH]]" .. table.concat(commands, ";"), create_old_variant("no_anim"),
				create_old_variant("noanim") }, function()
				set_animated(window, true, do_nothing)
				-- This isn't in the batch, because that may be repeated in another variant, and before 0.55, this command toggles.
				if placement.is_sticky then
					run_command("pinning", { ("/dispatch hl.dsp.window.pin({ action = \"on\", window = \"address:%s\" })"):format(address),
						"/dispatch pin address:" .. address }, do_nothing)
				end
				on_done()
				if not workspace or layout.visible_workspaces[workspace] then return on_placed(nil) end
				read_layout(function(new_layout)
					if not new_layout then return end
					read_placement(tag, new_layout, function(new_placement)
						local new_workspace = new_placement and new_placement.workspace
						local is_hidden = new_workspace and not new_layout.visible_workspaces[new_workspace]
						on_placed(new_workspace and is_hidden and new_workspace:gsub("^name:", ""):gsub("^special:", "") or nil)
					end)
				end)
			end)
		end)
	end

	-- is_animated: Whether the window still has animations, which have to be turned off first.
	local function move_and_resize(tag, is_animated, layout, compute_rect, on_unsupported)
		--: is(tag, String); is(is_animated, Boolean); is(layout, HyprlandLayout); is(compute_rect, windows.WindowRectCallback)
		--: is(on_unsupported, Function({}, {}))
		--: returns()
		find_window(tag, function(window)
			if not window or not window.is_floating then return on_unsupported() end
			local center_x, center_y, window_screen = window.x + window.width / 2, window.y + window.height / 2, layout.screens[1]
			for _, screen in ipairs(layout.screens) do
				if center_x >= screen.x and center_y >= screen.y and center_x < screen.x + screen.width and center_y < screen.y + screen.height then
					window_screen = screen
				end
			end
			if not window_screen then return on_unsupported() end
			local work_area = window_screen.work_area
			local rect = compute_rect({ x = work_area.x - window.x, y = work_area.y - window.y, width = work_area.width,
				height = work_area.height })
			if not rect then return end
			local function apply_rect()
				--: returns()
				set_window_rect(window, window.x + rect.x, window.y + rect.y, rect.width, rect.height, do_nothing)
			end
			if is_animated then set_animated(window, false, apply_rect) else apply_rect() end
		end)
	end

	local function give_keyboard_to_window(address)
		--: is(address, String)
		--: returns()
		read_pointer_position(function(x, y)
			if x then
				focus_window(address, x, y)
			else
				run_command("going to a window", { ("/dispatch hl.dsp.focus({ window = \"address:%s\" })"):format(address),
					"/dispatch focuswindow address:" .. address }, do_nothing)
			end
		end)
	end

	local function parse_desktop_snapshot(clients, monitors)
		--: is(clients, Json); is(monitors, Json)
		--: returns(DesktopSnapshot)
		local snapshot, visible_workspace_names, fullscreen_workspace_names = { screens = {}, windows = {} }, {}, {}
		--: is(snapshot, DesktopSnapshot); is(visible_workspace_names, Set(String)); is(fullscreen_workspace_names, Set(String))
		for _, monitor in ipairs(values.expect_items(monitors)) do
			local screen, fields = parse_monitor(monitor), values.expect_fields(monitor)
			snapshot.screens[#snapshot.screens + 1] = { name = screen.name, x = screen.x, y = screen.y, width = screen.width,
				height = screen.height }
			for _, visible_workspace in ipairs({ fields.activeWorkspace, fields.specialWorkspace }) do
				visible_workspace_names[values.expect_text(values.expect_fields(visible_workspace).name)] = true
			end
		end
		local visible_clients = {} --: is(visible_clients, List(Map(String, Json)))
		for _, client in ipairs(values.expect_items(clients)) do
			local fields = values.expect_fields(client)
			local workspace_name = values.expect_text(values.expect_fields(fields.workspace).name)
			-- `hidden` is true if the window is in a group and another window of the group is visible.
			if fields.mapped == true and fields.hidden == false
				and (fields.pinned == true or workspace_name ~= "" and visible_workspace_names[workspace_name]) then
				visible_clients[#visible_clients + 1] = fields
				if is_fullscreen(fields) then fullscreen_workspace_names[workspace_name] = true end
			end
		end
		-- Within a layer, Hyprland's list is in order from back to front.
		for layer = 0, 9 do
			for _, fields in ipairs(visible_clients) do
				local workspace_name = values.expect_text(values.expect_fields(fields.workspace).name)
				if get_window_layer(fields, fullscreen_workspace_names[workspace_name] or false) == layer then
					local tag, x, y, width, height = nil, parse_window_rect(fields) --: is(tag, Optional(String))
					local xdg_tag = fields.xdgTag
					if fields.pid == options.process_id and type(xdg_tag) == "string" and xdg_tag ~= "" then tag = xdg_tag end
					snapshot.windows[#snapshot.windows + 1] = { tag = tag, x = x, y = y, width = width, height = height }
				end
			end
		end
		return snapshot
	end

	-- The window that was used last is the last one. nil: The windows aren't hidden.
	local hidden_windows = nil --: is(hidden_windows, Optional(List(HiddenWindow)))

	-- Adds the commands that move a window to a workspace without showing that.
	local function add_commands_to_move_to_workspace(commands, old_commands, address, workspace)
		--: is(commands, List(String)); is(old_commands, List(String)); is(address, String); is(workspace, String)
		--: returns()
		commands[#commands + 1] = ("/dispatch hl.dsp.window.move({ workspace = %q, follow = false, window = \"address:%s\" })"):format(workspace,
			address)
		old_commands[#old_commands + 1] = ("/dispatch movetoworkspacesilent %s,address:%s"):format(workspace, address)
	end

	local function show_windows(windows_to_show, callback)
		--: is(windows_to_show, List(HiddenWindow)); is(callback, Function({ Boolean }, {}))
		--: returns()
		local commands, old_commands, moved_workspaces = {}, {}, {}
		--: is(commands, List(String)); is(old_commands, List(String)); is(moved_workspaces, Set(String))
		for _, hidden_window in ipairs(windows_to_show) do
			local workspace, screen_name = hidden_window.workspace, hidden_window.screen_name
			add_commands_to_move_to_workspace(commands, old_commands, hidden_window.address, workspace)
			-- Hyprland deletes a workspace without windows, and creates it again on the active monitor.
			if screen_name and not moved_workspaces[workspace] and not workspace:find("^special") then
				moved_workspaces[workspace] = true
				commands[#commands + 1] = ("/dispatch hl.dsp.workspace.move({ workspace = %q, monitor = %q })"):format(workspace, screen_name)
				old_commands[#old_commands + 1] = ("/dispatch moveworkspacetomonitor %s %s"):format(workspace, screen_name)
			end
		end
		local last_used_window = windows_to_show[#windows_to_show]
		run_command("showing windows", { "[[BATCH]]" .. table.concat(commands, ";"), "[[BATCH]]" .. table.concat(old_commands, ";") },
			function(has_succeeded)
				if not has_succeeded then return callback(false) end
				callback(true)
				-- Focus the window that was used last, unless Hyprland would switch workspaces for that.
				if not last_used_window or not last_used_window.was_visible then return end
				read_pointer_position(function(x, y)
					if x then focus_window(last_used_window.address, x, y) end
				end)
			end)
	end

	-- Raises an error if `clients` is invalid.
	local function list_windows_to_hide(clients, layout)
		--: is(clients, Json); is(layout, HyprlandLayout)
		--: returns(List(HiddenWindow))
		local windows_to_hide = {} --: is(windows_to_hide, List(HiddenWindow))
		for _, client in ipairs(values.expect_items(clients)) do
			local fields = values.expect_fields(client)
			local workspace_fields = values.expect_fields(fields.workspace)
			local workspace = parse_workspace_name(workspace_fields)
			if fields.pid == options.process_id and fields.mapped == true and workspace
				and values.expect_text(workspace_fields.name) ~= HIDDEN_WORKSPACE then
				windows_to_hide[#windows_to_hide + 1] = { address = values.expect_text(fields.address), workspace = workspace,
					screen_name = layout.screen_name_by_workspace[workspace], was_visible = layout.visible_workspaces[workspace] == true,
					recency = values.expect_number(fields.focusHistoryID) }
			end
		end
		table.sort(windows_to_hide, function(a, b) return a.recency > b.recency end)
		return windows_to_hide
	end

	local function hide_windows(callback)
		--: is(callback, Function({ Boolean }, {}))
		--: returns()
		read_layout(function(layout)
			if not layout then return callback(false) end
			read_json("clients", function(clients)
				--: is(clients, Optional(Json))
				if clients == nil then return callback(false) end
				local is_valid, windows_to_hide = pcall(function() return list_windows_to_hide(clients, layout) end)
				if not is_valid then return callback(false) end
				if #windows_to_hide == 0 then return callback(true) end
				local commands, old_commands = {}, {} --: is(commands, List(String)); is(old_commands, List(String))
				for _, window in ipairs(windows_to_hide) do
					add_commands_to_move_to_workspace(commands, old_commands, window.address, HIDDEN_WORKSPACE)
				end
				run_command("hiding windows", { "[[BATCH]]" .. table.concat(commands, ";"), "[[BATCH]]" .. table.concat(old_commands, ";") },
					function(has_succeeded)
						if has_succeeded then hidden_windows = windows_to_hide end
						callback(has_succeeded)
					end)
			end)
		end)
	end

	local function set_windows_hidden(is_hidden, callback)
		--: is(is_hidden, Boolean); is(callback, Function({ Boolean }, {}))
		--: returns()
		local windows_to_show = hidden_windows
		if is_hidden == (windows_to_show ~= nil) then return callback(true) end
		if not windows_to_show then return hide_windows(callback) end
		local function report_result_of_showing_windows(has_succeeded)
			--: is(has_succeeded, Boolean)
			--: returns()
			if has_succeeded then hidden_windows = nil end
			callback(has_succeeded)
		end
		-- All of them may have been shown one at a time.
		if #windows_to_show == 0 then return report_result_of_showing_windows(true) end
		show_windows(windows_to_show, report_result_of_showing_windows)
	end

	-- A window that is hidden comes back to its workspace first, and the other hidden ones stay hidden. Focusing it where it is would
	-- show all of them.
	local function switch_to_window(tag)
		--: is(tag, String)
		--: returns()
		find_window(tag, function(window)
			if not window then return end
			local windows_still_hidden = hidden_windows
			for index, hidden_window in ipairs(windows_still_hidden or {}) do
				if windows_still_hidden and hidden_window.address == window.address then
					table.remove(windows_still_hidden, index)
					return show_windows({ hidden_window }, function(has_succeeded)
						if has_succeeded then return give_keyboard_to_window(window.address) end
						windows_still_hidden[#windows_still_hidden + 1] = hidden_window
					end)
				end
			end
			give_keyboard_to_window(window.address)
		end)
	end

	local desktop_window_service = { subscribe_to_window_changes = options.subscribe_to_window_changes,
		set_windows_hidden = set_windows_hidden, read_pointer_position = read_pointer_position,
		has_press_relative_pointer_positions = false, has_popups_above_pinned_windows = false,
		animates_gap_changes = true, read_desktop_snapshot = function(callback)
			read_json_pair("clients", "monitors", function(clients, monitors)
				--: is(clients, Optional(Json)); is(monitors, Optional(Json))
				local is_valid, snapshot = pcall(function()
					return clients ~= nil and monitors ~= nil and parse_desktop_snapshot(clients, monitors) or nil
				end)
				snapshot = is_valid and snapshot or nil
				if not snapshot then log_once("where the windows are can't be read") end
				callback(snapshot)
			end)
		end, focus_window = function(tag, pointer_x, pointer_y)
			find_window(tag, function(window)
				if window then focus_window(window.address, pointer_x, pointer_y) end
			end)
		end }
	--: is(desktop_window_service, desktop_windows.DesktopWindowService)

	local function read_covered_work_areas(tag, callback)
		--: is(tag, String); is(callback, Function({ Optional(List(LogicalRect)) }, {}))
		--: returns()
		read_json_pair("clients", "monitors", function(clients, monitors)
			--: is(clients, Optional(Json)); is(monitors, Optional(Json))
			local is_valid, work_areas = pcall(function()
				local screens = {} --: is(screens, List(MonitorGeometry))
				for i, monitor in ipairs(values.expect_items(monitors)) do screens[i] = (parse_monitor(monitor)) end
				for _, client in ipairs(values.expect_items(clients)) do
					local window, fields = parse_window(client, tag), values.expect_fields(client)
					if window and window.is_floating and not is_fullscreen(fields) then
						return saved_positions.list_covered_work_areas(window, screens, nil)
					end
				end
				return nil
			end)
			if not is_valid then log_once("which monitors a window lies on can't be read") end
			callback(is_valid and work_areas and #work_areas > 0 and work_areas or nil)
		end)
	end

	local function create_window_controller(tag)
		--: is(tag, String)
		--: returns(HyprlandWindowController)
		-- initial_layout: From set_target_placement.
		-- on_initial_layout_read: Set if apply_target_placement was called before the layout was read.
		local target_placement, initial_layout, is_reading_layout, on_initial_layout_read = nil, nil, false, nil
		--: is(target_placement, Optional(WindowPlacement)); is(initial_layout, Optional(HyprlandLayout))
		--: is(on_initial_layout_read, Optional(Function({}, {})))
		-- Set from the first call of move_and_resize until end_resizing. The window has no animations during that time.
		local resizing_layout = nil --: is(resizing_layout, Optional(HyprlandLayout))
		return { move_and_resize = function(compute_rect, on_unsupported)
			local known_layout = resizing_layout
			if known_layout then return move_and_resize(tag, false, known_layout, compute_rect, on_unsupported) end
			read_layout(function(layout)
				if not layout then return on_unsupported() end
				resizing_layout = layout
				move_and_resize(tag, true, layout, compute_rect, on_unsupported)
			end)
		end, end_resizing = function()
			if not resizing_layout then return end
			resizing_layout = nil
			find_window(tag, function(window)
				if window then set_animated(window, true, do_nothing) end
			end)
		end, read_placement = function(callback)
			read_layout(function(layout)
				if layout then read_placement(tag, layout, callback) else callback(nil) end
			end)
		end, set_target_placement = function(placement)
			target_placement, is_reading_layout = placement, true
			read_layout(function(layout)
				initial_layout, is_reading_layout = layout, false
				local continue = on_initial_layout_read
				on_initial_layout_read = nil
				if continue then continue() end
			end)
		end, apply_target_placement = function(on_done, on_placed)
			local function apply()
				--: returns()
				local placement, layout = target_placement, initial_layout
				if placement and layout then apply_placement(tag, placement, layout, on_done, on_placed) else on_done() end
			end
			if is_reading_layout then on_initial_layout_read = apply else apply() end
		end, read_covered_work_areas = function(callback) read_covered_work_areas(tag, callback) end,
			switch_to_window = function() switch_to_window(tag) end,
			pass_pointer_through = function(x, y, accepts_pointer, on_done) return pass_pointer_through(tag, x, y, accepts_pointer, on_done) end,
			read_pointer_position = function(callback) read_pointer_position_in_window(tag, callback) end,
			follow_pointer = function() return follow_pointer(tag, nil) end, resize_with_pointer = function(edge, limits, on_tiled)
				return follow_pointer(tag, { edge = edge, limits = limits, on_tiled = on_tiled })
			end, set_aspect_ratio_lock = function(is_locked) set_aspect_ratio_lock(tag, is_locked) end,
			set_borderless = function(is_borderless) set_borderless(tag, is_borderless) end }
	end

	return { desktop_window_service = desktop_window_service, create_window_controller = create_window_controller }
end

return M
