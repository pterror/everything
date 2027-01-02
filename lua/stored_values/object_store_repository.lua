-- StoredValueRepository(T) and ConvertedStoredValueIndexer over an object store (object_store.store). A value is an object whose `kind` is the stored
-- name of its type, and each field of the type is a field of the object under its stored name (docs/stored_values.md).
local change_tracking = require("object_store.change_tracking")
local stored_field_contents = require("stored_values.stored_field_contents")
--: local stored_value_repository = require("stored_values.stored_value_repository")
--: local property = require("search.property")
--: local query_results = require("object_store.query_results")
--: local stores = require("object_store.store")

local M = {}

-- The program that the converted values of earlier types are written as. The conversion store has to be one of this program.
M.STORED_TYPE_CONVERSION_PROGRAM_NAME = "stored type conversion"
local PROGRESS_OBJECT_KIND = "stored_type_conversion_progress"
-- How many parts of what changes wrote are read at a time until one has something in it, and after how many the position is saved in any case.
local MAX_CHANGE_HISTORY_READS_PER_STEP, UNSAVED_CHANGE_HISTORY_READS_LIMIT = 100, 1000
-- The process of the window commits a step's change, which has to be short: with a million values, commits of 100 values blocked it for up
-- to 0.7 s.
local MAX_CONVERTED_VALUES_PER_INDEXING_STEP = 10
local DELAY_MS_WHILE_CONVERSION_CHANGE_IS_QUEUED, DELAY_MS_AFTER_FAILED_CONVERSION_WRITE = 20, 1000

--: ConversionProgress = { following_read_position = stores.ChangeHistoryReadPosition, reads_since_save_count = Number, is_progress_unsaved = Boolean, unconverted_object_ids = List(String), next_unconverted_object_index = Number, is_waiting_for_conversion_change = Boolean, has_unannounced_indexing = Boolean,
--:     is_conversion_write_failing = Boolean, is_delay_after_failed_write_due = Boolean }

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

