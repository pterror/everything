-- Notes that are files in a folder and those in it, as a Keeping (notes.notebook_backend). A key is the path from there. It's all that knows of folders.
--
--   in_folder.keeping({ tools, now_unix_seconds, folder, is_note, is_hidden, trash, files_in }) -> a Keeping
--     is_note(path), is_hidden(path): what isn't told and not looked into. Links of the file system aren't followed
--     trash: the path of the folder that removed notes are moved to. nil: they are deleted. files_in: where add_file puts files
--   in_folder.read(tools, folder, paths, told): what is in those files, by path; those that aren't there are left out
--   in_folder.unfinished(tools, folder, name) -> an Unfinished of notes.notebook_implementation, in a file of a folder that isn't among the notes
--
-- A note is only written if it's still as it was read, and goes to its new place in one step. Between looking and writing is a moment in which another program could write; the File fails then, as it's another by then.
local folders = require("folders.folder")
local keepings = require("notes.notebook_backend")
local kepts = require("notes.notebook_implementation")
local paths = require("notes.paths")
local results = require("results")

local M = {}

--: local Running = results.Operation
--: Options = { tools = results.EventLoop, now_unix_seconds = Function({}, { Number }), folder = folders.Folder, is_note = Function({ String }, { Boolean }), is_hidden = Function({ String }, { Boolean }), trash = Optional(String), files_in = String }
--: is_data_type(Options)

-- folder: nil for the outermost
--: Followed = { folder = Optional(folders.Subfolder), running = Running }

local CHANGED = keepings.NOTE_CHANGED_SINCE_LOADED_MESSAGE
-- The time of a file can stay the same if it's changed again this soon.
local TOO_NEW_SECONDS = 2
local TRIES = 1000

