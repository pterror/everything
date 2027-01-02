-- Opens font files for pdog.viewers.font in a page: the browser draws the text with the file itself, and the computer says what is in it (pdog.font_views). pdog.opening_fonts is the one for windows.
--
--   opening_fonts({ fonts, file_of, address_of, specimen, picture_of, ink }) -> an Opener. fonts(told): told(the FontViews). file_of(part) -> the File that a Thing is. address_of(part): of its content, for the browser
--     specimen: of browser_client.browser_font_specimen. picture_of(svg, w, h) -> a picture. ink(): the color of text, 0xAARRGGBB
--   specimen(options) -> a Specimen. specimen_font_preview: its font_preview_document_view is the content of the `document` element.
--     address: of the file. names(codes, told): their names, as many. copy(text). set_axis(tag, value): somebody has moved its slider
--     show_font_face(face, sections): from now on, it shows this face. close_font_specimen(): the browser forgets the font
local faces = require("font.font_face")
local files = require("files.file")
local font_views = require("pdog.font_views")
local font_way = require("pdog.viewers.font")
local looks = require("ui.style_sheets")
local pixel_images = require("draw.pixel_image")
local results = require("results")
local selections = require("window.data_exchange")
local thing = require("pdog.resource")

--: Specimen = { specimen_font_preview = font_way.FontPreview, show_font_face = Function({ faces.FaceDescription, List(font_views.Section) }, {}), close_font_specimen = Function({}, {}) }
--: is_data_type(Specimen)
--: ToShow = { address = String, names = Function({ List(Number), Function({ List(String) }, {}) }, {}), copy = Function({ String }, {}), set_axis = Function({ String, Number }, {}) }
--: NewSpecimen = Function({ ToShow }, { Specimen })
--: Options = { fonts = Function({ Function({ font_views.FontViews }, {}) }, {}), file_of = Function({ thing.Resource }, { files.File }), address_of = Function({ thing.Resource }, { String }), specimen = NewSpecimen, picture_of = Function({ String, Number, Number }, { pixel_images.PixelImage }), ink = Function({}, { Number }) }
--: is_data_type(Options)

-- Of the side of a preview, that the letters fill at most.
local FILLED = 0.7
local ONLY_FIRST = "browsers only show the first font of a collection"

return function(o)
	--: is(o, Options)
	local opener = { open = function(around, hears, told)
		o.fonts(function(there)
			--: is(there, font_views.FontViews)
			local file, is_closed = o.file_of(around.viewed_part), false
			there.describe({ file = file, index = 1 }, function(result)
				--: is(result, results.Result(font_views.FontDescription))
				if result.discriminator ~= "done" then return told(nil, results.error_message_from_result(result)) end
				local first = result.value
				local shown = o.specimen({ address = o.address_of(around.viewed_part), names = function(codes, hear)
					there.names({ codes = codes }, function(named) if named.discriminator == "done" and not is_closed then hear(named.value.names) else hear({}) end end)
				end, copy = function(text)
					around.copy(selections.create_text_source(text))
					around.show_message("Copied.")
				end, set_axis = hears.set_axis })
				told({ faces = first.faces, names = function(hear) hear(first.names) end, face = function(index, hear)
					if index ~= 1 then return hear(nil, ONLY_FIRST) end
					local text = first.face
					local worked, face_or_why = pcall(function() return faces.parse_face_description(type(text) == "string" and text or "") end)
					if not worked then return hear(nil, face_or_why) end
					shown.show_font_face(face_or_why, first.sections)
					hear(face_or_why, nil)
				end, font_preview = shown.specimen_font_preview, close = function()
					is_closed = true
					shown.close_font_specimen()
				end }, nil)
			end)
		end)
	end, create_thumbnail = function(side, told, of)
		o.fonts(function(there)
			--: is(there, font_views.FontViews)
			there.letters(o.file_of(of.viewed_part), function(result)
				--: is(result, results.Result(font_views.Letters))
				if result.discriminator ~= "done" then return told(nil) end
				local own = result.value
				if own.path == "" then return told(own.text ~= "" and { picture = nil, text = own.text } or nil) end
				local around = math.max(own.width, own.height) / FILLED
				local left, top = own.left - (around - own.width) / 2, own.top - (around - own.height) / 2
				told({ picture = o.picture_of('<svg xmlns="http://www.w3.org/2000/svg" width="' .. side .. '" height="' .. side .. '" viewBox="' .. left .. " " .. top .. " " .. around .. " " .. around .. '"><path fill="' .. looks.format_hex_color(o.ink()) .. '" d="' .. own.path .. '"/></svg>', side, side), is_shaped = true })
			end)
		end)
	end } --: is(opener, font_way.Opener)
	return opener
end
