-- "Changing a type" (docs/stored_values.md): the new version of a type is another stored type, with a function from the old one.
local stored_field_contents = require("stored_values.stored_field_contents")
--: local stored_value_repository = require("stored_values.stored_value_repository")

local M = {}

-- Returns new_type, which now also reads the values that were stored as old_type or as a type before that. convert_old_value has to give the same result
-- for the same value, and to keep the value of each field whose stored name both types have. It's declared in the module that declares the new type, with
-- all that it uses, because the values are indexed again when that module changes.
function M.with_earlier_stored_type(new_type, old_type, convert_old_value)
	--: is(new_type, stored_value_repository.StoredValueType(T)); is(old_type, stored_value_repository.StoredValueType(T2)); is(convert_old_value, Function({ T2 }, { T }))
	--: returns(stored_value_repository.StoredValueType(T))
	local conversions = {}
	--: is(conversions, List(stored_value_repository.EarlierStoredTypeConversion(T)))
	local function add_conversion(earlier_name, earlier_declarations, decode_as_old)
		--: is(earlier_name, String); is(earlier_declarations, List(stored_value_repository.StoredFieldDeclaration))
		--: is(decode_as_old, Function({ Map(String, stored_value_repository.StoredFieldContent) }, { Optional(T2), Optional(stored_value_repository.StoredValueProblem) }))
		--: returns()
		conversions[#conversions + 1] = { earlier_stored_type_name = earlier_name, earlier_stored_field_declarations = earlier_declarations, decode_and_convert_stored_fields = function(fields)
			local old_value, problem = decode_as_old(fields)
			if old_value == nil then return nil, problem end
			local converted = convert_old_value(old_value)
			local converted_fields = new_type.encode_stored_value(converted)
			for _, declaration in ipairs(earlier_declarations) do
				local name = declaration.declared_stored_field_name
				for _, new_declaration in ipairs(new_type.stored_field_declarations) do
					if new_declaration.declared_stored_field_name == name and not stored_field_contents.are_same_stored_field_contents(fields[name], converted_fields[name]) then return nil, stored_field_contents.create_stored_value_problem(name, "conversion changes a field that kept its name") end
				end
			end
			return converted, nil
		end }
	end
	add_conversion(old_type.stored_type_name, old_type.stored_field_declarations, old_type.decode_stored_fields)
	for _, conversion in ipairs(old_type.earlier_stored_type_conversions) do add_conversion(conversion.earlier_stored_type_name, conversion.earlier_stored_field_declarations, conversion.decode_and_convert_stored_fields) end
	return { stored_type_name = new_type.stored_type_name, stored_field_declarations = new_type.stored_field_declarations, encode_stored_value = new_type.encode_stored_value, decode_stored_fields = new_type.decode_stored_fields,
		earlier_stored_type_conversions = conversions, conversion_source_hash = new_type.conversion_source_hash .. " " .. old_type.conversion_source_hash }
end

return M
