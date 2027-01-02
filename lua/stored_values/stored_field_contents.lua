-- What the generated reading and writing of stored types (stored_values.types_from_annotations) and stored_values.store_repository share.
--: local stored_value_repository = require("stored_values.stored_value_repository")
--: local stores = require("object_store.store")

local M = {}

local function create_empty_field_content()
	--: returns(stored_value_repository.StoredFieldContent)
	local content = { stored_text = nil, stored_number = nil, stored_flag = nil, stored_linked_object = nil, stored_file_content = nil, stored_structured_data = nil }
	--: is(content, stored_value_repository.StoredFieldContent)
	return content
end

function M.create_text_field_content(text)
	--: is(text, String)
	--: returns(stored_value_repository.StoredFieldContent)
	local content = create_empty_field_content()
	content.stored_text = text
	return content
end
function M.create_number_field_content(number)
	--: is(number, Number)
	--: returns(stored_value_repository.StoredFieldContent)
	local content = create_empty_field_content()
	content.stored_number = number
	return content
end
function M.create_flag_field_content(flag)
	--: is(flag, Boolean)
	--: returns(stored_value_repository.StoredFieldContent)
	local content = create_empty_field_content()
	content.stored_flag = flag
	return content
end
function M.create_link_field_content(linked_object)
	--: is(linked_object, stores.StoredObject)
	--: returns(stored_value_repository.StoredFieldContent)
	local content = create_empty_field_content()
	content.stored_linked_object = linked_object
	return content
end
function M.create_file_field_content(file)
	--: is(file, stores.Content)
	--: returns(stored_value_repository.StoredFieldContent)
	local content = create_empty_field_content()
	content.stored_file_content = file
	return content
end
function M.create_structured_data_field_content(structured_data)
	--: is(structured_data, stores.StructuredData)
	--: returns(stored_value_repository.StoredFieldContent)
	local content = create_empty_field_content()
	content.stored_structured_data = structured_data
	return content
end

function M.create_stored_value_problem(stored_field_name, kind)
	--: is(stored_field_name, Optional(String)); is(kind, OneOf("missing field", "wrong kind of data", "unknown field", "unknown choice", "conversion changes a field that kept its name", "no such value", "field written by the user"))
	--: returns(stored_value_repository.StoredValueProblem)
	return { affected_stored_field_name = stored_field_name, stored_value_problem_kind = kind }
end

local function are_same_structured_data(first_data, second_data)
	--: is(first_data, Optional(stores.StructuredData)); is(second_data, Optional(stores.StructuredData))
	--: returns(Boolean)
	if type(first_data) == "function" and type(second_data) == "function" then
		local first_target, second_target = first_data(), second_data()
		local first_object, second_object = first_target.referenced_stored_object, second_target.referenced_stored_object
		local first_file, second_file = first_target.referenced_content, second_target.referenced_content
		if first_object and second_object then return first_object.id == second_object.id end
		return first_file ~= nil and second_file ~= nil and first_file.hash == second_file.hash
	end
	if type(first_data) ~= "table" or type(second_data) ~= "table" then return first_data == second_data end
	for key, item in pairs(first_data) do if not are_same_structured_data(item, second_data[key]) then return false end end
	for key in pairs(second_data) do if first_data[key] == nil then return false end end
	return true
end

-- Whether two fields say the same. Links and references are the same if they lead to the same.
function M.are_same_stored_field_contents(first_content, second_content)
	--: is(first_content, Optional(stored_value_repository.StoredFieldContent)); is(second_content, Optional(stored_value_repository.StoredFieldContent))
	--: returns(Boolean)
	if not first_content or not second_content then return first_content == second_content end
	local first_object, second_object = first_content.stored_linked_object, second_content.stored_linked_object
	local first_file, second_file = first_content.stored_file_content, second_content.stored_file_content
	if first_content.stored_text ~= second_content.stored_text or first_content.stored_number ~= second_content.stored_number or first_content.stored_flag ~= second_content.stored_flag then return false end
	if (first_object and first_object.id) ~= (second_object and second_object.id) or (first_file and first_file.hash) ~= (second_file and second_file.hash) then return false end
	return are_same_structured_data(first_content.stored_structured_data, second_content.stored_structured_data)
end

-- The items of a stored list, or nil if it's not a list. An empty list is stored like an empty record.
function M.list_stored_list_items(structured_data)
	--: is(structured_data, stores.StructuredData)
	--: returns(Optional(List(stores.StructuredData)))
	if type(structured_data) ~= "table" then return nil end
	local items, entry_count = {}, 0
	--: is(items, List(stores.StructuredData))
	for _ in pairs(structured_data) do entry_count = entry_count + 1 end
	for i = 1, entry_count do
		local item = structured_data[i]
		if item == nil then return nil end
		items[i] = item
	end
	return items
end

-- The first field of a stored record that isn't one of the known ones. Writing the record again would lose it.
function M.find_unknown_stored_field_name(structured_record, known_field_names)
	--: is(structured_record, Map(OneOf(String, Number), stores.StructuredData)); is(known_field_names, Set(String))
	--: returns(Optional(String))
	for name in pairs(structured_record) do
		if type(name) ~= "string" then return tostring(name) end
		if not known_field_names[name] then return name end
	end
	return nil
end

return M
