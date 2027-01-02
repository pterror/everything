-- A Wayland compositor for the tests of window.window, which lua/pdog_tests/run.lua
-- hands them as support.compositor: it answers a socket object of
-- linux.socket_event_loop' shape within the process, on a clock of its own, and is as
-- strict about object ids as libwayland's server, and about popups as the text
-- of xdg-shell.
--
--   compositor.new(opts) -> comp; opts: { globals = { [interface] = version },
--     states (a list of xdg_toplevel states), width, height (0: the client's
--     choice), decoration (its mode, 1 client side, 2 server side),
--     fit_popup(popup) -> x, y: where a popup is placed; nil: at 0, 0,
--     on_request(interface, id, opcode, payload): called with each request, after what it makes exists }
--   comp:open(opts) -> window: a window.window on it; opts: { width, height,
--     touch, window_role, and any of the window's read_keymap, load_cursor_image,
--     create_input_method, can_read_toplevel_tags, keyboard_focus_mode_watch and
--     should_request_close_on_press_outside_window }
--   comp:connect_without_window() -> a wayland.connection to it
--   comp:add_server_object(id, interface), comp:has_unreceived_events(), comp:is_connection_closed()
--   comp.requests: { { interface, id, opcode, payload } }, all it got
--   comp:find(interface, opcode) -> the last such request, or nil
--   comp:id(interface) -> the newest object of interface; comp.surface: the
--     window's wl_surface
--   comp:event(id, opcode, payload, fds)
--   A layer surface is configured, with the size that the window asked for, when it is committed first.
--   comp:click_left_pointer_button(): presses and releases it, each with its frame
--   compositor.encode_wayland_fixed_point_number(number) -> it as wl_fixed in a payload
--   comp:frame(): answers the frame callbacks of what was committed
--   comp:release(): lets go of all the buffers it holds but the last of the window and of each popup
--   comp:shown() -> the pixels of the buffer committed last, bind.memory's
--   comp.popups: { { id (its xdg_popup), xdg_surface, surface, parent (an
--     xdg_surface), placed (what its positioner was told, by opcode), serial (of its
--     grab), commits, shown (as shown(), of its last buffer) } }, those there are
--   comp:place(popup, x, y, w, h): configures it, as it is once it commits first
--     at 0, 0 with the size that it wants
--   comp.now: the clock (ms), moved on by waits that time out
--   comp.waiting: called when the window waits with nothing to read; it may
--     return true to have served another connection meanwhile
local list = require("draw.display_list")
local connections = require("wayland.connection")
local window = require("wayland.window")
local wire = require("wayland.wire_format")
local support = ...

local u32, read_u32, read_i32, read_string = wire.u32, wire.read_u32, wire.read_i32, wire.read_string

local M = {}
local Compositor = {}
function M.encode_wayland_fixed_point_number(number) return u32(math.floor(number * 256)) end
function Compositor:click_left_pointer_button()
	for is_down = 1, 0, -1 do
		-- wl_pointer.button with a made-up serial and time; 0x110: BTN_LEFT
		self:event(self:id("wl_pointer"), 3, u32(42) .. u32(0) .. u32(0x110) .. u32(is_down))
		self:event(self:id("wl_pointer"), 5, "")
	end
end
Compositor.__index = Compositor

-- The objects a request makes: [interface][opcode] = { interface made, the
-- byte offset of its id }.
local MAKES = {
	wl_display = { [0] = { "wl_callback", 0 }, { "wl_registry", 0 } },
	wl_compositor = { [0] = { "wl_surface", 0 }, { "wl_region", 0 } },
	wl_shm = { [0] = { "wl_shm_pool", 0 } },
	wl_shm_pool = { [0] = { "wl_buffer", 0 } },
	wl_surface = { [3] = { "wl_callback", 0 } },
	wl_seat = { [0] = { "wl_pointer", 0 }, { "wl_keyboard", 0 }, { "wl_touch", 0 } },
	xdg_wm_base = { { "xdg_positioner", 0 }, { "xdg_surface", 0 } },
	xdg_surface = { { "xdg_toplevel", 0 }, { "xdg_popup", 0 } },
	zxdg_decoration_manager_v1 = { { "zxdg_toplevel_decoration_v1", 0 } },
	wp_fractional_scale_manager_v1 = { { "wp_fractional_scale_v1", 0 } },
	wp_viewporter = { { "wp_viewport", 0 } },
	wl_data_device_manager = { [0] = { "wl_data_source", 0 }, { "wl_data_device", 0 } },
	zwp_text_input_manager_v3 = { { "zwp_text_input_v3", 0 } },
	zwlr_layer_shell_v1 = { [0] = { "zwlr_layer_surface_v1", 0 } },
	hyprland_focus_grab_manager_v1 = { [0] = { "hyprland_focus_grab_v1", 0 } },
	zcosmic_toplevel_info_v1 = { { "zcosmic_toplevel_handle_v1", 0 } },
}
local DESTROYS = {
	wl_shm_pool = 1, wl_buffer = 0, wl_pointer = 1, wl_keyboard = 0, wl_output = 0, wl_data_source = 1, wl_data_offer = 2,
	wl_surface = 0, wl_region = 0, wl_touch = 0, xdg_positioner = 0, xdg_surface = 0, xdg_popup = 0, wp_fractional_scale_v1 = 0, wp_viewport = 0, zwlr_layer_surface_v1 = 7, hyprland_focus_grab_v1 = 3,
}

