-- Describes the memory of the LuaJIT process that runs it: how much there is of each type of object, which source files the loaded code is from, which
-- references keep the objects, and which mappings of the process belong to Lua.
--
--   write_heap_report(path, detail). detail: "size": only the size of all Lua objects, garbage included, and of LuaJIT's allocator, without changing anything. "objects": also how much of that
--     isn't garbage, and everything about it. That takes seconds, and leaves the process with more memory than before
--
-- It reads the objects of the collector directly, with the layout of 64-bit LuaJIT 2.1 (lj_obj.h, LJ_GC64), and checks that layout first. Sizes of strings
-- are what the other types leave of the total.
local ffi = require("ffi")
local jit_util = require("jit.util")
local debug, string, io, collectgarbage, coroutine, math, table = debug, string, io, collectgarbage, coroutine, math, table
local getmetatable, rawget = debug.getmetatable, rawget
local next, type, tostring, tonumber, ipairs = next, type, tostring, tonumber, ipairs
-- lj_obj.h: ~LJ_T... of the types.
local STRING, UPVALUE, THREAD, PROTOTYPE, FUNCTION, TRACE, CDATA, TABLE, USERDATA = 4, 5, 6, 7, 8, 9, 10, 11, 12
local TYPE_NAMES = { [UPVALUE] = "upvalues", [THREAD] = "coroutines", [PROTOTYPE] = "function code", [FUNCTION] = "closures", [TRACE] = "traces", [CDATA] = "C data", [TABLE] = "tables", [USERDATA] = "userdata" }
local PROTOTYPE_SIZE = 104

local function read_uint8(address) return ffi.cast("uint8_t *", address)[0] end
local function read_uint32(address) return ffi.cast("uint32_t *", address)[0] end
local function read_uint64(address) return ffi.cast("uint64_t *", address)[0] end
local function address_from_object(object) return tonumber((string.format("%p", object))) end

local function read_lua_string(address)
	return ffi.string(ffi.cast("char *", address + 24), read_uint32(address + 20))
end

local function calculate_table_bytes(address)
	local array_bytes = read_uint32(address + 48) * 8
	local mask = read_uint32(address + 52)
	return 64 + array_bytes + (mask > 0 and (mask + 1) * 24 or 0), array_bytes
end

local function calculate_cdata_bytes(address)
	if read_uint8(address + 8) >= 128 then
		-- GCcdataVar: offset, extra, len
		local extra, length = ffi.cast("uint16_t *", address - 6)[0], read_uint32(address - 4)
		return extra + length
	end
	return 32
end

-- Writes what LuaJIT's allocator has from the kernel in its segments, and how much of that is in use. Blocks of LARGE_BLOCK_BYTES or more usually have mappings of their own, which
-- aren't included. The free blocks in a segment only go back to the kernel if they are at its end or if the whole segment is free. Layout: struct malloc_state in lj_alloc.c.
local LARGE_BLOCK_BYTES = 128 * 1024
local function write_allocator_segments(write_row)
	local global_state = tonumber(read_uint64(address_from_object(coroutine.create(function() end)) + 16))
	local allocator_state = read_uint64(global_state + 8)
	local free_end_block = read_uint64(allocator_state + 32)
	local segment, has_free_end_block = allocator_state + 840, false
	local segment_bytes, used_bytes, used_large_block_bytes, free_large_block_bytes = 0, 0, 0, 0
	while segment ~= 0 do
		local first_address, bytes_of_segment = read_uint64(segment), read_uint64(segment + 8)
		segment_bytes = segment_bytes + tonumber(bytes_of_segment)
		local block = first_address
		while block < first_address + bytes_of_segment - 16 do
			local size_and_flags = read_uint64(block + 8)
			local block_bytes = tonumber(size_and_flags) - tonumber(size_and_flags % 8)
			local is_used, is_large = size_and_flags % 4 >= 2, block_bytes >= LARGE_BLOCK_BYTES
			if block == free_end_block then has_free_end_block, is_used = true, false end
			-- The end of a segment
			if block_bytes < 16 then break end
			if is_used then used_bytes = used_bytes + block_bytes end
			if is_used and is_large then used_large_block_bytes = used_large_block_bytes + block_bytes end
			if not is_used and is_large then free_large_block_bytes = free_large_block_bytes + block_bytes end
			block = block + block_bytes
		end
		segment = read_uint64(segment + 16)
	end
	assert(has_free_end_block and used_bytes <= segment_bytes, "the layout of LuaJIT's allocator is another one")
	write_row("allocator_segment_bytes", segment_bytes)
	write_row("allocator_used_bytes", used_bytes)
	write_row("allocator_used_large_block_bytes", used_large_block_bytes)
	write_row("allocator_free_large_block_bytes", free_large_block_bytes)
