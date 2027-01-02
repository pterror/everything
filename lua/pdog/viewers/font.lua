-- Shows a font file: what it says of itself, a text in it that can be changed, and its characters.
--
--   ways.new(opener, installing) -> a Way. installing: pdog.installing_fonts'; nil: fonts can't be installed here
--   Opener: pdog.opening_fonts for windows
--     open(around, hears, told): told(opened), or told(nil, why). small(side, told, of): as Way's
--   Hears: set_axis(tag, value): the user has moved the slider of an axis
--   Opened: faces: how many the file has, from 1. names(told): told(those of the faces). face(index, told): from now on, it's about this one: told(face) as font.font_reader has it, or told(nil, why)
--     shown: the content of the `document` element. set_text, set and trouble: as in font.view; set_face is up to the opener. close(): all of it
local faces = require("font.font_face")
local choosers = require("ui.chooser")
local features_of = require("font.opentype_features")
local invoking = require("actions.action")
local installings = require("pdog.installing_fonts")
local json = require("web.json")
local kinds = require("files.file_categories")
local changes = require("object_store.change_tracking")
local shown = require("ui.window_renderer")
local texts = require("unicode.text_operations")
local things = require("ui.page_description")
local values = require("web.json_validation")
local way = require("pdog.viewer")

local M = {}

--: local Json = json.Json
--: Hears = { set_axis = Function({ String, Number }, {}) }
local FontPreview = {} --: is_interface(FontPreview)
FontPreview.font_preview_document_view = {} --: is_interface_field(FontPreview.font_preview_document_view, shown.DocumentView)
function FontPreview.set_sample_text(sample_text)
	--: is(sample_text, String)
	--: returns()
end
function FontPreview.set_variation_and_feature_settings(axis_values, feature_values)
	--: is(axis_values, Map(String, Number)); is(feature_values, Map(String, Number))
	--: returns()
end
function FontPreview.get_font_load_error_message()
	--: returns(Optional(String))
end

local Opened = {} --: is_interface(Opened)
Opened.faces = {} --: is_interface_field(Opened.faces, Number)
function Opened.names(on_face_names_read)
	--: is(on_face_names_read, Function({ List(String) }, {}))
	--: returns()
end
function Opened.face(face_index, on_face_read)
	--: is(face_index, Number); is(on_face_read, Function({ Optional(faces.FaceDescription), Optional(String) }, {}))
	--: returns()
end
Opened.font_preview = {} --: is_interface_field(Opened.font_preview, FontPreview)
function Opened.close()
	--: returns()
end

local Opener = {} --: is_interface(Opener)
function Opener.open(viewer_context, font_event_handlers, on_font_opened)
	--: is(viewer_context, way.ViewerContext); is(font_event_handlers, Hears); is(on_font_opened, Function({ Optional(Opened), Optional(String) }, {}))
	--: returns()
end
function Opener.create_thumbnail(max_size_px, on_thumbnail_created, thumbnail_request)
	--: is(max_size_px, Number); is(on_thumbnail_created, Function({ Optional(way.Thumbnail) }, {})); is(thumbnail_request, way.ThumbnailRequest)
	--: returns()
end

-- Logical pixels.
local WIDE, HIGH = 820, 720
-- Longer texts of a font about itself are cut off here.
local LONGEST = 160

local function brief(text)
	--: is(text, String)
	--: returns(String)
	local line = text:match("^%s*([^\r\n]*)") or ""
	local short = texts.first_code_points(line, LONGEST)
	return short == line and line or short .. "…"
end

local function counted(count, one, many)
	--: is(count, Number); is(one, String); is(many, String)
	--: returns(String)
	return count == 1 and "1 " .. one or json.serialize_number(count) .. " " .. many
end

local function numbers_of(value)
	--: is(value, Optional(Json))
	--: returns(Map(String, Number))
	local worked, value = pcall(function()
		local out = {} --: is(out, Map(String, Number))
		for tag, one in pairs(values.expect_fields(value)) do out[tag] = values.expect_number(one) end
		return out
	end)
	return worked and value or {}
