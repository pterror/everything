-- Compose files (XCompose(5), text format v1) and the state machine for Compose sequences and dead keys. Follows src/compose in
-- libxkbcommon.
-- The names in parentheses are its functions.
--
-- As in libxkbcommon, a locale that compose.dir doesn't contain uses the file of en_US.UTF-8.
local keysyms = require("input.keysyms")
local utf8 = require("unicode.utf8")

-- The X locale data.
-- locale_folder: Contains compose.dir, locale.alias and <locale>/Compose. Is %S in Compose files.
-- read_locale_file: Takes paths relative to locale_folder.
local LocaleDataSource = {} --: is_interface(LocaleDataSource)
LocaleDataSource.locale_folder = {} --: is_interface_field(LocaleDataSource.locale_folder, String)
function LocaleDataSource.read_locale_file(relative_path)
	--: is(relative_path, String)
	--: returns(Optional(String))
end
-- locale_name: A POSIX locale name. home_folder: %H in Compose files.
--: ComposeParseOptions = { locale_name = String, locale_data = Optional(LocaleDataSource), home_folder = Optional(String), read_file = Function({ String }, { Optional(String) }) }
--: is_data_type(ComposeParseOptions)
-- token_type: "keysym" (<name>), ":", "!", "~", "string", "ident", "include" or "error".
--: ComposeToken = { token_type = String, token_text = String }
-- What follows a keysym in a sequence: next_nodes by keysym, or the result if the sequence is complete.
--: SequenceNode = { next_nodes = Optional(Map(Number, SequenceNode)), result_text = Optional(String), result_keysym = Optional(Number) }
--: ComposeTable = { first_nodes = Map(Number, SequenceNode) }

local M = {}

local MAX_SEQUENCE_LENGTH, MAX_INCLUDE_DEPTH, MAX_RESULT_BYTES, MAX_ERROR_COUNT = 10, 5, 255, 10
local FALLBACK_LOCALE = "en_US.UTF-8"

-- Finds the name on one side of a file with lines "left: right", and returns the other side (resolve_name).
-- is_reversed: Searches the right side.
local function find_mapped_name(locale_data, file_name, name, is_reversed)
	--: is(locale_data, Optional(LocaleDataSource))
	local file_text = locale_data and locale_data.read_locale_file(file_name)
	if not file_text then return nil end
	for line in file_text:gmatch("[^\n]+") do
		local left, right = line:match("^[ \t\r\f\v]*([^ \t\r\f\v:#][^ \t\r\n\f\v:]*):?[ \t\r\f\v]*([^ \t\r\n\f\v]*)")
		if left then
			if is_reversed then
				if right == name then return left end
			elseif left == name then
				return right
			end
		end
	end
end

-- Applies locale.alias. Changes other codesets to UTF-8, since only Compose files in UTF-8 can be read.
local function resolve_locale(locale_data, locale_name)
	--: is(locale_name, String)
	--: returns(String)
	local resolved_name = find_mapped_name(locale_data, "locale.alias", locale_name, false) or locale_name
	local codeset = resolved_name:match("^[^.@]*%.([^@]*)")
	if codeset and codeset:lower():gsub("[^%w]", "") ~= "utf8" then
		resolved_name = resolved_name:gsub("%.[^@]*", ".UTF-8", 1)
		resolved_name = find_mapped_name(locale_data, "locale.alias", resolved_name, false) or resolved_name
	end
	return resolved_name
end

-- See get_locale_compose_file_path.
local function find_compose_file_of_resolved_locale(locale_data, locale_name)
	--: is(locale_data, LocaleDataSource)
	--: returns(Optional(String))
	if locale_name == "C" then locale_name = FALLBACK_LOCALE end
	local relative_path = find_mapped_name(locale_data, "compose.dir", locale_name, true)
		or find_mapped_name(locale_data, "compose.dir", FALLBACK_LOCALE, true)
	if not relative_path then return nil end
	if relative_path:sub(1, 1) == "/" then return relative_path end
	return locale_data.locale_folder .. "/" .. relative_path
end

