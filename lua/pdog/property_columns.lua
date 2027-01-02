-- The properties that people set (search.editable_properties), as parts of a list (pdog.list_sorting): columns, lines below the names of tiles, what the list is sorted by, and
-- what its filter compares. A part for each name that the app knows of: those with a declared kind (search.property_type) and those that were set lately. What a thing
-- has is read when somebody looks at such a part of it, or sorts or filters by it, a few things at a time.
--
--   set_parts.id(name) -> the id of the part for this name: "set_" and the name, without blanks. set_parts.name(id) -> the name, or nil if it isn't such a part
--   set_parts.more({ names, kind_of, of, follow, key_of, suggest }) -> the arranging.More of all this, for a Way that lists things. names(), kind_of(name), of(thing), follow(hear),
--     key_of(at): as pdog.set_properties has them; suggest: what its suggest(false, nil) gives, for the filter's text; nil: nothing is offered there. A name that comes while a list is open is a part of it from then on
--     A word of the filter that is the name of such a part, a colon and a value is compared as the search compares it (pdog.search_query): rating:>3, tag:blue, due:
--     and for:"the harbor project"
--   The parts of it:
--   set_parts.kind(base, names) -> the arranging.Kind that has these parts besides its own
--   set_parts.new({ of, came, at_once }) -> Read. of(key) -> the Settable of the thing with this key of the list, or nil. came(key): what it has is known now, later
--     at_once: so many are read at the same time
--     Read: known(key) -> its properties; nil: not read yet. want(key, is_first): reads it unless it's known or on its way. is_first: before those that wait
--       again(keys): these may have others now; nil: all. They stay known as they were until they're read. again_if(is_meant): those of the known ones for whose
--       key it says so. stop(): what waits isn't read
--   set_parts.supply(inner, read, kind, kind_of, pieces, suggest) -> the arranging.Supply that also has the parts of a `kind` made here. pieces: its `pieces`. suggest: its `suggest`
local arranging = require("pdog.list_sorting")
local percent = require("web.percent_encoding")
local property = require("search.property")
local property_kind = require("search.property_type")
local settable = require("search.editable_properties")
local thing = require("pdog.resource")
local typed_names = require("pdog.query_tokens")

local M = {}

--: local KindOf = Function({ String }, { Optional(property_kind.PropertyType) })
--: local Pieces = Function({ String }, { List(arranging.TypedPiece) })
--: MoreOptions = {
--:   names = Function({}, { List(String) }),
--:   kind_of = KindOf,
--:   of = Function({ thing.Resource }, { settable.EditableProperties }),
--:   follow = Function({ Function({ Optional(List(String)) }, {}) }, { Function({}, {}) }),
--:   key_of = Function({ String }, { String }),
--:   suggest = Optional(Function({ String, Number }, { List(arranging.Suggestion) })),
--: }
--: is_data_type(MoreOptions)

--: Options = {
--:   of = Function({ String }, { Optional(settable.EditableProperties) }),
--:   came = Function({ String }, {}),
--:   at_once = Number,
--: }
--: Read = {
--:   known = Function({ String }, { Optional(List(property.Property)) }),
--:   want = Function({ String, Boolean }, {}),
--:   again = Function({ Optional(List(String)) }, {}),
--:   again_if = Function({ Function({ String }, { Boolean }) }, {}),
--:   stop = Function({}, {}),
--: }

local PREFIX = "set_"
-- Of a column, in heights of the text.
local WIDE = 8

function M.id(name)
	--: is(name, String)
	--: returns(String)
	-- Ids are kept with blanks between them, and are part of the ids of actions.
	return PREFIX .. (name:gsub("[^%w_.%-\128-\255]", function(c) return ("%%%02X"):format(c:byte() or 0) end))
end

