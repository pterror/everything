-- The Unicode Bidirectional Algorithm (UAX #9), up to the order of the characters in a line (L2). The names in capital letters are the
-- rules and Bidi_Class values of UAX #9. Mirroring (L4) is left to the shaper, which does it in right-to-left runs.
local data = require("unicode.bidi_data")
local code_point_properties = require("unicode.code_point_properties")
local brackets = require("unicode.bidi_brackets_data")
local utf8 = require("unicode.utf8")

-- The base direction of a paragraph.
--: BaseDirection = OneOf("ltr", "rtl")
-- paragraph_level: 0 is left-to-right, 1 right-to-left (P2, P3).
-- resolved_levels: The level of each code point before L1. Characters that X9 removes have the level of the character before them, or the
--   paragraph level at the start, so that they stay beside their neighbor in visual order.
-- bidi_classes: The number of the Bidi_Class of each code point.
-- has_only_paragraph_level: Whether every code point has the paragraph level. Then both lists are empty.
--: BidiParagraph = { paragraph_level = Number, resolved_levels = List(Number), bidi_classes = List(Number), has_only_paragraph_level = Boolean }
-- Consecutive code points of one level, in logical order. If the level is odd, they are drawn from right to left.
--: LevelRun = { first_code_point_index = Number, last_code_point_index = Number, embedding_level = Number }
--: extends(LevelRun, utf8.CodePointRange)

-- An entry of the directional status stack (X1-X8). status_after_pdi, status_after_pdf: The entry that a PDI or a PDF returns to, or nil if
-- it has nothing to close.
--: DirectionalStatus = { status_level = Number, override_class = Optional(Number), status_after_pdi = Optional(DirectionalStatus), status_after_pdf = Optional(DirectionalStatus) }

-- A level run (BD7) of the characters that X9 doesn't remove.
-- level_before, level_after: The levels of the adjacent runs.
-- kept_indices, kept_classes: The index of each character, and its class after X1-X8.
-- matching_pdi_index: If the run ends in an isolate initiator, the index of the matching PDI, or nil if there is none.
--: UnresolvedLevelRun = { first_index = Number, run_level = Number, level_before = Number, level_after = Number, kept_indices = List(Number), kept_classes = List(Number), ends_in_initiator = Boolean, matching_pdi_index = Optional(Number) }

-- closing_bracket: The canonical form of the bracket that closes this one. sequence_index: Its index in the isolating run sequence.
--: OpenBracket = { closing_bracket = Number, sequence_index = Number, stack_depth = Number, enclosing_bracket = Optional(OpenBracket) }

local M = {}

local starts, values = data.starts, data.values

local CLASS = {}
for index, name in ipairs(data.classes) do CLASS[name] = index end
-- Bidi_Class numbers by the short names of the classes, as get_bidi_class returns them.
M.bidi_class_numbers = CLASS

local L, R, AL, EN, AN, ON = assert(CLASS.L), assert(CLASS.R), assert(CLASS.AL), assert(CLASS.EN), assert(CLASS.AN), assert(CLASS.ON)
local ES, ET, CS, NSM, BN, B, S = CLASS.ES, CLASS.ET, CLASS.CS, CLASS.NSM, CLASS.BN, CLASS.B, CLASS.S
local LRE, LRO, RLE, RLO, PDF, LRI, RLI, FSI, PDI = CLASS.LRE, CLASS.LRO, CLASS.RLE, CLASS.RLO, CLASS.PDF, CLASS.LRI, CLASS.RLI, CLASS.FSI, CLASS.PDI

-- max_depth of BD2.
local MAX_DEPTH = 125
-- The size of the bracket stack in BD16.
local MAX_OPEN_BRACKETS = 63

local REMOVED_BY_X9 = code_point_properties.create_unicode_property_value_set_from_names(CLASS, "BN", "LRE", "LRO", "RLE", "RLO", "PDF")
local ISOLATE_INITIATORS = code_point_properties.create_unicode_property_value_set_from_names(CLASS, "LRI", "RLI", "FSI")
-- NI in N1 and N2.
local NEUTRAL = code_point_properties.create_unicode_property_value_set_from_names(CLASS, "B", "S", "WS", "ON", "LRI", "RLI", "FSI", "PDI")
-- Characters that L1 resets to the paragraph level at the end of a line, or before a segment or paragraph separator.
local RESET_AT_LINE_END = code_point_properties.create_unicode_property_value_set_from_names(CLASS, "WS", "LRI", "RLI", "FSI", "PDI", "BN", "LRE", "LRO", "RLE", "RLO", "PDF")
-- Without these classes, all characters of a left-to-right paragraph have level 0.
local NEEDS_RESOLUTION = code_point_properties.create_unicode_property_value_set_from_names(CLASS, "R", "AL", "AN", "LRE", "LRO", "RLE", "RLO", "LRI", "RLI", "FSI")

local find_bidi_class = code_point_properties.create_code_point_property_value_lookup(starts, values, L)

-- Returns the number of the Bidi_Class of a code point, see bidi_class_numbers.
function M.get_bidi_class(code_point)
	--: is(code_point, Number)
	--: returns(Number)
	return find_bidi_class(code_point)
end

-- Returns the index of the matching PDI by the index of each isolate initiator (BD9).
local function match_isolates(classes)
	local matching_pdi_indices, open_initiators = {}, {}
	for index, class in ipairs(classes) do
		if ISOLATE_INITIATORS[class] then
			open_initiators[#open_initiators + 1] = index
		elseif class == PDI then
			local initiator = table.remove(open_initiators)
			if initiator then matching_pdi_indices[initiator] = index end
		end
	end
	return matching_pdi_indices
end

-- Returns the level that the first strong character outside of isolates decides (P2, P3), or nil if there is none.
-- end_index: The search ends before this index. If nil, at the end of the paragraph.
local function find_first_strong_level(classes, matching_pdi_indices, start_index, end_index)
	local index = start_index
	local class = classes[index]
	while class and index ~= end_index do
		if class == L then
			return 0
		elseif class == R or class == AL then
			return 1
		elseif ISOLATE_INITIATORS[class] then
			local pdi_index = matching_pdi_indices[index]
			if not pdi_index then return nil end
			index = pdi_index
		end
		index = index + 1
		class = classes[index]
	end
	return nil
end

local function next_embedding_level(level, is_rtl)
	return (level % 2 == 1) == is_rtl and level + 2 or level + 1
end

-- Applies X1-X10: writes the explicit levels to `levels`, and returns the level runs.
local function resolve_explicit_levels(classes, matching_pdi_indices, paragraph_level, levels)
	local current_status = { status_level = paragraph_level, override_class = nil, status_after_pdi = nil, status_after_pdf = nil }
	--: is(current_status, DirectionalStatus)
	local overflow_isolate_count, overflow_embedding_count = 0, 0
	local runs, run = {}, nil
	--: is(run, Optional(UnresolvedLevelRun))
	for index, class in ipairs(classes) do
		-- The entry that decides the level and class of this character.
		local character_status = current_status
		if class == RLE or class == LRE or class == RLO or class == LRO then
			local level = next_embedding_level(current_status.status_level, class == RLE or class == RLO)
			if level <= MAX_DEPTH and overflow_isolate_count == 0 and overflow_embedding_count == 0 then
				current_status = { status_level = level, override_class = class == RLO and R or class == LRO and L or nil, status_after_pdi = current_status.status_after_pdi,
					status_after_pdf = current_status }
			elseif overflow_isolate_count == 0 then
				overflow_embedding_count = overflow_embedding_count + 1
			end
		elseif ISOLATE_INITIATORS[class] then
			local is_rtl = class == RLI or class == FSI and find_first_strong_level(classes, matching_pdi_indices, index + 1, matching_pdi_indices[index]) == 1
			local level = next_embedding_level(current_status.status_level, is_rtl)
			if level <= MAX_DEPTH and overflow_isolate_count == 0 and overflow_embedding_count == 0 then
				current_status = { status_level = level, override_class = nil, status_after_pdi = current_status, status_after_pdf = nil }
			else
				overflow_isolate_count = overflow_isolate_count + 1
			end
		elseif class == PDI then
			if overflow_isolate_count > 0 then
				overflow_isolate_count = overflow_isolate_count - 1
			elseif current_status.status_after_pdi then
				overflow_embedding_count = 0
				current_status = current_status.status_after_pdi
			end
			character_status = current_status
		elseif class == PDF then
			if overflow_isolate_count > 0 then
				-- X7: nothing.
			elseif overflow_embedding_count > 0 then
				overflow_embedding_count = overflow_embedding_count - 1
			elseif current_status.status_after_pdf then
				current_status = current_status.status_after_pdf
			end
		end
		local level = class == B and paragraph_level or character_status.status_level
		levels[index] = level
		if not REMOVED_BY_X9[class] then
			if not run or run.run_level ~= level then
				local level_before = run and run.run_level or paragraph_level
				if run then run.level_after = level end
				local new_run = { first_index = index, run_level = level, level_before = level_before, level_after = paragraph_level, kept_indices = {}, kept_classes = {},
					ends_in_initiator = false, matching_pdi_index = nil }
				--: is(new_run, UnresolvedLevelRun)
				local run_index = #runs + 1
				runs[run_index] = new_run
				run = runs[run_index]
			end
			run.kept_indices[#run.kept_indices + 1] = index
			run.kept_classes[#run.kept_classes + 1] = class ~= B and character_status.override_class or class
			run.ends_in_initiator = ISOLATE_INITIATORS[class] == true
			run.matching_pdi_index = matching_pdi_indices[index]
		end
	end
	return runs
end

-- Returns the direction as which N0-N2 treat a class: L or R (also for EN and AN), or nil if it has none.
local function strong_direction(class)
	if class == L then return L end
	if class == R or class == EN or class == AN then return R end
	return nil
end

-- Sets the class of a bracket, and of the characters after it that were NSM before W1 (N0).
local function set_bracket_class(resolved_classes, kept_classes, sequence_index, class)
	repeat
		resolved_classes[sequence_index] = class
		sequence_index = sequence_index + 1
	until kept_classes[sequence_index] ~= NSM
end

-- Returns the bracket pairs (BD16) in the order of their opening brackets.
local function find_bracket_pairs(resolved_classes, kept_indices, code_points)
	local found_pairs = {}
	local innermost_bracket = nil
	--: is(innermost_bracket, Optional(OpenBracket))
	for sequence_index, index in ipairs(kept_indices) do
		local code_point = resolved_classes[sequence_index] == ON and code_points[index]
		local needed_closing_bracket = code_point and brackets.opening[code_point]
		local closing_bracket = code_point and brackets.closing[code_point]
		if needed_closing_bracket then
			local stack_depth = innermost_bracket and innermost_bracket.stack_depth + 1 or 1
			if stack_depth > MAX_OPEN_BRACKETS then break end
			innermost_bracket = { closing_bracket = needed_closing_bracket, sequence_index = sequence_index, stack_depth = stack_depth, enclosing_bracket = innermost_bracket }
		elseif closing_bracket then
			local bracket = innermost_bracket
			while bracket and bracket.closing_bracket ~= closing_bracket do bracket = bracket.enclosing_bracket end
			if bracket then
				found_pairs[#found_pairs + 1] = { opening_index = bracket.sequence_index, closing_index = sequence_index }
				innermost_bracket = bracket.enclosing_bracket
			end
		end
	end
	table.sort(found_pairs, function(pair, other_pair) return pair.opening_index < other_pair.opening_index end)
	return found_pairs
end

-- Applies N0 to an isolating run sequence.
local function resolve_brackets(resolved_classes, kept_classes, kept_indices, code_points, embedding_direction, sos)
	local opposite_direction = embedding_direction == L and R or L
	for _, pair in ipairs(find_bracket_pairs(resolved_classes, kept_indices, code_points)) do
		local contains_embedding_direction, contains_opposite_direction = false, false
		for sequence_index = pair.opening_index + 1, pair.closing_index - 1 do
			local direction = strong_direction(resolved_classes[sequence_index])
			if direction == embedding_direction then
				contains_embedding_direction = true
				break
			elseif direction then
				contains_opposite_direction = true
			end
		end
		local class = nil
		if contains_embedding_direction then
			class = embedding_direction
		elseif contains_opposite_direction then
			local preceding_direction = sos
			for sequence_index = pair.opening_index - 1, 1, -1 do
				local direction = strong_direction(resolved_classes[sequence_index])
				if direction then
					preceding_direction = direction
					break
				end
			end
			class = preceding_direction == opposite_direction and opposite_direction or embedding_direction
		end
		if class then
			set_bracket_class(resolved_classes, kept_classes, pair.opening_index, class)
			set_bracket_class(resolved_classes, kept_classes, pair.closing_index, class)
		end
	end
end

local function set_classes(resolved_classes, start_index, end_index, class)
	for sequence_index = start_index, end_index do resolved_classes[sequence_index] = class end
end

-- Applies W1-W7, N0-N2 and I1-I2 to an isolating run sequence, and writes the levels of its characters to `levels`.
local function resolve_sequence(levels, embedding_level, kept_indices, kept_classes, sos, eos, code_points)
	local resolved_classes = {}
	local embedding_direction = embedding_level % 2 == 0 and L or R
	-- W1-W3
	local previous_class, last_strong_class = sos, sos
	for sequence_index, class in ipairs(kept_classes) do
		if class == NSM then class = (ISOLATE_INITIATORS[previous_class] or previous_class == PDI) and ON or previous_class end
		previous_class = class
		if class == L or class == R or class == AL then
			last_strong_class = class
			if class == AL then class = R end
		elseif class == EN and last_strong_class == AL then
			class = AN
		end
		resolved_classes[sequence_index] = class
	end
	-- W4, and W5 for ET after EN
	for sequence_index, class in ipairs(resolved_classes) do
		local class_before, class_after = resolved_classes[sequence_index - 1], resolved_classes[sequence_index + 1]
		if class == ES and class_before == EN and class_after == EN then
			resolved_classes[sequence_index] = EN
		elseif class == CS and (class_before == EN or class_before == AN) and class_after == class_before then
			resolved_classes[sequence_index] = class_before
		end
	end
	for sequence_index, class in ipairs(resolved_classes) do
		if class == ET and resolved_classes[sequence_index - 1] == EN then resolved_classes[sequence_index] = EN end
	end
	-- W5 for ET before EN
	for sequence_index = #resolved_classes - 1, 1, -1 do
		if resolved_classes[sequence_index] == ET and resolved_classes[sequence_index + 1] == EN then resolved_classes[sequence_index] = EN end
	end
	-- W6, W7
	last_strong_class = sos
	for sequence_index, class in ipairs(resolved_classes) do
		if class == ES or class == ET or class == CS then
			resolved_classes[sequence_index] = ON
		elseif class == L or class == R then
			last_strong_class = class
		elseif class == EN and last_strong_class == L then
			resolved_classes[sequence_index] = L
		end
	end
	resolve_brackets(resolved_classes, kept_classes, kept_indices, code_points, embedding_direction, sos)
	-- N1, N2
	local preceding_direction, first_neutral_index = sos, nil
	for sequence_index, class in ipairs(resolved_classes) do
		if NEUTRAL[class] then
			first_neutral_index = first_neutral_index or sequence_index
		else
			local direction = class == L and L or R
			if first_neutral_index then set_classes(resolved_classes, first_neutral_index, sequence_index - 1, preceding_direction == direction and direction or embedding_direction) end
			preceding_direction, first_neutral_index = direction, nil
		end
	end
	if first_neutral_index then set_classes(resolved_classes, first_neutral_index, #resolved_classes, preceding_direction == eos and eos or embedding_direction) end
	-- I1, I2
	for sequence_index, index in ipairs(kept_indices) do
		local class = resolved_classes[sequence_index]
		if embedding_level % 2 == 0 then
			if class == R then
				levels[index] = embedding_level + 1
			elseif class == AN or class == EN then
				levels[index] = embedding_level + 2
			end
		elseif class == L or class == EN or class == AN then
			levels[index] = embedding_level + 1
		end
	end
end

-- Forms the isolating run sequences (X10) and resolves each.
local function resolve_sequences(runs, levels, paragraph_level, code_points)
	--: is(runs, List(UnresolvedLevelRun))
	--: returns()
	local run_by_first_index, is_continuation = {}, {}
	for _, run in ipairs(runs) do run_by_first_index[run.first_index] = run end
	for _, run in ipairs(runs) do
		if not is_continuation[run] then
			local kept_indices, kept_classes, last_run = run.kept_indices, run.kept_classes, run
			-- BD13: continue with the run that begins with the matching PDI.
			local following = run.matching_pdi_index and run_by_first_index[run.matching_pdi_index]
			while following do
				for _, index in ipairs(following.kept_indices) do kept_indices[#kept_indices + 1] = index end
				for _, class in ipairs(following.kept_classes) do kept_classes[#kept_classes + 1] = class end
				is_continuation[following] = true
				last_run = following
				following = following.matching_pdi_index and run_by_first_index[following.matching_pdi_index]
			end
			local level_after = last_run.ends_in_initiator and paragraph_level or last_run.level_after
			local sos = math.max(run.run_level, run.level_before) % 2 == 0 and L or R
			local eos = math.max(run.run_level, level_after) % 2 == 0 and L or R
			resolve_sequence(levels, run.run_level, kept_indices, kept_classes, sos, eos, code_points)
		end
	end
end

local LEFT_TO_RIGHT_PARAGRAPH = { paragraph_level = 0, resolved_levels = {}, bidi_classes = {}, has_only_paragraph_level = true }
--: is(LEFT_TO_RIGHT_PARAGRAPH, BidiParagraph)

-- Resolves the levels of one paragraph (P2-I2). Separate the paragraphs before: a character of class B, such as U+2029, must be the last.
-- base_direction: If nil, the first strong character decides (P2, P3).
function M.resolve_paragraph(code_points, base_direction)
	--: is(code_points, List(Number)); is(base_direction, Optional(BaseDirection))
	--: returns(BidiParagraph)
	local is_left_to_right = base_direction ~= "rtl"
	for _, code_point in ipairs(code_points) do
		if NEEDS_RESOLUTION[M.get_bidi_class(code_point)] then is_left_to_right = false end
		if not is_left_to_right then break end
	end
	if is_left_to_right then return LEFT_TO_RIGHT_PARAGRAPH end
	local classes, levels = {}, {}
	for index, code_point in ipairs(code_points) do classes[index] = M.get_bidi_class(code_point) end
	local matching_pdi_indices = match_isolates(classes)
	local paragraph_level = base_direction == "rtl" and 1 or base_direction ~= "ltr" and find_first_strong_level(classes, matching_pdi_indices, 1, nil) or 0
	resolve_sequences(resolve_explicit_levels(classes, matching_pdi_indices, paragraph_level, levels), levels, paragraph_level, code_points)
	for index, class in ipairs(classes) do
		if REMOVED_BY_X9[class] then levels[index] = levels[index - 1] or paragraph_level end
	end
	local paragraph = { paragraph_level = paragraph_level, resolved_levels = levels, bidi_classes = classes, has_only_paragraph_level = false }
	--: is(paragraph, BidiParagraph)
	return paragraph
end

-- Returns the maximal runs of one level before L1, in logical order. code_point_count: The length of the paragraph.
function M.list_level_runs(paragraph, code_point_count)
	--: is(paragraph, BidiParagraph); is(code_point_count, Number)
	--: returns(List(LevelRun))
	if paragraph.has_only_paragraph_level then
		return code_point_count > 0 and { { first_code_point_index = 1, last_code_point_index = code_point_count, embedding_level = paragraph.paragraph_level } } or {}
	end
	local runs, current_run = {}, nil
	--: is(runs, List(LevelRun)); is(current_run, Optional(LevelRun))
	for index, level in ipairs(paragraph.resolved_levels) do
		if current_run and current_run.embedding_level == level then
			current_run.last_code_point_index = index
		else
			local run_index = #runs + 1
			runs[run_index] = { first_code_point_index = index, last_code_point_index = index, embedding_level = level }
			current_run = runs[run_index]
		end
	end
	return runs
end

local function reverse(runs, start_index, end_index)
	--: is(runs, List(LevelRun)); is(start_index, Number); is(end_index, Number)
	--: returns()
	while start_index < end_index do
		runs[start_index], runs[end_index] = runs[end_index], runs[start_index]
		start_index, end_index = start_index + 1, end_index - 1
	end
end

-- Returns the maximal runs of one level after L1, in logical order.
local function list_logical_runs_of_line(paragraph, first_index, last_index)
	--: is(paragraph, BidiParagraph); is(first_index, Number); is(last_index, Number)
	--: returns(List(LevelRun))
	if paragraph.has_only_paragraph_level and first_index <= last_index then
		return { { first_code_point_index = first_index, last_code_point_index = last_index, embedding_level = paragraph.paragraph_level } }
	end
	local runs, run = {}, nil
	--: is(runs, List(LevelRun)); is(run, Optional(LevelRun))
	local is_reset = true
	for index = last_index, first_index, -1 do
		local class, level = paragraph.bidi_classes[index], paragraph.resolved_levels[index]
		if not class or not level then error("bidi: no code point " .. index) end
		if class == S or class == B then
			is_reset = true
		elseif not RESET_AT_LINE_END[class] then
			is_reset = false
		end
		if is_reset then level = paragraph.paragraph_level end
		if run and run.embedding_level == level then
			run.first_code_point_index = index
		else
			local run_index = #runs + 1
			runs[run_index] = { first_code_point_index = index, last_code_point_index = index, embedding_level = level }
			run = runs[run_index]
		end
	end
	reverse(runs, 1, #runs)
	return runs
end

-- Returns the runs of one level of a line, from left to right (L1, L2). first_index, last_index: The first and last code point of the line.
function M.list_visual_runs_of_line(paragraph, first_index, last_index)
	--: is(paragraph, BidiParagraph); is(first_index, Number); is(last_index, Number)
	--: returns(List(LevelRun))
	local runs = list_logical_runs_of_line(paragraph, first_index, last_index)
	local highest_level, lowest_odd_level = 0, math.huge
	for _, run in ipairs(runs) do
		highest_level = math.max(highest_level, run.embedding_level)
		if run.embedding_level % 2 == 1 then lowest_odd_level = math.min(lowest_odd_level, run.embedding_level) end
	end
	-- L2: from the highest level down to the lowest odd level, reverse every maximal sequence of runs of that level or higher.
	for level = highest_level, lowest_odd_level, -1 do
		local start_index = nil
		for run_index, run in ipairs(runs) do
			if run.embedding_level >= level then
				start_index = start_index or run_index
			elseif start_index then
				reverse(runs, start_index, run_index - 1)
				start_index = nil
			end
		end
		if start_index then reverse(runs, start_index, #runs) end
	end
	return runs
end

return M
