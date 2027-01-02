-- A view of a folder for anyone, such as the visitors of a website: it can only be read, no link in it leads out of it, and only a limited
-- number of operations run at the same time, so that the number of requests doesn't decide how much work is done at once.
--: local concurrency_limiters = require("concurrency_limiter")
--: local files = require("files.file")
--: local folders = require("folders.folder")
local results = require("results")

-- From this number of bytes that have to be decompressed before a part of a file, reading it counts as decompression.
local MIN_SKIPPED_BYTES_OF_DECOMPRESSION = 2 ^ 23
-- Further ones are stopped at once, so that not all connections of a server wait for decompressions.
local MAX_WAITING_DECOMPRESSIONS = 64

-- folder_operation_limiter: For everything else than the following. Its operations aren't canceled, because canceling only discards the
--   result for some storages.
-- decompression_limiter: For reading parts of files for which much before them has to be decompressed. Canceling ends the work.
--: FolderConcurrencyLimiters = { folder_operation_limiter = concurrency_limiters.ConcurrencyLimiter, decompression_limiter = concurrency_limiters.ConcurrencyLimiter }
--: is_data_type(FolderConcurrencyLimiters)

-- Calls start_operation(callback) once the limiter grants a slot, and releases the slot when the operation has called back.
-- is_work_stopped_by_canceling: Whether canceling the operation also ends the work that it takes. Otherwise a canceled operation runs to its
--   end without its result, and keeps its slot until then.
local function run_operation_in_slot(event_loop, concurrency_limiter, is_work_stopped_by_canceling, start_operation, callback)
	--: is(event_loop, results.EventLoop); is(concurrency_limiter, concurrency_limiters.ConcurrencyLimiter); is(is_work_stopped_by_canceling, Boolean)
	--: is(start_operation, Function({ results.ResultCallback(T) }, { results.Operation })); is(callback, results.ResultCallback(T))
	--: returns(results.Operation)
	local is_finished, running_operation, is_started, release_slot = false, nil, false, function() end
	--: is(running_operation, Optional(results.Operation)); is(release_slot, Function({}, {}))
	local function finish(result)
		--: is(result, results.Result(T))
		if is_finished then return end
		is_finished = true
		callback(result)
	end
	--: is(finish, results.ResultCallback(T))
	local function cancel()
		--: returns()
		if is_finished then return end
		if is_started and is_work_stopped_by_canceling then
			if running_operation then running_operation.cancel() end
			return
		end
		if not is_started then release_slot() end
		results.deliver_later(event_loop, finish, { discriminator = "stopped" })
	end
	release_slot = concurrency_limiter.request_slot(function()
		is_started = true
		running_operation = start_operation(function(result)
			release_slot()
			finish(result)
		end)
	end, cancel)
	return { cancel = cancel }
end

-- viewed_folder_path: Where the folder is, in the notation of the links in it. Absolute links into the folder then work as well; in the
--   view they have a relative target. nil if that isn't known.
-- is_link_target_outside: Of folders.folder. Links that lead out have the target "" in the view, which doesn't tell where they lead.
--: PublicFolderViewOptions = { folder_concurrency_limiters = FolderConcurrencyLimiters, viewed_folder = folders.Folder, viewed_folder_path = Optional(String), is_link_target_outside = Function({ String, String }, { Boolean }) }
--: is_data_type(PublicFolderViewOptions)

