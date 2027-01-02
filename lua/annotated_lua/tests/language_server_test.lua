-- language_server_test.lua [<seed> [<count>]]: the language server (lua/writing/language_server.lua) over the checker (helper.lua), spoken with as editors do.
-- count: of rounds of changes. 1 and 30 without them
--
-- An editor that sends only what changed, in UTF-16, with characters outside of ASCII and with each of the three line ends: the last problems that it hears of a
--   text have to be those of a checker without anything kept, with the version of that text. Each question gets one answer, also if it is cancelled or the text
--   changes before. Places in the answers have to be about the name that was asked about
-- lua/writing/language_client.lua as the other side: what it says has to be what the checker says when it is asked itself
local outside = ...
local checker = require("annotated_lua.checker")
local in_order = require("annotated_lua.in_order")
local new_helper = require("annotated_lua.helper")
local repository = require("pdog.conventions")
local json = outside.library("web.json")
local language_server = outside.library("writing.language_server")
local lsp = outside.library("writing.language_client")
local results = outside.library("results")
outside.library("writing.language_assistant")

local seed, count = tonumber(outside.arguments[1]) or 1, tonumber(outside.arguments[2]) or 30
local random = outside.random(seed)
local create_memory_result_store_factory = require("annotated_lua.tests.memory_result_store_factory")
local basis = outside.cache()
local ROOT = "/a folder/with é"
local ROOT_URI = "file:///a%20folder/with%20%C3%A9"