end
local function json_of(numbers)
	--: is(numbers, Map(String, Number))
	--: returns(Json)
	local out = {} --: is(out, Map(String, Json))
	for tag, one in pairs(numbers) do out[tag] = one end
	return { discriminator = "object", fields = out }
end

function M.new(opener, installing)
	--: is(opener, Opener); is(installing, Optional(installings.Installing))
	--: returns(way.Viewer)
	local function open(around, told)
		--: is(around, way.ViewerContext); is(told, Function({ Optional(way.View) }, {}))
		--: returns()
		if kinds.category_id_from_file_name(around.resource.name) ~= "font" then return told(nil) end
		local noted, saved = changes.create_change_log(), around.saved_state
		local before = type(saved) == "table" and saved.discriminator == "object" and saved.fields or {} --: is(before, Map(String, Json))
		-- axes, features: what differs from the defaults of the face.
		local opened, face, index, names, axes, features = nil, nil, 1, {}, numbers_of(before.axes), numbers_of(before.features)
		--: is(opened, Optional(Opened)); is(face, Optional(faces.FaceDescription)); is(index, Number); is(names, List(String)); is(axes, Map(String, Number)); is(features, Map(String, Number))
		local first = before.face
		if type(first) == "number" and first >= 1 and first % 1 == 0 then index = first end

		local function changed()
			--: returns()
			local now = opened
			if now then now.font_preview.set_variation_and_feature_settings(axes, features) end
			noted:record_change("")
			around.on_state_changed()
		end
		local function set_axis(tag, value)
			--: is(tag, String); is(value, Number)
			--: returns()
			local new = {} --: is(new, Map(String, Number))
			for one, there in pairs(axes) do new[one] = there end
			new[tag] = value
			for _, axis in ipairs(face and face.variation_axes or {}) do if axis.axis_tag == tag and axis.default_axis_value == value then new[tag] = nil end end
			axes = new
			changed()
		end

		local field = around.kept:get_text_field("sample", { now_ms = around.now_ms, on_text_changed = function(read)
			local now = opened
			if now then now.font_preview.set_sample_text(read()) end
		end })
		-- Where this font is installed; nil: that can't be known.
		local installed = nil --: is(installed, Optional(installings.Found))
		local function look_installed()
			--: returns()
			local own, path = face, installing and installing.path_of(around.get_address())
			installed = installing and own and path and installing.find(path, own.family_name, own.style_name) or nil
			noted:record_change("")
		end
		-- The text that the font brought along, which another face replaces as long as nobody has changed it.
		local offered = "" --: is(offered, String)
		local function show(new)
			--: is(new, faces.FaceDescription)
			--: returns()
			local own = face
			face = new
			if field:get_text() == "" or own and field:get_text() == offered then field:update_text(new.sample_text) end
			offered = new.sample_text
			local now = opened
			if now then now.font_preview.set_sample_text(field:get_text()) end
			look_installed()
			changed()
		end
		local function pick_face(number)
			--: is(number, Number)
			--: returns()
			local now = opened
			if not now or number == index then return end
			now.face(number, function(new, why)
				if not new then return around.show_message("Can't show this face: " .. (why or "it can't be read") .. ".") end
				index, axes, features = number, {}, {}
				show(new)
			end)
		end

		local function name_of(own)
			--: is(own, faces.FaceDescription)
			--: returns(String)
			local name = own.family_name ~= "" and own.family_name or around.resource.name
			return own.style_name ~= "" and name .. " " .. own.style_name or name
		end
		-- The named style that the axes are at.
		local function style_now(own)
			--: is(own, faces.FaceDescription)
			--: returns(Optional(Number))
			for number, style in ipairs(own.named_instances) do
				local is_it = true
				for _, axis in ipairs(own.variation_axes) do is_it = is_it and (style.value_by_axis_tag[axis.axis_tag] or axis.default_axis_value) == (axes[axis.axis_tag] or axis.default_axis_value) end
				if is_it then return number end
			end
			return nil
		end

		local function never() return false end
		local face_chooser = { id = "font_face", label = around.label("font_face"), get_value_text = function()
			noted:record_read("")
			return names[index] or ("%d of %d"):format(index, opened and opened.faces or 1)
		end, is_always_visible = never, clear_value = nil, text_field = nil, list_groups = function()
			noted:record_read("")
			local choices = {} --: is(choices, List(choosers.ChooserChoice))
			for i = 1, opened and opened.faces or 0 do choices[i] = { id = ("%d"):format(i), label = names[i] or ("Face %d"):format(i), is_checked = i == index } end
			return { { label = "", discriminator = "one", choices = choices } }
		end, select_choice = function(id) 
			for i = 1, opened and opened.faces or 0 do if id == ("%d"):format(i) then return pick_face(i) end end
		end } --: is(face_chooser, choosers.Chooser)
		local style_chooser = { id = "font_style", label = around.label("font_style"), get_value_text = function()
			noted:record_read("")
			local own = face
			local style = own and own.named_instances[style_now(own) or 0]
			return style and style.instance_name or nil
		end, is_always_visible = never, clear_value = nil, text_field = nil, list_groups = function()
			noted:record_read("")
			local choices, own = {}, face --: is(choices, List(choosers.ChooserChoice))
			local now = own and style_now(own)
			for i, style in ipairs(own and own.named_instances or {}) do choices[i] = { id = ("%d"):format(i), label = style.instance_name, is_checked = i == now } end
			return { { label = "", discriminator = "one", choices = choices } }
		end, select_choice = function(id)
			local own = face
			local style = nil --: is(style, Optional(faces.NamedInstance))
			for i, one in ipairs(own and own.named_instances or {}) do if id == ("%d"):format(i) then style = one end end
			if not own or not style then return end
			axes = {}
			for _, axis in ipairs(own.variation_axes) do
				local value = style.value_by_axis_tag[axis.axis_tag]
				if value and value ~= axis.default_axis_value then axes[axis.axis_tag] = math.max(axis.min_axis_value, math.min(axis.max_axis_value, value)) end
			end
			changed()
		end } --: is(style_chooser, choosers.Chooser)
		local function usual_features()
			--: returns()
			features = {}
			changed()
		end
		local feature_chooser = { id = "font_features", label = around.label("font_features"), get_value_text = function()
			noted:record_read("")
			local count = 0
			for _ in pairs(features) do count = count + 1 end
			return count > 0 and ("%d changed"):format(count) or nil
		end, is_always_visible = never, clear_value = usual_features, text_field = nil, list_groups = function()
			noted:record_read("")
			local choices = {} --: is(choices, List(choosers.ChooserChoice))
			for _, one in ipairs(features_of.list_selectable_features(face and face.font_features or {})) do
				local value = features[one.selectable_feature_tag]
				choices[#choices + 1] = { id = one.selectable_feature_tag, label = one.feature_label, secondary_text = one.selectable_feature_tag, is_checked = value == nil and one.is_on_by_default or value == 1 }
			end
			return { { label = "", discriminator = "any", choices = choices } }
		end, select_choice = function(id)
			local new = {} --: is(new, Map(String, Number))
			for tag, value in pairs(features) do new[tag] = value end
			for _, one in ipairs(features_of.list_selectable_features(face and face.font_features or {})) do
				if one.selectable_feature_tag == id then new[id] = new[id] == nil and (one.is_on_by_default and 0 or 1) or nil end
			end
			features = new
			changed()
		end } --: is(feature_chooser, choosers.Chooser)

		-- The same change with words of its own.
		local function called(change, text)
			--: is(change, way.Change); is(text, String)
			--: returns(way.Change)
			local function then_look(run)
				--: is(run, Function({ Function({ Optional(String) }, {}) }, {}))
				--: returns(Function({ Function({ Optional(String) }, {}) }, {}))
				return function(hear) run(function(why)
					look_installed()
					hear(why)
				end) end
			end
			local kept = change.kept
			local new = { text = text, stop = change.stop, brought = change.brought, kept = kept and function()
				local all = kept()
				if type(all) ~= "table" or all.discriminator ~= "object" then return all end
				local fields = {} --: is(fields, Map(String, json.Json))
				for name, value in pairs(all.fields) do fields[name] = value end
				fields.text = text
				return { discriminator = "object", fields = fields, field_order = all.field_order }
			end or nil, back = then_look(change.back), forth = then_look(change.forth) } --: is(new, way.Change)
			return new
		end
		local function heard(text)
			--: is(text, String)
			--: returns(Function({ Optional(way.Change), String }, {}))
			return function(change, why)
				if change then around.did(called(change, text)) end
				if why ~= "" then around.show_message(why) end
				look_installed()
			end
		end
		local function can_install()
			--: returns(Boolean)
			local now = installed
			return installing ~= nil and now ~= nil and not now.own and not now.is_other_same and around.confirm ~= nil and around.change_files ~= nil and installing.can(around.resource.name)
		end
		local function can_uninstall()
			--: returns(Boolean)
			return installed ~= nil and installed.own ~= nil and around.confirm ~= nil and around.change_files ~= nil
		end
		local function install()
			--: returns()
			local own, confirm, files, to = face, around.confirm, around.change_files, installing
			if not own or not confirm or not files or not to then return end
			local name = "“" .. name_of(own) .. "”"
			confirm({ question = "Install " .. name .. "?", description = "The file will be copied to " .. to.shown(to.free(around.resource.name)) .. ". Apps that are already open may need to be restarted to use the font.", yes = "Install", run = function()
				local why = to.ready()
				if why then return around.show_message("Can't install " .. name .. ": " .. why .. ".") end
				files.copy(around.resource, to.folder, heard("install " .. name))
			end })
		end
		local function uninstall()
			--: returns()
			local own, confirm, files, from = face, around.confirm, around.change_files, installing
			local path = installed and installed.own
			if not own or not confirm or not files or not from or not path then return end
			local name = "“" .. name_of(own) .. "”"
			confirm({ question = "Uninstall " .. name .. "?", description = from.shown(path) .. " will be moved to the trash.", yes = "Uninstall", run = function() files.remove(path, heard("uninstall " .. name)) end })
		end

		local function about(own)
			--: is(own, faces.FaceDescription)
			--: returns(String)
			local out = {} --: is(out, List(String))
			local function add(text)
				--: is(text, String)
				--: returns()
				if text ~= "" then out[#out + 1] = text end
			end
			add(brief(own.version))
			add(counted(own.character_count, "character", "characters"))
			add(counted(own.glyph_count, "glyph", "glyphs"))
			return table.concat(out, " · ")
		end

		opener.open(around, { set_axis = set_axis }, function(new, why)
			if not new then
				around.refuse("Can't show this font: " .. (why or "it can't be read") .. ".")
				return told(nil)
			end
			opened = new
			local is_closed = false
			local view = { page = function()
				noted:record_read("")
				local sheet, own = around.get_theme("font", around.resource).font_file, face
				local top = {} --: is(top, List(things.PageElement))
				if own then
					top[#top + 1] = { discriminator = "heading", key = "name", text = name_of(own) }
					top[#top + 1] = { discriminator = "text", key = "about", style_rule = sheet.about, text = about(own) }
					for _, pair in ipairs({ { label = "Designer", detail_text = own.designer }, { label = "License", detail_text = own.license ~= "" and own.license or own.license_url } }) do
						if pair.detail_text ~= "" then top[#top + 1] = { discriminator = "text", key = pair.label, style_rule = sheet.about, text = pair.label .. ": " .. brief(pair.detail_text) } end
					end
					local now, to = installed, installing
					if now and to then
						local other = now.other
						local where = now.own and "Installed: " .. to.shown(now.own) or other and (now.is_other_same and "Installed for all users: " or "Installed from another file: ") .. to.shown(other) or nil
						if where then top[#top + 1] = { discriminator = "text", key = "installed", style_rule = sheet.about, text = where } end
						if can_install() then top[#top + 1] = { discriminator = "group", key = "buttons", style_rule = sheet.buttons, children = { { discriminator = "button", key = "install", text = "Install…", style_rule = sheet.choice, press = install } } }
						elseif can_uninstall() then top[#top + 1] = { discriminator = "group", key = "buttons", style_rule = sheet.buttons, children = { { discriminator = "button", key = "uninstall", text = "Uninstall…", style_rule = sheet.choice, press = uninstall } } } end
					end
					top[#top + 1] = { discriminator = "field", key = "sample", accessible_name = "Sample text", text_field = field }
				end
				return { title = around.resource.name, style_sheet = sheet, header_elements = top, main_element = { discriminator = "document", key = "font", document_name = "font", accessible_name = own and name_of(own) or around.resource.name } }
			end, documents = function() return new.font_preview.font_preview_document_view end, size = function(w, h) return math.min(WIDE, w or WIDE), math.min(HIGH, h or HIGH) end, get_status_message = function()
				local trouble = new.font_preview.get_font_load_error_message() or face and face.is_incomplete and "the file is incomplete" or nil
				return trouble and "Can't show all of this font: " .. trouble .. "." or nil
			end, choosers = function()
				noted:record_read("")
				local out, own = {}, face --: is(out, List(choosers.Chooser))
				if new.faces > 1 then out[#out + 1] = face_chooser end
				if own and #own.named_instances > 1 then out[#out + 1] = style_chooser end
				if own and #features_of.list_selectable_features(own.font_features) > 0 then out[#out + 1] = feature_chooser end
				return out
			end, serialize_state = function() return { discriminator = "object", fields = { face = index, axes = json_of(axes), features = json_of(features) } } end, actions = function()
				noted:record_read("")
				local out = {} --: is(out, List(invoking.Action))
				if can_install() then out[#out + 1] = { id = "install_font", required_parameters = {}, run = function(_, context)
					context.finish()
					install()
				end } end
				if can_uninstall() then out[#out + 1] = { id = "uninstall_font", required_parameters = {}, run = function(_, context)
					context.finish()
					uninstall()
				end } end
				if next(axes) or next(features) then
					out[#out + 1] = { id = "font_usual", required_parameters = {}, run = function(_, context)
						axes, features = {}, {}
						changed()
						context.finish()
					end }
				end
				return out
			end, check_for_changes = way.do_nothing, close = function(done)
				is_closed = true
				new.close()
				done()
			end, is_paper = true } --: is(view, way.View)
			index = math.min(index, new.faces)
			new.face(index, function(own, stops)
				if is_closed then return end
				if not own then
					around.refuse("Can't show this font: " .. (stops or "it can't be read") .. ".")
					new.close()
					return told(nil)
				end
				show(own)
				told(view)
			end)
			if new.faces > 1 then new.names(function(all)
				names = all
				noted:record_change("")
			end) end
		end)
	end
	local function small(_, _, side, told, of)
		--: is(side, Number); is(told, Function({ Optional(way.Thumbnail) }, {})); is(of, way.ThumbnailRequest)
		--: returns()
		if kinds.category_id_from_file_name(of.name) ~= "font" then return told(nil) end
		opener.create_thumbnail(side, told, of)
	end
	local own = { id = "font", supported_type_name = "files.file.File", open = open, create_thumbnail = small } --: is(own, way.Viewer)
	return own
end

return M
