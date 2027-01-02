-- StoredValueRepository(T) over an object store (object_store.store). A value is an object whose `kind` is the stored name of its type, and each field of the type is a
-- field of the object under its stored name (docs/stored_values.md).
local stored_field_contents = require("stored_values.stored_field_contents")
--: local stored_value_repository = require("stored_values.stored_value_repository")
--: local property = require("search.property")
--: local query_results = require("object_store.query_results")
--: local stores = require("object_store.store")

local M = {}

-- The program that the converted values of earlier types are written as. The conversion store has to be one of this program.
M.STORED_TYPE_CONVERSION_PROGRAM_NAME = "stored type conversion"
local PROGRESS_OBJECT_KIND = "stored_type_conversion_progress"
-- How many changes are looked through at a time for values of earlier types, and after how many the position is saved even without one.
local CHANGES_PER_STEP, UNSAVED_CHANGES_LIMIT = 100, 1000

-- earlier_value_list_being_built: Until the values of earlier types are listed. is_waiting_for_conversion_change: A change of the conversion hasn't been stored yet.
--: ConversionProgress = { examined_through_change_number = Number, saved_through_change_number = Number, is_progress_unsaved = Boolean, earlier_value_list_being_built = Optional(query_results.QueryResult), unconverted_value_ids = List(String), next_unconverted_value_position = Number, is_waiting_for_conversion_change = Boolean }

-- What the store holds in a field, and whether that's of another kind than declared.
local function read_stored_field(object, declaration)
	--: is(object, stores.StoredObject); is(declaration, stored_value_repository.StoredFieldDeclaration)
	--: returns(Optional(stored_value_repository.StoredFieldContent), Boolean)
	local name, kind = declaration.declared_stored_field_name, declaration.declared_storage_kind
	if kind == "text" then
		local text = object.text(name)
		if text ~= nil then return stored_field_contents.create_text_field_content(text), false end
	elseif kind == "number" then
		local number = object.number(name)
		if number ~= nil then return stored_field_contents.create_number_field_content(number), false end
	elseif kind == "flag" then
		local flag = object.flag(name)
		if flag ~= nil then return stored_field_contents.create_flag_field_content(flag), false end
	elseif kind == "link" then
		local linked_object = object.link(name)
		if linked_object then return stored_field_contents.create_link_field_content(linked_object), false end
	elseif kind == "content" then
		local file = object.content(name)
		if file then return stored_field_contents.create_file_field_content(file), false end
	else
		local structured_data = object.structured_data(name)
		if structured_data ~= nil then return stored_field_contents.create_structured_data_field_content(structured_data), false end
	end
	local holds_other_kind = object.text(name) ~= nil or object.number(name) ~= nil or object.flag(name) ~= nil or object.link(name) ~= nil or object.content(name) ~= nil or object.structured_data(name) ~= nil or #object.links(name) > 0
	return nil, holds_other_kind
end

local function read_stored_fields(object, declarations)
	--: is(object, stores.StoredObject); is(declarations, List(stored_value_repository.StoredFieldDeclaration))
	--: returns(Map(String, stored_value_repository.StoredFieldContent), Optional(stored_value_repository.StoredValueProblem))
	local fields = {}
	--: is(fields, Map(String, stored_value_repository.StoredFieldContent))
	for _, declaration in ipairs(declarations) do
		local content, is_of_other_kind = read_stored_field(object, declaration)
		if is_of_other_kind then return fields, stored_field_contents.create_stored_value_problem(declaration.declared_stored_field_name, "wrong kind of data") end
		fields[declaration.declared_stored_field_name] = content
	end
	return fields, nil
end

local function write_stored_field(object, stored_field_name, content)
	--: is(object, stores.StoredObject); is(stored_field_name, String); is(content, Optional(stored_value_repository.StoredFieldContent))
	--: returns()
	if not content then
		object.set(stored_field_name, nil)
		return
	end
	local linked_object, file, structured_data = content.stored_linked_object, content.stored_file_content, content.stored_structured_data
	if linked_object then object.set_link(stored_field_name, linked_object)
	elseif file then object.set_content(stored_field_name, file)
	elseif structured_data ~= nil then object.set_structured_data(stored_field_name, structured_data)
	elseif content.stored_text ~= nil then object.set(stored_field_name, content.stored_text)
	elseif content.stored_number ~= nil then object.set(stored_field_name, content.stored_number)
	else object.set(stored_field_name, content.stored_flag) end
end

local function create_stored_field_name_set(declarations)
	--: is(declarations, List(stored_value_repository.StoredFieldDeclaration))
	--: returns(Set(String))
	local names = {}
	--: is(names, Set(String))
	for _, declaration in ipairs(declarations) do names[declaration.declared_stored_field_name] = true end
	return names