-- Returns the path of the locale's Compose file.
function M.find_locale_compose_file(locale_data, locale_name)
	--: is(locale_data, LocaleDataSource); is(locale_name, String)
	--: returns(Optional(String))
	return find_compose_file_of_resolved_locale(locale_data, resolve_locale(locale_data, locale_name))
end

local MODIFIER_NAMES = { Shift = true, Ctrl = true, Alt = true, Meta = true, Lock = true, Caps = true }

local function is_valid_utf8(text)
	--: is(text, String)
	--: returns(Boolean)
	local position = 1
	local first_byte = text:byte(1)
	while first_byte do
		local byte_count, min_byte, max_byte = utf8.get_utf8_sequence_length_and_second_byte_range(first_byte)
		if not byte_count then return false end
		for continuation_position = position + 1, position + byte_count - 1 do
			local continuation_byte = text:byte(continuation_position)
			if not continuation_byte or continuation_byte < min_byte or continuation_byte > max_byte then return false end
			min_byte, max_byte = 0x80, 0xbf
		end
		position = position + byte_count
		first_byte = text:byte(position)
	end
	return true
end

-- start_position: After the opening quote. Returns the text, or nil if the literal is invalid, and the position after the closing quote.
local function read_string_literal(line, start_position)
	--: is(line, String)
	--: returns(Optional(String), Number)
	local parts, position = {}, start_position
	while true do
		local special_position = line:find('[\\"]', position)
		if not special_position then return nil, #line + 1 end
		if special_position > position then parts[#parts + 1] = line:sub(position, special_position - 1) end
		if line:byte(special_position) == 34 then
			local text = table.concat(parts)
			if not is_valid_utf8(text) then return nil, special_position + 1 end
			return text, special_position + 1
		end
		local escaped_character = line:sub(special_position + 1, special_position + 1)
		if escaped_character == "\\" or escaped_character == '"' then
			parts[#parts + 1] = escaped_character
			position = special_position + 2
		else
			-- Up to two hexadecimal or four octal digits. In unknown escape sequences, only the backslash is ignored.
			local is_hex = escaped_character == "x" or escaped_character == "X"
			local digits_start = is_hex and special_position + 2 or special_position + 1
			local _, digits_end = line:find(is_hex and "^%x%x?" or "^[0-7][0-7]?[0-7]?[0-7]?", digits_start)
			local byte_value = digits_end and tonumber(line:sub(digits_start, digits_end), is_hex and 16 or 8)
			if byte_value and byte_value > 0 and byte_value < 256 then parts[#parts + 1] = string.char(byte_value) end
			position = digits_end and digits_end + 1 or digits_start
		end
	end
end

local function add_token(tokens, token_type, token_text)
	--: is(tokens, List(ComposeToken))
	--: returns()
	tokens[#tokens + 1] = { token_type = token_type, token_text = token_text }
end

local function tokenize_line(line)
	--: is(line, String)
	--: returns(List(ComposeToken))
	local tokens, position, byte_count = {}, 1, #line
	--: is(tokens, List(ComposeToken))

	while true do
		position = line:match("^[ \t\r\f\v]+()", position) or position
		if position > byte_count then break end
		local first_byte = line:byte(position)
		if first_byte == 35 then break end -- #
		if first_byte == 60 then -- <
			local close_position = line:find(">", position + 1, true)
			if not close_position then
				add_token(tokens, "error", "")
				break
			end
			add_token(tokens, "keysym", line:sub(position + 1, close_position - 1))
			position = close_position + 1
		elseif first_byte == 58 then add_token(tokens, ":", "") position = position + 1
		elseif first_byte == 33 then add_token(tokens, "!", "") position = position + 1
		elseif first_byte == 126 then add_token(tokens, "~", "") position = position + 1
		elseif first_byte == 34 then
			local text, next_position = read_string_literal(line, position + 1)
			if not text then
				add_token(tokens, "error", "")
				break
			end
			add_token(tokens, "string", text)
			position = next_position
		else
			local word = line:match("^[A-Za-z_][A-Za-z0-9_]*", position)
			if not word then
				add_token(tokens, "error", "")
				break
			end
			add_token(tokens, word == "include" and "include" or "ident", word)
			position = position + #word
		end
	end
	return tokens
end

-- Returns the path in an include line, with its % sequences replaced, or nil if the line is invalid.
local function get_include_path(line, options)
	--: is(line, String)
	--: is(options, ComposeParseOptions)
	--: returns(Optional(String))
	local path_start = line:match("^%s*include%s*\"()")
	if not path_start then return nil end
	local parts, position = {}, path_start
	while true do
		local character = line:sub(position, position)
		if character == "" then return nil end
		if character == '"' then
			if not line:sub(position + 1):match("^%s*$") and not line:sub(position + 1):match("^%s*#") then return nil end
			return table.concat(parts)
		end
		if character == "%" then
			local expansion = line:sub(position + 1, position + 1)
			local expanded_text
			if expansion == "%" then expanded_text = "%"
			elseif expansion == "H" then expanded_text = options.home_folder
			elseif expansion == "L" then expanded_text = options.locale_data and find_compose_file_of_resolved_locale(options.locale_data, options.locale_name)
			elseif expansion == "S" then expanded_text = options.locale_data and options.locale_data.locale_folder end
			if not expanded_text then return nil end
			parts[#parts + 1] = expanded_text
			position = position + 2
		else
			parts[#parts + 1] = character
			position = position + 1
		end
	end
end

local function add_sequence(first_nodes, sequence_keysyms, result_text, result_keysym)
	--: is(first_nodes, Map(Number, SequenceNode))
	--: returns()
	local nodes = first_nodes
	for position, keysym in ipairs(sequence_keysyms) do
		local node = nodes[keysym]
		local next_nodes = position < #sequence_keysyms and node and node.next_nodes
		if not next_nodes then
			local new_node = { next_nodes = nil, result_text = result_text, result_keysym = result_keysym } --: is(new_node, SequenceNode)
			for later_position = #sequence_keysyms, position + 1, -1 do new_node = { next_nodes = { [sequence_keysyms[later_position] or 0] = new_node }, result_text = nil, result_keysym = nil } end
			nodes[keysym] = new_node
			return
		end
		nodes = next_nodes
	end
end

-- See parse. Returns false if the line contains an error. Sequences and results that are too long are ignored without an error.
local function add_productions_of_line(first_nodes, tokens)
	--: is(tokens, List(ComposeToken))
	--: returns(Boolean)
	local token_position, token_count = 1, #tokens
	while token_position <= token_count do
		local sequence_keysyms, result_text, result_keysym = {}, nil, nil
		-- [modifiers] <keysym>...
		while true do
			local token = tokens[token_position]
			if not token then return false end
			if token.token_type == ":" then
				if #sequence_keysyms == 0 then return true end
				token_position = token_position + 1
				break
			end
			if token.token_type == "ident" and token.token_text == "None" then
				token_position = token_position + 1
				token = tokens[token_position]
			elseif token.token_type == "!" or token.token_type == "~" or token.token_type == "ident" then
				while token and (token.token_type == "!" or token.token_type == "~" or token.token_type == "ident") do
					if token.token_type == "~" then
						token_position = token_position + 1
						token = tokens[token_position]
						if not token or token.token_type ~= "ident" then return false end
					end
					if token.token_type == "ident" and not MODIFIER_NAMES[token.token_text] then return false end
					token_position = token_position + 1
					token = tokens[token_position]
				end
			end
			if not token or token.token_type ~= "keysym" then return false end
			local keysym = keysyms.keysym_from_name(token.token_text)
			if not keysym or keysym == 0 then return false end
			if #sequence_keysyms >= MAX_SEQUENCE_LENGTH then return true end
			sequence_keysyms[#sequence_keysyms + 1] = keysym
			token_position = token_position + 1
		end
		-- A string, a keysym, or a string and a keysym.
		while true do
			local token = tokens[token_position]
			if not token then
				if result_text or result_keysym then add_sequence(first_nodes, sequence_keysyms, result_text, result_keysym) end
				return true
			end
			token_position = token_position + 1
			if token.token_type == "string" then
				if result_text or #token.token_text > MAX_RESULT_BYTES then return true end
				result_text = token.token_text
			elseif token.token_type == "ident" then
				local keysym = keysyms.keysym_from_name(token.token_text)
				if not keysym or keysym == 0 then return false end
				add_sequence(first_nodes, sequence_keysyms, result_text, keysym)
				break -- Another sequence can follow on the same line.
			else
				return false
			end
		end
	end
	return true
end

-- Returns an error message, or nil.
local function add_sequences_of_file(first_nodes, file_text, options, include_depth)
	--: is(file_text, String)
	--: is(options, ComposeParseOptions)
	--: returns(Optional(String))
	if file_text:sub(1, 3) == "\239\187\191" then file_text = file_text:sub(4) end
	local error_count = 0
	for line in file_text:gmatch("[^\n]*") do
		local tokens = tokenize_line(line)
		if tokens[1] and tokens[1].token_type == "include" then
			local path = get_include_path(line, options)
			if not path then
				error_count = error_count + 1
			else
				if include_depth >= MAX_INCLUDE_DEPTH then return "Compose include depth exceeded" end
				local included_text = options.read_file(path)
				if not included_text then return "cannot read included Compose file " .. path end
				local error_message = add_sequences_of_file(first_nodes, included_text, options, include_depth + 1)
				if error_message then return error_message end
			end
		else
			if not add_productions_of_line(first_nodes, tokens) then error_count = error_count + 1 end
		end
		if error_count > MAX_ERROR_COUNT then return "too many errors in Compose file" end
	end
	return nil
end

local ComposeState = {}
ComposeState.__index = ComposeState

-- Returns nil and an error message if the file can't be used.
function M.parse_compose_file(file_text, options)
	--: is(options, ComposeParseOptions)
	--: is(file_text, String)
	--: returns(Optional(ComposeTable), Optional(String))
	local resolved_options = { home_folder = options.home_folder, locale_data = options.locale_data, read_file = options.read_file, locale_name = resolve_locale(options.locale_data, options.locale_name) }
	--: is(resolved_options, ComposeParseOptions)
	local first_nodes = {}
	local error_message = add_sequences_of_file(first_nodes, file_text, resolved_options, 0)
	if error_message then return nil, error_message end
	return { first_nodes = first_nodes }
end

-- Dead keys without a Compose sequence work as in GTK 4.24 (gtk_check_algorithmically, no_sequence_matches and append_dead_key in
-- GtkIMContextSimple). Before a letter, they add their combining marks to it, starting with the last dead key. Before anything else, they
-- type their spacing forms and then the character of the other key, unless that is a space or a control character. Unlike GTK, this also
-- applies to the last few dead keys, from dead_lowline on.

-- The combining mark and the spacing form. Without a spacing form, a no-break space with the combining mark takes its place.
--: DeadKeyForms = { Optional(Number), Optional(Number) }
local DEAD_KEY_FORMS_BY_NAME = {
	grave = { 0x300, 0x60 }, acute = { 0x301, 0xb4 }, circumflex = { 0x302, 0x5e }, tilde = { 0x303, 0x7e },
	macron = { 0x304, 0xaf }, breve = { 0x306, 0x2d8 }, abovedot = { 0x307, nil }, diaeresis = { 0x308, 0xa8 },
	abovering = { 0x30a, 0x2da }, hook = { 0x309, 0x2c0 }, doubleacute = { 0x30b, 0x2dd }, caron = { 0x30c, 0x2c7 },
	cedilla = { 0x327, 0xb8 }, ogonek = { 0x328, 0x2db }, iota = { 0x345, 0x37a }, voiced_sound = { 0x3099, nil },
	semivoiced_sound = { 0x309a, nil }, belowdot = { 0x323, nil }, horn = { 0x31b, nil },
	stroke = { 0x335, nil }, abovecomma = { 0x313, 0x2bc }, abovereversedcomma = { 0x314, nil },
	doublegrave = { 0x30f, nil }, belowring = { 0x325, 0x2f3 }, belowmacron = { 0x331, 0x2cd },
	belowcircumflex = { 0x32d, nil }, belowtilde = { 0x330, nil }, belowbreve = { 0x32e, nil },
	belowdiaeresis = { 0x324, nil }, invertedbreve = { 0x32f, nil }, belowcomma = { 0x326, nil },
	lowline = { 0x332, 0x5f }, aboveverticalline = { 0x30d, 0x2c8 }, belowverticalline = { 0x329, 0x2cc },
	longsolidusoverlay = { 0x338, nil }, a = { 0x363, nil }, A = { 0x363, nil }, e = { 0x364, nil },
	E = { 0x364, nil }, i = { 0x365, nil }, I = { 0x365, nil }, o = { 0x366, nil }, O = { 0x366, nil },
	u = { 0x367, nil }, U = { 0x367, nil }, small_schwa = { 0x1dea, nil }, capital_schwa = { 0x1dea, nil },
	hamza = { 0x654, 0x621 },
}
--: is(DEAD_KEY_FORMS_BY_NAME, Map(String, DeadKeyForms))
local NO_FORMS = { nil, nil }
--: is(NO_FORMS, DeadKeyForms)
local COMBINING_PERISPOMENI = 0x342 -- Replaces the tilde on Greek letters.

local dead_key_forms_by_keysym = nil
local normalization_data = nil
--: InclusiveCodePointRange = { first_code_point = Number, last_code_point = Number }
-- From input.compose_data.
-- compositions: By first code point * 0x200000 + second code point.
--: NormalizationData = { combining_classes = Map(Number, Number), decompositions = Map(Number, List(Number)), compositions = Map(Number, Number), letter_ranges = List(InclusiveCodePointRange), greek_ranges = List(InclusiveCodePointRange) }

local function get_dead_key_forms()
	if dead_key_forms_by_keysym then return dead_key_forms_by_keysym end
	local forms_by_keysym = {}
	for name, keysym in pairs(keysyms.keysyms_by_name) do
		if name:sub(1, 5) == "dead_" then forms_by_keysym[keysym] = forms_by_keysym[keysym] or DEAD_KEY_FORMS_BY_NAME[name:sub(6)] or NO_FORMS end
	end
	for name, forms in pairs(DEAD_KEY_FORMS_BY_NAME) do
		local keysym = keysyms.keysyms_by_name["dead_" .. name]
		if keysym then forms_by_keysym[keysym] = forms end
	end
	dead_key_forms_by_keysym = forms_by_keysym
	return forms_by_keysym
end

local function is_in_ranges(ranges, code_point)
	--: is(ranges, List(InclusiveCodePointRange))
	--: returns(Boolean)
	for _, range in ipairs(ranges) do
		if code_point >= range.first_code_point and code_point <= range.last_code_point then return true end
	end
	return false
end

local function ranges_from_bounds(bounds)
	local ranges = {}
	--: is(ranges, List(InclusiveCodePointRange))
	for i = 1, #bounds, 2 do ranges[#ranges + 1] = { first_code_point = assert(bounds[i]), last_code_point = assert(bounds[i + 1]) } end
	return ranges
end

local function get_normalization_data()
	if normalization_data then return normalization_data end
	local packed_data = require("input.compose_data")
	local combining_classes, decompositions, compositions = {}, {}, {}
	local numbers = packed_data.combining_classes
	for position = 1, #numbers, 3 do
		local first_code_point, count, combining_class = numbers[position], numbers[position + 1], numbers[position + 2]
		assert(first_code_point and count and combining_class)
		for offset = 0, count - 1 do combining_classes[first_code_point + offset] = combining_class end
	end
	numbers = packed_data.decompositions
	local position = 1
	while position <= #numbers do
		local code_point, decomposition_length = numbers[position], numbers[position + 1]
		assert(code_point and decomposition_length)
		decompositions[code_point] = { unpack(numbers, position + 2, position + 1 + decomposition_length) }
		position = position + 2 + decomposition_length
	end
	numbers = packed_data.compositions
	for composition_position = 1, #numbers, 3 do
		local first_code_point, second_code_point = numbers[composition_position], numbers[composition_position + 1]
		assert(first_code_point and second_code_point)
		compositions[first_code_point * 0x200000 + second_code_point] = numbers[composition_position + 2]
	end
	local unpacked_data = { combining_classes = combining_classes, decompositions = decompositions, compositions = compositions, letter_ranges = ranges_from_bounds(packed_data.letter_ranges), greek_ranges = ranges_from_bounds(packed_data.greek_ranges) }
	--: is(unpacked_data, NormalizationData)
	normalization_data = unpacked_data
	return unpacked_data
end

-- For Hangul syllables, as in chapter 3.12 of the Unicode Standard.
local S_BASE, L_BASE, V_BASE, T_BASE, L_COUNT, V_COUNT, T_COUNT = 0xac00, 0x1100, 0x1161, 0x11a7, 19, 21, 28
local N_COUNT = V_COUNT * T_COUNT

local function append_decomposition(code_point, code_points, data)
	--: is(data, NormalizationData)
	--: returns()
	local syllable_index = code_point - S_BASE
	if syllable_index >= 0 and syllable_index < L_COUNT * N_COUNT then
		code_points[#code_points + 1] = L_BASE + math.floor(syllable_index / N_COUNT)
		code_points[#code_points + 1] = V_BASE + math.floor((syllable_index % N_COUNT) / T_COUNT)
		if syllable_index % T_COUNT ~= 0 then code_points[#code_points + 1] = T_BASE + syllable_index % T_COUNT end
		return
	end
	local decomposition = data.decompositions[code_point]
	if not decomposition then
		code_points[#code_points + 1] = code_point
		return
	end
	for _, part in ipairs(decomposition) do append_decomposition(part, code_points, data) end
end

local function find_composite(first_code_point, second_code_point, data)
	--: is(data, NormalizationData)
	--: returns(Optional(Number))
	local leading_index, vowel_index = first_code_point - L_BASE, second_code_point - V_BASE
	if leading_index >= 0 and leading_index < L_COUNT and vowel_index >= 0 and vowel_index < V_COUNT then return S_BASE + (leading_index * V_COUNT + vowel_index) * T_COUNT end
	local syllable_index, trailing_index = first_code_point - S_BASE, second_code_point - T_BASE
	if syllable_index >= 0 and syllable_index < L_COUNT * N_COUNT and syllable_index % T_COUNT == 0 and trailing_index > 0 and trailing_index < T_COUNT then return first_code_point + trailing_index end
	return data.compositions[first_code_point * 0x200000 + second_code_point]
end

-- Returns the NFC form as UTF-8 (UAX #15).
local function normalize_to_nfc(code_points)
	local data = get_normalization_data()
	local decomposed = {}
	for _, code_point in ipairs(code_points) do append_decomposition(code_point, decomposed, data) end
	-- Canonical ordering: sorts each run of non-starters by combining class, stably.
	local ordered = {}
	for _, code_point in ipairs(decomposed) do
		local combining_class, position = data.combining_classes[code_point] or 0, #ordered + 1
		local previous_code_point = ordered[position - 1]
		while combining_class ~= 0 and previous_code_point and (data.combining_classes[previous_code_point] or 0) > combining_class do
			position = position - 1
			previous_code_point = ordered[position - 1]
		end
		table.insert(ordered, position, code_point)
	end
	-- Canonical composition: combines each character with the last starter, unless a character between them has combining class 0 or one that
	-- isn't lower than its own.
	local composed, starter, starter_position, last_combining_class = {}, nil, 0, 0
	for _, code_point in ipairs(ordered) do
		local combining_class = data.combining_classes[code_point] or 0
		local composite = starter and (#composed == starter_position or (last_combining_class ~= 0 and last_combining_class < combining_class)) and find_composite(starter, code_point, data)
		if composite then
			composed[starter_position], starter = composite, composite
		else
			composed[#composed + 1] = code_point
			if combining_class == 0 then starter, starter_position = code_point, #composed end
			last_combining_class = combining_class
		end
	end
	local parts = {}
	for position, code_point in ipairs(composed) do parts[position] = utf8.encode_code_point(code_point) end
	return table.concat(parts)
end

local function is_control_character(code_point)
	return code_point < 0x20 or (code_point >= 0x7f and code_point <= 0x9f)
end

-- Returns "composing" if there are only dead keys, "composed" and the text if another key follows them, and nil for all other sequences.
local function apply_dead_key_rules(sequence_keysyms)
	--: is(sequence_keysyms, List(Number))
	--: returns(Optional(String), Optional(String))
	local dead_key_forms, last_keysym = {}, nil
	for position, keysym in ipairs(sequence_keysyms) do
		local forms = get_dead_key_forms()[keysym]
		if forms then
			dead_key_forms[position] = forms
		elseif position == 1 or position < #sequence_keysyms then
			return nil
		else
			last_keysym = keysym
		end
	end
	if not last_keysym then return "composing" end
	local code_point = keysyms.code_point_from_keysym(last_keysym) or 0
	local data = get_normalization_data()
	if code_point ~= 0 and is_in_ranges(data.letter_ranges, code_point) then
		local code_points = { code_point }
		for _, forms in ipairs(dead_key_forms) do
			local combining_mark = forms[1]
			if combining_mark == 0x303 and is_in_ranges(data.greek_ranges, code_point) then combining_mark = COMBINING_PERISPOMENI end
			if combining_mark then table.insert(code_points, 2, combining_mark) end
		end
		return "composed", normalize_to_nfc(code_points)
	end
	local parts = {}
	for _, forms in ipairs(dead_key_forms) do
		local combining_mark, spacing_form = forms[1], forms[2]
		if spacing_form then
			parts[#parts + 1] = utf8.encode_code_point(spacing_form)
		elseif combining_mark then
			parts[#parts + 1] = utf8.encode_code_point(0xa0) .. utf8.encode_code_point(combining_mark)
		end
	end
	if code_point ~= 0 and code_point ~= 0x20 and not is_control_character(code_point) then parts[#parts + 1] = utf8.encode_code_point(code_point) end
	return "composed", table.concat(parts)
end

-- compose_table: nil if there is no Compose file. Then only the rules for dead keys apply.
function M.create_state(compose_table)
	--: is(compose_table, Optional(ComposeTable))
	--: returns(ComposeState)
	return setmetatable({ first_nodes = compose_table and compose_table.first_nodes or {}, sequence_keysyms = {} }, ComposeState)
end

-- Processes a key press (xkb_compose_state_feed). The rules for dead keys only apply to sequences that aren't in the Compose file.
-- Returns one of these, and for "composed" also the text and the keysym of the result, each nil if there is none:
-- "ignored": A modifier, which never affects a sequence.
-- "nothing": Not a part of a sequence.
-- "composing": The sequence isn't complete.
-- "composed": The sequence is complete.
-- "canceled": No sequence continues with this keysym. It must be ignored, too.
function ComposeState:feed(keysym)
	--: is(keysym, Number)
	--: returns(String, Optional(String), Optional(Number))
	if keysyms.is_modifier(keysym) then return "ignored" end
	local sequence_keysyms = {}
	for position, previous_keysym in ipairs(self.sequence_keysyms) do sequence_keysyms[position] = previous_keysym end
	sequence_keysyms[#sequence_keysyms + 1] = keysym
	local nodes, node = self.first_nodes, nil
	for _, sequence_keysym in ipairs(sequence_keysyms) do
		node = nodes and nodes[sequence_keysym]
		nodes = node and node.next_nodes
	end
	if node and node.next_nodes then
		self.sequence_keysyms = sequence_keysyms
		return "composing"
	elseif node then
		self.sequence_keysyms = {}
		return "composed", node.result_text or (node.result_keysym and keysyms.text_from_keysym(node.result_keysym)), node.result_keysym
	end
	local status, text = apply_dead_key_rules(sequence_keysyms)
	if status == "composing" then
		self.sequence_keysyms = sequence_keysyms
		return "composing"
	end
	self.sequence_keysyms = {}
	if status then return status, text end
	return #sequence_keysyms > 1 and "canceled" or "nothing"
end

function ComposeState:reset()
	--: returns()
	self.sequence_keysyms = {}
end

M.LocaleDataSource = LocaleDataSource

return M
