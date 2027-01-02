-- Shows one row of a list that isn't a folder (search.item_list) as its properties, label and value. They are converted to JSON, which the Way for data files displays, as
-- pdog.viewers.metadata does for images. Any kind of list is shown by this; what differs between kinds is in `of`.
--
--   row(of) -> a Way. of: id: of the Way. shows: the type of the rows. kind: the list's (pdog.list_sorting): a property that is a part of it has the part's label and is
--     written as in the part's column; the others come after those, under their own names. gone: what is said of a row that is no longer in the list, as the reason of an
--     error ("no longer running"). data: pdog.viewers.data's Way
--     leaves_out: properties that aren't shown, such as the one that is the window's name. parent: nil, or the property that holds the key of another row of the list:
--       it's shown under `label` as that row's name, and the action "open_parent" opens that row, called `opens`
--     list_row_icon_source: the picture of a row in its list: icon_property_name: the property that says which icon it has. read_row_icon(property value, max_size_px, told): told(the
--       picture), or told(nil). nil: such rows have no icons
--
-- The row's address is the list's with its key (pdog.viewers.list), without a hash, so it is the row as it is now. The window follows the list for as long as it's open:
-- a listing may measure only while it's followed, and the changes carry the whole row, so nothing is asked again. A row that is gone shows nothing and says so.
local arranging = require("pdog.list_sorting")
local json = require("web.json")
local percent = require("web.percent_encoding")
local pixel_images = require("draw.pixel_image")
local results = require("results")
local thing = require("pdog.resource")
local values = require("web.json_validation")
local way = require("pdog.viewer")
local words = require("pdog.display_text")

--: local Json = json.Json
--: Of = {
--:   id = String,
--:   shows = String,
--:   kind = arranging.Kind,
--:   gone = String,
--:   data = way.Viewer,
--:   leaves_out = List(String),
--:   parent = Optional(Parent),
--:   list_row_icon_source = Optional(ListRowIconSource),
--: }
--: Parent = {
--:   property = String,
--:   label = String,
--:   opens = String,
--: }
local ListRowIconSource = {} --: is_interface(ListRowIconSource)
ListRowIconSource.icon_property_name = {} --: is_interface_field(ListRowIconSource.icon_property_name, String)
function ListRowIconSource.read_row_icon(icon_property, max_icon_size_px, on_row_icon_read)
	--: is(icon_property, String); is(max_icon_size_px, Number); is(on_row_icon_read, Function({ Optional(pixel_images.PixelImage) }, {}))
	--: returns()
end

local EMPTY = "{}\n"
local TIME = "_unix_seconds"

-- The row's properties as the text of a JSON object, label to written value; nil: it isn't a row.
-- The text of one of a row's properties, or nil.
local function text_of(row, name)
	--: is(row, Json); is(name, String)
	--: returns(Optional(String))
	if type(row) ~= "table" or row.discriminator ~= "object" then return nil end
	for _, one in ipairs(values.is_list(row.fields.properties) and values.expect_items(row.fields.properties) or {}) do
		local own = type(one) == "table" and one.discriminator == "object" and one.fields or nil
		local text = own and own.name == name and own.text
		if type(text) == "string" then return text end
	end
	return nil
end

