-- Calls C for checked code: memory, callbacks, and loading libraries. This file decides what is allowed, and raw.lua
-- executes it: raw.lua contains everything that touches C values, and this file has no FFI. A wrong rule here can still corrupt memory,
-- and no type checker detects that. docs/c.md, "What the rules assume", lists what it must guarantee, and lua/pdog_tests/bind
-- attacks it. lifetimes.lua tracks lifetimes, argument_checks.lua checks plain values, and wrappers.lua generates the wrappers, which
-- call C using the functions below.
--
-- core(outside) -> { load, view, count, open, digest, libc_build, memory, state, result_of, channel_test, share, all }. outside:
--   ffi; uncompiled(f): makes LuaJIT run f in its interpreter; compile(source, name) -> a function; require(name): for raw.lua
-- load(library, file, name, is_channel) -> { calls = { [name] = function }, new = { [layout] = function(n) } }.
--   library: a description by wrappers.lua; file: from `open`, or nil for what the process already contains; name: for
--   messages; is_channel(number) -> whether that descriptor is a pipe or a socket, or read-only
-- open(path, name) -> a library file, copied to where nothing can change it, or nil if it doesn't exist: { digest,
--   bytes() -> its content, close() }
-- digest(path) -> 16 characters that depend on the content of a file, or "" if it doesn't exist. Detects accidental
--   changes, but isn't cryptographic
-- libc_build() -> the build id of the process's C library; "windows" on Windows, whose API only grows; or ""
-- view(s) -> the bytes of a String, read-only
-- memory: see bind/memory.lua
-- share(descriptor, size) -> memory that is shared with other processes, as UInt32s, and end_it(); or nil. descriptor: of a file
--   in memory made with MFD_ALLOW_SEALING, `size` bytes large. Others can change it at any time, so it only takes and gives numbers
--   and copies: C functions refuse it, as does `bytes`. end_it() gives it up, and it's all zeros from then on
-- count() -> the number of living C objects, for tests
-- state.is_in_use: whether a wrapper has called any C function
-- result_of, channel_test, all: see raw.lua
local make_cells = require("bind.lifetimes")
local ids_ = require("bind.handle_ids")
local kept = require("bind.binding_cache")
local checks = require("bind.argument_checks")
local make_records = require("bind.records")
local memories = require("bind.memory")
local make = require("bind.call_plan")
local wrappers = require("bind.wrappers")

local floor = math.floor

--: local Address = checks.Address
--: local Cell = make_cells.Cell
--: local Kind = make_cells.Kind
--: local Ending = make_cells.Ending
--: local Guard = make_cells.Guard
--: local Handle = make_cells.Handle
--: local ShownCell = make_cells.Shown
--: local Words = make_records.Words
--: local Constant = make_records.Constant
--: local Description = wrappers.Description
--: local PlanId = make.Id
--: local IdKind = ids_.Kind
--: local IdValue = ids_.Id
--: local Kept = ids_.Kept
-- A field that holds an address or a handle, as described by wrappers.lua. write(p, index, value, size): p is the first
-- struct, size the length that is passed to C in another field
--: Link = { name = String, how = String, nullable = Boolean, memory = String, kind = String, scale = Number, per = Number, least = Number,
--:     most = Number, length_of = String, needed = Optional(Function({ Address, Number }, { Number })),
--:     reads = Boolean, write = Function({ Address, Number, Optional(Address), Number }, {}),
--:     length = Optional(Function({ Address, Number }, { Number })), read = Function({ Address, Number }, { Address }),
--:     type = String, convert = Optional(Address), answer = Optional(Address), has_threads = Boolean, starts = Boolean, is_through = Boolean }
--   per: this many elements count as one. length_of: the field with the length. Two links can share one, and must then agree.
--     needed: the exact length, if other fields determine it
--   read: returns the current address. type, convert, answer, is_through, has_threads: of a callback, as for tools.callback. starts:
--     whether the initial value of a new struct may stay there
-- The values that Lua assigned to such fields of one struct, by field name.
--: Links = { memories = Map(String, Memory), handles = Map(String, Handle), texts = Map(String, String),
--:     functions = Map(String, Function({}, {})) }
-- One struct followed by handles, see records.lua. Its size is its capacity in handles.
--: Tail = { head = Number, size_at = Number, constants = List(Constant), kind = String, ending = String }
--: extends(Tail, make_records.Shape)
-- room(memory): in bytes. prepare(memory, is_sent, label): writes the handles, and returns the length in bytes for C.
-- take(memory, length): reads the handles that C wrote
--: Carrier = { room = Function({ Memory }, { Number }), prepare = Function({ Memory, Boolean, String }, { Number }),
--:     take = Function({ Memory, Number }, {}) }
-- size: in bytes. smallest: the minimum size that includes the start of every field
--: Layout = { name = String, size = Number, smallest = Number, links = Optional(List(Link)), records = Optional(Tail),
--:     carrier = Optional(Carrier), start = Optional(Function({ Address, Number }, {})),
--:     check = Optional(Function({ String, Memory }, {})) }
-- store: its cell; its count isn't 0 while C uses it, or if it's read-only. p: the first element. length: in elements.
-- extent: the size in bytes of a single struct that differs from its declaration
--: Memory = { layout = Layout, store = Cell, p = Address, length = Number, links = Map(Number, Links),
--:     handles = Optional(List(Handle)), extent = Optional(Number) }
--: extends(Loaded, ids_.Owner)
-- The `library` argument of generated wrappers: C functions, structs, and kinds of handles.
--: Loaded = { kinds = Map(String, Kind), layouts = Map(String, Layout), endings = Map(String, Ending),
--:     empties = Map(String, Address), callbacks = Map(Cell, Boolean), callback_count = Number, through_count = Number, texts = Map(String, String),
--:     ids = Map(String, IdKind), busy = Number, kept = List(Kept), next_purge = Number, rounds = Number,
--:     has_threads = Optional(Boolean), calls_from_threads = Optional(Boolean), starts = Map(String, Function({ Address }, {})), forever = Cell,
--:     declare = Function({ String }, {}), find = Function({ String }, { Function({ Address }, {}) }) }
--   starts: the functions that have to be called before all others, and weren't yet. forever: keeps what C never lets go of
-- failed: whether a callback raised an error, with message. given: the cells that C may use. anchors: values to keep
-- alive
--: Running = { library = Optional(Loaded), given = List(Cell), anchors = Optional(Address), failed = Boolean, message = Optional(String) }
--: Shown = { given = List(Cell), list = List(ShownCell) }
--: Region = { memory = Memory, is_written = Boolean, reads = Map(String, Boolean) }
--: File = { digest = String, bytes = Function({}, { String }), close = Function({}, {}), load = Function({}, { Address }) }
--: Functions = { begin = Function({ Loaded, Address, List(Cell), List(Handle), List(Memory) }, { Running }),
--:     finish = Function({ Running }, {}), enter = Function({}, { Optional(Running), Optional(Shown) }),
--:     leave = Function({ Running, Shown, Boolean, String }, {}), separate = Function({ String, List(Region) }, {}),
--:     put_handle = Function({ String, Memory, Number, Link, Optional(Handle), Loaded }, {}),
--:     put_memory = Function({ String, Memory, Number, Link, Optional(Memory), Loaded }, {}),
--:     put_text = Function({ String, Memory, Number, Link, Optional(String) }, {}),
--:     put_function = Function({ String, Memory, Number, Link, Optional(Function({}, {})) }, {}),
--:     allocate = Function({ Layout, Number }, { Memory }), fetch = Function({ Memory, Loaded }, {}) }
-- A function that calls C, or a table of them. Their types are generated from the same headers, in lua/c/.
--: Callable = {}
--: Value = OneOf(Number, String)
-- functions: those of calls that the program was given, with _ for . in their names. bind.lua fills it
--: Loaded_ = { calls = Map(String, Callable), functions = Map(String, Callable), new = Map(String, Maker) }
--: Maker = Function({ Number }, { Memory })
-- raw.lua, which documents its functions. core: the functions of this file that it calls
--: Raw = { tools = Address, add_tools = Function({ Function({}, {}) }, {}), handles = Map(Cell, Handle), uncompiled = Function({ Function({ Cell }, {}) }, {}), core = Functions,
--:     number_of = Function({ Optional(Address) }, { Number }), guard = Function({ Function({}, {}) }, { Guard }),
--:     unguard = Function({ Guard }, {}), anchor = Function({ Cell, String }, {}), set_pointer_field = Function({ Memory, String, Optional(Address) }, {}), copy = Function({ Memory, Address, Number }, {}),
--:     copy_out = Function({ Address, Memory, Number }, {}), start = Function({ Function({ Address }, {}) }, {}),
--:     clear = Function({ Memory, Number }, {}), field = Function({ Layout, Address, String }, { Number }),
--:     string_of = Function({ Address, Number }, { String }), place = Function({ Memory, Number, Number }, { Address }),
--:     put = Function({ Address, String, Number }, {}),
--:     memory_at = Function({ Layout, Address, Number, Guard, Cell }, { Memory }),
--:     new_memory = Function({ Layout, Number, Cell }, { Memory }), new_whole = Function({ Layout, Number, Cell }, { Memory }),
--:     set_array = Function({ Layout, Function({ Number }, { Number }) }, {}), plain = Map(String, Layout),
--:     words = Function({ Memory, Number, Cell }, { Words }),
--:     add_records = Function({ Layout, Function({ Memory, List(Handle) }, {}), Function({ Memory }, { List(Handle) }) }, {}),
--:     view = Function({ String, Cell }, { Memory }),
--:     share = Function({ Number, Number, Cell }, { Optional(Memory), Optional(Function({}, {})) }),
--:     callback = Function({ Loaded, String, Function({}, {}), Address, Optional(Address) }, { Optional(Address) }),
--:     free_callback = Function({ Address }, {}), address = Function({ Number }, { Address }),
--:     digest = Function({ String }, { String }), open = Function({ String, String }, { Optional(File) }),
--:     system_build = String, libc_image = Function({}, { Optional(Function({ Number, Number }, { String })) }),
--:     new_library = Function({ Optional(Address), Number }, { Loaded }), empty = Function({ Loaded, String }, { Address }),
--:     layout = Function({ String, String, Loaded }, { Layout }),
--:     wrapper = Function({ String, String, Loaded, Function({}, {}), Map(String, Callable) }, { Callable }),
--:     id_kind = Function({ Loaded, PlanId, Function({ Address }, {}) }, { IdKind }), text_address = Function({ String }, { Address }),
--:     attempt = Function({ Function({}, {}), Function({}, {}) }, {}),
--:     find_uint32_memory_address = memories.FindUInt32MemoryAddress, find_bytes_memory_address = memories.FindBytesMemoryAddress,
--:     number_at = Function({ Memory, Number, Optional(String) }, { Number }),
--:     is_null = Function({ Address }, { Boolean }), string_at = Function({ Address }, { String }), ending_at = Function({ Function({ Address }, {}) }, { Function({ Address }, {}) }),
--:     result_of = Function({ Callable }, { Optional(String) }),
--:     channel_test = Function({ Loaded_, Map(String, Number) }, { Function({ Number }, { Boolean }) }),
--:     all = Function({ String, Map(String, Callable), Map(String, Maker), Function({ String }, { Optional(Value) }) },
--:         { Callable }),
--:     memories = Function({ Function({ Layout, Number }, { Memory }), Function({ String }, { Memory }) }, { memories.Memory }) }

