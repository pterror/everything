-- Where everything stands in a text of JSON, to change some of it while all other bytes stay: also the order of fields, spaces, and what nobody here knows.
--
--   json_places.read(text, pause) -> the Place of all of it, or nil and why. An empty text is an empty object, as some programs begin a file so. pause: nil, or called between values, as create_step_function has it
--     Place: from_byte to to_byte: the first and the last, counted from 1. value: as web.json has it
--       fields: the Place of the value of each field. items: of each item of a list. is_open: whether these two are known
--   json_places.outline(text, each, pause) -> the same for a large text: only the places of the fields of the outermost object are there, and those of the items in the lists that `each` has by name. The others aren't open
--     each[name](number, value): each item of that list. Its value isn't kept: 20,000 items with all their places would be 500 MB. That of the outermost object and of these lists isn't kept either
--   json_places.open(text, place) -> the same Place, with all in it
--   json_places.changes(text) -> Changes, all of them about places in that text, open or not:
--     set(object, name, value): also if there is no such field yet; nil: it goes. add(list, value): at its end. remove(list, number). put(place, text): this text instead of all that is there
--     text(pause) -> the new text
--   json_places.object_with(text, place, set, gone) -> the text of the object at this place with other fields, as set and text() would make it, or nil if there's no object. It opens nothing: only where the fields of the object itself are is looked at, which is what changing each of very many objects can afford
local json = require("web.json")

local M = {}

--: local Json = json.Json
--: Place = { from_byte = Number, to_byte = Number, value = Json, is_open = Boolean, fields = Map(String, Place), items = List(Place), names = List(String), name_places = List(Place) }
--: Splice = { from_byte = Number, to_byte = Number, text = String, order = Number }
--: Changes = { set = Function({ Place, String, Optional(Json) }, {}), add = Function({ Place, Json }, {}), remove = Function({ Place, Number }, {}), put = Function({ Place, String }, {}), text = Function({ Optional(Function({}, {})) }, { String }) }

local byte = string.byte

local DEEPEST = 64
local QUOTE, OPEN_OBJECT, OPEN_LIST = 34, 123, 91
local NOTHING = { discriminator = "null" } --: is(NOTHING, Json)
-- Of all that is neither an object nor a list. Nothing is ever put in.
local NO_FIELDS, NO_PLACES, NO_NAMES = {}, {}, {} --: is(NO_FIELDS, Map(String, Place)); is(NO_PLACES, List(Place)); is(NO_NAMES, List(String))

local INVALID = "it isn't valid JSON"

