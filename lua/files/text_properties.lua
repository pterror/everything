-- Converts properties to the form that most storage shares with other programs: a name with a text. A tag is stored under its own name with
-- an empty text.
local property = require("search.property")

local M = {}

local TAG_PROPERTY_NAME = property.names.tag

-- text: "" for a tag.
--: StoredProperty = { name = String, text = String }
-- Set these first, and then remove the others.
--: StoredPropertyChange = { properties_to_set = List(StoredProperty), names_to_remove = List(String) }

function M.property_from_stored_property(stored_property)
	--: is(stored_property, StoredProperty)
	--: returns(property.Property)
	if stored_property.text == "" then return property.create_tag_property(stored_property.name) end
	return { discriminator = "text", name = stored_property.name, text = stored_property.text }
end

-- Returns nil and an error message if the property can't be stored: numbers, times, booleans and empty texts. An empty text would be read
-- as a tag.
function M.stored_property_from_property(property_to_store)
	--: is(property_to_store, property.Property)
	--: returns(Optional(StoredProperty), Optional(String))
	if property_to_store.discriminator ~= "text" then return nil, property_to_store.name .. " is a " .. property_to_store.discriminator .. ", but files there can only have text properties" end
	if property_to_store.text == "" then return nil, "empty properties can't be saved there" end
	if property_to_store.name == TAG_PROPERTY_NAME then return { name = property_to_store.text, text = "" } end
	return { name = property_to_store.name, text = property_to_store.text }
end

M.is_same_property = property.is_same_property

-- "set" replaces all properties with this name, "add another" keeps them, and "remove" removes exactly this one.
--: PropertyChangeKind = OneOf("set", "add another", "remove")
-- For storage that has each name only once. Returns nil and an error message if the change isn't possible there.
function M.plan_property_change(stored_properties, change_kind, property_to_store)
	--: is(stored_properties, List(StoredProperty))
	--: is(change_kind, PropertyChangeKind)
	--: is(property_to_store, property.Property)
	--: returns(Optional(StoredPropertyChange), Optional(String))
	local new_stored_property, error_message = M.stored_property_from_property(property_to_store)
	local properties_to_set, names_to_remove = {}, {}
	--: is(properties_to_set, List(StoredProperty)); is(names_to_remove, List(String))
	if change_kind == "remove" then
		for _, stored_property in ipairs(stored_properties) do if M.is_same_property(M.property_from_stored_property(stored_property), property_to_store) then names_to_remove[#names_to_remove + 1] = stored_property.name end end
		return { properties_to_set = properties_to_set, names_to_remove = names_to_remove }, nil
	end
	if not new_stored_property then return nil, error_message end
	properties_to_set[1] = new_stored_property
	for _, stored_property in ipairs(stored_properties) do
		local existing_property = M.property_from_stored_property(stored_property)
		if M.is_same_property(existing_property, property_to_store) then properties_to_set = {}
		elseif stored_property.name == new_stored_property.name and (existing_property.name ~= property_to_store.name or change_kind ~= "set") then return nil, "files there can only have one property called " .. stored_property.name
		elseif change_kind == "set" and existing_property.name == property_to_store.name and stored_property.name ~= new_stored_property.name then names_to_remove[#names_to_remove + 1] = stored_property.name end
	end
	return { properties_to_set = properties_to_set, names_to_remove = names_to_remove }, nil
end

return M
