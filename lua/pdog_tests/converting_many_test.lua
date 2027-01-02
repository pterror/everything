-- Copies of many pictures in another format, by image.batch_conversion. Its hand is in this process; FFmpeg runs in locked processes.
local converting = require("image.batch_conversion")
local fifo_worker_pool = require("fifo_worker_pool")
local converting_here = require("image.in_process_converter")
local converting_pictures = require("pdog.image_conversion")
local picture_formats = require("pdog.image_formats")
local pictures = require("image.image_reader")
local png_encoders = require("draw.png_encoder")
local support = ...
local eq, memory, files = support.eq, support.memory, support.files
local T = {}

local function fail(why) error(why, 0) end
local sockets, _, pair = support.connections(fail)
local idle, other_end = pair()
local its = pictures.create_image_reader({ files = files, memory = memory, root = support.root, event_loop = sockets, now_ms = support.now_ms, start_process = (support.locked(sockets, fail)) })
local function open(from, told) return its.open_image(from, told) end
local function new_hand(own_files)
	return converting_here.create_in_process_converter({ image_files = own_files, memory = memory, now_ms = support.now_ms, schedule = sockets.schedule, now_unix_seconds = function() return 0 end, open_image = open, image_encoder = nil, get_new_jpeg_quality = function() return nil end })
end
local event_loop = { now_ms = support.now_ms, schedule = sockets.schedule }
local function new_pool(create_converter)
	return fifo_worker_pool.create_fifo_worker_pool({ pool_event_loop = event_loop, log_worker_start_failure = fail, get_worker_capacity = function() return 2, 2 ^ 24 end, create_worker = function(on_worker_exit)
		local converter, error_message = create_converter()
		if converter then converter.on_converter_exit = on_worker_exit end
		return converter, error_message
	end, close_worker = function(converter) converter.close() end })
end
local function new(start, own_files)
	local create_converter = start or function() return new_hand(own_files or files) end
	return converting.create_batch_converter({ file_system = own_files or files, random_bytes = function(count) return ("r"):rep(count) end, conversion_event_loop = event_loop, create_converter = create_converter, create_image_copy_worker_pool = function() return new_pool(create_converter) end })
end
local function wait_until(is_done)
	local give_up = support.now_ms() + 60000
	while not is_done() do
		assert(other_end.fd and support.now_ms() < give_up, "nothing happens")
		idle:receive(16, 20)
	end
end
local JPEG, PNG = assert(picture_formats.read("jpeg")), assert(picture_formats.read("png"))

