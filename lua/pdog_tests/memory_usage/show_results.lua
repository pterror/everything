-- Shows what measure.lua measured.
--
--   bin/luajit lua/pdog_tests/memory_usage/show_results.lua SCRATCH_FOLDER/results/SCENARIO.jsonl...   a line for each measurement
--   bin/luajit lua/pdog_tests/memory_usage/show_results.lua SCRATCH_FOLDER/results/SCENARIO.jsonl --label LABEL   what the memory of each process consists of
--   bin/luajit lua/pdog_tests/memory_usage/show_results.lua SCRATCH_FOLDER/results/SCENARIO.LABEL.heap   the Lua memory: types, code by folder, and what keeps it
--
-- All sizes are in MiB.
local root = arg[0]:match("^(.*)/lua/pdog_tests/memory_usage/[^/]*$") or "."
local modules = dofile(root .. "/lua/sandbox.lua").modules(root .. "/lua/")
modules.install()
local plain_json = dofile(root .. "/lua/pdog_tests/memory_usage/plain_json.lua")(modules.require("web.json"))
local MAX_SHOWN_ROWS = 15
local ALLOCATOR_MEASUREMENT_NAMES = { "allocator_segment_bytes", "allocator_used_bytes", "allocator_used_large_block_bytes", "allocator_free_large_block_bytes" }

local function mebibytes(bytes) return bytes / 2 ^ 20 end

