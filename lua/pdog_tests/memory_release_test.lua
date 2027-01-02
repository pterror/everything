-- Memory is freed when it isn't needed anymore: the schedule of garbage collections, previews, images on the graphics card, and the settings schema,
-- which is only created when it's outdated.
local change_tracking = require("object_store.change_tracking")
local create_thumbnails = require("pdog.thumbnails")
local file_codec = require("files.file_codec")
local web_codec = require("web.codec")
local gpu_painter = require("draw.gpu_painter")
local idle_garbage_collection = require("computer.idle_garbage_collection")
local write_settings_schema_file_if_outdated = require("pdog.settings_schema_file")

local support = ...

local eq = support.eq

local T = {}

-- A collector for which each step takes 1 ms, and a collection 10 steps. It frees everything above live_kb.
local function create_simulated_program()
	local program = { now_ms = 0, memory_kb = 0, live_kb = 20000, step_count = 0, collection_count = 0, flush_count = 0, automatic_collection_threshold_kb = 0 }
	local function finish_collection() program.memory_kb, program.collection_count = program.live_kb, program.collection_count + 1 end
	local collector = { get_memory_kb = function() return program.memory_kb end, run_step = function()
		program.now_ms, program.step_count = program.now_ms + 1, program.step_count + 1
		if program.step_count % 10 ~= 0 then return false end
		finish_collection()
		return true
	end, get_completed_collection_count = function() return program.collection_count end, collect_fully = finish_collection, set_pause = function() end, set_automatic_collection_threshold = function(threshold_kb) program.automatic_collection_threshold_kb = threshold_kb end, discard_compiled_code = function() program.flush_count = program.flush_count + 1 end }
	program.memory_kb = program.live_kb
	program.scheduler = idle_garbage_collection.create_idle_garbage_collection(collector, function() return program.now_ms end, function() end).garbage_collection_scheduler
	-- Waits without any events. Returns how often the program woke up.
	function program.wait_without_events(duration_ms)
		local end_ms, wakeup_count = program.now_ms + duration_ms, 0
		while program.now_ms < end_ms do
			local wait_ms = program.scheduler.collect_garbage_before_waiting(-1)
			if wait_ms < 0 then break end
			program.now_ms, wakeup_count = program.now_ms + wait_ms, wakeup_count + 1
		end
		program.now_ms = math.max(program.now_ms, end_ms)
		return wakeup_count
	end
	program.wait_without_events(5000)
	return program
end

function T.the_memory_of_a_closed_window_is_freed_without_further_events()
	local program = create_simulated_program()
	program.memory_kb = 500000
	program.scheduler.request_memory_release(true)
	program.wait_without_events(1000)
	eq(program.memory_kb, 20000)
end
function T.what_is_only_garbage_after_the_first_collection_is_freed_by_a_second_one()
	local program = create_simulated_program()
	program.memory_kb, program.live_kb = 500000, 300000
	program.scheduler.request_memory_release(true)
	program.wait_without_events(1000)
	eq(program.memory_kb, 300000)
	program.live_kb = 20000
	program.wait_without_events(5000)
	eq(program.memory_kb, 20000)
end
function T.a_collection_only_continues_during_frames_if_there_is_too_much_garbage()
	local program = create_simulated_program()
	program.memory_kb = 500000
	program.scheduler.request_memory_release(true)
	program.wait_without_events(10000)
	eq(program.memory_kb, 20000)
	program.scheduler.record_user_activity()
	for _, memory_kb in ipairs({ 200000, 900000 }) do
		program.memory_kb = memory_kb
		program.scheduler.collect_garbage_before_waiting(16)
		eq(program.memory_kb, memory_kb, "the collection isn't complete")
		eq(program.automatic_collection_threshold_kb, 20000 + 32768 + 65536)
	end
end
function T.what_is_allocated_during_a_collection_does_not_delay_the_next_one()
	local program = create_simulated_program()
	program.memory_kb, program.live_kb = 500000, 100000
	program.scheduler.request_memory_release(false)
	program.wait_without_events(10000)
	local collection_count = program.collection_count
	program.memory_kb = 210000
	program.scheduler.record_user_activity()
	repeat
		program.scheduler.collect_garbage_before_waiting(16)
		program.memory_kb, program.live_kb = program.memory_kb + 10000, program.live_kb + 10000
	until program.collection_count > collection_count
	program.scheduler.record_user_activity()
	program.scheduler.collect_garbage_before_waiting(16)
	eq(program.automatic_collection_threshold_kb, 100000 + 65536 + 65536)
