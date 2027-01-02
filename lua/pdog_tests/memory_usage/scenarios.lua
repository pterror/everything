-- What measure.lua does with the app and when it measures. Returns the scenarios by name, and the names in order.
--
--   sample_names: of the files of sample_files.lua that it needs. run_scenario(session): with the functions of create_app_session in measure.lua
local scenario_by_name, scenario_names_in_order = {}, {}
local function add_scenario(scenario_name, sample_names, run_scenario)
	scenario_by_name[scenario_name], scenario_names_in_order[#scenario_names_in_order + 1] = { sample_names = sample_names, run_scenario = run_scenario }, scenario_name
end

add_scenario("default_settings_folder_small", { "folder_small" }, function(session)
	session.start_app({ has_default_settings = true, session.sample_folder .. "/folder_small" })
	session.measure_app_memory("small folder open")
end)

add_scenario("default_settings_search_window", {}, function(session)
	session.start_app({ has_default_settings = true })
	session.measure_app_memory("search window open")
end)

-- The first start creates caches, such as the settings schema some seconds after it.
add_scenario("default_settings_second_start", { "small.txt" }, function(session)
	for start = 1, 2 do
		session.start_app({ has_default_settings = true, session.sample_folder .. "/small.txt" })
		session.wait_ms(5000)
		session.measure_app_memory("text open, start " .. start)
		session.close_all_windows()
		session.wait_ms(3000)
	end
end)

-- The app only runs without a window with the setting keep_running_without_windows, which all other scenarios set.
add_scenario("open_and_close_search_window", {}, function(session)
	session.start_app({})
	for round = 1, 4 do
		session.measure_app_memory("search window open, round " .. round)
		session.toggle_search_window()
		session.measure_app_memory("nothing open, round " .. round)
		session.toggle_search_window()
	end
end)
add_scenario("lua_objects_with_open_search_window", {}, function(session)
	session.start_app({})
	session.measure_app_memory("search window open", { writes_object_report = true })
end)
add_scenario("lua_objects_with_nothing_open", {}, function(session)
	session.start_app({})
	session.toggle_search_window()
	session.measure_app_memory("nothing open", { writes_object_report = true })
end)

-- Opens a thing several times, to tell what stays once from what stays each time. The scenarios lua_objects_with_* report what the Lua memory consists of.
local function add_open_and_close_scenarios(name, sample, options)
	options = options or {}
	add_scenario("open_and_close_" .. name, { sample }, function(session)
		session.start_app_without_open_windows()
		session.measure_app_memory("nothing open")
		for round = 1, 3 do
			session.open_paths(session.sample_folder .. "/" .. sample)
			session.measure_app_memory("open, round " .. round, { max_wait_ms = options.max_wait_ms })
			session.close_all_windows()
			session.measure_app_memory("closed, round " .. round)
		end
	end)
	-- With the default settings the app ends with its last window, so when a window is closed there is usually another one. That one also runs the loop that collects garbage.
	add_scenario("close_beside_another_window_" .. name, { sample, "small.txt" }, function(session)
		session.start_app({ session.sample_folder .. "/small.txt" })
		session.measure_app_memory("only the other window")
		for round = 1, 3 do
			session.open_paths(session.sample_folder .. "/" .. sample)
			session.measure_app_memory("open, round " .. round, { max_wait_ms = options.max_wait_ms })
			session.close_windows_except("small.txt")
			session.measure_app_memory("closed, round " .. round, { writes_object_report = round == 3 })
		end
	end)
	add_scenario("lua_objects_with_open_" .. name, { sample }, function(session)
		session.start_app_without_open_windows()
		session.open_paths(session.sample_folder .. "/" .. sample)
		session.measure_app_memory("open", { max_wait_ms = options.max_wait_ms, writes_object_report = true })
	end)
end
add_open_and_close_scenarios("folder_small", "folder_small")
add_open_and_close_scenarios("folder_10000", "folder_10000")
add_open_and_close_scenarios("folder_40000", "folder_40000")
add_open_and_close_scenarios("picture_small", "small.png")
add_open_and_close_scenarios("picture_photo", "photo.jpg")
add_open_and_close_scenarios("picture_huge", "huge.jpg")
add_open_and_close_scenarios("film_1080p", "film_1080p.mp4", { max_wait_ms = 15000 })
add_open_and_close_scenarios("film_2160p", "film_2160p.mp4", { max_wait_ms = 15000 })
add_open_and_close_scenarios("text_small", "small.txt")
add_open_and_close_scenarios("text_large", "large.txt")
add_open_and_close_scenarios("source_code", "source.lua")
add_open_and_close_scenarios("pdf", "pages.pdf")
add_open_and_close_scenarios("model_small", "model_small.glb")
add_open_and_close_scenarios("model_large", "model_large.glb")


-- Everything that stays after the first rounds stays once; what grows with the later rounds is never released. The object reports list what weak tables keep.
add_scenario("reopen_various_kinds", { "various_kinds", "small.png", "film_1080p.mp4", "model_small.glb", "model_moving.glb" }, function(session)
	local names = { "various_kinds" }
	for _, name in ipairs({ "document.md", "page.html", "table.csv", "data.json", "calendar.ics", "person.vcf", "drawing.svg", "script.lua", "archive.tar", "silence.flac", "animation.gif", "document.rst", "document.adoc", "letter.rtf", "board.tldr", "game_archive.rpa" }) do names[#names + 1] = "various_kinds/" .. name end
	for _, name in ipairs({ "small.png", "film_1080p.mp4", "model_small.glb", "model_moving.glb" }) do names[#names + 1] = name end
	session.start_app_without_open_windows()
	for round = 1, 10 do
		for _, name in ipairs(names) do
			session.open_paths(session.sample_folder .. "/" .. name)
			session.wait_ms(1000)
			session.close_all_windows()
		end
		if round % 2 == 0 then session.measure_app_memory(("closed, after %d rounds"):format(round), { writes_object_report = round == 10 }) end
	end
end)

add_scenario("processor_time_of_pictures", { "previews", "pictures", "small.txt" }, function(session)
	session.start_app({ session.sample_folder .. "/small.txt" })
	session.open_paths(session.sample_folder .. "/pictures/picture 001.jpg")
	session.measure_app_memory("first picture")
	for part = 1, 3 do
		for _ = 1, 40 do session.press_keys("-M", "alt", "-k", "Next", "-m", "alt") session.wait_ms(300) end
		session.measure_app_memory(("after %d pictures"):format(part * 40), { is_immediate = true })
	end
	for _ = 1, 20 do session.press_keys("-M", "alt", "-k", "Prior", "-m", "alt") session.wait_ms(300) end
	session.measure_app_memory("20 pictures back", { is_immediate = true })
end)
-- The differences between the printed processor times are what each part costs.
add_scenario("processor_time", { "previews", "pictures", "film_1080p.mp4", "small.txt" }, function(session)
	session.start_app({ session.sample_folder .. "/small.txt" })
	session.measure_app_memory("started")
	session.wait_ms(30000)
	session.measure_app_memory("idle for 30 s", { is_immediate = true })
	session.open_paths(session.sample_folder .. "/previews")
	session.press_keys("-M", "ctrl", "-k", "2", "-m", "ctrl")
	session.measure_app_memory("previews opened")
	for pass = 1, 3 do
		for _ = 1, 100 do session.press_keys("-k", "Next") session.wait_ms(100) end
		for _ = 1, 100 do session.press_keys("-k", "Prior") session.wait_ms(50) end
		session.measure_app_memory("scrolled down and up, pass " .. pass, { is_immediate = true })
	end
	session.close_windows_except("small.txt")
	session.open_paths(session.sample_folder .. "/previews")
	session.measure_app_memory("previews closed and opened again", { is_immediate = true })
	session.close_windows_except("small.txt")
	session.measure_app_memory("previews closed")
	session.open_paths(session.sample_folder .. "/pictures/picture 001.jpg")
	for _ = 1, 50 do session.press_keys("-M", "alt", "-k", "Next", "-m", "alt") session.wait_ms(300) end
	session.measure_app_memory("after 50 pictures", { is_immediate = true })
	session.close_windows_except("small.txt")
	session.open_paths(session.sample_folder .. "/film_1080p.mp4")
	session.press_keys("-k", "space")
	session.wait_ms(20000)
	session.measure_app_memory("film shown for 20 s", { is_immediate = true })
	session.close_windows_except("small.txt")
	session.wait_ms(30000)
	session.measure_app_memory("closed")
	session.wait_ms(30000)
	session.measure_app_memory("idle for 30 s again", { is_immediate = true })
end)

-- Use over a long time, compressed: many repetitions with little waiting.
local function add_reopening(name, sample, round_count, measured_every)
	add_scenario("reopen_" .. name, { sample }, function(session)
		session.start_app_without_open_windows()
		for round = 1, round_count do
			session.open_paths(session.sample_folder .. "/" .. sample)
			session.wait_ms(1500)
			session.close_all_windows()
			if round == 1 or round % measured_every == 0 then session.measure_app_memory(("closed %d times"):format(round)) end
		end
	end)
end
add_reopening("folder_small", "folder_small", 80, 10)
add_reopening("picture_small", "small.png", 80, 10)
add_reopening("picture_photo", "photo.jpg", 40, 10)
add_reopening("text_small", "small.txt", 80, 10)
add_reopening("film_1080p", "film_1080p.mp4", 40, 10)
add_reopening("model_small", "model_small.glb", 40, 10)
add_scenario("reopen_search_window", {}, function(session)
	session.start_app({})
	for round = 1, 160 do
		session.toggle_search_window()
		session.wait_ms(400)
		if round % 20 == 0 then session.measure_app_memory(("toggled %d times"):format(round)) end
	end
end)
add_scenario("step_through_pictures", { "pictures" }, function(session)
	session.start_app_without_open_windows()
	session.open_paths(session.sample_folder .. "/pictures/picture 001.jpg")
	session.measure_app_memory("first picture")
	for step = 1, 300 do
		session.press_keys("-M", "alt", "-k", "Next", "-m", "alt")
		session.wait_ms(400)
		if step % 50 == 0 then session.measure_app_memory(("after %d steps"):format(step)) end
	end
	session.close_all_windows()
	session.measure_app_memory("closed", { writes_object_report = true })
end)
add_scenario("scroll_previews", { "previews" }, function(session)
	session.start_app_without_open_windows()
	session.open_paths(session.sample_folder .. "/previews")
	session.press_keys("-M", "ctrl", "-k", "2", "-m", "ctrl")
	session.measure_app_memory("top, as tiles")
	for pass = 1, 3 do
		for _ = 1, 150 do
			session.press_keys("-k", "Next")
			session.wait_ms(200)
		end
		session.measure_app_memory("scrolled down, pass " .. pass)
		for _ = 1, 150 do
			session.press_keys("-k", "Prior")
			session.wait_ms(50)
		end
		session.measure_app_memory("scrolled up, pass " .. pass)
	end
	session.close_all_windows()
	-- Previews of a closed folder are kept for up to 20 seconds.
	session.wait_ms(25000)
	session.measure_app_memory("closed", { writes_object_report = true })
end)
add_scenario("lua_objects_after_scrolling_previews", { "previews" }, function(session)
	session.start_app_without_open_windows()
	session.open_paths(session.sample_folder .. "/previews")
	session.press_keys("-M", "ctrl", "-k", "2", "-m", "ctrl")
	for _, key in ipairs({ "Next", "Prior" }) do for _ = 1, 150 do
		session.press_keys("-k", key)
		session.wait_ms(100)
	end end
	session.measure_app_memory("scrolled down and up", { writes_object_report = true })
end)
-- Clipboard history is on by default. wl-copy is another program, as when something is copied in a browser.
add_scenario("copy_texts", { "folder_small" }, function(session)
	session.start_app({ session.sample_folder .. "/folder_small" })
	session.measure_app_memory("before")
	for copy = 1, 400 do
		session.run_program({ "wl-copy" }, ("copied text number %d. "):format(copy):rep(400))
		session.wait_ms(60)
		if copy % 100 == 0 then session.measure_app_memory(("after %d texts"):format(copy)) end
	end
end)
add_scenario("copy_pictures", { "folder_small", "copied_pictures" }, function(session)
	session.start_app({ session.sample_folder .. "/folder_small" })
	session.measure_app_memory("before")
	for copy = 1, 60 do
		session.run_program({ "sh", "-c", "exec wl-copy --type image/png < \"$1\"", "sh", ("%s/copied_pictures/copied %02d.png"):format(session.sample_folder, copy) })
		session.wait_ms(700)
		if copy % 15 == 0 then session.measure_app_memory(("after %d pictures"):format(copy)) end
	end
end)
add_scenario("idle", { "folder_small" }, function(session)
	session.start_app({ session.sample_folder .. "/folder_small" })
	for minute = 0, 9 do
		session.measure_app_memory(("after %d minutes"):format(minute))
		session.wait_ms(54000)
	end
end)

return scenario_by_name, scenario_names_in_order
