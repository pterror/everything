-- What an ELF file says in its headers: what it is and for which machine, its interpreter, the libraries it needs, where it looks for them, its
-- build ID and its sections. From the System V ABI (gabi, chapters 4 and 5) and the Linux additions in elf(5). Nothing of it is loaded or run.
--
--   elf.matches(begins) -> whether a file that begins like this is one
--   elf.read(view) -> Found, or an error with the reason as a fragment. view: executable_files.random_access_reader's
--   Found: class: 32 or 64. type: "Executable", "Shared object", "Position-independent executable", "Relocatable object", "Core dump"
--     interpreter: nil for a file that is linked statically, and for libraries. is_dynamic: it has a dynamic section. is_stripped: it has no symbol table
--     build_id: in hexadecimal. sections: with their sizes in the file
--
-- A file from a stranger: counts are those of the headers' 16-bit fields at most, and the dynamic section and the notes are read up to limits.
local windows = require("executable_files.random_access_reader")
local hash = require("web.hash")

local M = {}

--: Section = { name = String, type = String, size_bytes = Number }
--: Found = {
--:   class = Number,
--:   is_big_endian = Boolean,
--:   abi = String,
--:   type = String,
--:   machine = String,
--:   interpreter = Optional(String),
--:   is_dynamic = Boolean,
--:   is_stripped = Boolean,
--:   has_debug_info = Boolean,
--:   soname = Optional(String),
--:   needed = List(String),
--:   rpath = Optional(String),
--:   runpath = Optional(String),
--:   build_id = Optional(String),
--:   sections = List(Section),
--: }

local MOST_DYNAMIC, MOST_NOTES, MOST_PATH, MOST_NAMES = 4096, 2 ^ 16, 4096, 2 ^ 20

local MACHINES = { [0] = "None", [2] = "SPARC", [3] = "x86", [8] = "MIPS", [20] = "PowerPC", [21] = "PowerPC64", [22] = "S390", [40] = "ARM", [42] = "SuperH", [43] = "SPARC V9", [50] = "IA-64", [62] = "x86-64", [83] = "AVR", [94] = "Xtensa",
	[183] = "AArch64", [243] = "RISC-V", [247] = "BPF", [258] = "LoongArch" } --: is(MACHINES, Map(Number, String))
local ABIS = { [0] = "System V", [1] = "HP-UX", [2] = "NetBSD", [3] = "Linux", [6] = "Solaris", [9] = "FreeBSD", [12] = "OpenBSD", [97] = "ARM" } --: is(ABIS, Map(Number, String))
local SECTION_TYPES = { [0] = "NULL", "PROGBITS", "SYMTAB", "STRTAB", "RELA", "HASH", "DYNAMIC", "NOTE", "NOBITS", "REL", "SHLIB", "DYNSYM", [14] = "INIT_ARRAY", [15] = "FINI_ARRAY", [16] = "PREINIT_ARRAY", [17] = "GROUP", [18] = "SYMTAB_SHNDX",
	[0x6ffffff6] = "GNU_HASH", [0x6ffffffd] = "GNU_verdef", [0x6ffffffe] = "GNU_verneed", [0x6fffffff] = "GNU_versym" } --: is(SECTION_TYPES, Map(Number, String))
local PT_LOAD, PT_DYNAMIC, PT_INTERP, PT_NOTE = 1, 2, 3, 4
local DT_NEEDED, DT_STRTAB, DT_STRSZ, DT_SONAME, DT_RPATH, DT_RUNPATH, DT_FLAGS_1 = 1, 5, 10, 14, 15, 29, 0x6ffffffb
local SHT_SYMTAB, SHT_NOBITS = 2, 8

function M.matches(begins)
	--: is(begins, String)
	--: returns(Boolean)
	return begins:sub(1, 4) == "\127ELF"
end

