-- StoredValueRepository(T): saves, reads, deletes and finds the values of one declared type (docs/stored_values.md). stored_values.store_repository keeps them in an object
-- store. stored_values.types_from_annotations generates, from the declaration of a type, its StoredValueType and the fields that conditions and orders are made of.
--
-- Also what a declaration is written with: each field of a stored type, also of the records inside one, is StoredUnderName("name", Type), and a type that gets
-- a repository is named by --: SomeTypeStoredName = TypeStoredUnderName("name", SomeType). The names are what is stored, and never change.
local property = require("search.property")
--: local query_results = require("object_store.query_results")
--: local stores = require("object_store.store")

--: function StoredUnderName(StoredName, T) return T end
--: function TypeStoredUnderName(StoredName, T) return T end

-- value_type_witness: Never set. It makes the checker keep the conditions and orders of different types apart.
--: is_data_type(StoredValueCondition); is_data_type(StoredReferenceCondition); is_data_type(StoredValueOrder); is_data_type(EarlierStoredTypeConversion); is_data_type(StoredValueType)
--: function StoredValueCondition(T) return { stored_property_condition = property.Condition, condition_value_type_witness = Optional(Function({ T }, { T })) } end
-- The value refers to the object with this id in this field. A list or record matches if it refers to it anywhere inside.
--: function StoredReferenceCondition(T) return { referring_stored_field_name = String, referred_object_id = String, reference_value_type_witness = Optional(Function({ T }, { T })) } end
-- Numbers sort before texts, which sort ignoring case and accents. Values without the field come last, and first if descending.
--: function StoredValueOrder(T) return { ordering_stored_field_name = String, is_descending_order = Boolean, order_value_type_witness = Optional(Function({ T }, { T })) } end
-- All conditions have to hold. Without an order: in no particular order.
--: function StoredValueQuery(T) return { required_value_conditions = Optional(List(StoredValueCondition(T))), required_reference_conditions = Optional(List(StoredReferenceCondition(T))), requested_value_order = Optional(StoredValueOrder(T)) } end

-- Why a stored value can't be read as its type, or wasn't changed. It stays as it is. affected_stored_field_name: nil if it's about the whole
-- value. "field written by the user": A program can't change what the user wrote.
--: StoredValueProblem = { affected_stored_field_name = Optional(String), stored_value_problem_kind = OneOf("missing field", "wrong kind of data", "unknown field", "unknown choice", "conversion changes a field that kept its name", "no such value", "field written by the user") }

-- One field of a stored value as the store holds it. Exactly one of these is set.
--: StoredFieldContent = { stored_text = Optional(String), stored_number = Optional(Number), stored_flag = Optional(Boolean), stored_linked_object = Optional(stores.StoredObject), stored_file_content = Optional(stores.Content), stored_structured_data = Optional(stores.StructuredData) }
--: StoredFieldDeclaration = { declared_stored_field_name = String, declared_storage_kind = OneOf("text", "number", "flag", "link", "content", "structured data") }

-- A type that values were stored as before, and how they're converted. decode_and_convert takes the fields of such a value.
--: function EarlierStoredTypeConversion(T) return { earlier_stored_type_name = String, earlier_stored_field_declarations = List(StoredFieldDeclaration), decode_and_convert_stored_fields = Function({ Map(String, StoredFieldContent) }, { Optional(T), Optional(StoredValueProblem) }) } end
-- What a repository needs of a type at runtime. conversion_source_hash: Differs whenever a module that declares this type or a conversion to it does.
--: function StoredValueType(T) return { stored_type_name = String, stored_field_declarations = List(StoredFieldDeclaration), encode_stored_value = Function({ T }, { Map(String, StoredFieldContent) }),
--:     decode_stored_fields = Function({ Map(String, StoredFieldContent) }, { Optional(T), Optional(StoredValueProblem) }), earlier_stored_type_conversions = List(EarlierStoredTypeConversion(T)), conversion_source_hash = String } end

-- The functions that write return whether the change is stored. If not, because another process is writing, it's stored later and they call
-- on_complete, as stores.Store.change does. Reading before that gives the earlier state. Each write is one change, so none can be called inside another.
local StoredValueRepository = {} --: is_interface(StoredValueRepository(T))
-- Returns the id of the new value, which stays the same as long as the value exists.
function StoredValueRepository.add_stored_value(value, change_description_text, on_complete)
	--: is(value, T); is(change_description_text, String); is(on_complete, Optional(stores.CompletionCallback))
	--: returns(String, Boolean)
end
-- nil and nil if there is no value of this type with this id, also if it was deleted.
function StoredValueRepository.read_stored_value(stored_value_id)
	--: is(stored_value_id, String)
	--: returns(Optional(T), Optional(StoredValueProblem))
end
-- Writes only the fields that differ. A value of an earlier type is stored as this type from then on. Returns a problem, and writes nothing, if there is no
-- such value, or if the value would still say something else afterwards. If the change had to wait, on_complete gets the problem as text.
function StoredValueRepository.replace_stored_value(stored_value_id, value, change_description_text, on_complete)
	--: is(stored_value_id, String); is(value, T); is(change_description_text, String); is(on_complete, Optional(stores.CompletionCallback))
	--: returns(Boolean, Optional(StoredValueProblem))
end
function StoredValueRepository.delete_stored_value(stored_value_id, change_description_text, on_complete)
	--: is(stored_value_id, String); is(change_description_text, String); is(on_complete, Optional(stores.CompletionCallback))
	--: returns(Boolean, Optional(StoredValueProblem))
end
-- The keys of the list are the ids of the values. Like all lists of a store, it can be incomplete at first and follows later changes. It's also
-- incomplete while values of an earlier type may be missing from it or be in another place than they belong (ConvertedStoredValueIndexer).
function StoredValueRepository.find_stored_values(stored_value_query)
	--: is(stored_value_query, StoredValueQuery(T))
	--: returns(query_results.QueryResult)
end
-- Brings the converted values of one type's earlier types into the indexes. One for all repositories of the type, made by the composition root.
local ConvertedStoredValueIndexer = {} --: is_interface(ConvertedStoredValueIndexer)
-- Does a little of that, little enough not to block a window. Returns after how many milliseconds to call it again, or nil if there's nothing to
-- do until the store changes. The composition root calls it at the start, after every change of the store, also by other processes, and again after
-- the time it returned. If writing fails, it logs that and returns a longer time, and it goes on once writing works.
function ConvertedStoredValueIndexer.index_converted_stored_values()
	--: returns(Optional(Number))
end
-- Whether everything written so far has been looked at. A reader that tracks reads is told when that changes.
function ConvertedStoredValueIndexer.are_converted_stored_values_indexed()
	--: returns(Boolean)
end

return { StoredValueRepository = StoredValueRepository, ConvertedStoredValueIndexer = ConvertedStoredValueIndexer }