local function names_in(path)
	--: is(path, String)
	--: returns(List(String))
	local names = {}
	--: is(names, List(String))
	for name in path:gmatch("[^/]+") do names[#names + 1] = name end
	return names
end

-- next_(entry): nil if there is nothing.
local function entry_in(steps, folder, name, fail, next_)
	--: is(steps, results.OperationSequence); is(folder, folders.Folder); is(name, String); is(fail, Function({ results.ErrorResult }, {})); is(next_, Function({ Optional(folders.Entry) }, {}))
	--: returns()
	steps.set_current_operation(folder.find_entry_by_name(name, function(found) if found.discriminator == "done" then next_(found.value) else fail(found) end end))
end

-- The folder with this path. next_(nil): there is none, and it wasn't to be made.
local function folder_at(steps, outer, path, is_made, fail, next_)
	--: is(steps, results.OperationSequence); is(outer, folders.Folder); is(path, String); is(is_made, Boolean); is(fail, Function({ results.ErrorResult }, {})); is(next_, Function({ Optional(folders.Folder) }, {}))
	--: returns()
	local names = names_in(path)
	local function go(at, i)
		--: is(at, folders.Folder); is(i, Number)
		--: returns()
		local name = names[i]
		if not name then return next_(at) end
		entry_in(steps, at, name, fail, function(entry)
			if entry then
				if entry.discriminator == "folder" then return go(entry, i + 1) end
				return fail(results.failed(name .. " isn't a folder"))
			end
			if not is_made then return next_(nil) end
			local add = at.add_folder
			if not add then return fail(results.failed("folders can't be created there")) end
			steps.set_current_operation(add(name, function(added) if added.discriminator == "done" then go(added.value, i + 1) else fail(added) end end))
		end)
	end
	go(outer, 1)
end

local function file_at(steps, outer, path, fail, next_)
	--: is(steps, results.OperationSequence); is(outer, folders.Folder); is(path, String); is(fail, Function({ results.ErrorResult }, {})); is(next_, Function({ Optional(folders.FileEntry) }, {}))
	--: returns()
	folder_at(steps, outer, paths.folder(path), false, fail, function(folder)
		if not folder then return next_(nil) end
		entry_in(steps, folder, paths.name(path), fail, function(entry) if entry and entry.discriminator == "file" then next_(entry) else next_(nil) end end)
	end)
end

function M.read(tools, folder, wanted, told)
	--: is(tools, results.EventLoop); is(folder, folders.Folder); is(wanted, List(String)); is(told, results.ResultCallback(Map(String, String)))
	--: returns(Running)
	local steps, all, at = results.create_operation_sequence(), {}, 0
	--: is(all, Map(String, String))
	if #wanted == 0 then return results.deliver_later(tools, told, results.success(all)) end
	local function go_on()
		--: returns()
		at = at + 1
		local path = wanted[at]
		if not path then return told(results.success(all)) end
		file_at(steps, folder, path, told, function(placed)
			if not placed then return go_on() end
			steps.set_current_operation(placed.file.read(function(content)
				if content.discriminator ~= "done" then return told(content) end
				all[path] = content.value
				go_on()
			end))
		end)
	end
	go_on()
	return steps.operation
end

function M.unfinished(tools, folder, name)
	--: is(tools, results.EventLoop); is(folder, folders.Folder); is(name, String)
	--: returns(kepts.Unfinished)
	return { read = function(told)
		return M.read(tools, folder, { name }, function(result) if result.discriminator == "done" then told(results.success(result.value[name] or "")) else told(result) end end)
	end, write = function(text, told)
		local steps = results.create_operation_sequence()
		file_at(steps, folder, name, told, function(placed)
			if not placed then
				local add, new = folder.add_file, { name = name, content = text } --: is(new, folders.NewFile)
				if not add then return told(results.failed("nothing can be added there")) end
				return steps.set_current_operation(add(new, function(added) if added.discriminator == "done" then told(results.success_without_value) else told(added) end end))
			end
			local replace = placed.file.replace
			if not replace then return told(results.failed(name .. " can't be replaced")) end
			steps.set_current_operation(replace(text, function(done) if done.discriminator == "done" then told(results.success_without_value) else told(done) end end))
		end)
		return steps.operation
	end }
end

function M.create_notebook_backend(options)
	--: is(options, Options)
	--: returns(keepings.Keeping)
	local outer = options.folder

	-- All folders in it, and all files.
	local function look(steps, fail, next_)
		--: is(steps, results.OperationSequence); is(fail, Function({ results.ErrorResult }, {})); is(next_, Function({ Map(String, folders.Subfolder), Map(String, folders.FileEntry) }, {}))
		--: returns()
		local all, files, left = {}, {}, { "" }
		--: is(all, Map(String, folders.Subfolder)); is(files, Map(String, folders.FileEntry)); is(left, List(String))
		local function go_on()
			--: returns()
			local path = table.remove(left)
			if not path then return next_(all, files) end
			if steps.is_canceled() then return fail({ discriminator = "stopped" }) end
			local folder = all[path]
			steps.set_current_operation(results.list_all_ignoring_data_losses(folder and folder.list or outer.list, function(listed)
				--: is(listed, results.Result(List(folders.Entry)))
				if listed.discriminator ~= "done" then
					if path ~= "" and listed.discriminator == "failed" then
						-- It has gone since, or it can't be read; saying that there is nothing would be wrong.
						return fail(results.failed(path .. ": " .. listed.error_message))
					end
					return fail(listed)
				end
				for _, entry in ipairs(listed.value) do
					local own = paths.join(path, entry.name)
					if options.is_hidden(own) then continue
					elseif entry.discriminator == "folder" then all[own], left[#left + 1] = entry, own
					elseif entry.discriminator == "file" then files[own] = entry
					else continue end
				end
				go_on()
			end))
		end
		go_on()
	end

	-- Where nothing is yet. next_(folder, name)
	local function free_place(steps, path, fail, next_)
		--: is(steps, results.OperationSequence); is(path, String); is(fail, Function({ results.ErrorResult }, {})); is(next_, Function({ folders.Folder, String }, {}))
		--: returns()
		folder_at(steps, outer, paths.folder(path), true, fail, function(folder)
			if not folder then return fail(results.failed("there is no such folder")) end
			steps.set_current_operation(results.list_all_ignoring_data_losses(folder.list, function(listed)
				--: is(listed, results.Result(List(folders.Entry)))
				if listed.discriminator ~= "done" then return fail(listed) end
				local taken = {}
				--: is(taken, Set(String))
				for _, entry in ipairs(listed.value) do taken[keepings.folded(entry.name)] = true end
				local stem, ending = paths.split(paths.name(path))
				local name = stem .. ending
				for i = 1, TRIES do if taken[keepings.folded(name)] then name = stem .. " " .. i .. ending end end
				next_(folder, name)
			end))
		end)
	end

	local function add(steps, folder, name, content, fail, next_)
		--: is(steps, results.OperationSequence); is(folder, folders.Folder); is(name, String); is(content, String); is(fail, Function({ results.ErrorResult }, {})); is(next_, Function({}, {}))
		--: returns()
		local add_file, new = folder.add_file, { name = name, content = content } --: is(new, folders.NewFile)
		if not add_file then return fail(results.failed("files can't be added there")) end
		steps.set_current_operation(add_file(new, function(added) if added.discriminator == "done" then next_() else fail(added) end end))
	end

	local function move(steps, placed, folder, name, fail, next_)
		--: is(steps, results.OperationSequence); is(placed, folders.FileEntry); is(folder, folders.Folder); is(name, String); is(fail, Function({ results.ErrorResult }, {})); is(next_, Function({ folders.FileEntry }, {}))
		--: returns()
		local move_to = placed.move_to
		if not move_to then return fail(results.failed("files can't be moved there")) end
		steps.set_current_operation(move_to({ folder = folder, name = name }, function(moved) if moved.discriminator == "done" then next_(moved.value) else fail(moved) end end))
	end

	local function write(change, told)
		--: is(change, keepings.Write); is(told, results.ResultCallback(keepings.Wrote))
		--: returns(Running)
		local steps, key, before, after, new_key = results.create_operation_sequence(), change.key, change.before, change.after, change.new_key
		if not key then return results.deliver_later(options.tools, told, results.failed("a file needs a name")) end
		if not before then
			local goal = new_key or key
			folder_at(steps, outer, paths.folder(goal), true, told, function(folder)
				if not folder then return told(results.failed("there is no such folder")) end
				add(steps, folder, paths.name(goal), after or "", told, function() told(results.success(keepings.create_write_result(goal))) end)
			end)
			return steps.operation
		end
		file_at(steps, outer, key, told, function(placed)
			if not placed then return told(results.failed("it no longer exists")) end
			steps.set_current_operation(placed.file.read(function(content)
				if content.discriminator ~= "done" then return told(content) end
				if content.value ~= before then return told(results.failed(CHANGED)) end
				if not after then
					local trash = options.trash
					if trash then return free_place(steps, paths.join(trash, paths.name(key)), told, function(folder, name) move(steps, placed, folder, name, told, function() told(results.success(keepings.create_write_result(""))) end) end) end
					local remove = placed.remove
					if not remove then return told(results.failed("files can't be removed there")) end
					return steps.set_current_operation(remove(function(removed) if removed.discriminator == "done" then told(results.success(keepings.create_write_result(""))) else told(removed) end end))
				end
				local function replace(at, path, fail)
					--: is(at, folders.FileEntry); is(path, String); is(fail, Function({ results.ErrorResult }, {}))
					--: returns()
					if after == before then return told(results.success(keepings.create_write_result(path))) end
					local own = at.file.replace
					if not own then return fail(results.failed((at.known_hard_link_count or 1) > 1 and "this file has several hard links, and only this one would be changed" or "this file can't be changed")) end
					steps.set_current_operation(own(after, function(done) if done.discriminator == "done" then told(results.success(keepings.create_write_result(path))) else fail(done) end end))
				end
				if not new_key or new_key == key then return replace(placed, key, told) end
				folder_at(steps, outer, paths.folder(new_key), true, told, function(folder)
					if not folder then return told(results.failed("there is no such folder")) end
					move(steps, placed, folder, paths.name(new_key), told, function(moved)
						replace(moved, new_key, function(trouble)
							folder_at(steps, outer, paths.folder(key), true, told, function(back)
								if not back then return told(trouble) end
								move(steps, moved, back, paths.name(key), function(no) told({ discriminator = "unclear", error_message = results.error_message_from_result(trouble) .. ", and it stays at " .. new_key .. ": " .. results.error_message_from_result(no) }) end, function() told(trouble) end)
							end)
						end)
					end)
				end)
			end))
		end)
		return steps.operation
	end

	local function listed_as(path, placed, now)
		--: is(path, String); is(placed, folders.FileEntry); is(now, Number)
		--: returns(keepings.Listed)
		local at, size, version = placed.file.changed_at_unix_seconds, placed.file.size_bytes, ""
		if at and size and now - at > TOO_NEW_SECONDS then version = ("%.9f %.0f"):format(at, size) end
		return { key = path, is_note = options.is_note(path), version = version, read = placed.file.read }
	end

	local can_follow = outer.subscribe_to_changes ~= nil
	return { find_one = function(path, told)
		--: is(path, String); is(told, results.ResultCallback(Optional(keepings.Listed)))
		local steps = results.create_operation_sequence()
		if options.is_hidden(path) then return results.deliver_later(options.tools, told, results.success(nil)) end
		file_at(steps, outer, path, told, function(placed) told(results.success(placed and listed_as(path, placed, options.now_unix_seconds()))) end)
		return steps.operation
	end, list = function(told)
		--: is(told, results.ResultCallback(List(keepings.Listed)))
		local steps = results.create_operation_sequence()
		look(steps, told, function(_, files)
			local all, now = {}, options.now_unix_seconds()
			--: is(all, List(keepings.Listed))
			for path, placed in pairs(files) do all[#all + 1] = listed_as(path, placed, now) end
			told(results.success(all))
		end)
		return steps.operation
	end, write = write, write_all = nil, add_file = outer.add_file and function(file, told)
		local steps = results.create_operation_sequence()
		local problem = folders.find_name_error(file.name)
		if problem then return results.deliver_later(options.tools, told, results.failed(problem)) end
		free_place(steps, paths.join(options.files_in, file.name), told, function(folder, name)
			add(steps, folder, name, file.content, told, function() told(results.success(paths.join(options.files_in, name))) end)
		end)
		return steps.operation
	end or nil, follow = can_follow and function(tell, told)
		--: is(tell, Function({ Optional(String) }, {})); is(told, Function({ results.ErrorResult }, {}))
		local followed, is_over, is_looking, is_again, steps = {}, false, false, false, results.create_operation_sequence()
		--: is(followed, Map(String, Followed))
		local function follow_all()
			--: returns()
			if is_over then return end
			if is_looking then
				is_again = true
				return
			end
			is_looking, is_again = true, false
			local function over()
				--: returns()
				is_looking = false
				if is_again then follow_all() end
			end
			-- What fails is a folder that went while it was looked at; what is heard next says so.
			look(steps, function(trouble)
				if is_over then return end
				if trouble.discriminator == "failed" then over() else told(trouble) end
			end, function(all)
				if is_over then return end
				for path, one in pairs(followed) do
					local now, was = all[path], one.folder
					if was and not (now and now.is_same_as(was)) then
						followed[path] = nil
						one.running.cancel()
					end
				end
				local function begin(path, folder, follow)
					--: is(path, String); is(folder, Optional(folders.Subfolder)); is(follow, Optional(Function({ results.EventListener(String) }, { Running })))
					--: returns()
					if follow and not followed[path] then
						local is_first = true
						local follower = { on_started = function()
							if not is_first then tell(nil) end
							is_first = false
						end, on_event = function(name)
							local own, inner = paths.join(path, name), path == "" and outer or folder
							if options.is_hidden(own) then return end
							local function hear(entry, is_known)
								--: is(entry, Optional(folders.Entry)); is(is_known, Boolean)
								--: returns()
								if is_over then return end
								if is_known and not followed[own] and not (entry and entry.discriminator == "folder") then return tell(own) end
								-- With a folder, all that is in it comes or goes.
								tell(nil)
								follow_all()
							end
							if not inner or followed[own] then return hear(nil, false) end
							steps.set_current_operation(inner.find_entry_by_name(name, function(found) if found.discriminator == "done" then hear(found.value, true) else hear(nil, false) end end))
						end, on_interrupted = function(why)
							-- Another that can't be followed any more is one that is gone.
							if path == "" then told(results.failed(why)) else follow_all() end
						end }
						--: is(follower, results.EventListener(String))
						local own = { folder = folder, running = follow(follower) } --: is(own, Followed)
						followed[path] = own
					end
				end
				begin("", nil, outer.subscribe_to_changes)
				for path, folder in pairs(all) do begin(path, folder, folder.subscribe_to_changes) end
				over()
			end)
		end
		follow_all()
		return { cancel = function()
			is_over = true
			steps.operation.cancel()
			for _, one in pairs(followed) do one.running.cancel() end
			followed = {}
		end }
	end or nil }
end

return M
