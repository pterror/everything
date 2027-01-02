-- move_signatures.lua [--check] <file>...: writes the signatures of functions at the top of their bodies, where top_signatures.lua finds one below.
--   --all: all Lua files of the standard input, each followed by a zero byte. --check: only says what would change, and fails if anything would
-- A file is only written if LuaJIT makes the same bytecode of it as before, but for the numbers of the lines, and if doing it again would change nothing. It names each signature that it left where it is, with why.
local outside = ...
local source_file = require("annotated_lua.source_file")
local syntax = require("annotated_lua.syntax")
local top_signatures = require("annotated_lua.top_signatures")
local create_native_path_unchanged_file_writer = require("annotated_lua.saving_over_unchanged_files").create_native_path_unchanged_file_writer
local source_edits = outside.library("text.source_edits")
local write_native_path_if_unchanged = create_native_path_unchanged_file_writer(source_edits, outside.programs, outside.sha256)

local writes, paths, shows_dropped = true, {}, false
for _, argument in ipairs(outside.arguments) do
	if argument == "--check" then
		writes = false
	elseif argument == "--dropped" then
		shows_dropped = true
	elseif argument == "--all" then
		for path in outside.input():gmatch("[^%z]+") do
			paths[#paths + 1] = path:find("%.lua$") and path or nil
		end
	else
		paths[#paths + 1] = argument
	end
end

local function lines_of(text)
	return select(2, text:gsub("\n", ""))
end

local counts = { files = 0, moved = 0, left = 0, failures = 0, lines = 0, dropped = 0 }
for _, path in ipairs(paths) do
	local source = outside.read(path)
	local chunk = syntax.parse(source)
	-- A file that can't be parsed is the checker's to report.
	local found = chunk and top_signatures(source, chunk) or { edits = {}, moved = {}, left = {} }
	local function say(call, message)
		outside.print(path .. ":" .. source_file.place(source, call.from) .. ": " .. message)
	end
	for _, one in ipairs(found.left) do
		counts.left = counts.left + 1
		say(one.call, "left where it is: " .. one.why)
	end
	for _, one in ipairs(found.moved) do
		counts.dropped = counts.dropped + (one.dropped and 1 or 0)
		if one.dropped and shows_dropped then
			say(one.call, one.name .. " has " .. one.dropped .. " parameters fewer than were said of it")
		end
	end
	if #found.edits > 0 then
		local text = source_edits.apply(source, found.edits)
		local again = text and syntax.parse(text)
		local why = not text and "its edits overlap" or not again and "it can't be parsed afterwards"
			or #top_signatures(text, again).edits > 0 and "doing it again would change it" or outside.compile(source) ~= outside.compile(text) and "its bytecode would be another" or nil
		local good = why == nil
		if good and writes then
			good, why = write_native_path_if_unchanged(path, outside.sha256(source), text)
		end
		if good then
			counts.files, counts.moved = counts.files + 1, counts.moved + #found.moved
			counts.lines = counts.lines + lines_of(text) - lines_of(source)
		else
			counts.failures = counts.failures + 1
			outside.print_error(path .. ": it isn't written: " .. why)
		end
	end
end
outside.print(("signatures: %d files, %d %s in %d of them, %+d lines, %d left, %d without a parameter, %d failures"):format(#paths, counts.moved, writes and "moved" or "would move", counts.files,
	counts.lines, counts.left, counts.dropped, counts.failures))
return counts.failures == 0 and #paths > 0 and (writes or counts.moved == 0)
