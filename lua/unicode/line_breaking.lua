-- Line break opportunities according to the Unicode Line Breaking Algorithm (UAX #14): the default rules of section 6 and the default
-- resolution of classes in LB1. The names in capital letters are Line_Break classes and rules of UAX #14.
local data = require("unicode.line_breaking_data")
local code_point_properties = require("unicode.code_point_properties")

local M = {}

local floor = math.floor
local starts, values = data.starts, data.values
local FLAGS = data.flags

local CLASS = {}
for index, name in ipairs(data.classes) do CLASS[name] = index end
-- Line_Break class numbers by the short names of the classes, as get_line_break_class returns them.
M.line_break_class_numbers = CLASS
-- XX is the class of code points without one. LB1 and LB10 replace classes with the others.
local XX, AL, NS, CM = assert(CLASS.XX), assert(CLASS.AL), assert(CLASS.NS), assert(CLASS.CM)
local UNKNOWN = XX * 32

local DOTTED_CIRCLE = 0x25CC

-- Whether a line can end after a code point.
local PROHIBITED_BREAK, BREAK_OPPORTUNITY, MANDATORY_BREAK = 0, 1, 2
M.PROHIBITED_BREAK, M.BREAK_OPPORTUNITY, M.MANDATORY_BREAK = PROHIBITED_BREAK, BREAK_OPPORTUNITY, MANDATORY_BREAK

-- Returns class * 32 + flags, see lua/unicode/from_ucd/property_tables.lua.
local get_value = code_point_properties.create_code_point_property_value_lookup(starts, values, UNKNOWN)

-- Returns the number of the Line_Break class of a code point before LB1 resolves it, see line_break_class_numbers.
function M.get_line_break_class(code_point)
	--: is(code_point, Number)
	--: returns(Number)
	return floor(get_value(code_point) / 32)
end

local MANDATORY_BREAK_CLASSES = code_point_properties.create_unicode_property_value_set_from_names(CLASS, "BK", "CR", "LF", "NL")
local NOT_A_BASE = code_point_properties.create_unicode_property_value_set_from_names(CLASS, "BK", "CR", "LF", "NL", "SP", "ZW")
local LB13_CLASSES = code_point_properties.create_unicode_property_value_set_from_names(CLASS, "CL", "CP", "EX", "SY")
local LB15A_BEFORE = code_point_properties.create_unicode_property_value_set_from_names(CLASS, "BK", "CR", "LF", "NL", "OP", "QU", "GL", "SP", "ZW")
local LB15B_AFTER = code_point_properties.create_unicode_property_value_set_from_names(CLASS, "SP", "GL", "WJ", "CL", "QU", "CP", "EX", "IS", "SY", "BK", "CR", "LF", "NL", "ZW")
local LB20A_BEFORE = code_point_properties.create_unicode_property_value_set_from_names(CLASS, "BK", "CR", "LF", "NL", "SP", "ZW", "CB", "GL")
local NONSTART = code_point_properties.create_unicode_property_value_set_from_names(CLASS, "BA", "HH", "HY", "NS")
local ALPHABETIC = code_point_properties.create_unicode_property_value_set_from_names(CLASS, "AL", "HL")
local IDEOGRAPHIC = code_point_properties.create_unicode_property_value_set_from_names(CLASS, "ID", "EB", "EM")
local AFFIX = code_point_properties.create_unicode_property_value_set_from_names(CLASS, "PR", "PO")
local KOREAN = code_point_properties.create_unicode_property_value_set_from_names(CLASS, "JL", "JV", "JT", "H2", "H3")
local ALPHANUMERIC = code_point_properties.create_unicode_property_value_set_from_names(CLASS, "AL", "HL", "NU")

-- The bases of the current text after LB9: a base is a code point with the combining marks and joiners after it. The lists have the class
-- of each base after LB1 and LB10, its flags, its code point, the index of its last code point, and whether that is a ZWJ. Only
-- find_line_breaks uses them. They are reused for the next text to save memory allocations.
local base_classes, base_flags, base_code_points, base_last_indices, ends_in_zwj = {}, {}, {}, {}, {}
-- After a text with more bases, new lists are created, so that large ones don't stay in memory.
local MAX_REUSED_COUNT = 4096

-- Returns whether the base exists and has the flag.
local function has_flag(base_index, flag)
	local flags = base_flags[base_index]
	return flags ~= nil and floor(flags / flag) % 2 == 1
end
local function is_east_asian(base_index) return has_flag(base_index, FLAGS.east_asian) end
local function is_initial_punctuation(base_index) return has_flag(base_index, FLAGS.pi) end
local function is_final_punctuation(base_index) return has_flag(base_index, FLAGS.pf) end
local function is_aksara(base_index) return base_classes[base_index] == CLASS.AK or base_classes[base_index] == CLASS.AS or base_code_points[base_index] == DOTTED_CIRCLE end

-- Returns for each code point whether a line can end after it: PROHIBITED_BREAK, BREAK_OPPORTUNITY or MANDATORY_BREAK. After the last one,
-- it's MANDATORY_BREAK (LB3).
function M.find_line_breaks(code_points)
	--: is(code_points, List(Number))
	--: returns(List(Number))
	local BK, CR, LF, NL, SP, ZW, WJ, GL, ZWJ, SA, SG, AI, CJ, CB = CLASS.BK, CLASS.CR, CLASS.LF, CLASS.NL, CLASS.SP, CLASS.ZW, CLASS.WJ, CLASS.GL, CLASS.ZWJ,
		CLASS.SA, CLASS.SG, CLASS.AI, CLASS.CJ, CLASS.CB
	local HL, NU, EB, EM, OP, CL, CP, QU, IS, SY, BB = CLASS.HL, CLASS.NU, CLASS.EB, CLASS.EM, CLASS.OP, CLASS.CL, CLASS.CP, CLASS.QU, CLASS.IS, CLASS.SY, CLASS.BB
	local B2, HY, HH, IN, PR, PO, JL, JV, JT, H2, H3, RI, AK, AP, AS, VI, VF = CLASS.B2, CLASS.HY, CLASS.HH, CLASS.IN, CLASS.PR, CLASS.PO, CLASS.JL,
		CLASS.JV, CLASS.JT, CLASS.H2, CLASS.H3, CLASS.RI, CLASS.AK, CLASS.AP, CLASS.AS, CLASS.VI, CLASS.VF
	local breaks = {}
	local base_count = 0
	local unresolved_base_class = nil
	for index, code_point in ipairs(code_points) do
		local packed_value = get_value(code_point)
		local class, flags = floor(packed_value / 32), packed_value % 32
		if class == AI or class == SG or class == XX then
			class = AL
		elseif class == SA then
			class = (floor(flags / FLAGS.mark) % 2 == 1) and CM or AL
		elseif class == CJ then
			class = NS
		end
		local is_zwj = class == ZWJ
		if (class == CM or is_zwj) and unresolved_base_class and not NOT_A_BASE[unresolved_base_class] then
			breaks[index - 1] = PROHIBITED_BREAK
		else
			base_count = base_count + 1
			unresolved_base_class = class
			if class == CM or is_zwj then
				-- LB10: the properties of U+0041.
				class, flags, code_point = AL, 0, 0x41
			end
			base_classes[base_count], base_flags[base_count], base_code_points[base_count] = class, flags, code_point
		end
		base_last_indices[base_count], ends_in_zwj[base_count] = index, is_zwj
	end
	-- Remove what remains of a longer text before this one.
	for base_index = #base_classes, base_count + 1, -1 do
		base_classes[base_index], base_flags[base_index], base_code_points[base_index], base_last_indices[base_index], ends_in_zwj[base_index] = nil, nil, nil, nil, nil
	end
	-- Whether the sequence NU (SY | IS)* ends at the base before this one, or at the one before that, and whether an odd number of
	-- consecutive RI ends at the base before this one.
	local ends_in_number, previous_ends_in_number, has_odd_regional_indicators = false, false, false
	-- The last base before this one that isn't SP, and its class.
	local nonspace_index, nonspace_class = 0, nil
	for base_index, right_class in ipairs(base_classes) do
		local left_class, left_last_index = base_classes[base_index - 1], base_last_indices[base_index - 1]
		if left_class and left_last_index then
			if left_class ~= SP then nonspace_index, nonspace_class = base_index - 1, left_class end
			local second_left_class, before_nonspace_class, second_right_class = base_classes[base_index - 2], base_classes[nonspace_index - 1], base_classes[base_index + 1]
			local break_value
			if left_class == BK then
				break_value = MANDATORY_BREAK
			elseif left_class == CR and right_class == LF then
				break_value = PROHIBITED_BREAK
			elseif left_class == CR or left_class == LF or left_class == NL then
				break_value = MANDATORY_BREAK
			elseif MANDATORY_BREAK_CLASSES[right_class] or right_class == SP or right_class == ZW then
				break_value = PROHIBITED_BREAK
			elseif nonspace_class == ZW then
				break_value = BREAK_OPPORTUNITY
			elseif ends_in_zwj[base_index - 1] then
				break_value = PROHIBITED_BREAK
			elseif left_class == WJ or right_class == WJ then
				break_value = PROHIBITED_BREAK
			elseif left_class == GL then
				break_value = PROHIBITED_BREAK
			elseif right_class == GL and left_class ~= SP and left_class ~= HY and left_class ~= HH then
				break_value = PROHIBITED_BREAK
			elseif LB13_CLASSES[right_class] then
				break_value = PROHIBITED_BREAK
			elseif nonspace_class == OP then
				break_value = PROHIBITED_BREAK
			elseif nonspace_class == QU and is_initial_punctuation(nonspace_index) and (before_nonspace_class == nil or LB15A_BEFORE[before_nonspace_class]) then
				break_value = PROHIBITED_BREAK
			elseif right_class == QU and is_final_punctuation(base_index) and (second_right_class == nil or LB15B_AFTER[second_right_class]) then
				break_value = PROHIBITED_BREAK
			elseif left_class == SP and right_class == IS and second_right_class == NU then
				break_value = BREAK_OPPORTUNITY
			elseif right_class == IS then
				break_value = PROHIBITED_BREAK
			elseif (nonspace_class == CL or nonspace_class == CP) and right_class == NS then
				break_value = PROHIBITED_BREAK
			elseif nonspace_class == B2 and right_class == B2 then
				break_value = PROHIBITED_BREAK
			elseif left_class == SP then
				break_value = BREAK_OPPORTUNITY
			elseif (right_class == QU and not is_initial_punctuation(base_index)) or (left_class == QU and not is_final_punctuation(base_index - 1)) then
				break_value = PROHIBITED_BREAK
			elseif right_class == QU and not is_east_asian(base_index - 1) then
				break_value = PROHIBITED_BREAK
			elseif right_class == QU and not is_east_asian(base_index + 1) then
				break_value = PROHIBITED_BREAK
			elseif left_class == QU and not is_east_asian(base_index) then
				break_value = PROHIBITED_BREAK
			elseif left_class == QU and not is_east_asian(base_index - 2) then
				break_value = PROHIBITED_BREAK
			elseif left_class == CB or right_class == CB then
				break_value = BREAK_OPPORTUNITY
			elseif (left_class == HY or left_class == HH) and ALPHABETIC[right_class] and (second_left_class == nil or LB20A_BEFORE[second_left_class]) then
				break_value = PROHIBITED_BREAK
			elseif NONSTART[right_class] or left_class == BB then
				break_value = PROHIBITED_BREAK
			elseif (left_class == HY or left_class == HH) and second_left_class == HL and right_class ~= HL then
				break_value = PROHIBITED_BREAK
			elseif left_class == SY and right_class == HL then
				break_value = PROHIBITED_BREAK
			elseif right_class == IN then
				break_value = PROHIBITED_BREAK
			elseif (ALPHABETIC[left_class] and right_class == NU) or (left_class == NU and ALPHABETIC[right_class]) then
				break_value = PROHIBITED_BREAK
			elseif (left_class == PR and IDEOGRAPHIC[right_class]) or (IDEOGRAPHIC[left_class] and right_class == PO) then
				break_value = PROHIBITED_BREAK
			elseif (AFFIX[left_class] and ALPHABETIC[right_class]) or (ALPHABETIC[left_class] and AFFIX[right_class]) then
				break_value = PROHIBITED_BREAK
			elseif AFFIX[right_class] and (((left_class == CL or left_class == CP) and previous_ends_in_number) or ends_in_number) then
				break_value = PROHIBITED_BREAK
			elseif AFFIX[left_class] and right_class == OP and (second_right_class == NU or (second_right_class == IS and base_classes[base_index + 2] == NU)) then
				break_value = PROHIBITED_BREAK
			elseif (AFFIX[left_class] or left_class == HY or left_class == IS) and right_class == NU then
				break_value = PROHIBITED_BREAK
			elseif right_class == NU and ends_in_number then
				break_value = PROHIBITED_BREAK
			elseif (left_class == JL and (right_class == JL or right_class == JV or right_class == H2 or right_class == H3)) or ((left_class == JV or left_class == H2) and (right_class == JV or right_class == JT))
				or ((left_class == JT or left_class == H3) and right_class == JT) then
				break_value = PROHIBITED_BREAK
			elseif (KOREAN[left_class] and right_class == PO) or (left_class == PR and KOREAN[right_class]) then
				break_value = PROHIBITED_BREAK
			elseif ALPHABETIC[left_class] and ALPHABETIC[right_class] then
				break_value = PROHIBITED_BREAK
			elseif left_class == AP and is_aksara(base_index) then
				break_value = PROHIBITED_BREAK
			elseif is_aksara(base_index - 1) and (right_class == VF or right_class == VI) then
				break_value = PROHIBITED_BREAK
			elseif left_class == VI and is_aksara(base_index - 2) and (right_class == AK or base_code_points[base_index] == DOTTED_CIRCLE) then
				break_value = PROHIBITED_BREAK
			elseif is_aksara(base_index - 1) and is_aksara(base_index) and second_right_class == VF then
				break_value = PROHIBITED_BREAK
			elseif left_class == IS and ALPHABETIC[right_class] then
				break_value = PROHIBITED_BREAK
			elseif (ALPHANUMERIC[left_class] and right_class == OP and not is_east_asian(base_index)) or (left_class == CP and not is_east_asian(base_index - 1) and ALPHANUMERIC[right_class]) then
				break_value = PROHIBITED_BREAK
			elseif left_class == RI and right_class == RI and has_odd_regional_indicators then
				break_value = PROHIBITED_BREAK
			elseif right_class == EM and (left_class == EB or has_flag(base_index - 1, FLAGS.pict_cn)) then
				break_value = PROHIBITED_BREAK
			else
				break_value = BREAK_OPPORTUNITY
			end
			breaks[left_last_index] = break_value
		end
		ends_in_number, previous_ends_in_number = right_class == NU or ((right_class == SY or right_class == IS) and ends_in_number), ends_in_number
		has_odd_regional_indicators = right_class == RI and not has_odd_regional_indicators
	end
	if base_count > MAX_REUSED_COUNT then base_classes, base_flags, base_code_points, base_last_indices, ends_in_zwj = {}, {}, {}, {}, {} end
	if code_points[1] then breaks[#code_points] = MANDATORY_BREAK end
	return breaks
end

return M