local GLOBALS = { wl_compositor = 6, wl_shm = 1, xdg_wm_base = 2 }

function M.new(opts)
	local self = setmetatable({ opts = opts or {}, requests = {}, objects = { "wl_display" }, last_id = 1, freed = {},
		out = {}, input = "", now = 0, held = {}, fds = {}, pixels = {}, callbacks = {}, placed = {}, on = {}, popups = {}, size = {}, serials = 0, globals = {}, names = 0,
		layer_surface_ids_by_unconfigured_surface_id = {} }, Compositor)
	for interface, version in pairs(self.opts.globals or {}) do self:add_global(interface, version) end
	for interface, version in pairs(GLOBALS) do
		if not (self.opts.globals or {})[interface] then self:add_global(interface, version) end
	end
	return self
end

function Compositor:event(id, opcode, payload, fds)
	payload = payload or ""
	self.out[#self.out + 1] = { u32(id) .. u32((8 + #payload) * 65536 + opcode) .. payload, fds or {} }
end

local function announce(self, g)
	self:event(self.registry, 0, u32(g.name) .. wire.string(g.interface) .. u32(g.version))
end

function Compositor:add_global(interface, version)
	self.names = self.names + 1
	local g = { name = self.names, interface = interface, version = version }
	self.globals[#self.globals + 1] = g
	if self.registry then announce(self, g) end
	return g.name
end

function Compositor:remove_global(name) self:event(self.registry, 1, u32(name)) end

function Compositor:make(id, interface)
	if self.freed[id] then
		self.freed[id] = nil
	else
		self.last_id = self.last_id + 1
		assert(id == self.last_id, "object id " .. id .. ", not " .. self.last_id .. ", for a " .. interface)
	end
	self.objects[id] = interface
	if interface == "wl_surface" then self.surface = self.surface or id end
end

function Compositor:destroy(id)
	self.objects[id] = nil
	self.freed[id] = true
	for i = #self.held, 1, -1 do
		if self.held[i] == id then table.remove(self.held, i) end
	end
	for _, popup in ipairs(self.popups) do
		for i = #popup.held_popup_buffer_ids, 1, -1 do
			if popup.held_popup_buffer_ids[i] == id then table.remove(popup.held_popup_buffer_ids, i) end
		end
	end
	self:event(1, 1, u32(id)) -- delete_id
end

function Compositor:configure(w, h, states)
	local s = {}
	for i, v in ipairs(states or self.opts.states or {}) do s[i] = u32(v) end
	s = table.concat(s)
	self:event(self:id("xdg_toplevel"), 0, u32(w) .. u32(h) .. u32(#s) .. s)
	self:event(self:id("xdg_surface"), 0, u32(1))
end

function Compositor:place(popup, x, y, w, h)
	self:event(popup.id, 0, u32(x) .. u32(y) .. u32(w) .. u32(h))
	self.serials = self.serials + 1
	popup.sent = 1000 + self.serials
	self:event(popup.xdg_surface, 0, u32(popup.sent))
end

local function place_as_asked(self, popup)
	local x, y = 0, 0
	if self.opts.fit_popup then x, y = self.opts.fit_popup(popup) end
	self:place(popup, x, y, read_i32(popup.placed[1], 0), read_i32(popup.placed[1], 4))
end

-- The positioner's rules, checked against the size of what it is for.
local function placed(self, positioner, parent)
	local p = assert(self.placed[positioner], "a positioner")
	local size, rect = assert(p[1], "set_size"), assert(p[2], "set_anchor_rect")
	assert(read_i32(size, 0) > 0 and read_i32(size, 4) > 0, "a popup has a size")
	local x, y, w, h = read_i32(rect, 0), read_i32(rect, 4), read_i32(rect, 8), read_i32(rect, 12)
	local around = assert(self.size[parent], "the parent is mapped")
	assert(w > 0 and h > 0 and x >= 0 and y >= 0 and x + w <= around[1] and y + h <= around[2],
		("the rectangle %d, %d, %d, %d is inside the parent"):format(x, y, w, h))
	return p
end

function Compositor:popup_request(interface, id, opcode, payload)
	if interface == "xdg_positioner" and opcode > 0 then
		self.placed[id] = self.placed[id] or {}
		self.placed[id][opcode] = payload
	elseif interface == "xdg_wm_base" and opcode == 2 then
		self.on[read_u32(payload, 0)] = read_u32(payload, 4)
	elseif interface == "xdg_surface" and opcode == 2 then
		local parent = read_u32(payload, 4)
		self.popups[#self.popups + 1] = { id = read_u32(payload, 0), xdg_surface = id, surface = self.on[id], parent = parent,
			placed = placed(self, read_u32(payload, 8), parent), commits = 0, held_popup_buffer_ids = {} }
	end
	for i, p in ipairs(self.popups) do
		if id == p.id and opcode == 1 then
			assert(p.commits == 0, "a grab comes before the popup is mapped")
			local top
			for _, other in ipairs(self.popups) do
				if other.serial then top = other.xdg_surface end
			end
			assert(not top or top == p.parent, "a grab belongs to the newest one")
			for _, other in ipairs(self.popups) do
				assert(other.xdg_surface ~= p.parent or other.serial, "the parent of a grab has a grab")
			end
			p.serial = read_u32(payload, 4)
		elseif id == p.id and opcode == 2 then
			assert(p.shown, "only what is mapped is moved")
			p.placed = placed(self, read_u32(payload, 0), p.parent)
			self:event(id, 2, payload:sub(5, 8))
			place_as_asked(self, p)
		elseif id == p.id and opcode == 0 then
			for _, other in ipairs(self.popups) do assert(other.parent ~= p.xdg_surface, "a popup goes after those in it") end
			table.remove(self.popups, i)
			return
		elseif id == p.xdg_surface and opcode == 0 then
			error("the role goes before the xdg_surface")
		elseif id == p.xdg_surface and opcode == 4 then
			local serial = read_u32(payload, 0)
			assert(p.sent and serial <= p.sent and serial > (p.acked or 0), "configures are acknowledged in their order, and once")
			p.acked = serial
		elseif id == p.surface then
			assert(opcode ~= 0, "the role goes before the surface")
			if opcode == 1 then
				assert(p.acked, "no buffer before the first configure")
				p.attached = read_u32(payload, 0)
			elseif opcode == 3 then
				self.callbacks[#self.callbacks + 1] = read_u32(payload, 0)
			elseif opcode == 6 then
				p.commits = p.commits + 1
				if p.commits == 1 then place_as_asked(self, p) end
				if p.attached then
					p.held_popup_buffer_ids[#p.held_popup_buffer_ids + 1] = p.attached
					p.shown, p.attached = self.pixels[p.attached], nil
					self.size[p.xdg_surface] = { read_i32(p.placed[1], 0), read_i32(p.placed[1], 4) }
				end
			end
		end
	end
end

function Compositor:request(id, opcode, payload)
	local interface = assert(self.objects[id], "a request on no object " .. id)
	self.requests[#self.requests + 1] = { interface = interface, id = id, opcode = opcode, payload = payload }
	local makes = (MAKES[interface] or {})[opcode]
	if makes then
		local made = read_u32(payload, makes[2])
		self:make(made, makes[1])
		-- A pool's descriptor is its memory here, and a buffer has the pool's.
		if interface == "wl_shm" then self.pixels[made] = table.remove(self.fds, 1) end
		if interface == "wl_shm_pool" then self.pixels[made] = self.pixels[id] end
	end
	self:popup_request(interface, id, opcode, payload)
	if self.opts.on_request then self.opts.on_request(interface, id, opcode, payload) end
	if interface == "wl_display" and opcode == 0 then
		local callback = read_u32(payload, 0)
		self:event(callback, 0, u32(0))
		self:destroy(callback)
	elseif interface == "wl_display" then
		self.registry = read_u32(payload, 0)
		for _, g in ipairs(self.globals) do announce(self, g) end
	elseif interface == "wl_registry" then
		local bound, o = read_string(payload, 4)
		self:make(read_u32(payload, o + 4), bound)
	elseif interface == "zxdg_toplevel_decoration_v1" and opcode == 1 then
		self:event(id, 0, u32(self.opts.decoration or 2))
	elseif interface == "zwlr_layer_shell_v1" and opcode == 0 then
		self.layer_surface_ids_by_unconfigured_surface_id[read_u32(payload, 4)] = read_u32(payload, 0)
	elseif opcode == 6 and self.layer_surface_ids_by_unconfigured_surface_id[id] then
		self:event(self.layer_surface_ids_by_unconfigured_surface_id[id], 0, u32(1) .. u32(self.logical[1]) .. u32(self.logical[2])) -- configure
		self.layer_surface_ids_by_unconfigured_surface_id[id] = nil
	elseif id == self.surface then
		if opcode == 1 then
			self.attached = read_u32(payload, 0)
		elseif opcode == 3 then
			self.callbacks[#self.callbacks + 1] = read_u32(payload, 0)
		elseif opcode == 6 then
			if not self.configured then
				self.configured = true
				self:configure(self.opts.width or 0, self.opts.height or 0)
			elseif self.attached then
				self.held[#self.held + 1] = self.attached
				for xdg_surface, surface in pairs(self.on) do
					if surface == id then self.size[xdg_surface] = self.logical end
				end
				self.attached = nil
			end
		end
	end
	if DESTROYS[interface] == opcode then self:destroy(id) end
end

function Compositor:frame()
	for _, id in ipairs(self.callbacks) do
		self:event(id, 0, u32(0))
		self:destroy(id)
	end
	self.callbacks = {}
end

function Compositor:release()
	while #self.held > 1 do
		self:event(table.remove(self.held, 1), 0)
	end
	for _, popup in ipairs(self.popups) do
		while #popup.held_popup_buffer_ids > 1 do self:event(table.remove(popup.held_popup_buffer_ids, 1), 0) end
	end
end

function Compositor:shown() return self.pixels[self.held[#self.held]] end

function Compositor:find(interface, opcode)
	for i = #self.requests, 1, -1 do
		local r = self.requests[i]
		if r.interface == interface and r.opcode == opcode then return r end
	end
end

function Compositor:id(interface)
	local found
	for id, i in pairs(self.objects) do
		if i == interface and (not found or id > found) then found = id end
	end
	return assert(found, "no " .. interface)
end

local function socket(self)
	return {
		fd = -1,
		send = function(_, data, fds)
			self.input = self.input .. data
			for _, fd in ipairs(fds or {}) do self.fds[#self.fds + 1] = fd end
			while #self.input >= 8 do
				local word = read_u32(self.input, 4)
				local size = math.floor(word / 65536)
				if #self.input < size then break end
				local id, payload = read_u32(self.input, 0), self.input:sub(9, size)
				self.input = self.input:sub(size + 1)
				self:request(id, word % 65536, payload)
			end
			return true
		end,
		receive = function(_, _, timeout)
			local served = false
			if #self.out == 0 and timeout ~= 0 then
				served = self.waiting and self.waiting(timeout) or false
				if #self.out == 0 and not served then
					assert(timeout > 0, "the window waits for something that never comes")
					self.now = self.now + timeout
				end
			end
			local e = table.remove(self.out, 1)
			return { data = e and e[1] or "", received_descriptors = e and e[2] or {}, has_served_others = served }
		end,
		close = function() self.closed = true end,
	}
end

-- A new connection to it, without a window.
function Compositor:connect_without_window() return connections(socket(self), function() end) end
-- An object that this side makes, whose id is from 0xff000000 on.
function Compositor:add_server_object(id, interface) self.objects[id] = interface end
function Compositor:has_unreceived_events() return #self.out > 0 end
function Compositor:is_connection_closed() return self.closed or false end

function Compositor:open(opts)
	opts = opts or {}
	self.logical = { opts.width or 100, opts.height or 80 }
	return assert(window.open_window({
		app_id = "org.example.Test", connection = connections(socket(self), function() end), memory = support.memory, now_ms = function() return self.now end,
		log = function(message) error(message) end, glyph_images = support.glyphs(), pixel_row_blender = support.pixel_row_blender,
		descriptors = {
			create_shared_memory = function(_, size)
				local pixels = support.memory.UInt32s(size / 4)
				local bytes = pixels:bytes()
				return { fd = pixels, size = size, free = function() end, map_pixels = function() return pixels end, write = function(_, at, source, from, count)
					bytes:copy(at, source, from, count)
					return true
				end }
			end,
			read_file_and_close = function(fd) return fd end,
			close = function() end,
		},
		read_keymap = opts.read_keymap, load_cursor_image = opts.load_cursor_image or function() end, create_input_method = opts.create_input_method,
		can_read_toplevel_tags = opts.can_read_toplevel_tags,
		keyboard_focus_mode_watch = opts.keyboard_focus_mode_watch,
	}, { title = "Test", width = opts.width or 100,
		height = opts.height or 80, min_width = 50, min_height = 40, should_report_touch_events = opts.touch,
		should_request_close_on_press_outside_window = opts.should_request_close_on_press_outside_window }, opts.window_role))
end

-- Draws and presents a frame of win, which must be ready for one.
function M.draw(win)
	assert(win:can_draw_frame(), "a frame can be drawn")
	win:present_frame(list.new(), { { 0, 0, win.device_width, win.device_height } })
end

-- The first event of type among events, or nil.
function M.pick(events, type_)
	for _, e in ipairs(events) do
		if e.discriminator == type_ then return e end
	end
end

return M
