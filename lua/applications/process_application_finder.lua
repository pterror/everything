-- Finds out which application of the desktop a process belongs to, for its icon. The result is the name of a desktop entry without ".desktop" (the desktop file ID, Desktop Entry
-- Specification 1.5), as processes.process_application describes it. A process says it in different ways, which are tried in this order:
--   1. Its systemd unit, if a desktop started the application in one of its own (systemd.io/DESKTOP_ENVIRONMENTS). Only for the first process in it, because a terminal's unit
--      also contains everything that is started in the terminal. In a unit of Flatpak, all processes belong to the application.
--   2. The name of its program: a desktop entry has the same name, or starts a program with this name.
--   3. Its parent, if that runs the same program, as the helper processes of browsers do.
local desktop_entry = require("programs.desktop_entry")
local process_applications = require("processes.process_application")
local text_operations = require("unicode.text_operations")

local M = {}

-- application_desktop_entry_directory_paths: If two contain an entry with the same name, the first one counts.
-- list_desktop_entry_directory, read_desktop_entry_file: Return nil if it can't be read.
--: ProcessApplicationFinderDependencies = {
--:   application_desktop_entry_directory_paths = List(String),
--:   list_desktop_entry_directory = Function({ String }, { Optional(List(String)) }),
--:   read_desktop_entry_file = Function({ String }, { Optional(String) }),
--: }
--: is_data_type(ProcessApplicationFinderDependencies)
-- How Chromium and Electron start their helper processes.
local SAME_PROGRAM_PATH = "/proc/self/exe"

-- Names of files and units differ in upper and lower case ("Telegram", "telegram") and in signs that units can't contain.
local function normalize_name(name)
	--: is(name, String)
	--: returns(String)
	return (text_operations.lowercase_ascii(name):gsub("[^%w.]", "_"))
end

local function get_program_name(program_path)
	--: is(program_path, String)
	--: returns(String)
	local file_name = program_path:match("[^/]*$") or ""
	-- Nixpkgs renames a program that it starts through a wrapper.
	return file_name:match("^%.(.+)%-wrapped_*$") or file_name
end

-- Chromium replaces the zero bytes between its arguments with spaces.
local function remove_options(process_argument)
	--: is(process_argument, String)
	--: returns(String)
	return process_argument:match("^(.-) %-") or process_argument
end

local function get_systemd_unit_name(process_control_groups)
	--: is(process_control_groups, String)
	--: returns(Optional(String))
	local unit_name = nil --: is(unit_name, Optional(String))
	-- The last one, as the user's service manager is a unit that contains the others. "0::" is the line of version 2.
	for path_component in (("\n" .. process_control_groups):match("\n0::([^\n]*)") or ""):gmatch("[^/]+") do
		if path_component:find("%.scope$") or path_component:find("%.service$") then unit_name = path_component end
	end
	return unit_name
end