--: extends(Raw, memories.MemoryAddressFinder); extends(Core, memories.MemoryAddressFinder)

--: Outside = { ffi = Address, uncompiled = Address, compile = Address,
--:     require = Function({ String }, { Function({ Outside }, { Raw }) }) }

--: State = { is_in_use = Boolean }
--: Core = { find_uint32_memory_address = memories.FindUInt32MemoryAddress, find_bytes_memory_address = memories.FindBytesMemoryAddress, state = State, digest = Function({ String }, { String }), count = Function({}, { Number }),
--:     open = Function({ String, String }, { Optional(File) }),
--:     load = Function({ Description, Optional(File), String, Optional(Function({ Number }, { Boolean })) }, { Loaded_ }),
--:     libc_build = Function({}, { String }), view = Function({ String }, { Memory }), memory = memories.Memory,
--:     share = Function({ Handle, Number }, { Optional(Memory), Optional(Function({}, {})) }),
--:     result_of = Function({ Callable }, { Optional(String) }), tools = Address,
--:     channel_test = Function({ Loaded_, Map(String, Number) }, { Function({ Number }, { Boolean }) }),
--:     all = Function({ String, Map(String, Callable), Map(String, Maker), Function({ String }, { Optional(Value) }) },
--:         { Callable }) }

local NOTHING = {}
--: is(NOTHING, List(Cell))
-- The maximum nesting of C calls through callbacks. LuaJIT has its own limit, but its error would unwind through C.
local DEEPEST = 30

-- Raises an error if the stack is too small for what must work between C and Lua.
local function make_room(depth)
	return depth > 0 and make_room(depth - 1) + 1 or 0
end

-- Reads a little-endian integer of `size` bytes after the byte `at`.
local function number_in(text, at, size)
	--: is(text, String); is(at, Number); is(size, Number)
	--: returns(Number)
	local value, scale = 0, 1
	for _, byte in ipairs({ text:byte(at + 1, at + size) }) do
		value, scale = value + byte * scale, scale * 256
	end
	return value
end

local function hexadecimal(text)
	--: is(text, String)
	--: returns(String)
	local digits = {}
	for index, byte in ipairs({ text:byte(1, -1) }) do
		digits[index] = ("%02x"):format(byte)
	end
	return table.concat(digits)
end

