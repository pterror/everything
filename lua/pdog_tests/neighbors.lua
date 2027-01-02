-- Real servers and programs for the tests of the interfaces, each started by the test that uses it, with nothing but made-up data, and ended with it.
--
--   new(support) -> a world:
--     tools: as linux.network has them. to(port) -> a Reach on this machine. program(path, arguments, environment): a Reach that starts it
--     breakable(reach) -> a Reach, a function that breaks it and one that mends it
--     commands: linux.commands', whose programs get no more of the environment than HOME, a directory of the world, and what is said there
--     shut_in_commands(): the same, but its programs are shut in by bubblewrap (BWRAP): they get no network, and of the files only what they are given and where programs are. Its places are its own
--     directory(): a new one: support.directory's
--     create_disk_folders_without_watching() -> folders.disk_folder's, closed by whoever asked
--     finally(f): what close() calls, too, the last one first
--     folder(path) -> a folder.Folder
--     format(name) -> such as "ZIP"
--     library_opener(path, play_film) -> the media.library_opener whose copies are in this folder
--     need(name, variable): where a program is: what the variable of the environment says, or in PATH
--     serve(path, arguments, environment, port) -> { stop(), start() }: goes on once something listens there
--     port(): one that nothing listens on
--     run(is_done): until that is true, while sockets are heard; an error after a while
--     ask(start) -> the Result that start(told) tells. An error if it's told before start returns, or twice
--     value(start) -> its value, or an error with what else it was
--     also_close(close): called by close, the last first
--     close()
--   neighbors.each(support, impls, checks) -> the tests: each check with each impl
--   neighbors.create_test_in_new_neighbors_world(support, test) -> the test that runs test(world, support.eq) with a world of its own, and closes it also if that fails
local M = {}