end

local function write_heap_report(path, detail)
	local before = collectgarbage("count") * 1024
	local report = assert(io.open(path, "wb"))
	local function write_row(...) report:write(table.concat({ ... }, "\t"), "\n") end
	write_row("lua_bytes_before_collection", before)
	write_allocator_segments(write_row)
	if detail ~= "objects" then return report:close() end
	local mapping_lines = {}
	for mapping in io.lines("/proc/self/maps") do mapping_lines[#mapping_lines + 1] = mapping end
	collectgarbage()
	collectgarbage()
	write_row("lua_bytes_after_collection", collectgarbage("count") * 1024)

	collectgarbage("stop")
	local state = address_from_object(coroutine.create(function() end))
	local global_state = tonumber(read_uint64(state + 16))
	local total = tonumber(read_uint64(global_state + 16))
	assert(math.abs(total - collectgarbage("count") * 1024) < 4096, "the layout of LuaJIT's objects is another one")

	-- All objects except strings are in one list. First copied, as this function adds objects at its beginning.
	local capacity, count = 2 ^ 22, 0
	local addresses = ffi.new("uint64_t[?]", capacity)
	local address = read_uint64(global_state + 40)
	while address ~= 0 and count < capacity do
		addresses[count], count = address, count + 1
		address = read_uint64(address)
	end
	local bytes_by_type, count_by_type, code_by_file, occupied_page_by_number = {}, {}, {}, {}
	local array_bytes, large_cdata = 0, {}
	local function add(kind, bytes)
		bytes_by_type[kind], count_by_type[kind] = (bytes_by_type[kind] or 0) + bytes, (count_by_type[kind] or 0) + 1
	end
	for index = 0, count - 1 do
		local object = addresses[index]
		local object_number = tonumber(object)
		local kind = read_uint8(object + 9)
		occupied_page_by_number[math.floor(object_number / 65536)] = true
		if kind == TABLE then
			local bytes, own_array_bytes = calculate_table_bytes(object)
			array_bytes = array_bytes + own_array_bytes
			add(kind, bytes)
		elseif kind == PROTOTYPE then
			local bytes, bytecode = read_uint32(object + 56), read_uint32(object + 12) * 4
			local line_info = read_uint64(object + 80)
			local debug_bytes = line_info ~= 0 and bytes - tonumber(line_info - object) or 0
			local name = read_lua_string(read_uint64(object + 64))
			local file = code_by_file[name] or { functions = 0, bytes = 0, bytecode = 0, debug_info = 0 }
			code_by_file[name] = file
			file.functions, file.bytes, file.bytecode, file.debug_info = file.functions + 1, file.bytes + bytes, file.bytecode + bytecode, file.debug_info + debug_bytes
			add(kind, bytes)
		elseif kind == FUNCTION then add(kind, 40 + 8 * read_uint8(object + 11))
		elseif kind == CDATA then
			local bytes = object_number ~= tonumber(ffi.cast("uint64_t", addresses)) - 16 and calculate_cdata_bytes(object) or 0
			add(kind, bytes)
			if bytes >= 65536 then large_cdata[#large_cdata + 1] = bytes end
		elseif kind == THREAD then add(kind, 104 + 8 * read_uint32(object + 88))
		elseif kind == UPVALUE then add(kind, 48)
		elseif kind == TRACE then add(kind, 0)
		else add(kind, 48) end
	end
	local trace_bytes, machine_code_bytes, trace_count = 0, 0, 0
	for index = 1, 65535 do
		local info = jit_util.traceinfo(index)
		if info then
			trace_count, trace_bytes = trace_count + 1, trace_bytes + 120 + 8 * (info.nins + info.nk) + 12 * info.nexit
			local code, code_address = jit_util.tracemc(index)
			if code then
				machine_code_bytes = machine_code_bytes + #code
				occupied_page_by_number["code " .. math.floor((code_address < 0 and code_address + 2 ^ 32 or code_address) / 65536)] = true
			end
		end
	end
	bytes_by_type[TRACE] = trace_bytes
	local known = 0
	for kind, name in next, TYPE_NAMES do
		known = known + (bytes_by_type[kind] or 0)
		write_row("type", name, count_by_type[kind] or 0, bytes_by_type[kind] or 0)
	end
	write_row("type", "strings and the rest", 0, total - known)
	write_row("array part of tables", array_bytes)
	write_row("machine code", trace_count, machine_code_bytes)
	table.sort(large_cdata, function(a, b) return a > b end)
	for index, bytes in ipairs(large_cdata) do if index <= 40 then write_row("large C data", bytes) end end
	for name, file in next, code_by_file do write_row("code", name, file.functions, file.bytes, file.bytecode, file.debug_info) end

	-- Mappings in which an object or compiled code is. They are those from before the report, which allocates memory itself.
	for _, mapping in ipairs(mapping_lines) do
		local first, last, permissions, name = mapping:match("^(%x+)%-(%x+) (%S+) %S+ %S+ %d+%s*(.*)$")
		if name == "" then
			local owner = permissions:find("x") and "compiled code" or nil
			for page = math.floor(tonumber(first, 16) / 65536), math.floor((tonumber(last, 16) - 1) / 65536) do
				if owner then break end
				owner = occupied_page_by_number[page] and "Lua objects" or nil
			end
			write_row("mapping", first, owner or "other")
		end
	end

	-- Breadth first from the registry, so that each object belongs to the shortest way that leads to it.
	local objects, parents, labels, sizes, seen = {}, {}, {}, {}, {}
	local object_count = 0
	local function add_reached_object(object, parent, label, always)
		local kind = type(object)
		if kind ~= "table" and kind ~= "function" and kind ~= "string" and kind ~= "cdata" and kind ~= "thread" and kind ~= "userdata" then return end
		if kind == "cdata" then
			local key = "cdata " .. address_from_object(object)
			if seen[key] then return end
			seen[key] = true
		elseif seen[object] and not always then return else seen[object] = true end
		object_count = object_count + 1
		objects[object_count], parents[object_count], labels[object_count] = object, parent, label
	end
	for _, own in ipairs({ objects, parents, labels, sizes, seen, code_by_file, bytes_by_type, count_by_type, occupied_page_by_number, large_cdata, TYPE_NAMES, addresses }) do seen[own] = true end
	add_reached_object(debug.getregistry(), 0, "registry")
	-- The functions that are running, such as the app's main function, and their local variables aren't in the registry.
	local running_objects = {}
	seen[running_objects] = true
	for level = 2, 200 do
		local info = debug.getinfo(level, "f")
		if not info then break end
		running_objects[#running_objects + 1] = { object = info.func, label = "running" }
		for number = 1, 250 do
			local name, value = debug.getlocal(level, number)
			if not name then break end
			running_objects[#running_objects + 1] = { object = value, label = "local " .. name }
		end
	end
	for _, running in ipairs(running_objects) do
		seen[running] = true
		add_reached_object(running.object, 1, running.label)
	end
	local prototypes = {}
	-- Calls visit(object, label) for each object that this one refers to, and visit_weak_entry(key, value, label) for each entry of a table with weak keys. Returns the size of the object.
	local function visit_references(object, visit, visit_weak_entry)
		local kind = type(object)
		if kind == "string" then return 24 + #object + 1
		elseif kind == "table" then
			local metatable = getmetatable(object)
			local mode = metatable and rawget(metatable, "__mode")
			mode = type(mode) == "string" and mode or ""
			if metatable then visit(metatable, "metatable") end
			for key, value in next, object do
				local label = type(key) == "string" and #key < 60 and key or type(key) == "number" and "[]" or "[" .. type(key) .. "]"
				if mode == "k" then visit_weak_entry(key, value, label)
				else
					if not mode:find("k") then visit(key, "key") end
					if not mode:find("v") then visit(value, label) end
				end
			end
			return (calculate_table_bytes(ffi.cast("uint64_t", address_from_object(object))))
		elseif kind == "function" then
			local info = debug.getinfo(object, "Su")
			local bytes = 40 + 8 * info.nups
			for number = 1, info.nups do
				local name, value = debug.getupvalue(object, number)
				visit(value, "^" .. tostring(name))
			end
			if info.what ~= "C" then
				local code = read_uint64(ffi.cast("uint64_t", address_from_object(object)) + 32) - PROTOTYPE_SIZE
				local key = tostring(code)
				if not prototypes[key] then
					prototypes[key] = true
					bytes = bytes + read_uint32(code + 56)
				end
				visit(debug.getfenv(object), "environment")
			end
			return bytes
		elseif kind == "cdata" then return calculate_cdata_bytes(ffi.cast("uint64_t", address_from_object(object)) - 16)
		elseif kind == "thread" then
			for level = 0, 200 do
				if not debug.getinfo(object, level, "f") then break end
				for number = 1, 250 do
					local name, value = debug.getlocal(object, level, number)
					if not name then break end
					visit(value, "local " .. name)
				end
				visit(debug.getinfo(object, level, "f").func, "running")
			end
			return 1000
		end
		local metatable = getmetatable(object)
		if metatable then visit(metatable, "metatable") end
		return 48
	end
	local index = 0
	local weak_tables = {}
	seen[prototypes], seen[weak_tables] = true, true
	while index < object_count do
		index = index + 1
		local object = objects[index]
		local has_weak_entries = false
		sizes[index] = visit_references(object, function(child, label) add_reached_object(child, index, label) end, function(_, value, label)
			has_weak_entries = true
			add_reached_object(value, index, label)
		end)
		if has_weak_entries then weak_tables[#weak_tables + 1] = index end
		if type(object) == "function" then
			local info = debug.getinfo(object, "S")
			labels[index] = labels[index] .. "()" .. (info.what ~= "C" and " " .. info.short_src .. ":" .. info.linedefined or "")
		end
	end
	-- The stack of the running program is a root, too.
	local totals, counts = {}, {}
	for number = 1, object_count do totals[number], counts[number] = sizes[number], 1 end
	for number = object_count, 2, -1 do
		local parent = parents[number]
		if parent > 0 then totals[parent], counts[parent] = totals[parent] + totals[number], counts[parent] + counts[number] end
	end
	write_row("reached", object_count, totals[1])
	-- Objects under the same path are added up: all elements of a list, for example.
	local function write_children(members, depth, label)
		local bytes, number_of_objects = 0, 0
		for _, member in ipairs(members) do bytes, number_of_objects = bytes + totals[member], number_of_objects + counts[member] end
		if bytes < 150000 or depth > 40 then return end
		write_row("tree", depth, label, #members, number_of_objects, bytes)
		local is_member, groups, order = {}, {}, {}
		for _, member in ipairs(members) do is_member[member] = true end
		for number = members[1] + 1, object_count do
			if is_member[parents[number]] then
				local child_label = labels[number]
				if not groups[child_label] then groups[child_label], order[#order + 1] = { bytes = 0 }, child_label end
				local group = groups[child_label]
				group[#group + 1], group.bytes = number, group.bytes + totals[number]
			end
		end
		table.sort(order, function(a, b) return groups[a].bytes > groups[b].bytes end)
		for _, child_label in ipairs(order) do if groups[child_label].bytes >= 150000 then write_children(groups[child_label], depth + 1, child_label) end end
	end
	write_children({ 1 }, 0, "registry")

	-- LuaJIT keeps the value of an entry with a weak key as long as the table, so if the value refers to the key, the entry is never removed. Finds such entries: marks everything again, but the
	-- value of a weak key only once its key is marked by something else.
	local marked = {}
	local number_by_cdata_key = {}
	for number = 1, object_count do
		local object = objects[number]
		if type(object) == "cdata" then number_by_cdata_key["cdata " .. address_from_object(object)] = number end
	end
	local function get_mark_key(object) return type(object) == "cdata" and "cdata " .. address_from_object(object) or object end
	local function is_collected_by_reference(object)
		local kind = type(object)
		return kind == "table" or kind == "function" or kind == "cdata" or kind == "thread" or kind == "userdata"
	end
	local unmarked_entries, marking_stack = {}, {}
	seen[marked], seen[unmarked_entries], seen[marking_stack], seen[number_by_cdata_key] = true, true, true, true
	local marked_bytes = 0
	local function mark(object)
		local kind = type(object)
		if kind ~= "string" and not is_collected_by_reference(object) then return end
		local mark_key = get_mark_key(object)
		-- What the first pass hasn't reached belongs to this report.
		if marked[mark_key] or not seen[mark_key] then return end
		marked[mark_key] = true
		marking_stack[#marking_stack + 1] = object
	end
	local function mark_everything_on_stack()
		while #marking_stack > 0 do
			local object = table.remove(marking_stack)
			local own_table = object
			marked_bytes = marked_bytes + visit_references(object, mark, function(key, value, label)
				if is_collected_by_reference(key) and not marked[get_mark_key(key)] then unmarked_entries[#unmarked_entries + 1] = { weak_table = own_table, key = key, value = value, label = label }
				else mark(value) end
			end)
		end
	end
	local function mark_values_of_marked_keys()
		local has_changed = true
		while has_changed do
			has_changed = false
			local still_unmarked = {}
			for _, entry in ipairs(unmarked_entries) do
				if marked[get_mark_key(entry.key)] then
					mark(entry.value)
					has_changed = true
				else still_unmarked[#still_unmarked + 1] = entry end
			end
			unmarked_entries = still_unmarked
			mark_everything_on_stack()
		end
	end
	for _, own in ipairs({ objects, parents, labels, sizes, seen }) do marked[own] = true end
	mark(debug.getregistry())
	for _, running in ipairs(running_objects) do mark(running.object) end
	mark_everything_on_stack()
	mark_values_of_marked_keys()
	local leaks = {}
	while #unmarked_entries > 0 do
		local entry = table.remove(unmarked_entries)
		local bytes_before = marked_bytes
		mark(entry.value)
		mark_everything_on_stack()
		mark_values_of_marked_keys()
		-- If the value doesn't lead to the key, something else keeps it that isn't visible here, such as compiled code.
		if marked[get_mark_key(entry.key)] then
			local leak = leaks[entry.weak_table] or { entries = 0, bytes = 0 }
			leaks[entry.weak_table] = leak
			leak.entries, leak.bytes = leak.entries + 1, leak.bytes + marked_bytes - bytes_before
		end
	end
	for _, number in ipairs(weak_tables) do
		local leak = leaks[objects[number]]
		if leak then
			local path, ancestor = {}, number
			while ancestor > 0 and #path < 12 do
				table.insert(path, 1, labels[ancestor])
				ancestor = parents[ancestor]
			end
			write_row("entries that keep their own weak key", leak.entries, leak.bytes, table.concat(path, " > "))
		end
	end
	collectgarbage("restart")
	report:close()
end

return write_heap_report
