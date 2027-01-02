-- Generates, from the declarations of a module, what stored_values.stored_value_repository.StoredValueRepository(T) needs of each of its stored types: the reading,
-- which checks the data, the writing, and the fields that conditions and orders are made of. The type checker checks the generated module like other code,
-- so a declaration that changed without it being generated again is an error.
--
-- A stored type is named by --: SomeTypeStoredName = stored_value_repository.TypeStoredUnderName("name", SomeType). Each field of it, and of the records inside
-- it, is StoredUnderName("name", Type), where Type is String, Number, Boolean, a OneOf of texts, stores.StoredObject (a link), stores.Content, a record with
-- a declared name or a List, each of which can be Optional, except as the item of a list.

local M = {}

-- The fields that docs/store.md gives a fixed meaning; a value of a stored type has none of it. "title" is allowed for a text, which links then show.
local NAMES_WITH_FIXED_MEANING = { of = true, where = true, on = true, quote = true, gone = true, kind = true }
local SCALARS = { String = { storage_kind = "text", content_field = "stored_text", constructor = "create_text_field_content", field = "text", lua_type = "string" },
	Number = { storage_kind = "number", content_field = "stored_number", constructor = "create_number_field_content", field = "number", lua_type = "number" },
	Boolean = { storage_kind = "flag", content_field = "stored_flag", constructor = "create_flag_field_content", field = "flag", lua_type = "boolean" } }

local function snake_case(name) return (name:gsub("(%l)(%u)", "%1_%2"):gsub("(%u)(%u%l)", "%1_%2"):lower()) end