function M.new(support)
	local PATIENCE_MS = support.setting("PATIENCE_MS", 60000)
	local c, memory = support.libc, support.memory
	local problems, closing, count = {}, {}, 0
	local sockets = support.connections(function(text) problems[#problems + 1] = text end)
	local processes = require("linux.processes").create_process_functions(c)
	local function random(size)
		local file = assert(support.files.open_file_for_reading("/dev/urandom"))
		local bytes = assert(file:read(size))
		file:close()
		return bytes
	end
	local tools = { now_ms = processes.now_ms, now_unix_seconds = processes.now_unix_seconds, schedule = sockets.schedule, decoder = support.zlib.create_decoder, random_bytes = random }
	local dial = require("linux.tcp_client").create_tcp_client({ c = c, memory = memory, socket_event_loop = sockets, now_ms = processes.now_ms, read_file = function(path) return (support.files.read_file(path)) end, random_bytes = random })
	local world = { tools = tools, c = c, memory = memory, program = require("linux.stdio_stream").create_program_connector_factory({ c = c, memory = memory, socket_event_loop = sockets, now_ms = processes.now_ms }), sockets = sockets }

	function world.to(port) return dial("127.0.0.1", port) end
	-- The same way as a Reach, a function that ends all that go it and lets nobody through, and one that lets them again.
	function world.breakable(reach)
		local is_broken, open = false, {}
		return { name = reach.name, open = function(done)
			if is_broken then
				local is_wanted = true
				sockets.schedule(function() if is_wanted then done(nil, "it's broken") end end, processes.now_ms())
				return function() is_wanted = false end
			end
			return reach.open(function(stream, why)
				if not stream then return done(nil, why) end
				if is_broken then
					stream:close()
					return done(nil, "it's broken")
				end
				local own = { handler = nil, is_cut = false }
				open[own] = true
				done({ read = function(_, count) if own.is_cut then return nil, "it's broken" end return stream:read(count) end,
					write = function(_, text) if own.is_cut then return nil, "it's broken" end return stream:write(text) end,
					watch = function(_, handler, what) own.handler = handler return stream:watch(handler, what) end,
					close = function() open[own] = nil return stream:close() end })
			end)
		end }, function()
			is_broken = true
			for own in pairs(open) do
				own.is_cut = true
				if own.handler then own.handler() end
			end
			open = {}
		end, function() is_broken = false end
	end
	function world.finally(f) closing[#closing + 1] = f end
	function world.directory()
		local own = support.directory()
		closing[#closing + 1] = own.remove
		return own
	end
	local home = world.directory()
	world.home = home.path
	local function commands(wall) return require("linux.commands").create_command_runner({ c = c, memory = memory, socket_event_loop = sockets, now_ms = processes.now_ms, environment = { "HOME=" .. home.path, "LC_ALL=C.UTF-8", "PATH=/nonexistent", "TZ=UTC" }, sandbox = wall }) end
	world.commands = commands(nil)
	local watching = require("linux.watcher").create_watcher({ c = c, memory = memory, socket_event_loop = sockets })
	local disk = require("folders.disk_folder")({ start_worker_process = support.companions(sockets), schedule = sockets.schedule, now_ms = processes.now_ms, watch_folder = watching.watch_file })
	world.folder = disk.get_folder
	function world.create_disk_folders_without_watching()
		return require("folders.disk_folder")({ start_worker_process = support.companions(sockets), schedule = sockets.schedule, now_ms = world.tools.now_ms, watch_folder = nil })
	end
	closing[#closing + 1] = function()
		disk.close()
		watching.close()
	end
	function world.need(name, variable)
		local path = support.program(variable, name)
		return assert(support.files.realpath(path)):match("^.*/") .. name
	end
	local shut_in = nil
	function world.shut_in_commands()
		shut_in = shut_in or commands({ bubblewrap_path = world.need("bwrap", "BWRAP"), always_readable_paths = { "/nix/store", "/usr", "/lib", "/lib64", "/bin", "/etc" } })
		return shut_in
	end
	-- media.library_opener, whose copies are in the folder `path`: FFmpeg, as the library, in locked processes. play_film: video.video_player's, or nil
	function world.library_opener(path, play_film)
		local start = support.locked(sockets, function(why) error(why, 0) end)
		local image_reader = require("image.image_reader").create_image_reader({ files = support.files, memory = memory, root = support.root, event_loop = sockets, now_ms = support.now_ms, start_process = start })
		local open_film = require("video.video_reader")({ files = support.files, memory = memory, root = support.root, event_loop = sockets, now_ms = support.now_ms, start_process = start })
		return require("media.library_opener")({ event_loop = tools, memory = memory, temporary_copies = require("media.temporary_copies").create_temporary_copies({ event_loop = tools, path_capability = world.commands.create_path_capability(path, "write"), folder = world.folder(path) }),
			open_image = image_reader.open_image, open_video = open_film, create_player = play_film })
	end
	-- A Format of lua/files/formats by its name
	function world.format(name)
		local own = { memory = memory }
		for key, value in pairs(tools) do own[key] = value end
		local make = name == "ZIP" and require("files.formats.zip") or name == "tar" and require("files.formats.tar") or name == "gzip" and require("files.formats.gzip") or name == "asar" and require("files.formats.asar")
			or name == "Windows program" and require("files.formats.windows_program") or name == "Linux program" and require("files.formats.linux_program")
		return make(own)
	end
	function world.run(is_done, what)
		local last = processes.now_ms() + PATIENCE_MS
		while not is_done() do
			if processes.now_ms() > last then error("it doesn't end" .. (what and ": " .. what() or ""), 2) end
			sockets.wait_for_events(50)
			assert(#problems == 0, problems[1])
		end
	end

	-- Those given out: one that nothing listens on yet could be given twice.
	local given = {}
	function world.port()
		while true do
			count = count + 1
			local bytes = random(2)
			-- Below those that Linux gives to who connects: one that connects to its own port gets through to itself.
			local port, is_free = 20000 + (bytes:byte(1) * 256 + bytes:byte(2)) % 12000, nil
			world.to(port).open(function(stream)
				is_free = stream == nil
				if stream then stream:close() end
			end)
			world.run(function() return is_free ~= nil end)
			if is_free and not given[port] then
				given[port] = true
				return port
			end
		end
	end

	local words = require("commands.argument_list")
	function world.serve(path, arguments, environment, port)
		local own, run, ended, said = {}, nil, nil, ""
		local program = assert(world.commands.open(path))
		local place = world.commands.create_path_capability(home.path, "write")
		function own.start()
			ended = nil
			local list = {}
			for i, one in ipairs(arguments) do list[i] = words.create_raw_argument(one) end
			local function hear(bytes) said = (said .. bytes):sub(-4000) end
			run = assert(program:run(words.create_call(program.name, {}, list), { process_working_directory = place, environment = environment }, { on_output = hear, on_stderr = hear, on_exit = function(ending) ended = ending end }))
			local is_there, is_asking = false, false
			world.run(function()
				if ended then error(program.name .. " ended: " .. said) end
				if not is_asking and not is_there then
					is_asking = true
					world.to(port).open(function(stream)
						is_there, is_asking = stream ~= nil, false
						if stream then stream:close() end
					end)
				end
				return is_there
			end, function() return said end)
		end
		function own.stop()
			if ended then return end
			run:stop()
			world.run(function() return ended end)
		end
		function own.said() return said end
		closing[#closing + 1] = own.stop
		own.start()
		return own
	end

	function world.ask(start)
		local told, is_back, times = nil, false, 0
		start(function(result)
			assert(is_back, "it was told before the function returned")
			told, times = result, times + 1
			assert(times == 1, "it was told twice")
		end)
		is_back = true
		world.run(function() return told end)
		return told
	end
	function world.value(start)
		local result = world.ask(start)
		if result.discriminator ~= "done" then error(result.discriminator .. ": " .. (result.error_message or ""), 2) end
		return result.value
	end
	function world.also_close(close) closing[#closing + 1] = close end
	-- What has to be done at the end besides, the last first.
	function world.at_close(finish) closing[#closing + 1] = finish end
	function world.close()
		for i = #closing, 1, -1 do closing[i]() end
		closing = {}
	end
	return world
end

function M.create_test_in_new_neighbors_world(support, test)
	return function()
		local world = M.new(support)
		local function with_traceback(error_value) return type(error_value) == "table" and error_value or support.traceback(error_value) end
		local test_succeeded, test_error = xpcall(function() test(world, support.eq) end, with_traceback)
		-- Closing can fail because the test did, and the test's own error says more.
		local close_succeeded, close_error = xpcall(world.close, with_traceback)
		if not test_succeeded then error(test_error, 0) end
		if not close_succeeded then error(close_error, 0) end
	end
end

function M.each(support, impls, checks)
	local tests = {}
	for of, make in pairs(impls) do
		for name, check in pairs(checks) do
			tests[name .. "_" .. of] = M.create_test_in_new_neighbors_world(support, function(world, eq) check(world, make(world), eq) end)
		end
	end
	return tests
end

return M
