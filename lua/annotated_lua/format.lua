-- format.lua [--check] <file>...: writes the files as the style in repository.lua has them, and says which it changed.
-- format.lua [--check] --all: all Lua files of the standard input, each followed by a zero byte, once repository.lua says that formatting is on.
--   --check: only says which would change, and fails if there are any; so does `writes = false` in repository.lua
-- It fails for a file that can't be formatted, says why, and leaves it as it is. So it does when the style leaves something unanswered or contradicts itself.
-- For an editor: lua/formatting/formatter.lua gives the edits of one text.
local outside = ...
local flat = require("annotated_lua.flat")
local create_native_path_unchanged_file_writer = require("annotated_lua.saving_over_unchanged_files").create_native_path_unchanged_file_writer
local settings = require("pdog.conventions").formatting
local formatter = outside.library("formatting.formatter")
local source_edits = outside.library("text.source_edits")
local write_native_path_if_unchanged = create_native_path_unchanged_file_writer(source_edits, outside.programs, outside.sha256)
local style = outside.library(settings.style)

local writes, is_all, paths = settings.writes, false, {}
for _, argument in ipairs(outside.arguments) do
	if argument == "--check" then
		writes = false
	elseif argument == "--all" then
		is_all = true
	else
		paths[#paths + 1] = argument
	end
end
if is_all then
	if not settings.is_on then
		outside.print("format: it is off in lua/pdog/conventions.lua")
		return true
	end
	for path in outside.input():gmatch("[^%z]+") do
		if path:find("%.lua$") then
			paths[#paths + 1] = path
		end
	end
end

local start = outside.clock()
-- What it depends on is all that was loaded, so nothing may be loaded after this.
local cache = outside.cache()
local sources, hashes = {}, {}
for index, path in ipairs(paths) do
	sources[index] = outside.read(path)
	hashes[index] = outside.sha256(sources[index])
end
local function finish(changed, failures, last)
	if cache then
		if failures == 0 and (changed == 0 or writes) then
			cache.put(cache.entry_key("all formatted", table.concat(last)), true)
		end
		cache.finish()
	end
	outside.print(("format: %d files, %d %s, %d failures, %.2f s"):format(#paths, changed, writes and "changed" or "would change", failures, outside.clock() - start))
	return failures == 0 and #paths > 0 and (writes or changed == 0)
end
if cache and cache.has(cache.entry_key("all formatted", table.concat(hashes))) then
	return finish(0, 0, hashes)
end

-- Made only if there is a file that isn't known.
local format
local function edits_of(source)
	if not format then
		local faults
		format, faults = formatter.create_formatter({ syntax_tree_reader = flat, compile_to_bytecode = outside.compile }, style)
		for _, fault in ipairs(faults) do
			outside.print_error("lua/" .. settings.style:gsub("%.", "/") .. ".lua: " .. fault.message)
		end
	end
	if format then
		return format.list_edits(source)
	end
end

local changed, failures = 0, 0
for index, path in ipairs(paths) do
	local key = cache and cache.entry_key("formatted " .. path, hashes[index])
	if not key or not cache.has(key) then
		local source = sources[index]
		local edits, text = edits_of(source)
		if not format then
			return false
		end
		if not edits then
			failures = failures + 1
			outside.print_error(path .. ": it isn't formatted: " .. text)
		else
			local good, why = true, nil
			if text ~= source then
				local _, lines = source:sub(1, edits[1].from_byte):gsub("\n", "")
				if writes then
					good, why = write_native_path_if_unchanged(path, hashes[index], text)
				end
				if good then
					changed = changed + 1
					outside.print(("%s:%d: %s"):format(path, lines + 1, writes and "formatted" or "it isn't formatted"))
				else
					failures = failures + 1
					outside.print_error(path .. ": it isn't formatted: " .. why)
				end
			end
			if good and (writes or text == source) then
				hashes[index] = outside.sha256(text)
				if cache then
					cache.put(cache.entry_key("formatted " .. path, hashes[index]), true)
				end
			end
		end
	end
end
return finish(changed, failures, hashes)