-- parse: that of lua/annotated_lua/syntax.lua. fold_text: unicode.search_folding.fold_for_search. module_name: the module that declares the types.
-- read_module(module_name): the text of that module and of each module whose types it uses. hash(text): a short digest.
function M.generate_stored_types_source(parse, fold_text, module_name, read_module, hash)
	local modules, sources_by_name = {}, {}
	local function load(name)
		if modules[name] then return modules[name] end
		local source = read_module(name)
		local chunk = assert(parse(source))
		local one = { name = name, types = {}, order = {}, required = {} }
		modules[name], sources_by_name[name] = one, source
		local function note_require(target, value)
			if value and value.type == "Call" and value.callee.type == "Name" and value.callee.name == "require" then one.required[target] = value.args[1].value end
		end
		for _, statement in ipairs(chunk.body) do
			if statement.type == "Local" then
				for index, local_name in ipairs(statement.names) do note_require(local_name.name, statement.values[index]) end
			elseif statement.type == "Annotation" then
				for _, annotation in ipairs(statement.statements) do
					if annotation.type == "Local" then
						note_require(annotation.names[1].name, annotation.values[1])
						one.types[annotation.names[1].name] = annotation.values[1]
					elseif annotation.type == "Assign" and annotation.targets[1].type == "Name" then
						one.types[annotation.targets[1].name] = annotation.values[1]
						one.order[#one.order + 1] = annotation.targets[1].name
					end
				end
			end
		end
		return one
	end

	local function fail(context, what) error(context .. ": " .. what, 0) end

	-- The name of the function that a node calls, without the module.
	local function called(node)
		if node.type ~= "Call" then return nil end
		if node.callee.type == "Name" then return node.callee.name end
		return node.callee.key.value
	end

	-- Returns what a type expression is: { form = "String"/"Number"/"Boolean" }, { form = "choice", choices }, { form = "link" }, { form = "content" },
	-- { form = "optional", item }, { form = "list", item } or { form = "record", module_name, type_name, fields }.
	local records = {}
	local function resolve(node, module, context)
		if node.type == "Name" then
			if SCALARS[node.name] then return { form = node.name } end
			local definition = module.types[node.name]
			if not definition then fail(context, "the type " .. node.name .. " can't be stored") end
			if definition.type == "Table" then
				local key = module.name .. "." .. node.name
				if records[key] then return records[key] end
				local record = { form = "record", module_name = module.name, type_name = node.name, fields = {} }
				records[key] = record
				local used_names = {}
				for _, item in ipairs(definition.items) do
					local field_context = key .. "." .. (item.key and item.key.value or "?")
					if not item.key or called(item.value) ~= "StoredUnderName" or item.value.args[1].type ~= "String" then
						fail(field_context, 'declare it as StoredUnderName("name", Type), with the name that it is stored under')
					end
					local stored_name = item.value.args[1].value
					if stored_name == "" or stored_name:find("%c") then fail(field_context, "a stored name is a text without control characters") end
					if NAMES_WITH_FIXED_MEANING[stored_name] then fail(field_context, "the store gives the name \"" .. stored_name .. "\" a meaning of its own") end
					if used_names[stored_name] then fail(field_context, "two fields are stored under \"" .. stored_name .. "\"") end
					used_names[stored_name] = true
					record.fields[#record.fields + 1] = { lua_name = item.key.value, stored_name = stored_name, context = field_context, type = resolve(item.value.args[2], module, field_context) }
				end
				return record
			end
			local resolved = resolve(definition, module, context)
			if resolved.form == "choice" then resolved.alias_module_name, resolved.alias_name = module.name, node.name end
			return resolved
		end
		if node.type == "Index" then
			local required = module.required[node.object.name]
			if not required then fail(context, node.object.name .. " isn't a module that the file requires") end
			if required == "object_store.store" and node.key.value == "StoredObject" then return { form = "link" } end
			if required == "object_store.store" and node.key.value == "Content" then return { form = "content" } end
			return resolve({ type = "Name", name = node.key.value }, load(required), context)
		end
		local name = called(node)
		if name == "Optional" or name == "List" then
			local item = resolve(node.args[1], module, context)
			if item.form == "optional" then fail(context, "Optional can't be inside a list or another Optional") end
			return { form = name == "List" and "list" or "optional", item = item }
		end
		if name == "OneOf" then
			local choices, by_folded = {}, {}
			for _, argument in ipairs(node.args) do
				if argument.type ~= "String" then fail(context, "a OneOf can only be stored if all its cases are texts") end
				local folded = fold_text(argument.value)
				if by_folded[folded] then fail(context, ("the choices %q and %q differ only in case or accents"):format(by_folded[folded], argument.value)) end
				by_folded[folded], choices[#choices + 1] = argument.value, argument.value
			end
			return { form = "choice", choices = choices }
		end
		fail(context, "this type can't be stored")
	end

	local main = load(module_name)
	local stored_types, used_type_names = {}, {}
	for _, declared_name in ipairs(main.order) do
		local node = main.types[declared_name]
		if called(node) == "TypeStoredUnderName" then
			local stored_name = node.args[1].value
			if not stored_name or stored_name == "" or stored_name:find("%c") then fail(declared_name, "a stored name is a text without control characters") end
			if used_type_names[stored_name] then fail(declared_name, "two types are stored under \"" .. stored_name .. "\"") end
			used_type_names[stored_name] = true
			local record = resolve(node.args[2], main, declared_name)
			if record.form ~= "record" then fail(declared_name, "only a record can be a stored type") end
			stored_types[#stored_types + 1] = { stored_name = stored_name, record = record }
		end
	end
	if not stored_types[1] then fail(module_name, "it declares no TypeStoredUnderName") end

	local lines = {}
	local function add(line, ...) lines[#lines + 1] = select("#", ...) > 0 and line:format(...) or line end

	local module_aliases = { [module_name] = "declarations" }
	local other_module_names = {}
	local function alias_of(name)
		if not module_aliases[name] then
			other_module_names[#other_module_names + 1] = name
			module_aliases[name] = "declarations_" .. (#other_module_names + 1)
		end
		return module_aliases[name]
	end

	local function annotation_of(type)
		if SCALARS[type.form] then return type.form end
		if type.form == "link" then return "stores.StoredObject" end
		if type.form == "content" then return "stores.Content" end
		if type.form == "record" then return alias_of(type.module_name) .. "." .. type.type_name end
		if type.form == "list" then return "List(" .. annotation_of(type.item) .. ")" end
		if type.form == "optional" then return "Optional(" .. annotation_of(type.item) .. ")" end
		if type.alias_name then return alias_of(type.alias_module_name) .. "." .. type.alias_name end
		local quoted = {}
		for index, choice in ipairs(type.choices) do quoted[index] = ("%q"):format(choice) end
		return "OneOf(" .. table.concat(quoted, ", ") .. ")"
	end

	-- Records and lists have a function that writes them and one that reads them. Each is generated after those that it calls.
	local functions, function_names, used_function_names, in_progress = {}, {}, {}, {}
	local function function_suffix(type)
		if type.form == "list" then return "list_of_" .. function_suffix(type.item) end
		if type.form == "record" then return snake_case(type.type_name) end
		if type.form == "choice" then
			local joined = {}
			for index, choice in ipairs(type.choices) do joined[index] = choice:gsub("%W", "_") end
			return table.concat(joined, "_or_")
		end
		return snake_case(type.form)
	end
	local function identity_of(type)
		if type.form == "list" then return "list " .. identity_of(type.item) end
		if type.form == "record" then return type.module_name .. "." .. type.type_name end
		return annotation_of(type)
	end

	local composite_name

	-- The structured data that says the same as the value in `variable`.
	local function encoded(type, variable)
		if SCALARS[type.form] or type.form == "choice" then return variable end
		if type.form == "link" or type.form == "content" then return variable .. ".structured_data_reference" end
		return ("encode_%s(%s)"):format(composite_name(type), variable)
	end

	-- Adds lines that declare the local `target` from `data`, which is structured data, or, if is_typed, what the store already gave with its type.
	local function add_decoding(into, type, data, target, name_expression, indent, is_typed)
		local function line(text, ...) into[#into + 1] = indent .. (select("#", ...) > 0 and text:format(...) or text) end
		local wrong = ('return nil, stored_field_contents.create_stored_value_problem(%s, "wrong kind of data")'):format(name_expression)
		if SCALARS[type.form] then
			if not is_typed then line('if type(%s) ~= "%s" then %s end', data, SCALARS[type.form].lua_type, wrong) end
			line("local %s = %s", target, data)
		elseif type.form == "choice" then
			if not is_typed then line('if type(%s) ~= "string" then %s end', data, wrong) end
			line("local %s = nil", target)
			line("--: is(%s, Optional(%s))", target, annotation_of(type))
			for index, choice in ipairs(type.choices) do line("%s %s == %q then %s = %q", index == 1 and "if" or "elseif", data, choice, target, choice) end
			line('else return nil, stored_field_contents.create_stored_value_problem(%s, "unknown choice") end', name_expression)
		elseif type.form == "link" or type.form == "content" then
			if is_typed then line("local %s = %s", target, data)
			else
				line('if type(%s) ~= "function" then %s end', data, wrong)
				line("local %s = %s().%s", target, data, type.form == "link" and "referenced_stored_object" or "referenced_content")
				line("if not %s then %s end", target, wrong)
			end
		else
			line("local %s, %s_problem = decode_%s(%s, %s)", target, target, composite_name(type), data, name_expression)
			line("if %s == nil then return nil, %s_problem end", target, target)
		end
	end

	function composite_name(type)
		local identity = identity_of(type)
		if function_names[identity] then return function_names[identity] end
		local name = function_suffix(type)
		while used_function_names[name] do name = name .. "_too" end
		used_function_names[name] = true
		function_names[identity] = name
		in_progress[identity] = true
		local body = {}
		local function line(text, ...) body[#body + 1] = select("#", ...) > 0 and text:format(...) or text end
		local function check_recursion(item)
			local inner = item
			while inner.form == "list" or inner.form == "optional" do inner = inner.item end
			if inner.form == "record" and inner ~= type and in_progress[identity_of(inner)] then fail(identity, "records that contain each other can't be stored") end
		end
		line("local function encode_%s(value)", name)
		line("\t--: is(value, %s)", annotation_of(type))
		line("\t--: returns(stores.StructuredData)")
		if type.form == "list" then
			check_recursion(type.item)
			line("\tlocal list = {}")
			line("\t--: is(list, Map(OneOf(String, Number), stores.StructuredData))")
			line("\tfor i, item in ipairs(value) do list[i] = %s end", encoded(type.item, "item"))
			line("\treturn list")
		else
			line("\tlocal record = {}")
			line("\t--: is(record, Map(OneOf(String, Number), stores.StructuredData))")
			for index, field in ipairs(type.fields) do
				check_recursion(field.type)
				if field.type.form == "optional" then
					line("\tlocal field_%d = value.%s", index, field.lua_name)
					line("\tif field_%d ~= nil then record[%q] = %s end", index, field.stored_name, encoded(field.type.item, "field_" .. index))
				else
					line("\trecord[%q] = %s", field.stored_name, encoded(field.type, "value." .. field.lua_name))
				end
			end
			line("\treturn record")
		end
		line("end")
		line("local function decode_%s(data, stored_field_name)", name)
		line("\t--: is(data, stores.StructuredData); is(stored_field_name, String)")
		line("\t--: returns(Optional(%s), Optional(stored_value_repository.StoredValueProblem))", annotation_of(type))
		if type.form == "list" then
			line("\tlocal items = stored_field_contents.list_stored_list_items(data)")
			line('\tif not items then return nil, stored_field_contents.create_stored_value_problem(stored_field_name, "wrong kind of data") end')
			line("\tlocal list = {}")
			line("\t--: is(list, %s)", annotation_of(type))
			line("\tfor i, item in ipairs(items) do")
			add_decoding(body, type.item, "item", "decoded_item", "stored_field_name", "\t\t", false)
			line("\t\tlist[i] = decoded_item")
			line("\tend")
			line("\treturn list, nil")
		else
			local known = {}
			for index, field in ipairs(type.fields) do known[index] = ("[%q] = true"):format(field.stored_name) end
			line('\tif type(data) ~= "table" then return nil, stored_field_contents.create_stored_value_problem(stored_field_name, "wrong kind of data") end')
			line("\tlocal unknown_name = stored_field_contents.find_unknown_stored_field_name(data, { %s })", table.concat(known, ", "))
			line('\tif unknown_name then return nil, stored_field_contents.create_stored_value_problem(unknown_name, "unknown field") end')
			local items = {}
			for index, field in ipairs(type.fields) do
				local data, target, quoted = "data_" .. index, "field_" .. index, ("%q"):format(field.stored_name)
				line("\tlocal %s = data[%s]", data, quoted)
				if field.type.form == "optional" then
					line("\tlocal %s = nil", target)
					line("\t--: is(%s, %s)", target, annotation_of(field.type))
					line("\tif %s ~= nil then", data)
					add_decoding(body, field.type.item, data, "present_" .. index, quoted, "\t\t", false)
					line("\t\t%s = present_%d", target, index)
					line("\tend")
				else
					line('\tif %s == nil then return nil, stored_field_contents.create_stored_value_problem(%s, "missing field") end', data, quoted)
					add_decoding(body, field.type, data, target, quoted, "\t", false)
				end
				items[index] = field.lua_name .. " = " .. target
			end
			line("\tlocal decoded = { %s }", table.concat(items, ", "))
			line("\t--: is_whole(decoded, %s)", annotation_of(type))
			line("\treturn decoded, nil")
		end
		line("end")
		in_progress[identity] = nil
		functions[#functions + 1] = table.concat(body, "\n")
		return name
	end

	local type_blocks = {}
	for _, stored in ipairs(stored_types) do
		local record, block = stored.record, {}
		local function line(text, ...) block[#block + 1] = select("#", ...) > 0 and text:format(...) or text end
		local value_annotation, name = annotation_of(record), snake_case(record.type_name)
		local declarations, field_types, field_values = {}, {}, {}
		local encoding, decoding, items = {}, {}, {}
		for index, field in ipairs(record.fields) do
			local is_optional = field.type.form == "optional"
			local inner = is_optional and field.type.item or field.type
			local scalar = SCALARS[inner.form] or inner.form == "choice" and SCALARS.String or nil
			local storage_kind = scalar and scalar.storage_kind or inner.form == "link" and "link" or inner.form == "content" and "content" or "structured data"
			local content_field = scalar and scalar.content_field or inner.form == "link" and "stored_linked_object" or inner.form == "content" and "stored_file_content" or "stored_structured_data"
			local constructor = scalar and scalar.constructor or inner.form == "link" and "create_link_field_content" or inner.form == "content" and "create_file_field_content" or "create_structured_data_field_content"
			local quoted = ("%q"):format(field.stored_name)
			if field.stored_name == "title" and storage_kind ~= "text" then fail(field.context, 'only a text can be stored under "title"') end
			declarations[#declarations + 1] = ("{ declared_stored_field_name = %s, declared_storage_kind = %q }"):format(quoted, storage_kind)

			local field_kind = inner.form == "choice" and "choice" or scalar and scalar.field or inner.form == "link" and "link" or inner.form ~= "content" and "structured" or nil
			if field_kind then
				local type_name = "Stored" .. field_kind:sub(1, 1):upper() .. field_kind:sub(2) .. "Field"
				local arguments = field_kind == "choice" and value_annotation .. ", " .. annotation_of(inner) or value_annotation
				field_types[#field_types + 1] = ("%s = stored_value_fields.%s(%s)"):format(field.lua_name, type_name, arguments)
				field_values[#field_values + 1] = ("%s = stored_value_fields.create_stored_%s_field(%s)"):format(field.lua_name, field_kind, quoted)
			end

			local function content_of(variable)
				local data = (scalar or inner.form == "link" or inner.form == "content") and variable or encoded(inner, variable)
				return ("stored_field_contents.%s(%s)"):format(constructor, data)
			end
			if is_optional then
				encoding[#encoding + 1] = ("\tlocal field_%d = value.%s"):format(index, field.lua_name)
				encoding[#encoding + 1] = ("\tif field_%d ~= nil then contents[%s] = %s end"):format(index, quoted, content_of("field_" .. index))
			else
				encoding[#encoding + 1] = ("\tcontents[%s] = %s"):format(quoted, content_of("value." .. field.lua_name))
			end

			local data, target = "data_" .. index, "field_" .. index
			decoding[#decoding + 1] = ("\tlocal content_%d = fields[%s]"):format(index, quoted)
			decoding[#decoding + 1] = ("\tlocal %s = content_%d and content_%d.%s"):format(data, index, index, content_field)
			local is_typed = storage_kind ~= "structured data"
			if is_optional then
				decoding[#decoding + 1] = ("\tlocal %s = nil"):format(target)
				decoding[#decoding + 1] = ("\t--: is(%s, %s)"):format(target, annotation_of(field.type))
				decoding[#decoding + 1] = ("\tif %s ~= nil then"):format(data)
				add_decoding(decoding, inner, data, "present_" .. index, quoted, "\t\t", is_typed)
				decoding[#decoding + 1] = ("\t\t%s = present_%d"):format(target, index)
				decoding[#decoding + 1] = "\tend"
			else
				decoding[#decoding + 1] = ('\tif %s == nil then return nil, stored_field_contents.create_stored_value_problem(%s, "missing field") end'):format(data, quoted)
				add_decoding(decoding, inner, data, target, quoted, "\t", is_typed)
			end
			items[#items + 1] = field.lua_name .. " = " .. target
		end

		line("--: %sStoredFields = { %s }", record.type_name, table.concat(field_types, ", "))
		line("local %s_stored_fields = { %s }", name, table.concat(field_values, ", "))
		line("--: is(%s_stored_fields, %sStoredFields)", name, record.type_name)
		line("M.%s_stored_fields = %s_stored_fields", name, name)
		line("")
		line("local function encode_stored_%s(value)", name)
		line("\t--: is(value, %s)", value_annotation)
		line("\t--: returns(Map(String, stored_value_repository.StoredFieldContent))")
		line("\tlocal contents = {}")
		line("\t--: is(contents, Map(String, stored_value_repository.StoredFieldContent))")
		for _, one in ipairs(encoding) do line("%s", one) end
		line("\treturn contents")
		line("end")
		line("")
		line("local function decode_stored_%s(fields)", name)
		line("\t--: is(fields, Map(String, stored_value_repository.StoredFieldContent))")
		line("\t--: returns(Optional(%s), Optional(stored_value_repository.StoredValueProblem))", value_annotation)
		for _, one in ipairs(decoding) do line("%s", one) end
		line("\tlocal decoded = { %s }", table.concat(items, ", "))
		line("\t--: is_whole(decoded, %s)", value_annotation)
		line("\treturn decoded, nil")
		line("end")
		line("")
		type_blocks[#type_blocks + 1] = { lines = block, name = name, stored_name = stored.stored_name, declarations = declarations, value_annotation = value_annotation }
	end

	local all_module_names = {}
	for name in pairs(sources_by_name) do all_module_names[#all_module_names + 1] = name end
	table.sort(all_module_names)
	local all_sources = {}
	for _, name in ipairs(all_module_names) do all_sources[#all_sources + 1] = name .. "\0" .. sources_by_name[name] end
	local source_hash = hash(table.concat(all_sources, "\0"))

	add("-- From lua/%s.lua. Made by lua/stored_values/types_from_annotations/write_stored_types.lua: don't change it here.", (module_name:gsub("%.", "/")))
	add('local stored_field_contents = require("stored_values.stored_field_contents")')
	add('local stored_value_fields = require("stored_values.stored_value_fields")')
	add('--: local stored_value_repository = require("stored_values.stored_value_repository")')
	add('--: local stores = require("object_store.store")')
	add('--: local declarations = require("%s")', module_name)
	for _, name in ipairs(other_module_names) do add('--: local %s = require("%s")', module_aliases[name], name) end
	add("")
	add("local M = {}")
	add("")
	for _, one in ipairs(functions) do
		add("%s", one)
		add("")
	end
	for _, block in ipairs(type_blocks) do
		for _, one in ipairs(block.lines) do add("%s", one) end
		add("local %s_stored_type = { stored_type_name = %q, stored_field_declarations = { %s }, encode_stored_value = encode_stored_%s,", block.name, block.stored_name, table.concat(block.declarations, ", "), block.name)
		add("\tdecode_stored_fields = decode_stored_%s, earlier_stored_type_conversions = {}, conversion_source_hash = %q }", block.name, source_hash)
		add("--: is(%s_stored_type, stored_value_repository.StoredValueType(%s))", block.name, block.value_annotation)
		add("M.%s_stored_type = %s_stored_type", block.name, block.name)
		add("")
	end
	add("return M")
	return table.concat(lines, "\n") .. "\n"
end

return M
