-- Games: the same tests for each library, with made-up games. Steam is a stand-in: its files are made up as the real ones look, and what takes its addresses is in
-- here, but starts a real process that looks like Steam's.
local built_in_games = require("games.built_in_games")
local desktop_entry_games = require("games.desktop_entry_games")
local games = require("games.game")
local minesweeper = require("games.minesweeper")
local mods = require("games.mods")
local neighbors = require("pdog_tests.neighbors")
local results = require("results")
local game_launcher = require("games.game_launcher")
local save_backups = require("games.save_backups")
local steam = require("games.steam")
local vdf = require("games.vdf")
local support = ...
local eq = support.eq

local IMPLS, CHECKS = {}, {}

local function runner(world, environment) return game_launcher({ event_loop = world.tools, open_program = world.commands.open, environment = environment or {}, startup_grace_ms = 150 }) end
local function make_folders(own, ...) for _, name in ipairs({ ... }) do support.run(5, "mkdir", "-p", own.path .. "/" .. name) end end
local function make_program(own, name, text)
	own.write(name, text)
	support.run(5, "chmod", "+x", own.path .. "/" .. name)
	return own.path .. "/" .. name
end
-- Goes on until it's asked to end.
local function playing(world) return "#!/bin/sh\nexec " .. world.need("sleep", "SLEEP") .. " 600\n" end