return function(outside)
	--: is(outside, Outside)
	local raw = outside.require("bind.raw")(outside)
	-- The cells of objects by address.
	local objects = {}
	--: is(objects, Map(Number, Cell))
	local cells = make_cells({ number_of = raw.number_of, guard = raw.guard, unguard = raw.unguard, handles = raw.handles })
	raw.uncompiled(cells.drop)
	local ids = ids_(cells.drop_later)
	-- The `core` argument of generated wrappers, together with functions of raw.lua.
	local tools = {}

	-- Memory -----------------------------------------------------------------------------------------------------------

	-- Errors are raised at the code that used the memory.
	function tools.out_of_range(memory, index)
		--: is(memory, Memory)
		--: returns()
		error("index " .. (type(index) == "number" and ("%.17g"):format(index) or type(index)) .. " in a "
			.. memory.layout.name .. " with a size of " .. ("%d"):format(memory.length), 4)
	end

	function tools.index(memory, index)
		--: is(memory, Memory)
		--: returns()
		if not (index >= 0 and index < memory.length) then
			tools.out_of_range(memory, index)
		end
	end

	-- Checks an index into an array of fixed length inside a struct.
	function tools.within(index, count)
		if not (index >= 0 and index < count) then
			error(("index %.17g in an array with a size of %d"):format(index, count), 3)
		end
	end

	function tools.writable(memory)
		--: is(memory, Memory)
		--: returns()
		if memory.store.count ~= 0 then
			error("this " .. memory.layout.name .. " can only be read" .. (memory.store.pointer and "" or ", because C is using it"), 3)
		end
	end

	-- What was checked in shared memory can be something else by the time it's used.
	function tools.unshared(memory)
		--: is(memory, Memory)
		--: returns()
		if memory.store.is_shared then
			error("this " .. memory.layout.name .. " is shared with other processes, so it can only be read and written as numbers", 3)
		end
	end

	-- Makes content written by the library permanently read-only, so that it can be passed back. If it didn't fit, nothing is sealed.
	function tools.seal(memory, name, length)
		--: is(memory, Memory); is(name, String); is(length, Number)
		--: returns()
		if length > 0 and length <= memory.length then
			memory.store.count = memory.store.count + 1
			memory.store.made = { name = name, address = memory.p, length = length }
		end
	end

	function tools.from(label, memory, name)
		--: is(label, String); is(memory, Memory); is(name, String)
		--: returns()
		local made = memory.store.made
		if not made or made.name ~= name or made.address ~= memory.p or made.length ~= memory.length then
			error(label .. " has to be exactly what " .. name .. " wrote", 3)
		end
	end

	-- Returns both rounded down to whole numbers.
	function tools.range(memory, from, count)
		--: is(memory, Memory)
		--: returns(Number, Number)
		if not (from >= 0 and count >= 0 and from + count <= memory.length) then
			error(("%.17g elements from %.17g in a %s with a size of %d"):format(count, from, memory.layout.name, memory.length), 3)
		end
		return floor(from), floor(count)
	end

	local function allocate(layout, size)
		--: is(layout, Layout); is(size, Number)
		--: returns(Memory)
		if type(size) ~= "number" or not (size >= 0 and size < 2 ^ 31 / layout.size - 1) then
			error("a " .. layout.name .. " can't have a size of " .. tostring(size), 3)
		end
		size = floor(size)
		local memory = raw.new_memory(layout, size, cells.new())
		if layout.start then
			layout.start(memory.p, size)
		end
		return memory
	end

	-- The product of two lengths from C. Two negative ones would result in a positive product.
	function tools.product(one, other, less)
		--: is(less, Number)
		--: returns(Number)
		local rows, columns = tonumber(one), tonumber(other)
		if not rows or not columns or rows < less or columns < less then
			error("C returned a length of " .. tostring(one) .. " times " .. tostring(other), 3)
		end
		return (rows - less) * (columns - less)
	end

	-- A copy of C's memory.
	function tools.copied(layout, address, size)
		--: is(layout, Layout); is(address, Address); is(size, Number)
		--: returns(Memory)
		local memory = allocate(layout, size)
		if memory.length > 0 then
			raw.copy(memory, address, memory.length * layout.size)
		end
		return memory
	end

	-- Memory for a callback to fill, and what puts it where C expects it after that.
	function tools.room(layout, size)
		--: is(layout, Layout); is(size, Number)
		--: returns(Memory)
		return allocate(layout, size)
	end
	function tools.fill(address, memory)
		--: is(address, Address); is(memory, Memory)
		--: returns()
		raw.copy_out(address, memory, memory.length * memory.layout.size)
	end

	-- Like `copied`, for one struct that states its own size in bytes, which can differ from its declaration.
	function tools.copied_whole(layout, address, size_field)
		--: is(layout, Layout); is(address, Address); is(size_field, String)
		--: returns(Memory)
		local extent = raw.field(layout, address, size_field)
		if extent < layout.smallest then
			error("C says that its " .. layout.name .. " has " .. extent .. " bytes, which is less than its fields need", 3)
		end
		local memory = raw.new_whole(layout, extent, cells.new())
		raw.copy(memory, address, extent)
		memory.extent = extent
		return memory
	end

	-- C's own memory, read-only, valid while its owners live.
	function tools.window(layout, address, size, owners)
		--: is(layout, Layout); is(address, Address); is(size, Number); is(owners, List(Cell))
		--: returns(Memory)
		local store = cells.new(address)
		for _, owner in ipairs(owners) do
			if owner.is_shown then
				return tools.copied(layout, address, size)
			end
			cells.keep(store, owner)
		end
		store.count = store.count + 1
		return raw.memory_at(layout, address, size, raw.guard(function()
			cells.note_gone(store)
		end), store)
	end

	-- In generated wrappers, `keep` is that of handle_ids.lua.
	tools.needs = cells.keep

	-- C's own memory that Lua may also write to.
	function tools.mapping(layout, address, size, owner)
		--: is(layout, Layout); is(address, Address); is(size, Number); is(owner, Cell)
		--: returns(Memory)
		local store = cells.new(address)
		store.is_writable_mapping = true
		cells.keep(store, owner)
		return raw.memory_at(layout, address, size, raw.guard(function()
			-- As if a handle was collected. A running call can count, too.
			store.count, store.is_held, store.is_writable_mapping = store.count + 1, true, nil
			cells.note_gone(store)
		end), store)
	end

	-- Checks that a parameter is a memory of this layout with at least `least` elements.
	function tools.memory(label, layout, value, least)
		--: is(label, String); is(layout, Layout); is(value, Memory); is(least, Number)
		--: returns()
		if type(value) ~= "table" or value.layout ~= layout then
			checks.refuse(label, "a " .. layout.name, value)
		elseif value.length < least then
			error(label .. ": at least " .. least .. " elements expected, not " .. value.length, 3)
		end
		tools.unshared(value)
	end

	-- Lists the address ranges of a memory and everything that it points to.
	--: Taken = { from = Number, size = Number, is_written = Boolean }
	local function add_regions(list, memory, is_written, reads, prefix)
		--: is(list, List(Taken)); is(memory, Memory); is(is_written, Boolean); is(reads, Map(String, Boolean))
		--: is(prefix, String)
		--: returns()
		local layout = memory.layout
		list[#list + 1] = { from = raw.number_of(memory.p), is_written = is_written,
			size = layout.carrier and layout.carrier.room(memory) or memory.length * layout.size }
		for _, own in pairs(memory.links) do
			for _, link in ipairs(layout.links or {}) do
				local value, path = own.memories[link.name], prefix .. link.name
				if value then
					add_regions(list, value, not (link.reads or reads[path]), reads, path .. ".")
				end
			end
		end
	end

	-- Checks that no two memories overlap if C writes to one of them.
	local function separate(label, given)
		--: is(label, String); is(given, List(Region))
		--: returns()
		local list = {}
		--: is(list, List(Taken))
		for _, one in ipairs(given) do
			add_regions(list, one.memory, one.is_written, one.reads, "")
		end
		for index, one in ipairs(list) do
			for other, two in ipairs(list) do
				if other < index and (one.is_written or two.is_written) and one.size > 0 and two.size > 0
					and one.from < two.from + two.size and two.from < one.from + one.size then
					error(label .. ": C writes to one of two memories that overlap", 3)
				end
			end
		end
	end

	-- A cell for a String that C keeps.
	function tools.kept_text(text)
		--: is(text, String)
		--: returns(Cell)
		local cell = cells.new()
		raw.anchor(cell, text)
		return cell
	end

	-- Structs ----------------------------------------------------------------------------------------------------------

	-- count bytes of a struct, at an offset; is_text: only up to a zero.
	function tools.bytes_at(memory, index, offset, count, is_text)
		--: is(memory, Memory); is(index, Number); is(offset, Number); is(count, Number); is(is_text, Boolean)
		--: returns(String)
		local most = memory.extent and math.max(memory.extent - offset, 0) or count
		local whole = raw.string_of(raw.place(memory, index, offset), most)
		return is_text and whole:match("^[^%z]*") or whole
	end

	-- Writes a String into a field, padded with zeros.
	function tools.put_bytes(label, memory, index, offset, count, text, is_text)
		--: is(label, String); is(memory, Memory); is(index, Number); is(offset, Number); is(count, Number)
		--: is(text, String); is(is_text, Boolean)
		--: returns()
		-- C needs a terminating zero.
		local most = is_text and count - 1 or count
		if type(text) ~= "string" or #text > most then
			error(label .. ": a String of at most " .. most .. " bytes expected", 3)
		elseif is_text then
			checks.text(label, text)
		end
		raw.put(raw.place(memory, index, offset), text, count)
	end

	-- Checks that a text in a field is zero-terminated.
	function tools.ends(label, memory, index, offset, count)
		--: is(label, String); is(memory, Memory); is(index, Number); is(offset, Number); is(count, Number)
		--: returns()
		if not raw.string_of(raw.place(memory, index, offset), count):find("%z") then
			error(label .. ": C wrote a string without a zero byte at the end", 3)
		end
	end

	-- Looks up names used by generated wrappers, which must exist.
	local function layout_of(library, name)
		--: is(library, Loaded)
		--: returns(Layout)
		local layout = library.layouts[name]
		if not layout then
			error("the description of the library lacks the struct " .. name, 0)
		end
		return layout
	end
	local function kind_of(library, name)
		--: is(library, Loaded); is(name, String)
		--: returns(Kind)
		local kind = library.kinds[name]
		if not kind then
			error("the description of the library lacks the kind " .. name, 0)
		end
		return kind
	end

	-- The values assigned to fields with addresses or handles. `connect` writes them into C's memory.
	local function links_of(memory, index)
		--: is(memory, Memory); is(index, Number)
		--: returns(Links)
		index = floor(index)
		local own = memory.links[index]
		if not own then
			local new = { memories = {}, handles = {}, texts = {}, functions = {} }
			--: is(new, Links)
			own = new
			memory.links[index] = own
		end
		return own
	end
	local function put_handle(label, memory, index, link, value, library)
		--: is(label, String); is(memory, Memory); is(index, Number); is(link, Link); is(value, Optional(Handle))
		--: is(library, Loaded)
		--: returns()
		if value ~= nil then
			cells.handle(label, kind_of(library, link.kind), value)
		end
		links_of(memory, index).handles[link.name] = value
	end
	local function put_memory(label, memory, index, link, value, library)
		--: is(label, String); is(memory, Memory); is(index, Number); is(link, Link); is(value, Optional(Memory))
		--: is(library, Loaded)
		--: returns()
		if value ~= nil then
			tools.memory(label, layout_of(library, link.memory), value, 0)
		end
		links_of(memory, index).memories[link.name] = value
	end

	local function put_text(label, memory, index, link, value)
		--: is(label, String); is(memory, Memory); is(index, Number); is(link, Link); is(value, Optional(String))
		--: returns()
		if value ~= nil then
			checks.text(label, value)
		end
		links_of(memory, index).texts[link.name] = value
	end
	local function put_function(label, memory, index, link, value)
		--: is(label, String); is(memory, Memory); is(index, Number); is(link, Link); is(value, Optional(Function({}, {})))
		--: returns()
		if value ~= nil and type(value) ~= "function" then
			checks.refuse(label, "a function", value)
		end
		links_of(memory, index).functions[link.name] = value
	end

	-- Copies what a returned struct points to, because it may not stay valid.
	local function fetch(memory, library)
		--: is(memory, Memory); is(library, Loaded)
		--: returns()
		for index = 0, memory.length - 1 do
			for _, link in ipairs(memory.layout.links or {}) do
				local address, length = link.read(memory.p, index), link.length
				if raw.is_null(address) then
					-- NULL
				elseif link.how == "string" then
					links_of(memory, index).texts[link.name] = raw.string_at(address)
				elseif link.how == "memory" and length then
					local layout = layout_of(library, link.memory)
					local copy = tools.copied(layout, address, length(memory.p, index) * link.per / link.scale)
					fetch(copy, library)
					links_of(memory, index).memories[link.name] = copy
				end
				link.write(memory.p, index, nil, 0)
			end
		end
	end

	-- For writes_output_through: during one call, a struct has a function of the library and the address of the struct that it writes to.
	function tools.lend_output_writer(struct_memory, function_field_name, data_field_name, writer_function, writer_memory)
		--: is(struct_memory, Memory); is(function_field_name, String); is(data_field_name, String); is(writer_function, Address); is(writer_memory, Memory)
		--: returns()
		raw.clear(writer_memory, writer_memory.layout.size)
		raw.set_pointer_field(struct_memory, function_field_name, writer_function)
		raw.set_pointer_field(struct_memory, data_field_name, writer_memory.p)
	end
	function tools.take_back_output_writer(struct_memory, function_field_name, data_field_name)
		--: is(struct_memory, Memory); is(function_field_name, String); is(data_field_name, String)
		--: returns()
		raw.set_pointer_field(struct_memory, function_field_name, nil)
		raw.set_pointer_field(struct_memory, data_field_name, nil)
	end

	function tools.clear_address_written_by_c(memory, field_name)
		--: is(memory, Optional(Memory)); is(field_name, String)
		--: returns()
		if not memory then return end
		for _, own in pairs(memory.links) do own.memories[field_name] = nil end
	end

	-- Releases the memory whose addresses C has written into fields, and sets these to NULL. Those with gives_lua_a_copy get a copy
	-- before, unless the call failed, after which the memory can be incomplete. Returns the error if a copy can't be made. The caller raises
	-- it after it has recorded what else C did.
	--: WrittenAddress = { struct_memory = Optional(Memory), address_field_name = String, address_release = Ending, gives_lua_a_copy = Boolean }
	function tools.release_addresses_written_by_c(library, has_worked, written_addresses)
		--: is(library, Loaded); is(has_worked, Boolean); is(written_addresses, List(WrittenAddress))
		--: returns(Optional(String))
		local first_error = nil --: is(first_error, Optional(String))
		for _, written in ipairs(written_addresses) do
			local memory, field_name = written.struct_memory, written.address_field_name
			for index = 0, memory and memory.length - 1 or -1 do
				for _, link in ipairs(memory and memory.layout.links or {}) do
					local address, length = memory and link.name == field_name and link.read(memory.p, index) or nil, link.length
					if memory and address ~= nil and not raw.is_null(address) then
						local kept_length = 0
						local is_copied, copy_error = pcall(function()
							if has_worked and written.gives_lua_a_copy and length then
								local length_from_c = length(memory.p, index)
								links_of(memory, index).memories[link.name] = tools.copied(layout_of(library, link.memory), address, length_from_c * link.per / link.scale)
								kept_length = length_from_c
							end
						end)
						first_error = first_error or not is_copied and tostring(copy_error) or nil
						written.address_release.call(address)
						-- The length stays, so that Lua can read it.
						link.write(memory.p, index, nil, kept_length)
					end
				end
			end
		end
		return first_error
	end

	-- The previous values of callback fields, to restore after the call.
	--: Lent = { memory = Memory, index = Number, link = Link, before = Address, cell = Cell }
	local lent = {}
	--: is(lent, List(Lent))
	local function lend(label, memory, index, link, f, library)
		--: is(label, String); is(memory, Memory); is(index, Number); is(link, Link); is(f, Function({}, {}))
		--: is(library, Loaded)
		--: returns()
		local convert = link.convert
		if convert then
			local cell = tools.callback(library, label, link.type, f, convert, link.answer, link.is_through, link.has_threads)
			cell.count = 1
			lent[#lent + 1] = { memory = memory, index = index, link = link, before = link.read(memory.p, index), cell = cell }
			link.write(memory.p, index, cell.pointer, 0)
		end
	end
	-- Restores all callback fields that were replaced since `lent` had `count` entries.
	local function give_back(count)
		--: is(count, Number)
		--: returns()
		while #lent > count do
			local one = table.remove(lent)
			if one then
				one.link.write(one.memory.p, one.index, one.before, 0)
				cells.drop(one.cell)
			end
		end
	end

	-- Instead of give_back, if the object `keeper` keeps the callbacks.
	function tools.keep_lent(label, count, keeper)
		--: is(label, String); is(count, Number); is(keeper, Cell)
		--: returns()
		while #lent > count do
			local one = table.remove(lent)
			if one then
				one.link.write(one.memory.p, one.index, one.before, 0)
				cells.attach(label, keeper, one.cell)
				cells.drop(one.cell)
			end
		end
	end

	-- The same if C never lets go of them, nor of the memory that they are in, which keeps their addresses.
	function tools.keep_lent_forever(library, count, store)
		--: is(library, Loaded); is(count, Number); is(store, Cell)
		--: returns()
		cells.keep(library.forever, store)
		while #lent > count do
			local one = table.remove(lent)
			if one then
				cells.keep(library.forever, one.cell)
				cells.drop(one.cell)
			end
		end
	end

	-- C can already have the struct, if the call only reads it. It isn't changed then, and has to have this address and length already.
	local function write_or_verify_struct_address(memory, index, link, address, size)
		--: is(memory, Memory); is(index, Number); is(link, Link); is(address, Optional(Address)); is(size, Number)
		--: returns()
		if memory.store.count == 0 then
			link.write(memory.p, index, address, size)
		elseif raw.number_of(link.read(memory.p, index)) ~= raw.number_of(address) or link.length_of ~= "" and link.length and link.length(memory.p, index) ~= size then
			tools.writable(memory)
		end
	end

	-- Writes addresses and lengths into a struct, immediately before the call. All checks must be repeated here, because the
	-- content can have changed since it was assigned. is_read: whether C reads it. reads: paths of what C only reads. before: the path to the struct
	local function connect(label, memory, is_read, reads, library, before)
		--: is(label, String); is(memory, Memory); is(is_read, Boolean); is(reads, Map(String, Boolean))
		--: is(library, Loaded); is(before, String)
		--: returns()
		local layout, p, check = memory.layout, memory.p, memory.layout.check
		if is_read and check then
			check(label, memory)
		end
		for index = 0, layout.links and memory.length - 1 or -1 do
			local sizes = {}
			--: is(sizes, Map(String, Number))
			for _, link in ipairs(layout.links or {}) do
				local own, path = memory.links[index], before .. link.name
				local value, handle = own and own.memories[link.name], own and own.handles[link.name]
				local text, f = own and own.texts[link.name], own and own.functions[link.name]
				if link.how == "callback" then
					if f then
						tools.writable(memory)
						lend(label .. "." .. path, memory, index, link, f, library)
					elseif not link.starts then
						if not link.nullable then
							error(label .. ": " .. path .. " has to be set", 3)
						end
						write_or_verify_struct_address(memory, index, link, nil, 0)
					end
				elseif text then
					write_or_verify_struct_address(memory, index, link, raw.text_address(text), 0)
				elseif handle then
					cells.handle(label .. "." .. path, kind_of(library, link.kind), handle)
					local cell = handle.cell
					write_or_verify_struct_address(memory, index, link, cell and cell.pointer, 0)
				elseif value then
					local only_reads = link.reads or reads[path] == true
					if not only_reads or value.layout.carrier then
						tools.writable(value)
					end
					local size, carrier = value.length * link.scale / link.per, value.layout.carrier
					if carrier then
						size = carrier.prepare(value, only_reads, label)
					else
						connect(label, value, true, reads, library, path .. ".")
					end
					if size > link.most or size < link.least then
						error(label .. ": " .. path .. (size > link.most and " is too large" or " is too small"), 3)
					end
					if size % 1 ~= 0 then
						error(label .. ": " .. path .. (" needs a multiple of %d elements"):format(link.per), 3)
					elseif (sizes[link.length_of] or size) ~= size then
						error(label .. ": " .. path .. " has a different length than the field it belongs to", 3)
					elseif link.length_of ~= "" then
						sizes[link.length_of] = size
					end
					local needed = link.needed and link.needed(p, index) or size
					if needed ~= size then
						error(label .. ": " .. path .. (" needs %d elements, and has %d"):format(needed, size), 3)
					end
					write_or_verify_struct_address(memory, index, link, value.p, size)
				elseif link.nullable then
					write_or_verify_struct_address(memory, index, link, nil, 0)
				else
					error(label .. ": " .. path .. " has to be set", 3)
				end
			end
		end
	end
	function tools.connect(label, memory, is_read, reads, library)
		--: is(label, String); is(memory, Memory); is(is_read, Boolean); is(reads, Map(String, Boolean))
		--: is(library, Loaded)
		--: returns()
		return connect(label, memory, is_read, reads, library, "")
	end
	-- Like `connect`, for a struct with callbacks, which stay until give_back. Returns the count for give_back.
	function tools.lend(label, memory, is_read, reads, library)
		--: is(label, String); is(memory, Memory); is(is_read, Boolean); is(reads, Map(String, Boolean))
		--: is(library, Loaded)
		--: returns(Number)
		local count = #lent
		raw.attempt(function()
			connect(label, memory, is_read, reads, library, "")
		end, function()
			give_back(count)
		end)
		return count
	end
	tools.give_back = give_back

	-- Reads the handles that C wrote after a struct. has_worked: whether the call succeeded, so that C wrote something
	local function settle(memory, reads, has_worked, before)
		--: is(memory, Memory); is(reads, Map(String, Boolean)); is(has_worked, Boolean); is(before, String)
		--: returns()
		for index, own in pairs(memory.links) do
			for _, link in ipairs(memory.layout.links or {}) do
				local value, path = own.memories[link.name], before .. link.name
				if value and not (link.reads or reads[path]) then
					local carrier, length = value.layout.carrier, link.length
					if carrier then
						carrier.take(value, has_worked and length and length(memory.p, index) or 0)
					else
						settle(value, reads, has_worked, path .. ".")
					end
				end
			end
		end
	end
	function tools.settle(memory, reads, has_worked)
		--: is(memory, Optional(Memory)); is(reads, Map(String, Boolean)); is(has_worked, Boolean)
		--: returns()
		-- nil if NULL was passed.
		if memory then settle(memory, reads, has_worked, "") end
	end

	-- Calls that call back ---------------------------------------------------------------------------------------------

	-- The running calls, the innermost last.
	local running = {}
	--: is(running, List(Running))
	-- The first error in a callback that C called outside of any call, for example while freeing something.
	local stray = nil
	--: is(stray, Optional(Running))
	-- The last finished call, if a callback failed in it. Its wrapper raises the error, after it has recorded what C did.
	local failed = nil
	--: is(failed, Optional(Running))
	function tools.raise()
		local call = failed
		failed = nil
		if call then
			error(call.message or "", 0)
		end
	end

	local function new_running(given, anchors, library)
		--: is(given, List(Cell)); is(anchors, Optional(Address)); is(library, Optional(Loaded))
		--: returns(Running)
		local call = { given = given, anchors = anchors, failed = false, library = library }
		--: is(call, Running)
		return call
	end

	-- Collects the cells of a call's arguments: handles, memories and their content.
	local function add_handle(list, handle)
		--: is(list, List(Cell)); is(handle, Handle)
		--: returns()
		list[#list + 1] = handle.cell
	end
	local function add_memory(list, memory)
		--: is(list, List(Cell)); is(memory, Memory)
		--: returns()
		list[#list + 1] = memory.store
		for _, own in pairs(memory.links) do
			for _, inner in pairs(own.memories) do
				add_memory(list, inner)
			end
			for _, handle in pairs(own.handles) do
				add_handle(list, handle)
			end
		end
		for _, handle in ipairs(memory.handles or {}) do
			add_handle(list, handle)
		end
	end

	-- Called before a C function that may call back. given: all arguments: cells, handles, memories and texts
	local function begin(library, given, used, handles, memories_)
		--: is(library, Loaded); is(given, Address); is(used, List(Cell)); is(handles, List(Handle))
		--: is(memories_, List(Memory))
		--: returns(Running)
		if #running >= DEEPEST then
			error("too many calls of C inside of callbacks", 4)
		end
		make_room(40)
		for _, handle in ipairs(handles) do
			add_handle(used, handle)
		end
		for _, memory in ipairs(memories_) do
			add_memory(used, memory)
		end
		for callback in pairs(library.callbacks) do
			used[#used + 1] = callback
		end
		-- Objects that C passes to a callback can depend on any argument, or on anything connected to a callback. The wrapper called
		-- `sweep` before it checked the arguments: not here, because that can run callbacks, which can change them. Without it, an object
		-- from an earlier callback would be marked as used, and a new one with the same address would be taken for it.
		local entered = cells.enter(used)
		library.rounds = library.rounds + 1
		if library.rounds % 64 == 0 then
			ids.purge(library)
		end
		failed = nil
		local call = new_running(entered, given, library)
		running[#running + 1] = call
		library.busy = library.busy + 1
		return call
	end
	local function finish(call)
		--: is(call, Running)
		--: returns()
		running[#running] = nil
		local library = call.library
		if library then
			library.busy = library.busy - 1
		end
		cells.leave(call.given)
		failed, stray = call.failed and call or stray, nil
	end

	-- Called before and after a callback runs. nil: it must not run, because an earlier one has failed.
	local function enter()
		local call = running[#running]
		if not call then
			call = new_running(NOTHING, nil)
		end
		if call.failed then
			return nil, nil
		end
		local shown = { given = call.given, list = {} }
		--: is(shown, Shown)
		return call, shown
	end
	local function leave(call, shown, has_failed, message)
		--: is(call, Running); is(shown, Shown); is(has_failed, Boolean); is(message, String)
		--: returns()
		cells.hide(shown.list)
		if has_failed then
			call.failed, call.message = true, message
			if #running == 0 then stray = stray or call end
		end
	end

	-- The cell of a Lua function that C keeps. convert(f, shown, ...) converts the arguments, calls f, and returns
	-- the result for C. answer: the result for C after an error
	-- is_through: C only calls it during calls whose arguments are connected to it. has_threads: threads of the library may call
	-- it, if it has any
	function tools.callback(library, label, type_, f, convert, answer, is_through, has_threads)
		--: is(library, Loaded); is(label, String); is(type_, String); is(f, Function({}, {})); is(convert, Address)
		--: is(answer, Optional(Address)); is(is_through, Boolean); is(has_threads, Boolean)
		--: returns(Cell)
		if type(f) ~= "function" then
			checks.refuse(label, "a function", f)
		elseif has_threads and library.has_threads then
			error(label .. ": the library was allowed to start threads, and Lua can't be called from those", 3)
		end
		library.calls_from_threads = library.calls_from_threads or has_threads
		local pointer = raw.callback(library, type_, f, convert, answer)
		if not pointer then
			error(label .. ": too many callbacks are kept at once", 3)
		end
		local address = pointer
		local cell = cells.new(address)
		-- Counts callbacks that C may call at any time separately from those that it calls through arguments.
		local function count(change)
			if is_through then
				library.through_count = library.through_count + change
			else
				library.callback_count = library.callback_count + change
				library.callbacks[cell] = change > 0 or nil
			end
		end
		count(1)
		cell.leads_back = is_through or nil
		cell.ending = { symbol = "", call = function()
			count(-1)
			raw.free_callback(address)
		end }
		return cell
	end

	-- Records that a library may start threads, if this number exceeds `most`.
	function tools.threads(label, value, most, library)
		--: is(label, String); is(value, Number); is(most, Number); is(library, Loaded)
		--: returns()
		if value > most then
			if library.calls_from_threads then
				error(label .. (": at most %d, as a callback was set that the library's threads would call, and Lua can't be called from those")
					:format(most), 3)
			end
			library.has_threads = true
		end
	end

	-- Keeps a callback for one call alive during the call.
	function tools.lend_callback(cell)
		--: is(cell, Cell)
		--: returns()
		cell.count = cell.count + 1
	end
	-- How often each function was called for an id. The id is kept as long as it's valid, so that it stays the same object.
	local function calls_for(library, id)
		--: is(library, Loaded); is(id, IdValue)
		--: returns(Map(String, Number))
		local called = id.called
		if not called then
			called = {}
			id.called = called
			ids.keep(library, id, nil)
		end
		return called
	end
	function tools.remember(library, id, name)
		--: is(library, Loaded); is(id, IdValue); is(name, String)
		--: returns()
		local called = calls_for(library, id)
		called[name] = (called[name] or 0) + 1
	end
	function tools.remember_for_object(cell, name)
		--: is(cell, Cell); is(name, String)
		--: returns()
		local counts = cell.object_call_counts or {}
		counts[name] = (counts[name] or 0) + 1
		cell.object_call_counts = counts
	end
	-- Whether no one but Lua can have the object, so that its cell exists until the object ends.
	function tools.is_created_and_owned_by_lua(cell)
		--: is(cell, Cell)
		--: returns(Boolean)
		return cell.is_new == true and cell.ending ~= nil
	end
	function tools.was_called_for_object(cell, name)
		--: is(cell, Cell); is(name, String)
		--: returns(Boolean)
		return cell.object_call_counts ~= nil and cell.object_call_counts[name] ~= nil
	end
	function tools.was_called(id, name)
		--: is(id, IdValue); is(name, String)
		--: returns(Boolean)
		return id.called ~= nil and id.called[name] ~= nil
	end
	-- Marks something as unfinished until the function is called for the id again.
	function tools.leave_unfinished(library, cell, id, name)
		--: is(library, Loaded); is(cell, Cell); is(id, IdValue); is(name, String)
		--: returns()
		local called = calls_for(library, id)
		cell.waits = { called = called, name = name, count = called[name] or 0 }
	end
	function tools.is_finished(cell)
		--: is(cell, Cell)
		--: returns(Boolean)
		local waits = cell.waits
		return not waits or (waits.called[waits.name] or 0) > waits.count
	end
	-- Keeps a cell until the id is no longer valid.
	function tools.keep_for(library, id, cell)
		--: is(library, Loaded); is(id, Optional(IdValue)); is(cell, Cell)
		--: returns()
		if id then
			cell.count = cell.count + 1
			ids.keep(library, id, cell)
		end
	end

	-- Raises an error unless a condition checked by the wrapper is true.
	function tools.right(is_right, label, message)
		--: is(is_right, Boolean); is(label, String); is(message, String)
		--: returns()
		if not is_right then
			error(label .. ": " .. message, 3)
		end
	end
	-- Whether the total length of the memories in these fields is between low and high.
	function tools.is_sum_between(memory, fields, low, high)
		--: is(memory, Memory); is(fields, List(String)); is(low, Number); is(high, Number)
		--: returns(Boolean)
		local own, sum = memory.links[0], 0
		for _, field in ipairs(fields) do
			local value = own and own.memories[field]
			sum = sum + (value and value.length or 0)
		end
		return sum >= low and sum <= high
	end
	-- Whether all numbers in the memory `field` are valid indexes into the memory `other`.
	function tools.are_below(memory, field, other)
		--: is(memory, Memory); is(field, String); is(other, String)
		--: returns(Boolean)
		local own = memory.links[0]
		local value, limit = own and own.memories[field], own and own.memories[other]
		if not value or not limit then
			return false
		end
		local most = limit.length
		for index = 0, value.length - 1 do
			local number = raw.number_at(value, index, nil)
			if not (number >= 0 and number < most) then
				return false
			end
		end
		return true
	end
	-- Whether the distance between consecutive structs of a memory is larger than `least`, including from the last to the first. field: a
	-- memory that the first struct points to, or "" for the memory itself
	function tools.are_apart(memory, field, names, least)
		--: is(memory, Memory); is(field, String); is(names, List(String)); is(least, Number)
		--: returns(Boolean)
		if field ~= "" then
			local own = memory.links[0]
			local value = own and own.memories[field]
			if not value then
				return false
			end
			memory = value
		end
		local count = memory.length
		for index = 0, count - 1 do
			local squares = 0
			for _, name in ipairs(names) do
				squares = squares + (raw.number_at(memory, index, name) - raw.number_at(memory, (index + 1) % count, name)) ^ 2
			end
			if not (squares > least * least) then
				return false
			end
		end
		return true
	end
	function tools.has_worked(value)
		return value ~= 0 and value ~= false
	end

	-- The handle of an object that C passed to a callback.
	function tools.shown(shown, kind, pointer, is_new)
		--: is(shown, Shown); is(kind, Kind); is(pointer, Optional(Address)); is(is_new, Boolean)
		--: returns(Optional(Handle))
		if pointer ~= nil then
			return cells.show(kind, pointer, is_new, shown.given, shown.list)
		end
		return nil
	end

	-- For descriptors that C writes to. A file could be a loaded library or our own memory, so only new descriptors, pipes and sockets are allowed.
	local is_channel = nil
	--: is(is_channel, Optional(Function({ Number }, { Boolean })))
	function tools.channel(label, handle)
		--: is(label, String); is(handle, Handle)
		--: returns()
		local cell = handle.cell
		if cell and not cell.is_writable then
			if not is_channel or not is_channel(cell.key) then
				error(label .. ": this " .. handle.kind.name
					.. " can only be read: writing to it could change any file, as it's neither new nor a pipe or a socket", 3)
			end
			cell.is_writable = true
		end
	end

	-- Libraries --------------------------------------------------------------------------------------------------------

	-- One struct followed by handles.
	local function carrier_of(tail, kind, ending)
		--: is(tail, Tail); is(kind, Kind); is(ending, Optional(Ending))
		--: returns(Carrier)
		local records = make_records(tail)
		local function room(memory)
			--: is(memory, Memory)
			--: returns(Number)
			return records.room(memory.length)
		end
		local function words_of(memory)
			--: is(memory, Memory)
			--: returns(Words)
			return raw.words(memory, room(memory) / 4, cells.new())
		end
		local carrier = { room = room, prepare = function(memory, is_sent, label)
			--: is(memory, Memory); is(is_sent, Boolean); is(label, String)
			raw.clear(memory, room(memory))
			if not is_sent then
				return room(memory)
			end
			local numbers = {}
			for index, handle in ipairs(memory.handles or {}) do
				cells.handle(label, kind, handle)
				local cell = handle.cell
				numbers[index] = cell and cell.key
			end
			return records.write(words_of(memory), numbers)
		end, take = function(memory, length)
			--: is(memory, Memory)
			local handles = {}
			for index, number in ipairs(records.read(words_of(memory), math.min(length, room(memory)))) do
				handles[index] = cells.object(kind, raw.address(number), ending, false, NOTHING, NOTHING)
			end
			memory.handles = handles
		end }
		--: is(carrier, Carrier)
		return carrier
	end

	-- Checks that all descriptions of a name are the same. Returns whether it was known.
	local function is_known(texts, name, text)
		--: is(texts, Map(String, String)); is(name, String); is(text, String)
		--: returns(Boolean)
		local known = texts[name]
		if known and known ~= text then
			error("two descriptions of " .. name, 0)
		end
		texts[name] = text
		return known ~= nil
	end

	local function add_layout(library, name, text)
		--: is(library, Loaded); is(name, String); is(text, String)
		--: returns()
		if is_known(library.texts, "layout " .. name, text) then
			return
		end
		local layout = raw.layout(name, text, library)
		local tail = layout.records
		if tail then
			local kind = kind_of(library, tail.kind)
			local carrier = carrier_of(tail, kind, library.endings[tail.ending])
			layout.carrier = carrier
			raw.set_array(layout, function(size)
				return make_records(tail).room(size) / 8
			end)
			raw.add_records(layout, function(memory, list)
				--: is(memory, Memory); is(list, List(Handle))
				tools.writable(memory)
				if #list > memory.length then
					tools.out_of_range(memory, #list)
				end
				local own = {}
				for index, handle in ipairs(list) do
					cells.handle("set_handles", kind, handle)
					own[index] = handle
				end
				memory.handles = own
			end, function(memory)
				--: is(memory, Memory)
				local list = {}
				for index, handle in ipairs(memory.handles or {}) do
					list[index] = handle
				end
				return list
			end)
		end
		library.layouts[name] = layout
	end

	local state = { is_in_use = false }
	--: is(state, State)
	-- Everything loaded, by its File, or under "" for the process itself. Never removed, because LuaJIT unloads a library that
	-- isn't referenced, even while its functions are in use.
	local by_file, in_process, loads = {}, nil, 0
	--: is(by_file, Map(File, Loaded)); is(in_process, Optional(Loaded))

	local function load(description, file, name, channel)
		--: is(description, Description); is(file, Optional(File)); is(name, String)
		--: is(channel, Optional(Function({ Number }, { Boolean })))
		--: returns(Loaded_)
		is_channel = is_channel or channel
		local library = in_process
		if file then
			library = by_file[file]
		end
		if not library then
			loads = loads + 1
			library = raw.new_library(file and file.load(), loads)
			library.forever = cells.new()
			for own_name, layout in pairs(raw.plain) do
				library.layouts[own_name] = layout
			end
			if file then
				by_file[file] = library
			else
				in_process = library
			end
		end
		local own = library
		for _, text in ipairs(description.declarations) do
			if not is_known(own.texts, "@" .. kept.label(text), text) then
				own.declare(text)
			end
		end
		for own_name, kind in pairs(description.kinds) do
			if not is_known(own.texts, "kind " .. own_name, tostring(kind.is_number)) then
				-- Objects are identified by address alone, regardless of their library, so they share a registry.
				own.kinds[own_name] = { name = own_name, is_number = kind.is_number, registry = kind.is_number and {} or objects }
			end
		end
		for symbol, c_name in pairs(description.releases) do
			own.endings[symbol] = own.endings[symbol] or { symbol = symbol,
				-- With a star, C takes a pointer to the address.
				call = c_name:sub(1, 1) == "*" and raw.ending_at(own.find(c_name:sub(2))) or own.find(c_name) }
		end
		for symbol, c_name in pairs(description.starts) do
			if not is_known(own.texts, "start " .. symbol, c_name) then
				own.starts[symbol] = own.find(c_name)
			end
		end
		for own_name, id in pairs(description.ids) do
			if not is_known(own.texts, "id " .. own_name, id.type .. " " .. id.check) then
				own.ids[own_name] = raw.id_kind(own, id, own.find(id.check))
			end
		end
		for own_name, text in pairs(description.layouts) do
			add_layout(own, own_name, text)
		end
		for own_name, c_name in pairs(description.empties) do
			own.empties[own_name] = own.empties[own_name] or raw.empty(own, c_name)
		end
		local result = { calls = {}, functions = {}, new = {} }
		--: is(result, Loaded_)
		for own_name, layout in pairs(own.layouts) do
			result.new[own_name] = function(size)
				return allocate(layout, size)
			end
		end
		for own_name, text in pairs(description.calls) do
			result.calls[own_name] = raw.wrapper(own_name, text, own, function()
				state.is_in_use = true
				for symbol, start in pairs(own.starts) do
					own.starts[symbol] = nil
					raw.start(start)
				end
			end, result.functions)
		end
		return result
	end

	-- The build id is in a note written by the linker: https://refspecs.linuxfoundation.org/elf/gabi4+/ch5.pheader.html
	local function libc_build()
		local NOTE, BUILD_ID = 4, 3
		local image = raw.libc_image()
		if not image then
			return raw.system_build
		end
		local function number_at(at, size)
			return number_in(image(at, size), 0, size)
		end
		local first, step = number_at(32, 8), number_at(54, 2)
		for index = 0, number_at(56, 2) - 1 do
			local entry = first + index * step
			if number_at(entry, 4) == NOTE then
				local at = number_at(entry + 16, 8)
				local stop = at + number_at(entry + 40, 8)
				while at + 12 <= stop do
					local name, size = number_at(at, 4), number_at(at + 4, 4)
					local content = at + 12 + math.ceil(name / 4) * 4
					if number_at(at + 8, 4) == BUILD_ID and image(at + 12, 3) == "GNU" then
						return hexadecimal(image(content, size))
					end
					at = content + math.ceil(size / 4) * 4
				end
			end
		end
		return ""
	end

	local function view(text)
		--: is(text, String)
		--: returns(Memory)
		if type(text) ~= "string" then
			checks.refuse("view", "a String", text)
		end
		local store = cells.new()
		store.count = 1
		raw.anchor(store, text)
		return raw.view(text, store)
	end

	local function share(descriptor, size)
		--: is(descriptor, Handle); is(size, Number)
		local cell = type(descriptor) == "table" and descriptor.cell
		if not cell or raw.handles[cell] ~= descriptor or descriptor.kind.name ~= "Descriptor" or type(size) ~= "number" then
			checks.refuse("share", "an open Descriptor and a size", descriptor)
			return nil
		end
		local store = cells.new()
		store.is_shared = true
		return raw.share(cell.key, size, store)
	end

	local functions = { begin = begin, finish = finish, enter = enter, leave = leave, separate = separate,
		put_handle = put_handle, put_memory = put_memory, put_text = put_text, put_function = put_function, allocate = allocate, fetch = fetch }
	--: is(functions, Functions)
	raw.core = functions
	raw.add_tools(function() return checks end)
	raw.add_tools(function() return cells end)
	raw.add_tools(function() return ids end)
	raw.add_tools(function() return tools end)
	-- tools: only for tests, which inspect calls and lifetimes.
	local function count()
		for _, library in pairs(by_file) do
			ids.purge(library)
		end
		return cells.count()
	end
	local core = { load = load, view = view, count = count, open = raw.open, digest = raw.digest,
		libc_build = libc_build, memory = raw.memories(allocate, view), state = state, result_of = raw.result_of,
		channel_test = raw.channel_test, share = share, all = raw.all, tools = raw.tools,
		find_uint32_memory_address = raw.find_uint32_memory_address, find_bytes_memory_address = raw.find_bytes_memory_address }
	--: is(core, Core)
	return core
end
