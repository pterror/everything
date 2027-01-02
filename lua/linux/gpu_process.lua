-- Starts and controls the process that uses the graphics card (gpu/gpu_process_start.lua), which draws all windows of the program. While
-- there is none, because it isn't ready yet or the driver has crashed, the CPU draws, so nobody waits.
local drivers = require("gpu.drivers")
local gpu_image_sharing = require("linux.gpu_image_sharing")
local gpu_list = require("gpu.gpu_list")
local gpu_painter = require("draw.gpu_painter")
--: local vector_operation_interface = require("vector_operations.vector_operation_interface")
--: local premultiplied_source_over_blending = require("draw.premultiplied_source_over_blending")
local libc = require("c.libc")
local libraries = require("library_process.libraries")
local linux_files = require("linux.files")
local luajit_processes = require("linux.luajit_processes")
local memories = require("bind.memory")
local protocol = require("library_process.protocol")
local shared_gpu_images = require("draw.shared_gpu_image")
local socket_event_loops = require("linux.socket_event_loop")
local triangle_pipeline = require("gpu.triangle_pipeline")

--: local Value = protocol.Value
--: CommandsCallback = Function({ Boolean }, {})
-- A memory file with drawing commands. Reused after the process has read them.
--: CommandFile = { fd = libc.Descriptor, size = Number }
-- read_shared_images: With a reference to each, which is removed when the process has run the commands.
--: SubmittedCommands = { callback = CommandsCallback, command_file = CommandFile, read_shared_images = List(shared_gpu_images.SharedGpuImage) }
--: local ExportedImage = gpu_image_sharing.ExportedImage
--: local FormatModifier = gpu_image_sharing.FormatModifier
--: local ImageExportedCallback = gpu_image_sharing.ImageExportedCallback
--: local ImageImportedCallback = gpu_image_sharing.ImageImportedCallback
-- Creates drawing commands in place of draw.gpu_painter, in a GpuProcess that doesn't draw windows.
--: CommandWriter = { finish = Method({}, { List(memories.Bytes) }) }
-- get_shader_cache_path: Returns the folder for shaders that the driver has compiled, or nil to not store them.
-- on_unusable(error_message, has_drawn): Called when the selected graphics card can't be used. The CPU draws until another one is selected.
--   has_drawn: Whether it has drawn anything since it was selected.
-- create_command_writer: If set, submit_commands sends the commands of the writer that it returned, and none of get_painter's. Called for
--   each new process with the costs of drawing on it.
-- first_start_delay_ms: The time from the first call of get_painter until the process starts. nil: none.
--: GpuProcessOptions = {
--:   c = libc.Library,
--:   memory = memories.Memory,
--:   architecture = String,
--:   root = String,
--:   socket_event_loop = socket_event_loops.SocketEventLoop,
--:   now_ms = Function({}, { Number }),
--:   log = Function({ String }, {}),
--:   files = linux_files.M,
--:   getenv = Function({ String }, { Optional(String) }),
--:   get_shader_cache_path = Function({}, { Optional(String) }),
--:   on_unusable = Function({ String, Boolean }, {}),
--:   create_command_writer = Optional(Function({ triangle_pipeline.Costs }, { CommandWriter })),
--:   first_start_delay_ms = Optional(Number),
--:   blend_premultiplied_pixels_source_over = vector_operation_interface.PixelRowOperationFunction,
--: }
--: extends(GpuProcessOptions, premultiplied_source_over_blending.PremultipliedSourceOverBlendingHolder)
--: is_data_type(GpuProcessOptions)
--: extends(GpuProcessOptions, luajit_processes.LuajitProcessDependencies)

local READ_BYTES = 65536
-- Longer than the time after which the process itself gives up.
local COMMANDS_TIMEOUT_MS = 6000
-- After a crash, the process is started again when something is drawn after this time, which grows fourfold with each crash.
local FIRST_RESTART_DELAY_MS, MAX_ATTEMPTS = 1000, 5
-- Earlier crashes don't count anymore after the process has run this long.
local STABLE_AFTER_MS = 600000
-- Command files above this size are shrunk when they are reused for much smaller commands.
local MAX_KEPT_FILE_BYTES = 2 ^ 20

