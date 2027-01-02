-- Takes screenshots on an X server. Every program may do that there.
local desktop_states = require("x11.desktop_state")
local memories = require("bind.memory")
local pixel_images = require("draw.pixel_image")
local results = require("results")
local screen_capture = require("screens.screen_capture")
local server_connections = require("x11.server_connection")
local wire = require("x11.wire_format")

local u16, u32, read_u16, read_u32, read_i16 = wire.u16, wire.u32, wire.read_u16, wire.read_u32, wire.read_i16
local OPCODES = server_connections.OPCODES

--: local X11ServerConnection = server_connections.X11ServerConnection

local M = {}

local Z_PIXMAP, ALL_PLANES, XFIXES_GET_CURSOR_IMAGE = 2, 0xffffffff, 4

-- Draws the pointer image, premultiplied ARGB, over the picture of a monitor.
local function draw_pointer(image, monitor_x, monitor_y, cursor_reply)
	--: is(image, pixel_images.PixelImage); is(monitor_x, Number); is(monitor_y, Number); is(cursor_reply, String)
	--: returns()
	local cursor_width, cursor_height = read_u16(cursor_reply, 12), read_u16(cursor_reply, 14)
	local left = read_i16(cursor_reply, 8) - read_u16(cursor_reply, 16) - monitor_x
	local top = read_i16(cursor_reply, 10) - read_u16(cursor_reply, 18) - monitor_y
	for y = math.max(0, -top), math.min(cursor_height, image.height - top) - 1 do
		for x = math.max(0, -left), math.min(cursor_width, image.width - left) - 1 do
			local cursor_offset, pixel_index = 32 + (y * cursor_width + x) * 4, (top + y) * image.width + left + x
			local transparency, below = 1 - wire.read_u8(cursor_reply, cursor_offset + 3) / 255, image.pixels:get(pixel_index)
			local blue = wire.read_u8(cursor_reply, cursor_offset) + below % 256 * transparency
			local green = wire.read_u8(cursor_reply, cursor_offset + 1) + math.floor(below / 256) % 256 * transparency
			local red = wire.read_u8(cursor_reply, cursor_offset + 2) + math.floor(below / 65536) % 256 * transparency
			image.pixels:set(pixel_index, 0xff000000 + math.min(255, math.floor(red + 0.5)) * 65536
				+ math.min(255, math.floor(green + 0.5)) * 256 + math.min(255, math.floor(blue + 0.5)))
		end
	end
end

-- Calls back with a picture of each monitor, or with nil and an error message, and closes the connection.
-- Returns a function that cancels this. callback isn't called after that.
local function capture_monitors(connection, memory, includes_pointer, callback)
	--: is(connection, X11ServerConnection); is(memory, memories.Memory); is(includes_pointer, Boolean)
	--: is(callback, Function({ Optional(List(screen_capture.ScreenImage)), Optional(String) }, {}))
	--: returns(Function({}, {}))
	local desktop_state = desktop_states.create_desktop_state(connection, function() end)
	local scale, xfixes_opcode, screen_images = desktop_state.display_scale, connection:get_extension_opcode("XFIXES"), {}
	--: is(screen_images, List(screen_capture.ScreenImage))
	local cursor_reply, error_message, is_finished = nil, nil, false --: is(cursor_reply, Optional(String)); is(error_message, Optional(String))
	if includes_pointer then
		connection:request_reply(xfixes_opcode, XFIXES_GET_CURSOR_IMAGE, "", function(reply) cursor_reply = reply end)
	end
	for _, monitor in ipairs(desktop_state.connected_monitors) do
		local rect = monitor.monitor_rect
		connection:request_reply(OPCODES.get_image, Z_PIXMAP, u32(connection.root_window) .. u16(rect.x) .. u16(rect.y) .. u16(rect.width)
			.. u16(rect.height) .. u32(ALL_PLANES), function(reply)
				if not reply or #reply < 32 + rect.width * rect.height * 4 then
					error_message = connection.disconnect_reason or "the X server can't provide the screen's pixels"
					return
				end
				local pixels = memory.UInt32s(rect.width * rect.height)
				for index = 0, rect.width * rect.height - 1 do
					pixels:set(index, 0xff000000 + read_u32(reply, 32 + index * 4) % 0x1000000)
				end
				local image = { pixels = pixels, width = rect.width, height = rect.height } --: is(image, pixel_images.PixelImage)
				if cursor_reply then draw_pointer(image, rect.x, rect.y, cursor_reply) end
				local logical_rect = { x = rect.x / scale, y = rect.y / scale, width = rect.width / scale, height = rect.height / scale }
				--: is(logical_rect, screen_capture.ScreenRectangle)
				screen_images[#screen_images + 1] = { image = image, screen_name = monitor.connector_name, logical_rectangle = logical_rect }
			end)
	end
	connection:call_after_sync(function()
		if is_finished then return end
		is_finished = true
		if error_message then return callback(nil, error_message) end
		callback(screen_images, nil)
	end)
	connection:keep_open_while(function() return not is_finished end)
	return function() is_finished = true end
end

-- Takes a picture of each monitor without the pointer. Calls callback with them by the monitor's name, or with nil and an error message.
-- connection: A new one, served by the event loop.
function M.capture_screens(connection, memory, callback)
	--: is(connection, X11ServerConnection); is(memory, memories.Memory)
	--: is(callback, Function({ Optional(Map(String, pixel_images.PixelImage)), Optional(String) }, {}))
	--: returns()
	capture_monitors(connection, memory, false, function(screen_images, error_message)
		if not screen_images then return callback(nil, error_message) end
		local image_by_monitor_name = {} --: is(image_by_monitor_name, Map(String, pixel_images.PixelImage))
		for _, screen_image in ipairs(screen_images) do image_by_monitor_name[screen_image.screen_name or ""] = screen_image.image end
		callback(image_by_monitor_name, nil)
	end)
end

-- connect: Returns a new connection that the event loop serves, or nil and an error message.
function M.create_screen_capturer(connect, memory)
	--: is(connect, Function({}, { Optional(X11ServerConnection), Optional(String) })); is(memory, memories.Memory)
	--: returns(screen_capture.ScreenCapturer)
	local function get_capabilities(callback)
		--: is(callback, Function({ screen_capture.CaptureCapabilities }, {}))
		--: returns()
		callback({ screen_capture_prompt = "never", can_include_pointer = true })
	end
	local function capture(request, callback)
		--: is(request, screen_capture.CaptureRequest)
		--: is(callback, Function({ Optional(screen_capture.ScreenCapture), Optional(String) }, {}))
		--: returns(results.Operation)
		local finished_operation = { cancel = function() end } --: is(finished_operation, results.Operation)
		if request.capture_source ~= "screens" then
			callback(nil, "only all screens together can be captured here")
			return finished_operation
		end
		local connection, connect_error = connect()
		if not connection then
			callback(nil, connect_error or "there is no connection to the X server")
			return finished_operation
		end
		return { cancel = capture_monitors(connection, memory, request.includes_pointer, function(screen_images, error_message)
			if not screen_images then return callback(nil, error_message or "the screen can't be read") end
			callback({ screen_images = screen_images }, nil)
		end) }
	end
	return { get_capabilities = get_capabilities, capture = capture }
end

return M