function M.name(id)
	--: is(id, String)
	--: returns(Optional(String))
	if id:sub(1, #PREFIX) ~= PREFIX then return nil end
	return percent.decode(id:sub(#PREFIX + 1))
end

local function part_of(name, kind_of)
	--: is(name, String); is(kind_of, KindOf)
	--: returns(arranging.Part)
	local kind = kind_of(name)
	local part = { id = M.id(name), name = name, label = name, wide = WIDE, begins_down = kind ~= nil and (kind.discriminator == "number" or kind.discriminator == "date"), set = true } --: is(part, arranging.Part)
	return part
end

function M.list_type_with_properties(base, names, kind_of)
	--: is(base, arranging.Kind); is(names, List(String)); is(kind_of, KindOf)
	--: returns(arranging.Kind)
	local parts = {} --: is(parts, List(arranging.Part))
	for i, one in ipairs(base.parts) do parts[i] = one end
	for _, name in ipairs(names) do parts[#parts + 1] = part_of(name, kind_of) end
	local own = { id = base.id, label = base.label, parts = parts, groups = base.groups, sort = base.sort, layout = base.layout, has_folders = base.has_folders, can_items_have_thumbnails = base.can_items_have_thumbnails, words_in = base.words_in, squares_by = base.squares_by } --: is(own, arranging.Kind)
	return own
end

function M.new(o)
	--: is(o, Options)
	--: returns(Read)
	local known, waiting, is_asked, running = {}, {}, {}, 0 --: is(known, Map(String, List(property.Property))); is(waiting, List(String)); is(is_asked, Set(String))
	local go_on
	local function read(key)
		--: is(key, String)
		--: returns()
		local on = o.of(key)
		if not on then
			known[key], is_asked[key] = {}, nil
			return o.came(key)
		end
		running = running + 1
		on.list_properties(function(listed)
			running = running - 1
			known[key], is_asked[key] = listed.discriminator == "done" and listed.value or {}, nil
			o.came(key)
			go_on()
		end)
	end
	function go_on()
		while running < o.at_once do
			local key = table.remove(waiting)
			if not key then return end
			read(key)
		end
	end
	local function want(key, is_first)
		--: is(key, String); is(is_first, Boolean)
		--: returns()
		if is_asked[key] then return end
		is_asked[key] = true
		-- The last one is read next.
		if is_first then waiting[#waiting + 1] = key else table.insert(waiting, 1, key) end
		go_on()
	end
	local own = { known = function(key) return known[key] end, want = function(key, is_first)
		if not known[key] then want(key, is_first) end
	end, again = function(keys)
		local all = keys
		if not all then
			all = {}
			for key in pairs(known) do all[#all + 1] = key end
		end
		for _, key in ipairs(all) do if known[key] then want(key, false) end end
	end, again_if = function(is_meant)
		local all = {} --: is(all, List(String))
		for key in pairs(known) do if is_meant(key) then all[#all + 1] = key end end
		for _, key in ipairs(all) do want(key, false) end
	end, stop = function()
		for _, key in ipairs(waiting) do is_asked[key] = nil end
		waiting = {}
	end } --: is(own, Read)
	return own
end

function M.supply(inner, read, kind, kind_of, pieces, suggest)
	--: is(inner, arranging.Supply); is(read, Read); is(kind, arranging.Kind); is(kind_of, KindOf); is(pieces, Pieces); is(suggest, Optional(Function({ String, Number }, { List(arranging.Suggestion) })))
	--: returns(arranging.Supply)
	-- The kind gets parts while the list is open, and a name another declared kind.
	local names, count = {}, 0 --: is(names, Map(String, String))
	local function name_of(part)
		--: is(part, String)
		--: returns(Optional(String))
		if count ~= #kind.parts then
			names, count = {}, #kind.parts
			for _, one in ipairs(kind.parts) do if one.set then names[one.id] = one.name end end
		end
		return names[part]
	end
	local function of(key, part)
		--: is(key, String); is(part, String)
		--: returns(Optional(List(property.Property)))
		local name, all, out = name_of(part), read.known(key), {} --: is(out, List(property.Property))
		if not name or not all then return nil end
		for _, one in ipairs(all) do if one.name == name then out[#out + 1] = one end end
		return #out > 0 and out or nil
	end
	local inner_want = inner.want
	local own = { keys = inner.keys, mark = function(key)
		local mark = inner.mark(key)
		-- Another mark for other properties, so that it's filed again.
		local all, said = read.known(key), {} --: is(said, List(String))
		for i, one in ipairs(all or {}) do said[i] = one.name .. "=" .. property_kind.stored_text_from_property(one) end
		return mark and all and mark .. "\0" .. table.concat(said, "\0") or mark
	end, name = inner.name, is_folder = inner.is_folder, value = function(key, part)
		if not name_of(part) then return inner.value(key, part) end
		local all, said = of(key, part), {} --: is(said, List(String))
		for i, one in ipairs(all or {}) do said[i] = property_kind.display_text_from_property(one) end
		return all and table.concat(said, ", ") or nil
	end, sorts = function(key, part)
		local name = name_of(part)
		if not name then return inner.sorts(key, part) end
		-- One part is sorted by numbers or by texts, as the two can't be compared: a value that isn't of the declared kind comes last.
		local all, declared = of(key, part), kind_of(name)
		local by = all and property_kind.get_sort_key(all)
		if declared and not declared.is_list and (declared.discriminator == "number" or declared.discriminator == "date" or declared.discriminator == "yes or no") then return type(by) == "number" and by or nil end
		return by ~= nil and tostring(by) or nil
	end, said = inner.said, properties = function(key)
		local out = {} --: is(out, List(property.Property))
		for _, one in ipairs(inner.properties(key)) do out[#out + 1] = one end
		for _, one in ipairs(read.known(key) or {}) do out[#out + 1] = one end
		return out
	end, text = function(key, part, count)
		if name_of(part) then return nil end
		return inner.text(key, part, count)
	end, want = function(key, part)
		if name_of(part) then return read.want(key, true) end
		if inner_want then inner_want(key, part) end
	end, there = inner.there, reading = inner.reading, is_read = inner.is_read, is_least = inner.is_least, pieces = pieces, suggest = suggest } --: is(own, arranging.Supply)
	return own
end

function M.create_property_columns_provider(o)
	--: is(o, MoreOptions)
	--: returns(arranging.More)
	local more = { kind = function(base) return M.list_type_with_properties(base, o.names(), o.kind_of) end, label = function(id)
		local part = id:match("^sort_by_(.*)$") or id:match("^show_(.*)$")
		local name = part and M.name(part)
		if not name then return nil end
		return (id:find("^show_") and "Show or hide " or "Sort by ") .. name
	end, open = function(kind, thing_of, came)
		local function is_name(name)
			--: is(name, String)
			--: returns(Boolean)
			for _, part in ipairs(kind.parts) do if part.set and part.name == name then return true end end
			return false
		end
		local read = M.new({ of = function(key)
			local one = thing_of(key)
			return one and o.of(one) or nil
		end, came = came, at_once = 4 })
		-- A name that is set or declared while the list is open is a part from then on.
		local stop = o.follow(function(keys)
			for _, name in ipairs(o.names()) do if not is_name(name) then kind.parts[#kind.parts + 1] = part_of(name, o.kind_of) end end
			if not keys then return read.again(nil) end
			-- Only what changed is read again: of the things that this list has read, those with one of these keys.
			local is_meant = {} --: is(is_meant, Set(String))
			for _, key in ipairs(keys) do is_meant[key] = true end
			read.again_if(function(key)
				local one = thing_of(key)
				return one ~= nil and is_meant[o.key_of(one.address)] == true
			end)
		end)
		local function typed(word)
			--: is(word, String)
			--: returns(Optional(List(property.Condition)))
			local name, value = word:match("^([^:]+):(.*)$")
			if not name or not value or not is_name(name) then return nil end
			local declared = o.kind_of(name)
			local own = declared and value ~= "" and property_kind.conditions_from_search_value(declared, name, value) or nil
			if own then return own end
			local plain = { value == "" and { discriminator = "has", name = name } or { discriminator = "text has", name = name, text = value } } --: is(plain, List(property.Condition))
			return plain
		end
		-- The text is read as the search reads one (pdog.query_tokens), so a name, its colon and its value are one piece, also where quotation marks keep the
		-- words of the value together. Outside of a condition they keep nothing together.
		local function pieces(text)
			--: is(text, String)
			local out = {} --: is(out, List(arranging.TypedPiece))
			for _, piece in ipairs(typed_names.tokenize(text)) do
				local name, whole = piece.typed, text:sub(piece.from, piece.to - 1)
				local own = typed(name and name .. ":" .. piece.value or whole)
				if own then out[#out + 1] = { from = piece.from, to = piece.to, colon = piece.from + (whole:find(":", 1, true) or 0), conditions = own, word = whole }
				else
					for from, word, to in whole:gmatch("()(%S+)()") do
						if type(from) == "number" and type(word) == "string" and type(to) == "number" then out[#out + 1] = { from = piece.from + from - 1, to = piece.from + to - 1, colon = nil, conditions = nil, word = word } end
					end
				end
			end
			return out
		end
		--: is(pieces, Pieces)
		local opened = { supply = function(inner) return M.supply(inner, read, kind, o.kind_of, pieces, o.suggest) end, again = read.again, close = function()
			stop()
			read.stop()
		end } --: is(opened, arranging.Opened)
		return opened
	end } --: is(more, arranging.More)
	return more
end

return M