local failures = 0
-- The files and the open texts of the editor that is being checked.
local current_files_by_path, current_open_texts_by_path = {}, {}
local function print_current_program()
	for _, one in ipairs({ { "file", current_files_by_path }, { "open in the editor", current_open_texts_by_path } }) do
		local paths = {}
		for path in pairs(one[2]) do paths[#paths + 1] = path end
		table.sort(paths)
		for _, path in ipairs(paths) do outside.print(("=== %s (%s)\n%q"):format(path, one[1], one[2][path])) end
	end
end
local function fail(...)
	failures = failures + 1
	if failures < 10 then
		outside.print("FAIL seed " .. seed .. ": " .. table.concat({ ... }, "\n  "))
	end
	if failures == 1 then print_current_program() end
end
local function same(found, wanted, what)
	if found ~= wanted then
		fail(what, tostring(found), "instead of", tostring(wanted))
	end
end

-- One event loop for all. A clock that a wake has to wait for goes on when nothing else is to do.
local waiting, now = {}, 0
local tools = { now_ms = function() return now end, schedule = function(f, at) waiting[#waiting + 1] = { f, at or now } end }
local function turn()
	local first
	for index, one in ipairs(waiting) do
		if one[2] <= now then
			first = index
			break
		end
	end
	if not first then
		for index, one in ipairs(waiting) do
			first = (not first or one[2] < waiting[first][2]) and index or first
		end
		now = first and waiting[first][2] or now
	end
	if first then
		table.remove(waiting, first)[1]()
	end
	return first ~= nil
end
local function run_until(is_done, what)
	local turns = 0
	while not is_done() do
		turns = turns + 1
		assert(turn() and turns < 1000000, "it never came: " .. what)
	end
end
local function run_out()
	while turn() do end
end

local new_store = create_memory_result_store_factory(basis)
-- The checker as a LanguageAssistant of these files, and its texts
local function start(files)
	local own, clock = {}, 0
	for name, field in pairs(outside) do
		own[name] = field
	end
	own.cache = new_store
	own.clock = function()
		clock = clock + (random(40) == 1 and 1 or 0)
		return clock
	end
	return new_helper(own, { tools = tools, read = function(path) return files[path] or path == outside.names.library.path and outside.names.library.source or nil end, list = function()
		local list = {}
		for path in in_order(files) do
			list[#list + 1] = path
		end
		return list
	end })
end
-- hear(bytes): what the server says. -> say(bytes)
local function serve(files, hear, ended)
	local helper, texts = start(files)
	return language_server.create_language_server(tools, helper, ROOT, { on_files_changed = texts.was_changed, send_bytes = hear, on_editor_disconnected = ended, read_unopened_text = function(name, told)
		local text = texts.read(name)
		return results.deliver_later(tools, told, text and results.success(text) or results.failed("cannot read " .. name))
	end })
end

local LIBRARY = outside.names.library
local FILES = {
	["lua/songs.lua"] = [[
-- Lieder für alle 🎵
--: Song = { name = String, seconds = Number }
local M = {}
function M.new(name) --: is(name, String)
	local song = { name = name, seconds = 0 } --: is(song, Song)
	return song
end
function M.is_long(song) --: is(song, Song)
	local text = "🎵 é " .. song.name return #text > 9 and song.seconds > 60
end
return M
]],
	["lua/player.lua"] = [[
local songs = require("songs")
local M = {}
local played = {} --: is(played, List(songs.Song))
function M.play(name) --: is(name, String)
	local song = songs.new(name)
	local note = "𝄞𝄞" song.seconds = 5
	table.insert(played, song)
	return songs.is_long(song), note
end
function M.total()
	local sum = 0
	for _, song in ipairs(played) do sum = sum + song.seconds end
	return sum
end
return M
]],
	["lua/main.lua"] = [[
local player, songs = require("player"), require("songs")
player.play("ö")
print(player.total(), songs.new("🎹").name)
return { player = player }
]],
}

-- Positions as the protocol has them, worked out here once more, one character at a time ("Text Documents").
local function characters_of(text)
	local list, at = {}, 1
	while at <= #text do
		local first = text:byte(at)
		local size = text:sub(at, at + 1) == "\r\n" and 2 or first < 0x80 and 1 or first < 0xE0 and 2 or first < 0xF0 and 3 or 4
		list[#list + 1] = { at = at, text = text:sub(at, at + size - 1) }
		at = at + size
	end
	return list
end
-- place_of[byte before a character] = { line, character }. The last one is the end
local function places_of(text)
	local places, line, character = {}, 0, 0
	for _, one in ipairs(characters_of(text)) do
		places[one.at - 1] = { line, character }
		if one.text == "\n" or one.text == "\r" or one.text == "\r\n" then
			line, character = line + 1, 0
		else
			character = character + (#one.text == 4 and 2 or 1)
		end
	end
	places[#text] = { line, character }
	return places
end
local function byte_of(text, position)
	for byte, place in pairs(places_of(text)) do
		if place[1] == position.line and place[2] == position.character then
			return byte
		end
	end
end

-- Lua values as JSON and back, for messages. A list has `n`.
local function to_json(value)
	if type(value) ~= "table" then
		return value
	elseif value == json then
		return { discriminator = "null" }
	elseif value.n then
		local items = {}
		for index = 1, value.n do
			items[index] = to_json(value[index])
		end
		return { discriminator = "list", items = items }
	end
	local fields = {}
	for key, one in pairs(value) do
		fields[key] = to_json(one)
	end
	return { discriminator = "object", fields = fields }
end
local function from_json(value)
	if type(value) ~= "table" then
		return value
	elseif value.discriminator == "null" then
		return nil
	end
	local made = {}
	for key, one in pairs(value.items or value.fields) do
		made[key] = from_json(one)
	end
	return made
end

local function check_editor(line_end)
	local files, texts, versions, heard, answers, asked, asked_of = {}, {}, {}, {}, {}, 0, {}
	for path, text in pairs(FILES) do
		files[path] = text:gsub("\n", line_end)
	end
	current_files_by_path, current_open_texts_by_path = files, texts
	local over, registered
	local kept = ""
	local say
	say = serve(files, function(bytes)
		kept = kept .. bytes
		while true do
			local length, at = kept:match("^Content%-Length: (%d+)\r\n\r\n()")
			if not length or #kept < at + length - 1 then
				break
			end
			local message = from_json(assert(json.parse(kept:sub(at, at + length - 1), 64)))
			kept = kept:sub(at + length)
			assert(message.jsonrpc == "2.0")
			if message.method == "textDocument/publishDiagnostics" then
				heard[message.params.uri] = message.params
			elseif message.method == "client/registerCapability" then
				registered = message
			elseif message.id then
				if answers[message.id] then
					fail("a question was answered twice: " .. message.id)
				end
				answers[message.id] = message
				local of = asked_of[message.id]
				if of and not message.error and (versions[of[1]] ~= of[2] or not texts[of[1]]) then
					fail("an answer about a text that was changed meanwhile")
				end
			end
		end
	end, function(is_good, why) over = { is_good, why } end)
	local function send(message)
		message.jsonrpc = "2.0"
		local text = json.serialize(to_json(message))
		local bytes = "Content-Length: " .. #text .. "\r\nContent-Type: application/vscode-jsonrpc; charset=utf-8\r\n\r\n" .. text
		-- It comes in pieces, whatever the messages are.
		local cut = random(#bytes)
		say(bytes:sub(1, cut))
		say(bytes:sub(cut + 1))
	end
	-- about: the path of the text that it's about
	local function ask(method, params, about)
		asked = asked + 1
		if about then
			asked_of[asked] = { about, versions[about] }
		end
		send({ id = asked, method = method, params = params })
		return asked
	end
	local function answer_of(id)
		run_until(function() return answers[id] end, "the answer to " .. id)
		return answers[id]
	end
	-- As VS Code writes addresses: more is escaped than has to be.
	local function uri_of(path) return ROOT_URI .. "/" .. path:gsub("%.", "%%2E") end
	local function path_of(uri)
		local plain = uri:gsub("%%(%x%x)", function(digits) return string.char(tonumber(digits, 16)) end)
		assert(plain:sub(1, #ROOT + 8) == "file://" .. ROOT .. "/", uri)
		return plain:sub(#ROOT + 9)
	end

	local early = ask("textDocument/hover", { textDocument = { uri = uri_of("lua/main.lua") }, position = { line = 0, character = 0 } })
	same(answer_of(early).error.code, -32002, "a question before initialize")
	local begun = answer_of(ask("initialize", { processId = json, rootUri = ROOT_URI, capabilities = { workspace = { didChangeWatchedFiles = { dynamicRegistration = true } } } }))
	same(begun.result.capabilities.positionEncoding, "utf-16", "the encoding of an editor that doesn't say one")
	same(answer_of(ask("initialize", { capabilities = {} })).error.code, -32600, "initialize a second time")
	send({ method = "initialized", params = {} })
	run_until(function() return registered end, "what files the server wants to hear of")
	send({ id = registered.id, result = json })
	same(answer_of(ask("textDocument/moniker", {})).error.code, -32601, "a question that nobody knows")

	local function now_of(path) return texts[path] or files[path] or path == LIBRARY.path and LIBRARY.source or nil end
	local function open(path)
		texts[path], versions[path] = files[path] or "", (versions[path] or 0) + 1
		send({ method = "textDocument/didOpen", params = { textDocument = { uri = uri_of(path), languageId = "lua", version = versions[path], text = texts[path] } } })
	end
	local WORDS = { "x", " ", "é", "🎵", "\"", "end", "local ", line_end, "song", ".", "=", "(", ")", "--", "𝄞", "1" }
	local function change(path)
		local changes = { n = random(3) }
		for index = 1, changes.n do
			local text = texts[path]
			if random(15) == 1 then
				changes[index], texts[path] = { text = files[path] or "" }, files[path] or ""
			else
				local places, bytes = places_of(text), {}
				for byte in in_order(places) do
					bytes[#bytes + 1] = byte
				end
				local first = random(#bytes)
				local last = math.min(#bytes, first + random(4) - 1)
				local new = random(4) == 1 and "" or WORDS[random(#WORDS)]
				local from, to = bytes[first], bytes[last]
				changes[index] = { text = new, range = { start = { line = places[from][1], character = places[from][2] }, ["end"] = { line = places[to][1], character = places[to][2] } } }
				texts[path] = text:sub(1, from) .. new .. text:sub(to + 1)
			end
		end
		versions[path] = versions[path] + random(2)
		send({ method = "textDocument/didChange", params = { textDocument = { uri = uri_of(path), version = versions[path] }, contentChanges = changes } })
	end
	local function watched(path, kind)
		send({ method = "workspace/didChangeWatchedFiles", params = { changes = { n = 1, { uri = uri_of(path), type = kind } } } })
	end
	-- What the editor shows has to be what a new check says.
	local function check_problems(where)
		run_out()
		local list = {}
		for path in in_order(files) do
			list[#list + 1] = path
		end
		for path in pairs(texts) do
			list[#list + 1] = not files[path] and path or nil
		end
		table.sort(list)
		for path in in_order(FILES) do
			local said = heard[uri_of(path)]
			if not texts[path] then
				same(said and #said.diagnostics or 0, 0, where .. ", the problems of " .. path .. ", which is closed")
			else
				local check = checker(repository, outside.names, list, now_of)
				check(path)
				local places, wanted, found = places_of(texts[path]), {}, {}
				for _, one in ipairs(check.errors()) do
					if one.file == path then
						-- A name that isn't one can end within a character.
						local from, to = math.min(one.from - 1, #texts[path]), math.min(math.max(one.to, one.from - 1), #texts[path])
						while not places[from] do from = from - 1 end
						while not places[to] do to = to + 1 end
						wanted[#wanted + 1] = places[from][1] .. ":" .. places[from][2] .. " " .. one.message
					end
				end
				for index, one in ipairs(said and said.diagnostics or {}) do
					found[index] = one.range.start.line .. ":" .. one.range.start.character .. " " .. one.message:match("^[^\n]*")
					for _, other in ipairs(one.relatedInformation or {}) do
						assert(now_of(path_of(other.location.uri)), "a place in a file that isn't there")
					end
				end
				same(table.concat(found, "\n  "), table.concat(wanted, "\n  "), where .. ", the problems of " .. path)
				same(said and said.version, versions[path], where .. ", the version of the problems of " .. path)
			end
		end
	end
	local function ask_about(path, method, byte)
		local place = places_of(now_of(path))[byte]
		return place and ask(method, { textDocument = { uri = uri_of(path) }, position = { line = place[1], character = place[2] }, context = { includeDeclaration = true } }, path)
	end
	-- The names in a text, by the byte before each
	local function names_in(text)
		local names = {}
		for from, name in text:gmatch("()([%a_][%w_]*)") do
			names[#names + 1] = { from - 1, name }
		end
		return names
	end

	for _, path in ipairs({ "lua/main.lua", "lua/player.lua", "lua/songs.lua" }) do
		open(path)
	end
	check_problems("after opening")
	-- In texts that are as they were written: a definition and a use are where the name is.
	local places_told = 0
	for path in in_order(FILES) do
		for _, one in ipairs(names_in(texts[path])) do
			for _, method in ipairs({ "textDocument/definition", "textDocument/references" }) do
				local answer = answer_of(ask_about(path, method, one[1]))
				for _, place in ipairs(answer.result or {}) do
					local text = now_of(path_of(place.uri))
					local name = text:sub(byte_of(text, place.range.start) + 1, byte_of(text, place.range["end"]))
					places_told = places_told + 1
					if name ~= "" and name ~= one[2] and not (name == path:match("(%w+)%.lua$") or files["lua/" .. name .. ".lua"]) then
						fail(method .. " of " .. one[2] .. " in " .. path, "a place with " .. name)
					end
				end
			end
		end
	end
	assert(places_told > 100, "only " .. places_told .. " places")
	local function hover(path, words, nth)
		local at = now_of(path):find(words, 1, true) + (nth or 0)
		local answer = answer_of(ask_about(path, "textDocument/hover", at - 1))
		return answer.result and answer.result.contents.value
	end
	-- Behind characters that are two halves in UTF-16
	same(hover("lua/player.lua", "song.seconds = 5"), "```lua\nsong: Song\n```", "a type behind characters outside of ASCII")
	same(hover("lua/player.lua", "songs.new", 6), "```lua\nnew: Function({ String }, { Song })\n```", "a function of another file")
	-- What Lua provides is declared in a file of its own.
	same(hover("lua/player.lua", "table.insert", 6), "```lua\nfunction table.insert(list, item)\n\t--: is(list, Items(T)); is(item, T)\n\t--: returns()\nend\n"
		.. "function table.insert(list, position, item)\n\t--: is(list, Items(T)); is(position, Number); is(item, T)\n\t--: returns()\nend\n```", "a function of the library")
	local inserts = answer_of(ask_about("lua/player.lua", "textDocument/definition", now_of("lua/player.lua"):find("table.insert", 1, true) + 5)).result
	same(#inserts, 2, "both declarations of table.insert")
	same(path_of(inserts[1].uri), LIBRARY.path, "where the library is declared")

	for round = 1, count do
		local path = random(3) == 1 and "lua/songs.lua" or random(2) == 1 and "lua/player.lua" or "lua/main.lua"
		local kind = random(10)
		if not texts[path] then
			open(path)
		elseif kind == 1 then
			texts[path] = nil
			send({ method = "textDocument/didClose", params = { textDocument = { uri = uri_of(path) } } })
		elseif kind == 2 then
			files[path] = texts[path]
			send({ method = "textDocument/didSave", params = { textDocument = { uri = uri_of(path) } } })
			watched(path, 2)
		elseif kind == 3 then
			local extra = "lua/extra.lua"
			files[extra] = not files[extra] and "return 1" or nil
			watched(extra, files[extra] and 1 or 3)
		end
		local ids = {}
		for _ = 1, random(6) do
			if texts[path] then
				change(path)
				-- Asked in the middle of it: about the text as it is now, which the next change takes away.
				local names = names_in(texts[path])
				local one = names[1] and names[random(#names)]
				if one and random(2) == 1 then
					local id = ask_about(path, ({ "textDocument/hover", "textDocument/definition", "textDocument/references" })[random(3)], one[1])
					ids[#ids + 1] = id
					if id and random(3) == 1 then
						send({ method = "$/cancelRequest", params = { id = id } })
					end
				end
			end
			for _ = 1, random(8) - 1 do
				turn()
			end
		end
		check_problems("round " .. round)
		for _, id in ipairs(ids) do
			local answer = answers[id]
			local code = answer and answer.error and answer.error.code
			if not answer then
				fail("round " .. round .. ": a question without an answer")
			elseif code and code ~= -32801 and code ~= -32800 and code ~= -32803 then
				fail("round " .. round .. ": an answer with " .. code)
			end
		end
	end
	answer_of(ask("shutdown", nil))
	same(answer_of(ask("textDocument/hover", {})).error.code, -32600, "a question after shutdown")
	send({ method = "exit" })
	run_until(function() return over end, "the end")
	same(over[1], true, "whether it ended well")
	return places_told
end

local told = 0
for _, line_end in ipairs({ "\n", "\r\n", "\r" }) do
	-- Also prints the program if the server or this test raises an error.
	local ran, places_or_problem = pcall(check_editor, line_end)
	if not ran then
		outside.print("seed " .. seed .. ": an error with these files")
		print_current_program()
		error(places_or_problem, 0)
	end
	told = told + places_or_problem
end
do
	local over
	serve({}, function() end, function(is_good, why) over = { is_good, why } end)("Content-Length: 3\r\n\r\n{]}")
	run_until(function() return over end, "the end after what isn't JSON")
	same(over[1], false, "whether it ended well after what isn't JSON")
	assert(over[2], "it doesn't say why")
end

-- The other side: language_client.lua, with a program that is this server.
local function through_language_client(files)
	-- path: "" or one that ends in "/"
	local function folder_at(path)
		return { discriminator = "folder", find_entry_by_name = function(name, told)
			local own = path .. name
			local content = files[own] or own == LIBRARY.path and LIBRARY.source or nil
			local is_folder = LIBRARY.path:sub(1, #own + 1) == own .. "/"
			return results.deliver_later(tools, told, results.success(content and { discriminator = "file", file = { read = function(got)
				return results.deliver_later(tools, got, results.success(content))
			end } } or is_folder and folder_at(own .. "/") or nil))
		end }
	end
	local folder = folder_at("")
	local program = { path = "", name = "checker", is_sandboxed = true, run = function(_, _, _, on)
		local say = serve(files, function(bytes) tools.schedule(function() on.on_output(bytes) end, now) end, function() on.on_exit({}) end)
		return { write = function(_, bytes) tools.schedule(function() say(bytes) end, now) end, finish_input = function() end, get_buffered_byte_count = function() return 0 end, pause_reading = function() end,
			resume_reading = function() end, stop = function() end }
	end }
	return lsp.create_assistant({ event_loop = tools, program = program, server_command = { program = "checker", arguments = {}, path_capabilities = {} }, folder = folder, folder_capability = { path = ROOT, root_path = ROOT, access = "read" },
		home_folder_capability = { path = "/work", root_path = "/work", access = "write" }, language_id_by_extension = { lua = "lua" }, response_timeout_ms = 1000 })
end
local function value_of(begin)
	local answer
	begin(function(result) answer = result end)
	run_until(function() return answer end, "an answer")
	return answer
end
local compared = 0
do
	local files = {}
	for path, text in pairs(FILES) do
		files[path] = text
	end
	local far, near = through_language_client(files), start(files)
	local text = FILES["lua/player.lua"]
	for step = 1, 4 do
		local first, second
		if step == 1 then
			first = value_of(function(told) far.open({ relative_path = "lua/player.lua", content = text }, told) end).value
			second = value_of(function(told) near.open({ relative_path = "lua/player.lua", content = text }, told) end).value
			near, far = second, first
		else
			text = step == 2 and text:gsub("song.seconds = 5", "song.seconds = \"é\"") or step == 3 and text .. "local = 1" or FILES["lua/player.lua"]
			first, second = value_of(function(told) far.replace_content(text, told) end).value, value_of(function(told) near.replace_content(text, told) end).value
			near, far = second, first
		end
		local function shown(list)
			local all = {}
			for index, one in ipairs(list) do
				all[index] = one.start_byte .. "-" .. one.end_byte .. " " .. (one.message or one.relative_path)
			end
			return table.concat(all, "\n  ")
		end
		same(shown(value_of(far.list_problems).value), shown(value_of(near.list_problems).value), "problems through language_client.lua, step " .. step)
		for byte = 0, #text, 3 do
			for _, name in ipairs({ "explain", "find_definitions", "find_references" }) do
				local one, other = value_of(function(told) far[name](byte, told) end), value_of(function(told) near[name](byte, told) end)
				compared = compared + 1
				if other.discriminator == "done" then
					same(name == "explain" and one.value or one.value and shown(one.value), name == "explain" and other.value or shown(other.value), name .. " through language_client.lua, step " .. step .. " at " .. byte)
				else
					same(one.discriminator, "failed", name .. " through language_client.lua, step " .. step .. " at " .. byte)
				end
			end
		end
	end
end

outside.print(("the language server: %d rounds, %d places, %d answers through language_client.lua, %d failures"):format(3 * count, told, compared, failures))
return failures == 0
