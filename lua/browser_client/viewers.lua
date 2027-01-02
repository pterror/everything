-- The views (pdog.viewer) that a page has, with what the computer does for them.
--
--   views.new(o, told): told(ways), or told(nil, why), once the computer has said what they need
--     seen, reach: as in browser_client.program. shared_folder_address: the address of the shared folder. file_of(part) -> the files.File of a thing's part. blank: a picture that shows nothing. can_change: this device can change files. has_models: the computer can read 3D models. linked(from, address): where an address leads that is written in the thing at `from`, or nil. view_of(format): the computer's setting for how files of that format open, or nil
local asking = require("browser_client.resource_requests")
local browsers = require("web.browser")
local carried = require("web.codec")
local colorers = require("writing.syntax_highlighter")
local described = require("web.type_descriptions")
local board_views_codec = require("pdog.board_views_codec")
local tldraw_line_colors = require("boards.tldraw.tldraw_line_colors")
local board_way = require("pdog.viewers.board")
local derived_views = require("browser_client.derived_views")
local document_way = require("pdog.viewers.document")
local color_choosers = require("ui.color_chooser")
local fields = require("ui.text_field")
local folder = require("pdog.viewers.folder")
local one_playing = require("pdog.exclusive_playback")
local open_text = require("pdog.open_text")
local opening_boards = require("browser_client.opening_boards")
local opening_fonts = require("browser_client.opening_fonts")
local contents = require("browser_client.file_urls")
local font_views_codec = require("pdog.font_views_codec")
local font_way = require("pdog.viewers.font")
local opening_models = require("browser_client.opening_models")
local opening_pictures = require("browser_client.opening_images")
local ids = require("boards.random_ids")
local folder_codec = require("folders.folder_codec")
local languages = require("writing.languages")
local looks = require("ui.style_sheets")
local model_views_codec = require("pdog.model_views_codec")
local model_way = require("pdog.viewers.model")
local links = require("pdog.link_targets")
local outlines = require("writing.outlines")
local also = require("pdog.viewers.alternative_views")
local picture = require("pdog.viewers.image")
local pictures = require("browser_client.remote_images")
local pixel_images = require("draw.pixel_image")
local remote_image_edits_codec = require("pdog.remote_image_edits_codec")
local rendered_texts = require("pdog.rendered_texts")
local rendered_texts_codec = require("pdog.rendered_texts_codec")
local results = require("results")
local shipped = require("pdog.default_configuration")
local text = require("pdog.viewers.text")
local text_colors = require("pdog.text_colors")
local text_colors_codec = require("pdog.text_colors_codec")
local text_helping_codec = require("pdog.text_helping_codec")
local thing = require("pdog.resource")
local tiles_codec = require("image.tiles_codec")
local spectrograms_codec = require("audio_analysis.spectrogram_images_codec")
local waveforms_codec = require("audio_analysis.waveforms_codec")
local unknown = require("pdog.viewers.fallback")
local way = require("pdog.viewer")
--: local viewing_settings = require("pdog.viewers.settings")
local files = require("files.file")
local in_page = require("browser_client.javascript_modules")
local playing = require("browser_client.playing")
local playing_here = require("browser_client.audio_element_player")
local reaching = require("pdog.resource_client")
local seens = require("pdog.theme")

local M = {}

--: Options = { settings_viewers = List(way.Viewer), browser = browsers.Window, shared_folder_address = String, parts = in_page.Parts, side = carried.Endpoint, buffers = Function({}, { asking.Buffers }), reach = reaching.ResourceClient, file_of = Function({ thing.Resource }, { files.File }), seen = Function({ Optional(String), Optional(String), Optional(Number) }, { seens.Theme }), blank = pixel_images.PixelImage, can_change = Boolean, has_models = Boolean, linked = Function({ String, String }, { Optional(String) }), view_of = Function({ String }, { Optional(String) }), types = described.TypeDescriptions, now_ms = Function({}, { Number }), log = Function({ String }, {}),
--:   sound = playing_here.Sound }
--: is_data_type(Options); extends(Options, viewing_settings.SettingsViewersDependency)

