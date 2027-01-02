-- Reads the metrics that a font has for formulas, from its MATH table (OpenType 1.9, "MATH - The mathematical typesetting table").
-- HarfBuzz's functions for it would only parse the table again.
local fonts = require("text.fonts")

--: local Face = fonts.Face

local M = {}

-- The MathValueRecords of the MathConstants table, in its order.
local CONSTANTS = "math_leading axis_height accent_base_height flattened_accent_base_height subscript_shift_down subscript_top_max subscript_baseline_drop_min superscript_shift_up " ..
	"superscript_shift_up_cramped superscript_bottom_min superscript_baseline_drop_max sub_superscript_gap_min superscript_bottom_max_with_subscript space_after_script upper_limit_gap_min " ..
	"upper_limit_baseline_rise_min lower_limit_gap_min lower_limit_baseline_drop_min stack_top_shift_up stack_top_display_shift_up stack_bottom_shift_down stack_bottom_display_shift_down stack_gap_min " ..
	"stack_display_gap_min stretch_stack_top_shift_up stretch_stack_bottom_shift_down stretch_stack_gap_above_min stretch_stack_gap_below_min fraction_numerator_shift_up " ..
	"fraction_numerator_display_shift_up fraction_denominator_shift_down fraction_denominator_display_shift_down fraction_numerator_gap_min fraction_numerator_display_gap_min fraction_rule_thickness " ..
	"fraction_denominator_gap_min fraction_denominator_display_gap_min skewed_fraction_horizontal_gap skewed_fraction_vertical_gap overbar_vertical_gap overbar_rule_thickness overbar_extra_ascender " ..
	"underbar_vertical_gap underbar_rule_thickness underbar_extra_descender radical_vertical_gap radical_display_vertical_gap radical_rule_thickness radical_extra_ascender radical_kern_before_degree " ..
	"radical_kern_after_degree"

-- All lengths are in font units.
--: GlyphPart = { glyph_id = Number, start_connector_length = Number, end_connector_length = Number, full_advance = Number, is_extender = Boolean }
-- Parts that together form a glyph of any size, from bottom to top or from left to right. Extenders can be repeated.
--: GlyphAssembly = { parts = List(GlyphPart), italic_correction = Number, min_connector_overlap = Number }
local MathFont = {}
MathFont.__index = MathFont

-- Reads 16 bits. Returns nil if the table ends before that.
local function read_unsigned(table_bytes, offset)
	--: is(table_bytes, String); is(offset, Number)
	--: returns(Optional(Number))
	local high_byte, low_byte = table_bytes:byte(offset + 1, offset + 2)
	return high_byte and low_byte and high_byte * 256 + low_byte or nil
end

local function read_signed(table_bytes, offset)
	--: is(table_bytes, String); is(offset, Number)
	--: returns(Optional(Number))
	local value = read_unsigned(table_bytes, offset)
	if not value then return nil end
	return value >= 32768 and value - 65536 or value
end

-- Returns the index of a glyph in a coverage table. Indexes start at 0.
local function find_coverage_index(table_bytes, coverage_offset, glyph_id)
	--: is(table_bytes, String); is(coverage_offset, Number); is(glyph_id, Number)
	--: returns(Optional(Number))
	local format, count = read_unsigned(table_bytes, coverage_offset), read_unsigned(table_bytes, coverage_offset + 2)
	if not format or not count then return nil end
	local record_size = format == 1 and 2 or 6
	local low, high = 0, count - 1
	while low <= high do
		local middle = math.floor((low + high) / 2)
		local record_offset = coverage_offset + 4 + middle * record_size
		local first_glyph_id = read_unsigned(table_bytes, record_offset)
		if not first_glyph_id then return nil end
		local last_glyph_id = first_glyph_id
		if format == 2 then last_glyph_id = read_unsigned(table_bytes, record_offset + 2) or first_glyph_id end
		if glyph_id < first_glyph_id then high = middle - 1
		elseif glyph_id > last_glyph_id then low = middle + 1
		elseif format == 2 then
			local start_coverage_index = read_unsigned(table_bytes, record_offset + 4)
			return start_coverage_index and start_coverage_index + glyph_id - first_glyph_id
		else return middle end
	end
	return nil
