-- Help while writing by a language server (lua/writing/language_client.lua): a made-up one that says everything as late as it may, shut in by bwrap.
local support = ...
local neighbors = require("pdog_tests.neighbors")
local words = require("commands.argument_list")
local ROOT = assert(support.files.realpath(support.root))
-- Without the script that starts it, as that needs programs in PATH.
local LUAJIT = support.architecture == "aarch64" and { ROOT .. "/bin/ld-musl-aarch64.so.1", ROOT .. "/bin/luajit-aarch64-bin" } or { ROOT .. "/bin/ld-musl-x86_64.so.1", ROOT .. "/bin/luajit-bin" }

-- path: of its program. arguments(work): work: the path of where it runs. given: what else it can read
local function language_server(world, path, arguments, languages, patience_ms, given)
	local own, work, commands = world.directory(), world.directory(), world.shut_in_commands()
	local program, list = assert(commands.open(path)), {}
	for i, one in ipairs(arguments(work.path)) do list[i] = words.create_raw_argument(one) end
	if given then list[#list + 1] = { words = {}, required_path_capabilities = { commands.create_path_capability(given, "read") } } end
	return { path = own.path, folder = world.folder(own.path), helper = require("writing.language_client").create_assistant({ event_loop = world.tools, server_name = "The server", program = program, server_command = words.create_call(program.name, {}, list), folder = world.folder(own.path),
		folder_capability = commands.create_path_capability(own.path, "read"), home_folder_capability = commands.create_path_capability(work.path, "write"), language_id_by_extension = languages, response_timeout_ms = patience_ms or 30000 }) }
end
local function open(world, own, name, content) return world.value(function(told) return own.helper.open({ relative_path = name, content = content }, told) end) end
local function problems_of(world, text)
	local problems
	-- A server can be busy at first.
	for _ = 1, 40 do
		local told = world.ask(text.list_problems)
		if told.discriminator ~= "not now" then
			assert(told.discriminator == "done", told.error_message)
			problems = told.value
			break
		end
		local is_time = false
		world.tools.schedule(function() is_time = true end, world.tools.now_ms() + (told.retry_after_ms or 100))
		world.run(function() return is_time end)
	end
	return assert(problems, "it never said what is wrong")
end

local tests = {}

-- A made-up server that says everything as late as it may (lua/pdog_tests/late_language_server.lua).
local function late_server(world, how, probe)
	return language_server(world, LUAJIT[1], function() return { LUAJIT[2], ROOT .. "/lua/pdog_tests/late_language_server.lua", how, probe } end, { txt = "plaintext" }, 10000, ROOT)
end
local function spots(problems)
	local all = {}
	for i, one in ipairs(problems) do all[i] = one.start_byte end
	return table.concat(all, " ")
end
for name, how in pairs({ that_tells = "tells", that_tells_versions = "tells versions", that_is_asked = "is asked" }) do
	tests["problems_are_never_those_of_another_version_from_a_server_" .. name] = neighbors.create_test_in_new_neighbors_world(support, function(world, eq)
		local own = late_server(world, how)
		local text = open(world, own, "a.txt", "wrong and wrong")
		eq(spots(problems_of(world, text)), "0 10", "the first version")
		for i, case in ipairs({ { "all is well", "" }, { "now wrong", "4" }, { "wrong", "0" }, { "fine", "" } }) do
			text = world.value(function(told) return text.replace_content(case[1], told) end)
			eq(spots(problems_of(world, text)), case[2], "change " .. i)
			eq(spots(problems_of(world, text)), case[2], "and again")
		end
		text = world.value(function(told) return text.replace_content("wrong", told) end)
		text = world.value(function(told) return text.replace_content("a wrong one", told) end)
		eq(spots(problems_of(world, text)), "2", "two changes at once")
		-- What is opened again under the same name isn't what it was.
		world.value(text.close)
		text = open(world, own, "a.txt", "it is wrong")
		eq(spots(problems_of(world, text)), "6", "opened again")
		-- Also if both are the first that whoever wrote them made.
		text = open(world, own, "b.txt", "wrong")
		world.value(text.close)
		text = open(world, own, "b.txt", "it is wrong")
		eq(spots(problems_of(world, text)), "6", "opened again at once")
		world.value(own.helper.close)
	end)
end

tests.answers_about_another_version_are_not_told = neighbors.create_test_in_new_neighbors_world(support, function(world, eq)
	local own = late_server(world, "tells versions")
	local content = "slow and wrong"
	local other = open(world, own, "other.txt", "it is wrong")
	local text = open(world, own, "a.txt", content)
	local ways = {
		complete = function(one, told) return one.complete(3, told) end, find_definitions = function(one, told) return one.find_definitions(3, told) end, find_references = function(one, told) return one.find_references(3, told) end,
		explain = function(one, told) return one.explain(3, told) end, rename = function(one, told) return one.rename({ byte_offset = 3, new_name = "right" }, told) end,
		list_fixes = function(one, told) return problems_of(world, one)[1].list_fixes(told) end,
	}
	for name, ask in pairs(ways) do
		-- It answers once the text has changed, and still about the one before.
		local result
		ask(text, function(told) result = told end)
		text = world.value(function(told) return text.replace_content(content, told) end)
		world.run(function() return result end)
		eq(result.discriminator, "failed", name .. ": the text has changed since")
	end
	-- The places are in another text, which has changed since.
	for _, name in ipairs({ "find_references", "rename" }) do
		local result
		ways[name](text, function(told) result = told end)
		other = world.value(function(told) return other.replace_content("not there, it is wrong", told) end)
		world.run(function() return result end)
		eq(result.discriminator, "not now", name .. ": another text has changed since")
	end
	text = world.value(function(told) return text.replace_content("quick and wrong", told) end)
	local uses = world.value(function(told) return text.find_references(3, told) end)
	eq(uses[1].relative_path .. uses[1].start_byte .. uses[2].relative_path .. uses[2].start_byte, "a.txt10other.txt17", "nothing has changed since")
	eq(#world.value(function(told) return text.rename({ byte_offset = 3, new_name = "right" }, told) end), 2, "renaming")
end)

tests.a_language_server_gets_only_what_it_is_given = neighbors.create_test_in_new_neighbors_world(support, function(world, eq)
	local other = world.directory()
	other.write("secret.txt", "not yours")
	local own = late_server(world, "tells", other.path .. "/secret.txt")
	local text = open(world, own, "a.txt", "reach")
	eq(world.value(function(told) return text.explain(1, told) end), "no file lo", "neither files nor the network")
	-- What is in its folder it can read.
	local inside = language_server(world, LUAJIT[1], function() return { LUAJIT[2], ROOT .. "/lua/pdog_tests/late_language_server.lua", "tells", ROOT .. "/lua/pdog_tests/run.lua" } end, {}, 10000, ROOT)
	eq(world.value(function(told) return open(world, inside, "a.txt", "reach").explain(1, told) end), "file lo", "what was handed in")
	-- One that isn't shut in isn't started at all.
	local folder, place = world.directory(), nil
	place = world.commands.create_path_capability(folder.path, "write")
	local loose = require("writing.language_client").create_assistant({ event_loop = world.tools, server_name = "The server", program = assert(world.commands.open(ROOT .. "/bin/luajit")), server_command = words.create_call("luajit", {}, {}), folder = world.folder(folder.path), folder_capability = place, home_folder_capability = place, language_id_by_extension = {}, response_timeout_ms = 1000 })
	local result = world.ask(function(told) return loose.open({ relative_path = "a.txt", content = "" }, told) end)
	eq(result.discriminator .. result.error_message, "faileda language server has to be shut in", "not shut in")
end)

return tests