return function(event_loop, options)
	--: is(event_loop, results.EventLoop); is(options, PublicFolderViewOptions)
	--: returns(folders.Folder)
	local limiters = options.folder_concurrency_limiters
	local operation_limiter = limiters.folder_operation_limiter

	local function view_file(file)
		--: is(file, files.File)
		--: returns(files.File)
		local list_properties = file.list_properties
		-- The end of the last part that was read: what follows it needs no decompression of what comes before.
		local last_part_end = nil --: is(last_part_end, Optional(Number))
		local viewed_file = { size_bytes = file.size_bytes, changed_at_unix_seconds = file.changed_at_unix_seconds, version = file.version, is_program = file.is_program, unpacked_bytes_before_start = file.unpacked_bytes_before_start,
			data_losses_on_change = file.data_losses_on_change, is_same_as = file.is_same_as, read = function(callback)
				return run_operation_in_slot(event_loop, operation_limiter, false, file.read, callback)
			end, read_part = function(range, callback)
				local unpacked_bytes_before_start = file.unpacked_bytes_before_start
				local is_decompression = unpacked_bytes_before_start ~= nil and range.from_byte ~= last_part_end and unpacked_bytes_before_start + range.from_byte >= MIN_SKIPPED_BYTES_OF_DECOMPRESSION
				last_part_end = range.from_byte + range.byte_count
				if is_decompression and limiters.decompression_limiter.count_waiting_slot_requests() >= MAX_WAITING_DECOMPRESSIONS then return results.deliver_later(event_loop, callback, { discriminator = "stopped" }) end
				return run_operation_in_slot(event_loop, is_decompression and limiters.decompression_limiter or operation_limiter, is_decompression, function(on_part_read) return file.read_part(range, on_part_read) end, callback)
			end, list_properties = list_properties and function(callback) return run_operation_in_slot(event_loop, operation_limiter, false, list_properties, callback) end or nil } --: is(viewed_file, files.File)
		return viewed_file
	end

	-- path_in_view: Of the folder that contains the link: "" or "a/b/".
	local function confine_link_target(path_in_view, link_target)
		--: is(path_in_view, String); is(link_target, String)
		--: returns(String)
		local viewed_folder_path = options.viewed_folder_path
		if viewed_folder_path and link_target:sub(1, 1) == "/" then
			local path_prefix = viewed_folder_path == "/" and "/" or viewed_folder_path .. "/"
			if link_target == viewed_folder_path then link_target = path_prefix end
			if link_target:sub(1, #path_prefix) == path_prefix then
				local _, folder_depth = path_in_view:gsub("/", "")
				link_target = ("../"):rep(folder_depth) .. "./" .. link_target:sub(#path_prefix + 1)
			end
		end
		return options.is_link_target_outside(path_in_view, link_target) and "" or link_target
	end

	local view_entry = nil --: is(view_entry, Optional(Function({ folders.Entry, String }, { folders.Entry })))
	local function view_folder(folder, path_in_view)
		--: is(folder, folders.Folder); is(path_in_view, String)
		--: returns(folders.Folder)
		local function view_list_page(list_page)
			--: is(list_page, results.ListPage(folders.Entry))
			--: returns(results.ListPage(folders.Entry))
			local viewed_entries, list_more = {}, list_page.list_more --: is(viewed_entries, List(folders.Entry))
			for index, entry in ipairs(list_page.items) do viewed_entries[index] = view_entry and view_entry(entry, path_in_view) or entry end
			return { items = viewed_entries, data_losses = list_page.data_losses, list_more = list_more and function(callback)
				return run_operation_in_slot(event_loop, operation_limiter, false, list_more, function(list_result)
					if list_result.discriminator ~= "done" then return callback(list_result) end
					callback({ discriminator = "done", value = view_list_page(list_result.value) })
				end)
			end or nil }
		end
		return { list = function(callback)
			return run_operation_in_slot(event_loop, operation_limiter, false, folder.list, function(list_result)
				if list_result.discriminator ~= "done" then return callback(list_result) end
				callback({ discriminator = "done", value = view_list_page(list_result.value) })
			end)
		end, find_entry_by_name = function(entry_name, callback)
			return run_operation_in_slot(event_loop, operation_limiter, false, function(on_entry_found) return folder.find_entry_by_name(entry_name, on_entry_found) end, function(find_result)
				if find_result.discriminator ~= "done" then return callback(find_result) end
				local entry = find_result.value
				callback({ discriminator = "done", value = entry and view_entry and view_entry(entry, path_in_view) or nil })
			end)
		end }
	end
	view_entry = function(entry, path_in_view)
		if entry.discriminator == "file" then
			return { discriminator = "file", is_hidden = entry.is_hidden, entity_tag = entry.entity_tag, name = entry.name, file = view_file(entry.file), has_same_path = entry.has_same_path, known_hard_link_count = entry.known_hard_link_count }
		end
		if entry.discriminator == "folder" then
			local viewed_subfolder = view_folder(entry, path_in_view .. entry.name .. "/")
			return { discriminator = "folder", is_hidden = entry.is_hidden, changed_at_unix_seconds = entry.changed_at_unix_seconds, entity_tag = entry.entity_tag, name = entry.name, is_same_as = entry.is_same_as, has_same_path = entry.has_same_path,
				list = viewed_subfolder.list, find_entry_by_name = viewed_subfolder.find_entry_by_name }
		end
		if entry.discriminator == "link" then return { discriminator = "link", is_hidden = entry.is_hidden, entity_tag = entry.entity_tag, name = entry.name, link_target = confine_link_target(path_in_view, entry.link_target) } end
		return { discriminator = "other", is_hidden = entry.is_hidden, entity_tag = entry.entity_tag, name = entry.name }
	end
	return view_folder(options.viewed_folder, "")
end
