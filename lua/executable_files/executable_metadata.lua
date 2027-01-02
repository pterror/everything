-- What a program or library says about itself, whichever of the formats here it has: ELF (executable_files.elf) or PE (executable_files.pe: Windows .exe, .dll,
-- .sys). Only headers are read, wherever they are in the file (executable_files.random_access_reader); nothing is loaded or run. An .msi isn't one of these: it is a
-- compound file with a database in it.
--
--   reading.new({ is_there }) -> Reading. is_there(path): whether this computer has a file at that path, for an ELF file's interpreter; nil: nobody can say
--   Reading: is_named(name): whether the name ends like one of these. matches(begins): whether a file that begins like this is one
--     show(file, name, told) -> a Running: told(done(Shown)); done(nil) for a file of another format; failed for a damaged one, with the reason as a fragment
--       Shown: json: for the view of data files: the facts first, then lists. open: the entries that are unfolded at first
--     icon(file, told) -> a Running: told(done(an .ico file with the largest icon of a PE file)), or done(nil)
--     find_by(others) -> a files.file_search ReadProperties: these of files that are named as programs or have no ending, and what `others` reads of the rest
--   Found by (search.property): format ("ELF", "PE"), architecture, executable_type, interpreter, subsystem, description, product, company, version, signed_by
--
-- The parsers are checked Lua on strings, as those for image metadata, so no locked process is used for them. The icon is decoded by the reader
-- of images, in its locked process.
local bytes = require("image.metadata.bytes")
local days = require("times.days")
local elfs = require("executable_files.elf")
local entries = require("image.metadata.entries")
local file_finding = require("files.file_search")
local files = require("files.file")
local json = require("web.json")
local pes = require("executable_files.pe")
local property = require("search.property")
local results = require("results")
local tensors = require("model_weights.tensor")
local windows = require("executable_files.random_access_reader")

local M = {}

--: local Entry = entries.MetadataEntry
--: local Shown = entries.JsonDocumentView
--: Options = { file_exists = Optional(Function({ String }, { Boolean })) }
--: is_data_type(Options)
--: ExecutableMetadataReader = {
--:   is_named = Function({ String }, { Boolean }),
--:   matches = Function({ String }, { Boolean }),
--:   read_json_view = Function({ files.File, Optional(String), results.ResultCallback(Optional(Shown)) }, { results.Operation }),
--:   icon = Function({ files.File, results.ResultCallback(Optional(String)) }, { results.Operation }),
--:   find_by = Function({ file_finding.PropertyReader }, { file_finding.PropertyReader }),
--: }
--: Found = { elf = Optional(elfs.Found), pe = Optional(pes.Found) }

-- Has to change when `find_by` returns something else for the same file.
local VERSION = "executables 1"
local MONTHS = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }
local ENDINGS = {} --: is(ENDINGS, Set(String))
for one in ("exe dll sys ocx scr cpl efi mui drv so o ko elf"):gmatch("%S+") do ENDINGS[one] = true end
-- The strings of a version resource that come before the rest, with what they are called here.
local STRINGS = { { "FileDescription", "Description" }, { "ProductName", "Product" }, { "CompanyName", "Company" }, { "OriginalFilename", "Original file name" }, { "LegalCopyright", "Copyright" } } --: is(STRINGS, List(List(String)))

local function is_named(name)
	--: is(name, String)
	--: returns(Boolean)
	local ending = (name:match("%.([^.]+)$") or ""):lower()
	-- Libraries with a version: libc.so.6.
	return ENDINGS[ending] == true or name:find("%.so%.[%d.]+$") ~= nil
end

local function matches(begins)
	--: is(begins, String)
	--: returns(Boolean)
	return elfs.matches(begins) or pes.matches(begins)
end

local function list_texts(texts)
	--: is(texts, List(String))
	--: returns(String)
	local out = {} --: is(out, List(String))
	for i, one in ipairs(texts) do out[i] = json.serialize_text(bytes.utf8_from_utf8_or_latin1(one)) end
	return "[" .. table.concat(out, ", ") .. "]"
end