local function read_measurements(results_path)
	local measurements = {}
	for line in io.lines(results_path) do measurements[#measurements + 1] = plain_json.parse_plain_json(line) end
	return measurements
end

-- Returns lists of the tab-separated fields after the first one, by the first one.
local function read_heap_report(report_path)
	local rows_by_kind = {}
	for line in io.lines(report_path) do
		local fields = {}
		for field in (line .. "\t"):gmatch("(.-)\t") do fields[#fields + 1] = field end
		local kind = table.remove(fields, 1)
		rows_by_kind[kind] = rows_by_kind[kind] or {}
		table.insert(rows_by_kind[kind], fields)
	end
	return rows_by_kind
end

local function show_largest_first(amount_by_name, print_row)
	local names = {}
	for name in pairs(amount_by_name) do names[#names + 1] = name end
	table.sort(names, function(first, second) return amount_by_name[first] > amount_by_name[second] end)
	for index = 1, math.min(#names, MAX_SHOWN_ROWS) do print_row(names[index], amount_by_name[names[index]]) end
end

local function show_measurements(results_path)
	print(results_path)
	for _, measurement in ipairs(read_measurements(results_path)) do
		print(("  %-34s total %7.1f = anonymous %6.1f + shared %5.1f + graphics %6.1f + page tables %4.1f; files %5.1f; Lua %6.1f%s"):format(measurement.label, mebibytes(measurement.total), mebibytes(measurement.anonymous),
			mebibytes(measurement.shared_memory), mebibytes(measurement.graphics), mebibytes(measurement.page_tables), mebibytes(measurement.file_backed), mebibytes(measurement.lua_bytes_before_collection or 0), measurement.is_stable and "" or " (still changing)"))
		if measurement.allocator_segment_bytes then
			print(("  %-34s LuaJIT's allocator: %.1f in segments, %.1f of it in use; free blocks of at least 128 KiB: %.1f"):format("", mebibytes(measurement.allocator_segment_bytes),
				mebibytes(measurement.allocator_used_bytes), mebibytes(measurement.allocator_free_large_block_bytes)))
		end
	end
end

local function show_composition(results_path, label)
	for _, measurement in ipairs(read_measurements(results_path)) do
		if measurement.label == label then
			-- The heap report of this measurement tells which mappings have Lua objects, if there is one.
			local owner_by_first_address = {}
			local report_path = results_path:gsub("%.jsonl$", "") .. "." .. label:gsub("[^%w]+", "_") .. ".heap"
			local report_file = io.open(report_path, "rb")
			if report_file then
				report_file:close()
				for _, fields in ipairs(read_heap_report(report_path).mapping or {}) do owner_by_first_address[fields[1]] = fields[2] end
			end
			for _, process in ipairs(measurement.processes) do
				print(("%s: anonymous %.1f, files %.1f, page tables %.1f, graphics %.1f"):format(process.name, mebibytes(process.anonymous), mebibytes(process.file_backed), mebibytes(process.page_tables), mebibytes(process.graphics)))
				local resident_by_name = {}
				for _, mapping in ipairs(process.mappings) do
					local owner = process.name == "pdog" and owner_by_first_address[mapping.first]
					local name = mapping.name ~= "" and mapping.name:gsub("^.*/", "") or "anonymous " .. mapping.permissions .. (owner and ", " .. owner or "")
					resident_by_name[name] = (resident_by_name[name] or 0) + mapping.resident
				end
				show_largest_first(resident_by_name, function(name, bytes) if bytes >= 2 ^ 16 then print(("  %8.2f  %s"):format(mebibytes(bytes), name)) end end)
			end
			print("files in memory")
			for index, shared_file in ipairs(measurement.shared_files) do if index <= MAX_SHOWN_ROWS then print(("  %8.2f  %s"):format(mebibytes(shared_file.bytes), shared_file.name)) end end
			print("graphics")
			for region, bytes in pairs(measurement.graphics_regions) do print(("  %8.2f  %s"):format(mebibytes(bytes), region)) end
		end
	end
end

local function show_heap_report(report_path)
	local rows_by_kind = read_heap_report(report_path)
	print(report_path)
	for _, name in ipairs({ "lua_bytes_before_collection", "lua_bytes_after_collection" }) do print(("  %8.2f  %s"):format(mebibytes(rows_by_kind[name][1][1]), name)) end
	for _, name in ipairs(ALLOCATOR_MEASUREMENT_NAMES) do
		if rows_by_kind[name] then print(("  %8.2f  %s"):format(mebibytes(rows_by_kind[name][1][1]), name)) end
	end
	print("types")
	for _, fields in ipairs(rows_by_kind.type) do print(("  %8.2f  %s, %s"):format(mebibytes(fields[3]), fields[1], fields[2])) end
	print(("  %8.2f  machine code of %s traces, outside of Lua's memory"):format(mebibytes(rows_by_kind["machine code"][1][2]), rows_by_kind["machine code"][1][1]))
	local bytes_by_folder, debug_info_bytes, file_count = {}, 0, 0
	for _, fields in ipairs(rows_by_kind.code) do
		local folder = (fields[1]:match("^.*/lua/(.*)$") or fields[1]):match("^[^/]*")
		bytes_by_folder[folder] = (bytes_by_folder[folder] or 0) + tonumber(fields[3])
		debug_info_bytes, file_count = debug_info_bytes + tonumber(fields[5]), file_count + 1
	end
	print(("code of %d files, by folder; %.2f of it is debug information"):format(file_count, mebibytes(debug_info_bytes)))
	show_largest_first(bytes_by_folder, function(folder, bytes) print(("  %8.2f  %s"):format(mebibytes(bytes), folder)) end)
	print("what keeps it, by the shortest way from the registry")
	for _, fields in ipairs(rows_by_kind.tree) do
		print(("  %8.2f  %s%s (%s times, %s objects)"):format(mebibytes(fields[5]), (" "):rep(tonumber(fields[1])), fields[2]:gsub("%.%.%.%S*/lua/%.%./", ""):gsub("%.%.%.%S*/lua/", ""), fields[3], fields[4]))
	end
	print("weak tables with values that lead to their own keys, which are never garbage")
	for _, fields in ipairs(rows_by_kind["entries that keep their own weak key"] or {}) do print(("  %8.2f  %d entries of %s"):format(mebibytes(fields[2]), fields[1], fields[3])) end
end

local wanted_label = nil
for index = #arg, 1, -1 do if arg[index] == "--label" then wanted_label = table.remove(arg, index + 1) table.remove(arg, index) end end
for _, path in ipairs(arg) do
	if path:find("%.heap$") then show_heap_report(path) elseif wanted_label then show_composition(path, wanted_label) else show_measurements(path) end
end
