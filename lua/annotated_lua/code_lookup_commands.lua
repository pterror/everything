-- The commands of look_up_code.lua, which says how to call them.
--
-- create_code_lookup_commands(dependencies) -> commands
--   list_lua_file_paths() -> the paths of all Lua files of the repository, from its root, sorted. read_repository_file(path) -> its bytes, or nil
--   list_top_folder_names() -> the names of the other folders at the root of the repository
--   declaration_reader: of source_declaration_reader.lua. function_type_matcher: of function_type_matching.lua
--   score_name_match, split_into_lowercase_words: of code_lookup/name_search_scoring.lua
--   resolve_module_name(path, name) -> the file that `require(name)` finds in that file, or nil
--   is_language_name(name) -> whether it is a name of Lua or of annotations, which no file here declares. library_path: of lua_library.lua
--   result_cache: a store of cache.lua. declaration_reader_version: a text that is another one whenever declaration_reader can say something else
--   find_definition_places(path, byte), find_reference_places(path, byte) -> the Result of find_definitions and find_references of
--     lua/writing/language_assistant.lua, once it is there. byte: counted from 0
--   run_git(arguments) -> the exit code and the output. load_query(query_code, globals) -> a function, or nil and why not
--   duplicated_code_finder: of duplicated_code_finder.lua. is_generated_source(source) -> whether a program wrote the file. is_third_party_path(path)
--   write_line(text)
-- commands[command_name](arguments) -> whether it could answer
local RESULT_LIMIT = 20
local USAGE_EXAMPLE_LIMIT = 8
local FILE_NAME_LIMIT = 8
local SOURCE_LINE_LIMIT = 80
local LINE_LENGTH_LIMIT = 150
local CHANGED_TOGETHER_COMMIT_LIMIT = 200
local REMOVAL_CANDIDATE_LIMIT = 60
local SHOWN_DUPLICATED_CODE_GROUP_LIMIT = 20
local SHOWN_DUPLICATED_CODE_COPY_LIMIT = 6