end

local math_fonts_by_face = weak_map()
--: is(math_fonts_by_face, Map(Face, MathFont))

-- Returns the same MathFont each time for a face. Its x_height and constants are in font units, or in percent if their name says so.
-- has_math_table: if false, there are no constants, variants or assemblies.
function M.get_math_font(face)
	--: is(face, Face)
	--: returns(MathFont)
	local known_font = math_fonts_by_face[face]
	if known_font then return known_font end
	local math_table = face.harfbuzz_face:read_table("MATH")
	local constants = {}
	--: is(constants, Map(String, Number))
	local constants_offset = math_table and read_unsigned(math_table, 4)
	if math_table and constants_offset then
		constants.script_percent, constants.script_script_percent = read_signed(math_table, constants_offset), read_signed(math_table, constants_offset + 2)
		constants.display_operator_min_height = read_unsigned(math_table, constants_offset + 6)
		local value_offset = constants_offset + 8
		for name in CONSTANTS:gmatch("%S+") do
			constants[name] = read_signed(math_table, value_offset)
			value_offset = value_offset + 4
		end
		constants.radical_degree_bottom_raise_percent = read_signed(math_table, value_offset)
	end
	-- OS/2 has sxHeight since version 2.
	local os2, x_height = face.harfbuzz_face:read_table("OS/2"), nil
	--: is(x_height, Optional(Number))
	if os2 and (read_unsigned(os2, 0) or 0) >= 2 then x_height = read_signed(os2, 86) end
	if not x_height or x_height <= 0 then
		local x_glyph_id = face.harfbuzz_font:find_glyph(0x78)
		local glyph_extents = x_glyph_id and face.harfbuzz_font:get_glyph_extents(x_glyph_id)
		x_height = glyph_extents and glyph_extents.y_bearing or face.units_per_em / 2
	end
	-- numberOfHMetrics in hhea. Glyphs without an entry in hmtx have the advance of the last entry.
	local hhea = face.harfbuzz_face:read_table("hhea")
	local width_count = hhea and read_unsigned(hhea, 34) or 1
	local math_font = setmetatable({ horizontal_metrics_table = face.harfbuzz_face:read_table("hmtx") or "", width_count = width_count, math_table = constants_offset and math_table or nil, has_math_table = constants_offset ~= nil and math_table ~= nil, constants = constants, x_height = x_height }, MathFont)
	--: is(math_font.math_table, Optional(String))
	math_fonts_by_face[face] = math_font
	return math_font
end

-- Returns the offset of the glyph's MathGlyphConstruction table.
local function find_glyph_construction(self, glyph_id, is_horizontal)
	--: is(self, MathFont); is(glyph_id, Number); is(is_horizontal, Boolean)
	--: returns(Optional(Number))
	local table_bytes = self.math_table
	local variants_offset = table_bytes and read_unsigned(table_bytes, 8)
	if not table_bytes or not variants_offset or variants_offset == 0 then return nil end
	local coverage_offset, vertical_glyph_count = read_unsigned(table_bytes, variants_offset + (is_horizontal and 4 or 2)), read_unsigned(table_bytes, variants_offset + 6)
	if not coverage_offset or coverage_offset == 0 or not vertical_glyph_count then return nil end
	local coverage_index = find_coverage_index(table_bytes, variants_offset + coverage_offset, glyph_id)
	local offset = coverage_index and read_unsigned(table_bytes, variants_offset + 10 + 2 * (coverage_index + (is_horizontal and vertical_glyph_count or 0)))
	return offset and offset ~= 0 and variants_offset + offset or nil
end

