-- lua/image/thumbnails.lua with real files.
local support = ...

local eq, files = support.eq, support.files

local T = {}

function T.deleting_folders_forgets_the_thumbnails_of_their_files_later()
	local temporary_directory = support.directory()
	local folder_path = temporary_directory.path
	local scheduled_handler = nil
	local thumbnail_cache = require("image.thumbnails").create_thumbnail_cache({ files = files, memory = support.memory, event_loop = { now_ms = support.now_ms, schedule = function(handler, time_ms) scheduled_handler = time_ms and handler or nil end },
		now_unix_seconds = function() return 1 end, get_storage_properties = function() return { is_encrypted = false, is_removable = false, needs_password = false } end,
		root = folder_path .. "/thumbnails", private_folder_path = folder_path .. "/own list", name = "test", get_max_byte_count = function() return 1000000 end, log = error })
	local kept_paths = { folder_path .. "/deleted folder.png", folder_path .. "/kept.png" }
	local deleted_paths = { folder_path .. "/deleted folder/a b.png", folder_path .. "/deleted folder/below/b.png" }
	support.run(5, "mkdir", "-p", folder_path .. "/deleted folder/below")
	local function look_up_recorded_failure(path)
		local found
		thumbnail_cache.find_preview(path, 128, function(cached_preview) found = cached_preview end)
		return found.has_failed, found.store_preview
	end
	for _, paths in ipairs({ kept_paths, deleted_paths }) do
		for _, path in ipairs(paths) do
			assert(files.create_private_file(path)):close()
			local _, store_preview = look_up_recorded_failure(path)
			-- Stores that no thumbnail can be made.
			store_preview(nil, nil, function() end)
			eq(look_up_recorded_failure(path), true)
		end
	end
	-- A folder and one inside it, as two items.
	thumbnail_cache.forget_previews({ folder_path .. "/deleted folder", folder_path .. "/deleted folder/below" })
	-- Nothing is done before the event loop runs it.
	eq(look_up_recorded_failure(deleted_paths[1]), true)
	while scheduled_handler do
		local handler = scheduled_handler
		scheduled_handler = nil
		handler()
	end
	for _, path in ipairs(deleted_paths) do eq(look_up_recorded_failure(path), false) end
	for _, path in ipairs(kept_paths) do eq(look_up_recorded_failure(path), true) end
	-- What is left is done at once when the program ends.
	thumbnail_cache.forget_previews({ kept_paths[1] })
	thumbnail_cache.finish_forgetting_previews()
	eq(scheduled_handler, nil)
	eq(look_up_recorded_failure(table.remove(kept_paths, 1)), false)
	for _, path in ipairs(kept_paths) do eq(look_up_recorded_failure(path), true) end
	temporary_directory.remove()
end

return T
