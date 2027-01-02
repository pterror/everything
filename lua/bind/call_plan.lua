-- The output of call_plan_builder.lua, from which wrappers.lua generates Lua. Only data, so it can be printed and compared.
--
-- plan.param(how, label), plan.result(how, from), plan.field(name, how) -> a new one with default values
--
--: Size = { of = Number, scale = Number }
--: Place = { of = Number, path = String, kind = String, is_64_bit_integer = Optional(Boolean) }
--   A value that C receives: the parameter `of`, or with a path, that field of the struct that it points to. kind: of an id, or ""
--     is_64_bit_integer: a wrapper reads it as a cdata object, whose arithmetic overflows
--: Ask = { how = String, call = String, through = String, type = String, place = Place, other = Place, value = Number, high = Number,
--:     fields = List(String), values = List(Number), message = String, is_not = Optional(Boolean) }
--   A condition to check before a call. `call`: a function of the library, or an access of fields.lua. fields: the numbers of a struct, or its memories. message: for the user
--   through: a function that is called first, and whose result is passed to `call`, or "". type: of the struct that
--     `call` takes by value, or "". how:
--     "checked": `call` accepts the place. "only": it returns one of `values`, or NULL if there are
--       none; with is_not, anything else. "holds": the same for a field that determines the content of a union; also true if there is a NULL on
--       the way. "below": the place is less than what it returns for `other`. "index": the same for a list in an object; also true if there is a
--       NULL on the way. "belongs": it returns the id `other`
--     "after": `call` was never called for the id or object. "finished": see is_unfinished_until in call_plan_builder.lua
--     "created_and_owned_by_lua": for an object whose calls are remembered: Lua has the only reference, so it isn't forgotten while C has it
--     "another": the ids differ. "most": the number, times `value`, isn't larger than `other`; with `call`, the number is what it returns for the place. "between": it's from `value` to
--       `high`. "truth": it's true if `value` is 1, else false
--     "unit": the vector of `fields` has the length 1, with the tolerance `value`. "apart": the distance between two vectors
--       is larger than `value`. "turn": the same for consecutive elements of a memory
--     "below_all": each number of a memory is less than the length of another one. "sum": the memories `fields` have
--       `value` to `high` elements in total
--: Piece = { type = String, offset = Number }
--   A number that contains part of a struct, and the offset of its bytes in the struct.
--: Slot = { of = Number, name = String, index = Number }
--   A place in which an object keeps something until something else is put there. of: the parameter with the object. index: the
--     parameter with the number of the place, or 0 if there is only one
--: AddressWrittenByC = { written_field_name = String, release_function_symbol = String, is_copied_for_lua = Boolean }
--   A field of a struct into which C writes the address of memory that the caller then owns and has to release. is_copied_for_lua: Lua gets
--     a copy, unless the call failed
--: RememberedCall = { remembering_param_index = Number, remembered_function_name = String }
--   The id or object in this parameter records that the function was called for it. The name is that in the claim that asks for it
--: OutputWriterTarget = { filled_param_index = Number, writer_function_field_name = String, writer_data_field_name = String, declared_writer_function_name = String }
--   The fields of the struct in parameter filled_param_index that get the library's writer function and the address of this parameter's
--   struct during the call. Such a parameter is one of the Lua function only, not of the one in C
--: Param = { how = String, label = String, index = Number, type = String, lo = Number, hi = Number, masks = List(Number),
--:     part = String, part_of = Number, is_at = Boolean, required = Number, values = List(Number), sizes = List(Size), memory = String, least = Number, writes = Boolean,
--:     nullable = Boolean, kind = String, keep = String, keeper = Number, refers = Boolean, leads = Boolean,
--:     is_read = Boolean, callback = Optional(Callback), reads = List(String), wide = Boolean, is_new = Boolean,
--:     never = List(Number), has_separate_length_parameter = Boolean, pieces = List(Piece), threads = Number, origin = String, is_sealed = Boolean, is_on_stack = Boolean, slot = Slot, addresses_written_by_c = List(AddressWrittenByC), output_writer_targets = List(OutputWriterTarget) }
--   how: what the wrapper passes to C:
--     "number": an integer from lo to hi. "float": from lo to hi, or any. "flags": a combination of complete `masks`, which must include
--       all of `required`; if there are `values`, the remaining bits must equal one of these. "choice": one of
--       `values`. "boolean". "constant": lo. "null"
--     "length": the length of each parameter in `sizes`, times `scale`; all must result in the same number, from
--       lo to hi. "count": the address of such a number, which C replaces with the number of elements it wrote
--     "bytes": a String with any content, whose length C gets. "string". "strings": a NULL-terminated array of them. "memory": the address of a memory of the layout `memory`, with at least `least` elements
--     "place": an out parameter for `least` numbers, handles or structs. "exchange": an in/out parameter for a number
--     "handle": of the kind `kind`. "callback"
--     "part": a field of the object in the parameter `part_of`
--     "room", only in a callback: a memory for Lua to fill, which C receives after the callback
--     "value": the first element of a memory of the layout `memory`, by value. "id": of the kind `kind`. "bits": 64 bits, from two
--       Numbers. "handed": an integer in place of an address that C only passes back
--     "position_in_string": the address of a pointer into a String, from the String and how many bytes of it are behind the pointer.
--     has_separate_length_parameter: another parameter says how long the String is, so it can contain zeros
--   part: an access of fields.lua: C receives this field of the object, or its address, instead of the object; or "". is_at: C receives a pointer to
--     the object's address
--   never: excluded numbers between lo and hi
--   label: for messages. index: of the argument in Lua, or 0 for none. type: the C type
--   writes: whether C may modify its target. is_read: whether C may read the struct or floating-point number that it points to
--   keep: how long C uses it: "nothing": only during the call; "result" or "param": as long as the result, or the parameter `keeper`, lives; "release": the call
--     ends it; "place": until something replaces it in the `slot` of the parameter `keeper`, or that ends. refers: the keeper takes a reference of its own
--   pieces: in a callback, the numbers in which a struct is passed. is_on_stack: comes after all others. threads: the library starts threads if the number is larger than this, or -1
--   leads: whether C writes to the descriptor
--   origin: must be the complete output of this function, or "". is_sealed: C writes as many elements as it returns, and they become read-only
--   reads: paths of memories in it that C only reads
--   In a callback, it describes the conversion from C to Lua. is_new: the callback may use the object. wide: as in a Result
--: Result = { how = String, from = Number, type = String, memory = String, kind = String, nullable = Boolean,
--:     length = Number, times = Number, size_field = String, release = String, owners = List(Number), needs = List(Number),
--:     count = Number, is_new = Boolean, except = Number, wide = Boolean, is_own = Boolean, length_call = String, factor_call = String, less = Number,
--:     is_sealed = Boolean, freed = String, length_with = List(Number), is_both = Boolean }
--   length_with: parameters that length_call takes after that one. is_both: C writes it after a failure, too, and it's released then
--   freed: the C function that frees what C allocated for us, called right after it's copied, or ""
--   how: "number", "boolean", "done" (always true, because the only alternative is a failure), "string", "handle"; "text": the elements as a String; "offset": of an address
--     in the parameter `length`; "copy": a copy of the
--     elements; "window": C's own memory, valid as long as the owners; "value": a struct returned by value; "id"; "bits": 64 bits
--     as two Numbers; "handed": a Number that was passed to C in place of an address
--   from: the index of the out parameter, or 0 for C's result
--   length: the index of the parameter with the count, or 0 for `times` elements. length_call: the function that returns the
--     count for that parameter, an access of fields.lua, or "". factor_call: another access, or "". The count is then the product of
--     both, after subtracting `less` from each. is_sealed: as in a Param. size_field: the field with the size of a returned
--     struct. release: the C function that ends our reference to the object, or "" if we have none. owners: indexes of the
--     parameters that it's part of. needs: of those that it keeps. count: of values in an out parameter. is_new: created by the call,
--     unless the parameter `except` already contains it, or 0.
--     wide: can exceed what a Number can represent. is_own: the object is a struct in our memory: the one that C
--     returned, or the one in the out parameter
--     length can be -1 for a "copy": C's result is the count
--: Failure = { how = String, value = Number, name = String }
--   how: "never", "value", "null", or "object": the one that the function `name` returns. "error": any number but 0, which is
--     also the reason. "below": less than `value`; also the reason
--: Callback = { type = String, params = List(Param), answer = Number, result = Optional(Param), keeper = Number,
--:     is_through = Boolean, is_during = Boolean, stays = Boolean, has_threads = Boolean, unused = Number }
--   params: the conversion of C's arguments. answer: C's result after an error. keeper: the parameter that keeps it.
--     is_through: C only calls it during calls whose arguments include the keeper, or something connected to it
--     is_during: only called until this call returns; nothing keeps it. has_threads: threads of the library may call it.
--     stays: only for one in a struct: the object that the call returns keeps it
--     unused: the number of unused registers before parameters on the stack
--: Call = { name = String, symbol = String, c_name = String, params = List(Param), results = List(Result),
--:     failure = Failure, sets_errno = Boolean, arguments = Number, asks = List(Ask), calls_remembered_before = List(RememberedCall), calls_remembered_after_success = List(RememberedCall), empties = List(Slot),
--:     unfinished = Number, until_ = String, finisher = Number, access = String, is_set = Boolean }
--   access: of fields.lua, for a getter or, with is_set, a setter of an object's field, or "". symbol is then its name
--   calls_remembered_before: for is_never_after, whatever becomes of the call. calls_remembered_after_success: for is_unfinished_until
--   empties: places in which something else than kept bytes is now
--   unfinished: the object that isn't finished until `until_` is called for the id `finisher`, or 0
--: Field = { name = String, path = String, how = String, offset = Number, lo = Number, hi = Number, wide = Boolean,
--:     can_set = Boolean, is_limited = Boolean, masks = List(Number), values = List(Number), never = List(Number), count = Number,
--:     memory = String, length_path = String, scale = Number, nullable = Boolean, kind = String, reads = Boolean,
--:     outer = String, outer_count = Number, outer_size = Number, float = Number, threads = Number, callback = Optional(Callback), is_copied = Boolean,
--:     is_fixed = Boolean, per = Number,
--:     factors = List(String), less = Number, nothing = String }
--   how: "number", "float", "flags", "choice", "boolean", "numbers" (an array of `count`), "bytes" (`count` of them, as a
--     String), "text" (a zero-terminated String in an array), "memory" (an address, set by assigning a memory), "handle" (a
--     number, set by assigning a handle), "owner" (the address of a static object, which Lua reads as a handle), or "null": always NULL
--     "id", "bits" and "handed" are as in a Param. "string": the address of a text. "callback": of a function, for one call
--   float: the size of a floating-point number in bytes, or 0
--   outer: the array of structs that contains it, with outer_count elements of outer_size bytes, or "". is_copied: what an address from C points to is
--     copied when Lua receives the struct. is_fixed: only the library writes it.
--   per: this many elements count as one in the length. factors: the length is the product of these fields, after subtracting `less` from each.
--   nothing: the value of a handle field without a handle
--   is_limited: it could contain values that C must not read, so it's checked before each call
--: Layout = { name = String, c_name = String, size = Number, fields = List(Field), element = String, has_addresses = Boolean,
--:     constants = List(Constant), size_path = String, kind = String, release = String, unknown = String, starts = String,
--:     checks = List(Check), orders = List(Order) }
--   element: "struct", or "records": one struct that contains its own size in the field `size_path`, followed by handles. constants:
--     required values of its other fields. unknown: why C can't read one from Lua, or ""
--   starts: the function that returns the initial content, or "". checks: functions of the library that check it before it's read
--: Check = { call = String, type = String, path = String, outer = String, outer_count = Number }
--   path: of the nested struct to check, or "" for the whole. type: the struct that `call` takes by value, or "" for an address
--: Order = { low = String, high = String }
--   Paths of two numbers. The first must not be larger than the second
--: Constant = { path = String, value = Number, offset = Number }
--: Kind = { name = String, is_number = Boolean }
--: Id = { name = String, type = String, struct = String, size = Number, check = String }
--   An id in the form of a struct. type: for passing it to C; struct: its own type; check: the function that knows whether it's
--     still valid
--: Library = { declarations = List(String), layouts = Map(String, Layout), calls = Map(String, Call),
--:     kinds = Map(String, Kind), releases = Map(String, String), empties = Map(String, String), ids = Map(String, Id),
--:     starts = Map(String, String) }
--   declarations: C, with "@" before our own names. releases: the C names of the functions that end something, by
--     symbol. empties: likewise, for functions that return the object that represents a failure. starts: for the function
--     that is called before all others
local plan = {}

