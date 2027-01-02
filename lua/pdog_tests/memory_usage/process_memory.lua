-- Measures the memory of a group of processes from /proc, and counts what they share once.
--
--   process_memory(script_host) -> { list_process_ids, read_quick_total, measure_processes }
--   list_process_ids(name_pattern) -> the processes whose name matches the Lua pattern
--   read_quick_total(process_ids) -> { memory_bytes, cpu_ticks }: cheap, to find out whether anything still changes
--   measure_processes(process_ids) -> Measurement, all in bytes:
--     anonymous: memory that isn't backed by a file: heaps, stacks, compiled code
--     shared_memory: files in memory (memfd and tmpfs), each counted once, whether a process maps it or only holds its descriptor
--     graphics: memory that the graphics driver reports in fdinfo (https://docs.kernel.org/gpu/drm-usage-stats.html), each driver client once. On integrated
--       graphics this is RAM, too, and no process's resident memory contains it
--     page_tables: of these processes
--     file_backed: resident pages of files, each range of a file once. The kernel can drop them, and other programs may use the same ones
--     total: the sum without file_backed
--     processes: { { process_id, name, anonymous, file_backed, resident, proportional, page_tables, graphics, mappings } }
--       mappings: { { name, kind, resident } }
--     shared_files: { { name, bytes, holders } }
return function(script_host)
	local function read_proc_file(path)
		local file = io.open(path, "rb")
		if not file then return nil end
		local text = file:read("*a")
		file:close()
		return text
	end

	local function list_process_ids(name_pattern)
		local process_ids = {}
		for _, entry in ipairs(script_host.list_names("/proc", "^%d+$")) do
			local name = read_proc_file("/proc/" .. entry .. "/comm")
			-- A process that ended keeps its name until its parent has asked for its exit status, but has no memory.
			local has_ended = name and (read_proc_file("/proc/" .. entry .. "/stat") or ""):find("%) Z ")
			if name and not has_ended and name:gsub("\n", ""):find(name_pattern) then process_ids[#process_ids + 1] = tonumber(entry) end
		end
		table.sort(process_ids)
		return process_ids
	end

	-- Returns the drm-* values by driver client id. Several descriptors can belong to one client.
	local function read_graphics_clients(process_id)
		local clients = {}
		for _, descriptor in ipairs(script_host.files.list_directory("/proc/" .. process_id .. "/fdinfo") or {}) do
			local text = read_proc_file("/proc/" .. process_id .. "/fdinfo/" .. descriptor.name)
			local client_id = text and text:match("drm%-client%-id:%s*(%d+)")
			if client_id then
				local values = {}
				for key, number, unit in text:gmatch("(drm%-[%w%-]+):%s*(%d+) ?(%a*)") do
					values[key] = tonumber(number) * (unit == "KiB" and 1024 or unit == "MiB" and 2 ^ 20 or 1)
				end
				clients[client_id] = values
			end
		end
		return clients
	end

	local function sum_graphics(clients)
		local total, regions = 0, {}
		for _, values in pairs(clients) do
			for key, bytes in pairs(values) do
				local region = key:match("^drm%-resident%-(.+)$")
				if region then
					total = total + bytes
					regions[region] = (regions[region] or 0) + bytes
				end
			end
		end
		return total, regions
	end

	local function read_quick_total(process_ids)
		local memory_bytes, cpu_ticks = 0, 0
		for _, process_id in ipairs(process_ids) do
			local rollup = read_proc_file("/proc/" .. process_id .. "/smaps_rollup") or ""
			memory_bytes = memory_bytes + 1024 * (tonumber(rollup:match("Pss_Anon:%s*(%d+)")) or 0) + 1024 * (tonumber(rollup:match("Pss_Shmem:%s*(%d+)")) or 0)
			memory_bytes = memory_bytes + sum_graphics(read_graphics_clients(process_id))
			local fields = (read_proc_file("/proc/" .. process_id .. "/stat") or ""):match("^.*%) %S (.*)$") or ""
			local index = 3
			for field in fields:gmatch("%S+") do
				index = index + 1
				-- utime and stime, proc_pid_stat(5)
				if index == 14 or index == 15 then cpu_ticks = cpu_ticks + tonumber(field) end
			end
		end
		return { memory_bytes = memory_bytes, cpu_ticks = cpu_ticks }
	end

	local function read_mappings(process_id)
		local text = read_proc_file("/proc/" .. process_id .. "/smaps")
		if not text or text == "" then return nil end
		local mappings, mapping = {}, nil
		for line in text:gmatch("[^\n]+") do
			local first, last, permissions, offset, device, inode, path = line:match("^(%x+)%-(%x+) (%S+) (%x+) (%S+) (%d+)%s*(.*)$")
			if first then
				mapping = { first = first, size = tonumber(last, 16) - tonumber(first, 16), permissions = permissions, offset = tonumber(offset, 16), device = device, inode = inode, path = path }
				mappings[#mappings + 1] = mapping
			else
				local key, kilobytes = line:match("^(%S+):%s*(%d+) kB")
				if key then mapping[key] = tonumber(kilobytes) * 1024 end
			end
		end
		return mappings
	end

	local function is_memory_file(path) return path:find("^/memfd:") ~= nil or path:find("^/dev/shm/") ~= nil or path:find("^/dev/zero") ~= nil end

	-- Adds the files in memory that these processes hold, which smaps only shows if they are mapped.
	local function find_memory_files(process_ids)
		local paths = {}
		for _, process_id in ipairs(process_ids) do
			local folder = "/proc/" .. process_id .. "/fd"
			for _, descriptor in ipairs(script_host.files.list_directory(folder) or {}) do
				local target = script_host.files.read_link(folder .. "/" .. descriptor.name)
				if target and is_memory_file(target) then paths[#paths + 1] = { path = folder .. "/" .. descriptor.name, process_id = process_id, name = target } end
			end
			for _, mapping in ipairs(read_mappings(process_id) or {}) do
				if is_memory_file(mapping.path) then
					paths[#paths + 1] = { path = "/proc/" .. process_id .. "/map_files/" .. ("%x-%x"):format(tonumber(mapping.first, 16), tonumber(mapping.first, 16) + mapping.size), process_id = process_id,
						name = mapping.path, inode = mapping.inode, resident = mapping.Rss or 0 }
				end
			end
		end
		local command = { "stat", "-L", "-c", "%i %b %B %n" }
		for _, one in ipairs(paths) do if not one.inode then command[#command + 1] = one.path end end
		local by_path = {}
		if #command > 4 then
			local _, output = script_host.run(command, { output = "text", stderr = "nothing" })
			for inode, blocks, block_size, path in output:gmatch("(%d+) (%d+) (%d+) ([^\n]+)") do by_path[path] = { inode = inode, bytes = tonumber(blocks) * tonumber(block_size) } end
		end
		local files_by_inode = {}
		for _, one in ipairs(paths) do
			local status = by_path[one.path]
			local inode = one.inode or status and status.inode
			if inode then
				local file = files_by_inode[inode] or { name = one.name:gsub(" %(deleted%)$", ""), bytes = 0, holders = {} }
				files_by_inode[inode] = file
				file.holders[one.process_id] = true
				if status then file.bytes = math.max(file.bytes, status.bytes) end
				-- Only the mapping says how large it is once all descriptors are closed.
				if one.resident then file.mapped = math.max(file.mapped or 0, one.resident) end
			end
		end
		local files, total = {}, 0
		for _, file in pairs(files_by_inode) do
			file.bytes = math.max(file.bytes, file.mapped or 0)
			files[#files + 1], total = file, total + file.bytes
		end
		table.sort(files, function(a, b) return a.bytes > b.bytes end)
		return files, total
	end

	local function measure_processes(process_ids)
		local measurement = { anonymous = 0, shared_memory = 0, graphics = 0, page_tables = 0, file_backed = 0, processes = {}, graphics_regions = {}, unreadable = {} }
		local file_ranges, graphics_clients = {}, {}
		for _, process_id in ipairs(process_ids) do
			local mappings = read_mappings(process_id)
			local name = (read_proc_file("/proc/" .. process_id .. "/comm") or "?"):gsub("\n", "")
			if not mappings then measurement.unreadable[#measurement.unreadable + 1] = name else
				local status = read_proc_file("/proc/" .. process_id .. "/status") or ""
				local process = { process_id = process_id, name = name, anonymous = 0, file_backed = 0, resident = 0, proportional = 0, mappings = {}, arguments = (read_proc_file("/proc/" .. process_id .. "/cmdline") or ""):gsub("%z", " "),
					page_tables = (tonumber(status:match("VmPTE:%s*(%d+)")) or 0) * 1024 }
				for _, mapping in ipairs(mappings) do
					local anonymous, resident = mapping.Anonymous or 0, mapping.Rss or 0
					process.resident, process.proportional = process.resident + resident, process.proportional + (mapping.Pss or 0)
					local kind = is_memory_file(mapping.path) and "shared memory" or mapping.path:find("^/") and "file" or "anonymous"
					process.anonymous = process.anonymous + anonymous
					if kind == "file" then
						local file_bytes = resident - anonymous
						process.file_backed = process.file_backed + file_bytes
						local key = mapping.device .. ":" .. mapping.inode .. ":" .. mapping.offset
						file_ranges[key] = math.max(file_ranges[key] or 0, file_bytes)
					end
					process.mappings[#process.mappings + 1] = { first = mapping.first, size = mapping.size, permissions = mapping.permissions, name = mapping.path, kind = kind, resident = resident, anonymous = anonymous }
				end
				for client_id, values in pairs(read_graphics_clients(process_id)) do
					graphics_clients[client_id] = values
				end
				process.graphics = sum_graphics(read_graphics_clients(process_id))
				measurement.anonymous, measurement.page_tables = measurement.anonymous + process.anonymous, measurement.page_tables + process.page_tables
				measurement.processes[#measurement.processes + 1] = process
			end
		end
		for _, bytes in pairs(file_ranges) do measurement.file_backed = measurement.file_backed + bytes end
		measurement.graphics, measurement.graphics_regions = sum_graphics(graphics_clients)
		measurement.graphics_clients = graphics_clients
		measurement.shared_files, measurement.shared_memory = find_memory_files(process_ids)
		measurement.total = measurement.anonymous + measurement.shared_memory + measurement.graphics + measurement.page_tables
		return measurement
	end

	return { list_process_ids = list_process_ids, read_quick_total = read_quick_total, measure_processes = measure_processes, read_proc_file = read_proc_file }
end
