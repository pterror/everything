-- Converts the values of an interface to JSON values (web.json) and back, so that a page can use the objects of the computer. Plain data is copied. An
-- object with functions becomes a reference to an address where its methods can be called. So does an object without functions that the
-- method with a parameter marked results.Key finds, such as a row of search.item_list.
-- lua/web/codecs_from_annotations/write_codecs.lua generates the codecs of each interface, such as lua/folders/folder_codec.lua. The
-- computer and the page, there compiled to JavaScript, use the same codecs with different endpoints. docs/interfaces.md, "From elsewhere",
-- has the reasons for this design.
local json = require("web.json")
local results = require("results")
local json_validation = require("web.json_validation")

local M = {}

--: local Json = json.Json
-- As the method is marked in the interface: results.ReadOnly, results.Idempotent, or neither.
--: SideEffects = OneOf("reads", "can repeat", "changes")
-- What the JSON contains, as results.Content and results.Confidential mark it.
--: Sensitivity = OneOf("nothing private", "content", "a password")
-- value: JSON.
--: EncodedSuccess = { discriminator = "done", value = String, sensitivity = Sensitivity }
-- The result is sent as these bytes instead of as JSON.
--: BytesSuccess = { discriminator = "bytes", bytes = String, sensitivity = Sensitivity }
--: EncodedResult = OneOf(EncodedSuccess, BytesSuccess, results.Failed, results.Unavailable, results.UnknownOutcome, results.Canceled)
--: EncodedEvent = { discriminator = "heard", value = String, sensitivity = Sensitivity }
--: EncodedSubscriptionEvent = OneOf(EncodedEvent, results.SubscriptionStarted, results.SubscriptionInterrupted)
-- item_method_name: For a method that returns a list: the method that returns one item of it by key, so that finding an item doesn't need
-- the
--   whole list.
-- can_destroy_data: Marked results.Destructive.
-- is_immutable: Marked results.ImmutableResult.
-- call(argument, result_path, callback): result_path is the path of the result, below which the objects in it get their addresses.
-- subscribe_to_events(result_path, callback): Only for methods that report events. `call` fails for these.
--: RemoteMethod = { side_effects = SideEffects, item_method_name = Optional(String), can_destroy_data = Optional(Boolean), is_immutable = Optional(Boolean), call = Function({ Optional(Json), String, Function({ EncodedResult }, {}) }, { results.Operation }), subscribe_to_events = Optional(Function({ String, Function({ EncodedSubscriptionEvent }, {}) }, { results.Operation })) }
--: is_data_type(RemoteMethod)
-- type_name: Such as "folders.folder.Folder".
-- object_json_value: The complete object, with its address and the names of its methods.
--: RegisteredObject = { address = String, type_name = String, object_json_value = json.JsonObject, sensitivity = Sensitivity, remote_methods = Map(String, RemoteMethod) }
-- types_hash: Of the result's type, or "" if the type can't change.
--: CallRequest = { address = String, method_name = String, side_effects = SideEffects, argument_json = Optional(String), types_hash = String }
-- type_name: Only for an object that was requested by its address.
--: DecodedSuccess = { discriminator = "done", value = Optional(Json), type_name = Optional(String) }
--: DecodedResult = OneOf(DecodedSuccess, results.Failed, results.Unavailable, results.UnknownOutcome, results.Canceled)
--: DecodedEvent = { discriminator = "heard", value = Json }
--: DecodedSubscriptionEvent = OneOf(DecodedEvent, results.SubscriptionStarted, results.SubscriptionInterrupted)
-- What differs between the computer and the page.
-- register_object(path, type_name, object_fields, remote_methods): Gives an object an address. Only on the computer. object_fields has
--   the object's data.
-- find_object(address): Returns the registered object, or nil. Only on the computer.
-- create_item_path(path, key, item_number): Returns the path of a list item. Only on the computer. The number is used if key is nil.
-- send_request: Only in the page.
-- subscribe_to_events(address, method_name, callback): Only in the page. nil if the page doesn't support subscriptions.
local Endpoint = {} --: is_interface(Endpoint)
function Endpoint.register_object(object_path, type_name, object_fields, remote_methods)
	--: is(object_path, String); is(type_name, String); is(object_fields, json.JsonObject); is(remote_methods, Map(String, RemoteMethod))
	--: returns(RegisteredObject)
