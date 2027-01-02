-- Opens font files for pdog.viewers.font in a window.
--
--   opening_fonts({ reader, path_of, names, memory }) -> an Opener. reader: font.font_reader's. names(): unicode.character_names'
local faces = require("font.font_face")
local characters = require("font.view")

local font_way = require("pdog.viewers.font")
--: local shown = require("ui.window_renderer")
local letters = require("font.font_thumbnail")
local names = require("unicode.character_names")
local readings = require("font.font_reader")
local selections = require("window.data_exchange")
local way = require("pdog.viewer")

--: extends(characters.View, shown.DocumentView)
--: Options = { reader = readings.FontReader, path_of = Function({ String }, { Optional(String) }), names = Function({}, { names.CharacterNames }) }
--: is_data_type(Options)

return function(o)
	--: is(o, Options)
	local opener = { open = function(around, hears, told)
		local path = o.path_of(around.get_address())
		if not path then return told(nil, "it isn't a file on this computer") end
		o.reader.open_font_file(path, function(font, why)
			if not font then return told(nil, why) end
			local nothing = { family_name = "", style_name = "", version = "", manufacturer = "", designer = "", description = "", license = "", license_url = "", copyright = "", glyph_count = 0, character_count = 0, units_per_em = 1000, ascender = 0, descender = 0,
				code_point_ranges = {}, variation_axes = {}, named_instances = {}, font_features = {}, sample_text = "", sample_letters = "", is_incomplete = false } --: is(nothing, faces.FaceDescription)
			local function seen() return around.get_theme("font", around.resource) end
			local view = characters.create_font_view({ font = font, face = nothing, character_names = o.names(), timers = around.timers, person = around.person, get_colors = function()
				local now = seen()
				return { ink = now.document.ink, secondary_text_color = now.document.pale, line = now.panel.border_color, hover_background_color = now.document.raised, fill = now.panel.background_color }
			end, get_slider_colors = function() return seen().panel end, copy = function(text) around.copy(selections.create_text_source(text)) end, show_message = around.show_message, set_axis = hears.set_axis })
			local window_font_preview = { font_preview_document_view = view, set_sample_text = function(sample_text)
				--: is(sample_text, String)
				view:set_text(sample_text)
			end, set_variation_and_feature_settings = function(axis_values, feature_values)
				--: is(axis_values, Map(String, Number)); is(feature_values, Map(String, Number))
				view:set(axis_values, feature_values)
			end, get_font_load_error_message = function() return view:get_error_message() end } --: is(window_font_preview, font_way.FontPreview)
			told({ faces = font.face_count, names = font.read_face_names, face = function(index, hear)
				font.select_face(index, function(face, trouble)
					if face then view:set_face(face) end
					hear(face, trouble)
				end)
			end, font_preview = window_font_preview, close = function() view:close() end }, nil)
		end)
	end, create_thumbnail = function(side, told, of)
		local path = o.path_of(of.at)
		if not path then return told(nil) end
		o.reader.open_font_file(path, function(font)
			if not font then return told(nil) end
			local own = font
			local function done(small)
				--: is(small, Optional(way.Thumbnail))
				--: returns()
				own.close_font()
				told(small)
			end
			own.select_face(1, function(face)
				if not face then return done(nil) end
				letters.create_thumbnail(own, face, side, done)
			end)
		end)
	end } --: is(opener, font_way.Opener)
	return opener
end