local function show_elf(found, is_there)
	--: is(found, elfs.Found); is(is_there, Optional(Function({ String }, { Boolean })))
	--: returns(Shown)
	local out = {} --: is(out, List(Entry))
	entries.add_text(out, "Format", ("ELF %d-bit, %s-endian"):format(found.class, found.is_big_endian and "big" or "little"))
	entries.add_text(out, "Type", found.type)
	entries.add_text(out, "Machine", found.machine)
	entries.add_text(out, "OS ABI", found.abi)
	entries.add_text(out, "Linking", found.type ~= "Relocatable object" and found.type ~= "Core dump" and (found.is_dynamic and "Dynamic" or "Static") or nil)
	local interpreter = found.interpreter
	if interpreter then entries.add_text(out, "Interpreter", interpreter .. (is_there and not is_there(interpreter) and " (not found)" or "")) end
	entries.add_text(out, "SONAME", found.soname)
	if #found.needed > 0 then out[#out + 1] = entries.create_json_entry("Needed libraries", list_texts(found.needed)) end
	entries.add_text(out, "RPATH", found.rpath)
	entries.add_text(out, "RUNPATH", found.runpath)
	entries.add_text(out, "Build ID", found.build_id)
	out[#out + 1] = entries.create_json_entry("Stripped", found.is_stripped and "true" or "false")
	if found.has_debug_info then out[#out + 1] = entries.create_json_entry("Debug info", "true") end
	local rows = {} --: is(rows, List(String))
	for i, one in ipairs(found.sections) do rows[i] = ('    { "Name": %s, "Type": %s, "Bytes": %.0f }'):format(json.serialize_text(bytes.utf8_from_utf8_or_latin1(one.name)), json.serialize_text(one.type), one.size_bytes) end
	if #rows > 0 then out[#out + 1] = entries.create_json_entry("Sections", "[\n" .. table.concat(rows, ",\n") .. "\n  ]") end
	local shown = { json = entries.serialize_entries(out), open = { "/0/Needed libraries" } } --: is(shown, Shown)
	return shown
end

-- "Jul 4, 2024 18:30:05 UTC".
local function write_time(unix_seconds)
	--: is(unix_seconds, Number)
	--: returns(String)
	local day, hour, minute, second = days.date_and_time_from_clock(unix_seconds)
	return ("%s %d, %d %02d:%02d:%02d UTC"):format(MONTHS[day.month] or "", day.day, day.year, hour, minute, second)
end

-- The first language's string with this key.
local function string_of(found, key)
	--: is(found, pes.Found); is(key, String)
	--: returns(Optional(String))
	local first = found.versions[1]
	for _, one in ipairs(first and first.strings or {}) do if one.key == key and one.value ~= "" then return one.value end end
	return nil
end

local function show_pe(found)
	--: is(found, pes.Found)
	--: returns(Shown)
	local out, open = {}, { "/0/Imported libraries" } --: is(out, List(Entry)); is(open, List(String))
	entries.add_text(out, "Format", found.format)
	entries.add_text(out, "Type", found.is_library and "DLL" or "Executable")
	entries.add_text(out, "Machine", found.machine)
	entries.add_text(out, "Subsystem", found.subsystem)
	local built = found.built_at_unix_seconds
	entries.add_text(out, "Timestamp", built and write_time(built) or nil)
	for _, one in ipairs(STRINGS) do entries.add_text(out, one[2] or "", string_of(found, one[1] or "")) end
	entries.add_text(out, "File version", found.file_version)
	entries.add_text(out, "Product version", found.product_version)
	entries.add_text(out, "Signed by", found.signed_by or found.is_signed and "Unknown signer" or nil)
	entries.add_text(out, "Certificate issuer", found.issuer)
	entries.add_text(out, ".NET runtime", found.runtime)
	entries.add_text(out, "Requested execution level", found.execution_level)
	if #found.versions > 0 then
		local languages = {} --: is(languages, List(Entry))
		for i, version in ipairs(found.versions) do
			local strings = {} --: is(strings, List(Entry))
			for _, one in ipairs(version.strings) do strings[#strings + 1] = entries.create_text_entry(one.key, one.value) end
			languages[i] = entries.create_group_entry(version.language, strings)
		end
		out[#out + 1] = entries.create_group_entry("Version information", languages)
		if #languages == 1 then open[#open + 1] = "/0/Version information" end
	end
	if #found.imports > 0 then out[#out + 1] = entries.create_json_entry("Imported libraries", list_texts(found.imports)) end
	if #found.delayed_imports > 0 then out[#out + 1] = entries.create_json_entry("Delay-loaded libraries", list_texts(found.delayed_imports)) end
	entries.add_text(out, "Library name", found.library_name)
	local exported = found.export_count
	if exported then out[#out + 1] = entries.create_json_entry("Exports", json.serialize_number(exported)) end
	local rows = {} --: is(rows, List(String))
	for i, one in ipairs(found.sections) do rows[i] = ('    { "Name": %s, "Virtual bytes": %.0f, "Bytes": %.0f }'):format(json.serialize_text(one.name), one.virtual_bytes, one.size_bytes) end
	if #rows > 0 then out[#out + 1] = entries.create_json_entry("Sections", "[\n" .. table.concat(rows, ",\n") .. "\n  ]") end
	entries.add_text(out, "Manifest", found.manifest)
	local shown = { json = entries.serialize_entries(out), open = open } --: is(shown, Shown)
	return shown
end

local function list_properties(found)
	--: is(found, Found)
	--: returns(List(property.Property))
	local out = {} --: is(out, List(property.Property))
	local function add(name, text)
		--: is(name, String); is(text, Optional(String))
		--: returns()
		if text and text ~= "" then out[#out + 1] = { discriminator = "text", name = name, text = text:sub(1, 1000):gsub("[\192-\255]?[\128-\191]*$", "") } end
	end
	local elf, pe = found.elf, found.pe
	if elf then
		add("format", "ELF")
		add("architecture", elf.machine)
		add("executable_type", elf.type)
		add("interpreter", elf.interpreter)
	end
	if pe then
		add("format", "PE")
		add("architecture", pe.machine)
		add("executable_type", pe.is_library and "DLL" or "Executable")
		add("subsystem", pe.subsystem)
		add("description", string_of(pe, "FileDescription"))
		add("product", string_of(pe, "ProductName"))
		add("company", string_of(pe, "CompanyName"))
		add("version", pe.file_version)
		add("signed_by", pe.signed_by)
	end
	return out
end

local function read(file, name, told)
	--: is(file, files.File); is(name, Optional(String)); is(told, results.ResultCallback(Optional(Found)))
	--: returns(results.Operation)
	local steps, size, is_over = results.create_operation_sequence(), file.size_bytes, false
	if not size then
		told(results.success(nil))
		return steps.operation
	end
	local need = windows.create_file_part_request_function(file, steps, function() return is_over end, function(got)
		is_over = true
		told(got)
	end)
	--: is(need, tensors.ByteRangeReader)
	windows.run(size, need, function(view)
		local begins = view.part(0, math.min(size, 64))
		local found = nil --: is(found, Optional(Found))
		if elfs.matches(begins) then found = { elf = elfs.read(view) }
		elseif pes.matches(begins) then found = { pe = pes.read(view) }
		elseif name and is_named(name) then error("not a program", 0) end
		if not is_over then
			is_over = true
			told(results.success(found))
		end
	end, function(why)
		if is_over then return end
		is_over = true
		told(results.failed(why))
	end)
	return steps.operation
end

function M.new(o)
	--: is(o, Options)
	--: returns(ExecutableMetadataReader)
	local function show(file, name, told)
		--: is(file, files.File); is(name, Optional(String)); is(told, results.ResultCallback(Optional(Shown)))
		--: returns(results.Operation)
		return read(file, name, function(read_)
			if read_.discriminator ~= "done" then return told(read_) end
			local found = read_.value
			local elf, pe = found and found.elf, found and found.pe
			told(results.success(elf and show_elf(elf, o.file_exists) or pe and show_pe(pe) or nil))
		end)
	end
	local function icon(file, told)
		--: is(file, files.File); is(told, results.ResultCallback(Optional(String)))
		--: returns(results.Operation)
		return read(file, nil, function(read_)
			if read_.discriminator ~= "done" then return told(results.success(nil)) end
			local found = read_.value
			local pe = found and found.pe
			told(results.success(pe and pe.icon or nil))
		end)
	end
	local function find_by(others)
		--: is(others, file_finding.PropertyReader)
		--: returns(file_finding.PropertyReader)
		local function read_properties(file, name, told)
			--: is(file, files.File); is(name, Optional(String)); is(told, results.ResultCallback(Optional(List(property.Property))))
			-- Programs of Linux have no ending.
			if not name or not is_named(name) and name:find(".", 2, true) then return others.read_properties(file, name, told) end
			return read(file, name, function(read_)
				-- Without them, the file can still be found by its name.
				if read_.discriminator == "failed" then return told(results.success(nil)) end
				if read_.discriminator ~= "done" then return told(read_) end
				local found = read_.value
				if not found then return others.read_properties(file, name, told) end
				told(results.success(list_properties(found)))
			end)
		end
		--: is(read_properties, file_finding.ReadPropertiesFunction)
		local own = { reader_version = others.reader_version .. ", " .. VERSION, read_properties = read_properties } --: is(own, file_finding.PropertyReader)
		return own
	end
	local new = { is_named = is_named, matches = matches, read_json_view = show, icon = icon, find_by = find_by } --: is(new, ExecutableMetadataReader)
	return new
end

return M
