-- input.key_and_button_press_source from the event devices (/dev/input/event*) with the chosen names. A device that appears, also again after it reconnects, is opened.
--
--   evdev_key_and_button_presses.create_evdev_key_and_button_press_source(dependencies) -> a KeyAndButtonPressSource
--   evdev_key_and_button_presses.find_input_event_file_names(input_device_list, device_names) -> such as { "event3" }
--
-- It only reads: a device isn't grabbed, so other programs get its events as before. The kernel is told to keep all events other than keys and buttons to itself (EVIOCSMASK), so that moving a mouse doesn't wake this process.
local libc = require("c.libc")
local memories = require("bind.memory")
local press_source = require("input.key_and_button_press_source")
local socket_event_loops = require("linux.socket_event_loop")
--: local watcher = require("linux.watcher")

--: local Descriptor = libc.Descriptor
--: local KeyOrButtonPress = press_source.KeyOrButtonPress

-- read_input_device_list(): the content of /proc/bus/input/devices. input_device_folder_path: /dev/input. watch_input_device_folder(on_change): calls it after files were added to that folder or changed their permissions.
-- chosen_input_device_names: as the "N: Name=" lines of that list have them.
--: EvdevPressDependencies = { c = libc.Library, memory = memories.Memory, socket_event_loop = socket_event_loops.SocketEventLoop, read_input_device_list = Function({}, { Optional(String) }), input_device_folder_path = String, watch_input_device_folder = Function({ Function({}, {}) }, { Optional(Function({}, {})), Optional(String) }), chosen_input_device_names = List(String), log_input_device_problem = Function({ String }, {}) }
--: is_data_type(EvdevPressDependencies)
--: extends(EvdevPressDependencies, watcher.WatcherDependencies)

-- struct input_event of linux/input.h on 64-bit: two longs of time, then __u16 type, __u16 code and __s32 value. Its value is 1 for a press, 0 for a release and 2 for a repeat.
local EVENT_BYTES, TYPE_OFFSET, CODE_OFFSET, VALUE_OFFSET, EVENTS_PER_READ = 24, 16, 18, 20, 64

local M = {}