-- What the computer has under this name, for all who ask for it, once it's there.
local function coming(name, kind, side, log)
	--: is(side, carried.Endpoint); is(log, Function({ String }, {}))
	--: is(name, String); is(kind, carried.JsonCodec(T))
	--: returns(Function({ Function({ T }, {}) }, {}))
	local there, waiting = nil, {} --: is(there, Optional(T)); is(waiting, List(Function({ T }, {})))
	carried.call_remote_method(side, name, "", "reads", nil, kind, function(found)
		if found.discriminator ~= "done" then return log(name .. ": " .. results.error_message_from_result(found)) end
		there = found.value
		for _, told in ipairs(waiting) do told(found.value) end
	end)
	return function(told)
		if there then told(there) else waiting[#waiting + 1] = told end
	end
end

function M.new(o, told)
	--: is(o, Options); is(told, Function({ Optional(List(way.Viewer)), String }, {}))
	--: returns()
	local parts, side, reach, file_of, seen, log, now_ms = o.parts, o.side, o.reach, o.file_of, o.seen, o.log, o.now_ms
	local colors, helping = coming("colors", text_colors_codec.TextColors(side), side, log), coming("helping", text_helping_codec.TextHelping(side), side, log)
	local function color(what, told)
		local steps = results.create_operation_sequence()
		colors(function(there)
			--: is(there, text_colors.TextColors)
			if not steps.is_canceled() then steps.set_current_operation(there.read(what, told)) end
		end)
		return steps.operation
	end
	--: is(color, in_page.Color)
	-- For writing.outlines, which only asks for all of a text once.
	local outliner = { open_session = function(language, read)
		local steps = results.create_operation_sequence()
		return { apply_edits = function() end, request_highlights = function(_, _, told)
			colors(function(there)
				if steps.is_canceled() then return end
				--: is(there, text_colors.TextColors)
				steps.set_current_operation(there.outline({ language = language, host_language = nil, text = read(math.huge) or "" }, function(result)
					if result.discriminator ~= "done" then
						log(results.error_message_from_result(result))
						return
					end
					local names, places, marks = result.value.names, result.value.token_ranges, {} --: is(marks, List(colorers.HighlightedRange))
					for i = 1, #places - 2, 3 do marks[#marks + 1] = { start_byte = places[i] or 0, end_byte = places[i + 1] or 0, highlight_name = names[places[i + 2] or 0] or "" } end
					told(marks, false)
				end))
			end)
		end, close = function() steps.operation.cancel() end }
	end } --: is(outliner, colorers.SyntaxHighlighter)
	local known_languages = languages.list_built_in_languages("", "", "")
	local syntax_highlighter = parts.colorer(color)
	local outlined = outlines.list_outline_languages(known_languages)
	local function help(around, field)
		--: is(around, way.ViewerContext); is(field, fields.Field)
		--: returns()
		local function now() return seen("data", around.get_address()) end
		parts.help_with(field, { name = around.resource.name, wants = function() return now().help end, colors = function() return now().panel end, ask = function(act)
			local steps = results.create_operation_sequence()
			helping(function(there) if not steps.is_canceled() then steps.set_current_operation(act(there)) end end)
			return steps.operation
		end })
	end

	carried.call_remote_method(side, "tiles", "", "reads", nil, tiles_codec.ImageTileReader(side), function(found)
		if found.discriminator ~= "done" then return told(nil, results.error_message_from_result(found)) end
		local ways = {} --: is(ways, List(way.Viewer))
		local folder_kind, checkers = folder_codec.Folder(side), {} --: is(checkers, Map(String, pixel_images.PixelImage))
		local palette = {} --: is(palette, List(color_choosers.NamedColor))
		for _, one in ipairs(shipped.palette) do palette[#palette + 1] = { label = one.label, color = one.color } end
		local all_pictures = pictures.new({ browser = o.browser, tiles = found.value, bytes = parts.bytes, side = side })
		local folder_way = folder({ blank = o.blank, create_full_bar_value_tracker = parts.create_full_bar_value_tracker,
			-- The browser scrolls the column headers together with the rows.
			item_list_scroll_bar_width_rem = 0 }, playing_here.new(o.browser, o.types, o.sound, { waveforms = coming("waveforms", waveforms_codec.Waveforms(side), side, log), file_of = file_of }), one_playing.new())
		ways[#ways + 1] = folder_way
		-- Before pictures, for which the computer is asked about every file that isn't a text.
		ways[#ways + 1] = font_way.new(opening_fonts({ fonts = coming("fonts", font_views_codec.FontViews(side), side, log), file_of = file_of, address_of = function(part) return contents.address(o.browser, part, "font/sfnt") end, specimen = parts.font_specimen, picture_of = parts.picture_of,
			ink = function() return seen(nil, nil, nil).document.ink end }), nil)
		local picture_way = picture({ -- The ids of pages need no bytes.
			draw = o.can_change and { palette = palette, new_id = function() return ids(function() return "" end) end } or nil, opener = opening_pictures({ browser = o.browser, all = all_pictures, bytes = parts.bytes, picture_at = parts.picture_at, side = side, file_of = file_of, edits = o.can_change and coming("edits", remote_image_edits_codec.PictureEdits(side), side, log) or nil, folder_at = function(at, told)
			reach.find_resource(at, function(there)
				if there.discriminator == "done" then told(folder_kind.read(there.value.value), "") else told(nil, results.error_message_from_result(there)) end
			end)
		end }), checkers = function(one, other)
			local key = one .. " " .. other
			local known = checkers[key]
			if not known then
				local square = '<path d="M0 0h32v32H0zM32 32h32v32H32z" fill="' .. looks.format_hex_color(one) .. '"/>'
				known = parts.picture_of('<svg xmlns="http://www.w3.org/2000/svg" width="64" height="64"><path fill="' .. looks.format_hex_color(other) .. '" d="M0 0h64v64H0z"/>' .. square .. "</svg>", 64, 64)
				checkers[key] = known
			end
			return known
		end })
		local documents = coming("documents", rendered_texts_codec.RenderedTexts(side), side, log)
		local derived = derived_views.new({ documents = documents, file_of = file_of, after = function(ms, run) o.browser.setTimeout(run, ms) end })
		-- The Way for documents, once it's there.
		local open_derived = {} --: is(open_derived, Map(String, Function({ way.ViewerContext, Function({ Optional(way.View) }, {}) }, {})))
		local function derived_other(format, as, action, endings, cant)
			--: is(format, String); is(as, String); is(action, String); is(endings, Set(String)); is(cant, String)
			--: returns(also.AlternativeView)
			return derived.other({ format = format, as = as, action = action, endings = endings, cant = cant, open = function(around, hear)
				local open = open_derived[format]
				if open then open(around, hear) else hear(nil) end
			end, first = function() return o.view_of(format) == as end })
		end
		local card = derived_other("character_card", "card", "as_card", { png = true, apng = true, json = true }, "Can't show the file as a card: no character card.")
		local chat = derived_other("sillytavern_chat", "chat", "as_chat", { jsonl = true }, "Can't show the file as a chat: it can't be read.")
		local text_way = text({ language = o.browser.navigator.language, languages = known_languages, outliner = outliner, outlined = function() return outlined end, colorer = syntax_highlighter }, help)
		ways[#ways + 1] = derived.ahead(also.new(picture_way, { alternative_views = { also.text(text_way), card }, return_action_id = "as_picture" }), { png = true, apng = true })
		ways[#ways + 1] = playing.new(o.browser, parts.put_there, { spectrograms = coming("spectrograms", spectrograms_codec.SpectrogramImages(side), side, log), file_of = file_of, bytes = parts.bytes })
		local model_buffers = o.buffers()
		if o.has_models then ways[#ways + 1] = model_way.new({ now_ms = now_ms, opener = opening_models({ browser = o.browser, buffers = model_buffers, file_of = file_of, canvas_shown = parts.canvas_shown, picture_at = parts.picture_at, models = coming("models", model_views_codec.ModelViews(model_buffers.side), model_buffers.side, log) }) }) end
		ways[#ways + 1] = board_way.new({ text = text_way, find_default_view = o.view_of, opener = opening_boards({ palette = palette, palettes_by_board_format = { tldraw = tldraw_line_colors.TLDRAW_LINE_COLORS }, boards = coming("boards", board_views_codec.BoardViews(side), side, log), side = side, image_of = parts.image_of, let_go = parts.let_go, browser = o.browser, file_of = function(one)
			local part = thing.find_part_of_type(o.types, one, "files.file.File")
			return part and file_of(part) or nil
		end }), find_parent_folder_address = function(at)
			local folder = thing.split_entry_address(at)
			return folder
		end })
		local function file_at(at, told)
			--: is(at, String); is(told, Function({ Optional(files.File) }, {}))
			reach.find_resource(at, function(there)
				local one = there.discriminator == "done" and thing.read(o.types, there.value.type_name, there.value.value) or nil
				local part = one and thing.find_part_of_type(o.types, one, "files.file.File")
				told(part and file_of(part) or nil)
			end)
		end
		--: is(file_at, in_page.FileAt)
		-- What is loaded from the web for all files is up to the computer's own settings.
		local web = { can_remember_for_all_files = false, has_file = function(_) return true end, has_own_permissions = function(_) return false end, forget = function(_, done) done(nil) end, allow = function(at, _, _, done)
			file_at(at, function(file)
				documents(function(there)
					--: is(there, rendered_texts.RenderedTexts)
					local allow = there.allow_pictures
					if not file or not allow then return done("This can't be remembered for this file.") end
					allow(file, function(result)
						--: is(result, results.Result(results.NoValue))
						if result.discriminator == "done" then done(nil) else done(results.error_message_from_result(result)) end
					end)
				end)
			end)
		end } --: is(web, document_way.Web)
		local drawing = parts.drawing_documents({ documents = documents, file_at = file_at, file_of = file_of, syntax_highlighter = syntax_highlighter, pictures = all_pictures, language_of = function(name)
			local one = languages.find_language_by_name(known_languages, name)
			return one and one.name or nil
		end, picture_at = function(from, address, told)
			local at = not links.is_web(address) and o.linked(from, address) or nil
			if at then file_at(at, told) else told(nil) end
		end })
		local function documents_as(format)
			--: is(format, Optional(String))
			--: returns(way.Viewer)
			return document_way.new({ text = text_way, find_default_view = o.view_of, web = o.can_change and web or nil, drawing = drawing, format = format })
		end
		ways[#ways + 1] = documents_as(nil)
		for _, format in ipairs({ "character_card", "sillytavern_chat" }) do open_derived[format] = documents_as(format).open end
		ways[#ways + 1] = parts.new_pdf_viewer(o.types)
		-- A chat that is too large to be shown as text.
		local large_chat = { id = "document", supported_type_name = "files.file.File", open = function(around, hear)
			local size = around.viewed_part.value.size_bytes
			if type(size) ~= "number" or size <= open_text.MOST_BYTES then return hear(nil) end
			chat.offers(around, "", function(is) if is then chat.open(around, hear) else hear(nil) end end)
		end, create_thumbnail = nil } --: is(large_chat, way.Viewer)
		ways[#ways + 1] = derived.ahead(large_chat, { jsonl = true })
		ways[#ways + 1] = derived.ahead(also.new(text_way, { alternative_views = { card, chat }, return_action_id = "as_text" }), { json = true, jsonl = true })
		-- After the text view, so that a text isn't tried as an archive each time it opens.
		ways[#ways + 1] = o.parts.create_archive_viewer(o.shared_folder_address, folder_way)
		for _, settings_viewer in ipairs(o.settings_viewers) do ways[#ways + 1] = settings_viewer end
		ways[#ways + 1] = unknown()
		told(ways, "")
	end)
end

return M
