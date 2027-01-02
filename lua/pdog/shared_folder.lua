-- A folder as another device gets it: only what is in here can be reached and done from there, whatever the page asks for.
--
--   shared_folder(options) -> Shared; options:
--     folder, path: what is shared. history: of this device, M.history(), so that it stays when the page is loaded again
--     change: nil: the device can only read. Otherwise:
--       only_saves: files can only be saved over, as when a single one is shared (folders.single_entry_folder)
--       trash: files.trash'. at(path) -> a folder.Folder. copy(entry, place, told): of folders.disk_folder
--       keep(path, content, told): keeps the content that a file had before the device wrote to it; told(why): why it can't, or nil. nil: that isn't wanted
--   Shared: originals: replaces what its files have, and reads what was moved to the trash then (pdog.image_editing); nil: the device can only read. path_of(file): where one of its files is, or nil
--     wrap_folder_as_allowed_copy_source(folder): a folder that the device can read but that isn't in the shared one, such as what is in an archive, so that files.copy accepts it and its subfolders as
--       the source of a copy. folder has to be read-only.
--     folder. files: pdog.remote_files', removed: the folder with what it has moved to the trash; both nil if files can only be saved
--
-- A device that can change things saves, adds, renames and moves files and folders, all of it within the shared folder, and moves them to the trash. It can't delete anything, make a file
-- executable, change properties, or make links, which could lead outside. Links aren't followed anyway (folders.disk_folder), and where one leads isn't told if that is outside. Inside, it's told from the link's folder, so that the page can open the target as what it is.
-- What a file had is kept once for each series of saves by this device: not if the current content is from this device already.
local editing_pictures = require("pdog.image_editing")
local files = require("files.file")
local folders = require("folders.folder")
local remote_files = require("pdog.remote_files")
local results = require("results")
local text_files = require("pdog.text_files")
local trashes = require("files.trash")

local M = {}

--: local Running = results.Operation
--: Thrown = { path = String, entity_tag = String }
--: History = { written = Map(String, String), thrown = Map(String, Thrown), count = Number }
--: Copy = Function({ OneOf(folders.FileEntry, folders.Subfolder), folders.EntryDestination, results.ResultCallback(results.WithDataLosses(results.NoValue)) }, { Optional(Running) })
--: Change = { copy = Copy, only_saves = Boolean, trash = trashes.Trash, at = Function({ String }, { folders.Folder }), keep = Optional(Function({ String, String, Function({ Optional(String) }, {}) }, {})) }
--: is_data_type(Change)
--: Options = { folder = folders.Folder, path = String, history = History, tools = results.EventLoop, change = Optional(Change) }
--: Shared = { folder = folders.Folder, wrap_folder_as_allowed_copy_source = Function({ folders.Folder }, { folders.Folder }), files = Optional(remote_files.RemoteFiles), removed = Optional(folders.Folder), originals = Optional(editing_pictures.Originals), path_of = Function({ files.File }, { Optional(String) }) }
--: Place = { folder = folders.Folder, path = String }
-- Where something is again that was in the trash.
--: Back = { path = String, name = String }

function M.history()
	--: returns(History)
	return { written = {}, thrown = {}, count = 0 }
end

local NOT_HERE = "That folder isn't shared with this device."

local function below(path, name)
	--: is(path, String); is(name, String)
	--: returns(String)
	return (path == "/" and "" or path) .. "/" .. name
end

