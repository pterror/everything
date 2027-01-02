-- Opens font files. Each is read by a sandboxed process of its own (font.sandboxed_font_reader), which can only access that file. All its
-- answers are validated here, because a malicious file may have taken over the process.
local contents = require("web.json")
local faces = require("font.font_face")
local files = require("files.file_system")
local harfbuzz = require("text.harfbuzz")
local memories = require("bind.memory")
local message = require("sandboxed_process.message")
local pixel_images = require("draw.pixel_image")
local processes = require("sandboxed_process.process")
local values = require("web.json_validation")
local hash = require("web.hash")

local M = {}

-- Limits for the CPU time of all threads of the process: until it's ready, for a whole file or face, and for one text.
local START_MS, OPEN_MS, TEXT_MS = 20000, 20000, 10000
-- Limits for the address space of the process, and for the shared memory with its answer, in bytes.
local MAX_ADDRESS_SPACE_BYTES, MAX_SHARED_MEMORY_BYTES = 2 ^ 30, 2 ^ 26
local MAX_FACES, MAX_DOUBLES, MAX_JSON_BYTES, MAX_IMAGE_SIDE_PX = 10000, 2 ^ 23, 2 ^ 24, 8192
-- The largest coordinate that is accepted, in font units or pixels.
local MAX_COORDINATE = 1e7
-- The number of outlines after which all are discarded. A CJK font has 60,000 glyphs.
local MAX_LOADED_OUTLINES = 4000
-- TEXT_CHUNK_BYTES: Bytes of text in one request. Their hexadecimal digits have to fit into a message. MAX_TEXT_BYTES: Bytes of a whole
-- text.
local TEXT_CHUNK_BYTES, MAX_TEXT_BYTES = 90, 2 ^ 14
-- As in font.sandboxed_font_reader.
local COLORED = -1
local INVALID_ANSWER = "its reader answered wrongly"

--: local Contour = harfbuzz.GlyphContour
-- contours: As in text.harfbuzz, in font units with y pointing up. Is nil for a glyph with colors, see draw_color_glyph.
--: GlyphOutline = { contours = Optional(List(Contour)) }
-- glyph_positions: Three numbers for each glyph: its ID, and the x and y of its origin in logical pixels from the top left.
--: LaidOutText = { height_px = Number, glyph_positions = List(Number) }
--: FontCharacter = { character_code_point = Number, character_glyph_id = Number }
-- left_px, top_px: The position of the image relative to the origin of the glyph, with y pointing up.
--: ColorGlyphImage = { image = pixel_images.PixelImage, left_px = Number, top_px = Number }
-- All functions with a callback call it with nil and an error message on failure, unless noted otherwise. After
-- close_font, no pending request calls its callback.
--
-- face_count: Faces are numbered from 1.
-- read_face_names(callback): Passes the names of the faces, including their styles, or as many as were read in a short time. Passes an
--   empty list on failure.
-- select_face(index, callback): Makes all other functions use this face, with the defaults of its axes and features. Also passes the text
--   that font.font_face parses, as the third argument.
-- set_axes_and_features(axes, features): Sets values by tag. All others get their defaults.
-- lay_out_text(text, size, width, callback): Breaks the text into lines that fit into the width. Both are in logical pixels.
-- read_characters(first_index, max_count, callback): Passes at least one character, in the order of the code points.
-- get_glyph_outline(glyph_id): Returns what lay_out_text and read_characters have loaded so far, or nil. After
--   set_axes_and_features, it returns the previous outlines until one of them has loaded new ones, which are other objects.
-- draw_color_glyph(glyph_id, size, text_color, callback): Draws a glyph with colors at `size` device pixels per em. text_color: 0xAARRGGBB.
--   Passes nil without a message on failure.
--: OpenedFont = {
--:   face_count = Number,
--:   read_face_names = Function({ Function({ List(String) }, {}) }, {}),
--:   select_face = Function({ Number, Function({ Optional(faces.FaceDescription), Optional(String), Optional(String) }, {}) }, {}),
--:   set_axes_and_features = Function({ Map(String, Number), Map(String, Number) }, {}),
--:   lay_out_text = Function({ String, Number, Number, Function({ Optional(LaidOutText), Optional(String) }, {}) }, {}),
--:   read_characters = Function({ Number, Number, Function({ Optional(List(FontCharacter)), Optional(String) }, {}) }, {}),
--:   get_glyph_outline = Function({ Number }, { Optional(GlyphOutline) }),
--:   draw_color_glyph = Function({ Number, Number, Number, Function({ Optional(ColorGlyphImage) }, {}) }, {}),
--:   close_font = Function({}, {}),
--: }
--: FontReader = { open_font_file = Function({ String, Function({ Optional(OpenedFont), Optional(String) }, {}) }, {}) }
--: FontReaderOptions = {
--:   start_sandboxed_process = Function({ processes.SandboxedProcessOptions }, { Optional(processes.SandboxedProcess), Optional(String) }),
--:   files = files.FileSystem,
--:   memory = memories.Memory,
--:   program_folder_path = String,
--:   schedule = Function({ Function({}, {}), Optional(Number) }, {}),
--:   now_ms = Function({}, { Number }),
--: }
--: is_data_type(FontReaderOptions)

