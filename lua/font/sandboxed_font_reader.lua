-- Reads and draws a font file in a sandboxed process, with HarfBuzz and the program's own layout. font.font_reader sends the requests, and
-- validates all answers, because a malicious file may have taken over this process.
--
-- A request is a text with a command, and numbers. An answer is a list of numbers, and for some commands data at the start of the shared
-- memory. Faces and glyphs are numbered from 0. "doubles" is the number of doubles in the shared memory.
--   "open" file_size -> 1, face count; or 0, NO_FONT or FAILED
--   "face" index -> byte count of the JSON object that font.font_face parses. Selects the face for all other commands, with the defaults of
--     its axes and features.
--   "names" -> byte count of a JSON list with the names of the faces, or as many as can be read in SLICE_MS
--   "axis TAG" value * 65536, "feature TAG" value -> nothing. TAG is the tag in hexadecimal digits.
--   "usual" -> nothing. Resets all axes and features to their defaults.
--   "text TEXT" is_first -> nothing. TEXT is UTF-8 in hexadecimal digits. It's appended to the previous text, unless is_first is 1.
--   "lay" size, width -> glyph count, height, doubles. Lays out the text in lines that fit into the width, all in 64ths of a pixel. The
--     data is the ID of each glyph and the x and y of its origin, in pixels from the top left, then outlines.
--   "characters" first, count -> count, doubles. Lists characters of the face in the order of their code points: at least one, and as many
--     as can be read in SLICE_MS. The data is the code point and the glyph of each, then outlines.
--   "forget" -> nothing. Makes the process send all outlines again.
--   "color" glyph, size, color -> width, height, left, top; or 0 if it can't be drawn. Draws a glyph with colors at `size` pixels per em,
--     with the text color 0xAARRGGBB. The data is its premultiplied pixels. left and top are their position from the origin, with y
--     pointing up.
--
-- Outlines are only sent for glyphs that weren't sent since the last "face", "axis", "usual" or "forget". The data is the number of glyphs,
-- and for each its ID and the number of its contours, or COLORED; for each contour the number of its points; for each point x, y and its
-- kind, as in text.harfbuzz, in font units.
local brotli = require("brotli")
local child = require("sandboxed_process.child")
local c_harfbuzz = require("c.harfbuzz")
local font_file = require("text.font_file")
local font_names = require("text.font_names")
local hash = require("web.hash")
local fonts = require("text.fonts")
local harfbuzz = require("text.harfbuzz")
local inflate = require("inflate")
local json = require("web.json")
local layouts = require("text.layout")
local memories = require("bind.memory")
local outline = require("text.glyph_rasterizer")
local paint = require("text.color_glyphs")
local png = require("draw.png_decoder")
local samples = require("font.samples")
local tables_of = require("font.tables")
local woff = require("font.woff")
local woff2 = require("font.woff2")

--: System = child.ModulePlatform({ harfbuzz = c_harfbuzz.Library })
-- list: A list with only this face, at the current axes and features, or nil until it's needed.
-- ranges: The first and last code point of each range. count: The number of characters. sent_glyphs: The glyphs whose outlines were sent.
--: SelectedFace = { index = Number, tables = font_file.FontTablesByTag, face = fonts.Face, list = Optional(fonts.FontList), ranges = List(Number), count = Number, sent_glyphs = Set(Number) }
--: local Json = json.Json
--: extends(fonts.FontList, layouts.LayoutFonts)

local NO_FONT, FAILED = 1, 2
local COLORED = -1
local SLICE_MS = 20
-- Limits against malicious files: the points of a glyph, the doubles of an answer, the bytes of a text and of a name, and the pixels of a
-- glyph's side.
local MAX_GLYPH_POINTS, MAX_DOUBLES, MAX_TEXT_BYTES, MAX_NAME_BYTES, MAX_GLYPH_SIDE_PX = 2 ^ 17, 2 ^ 22, 2 ^ 14, 2 ^ 14, 1024
-- The largest compressed file, in bytes, because it has to be read as a whole.
local MAX_COMPRESSED_BYTES = 2 ^ 27
-- RFC 7932, appendix A.
local BROTLI_DICTIONARY_SIZE = 122784
local NAME = "font"

-- The name IDs of the texts in the description.
local SHOWN = { version = 5, manufacturer = 8, designer = 9, description = 10, license = 13, license_url = 14, copyright = 0 }
--: is(SHOWN, Map(String, Number))