function M.new(o)
	--: is(o, Options)
	--: returns(Shared)
	local change, history = o.change, o.history
	local arranges = change ~= nil and not change.only_saves
	-- What is behind the folders and files that were given out.
	local places, own_files, placed = weak_map(), weak_map(), weak_map()
	--: is(places, Map(folders.Folder, Place)); is(own_files, Map(files.File, files.File)); is(placed, Map(folders.FileEntry, folders.FileEntry))
	local paths = weak_map() --: is(paths, Map(files.File, String))
	local own_folders = weak_map() --: is(own_folders, Map(folders.Subfolder, folders.Subfolder))

	local function file_of(file, path)
		--: is(file, files.File); is(path, String)
		--: returns(files.File)
		local replace = file.replace
		local function written(result, told)
			--: is(result, results.Result(files.File)); is(told, results.ResultCallback(files.File))
			--: returns()
			if result.discriminator ~= "done" then return told(result) end
			history.written[path] = result.value.version
			told(results.success(file_of(result.value, path)))
		end
		local given = { is_same_as = function(other) return file.is_same_as(own_files[other] or other) end, size_bytes = file.size_bytes, changed_at_unix_seconds = file.changed_at_unix_seconds, version = file.version,
			is_program = file.is_program, unpacked_bytes_before_start = file.unpacked_bytes_before_start, data_losses_on_change = file.data_losses_on_change, read = file.read, read_part = file.read_part, list_properties = file.list_properties, list_conversion_data_losses = file.list_conversion_data_losses } --: is(given, files.File)
		if change and replace then
			local keep = change.keep
			given.replace = function(content, told)
				local is_ours = file.version ~= nil and history.written[path] == file.version
				if not keep or is_ours or file.size_bytes == 0 then return replace(content, function(result) written(result, told) end) end
				local steps = results.create_operation_sequence()
				steps.set_current_operation(file.read(function(before)
					if before.discriminator ~= "done" then return told(results.failed("Not saved. Can't keep the previous version: " .. results.error_message_from_result(before))) end
					keep(path, before.value, function(why)
						if why then return told(results.failed("Not saved. Can't keep the previous version: " .. why)) end
						if steps.is_canceled() then return told({ discriminator = "stopped" }) end
						steps.set_current_operation(replace(content, function(result) written(result, told) end))
					end)
				end))
				return steps.operation
			end
		end
		own_files[given], paths[given] = file, path
		return given
	end

	local entry_of = nil --: is(entry_of, Optional(Function({ folders.Entry, String }, { folders.Entry })))
	local placed_of, subfolder_of = nil, nil
	--: is(placed_of, Optional(Function({ folders.FileEntry, String }, { folders.FileEntry }))); is(subfolder_of, Optional(Function({ folders.Subfolder, String }, { folders.Subfolder })))

	-- What is behind the folders outside the shared one that can be copied from.
	local source_folders_by_copy_source_wrapper = weak_map() --: is(source_folders_by_copy_source_wrapper, Map(folders.Folder, folders.Folder))
	local function wrap_folder_as_allowed_copy_source(source)
		--: is(source, folders.Folder)
		--: returns(folders.Folder)
		local function given_entry(one)
			--: is(one, folders.Entry)
			--: returns(folders.Entry)
			if one.discriminator ~= "folder" then return one end
			local own_source = wrap_folder_as_allowed_copy_source(one)
			local given = folders.subfolder_from_folder(one.name, own_source, { is_hidden = one.is_hidden, changed_at_unix_seconds = one.changed_at_unix_seconds, entity_tag = one.entity_tag, is_same_as = one.is_same_as, has_same_path = one.has_same_path })
			source_folders_by_copy_source_wrapper[given] = one
			return given
		end
		local function given_part(result, told)
			--: is(result, results.Result(results.ListPage(folders.Entry))); is(told, results.ResultCallback(results.ListPage(folders.Entry)))
			--: returns()
			if result.discriminator ~= "done" then return told(result) end
			local part, all = result.value, {} --: is(all, List(folders.Entry))
			for i, one in ipairs(part.items) do all[i] = given_entry(one) end
			local list_more = part.list_more
			told(results.success_with_list_page(all, list_more and function(next_told) return list_more(function(more) given_part(more, next_told) end) end or nil, part.data_losses))
		end
		local given = { list = function(told) return source.list(function(result) given_part(result, told) end) end, find_entry_by_name = function(name, told)
			return source.find_entry_by_name(name, function(result)
				if result.discriminator ~= "done" then return told(result) end
				local one = result.value
				told(results.success(one and given_entry(one) or nil))
			end)
		end, subscribe_to_changes = source.subscribe_to_changes } --: is(given, folders.Folder)
		source_folders_by_copy_source_wrapper[given] = source
		return given
	end

	-- The functions of a folder.
	local function folder_of(folder, path)
		--: is(folder, folders.Folder); is(path, String)
		--: returns(folders.Folder)
		local function given_part(result, told)
			--: is(result, results.Result(results.ListPage(folders.Entry))); is(told, results.ResultCallback(results.ListPage(folders.Entry)))
			--: returns()
			if result.discriminator ~= "done" then return told(result) end
			local part, all = result.value, {} --: is(all, List(folders.Entry))
			for i, one in ipairs(part.items) do all[i] = entry_of and entry_of(one, path) or one end
			local list_more = part.list_more
			told(results.success_with_list_page(all, list_more and function(next_told) return list_more(function(more) given_part(more, next_told) end) end or nil, part.data_losses))
		end
		local given = { list = function(told) return folder.list(function(result) given_part(result, told) end) end, find_entry_by_name = function(name, told)
			return folder.find_entry_by_name(name, function(result)
				if result.discriminator ~= "done" then return told(result) end
				local one = result.value
				told(results.success(one and entry_of and entry_of(one, path) or nil))
			end)
		end, subscribe_to_changes = folder.subscribe_to_changes } --: is(given, folders.Folder)
		local add_file, add_folder, add_in_pieces = folder.add_file, folder.add_folder, folder.add_file_in_chunks
		local function added(result, told)
			--: is(result, results.Result(folders.FileEntry)); is(told, results.ResultCallback(folders.FileEntry))
			--: returns()
			if result.discriminator ~= "done" then return told(result) end
			local one = result.value
			history.written[below(path, one.name)] = one.file.version
			told(results.success(placed_of and placed_of(one, path) or one))
		end
		if arranges and add_file then given.add_file = function(new, told) return add_file(new, function(result) added(result, told) end) end end
		if arranges and add_folder then
			given.add_folder = function(name, told)
				return add_folder(name, function(result)
					if result.discriminator ~= "done" then return told(result) end
					told(results.success(subfolder_of and subfolder_of(result.value, path) or result.value))
				end)
			end
		end
		if arranges and add_in_pieces then
			given.add_file_in_chunks = function(new, told)
				return add_in_pieces(new, function(result)
					if result.discriminator ~= "done" then return told(result) end
					local writing = result.value
					local own = { write = writing.write, cancel = writing.cancel, finish = function(finished) return writing.finish(function(one) added(one, finished) end) end } --: is(own, folders.NewFileWriter)
					told(results.success(own))
				end)
			end
		end
		places[given] = { folder = folder, path = path }
		return given
	end

	placed_of = function(one, path)
		local rename, move_to = one.rename, one.move_to
		local given = { discriminator = "file", is_hidden = one.is_hidden, entity_tag = one.entity_tag, name = one.name, file = file_of(one.file, below(path, one.name)), has_same_path = function(other) return one.has_same_path(placed[other] or other) end, known_hard_link_count = one.known_hard_link_count }
		--: is(given, folders.FileEntry)
		local function now_at(there, told)
			--: is(there, String); is(told, results.ResultCallback(folders.FileEntry))
			--: returns(results.ResultCallback(folders.FileEntry))
			return function(result)
				if result.discriminator ~= "done" then return told(result) end
				local new = result.value
				if history.written[below(path, one.name)] == one.file.version then history.written[below(there, new.name)] = new.file.version end
				told(results.success(placed_of and placed_of(new, there) or new))
			end
		end
		if arranges and rename then given.rename = function(name, told) return rename(name, now_at(path, told)) end end
		if arranges and move_to then
			given.move_to = function(to, told)
				local place = places[to.folder]
				if not place then return results.deliver_later(o.tools, told, results.failed(NOT_HERE)) end
				return move_to({ folder = place.folder, name = to.name }, now_at(place.path, told))
			end
		end
		placed[given] = one
		return given
	end
	subfolder_of = function(one, path)
		local rename, move_to = one.rename, one.move_to
		local function now_at(there, told)
			--: is(there, String); is(told, results.ResultCallback(folders.Subfolder))
			--: returns(results.ResultCallback(folders.Subfolder))
			return function(result)
				if result.discriminator ~= "done" then return told(result) end
				told(results.success(subfolder_of and subfolder_of(result.value, there) or result.value))
			end
		end
		local own_folder = folder_of(one, below(path, one.name))
		local given = folders.subfolder_from_folder(one.name, own_folder, { is_hidden = one.is_hidden, changed_at_unix_seconds = one.changed_at_unix_seconds, entity_tag = one.entity_tag,
			is_same_as = function(other) return one.is_same_as(own_folders[other] or other) end, has_same_path = function(other) return one.has_same_path(own_folders[other] or other) end,
			-- Only what is empty: that is how adding one is undone.
			remove_if_empty = arranges and one.remove_if_empty or nil, rename = arranges and rename and function(name, told) return rename(name, now_at(path, told)) end or nil, move_to = arranges and move_to and function(to, told)
				local place = places[to.folder]
				if not place then return results.deliver_later(o.tools, told, results.failed(NOT_HERE)) end
				return move_to({ folder = place.folder, name = to.name }, now_at(place.path, told))
			end or nil })
		places[given], own_folders[given] = places[own_folder], one
		return given
	end
	entry_of = function(one, path)
		if one.discriminator == "file" then return placed_of and placed_of(one, path) or one end
		if one.discriminator == "folder" then return subfolder_of and subfolder_of(one, path) or one end
		if one.discriminator == "link" then
			local inside, leads_to = path:sub(#o.path + 1), one.link_target
			local outer = o.path == "/" and "/" or o.path .. "/"
			if leads_to:sub(1, #outer) == outer then
				local _, depth = inside:gsub("[^/]+", "")
				leads_to = ("../"):rep(depth) .. leads_to:sub(#outer + 1)
			end
			return { discriminator = "link", is_hidden = one.is_hidden, entity_tag = one.entity_tag, name = one.name, link_target = folders.is_link_target_outside(inside, leads_to) and "" or leads_to }
		end
		return { discriminator = "other", is_hidden = one.is_hidden, entity_tag = one.entity_tag, name = one.name }
	end
	local folder = folder_of(o.folder, o.path)
	local function path_of(file)
		--: is(file, files.File)
		--: returns(Optional(String))
		return paths[file]
	end
	local CHANGED = results.failed("The file has changed since.")
	local function put_over(what, told)
		--: is(what, editing_pictures.ToPut); is(told, results.ResultCallback(Optional(String)))
		--: returns(Running)
		local own, path, content = own_files[what.file], paths[what.file], what.content
		local replace, trash = own and own.replace, change and change.trash
		if not own or not path or not replace then return results.deliver_later(o.tools, told, results.failed("This file can't be changed.")) end
		local steps = results.create_operation_sequence()
		steps.set_current_operation(own.read(function(before)
			if before.discriminator ~= "done" then return told(before) end
			if text_files.digest(before.value) ~= what.expects then return told(CHANGED) end
			local function write(in_trash)
				--: is(in_trash, Optional(String))
				--: returns()
				if steps.is_canceled() then return told({ discriminator = "stopped" }) end
				steps.set_current_operation(replace(content, function(result)
					if result.discriminator ~= "done" then return told(result) end
					history.written[path] = result.value.version
					told(results.success(in_trash))
				end))
			end
			if not trash or not what.trashes then return write(nil) end
			trash.add_file_content(path, before.value, function(in_trash, why)
				if not in_trash then return told(results.failed("The original can't be moved to the trash: " .. why)) end
				write(in_trash)
			end)
		end))
		return steps.operation
	end
	if not change then return { folder = folder, wrap_folder_as_allowed_copy_source = wrap_folder_as_allowed_copy_source, files = nil, removed = nil, originals = nil, path_of = path_of } end
	local originals = { put_over = put_over, read_trashed = function(path, told)
		local gone, steps = results.failed("The original isn't in the trash anymore."), results.create_operation_sequence()
		local place, name = path:match("^(.*)/([^/]+)$")
		if not place or not name then return results.deliver_later(o.tools, told, gone) end
		steps.set_current_operation(change.at(place).find_entry_by_name(name, function(found)
			if found.discriminator ~= "done" then return told(found) end
			local there = found.value
			if not there or there.discriminator ~= "file" then return told(gone) end
			steps.set_current_operation(there.file.read(told))
		end))
		return steps.operation
	end } --: is(originals, editing_pictures.Originals)
	if not arranges then return { folder = folder, wrap_folder_as_allowed_copy_source = wrap_folder_as_allowed_copy_source, files = nil, removed = nil, originals = originals, path_of = path_of } end

	-- Something in the trash, by the name that `put_in_trash` gave for it.
	local function find_thrown(id, told)
		--: is(id, String); is(told, results.ResultCallback(Optional(folders.Entry)))
		--: returns(Running)
		local one = history.thrown[id]
		local place, name = (one and one.path or ""):match("^(.*)/([^/]+)$")
		if not one or not place or not name then return results.deliver_later(o.tools, told, results.success(nil)) end
		return change.at(place).find_entry_by_name(name, function(result)
			if result.discriminator ~= "done" then return told(result) end
			local there = result.value
			if not there or there.entity_tag ~= one.entity_tag then return told(results.success(nil)) end
			local function back(to, hear)
				--: is(to, folders.EntryDestination); is(hear, results.ResultCallback(Back))
				--: returns(Running)
				local target = places[to.folder]
				if not target then return results.deliver_later(o.tools, hear, results.failed(NOT_HERE)) end
				if folders.find_name_error(to.name) then return results.deliver_later(o.tools, hear, results.failed("“" .. to.name .. "” isn't a valid name.")) end
				change.trash.restore_from_trash(one.path, below(target.path, to.name), one.entity_tag, function(why)
					if why then return hear(results.failed(why)) end
					history.thrown[id] = nil
					local now = { path = target.path, name = to.name } --: is(now, Back)
					hear(results.success(now))
				end)
				return { cancel = function() end }
			end
			if there.discriminator == "file" then
				local given = { discriminator = "file", entity_tag = there.entity_tag, name = id, file = file_of(there.file, one.path), has_same_path = function(_) return false end } --: is(given, folders.FileEntry)
				given.file.replace = nil
				given.move_to = function(to, hear)
					return back(to, function(result)
						if result.discriminator ~= "done" then return hear(result) end
						change.at(result.value.path).find_entry_by_name(result.value.name, function(found)
							local now = found.discriminator == "done" and found.value
							if not now or now.discriminator ~= "file" or not placed_of then return hear({ discriminator = "unclear", error_message = "It was put back, but isn't there anymore." }) end
							hear(results.success(placed_of(now, result.value.path)))
						end)
					end)
				end
				return told(results.success(given))
			elseif there.discriminator == "folder" then
				local inside = { list = there.list, find_entry_by_name = there.find_entry_by_name } --: is(inside, folders.Folder)
				local given = folders.subfolder_from_folder(id, inside, { entity_tag = there.entity_tag, is_same_as = function(_) return false end, has_same_path = function(_) return false end, move_to = function(to, hear)
					return back(to, function(result)
						if result.discriminator ~= "done" then return hear(result) end
						change.at(result.value.path).find_entry_by_name(result.value.name, function(found)
							local now = found.discriminator == "done" and found.value
							if not now or now.discriminator ~= "folder" or not subfolder_of then return hear({ discriminator = "unclear", error_message = "It was put back, but isn't there anymore." }) end
							hear(results.success(subfolder_of(now, result.value.path)))
						end)
					end)
				end })
				return told(results.success(given))
			end
			told(results.success(nil))
		end)
	end
	-- A copy of what is outside the shared folder. folders.disk_folder can't copy that, so its content is written through the folder that the
	-- device has, which makes no links.
	local function copy_from_folder_outside_shared_folder(one, destination, told)
		--: is(one, OneOf(folders.FileEntry, folders.Subfolder)); is(destination, folders.EntryDestination); is(told, results.ResultCallback(remote_files.Copied))
		--: returns(results.Operation)
		local function ended(result)
			--: is(result, results.Result(results.WithDataLosses(results.NoValue)))
			--: returns()
			if result.discriminator ~= "done" then return told(result) end
			local copied = { losses = result.value.data_losses } --: is(copied, remote_files.Copied)
			told(results.success(copied))
		end
		if one.discriminator == "folder" then
			return folders.copy_folder(one, destination, nil, function(result)
				if result.discriminator ~= "done" then return ended(result) end
				local no_value = {} --: is(no_value, results.NoValue)
				ended(results.success_with_data_losses(no_value, result.value.data_losses))
			end, nil)
		end
		return folders.copy_file(one.file, destination, function(result)
			if result.discriminator ~= "done" then return ended(result) end
			local no_value = {} --: is(no_value, results.NoValue)
			ended(results.success_with_data_losses(no_value, result.value.data_losses))
		end)
	end
	local function copy(what, told)
		--: is(what, remote_files.ToCopy); is(told, results.ResultCallback(remote_files.Copied))
		--: returns(Running)
		local from, to = places[what.folder], places[what.to]
		local from_folder = from and from.folder or source_folders_by_copy_source_wrapper[what.folder]
		if not from_folder or not to then return results.deliver_later(o.tools, told, results.failed(NOT_HERE)) end
		if folders.find_name_error(what.to_name) then return results.deliver_later(o.tools, told, results.failed("“" .. what.to_name .. "” isn't a valid name.")) end
		local steps = results.create_operation_sequence_with_progress()
		steps.set_current_operation(folders.get_entry_if_unchanged(from_folder, what.name, what.entity_tag ~= "" and what.entity_tag or nil, function(found)
			if found.discriminator ~= "done" then return told(found) end
			local one, place = found.value, { folder = to.folder, name = what.to_name } --: is(place, folders.EntryDestination)
			if one.discriminator ~= "folder" and one.discriminator ~= "file" then return told(results.failed("Only files and folders can be copied.")) end
			if not from then
				local writing = copy_from_folder_outside_shared_folder(one, { folder = what.to, name = what.to_name }, told)
				local follow_writing = writing.subscribe_to_progress
				if follow_writing then follow_writing(steps.report_progress) end
				return steps.set_current_operation(writing)
			end
			local running = change.copy(one, place, function(result)
				if result.discriminator ~= "done" then return told(result) end
				local copied = { losses = result.value.data_losses } --: is(copied, remote_files.Copied)
				if one.discriminator == "folder" then return told(results.success(copied)) end
				-- Its content is from this device, so nothing has to be kept if that saves over it.
				to.folder.find_entry_by_name(what.to_name, function(there)
					local new = there.discriminator == "done" and there.value
					if not new or new.discriminator ~= "file" then return told(results.success(copied)) end
					history.written[below(to.path, new.name)] = new.file.version
					told(results.success(copied))
				end)
			end)
			if not running then return told(results.failed("Can't be copied.")) end
			local follow = running.subscribe_to_progress
			if follow then follow(steps.report_progress) end
			steps.set_current_operation(running)
		end))
		return steps.operation
	end
	return { folder = folder, wrap_folder_as_allowed_copy_source = wrap_folder_as_allowed_copy_source, removed = { list = function(told) return results.deliver_later(o.tools, told, results.success_with_list_page({})) end, find_entry_by_name = find_thrown }, files = { copy = copy, put_in_trash = function(what, told)
		local place = places[what.folder]
		if not place then return results.deliver_later(o.tools, told, results.failed(NOT_HERE)) end
		if what.entity_tag == "" or folders.find_name_error(what.name) then return results.deliver_later(o.tools, told, results.failed("It can't be moved to the trash.")) end
		change.trash.move_path_to_trash(below(place.path, what.name), what.entity_tag, function(now, why)
			if not now then return told(results.failed(why)) end
			history.count = history.count + 1
			local id = ("%d"):format(history.count)
			-- Not what has the name in the trash by now, which can be another item.
			history.thrown[id] = { path = now, entity_tag = what.entity_tag }
			local put = { name = id } --: is(put, remote_files.Put)
			told(results.success(put))
		end)
		return { cancel = function() end }
	end }, originals = originals, path_of = path_of }
end

return M