function M.read(view)
	--: is(view, windows.View)
	--: returns(Found)
	local ident = view.part(0, 16)
	if not M.matches(ident) then error("not an ELF file", 0) end
	local class, order = ident:byte(5) or 0, ident:byte(6) or 0
	if class ~= 1 and class ~= 2 or order ~= 1 and order ~= 2 then error("not an ELF file", 0) end
	local is_wide, is_big = class == 2, order == 2
	local word = is_wide and 8 or 4
	local function u16(at)
		--: is(at, Number)
		--: returns(Number)
		return view.number(at, 2, is_big)
	end
	local function u32(at)
		--: is(at, Number)
		--: returns(Number)
		return view.number(at, 4, is_big)
	end
	-- An address, an offset or a size: 4 or 8 bytes.
	local function long(at)
		--: is(at, Number)
		--: returns(Number)
		return view.number(at, word, is_big)
	end
	local kind, machine = u16(16), u16(18)
	local program_at, section_at = long(24 + word), long(24 + 2 * word)
	local rest = 24 + 3 * word + 4
	local program_size, program_count, section_size, section_count, names_index = u16(rest + 2), u16(rest + 4), u16(rest + 6), u16(rest + 8), u16(rest + 10)
	local found = { class = is_wide and 64 or 32, is_big_endian = is_big, abi = ABIS[ident:byte(8) or 0] or ("ABI %d"):format(ident:byte(8) or 0), type = "", machine = MACHINES[machine] or ("machine %d"):format(machine),
		is_dynamic = false, is_stripped = true, has_debug_info = false, needed = {}, sections = {} } --: is(found, Found)

	-- Where the file has what is at an address in memory, from the segments that are loaded; nil: nowhere.
	--: Load = { address = Number, at = Number, size = Number }
	local loads, dynamic_at, dynamic_size, notes = {}, nil, 0, {} --: is(loads, List(Load)); is(dynamic_at, Optional(Number)); is(notes, List(Load))
	if program_count > 0 and program_size < (is_wide and 56 or 32) then error("its program headers are too short", 0) end
	for i = 0, program_count - 1 do
		local at = program_at + i * program_size
		local type_ = u32(at)
		local offset, address, size = long(at + (is_wide and 8 or 4)), long(at + (is_wide and 16 or 8)), long(at + (is_wide and 32 or 16))
		if type_ == PT_LOAD then loads[#loads + 1] = { address = address, at = offset, size = size }
		elseif type_ == PT_DYNAMIC then dynamic_at, dynamic_size = offset, size
		elseif type_ == PT_INTERP then found.interpreter = view.text(offset, math.min(size, MOST_PATH))
		elseif type_ == PT_NOTE then notes[#notes + 1] = { address = address, at = offset, size = size } end
	end
	local function place_of(address)
		--: is(address, Number)
		--: returns(Optional(Number))
		for _, one in ipairs(loads) do if address >= one.address and address < one.address + one.size then return one.at + address - one.address end end
		return nil
	end

	local is_pie = false
	if dynamic_at then
		found.is_dynamic = true
		local tags, values, strings_address, strings_size = {}, {}, nil, 0 --: is(tags, List(Number)); is(values, List(Number)); is(strings_address, Optional(Number))
		for i = 0, math.min(MOST_DYNAMIC, math.floor(dynamic_size / (2 * word))) - 1 do
			local tag, value = long(dynamic_at + i * 2 * word), long(dynamic_at + i * 2 * word + word)
			if tag == 0 then break end
			if tag == DT_STRTAB then strings_address = value
			elseif tag == DT_STRSZ then strings_size = value
			elseif tag == DT_FLAGS_1 then is_pie = math.floor(value / 0x08000000) % 2 == 1
			else tags[#tags + 1], values[#values + 1] = tag, value end
		end
		local strings_at = strings_address and place_of(strings_address)
		for i, tag in ipairs(tags) do
			local offset = values[i] or 0
			if not strings_at or offset >= strings_size then continue end
			if tag ~= DT_NEEDED and tag ~= DT_SONAME and tag ~= DT_RPATH and tag ~= DT_RUNPATH then continue end
			local text = view.text(strings_at + offset, math.min(MOST_PATH, strings_size - offset))
			if tag == DT_NEEDED then found.needed[#found.needed + 1] = text
			elseif tag == DT_SONAME then found.soname = text
			elseif tag == DT_RPATH then found.rpath = text
			else found.runpath = text end
		end
	end
	found.type = kind == 1 and "Relocatable object" or kind == 2 and "Executable" or kind == 3 and ((is_pie or found.interpreter) and "Position-independent executable" or "Shared object") or kind == 4 and "Core dump" or ("type %d"):format(kind)

	-- Notes: the sizes of a name and a description, a type, then both, each filled up to 4 bytes. The build ID is type 3 of "GNU".
	for _, segment in ipairs(notes) do
		local at, stop = segment.at, segment.at + math.min(segment.size, MOST_NOTES)
		while not found.build_id and at + 12 <= stop do
			local name_size, description_size, type_ = u32(at), u32(at + 4), u32(at + 8)
			local description_at = at + 12 + math.ceil(name_size / 4) * 4
			if description_at + description_size > stop then break end
			if type_ == 3 and name_size == 4 and view.part(at + 12, 4) == "GNU\0" and description_size <= 64 then
				found.build_id = hash.hex_from_bytes(view.part(description_at, description_size))
			end
			at = description_at + math.ceil(description_size / 4) * 4
		end
	end

	if section_count > 0 and section_size < (is_wide and 64 or 40) then error("its section headers are too short", 0) end
	local names_at, names_size = nil, 0 --: is(names_at, Optional(Number))
	if names_index < section_count then
		local at = section_at + names_index * section_size
		names_at, names_size = long(at + 8 + 2 * word), math.min(MOST_NAMES, long(at + 8 + 3 * word))
	end
	for i = 0, section_count - 1 do
		local at = section_at + i * section_size
		local name_at, type_, size = u32(at), u32(at + 4), long(at + 8 + 3 * word)
		local name = names_at and name_at < names_size and view.text(names_at + name_at, math.min(256, names_size - name_at)) or ""
		if type_ == SHT_SYMTAB then found.is_stripped = false end
		if name == ".debug_info" then found.has_debug_info = true end
		if i > 0 then found.sections[#found.sections + 1] = { name = name, type = SECTION_TYPES[type_] or ("0x%x"):format(type_), size_bytes = type_ == SHT_NOBITS and 0 or size } end
	end
	return found
end

return M
