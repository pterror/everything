-- The Script property of characters, and the division of text into runs of one script for shaping.
--
-- Scripts are ISO 15924 tags such as "Latn" or "Hira". "Zyyy" is Common, "Zinh" Inherited, and "Zzzz" Unknown, for unassigned and
-- private use code points. Script_Extensions isn't used: as in ICU and Pango, a Common or Inherited character takes the script of its
-- neighbors, whatever its extensions are.
local data = require("unicode.script_data")
local code_point_properties = require("unicode.code_point_properties")
local bidi_brackets = require("unicode.bidi_brackets_data")
local utf8 = require("unicode.utf8")

local M = {}

-- script_tag: nil if all characters of the run are Common, Inherited or Unknown.
--: ScriptRun = { first_code_point_index = Number, last_code_point_index = Number, script_tag = Optional(String) }
--: extends(ScriptRun, utf8.CodePointRange)

local starts, values, tags = data.starts, data.values, data.tags

local tag_indices = {} --: is(tag_indices, Map(String, Number))
for index, tag in ipairs(tags) do tag_indices[tag] = index end
local COMMON, INHERITED, UNKNOWN = assert(tag_indices.Zyyy), assert(tag_indices.Zinh), assert(tag_indices.Zzzz)

-- These functions represent a script by its index in `tags`.
local get_script = code_point_properties.create_code_point_property_value_lookup(starts, values, UNKNOWN)

function M.get_script_tag(code_point)
	--: is(code_point, Number)
	--: returns(String)
	return tags[get_script(code_point)] or "Zzzz"
end

local function is_specific(script)
	--: is(script, Number)
	--: returns(Boolean)
	return script ~= COMMON and script ~= INHERITED and script ~= UNKNOWN
end

-- Divides a part of a text into maximal runs of one script, in logical order. Uses the algorithm of ICU's UScriptRun and Pango's
-- pango-script.c: a character that is Common, Inherited or Unknown joins the run before it, or at the start of the text the run after it.
-- A closing bracket gets the script of its opening bracket (Bidi_Paired_Bracket, under canonical equivalence), so that brackets around a
-- text in another script are part of the text outside.
--
-- Call this for each bidi level run by itself. Then a Common character between two directions gets the script of its own direction.
function M.split_into_script_runs(code_points, first_index, last_index)
	--: is(code_points, List(Number)); is(first_index, Number); is(last_index, Number)
	--: returns(List(ScriptRun))
	local closing_by_opening, canonical_closing = bidi_brackets.opening, bidi_brackets.closing
	local runs = {} --: is(runs, List(ScriptRun))
	-- For each open bracket: the closing bracket that it needs, in its canonical form, and the script of the run that it's in.
	local needed_brackets, bracket_scripts, depth = {}, {}, 0
	--: is(needed_brackets, List(Number)); is(bracket_scripts, List(Number))
	local run_first_index, run_script = first_index, COMMON
	-- The brackets above this depth were opened while the script of the run was still unknown.
	local resolved_depth = 0
	for index = first_index, last_index do
		local code_point = code_points[index]
		if not code_point then error("split_into_script_runs: no code point " .. index) end
		local script = get_script(code_point)
		local closing_bracket = nil --: is(closing_bracket, Optional(Number))
		if script == COMMON then
			local needed_bracket = closing_by_opening[code_point]
			if needed_bracket then
				depth = depth + 1
				needed_brackets[depth], bracket_scripts[depth] = needed_bracket, run_script
			else
				closing_bracket = canonical_closing[code_point]
				if closing_bracket then
					while depth > 0 and needed_brackets[depth] ~= closing_bracket do depth = depth - 1 end
					resolved_depth = math.min(resolved_depth, depth)
					script = bracket_scripts[depth] or script
				end
			end
		end
		if is_specific(run_script) and is_specific(script) and run_script ~= script then
			runs[#runs + 1] = { first_code_point_index = run_first_index, last_code_point_index = index - 1, script_tag = tags[run_script] }
			run_first_index, run_script, resolved_depth = index, COMMON, depth
		end
		if not is_specific(run_script) and is_specific(script) then
			run_script = script
			for bracket_depth = resolved_depth + 1, depth do bracket_scripts[bracket_depth] = run_script end
			resolved_depth = depth
		end
		if closing_bracket and depth > 0 then
			depth = depth - 1
			resolved_depth = math.min(resolved_depth, depth)
		end
	end
	if first_index <= last_index then
		runs[#runs + 1] = { first_code_point_index = run_first_index, last_code_point_index = last_index, script_tag = is_specific(run_script) and tags[run_script] or nil }
	end
	return runs
end

return M
