-- The properties (search.property) of an item that the user can set, change and remove, with any name and value. The implementation decides
-- where they are stored: with the item, such as in the extended attributes of a file, or separately, as in
-- search.stored_editable_properties.
local property = require("search.property")
local results = require("results")

local M = {}

--: local Operation = results.Operation
--: local NoValue = results.NoValue
--: local ListProperties = results.ReadOnly(Function({ results.ResultCallback(List(property.Property)) }, { Operation }))
--: ChangeProperty = Function({ property.Property, results.ResultCallback(NoValue) }, { Operation })
-- set(property, callback): Replaces all properties with this name.
-- add_another_property(property, callback): Keeps the others with this name. Succeeds if the property already exists, and fails if the storage only
--   allows one property for each name.
-- remove(property, callback): Removes exactly this property. Succeeds if it doesn't exist.
-- All three fail without changing anything if the property can't be stored.
local EditableProperties = {} --: is_interface(EditableProperties)
EditableProperties.list_properties = {} --: is_interface_field(EditableProperties.list_properties, ListProperties)
EditableProperties.set_property = {} --: is_interface_field(EditableProperties.set_property, ChangeProperty)
EditableProperties.add_another_property = {} --: is_interface_field(EditableProperties.add_another_property, ChangeProperty)
EditableProperties.remove_property = {} --: is_interface_field(EditableProperties.remove_property, ChangeProperty)

M.is_same_property = property.is_same_property

-- Returns the EditableProperties of an item whose own storage can't hold everything. `fallback` stores what `primary` rejects with
-- "failed", which promises that nothing was changed. Other errors of `primary` are passed on, because the property could otherwise end up in
-- both. Lists the properties of both without duplicates; if `primary` can't list any ("failed"), those of `fallback`.
-- set_property can fail after the new value was stored, if an old one can't be removed from `fallback`. Repeating it is safe.
function M.combine_with_fallback(primary, fallback)
	--: is(primary, EditableProperties); is(fallback, EditableProperties)
	--: returns(EditableProperties)
	local function list(callback)
		--: is(callback, results.ResultCallback(List(property.Property)))
		local operation = { cancel = function() end } --: is(operation, Operation)
		operation = primary.list_properties(function(primary_result)
			if primary_result.discriminator ~= "done" and primary_result.discriminator ~= "failed" then return callback(primary_result) end
			operation = fallback.list_properties(function(fallback_result)
				if fallback_result.discriminator ~= "done" then return callback(fallback_result) end
				local properties = {} --: is(properties, List(property.Property))
				for _, primary_property in ipairs(primary_result.discriminator == "done" and primary_result.value or {}) do properties[#properties + 1] = primary_property end
				for _, fallback_property in ipairs(fallback_result.value) do
					local is_present = false
					for _, present_property in ipairs(properties) do is_present = is_present or property.is_same_property(fallback_property, present_property) end
					if not is_present then properties[#properties + 1] = fallback_property end
				end
				callback(results.success(properties))
			end)
		end)
		return { cancel = function() operation.cancel() end }
	end
	--: is(list, ListProperties)
	-- Once `primary` has stored the new value, removes the properties with this name from `fallback`, so that only the new value remains.
	local function set(this_property, callback)
		--: is(this_property, property.Property); is(callback, results.ResultCallback(NoValue))
		local operation = { cancel = function() end } --: is(operation, Operation)
		operation = primary.set_property(this_property, function(result)
			if result.discriminator == "failed" then
				operation = fallback.set_property(this_property, callback)
				return
			end
			if result.discriminator ~= "done" then return callback(result) end
			operation = fallback.list_properties(function(list_result)
				if list_result.discriminator ~= "done" then return callback(list_result) end
				local obsolete_properties = {} --: is(obsolete_properties, List(property.Property))
				for _, fallback_property in ipairs(list_result.value) do if fallback_property.name == this_property.name then obsolete_properties[#obsolete_properties + 1] = fallback_property end end
				local function remove_next(index)
					--: is(index, Number)
					--: returns()
					local obsolete_property = obsolete_properties[index]
					if not obsolete_property then return callback(results.success_without_value) end
					operation = fallback.remove_property(obsolete_property, function(remove_result)
						if remove_result.discriminator ~= "done" then return callback(remove_result) end
						remove_next(index + 1)
					end)
				end
				remove_next(1)
			end)
		end)
		return { cancel = function() operation.cancel() end }
	end
	--: is(set, ChangeProperty)
	local function add_another(this_property, callback)
		--: is(this_property, property.Property); is(callback, results.ResultCallback(NoValue))
		local operation = { cancel = function() end } --: is(operation, Operation)
		operation = primary.add_another_property(this_property, function(result)
			if result.discriminator ~= "failed" then return callback(result) end
			operation = fallback.add_another_property(this_property, callback)
		end)
		return { cancel = function() operation.cancel() end }
	end
	--: is(add_another, ChangeProperty)
	local function remove(this_property, callback)
		--: is(this_property, property.Property); is(callback, results.ResultCallback(NoValue))
		local operation = { cancel = function() end } --: is(operation, Operation)
		operation = fallback.remove_property(this_property, function(result)
			if result.discriminator ~= "done" then return callback(result) end
			-- Only removes a property that `primary` has: a read-only item would fail for a property that it never had.
			operation = primary.list_properties(function(list_result)
				if list_result.discriminator ~= "done" and list_result.discriminator ~= "failed" then return callback(list_result) end
				local is_present = false
				for _, primary_property in ipairs(list_result.discriminator == "done" and list_result.value or {}) do is_present = is_present or property.is_same_property(primary_property, this_property) end
				if not is_present then return callback(results.success_without_value) end
				operation = primary.remove_property(this_property, callback)
			end)
		end)
		return { cancel = function() operation.cancel() end }
	end
	--: is(remove, ChangeProperty)
	local combined = { list_properties = list, set_property = set, add_another_property = add_another, remove_property = remove } --: is(combined, EditableProperties)
	return combined
end

M.EditableProperties = EditableProperties
return M
