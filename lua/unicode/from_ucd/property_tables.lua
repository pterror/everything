-- Writes the character property tables in lua/unicode/ from the Unicode Character Database:
--
--   bin/luajit lua/unicode/from_ucd/property_tables.lua UCD-FOLDER [OUTPUT-FOLDER]
--
-- UCD-FOLDER contains these files of one version, all without their subfolders (see ucd.lua):
--
--   LineBreak.txt, EastAsianWidth.txt, UnicodeData.txt, BidiBrackets.txt, DerivedCoreProperties.txt, Scripts.txt, PropertyValueAliases.txt,
--   CaseFolding.txt, emoji/emoji-data.txt, extracted/DerivedGeneralCategory.txt, extracted/DerivedBidiClass.txt,
--   auxiliary/GraphemeBreakProperty.txt, auxiliary/WordBreakProperty.txt.
--
-- A range table is a list of ranges: starts[i] is the first code point of range i, which ends at starts[i + 1] - 1, and values[i] is the
-- value of every code point in it. Several properties are packed into one number:
--
-- line_breaking_data.lua: class * 32 + flags. class is an index into the list `classes`, from 1. flags is the sum of the `flags` that
-- apply.
-- bidi_data.lua: An index into the list `classes`, from 1.
-- segmentation_data.lua: gcb + wb * 16 + incb * 512 + is_pictographic * 2048 + is_letter_or_number * 4096. gcb (Grapheme_Cluster_Break), wb
--   (Word_Break) and incb (Indic_Conjunct_Break) are indices into the lists with these names, from 0. is_pictographic is 1 for
--   Extended_Pictographic, is_letter_or_number is 1 for the general categories L* and N*.
-- cell_width_data.lua: width + joins * 4. width is 0, 1 or 2 cells of a terminal. joins is 1 for characters that can be part of the same
--   grapheme cluster as the character before them.
-- script_data.lua: An index into the list `tags` of ISO 15924 codes, from 1.
-- presentation_data.lua: Emoji_Presentation + Default_Ignorable_Code_Point * 2.
--
-- The other files aren't range tables:
--
-- bidi_brackets_data.lua: Code points with Bidi_Paired_Bracket, replaced by their canonical equivalents, so that canonically equivalent
--   brackets match (UAX #9, BD16).
-- search_folding_data.lua: Characters and the text that search uses for them, see lua/unicode/search_folding.lua: their compatibility
--   decomposition in lowercase, without accents, and with Hiragana instead of Katakana.
local root = arg[0]:match("^(.*)lua/unicode/from_ucd/[^/]*$")
local format_lua = loadfile(root .. "lua/pdog/formatted_text.lua")(root .. ".")
local utf8 = dofile(root .. "lua/sandbox.lua").modules(root .. "lua/").require("unicode.utf8")
local ucd = dofile(root .. "lua/unicode/from_ucd/ucd.lua")(assert(arg[1], "lua/unicode/from_ucd/property_tables.lua UCD-FOLDER [OUTPUT-FOLDER]"))
local output_folder = arg[2] or root .. "lua/unicode"
local MAX_CODE_POINT = 0x10FFFF

local function split_words(text)
	local words = {}
	for word in text:gmatch("%S+") do words[#words + 1] = word end
	return words
end
local LINE_BREAK_CLASSES = split_words([[XX BK CR LF NL SP ZW WJ GL CM ZWJ SA SG AI CJ CB AL HL NU ID EB EM OP CL CP QU EX IS SY NS BA BB
	B2 HY HH IN PR PO JL JV JT H2 H3 RI AK AP AS VI VF]])
-- The flags mean, in this order: East_Asian_Width is F, W or H. General_Category is Pi. It's Pf. The code point is Extended_Pictographic
-- and unassigned (Cn). General_Category is Mn or Mc.
local EAST_ASIAN, PI, PF, PICT_CN, MARK = 1, 2, 4, 8, 16
local BIDI_CLASSES = split_words("L R AL EN ES ET AN CS NSM BN B S WS ON LRE LRO RLE RLO PDF LRI RLI FSI PDI")
local GCB = split_words("Other CR LF Control Extend ZWJ Regional_Indicator Prepend SpacingMark L V T LV LVT")
local WB = split_words([[Other CR LF Newline Extend ZWJ Regional_Indicator Format Katakana Hebrew_Letter ALetter Single_Quote Double_Quote
	MidNumLet MidLetter MidNum Numeric ExtendNumLet WSegSpace]])
local INCB = split_words("None Linker Consonant Extend")

local function set_from_words(text)
	local word_set = {}
	for _, word in ipairs(split_words(text)) do word_set[word] = true end
	return word_set
end

-- Returns the index of each name in the list. The first one has the index first_index.
local function create_index_by_name(names, first_index)
	local index_by_name = {}
	for index, name in ipairs(names) do index_by_name[name] = index - 1 + first_index end
	return index_by_name
end

-- Returns the short name of each value of a property by all its names.
local function read_short_names(property)
	local short_names = {}
	for fields in ucd.iterate_rows("PropertyValueAliases") do
		if fields[1] == property then
			for index = 2, #fields do short_names[fields[index]] = fields[2] end
		end
	end
	return short_names
end

local function format_string_list(strings) return '{ "' .. table.concat(strings, '", "') .. '" }' end

local version = ucd.read_version("LineBreak")

local function write_formatted(path, parts)
	local file = assert(io.open(path, "wb"))
	file:write(format_lua(table.concat(parts)))
	file:close()
end
-- comment: Lines at the beginning of the file. fields: Source code of fields of the returned table. get_value(code_point): Adds a range
-- table with these values, unless it's nil.
local function write_table(file_name, comment, fields, get_value)
	local path, starts, values = output_folder .. "/" .. file_name, {}, {}
	local parts = { "-- Generated by lua/unicode/from_ucd/property_tables.lua from the Unicode Character Database ", version, ". Do not edit.\n", comment }
	if get_value then
		for code_point = 0, MAX_CODE_POINT do
			local value = get_value(code_point)
			if values[#values] ~= value then starts[#starts + 1], values[#values + 1] = code_point, value end
		end
		-- The annotations type the lists for the code that reads them.
		parts[#parts + 1] = "local starts = {\n" .. ucd.format_items(starts, 24, "\t") .. "\n} --: is(starts, List(Number))\nlocal values = {\n" .. ucd.format_items(values, 24, "\t") .. "\n} --: is(values, List(Number))\n"
	end
	parts[#parts + 1] = 'return {\n\tversion = "' .. version .. '",\n'
	for _, field in ipairs(fields) do parts[#parts + 1] = "\t" .. field .. ",\n" end
	if get_value then parts[#parts + 1] = "\tstarts = starts,\n\tvalues = values,\n" end
	parts[#parts + 1] = "}\n"
	write_formatted(path, parts)
	print(path, #starts .. " ranges")
end

local general_category = ucd.read_values("DerivedGeneralCategory", "Cn")
local is_pictographic = ucd.read_values("emoji-data", false, "Extended_Pictographic")
local is_ignorable = ucd.read_values("DerivedCoreProperties", false, "Default_Ignorable_Code_Point")
local east_asian_width = ucd.read_values("EastAsianWidth", "N")
local grapheme_cluster_break = ucd.read_values("GraphemeBreakProperty", "Other")
local conjunct_break = ucd.read_values("DerivedCoreProperties", "None", "InCB")

do
	local line_break_class, class_index_by_name, is_wide = ucd.read_values("LineBreak", "XX"), create_index_by_name(LINE_BREAK_CLASSES, 1), set_from_words("F W H")
	write_table("line_breaking_data.lua", "-- Line_Break classes and flags, encoded as lua/unicode/from_ucd/property_tables.lua describes.\n", {
		"classes = " .. format_string_list(LINE_BREAK_CLASSES),
		("flags = { east_asian = %d, pi = %d, pf = %d, pict_cn = %d, mark = %d }"):format(EAST_ASIAN, PI, PF, PICT_CN, MARK),
	}, function(code_point)
		local category = general_category[code_point]
		return class_index_by_name[line_break_class[code_point]] * 32 + (is_wide[east_asian_width[code_point]] and EAST_ASIAN or 0) + (category == "Pi" and PI or category == "Pf" and PF or 0)
			+ (is_pictographic[code_point] and category == "Cn" and PICT_CN or 0) + ((category == "Mn" or category == "Mc") and MARK or 0)
	end)
end

do
	local short_names, bidi_class, class_index_by_name = read_short_names("bc"), ucd.read_values("DerivedBidiClass", "L"), create_index_by_name(BIDI_CLASSES, 1)
	write_table("bidi_data.lua", "-- Bidi_Class of ranges of code points. The values are indices into classes.\n", { "classes = " .. format_string_list(BIDI_CLASSES) },
		function(code_point) return class_index_by_name[short_names[bidi_class[code_point]]] end)
end

do
	local canonical_mapping = {}
	for fields in ucd.iterate_rows("UnicodeData") do
		local digits = fields[6]:match("^%x+$")
		if digits then canonical_mapping[tonumber(fields[1], 16)] = tonumber(digits, 16) end
	end
	local function get_canonical_equivalent(code_point)
		while canonical_mapping[code_point] do code_point = canonical_mapping[code_point] end
		return code_point
	end
	local opening_entries, closing_entries = {}, {}
	for fields in ucd.iterate_rows("BidiBrackets") do
		local code_point, paired_bracket = tonumber(fields[1], 16), tonumber(fields[2], 16)
		if fields[3] == "o" then
			opening_entries[#opening_entries + 1] = { code_point, get_canonical_equivalent(paired_bracket) }
		else
			closing_entries[#closing_entries + 1] = { code_point, get_canonical_equivalent(code_point) }
		end
	end
	local function format_map(entries)
		table.sort(entries, function(a, b) return a[1] < b[1] end)
		local lines = {}
		for index, entry in ipairs(entries) do lines[index] = ("\t\t[%d] = %d,\n"):format(entry[1], entry[2]) end
		return "{\n" .. table.concat(lines) .. "\t}"
	end
	write_table("bidi_brackets_data.lua", "-- Pairs of Bidi_Paired_Bracket. opening: The canonical equivalent of the closing bracket for each opening bracket. closing: The canonical\n"
		.. "-- equivalent of each closing bracket.\n", { "opening = " .. format_map(opening_entries), "closing = " .. format_map(closing_entries) })
end

do
	local word_break = ucd.read_values("WordBreakProperty", "Other")
	local gcb_index_by_name, wb_index_by_name, incb_index_by_name = create_index_by_name(GCB, 0), create_index_by_name(WB, 0), create_index_by_name(INCB, 0)
	write_table("segmentation_data.lua", "-- Properties for text segmentation (UAX #29), encoded as lua/unicode/from_ucd/property_tables.lua describes.\n",
		{ "gcb = " .. format_string_list(GCB), "wb = " .. format_string_list(WB), "incb = " .. format_string_list(INCB) }, function(code_point)
			return gcb_index_by_name[grapheme_cluster_break[code_point]] + wb_index_by_name[word_break[code_point]] * 16 + incb_index_by_name[conjunct_break[code_point]] * 512
				+ (is_pictographic[code_point] and 2048 or 0) + (general_category[code_point]:find("^[LN]") and 4096 or 0)
		end)
end

do
	-- UAX #11 defines which characters are wide. Marks and invisible characters have no width, except the soft hyphen, which terminals
	-- show. The medial vowels and final consonants of Hangul are drawn in the cells of the initial consonant. Two regional indicators are
	-- one flag.
	local never_joins = set_from_words("Other Control CR LF Prepend")
	write_table("cell_width_data.lua", "-- Widths of characters in the cells of a terminal, encoded as lua/unicode/from_ucd/property_tables.lua describes.\n", {}, function(code_point)
		local width = 1
		if general_category[code_point] == "Mn" or general_category[code_point] == "Me" or code_point >= 0x1160 and code_point <= 0x11FF or code_point >= 0xD7B0 and code_point <= 0xD7FF
			or is_ignorable[code_point] and code_point ~= 0xAD then
			width = 0
		elseif east_asian_width[code_point] == "W" or east_asian_width[code_point] == "F" or grapheme_cluster_break[code_point] == "Regional_Indicator" then
			width = 2
		end
		local joins = not never_joins[grapheme_cluster_break[code_point]] or is_pictographic[code_point] or conjunct_break[code_point] == "Consonant"
		return width + (joins and 4 or 0)
	end)
end

do
	local short_names, script = read_short_names("sc"), ucd.read_values("Scripts", "Unknown")
	local tags, has_tag = {}, {}
	for code_point = 0, MAX_CODE_POINT do
		local tag = short_names[script[code_point]]
		if not has_tag[tag] then has_tag[tag], tags[#tags + 1] = true, tag end
	end
	table.sort(tags)
	local tag_index_by_name = create_index_by_name(tags, 1)
	write_table("script_data.lua", "-- Script of ranges of code points. The values are indices into tags (ISO 15924 codes).\n", { "tags = " .. format_string_list(tags) },
		function(code_point) return tag_index_by_name[short_names[script[code_point]]] end)
end

do
	local has_emoji_presentation = ucd.read_values("emoji-data", false, "Emoji_Presentation")
	write_table("presentation_data.lua", "-- Emoji_Presentation and Default_Ignorable_Code_Point, encoded as lua/unicode/from_ucd/property_tables.lua describes.\n", {},
		function(code_point) return (has_emoji_presentation[code_point] and 1 or 0) + (is_ignorable[code_point] and 2 or 0) end)
end

-- Characters that search ignores: accents, and the points of Hebrew and Arabic, which are vowels that most texts omit. The marks of other
-- scripts aren't ignored, because they are letters there, and words that differ in them are different words.
local IGNORED_RANGES = { { 0x300, 0x36F }, { 0x483, 0x487 }, { 0x591, 0x5BD }, { 0x5BF, 0x5BF }, { 0x5C1, 0x5C2 }, { 0x5C4, 0x5C5 }, { 0x5C7, 0x5C7 },
	{ 0x610, 0x61A }, { 0x640, 0x640 }, { 0x64B, 0x65F }, { 0x670, 0x670 }, { 0x6D6, 0x6DC }, { 0x6DF, 0x6E8 }, { 0x6EA, 0x6ED },
	{ 0x1AB0, 0x1AFF }, { 0x1DC0, 0x1DFF }, { 0x20D0, 0x20FF }, { 0xFE00, 0xFE0F }, { 0xFE20, 0xFE2F } }
-- Letters with a stroke, dotless i, and ligatures, for which Unicode has no decomposition.
local OTHER_REPLACEMENTS = { ["ø"] = "o", ["ł"] = "l", ["đ"] = "d", ["ħ"] = "h", ["ŧ"] = "t", ["ı"] = "i", ["æ"] = "ae", ["œ"] = "oe" }

do
	-- Skips the tag of a compatibility decomposition, such as <wide>.
	local function parse_code_points(text)
		local code_points = {}
		for digits in text:gmatch("%f[^%z ]%x+%f[%z ]") do code_points[#code_points + 1] = tonumber(digits, 16) end
		return code_points
	end
	local decomposition, case_folding, is_ignored, is_voiced_kana = {}, {}, {}, {}
	for fields in ucd.iterate_rows("UnicodeData") do
		if fields[6] ~= "" then decomposition[tonumber(fields[1], 16)] = parse_code_points(fields[6]) end
	end
	for fields in ucd.iterate_rows("CaseFolding") do
		if fields[2] == "C" or fields[2] == "F" then case_folding[tonumber(fields[1], 16)] = parse_code_points(fields[3]) end
	end
	for _, range in ipairs(IGNORED_RANGES) do
		for code_point = range[1], range[2] do is_ignored[code_point] = true end
	end
	-- Whether a decomposition is that of a kana with a voicing mark. The keys are the code points with a space between them.
	for code_point = 0x3040, 0x30FF do
		local code_points = decomposition[code_point]
		if code_points and #code_points == 2 and (code_points[2] == 0x3099 or code_points[2] == 0x309A) then is_voiced_kana[table.concat(code_points, " ")] = true end
	end

	-- Returns the text that search uses for a character.
	local function fold_character(code_point)
		-- И with a breve is a separate letter in every language that has it.
		if code_point == 0x419 or code_point == 0x439 then return utf8.encode_code_point(0x439) end
		if is_ignored[code_point] or is_ignorable[code_point] then return "" end
		local replacement = OTHER_REPLACEMENTS[utf8.encode_code_point(code_point)]
		if replacement then return replacement end
		local is_katakana = code_point >= 0x30A1 and code_point <= 0x30F6
		-- Kana keep their voicing marks, as か and が are different sounds. The result is one character.
		if decomposition[code_point] and is_voiced_kana[table.concat(decomposition[code_point], " ")] then return utf8.encode_code_point(is_katakana and code_point - 0x60 or code_point) end
		-- The Katakana ヷヸヹヺ have no Hiragana equivalents.
		if is_katakana or code_point == 0x30FD or code_point == 0x30FE then return utf8.encode_code_point(code_point - 0x60) end
		local code_points = case_folding[code_point] or decomposition[code_point]
		if not code_points then return utf8.encode_code_point(code_point) end
		local texts = {}
		for index, part in ipairs(code_points) do texts[index] = fold_character(part) end
		return table.concat(texts)
	end

	local entries = {}
	for code_point = 0x80, 0xDFFFF do
		-- lua/unicode/search_folding.lua computes the decomposition of Hangul syllables.
		if not (code_point >= 0xD800 and code_point <= 0xDFFF or code_point >= 0xAC00 and code_point <= 0xD7A3) then
			local character, folded_text = utf8.encode_code_point(code_point), fold_character(code_point)
			if folded_text ~= character then entries[#entries + 1] = character .. folded_text .. "\t" end
		end
	end
	local parts = { "-- Generated by lua/unicode/from_ucd/property_tables.lua from the Unicode Character Database ", version, ". Do not edit.\n",
		"-- Entries with a character, the text that search uses for it, and a tab, see lua/unicode/search_folding.lua.\nreturn {\n" }
	for i = 1, #entries, 60 do
		local line = table.concat(entries, "", i, math.min(i + 59, #entries))
		parts[#parts + 1] = '\t"' .. line:gsub('[%z\1-\31"\\\127]', function(c) return ("\\%03d"):format(c:byte()) end) .. '",\n'
	end
	parts[#parts + 1] = "}\n"
	write_formatted(output_folder .. "/search_folding_data.lua", parts)
end