-- left_out: properties that get no line. last: a label and a text for one more line, or nil.
local function write(kind, written, row, left_out, last)
	--: is(kind, arranging.Kind); is(written, Optional(arranging.PropertyFormatter)); is(row, Json); is(left_out, Set(String)); is(last, Optional(List(String)))
	--: returns(Optional(String))
	if type(row) ~= "table" or row.discriminator ~= "object" then return nil end
	local named, names, is_time = {}, {}, {} --: is(named, Map(String, OneOf(String, Number))); is(names, List(String)); is(is_time, Set(String))
	for _, one in ipairs(values.is_list(row.fields.properties) and values.expect_items(row.fields.properties) or {}) do
		local own = type(one) == "table" and one.discriminator == "object" and one.fields or nil
		local called = own and own.name
		if not own or type(called) ~= "string" or left_out[called] then continue end
		local text, number, time, is_so = own.text, own.number, own.unix_seconds, own.is_true
		if own.discriminator == "text" and type(text) == "string" then named[called] = text
		elseif own.discriminator == "number" and type(number) == "number" then named[called] = number
		elseif own.discriminator == "time" and type(time) == "number" then named[called], is_time[called] = time, true
		elseif own.discriminator == "yes or no" and type(is_so) == "boolean" then named[called] = is_so and "Yes" or "No"
		else continue end
		names[#names + 1] = called
	end
	local lines, has = {}, {} --: is(lines, List(String)); is(has, Set(String))
	-- name: as pdog.display_text reads it, with the unit at its end.
	local function add(label, name, value)
		--: is(label, String); is(name, String); is(value, OneOf(String, Number))
		--: returns()
		if has[label] then label = name end
		has[label] = true
		lines[#lines + 1] = "\t" .. json.serialize_text(label) .. ": " .. json.serialize_text(written and written(name, value) or tostring(value))
	end
	for _, part in ipairs(kind.parts) do
		local value = named[part.id]
		if value == nil then continue end
		add(part.label, part.name, value)
		named[part.id] = nil
	end
	for _, name in ipairs(names) do
		local value = named[name]
		if value ~= nil then add(words.label(name), is_time[name] and name:sub(-#TIME) ~= TIME and name .. TIME or name, value) end
	end
	local label, text = last and last[1], last and last[2]
	if label and text then lines[#lines + 1] = "\t" .. json.serialize_text(label) .. ": " .. json.serialize_text(text) end
	if #lines == 0 then return EMPTY end
	return "{\n" .. table.concat(lines, ",\n") .. "\n}\n"
end

return function(of)
	--: is(of, Of)
	local left_out, parent = {}, of.parent --: is(left_out, Set(String))
	for _, name in ipairs(of.leaves_out) do left_out[name] = true end
	if parent then left_out[parent.property] = true end
	local function open(around, told)
		--: is(around, way.ViewerContext); is(told, Function({ Optional(way.View) }, {}))
		--: returns()
		local reach, at = around.resource_client, around.get_address()
		local list_at, key = thing.split_entry_address(at)
		if not list_at or not key then return told(nil) end
		-- text: what the window shows, or is to show next. read: what it was last given.
		local text, read, is_gone, is_closed = EMPTY, EMPTY, false, false --: is(text, String); is(read, String)
		local shown = nil --: is(shown, Optional(way.View))
		local function show()
			--: returns()
			local view = shown
			if view and text ~= read then view.check_for_changes() end
		end
		-- Whether it's a row. What can be done with it is another thing from time to time (a paused program can't be paused), so the window's thing gets the row's functions.
		-- The row that the parent's property names, once it was found: its key, and itself as a thing. now: the row that is shown.
		local parent_key, parent_thing, now = nil, nil, nil --: is(parent_key, Optional(String)); is(parent_thing, Optional(thing.Resource)); is(now, Optional(Json))
		local take = function(_) return false end --: is(take, Function({ Json }, { Boolean }))
		local function find_parent(row)
			--: is(row, Json)
			--: returns()
			local named = parent and text_of(row, parent.property)
			if named == parent_key then return end
			parent_key, parent_thing = named, nil
			if not named or named == "" then return end
			-- Without a hash, as the list's rows are (pdog.viewers.list): the row as it is when it's opened.
			local parent_at = list_at .. "/list/" .. percent.encode_resource_address_part(named)
			reach.find_resource(parent_at, function(found)
				if is_closed or parent_key ~= named or found.discriminator ~= "done" then return end
				local one = thing.read(around.types, of.shows, found.value.value)
				if not one then return end
				one.address, one.versioned_address = parent_at, parent_at
				parent_thing = one
				local shown_row = now
				if shown_row ~= nil and take(shown_row) then show() end
			end)
		end
		take = function(row)
			--: is(row, Json)
			--: returns(Boolean)
			find_parent(row)
			local by = parent_thing
			local new = write(of.kind, around.written, row, left_out, parent and by and { parent.label, by.name } or nil)
			now = row
			if not new or type(row) ~= "table" or row.discriminator ~= "object" then return false end
			local can = {} --: is(can, Set(String))
			for _, one in ipairs(values.is_list(row.fields.can) and values.expect_items(row.fields.can) or {}) do if type(one) == "string" then can[one] = true end end
			text, is_gone, around.resource.can = new, false, can
			return true
		end
		local function miss()
			--: returns()
			local none = {} --: is(none, Set(String))
			text, is_gone, around.resource.can = EMPTY, true, none
		end
		-- The row as the list has it now.
		local function look(done)
			--: is(done, Function({}, {}))
			--: returns()
			reach.find_resource(at, function(found)
				if is_closed then return end
				local row = found.discriminator == "done" and found.value.value or nil
				if row == nil or not take(row) then miss() end
				done()
			end)
		end
		local following = reach.follow(list_at, "subscribe_to_changes", function(event)
			if is_closed then return end
			if event.discriminator == "started" then
				if event.can_have_missed_events and shown then look(show) end
				return
			end
			if event.discriminator ~= "heard" then return end
			local changes = json.parse_surrogateescape(event.value)
			if type(changes) ~= "table" or changes.discriminator ~= "object" then return end
			for _, row in ipairs(values.is_list(changes.fields.changed_rows) and values.expect_items(changes.fields.changed_rows) or {}) do
				local fields = type(row) == "table" and row.discriminator == "object" and row.fields or nil
				if fields and fields.key == key then take(row) end
			end
			for _, one in ipairs(values.is_list(changes.fields.removed_keys) and values.expect_items(changes.fields.removed_keys) or {}) do
				if one == key then miss() end
			end
			show()
		end)
		look(function()
			if is_gone then
				following.cancel()
				around.refuse("Can't open “" .. around.resource.name .. "”: " .. of.gone .. ".")
				return told(nil)
			end
			local function hear_text(hear)
				--: is(hear, results.ResultCallback(String))
				--: returns()
				read = text
				hear(results.success(text))
			end
			local saved = around.saved_state --: is(saved, Optional(json.Json))
			if saved == nil then saved = { discriminator = "object", fields = { as = "tree" } } end
			local function part_of(one)
				--: is(one, thing.Resource)
				--: returns(thing.Resource)
				return { address = one.address, versioned_address = one.versioned_address, type_name = one.type_name, name = one.name .. ".json", value = {}, can = {} }
			end
			local derived = { is_draft = false, is_derived = true, timers = around.timers, tried_background = around.tried_background, click = around.click, drag_of = around.drag_of, refuse = around.refuse, clock = around.clock, opens = around.opens, link_to = around.link_to, frame = around.frame, applied = nil, resource = part_of(around.resource), viewed_part = part_of(around.viewed_part), saved_state = saved, resource_client = around.resource_client, types = around.types, person = around.person, kept = around.kept, now_ms = around.now_ms,
				log = around.log, show_message = around.show_message, begins = function(hear) hear(results.success(text:sub(1, way.BEGINS))) end, read = hear_text, read_again = hear_text,
				replace = function(_, hear) hear(results.failed("Properties can't be edited.")) end, note = around.note, label = around.label, key = around.key, sign = around.sign, get_address = around.get_address, follow = around.follow, add = around.add, put_in_trash = around.put_in_trash, get_theme = around.get_theme, small = around.small, small_again = around.small_again,
				did = around.did, on_state_changed = around.on_state_changed, copy = around.copy, copied = around.copied, edited = around.edited, run = around.run } --: is(derived, way.ViewerContext)
			of.data.open(derived, function(view)
				if not view then
					following.cancel()
					return told(nil)
				end
				local close, reload, actions, label = view.close, view.reload, view.actions, view.label
				if parent then
					view.actions = function()
						local all, by = actions(), parent_thing
						if by then all[#all + 1] = { id = "open_parent", required_parameters = {}, run = function(_, context)
							around.run("open", { by })
							context.finish()
						end } end
						return all
					end
					view.label = function(id) return id == "open_parent" and parent.opens or label and label(id) or nil end
				end
				local said = of.gone:sub(1, 1):upper() .. of.gone:sub(2)
				view.get_status_message = function() return is_gone and said or nil end
				view.reload = function(done)
					look(function()
						if reload then reload(done) else done(nil) end
					end)
				end
				view.close = function(done)
					is_closed = true
					following.cancel()
					close(done)
				end
				shown = view
				told(view)
				show()
			end)
		end)
	end
	local list_row_icon_source = of.list_row_icon_source
	local function find_icon_property(row)
		--: is(row, thing.Resource)
		--: returns(String)
		local properties = row.value.properties
		for _, one in ipairs(properties ~= nil and values.is_list(properties) and values.expect_items(properties) or {}) do
			local own = type(one) == "table" and one.discriminator == "object" and one.fields or nil
			local text = own and list_row_icon_source and own.name == list_row_icon_source.icon_property_name and own.text
			if type(text) == "string" then return text end
		end
		return ""
	end
	local own = { id = of.id, supported_type_name = of.shows, open = open, create_thumbnail = list_row_icon_source and function(_, _, max_size_px, told, request)
		local icon_property = find_icon_property(request.viewed_part)
		if icon_property == "" then return told(nil) end
		list_row_icon_source.read_row_icon(icon_property, max_size_px, function(image)
			told(image and { count = nil, table = nil, create_renderer = nil, picture = image, text = nil, is_shaped = true, way = nil } or nil)
		end)
	end or nil, get_thumbnail_source_key = list_row_icon_source and find_icon_property or nil } --: is(own, way.Viewer)
	return own
end
