-- Which version of an extension for VS Code is newer, and which versions of VS Code can run it.
--
--   compare_extension_versions(one, other) -> -1, 0 or 1, or nil if either isn't a version "major.minor.patch", with or without "-suffix". Without a suffix is newer than with one
--   can_program_run_engine_range(engine_range, program_version) -> whether a program of this VS Code version accepts an extension whose engines.vscode is engine_range
--     As isVersionValid in src/vs/platform/extensions/common/extensionValidator.ts. A range with a date as its suffix ("-20250101") also asks for a build of that day or later, which
--     isn't known here, so such a range only accepts versions above it
local M = {}

local function version_parts(version)
	--: is(version, String)
	--: returns(Optional(List(Number)), Optional(String))
	local major, minor, patch, suffix = version:match("^(%d+)%.(%d+)%.(%d+)(.*)$")
	if not major or not suffix or suffix ~= "" and not suffix:find("^[-+]") then return nil, nil end
	return { tonumber(major) or 0, tonumber(minor) or 0, tonumber(patch) or 0 }, suffix
end

function M.compare_extension_versions(one, other)
	--: is(one, String); is(other, String)
	--: returns(Optional(Number))
	local parts, suffix = version_parts(one)
	local other_parts, other_suffix = version_parts(other)
	if not parts or not other_parts or not suffix or not other_suffix then return nil end
	for i = 1, 3 do
		local number, other_number = parts[i] or 0, other_parts[i] or 0
		if number ~= other_number then return number < other_number and -1 or 1 end
	end
	if suffix == other_suffix then return 0 end
	if suffix == "" then return 1 end
	if other_suffix == "" then return -1 end
	return suffix < other_suffix and -1 or 1
end

function M.can_program_run_engine_range(engine_range, program_version)
	--: is(engine_range, String); is(program_version, String)
	--: returns(Boolean)
	local range = engine_range:match("^%s*(.-)%s*$") or ""
	if range == "*" then return true end
	local program = version_parts(program_version)
	if not program then return false end
	local operator, rest = range:match("^([%^>=]*)(.*)$")
	if not rest or operator ~= "" and operator ~= "^" and operator ~= ">=" then return false end
	local major_text, minor_text, patch_text, suffix = rest:match("^([%dx]+)%.([%dx]+)%.([%dx]+)(.*)$")
	if not major_text or not minor_text or not patch_text or not suffix or suffix ~= "" and not suffix:find("^%-") then return false end
	local major, minor, patch = tonumber(major_text) or 0, tonumber(minor_text) or 0, tonumber(patch_text) or 0
	local is_major_exact, is_minor_exact, is_patch_exact = major_text ~= "x", minor_text ~= "x", patch_text ~= "x"
	-- A range must say which API it was written for: the major version, and below 1.0.0 the minor one too.
	if major == 0 then
		if not is_major_exact or not is_minor_exact then return false end
	elseif not is_major_exact then return false end
	local own_major, own_minor, own_patch = program[1] or 0, program[2] or 0, program[3] or 0
	local has_date = suffix:find("^%-%d%d%d%d%d%d%d%d$") ~= nil
	local function is_above_or_equal()
		--: returns(Boolean)
		if own_major ~= major then return own_major > major end
		if own_minor ~= minor then return own_minor > minor end
		if own_patch ~= patch then return own_patch > patch end
		return not has_date
	end
	if operator == ">=" then return is_above_or_equal() end
	if operator == "^" then
		if major == 0 then is_patch_exact = false
		else is_minor_exact, is_patch_exact = false, false end
	end
	-- Anything below 1.0.0 accepts 1.x.x, unless all three numbers are exact.
	if own_major == 1 and major == 0 and not (is_major_exact and is_minor_exact and is_patch_exact) then
		major, minor, patch, is_major_exact, is_minor_exact, is_patch_exact = 1, 0, 0, true, false, false
	end
	if own_major ~= major then return own_major > major and not is_major_exact end
	if own_minor ~= minor then return own_minor > minor and not is_minor_exact end
	if own_patch ~= patch then return own_patch > patch and not is_patch_exact end
	return not has_date
end

return M