local M = {}

local GpuProcess = {}
GpuProcess.__index = GpuProcess

local function string_list_value(strings)
	--: is(strings, List(String))
	--: returns(Value)
	local items = {}
	--: is(items, List(Value))
	for index, text in ipairs(strings) do items[index] = text end
	return { discriminator = "items", items = items }
end

-- Returns what the driver may access besides libraries: the graphics card and the files that identify it.
function GpuProcess:create_sandbox_limits(driver, shader_cache_path)
	--: is(driver, String)
	--: is(shader_cache_path, Optional(String))
	--: returns(Value)
	local options, permissions = self.options, libraries.no_permissions()
	local files = options.files
	for _, path in ipairs({ options.root .. "/data/c/kept", "/sys", "/proc", "/etc", "/run/opengl-driver" }) do
		if files.find_file_type(path) then permissions.read[#permissions.read + 1] = path end
	end
	local gpu = self.gpu
	local device_paths = { "/dev/udmabuf" }
	--: is(device_paths, List(String))
	if gpu then
		-- Drivers list this folder, but can only use the selected graphics card.
		if files.find_file_type("/dev/dri") then permissions.read[#permissions.read + 1] = "/dev/dri" end
		for _, path in ipairs(gpu.paths) do device_paths[#device_paths + 1] = path end
		if gpu.driver == "nvidia" then
			for _, entry in ipairs(files.list_directory("/dev") or {}) do
				if entry.name:find("^nvidia") then device_paths[#device_paths + 1] = "/dev/" .. entry.name end
			end
		end
	end
	for _, path in ipairs(device_paths) do
		if files.find_file_type(path) then permissions.write[#permissions.write + 1] = path end
	end
	if shader_cache_path then permissions.write[#permissions.write + 1] = shader_cache_path end
	return libraries.limits(options.c, options.architecture, options.root, permissions, driver)
end

-- Finds the selected graphics card and its drivers. Returns an error message if there is none.
function GpuProcess:find_gpu()
	--: returns(Optional(String))
	local all_drivers, selected_gpu = self.driver_finder.list(), self.selected_gpu
	self.driver_index, self.driver_errors = 1, {}
	if selected_gpu == "software" then
		self.gpu, self.driver_paths = nil, all_drivers
		return nil
	end
	local gpu = gpu_list.pick(gpu_list.list({ list_directory = self.options.files.list_directory, read_file = self.options.files.read_file }), selected_gpu, self.compositor_major, self.compositor_minor)
	self.gpu, self.driver_paths = gpu, gpu and gpu_list.drivers(gpu, all_drivers) or {}
	if not gpu then return selected_gpu == "auto" and "No GPU found" or "GPU " .. selected_gpu .. " not found" end
	if not self.driver_paths[1] then return "No Vulkan driver found for GPU " .. (gpu.id ~= "" and gpu.id or gpu.driver) end
	return nil
end

-- From now on, the CPU draws.
function GpuProcess:give_up(error_message)
	--: is(error_message, String)
	--: returns()
	self.restart_at_ms = math.huge
	self.options.on_unusable(error_message .. ". Using the CPU instead.", self.has_drawn)
end

-- Returns an error message if it fails.
function GpuProcess:start()
	--: returns(Optional(String))
	local options, driver = self.options, self.driver_paths[self.driver_index]
	local c = options.c
	if not driver then return "no Vulkan driver found" end
	local starter, starter_error = self.driver_finder.starter(driver)
	if not starter then return starter_error end
	if starter.libc ~= "glibc" then return driver .. " is built for another C library" end
	local our_descriptor, process_descriptor, errno = c.socketpair(c.AF_UNIX, c.SOCK_STREAM + c.SOCK_CLOEXEC, 0)
	if not our_descriptor or not process_descriptor then return "cannot make sockets: " .. (errno and c.strerror(errno) or "") end
	local process_id, error_message = self.started_processes.start_luajit({ options.root .. "/lua/gpu/gpu_process_start.lua", options.root, ("%d"):format(c.getpid()) }, nil, process_descriptor, starter.loader)
	c.close(process_descriptor)
	if not process_id then
		c.close(our_descriptor)
		return error_message
	end
	self.process_id, self.connection, self.decode = process_id, options.socket_event_loop.socket_from_descriptor(our_descriptor), protocol.reader()
	options.socket_event_loop.watch_descriptor(our_descriptor, self.on_readable)
	local shader_cache_path = options.get_shader_cache_path()
	local environment = { HOME = options.getenv("HOME") or "/" }
	--: is(environment, Map(String, Value))
	-- Variables of Mesa (docs.mesa3d.org/envvars.html) and NVIDIA.
	if shader_cache_path then
		environment.MESA_SHADER_CACHE_DIR, environment.__GL_SHADER_DISK_CACHE_PATH = shader_cache_path, shader_cache_path
	else
		environment.MESA_SHADER_CACHE_DISABLE, environment.__GL_SHADER_DISK_CACHE = "true", "0"
	end
	local thread_count = options.getenv("LP_NUM_THREADS")
	if thread_count then environment.LP_NUM_THREADS = thread_count end
	local node_values, gpu = {}, self.gpu
	--: is(node_values, List(Value))
	for index, node in ipairs(gpu and gpu.nodes or {}) do node_values[index] = { discriminator = "items", items = { node[1] or 0, node[2] or 0 } } end
	local settings = { nodes = { discriminator = "items", items = node_values }, driver = driver, is_software = gpu == nil, draws_solid = options.create_command_writer ~= nil, environment = { discriminator = "fields", fields = environment }, limits = self:create_sandbox_limits(driver, shader_cache_path) }
	--: is(settings, Map(String, Value))
	self:send_message("start", 0, { { discriminator = "fields", fields = settings } }, nil)
	return nil
end

function GpuProcess:send_message(word, id, values, descriptors)
	--: is(word, String); is(id, Number); is(values, List(Value)); is(descriptors, Optional(List(libc.Descriptor)))
	--: returns()
	local connection = self.connection
	if not connection then return end
	-- If the process has ended, this is noticed when its response is read.
	connection:send(protocol.write({ word = word, id = id, name = "", values = values }), descriptors)
end

-- Kills the process and answers all open requests. error_message: "" if nothing failed. failure: "start_failed": it has never worked with
-- this driver, so the next driver is used. "crashed": the process is started again later.
function GpuProcess:end_process(error_message, failure)
	--: is(error_message, String); is(failure, OneOf("none", "start_failed", "crashed"))
	--: returns()
	local options, connection, submitted_commands, export_callbacks = self.options, self.connection, self.submitted_commands, self.export_callbacks
	if not connection then return end
	connection:close()
	local painter, import_callbacks = self.painter, self.import_callbacks
	self.connection, self.painter, self.command_writer, self.submitted_commands, self.export_callbacks, self.import_callbacks, self.shared_nodes = nil, nil, nil, {}, {}, {}, nil
	for _, image_id in pairs(self.imported_image_ids) do self:release_image_id(image_id) end
	self.importable_format_modifiers, self.imported_image_ids = {}, {}
	for _, shared_gpu_image in ipairs(painter and painter:take_read_shared_images() or {}) do shared_gpu_image:remove_reference() end
	for _, submitted in ipairs(submitted_commands) do
		for _, shared_gpu_image in ipairs(submitted.read_shared_images) do shared_gpu_image:remove_reference() end
	end
	for _, fd in ipairs(self.received_descriptors) do options.c.close(fd) end
	self.received_descriptors = {}
	options.socket_event_loop.schedule(self.on_timeout, nil)
	options.c.kill(self.process_id, options.c.SIGKILL)
	self.started_processes.wait_for_exit(self.process_id, nil, function() end)
	if failure == "start_failed" then self:use_next_driver(error_message) elseif failure == "crashed" then
		options.log("graphics card: " .. error_message)
		self.attempt_count = options.now_ms() - self.ready_at_ms > STABLE_AFTER_MS and 1 or self.attempt_count + 1
		self.restart_at_ms = options.now_ms() + FIRST_RESTART_DELAY_MS * 4 ^ (self.attempt_count - 1)
		if self.attempt_count >= MAX_ATTEMPTS then self:give_up("The GPU failed repeatedly") end
	end
	for _, callback in ipairs(export_callbacks) do callback(nil) end
	for _, callback in ipairs(import_callbacks) do callback(false) end
	for _, command_file in ipairs(self.unused_command_files) do options.c.close(command_file.fd) end
	self.unused_command_files = {}
	for _, submitted in ipairs(submitted_commands) do options.c.close(submitted.command_file.fd) end
	if self.is_closed then return end
	for _, submitted in ipairs(submitted_commands) do submitted.callback(false) end
end

-- Many computers have drivers for other graphics cards, so errors are only logged if no driver works.
function GpuProcess:use_next_driver(error_message)
	--: is(error_message, String)
	--: returns()
	self.driver_errors[#self.driver_errors + 1] = (self.driver_paths[self.driver_index] or "") .. ": " .. error_message
	self.driver_index = self.driver_index + 1
	if self.driver_paths[self.driver_index] then
		self.restart_at_ms = 0
		return
	end
	for _, driver_error in ipairs(self.driver_errors) do self.options.log("graphics card: " .. driver_error) end
	self:give_up("The GPU can't be used")
end

local function read_message_fields(message)
	--: is(message, protocol.Message)
	--: returns(Map(String, Value))
	local value = message.values[1]
	if type(value) == "table" and value.discriminator == "fields" then return value.fields end
	return {}
end
-- Returns 0 if it isn't a number.
local function read_number(value)
	--: is(value, Optional(Value))
	--: returns(Number)
	return type(value) == "number" and value or 0
end

-- Returns the device numbers (major, minor) of the files in /dev/dri that belong to the graphics card of the process, or nil if it can't
-- share images.
local function read_shared_nodes(fields)
	--: is(fields, Map(String, Value))
	--: returns(Optional(List(List(Number))))
	local nodes, node_values = {}, fields.nodes
	--: is(nodes, List(List(Number)))
	if fields.shares ~= true then return nil end
	if type(node_values) == "table" and node_values.discriminator == "items" then
		for index, node in ipairs(node_values.items) do
			if type(node) == "table" and node.discriminator == "items" then nodes[index] = { read_number(node.items[1]), read_number(node.items[2]) } else return nil end
		end
	else
		return nil
	end
	return nodes
end

local function read_format_modifiers(value)
	--: is(value, Optional(Value))
	--: returns(List(FormatModifier))
	local format_modifiers = {} --: is(format_modifiers, List(FormatModifier))
	local halves = type(value) == "table" and value.discriminator == "items" and value.items or {}
	for index = 1, #halves, 2 do format_modifiers[#format_modifiers + 1] = { modifier_hi = read_number(halves[index]), modifier_lo = read_number(halves[index + 1]) } end
	return format_modifiers
end

local function read_costs(fields)
	--: is(fields, Map(String, Value))
	--: returns(triangle_pipeline.Costs)
	local cost_values = fields.costs
	local items = type(cost_values) == "table" and cost_values.discriminator == "items" and cost_values.items or {}
	return { fragment = read_number(items[1]), vertex = read_number(items[2]), draw = read_number(items[3]), longest = read_number(items[4]) }
end

function GpuProcess:receive()
	--: returns()
	local connection = self.connection
	if not connection then return end
	local received = connection:receive(READ_BYTES, 0)
	if not received then return self:end_process("its process ended", "crashed") end
	for _, fd in ipairs(received.received_descriptors) do self.received_descriptors[#self.received_descriptors + 1] = fd end
	if received.data == "" then return end
	for _, message in ipairs(self.decode(received.data) or {}) do
		local fields = read_message_fields(message)
		if message.word == "ready" then
			self.painter, self.shared_nodes, self.ready_at_ms = gpu_painter.new(self.options.memory, self.options.blend_premultiplied_pixels_source_over), read_shared_nodes(fields), self.options.now_ms()
			self.importable_format_modifiers, self.ready_process_count = read_format_modifiers(fields.importable_format_modifiers), self.ready_process_count + 1
			local create_command_writer = self.options.create_command_writer
			self.command_writer = create_command_writer and create_command_writer(read_costs(fields))
		elseif message.word == "exported" then
			local fd, callback = table.remove(self.received_descriptors, 1), table.remove(self.export_callbacks, 1)
			if fd and callback then
				callback({ fd = fd, offset = read_number(fields.offset), pitch = read_number(fields.pitch), modifier = { modifier_hi = read_number(fields.high), modifier_lo = read_number(fields.low) },
					max_width_px = read_number(fields.most_w), max_height_px = read_number(fields.most_h) })
			end
		elseif message.word == "not exported" then
			local callback = table.remove(self.export_callbacks, 1)
			self.options.log("graphics card: can't export an image: " .. message.name)
			if callback then callback(nil) end
		elseif message.word == "imported" or message.word == "not imported" then
			local callback = table.remove(self.import_callbacks, 1)
			if message.word == "not imported" then self.options.log("graphics card: can't import an image: " .. message.name) end
			if callback then callback(message.word == "imported") end
		elseif message.word == "cannot" then
			return self:end_process(message.name, self.painter == nil and "start_failed" or "crashed")
		elseif message.word == "done" then
			local submitted = table.remove(self.submitted_commands, 1)
			self.options.socket_event_loop.schedule(self.on_timeout, #self.submitted_commands > 0 and self.options.now_ms() + COMMANDS_TIMEOUT_MS or nil)
			if submitted then
				self.has_drawn = true
				self.unused_command_files[#self.unused_command_files + 1] = submitted.command_file
				for _, shared_gpu_image in ipairs(submitted.read_shared_images) do shared_gpu_image:remove_reference() end
				submitted.callback(true)
			end
		end
	end
end

-- Returns the painter for the current process, or nil if there is none now, and starts one if necessary. After a crash, it's a different
-- painter, and the images of the previous one are lost.
function GpuProcess:get_painter()
	--: returns(Optional(gpu_painter.GpuPainter))
	local first_start_delay_ms = self.first_start_delay_ms
	if first_start_delay_ms then
		if not self.is_first_start_scheduled then
			self.is_first_start_scheduled = true
			self.options.socket_event_loop.schedule(function()
				self.first_start_delay_ms = nil
				self:get_painter()
			end, self.options.now_ms() + first_start_delay_ms)
		end
		return nil
	end
	if not self.connection and not self.is_closed and self.options.now_ms() >= self.restart_at_ms and self.selected_gpu ~= "none" and (self.is_compositor_gpu_set or self.selected_gpu ~= "auto") then
		local find_error = not self.driver_paths[self.driver_index] and self:find_gpu()
		if find_error then
			self:give_up(find_error)
			return nil
		end
		local start_error = self:start()
		if start_error then self:use_next_driver(start_error) end
	end
	return self.painter
end

-- Sets the device number of the file in /dev/dri of the graphics card that the compositor uses, for select_gpu("auto"), which waits for
-- this. nil, nil: The compositor doesn't say it.
function GpuProcess:set_compositor_gpu(major, minor)
	--: is(major, Optional(Number)); is(minor, Optional(Number))
	--: returns()
	if major and minor then self.compositor_major, self.compositor_minor = major, minor end
	self.is_compositor_gpu_set = true
end

-- Returns major, minor as last set, or nil, nil.
function GpuProcess:get_compositor_gpu()
	--: returns(Optional(Number), Optional(Number))
	return self.compositor_major, self.compositor_minor
end

-- gpu: "none": The CPU draws. This is the initial state. "auto": The one that the compositor uses. "software": A Vulkan driver that runs on
-- the CPU. Otherwise a PCI ID, such as "1002:744c". Another one is never used instead.
function GpuProcess:select_gpu(gpu)
	--: is(gpu, String)
	--: returns()
	if gpu == self.selected_gpu then return end
	self:end_process("", "none")
	self.selected_gpu, self.driver_paths, self.driver_index, self.gpu, self.attempt_count, self.restart_at_ms, self.has_drawn = gpu, {}, 1, nil, 0, 0, false
end

-- Returns whether images can be shared with a program that draws on the graphics card with this device number. nil, nil: With a program
-- that doesn't say which one it uses.
function GpuProcess:can_share_images(major, minor)
	--: is(major, Optional(Number)); is(minor, Optional(Number))
	--: returns(Boolean)
	local nodes = self.shared_nodes
	if not self.painter or not nodes then return false end
	if not major then return true end
	for _, node in ipairs(nodes) do
		if node[1] == major and node[2] == minor then return true end
	end
	return false
end

-- Creates an image that other programs can display. image_id: From allocate_image_id. Commands can use it immediately. modifiers: The ones
-- that the receiver supports. Calls back with nil if it fails, in which case commands that use it fail, too, and otherwise before the callbacks of
-- the commands that use the image.
function GpuProcess:export_image(image_id, width_px, height_px, modifiers, callback)
	--: is(image_id, Number); is(width_px, Number); is(height_px, Number)
	--: is(modifiers, List(FormatModifier))
	--: is(callback, ImageExportedCallback)
	--: returns()
	if not self.painter then return callback(nil) end
	local modifier_halves = {}
	--: is(modifier_halves, List(Value))
	for _, modifier in ipairs(modifiers) do
		modifier_halves[#modifier_halves + 1] = modifier.modifier_hi
		modifier_halves[#modifier_halves + 1] = modifier.modifier_lo
	end
	local fields = { w = width_px, h = height_px, modifiers = { discriminator = "items", items = modifier_halves } }
	--: is(fields, Map(String, Value))
	self.export_callbacks[#self.export_callbacks + 1] = callback
	self:send_message("export", image_id, { { discriminator = "fields", fields = fields } }, nil)
end

-- Returns nil if there is no process now, or if it can't share images.
function GpuProcess:find_running_process()
	--: returns(Optional(gpu_image_sharing.RunningGpuProcess))
	local nodes = self.shared_nodes
	if not self.painter or not nodes then return nil end
	return { gpu_process_run_number = self.ready_process_count, device_numbers = nodes }
end

-- Lets the painter paint from an image that another process exported on the same graphics card. Calls back with whether this has succeeded.
-- Takes over the descriptor of the export.
function GpuProcess:import_image(shared_gpu_image, exported_image, callback)
	--: is(shared_gpu_image, shared_gpu_images.SharedGpuImage); is(exported_image, ExportedImage); is(callback, ImageImportedCallback)
	--: returns()
	local painter = self.painter
	if not painter then
		self.options.c.close(exported_image.fd)
		return callback(false)
	end
	local image_id = self:allocate_image_id()
	local fields = { w = shared_gpu_image.width, h = shared_gpu_image.height, offset = exported_image.offset, pitch = exported_image.pitch, high = exported_image.modifier.modifier_hi, low = exported_image.modifier.modifier_lo }
	--: is(fields, Map(String, Value))
	local finish_import = function(has_succeeded)
		if has_succeeded then
			painter:add_shared_image(shared_gpu_image, image_id)
			self.imported_image_ids[shared_gpu_image] = image_id
		else
			self:release_image_id(image_id)
		end
		callback(has_succeeded)
	end
	--: is(finish_import, ImageImportedCallback)
	self.import_callbacks[#self.import_callbacks + 1] = finish_import
	self:send_message("import", image_id, { { discriminator = "fields", fields = fields } }, { exported_image.fd })
	self.options.c.close(exported_image.fd)
end

function GpuProcess:release_imported_image(shared_gpu_image)
	--: is(shared_gpu_image, shared_gpu_images.SharedGpuImage)
	--: returns()
	local painter, image_id = self.painter, self.imported_image_ids[shared_gpu_image]
	if not painter or not image_id then return end
	self.imported_image_ids[shared_gpu_image] = nil
	painter:remove_shared_image(shared_gpu_image)
	self:release_image(image_id)
	self:release_image_id(image_id)
end

-- Frees the image, but not its ID.
function GpuProcess:release_image(image_id)
	--: is(image_id, Number)
	--: returns()
	if self.painter then self:send_message("gone", image_id, {}, nil) end
end

-- Returns an ID for an image of the painter. It's used until release_image_id.
function GpuProcess:allocate_image_id()
	--: returns(Number)
	for image_id = 1, gpu_painter.FIRST_INTERNAL_IMAGE_ID - 1 do
		if not self.used_image_ids[image_id] then
			self.used_image_ids[image_id] = true
			return image_id
		end
	end
	error("too many surfaces", 0)
end

function GpuProcess:release_image_id(image_id)
	--: is(image_id, Number)
	--: returns()
	self.used_image_ids[image_id] = nil
end

function GpuProcess:take_command_file(size)
	--: is(size, Number)
	--: returns(CommandFile)
	local c, command_file = self.options.c, table.remove(self.unused_command_files)
	if not command_file then
		local fd = c.memfd_create("order", c.MFD_CLOEXEC)
		if not fd then error("cannot make shared memory", 0) end
		command_file = { fd = fd, size = 0 }
		--: is(command_file, CommandFile)
	end
	-- Frees the memory of a large image that the file contained.
	if command_file.size > MAX_KEPT_FILE_BYTES and size <= command_file.size / 4 and c.ftruncate(command_file.fd, size) then command_file.size = size end
	command_file.size = math.max(command_file.size, size)
	return command_file
end

-- Runs the commands that were added to the painter, or to the command writer if there is one. target: The memory that gets the pixels that
-- the commands read back. nil: None are. callback(has_succeeded): Called after the process has run the commands, or after they failed.
function GpuProcess:submit_commands(target, callback)
	--: is(target, Optional(libc.Descriptor))
	--: is(callback, CommandsCallback)
	--: returns()
	local options, painter = self.options, self.painter
	if not painter then return callback(false) end
	local command_writer = self.command_writer
	local chunks = command_writer and command_writer:finish() or painter:finish_order()
	local command_byte_count = 0
	for _, chunk in ipairs(chunks) do command_byte_count = command_byte_count + chunk:size() end
	local command_file, chunk_offset = self:take_command_file(command_byte_count), 0
	for _, chunk in ipairs(chunks) do
		local written_total, chunk_size = 0, chunk:size()
		while written_total < chunk_size do
			local written_bytes, errno = options.c.pwrite(command_file.fd, chunk:view(written_total, chunk_size - written_total), chunk_offset + written_total)
			if not written_bytes and errno ~= options.c.EINTR then
				options.c.close(command_file.fd)
				error("cannot write shared memory", 0)
			end
			written_total = written_total + (written_bytes or 0)
		end
		chunk_offset = chunk_offset + chunk_size
	end
	self.submission_count = self.submission_count + 1
	local submitted = { callback = callback, command_file = command_file, read_shared_images = painter:take_read_shared_images() }
	--: is(submitted, SubmittedCommands)
	self.submitted_commands[#self.submitted_commands + 1] = submitted
	options.socket_event_loop.schedule(self.on_timeout, options.now_ms() + COMMANDS_TIMEOUT_MS)
	local descriptors = { command_file.fd, target }
	--: is(descriptors, List(libc.Descriptor))
	self:send_message("order", self.submission_count, { target ~= nil, command_byte_count }, descriptors)
end

-- Call this after a garbage collection. Releases the images of what was collected, and the memory of large commands.
function GpuProcess:release_unreachable_memory()
	--: returns()
	for _, command_file in ipairs(self.unused_command_files) do
		if command_file.size > MAX_KEPT_FILE_BYTES and self.options.c.ftruncate(command_file.fd, 0) then command_file.size = 0 end
	end
	local painter = self.painter
	if painter and painter:release_unreachable_images() then self:submit_commands(nil, function() end) end
end

-- Ends the process. Open requests aren't answered.
function GpuProcess:close()
	--: returns()
	self.is_closed = true
	if not self.connection then return end
	self.export_callbacks, self.import_callbacks = {}, {}
	self:end_process("", "none")
end

-- get_gpu_process: Returns nil before it's created. allocate_exported_image_id: Returns an ID that no commands of the current process use yet.
function M.create_gpu_image_exporter(get_gpu_process, allocate_exported_image_id)
	--: is(get_gpu_process, Function({}, { Optional(GpuProcess) })); is(allocate_exported_image_id, Function({}, { Number }))
	--: returns(gpu_image_sharing.GpuImageExporter)
	return { find_running_process = function()
		local gpu_process = get_gpu_process()
		return gpu_process and gpu_process:find_running_process() or nil
	end, allocate_exported_image_id = allocate_exported_image_id, export_image = function(image_id, width_px, height_px, modifiers, on_exported)
		local gpu_process = get_gpu_process()
		if not gpu_process then return on_exported(nil) end
		gpu_process:export_image(image_id, width_px, height_px, modifiers, on_exported)
	end, release_exported_image = function(image_id)
		local gpu_process = get_gpu_process()
		if gpu_process then gpu_process:release_image(image_id) end
	end }
end

function M.create_gpu_image_importer(get_gpu_process)
	--: is(get_gpu_process, Function({}, { GpuProcess }))
	--: returns(gpu_image_sharing.GpuImageImporter)
	return { find_running_process = function() return get_gpu_process():find_running_process() end, list_importable_format_modifiers = function() return get_gpu_process().importable_format_modifiers end,
		import_image = function(shared_gpu_image, exported_image, on_imported) get_gpu_process():import_image(shared_gpu_image, exported_image, on_imported) end,
		release_imported_image = function(shared_gpu_image) get_gpu_process():release_imported_image(shared_gpu_image) end }
end

function M.create_gpu_process(options)
	--: is(options, GpuProcessOptions)
	--: returns(GpuProcess)
	local files = options.files
	local driver_finder = drivers({ list_directory = files.list_directory, realpath = files.realpath, open_file_for_reading = function(path)
		local file, error_message = files.open_file_for_reading(path)
		if not file then return nil, error_message end
		return file
	end, getenv = options.getenv, architecture = options.architecture })
	local started_processes = luajit_processes.create_luajit_processes({ c = options.c, memory = options.memory, architecture = options.architecture, root = options.root, socket_event_loop = options.socket_event_loop, now_ms = options.now_ms })
	-- driver_errors: Why the drivers before driver_index can't be used. gpu: The one that selected_gpu means. nil for "software".
	-- received_descriptors: Not yet assigned to an export. export_callbacks, import_callbacks, submitted_commands: In the order of the requests.
	-- importable_format_modifiers: Of the images that the process can import. ready_process_count: How many processes have been ready so far.
	local self = setmetatable({ options = options, driver_finder = driver_finder, started_processes = started_processes, driver_paths = {}, driver_errors = {}, driver_index = 1, selected_gpu = "none", gpu = nil, is_compositor_gpu_set = false, compositor_major = nil, compositor_minor = nil,
		first_start_delay_ms = options.first_start_delay_ms, is_first_start_scheduled = false, has_drawn = false, ready_at_ms = 0, process_id = 0, connection = nil, decode = protocol.reader(), painter = nil, command_writer = nil, shared_nodes = nil, received_descriptors = {}, export_callbacks = {}, submitted_commands = {},
		unused_command_files = {}, import_callbacks = {}, importable_format_modifiers = {}, imported_image_ids = {}, ready_process_count = 0, used_image_ids = {}, submission_count = 0, attempt_count = 0, restart_at_ms = 0, is_closed = false, on_readable = function() end, on_timeout = function() end }, GpuProcess)
	--: is(self.gpu, Optional(gpu_list.Card)); is(self.compositor_major, Optional(Number)); is(self.compositor_minor, Optional(Number))
	--: is(self.connection, Optional(socket_event_loops.Socket)); is(self.painter, Optional(gpu_painter.GpuPainter)); is(self.command_writer, Optional(CommandWriter))
	--: is(self.shared_nodes, Optional(List(List(Number)))); is(self.received_descriptors, List(libc.Descriptor)); is(self.export_callbacks, List(ImageExportedCallback))
	--: is(self.import_callbacks, List(ImageImportedCallback)); is(self.importable_format_modifiers, List(FormatModifier)); is(self.imported_image_ids, Map(shared_gpu_images.SharedGpuImage, Number))
	--: is(self.submitted_commands, List(SubmittedCommands)); is(self.unused_command_files, List(CommandFile)); is(self.used_image_ids, Set(Number)); is(self.driver_paths, List(String)); is(self.driver_errors, List(String))
	--: is(self.on_readable, Function({}, {})); is(self.on_timeout, Function({}, {}))
	self.on_readable = function() self:receive() end
	self.on_timeout = function() self:end_process("it doesn't respond", "crashed") end
	return self
end

return M