-- conversion_store: A store of the program STORED_TYPE_CONVERSION_PROGRAM_NAME that reaches all values, such as
-- manager.create_program_store_that_never_waits_to_write(that author), so that no step waits for another process. written_object_reader: Of the same store manager.
-- log: Is told when writing starts to fail.
function M.create_object_store_converted_stored_value_indexer(conversion_store, written_object_reader, stored_value_type, log)
	--: is(conversion_store, stores.Store); is(written_object_reader, stores.ChangeHistoryReader); is(stored_value_type, stored_value_repository.StoredValueType(T))
	--: is(log, Function({ String }, {}))
	--: returns(stored_value_repository.ConvertedStoredValueIndexer)
	local type_name, declarations = stored_value_type.stored_type_name, stored_value_type.stored_field_declarations
	local conversions_by_type_name = {}
	--: is(conversions_by_type_name, Map(String, stored_value_repository.EarlierStoredTypeConversion(T)))
	for _, conversion in ipairs(stored_value_type.earlier_stored_type_conversions) do conversions_by_type_name[conversion.earlier_stored_type_name] = conversion end
	local has_earlier_types = stored_value_type.earlier_stored_type_conversions[1] ~= nil

	local converted_values_indexed_change_log = change_tracking.create_change_log()
	local CONVERTED_VALUES_INDEXED_KEY = "converted values indexed"
	local conversion_progress = nil
	--: is(conversion_progress, Optional(ConversionProgress))

	local function find_conversion_progress_object()
		--: returns(stores.StoredObject)
		return conversion_store.get_named_object("stored type conversion to " .. type_name)
	end

	local function load_conversion_progress()
		--: returns(ConversionProgress)
		local saved = find_conversion_progress_object()
		local no_ids = {}
		--: is(no_ids, List(String))
		local is_current_source = saved.text("converted_with_source_hash") == stored_value_type.conversion_source_hash
		local change_number = is_current_source and saved.number("next_read_change_number") or nil
		local position = { next_read_change_number = change_number or 1, next_read_byte_offset = change_number and saved.number("next_read_byte_offset") or 0,
			next_read_context_object_number = change_number and saved.number("next_read_context_object_number") or 0 }
		--: is(position, stores.ChangeHistoryReadPosition)
		return { following_read_position = position, reads_since_save_count = 0, is_progress_unsaved = not change_number, unconverted_object_ids = no_ids, next_unconverted_object_index = 1,
			is_waiting_for_conversion_change = false, has_unannounced_indexing = true, is_conversion_write_failing = false, is_delay_after_failed_write_due = false }
	end

	local function has_read_latest_store_change(current_conversion_progress)
		--: is(current_conversion_progress, ConversionProgress)
		--: returns(Boolean)
		return current_conversion_progress.following_read_position.next_read_change_number > written_object_reader.get_latest_change_number()
	end

	-- Writes what the converted value says in the fields that the earlier type doesn't have, beside the earlier value, so that the store indexes it.
	local function write_converted_fields(object_id)
		--: is(object_id, String)
		--: returns()
		local object = conversion_store.find_object(object_id)
		if not object or object.is_deleted() then return end
		local conversion = conversions_by_type_name[object.text("kind") or ""]
		if not conversion then return end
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

	-- record_written_indexing_step(): Called once what run_change writes is stored. Until then the step isn't done, so a later call does it again.
	local function run_conversion_change(current_conversion_progress, run_change, record_written_indexing_step)
		--: is(current_conversion_progress, ConversionProgress); is(run_change, Function({}, {})); is(record_written_indexing_step, Function({}, {}))
		--: returns()
		local function finish_conversion_change(error_message)
			--: is(error_message, Optional(String))
			current_conversion_progress.is_waiting_for_conversion_change = false
			if not error_message then
				current_conversion_progress.is_conversion_write_failing = false
				record_written_indexing_step()
				return
			end
			-- Once, not at every attempt.
			if not current_conversion_progress.is_conversion_write_failing then log("indexing converted values of " .. type_name .. " failed and is tried again: " .. error_message) end
			current_conversion_progress.is_conversion_write_failing, current_conversion_progress.is_delay_after_failed_write_due = true, true
		end
		--: is(finish_conversion_change, stores.CompletionCallback)
		current_conversion_progress.is_waiting_for_conversion_change = true
		local has_succeeded, is_complete_or_error = pcall(function() return conversion_store.change({ "Index converted values" }, run_change, finish_conversion_change) end)
		if not has_succeeded then finish_conversion_change(tostring(is_complete_or_error))
		elseif is_complete_or_error then finish_conversion_change(nil) end
	end

	-- Returns after how many milliseconds the next step is due.
	local function take_delay_before_next_indexing_step(current_conversion_progress)
		--: is(current_conversion_progress, ConversionProgress)
		--: returns(Number)
		if current_conversion_progress.is_waiting_for_conversion_change then return DELAY_MS_WHILE_CONVERSION_CHANGE_IS_QUEUED end
		if not current_conversion_progress.is_delay_after_failed_write_due then return 0 end
		current_conversion_progress.is_delay_after_failed_write_due = false
		return DELAY_MS_AFTER_FAILED_CONVERSION_WRITE
	end

	local function save_conversion_progress(current_conversion_progress)
		--: is(current_conversion_progress, ConversionProgress)
		--: returns()
		local position = current_conversion_progress.following_read_position
		run_conversion_change(current_conversion_progress, function()
			local saved = find_conversion_progress_object()
			saved.set("kind", PROGRESS_OBJECT_KIND)
			saved.set("converted_with_source_hash", stored_value_type.conversion_source_hash)
			saved.set("next_read_change_number", position.next_read_change_number)
			saved.set("next_read_byte_offset", position.next_read_byte_offset)
			saved.set("next_read_context_object_number", position.next_read_context_object_number)
		end, function() current_conversion_progress.is_progress_unsaved, current_conversion_progress.reads_since_save_count = false, 0 end)
	end

	local indexer = {
		index_converted_stored_values = function()
			if not has_earlier_types then return nil end
			local current_conversion_progress = conversion_progress or load_conversion_progress()
			conversion_progress = current_conversion_progress
			if current_conversion_progress.is_waiting_for_conversion_change or current_conversion_progress.is_delay_after_failed_write_due then return take_delay_before_next_indexing_step(current_conversion_progress) end
			local unconverted_ids, index = current_conversion_progress.unconverted_object_ids, current_conversion_progress.next_unconverted_object_index
			if index <= #unconverted_ids then
				local last_index = math.min(#unconverted_ids, index + MAX_CONVERTED_VALUES_PER_INDEXING_STEP - 1)
				current_conversion_progress.has_unannounced_indexing = true
				run_conversion_change(current_conversion_progress, function()
					for i = index, last_index do write_converted_fields(unconverted_ids[i] or "") end
				end, function() current_conversion_progress.next_unconverted_object_index = last_index + 1 end)
				return take_delay_before_next_indexing_step(current_conversion_progress)
			end
			if current_conversion_progress.reads_since_save_count >= UNSAVED_CHANGE_HISTORY_READS_LIMIT then
				save_conversion_progress(current_conversion_progress)
				return take_delay_before_next_indexing_step(current_conversion_progress)
			end
			if not has_read_latest_store_change(current_conversion_progress) then
				current_conversion_progress.has_unannounced_indexing = true
				for _ = 1, MAX_CHANGE_HISTORY_READS_PER_STEP do
					local written_object_batch = written_object_reader.read_object_ids_written_by_changes(current_conversion_progress.following_read_position, M.STORED_TYPE_CONVERSION_PROGRAM_NAME)
					if not written_object_batch then break end
					current_conversion_progress.following_read_position, current_conversion_progress.reads_since_save_count = written_object_batch.following_change_history_position, current_conversion_progress.reads_since_save_count + 1
					if written_object_batch.object_ids_written_by_changes[1] then
						current_conversion_progress.unconverted_object_ids, current_conversion_progress.next_unconverted_object_index, current_conversion_progress.is_progress_unsaved = written_object_batch.object_ids_written_by_changes, 1, true
						break
					end
				end
				return 0
			end
			if current_conversion_progress.is_progress_unsaved then
				save_conversion_progress(current_conversion_progress)
				return take_delay_before_next_indexing_step(current_conversion_progress)
			end
			if current_conversion_progress.has_unannounced_indexing then
				current_conversion_progress.has_unannounced_indexing = false
				converted_values_indexed_change_log:notify_readers(CONVERTED_VALUES_INDEXED_KEY)
			end
			return nil
		end,
		are_converted_stored_values_indexed = function()
			if not has_earlier_types then return true end
			converted_values_indexed_change_log:record_read(CONVERTED_VALUES_INDEXED_KEY)
			local current_conversion_progress = conversion_progress
			if not current_conversion_progress or current_conversion_progress.is_waiting_for_conversion_change then return false end
			return current_conversion_progress.next_unconverted_object_index > #current_conversion_progress.unconverted_object_ids and has_read_latest_store_change(current_conversion_progress)
		end,
	}
	--: is(indexer, stored_value_repository.ConvertedStoredValueIndexer)
	return indexer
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

-- The same list, which isn't complete while values of an earlier type can be missing from it or be in another place than they belong.
local function report_unindexed_values_as_incomplete(result, converted_value_indexer)
	--: is(result, query_results.QueryResult); is(converted_value_indexer, stored_value_repository.ConvertedStoredValueIndexer)
	--: returns(query_results.QueryResult)
	local reported_result = { count_items = result.count_items, find_key_at = result.find_key_at, find_index_of = result.find_index_of, get_name = result.get_name, ids = result.ids,
		is_complete = function()
			-- Both are read, so that a reader hears of a change of either.
			local is_list_complete, are_values_indexed = result.is_complete(), converted_value_indexer.are_converted_stored_values_indexed()
			return is_list_complete and are_values_indexed
		end }
	--: is(reported_result, query_results.QueryResult)
	return reported_result
end

-- value_store: Where the values are read and written, with the caller's access. run_store_change: The `change` of that store, or of one of its
-- undo histories. converted_value_indexer: Of the same type.
function M.create_object_store_repository(value_store, run_store_change, converted_value_indexer, stored_value_type)
	--: is(value_store, stores.Store); is(run_store_change, Function({ List(stores.DescriptionPart), Function({}, {}), Optional(stores.CompletionCallback) }, { Boolean }))
	--: is(converted_value_indexer, stored_value_repository.ConvertedStoredValueIndexer); is(stored_value_type, stored_value_repository.StoredValueType(T))
	--: returns(stored_value_repository.StoredValueRepository(T))
	local type_name, declarations = stored_value_type.stored_type_name, stored_value_type.stored_field_declarations
	local current_names = create_stored_field_name_set(declarations)
	local type_names, conversions_by_type_name = { type_name }, {}
	--: is(conversions_by_type_name, Map(String, stored_value_repository.EarlierStoredTypeConversion(T)))
	for _, conversion in ipairs(stored_value_type.earlier_stored_type_conversions) do
		local earlier_name = conversion.earlier_stored_type_name
		type_names[#type_names + 1] = earlier_name
		conversions_by_type_name[earlier_name] = conversion
	end

	-- The object of a value of this type or an earlier one, and the conversion for an earlier one.
	local function find_value_object(stored_value_id)
		--: is(stored_value_id, String)
		--: returns(Optional(stores.StoredObject), Optional(stored_value_repository.EarlierStoredTypeConversion(T)))
		local object = value_store.find_object(stored_value_id)
		if not object or object.is_deleted() then return nil, nil end
		local stored_type = object.text("kind") or ""
		local conversion = conversions_by_type_name[stored_type]
		if stored_type ~= type_name and not conversion then return nil, nil end
		return object, conversion
	end

	-- Runs a change of one value that exists, and returns as stores.Store.change does, with the problem if there is one. write_to_object returns
	-- a problem only before it has written anything.
	local function change_existing_value(stored_value_id, change_description_text, write_to_object, on_complete)
		--: is(stored_value_id, String); is(change_description_text, String)
		--: is(write_to_object, Function({ stores.StoredObject, Optional(stored_value_repository.EarlierStoredTypeConversion(T)) }, { Optional(stored_value_repository.StoredValueProblem) }))
		--: is(on_complete, Optional(stores.CompletionCallback))
		--: returns(Boolean, Optional(stored_value_repository.StoredValueProblem))
		local found_problem = nil
		--: is(found_problem, Optional(stored_value_repository.StoredValueProblem))
		local is_complete = run_store_change({ change_description_text }, function()
			local object, conversion = find_value_object(stored_value_id)
			if not object then
				found_problem = stored_field_contents.create_stored_value_problem(nil, "no such value")
				return
			end
			found_problem = write_to_object(object, conversion)
		end, on_complete and function(error_message)
			--: is(error_message, Optional(String))
			local problem = found_problem
			on_complete(error_message or problem and problem.stored_value_problem_kind)
		end)
		return is_complete, found_problem
	end

	local function create_user_written_field_problem(stored_field_name)
		--: is(stored_field_name, String)
		--: returns(stored_value_repository.StoredValueProblem)
		return stored_field_contents.create_stored_value_problem(stored_field_name, "field written by the user")
	end

	-- Writes the fields of a value, or nothing if one of them would keep what the user wrote.
	local function replace_stored_fields(object, conversion, fields)
		--: is(object, stores.StoredObject); is(conversion, Optional(stored_value_repository.EarlierStoredTypeConversion(T)))
		--: is(fields, Map(String, stored_value_repository.StoredFieldContent))
		--: returns(Optional(stored_value_repository.StoredValueProblem))
		local written_names = {}
		--: is(written_names, List(String))
		for _, declaration in ipairs(declarations) do
			local name = declaration.declared_stored_field_name
			local current, is_of_other_kind = read_stored_field(object, declaration)
			local is_different = is_of_other_kind or not stored_field_contents.are_same_stored_field_contents(current, fields[name])
			if object.is_field_fixed_by_user_statement(name) then
				if is_different then return create_user_written_field_problem(name) end
			-- A value that gets a new type gets all its fields, also those that it only has as converted ones.
			elseif is_different or conversion and (fields[name] or object.list_field_statements(name)[1]) then
				written_names[#written_names + 1] = name
			end
		end
		if conversion and object.is_field_fixed_by_user_statement("kind") then return create_user_written_field_problem("kind") end
		for _, name in ipairs(written_names) do write_stored_field(object, name, fields[name]) end
		if not conversion then return nil end
		for _, declaration in ipairs(conversion.earlier_stored_field_declarations) do
			local name = declaration.declared_stored_field_name
			if not current_names[name] and object.list_field_statements(name)[1] then object.set(name, nil) end
		end
		object.set("kind", type_name)
		return nil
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
			local object, conversion = find_value_object(stored_value_id)
			if not object then return nil, nil end
			local fields, problem = read_stored_fields(object, conversion and conversion.earlier_stored_field_declarations or declarations)
			if problem then return nil, problem end
			if conversion then return conversion.decode_and_convert_stored_fields(fields) end
			return stored_value_type.decode_stored_fields(fields)
		end,
		replace_stored_value = function(stored_value_id, value, change_description_text, on_complete)
			local fields = stored_value_type.encode_stored_value(value)
			return change_existing_value(stored_value_id, change_description_text, function(object, conversion) return replace_stored_fields(object, conversion, fields) end, on_complete)
		end,
		delete_stored_value = function(stored_value_id, change_description_text, on_complete)
			return change_existing_value(stored_value_id, change_description_text, function(object)
				if object.is_field_fixed_by_user_statement("gone") then return create_user_written_field_problem("gone") end
				object.delete()
				return nil
			end, on_complete)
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
			if order and order.is_descending_order then result = reverse_query_result(result) end
			if not type_names[2] then return result end
			return report_unindexed_values_as_incomplete(result, converted_value_indexer)
		end,
	}
	--: is(repository, stored_value_repository.StoredValueRepository(T))
	return repository
end

return M
