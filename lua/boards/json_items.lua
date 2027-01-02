-- Writes the items of a board into the list of a text of JSON that has them, so that only what is different changes.
--
--   json_items.write(text, root, name, wanted, dropped, pause) -> the new text, or nil and why. pause: as in boards.reader. root: the Place of all of it (boards.json_places), in which the places of the items don't have to be open. name: of the list in the outermost object; it's added if necessary
--     wanted: all items in their order. dropped: the numbers of those in the list that go. All others stay where they are
--     Wanted: number: which one in the list it is; nil: a new one. set: its fields that change; for a new one, all it has. gone: names of fields that go. inner_changes: as json_places.object_with has it; not for a new one
--   json_items.different(was, now) -> set, gone: what changes the fields `was` into `now`
local json = require("web.json")
local json_places = require("boards.json_places")

local M = {}

--: local Json = json.Json
--: Fields = Map(String, Json)
--: Wanted = { number = Optional(Number), set = Fields, gone = Set(String), inner_changes = Optional(Map(String, json_places.ObjectChange)) }

function M.different(was, now)
	--: is(was, Fields); is(now, Fields)
	--: returns(Fields, Set(String))
	local set, gone = {}, {} --: is(set, Fields); is(gone, Set(String))
	for name, value in pairs(now) do
		local before = was[name]
		if before == nil or before ~= value and json.serialize(before) ~= json.serialize(value) then set[name] = value end
	end
	for name in pairs(was) do if now[name] == nil then gone[name] = true end end
	return set, gone
end

function M.write(text, root, name, wanted, dropped, pause)
	--: is(pause, Optional(Function({}, {}))); is(text, String); is(root, json_places.Place); is(name, String); is(wanted, List(Wanted)); is(dropped, List(Number))
	--: returns(Optional(String), Optional(String))
	local changes, list, new, by_number, is_gone = json_places.changes(text), root.fields[name], {}, {}, {}
	--: is(new, List(Json)); is(by_number, Map(Number, Number)); is(is_gone, Set(Number))
	for _, number in ipairs(dropped) do
		is_gone[number] = true
		if list then changes.remove(list, number) end
	end
	-- Which of `wanted` will be where, before they are put in order.
	local now, added = {}, {} --: is(now, List(Number)); is(added, List(Number))
	for i, one in ipairs(wanted) do
		if pause then pause() end
		local place = list and one.number and list.items[one.number]
		if place and one.number then
			by_number[one.number] = i
			if next(one.set) == nil and next(one.gone) == nil and not one.inner_changes then continue end
			local new = json_places.object_with(text, place, one.set, one.gone, one.inner_changes)
			if not new then return nil, "another text" end
			changes.put(place, new)
		else
			local own = { discriminator = "object", fields = one.set } --: is(own, json.JsonTableValue)
			new[#new + 1], added[#added + 1] = own, i
		end
	end
	local count = 0
	for number = 1, list and #list.items or 0 do
		if is_gone[number] then continue end
		count = count + 1
		now[count] = by_number[number] or 0
	end
	for _, i in ipairs(added) do
		count = count + 1
		now[count] = i
	end
	if list then for _, one in ipairs(new) do changes.add(list, one) end
	elseif #new > 0 then
		local all = { discriminator = "list", items = new } --: is(all, json.JsonTableValue)
		changes.set(root, name, all)
	end
	local out = changes.text(pause)
	-- Those that are wanted take the places of each other.
	local order, last, is_ordered, places = {}, 0, true, {} --: is(order, Map(Number, Number)); is(places, List(Number))
	for number, i in ipairs(now) do
		if i > 0 then
			order[i], places[#places + 1] = number, number
			is_ordered, last = is_ordered and i > last, i
		end
	end
	if is_ordered then return out, nil end
	local again, why = json_places.outline(out, { [name] = function() end }, pause)
	list = again and again.fields[name]
	if not list then return nil, why end
	local moved = {} --: is(moved, Map(Number, Number))
	for i, number in ipairs(places) do moved[number] = order[i] end
	local parts, at = {}, 1 --: is(parts, List(String))
	for number, one in ipairs(list.items) do
		if pause then pause() end
		local from = list.items[moved[number] or number] or one
		parts[#parts + 1], at = out:sub(at, one.from_byte - 1) .. out:sub(from.from_byte, from.to_byte), one.to_byte + 1
	end
	return table.concat(parts) .. out:sub(at), nil
end

return M
