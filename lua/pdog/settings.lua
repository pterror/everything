-- The person's settings in one file, such as settings.toml, which nothing else reads or writes. pdog.layered_settings puts several of them together. docs/settings.md says what is in it. It's read again whenever it changes. Changes made in the program apply immediately. They're written after a pause
-- (SAVE_MS), or when the window with the settings is saved or closed. Only the affected lines are edited.
--
--   settings.new({ file_name, description, read, write, problem, told, now_ms, wake }) -> Settings
--     file_name: for messages; nil: settings.toml. description: what can be in it, for the window that shows it
--     read() -> the file's bytes, or nil. write(bytes, done): done(ok, why); from then on, read() gives these bytes, unless it failed. Before: not
--     problem() -> why the file can't be written, or nil. told(why): the file can't be read, so the previous settings stay, or it contains invalid values, which are ignored
--   Settings:
--     now() -> pdog.settings_schema' Settings: the same table until they change
--     follow(f) -> stop: f(now()), now and after any change. It gives back what it can't use, for the person
--     fields(): as they are in the file. is_readable(): whether the file can be read now. If not, now() has the settings from before, or none at the start
--     find_change_error(changes) -> why change(changes) isn't possible, or nil. Nothing is changed
--     change(changes) -> why it isn't possible, or nil. All of them are made or none. They're made with those of now(), such as { now().desktop.accept_drops_on_desktop.to(true) }
--     again(): the file may have changed
--     applied: for the window that shows the file (pdog.viewer)
--     flush(): writes pending changes
--     out(), restore(kept), changed(f): keep pending changes in the program's state. f() is called when they change

local declared = require("data.declared")
local declared_settings = require("pdog.settings_schema")
local descriptions = require("data.description")
local json = require("web.json")
local languages = require("data.languages")
local parts = require("data.edit_parts")
local selections = require("window.data_exchange")
local setting = require("data.setting")

local data_value = require("data.data_value")
local values = require("web.json_validation")
local way = require("pdog.viewer")

local M = {}

--: local Json = json.Json
--: Fields = Map(String, Json)
--: Take = Function({ declared_settings.Settings }, { List(String) })
--: Options = { settings_file_name = Optional(String), description = descriptions.Description, read = Function({}, { Optional(String) }), write = Function({ String, Function({ Boolean, String }, {}) }, {}), problem = Function({}, { Optional(String) }), told = Function({ String }, {}), now_ms = Function({}, { Number }), wake = Function({ Function({}, {}), Optional(Number) }, {}) }
--: is_data_type(Options)
local Settings = {} --: is_interface(Settings)
function Settings.now()
	--: returns(declared_settings.Settings)
end
function Settings.follow(take_settings)
	--: is(take_settings, Take)
	--: returns(Function({}, {}))
end
function Settings.fields()
	--: returns(Fields)
end
function Settings.is_readable()
	--: returns(Boolean)
end
function Settings.find_change_error(changes)
	--: is(changes, List(declared.Change))
	--: returns(Optional(String))
end
function Settings.change(changes)
	--: is(changes, List(declared.Change))
	--: returns(Optional(String))
end
function Settings.again()
	--: returns()
end
Settings.applied = {} --: is_interface_field(Settings.applied, way.Applied)
function Settings.flush()
	--: returns()
end
function Settings.out()
	--: returns(Optional(Json))
end
function Settings.restore(unsaved_changes)
	--: is(unsaved_changes, Json)
	--: returns()
end
function Settings.changed(on_unsaved_changes_changed)
	--: is(on_unsaved_changes_changed, Function({}, {}))
	--: returns()
end
-- added: the value is what was there with these at the end, so the list keeps its comments.
--: Change = { names = List(String), value = Optional(Json), added = Optional(List(Json)) }

-- The pause after the last change (ms), because changes often come in groups.
local SAVE_MS = 3000
M.NAME = "settings.toml"
local spoken = assert(languages.find_format_by_file_name(M.NAME)).language

local function object(fields)
	--: is(fields, Fields)
	--: returns(Json)
	return { discriminator = "object", fields = fields }
end