function IMPLS.from_steam(world)
	local own, other = world.directory(), world.directory()
	make_folders(own, "steamapps", "appcache/librarycache/11")
	make_folders(other, "steamapps")
	local function manifest(id, name, flags, more) return ('"AppState"\n{\n\t"appid"\t\t"%d"\n\t"name"\t\t"%s"\n\t"StateFlags"\t\t"%d"\n\t"LastPlayed"\t\t"1700000000"\n\t"SizeOnDisk"\t\t"1234"\n%s}\n'):format(id, name, flags, more or "") end
	own.write("steamapps/libraryfolders.vdf", ('"libraryfolders"\n{\n\t"0"\n\t{\n\t\t"path"\t\t"%s"\n\t}\n\t"1"\n\t{\n\t\t"path"\t\t"%s"\n\t}\n\t"2"\n\t{\n\t\t"path"\t\t"/nowhere"\n\t}\n}\n'):format(own.path, other.path))
	own.write("steamapps/appmanifest_11.acf", manifest(11, "Made \\\"Up\\\" ä", 4, '\t"UserConfig"\n\t{\n\t\t"language"\t\t"german"\n\t}\n'))
	other.write("steamapps/appmanifest_12.acf", manifest(12, "Half there", 1026))
	other.write("steamapps/appmanifest_13.acf", manifest(13, "Proton 9.0", 6))
	other.write("steamapps/appmanifest_14.acf", '"AppState"\n{\n')
	own.write("appcache/librarycache/11/library_600x900.jpg", "a picture")
	local bash = world.need("bash", "BASH_PROGRAM")
	support.run(5, "ln", "-s", bash, own.path .. "/reaper")
	local sleep = world.need("sleep", "SLEEP")
	-- Starts the game only after a while, without a child process until then.
	own.write("SteamLaunch", "start=${EPOCHREALTIME/[.,]/}\nwhile ((${EPOCHREALTIME/[.,]/} < start + 300000)); do :; done\n" .. sleep .. " 600 &\nwait\n")
	local asked, place = {}, world.commands.create_path_capability(own.path, "read")
	local plays = require("linux.running_steam_games").create_running_steam_games(world.c, world.memory)
	local reaper = game_launcher({ event_loop = world.tools, open_program = world.commands.open, environment = {}, startup_grace_ms = 0 })
	local library = steam({ event_loop = world.tools, steam_folder = world.folder(own.path), find_folder = function(path) return path ~= "/nowhere" and world.folder(path) or nil end, open_url = function(address, told)
		asked[#asked + 1] = address
		local id = address:match("^steam://rungameid/(11)$")
		if not id then return results.deliver_later(world.tools, told, results.success_without_value) end
		return reaper.launch({ game_key = id, game_program_path = own.path .. "/reaper", program_arguments = { "SteamLaunch", "AppId=" .. id, "--", "game" }, working_directory = place }, function(started) if started.discriminator == "done" then told(results.success_without_value) else told(started) end end)
	end, running_steam_games = plays, launch_timeout_ms = 1000, list_owned_games = function(told)
		return results.deliver_later(world.tools, told, results.success({ { app_id = "11", metadata = { title = "x", description = "", tags = {}, played_seconds = 3600 } }, { app_id = "15", metadata = games.create_metadata("Only owned") } }))
	end })
	return { library = library, title = "Made \"Up\" ä", count = 4, losses = { "/nowhere", "appmanifest_14.acf" }, asked = asked }
end

function IMPLS.from_the_menu(world)
	local own, first, second = world.directory(), world.directory(), world.directory()
	local program = make_program(own, "my game", playing(world))
	first.write("a.desktop", "[Desktop Entry]\nType=Application\nName=Chess\nName[de]=Schach\nComment=Checkmate\\sand more\nExec=\"" .. program .. "\" --name \"a \\\"b\\\"\" %U 100%%\nCategories=Game;BoardGame;X-Made-Up;\n[Desktop Action new]\nName=New\nExec=other\n")
	first.write("b.desktop", "[Desktop Entry]\nType=Application\nName=Editor\nExec=" .. "editor" .. "\nCategories=Utility;\n")
	second.write("a.desktop", "[Desktop Entry]\nType=Application\nName=Behind the first\nExec=other\nCategories=Game;\n")
	second.write("c.desktop", "[Desktop Entry]\nType=Application\nName=Gone\nExec=not-there\nCategories=Game;\n")
	second.write("d.desktop", "[Desktop Entry]\nType=Application\nName=Hidden\nExec=other\nCategories=Game;\nNoDisplay=true\n")
	local library = desktop_entry_games({ event_loop = world.tools, launcher = runner(world), desktop_entry_folders = { world.folder(first.path), world.folder(second.path) }, find_program = function(name) return name == program and program or nil end,
		default_working_directory = world.commands.create_path_capability(own.path, "write"), find_path_capability = function() return nil end, preferred_languages = { "de" } })
	return { library = library, title = "Schach", count = 1, losses = { "c.desktop" }, own = own }
end

function IMPLS.built_in(world)
	local ended, board
	local about = games.create_metadata("Minesweeper")
	about.tags = { "puzzle" }
	return { title = "Minesweeper", count = 1, losses = {}, board = function() return board end, close = function() ended() end, library = built_in_games({ event_loop = world.tools, library_name = "Here", built_in_games = { { metadata = about, start = function(told_ended)
		ended, board = told_ended, minesweeper.create_board(9, 9, 10, function(below) return below - 1 end)
		return function() board = nil end
	end } } }) }
end

local function list(world, own)
	local all = {}
	for _, one in ipairs(world.value(own.library.list_games).value) do all[one.metadata.title] = one end
	return all
end

function CHECKS.what_there_is(world, own)
	local told = world.value(own.library.list_games)
	eq(#told.value, own.count)
	local lost = {}
	for i, one in ipairs(told.data_losses) do lost[i] = one.lost_item_description end
	table.sort(lost)
	eq(table.concat(lost, ", "), table.concat(own.losses, ", "))
	assert(list(world, own)[own.title].installed_game, own.title .. " isn't there")
end

function CHECKS.launching(world, own)
	local game = list(world, own)[own.title].installed_game
	eq(#world.value(game.list_running_sessions), 0)
	local play = world.value(game.launch)
	eq(#world.value(game.list_running_sessions), 1)
	local is_over = false
	play.wait_for_end(function(result) is_over = result.discriminator end)
	world.value(world.value(game.list_running_sessions)[1].quit)
	world.run(function() return is_over end)
	eq(is_over, "done")
	eq(#world.value(game.list_running_sessions), 0)
	world.value(play.wait_for_end)
	-- Again, and nobody waits for it.
	world.value(world.value(game.launch).quit)
end

local tests = neighbors.each(support, IMPLS, CHECKS)

function tests.what_steam_knows()
	local world = neighbors.new(support)
	local own = IMPLS.from_steam(world)
	local all = list(world, own)
	local made_up = all[own.title]
	eq(made_up.metadata.last_played_unix_seconds, 1700000000)
	eq(made_up.metadata.played_seconds, 3600)
	eq(made_up.metadata.size_bytes, 1234)
	eq(made_up.language.language_tag, "german")
	eq(made_up.install, nil)
	eq(world.value(made_up.metadata.read_cover).content, "a picture")
	eq(world.ask(all["Proton 9.0"].metadata.read_cover).discriminator, "failed")
	eq(all["Proton 9.0"].metadata.tags[1], "tool")
	assert(all["Proton 9.0"].installed_game, "that there is an update doesn't make it go away")
	eq(all["Half there"].installed_game, nil)
	eq(all["Only owned"].installed_game, nil)
	eq(world.ask(all["Only owned"].install).discriminator, "unclear")
	eq(own.asked[#own.asked], "steam://install/15")
	-- Steam takes it, and nothing happens.
	eq(world.ask(all["Proton 9.0"].installed_game.launch).discriminator, "unclear")
	local found = world.value(function(told) return games.create_searchable_source(own.library).find_items({ { discriminator = "number from to", name = "played_seconds", min_number = 1000 } }, told) end).items
	eq(#found, 1)
	eq(vdf.parse('"a" "b" // c\n"D"\n{\n"e" "\\\\"\n}\n').blocks_by_key.d.strings_by_key.e, "\\")
	for _, text in ipairs({ "}", '"a"', '"a" {', '"a" "b', "{" }) do eq(vdf.parse(text), nil, text) end
	world.close()
end

function tests.mods_in_a_plugins_txt()
	local world = neighbors.new(support)
	local own = world.directory()
	own.write("plugins.txt", "# made up\r\n*A.esp\r\nB.esm\r\n")
	local list_mods = mods.create_bethesda_mod_lister(world.folder(own.path), "plugins.txt")
	local all = world.value(list_mods)
	eq(#all, 2)
	eq(all[1].is_on, true)
	world.value(all[1].turn_off)
	world.value(all[2].turn_on)
	eq(own.read("plugins.txt"), "# made up\r\nA.esp\r\n*B.esm\r\n")
	world.close()
end

function tests.a_game_that_breaks_off()
	local world = neighbors.new(support)
	local own = world.directory()
	local start = { game_key = "x", game_program_path = make_program(own, "game", "#!/bin/sh\necho 'no screen' >&2\nexit 3\n"), program_arguments = {}, working_directory = world.commands.create_path_capability(own.path, "write") }
	local result = world.ask(function(told) return runner(world).launch(start, told) end)
	eq(result.discriminator, "failed")
	eq(result.error_message, "exit code 3: no screen")
	start.game_program_path = own.path .. "/gone"
	eq(world.ask(function(told) return runner(world).launch(start, told) end).discriminator, "failed")
	world.close()
end

function tests.saves_of_a_game()
	local world = neighbors.new(support)
	local own = world.directory()
	make_folders(own, "saves/slot 1", "backups")
	own.write("saves/slot 1/a.sav", "one")
	own.write("saves/b.sav", "b")
	local is_running = false
	local entry = { metadata = games.create_metadata("x"), saves_folder = world.folder(own.path .. "/saves"), launch_options = {}, installed_game = { list_running_sessions = function(told) return results.deliver_later(world.tools, told, results.success(is_running and { {} } or {})) end } }
	local backups = world.folder(own.path .. "/backups")
	local copy = world.value(function(told) return save_backups.back_up(world.tools, entry, backups, "Monday", told) end)
	eq(own.read("backups/Monday/slot 1/a.sav"), "one")
	eq(world.ask(function(told) return save_backups.back_up(world.tools, entry, backups, "Monday", told) end).discriminator, "failed")
	own.write("saves/slot 1/a.sav", "two")
	own.write("saves/c.sav", "c")
	is_running = true
	eq(world.ask(function(told) return save_backups.restore(world.tools, entry, copy, backups, "Tuesday", told) end).discriminator, "not now")
	is_running = false
	world.value(function(told) return save_backups.restore(world.tools, entry, copy, backups, "Tuesday", told) end)
	eq(own.read("saves/slot 1/a.sav"), "one")
	eq(own.read("backups/Tuesday/slot 1/a.sav"), "two")
	eq(own.read("backups/Tuesday/c.sav"), "c")
	eq(#world.value(function(told) return results.list_all_ignoring_data_losses(entry.saves_folder.list, told) end), 2)
	eq(world.ask(function(told) return save_backups.back_up(world.tools, { launch_options = {} }, backups, "x", told) end).discriminator, "failed")
	world.close()
end

function tests.playing_minesweeper()
	local world = neighbors.new(support)
	local own = IMPLS.built_in(world)
	local entry = world.value(own.library.list_games).value[1]
	local play = world.value(entry.installed_game.launch)
	local board = own.board()
	eq(board.get_state(), "playing")
	board.toggle_flag(9, 8)
	eq(board.get_remaining_mine_count(), 9)
	board.open_field(9, 8)
	eq(board.get_field(9, 8).discriminator, "flag")
	-- The mines are the last ten fields: all of the last row, and the end of the one before. So one is enough to open all others.
	board.open_field(1, 1)
	eq(board.get_state(), "won")
	eq(board.get_field(1, 1).adjacent_mine_count, 0)
	eq(board.get_field(1, 8).adjacent_mine_count, 2)
	eq(board.get_field(9, 9).discriminator, "mine")
	own.close()
	world.value(play.wait_for_end)
	assert(entry.metadata.played_seconds, "nobody counted")
	local other = minesweeper.create_board(3, 1, 1, function() return 0 end)
	other.open_field(1, 1)
	eq(other.get_state(), "playing")
	other.open_field(2, 1)
	eq(other.get_state(), "lost")
	eq(other.get_field(2, 1).discriminator, "mine")
	world.close()
end

return tests