end

-- The same list from the last item to the first.
local function reverse_query_result(ascending_result)
	--: is(ascending_result, query_results.QueryResult)
	--: returns(query_results.QueryResult)
	local reversed_result = { count_items = ascending_result.count_items, get_name = ascending_result.get_name, is_complete = ascending_result.is_complete,
		find_key_at = function(position) return ascending_result.find_key_at(ascending_result.count_items() + 1 - position) end,
		find_index_of = function(value_id)
			local position, is_present = ascending_result.find_index_of(value_id)
			if not position then return nil, is_present end
			return ascending_result.count_items() + (is_present and 1 or 2) - position, is_present
		end,
		ids = function()
			local ascending_ids, reversed_ids = ascending_result.ids(), {}
			--: is(reversed_ids, List(String))
			for i = 1, #ascending_ids do reversed_ids[i] = ascending_ids[#ascending_ids + 1 - i] or "" end
			return reversed_ids
		end }
	--: is(reversed_result, query_results.QueryResult)
	return reversed_result
end

-- value_store: Where the values are read and written, with the caller's access. run_store_change: The `change` of that store, or of one of its undo histories.
-- conversion_store: A store of the program STORED_TYPE_CONVERSION_PROGRAM_NAME that reaches all values, such as manager.create_program_store(that author). It's
-- only used for types with earlier versions.
function M.create_object_store_repository(value_store, run_store_change, conversion_store, stored_value_type)
	--: is(value_store, stores.Store); is(run_store_change, Function({ List(stores.DescriptionPart), Function({}, {}), Optional(stores.CompletionCallback) }, { Boolean }))
	--: is(conversion_store, stores.Store); is(stored_value_type, stored_value_repository.StoredValueType(T))
	--: returns(stored_value_repository.StoredValueRepository(T))
	local type_name, declarations = stored_value_type.stored_type_name, stored_value_type.stored_field_declarations
	local current_names = create_stored_field_name_set(declarations)
	local type_names, earlier_type_names, conversions_by_type_name = { type_name }, {}, {}
	--: is(earlier_type_names, List(String))
	--: is(conversions_by_type_name, Map(String, stored_value_repository.EarlierStoredTypeConversion(T)))
	for _, conversion in ipairs(stored_value_type.earlier_stored_type_conversions) do
		local earlier_name = conversion.earlier_stored_type_name
		type_names[#type_names + 1] = earlier_name
		earlier_type_names[#earlier_type_names + 1] = earlier_name
		conversions_by_type_name[earlier_name] = conversion
	end

	-- The object of a value of this type or an earlier one, and the conversion for an earlier one.
	local function find_value_object(store, stored_value_id)
		--: is(store, stores.Store); is(stored_value_id, String)
		--: returns(Optional(stores.StoredObject), Optional(stored_value_repository.EarlierStoredTypeConversion(T)))
		local object = store.find_object(stored_value_id)
		if not object or object.is_deleted() then return nil, nil end
		local stored_type = object.text("kind") or ""
		local conversion = conversions_by_type_name[stored_type]
		if stored_type ~= type_name and not conversion then return nil, nil end
		return object, conversion
	end

	-- Runs a change of one value that exists, and returns as stores.Store.change does, with the problem if there is no such value.
	local function change_existing_value(stored_value_id, change_description_text, write_to_object, on_complete)
		--: is(stored_value_id, String); is(change_description_text, String)
		--: is(write_to_object, Function({ stores.StoredObject, Optional(stored_value_repository.EarlierStoredTypeConversion(T)) }, {})); is(on_complete, Optional(stores.CompletionCallback))
		--: returns(Boolean, Optional(stored_value_repository.StoredValueProblem))
		local missing_problem = nil
		--: is(missing_problem, Optional(stored_value_repository.StoredValueProblem))
		local is_complete = run_store_change({ change_description_text }, function()
			local object, conversion = find_value_object(value_store, stored_value_id)
			if not object then
				missing_problem = stored_field_contents.create_stored_value_problem(nil, "no such value")
				return
			end
			write_to_object(object, conversion)
		end, on_complete and function(error_message)
			--: is(error_message, Optional(String))
			local problem = missing_problem
			on_complete(error_message or problem and problem.stored_value_problem_kind)
		end)
		return is_complete, missing_problem
	end

	local saved_conversion_progress = nil
	--: is(saved_conversion_progress, Optional(ConversionProgress))

	local function find_latest_change_number()
		--: returns(Number)
		local latest = conversion_store.log(nil, 1)[1]
		return latest and latest.change_number or 0
	end

	local function progress_object()
		--: returns(stores.StoredObject)
		return conversion_store.get_named_object("stored type conversion to " .. type_name)
	end

	local function start_conversion()
		--: returns(ConversionProgress)
		local saved = progress_object()
		local no_ids = {}
		--: is(no_ids, List(String))
		if saved.text("converted_with_source_hash") == stored_value_type.conversion_source_hash then
			local through = saved.number("converted_through_change") or 0
			return { examined_through_change_number = through, saved_through_change_number = through, is_progress_unsaved = false, earlier_value_list_being_built = nil, unconverted_value_ids = no_ids, next_unconverted_value_position = 1, is_waiting_for_conversion_change = false }
		end
		-- Noted before the values are listed, so that what is written from now on is looked at again.
		local through = find_latest_change_number()
		return { examined_through_change_number = through, saved_through_change_number = 0, is_progress_unsaved = true, earlier_value_list_being_built = conversion_store.find_objects({ object_type = earlier_type_names }), unconverted_value_ids = no_ids,
			next_unconverted_value_position = 1, is_waiting_for_conversion_change = false }
	end

	-- Writes what the converted value says in the fields that the earlier type doesn't have, beside the earlier value, so that the store indexes it.
	local function write_converted_fields(value_id)
		--: is(value_id, String)
		--: returns()
		local object, conversion = find_value_object(conversion_store, value_id)
		if not object or not conversion then return end
		local earlier_fields, problem = read_stored_fields(object, conversion.earlier_stored_field_declarations)
		local converted_fields = {}
		--: is(converted_fields, Map(String, stored_value_repository.StoredFieldContent))
		if not problem then
			local converted = conversion.decode_and_convert_stored_fields(earlier_fields)
			if converted ~= nil then converted_fields = stored_value_type.encode_stored_value(converted) end
		end
		local earlier_names = create_stored_field_name_set(conversion.earlier_stored_field_declarations)
		for _, declaration in ipairs(declarations) do
			local name = declaration.declared_stored_field_name
			if earlier_names[name] then continue end
			local content = converted_fields[name]
			if not content then
				if object.list_field_statements(name)[1] then object.remove_own_statement(name) end
			elseif not stored_field_contents.are_same_stored_field_contents(read_stored_field(object, declaration), content) then
				write_stored_field(object, name, content)
			end
		end
	end

	local function run_conversion_change(current_conversion_progress, change_description_text, run_change)
		--: is(current_conversion_progress, ConversionProgress); is(change_description_text, String); is(run_change, Function({}, {}))
		--: returns()
		current_conversion_progress.is_waiting_for_conversion_change = true
		local is_complete = conversion_store.change({ change_description_text }, run_change, function(error_message)
			--: is(error_message, Optional(String))
			current_conversion_progress.is_waiting_for_conversion_change = false
			-- Starts over, as what the change was to write isn't there.
			if error_message then saved_conversion_progress = nil end
		end)
		if is_complete then current_conversion_progress.is_waiting_for_conversion_change = false end
	end

	local repository = {
		add_stored_value = function(value, change_description_text, on_complete)
			local object, fields = value_store.create_object(), stored_value_type.encode_stored_value(value)
			local is_complete = run_store_change({ change_description_text }, function()
				object.set("kind", type_name)
				for _, declaration in ipairs(declarations) do
					local content = fields[declaration.declared_stored_field_name]
					if content then write_stored_field(object, declaration.declared_stored_field_name, content) end
				end
			end, on_complete)
			return object.id, is_complete
		end,
		read_stored_value = function(stored_value_id)
			local object, conversion = find_value_object(value_store, stored_value_id)
			if not object then return nil, nil end
			local fields, problem = read_stored_fields(object, conversion and conversion.earlier_stored_field_declarations or declarations)
			if problem then return nil, problem end
			if conversion then return conversion.decode_and_convert_stored_fields(fields) end
			return stored_value_type.decode_stored_fields(fields)
		end,
		replace_stored_value = function(stored_value_id, value, change_description_text, on_complete)
			local fields = stored_value_type.encode_stored_value(value)
			return change_existing_value(stored_value_id, change_description_text, function(object, conversion)
				if not conversion then
					for _, declaration in ipairs(declarations) do
						local name = declaration.declared_stored_field_name
						local current, is_of_other_kind = read_stored_field(object, declaration)
						if is_of_other_kind or not stored_field_contents.are_same_stored_field_contents(current, fields[name]) then write_stored_field(object, name, fields[name]) end
					end
					return
				end
				-- The value is stored as this type from now on, so all its fields are written, and those that only the earlier type has are cleared.
				for _, declaration in ipairs(declarations) do
					local name = declaration.declared_stored_field_name
					if fields[name] or object.list_field_statements(name)[1] then write_stored_field(object, name, fields[name]) end
				end
				for _, declaration in ipairs(conversion.earlier_stored_field_declarations) do
					local name = declaration.declared_stored_field_name
					if not current_names[name] and object.list_field_statements(name)[1] then object.set(name, nil) end
				end
				object.set("kind", type_name)
			end, on_complete)
		end,
		delete_stored_value = function(stored_value_id, change_description_text, on_complete)
			return change_existing_value(stored_value_id, change_description_text, function(object) object.delete() end, on_complete)
		end,
		find_stored_values = function(query)
			local conditions, links = {}, {}
			--: is(conditions, List(property.Condition))
			--: is(links, Map(String, OneOf(String, List(String))))
			for i, condition in ipairs(query.required_value_conditions or {}) do conditions[i] = condition.stored_property_condition end
			local referred_ids_by_field = {}
			--: is(referred_ids_by_field, Map(String, List(String)))
			for _, reference in ipairs(query.required_reference_conditions or {}) do
				local ids = referred_ids_by_field[reference.referring_stored_field_name] or {}
				ids[#ids + 1] = reference.referred_object_id
				referred_ids_by_field[reference.referring_stored_field_name] = ids
			end
			for name, ids in pairs(referred_ids_by_field) do links[name] = ids end
			local order = query.requested_value_order
			local result = value_store.find_objects({ object_type = type_names, links = links, conditions = conditions, order = order and order.ordering_stored_field_name })
			if order and order.is_descending_order then return reverse_query_result(result) end
			return result
		end,
		index_converted_stored_values = function(max_converted_value_count)
			if not earlier_type_names[1] then return false end
			local current_conversion_progress = saved_conversion_progress or start_conversion()
			saved_conversion_progress = current_conversion_progress
			if current_conversion_progress.is_waiting_for_conversion_change then return true end
			local listed = current_conversion_progress.earlier_value_list_being_built
			if listed then
				-- Longer lists are built while the store does its pending work.
				listed.count_items()
				if not listed.is_complete() then return true end
				current_conversion_progress.earlier_value_list_being_built, current_conversion_progress.unconverted_value_ids, current_conversion_progress.next_unconverted_value_position = nil, listed.ids(), 1
			end
			local pending_ids, position = current_conversion_progress.unconverted_value_ids, current_conversion_progress.next_unconverted_value_position
			if position <= #pending_ids then
				local last_position = math.min(#pending_ids, position + max_converted_value_count - 1)
				current_conversion_progress.next_unconverted_value_position = last_position + 1
				run_conversion_change(current_conversion_progress, "Index converted values", function()
					for i = position, last_position do write_converted_fields(pending_ids[i] or "") end
				end)
				return true
			end
			local latest = find_latest_change_number()
			if current_conversion_progress.examined_through_change_number < latest then
				local through = math.min(latest, current_conversion_progress.examined_through_change_number + CHANGES_PER_STEP)
				local changed_ids, known_ids = {}, {}
				--: is(changed_ids, List(String))
				--: is(known_ids, Set(String))
				for _, entry in ipairs(conversion_store.log(through + 1, through - current_conversion_progress.examined_through_change_number)) do
					if entry.change_number <= current_conversion_progress.examined_through_change_number or entry.author.program == M.STORED_TYPE_CONVERSION_PROGRAM_NAME then continue end
					for _, value_id in ipairs(entry.list_changed_object_ids()) do
						local _, conversion = find_value_object(conversion_store, value_id)
						if conversion and not known_ids[value_id] then changed_ids[#changed_ids + 1], known_ids[value_id] = value_id, true end
					end
				end
				current_conversion_progress.examined_through_change_number, current_conversion_progress.unconverted_value_ids, current_conversion_progress.next_unconverted_value_position = through, changed_ids, 1
				if changed_ids[1] then current_conversion_progress.is_progress_unsaved = true end
				return true
			end
			if current_conversion_progress.is_progress_unsaved or current_conversion_progress.examined_through_change_number - current_conversion_progress.saved_through_change_number >= UNSAVED_CHANGES_LIMIT then
				local through = current_conversion_progress.examined_through_change_number
				current_conversion_progress.is_progress_unsaved, current_conversion_progress.saved_through_change_number = false, through
				run_conversion_change(current_conversion_progress, "Index converted values", function()
					local saved = progress_object()
					saved.set("kind", PROGRESS_OBJECT_KIND)
					saved.set("converted_with_source_hash", stored_value_type.conversion_source_hash)
					saved.set("converted_through_change", through)
				end)
				return true
			end
			return false
		end,
	}
	--: is(repository, stored_value_repository.StoredValueRepository(T))
	return repository
end

return M
