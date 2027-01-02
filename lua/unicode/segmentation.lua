-- Text segmentation according to UAX #29: extended grapheme clusters and default word boundaries. The rules in comments are those of UAX
-- #29.
local data = require("unicode.segmentation_data")
local code_point_properties = require("unicode.code_point_properties")

local M = {}

local floor = math.floor
local starts, values = data.starts, data.values

local function create_index_by_name(list)
	local index_by_name = {}
	for index, name in ipairs(list) do index_by_name[name] = index - 1 end
	return index_by_name
end
local GRAPHEME_CLUSTER_BREAK, WORD_BREAK, INDIC_CONJUNCT_BREAK = create_index_by_name(data.gcb), create_index_by_name(data.wb), create_index_by_name(data.incb)

local OTHER = 0

local get_value = code_point_properties.create_code_point_property_value_lookup(starts, values, OTHER)

-- Returns whether the General_Category of a code point is Letter or Number: letters of all scripts, ideographs, kana, digits and other
-- numbers. For moving and selecting by words, a segment between two word boundaries is a word if it contains such a code point. Other
-- segments are spaces, punctuation or symbols.
function M.is_letter_or_number(code_point)
	--: is(code_point, Number)
	--: returns(Boolean)
	return get_value(code_point) >= 4096
end

local G_CR, G_LF, G_CONTROL, G_EXTEND, G_ZWJ, G_RI, G_PREPEND, G_SPACING = GRAPHEME_CLUSTER_BREAK.CR, GRAPHEME_CLUSTER_BREAK.LF, GRAPHEME_CLUSTER_BREAK.Control, GRAPHEME_CLUSTER_BREAK.Extend, GRAPHEME_CLUSTER_BREAK.ZWJ,
	GRAPHEME_CLUSTER_BREAK.Regional_Indicator, GRAPHEME_CLUSTER_BREAK.Prepend, GRAPHEME_CLUSTER_BREAK.SpacingMark
local G_L, G_V, G_T, G_LV, G_LVT = GRAPHEME_CLUSTER_BREAK.L, GRAPHEME_CLUSTER_BREAK.V, GRAPHEME_CLUSTER_BREAK.T, GRAPHEME_CLUSTER_BREAK.LV, GRAPHEME_CLUSTER_BREAK.LVT
local LINKER, CONSONANT, INCB_EXTEND = INDIC_CONJUNCT_BREAK.Linker, INDIC_CONJUNCT_BREAK.Consonant, INDIC_CONJUNCT_BREAK.Extend

-- Returns whether there is a boundary between code points with these values of Grapheme_Cluster_Break (GB3 to GB9b), or nil if that depends
-- on more context.
local function is_grapheme_cluster_boundary(left_value, right_value)
	if left_value == G_CR and right_value == G_LF then return false end
	if left_value == G_CONTROL or left_value == G_CR or left_value == G_LF or right_value == G_CONTROL or right_value == G_CR or right_value == G_LF then return true end
	if left_value == G_L and (right_value == G_L or right_value == G_V or right_value == G_LV or right_value == G_LVT) then return false end
	if (left_value == G_LV or left_value == G_V) and (right_value == G_V or right_value == G_T) then return false end
	if (left_value == G_LVT or left_value == G_T) and right_value == G_T then return false end
	if right_value == G_EXTEND or right_value == G_ZWJ or right_value == G_SPACING or left_value == G_PREPEND then return false end
	return nil
end