local function hex(text)
	--: is(text, String)
	--: returns(String)
	return (hash.hex_from_bytes(text))
end

local function new_font(options, process, file, face_count)
	--: is(options, FontReaderOptions); is(process, processes.SandboxedProcess); is(file, files.OpenFile); is(face_count, Number)
	--: returns(OpenedFont)
	local memory = options.memory
	local is_closed = false
	local outline_by_glyph_id, loaded_outline_count, sent_axes, sent_features = {}, 0, {}, {} --: is(outline_by_glyph_id, Map(Number, GlyphOutline)); is(sent_axes, Map(String, Number)); is(sent_features, Map(String, Number))
	local sent_text = nil --: is(sent_text, Optional(String))

	-- take(numbers): Gets the answer, and raises an error if it's invalid.
	local function ask(numbers, text, max_cpu_ms, read_answer, on_failure)
		--: is(numbers, List(Number)); is(text, String); is(max_cpu_ms, Number); is(read_answer, Function({ List(Number) }, {})); is(on_failure, Function({ String }, {}))
		--: returns()
		process:send_request(numbers, text, max_cpu_ms, function(answer, error_message)
			--: is(answer, Optional(message.Message)); is(error_message, Optional(String))
			if is_closed then return end
			if not answer then return on_failure(error_message or "it can't be read") end
			local ok, answer_error = pcall(function()
				read_answer(answer.numbers)
			end)
			if not ok then on_failure(answer_error) end
		end)
	end
	local function send_without_answer(numbers, text)
		--: is(numbers, List(Number)); is(text, String)
		--: returns()
		process:send_request(numbers, text, TEXT_MS, function() end)
	end

	local function read_doubles(double_count)
		--: is(double_count, Number)
		--: returns(memories.Doubles)
		if not (double_count >= 0 and double_count <= MAX_DOUBLES) then error(INVALID_ANSWER, 0) end
		local numbers = memory.Doubles(math.max(1, double_count))
		if double_count > 0 and not process:read_from_shared_memory(0, numbers:subarray(0, double_count):bytes()) then error(INVALID_ANSWER, 0) end
		return numbers
	end

	local function read_outlines(outline_numbers, offset, end_offset)
		--: is(outline_numbers, memories.Doubles); is(offset, Number); is(end_offset, Number)
		--: returns()
		local function number()
			--: returns(Number)
			if offset >= end_offset then error(INVALID_ANSWER, 0) end
			offset = offset + 1
			return faces.expect_finite(outline_numbers:get(offset - 1), MAX_COORDINATE)
		end
		for _ = 1, number() do
			local glyph_id, contour_count = number(), number()
			if contour_count == COLORED then
				local outline = { contours = nil } --: is(outline, GlyphOutline)
				outline_by_glyph_id[glyph_id] = outline
			else
				local contours = {} --: is(contours, List(Contour))
				for i = 1, contour_count do
					local contour, control_point_count = {}, 0 --: is(contour, Contour)
					for k = 1, number() do
						local x, y, kind = number(), number(), number()
						local is_on_curve = kind == 1 or kind == 3
						-- One control point of a quadratic curve or two of a cubic one lie between points on the curve.
						if not is_on_curve and kind ~= 0 and kind ~= 2 or k == 1 and not is_on_curve then error(INVALID_ANSWER, 0) end
						if is_on_curve then
							if control_point_count == 1 then error(INVALID_ANSWER, 0) end
							control_point_count = 0
						elseif kind == 0 then
							if control_point_count ~= 0 then error(INVALID_ANSWER, 0) end
							control_point_count = 3
						else
							if control_point_count > 1 then error(INVALID_ANSWER, 0) end
							control_point_count = control_point_count + 1
						end
						contour[k] = { x, y, kind }
					end
					if control_point_count == 1 then error(INVALID_ANSWER, 0) end
					contours[i] = contour
				end
				local outline = { contours = contours } --: is(outline, GlyphOutline)
				outline_by_glyph_id[glyph_id] = outline
			end
			loaded_outline_count = loaded_outline_count + 1
		end
	end
	-- Call this between two requests, because the process only sends outlines that it hasn't sent since the last "forget".
	local function discard_outlines_if_many()
		--: returns()
		if loaded_outline_count < MAX_LOADED_OUTLINES then return end
		outline_by_glyph_id, loaded_outline_count = {}, 0
		send_without_answer({}, "forget")
	end

	local own = { face_count = face_count, read_face_names = function(callback)
		ask({}, "names", OPEN_MS, function(numbers)
			local size, names = numbers[1] or 0, {} --: is(names, List(String))
			if not (size > 0 and size <= MAX_JSON_BYTES) then error(INVALID_ANSWER, 0) end
			local json_bytes = memory.Bytes(size)
			if not process:read_from_shared_memory(0, json_bytes) then error(INVALID_ANSWER, 0) end
			for i, one in ipairs(values.expect_items((contents.parse(json_bytes:text(0, size))))) do if i <= face_count then names[i] = values.expect_text(one) end end
			callback(names)
		end, function() callback({}) end)
	end, select_face = function(index, callback)
		ask({ index - 1 }, "face", OPEN_MS, function(numbers)
			local size = numbers[1] or 0
			if not (size > 0 and size <= MAX_JSON_BYTES) then error(INVALID_ANSWER, 0) end
			local json_bytes = memory.Bytes(size)
			if not process:read_from_shared_memory(0, json_bytes) then error(INVALID_ANSWER, 0) end
			local text = json_bytes:text(0, size)
			local face = faces.parse_face_description(text)
			outline_by_glyph_id, loaded_outline_count, sent_axes, sent_features = {}, 0, {}, {}
			callback(face, nil, text)
		end, function(error_message) callback(nil, error_message, nil) end)
	end, set_axes_and_features = function(axes, features)
		local is_axis, is_feature = false, false
		for tag, value in pairs(axes) do is_axis = is_axis or sent_axes[tag] ~= value end
		for tag in pairs(sent_axes) do is_axis = is_axis or axes[tag] == nil end
		for tag, value in pairs(features) do is_feature = is_feature or sent_features[tag] ~= value end
		for tag in pairs(sent_features) do is_feature = is_feature or features[tag] == nil end
		if not is_axis and not is_feature then return end
		sent_axes, sent_features = {}, {}
		send_without_answer({}, "usual")
		for tag, value in pairs(axes) do
			sent_axes[tag] = value
			send_without_answer({ math.floor(value * 65536 + 0.5) }, "axis " .. hex(tag))
		end
		for tag, value in pairs(features) do
			sent_features[tag] = value
			send_without_answer({ value }, "feature " .. hex(tag))
		end
	end, lay_out_text = function(text, size, width, callback)
		if #text > MAX_TEXT_BYTES then return callback(nil, "the text is too long") end
		if text ~= sent_text then
			sent_text = text
			for at = 1, math.max(1, #text), TEXT_CHUNK_BYTES do send_without_answer({ at == 1 and 1 or 0 }, "text " .. hex(text:sub(at, at + TEXT_CHUNK_BYTES - 1))) end
		end
		ask({ math.floor(size * 64 + 0.5), math.floor(width * 64) }, "lay", TEXT_MS, function(numbers)
			local glyph_count, height, double_count = numbers[1] or -1, numbers[2] or -1, numbers[3] or -1
			if glyph_count < 0 or height < 0 or glyph_count * 3 > double_count then error(INVALID_ANSWER, 0) end
			local answer_numbers, glyph_positions = read_doubles(double_count), {} --: is(glyph_positions, List(Number))
			for i = 0, glyph_count * 3 - 1 do glyph_positions[i + 1] = faces.expect_finite(answer_numbers:get(i), MAX_COORDINATE) end
			read_outlines(answer_numbers, glyph_count * 3, double_count)
			callback({ height_px = faces.expect_finite(height / 64, MAX_COORDINATE), glyph_positions = glyph_positions }, nil)
			discard_outlines_if_many()
		end, function(error_message) callback(nil, error_message) end)
	end, read_characters = function(first_index, max_count, callback)
		ask({ first_index - 1, max_count }, "characters", TEXT_MS, function(numbers)
			local returned_count, double_count = numbers[1] or -1, numbers[2] or -1
			if returned_count < 1 or returned_count > max_count or returned_count * 2 > double_count then error(INVALID_ANSWER, 0) end
			local answer_numbers, characters = read_doubles(double_count), {} --: is(characters, List(FontCharacter))
			for i = 0, returned_count - 1 do
				local code_point = answer_numbers:get(i * 2)
				if not (code_point >= 0 and code_point <= 0x10FFFF and code_point % 1 == 0) then error(INVALID_ANSWER, 0) end
				characters[i + 1] = { character_code_point = code_point, character_glyph_id = faces.expect_finite(answer_numbers:get(i * 2 + 1), MAX_COORDINATE) }
			end
			read_outlines(answer_numbers, returned_count * 2, double_count)
			callback(characters, nil)
			discard_outlines_if_many()
		end, function(error_message) callback(nil, error_message) end)
	end, get_glyph_outline = function(glyph_id) return outline_by_glyph_id[glyph_id] end, draw_color_glyph = function(glyph_id, size, color, callback)
		ask({ glyph_id, size, color }, "color", TEXT_MS, function(numbers)
			local width, height, left, top = numbers[1] or 0, numbers[2] or 0, numbers[3] or 0, numbers[4] or 0
			if width == 0 then return callback(nil) end
			if not (width > 0 and height > 0 and width <= MAX_IMAGE_SIDE_PX and height <= MAX_IMAGE_SIDE_PX and math.abs(left) <= MAX_IMAGE_SIDE_PX and math.abs(top) <= MAX_IMAGE_SIDE_PX) then error(INVALID_ANSWER, 0) end
			local pixels = memory.UInt32s(width * height)
			if not process:read_from_shared_memory(0, pixels:bytes()) then error(INVALID_ANSWER, 0) end
			callback({ image = { pixels = pixels, width = width, height = height }, left_px = left, top_px = top })
		end, function() callback(nil) end)
	end, close_font = function()
		if is_closed then return end
		is_closed = true
		process:close()
		file:close()
	end }
	--: is(own, OpenedFont)
	return own
end

function M.create_font_reader(options)
	--: is(options, FontReaderOptions)
	--: returns(FontReader)
	local reader = { open_font_file = function(path, callback)
		local file, error_message = options.files.open_file_for_reading(path)
		if not file then return callback(nil, error_message or "it can't be read") end
		local opened_file = file
		local size = opened_file:size()
		local process_options = { module_folder_path = options.program_folder_path .. "/lua/", module_name = "font/sandboxed_font_reader", libraries = { "harfbuzz" }, input_file = opened_file, readable_file_paths = { options.program_folder_path .. "/data/brotli/dictionary.bin.gz" }, limits = { max_memory_bytes = MAX_ADDRESS_SPACE_BYTES, max_shared_memory_bytes = MAX_SHARED_MEMORY_BYTES }, max_start_cpu_ms = START_MS }
		--: is(process_options, processes.SandboxedProcessOptions)
		local process, process_error_message = nil, nil --: is(process, Optional(processes.SandboxedProcess)); is(process_error_message, Optional(String))
		if size then process, process_error_message = options.start_sandboxed_process(process_options) end
		if not process then
			opened_file:close()
			return callback(nil, process_error_message or "it can't be read")
		end
		local started_process = process
		started_process:send_request({ size or 0 }, "open", OPEN_MS, function(answer, request_error_message)
			--: is(answer, Optional(message.Message)); is(request_error_message, Optional(String))
			local numbers = answer and answer.numbers
			local count = numbers and numbers[2] or 0
			if numbers and numbers[1] == 1 and count >= 1 and count <= MAX_FACES then return callback(new_font(options, started_process, opened_file, count), nil) end
			started_process:close()
			opened_file:close()
			if not numbers then return callback(nil, request_error_message or "its reader failed") end
			callback(nil, "it isn't a font file, or it's damaged")
		end)
	end }
	--: is(reader, FontReader)
	return reader
end

return M