-- Returns the glyph itself and its larger variants, from small to large.
-- is_horizontal: whether the variants are wider, not higher.
function MathFont:list_glyph_variants(glyph_id, is_horizontal)
	--: is(glyph_id, Number); is(is_horizontal, Boolean)
	--: returns(List(Number))
	local glyph_ids, table_bytes = { glyph_id }, self.math_table
	--: is(glyph_ids, List(Number))
	local construction_offset = find_glyph_construction(self, glyph_id, is_horizontal)
	if not table_bytes or not construction_offset then return glyph_ids end
	for i = 0, (read_unsigned(table_bytes, construction_offset + 2) or 0) - 1 do
		local variant_glyph_id = read_unsigned(table_bytes, construction_offset + 4 + 4 * i)
		if variant_glyph_id and variant_glyph_id ~= glyph_id then glyph_ids[#glyph_ids + 1] = variant_glyph_id end
	end
	return glyph_ids
end

function MathFont:get_glyph_assembly(glyph_id, is_horizontal)
	--: is(glyph_id, Number); is(is_horizontal, Boolean)
	--: returns(Optional(GlyphAssembly))
	local table_bytes = self.math_table
	local construction_offset = find_glyph_construction(self, glyph_id, is_horizontal)
	local variants_offset, assembly_offset = table_bytes and read_unsigned(table_bytes, 8), table_bytes and construction_offset and read_unsigned(table_bytes, construction_offset)
	if not table_bytes or not construction_offset or not variants_offset or not assembly_offset or assembly_offset == 0 then return nil end
	local assembly_start = construction_offset + assembly_offset
	local parts = {}
	--: is(parts, List(GlyphPart))
	for i = 0, (read_unsigned(table_bytes, assembly_start + 4) or 0) - 1 do
		local part_offset = assembly_start + 6 + 10 * i
		local part_glyph_id, start_connector_length, end_connector_length, full_advance, flags = read_unsigned(table_bytes, part_offset), read_unsigned(table_bytes, part_offset + 2), read_unsigned(table_bytes, part_offset + 4), read_unsigned(table_bytes, part_offset + 6),
			read_unsigned(table_bytes, part_offset + 8)
		if part_glyph_id and start_connector_length and end_connector_length and full_advance and flags then parts[#parts + 1] = { glyph_id = part_glyph_id, start_connector_length = start_connector_length, end_connector_length = end_connector_length, full_advance = full_advance, is_extender = flags % 2 == 1 } end
	end
	if #parts == 0 then return nil end
	return { parts = parts, italic_correction = read_signed(table_bytes, assembly_start) or 0, min_connector_overlap = read_unsigned(table_bytes, variants_offset) or 0 }
end

-- Ignores font variations.
function MathFont:get_advance(glyph_id)
	--: is(glyph_id, Number)
	--: returns(Number)
	local horizontal_metrics_table, width_count = self.horizontal_metrics_table, self.width_count
	return read_unsigned(horizontal_metrics_table, 4 * math.min(glyph_id, width_count - 1)) or 0
end

-- Returns 0 if the font has none for the glyph.
function MathFont:get_italic_correction(glyph_id)
	--: is(glyph_id, Number)
	--: returns(Number)
	local table_bytes = self.math_table
	local glyph_info_offset = table_bytes and read_unsigned(table_bytes, 6)
	local italics_offset = table_bytes and glyph_info_offset and glyph_info_offset ~= 0 and read_unsigned(table_bytes, glyph_info_offset)
	if not table_bytes or not glyph_info_offset or not italics_offset or italics_offset == 0 then return 0 end
	local italics_start = glyph_info_offset + italics_offset
	local coverage_offset = read_unsigned(table_bytes, italics_start)
	local coverage_index = coverage_offset and coverage_offset ~= 0 and find_coverage_index(table_bytes, italics_start + coverage_offset, glyph_id)
	return coverage_index and read_signed(table_bytes, italics_start + 4 + 4 * coverage_index) or 0
end

return M