end
function T.the_threshold_follows_what_luajit_has_collected_by_itself()
	local program = create_simulated_program()
	program.scheduler.record_user_activity()
	program.memory_kb, program.collection_count = 400000, program.collection_count + 1
	local step_count = program.step_count
	program.scheduler.collect_garbage_before_waiting(16)
	eq(program.automatic_collection_threshold_kb, 400000 + 65536 + 65536)
	eq(program.step_count, step_count, "nothing is collected again")
end
function T.garbage_is_collected_while_work_is_waiting()
	local program = create_simulated_program()
	program.memory_kb = 400000
	for _ = 1, 10 do eq(program.scheduler.collect_garbage_before_waiting(0), 0) end
	eq(program.memory_kb, 20000)
	local step_count = program.step_count
	program.scheduler.collect_garbage_before_waiting(0)
	eq(program.step_count, step_count, "there is no garbage")
end
function T.compiled_code_is_discarded_once_and_only_if_functions_referred_to_the_released_memory()
	for _, should_discard_compiled_code in ipairs({ true, false }) do
		local program = create_simulated_program()
		program.memory_kb, program.live_kb = 500000, 300000
		program.scheduler.request_memory_release(should_discard_compiled_code)
		program.wait_without_events(10000)
		eq(program.flush_count, should_discard_compiled_code and 1 or 0)
	end
end
function T.compiled_code_is_only_discarded_again_when_it_can_keep_much_memory()
	local program = create_simulated_program()
	for _, step in ipairs({ { live_kb = 300000, flush_count = 1 }, { live_kb = 320000, flush_count = 1 }, { live_kb = 340000, flush_count = 2 }, { live_kb = 100000, flush_count = 2 }, { live_kb = 140000, flush_count = 3 } }) do
		program.memory_kb, program.live_kb = 500000, step.live_kb
		program.scheduler.request_memory_release(true)
		program.wait_without_events(10000)
		eq(program.flush_count, step.flush_count, step.live_kb .. " KB")
	end
end
function T.a_program_that_is_idle_does_not_wake_up_for_collections()
	local program = create_simulated_program()
	program.scheduler.request_memory_release(true)
	program.wait_without_events(10000)
	local step_count = program.step_count
	eq(program.wait_without_events(60000), 0)
	eq(program.step_count, step_count)
end
function T.garbage_is_collected_between_frames_when_there_is_no_pause()
	local program, longest_ms, max_memory_kb = create_simulated_program(), 0, 0
	for _ = 1, 600 do
		program.scheduler.record_user_activity()
		program.memory_kb = program.memory_kb + 4000
		max_memory_kb = math.max(max_memory_kb, program.memory_kb)
		local before_ms = program.now_ms
		program.scheduler.collect_garbage_before_waiting(16)
		longest_ms = math.max(longest_ms, program.now_ms - before_ms)
		program.now_ms = before_ms + 16
	end
	assert(max_memory_kb < 20000 + 131072 + 15 * 4000, max_memory_kb)
	assert(longest_ms <= 3, longest_ms)
end

function T.a_change_log_knows_what_is_still_read()
	local removed_count = 0
	local change_log = change_tracking.create_change_log(function() removed_count = removed_count + 1 end)
	local reader = change_tracking.create_change_reader(function() end)
	change_tracking.track_reads(reader, function() change_log:record_read("shown") end)
	eq(change_log:is_key_read("shown"), true)
	eq(change_log:is_key_read("another"), false)
	change_tracking.stop_tracking_reads(reader)
	eq(change_log:is_key_read("shown"), false)
	eq(removed_count, 1)
end