function plan.param(how, label)
	--: is(how, String); is(label, String)
	--: returns(Param)
	return { how = how, label = label, index = 0, type = "", lo = 0, hi = 0, masks = {}, required = 0, values = {}, never = {}, has_separate_length_parameter = false, sizes = {}, part = "", part_of = 0, is_at = false,
		memory = "", least = 0, writes = false, nullable = false, kind = "", keep = "nothing", keeper = 0, refers = false,
		leads = false, is_read = false, reads = {}, wide = false, is_new = false, pieces = {}, threads = -1, origin = "", is_sealed = false,
		is_on_stack = false, slot = { of = 0, name = "", index = 0 }, addresses_written_by_c = {}, output_writer_targets = {} }
end

function plan.create_result(how, from)
	--: is(how, String); is(from, Number)
	--: returns(Result)
	return { how = how, from = from, type = "", memory = "", kind = "", nullable = false, length = 0, times = 1,
		size_field = "", release = "", owners = {}, needs = {}, count = 1, is_new = false, except = 0, wide = false, is_own = false,
		length_call = "", factor_call = "", less = 0, is_sealed = false, freed = "", length_with = {}, is_both = false }
end

function plan.field(name, how)
	--: is(name, String); is(how, String)
	--: returns(Field)
	return { name = name, path = name, how = how, offset = 0, lo = 0, hi = 0, wide = false, can_set = false, is_limited = false,
		masks = {}, values = {}, never = {}, count = 1, memory = "", length_path = "", scale = 1, nullable = false, kind = "",
		reads = false, outer = "", outer_count = 0, outer_size = 0, float = 0, threads = -1, is_copied = false, is_fixed = false, per = 1, factors = {}, less = 0, nothing = "nil" }
end

return plan