function M.find_input_event_file_names(input_device_list, device_names)
	--: is(input_device_list, String); is(device_names, List(String))
	--: returns(List(String))
	local is_chosen_device_name, event_file_names = {}, {} --: is(is_chosen_device_name, Set(String)); is(event_file_names, List(String))
	for _, device_name in ipairs(device_names) do is_chosen_device_name[device_name] = true end
	for device_description in (input_device_list .. "\n\n"):gmatch("(.-)\n\n") do
		local device_name = ("\n" .. device_description):match("\nN: Name=\"([^\n]*)\"")
		local handlers = ("\n" .. device_description):match("\nH: Handlers=([^\n]*)")
		local event_file_name = handlers and (" " .. handlers):match(" (event%d+)")
		if device_name and event_file_name and is_chosen_device_name[device_name] then event_file_names[#event_file_names + 1] = event_file_name end
	end
	return event_file_names
end

function M.create_evdev_key_and_button_press_source(dependencies)
	--: is(dependencies, EvdevPressDependencies)
	--: returns(press_source.KeyAndButtonPressSource)
	local c, memory, socket_event_loop = dependencies.c, dependencies.memory, dependencies.socket_event_loop
	local key_press_listeners = {} --: is(key_press_listeners, List(Function({ KeyOrButtonPress }, {})))
	local open_device_descriptors = {} --: is(open_device_descriptors, Map(String, Descriptor))
	local stop_watching_folder = nil --: is(stop_watching_folder, Optional(Function({}, {})))
	local input_event_buffer = memory.Bytes(EVENT_BYTES * EVENTS_PER_READ)
	local FILTERED_EVENT_TYPES = { c.EV_REL, c.EV_ABS, c.EV_MSC, c.EV_SW, c.EV_LED, c.EV_SND }

	local function close_device(event_file_name)
		--: is(event_file_name, String)
		--: returns()
		local descriptor = open_device_descriptors[event_file_name]
		if not descriptor then return end
		open_device_descriptors[event_file_name] = nil
		socket_event_loop.watch_descriptor(descriptor, nil)
		c.close(descriptor)
	end

	local function read_unsigned_16_bits(offset)
		--: is(offset, Number)
		--: returns(Number)
		return input_event_buffer:get(offset) + 256 * input_event_buffer:get(offset + 1)
	end

	local function read_device(event_file_name)
		--: is(event_file_name, String)
		--: returns()
		local descriptor = open_device_descriptors[event_file_name]
		if not descriptor then return end
		local read_bytes, errno = c.read(descriptor, input_event_buffer)
		if not read_bytes and (errno == c.EAGAIN or errno == c.EINTR) then return end
		-- 0 or ENODEV: unplugged or disconnected.
		if not read_bytes or read_bytes == 0 then return close_device(event_file_name) end
		for event_start = 0, read_bytes - EVENT_BYTES, EVENT_BYTES do
			local value = input_event_buffer:get(event_start + VALUE_OFFSET)
			if read_unsigned_16_bits(event_start + TYPE_OFFSET) == c.EV_KEY and value < 2 then
				local press = { linux_input_code = read_unsigned_16_bits(event_start + CODE_OFFSET), is_pressed_down = value == 1 } --: is(press, KeyOrButtonPress)
				for _, listener in ipairs(key_press_listeners) do listener(press) end
			end
		end
		-- What was typed doesn't stay in memory longer than needed.
		input_event_buffer:fill(0, input_event_buffer:size(), 0)
	end

	local function open_new_devices()
		--: returns()
		local input_device_list = dependencies.read_input_device_list()
		if not input_device_list then return dependencies.log_input_device_problem("can't list the input devices") end
		for _, event_file_name in ipairs(M.find_input_event_file_names(input_device_list, dependencies.chosen_input_device_names)) do
			if not open_device_descriptors[event_file_name] then
				local descriptor, errno = c.open(dependencies.input_device_folder_path .. "/" .. event_file_name, c.O_RDONLY + c.O_CLOEXEC + c.O_NONBLOCK)
				if descriptor then
					for _, event_type in ipairs(FILTERED_EVENT_TYPES) do
						-- struct input_mask: the type, codes_size 0 and codes_ptr 0. This wants no code of that type.
						c.ioctl_EVIOCSMASK(descriptor, memory.view(string.char(event_type) .. ("\0"):rep(15)))
					end
					open_device_descriptors[event_file_name] = descriptor
					socket_event_loop.watch_descriptor(descriptor, function() read_device(event_file_name) end)
				else
					-- A device that was just added can't be opened before udev has set its group. The folder's next change tries again.
					dependencies.log_input_device_problem("can't open " .. event_file_name .. ": " .. (errno and c.strerror(errno) or "unknown error"))
				end
			end
		end
	end

	local function stop_reading_devices()
		--: returns()
		local stop_watching = stop_watching_folder
		stop_watching_folder = nil
		if stop_watching then stop_watching() end
		local event_file_names = {} --: is(event_file_names, List(String))
		for event_file_name in pairs(open_device_descriptors) do event_file_names[#event_file_names + 1] = event_file_name end
		for _, event_file_name in ipairs(event_file_names) do close_device(event_file_name) end
	end

	return { follow_key_and_button_presses = function(key_or_button_press_listener)
		key_press_listeners[#key_press_listeners + 1] = key_or_button_press_listener
		if #key_press_listeners == 1 then
			local stop_watching, error_message = dependencies.watch_input_device_folder(open_new_devices)
			stop_watching_folder = stop_watching
			if not stop_watching then dependencies.log_input_device_problem("devices that reconnect won't be noticed: " .. (error_message or "unknown error")) end
			open_new_devices()
		end
		return function()
			for index, listener in ipairs(key_press_listeners) do
				if listener == key_or_button_press_listener then
					table.remove(key_press_listeners, index)
					break
				end
			end
			if #key_press_listeners == 0 then stop_reading_devices() end
		end
	end }
end

return M