-- As data.setting takes it. What isn't a record comes first, so that TOML can have the others as tables below it.
local function in_a_line(value)
	--: is(value, Json)
	--: returns(String)
	if type(value) ~= "table" then return json.serialize(value) end
	if value.discriminator == "list" then
		local out = {} --: is(out, List(String))
		for i, one in ipairs(value.items) do out[i] = in_a_line(one) end
		return "[" .. table.concat(out, ", ") .. "]"
	elseif value.discriminator ~= "object" then return json.serialize(value) end
	local names, out = {}, {} --: is(names, List(String)); is(out, List(String))
	local function is_table(name)
		--: is(name, String)
		--: returns(Boolean)
		local one = value.fields[name]
		return type(one) == "table" and one.discriminator == "object" and next(one.fields) ~= nil
	end
	for name in pairs(value.fields) do names[#names + 1] = name end
	table.sort(names, function(a, b)
		local x, y = is_table(a), is_table(b)
		if x ~= y then return y end
		return a < b
	end)
	for i, name in ipairs(names) do
		local one = value.fields[name]
		if one ~= nil then out[i] = json.serialize_text(name) .. ": " .. in_a_line(one) end
	end
	return #out == 0 and "{}" or "{ " .. table.concat(out, ", ") .. " }"
end

-- What `after` has more at its end, if it's otherwise the same list; or nil.
local function added(before, after)
	--: is(before, Optional(Json)); is(after, Optional(Json))
	--: returns(Optional(List(Json)))
	if type(before) ~= "table" or before.discriminator ~= "list" or type(after) ~= "table" or after.discriminator ~= "list" then return nil end
	local from, to, out = before.items, after.items, {} --: is(out, List(Json))
	if #from == 0 or #to <= #from then return nil end
	for i, one in ipairs(to) do
		local other = from[i]
		if other == nil then out[#out + 1] = one elseif in_a_line(other) ~= in_a_line(one) then return nil end
	end
	return out
end

local function changed_text(text, all)
	--: is(text, String); is(all, List(Change))
	--: returns(Optional(String), Optional(String))
	for _, one in ipairs(all) do
		local value, more = one.value, one.added
		local now, no
		if more then
			local pieces = {} --: is(pieces, List(String))
			for i, each in ipairs(more) do pieces[i] = "{ \"value\": " .. in_a_line(each) .. " }" end
			now = setting.append(spoken, text, one.names, pieces)
		end
		if now then no = nil elseif value == nil then now, no = setting.remove_value(spoken, text, one.names)
		else
			local piece = "{ \"value\": " .. in_a_line(value) .. " }"
			now, no = setting.set_value(spoken, text, one.names, piece)
			if not now then
				-- A table of TOML has lines in several places, so it's taken out as a whole before another value comes there.
				local without = setting.remove_value(spoken, text, one.names)
				if without and without ~= text then now, no = setting.set_value(spoken, without, one.names, piece) end
			end
		end
		if not now then return nil, no or parts.FAILED end
		text = now
	end
	return text, nil
end


-- The settings that a text of settings.toml holds, for a program without windows, which only reads them. Returns nil and an error message if it can't be read. Also returns what is invalid in it and was ignored.
function M.read_settings_from_text(text)
	--: is(text, String)
	--: returns(Optional(declared_settings.Settings), List(String))
	local new, why = data_value.read(spoken, text)
	if not new then return nil, { "Can't read " .. M.NAME .. ": " .. tostring(why) } end
	local faults = {} --: is(faults, List(String))
	local values_read = declared.read(declared_settings.read, { new }, {}, function(fault) faults[#faults + 1] = fault end, nil)
	table.sort(faults)
	return values_read, faults
end

function M.new(o)
	--: is(o, Options)
	--: returns(Settings)
	local file_name = o.settings_file_name or M.NAME
	-- given: the file's content, "" if there is none. held: the newer content that isn't written yet. shown: the window that shows the file, whose text applies while it's open.
	local given, held, shown, changed = nil, nil, nil, nil
	--: is(given, Optional(String)); is(held, Optional(String)); is(shown, Optional(way.Shown)); is(changed, Optional(Function({}, {})))
	local takers, fields, now = {}, {}, declared_settings.NONE --: is(takers, List(Take)); is(fields, Fields)
	local function text_now()
		--: returns(String)
		return shown and shown.text() or held or given or ""
	end
	local function tell_ignored(faults)
		--: is(faults, List(String))
		--: returns()
		if #faults > 0 then o.told("Error in " .. file_name .. ": " .. table.concat(faults, "; ") .. ".") end
	end
	-- is_told: whether to tell the user about problems.
	local function apply(is_told)
		--: is(is_told, Boolean)
		--: returns()
		local new, why = data_value.read(spoken, text_now())
		if not new then
			if is_told then o.told("Can't read " .. file_name .. " (settings unchanged): " .. tostring(why)) end
			return
		end
		local faults = {} --: is(faults, List(String))
		fields, now = new, declared.read(declared_settings.read, { new }, {}, function(fault) faults[#faults + 1] = fault end, nil)
		table.sort(faults)
		for _, take in ipairs({ unpack(takers) }) do for _, one in ipairs(take(now)) do faults[#faults + 1] = one end end
		if is_told then tell_ignored(faults) end
	end
	local function is_readable(text)
		--: is(text, String)
		--: returns(Boolean)
		return data_value.read(spoken, text) ~= nil
	end
	local function tell() if changed then changed() end end
	-- base: the last readable content of the file, so that pending changes survive a syntax error in it.
	-- is_restored: what isn't saved is from an earlier run, which has told why.
	local base, is_said, is_writing, is_restored = "", false, false, false
	local function again()
		local text = o.read() or ""
		if text == given then return end
		given = text
		-- A window that shows the file reports the problem itself.
		if not is_readable(text) then return apply(not shown) end
		local before, mine = base, held
		base = text
		if mine and not shown then
			local joined, both = setting.join(spoken, before, mine, text)
			if joined then held = joined ~= text and joined or nil end
			local first = both[1]
			if first then o.told(file_name .. " was also changed by another app. Your change to “" .. table.concat(first.names, ".") .. "” is kept.") end
			tell()
		end
		apply(not shown)
	end
	local function not_saved(why)
		--: is(why, String)
		--: returns()
		if not is_said and not is_restored then
			is_said = true
			o.told(why)
		end
		tell()
	end
	local flush
	function flush()
		--: returns()
		if not held or shown or is_writing then return end
		again()
		local text = held
		if not text then return end
		if not is_readable(given or "") then return not_saved("Can't read " .. file_name .. ": your changes aren't saved.") end
		is_writing, given, base, held = true, text, text, nil
		o.write(text, function(ok, why)
			is_writing = false
			if ok then
				is_said = false
				if held then o.wake(flush, o.now_ms() + SAVE_MS) end
				return tell()
			end
			given = o.read() or ""
			base, held = given, held or text
			not_saved(why)
		end)
		tell()
	end
	local function hold(text)
		--: is(text, String)
		--: returns()
		local window = shown
		if window then return window.set(text) end
		held, is_restored = text ~= given and text or nil, false
		apply(false)
		tell()
		o.wake(flush, o.now_ms() + SAVE_MS)
	end
	local function text_after_changes(changes)
		--: is(changes, List(declared.Change))
		--: returns(Optional(String), Optional(String))
		local all, text = {}, text_now() --: is(all, List(Change))
		for _, one in ipairs(changes) do
			local before = declared.find_value(fields, one.names)
			-- What isn't there can't be taken out.
			if one.value ~= nil or before ~= nil then all[#all + 1] = { names = one.names, value = one.value, added = added(before, one.value) } end
		end
		local _, no = data_value.read(spoken, text)
		if no then return nil, "Can't read " .. file_name .. ": " .. no end
		return changed_text(text, all)
	end
	local applied = { description = o.description, problem = o.problem, open = function(window)
		--: is(window, way.Shown)
		local before = held
		shown, held = window, nil
		tell()
		return { held = before, changed = function() if shown == window then apply(false) end end, save = function(text, done)
			--: is(text, String); is(done, Function({ Boolean, String }, {}))
			o.write(text, function(ok, why)
				if ok then
					given = text
					if is_readable(text) then base = text end
				end
				done(ok, why)
			end)
		end, close = function(is_handed)
			--: is(is_handed, Boolean)
			if shown ~= window then return false end
			local text = window.text()
			shown = nil
			is_handed = is_handed and is_readable(text)
			if is_handed and text ~= given then
				held = text
				flush()
			end
			apply(false)
			return is_handed
		end }
	end, copied = function(from, to)
		--: is(from, String); is(to, String)
		local a, b = data_value.read(spoken, from), data_value.read(spoken, to)
		if not a or not b then return nil, {} end
		local new, gone = {}, {} --: is(new, List(Change)); is(gone, List(String))
		for _, one in ipairs(declared.differences(a, b)) do if one.value == nil then gone[#gone + 1] = table.concat(one.names, ".") else new[#new + 1] = { names = one.names, value = one.value, added = nil } end end
		local text = changed_text("", new)
		return text and selections.create_text_source(text) or nil, gone
	end } --: is(applied, way.Applied)
	again()
	return { now = function() return now end, follow = function(take)
		takers[#takers + 1] = take
		tell_ignored(take(now))
		return function() for i, one in ipairs(takers) do if one == take then table.remove(takers, i) break end end end
	end, fields = function() return fields end, is_readable = function() return is_readable(text_now()) end, find_change_error = function(changes)
		local _, why = text_after_changes(changes)
		return why
	end, change = function(changes)
		local new, why = text_after_changes(changes)
		if not new then return why end
		if new ~= text_now() then hold(new) end
		return nil
	end,
		again = again, applied = applied, flush = flush, changed = function(f) changed = f end, out = function()
			return held and object({ held = held, base = base }) or nil
		end, restore = function(kept)
			pcall(function()
				local f = values.expect_fields(kept)
				held, base, given = values.expect_text(f.held), values.expect_text(f.base), nil
			end)
			again()
			is_restored = held ~= nil
			if held then o.wake(flush, o.now_ms() + SAVE_MS) end
		end }
end

M.Settings = Settings
--: SettingsForEverythingDependency = { settings_for_everything = Settings }
--: is_data_type(SettingsForEverythingDependency)
--: SettingsOfDeviceDependency = { settings_of_device = Settings }
--: is_data_type(SettingsOfDeviceDependency)

return M