end
function Endpoint.find_object(object_address)
	--: is(object_address, String)
	--: returns(Optional(RegisteredObject))
end
function Endpoint.create_item_path(list_path, item_key, item_number)
	--: is(list_path, String); is(item_key, Optional(String)); is(item_number, Number)
	--: returns(String)
end
function Endpoint.send_request(call_request, on_response)
	--: is(call_request, CallRequest); is(on_response, Function({ DecodedResult }, {}))
	--: returns(results.Operation)
end
Endpoint.subscribe_to_events = {} --: is_interface_field(Endpoint.subscribe_to_events, Optional(Function({ String, String, Function({ DecodedSubscriptionEvent }, {}) }, { results.Operation })))
-- write(value, path): Returns the value as a JSON value, which web.json turns into text. `path` is the path of the value, below which the objects in it get their addresses.
-- read(json_value): Returns the value. Raises an error for another type, because the JSON is untrusted.
-- key_from_value(value): Returns the field marked results.Key, or nil if the type has none.
-- types_hash: Changes when the types change.
-- bytes_from_value: If not nil, a result that consists only of this value is sent as these bytes instead of as JSON.
--: function JsonCodec(T) return { write = Function({ T, String }, { Json }), read = Function({ Optional(Json) }, { T }), key_from_value = Function({ T }, { Optional(String) }), types_hash = String, bytes_from_value = Optional(Function({ T }, { String })) } end

local function reject_object() error("this holds a thing that isn't data", 0) end
-- For types that only contain data, such as to save them as JSON. Raises an error if the value contains an object with functions.
M.DATA_ONLY_ENDPOINT = { register_object = reject_object, find_object = function() return nil end, create_item_path = function(path, key) return path .. "/" .. (key or "") end, send_request = reject_object, subscribe_to_events = nil } --: is(M.DATA_ONLY_ENDPOINT, Endpoint)

-- Like the endpoint, but the objects that are registered with it have only the methods that read. With it, a device can be handed some objects that it can change and others that it can't.
function M.create_read_only_endpoint(endpoint)
	--: is(endpoint, Endpoint)
	--: returns(Endpoint)
	return { register_object = function(object_path, type_name, object_fields, remote_methods)
		local reading_methods = {} --: is(reading_methods, Map(String, RemoteMethod))
		for name, remote_method in pairs(remote_methods) do if remote_method.side_effects == "reads" then reading_methods[name] = remote_method end end
		return endpoint.register_object(object_path, type_name, object_fields, reading_methods)
	end, find_object = endpoint.find_object, create_item_path = endpoint.create_item_path, send_request = endpoint.send_request, subscribe_to_events = endpoint.subscribe_to_events }
end

-- The highest sensitivity since reset_sensitivity(). One variable is enough, because nothing else is written before a result is complete.
local current_sensitivity = "nothing private" --: is(current_sensitivity, Sensitivity)
function M.reset_sensitivity()
	--: returns()
	current_sensitivity = "nothing private"
end
function M.get_sensitivity()
	--: returns(Sensitivity)
	return current_sensitivity
end
local function write_content(text)
	--: is(text, String)
	--: returns(String)
	if current_sensitivity ~= "a password" then current_sensitivity = "content" end
	return text
end
local function write_password(text)
	--: is(text, String)
	--: returns(String)
	current_sensitivity = "a password"
	return text
end

local function no_key()
	--: returns(Optional(String))
	return nil
end

M.text = { write = function(value) return value end, read = json_validation.expect_text, key_from_value = no_key, types_hash = "" } --: is(M.text, JsonCodec(String))
M.number = { write = function(value) return value end, read = json_validation.expect_number, key_from_value = no_key, types_hash = "" } --: is(M.number, JsonCodec(Number))
M.boolean = { write = function(value) return value end, read = json_validation.expect_boolean, key_from_value = no_key, types_hash = "" } --: is(M.boolean, JsonCodec(Boolean))
M.confidential = { write = write_password, read = json_validation.expect_text, key_from_value = no_key, types_hash = "" } --: is(M.confidential, JsonCodec(String))
M.content = { write = write_content, read = json_validation.expect_text, key_from_value = no_key, types_hash = "", bytes_from_value = function(value)
	return write_content(value)
end } --: is(M.content, JsonCodec(String))
M.no_value = { write = function() return { discriminator = "object", fields = {} } end, read = function(value)
	json_validation.expect_fields(value)
	return {}
end, key_from_value = no_key, types_hash = "" } --: is(M.no_value, JsonCodec(results.NoValue))
M.credentials = { write = function(value) return { discriminator = "object", fields = { user_name = value.user_name, password = write_password(value.password) }, field_order = { "user_name", "password" } } end, read = function(value)
	local f = json_validation.expect_fields(value)
	return { user_name = json_validation.expect_text(f.user_name), password = json_validation.expect_text(f.password) }
end, key_from_value = no_key, types_hash = "" } --: is(M.credentials, JsonCodec(results.Credentials))