local InMemory = {}
InMemory.__index = InMemory
function InMemory:read_at(start_offset, count)
	--: is(start_offset, Number); is(count, Number)
	local view = self.view
	if start_offset >= view:size() then return view:view(0, 0), nil end
	return view:view(start_offset, math.min(count, view:size() - start_offset)), nil
end
function InMemory:size() return self.view:size(), nil end
function InMemory:close() end
--: extends(InMemory, font_file.FontFile)
local function new_in_memory_file(view)
	--: is(view, memories.View)
	--: returns(font_file.FontFile)
	return setmetatable({ view = view }, InMemory)
end

local Film = {}
Film.__index = Film
function Film:read_at(start_offset, count)
	--: is(start_offset, Number); is(count, Number)
	local requested_count, read_count = math.max(0, math.min(count, self.count - start_offset)), 0
	local bytes = self.memory.Bytes(requested_count)
	while read_count < requested_count do
		local part_count = self.film.read(start_offset + read_count, bytes:subarray(read_count, requested_count - read_count))
		if not part_count or part_count == 0 then break end
		read_count = read_count + part_count
	end
	return bytes:view(0, read_count), nil
end
function Film:size() return self.count, nil end
function Film:close() end
--: extends(Film, font_file.FontFile)
local function new_input_font_file(memory, input_file, file_size)
	--: is(memory, memories.Memory); is(input_file, child.InputFile); is(file_size, Number)
	--: returns(font_file.FontFile)
	return setmetatable({ memory = memory, film = input_file, count = file_size }, Film)
end