local function create_code_lookup_commands(dependencies)
	local write_line = dependencies.write_line
	local declaration_reader, function_type_matcher = dependencies.declaration_reader, dependencies.function_type_matcher
	local score_name_match, split_into_lowercase_words = dependencies.score_name_match, dependencies.split_into_lowercase_words
	local result_cache = dependencies.result_cache

	local function truncate_line(text)
		text = text:gsub("^%s+", ""):gsub("%s+$", "")
		return #text > LINE_LENGTH_LIMIT and text:sub(1, LINE_LENGTH_LIMIT - 3) .. "..." or text
	end
	local function first_sentence(comment_text)
		local paragraph = (comment_text:match("^(.-)\n%s*\n") or comment_text):gsub("%s+", " ")
		return truncate_line(paragraph:match("^(.-[%.!?])%s+[%u`]") or paragraph)
	end
	local function format_count(number, singular, plural)
		return number .. " " .. (number == 1 and singular or plural)
	end

	-- The index: what every file declares, and which files it requires -------------------------------------------------
	local code_index = nil
	local function read_code_index()
		if code_index then return code_index end
		code_index = { file_paths = dependencies.list_lua_file_paths(), files_by_path = {}, sources_by_path = {}, unparsable_paths = {}, declaration_count = 0 }
		for _, path in ipairs(code_index.file_paths) do
			local source = dependencies.read_repository_file(path) or ""
			local cache_key = result_cache.entry_key(path .. " declarations", source, dependencies.declaration_reader_version)
			local file_outline = result_cache.get(cache_key)
			if not file_outline then
				file_outline = declaration_reader.read_file_declarations(source)
				result_cache.put(cache_key, file_outline)
			end
			local file = { file_path = path, file_header_comment = file_outline.file_header_comment or "", declarations = file_outline.declarations or {},
				required_module_names = file_outline.required_module_names or {}, required_file_paths = {}, requiring_file_paths = {} }
			if file_outline.is_unparsable then code_index.unparsable_paths[#code_index.unparsable_paths + 1] = path end
			for _, declaration in ipairs(file.declarations) do
				declaration.file_path = path
				declaration.table_key_first_bytes = declaration.table_key_first_bytes or {}
				local prefix = declaration.enclosing_name ~= "" and declaration.enclosing_name .. "." or ""
				if declaration.is_in_returned_table then
					prefix = path:match("([^/]+)%.lua$") .. "."
				elseif declaration.owner_table_name then
					prefix = declaration.owner_table_name .. "."
				end
				declaration.qualified_name = declaration.declared_name == "(returned function)" and path:match("([^/]+)%.lua$") or prefix .. declaration.declared_name
				code_index.declaration_count = code_index.declaration_count + 1
			end
			code_index.files_by_path[path], code_index.sources_by_path[path] = file, source
		end
		for _, path in ipairs(code_index.file_paths) do
			local file, seen_paths = code_index.files_by_path[path], {}
			for _, module_name in ipairs(file.required_module_names) do
				local required_path = dependencies.resolve_module_name(path, module_name)
				if required_path and code_index.files_by_path[required_path] and not seen_paths[required_path] then
					seen_paths[required_path] = true
					file.required_file_paths[#file.required_file_paths + 1] = required_path
					table.insert(code_index.files_by_path[required_path].requiring_file_paths, path)
				end
			end
		end
		return code_index
	end

	local function list_line_first_bytes(path)
		local file = read_code_index().files_by_path[path]
		if not file.line_first_bytes then
			local line_first_bytes = { 1 }
			for first_byte in code_index.sources_by_path[path]:gmatch("\n()") do line_first_bytes[#line_first_bytes + 1] = first_byte end
			file.line_first_bytes = line_first_bytes
		end
		return file.line_first_bytes
	end
	-- -> the number of the line that a byte is in, and that line
	local function find_line_of_byte(path, byte)
		local line_first_bytes = list_line_first_bytes(path)
		local low, high = 1, #line_first_bytes
		while low < high do
			local middle = math.ceil((low + high) / 2)
			if line_first_bytes[middle] <= byte then low = middle else high = middle - 1 end
		end
		return low, code_index.sources_by_path[path]:match("[^\r\n]*", line_first_bytes[low])
	end
	local function find_innermost_enclosing_function(path, byte)
		local innermost = nil
		for _, declaration in ipairs(read_code_index().files_by_path[path].declarations) do
			if declaration.declaration_kind == "function" and declaration.declaration_first_byte <= byte and byte <= declaration.declaration_last_byte
				and (not innermost or declaration.declaration_first_byte >= innermost.declaration_first_byte) then
				innermost = declaration
			end
		end
		return innermost
	end

	local function format_declaration_signature(declaration)
		local kind = declaration.declaration_kind
		if declaration.declared_type_text ~= "" then
			return declaration.qualified_name .. (kind == "type" and " = " or ": ") .. declaration.declared_type_text
		elseif kind ~= "function" and kind ~= "interface member" then
			return declaration.qualified_name
		end
		local parameter_texts = {}
		for position, parameter in ipairs(declaration.parameter_list) do
			parameter_texts[position] = parameter.parameter_name .. (parameter.parameter_type_text ~= "" and ": " .. parameter.parameter_type_text or "")
		end
		local result_text = table.concat(declaration.result_type_texts, ", ")
		return declaration.qualified_name .. "(" .. table.concat(parameter_texts, ", ") .. ")" .. (result_text ~= "" and " -> " .. result_text or "")
	end
	local function format_declaration_location(declaration)
		return declaration.file_path .. ":" .. declaration.line_number
	end

	-- Which declaration is meant --------------------------------------------------------------------------------
	local function module_name_of_path(path)
		return (path:gsub("^lua/", ""):gsub("%.lua$", ""):gsub("/", "."))
	end
	local function ends_with_part(text, ending, separator)
		return text == ending or text:sub(-#ending - 1) == separator .. ending
	end
	local function find_named_declarations(declaration_name)
		read_code_index()
		local path_ending, name_or_line = declaration_name:match("^([^:]+%.lua):(.+)$")
		local matches = {}
		if path_ending then
			local line_number = tonumber(name_or_line)
			for _, path in ipairs(code_index.file_paths) do
				if ends_with_part(path, path_ending, "/") then
					local innermost = nil
					for _, declaration in ipairs(code_index.files_by_path[path].declarations) do
						if line_number then
							local first_line = find_line_of_byte(path, declaration.declaration_first_byte)
							local last_line = find_line_of_byte(path, declaration.declaration_last_byte)
							-- The one whose name is on that line, or else the innermost function around it
							if declaration.line_number == line_number or declaration.declaration_kind == "function" and first_line <= line_number
								and line_number <= last_line and not (innermost and innermost.line_number == line_number) then
								innermost = declaration
							end
						elseif declaration.declared_name == name_or_line or declaration.qualified_name == name_or_line then
							matches[#matches + 1] = declaration
						end
					end
					matches[#matches + 1] = innermost
				end
			end
			return matches
		end
		for _, path in ipairs(code_index.file_paths) do
			local module_name = module_name_of_path(path)
			for _, declaration in ipairs(code_index.files_by_path[path].declarations) do
				local qualified_name = declaration.qualified_name
				local module_qualified_name = declaration.declared_name == "(returned function)" and module_name
					or module_name .. "." .. (declaration.is_in_returned_table and declaration.declared_name or qualified_name)
				if declaration_name == declaration.declared_name or declaration_name == qualified_name or declaration_name == module_qualified_name
					or #declaration_name > #qualified_name and ends_with_part(module_qualified_name, declaration_name, ".") then
					matches[#matches + 1] = declaration
				end
			end
		end
		-- One that other files can get is more likely meant than a local one of the same name.
		local visible_matches = {}
		for _, declaration in ipairs(matches) do
			if declaration.is_visible_to_other_files then visible_matches[#visible_matches + 1] = declaration end
		end
		return #visible_matches == 1 and visible_matches or matches
	end

	local function write_nothing_found(searched_for)
		read_code_index()
		write_line("nothing found for " .. searched_for)
		write_line(("searched: %d declarations (functions, types, fields, interfaces) and the file names and header comments of %d Lua files of this repository")
			:format(code_index.declaration_count, #code_index.file_paths))
		write_line("not searched: locals that aren't functions, files that aren't Lua, and folders that start with \".\" or are built")
	end
	local function find_one_declaration(declaration_name)
		if not declaration_name then
			write_line("say which declaration: a name, Type.member, module.name, path.lua:name or path.lua:line")
			return nil
		end
		local matches = find_named_declarations(declaration_name)
		if #matches == 1 then return matches[1] end
		local module_path = "lua/" .. declaration_name:gsub("%.", "/") .. ".lua"
		if #matches == 0 and (code_index.files_by_path[declaration_name] or code_index.files_by_path[module_path]) then
			local path = code_index.files_by_path[declaration_name] and declaration_name or module_path
			write_line(path .. " is a file. show-project-overview " .. path .. " lists what it declares and which files require it")
		elseif #matches == 0 then
			write_nothing_found("'" .. declaration_name .. "'")
		else
			write_line(("'%s' can be any of %d; name one as path.lua:line"):format(declaration_name, #matches))
			for position = 1, math.min(#matches, RESULT_LIMIT) do
				local declaration = matches[position]
				write_line("  " .. format_declaration_location(declaration) .. "  " .. declaration.declaration_kind .. " " .. truncate_line(format_declaration_signature(declaration)))
			end
			if #matches > RESULT_LIMIT then write_line("  ... " .. #matches - RESULT_LIMIT .. " more") end
		end
		return nil
	end

	-- Usages ----------------------------------------------------------------------------------------------------------
	local declarations_by_path_and_byte = {}
	local function find_declaration_at(path, byte)
		local file = read_code_index().files_by_path[path]
		if not file then return nil end
		local by_byte = declarations_by_path_and_byte[path]
		if not by_byte then
			by_byte = {}
			for _, declaration in ipairs(file.declarations) do by_byte[declaration.name_first_byte] = declaration end
			declarations_by_path_and_byte[path] = by_byte
		end
		return by_byte[byte]
	end

	local function classify_usage(path, byte, name)
		local _, source_line = find_line_of_byte(path, byte)
		local following = code_index.sources_by_path[path]:sub(byte + #name, byte + #name + 40)
		if source_line:find("^%s*%-%-:") then return "in an annotation" end
		if source_line:find("^%s*function%s") and following:find("^%s*%(") or source_line:find("^%s*local%s+function%s+" .. name .. "%s*%(") then
			return "declaration"
		end
		if following:find("^%s*%??%.?%(") or following:find("^%s*[\"'{]") then return "call" end
		if following:find("^%s*=[^=]") or following:find("^%s*[%+%-%*/]=") then return "write" end
		return "read"
	end

	-- -> the places that use a declaration, sorted by file, without those that declare it; why that isn't all, or nil; and
	-- the declarations of which it is an implementation, as a function that is put into a table as a member of a type
	local usages_by_declaration = {}
	local function find_declaration_usages(declaration)
		read_code_index()
		local known = usages_by_declaration[declaration]
		if known then return known.usages, known.incomplete_reason, known.implemented end
		local path, name = declaration.file_path, declaration.declared_name
		local usages, seen_places, implemented, incomplete_reason = {}, {}, {}, nil
		local function add_usage(usage_path, first_byte, usage_kind)
			local place = usage_path .. " " .. first_byte
			if seen_places[place] or not code_index.files_by_path[usage_path] then return end
			seen_places[place] = true
			local line_number, source_line = find_line_of_byte(usage_path, first_byte)
			local enclosing = find_innermost_enclosing_function(usage_path, first_byte)
			usages[#usages + 1] = { file_path = usage_path, line_number = line_number, usage_first_byte = first_byte,
				usage_kind = usage_kind or classify_usage(usage_path, first_byte, name), source_line = source_line,
				enclosing_function_name = enclosing and enclosing.qualified_name }
		end
		local function add_references(at_path, at_byte)
			local result = dependencies.find_reference_places(at_path, at_byte - 1)
			if result.discriminator ~= "done" then
				incomplete_reason = incomplete_reason or result.error_message
			end
			for _, place in ipairs(result.value or {}) do
				local first_byte = place.start_byte + 1
				local is_declaring = place.relative_path == path and first_byte == declaration.name_first_byte
				for _, key_byte in ipairs(declaration.table_key_first_bytes) do
					is_declaring = is_declaring or place.relative_path == path and first_byte == key_byte
				end
				if not is_declaring then add_usage(place.relative_path, first_byte) end
			end
		end
		if name ~= "(returned function)" then
			add_references(path, declaration.name_first_byte)
			for _, key_byte in ipairs(declaration.table_key_first_bytes) do
				local result = dependencies.find_definition_places(path, key_byte - 1)
				local is_own_key = true
				for _, place in ipairs(result.value or {}) do
					if place.relative_path ~= path or place.start_byte + 1 ~= key_byte then
						is_own_key = false
						implemented[#implemented + 1] = find_declaration_at(place.relative_path, place.start_byte + 1)
					end
				end
				if is_own_key then add_references(path, key_byte) end
			end
		end
		-- Other files get it with `require`, under whatever name they choose.
		if declaration.is_returned_by_file then
			for _, requiring_path in ipairs(code_index.files_by_path[path].requiring_file_paths) do
				local source, from_byte = code_index.sources_by_path[requiring_path], 1
				while true do
					local first_byte, last_byte, module_name = source:find("require%s*%(?%s*[\"']([%w_%.]+)[\"']", from_byte)
					if not first_byte then break end
					from_byte = last_byte + 1
					if dependencies.resolve_module_name(requiring_path, module_name) == path then
						add_usage(requiring_path, first_byte, "require")
						local _, line_before = find_line_of_byte(requiring_path, first_byte)
						local local_name = line_before:match("^%s*local%s+([%a_][%w_]*)%s*=%s*require")
						if local_name then
							local line_number = find_line_of_byte(requiring_path, first_byte)
							local line_first_byte = list_line_first_bytes(requiring_path)[line_number]
							local local_byte = source:find(local_name, source:find("local", line_first_byte, true) + 5, true)
							-- Without the declaration of that local, which is no usage besides the `require`.
							seen_places[requiring_path .. " " .. local_byte] = true
							add_references(requiring_path, local_byte)
						end
					end
				end
			end
		end
		table.sort(usages, function(first, second)
			if first.file_path ~= second.file_path then return first.file_path < second.file_path end
			return first.usage_first_byte < second.usage_first_byte
		end)
		usages_by_declaration[declaration] = { usages = usages, incomplete_reason = incomplete_reason, implemented = implemented }
		return usages, incomplete_reason, implemented
	end

	local function write_usages(usages, limit)
		local used_paths, counts_by_kind, usage_kinds = {}, {}, {}
		local file_count = 0
		for _, usage in ipairs(usages) do
			if not used_paths[usage.file_path] then used_paths[usage.file_path], file_count = true, file_count + 1 end
			if not counts_by_kind[usage.usage_kind] then counts_by_kind[usage.usage_kind], usage_kinds[#usage_kinds + 1] = 0, usage.usage_kind end
			counts_by_kind[usage.usage_kind] = counts_by_kind[usage.usage_kind] + 1
		end
		table.sort(usage_kinds)
		local count_texts = {}
		for position, usage_kind in ipairs(usage_kinds) do count_texts[position] = counts_by_kind[usage_kind] .. " " .. usage_kind end
		write_line(("used in %s in %s%s"):format(format_count(#usages, "place", "places"), format_count(file_count, "file", "files"),
			#usages > 0 and " (" .. table.concat(count_texts, ", ") .. ")" or ""))
		-- A few are of as many files as they can be.
		local shown = usages
		if #usages > limit then
			local is_taken, taken_paths = {}, {}
			shown = {}
			for pass = 1, 2 do
				for position, usage in ipairs(usages) do
					if #shown < limit and not is_taken[position] and (pass == 2 or not taken_paths[usage.file_path]) then
						is_taken[position], taken_paths[usage.file_path], shown[#shown + 1] = true, true, usage
					end
				end
			end
		end
		for _, usage in ipairs(shown) do
			write_line(("  %s:%d%s  %s"):format(usage.file_path, usage.line_number,
				usage.enclosing_function_name and " in " .. usage.enclosing_function_name or "", truncate_line(usage.source_line)))
		end
		if #usages > #shown then write_line("  ... " .. #usages - #shown .. " more (list-declaration-usages --full-output)") end
	end

	-- What a list of usages can lack
	local function write_completeness(declaration, usages, incomplete_reason, implemented)
		for _, member in ipairs(implemented) do
			write_line(("also put into a table as %s (%s); calls through that are not counted here: list-declaration-usages %s")
				:format(member.qualified_name, format_declaration_location(member), format_declaration_location(member)))
		end
		if incomplete_reason then write_line("INCOMPLETE: " .. incomplete_reason) end
		local name = declaration.declared_name
		if name == "(returned function)" then return end
		local quoted_count, quoted_places = 0, {}
		for _, path in ipairs(code_index.file_paths) do
			local source, from_byte = code_index.sources_by_path[path], 1
			while true do
				local first_byte = source:find(name, from_byte, true)
				if not first_byte then break end
				from_byte = first_byte + #name
				if source:sub(first_byte - 1, first_byte - 1):find("[\"']") and source:sub(from_byte, from_byte):find("[\"']") then
					quoted_count = quoted_count + 1
					if #quoted_places < 3 then quoted_places[#quoted_places + 1] = path .. ":" .. (find_line_of_byte(path, first_byte)) end
				end
			end
		end
		if quoted_count > 0 then
			write_line(("not counted: \"%s\" is written as a string %s, which may refer to it: %s"):format(name, format_count(quoted_count, "time", "times"),
				table.concat(quoted_places, ", ")))
		end
		write_line("can be missing: usages through a value whose type the checker doesn't know (as in files without types), and through names that are "
			.. "built while the program runs"
			.. (#code_index.unparsable_paths > 0 and "; files that can't be parsed: " .. table.concat(code_index.unparsable_paths, " ") or ""))
	end

	-- -> the declarations that a declaration refers to, and the names whose declaration isn't known
	local function find_used_declarations(declaration)
		read_code_index()
		local path = declaration.file_path
		local function is_within_declaration(other)
			return other.file_path == path and other.declaration_first_byte >= declaration.declaration_first_byte
				and other.declaration_last_byte <= declaration.declaration_last_byte
		end
		local used_declarations, is_listed, unknown_names, is_unknown = {}, {}, {}, {}
		local referenced_names = declaration_reader.list_referenced_names(code_index.sources_by_path[path], declaration.declaration_first_byte,
			declaration.declaration_last_byte)
		for _, reference in ipairs(referenced_names) do
			local result = dependencies.find_definition_places(path, reference.name_first_byte - 1)
			if result.discriminator == "done" then
				for _, place in ipairs(result.value) do
					local used = place.relative_path ~= dependencies.library_path and find_declaration_at(place.relative_path, place.start_byte + 1)
					if used and not is_within_declaration(used) and not is_listed[used] then
						is_listed[used], used_declarations[#used_declarations + 1] = true, used
					end
				end
			elseif not is_unknown[reference.referenced_name] and not dependencies.is_language_name(reference.referenced_name) then
				is_unknown[reference.referenced_name], unknown_names[#unknown_names + 1] = true, reference.referenced_name
			end
		end
		return used_declarations, unknown_names
	end

	-- Overviews -------------------------------------------------------------------------------------------------------
	local function format_names(names, limit)
		local shown = {}
		for position = 1, math.min(#names, limit) do shown[position] = (names[position]:gsub("^lua/", "")) end
		return table.concat(shown, " ") .. (#names > limit and " +" .. #names - limit or "")
	end

	local function write_file_overview(path, is_full)
		local file = read_code_index().files_by_path[path]
		write_line(path .. "  (" .. format_count(#list_line_first_bytes(path) - 1, "line", "lines") .. ")")
		if file.file_header_comment ~= "" then write_line(file.file_header_comment) end
		if #file.required_file_paths > 0 then write_line("requires: " .. table.concat(file.required_file_paths, " ")) end
		write_line("required by " .. format_count(#file.requiring_file_paths, "file", "files")
			.. (#file.requiring_file_paths > 0 and ": " .. format_names(file.requiring_file_paths, is_full and #file.requiring_file_paths or FILE_NAME_LIMIT) or ""))
		local depths_by_function_name = {}
		local hidden_count = 0
		for _, declaration in ipairs(file.declarations) do
			local kind, depth = declaration.declaration_kind, 0
			local enclosing_depth = depths_by_function_name[declaration.enclosing_name]
			if kind == "function" then
				depth = enclosing_depth and enclosing_depth + 1 or 0
				depths_by_function_name[declaration.declared_name] = depth
			end
			if not is_full and (kind == "type field" or depth > 1) then
				hidden_count = hidden_count + 1
			else
				local signature = format_declaration_signature(declaration)
				if kind == "function" and declaration.enclosing_name ~= "" and not declaration.is_in_returned_table and not declaration.owner_table_name then
					-- The indentation says which function it is in.
					signature = signature:sub(#declaration.enclosing_name + 2)
				end
				local comment = declaration.documentation_comment ~= "" and declaration.documentation_comment ~= file.file_header_comment
					and "  -- " .. first_sentence(declaration.documentation_comment) or ""
				write_line(("%5d  %s%s%s"):format(declaration.line_number, ("  "):rep(depth), is_full and signature or truncate_line(signature), comment))
			end
		end
		if hidden_count > 0 then
			write_line(("not shown: %d fields of types and deeply nested functions (show-project-overview %s --full-output)"):format(hidden_count, path))
		end
		return true
	end

	-- The folders that these files require, or are required by, the most used first
	local function list_connected_folders(paths, relation_field, own_folder, folder_depth)
		local counts_by_folder, folders = {}, {}
		for _, path in ipairs(paths) do
			for _, other_path in ipairs(code_index.files_by_path[path][relation_field]) do
				local folder = (other_path:match("^" .. ("[^/]+/"):rep(folder_depth)) or other_path):gsub("/$", "")
				if other_path:sub(1, #own_folder + 1) ~= own_folder .. "/" then
					if not counts_by_folder[folder] then counts_by_folder[folder], folders[#folders + 1] = 0, folder end
					counts_by_folder[folder] = counts_by_folder[folder] + 1
				end
			end
		end
		table.sort(folders, function(first, second)
			if counts_by_folder[first] ~= counts_by_folder[second] then return counts_by_folder[first] > counts_by_folder[second] end
			return first < second
		end)
		return folders
	end

	-- What a folder is for: nothing declares that, so its document, or else the header of the file that most others require.
	local function describe_folder(folder, paths)
		local document = dependencies.read_repository_file("docs/" .. folder:match("[^/]+$") .. ".md")
		local paragraph = document and document:match("^#[^\n]*\n+([^\n#|`][^\n]*)")
		if paragraph then return first_sentence(paragraph) end
		local most_required = nil
		for _, path in ipairs(paths) do
			local file = code_index.files_by_path[path]
			if file.file_header_comment ~= "" and (not most_required or #file.requiring_file_paths > #most_required.requiring_file_paths) then most_required = file end
		end
		return most_required and most_required.file_path:sub(#folder + 2) .. ": " .. first_sentence(most_required.file_header_comment) or ""
	end

	local function write_folder_overview(folder)
		read_code_index()
		local prefix = folder == "" and "" or folder .. "/"
		local subfolder_names, paths_by_subfolder, direct_paths, all_paths = {}, {}, {}, {}
		for _, path in ipairs(code_index.file_paths) do
			if path:sub(1, #prefix) == prefix then
				all_paths[#all_paths + 1] = path
				local subfolder_name = path:sub(#prefix + 1):match("^([^/]+)/")
				if subfolder_name then
					if not paths_by_subfolder[subfolder_name] then
						paths_by_subfolder[subfolder_name], subfolder_names[#subfolder_names + 1] = {}, subfolder_name
					end
					table.insert(paths_by_subfolder[subfolder_name], path)
				else
					direct_paths[#direct_paths + 1] = path
				end
			end
		end
		if #all_paths == 0 then
			write_nothing_found("the folder or Lua file '" .. folder .. "'")
			return false
		end
		write_line((folder == "" and "the repository" or folder) .. "  (" .. format_count(#all_paths, "Lua file", "Lua files") .. ")")
		if folder ~= "" and folder ~= "lua" then
			write_line("requires: " .. format_names(list_connected_folders(all_paths, "required_file_paths", folder, 2), 12))
			write_line("required by: " .. format_names(list_connected_folders(all_paths, "requiring_file_paths", folder, 2), 12))
		end
		local folder_depth = math.max(select(2, prefix:gsub("/", "")) + 1, 2)
		for _, subfolder_name in ipairs(subfolder_names) do
			local subfolder, paths = prefix .. subfolder_name, paths_by_subfolder[subfolder_name]
			local required_folders = list_connected_folders(paths, "required_file_paths", subfolder, folder_depth)
			write_line(("%s/ (%d): %s%s"):format(subfolder_name, #paths, describe_folder(subfolder, paths),
				#required_folders > 0 and "  [requires " .. format_names(required_folders, 3) .. "]" or ""))
		end
		for _, path in ipairs(direct_paths) do
			local file = code_index.files_by_path[path]
			write_line(("%s: %s  [required by %d]"):format(path:sub(#prefix + 1), first_sentence(file.file_header_comment), #file.requiring_file_paths))
		end
		return true
	end

	-- Commands --------------------------------------------------------------------------------------------------------
	-- -> the arguments that aren't the option for full output, and whether that is one
	local function read_full_output_option(arguments)
		local others, is_full = {}, false
		for _, argument in ipairs(arguments) do
			if argument == "--full-output" then is_full = true else others[#others + 1] = argument end
		end
		return others, is_full
	end

	local commands = {}

	commands["show-project-overview"] = function(arguments)
		local others, is_full = read_full_output_option(arguments)
		local path = others[1] and others[1]:gsub("/$", "")
		read_code_index()
		if path and code_index.files_by_path[path] then return write_file_overview(path, is_full) end
		if path then return write_folder_overview(path) end
		write_line("The folders and files of lua/, where the code is. Other folders at the top: " .. format_names(dependencies.list_top_folder_names(), 20))
		write_line("Next: show-project-overview <folder or file.lua>, find-code <words>, show-declaration <name>")
		return write_folder_overview("lua")
	end

	commands["find-code"] = function(arguments)
		local others, is_full = read_full_output_option(arguments)
		local query_words = {}
		for _, argument in ipairs(others) do
			for _, word in ipairs(split_into_lowercase_words(argument)) do query_words[#query_words + 1] = word end
		end
		if #query_words == 0 then
			write_line("say what to look for: find-code <words of its name or of what it does>")
			return false
		end
		read_code_index()
		local matches = {}
		for _, path in ipairs(code_index.file_paths) do
			local file = code_index.files_by_path[path]
			local file_score = score_name_match(query_words, path:match("([^/]+)%.lua$"), file.file_header_comment)
			if file_score then
				matches[#matches + 1] = { match_score = file_score - 1, match_place = path, match_text = "file  " .. first_sentence(file.file_header_comment) }
			end
			for _, declaration in ipairs(file.declarations) do
				local score = declaration.declared_name ~= "(returned function)"
					and score_name_match(query_words, declaration.declared_name, declaration.documentation_comment .. " " .. declaration.enclosing_name)
				if score then
					if declaration.is_visible_to_other_files then score = score + 5 end
					if declaration.declaration_kind == "type field" then score = score - 3 end
					local comment = declaration.documentation_comment ~= "" and "  -- " .. first_sentence(declaration.documentation_comment) or ""
					matches[#matches + 1] = { match_score = score, match_place = format_declaration_location(declaration),
						match_text = declaration.declaration_kind .. " " .. truncate_line(format_declaration_signature(declaration)) .. comment }
				end
			end
		end
		table.sort(matches, function(first, second)
			if first.match_score ~= second.match_score then return first.match_score > second.match_score end
			return first.match_place < second.match_place
		end)
		if #matches == 0 then
			write_nothing_found("the words " .. table.concat(query_words, " "))
			return true
		end
		local shown_count = is_full and #matches or math.min(#matches, RESULT_LIMIT)
		for position = 1, shown_count do write_line(matches[position].match_place .. "  " .. matches[position].match_text) end
		if #matches > shown_count then write_line(("... %d more (--full-output, or add a word)"):format(#matches - shown_count)) end
		return true
	end

	commands["find-functions-by-type"] = function(arguments)
		local others, is_full = read_full_output_option(arguments)
		local parameter_types, result_types = {}, {}
		local usage = "say it as --parameter-type TYPE and --result-type TYPE, each as often as needed, or as 'Function({ String }, { Boolean })'"
		local position = 1
		while position <= #others do
			local argument = others[position]
			if argument == "--parameter-type" or argument == "--result-type" then
				position = position + 1
				local type_tree = others[position] and function_type_matcher.parse_type_text(others[position])
				if not type_tree then
					write_line("not a type as annotations write it: " .. tostring(others[position]))
					return false
				end
				table.insert(argument == "--parameter-type" and parameter_types or result_types, type_tree)
			else
				local type_tree = function_type_matcher.parse_type_text(argument)
				if not (type_tree and type_tree.type == "Call" and type_tree.callee.name == "Function" and #type_tree.args == 2) then
					write_line(usage)
					return false
				end
				for _, item in ipairs(type_tree.args[1].items or {}) do parameter_types[#parameter_types + 1] = item.value end
				for _, item in ipairs(type_tree.args[2].items or {}) do result_types[#result_types + 1] = item.value end
			end
			position = position + 1
		end
		if #parameter_types + #result_types == 0 then
			write_line(usage)
			return false
		end
		read_code_index()
		local matches, typed_count, untyped_count = {}, 0, 0
		for _, path in ipairs(code_index.file_paths) do
			for _, declaration in ipairs(code_index.files_by_path[path].declarations) do
				local kind = declaration.declaration_kind
				local has_types = declaration.declared_type_text ~= "" or #declaration.result_type_texts > 0
				for _, parameter in ipairs(declaration.parameter_list) do has_types = has_types or parameter.parameter_type_text ~= "" end
				if kind == "function" or kind == "interface member" or kind == "type field" then
					if has_types then typed_count = typed_count + 1 else untyped_count = untyped_count + 1 end
					local score = has_types and function_type_matcher.score_function_type_match(parameter_types, result_types, declaration)
					if score then
						matches[#matches + 1] = { match_score = score + (declaration.is_visible_to_other_files and 5 or 0), declaration = declaration }
					end
				end
			end
		end
		table.sort(matches, function(first, second)
			if first.match_score ~= second.match_score then return first.match_score > second.match_score end
			if first.declaration.file_path ~= second.declaration.file_path then return first.declaration.file_path < second.declaration.file_path end
			return first.declaration.line_number < second.declaration.line_number
		end)
		local shown_count = is_full and #matches or math.min(#matches, RESULT_LIMIT)
		for number = 1, shown_count do
			local declaration = matches[number].declaration
			write_line(format_declaration_location(declaration) .. "  " .. truncate_line(format_declaration_signature(declaration)))
		end
		if #matches > shown_count then write_line(("... %d more (--full-output, or add a type)"):format(#matches - shown_count)) end
		if #matches == 0 then write_line("no function has these types") end
		write_line(("searched the written types of %d functions and fields; %d have no written types and can't be found this way"):format(typed_count, untyped_count))
		return true
	end

	commands["show-declaration"] = function(arguments)
		local others, is_full = read_full_output_option(arguments)
		local declaration = find_one_declaration(others[1])
		if not declaration then return false end
		local path = declaration.file_path
		local first_line = find_line_of_byte(path, declaration.declaration_first_byte)
		local last_line = find_line_of_byte(path, declaration.declaration_last_byte)
		write_line(("%s %s  %s:%d-%d"):format(declaration.declaration_kind, declaration.qualified_name, path, first_line, last_line))
		if declaration.documentation_comment ~= "" then write_line(declaration.documentation_comment) end
		write_line(format_declaration_signature(declaration))
		write_line("")
		local line_first_bytes = list_line_first_bytes(path)
		local last_shown_line = is_full and last_line or math.min(last_line, first_line + SOURCE_LINE_LIMIT - 1)
		for line_number = first_line, last_shown_line do
			write_line(("%5d  %s"):format(line_number, code_index.sources_by_path[path]:match("[^\r\n]*", line_first_bytes[line_number])))
		end
		if last_shown_line < last_line then write_line(("... %d more lines (--full-output)"):format(last_line - last_shown_line)) end
		write_line("")
		local used_declarations, unknown_names = find_used_declarations(declaration)
		write_line("uses " .. format_count(#used_declarations, "declaration", "declarations") .. " of this repository")
		for _, used in ipairs(used_declarations) do write_line("  " .. format_declaration_location(used) .. "  " .. truncate_line(format_declaration_signature(used))) end
		if #unknown_names > 0 then
			write_line("names whose declaration isn't known or isn't in this repository: " .. format_names(unknown_names, 30))
		end
		local usages, incomplete_reason, implemented = find_declaration_usages(declaration)
		write_usages(usages, USAGE_EXAMPLE_LIMIT)
		write_completeness(declaration, usages, incomplete_reason, implemented)
		return true
	end

	commands["list-declaration-usages"] = function(arguments)
		local others, is_full = read_full_output_option(arguments)
		local declaration = find_one_declaration(others[1])
		if not declaration then return false end
		write_line(declaration.declaration_kind .. " " .. declaration.qualified_name .. "  " .. format_declaration_location(declaration))
		local usages, incomplete_reason, implemented = find_declaration_usages(declaration)
		write_usages(usages, is_full and #usages or RESULT_LIMIT)
		write_completeness(declaration, usages, incomplete_reason, implemented)
		return true
	end

	commands["preview-declaration-removal"] = function(arguments)
		local declaration = find_one_declaration(arguments[1])
		if not declaration then return false end
		local removed = { declaration }
		local function is_removed(path, byte)
			for _, one_removed in ipairs(removed) do
				if one_removed.file_path == path and one_removed.declaration_first_byte <= byte and byte <= one_removed.declaration_last_byte then return true end
			end
			return false
		end
		write_line("removing " .. declaration.declaration_kind .. " " .. declaration.qualified_name .. "  " .. format_declaration_location(declaration))
		local usages, incomplete_reason, implemented = find_declaration_usages(declaration)
		local remaining_usages = {}
		for _, usage in ipairs(usages) do
			if not is_removed(usage.file_path, usage.usage_first_byte) then remaining_usages[#remaining_usages + 1] = usage end
		end
		write_line("still needed by:")
		write_usages(remaining_usages, RESULT_LIMIT)
		-- What only the removed declarations use, and then what only those use, and so on. Fields and members belong to their type.
		local candidates, is_candidate = {}, { [declaration] = true }
		local function add_candidates(removed_declaration)
			for _, used in ipairs((find_used_declarations(removed_declaration))) do
				local kind = used.declaration_kind
				if not is_candidate[used] and (kind == "function" or kind == "type" or kind == "value") then
					is_candidate[used], candidates[#candidates + 1] = true, used
				end
			end
		end
		add_candidates(declaration)
		local is_gone = {}
		local found_more = true
		while found_more do
			found_more = false
			for position = 1, math.min(#candidates, REMOVAL_CANDIDATE_LIMIT) do
				local candidate = candidates[position]
				if not is_gone[candidate] then
					local candidate_usages, _, candidate_implemented = find_declaration_usages(candidate)
					local is_needed = #candidate_implemented > 0
					for _, usage in ipairs(candidate_usages) do
						local is_in_itself = usage.file_path == candidate.file_path and usage.usage_first_byte >= candidate.declaration_first_byte
							and usage.usage_first_byte <= candidate.declaration_last_byte
						-- The line that returns it from its file is no use of it.
						local is_return = usage.file_path == candidate.file_path and candidate.is_returned_by_file and usage.source_line:find("^return%f[%W]")
						is_needed = is_needed or not (is_removed(usage.file_path, usage.usage_first_byte) or is_in_itself or is_return)
					end
					if not is_needed then
						is_gone[candidate], found_more = true, true
						removed[#removed + 1] = candidate
						add_candidates(candidate)
					end
				end
			end
		end
		write_line("nothing else needs afterwards: " .. format_count(#removed - 1, "declaration", "declarations"))
		for position = 2, #removed do write_line("  " .. format_declaration_location(removed[position]) .. "  " .. truncate_line(format_declaration_signature(removed[position]))) end
		if #candidates > REMOVAL_CANDIDATE_LIMIT then
			write_line(("INCOMPLETE: only %d of the %d declarations that it leads to were looked at"):format(REMOVAL_CANDIDATE_LIMIT, #candidates))
		end
		write_completeness(declaration, usages, incomplete_reason, implemented)
		return true
	end

	commands["find-duplicated-code"] = function(arguments)
		local other_arguments, is_full = read_full_output_option(arguments)
		local requested_paths, includes_generated_files = {}, false
		for _, argument in ipairs(other_arguments) do
			if argument == "--include-generated-files" then
				includes_generated_files = true
			elseif argument:find("^%-%-") then
				write_line("unknown option " .. argument .. ": find-duplicated-code [FOLDER or FILE]... [--include-generated-files] [--full-output]")
				return false
			else
				requested_paths[#requested_paths + 1] = (argument:gsub("/$", ""))
			end
		end
		local function is_requested_path(path)
			for _, requested_path in ipairs(requested_paths) do
				if path == requested_path or path:sub(1, #requested_path + 1) == requested_path .. "/" then return true end
			end
			return #requested_paths == 0
		end

		local searched_source_files, left_out_generated_file_count = {}, 0
		for _, path in ipairs(dependencies.list_lua_file_paths()) do
			if not dependencies.is_third_party_path(path) then
				local source = dependencies.read_repository_file(path) or ""
				if includes_generated_files or not dependencies.is_generated_source(source) then
					searched_source_files[#searched_source_files + 1] = { file_path = path, source = source }
				else
					left_out_generated_file_count = left_out_generated_file_count + 1
				end
			end
		end
		-- A mistyped path would otherwise read as "nothing is duplicated there".
		for _, requested_path in ipairs(requested_paths) do
			local is_requested_path_searched = false
			for _, source_file in ipairs(searched_source_files) do
				local path = source_file.file_path
				is_requested_path_searched = is_requested_path_searched or path == requested_path or path:sub(1, #requested_path + 1) == requested_path .. "/"
			end
			if not is_requested_path_searched then
				write_line("no searched Lua file at " .. requested_path .. ": a path starts at the root of the repository, and generated files need --include-generated-files")
				return false
			end
		end
		local duplicated_code_groups, unparsable_file_paths = dependencies.duplicated_code_finder.find_duplicated_code(searched_source_files)

		local requested_duplicated_code_groups = {}
		for _, duplicated_code_group in ipairs(duplicated_code_groups) do
			for _, code_copy in ipairs(duplicated_code_group.code_copies) do
				if is_requested_path(code_copy.file_path) then
					requested_duplicated_code_groups[#requested_duplicated_code_groups + 1] = duplicated_code_group
					break
				end
			end
		end

		write_line(("%s, the most worth merging first. %s searched%s%s"):format(format_count(#requested_duplicated_code_groups, "group of copies", "groups of copies"),
			format_count(#searched_source_files, "Lua file", "Lua files"),
			left_out_generated_file_count > 0 and (", %d generated ones left out (--include-generated-files)"):format(left_out_generated_file_count) or "",
			#unparsable_file_paths > 0 and ", can't be parsed: " .. format_names(unparsable_file_paths, FILE_NAME_LIMIT) or ""))
		local shown_group_count = is_full and #requested_duplicated_code_groups or math.min(#requested_duplicated_code_groups, SHOWN_DUPLICATED_CODE_GROUP_LIMIT)
		for group_position = 1, shown_group_count do
			local duplicated_code_group = requested_duplicated_code_groups[group_position]
			local code_copies = duplicated_code_group.code_copies
			write_line(("%d. %d copies of %s, %s%s; merging removes about %d syntax nodes"):format(group_position, #code_copies,
				duplicated_code_group.copies_are_whole_functions and "a function" or "statements", format_count(duplicated_code_group.copy_line_count, "line", "lines"),
				duplicated_code_group.differing_value_count > 0 and ", differing in " .. format_count(duplicated_code_group.differing_value_count, "value", "values") or "",
				duplicated_code_group.removable_syntax_node_count))
			local shown_copy_count = is_full and #code_copies or math.min(#code_copies, SHOWN_DUPLICATED_CODE_COPY_LIMIT)
			for copy_position = 1, shown_copy_count do
				local code_copy = code_copies[copy_position]
				write_line(("   %s:%d-%d  %s"):format(code_copy.file_path, code_copy.first_line_number, code_copy.last_line_number, truncate_line(code_copy.first_source_line)))
			end
			if #code_copies > shown_copy_count then write_line(("   ... %d more copies (--full-output)"):format(#code_copies - shown_copy_count)) end
		end
		if #requested_duplicated_code_groups > shown_group_count then write_line(("... %d more groups (--full-output, or name a folder or file)"):format(#requested_duplicated_code_groups - shown_group_count)) end
		return true
	end

	commands["query-code"] = function(arguments)
		if not arguments[1] or arguments[2] then
			write_line("say it as one argument of Lua code; the head of lua/annotated_lua/look_up_code.lua says what it can use")
			return false
		end
		read_code_index()
		local source_files, declarations = {}, {}
		for _, path in ipairs(code_index.file_paths) do
			source_files[#source_files + 1] = code_index.files_by_path[path]
			for _, declaration in ipairs(code_index.files_by_path[path].declarations) do declarations[#declarations + 1] = declaration end
		end
		local function list_transitively_related_files(start_path, relation_field)
			local is_reached, unvisited_paths = {}, { start_path }
			while #unvisited_paths > 0 do
				local path = table.remove(unvisited_paths)
				for _, other_path in ipairs(assert(code_index.files_by_path[path], "no such file: " .. path)[relation_field]) do
					if not is_reached[other_path] then is_reached[other_path], unvisited_paths[#unvisited_paths + 1] = true, other_path end
				end
			end
			local reached_paths = {}
			for _, path in ipairs(code_index.file_paths) do reached_paths[#reached_paths + 1] = is_reached[path] and path or nil end
			return reached_paths
		end
		local query_globals = {
			source_files = source_files, declarations = declarations, source_files_by_path = code_index.files_by_path,
			list_transitively_required_files = function(path) return list_transitively_related_files(path, "required_file_paths") end,
			list_transitively_requiring_files = function(path) return list_transitively_related_files(path, "requiring_file_paths") end,
			find_declaration_usages = function(declaration) return (find_declaration_usages(declaration)) end,
			find_used_declarations = function(declaration) return (find_used_declarations(declaration)) end,
			find_named_declarations = find_named_declarations,
			format_declaration_signature = format_declaration_signature, format_declaration_location = format_declaration_location,
			read_file_source = function(path) return code_index.sources_by_path[path] end,
			print = function(...)
				local parts = {}
				for position = 1, select("#", ...) do parts[position] = tostring((select(position, ...))) end
				write_line(table.concat(parts, "\t"))
			end,
			ipairs = ipairs, pairs = pairs, next = next, select = select, tostring = tostring, tonumber = tonumber, type = type, unpack = unpack,
			string = string, table = table, math = math,
		}
		local query, load_error = dependencies.load_query(arguments[1], query_globals)
		if not query then
			write_line(tostring(load_error))
			return false
		end
		local is_ok, query_error = pcall(query)
		if not is_ok then write_line("the query failed: " .. tostring(query_error)) end
		return is_ok
	end

	commands["list-files-changed-together"] = function(arguments)
		local path = arguments[1]
		if not path then
			write_line("say which file or folder: list-files-changed-together PATH")
			return false
		end
		local exit_code, log = dependencies.run_git({ "log", "--no-merges", "-n", tostring(CHANGED_TOGETHER_COMMIT_LIMIT), "--format=%x01%h %as %s",
			"--full-diff", "--name-only", "--", path })
		if exit_code ~= 0 or log == "" then
			write_line("git knows no commit that changed " .. path)
			return false
		end
		local commit_titles, counts_by_path, changed_paths = {}, {}, {}
		for commit_text in log:gmatch("[^\1]+") do
			commit_titles[#commit_titles + 1] = commit_text:match("^[^\n]*")
			for changed_path in commit_text:gsub("^[^\n]*", ""):gmatch("[^\n]+") do
				if changed_path ~= path and changed_path:sub(1, #path + 1) ~= path .. "/" then
					if not counts_by_path[changed_path] then counts_by_path[changed_path], changed_paths[#changed_paths + 1] = 0, changed_path end
					counts_by_path[changed_path] = counts_by_path[changed_path] + 1
				end
			end
		end
		table.sort(changed_paths, function(first, second)
			if counts_by_path[first] ~= counts_by_path[second] then return counts_by_path[first] > counts_by_path[second] end
			return first < second
		end)
		write_line(format_count(#commit_titles, "commit", "commits") .. " changed " .. path
			.. (#commit_titles == CHANGED_TOGETHER_COMMIT_LIMIT and " (only the latest ones are counted)" or "") .. ". The latest:")
		for position = 1, math.min(#commit_titles, 5) do write_line("  " .. truncate_line(commit_titles[position])) end
		write_line("files changed in the same commits (number of commits, file):")
		for position = 1, math.min(#changed_paths, RESULT_LIMIT) do
			write_line(("  %3d  %s"):format(counts_by_path[changed_paths[position]], changed_paths[position]))
		end
		if #changed_paths > RESULT_LIMIT then write_line("  ... " .. #changed_paths - RESULT_LIMIT .. " more") end
		return true
	end

	return commands
end

return create_code_lookup_commands
