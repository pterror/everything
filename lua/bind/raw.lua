-- The only file that uses the FFI for checked code, and the only one of lua/bind that isn't type-checked, because C
-- values have no types (docs/c.md, "Security"). A mistake here can corrupt memory. So it only contains what needs the FFI,
-- and makes no decisions: core.lua decides, and lua/pdog_tests/bind attacks both.
--
-- raw(outside) -> core.lua's Raw, with its types. outside: see core.lua
--
-- Everything here relies on these facts:
--   * Lua code can't access a cell or an address: they are in fields that no type mentions.
--   * LuaJIT takes floating-point numbers from C unchanged, but uses the bits of some NaNs to represent nil and its own
--     pointers. So the bits are checked before one is read from memory or given to C to read. NaNs that C calculates
--     are harmless; only C code that reinterprets bytes as numbers, such as from a file, must check them itself.
--   * An address is read from its object in the same expression that passes it to C. LuaJIT can free an object as soon as
--     nothing references it, even if its address is still in a local.
return function(outside)
	local ffi, uncompiled = outside.ffi, outside.uncompiled
	local cast, C_string, copy = ffi.cast, ffi.string, ffi.copy
	local floor, tonumber, type = math.floor, tonumber, type
	local refuse = outside.require("bind.argument_checks").refuse

	local system = outside.require(ffi.os == "Windows" and "bind.raw_windows" or "bind.raw_linux")(ffi)

	-- The `core` argument of generated wrappers.
	local tools = { none = {}, errno = system.errno, last_errno = system.last_errno }
	-- handles: with weak keys and values
	local raw = { tools = tools, uncompiled = uncompiled, handles = setmetatable({}, { __mode = "kv" }) }
	-- give() -> functions by name. A function, because checked code has no type for a table of arbitrary functions.
	function raw.add_tools(give)
		for name, value in pairs(give()) do
			tools[name] = value
		end
	end

	local function weak() return setmetatable({}, { __mode = "k" }) end
	-- State for the functions of data/c/kept/vulkan.lua, by cell. pending: the fences that were submitted. sizes: of
	-- memory that isn't mapped. memories: their number. devices: the device of each object, as a number
	tools.card = { memories = 0, devices = weak(), pending = weak(), sizes = weak() }

	-- The device that all of these belong to, as Vulkan requires. nil for objects that exist before a device.
	function tools.card.whose(label, held)
		local whose
		for i = 1, #held do
			local own = tools.card.devices[held[i]]
			if own and whose and own ~= whose then error(label .. ": these belong to different devices", 3) end
			whose = own or whose
		end
		return whose
	end
	local count = 0
	function tools.card.belongs(handle, whose)
		if not whose then
			count = count + 1
			whose = count
		end
		tools.card.devices[handle.cell] = whose
		return handle
	end

	-- Addresses --------------------------------------------------------------------------------------------------------

	function raw.number_of(pointer)
		return type(pointer) == "number" and pointer or tonumber(cast("uintptr_t", pointer))
	end

	local one_byte = ffi.typeof("char[1]")
	-- An object that is collected together with its owner, and then calls f.
	function raw.guard(f)
		return ffi.gc(one_byte(), f)
	end
	function raw.unguard(guard)
		ffi.gc(guard, nil)
	end

	function raw.copy(memory, address, count)
		copy(memory.p, address, count)
	end
	function raw.copy_out(address, memory, count)
		copy(address, memory.p, count)
	end
	function raw.clear(memory, count)
		ffi.fill(memory.p, count)
	end
	function raw.set_pointer_field(memory, field_name, address)
		memory.p[0][field_name] = address
	end
	-- Reads a field of the struct at an address.
	function raw.field(layout, address, name)
		return tonumber(cast(layout.pointer, address)[name])
	end
	function raw.string_of(address, count)
		return C_string(address, count)
	end
	-- The address of an element, plus an offset in bytes.
	function raw.place(memory, index, offset)
		return cast("char *", memory.p + index) + offset
	end
	function raw.put(place, text, room)
		ffi.fill(place, room)
		copy(place, text, #text)
	end

	-- A String from a C string, or nil for NULL.
	function tools.string_at(address)
		if address ~= nil then
			return C_string(address)
		end
	end

	-- The same for a string that C created for the caller. release: the Ending for it
	function tools.string_at_and_release(address, release)
		if address == nil then
			return nil
		end
		local is_copied, text_or_error = pcall(C_string, address)
		release.call(tools.unconst(address))
		if not is_copied then
			error(text_or_error, 0)
		end
		return text_or_error
	end

	-- Frees what C allocated after pcall has copied it, and returns the copy or raises what the copying raised.
	function tools.release_address_after_copy(release, address, is_copied, copy_or_error)
		release.call(tools.unconst(address))
		if not is_copied then
			error(copy_or_error, 0)
		end
		return copy_or_error
	end

	-- `count` bytes from C as a String.
	function tools.string_of(address, count)
		if count < 0 then error("C returned a negative length", 3) end
		return C_string(address, count)
	end
	-- The address in a String, which has to stay alive as long as the address is used. offset: from 0 to its length
	function tools.address_at_offset_in_string(text, offset)
		return cast("const char *", text) + offset
	end
	-- How many bytes after `base` an address from C is. base: a String, or the address of a memory. size: of it
	function tools.offset_in(label, address, base, size)
		local at = tonumber(cast("intptr_t", address) - cast("intptr_t", cast("const char *", base)))
		if not (at >= 0 and at <= size) then
			error(label .. ": C returned an address outside of what was passed", 3)
		end
		return at
	end

	-- Values that C passes ---------------------------------------------------------------------------------------------

	-- An entry of `library.ids`, for handle_ids.lua. describe: { name, type, size }; check(value): the library's function
	function raw.id_kind(library, describe, check)
		local own_type = library.type(describe.type)
		local kind = { name = describe.name, owner = library, known = setmetatable({}, { __mode = "v" }), size = describe.size,
			array = ffi.typeof("$[1]", own_type), pointer = ffi.typeof("$ *", own_type), zero = ("\0"):rep(describe.size) }
		function kind.is_there(value)
			local result = check(value)
			return result ~= 0 and result ~= false
		end
		-- [0] of a struct returns a reference, which doesn't keep the array alive.
		kind.scratch, kind.zeros = kind.array(), kind.array()
		kind.none = kind.zeros[0]
		return kind
	end
	-- The id in C's memory. The value is copied and lives as long as the id.
	local function id_at(kind, place)
		local address = cast(kind.pointer, place)
		local key = C_string(address, kind.size)
		local known = kind.known[key]
		if known then
			return known, key
		end
		local own = kind.array()
		copy(own, address, kind.size)
		local id = tools.new(kind, key, own[0])
		id.base = own
		return id, key
	end
	tools.id_at = id_at
	-- The same for a value that C returned or passed.
	local function id_of(kind, value)
		kind.scratch[0] = value
		return id_at(kind, kind.scratch)
	end
	tools.id_of = id_of
	-- nil if all bytes are 0 and the library says that this isn't a valid id.
	function tools.id_or_nil(kind, value)
		local id, key = id_of(kind, value)
		return (key ~= kind.zero or kind.is_there(id.value)) and id or nil
	end
	-- The id that a field has, or nil if it's all zeros.
	function tools.get_id(kind, place)
		local id, key = id_at(kind, place)
		return key ~= kind.zero and id or nil
	end
	-- Whether a field contains a valid id. is_optional: or only zeros
	function tools.has_id(kind, place, is_optional)
		local address = cast(kind.pointer, place)
		return is_optional and C_string(address, kind.size) == kind.zero or kind.is_there(address[0])
	end
	function tools.load(pointer, place)
		return cast(pointer, place)[0]
	end
	function tools.load_id(kind, place)
		return cast(kind.pointer, place)[0]
	end
	function tools.store_id(kind, place, id)
		cast(kind.pointer, place)[0] = id and id.value or kind.none
	end

	-- 64 bits as two Numbers.
	local uint64_t = ffi.typeof("uint64_t")
	function tools.low(value)
		return tonumber(cast(uint64_t, value) % 0x100000000ULL)
	end
	function tools.high(value)
		return tonumber(cast(uint64_t, value) / 0x100000000ULL)
	end
	function tools.bits(low, high)
		return cast(uint64_t, high) * 0x100000000ULL + cast(uint64_t, low)
	end
	-- A Number in place of an address that C only passes back.
	function tools.handed(value)
		return cast("void *", cast("uintptr_t", value))
	end
	function tools.handed_back(value)
		return tonumber(cast("uintptr_t", value))
	end

	-- Assembles a struct that a callback received in pieces: a list of { offset, type }.
	local function put_pieces(address, pieces, ...)
		for index, piece in ipairs(pieces) do
			cast(piece.pointer, address + piece[1])[0] = (select(index, ...))
		end
	end
	function tools.pieces(list)
		for _, piece in ipairs(list) do
			piece.pointer = ffi.typeof(piece[2] .. " *")
		end
		return list
	end
	function tools.id_from(kind, pieces, ...)
		-- The last piece may be smaller than the type in which it's passed.
		local room = ffi.new("uint8_t[32]")
		put_pieces(cast("uint8_t *", room), pieces, ...)
		return (id_at(kind, room))
	end
	function tools.value_from(layout, pieces, ...)
		local memory = raw.core.allocate(layout, 1)
		put_pieces(cast("uint8_t *", memory.p), pieces, ...)
		return memory
	end
	-- A struct that C returned by value.
	function tools.value(layout, value, library)
		local memory = raw.core.allocate(layout, 1)
		memory.p[0] = value
		if layout.links then
			raw.core.fetch(memory, library)
		end
		return memory
	end
	-- An object whose struct is in our own memory.
	function tools.own(type_, value)
		local own = ffi.new(ffi.typeof("$[1]", type_))
		own[0] = value
		return own
	end
	-- A NULL-terminated array of strings. Only valid while `texts` is referenced.
	function tools.text_list(texts)
		local count = 0
		for index in ipairs(texts) do
			count = index
		end
		local list = ffi.new("const char *[?]", count + 1)
		for index = 1, count do
			list[index - 1] = texts[index]
		end
		return list
	end
	-- The address of a text for a field.
	function raw.text_address(text)
		return cast("void *", cast("const char *", text))
	end
	-- An element of a memory of numbers, or a field of one of its structs. Only call it after `check` has accepted the numbers.
	function raw.number_at(memory, index, name)
		local element = memory.p[index]
		return tonumber(name and element[name] or element)
	end
	function raw.is_null(address)
		return address == nil
	end

	raw.string_at = tools.string_at

	-- Computes the address of a field from an access of fields.lua, without its type. Returns nil if an address on the way is NULL.
	local function place_at(path)
		local steps = {}
		for kind, count in path:gmatch("([+#>])(%d*)") do
			steps[#steps + 1] = { kind = kind, count = tonumber(count) }
		end
		return function(object, ...)
			local at, index = cast("uint8_t *", object), 0
			for _, step in ipairs(steps) do
				if step.kind == "+" then
					at = at + step.count
				elseif step.kind == "#" then
					index = index + 1
					at = at + (select(index, ...)) * step.count
				else
					at = cast("uint8_t **", at)[0]
					if at == nil then
						return nil
					end
				end
			end
			return at
		end
	end
	-- access -> read(address of the object, indexes...) -> the field's value, or its address if the access has no type.
	-- "int32_t*8=int64_t +64": 8 numbers, copied to an array of the larger type
	function tools.reader(access)
		local type, path = access:match("^(.*) (.*)$")
		local find = place_at(path)
		if type == "" then
			return find
		end
		local from, count, to = type:match("^(.-)%*(%d+)=(.*)$")
		if from then
			-- A new array for each call, because another call can begin inside a callback.
			local source, room = ffi.typeof(from .. " *"), ffi.typeof(to .. "[" .. count .. "]")
			return function(object)
				local numbers, copy = cast(source, find(object)), room()
				for index = 0, tonumber(count) - 1 do
					copy[index] = numbers[index]
				end
				return copy
			end
		end
		local pointer = ffi.typeof(type .. " *")
		local read = type == "float" and tools.read_float32 or type == "double" and tools.read_float64
		return function(...)
			local at = find(...)
			if at == nil then
				return nil
			end
			return read and read(at, 0) or cast(pointer, at)[0]
		end
	end
	function tools.writer(access)
		local type, path = access:match("^(.*) (.*)$")
		local find, pointer = place_at(path), ffi.typeof(type .. " *")
		return function(object, value)
			cast(pointer, find(object))[0] = value
		end
	end
	-- For C functions that take a pointer to an address: `placed` creates that pointer, and ending_at wraps a function that ends an object that way.
	local one_address = ffi.typeof("void *[1]")
	function tools.placed(address)
		return one_address(cast("void *", address))
	end
	-- For passing a text that C created to the function that ends it, which takes it without `const`.
	function tools.unconst(address)
		return cast("void *", address)
	end
	function raw.ending_at(call)
		return function(address)
			call(tools.placed(address))
		end
	end
	-- Runs f, and if it raises an error, after().
	function raw.attempt(f, after)
		local ok, why = pcall(f)
		if not ok then
			after()
			error(why, 0)
		end
	end

	-- Keeps a value alive as long as the cell.
	function raw.anchor(cell, value)
		cell.anchor = value
	end

	-- Structs that C only reads or fills during one call ---------------------------------------------------------------

	-- They are allocated one after the other in blocks that are kept until the next call starts, because an address in one of
	-- them doesn't keep another one alive.
	local BLOCK = 65536
	local blocks, block, used = {}, nil, 0
	function tools.scratch_start()
		blocks, used = { block or ffi.new("uint64_t[?]", BLOCK / 8) }, 0
		block = blocks[1]
	end
	local function room_for(size)
		if size > BLOCK / 4 then
			local own = ffi.new("uint64_t[?]", math.ceil(size / 8))
			blocks[#blocks + 1] = own
			return cast("uint8_t *", own)
		elseif used + size > BLOCK then
			block, used = ffi.new("uint64_t[?]", BLOCK / 8), 0
			blocks[#blocks + 1] = block
		end
		local place = cast("uint8_t *", block) + used
		used = used + math.ceil(size / 8) * 8
		return place
	end
	function tools.struct(library, name)
		local own_type = library.type(name)
		return { size = ffi.sizeof(own_type), pointer = ffi.typeof("$ *", own_type) }
	end
	-- `count` structs, all zeros.
	function tools.scratch(struct, count)
		local place = room_for(struct.size * count)
		ffi.fill(place, struct.size * count)
		return cast(struct.pointer, place)
	end
	-- An address field in such a struct, for pointers to pointers.
	function tools.structs(struct, address)
		return cast(struct.pointer, address)
	end
	function tools.scratch_text(text)
		local place = room_for(#text + 1)
		copy(place, text, #text + 1)
		return place
	end
	function tools.scratch_bytes(memory)
		local place = room_for(memory.length)
		copy(place, memory.p, memory.length)
		return place
	end

	-- Vulkan returns the addresses of its functions itself, most of them only for an instance. Drivers
	-- have a separate function for that, and must first be told the version of their interface:
	-- https://github.com/KhronosGroup/Vulkan-Loader/blob/main/docs/LoaderDriverInterface.md. library.root: the instance, or nil
	local DRIVER_INTERFACE = 5
	local function finder(library)
		local is_driver, find = pcall(library.find, "get_from_driver")
		if not is_driver then
			return library.find("get_from_loader")
		end
		local can_agree, agree = pcall(library.find, "agree_on_version")
		if can_agree and agree(ffi.new("uint32_t[1]", DRIVER_INTERFACE)) ~= 0 then
			error("this driver needs a different version of the Vulkan loader", 0)
		end
		return find
	end
	function tools.through(library, name, own_type)
		local f
		return function(...)
			if not f then
				library.finder = library.finder or finder(library)
				local address = library.finder(library.root, name)
				if address == nil then
					error("this driver has no " .. name, 0)
				end
				f = cast(own_type, address)
			end
			return f(...)
		end
	end

	-- Floating-point numbers -------------------------------------------------------------------------------------------

	local words_at, float_at, double_at = ffi.typeof("const int32_t *"), ffi.typeof("const float *"), ffi.typeof("const double *")
	local bytes_at, band, NAN = ffi.typeof("const uint8_t *"), bit.band, 0 / 0
	-- The only NaNs that C may read are LuaJIT's own and the processor's default, 0x7fc00000 and 0xffc00000.
	local function is_float32(p, i)
		local word = band(cast(words_at, p)[i], 0x7fffffff)
		return word <= 0x7fc00000 and (word <= 0x7f800000 or word == 0x7fc00000)
	end
	local function is_float64(p, i)
		local words = cast(words_at, p)
		local low, high = words[2 * i], band(words[2 * i + 1], 0x7fffffff)
		return high < 0x7ff00000 or low == 0 and (high == 0x7ff00000 or high == 0x7ff80000)
	end
	local function read_float32(p, i)
		return is_float32(p, i) and tonumber(cast(float_at, p)[i]) or NAN
	end
	local function read_float64(p, i)
		return is_float64(p, i) and tonumber(cast(double_at, p)[i]) or NAN
	end
	-- offset: in bytes, from an address
	function tools.is_float32(p, offset) return is_float32(cast(bytes_at, p) + offset, 0) end
	function tools.is_float64(p, offset) return is_float64(cast(bytes_at, p) + offset, 0) end
	function tools.read_float32(p, offset) return read_float32(cast(bytes_at, p) + offset, 0) end
	function tools.read_float64(p, offset) return read_float64(cast(bytes_at, p) + offset, 0) end

	-- Memory -----------------------------------------------------------------------------------------------------------

	local NO_LINKS = {}
	-- base: keeps the bytes alive.
	local function new_memory(layout, p, size, base, store)
		return setmetatable({ layout = layout, p = p, length = size, base = base, store = store, links = layout.links and {} or NO_LINKS },
			layout.class)
	end

	-- Memory at an address from C.
	function raw.memory_at(layout, address, size, base, store)
		return new_memory(layout, cast(layout.pointer, address), size, base, store)
	end
	-- A new one, all zeros.
	function raw.new_memory(layout, size, store)
		-- One element more, so that the address of an empty one is ours too.
		local base = layout.array(size + 1)
		store.anchor = base
		return new_memory(layout, cast(layout.pointer, base), size, base, store)
	end
	-- One struct whose size in bytes differs from its declaration.
	function raw.new_whole(layout, extent, store)
		local base = ffi.new("uint8_t[?]", math.max(extent, layout.size))
		store.anchor = base
		return new_memory(layout, cast(layout.pointer, base), 1, base, store)
	end
	-- Allocates the memory of this layout as words(size) 64-bit words, for layouts that aren't arrays.
	function raw.set_array(layout, words)
		layout.array = function(size)
			return ffi.new("uint64_t[?]", words(size))
		end
	end

	-- The address and size of a memory of UInt32s, and whether it may be written, for code that accesses it without a wrapper
	-- of C: lua/vector_operations. nil for anything else.
	function raw.find_uint32_memory_address(value)
		if type(value) == "table" and value.layout == raw.plain.UInt32s then
			return value.p, value.length, value.store.count == 0
		end
		return nil, nil, nil
	end
	-- The same for Bytes, which are only read, and whether they are in the same memory as `other_memory`, which has to be a memory.
	function raw.find_bytes_memory_address(value, other_memory)
		if type(value) == "table" and value.layout == raw.plain.Bytes then
			return value.p, value.length, value.store == other_memory.store
		end
		return nil, nil, nil
	end

	-- The methods of all layouts.
	local function add_common(class, layout)
		class.__index = class
		function class:size()
			return self.length
		end
		if layout.links or layout.records then
			return
		end
		function class:subarray(from, count)
			from, count = tools.range(self, from, count)
			-- `base` is the whole memory, so that it and its guard live as long as this part.
			return new_memory(layout, self.p + from, count, self, self.store)
		end
		function class:copy(to, source, from, count)
			if type(source) ~= "table" or source.layout ~= layout then
				refuse(layout.name, "another one", source)
			end
			from, count = tools.range(source, from, count)
			to = tools.range(self, to, count)
			tools.writable(self)
			-- The ranges may overlap.
			system.move(self.p + to, source.p + from, count * layout.size)
		end
	end

	-- The methods for memory of numbers.
	local function add_plain(class, layout, bytes)
		local exact = layout.wide and tools.exact
		function class:get(i)
			if not (i >= 0 and i < self.length) then
				tools.out_of_range(self, i)
			end
			return self.p[i]
		end
		if exact then
			function class:get(i)
				if not (i >= 0 and i < self.length) then
					tools.out_of_range(self, i)
				end
				return exact(self.p[i])
			end
		end
		local read_float = layout.name == "Floats" and read_float32 or layout.name == "Doubles" and read_float64
		local is_float = layout.name == "Floats" and is_float32 or is_float64
		if read_float then
			function class:get(i)
				if not (i >= 0 and i < self.length) then
					tools.out_of_range(self, i)
				end
				return read_float(self.p, floor(i))
			end
			function layout.check(label, memory)
				for i = 0, memory.length - 1 do
					if not is_float(memory.p, i) then
						error(label .. ": element " .. i .. " isn't a number, but a NaN with extra bits", 3)
					end
				end
			end
		end
		function class:set(i, v)
			if self.store.count ~= 0 then
				tools.writable(self)
			end
			if not (i >= 0 and i < self.length) then
				tools.out_of_range(self, i)
			end
			self.p[i] = v
		end
		function class:fill(from, count, v)
			from, count = tools.range(self, from, count)
			tools.writable(self)
			local p = self.p
			for i = from, from + count - 1 do
				p[i] = v
			end
		end
		function class:bytes()
			tools.unshared(self)
			return new_memory(bytes, cast(bytes.pointer, self.p), self.length * layout.size, self, self.store)
		end
		if layout == bytes then
			function class:text(from, count)
				from, count = tools.range(self, from, count)
				return C_string(self.p + from, count)
			end
			-- The same as `part`, but memory.lua gives it a read-only type.
			class.view = class.subarray
			function class:write_string(to, text)
				if type(text) ~= "string" then
					refuse("write_string", "a String", text)
				end
				to = tools.range(self, to, #text)
				tools.writable(self)
				copy(self.p + to, text, #text)
			end
		end
	end

	-- Converts a 64-bit integer from C, and raises an error if a Number can't represent it exactly. The smallest one is allowed because it often means
	-- "none", such as FFmpeg's AV_NOPTS_VALUE. Its neighbors are refused.
	local EXACT, SMALLEST = 2 ^ 53 - 1, cast("int64_t", -2 ^ 63)
	function tools.exact(value)
		local result = tonumber(value)
		if not (result <= EXACT and result >= -EXACT) and not (result == -2 ^ 63 and value == SMALLEST) then
			error("C returned " .. tostring(value) .. ", which is too large for a Number", 3)
		end
		return result
	end

	-- The layouts of plain numbers, shared by all libraries.
	local plain = {}
	raw.plain = plain
	for name, element in pairs({ Bytes = "uint8_t", Int16s = "int16_t", UInt16s = "uint16_t", Int32s = "int32_t",
		UInt32s = "uint32_t", Int64s = "int64_t", UInt64s = "uint64_t", Floats = "float", Doubles = "double" }) do
		plain[name] = { name = name, size = ffi.sizeof(element), wide = element:find("64") ~= nil, class = {},
			array = ffi.typeof(element .. "[?]"), pointer = ffi.typeof(element .. " *") }
		add_common(plain[name].class, plain[name])
	end
	for _, layout in pairs(plain) do
		add_plain(layout.class, layout, plain.Bytes)
	end
	function plain.UInt32s.class:floats()
		tools.unshared(self)
		return new_memory(plain.Floats, cast(plain.Floats.pointer, self.p), self.length, self, self.store)
	end
	-- `count` 32-bit numbers from the start of a memory, for records.lua.
	function raw.words(memory, count, store)
		return new_memory(plain.Int32s, cast(plain.Int32s.pointer, memory.p), count, memory, store)
	end
	function raw.view(text, store)
		return new_memory(plain.Bytes, cast(plain.Bytes.pointer, text), #text, text, store)
	end
	-- The methods for a struct followed by handles.
	function raw.add_records(layout, set_handles, get_handles)
		layout.class.set_handles, layout.class.get_handles = set_handles, get_handles
	end
	-- Descriptors are passed as numbers instead of addresses.
	function raw.address(number)
		return number
	end

	-- Functions of generated wrappers that take values of several types ----------------------------------------------

	-- A list of the arguments that aren't nil.
	function tools.list(...)
		local list = {}
		for index = 1, select("#", ...) do
			list[#list + 1] = (select(index, ...))
		end
		return list
	end
	-- Assigns a field with an address or a handle.
	function tools.put_link(label, memory, index, link, value, library)
		if link.how == "string" then
			return raw.core.put_text(label, memory, index, link, value)
		elseif link.how == "callback" then
			return raw.core.put_function(label, memory, index, link, value)
		elseif link.how == "handle" then
			return raw.core.put_handle(label, memory, index, link, value, library)
		end
		return raw.core.put_memory(label, memory, index, link, value, library)
	end
	local OF_LINKS = { string = "texts", callback = "functions", handle = "handles", memory = "memories" }
	function tools.get_link(memory, index, link)
		local own = memory.links[floor(index)]
		return own and own[OF_LINKS[link.how]][link.name]
	end
	-- given: { memory, is_written, reads, ... }: groups of three, whose first element is false if there is no memory
	function tools.separate(label, given)
		local list = {}
		for index = 1, #given, 3 do
			if given[index] then
				list[#list + 1] = { memory = given[index], is_written = given[index + 1], reads = given[index + 2] }
			end
		end
		return raw.core.separate(label, list)
	end
	-- The arguments of a call: cells, handles, memories, and texts, which have no cell.
	local function sorted(given)
		local own, handles, memories = {}, {}, {}
		for _, value in ipairs(given) do
			if type(value) ~= "string" then
				-- An id has no cell.
				local list = value.keeps and own or value.layout and memories or handles
				list[#list + 1] = value
			end
		end
		return own, handles, memories
	end

	-- Calls that call back ---------------------------------------------------------------------------------------------

	-- Calls a C function that may call back.
	local function call_back(library, f, given, ...)
		local call = raw.core.begin(library, given, sorted(given))
		local result = f(...)
		local number = ffi.errno()
		raw.core.finish(call)
		ffi.errno(number)
		return result
	end
	uncompiled(call_back)
	-- Replaces a C function that may call back, which LuaJIT's compiled code must not call directly. given: a list of the
	-- arguments
	function tools.calling(library, f, given)
		return function(...)
			return call_back(library, f, given, ...)
		end
	end

	-- The address of a C function that calls f through `convert`, or nil if there are too many.
	function raw.callback(library, type_, f, convert, answer)
		local function called(...)
			local call, shown = raw.core.enter()
			if not call then
				return answer
			end
			local ok, result = pcall(convert, f, shown, ...)
			raw.core.leave(call, shown, not ok, not ok and tostring(result) or "")
			if ok then
				return result
			end
			return answer
		end
		uncompiled(called, true)
		-- LuaJIT is limited to some hundred.
		local ok, pointer = pcall(cast, library.type(type_), called)
		return ok and pointer or nil
	end
	function raw.free_callback(pointer)
		pointer:free()
	end

	-- Files ------------------------------------------------------------------------------------------------------------

	-- Hashes 8 bytes at a time. before: the hash of the preceding bytes
	local function mix(before, words, count)
		local value = before
		for index = 0, count - 1 do
			value = bit.bxor(value, words[index]) * 0x9E3779B97F4A7C15ULL
			value = bit.bxor(value, bit.rshift(value, 32))
		end
		return value
	end

	local START = 0xCBF29CE484222325ULL
	local ROOM = 65536
	local room = ffi.new("uint64_t[?]", ROOM / 8)
	local uint64 = ffi.typeof("uint64_t")

	function raw.digest(path)
		local read, close = system.open(path)
		if not read then
			return ""
		end
		local value, size, filled = START, 0, 0
		repeat
			local count = read(cast("char *", room) + filled, ROOM - filled)
			filled = filled + count
			if filled == ROOM or count == 0 then
				ffi.fill(cast("char *", room) + filled, -filled % 8)
				value = mix(value, room, math.ceil(filled / 8))
				size, filled = size + filled, 0
			end
		until count == 0
		close()
		room[0] = uint64(size)
		return bit.tohex(mix(value, room, 1), 16)
	end

	function raw.open(path, name)
		local own = system.protect(path, name)
		if not own then
			return nil
		end
		local file = { close = own.close }
		-- Up to 7 bytes at the end are ignored. In a library, they are in the section table.
		file.digest = own.with_content(function(content)
			return bit.tohex(mix(START, cast("const uint64_t *", content), floor(own.size / 8)), 16)
		end)
		function file.bytes()
			return own.with_content(function(content)
				return C_string(content, own.size)
			end)
		end
		function file.load()
			local ok, loaded = pcall(own.load)
			own.close()
			if not ok then
				error("the library " .. name .. " can't be loaded: " .. tostring(loaded), 0)
			end
			return loaded
		end
		return file
	end

	-- The memory of a file in memory, as UInt32s, and end_it(); or nil. See raw_linux.lua.
	function raw.share(fd, size, store)
		if not system.share then
			return nil
		end
		local content, end_it = system.share(fd, size)
		if not content then
			return nil
		end
		return new_memory(plain.UInt32s, cast(plain.UInt32s.pointer, content), floor(size / 4), content, store), end_it
	end

	-- For core.lua: the C library in memory, and an identifier where it has no build id.
	raw.libc_image, raw.system_build = system.libc_image, system.build or ""

	-- Libraries --------------------------------------------------------------------------------------------------------

	-- The `library` argument of generated wrappers, still empty. loaded: from file.load, or nil for the process itself.
	-- number: unique for each
	function raw.new_library(loaded, number)
		local prefix = "bind" .. number .. "_"
		loaded = loaded or system.library()
		return { kinds = {}, layouts = {}, endings = {}, empties = {}, starts = {}, callbacks = {}, callback_count = 0, through_count = 0, texts = {},
			ids = {}, busy = 0, kept = {}, next_purge = 32, rounds = 0,
			declare = function(text)
				ffi.cdef((text:gsub("@", prefix)))
			end,
			-- "@name" is a name defined by us; others are C's own.
			type = function(name)
				return ffi.typeof((name:gsub("@", prefix)))
			end,
			find = function(name)
				return loaded[prefix .. name]
			end }
	end
	function raw.start(call)
		call()
	end
	function raw.empty(library, name)
		return library.find(name)()
	end

	-- The layout from the source generated by wrappers.lua.
	function raw.layout(name, text, library)
		local layout = outside.compile(text, "=" .. name)(tools, library)
		local own_type = layout.type
		layout.array = ffi.typeof("$[?]", own_type)
		layout.pointer = ffi.typeof("$ *", own_type)
		if ffi.sizeof(own_type) ~= layout.size then
			error("LuaJIT gives " .. name .. " " .. ffi.sizeof(own_type) .. " bytes, and not " .. layout.size, 0)
		end
		for field, offset in pairs(layout.offsets) do
			if ffi.offsetof(own_type, field) ~= offset then
				error("LuaJIT puts " .. field .. " of " .. name .. " at a different offset than " .. offset, 0)
			end
		end
		add_common(layout.class, layout)
		return layout
	end

	-- The wrapper from its generated source. Compiling one takes 0.1 ms and most programs use few of them, so it's
	-- compiled at the first call. started(): called before that. After it the wrapper itself is in its place in
	-- `functions`, if it was there, as the way through here takes time at each call.
	function raw.wrapper(name, text, library, started, functions)
		local wrapper
		local key = name:gsub("%.", "_")
		local function first(...)
			if not wrapper then
				started()
				wrapper = outside.compile(text, "=" .. name)(tools, library)
				if functions[key] == first then
					functions[key] = wrapper
				end
			end
			return wrapper(...)
		end
		return first
	end

	-- See bind/memory.lua. make(layout, size), view(text): core.lua's
	function raw.memories(make, view)
		local memory = { view = view }
		for name, layout in pairs(plain) do
			memory[name] = function(size)
				return make(layout, size)
			end
		end
		function memory.uint32s_from_string(text)
			local words = make(plain.UInt32s, floor(#text / 4))
			copy(words.p, text, words.length * 4)
			return words
		end
		return memory
	end

	-- For code whose functions are created at run time, and so have no types ----------------------------------------

	-- The result of a function without parameters, such as the version of a library.
	function raw.result_of(call)
		return call()
	end
	raw.channel_test = system.channel_test
	-- One table with functions, `new`, and constants, which constant_of(name) provides at their first use.
	function raw.all(library_name, functions, new, constant_of)
		functions.new = new
		return setmetatable(functions, { __index = function(_, name)
			local value = constant_of(name)
			if not value then
				error(library_name .. " has nothing called " .. tostring(name), 2)
			end
			functions[name] = value
			return value
		end })
	end

	return raw
end