-- "app[-LAUNCHER]-ID[@RANDOM].service" and "app[-LAUNCHER]-ID-RANDOM.scope", where "\x2d" is a "-" in the ID. Not every launcher escapes it or uses "@", so all readings are returned.
local function list_possible_ids_from_unit_name(unit_name)
	--: is(unit_name, String)
	--: returns(List(String))
	local unit_name_body = unit_name:match("^app%-(.+)%.%l+$")
	if not unit_name_body then return {} end
	local possible_ids = {} --: is(possible_ids, List(String))
	unit_name_body = unit_name_body:gsub("@.*$", "")
	for _, with_random_part in ipairs({ unit_name_body, unit_name_body:match("^[^-]+%-(.+)$") or "" }) do
		for _, possible_id in ipairs({ with_random_part, with_random_part:match("^(.+)%-[^-]*$") or "" }) do
			if possible_id ~= "" then
				possible_ids[#possible_ids + 1] = possible_id:gsub("\\x(%x%x)", function(digits) return string.char(tonumber(digits, 16) or 0) end)
			end
		end
	end
	return possible_ids
end

local function list_possible_program_names(process_identity)
	--: is(process_identity, process_applications.ProcessIdentity)
	--: returns(List(String))
	local program_names = { process_identity.process_display_name } --: is(program_names, List(String))
	-- For a script, the kernel's name is the script's, which comes after the interpreter.
	for _, process_argument in ipairs(process_identity.first_process_arguments) do
		local argument_path = remove_options(process_argument)
		if (argument_path:match("[^/]*$") or ""):sub(1, #process_identity.process_kernel_name) == process_identity.process_kernel_name then program_names[#program_names + 1] = argument_path end
	end
	program_names[#program_names + 1] = process_identity.process_kernel_name
	program_names[#program_names + 1] = remove_options(process_identity.first_process_arguments[1] or "")
	for i, program_name in ipairs(program_names) do program_names[i] = get_program_name(program_name) end
	return program_names
end

local function is_same_program(process_identity, parent_process_identity)
	--: is(process_identity, process_applications.ProcessIdentity); is(parent_process_identity, process_applications.ProcessIdentity)
	--: returns(Boolean)
	local program_path, parent_program_path = remove_options(process_identity.first_process_arguments[1] or ""), remove_options(parent_process_identity.first_process_arguments[1] or "")
	return program_path == SAME_PROGRAM_PATH or parent_program_path == SAME_PROGRAM_PATH or get_program_name(program_path) == get_program_name(parent_program_path)
end

-- The program that a desktop entry starts, and how many options it gets. nil if it gets other arguments, as in "flatpak run ID" and "sh -c COMMAND": then many different entries start that program.
local function read_started_program(exec)
	--: is(exec, String)
	--: returns(Optional(String), Number)
	local words = desktop_entry.parse_exec_without_field_codes(exec) or {}
	local program_word_index = 1
	if get_program_name(words[1] or "") == "env" then
		repeat program_word_index = program_word_index + 1 until not (words[program_word_index] or ""):find("=", 1, true)
	end
	local program_path = words[program_word_index]
	if not program_path then return nil, 0 end
	for i = program_word_index + 1, #words do if (words[i] or ""):sub(1, 1) ~= "-" then return nil, 0 end end
	return get_program_name(program_path), #words - program_word_index
end

-- The desktop entries are read once, for the first process.
function M.create_process_application_finder(dependencies)
	--: is(dependencies, ProcessApplicationFinderDependencies)
	--: returns(process_applications.FindProcessApplication)
	local id_by_normalized_id, id_by_normalized_program_name = {}, {} --: is(id_by_normalized_id, Map(String, String)); is(id_by_normalized_program_name, Map(String, String))
	local are_desktop_entries_read = false
	local function read_desktop_entries()
		--: returns()
		are_desktop_entries_read = true
		local is_known_id, rank_by_normalized_program_name = {}, {} --: is(is_known_id, Set(String)); is(rank_by_normalized_program_name, Map(String, Number))
		for _, directory_path in ipairs(dependencies.application_desktop_entry_directory_paths) do
			local file_names = dependencies.list_desktop_entry_directory(directory_path) or {}
			-- So that the same entry is found each time if two are equally suitable.
			table.sort(file_names)
			for _, file_name in ipairs(file_names) do
				local id = file_name:match("^(.+)%.desktop$")
				local entry_text = id and not is_known_id[id] and dependencies.read_desktop_entry_file(directory_path .. "/" .. file_name) or nil
				if not id or not entry_text then continue end
				is_known_id[id] = true
				local entry_keys = desktop_entry.read(entry_text)
				if entry_keys.Type ~= "Application" or entry_keys.Hidden == "true" then continue end
				local normalized_id = normalize_name(id)
				id_by_normalized_id[normalized_id] = id_by_normalized_id[normalized_id] or id
				local program_name, option_count = read_started_program(entry_keys.Exec or "")
				if program_name then
					-- Entries with options or outside the menu start a part of the application, such as a private window or what opens its links.
					local rank, normalized_program_name = option_count + (entry_keys.NoDisplay == "true" and 1000 or 0), normalize_name(program_name)
					local best_rank = rank_by_normalized_program_name[normalized_program_name]
					if not best_rank or rank < best_rank then id_by_normalized_program_name[normalized_program_name], rank_by_normalized_program_name[normalized_program_name] = id, rank end
				end
			end
		end
	end

	return function(process_identity, parent)
		--: is(process_identity, process_applications.ProcessIdentity); is(parent, Optional(process_applications.ParentProcessApplication))
		--: returns(Optional(String))
		if #process_identity.first_process_arguments == 0 then return nil end
		if not are_desktop_entries_read then read_desktop_entries() end
		local unit_name = get_systemd_unit_name(process_identity.process_control_groups)
		if unit_name and (unit_name:find("^app%-flatpak%-") or not parent or get_systemd_unit_name(parent.parent_process_identity.process_control_groups) ~= unit_name) then
			for _, possible_id in ipairs(list_possible_ids_from_unit_name(unit_name)) do
				local id = id_by_normalized_id[normalize_name(possible_id)]
				if id then return id end
			end
		end
		for _, program_name in ipairs(list_possible_program_names(process_identity)) do
			local normalized_program_name = normalize_name(program_name)
			local id = id_by_normalized_id[normalized_program_name] or id_by_normalized_program_name[normalized_program_name]
			if id then return id end
		end
		return parent and is_same_program(process_identity, parent.parent_process_identity) and parent.parent_desktop_file_id or nil
	end
end

return M