-- The Place of the value that begins at this byte. `own` is that value, so that it's known to be right.
local function placed(text, at, own, pause)
	--: is(text, String); is(at, Number); is(own, Json); is(pause, Optional(Function({}, {})))
	--: returns(Place)
	local function space()
		--: returns()
		at = text:match("^[ \t\r\n]*()", at) or at
	end
	local function take(own)
		--: is(own, Json)
		--: returns(Place)
		space()
		if pause then pause() end
		local is_object, is_list = false, false
		if type(own) == "table" then is_object, is_list = own.discriminator == "object", own.discriminator == "list" end
		-- Most values have nothing in them, and share the empty ones.
		local place = { from_byte = at, to_byte = at, value = own, is_open = true, fields = is_object and {} or NO_FIELDS, items = is_list and {} or NO_PLACES, names = is_object and {} or NO_NAMES, name_places = is_object and {} or NO_PLACES } --: is(place, Place)
		local first = text:sub(at, at)
		if first == '"' then
			at = at + 1
			while text:sub(at, at) ~= '"' do at = at + (text:sub(at, at) == "\\" and 2 or 1) end
			at = at + 1
		elseif is_object and type(own) == "table" and own.discriminator == "object" then
			at = at + 1
			space()
			while text:sub(at, at) ~= "}" do
				if text:sub(at, at) == "," then at = at + 1 space() end
				local name_place = take("")
				local name = json.parse(text:sub(name_place.from_byte, name_place.to_byte))
				space()
				at = at + 1
				if type(name) == "string" then
					local inner = own.fields[name]
					if inner == nil then inner = false end
					place.fields[name] = take(inner)
					place.names[#place.names + 1], place.name_places[#place.name_places + 1] = name, name_place
				end
				space()
			end
			at = at + 1
		elseif is_list and type(own) == "table" and own.discriminator == "list" then
			at = at + 1
			space()
			while text:sub(at, at) ~= "]" do
				if text:sub(at, at) == "," then at = at + 1 end
				local inner = own.items[#place.items + 1]
				if inner == nil then inner = false end
				place.items[#place.items + 1] = take(inner)
				space()
			end
			at = at + 1
		else at = text:match("^[^%s,%]}]+()", at) or at + 1 end
		place.to_byte = at - 1
		return place
	end
	return take(own)
end

function M.read(text, pause)
	--: is(text, String); is(pause, Optional(Function({}, {})))
	--: returns(Optional(Place), Optional(String))
	if not text:find("%S") then text = "{}" end
	local value = json.parse(text, DEEPEST, pause)
	if value == nil then return nil, INVALID end
	return placed(text, 1, value, pause), nil
end

function M.open(text, place)
	--: is(text, String); is(place, Place)
	--: returns(Place)
	if place.is_open then return place end
	local value = json.parse_at(text, place.from_byte, DEEPEST)
	if value == nil then error("another text", 0) end
	return placed(text, place.from_byte, value, nil)
end

local function closed(from_byte, to_byte, value)
	--: is(from_byte, Number); is(to_byte, Number); is(value, Json)
	--: returns(Place)
	return { from_byte = from_byte, to_byte = to_byte, value = value, is_open = false, fields = NO_FIELDS, items = NO_PLACES, names = NO_NAMES, name_places = NO_PLACES }
end

function M.outline(text, each, pause)
	--: is(text, String); is(each, Map(String, Function({ Number, Json }, {}))); is(pause, Optional(Function({}, {})))
	--: returns(Optional(Place), Optional(String))
	if not text:find("%S") then text = "{}" end
	local at = 1
	-- Whether this sign comes next; then it's behind that.
	local function comes(sign)
		--: is(sign, String)
		--: returns(Boolean)
		at = text:match("^[ \t\r\n]*()", at) or at
		if text:sub(at, at) ~= sign then return false end
		at = at + 1
		return true
	end
	local function value_here()
		--: returns(Optional(Json), Number)
		at = text:match("^[ \t\r\n]*()", at) or at
		if pause then pause() end
		local from_byte = at
		local value, after = json.parse_at(text, at, DEEPEST)
		at = after
		return value, from_byte
	end
	if not comes("{") then return nil, json.parse(text, DEEPEST, pause) ~= nil and "it isn't an object" or INVALID end
	local root = { from_byte = at - 1, to_byte = at, value = NOTHING, is_open = true, fields = {}, items = NO_PLACES, names = {}, name_places = {} } --: is(root, Place)
	local is_over = comes("}")
	while not is_over do
		local name, name_from = value_here()
		if type(name) ~= "string" or root.fields[name] then return nil, INVALID end
		local name_place = closed(name_from, at - 1, name)
		if not comes(":") then return nil, INVALID end
		local hear, place = each[name], nil --: is(place, Optional(Place))
		if hear and comes("[") then
			local own = { from_byte = at - 1, to_byte = at, value = NOTHING, is_open = true, fields = NO_FIELDS, items = {}, names = NO_NAMES, name_places = NO_PLACES } --: is(own, Place)
			local items = own.items
			local is_end = comes("]")
			while not is_end do
				local item, from_byte = value_here()
				if item == nil then return nil, INVALID end
				items[#items + 1] = closed(from_byte, at - 1, NOTHING)
				hear(#items, item)
				is_end = comes("]")
				if not is_end and not comes(",") then return nil, INVALID end
			end
			own.to_byte = at - 1
			place = own
		else
			local value, from_byte = value_here()
			if value == nil then return nil, INVALID end
			place = closed(from_byte, at - 1, value)
		end
		root.fields[name], root.names[#root.names + 1], root.name_places[#root.name_places + 1] = place, name, name_place
		is_over = comes("}")
		if not is_over and not comes(",") then return nil, INVALID end
	end
	root.to_byte = at - 1
	if text:find("[^ \t\r\n]", at) then return nil, INVALID end
	return root, nil
end

-- The first byte after the value that begins here, in a text that is known to be JSON. Nothing is made of the value: json.read_at takes about 300 bytes for each, which is half a gigabyte for the fields of 20,000 objects.
local function end_of(text, at)
	--: is(text, String); is(at, Number)
	--: returns(Number)
	local first, size = byte(text, at), #text
	if first == QUOTE then
		local stop = at + 1
		while stop <= size do
			stop = text:find('["\\]', stop) or size + 1
			if byte(text, stop) == QUOTE then return stop + 1 end
			stop = stop + 2
		end
		return size + 1
	elseif first ~= OPEN_OBJECT and first ~= OPEN_LIST then return text:match("^[^ \t\r\n,%]}]+()", at) or at + 1 end
	local depth, stop = 0, at
	while stop <= size do
		stop = text:find('["{}%[%]]', stop) or size + 1
		local mark = byte(text, stop)
		if mark == QUOTE then stop = end_of(text, stop) else
			depth, stop = depth + ((mark == OPEN_OBJECT or mark == OPEN_LIST) and 1 or -1), stop + 1
			if depth == 0 then return stop end
		end
	end
	return size + 1
end

-- Changes of the fields of an object. replaced_fields: also new ones.
--: ObjectChange = { replaced_fields = Map(String, Json), removed_field_names = Set(String) }
-- inner_changes: Of objects that are fields of this one, by the name of the field. Without such an object, its new fields become one.
function M.object_with(text, place, set, gone, inner_changes)
	--: is(text, String); is(place, Place); is(set, Map(String, Json)); is(gone, Set(String)); is(inner_changes, Optional(Map(String, ObjectChange)))
	--: returns(Optional(String))
	local at = place.from_byte
	local function comes(sign)
		--: is(sign, String)
		--: returns(Boolean)
		at = text:match("^[ \t\r\n]*()", at) or at
		if text:sub(at, at) ~= sign then return false end
		at = at + 1
		return true
	end
	local function between(from_byte, to_byte)
		--: is(from_byte, Number); is(to_byte, Number)
		--: returns(String)
		return (text:sub(from_byte, to_byte):gsub("[^ \t\r\n]", ""))
	end
	if not comes("{") then return nil end
	-- Of each field: where its name begins, where its value begins and ends.
	local names, starts, values, ends, has = {}, {}, {}, {}, {} --: is(names, List(String)); is(starts, List(Number)); is(values, List(Number)); is(ends, List(Number)); is(has, Set(String))
	local space = nil --: is(space, Optional(String))
	local is_over = comes("}")
	while not is_over do
		at = text:match("^[ \t\r\n]*()", at) or at
		local from_byte = at
		if byte(text, at) ~= QUOTE then return nil end
		local after = end_of(text, at)
		local name = text:sub(at + 1, after - 2)
		-- Few names have something in them that is written another way.
		if name:find("\\", 1, true) then name = json.parse(text:sub(at, after - 1)) end
		if type(name) ~= "string" then return nil end
		at = after
		if not comes(":") then return nil end
		at = text:match("^[ \t\r\n]*()", at) or at
		local behind = end_of(text, at)
		if behind > place.to_byte then return nil end
		space = space or between(after, at - 1)
		local count = #names + 1
		names[count], starts[count], values[count], ends[count], has[name], at = name, from_byte, at, behind - 1, true, behind
		is_over = comes("}")
		if not is_over and not comes(",") then return nil end
	end
	local out, copied = {}, place.from_byte --: is(out, List(String))
	local function put(from_byte, to_byte, new)
		--: is(from_byte, Number); is(to_byte, Number); is(new, String)
		--: returns()
		out[#out + 1], out[#out + 2], copied = text:sub(copied, from_byte - 1), new, math.max(copied, to_byte + 1)
	end
	local has_before = false
	for i, name in ipairs(names) do
		local value, from_byte, to_byte, before, after = set[name], starts[i] or 0, ends[i] or 0, ends[i - 1], starts[i + 1]
		local inner_change = inner_changes and inner_changes[name]
		if inner_change then
			local inner_text = M.object_with(text, closed(values[i] or 0, to_byte, NOTHING), inner_change.replaced_fields, inner_change.removed_field_names, nil)
			if not inner_text then return nil end
			has_before = true
			put(values[i] or 0, to_byte, inner_text)
		elseif value ~= nil then
			has_before = true
			put(values[i] or 0, to_byte, json.serialize(value))
		elseif not gone[name] then has_before = true
		-- It takes the comma before it along, or the one after it if nothing before it stays.
		elseif has_before and before then put(before + 1, to_byte, "")
		else put(from_byte, after and after - 1 or to_byte, "") end
	end
	local new, new_values = {}, {} --: is(new, List(String)); is(new_values, Map(String, Json))
	for name, value in pairs(set) do if not has[name] then new[#new + 1], new_values[name] = name, value end end
	for name, inner_change in pairs(inner_changes or {}) do
		if not has[name] then new[#new + 1], new_values[name] = name, { discriminator = "object", fields = inner_change.replaced_fields } end
	end
	table.sort(new)
	local first, second, last = starts[1], starts[2], ends[#ends]
	local gap = first and (second and between((ends[1] or 0) + 1, second - 1) or between(place.from_byte + 1, first - 1)) or ""
	for i, name in ipairs(new) do
		local value = new_values[name]
		if value ~= nil then put((last or place.from_byte) + 1, last or place.from_byte, ((has_before or i > 1) and "," .. gap or "") .. json.serialize(name) .. ":" .. (space or "") .. json.serialize(value)) end
	end
	out[#out + 1] = text:sub(copied, place.to_byte)
	return table.concat(out)
end

function M.changes(text)
	--: is(text, String)
	--: returns(Changes)
	if not text:find("%S") then text = "{}" end
	--: Pending = { place = Place, values = Map(String, Json), gone = Set(String), new = List(String), removed = Map(Number, Boolean), added = List(Json) }
	local all, by_place, puts = {}, {}, {} --: is(puts, List({ place = Place, text = String }))
	--: is(all, List(Pending)); is(by_place, Map(Number, Pending))
	local function of(place)
		--: is(place, Place)
		--: returns(Pending)
		local own = by_place[place.from_byte]
		if own then return own end
		local new = { place = M.open(text, place), values = {}, gone = {}, new = {}, removed = {}, added = {} } --: is(new, Pending)
		all[#all + 1], by_place[place.from_byte] = new, new
		return new
	end
	local function between(from_byte, to_byte)
		--: is(from_byte, Number); is(to_byte, Number)
		--: returns(String)
		return (text:sub(from_byte, to_byte):gsub("[^ \t\r\n]", ""))
	end

	return { set = function(object, name, value)
		local own = of(object)
		object = own.place
		if value == nil then own.gone[name], own.values[name] = true, nil return end
		if own.values[name] == nil and not object.fields[name] then own.new[#own.new + 1] = name end
		own.gone[name], own.values[name] = nil, value
	end, add = function(list, value)
		local own = of(list)
		own.added[#own.added + 1] = value
	end, remove = function(list, number) of(list).removed[number] = true end, put = function(place, new) puts[#puts + 1] = { place = place, text = new } end, text = function(pause)
		local splices = {}
		--: is(splices, List(Splice))
		local function put(from_byte, to_byte, new)
			--: is(from_byte, Number); is(to_byte, Number); is(new, String)
			--: returns()
			splices[#splices + 1] = { from_byte = from_byte, to_byte = to_byte, text = new, order = #splices }
		end
		-- starts, ends: of each part of a list or an object. Each that goes takes the comma before it, or the one after it if nothing before it stays.
		local function write(place, starts, ends, is_gone, new)
			--: is(place, Place); is(starts, List(Number)); is(ends, List(Number)); is(is_gone, Function({ Number }, { Boolean })); is(new, List(String))
			--: returns()
			local has_before = false
			for i, from_byte in ipairs(starts) do
				local to_byte, before, after = ends[i] or 0, ends[i - 1], starts[i + 1]
				if not is_gone(i) then has_before = true
				elseif has_before and before then put(before + 1, to_byte, "")
				else put(from_byte, after and after - 1 or to_byte, "") end
			end
			local count = #starts
			local first, last = starts[1], ends[count]
			local gap, second, one = "", starts[2], ends[1]
			if first and last then gap = second and one and between(one + 1, second - 1) or between(place.from_byte + 1, first - 1) end
			for i, value in ipairs(new) do put((last or place.from_byte) + 1, last or place.from_byte, ((has_before or i > 1) and "," .. gap or "") .. value) end
		end
		for _, one in ipairs(puts) do put(one.place.from_byte, one.place.to_byte, one.text) end
		for _, own in ipairs(all) do
			if pause then pause() end
			local place, starts, ends, new = own.place, {}, {}, {}
			--: is(starts, List(Number)); is(ends, List(Number)); is(new, List(String))
			if #place.items > 0 or #own.added > 0 then
				for i, one in ipairs(place.items) do starts[i], ends[i] = one.from_byte, one.to_byte end
				for i, one in ipairs(own.added) do new[i] = json.serialize(one) end
				write(place, starts, ends, function(number) return own.removed[number] or false end, new)
			else
				for i, name in ipairs(place.names) do
					local name_place, there, value = place.name_places[i], place.fields[name], own.values[name]
					if name_place and there then starts[i], ends[i] = name_place.from_byte, there.to_byte end
					if there and value ~= nil then put(there.from_byte, there.to_byte, json.serialize(value)) end
				end
				local colon = place.name_places[1] and place.fields[place.names[1] or ""]
				local after_name = place.name_places[1]
				local space = colon and after_name and between(after_name.to_byte + 1, colon.from_byte - 1) or ""
				for _, name in ipairs(own.new) do
					local value = own.values[name]
					if value ~= nil then new[#new + 1] = json.serialize(name) .. ":" .. space .. json.serialize(value) end
				end
				write(place, starts, ends, function(number) return own.gone[place.names[number] or ""] or false end, new)
			end
		end
		table.sort(splices, function(a, b) if a.from_byte ~= b.from_byte then return a.from_byte < b.from_byte end return a.order < b.order end)
		local out, at = {}, 1
		--: is(out, List(String))
		for _, one in ipairs(splices) do
			if pause then pause() end
			out[#out + 1] = text:sub(at, one.from_byte - 1) .. one.text
			at = math.max(at, one.to_byte + 1)
		end
		return table.concat(out) .. text:sub(at)
	end }
end

return M
