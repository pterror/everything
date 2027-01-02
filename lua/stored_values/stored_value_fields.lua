-- The fields of a stored type, as things that conditions and orders are made of. stored_values.types_from_annotations generates a table of them for each type,
-- so that the checker refuses a field that the type doesn't have, a value of the wrong type, and a condition of another type.
--
-- The conditions are those of search (search.property): texts are compared ignoring case and accents, and ranges include their ends. Each is found through an
-- index, except a negated one, which checks every value.
--: local property = require("search.property")
--: local stored_value_repository = require("stored_values.stored_value_repository")
--: local stores = require("object_store.store")

local M = {}

--: function StoredNumberField(T) return { number_field_equals = Function({ Number }, { stored_value_repository.StoredValueCondition(T) }), number_field_is_at_least = Function({ Number }, { stored_value_repository.StoredValueCondition(T) }),
--:     number_field_is_at_most = Function({ Number }, { stored_value_repository.StoredValueCondition(T) }), number_field_is_between = Function({ Number, Number }, { stored_value_repository.StoredValueCondition(T) }),
--:     number_field_is_present = Function({}, { stored_value_repository.StoredValueCondition(T) }), ascending_number_order = stored_value_repository.StoredValueOrder(T), descending_number_order = stored_value_repository.StoredValueOrder(T) } end
--: function StoredTextField(T) return { text_field_equals = Function({ String }, { stored_value_repository.StoredValueCondition(T) }), text_field_contains = Function({ String }, { stored_value_repository.StoredValueCondition(T) }),
--:     text_field_is_present = Function({}, { stored_value_repository.StoredValueCondition(T) }), ascending_text_order = stored_value_repository.StoredValueOrder(T), descending_text_order = stored_value_repository.StoredValueOrder(T) } end
--: function StoredFlagField(T) return { flag_field_equals = Function({ Boolean }, { stored_value_repository.StoredValueCondition(T) }), flag_field_is_present = Function({}, { stored_value_repository.StoredValueCondition(T) }) } end
--: function StoredChoiceField(T, Choice) return { choice_field_equals = Function({ Choice }, { stored_value_repository.StoredValueCondition(T) }), choice_field_is_present = Function({}, { stored_value_repository.StoredValueCondition(T) }),
--:     ascending_choice_order = stored_value_repository.StoredValueOrder(T), descending_choice_order = stored_value_repository.StoredValueOrder(T) } end
--: function StoredLinkField(T) return { link_field_refers_to = Function({ stores.StoredObject }, { stored_value_repository.StoredReferenceCondition(T) }) } end
-- A list or record. structured_field_refers_to: Anywhere inside it.
--: function StoredStructuredField(T) return { structured_field_contains_text = Function({ String }, { stored_value_repository.StoredValueCondition(T) }), structured_field_refers_to = Function({ stores.StoredObject }, { stored_value_repository.StoredReferenceCondition(T) }) } end
--: is_data_type(StoredNumberField); is_data_type(StoredTextField); is_data_type(StoredFlagField); is_data_type(StoredChoiceField); is_data_type(StoredLinkField); is_data_type(StoredStructuredField)

local function create_stored_value_condition(stored_property_condition)
	--: is(stored_property_condition, property.Condition)
	--: returns(stored_value_repository.StoredValueCondition(T))
	return { stored_property_condition = stored_property_condition, condition_value_type_witness = nil }
end

local function create_stored_value_order(stored_field_name, is_descending_order)
	--: is(stored_field_name, String); is(is_descending_order, Boolean)
	--: returns(stored_value_repository.StoredValueOrder(T))
	return { ordering_stored_field_name = stored_field_name, is_descending_order = is_descending_order, order_value_type_witness = nil }
end

local function create_presence_condition_function(stored_field_name)
	--: is(stored_field_name, String)
	--: returns(Function({}, { stored_value_repository.StoredValueCondition(T) }))
	return function() return create_stored_value_condition({ discriminator = "has", name = stored_field_name }) end
end

local function create_number_range_condition(stored_field_name, min_number, max_number)
	--: is(stored_field_name, String); is(min_number, Optional(Number)); is(max_number, Optional(Number))
	--: returns(stored_value_repository.StoredValueCondition(T))
	return create_stored_value_condition({ discriminator = "number from to", name = stored_field_name, min_number = min_number, max_number = max_number })
end