-- Returns for each code point whether there is a boundary after it. There is always one after the last code point.
function M.find_grapheme_cluster_boundaries(code_points)
	--: is(code_points, List(Number))
	--: returns(List(Boolean))
	local boundaries = {}
	-- What the code points before the current one end with: the number of consecutive Regional_Indicator (GB12, GB13), whether it's
	-- Extended_Pictographic Extend*, whether it's that and a ZWJ (GB11), and whether it's InCB=Linker InCB=Extend* (GB9c).
	local regional_indicator_count, is_after_pictographic, is_after_pictographic_zwj, is_after_linker = 0, false, false, false
	local previous = nil
	for index, code_point in ipairs(code_points) do
		local packed_value = get_value(code_point)
		local grapheme_cluster_break = packed_value % 16
		local conjunct_break = floor(packed_value / 512) % 4
		local is_pictographic = floor(packed_value / 2048) % 2 == 1
		if previous then
			local is_boundary = is_grapheme_cluster_boundary(previous, grapheme_cluster_break)
			if is_boundary == nil then
				if is_after_linker and conjunct_break == CONSONANT then
					is_boundary = false
				elseif is_after_pictographic_zwj and is_pictographic then
					is_boundary = false
				elseif previous == G_RI and grapheme_cluster_break == G_RI and regional_indicator_count % 2 == 1 then
					is_boundary = false
				else
					is_boundary = true
				end
			end
			boundaries[index - 1] = is_boundary
		end
		regional_indicator_count = grapheme_cluster_break == G_RI and regional_indicator_count + 1 or 0
		is_after_pictographic_zwj = is_after_pictographic and grapheme_cluster_break == G_ZWJ
		is_after_pictographic = is_pictographic or (is_after_pictographic and grapheme_cluster_break == G_EXTEND)
		if conjunct_break == LINKER then
			is_after_linker = true
		elseif conjunct_break ~= INCB_EXTEND then
			is_after_linker = false
		end
		previous = grapheme_cluster_break
	end
	if code_points[1] then boundaries[#code_points] = true end
	return boundaries
end

local W_CR, W_LF, W_ZWJ, W_RI = WORD_BREAK.CR, WORD_BREAK.LF, WORD_BREAK.ZWJ, WORD_BREAK.Regional_Indicator
local W_KATAKANA, W_HL, W_SQ, W_DQ, W_NUMERIC, W_ENL, W_WSEG = WORD_BREAK.Katakana, WORD_BREAK.Hebrew_Letter, WORD_BREAK.Single_Quote,
	WORD_BREAK.Double_Quote, WORD_BREAK.Numeric, WORD_BREAK.ExtendNumLet, WORD_BREAK.WSegSpace

local function word_break_set(...)
	local value_set = {}
	for _, name in ipairs({ ... }) do value_set[assert(WORD_BREAK[name], name)] = true end
	return value_set
end

local NEWLINE = word_break_set("CR", "LF", "Newline")
local IGNORED = word_break_set("Extend", "Format", "ZWJ")
local AHLETTER = word_break_set("ALetter", "Hebrew_Letter")
local MIDLETTER_Q = word_break_set("MidLetter", "MidNumLet", "Single_Quote")
local MIDNUM_Q = word_break_set("MidNum", "MidNumLet", "Single_Quote")
local BEFORE_EXTENDNUMLET = word_break_set("ALetter", "Hebrew_Letter", "Numeric", "Katakana", "ExtendNumLet")
local AFTER_EXTENDNUMLET = word_break_set("ALetter", "Hebrew_Letter", "Numeric", "Katakana")

-- Returns the Word_Break of the next character that WB4 doesn't attach to the one before it, or nil at the end of the text.
local function next_character(word_breaks, index)
	index = index + 1
	local word_break = word_breaks[index]
	while word_break and IGNORED[word_break] do
		index = index + 1
		word_break = word_breaks[index]
	end
	return word_break
end

-- Returns for each code point whether there is a boundary after it. There is always one after the last code point.
function M.find_word_boundaries(code_points)
	--: is(code_points, List(Number))
	--: returns(List(Boolean))
	local word_breaks, is_pictographic = {}, {}
	for index, code_point in ipairs(code_points) do
		local packed_value = get_value(code_point)
		word_breaks[index], is_pictographic[index] = floor(packed_value / 16) % 32, floor(packed_value / 2048) % 2 == 1
	end
	local boundaries = {}
	-- After WB4: the Word_Break of the character that the current code point is part of, that of the character before it, and whether an
	-- odd number of consecutive Regional_Indicator ends here.
	local left_break, second_left_break, has_odd_regional_indicators = nil, nil, false
	for index, left_value in ipairs(word_breaks) do
		if not (left_break and IGNORED[left_value] and not NEWLINE[left_break]) then
			left_break, second_left_break, has_odd_regional_indicators = left_value, left_break, left_value == W_RI and not has_odd_regional_indicators
		end
		local right_value = word_breaks[index + 1]
		local is_boundary
		if not right_value then
			is_boundary = true
		elseif left_value == W_CR and right_value == W_LF then
			is_boundary = false
		elseif NEWLINE[left_value] or NEWLINE[right_value] then
			is_boundary = true
		elseif left_value == W_ZWJ and is_pictographic[index + 1] then
			is_boundary = false
		elseif left_value == W_WSEG and right_value == W_WSEG then
			is_boundary = false
		elseif IGNORED[right_value] then
			is_boundary = false
		else
			local second_right_break = (MIDLETTER_Q[right_value] or MIDNUM_Q[right_value] or right_value == W_DQ) and next_character(word_breaks, index + 1) or nil
			if AHLETTER[left_break] and AHLETTER[right_value] then
				is_boundary = false
			elseif AHLETTER[left_break] and MIDLETTER_Q[right_value] and second_right_break and AHLETTER[second_right_break] then
				is_boundary = false
			elseif second_left_break and AHLETTER[second_left_break] and MIDLETTER_Q[left_break] and AHLETTER[right_value] then
				is_boundary = false
			elseif left_break == W_HL and right_value == W_SQ then
				is_boundary = false
			elseif left_break == W_HL and right_value == W_DQ and second_right_break == W_HL then
				is_boundary = false
			elseif second_left_break == W_HL and left_break == W_DQ and right_value == W_HL then
				is_boundary = false
			elseif (left_break == W_NUMERIC or AHLETTER[left_break]) and right_value == W_NUMERIC then
				is_boundary = false
			elseif left_break == W_NUMERIC and AHLETTER[right_value] then
				is_boundary = false
			elseif second_left_break == W_NUMERIC and MIDNUM_Q[left_break] and right_value == W_NUMERIC then
				is_boundary = false
			elseif left_break == W_NUMERIC and MIDNUM_Q[right_value] and second_right_break == W_NUMERIC then
				is_boundary = false
			elseif left_break == W_KATAKANA and right_value == W_KATAKANA then
				is_boundary = false
			elseif BEFORE_EXTENDNUMLET[left_break] and right_value == W_ENL then
				is_boundary = false
			elseif left_break == W_ENL and AFTER_EXTENDNUMLET[right_value] then
				is_boundary = false
			elseif left_break == W_RI and right_value == W_RI and has_odd_regional_indicators then
				is_boundary = false
			else
				is_boundary = true
			end
		end
		boundaries[index] = is_boundary
	end
	return boundaries
end

return M