local function looked(paths, how, is_deep)
	local out, is_over = { found = {}, left = {}, others = 0, below = 0, folders = 0 }, false
	new().find_images({ selected_paths = paths, includes_subfolders = is_deep or false, format_options = how }, { on_convertible_image = function(one) out.found[#out.found + 1] = one end, on_unconvertible_image = function(path, why) out.left[path:match("[^/]*$")] = why end,
		on_other_files = function(count) out.others = out.others + count end, on_all_images_found = function() end, on_subfolder_images_counted = function(count, folders) out.below, out.folders = count, folders end, on_search_ended = function(why)
			eq(why, nil)
			is_over = true
		end })
	wait_until(function() return is_over end)
	table.sort(out.found, function(a, b) return a.original_path < b.original_path end)
	return out
end
local function converted(its_converting, all, how)
	local out, is_over = {}, false
	its_converting.convert_images(all, how, function(one) out[one.original_image.original_path:match("[^/]*$")] = one.converted_copy end, function() is_over = true end)
	wait_until(function() return is_over end)
	return out
end
-- A folder with these files; the end of the test takes it away.
local function with(all, run)
	local directory = support.directory()
	for name, bytes in pairs(all) do
		local folder = name:match("^(.*)/")
		if folder then files.create_directory(directory.path .. "/" .. folder) end
		assert(files.replace_file(directory.path .. "/" .. name, bytes))
	end
	local ok, why = pcall(run, directory.path)
	directory.remove()
	if not ok then error(why, 0) end
end
local function names(folder)
	local out = {}
	for _, one in ipairs(assert(files.list_directory(folder))) do out[#out + 1] = one.name end
	table.sort(out)
	return table.concat(out, ", ")
end
local function test_picture(name) return assert(files.read_file(support.root .. "/data/tests/picture/" .. name)) end
local function small_png(value)
	local pixels = memory.UInt32s(16)
	for i = 0, 15 do pixels:set(i, value) end
	return png_encoders(memory).encode_image({ pixels = pixels, width = 4, height = 4 }, {})
end
local RED = 0xffff0000

function T.what_is_found_and_what_is_left_out()
	with({ ["sea.png"] = small_png(RED), ["sea.jpg"] = test_picture("four.jpg"), ["notes.txt"] = "words", ["below/one.png"] = small_png(RED), ["below/two.txt"] = "words", [".hidden.png"] = small_png(RED) }, function(folder)
		local out = looked({ folder }, JPEG)
		-- The JPEG is only converted if it's to change.
		eq(#out.found, 2)
		eq(out.found[1].has_requested_format, true)
		eq(out.found[1].original_width .. " " .. out.found[1].original_height, "48 32")
		eq(out.found[2].copy_name, "sea 2.jpg")
		eq(out.found[2].is_copy_name_numbered, true)
		eq(out.found[2].max_pixel_count, 16)
		eq(out.found[2].has_requested_format, false)
		eq(out.others, 1)
		eq(out.below, 1)
		eq(out.folders, 1)
		out = looked({ folder }, JPEG, true)
		eq(#out.found, 3)
		eq(out.found[1].copy_folder, folder .. "/below")
		eq(out.others, 2)
		eq(looked({ folder .. "/notes.txt" }, JPEG).left["notes.txt"], "Not a picture.")
	end)
end

function T.two_originals_of_one_name_get_two_copies()
	with({ ["a.png"] = small_png(RED), ["a.bmp"] = test_picture("bits.bmp") }, function(folder)
		local all = looked({ folder }, JPEG).found
		local out = converted(new(), all, JPEG)
		eq(out["a.png"].error_message, nil)
		eq(out["a.bmp"].error_message, nil)
		eq(names(folder), "a 2.jpg, a.bmp, a.jpg, a.png")
	end)
end

function T.a_broken_one_does_not_stop_the_others()
	local whole = small_png(RED)
	with({ ["1.png"] = whole, ["2.png"] = "nothing", ["3.png"] = whole:sub(1, 40), ["4.png"] = whole }, function(folder)
		local out = converted(new(), looked({ folder }, JPEG).found, JPEG)
		eq(out["1.png"].final_name, "1.jpg")
		eq(out["4.png"].final_name, "4.jpg")
		assert(out["2.png"].error_message and out["3.png"].error_message)
		eq(names(folder), "1.jpg, 1.png, 2.png, 3.png, 4.jpg, 4.png")
		eq(files.read_file(folder .. "/1.png"), whole)
	end)
end

function T.a_name_taken_since_is_not_overwritten()
	with({ ["sea.png"] = small_png(RED) }, function(folder)
		local all = looked({ folder }, JPEG).found
		assert(files.replace_file(folder .. "/sea.jpg", "somebody's"))
		eq(converted(new(), all, JPEG)["sea.png"].final_name, "sea 2.jpg")
		eq(files.read_file(folder .. "/sea.jpg"), "somebody's")
	end)
end

function T.what_a_jpeg_loses_is_told()
	with({ ["half.png"] = small_png(0x80ff0000) }, function(folder)
		local one = converted(new(), looked({ folder }, JPEG).found, JPEG)["half.png"]
		assert(one.data_loss_message and one.data_loss_message:find("white", 1, true), one.data_loss_message)
	end)
end

-- As with a full disk: nothing unfinished stays, and the others of that folder aren't tried.
function T.a_folder_that_takes_nothing_is_given_up()
	local tries, own = 0, setmetatable({}, { __index = files })
	own.create_private_file = function(path)
		local file = assert(files.create_private_file(path))
		return { write = function()
			tries = tries + 1
			return nil, "No space left on device"
		end, sync = function() return true end, close = function() file:close() end }
	end
	with({ ["1.png"] = small_png(RED), ["2.png"] = small_png(RED), ["3.png"] = small_png(RED), ["4.png"] = small_png(RED), ["5.png"] = small_png(RED) }, function(folder)
		local out = converted(new(nil, own), looked({ folder }, JPEG).found, JPEG)
		for i = 1, 5 do eq(out[i .. ".png"].error_message, "The copy can't be saved: No space left on device.") end
		assert(tries <= 2, "tried again and again")
		eq(names(folder), "1.png, 2.png, 3.png, 4.png, 5.png")
	end)
end

function T.stopping_keeps_what_is_finished_and_nothing_else()
	local all = {}
	for i = 1, 8 do all[i .. ".png"] = small_png(RED) end
	with(all, function(folder)
		local count, is_over, stop = 0, false, nil
		stop = new().convert_images(looked({ folder }, JPEG).found, JPEG, function(one)
			eq(one.converted_copy.error_message, nil)
			count = count + 1
			if count == 3 then stop() end
		end, function() is_over = true end)
		wait_until(function() return is_over end)
		assert(count >= 3 and count < 8, count)
		eq(#assert(files.list_directory(folder)), 8 + count)
		assert(not names(folder):find("part", 1, true))
	end)
end

-- A hand that is gone while it writes: what it left is removed, and its picture is tried once more.
function T.a_converter_that_ends_is_replaced_once()
	local starts = 0
	local function start()
		starts = starts + 1
		if starts > 1 then return new_hand(files) end
		local hand = { find_images = function() end, cancel_conversion = function(told) told() end, close = function() end }
		hand.convert_image = function(found, _, part)
			assert(files.replace_file(found.copy_folder .. "/" .. part, "half"))
			sockets.schedule(function() hand.on_converter_exit("killed") end, 0)
		end
		return hand
	end
	with({ ["1.png"] = small_png(RED) }, function(folder)
		local all = looked({ folder }, JPEG).found
		eq(converted(new(start), all, JPEG)["1.png"].final_name, "1.jpg")
		eq(starts, 2)
		eq(names(folder), "1.jpg, 1.png")
	end)
end

-- A conversion client whose other side runs in this process. Adds that side to sides.
local function create_conversion_client_over_socket_pair(apart, c, connect, sides)
	return apart.create_conversion_client(function()
		local one, other = c.socketpair(c.AF_UNIX, c.SOCK_STREAM + c.SOCK_NONBLOCK + c.SOCK_CLOEXEC, 0)
		sides[#sides + 1] = apart.serve_conversions(connect(other), new_hand(files))
		return connect(assert(one))
	end)
end

-- The same over the connection to another process, though both sides are in this one.
function T.what_is_told_over_a_connection()
	local apart, c = require("image.conversion_process"), support.libc
	local connect = require("linux.connections").create_connection_factory(c, memory, sockets)
	local sides = {}
	local function start() return create_conversion_client_over_socket_pair(apart, c, connect, sides) end
	with({ ["1.png"] = small_png(0x80ff0000), ["2.png"] = "nothing" }, function(folder)
		local out = converted(new(start), looked({ folder }, JPEG).found, JPEG)
		eq(out["1.png"].final_name, "1.jpg")
		assert(out["1.png"].copy_byte_count > 0 and out["1.png"].data_loss_message:find("white", 1, true))
		assert(out["2.png"].error_message:find("Can't be read", 1, true))
		-- The size of the broken one isn't known, so nothing is converted beside it.
		eq(#sides, 1)
		wait_until(function() return sides[1]() end)
	end)
end

-- The same conversion, from content to content, as files that are converted when they're read.
function T.image_files_are_converted_over_a_connection()
	local apart, c = require("image.conversion_process"), support.libc
	local connect = require("linux.connections").create_connection_factory(c, memory, sockets)
	local sides = {}
	local pool = new_pool(function() return create_conversion_client_over_socket_pair(apart, c, connect, sides) end)
	local metadata_containers = require("image.metadata.containers").create_containers(require("image.metadata.bytes").create_inflate_function(memory), require("draw.png_chunk").create_encoder(memory).encode_chunk)
	local find_dimensions = require("image.image_dimensions").create_displayed_dimensions_finder(metadata_containers)
	eq(select("#", find_dimensions("nothing")), 2)
	eq(find_dimensions(test_picture("four.jpg")), 48)
	local convert_image_file = require("image.image_file_conversion").create_image_file_conversion(pool, find_dimensions)
	local function convert(content, should_cancel)
		local told = nil
		local operation = convert_image_file(require("files.memory_file")(event_loop, content), JPEG)(function(result) told = result end)
		if should_cancel then operation.cancel() end
		wait_until(function() return told ~= nil end)
		return told
	end
	local half = convert(small_png(0x80ff0000))
	eq(half.discriminator, "done")
	eq(half.value.value:sub(1, 2), "\255\216")
	eq(#half.value.data_losses, 1)
	assert(half.value.data_losses[1].reason:find("white", 1, true))
	assert(convert("nothing").error_message:find("Can't be read", 1, true))
	eq(convert(small_png(RED), true).discriminator, "stopped")
	eq(convert(small_png(RED)).discriminator, "done", "after a canceled one")
	pool.close_worker_pool()
	wait_until(function() return sides[1]() end)
end

function T.to_png_and_nothing_twice()
	with({ ["four.jpg"] = test_picture("four.jpg") }, function(folder)
		eq(converted(new(), looked({ folder }, PNG).found, PNG)["four.jpg"].final_name, "four.png")
		local out = looked({ folder }, PNG)
		eq(out.found[1].copy_name, "four 2.png")
		eq(out.found[1].has_requested_format, false)
		eq(out.found[2].has_requested_format, true)
	end)
end

local function resizing_to(wanted) return { format = "jpeg", wanted_dimensions = wanted } end

-- All copies are one change, wherever they are, and what failed is told with its reason.
function T.many_copies_are_one_change()
	with({ ["1.png"] = small_png(RED), ["below/2.png"] = small_png(0x80ff0000), ["3.png"] = "nothing" }, function(folder)
		local noted, busy, change, said, failed = {}, 0, nil, nil, nil
		local its_converting = converting_pictures.new({ image_converting = new(), note_written = function(text, copies, told)
			noted[#noted + 1] = { text = text, copies = copies }
			told({ is_change = true }, "")
		end, path_address = function(path) return "at " .. path end, shown_cancel_key = function() return nil end, note_busy = function(by) busy = busy + by end, now_ms = support.now_ms, schedule = sockets.schedule })
		local window = { show_message = function() end }
		its_converting.start_converting(looked({ folder }, JPEG, true).found, JPEG, window, function(...) change, said, failed = ... end)
		eq(busy, 1)
		wait_until(function() return failed ~= nil end)
		eq(busy, 0)
		eq(#noted, 1)
		eq(noted[1].text, "convert 2 images to JPEG")
		local places = {}
		for i, one in ipairs(noted[1].copies) do places[i] = one.folder_at .. " " .. one.name end
		table.sort(places)
		eq(table.concat(places, ", "), "at " .. folder .. " 1.jpg, at " .. folder .. "/below 2.jpg")
		eq(change.is_change, true)
		assert(said:find("Converted 2 images to JPEG.", 1, true) and said:find("white", 1, true), said)
		eq(#failed, 1)
		assert(failed[1].converted_copy.error_message:find("Can't be read", 1, true))
		eq(its_converting.stop_converting(window), false)
	end)
end

function T.many_get_another_width_over_a_connection()
	local apart = require("image.conversion_process")
	local connect = require("linux.connections").create_connection_factory(support.libc, memory, sockets)
	local function start()
		return apart.create_conversion_client(function()
			local c = support.libc
			local one, other = c.socketpair(c.AF_UNIX, c.SOCK_STREAM + c.SOCK_NONBLOCK + c.SOCK_CLOEXEC, 0)
			apart.serve_conversions(connect(other), new_hand(files))
			return connect(assert(one))
		end)
	end
	with({ ["four.jpg"] = test_picture("four.jpg"), ["red.png"] = small_png(RED) }, function(folder)
		local how = resizing_to({ width_limits = { at_least = 12, at_most = 12 } })
		local out = converted(new(start), looked({ folder }, how).found, how)
		eq(out["four.jpg"].final_name, "four 2.jpg")
		eq(out["red.png"].final_name, "red.jpg")
		local all = looked({ folder }, how).found
		eq(all[1].original_path:match("[^/]*$") .. " " .. all[1].original_width .. " " .. all[1].original_height, "four 2.jpg 12 8")
		eq(all[4].original_path:match("[^/]*$") .. " " .. all[4].original_width .. " " .. all[4].original_height, "red.png 4 4")
		eq(files.read_file(folder .. "/four.jpg"), test_picture("four.jpg"))
		-- Nobody chose what gives.
		how = resizing_to({ width_limits = { at_least = 12, at_most = 12 }, height_limits = { at_least = 2, at_most = 2 } })
		assert(converted(new(start), { looked({ folder .. "/red.png" }, how).found[1] }, how)["red.png"].error_message:find("proportions", 1, true))
	end)
end

return T