function M.create_stored_number_field(stored_field_name)
	--: is(stored_field_name, String)
	--: returns(StoredNumberField(T))
	return {
		number_field_equals = function(number) return create_number_range_condition(stored_field_name, number, number) end,
		number_field_is_at_least = function(number) return create_number_range_condition(stored_field_name, number, nil) end,
		number_field_is_at_most = function(number) return create_number_range_condition(stored_field_name, nil, number) end,
		number_field_is_between = function(min_number, max_number) return create_number_range_condition(stored_field_name, min_number, max_number) end,
		number_field_is_present = create_presence_condition_function(stored_field_name),
		ascending_number_order = create_stored_value_order(stored_field_name, false),
		descending_number_order = create_stored_value_order(stored_field_name, true),
	}
end

local function create_text_equality_condition(stored_field_name, text)
	--: is(stored_field_name, String); is(text, String)
	--: returns(stored_value_repository.StoredValueCondition(T))
	return create_stored_value_condition({ discriminator = "text is", name = stored_field_name, text = text })
end

function M.create_stored_text_field(stored_field_name)
	--: is(stored_field_name, String)
	--: returns(StoredTextField(T))
	return {
		text_field_equals = function(text) return create_text_equality_condition(stored_field_name, text) end,
		text_field_contains = function(text) return create_stored_value_condition({ discriminator = "text has", name = stored_field_name, text = text }) end,
		text_field_is_present = create_presence_condition_function(stored_field_name),
		ascending_text_order = create_stored_value_order(stored_field_name, false),
		descending_text_order = create_stored_value_order(stored_field_name, true),
	}
end

function M.create_stored_flag_field(stored_field_name)
	--: is(stored_field_name, String)
	--: returns(StoredFlagField(T))
	return {
		flag_field_equals = function(is_true) return create_stored_value_condition({ discriminator = "is so", name = stored_field_name, is_true = is_true }) end,
		flag_field_is_present = create_presence_condition_function(stored_field_name),
	}
end

-- The choices are texts that the generator has checked to differ in more than case and accents.
function M.create_stored_choice_field(stored_field_name)
	--: is(stored_field_name, String)
	--: returns(StoredChoiceField(T, C))
	return {
		choice_field_equals = function(choice) return create_text_equality_condition(stored_field_name, tostring(choice)) end,
		choice_field_is_present = create_presence_condition_function(stored_field_name),
		ascending_choice_order = create_stored_value_order(stored_field_name, false),
		descending_choice_order = create_stored_value_order(stored_field_name, true),
	}
end

local function create_reference_condition_function(stored_field_name)
	--: is(stored_field_name, String)
	--: returns(Function({ stores.StoredObject }, { stored_value_repository.StoredReferenceCondition(T) }))
	return function(referred_object)
		--: is(referred_object, stores.StoredObject)
		return { referring_stored_field_name = stored_field_name, referred_object_id = referred_object.id, reference_value_type_witness = nil }
	end
end

function M.create_stored_link_field(stored_field_name)
	--: is(stored_field_name, String)
	--: returns(StoredLinkField(T))
	return { link_field_refers_to = create_reference_condition_function(stored_field_name) }
end

function M.create_stored_structured_field(stored_field_name)
	--: is(stored_field_name, String)
	--: returns(StoredStructuredField(T))
	return {
		structured_field_contains_text = function(text) return create_stored_value_condition({ discriminator = "text has", name = stored_field_name, text = text }) end,
		structured_field_refers_to = create_reference_condition_function(stored_field_name),
	}
end

-- Checks every value, as no index says what doesn't match.
function M.negate_stored_value_condition(negated_condition)
	--: is(negated_condition, stored_value_repository.StoredValueCondition(T))
	--: returns(stored_value_repository.StoredValueCondition(T))
	return create_stored_value_condition({ discriminator = "not", condition = negated_condition.stored_property_condition })
end

function M.match_any_stored_value_condition(alternative_conditions)
	--: is(alternative_conditions, List(stored_value_repository.StoredValueCondition(T)))
	--: returns(stored_value_repository.StoredValueCondition(T))
	local alternatives = {}
	--: is(alternatives, List(property.Condition))
	for i, alternative in ipairs(alternative_conditions) do alternatives[i] = alternative.stored_property_condition end
	return create_stored_value_condition({ discriminator = "any of", conditions = alternatives })
end

return M