function T.previews_are_released_a_while_after_their_folder_was_closed()
	local now_ms, scheduled, created_count, released_count = 0, {}, 0, 0
	local function schedule_thumbnail_release(callback, delay_ms) scheduled[#scheduled + 1] = { callback = callback, at_ms = now_ms + delay_ms } end
	local function advance_to(time_ms)
		now_ms = time_ms
		for index = #scheduled, 1, -1 do if scheduled[index].at_ms <= now_ms then table.remove(scheduled, index).callback() end end
	end
	local thumbnails = create_thumbnails(file_codec.Range(web_codec.DATA_ONLY_ENDPOINT), { schedule_thumbnail_release = schedule_thumbnail_release, on_thumbnails_released = function() released_count = released_count + 1 end,
		glance = function(_, _, on_listed)
			created_count = created_count + 1
			on_listed({ names = { "content" }, count = 1 })
		end, resource_client = { find_resource = error, call = error }, types = {}, viewers = {}, get_max_size_px = function() return 256 end, most_bytes = 0, target_of = function(address) return address end,
		follow_look = function() return function() end end, get_preview_settings_key = function() return "" end })
	local function show(name)
		local reader = change_tracking.create_change_reader(function() end)
		-- As in a window, which draws again when the preview is ready.
		for _ = 1, 2 do change_tracking.track_reads(reader, function()
			return thumbnails.find_thumbnail({ address = "disk:/parent/" .. name, versioned_address = "disk:/parent/" .. name, type_name = "folders.folder.Folder", name = name, value = {}, can = {} })
		end) end
		return reader
	end
	local first_reader, second_reader = show("first"), show("second")
	eq(created_count, 2)
	change_tracking.stop_tracking_reads(first_reader)
	advance_to(10000)
	advance_to(20000)
	advance_to(30000)
	change_tracking.stop_tracking_reads(show("first"))
	eq(created_count, 2, "scrolled out of sight while the parent folder is open")
	change_tracking.stop_tracking_reads(second_reader)
	advance_to(40000)
	change_tracking.stop_tracking_reads(show("second"))
	eq(created_count, 2, "opened again soon")
	eq(released_count, 0)
	for time_ms = 50000, 90000, 10000 do advance_to(time_ms) end
	eq(released_count, 1)
	eq(#scheduled, 0, "nothing wakes the program up afterward")
	show("first")
	eq(created_count, 3, "released")
end

function T.an_image_on_the_graphics_card_is_released_with_its_pixels()
	local painter = gpu_painter.new(support.memory, support.blend_premultiplied_pixels_source_over)
	local kept_pixels = support.memory.UInt32s(2000 * 1500)
	local function upload_both()
		painter:upload_image(kept_pixels, 2000, 1500)
		painter:upload_image(support.memory.UInt32s(2000 * 1500), 2000, 1500)
		painter:finish_order()
		painter:finish_order()
	end
	local function count_images()
		local count = 0
		for _ in pairs(painter.standalone_images) do count = count + 1 end
		return count
	end
	upload_both()
	eq(count_images(), 2)
	support.jit_flush()
	support.collectgarbage()
	support.collectgarbage()
	eq(painter:release_unreachable_images(), true)
	eq(count_images(), 1)
	eq(painter:release_unreachable_images(), false)
	assert(kept_pixels)
end

function T.a_page_of_small_images_is_released_with_the_last_of_them()
	local painter = gpu_painter.new(support.memory, support.blend_premultiplied_pixels_source_over)
	local first_pixels, second_pixels = support.memory.UInt32s(100), support.memory.UInt32s(100)
	painter:upload_image(first_pixels, 10, 10)
	painter:upload_image(second_pixels, 10, 10)
	painter:finish_order()
	painter:finish_order()
	local function release_garbage()
		support.jit_flush()
		support.collectgarbage()
		support.collectgarbage()
		return painter:release_unreachable_images()
	end
	first_pixels = nil
	eq(release_garbage(), false)
	eq(#painter.pages_by_kind.color, 1)
	assert(second_pixels)
	second_pixels = nil
	eq(release_garbage(), true)
	eq(#painter.pages_by_kind.color, 0)
end

function T.the_settings_schema_is_only_created_when_its_inputs_changed()
	local bytes_by_path, write_count = {}, 0
	local saving = { read = function(path) return bytes_by_path[path] end, read_range = function(path, start_offset, byte_count)
		return bytes_by_path[path] and bytes_by_path[path]:sub(start_offset + 1, start_offset + byte_count)
	end, replace = function(path, text, on_saved)
		bytes_by_path[path], write_count = text, write_count + 1
		on_saved(true)
	end, create_file_writer = function() error("unused") end, remove = function() end, get_unsaved_byte_count = function() return 0 end, finish = function() end }
	local function write(program_files_id, command_name, description)
		local settings_data_type = { discriminator = "text", choices = { command_name, description } }
		write_settings_schema_file_if_outdated("/schema.json", program_files_id, { commands = { { name = command_name, description = description } } }, settings_data_type, saving, error)
		return write_count
	end
	eq(write("version 1", "open", "Opens"), 1)
	eq(write("version 1", "open", "Opens"), 1, "nothing has changed")
	eq(write("version 2", "open", "Opens"), 2, "the program has changed")
	eq(write("version 2", "close", "Opens"), 3, "the names have changed")
	eq(write(nil, "close", "Opens"), 4, "nobody knows the version")
	eq(write(nil, "close", "Opens"), 4, "it's compared")
end

return T
