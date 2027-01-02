-- Draws a document for pdog.viewers.document in a window, with lua/pages.
--
--   drawn_document({ tools, colorer, languages, read_picture, path_of, screen }) -> { draw, glance }, for pdog.viewers.document
--     tools: with those of files.formats.zip
--     colorer: colors the code. languages(): writing.languages'. read_picture(path, fit, done): done(image, why). picture_of(bytes, fit, done): the same for one that is in the document. path_of(at): of a thing, or nil. screen(): its size in logical pixels, and its density
--     web: nil: nothing is loaded from the web. may(path, address): whether the document at `path` may load a picture. read(address, path, is_once, fit, done) -> a Running: does so. is_once: the person wants it, whatever the rules say
-- Pictures come from files beside the document, or from the web. Where one may not be loaded, a link stands there.
local code_colors = require("ui.code_colors")
local colorers = require("writing.syntax_highlighter")
local documents = require("documents.document")
local formats = require("pdog.document_formats")
local formatted = require("pdog.formatted_document_types")
local pixel_images = require("draw.pixel_image")
local text_files = require("pdog.text_files")
local languages = require("writing.languages")
local links = require("pdog.link_targets")
local layouts = require("text.layout")

local page_fonts = require("pages.fonts")
local parts = require("pages.document_element")
local previews = require("pdog.document_previews")
local results = require("results")
local seens = require("pdog.theme")
local shown = require("ui.window_renderer")
local viewings = require("pages.document_view")
local way = require("pdog.viewer")
local document_way = require("pdog.viewers.document")
local zips = require("files.formats.zip")
--: local document_page_converter = require("pages.document_page_converter")

--: extends(parts.ScrollableDocument, shown.DocumentView)
--: extends(links.Offer, document_page_converter.ImageReplacementLink)
--: Fit = { width = Number, height = Number }
local Web = {} --: is_interface(Web)
function Web.may(document_path, picture_address)
	--: is(document_path, Optional(String)); is(picture_address, String)
	--: returns(Boolean)
end
function Web.read(picture_address, document_path, is_requested_by_person, picture_fit, on_picture_read)
	--: is(picture_address, String); is(document_path, Optional(String)); is(is_requested_by_person, Boolean); is(picture_fit, Fit); is(on_picture_read, Function({ Optional(pixel_images.PixelImage), Optional(String) }, {}))
	--: returns(results.Operation)
end
--: extends(zips.ZipFormatDependencies, results.EventLoop); extends(Options, results.SlicedComputationDependency)
--: PictureOf = Function({ String, Fit, Function({ Optional(pixel_images.PixelImage), Optional(String) }, {}) }, {})
--: Options = { run_computation_in_slices = results.RunInSlices, document_readers_by_format_id = Map(String, formats.DocumentReaderWithFormat), document_page_converter = document_page_converter.DocumentPageConverter, tools = zips.ZipFormatDependencies, picture_of = PictureOf, colorer = colorers.SyntaxHighlighter, languages = Function({}, { List(languages.Language) }), read_picture = Function({ String, Fit, Function({ Optional(pixel_images.PixelImage), Optional(String) }, {}) }, {}), web = Optional(Web), path_of = Function({ String }, { Optional(String) }), screen = Function({}, { parts.Screen }) }
--: is_data_type(Options)
--: extends(Options, formats.DocumentDisplayDependencies)

-- The size of usual text, in logical pixels, and what from_document has as the widest column, in heights of the text.
local TEXT, COLUMN = 16, 46
-- The program's words for the fonts of ui.user_preferences.
local GENERAL, FIXED, FORMULAS = "sans-serif", "monospace", "math"
-- Longer code stays plain (bytes), and so does what comes after this many blocks of a document.
local LONGEST_CODE, MOST_CODE = 2 ^ 18, 500