local function create_request_preparer(platform)
	--: is(platform, System)
	--: returns(child.PrepareRequestHandler)
	local memory, shared_memory = platform.memory, platform.shared_memory
	local hb, inflater = harfbuzz(platform.libraries.harfbuzz, memory), inflate(memory)
	local outlines = outline(memory)
	local painter = paint(memory, outlines, png(memory, inflater))
	local file = nil --: is(file, Optional(font_file.FontFile))
	local faces, all_fonts = {}, nil --: is(faces, List(font_file.FontTablesByTag))
	local selected_face = nil --: is(selected_face, Optional(SelectedFace))
	local axes, features, text_to_lay_out = {}, {}, "" --: is(axes, Map(String, Number)); is(features, Map(String, Number)); is(text_to_lay_out, String)


	local function new_fonts()
		return fonts({ harfbuzz = hb, files = { open_file_for_reading = function() return file, nil end }, locale = "en", system_fonts = nil, home_folder_path = nil })
	end

	local function write_doubles(numbers)
		--: is(numbers, List(Number))
		--: returns()
		local doubles = memory.Doubles(math.max(1, #numbers))
		for i, value in ipairs(numbers) do doubles:set(i - 1, value) end
		if #numbers > 0 and not shared_memory.write(0, doubles:subarray(0, #numbers):bytes()) then error("the shared memory can't be written", 0) end
	end

	local function expect_selected_face()
		--: returns(SelectedFace)
		local face = selected_face
		if not face then error("no face is open", 0) end
		return face
	end
	-- The face with the axes and features that it has now.
	local function get_font_list(selected)
		--: is(selected, SelectedFace)
		--: returns(fonts.FontList)
		local known_list, font_store = selected.list, all_fonts
		if known_list then return known_list end
		if not font_store then error("no face is open", 0) end
		local face = font_store.load_face(NAME, selected.index, next(axes) and axes or nil, nil, next(features) and features or nil)
		if not face then error("the face can't be read", 0) end
		selected.face = face
		local list = font_store.create_font_list({ face }, { uses_system_fonts = false, primary = nil, last_resort_face = nil, weight = nil, user_selected_faces = nil, preferred_family_names = nil })
		selected.list = list
		return list
	end

	local function add_outlines(answer_numbers, selected, glyphs)
		--: is(answer_numbers, List(Number)); is(selected, SelectedFace); is(glyphs, List(Number))
		--: returns()
		local face, font = selected.face, selected.face.harfbuzz_font
		answer_numbers[#answer_numbers + 1] = 0
		local count_index, count = #answer_numbers, 0
		for _, glyph_id in ipairs(glyphs) do
			if not selected.sent_glyphs[glyph_id] and #answer_numbers < MAX_DOUBLES then
				selected.sent_glyphs[glyph_id], count = true, count + 1
				answer_numbers[#answer_numbers + 1] = glyph_id
				if face.has_color_glyphs and font:find_color_format(glyph_id) then
					answer_numbers[#answer_numbers + 1] = COLORED
				else
					local contours, points = font:get_outline(glyph_id) or {}, 0
					for _, contour in ipairs(contours) do points = points + #contour end
					if points > MAX_GLYPH_POINTS then contours = {} end
					answer_numbers[#answer_numbers + 1] = #contours
					for _, contour in ipairs(contours) do
						answer_numbers[#answer_numbers + 1] = #contour
						for _, point in ipairs(contour) do answer_numbers[#answer_numbers + 1], answer_numbers[#answer_numbers + 2], answer_numbers[#answer_numbers + 3] = point[1], point[2], point[3] end
					end
				end
			end
		end
		answer_numbers[count_index] = count
	end

	-- Returns the JSON object that font.font_face parses. Its texts are in English if the font has them.
	local function serialize_description(selected)
		--: is(selected, SelectedFace)
		--: returns(String)
		local hb_face, names, by_id = selected.face.harfbuzz_face, selected.face.harfbuzz_face:list_name_records(), {} --: is(by_id, Map(Number, String))
		for _, name in ipairs(names) do
			local is_english = name.language == "" or name.language:find("^en") ~= nil
			if name.text ~= "" and (is_english or not by_id[name.name_id]) then by_id[name.name_id] = name.text:sub(1, MAX_NAME_BYTES) end
		end
		local function to_valid_utf8(value)
			--: is(value, String)
			--: returns(String)
			return json.is_utf8(value) and value or value:gsub("[\128-\255]", "?")
		end
		local families, style, languages = font_names.read_names(hb_face, hb_face:read_table("OS/2"))
		local json_fields = { family = to_valid_utf8(families[1] or ""), style = to_valid_utf8(style), glyphs = hb_face.glyph_count, units = selected.face.units_per_em, ascender = selected.face.ascender, descender = selected.face.descender, characters = selected.count, is_incomplete = false }
		--: is(json_fields, Map(String, Json))
		for key, id in pairs(SHOWN) do
			local value = by_id[id]
			if value then json_fields[key] = to_valid_utf8(value) end
		end
		local file_size = file and file:size() or 0
		for _, table_of in pairs(selected.tables) do if table_of.file_offset + table_of.size > file_size then json_fields.is_incomplete = true end end
		local ranges, all_axes, styles, all_features = {}, {}, {}, {} --: is(ranges, List(Json)); is(all_axes, List(Json)); is(styles, List(Json)); is(all_features, List(Json))
		for i, value in ipairs(selected.ranges) do ranges[i] = value end
		local fvar = selected.tables.fvar and selected.tables.fvar:read_all_bytes()
		local variations = fvar and tables_of.read_variations(fvar) or { axes = {}, styles = {} } --: is(variations, tables_of.Variations)
		for i, axis in ipairs(hb_face:list_axes()) do
			local axis_record = variations.axes[i]
			all_axes[#all_axes + 1] = { discriminator = "object", fields = { tag = to_valid_utf8(axis.tag), name = to_valid_utf8(axis_record and by_id[axis_record.name] or ""), min = axis.min, default = axis.default, max = axis.max, is_hidden = axis_record ~= nil and axis_record.is_hidden } }
		end
		for _, named in ipairs(variations.styles) do
			local values = {} --: is(values, Map(String, Json))
			for i, value in ipairs(named.values) do
				local axis = variations.axes[i]
				if axis then values[to_valid_utf8(axis.tag)] = value end
			end
			styles[#styles + 1] = { discriminator = "object", fields = { name = to_valid_utf8(by_id[named.name] or ""), axes = { discriminator = "object", fields = values } } }
		end
		local lists = {} --: is(lists, List(memories.View))
		for _, tag in ipairs({ "GSUB", "GPOS" }) do
			local found = selected.tables[tag]
			local view = found and found:read_all_bytes()
			if view then lists[#lists + 1] = view end
		end
		for _, feature in ipairs(tables_of.list_features(lists)) do
			all_features[#all_features + 1] = { discriminator = "object", fields = { tag = to_valid_utf8(feature.tag), name = to_valid_utf8(feature.name and by_id[feature.name] or "") } }
		end
		json_fields.ranges, json_fields.axes, json_fields.styles, json_fields.features = { discriminator = "list", items = ranges }, { discriminator = "list", items = all_axes }, { discriminator = "list", items = styles }, { discriminator = "list", items = all_features }
		json_fields.sample, json_fields.letters = samples.get_sample_text(selected.ranges, languages), samples.get_sample_letters(selected.ranges, languages)
		return json.serialize({ discriminator = "object", fields = json_fields })
	end

	local function decode_hex(hex)
		--: is(hex, String)
		--: returns(String)
		if hex:find("[^%x]") or #hex % 2 ~= 0 then error("nobody asks that", 0) end
		return hash.bytes_from_hex(hex)
	end

	-- Brotli's, from the first readable file.
	local function read_brotli_dictionary()
		--: returns(Optional(String))
		local dictionary_file = platform.readable_files[1]
		if not dictionary_file then return nil end
		local compressed_bytes = memory.Bytes(dictionary_file.size)
		return dictionary_file.read(0, compressed_bytes) == dictionary_file.size and (inflater.decompress(compressed_bytes:text(0, dictionary_file.size), BROTLI_DICTIONARY_SIZE)) or nil
	end

	local function load_file(file_size)
		--: is(file_size, Number)
		--: returns(Number)
		local input_file = platform.input_file
		if not input_file then return NO_FONT end
		local font_source = new_input_font_file(memory, input_file, file_size)
		local head = font_source:read_at(0, 4)
		local tag = head and head:size() == 4 and head:text(0, 4) or ""
		if tag == "wOFF" or tag == "wOF2" then
			if file_size > MAX_COMPRESSED_BYTES then return FAILED end
			local bytes = font_source:read_at(0, file_size)
			if not bytes or bytes:size() ~= file_size then return FAILED end
			local unpacked = tag == "wOFF" and woff.unpack_woff(bytes, inflater) or tag == "wOF2" and woff2.unpack_woff2(bytes, brotli(memory, read_brotli_dictionary), memory) or nil
			if not unpacked then return FAILED end
			font_source = new_in_memory_file(memory.view(unpacked))
		end
		file, faces = font_source, font_file.list_face_tables(font_source)
		if #faces == 0 then return NO_FONT end
		all_fonts = new_fonts()
		return 0
	end

	local asked = {} --: is(asked, Map(String, Function({ List(Number), String }, { List(Number) })))
	asked.open = function(numbers)
		local failure = load_file(numbers[1] or 0)
		if failure ~= 0 then return { 0, failure } end
		return { 1, #faces }
	end
	asked.face = function(numbers)
		local index, font_store = numbers[1] or 0, all_fonts
		local tables = faces[index + 1]
		if not font_store or not tables then error("there is no such face", 0) end
		local face, error_message = font_store.load_face(NAME, index)
		if not face then error(error_message or "the face can't be read", 0) end
		local ranges, character_count = face.harfbuzz_face:list_code_point_ranges(), 0
		for i = 1, #ranges, 2 do character_count = character_count + (ranges[i + 1] or 0) - (ranges[i] or 0) + 1 end
		axes, features = {}, {}
		local new_selected = { index = index, tables = tables, face = face, list = nil, ranges = ranges, count = character_count, sent_glyphs = {} } --: is(new_selected, SelectedFace)
		selected_face = new_selected
		local text = serialize_description(new_selected)
		local json_bytes = memory.Bytes(#text)
		json_bytes:write_string(0, text)
		if not shared_memory.write(0, json_bytes) then error("the shared memory can't be written", 0) end
		return { #text }
	end
	asked.names = function()
		local font_store, end_ms, names = all_fonts, platform.now_ms() + SLICE_MS, {} --: is(names, List(Json))
		if not font_store then error("no file is open", 0) end
		for i = 1, #faces do
			local face = font_store.load_face(NAME, i - 1)
			local name = face and font_store.get_display_name(face) or ""
			names[i] = json.is_utf8(name) and name or ""
			if platform.now_ms() >= end_ms then break end
		end
		local text = json.serialize({ discriminator = "list", items = names })
		local json_bytes = memory.Bytes(#text)
		json_bytes:write_string(0, text)
		if not shared_memory.write(0, json_bytes) then error("the shared memory can't be written", 0) end
		return { #text }
	end
	local function discard_font_list(is_outline)
		--: is(is_outline, Boolean)
		--: returns()
		local selected = expect_selected_face()
		selected.list = nil
		if is_outline then selected.sent_glyphs = {} end
	end
	asked.axis = function(numbers, hex)
		axes[decode_hex(hex)] = (numbers[1] or 0) / 65536
		discard_font_list(true)
		return {}
	end
	asked.feature = function(numbers, hex)
		features[decode_hex(hex)] = numbers[1] or 0
		discard_font_list(false)
		return {}
	end
	asked.usual = function()
		axes, features = {}, {}
		discard_font_list(true)
		return {}
	end
	asked.forget = function()
		expect_selected_face().sent_glyphs = {}
		return {}
	end
	asked.text = function(numbers, hex)
		text_to_lay_out = (numbers[1] == 1 and "" or text_to_lay_out) .. decode_hex(hex)
		if #text_to_lay_out > MAX_TEXT_BYTES then error("the text is too long", 0) end
		return {}
	end
	asked.lay = function(numbers)
		local selected, size, width = expect_selected_face(), (numbers[1] or 0) / 64, (numbers[2] or 0) / 64
		if not (size > 0 and width > 0) then error("nobody asks that", 0) end
		local layout = layouts.create_layout(text_to_lay_out, { fonts = get_font_list(selected), size = size, alignment = "start" })
		layout:set_width(width)
		local answer_numbers, glyph_ids, glyph_count = {}, {}, 0 --: is(answer_numbers, List(Number)); is(glyph_ids, List(Number))
		for _, line in ipairs(layout.lines) do
			for _, run in ipairs(line.glyph_runs) do
				local pen = line.x + run.x
				for _, glyph in ipairs(run.glyphs) do
					local shift = glyph.drawing_offset
					glyph_count = glyph_count + 1
					glyph_ids[glyph_count] = glyph.glyph_id
					answer_numbers[#answer_numbers + 1], answer_numbers[#answer_numbers + 2], answer_numbers[#answer_numbers + 3] = glyph.glyph_id, pen + (shift and shift.x or 0), line.baseline + (shift and shift.y or 0)
					pen = pen + glyph.advance
				end
			end
		end
		add_outlines(answer_numbers, selected, glyph_ids)
		write_doubles(answer_numbers)
		return { glyph_count, math.ceil(layout.height * 64), #answer_numbers }
	end
	asked.characters = function(numbers)
		local selected, first_index, requested_count = expect_selected_face(), numbers[1] or 0, numbers[2] or 0
		get_font_list(selected)
		local font, end_ms = selected.face.harfbuzz_font, platform.now_ms() + SLICE_MS
		local answer_numbers, glyph_ids, preceding_count = {}, {}, 0 --: is(answer_numbers, List(Number)); is(glyph_ids, List(Number))
		for i = 1, #selected.ranges, 2 do
			local first_code_point, last_code_point = selected.ranges[i] or 0, selected.ranges[i + 1] or -1
			for code_point = first_code_point + math.max(0, first_index - preceding_count), last_code_point do
				if #glyph_ids >= requested_count or #glyph_ids > 0 and platform.now_ms() >= end_ms then break end
				local glyph_id = font:find_glyph(code_point) or 0
				glyph_ids[#glyph_ids + 1] = glyph_id
				answer_numbers[#answer_numbers + 1], answer_numbers[#answer_numbers + 2] = code_point, glyph_id
			end
			preceding_count = preceding_count + last_code_point - first_code_point + 1
			if #glyph_ids >= requested_count then break end
		end
		add_outlines(answer_numbers, selected, glyph_ids)
		write_doubles(answer_numbers)
		return { #glyph_ids, #answer_numbers }
	end
	asked.color = function(numbers)
		local selected, glyph_id, size, color = expect_selected_face(), numbers[1] or 0, numbers[2] or 0, numbers[3] or 0
		if size < 1 or size > MAX_GLYPH_SIDE_PX then error("nobody asks that", 0) end
		local extents = selected.face.harfbuzz_font:get_glyph_extents(glyph_id)
		-- As text.color_glyphs makes room for it.
		local scale = size / selected.face.units_per_em
		if extents and (math.abs(extents.width) * scale > MAX_GLYPH_SIDE_PX * 4 or math.abs(extents.height) * scale > MAX_GLYPH_SIDE_PX * 4) then return { 0 } end
		local image = painter.create_color_bitmap(selected.face, glyph_id, size, 0, color)
		local pixels = image and image.color_pixels
		if not image or not pixels or image.width == 0 or image.height == 0 then return { 0 } end
		if not shared_memory.write(0, pixels:bytes()) then error("the shared memory can't be written", 0) end
		return { image.width, image.height, image.left, image.top }
	end

	local function prepare()
		-- LuaJIT makes the memory that C calls it through with the first such function, which a locked process can't. No glyph is drawn.
		local font = hb.create_font(hb.create_face_from_tables({}), 1000)
		font:get_outline(0)
		font:list_paint_operations(0, 0)
		return function(numbers, text)
			--: is(numbers, List(Number)); is(text, String)
			local command, argument = text:match("^(%l+) ?(.*)$")
			local answer = asked[command or ""]
			if not answer then error("nobody asks that", 0) end
			return answer(numbers, argument or ""), ""
		end
	end
	--: is(prepare, child.PrepareRequestHandler)
	return prepare
end
return create_request_preparer