local NULL = { discriminator = "null" } --: is(NULL, Json)

--: JsonObjectField = { json_field_name = String, json_field_value = Optional(Json) }

-- Returns a JSON object with these fields, which are serialized in this order, except those whose value is nil or null: an absent value has no field.
local function create_json_object_without_null_fields(object_fields_in_order)
	--: is(object_fields_in_order, List(JsonObjectField))
	--: returns(json.JsonObject)
	local present_fields, field_order = {}, {}
	--: is(present_fields, Map(String, Json)); is(field_order, List(String))
	for _, object_field in ipairs(object_fields_in_order) do
		local value, is_present = object_field.json_field_value, true
		if value == nil then is_present = false
		elseif type(value) ~= "table" then is_present = true
		elseif value.discriminator == "null" then is_present = false
		else end
		if is_present then present_fields[object_field.json_field_name], field_order[#field_order + 1] = value, object_field.json_field_name end
	end
	return { discriminator = "object", fields = present_fields, field_order = field_order }
end
M.create_json_object_without_null_fields = create_json_object_without_null_fields

function M.optional(value_codec)
	--: is(value_codec, JsonCodec(T))
	--: returns(JsonCodec(Optional(T)))
	return { write = function(value, path)
		if value == nil then return NULL end
		return value_codec.write(value, path)
	end, read = function(value)
		if json_validation.is_null_or_missing(value) then return nil end
		return value_codec.read(value)
	end, key_from_value = no_key, types_hash = value_codec.types_hash }
end

M.data_loss = { write = function(value)
	local content = value.identifying_content
	return create_json_object_without_null_fields({ { json_field_name = "what", json_field_value = value.lost_item_description }, { json_field_name = "cause", json_field_value = value.recognized_cause }, { json_field_name = "why", json_field_value = value.reason },
		{ json_field_name = "content", json_field_value = content and write_content(content) }, { json_field_name = "since_unix_seconds", json_field_value = value.changes_missing_since_unix_seconds } })
end, read = function(value)
	local f = json_validation.expect_fields(value)
	local content = nil --: is(content, Optional(String))
	if not json_validation.is_null_or_missing(f.content) then content = json_validation.expect_text(f.content) end
	local since_unix_seconds = nil --: is(since_unix_seconds, Optional(Number))
	if not json_validation.is_null_or_missing(f.since_unix_seconds) then since_unix_seconds = json_validation.expect_number(f.since_unix_seconds) end
	-- Newer versions can send causes that this one doesn't know.
	local recognized_cause = f.cause == "unlisted folder" and "unlisted folder" or f.cause == "unsearched contents" and "unsearched contents" or f.cause == "uncopied file" and "uncopied file" or nil
	return { recognized_cause = recognized_cause, lost_item_description = json_validation.expect_text(f.what), identifying_content = content, reason = json_validation.expect_text(f.why), changes_missing_since_unix_seconds = since_unix_seconds }
end, key_from_value = no_key, types_hash = "" } --: is(M.data_loss, JsonCodec(results.DataLoss))

function M.list(item_codec, endpoint)
	--: is(item_codec, JsonCodec(T))
	--: is(endpoint, Endpoint)
	--: returns(JsonCodec(List(T)))
	return { write = function(value, path)
		local written_items = {} --: is(written_items, List(Json))
		for index, item in ipairs(value) do written_items[index] = item_codec.write(item, endpoint.create_item_path(path, item_codec.key_from_value(item), index)) end
		return { discriminator = "list", items = written_items }
	end, read = function(value)
		local items = {} --: is(items, List(T))
		for _, json_value in ipairs(json_validation.expect_items(value)) do
			local item = item_codec.read(json_value)
			if item ~= nil then items[#items + 1] = item end
		end
		return items
	end, key_from_value = no_key, types_hash = item_codec.types_hash }
end

function M.with_data_losses(value_codec, endpoint)
	--: is(value_codec, JsonCodec(T))
	--: is(endpoint, Endpoint)
	--: returns(JsonCodec(results.WithDataLosses(T)))
	local data_losses_codec = M.list(M.data_loss, endpoint)
	return { write = function(value, path) return create_json_object_without_null_fields({ { json_field_name = "value", json_field_value = value_codec.write(value.value, path) }, { json_field_name = "losses", json_field_value = data_losses_codec.write(value.data_losses, path) } }) end, read = function(value)
		local f = json_validation.expect_fields(value)
		return { value = value_codec.read(f.value), data_losses = data_losses_codec.read(f.losses) }
	end, key_from_value = no_key, types_hash = value_codec.types_hash }
end

-- Returns the JSON with which a page refers to an object of the computer.
-- fields: The fields that distinguish the object's type from the others of a OneOf.
function M.create_json_reference(address, distinguishing_fields)
	--: is(address, String)
	--: is(distinguishing_fields, List(JsonObjectField))
	--: returns(json.JsonObject)
	local reference_fields = { { json_field_name = "at", json_field_value = address } } --: is(reference_fields, List(JsonObjectField))
	for _, distinguishing_field in ipairs(distinguishing_fields) do reference_fields[#reference_fields + 1] = distinguishing_field end
	return create_json_object_without_null_fields(reference_fields)
end

-- Returns the set of method names from the `can` field of an object.
function M.read_method_names(value)
	--: is(value, Optional(Json))
	--: returns(Map(String, Boolean))
	local method_names = {} --: is(method_names, Map(String, Boolean))
	for _, json_value in ipairs(json_validation.expect_items(value)) do method_names[json_validation.expect_text(json_value)] = true end
	return method_names
end

-- Returns whether both addresses are of the same object with the same values. An address is nil if the object isn't from the computer.
function M.is_same_address(address, other_address)
	--: is(address, Optional(String))
	--: is(other_address, Optional(String))
	--: returns(Boolean)
	return address ~= nil and address == other_address
end

-- On the computer: calls a method for a page and encodes the result.
function M.serve_call(call, value_codec, path, callback)
	--: is(call, Function({ results.ResultCallback(T) }, { results.Operation }))
	--: is(value_codec, JsonCodec(T))
	--: is(path, String)
	--: is(callback, Function({ EncodedResult }, {}))
	--: returns(results.Operation)
	return call(function(result)
		if result.discriminator ~= "done" then return callback(result) end
		local bytes = value_codec.bytes_from_value
		M.reset_sensitivity()
		if bytes then return callback({ discriminator = "bytes", bytes = bytes(result.value), sensitivity = M.get_sensitivity() }) end
		local value_json = json.serialize_surrogateescape(value_codec.write(result.value, path))
		callback({ discriminator = "done", value = value_json, sensitivity = M.get_sensitivity() })
	end)
end

-- The `call` of a RemoteMethod that only reports events.
function M.reject_subscription_only_call(_, _, callback)
	--: is(_, Optional(Json)); is(_, String); is(callback, Function({ EncodedResult }, {}))
	--: returns(results.Operation)
	callback(results.failed("This is only available as live updates."))
	return { cancel = function() end }
end

-- On the computer: subscribes to events for a page and encodes them.
function M.serve_subscription(subscribe, event_codec, path, callback)
	--: is(subscribe, Function({ results.EventListener(T) }, { results.Operation }))
	--: is(event_codec, JsonCodec(T))
	--: is(path, String)
	--: is(callback, Function({ EncodedSubscriptionEvent }, {}))
	--: returns(results.Operation)
	return subscribe({ on_started = function(subscription_start) callback({ discriminator = "started", can_have_missed_events = subscription_start.can_have_missed_events }) end, on_interrupted = function(error_message) callback({ discriminator = "interrupted", error_message = error_message }) end,
		on_event = function(value)
			M.reset_sensitivity()
			local event_json = json.serialize_surrogateescape(event_codec.write(value, path))
			callback({ discriminator = "heard", value = event_json, sensitivity = M.get_sensitivity() })
		end })
end

-- In the page: subscribes to the events of an object on the computer.
function M.subscribe_to_remote_events(endpoint, address, name, event_codec, listener)
	--: is(endpoint, Endpoint)
	--: is(address, String)
	--: is(name, String)
	--: is(event_codec, JsonCodec(T))
	--: is(listener, results.EventListener(T))
	--: returns(results.Operation)
	local subscribe = endpoint.subscribe_to_events
	if not subscribe then
		listener.on_interrupted("Live updates aren't supported here yet.")
		return { cancel = function() end }
	end
	return subscribe(address, name, function(event)
		if event.discriminator == "started" then return listener.on_started({ can_have_missed_events = event.can_have_missed_events }) end
		if event.discriminator == "interrupted" then return listener.on_interrupted(event.error_message) end
		local is_handled = pcall(function() listener.on_event(event_codec.read(event.value)) end)
		if not is_handled then listener.on_interrupted("This page can't read the computer's response. Reload the page.") end
	end)
end

-- In the page: calls a method of an object on the computer.
function M.call_remote_method(endpoint, address, name, side_effects, argument, value_codec, callback)
	--: is(endpoint, Endpoint)
	--: is(address, String)
	--: is(name, String)
	--: is(side_effects, SideEffects)
	--: is(argument, Optional(Json))
	--: is(value_codec, JsonCodec(T))
	--: is(callback, results.ResultCallback(T))
	--: returns(results.Operation)
	local argument_json = nil --: is(argument_json, Optional(String))
	if argument ~= nil then argument_json = json.serialize_surrogateescape(argument) end
	return endpoint.send_request({ address = address, method_name = name, side_effects = side_effects, argument_json = argument_json, types_hash = value_codec.types_hash }, function(decoded_result)
		if decoded_result.discriminator ~= "done" then return callback(decoded_result) end
		local result = results.failed("Unexpected response from the computer.") --: is(result, results.Result(T))
		pcall(function()
			result = results.success(value_codec.read(decoded_result.value))
		end)
		callback(result)
	end)
end

-- A page of a longer list. The path of the next page is that of the list followed by "+". The paths of the items don't contain the "+", so
-- they don't depend on the page.
function M.list_page(item_codec, endpoint)
	--: is(item_codec, JsonCodec(T))
	--: is(endpoint, Endpoint)
	--: returns(JsonCodec(results.ListPage(T)))
	local items_codec, data_losses_codec = M.list(item_codec, endpoint), M.list(M.data_loss, endpoint)
	return { write = function(value, path)
		local list_more, items = value.list_more, items_codec.write(value.items, path)
		local losses, more = nil, nil --: is(losses, Optional(Json)); is(more, Optional(String))
		if #value.data_losses > 0 then losses = data_losses_codec.write(value.data_losses, path) end
		if list_more then
			local entry = endpoint.register_object(path .. "+", "", { discriminator = "object", fields = {} }, { list_more = { side_effects = "reads", call = function(_, _, callback) return M.serve_call(list_more, M.list_page(item_codec, endpoint), path .. "+", callback) end } })
			more = entry.address
		end
		return create_json_object_without_null_fields({ { json_field_name = "items", json_field_value = items }, { json_field_name = "losses", json_field_value = losses }, { json_field_name = "more", json_field_value = more } })
	end, read = function(value)
		local f = json_validation.expect_fields(value)
		local items, data_losses, list_more = items_codec.read(f.items), {}, nil
		--: is(data_losses, List(results.DataLoss))
		if not json_validation.is_null_or_missing(f.losses) then data_losses = data_losses_codec.read(f.losses) end
		--: is(list_more, Optional(Function({ results.ResultCallback(results.ListPage(T)) }, { results.Operation })))
		if not json_validation.is_null_or_missing(f.more) then
			local address = json_validation.expect_text(f.more)
			list_more = function(callback) return M.call_remote_method(endpoint, address, "list_more", "reads", nil, M.list_page(item_codec, endpoint), callback) end
		end
		return { items = items, data_losses = data_losses, list_more = list_more }
	end, key_from_value = no_key, types_hash = item_codec.types_hash }
end

M.Endpoint = Endpoint
return M