local function css(color)
	--: is(color, Number)
	--: returns(String)
	return ("#%06x%02x"):format(color % 2 ^ 24, math.floor(color / 2 ^ 24) % 256)
end

-- Colors for who has nothing for "function.call", but for "function".
local function color_of(colors, name)
	--: is(colors, Map(String, Number)); is(name, String)
	--: returns(Optional(Number))
	local at = name --: is(at, Optional(String))
	while at do
		local color = colors[at]
		if color then return color end
		at = at:match("^(.*)%.")
	end
	return nil
end

return function(o)
	--: is(o, Options)
	local readers, converter = o.document_readers_by_format_id, o.document_page_converter
	local function glance(content, format, told)
		--: is(content, String); is(format, String); is(told, Function({ Optional(way.Thumbnail) }, {}))
		local one = readers[format]
		if not one then return told(nil) end
		if not formatted.PACKED[format] then
			content = text_files.whole_letters(content, #content)
			-- Other encodings show their text.
			if not text_files.is_text(content) then return told(nil) end
		end
		one.reader_for_document_format.read_document({ content = content, format = one.document_format }, function(result)
			if result.discriminator ~= "done" or #result.value.value.blocks == 0 then return told(nil) end
			told(previews.create_thumbnail(converter, o.tools, result.value.value))
		end)
	end
	--: is(glance, document_way.Glance)
	local function draw(around, offer, place, expected_document_width_px)
		--: is(expected_document_width_px, Optional(Number)); is(around, way.ViewerContext); is(offer, Function({ String }, {})); is(place, Optional(String))
		--: returns(document_way.Drawn)
		local kept_place = place or "document"
		-- Why pictures from the web couldn't be loaded, by their address.
		local is_once, failures = false, {} --: is(failures, Map(String, String))
		local try_again = function(_) end --: is(try_again, Function({ String }, {}))

		local restyle = function() end
		local person = around.person
		-- held: the pictures that are in the document itself, by the address that it has for them.
		local document, last, held = nil, nil, {} --: is(document, Optional(documents.Document)); is(last, Optional(results.Operation)); is(held, Map(String, documents.ImageMark))
		local function style_of(letters)
			--: is(letters, String)
			--: returns(layouts.TextStyle)
			local lettered = person.find_text_style_in_font
			return letters ~= GENERAL and lettered and lettered(TEXT, letters == FIXED and "fixed" or letters) or person.get_text_style(TEXT)
		end
		local worn, scale, worn_css, worn_fonts = nil, 1, "", {} --: is(worn, Optional(seens.Document)); is(worn_fonts, List(layouts.LayoutFonts))
		local is_closed, code_count, coloring = false, 0, {} --: is(coloring, List(colorers.HighlightingSession))
		local function look()
			--: returns(document_page_converter.DocumentStyle)
			local now = worn
			if not now then error("nobody has said how the document looks", 0) end
			local colors = code_colors.get_diff_background_colors(now.ink)
			local ink, pale, raised = css(now.ink), css(now.pale), css(now.raised)
			local spoken = color_of(code_colors.get_syntax_colors(now.ink), "string")
			return { is_embedded = place ~= nil, speech_color = spoken and css(spoken) or nil, text_color = ink, secondary_text_color = pale, background_color = "transparent", raised_background_color = raised, border_color = css(now.line), accent_color = css(now.accent), font_size_px = style_of(GENERAL).size * now.letters * scale,
				code_font_size_ratio = 0.9 * style_of(FIXED).size / style_of(GENERAL).size, font_families = GENERAL, monospace_font_families = FIXED, string_color = ink, number_color = ink, comment_color = pale, name_color = ink, insertion_color = css(colors.added), deletion_color = css(colors.removed), comment_highlight_color = raised }
		end
		local function marks(code, told)
			--: is(code, documents.CodeBlock); is(told, Function({ List(colorers.HighlightedRange) }, {}))
			--: returns()
			local language = code.language
			local name = language and languages.find_language_by_name(o.languages(), language:match("^[^%s,{]+") or "")
			if not name or code_count >= MOST_CODE or #code.text > LONGEST_CODE then return end
			code_count = code_count + 1
			local one = o.colorer.open_session(name.name, function() return code.text end, nil)
			if not one then return end
			coloring[#coloring + 1] = one
			one.request_highlights(0, #code.text, function(all) if not is_closed then told(all) end end)
		end
		local function let_go()
			for _, one in ipairs(coloring) do one.close() end
			coloring, code_count = {}, 0
		end
		local function image(address, told)
			--: is(address, String); is(told, results.ResultCallback(pixel_images.PixelImage))
			local own, remote, from_web = o.path_of(around.get_address()), links.loaded(address), o.web
			local path, steps = own and links.path(own, address), results.create_operation_sequence()
			local wide = math.ceil(COLUMN * TEXT * scale * math.max(1, o.screen().device_pixel_ratio))
			if remote and from_web then
				return from_web.read(remote, own, is_once, { width = wide, height = wide * 4 }, function(found, why)
					if found then return told(results.success(found)) end
					failures[remote] = why or "It can't be read."
					told(results.failed(why or "It can't be read."))
					restyle()
				end)
			end
			local inside, now = held[address], document
			local read_inside = now and now.read_embedded_image
			if inside and read_inside then
				steps.set_current_operation(read_inside(inside, function(found)
					if found.discriminator ~= "done" then return told(found) end
					o.picture_of(found.value, { width = wide, height = wide * 4 }, function(made, why)
						if steps.is_canceled() then return end
						if made then told(results.success(made)) else told(results.failed(why or "It can't be read.")) end
					end)
				end))
				return steps.operation
			end
			if not path then return results.deliver_later(o.tools, told, results.failed("It isn't a file.")) end
			o.read_picture(path, { width = wide, height = wide * 4 }, function(found, why)
				if steps.is_canceled() then return end
				if found then told(results.success(found)) else told(results.failed(why or "It can't be read.")) end
			end)
			return steps.operation
		end
		--: is(image, viewings.LoadImage)
		local function replacement_of(address)
			local remote, from_web = links.loaded(address), o.web
			if not remote or not from_web then return nil end
			local offer_of = nil --: is(offer_of, Optional(document_page_converter.ImageReplacementLink))
			local why = failures[remote]
			if why then offer_of = links.failure(remote, why)
			elseif not is_once and not from_web.may(o.path_of(around.get_address()), remote) then offer_of = links.offer(remote) end
			return offer_of
		end
		--: is(replacement_of, document_page_converter.GetImageReplacement)
		local viewing = viewings.create({ fonts = page_fonts.from_font_lists(function(families) return style_of(families[1] or GENERAL).fonts end), math_font_families = { FORMULAS },
			is_dark = function() return false end, load_image = image, syntax_highlighting = { request_highlighting = marks, get_color = function(name)
				local now = worn
				return now and color_of(code_colors.get_syntax_colors(now.ink), name)
			end }, get_text_halo = function()
				local halo = worn and worn.halo
				return halo and { color = halo.color, width_em = halo.wide } or nil
			end, has_transparent_canvas = true, run_document_preparation_in_slices = o.run_computation_in_slices, open_link = function(address)
				local offered = links.image_address_from_load_link(address)
				if offered then return offer(offered) end
				local again = links.image_address_from_retry_link(address)
				if again then return try_again(again) end
				-- A link inside a book leads to a part of this page, or to nothing.
				if document and document.read_embedded_image and not links.loaded(address) and not address:find("^%a[%w+.-]*:") then return around.show_message("The link's target isn't in the document.") end
				local follow = around.follow_link
				if follow then follow(address) end
			end })
		local screen = o.screen()
		local first_viewport = { width = expected_document_width_px or viewing.viewport.width, height = viewing.viewport.height, screen_width = screen.width, screen_height = screen.height, device_pixel_ratio = screen.device_pixel_ratio } --: is(first_viewport, viewings.Viewport)
		viewing:set_viewport(first_viewport)
		local part = parts.create(viewing, { get_accessible_name = function() return around.resource.name end, ui_state = around.kept, scroll_position_key = kept_place, focus_ring_color = 0, get_screen = o.screen })
		-- Once for all that fail at the same time, and not while it's laid out.
		local is_due = false
		restyle = function()
			if is_due then return end
			is_due = true
			around.timers:schedule_after(0, function()
				is_due = false
				if is_closed then return end
				let_go()
				viewing:reload_styles()
			end)
		end

		try_again = function(address)
			failures[address] = nil
			restyle()
		end
		local own = { shown = part, show = function(content, format, ready)
			local before = last
			if before then before.cancel() end
			local one = readers[format]
			if not one then return ready("Unsupported format.") end
			last = one.reader_for_document_format.read_document({ content = content, format = one.document_format }, function(result)
				-- It's stopped when another document is shown, or none.
				if is_closed or result.discriminator == "stopped" then return end
				if result.discriminator ~= "done" then return ready(results.error_message_from_result(result)) end
				let_go()
				local is_newer, new = document ~= nil, result.value.value
				document, held = new, formats.pictures(new)
				viewing:set_document_source_in_slices({ discriminator = "document", document = new, document_page_converter = converter, document_page_options = { get_syntax_tree = function() return nil end, get_image_replacement = replacement_of }, get_document_style = look }, is_newer, ready)
			end)
		end, wear = function(document_look, now_scale)
			local old_css, old_fonts, old_scale = worn_css, worn_fonts, scale
			worn, scale = document_look, now_scale
			part.options.focus_ring_color = document_look.accent
			worn_css, worn_fonts = converter.create_document_css(look()), { style_of(GENERAL).fonts, style_of(FIXED).fonts, style_of(FORMULAS).fonts }
			-- A new theme can only differ in what documents don't have, such as the color of the window.
			if worn_css == old_css and scale == old_scale and worn_fonts[1] == old_fonts[1] and worn_fonts[2] == old_fonts[2] and worn_fonts[3] == old_fonts[3] then return end
			let_go()
			viewing:reload_styles()
		end, ask = function() part:request_focus() end, high = function(wide, most) return viewing:measure_content_height(wide, most) end, headings = function()
			local out = {} --: is(out, List(document_way.Heading))
			for i, one in ipairs(viewing:list_headings()) do out[i] = { level = one.level, name = one.text, id = one.id } end
			return out
		end, go = function(id) part:scroll_to_element_id(id) end, place = function(told)
			local at, now = around.kept:get_scroll_position(kept_place).item_key, document
			local block = viewing:find_document_block(at or viewing:list_leaf_keys()[1] or "")
			local find = now and now.find_source_range
			if not block or not find or block.text == "" then return end
			-- One letter is enough: its mark and the rest are next to it.
			local to = 1
			while to < #block.text and (block.text:byte(to + 1) or 0) >= 0x80 and (block.text:byte(to + 1) or 0) < 0xC0 do to = to + 1 end
			find({ block = block, start_byte = 0, end_byte = to }, function(result)
				if result.discriminator == "done" and now then
					local span = result.value
					told({ from_byte = span.start_byte, to_byte = span.start_byte, text = "" })
				else end
			end)
		end, load = function(once)
			is_once, failures = is_once or once, {}
			let_go()
			viewing:reload_styles()
		end, close = function()
			is_closed = true
			let_go()
			local reading = last
			if reading then reading.cancel() end
			viewing:close()
			for _, one in ipairs(viewing.pending_operations) do one.cancel() end
		end } --: is(own, document_way.Drawn)
		return own
	end
	local drawing = { draw = draw, glance = glance } --: is(drawing, document_way.Drawing)
	return drawing
end
