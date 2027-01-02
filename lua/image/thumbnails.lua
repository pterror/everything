-- Implements the PreviewCache of image.preview_cache according to the Thumbnail Managing Standard 0.9.0 of freedesktop.org
-- (specifications.freedesktop.org/thumbnail/latest), which the file managers of GNOME and KDE use, too.
--
-- The app passes a folder of its own, so it shares nothing with them. With $XDG_CACHE_HOME/thumbnails, each program would find the
-- thumbnails of the others. Files are read and written without slices because they are small.
local changes = require("object_store.change_tracking")
local hash = require("web.hash")
local indexed_source = require("search.indexed_source")
local create_inflate = require("inflate")
local preview_cache = require("image.preview_cache")
local memories = require("bind.memory")
local file_system = require("files.file_system")
local image_reader = require("image.image_reader")
local png_chunks = require("draw.png_chunk")
local png_encoders = require("draw.png_encoder")
local pixel_images = require("draw.pixel_image")
local results = require("results")
local permanent_drives = require("files.permanent_drives")

local M = {}

-- root: The folder with the thumbnails.
-- private_folder_path: A folder that only this program uses, for the list of the thumbnails that it created.
-- name: The name of this program in the thumbnails.
-- get_storage_properties: Nothing is stored for files on an encrypted or removable disk, or if the properties of the disk aren't known.
-- permanent_drives: Removable disks that the user has declared permanent, or nil.
-- get_max_byte_count(): Returns the limit for the thumbnails that this program created. Above it, the ones that weren't used for the
-- longest time are deleted.
--: ThumbnailCacheOptions = { files = file_system.FileSystem, memory = memories.Memory, event_loop = results.EventLoop, now_unix_seconds = Function({}, { Number }), get_storage_properties = indexed_source.GetStorageProperties, permanent_drives = Optional(permanent_drives.PermanentDrives), root = String, private_folder_path = String, name = String, get_max_byte_count = Function({}, { Number }), log = Function({ String }, {}) }
--: is_data_type(ThumbnailCacheOptions)
-- A thumbnail that this program created.
-- last_seen_unix_seconds: Updated at most once a day.
-- permanent_disk_id: The disk of the original if the thumbnail is only allowed because the user declared that disk permanent, or "-".
-- original_file_uri: Kept only in memory. nil until it's read from the thumbnail or set when the thumbnail is recorded.
--: OwnThumbnail = { byte_count = Number, last_seen_unix_seconds = Number, permanent_disk_id = String, original_file_uri = Optional(String) }

local THUMBNAIL_SIZES = { { name = "normal", side = 128 }, { name = "large", side = 256 }, { name = "x-large", side = 512 }, { name = "xx-large", side = 1024 } }
-- A thumbnail is large enough with this part of the requested side length.
local MIN_SIZE_RATIO = 3 / 4
-- Increase this when more file types are supported, so that files that failed are tried again.
local FAILED_THUMBNAILS_VERSION = 2
-- How long encoding runs before other code can run.
local MAX_SLICE_MS = 4
-- MAX_TEXT_BYTES: For each text in a PNG file, also after decompression. MAX_HEADER_BYTES: How much of the start of a file is searched for
-- texts.
local MAX_TEXT_BYTES, MAX_HEADER_BYTES = 16384, 65536
-- When the limit is exceeded, thumbnails are deleted down to this part of it, so that not every new one causes another deletion.
local TARGET_FILL_RATIO = 0.9
local SECONDS_PER_DAY = 86400
-- Keywords of programs start with "X-" (section 5.2 of the standard). The value is the width, the height, the frame count, and 1 if the
-- image has an alpha channel, otherwise 0.
local IMAGE_INFO_KEYWORD = "X-Picture::Known"

local function read_uint32(bytes, position)
	--: is(bytes, String)
	--: is(position, Number)
	--: returns(Optional(Number))
	local a, b, c, d = bytes:byte(position, position + 3)
	return a and b and c and d and a * 2 ^ 24 + b * 65536 + c * 256 + d or nil
end

-- PNG, 11.3.3.2.
local function create_text_chunk(keyword, text)
	--: is(keyword, String); is(text, String)
	--: returns(png_chunks.PngChunk)
	return { chunk_type = "tEXt", data = keyword .. "\0" .. text }
end

-- Escapes the same characters as GLib, because all programs must calculate the same file name.
local function file_uri_from_path(path)
	--: is(path, String)
	--: returns(String)
	return "file://" .. path:gsub("[^%w!$&'()*+,%-./:=@_~]", function(byte)
		--: is(byte, String)
		return ("%%%02X"):format(byte:byte() or 0)
	end)
end

function M.create_thumbnail_cache(options)
	--: is(options, ThumbnailCacheOptions)
	--: returns(preview_cache.PreviewCache)
	local files, root, inflate, png_encoder = options.files, options.root, create_inflate(options.memory), png_encoders(options.memory)
	local failed_folder = "fail/" .. options.name .. "-" .. FAILED_THUMBNAILS_VERSION

	-- Returns the texts before the pixels of a PNG file by keyword (PNG, 11.3.3). Qt compresses long ones.
	local function read_png_texts(bytes)
		--: is(bytes, String)
		--: returns(Map(String, String))
		local texts = {} --: is(texts, Map(String, String))
		if bytes:sub(1, 8) ~= "\137PNG\r\n\26\n" then return texts end
		local position = 9
		while true do
			local byte_count, chunk_type = read_uint32(bytes, position), bytes:sub(position + 4, position + 7)
			if not byte_count or chunk_type == "IDAT" or chunk_type == "IEND" or position + 11 + byte_count > #bytes then return texts end
			if (chunk_type == "tEXt" or chunk_type == "zTXt") and byte_count <= MAX_TEXT_BYTES then
				local name, text = bytes:sub(position + 8, position + 7 + byte_count):match("^([^%z]+)%z(.*)$")
				if name and text and chunk_type == "zTXt" then
					local parts, size, decoder = {}, 0, inflate.create_decoder()
					--: is(parts, List(String)); is(size, Number)
					local ok = decoder:push(text:sub(2), function(part)
						size = size + #part
						if size <= MAX_TEXT_BYTES then parts[#parts + 1] = part end
					end)
					text = ok and size <= MAX_TEXT_BYTES and table.concat(parts) or nil
				end
				if name and text then texts[name] = text end
			end
			position = position + 12 + byte_count
		end
	end

	-- Thumbnails that this program created ---------------------------------------------------------

	-- By path below the root, such as "x-large/<name>". Stored in a list of its own, because the folder can contain very many thumbnails of
	-- other programs. The last line for a thumbnail counts.
	local own_thumbnails, total_byte_count, list_file = nil, 0, nil
	--: is(own_thumbnails, Optional(Map(String, OwnThumbnail))); is(total_byte_count, Number); is(list_file, Optional(file_system.OpenFile))
	local function create_list_line(name, own_thumbnail)
		--: is(name, String)
		--: is(own_thumbnail, OwnThumbnail)
		--: returns(String)
		return ("%s %d %d %s\n"):format(name, own_thumbnail.byte_count, own_thumbnail.last_seen_unix_seconds, own_thumbnail.permanent_disk_id)
	end
	local function get_own_thumbnails()
		--: returns(Map(String, OwnThumbnail))
		local loaded_thumbnails = own_thumbnails
		if loaded_thumbnails then return loaded_thumbnails end
		local thumbnails, lines = {}, {}
		--: is(thumbnails, Map(String, OwnThumbnail)); is(lines, List(String))
		for name, byte_count_text, seen_text, disk_id in (files.read_file(options.private_folder_path .. "/made") or ""):gmatch("(%S+) (%d+) (%d+) (%S+)\n") do
			local byte_count, last_seen = tonumber(byte_count_text), tonumber(seen_text)
			if name and byte_count and last_seen and disk_id then thumbnails[name] = byte_count > 0 and { byte_count = byte_count, last_seen_unix_seconds = last_seen, permanent_disk_id = disk_id, original_file_uri = nil } or nil end
		end
		for name, own_thumbnail in pairs(thumbnails) do
			total_byte_count = total_byte_count + own_thumbnail.byte_count
			lines[#lines + 1] = create_list_line(name, own_thumbnail)
		end
		own_thumbnails = thumbnails
		-- Rewrite the list without outdated lines. Later changes are appended to the same file.
		local new_list_path = options.private_folder_path .. "/made.new"
		if files.status(new_list_path) then files.remove_file_or_link(new_list_path) end
		local ok, error_message = files.create_private_directories(options.private_folder_path)
		local file = nil --: is(file, Optional(file_system.OpenFile))
		if ok then file, error_message = files.create_private_file(new_list_path) end
		if file then
			ok, error_message = file:write(options.memory.view(table.concat(lines)))
			if ok then ok, error_message = files.rename_and_replace(new_list_path, options.private_folder_path .. "/made") end
			if ok then list_file = file else file:close() end
		end
		if not list_file then options.log("can't save the list of our thumbnails: " .. tostring(error_message)) end
		return thumbnails
	end
	local function record_thumbnail(name, own_thumbnail)
		--: is(name, String)
		--: is(own_thumbnail, Optional(OwnThumbnail))
		--: returns()
		local thumbnails = get_own_thumbnails()
		local old_thumbnail = thumbnails[name]
		thumbnails[name], total_byte_count = own_thumbnail, total_byte_count - (old_thumbnail and old_thumbnail.byte_count or 0) + (own_thumbnail and own_thumbnail.byte_count or 0)
		if list_file then list_file:write(options.memory.view(create_list_line(name, own_thumbnail or { byte_count = 0, last_seen_unix_seconds = 0, permanent_disk_id = "-" }))) end
	end
	local function read_thumbnail_file_texts(name)
		--: is(name, String)
		--: returns(Map(String, String))
		local file = files.open_file_for_reading(root .. "/" .. name)
		local header = file and file:read(MAX_HEADER_BYTES)
		if file then file:close() end
		return read_png_texts(header or "")
	end
	-- Returns whether the file is still ours. Another program may have replaced it.
	local function is_own_file(name)
		--: is(name, String)
		--: returns(Boolean)
		return read_thumbnail_file_texts(name).Software == options.name
	end
	local function remove_thumbnail(name)
		--: is(name, String)
		--: returns()
		if is_own_file(name) then files.remove_file_or_link(root .. "/" .. name) end
		record_thumbnail(name, nil)
	end
	local function remove_least_recently_seen(new_name)
		--: is(new_name, String)
		--: returns()
		local max_byte_count = options.get_max_byte_count()
		if total_byte_count <= max_byte_count then return end
		local names, thumbnails = {}, get_own_thumbnails() --: is(names, List(String))
		for name in pairs(thumbnails) do names[#names + 1] = name end
		table.sort(names, function(a, b)
			local first, second = thumbnails[a], thumbnails[b]
			return (first and first.last_seen_unix_seconds or 0) < (second and second.last_seen_unix_seconds or 0)
		end)
		for _, name in ipairs(names) do
			if total_byte_count <= max_byte_count * TARGET_FILL_RATIO then return end
			if name ~= new_name then remove_thumbnail(name) end
		end
	end

	-- Files for which nothing may be stored ---------------------------------------------------------

	-- Returns nil if nothing may be stored for this file. Otherwise returns the permanent_disk_id for its thumbnail.
	local function get_storage_permission(path)
		--: is(path, String)
		--: returns(Optional(String))
		local directory = root
		while directory ~= "" and not files.find_file_type(directory) do directory = directory:match("^(.*)/") or "" end
		local storage_properties = options.get_storage_properties(path, directory == "" and "/" or directory, options.permanent_drives)
		if storage_properties.is_encrypted ~= false or storage_properties.is_removable ~= false or storage_properties.needs_password ~= false then return nil end
		local disk_id = storage_properties.disk_id
		local drives = options.permanent_drives
		return disk_id and drives and drives.is_permanent(disk_id) and disk_id or "-"
	end

	-- Runs at the start and whenever the list of permanent disks changes.
	local change_reader = nil --: is(change_reader, Optional(changes.ChangeReader))
	local function remove_thumbnails_of_impermanent_disks()
		local is_disk_permanent = {} --: is(is_disk_permanent, Map(String, Boolean))
		local current_reader = change_reader or changes.create_change_reader(function() remove_thumbnails_of_impermanent_disks() end)
		change_reader = current_reader
		changes.track_reads(current_reader, function()
			local drives = options.permanent_drives
			for _, permanent_drive in ipairs(drives and drives.list() or {}) do is_disk_permanent[permanent_drive.disk_id] = true end
			return true
		end)
		local names = {} --: is(names, List(String))
		for name, own_thumbnail in pairs(get_own_thumbnails()) do if own_thumbnail.permanent_disk_id ~= "-" and not is_disk_permanent[own_thumbnail.permanent_disk_id] then names[#names + 1] = name end end
		for _, name in ipairs(names) do remove_thumbnail(name) end
	end

	-- Finding and storing -------------------------------------------------------------------------

	local temporary_file_count = 0
	local function save_thumbnail(folder, name, bytes, path)
		--: is(folder, String)
		--: is(name, String)
		--: is(bytes, String)
		--: is(path, String)
		--: returns()
		-- Check again, because creating the preview took a while.
		local disk_id = get_storage_permission(path)
		if not disk_id then return end
		temporary_file_count = temporary_file_count + 1
		-- Create each folder separately, because the standard requires all of them to be private, and create_private_directories creates
		-- parent folders that others can read.
		local ok, error_message = files.create_private_directories(root)
		if ok and folder == failed_folder then ok, error_message = files.create_private_directories(root .. "/fail") end
		if ok then ok, error_message = files.create_private_directories(root .. "/" .. folder) end
		local temporary_path, file = ("%s/%s/%s-%d-%s"):format(root, folder, options.name, temporary_file_count, name), nil
		--: is(file, Optional(file_system.OpenFile))
		if ok then
			if files.status(temporary_path) then files.remove_file_or_link(temporary_path) end
			file, error_message = files.create_private_file(temporary_path)
		end
		if file then
			ok, error_message = file:write(options.memory.view(bytes))
			file:close()
			if ok then ok, error_message = files.rename_and_replace(temporary_path, root .. "/" .. folder .. "/" .. name) end
			if not ok then files.remove_file_or_link(temporary_path) end
		end
		if not file or not ok then return options.log("can't save a thumbnail: " .. tostring(error_message)) end
		record_thumbnail(folder .. "/" .. name, { byte_count = #bytes, last_seen_unix_seconds = options.now_unix_seconds(), permanent_disk_id = disk_id, original_file_uri = file_uri_from_path(path) })
		remove_least_recently_seen(folder .. "/" .. name)
	end

	local function find_preview(path, requested_side_px, callback)
		--: is(path, String)
		--: is(requested_side_px, Number)
		--: is(callback, Function({ preview_cache.CachedPreview }, {}))
		--: returns()
		local thumbnail_size = THUMBNAIL_SIZES[#THUMBNAIL_SIZES]
		for i = #THUMBNAIL_SIZES, 1, -1 do
			local candidate = THUMBNAIL_SIZES[i]
			if candidate and candidate.side >= requested_side_px then thumbnail_size = candidate end
		end
		local folder, thumbnail_side_px = thumbnail_size and thumbnail_size.name or "xx-large", thumbnail_size and thumbnail_size.side or 1024
		local status = files.stat(path)
		-- According to the standard, thumbnails themselves don't get thumbnails.
		if not status or path:sub(1, #root + 1) == root .. "/" or path:sub(1, 1) ~= "/" then return callback({ bytes = nil, image_info = nil, has_failed = false, requested_side_px = thumbnail_side_px, store_preview = nil }) end
		local file_uri, changed_at, file_size = file_uri_from_path(path), ("%d"):format(status.mtime), ("%d"):format(status.size)
		local name = hash.hex_from_bytes(hash.md5(file_uri)) .. ".png"
		local image_info = nil --: is(image_info, Optional(image_reader.ImageInfo))
		local function read_matching_thumbnail(folder_name)
			--: is(folder_name, String)
			--: returns(Optional(String))
			local bytes = files.read_file(root .. "/" .. folder_name .. "/" .. name)
			if not bytes then return nil end
			local texts = read_png_texts(bytes)
			if texts["Thumb::URI"] ~= file_uri or texts["Thumb::MTime"] ~= changed_at or (texts["Thumb::Size"] or file_size) ~= file_size then return nil end
			if texts.Software == options.name then
				local own_thumbnail = get_own_thumbnails()[folder_name .. "/" .. name]
				if not own_thumbnail or options.now_unix_seconds() - own_thumbnail.last_seen_unix_seconds >= SECONDS_PER_DAY then record_thumbnail(folder_name .. "/" .. name, { byte_count = #bytes, last_seen_unix_seconds = options.now_unix_seconds(), permanent_disk_id = own_thumbnail and own_thumbnail.permanent_disk_id or get_storage_permission(path) or "-", original_file_uri = file_uri }) end
			end
			local width_text, height_text, frame_count_text, alpha_text = (texts[IMAGE_INFO_KEYWORD] or ""):match("^(%d+) (%d+) (%d+) ([01])$")
			local width, height, frame_count = tonumber(width_text), tonumber(height_text), tonumber(frame_count_text)
			image_info = nil
			if width and height and frame_count and width > 0 and height > 0 and frame_count > 0 then image_info = { width = width, height = height, frame_count = frame_count, has_alpha = alpha_text == "1" } end
			return bytes
		end
		local bytes = nil --: is(bytes, Optional(String))
		for _, candidate in ipairs(THUMBNAIL_SIZES) do if candidate.side >= requested_side_px * MIN_SIZE_RATIO then bytes = bytes or read_matching_thumbnail(candidate.name) end end
		if not bytes and read_matching_thumbnail(failed_folder) then return callback({ bytes = nil, image_info = nil, has_failed = true, requested_side_px = thumbnail_side_px, store_preview = nil }) end
		if not get_storage_permission(path) then return callback({ bytes = bytes, image_info = image_info, has_failed = false, requested_side_px = thumbnail_side_px, store_preview = nil }) end
		local text_chunks = { create_text_chunk("Software", options.name), create_text_chunk("Thumb::URI", file_uri), create_text_chunk("Thumb::MTime", changed_at),
			create_text_chunk("Thumb::Size", file_size) }
		local function store_preview(image, source_image_info, stored_callback)
			--: is(image, Optional(pixel_images.PixelImage))
			--: is(source_image_info, Optional(image_reader.ImageInfo))
			--: is(stored_callback, Function({ Optional(String) }, {}))
			if not image then
				local pixels = options.memory.UInt32s(1)
				pixels:set(0, 0)
				local empty_image = { pixels = pixels, width = 1, height = 1 } --: is(empty_image, pixel_images.PixelImage)
				save_thumbnail(failed_folder, name, png_encoder.encode_image(empty_image, { chunks = text_chunks }), path)
				return stored_callback(nil)
			end
			if source_image_info then text_chunks[#text_chunks + 1] = create_text_chunk(IMAGE_INFO_KEYWORD, ("%d %d %d %d"):format(source_image_info.width, source_image_info.height, source_image_info.frame_count, source_image_info.has_alpha and 1 or 0)) end
			local png_bytes = ""
			local run_next_step = create_step_function(function(pause) png_bytes = png_encoder.encode_image(image, { pause = pause, chunks = text_chunks }) end)
			local function write_slice()
				local slice_end_ms = options.event_loop.now_ms() + MAX_SLICE_MS
				while not run_next_step() do
					if options.event_loop.now_ms() >= slice_end_ms then return options.event_loop.schedule(write_slice, 0) end
				end
				save_thumbnail(folder, name, png_bytes, path)
				stored_callback(png_bytes)
			end
			write_slice()
		end
		--: is(store_preview, preview_cache.StorePreview)
		-- Pass store_preview even if there are bytes, because these may be damaged.
		callback({ bytes = bytes, image_info = image_info, has_failed = false, requested_side_px = thumbnail_side_px, store_preview = store_preview })
	end

	-- Forgetting the previews of deleted files --------------------------------------------------------

	-- Deleted files and folders whose thumbnails aren't deleted yet.
	local deleted_paths_to_process = {} --: is(deleted_paths_to_process, List(String))
	local run_next_deletion_step = nil --: is(run_next_deletion_step, Optional(Function({}, { Boolean })))

	-- The time this takes grows with the number of paths plus the number of thumbnails, not with their product: thousands of each are
	-- common.
	local function delete_thumbnails_of_deleted_paths(pause)
		--: is(pause, Function({}, {}))
		--: returns()
		local thumbnail_folder_names = { failed_folder } --: is(thumbnail_folder_names, List(String))
		for _, thumbnail_size in ipairs(THUMBNAIL_SIZES) do thumbnail_folder_names[#thumbnail_folder_names + 1] = thumbnail_size.name end
		while #deleted_paths_to_process > 0 do
			local deleted_paths, deleted_file_uris = deleted_paths_to_process, {} --: is(deleted_file_uris, Set(String))
			deleted_paths_to_process = {}
			for _, path in ipairs(deleted_paths) do
				local deleted_file_uri = file_uri_from_path(path)
				deleted_file_uris[deleted_file_uri] = true
				local thumbnail_file_name = hash.hex_from_bytes(hash.md5(deleted_file_uri)) .. ".png"
				for _, thumbnail_folder_name in ipairs(thumbnail_folder_names) do
					local thumbnail_path = thumbnail_folder_name .. "/" .. thumbnail_file_name
					if files.status(root .. "/" .. thumbnail_path) then files.remove_file_or_link(root .. "/" .. thumbnail_path) end
					if get_own_thumbnails()[thumbnail_path] then record_thumbnail(thumbnail_path, nil) end
				end
				pause()
			end
			-- For a folder, the names of its files aren't known anymore, so they are looked for in the thumbnails that this program created.
			-- Others can be recorded during a pause, so these are listed first.
			local own_thumbnail_paths = {} --: is(own_thumbnail_paths, List(String))
			for thumbnail_path in pairs(get_own_thumbnails()) do own_thumbnail_paths[#own_thumbnail_paths + 1] = thumbnail_path end
			for _, thumbnail_path in ipairs(own_thumbnail_paths) do
				local own_thumbnail = get_own_thumbnails()[thumbnail_path]
				if own_thumbnail then
					local original_file_uri = own_thumbnail.original_file_uri
					if not original_file_uri then
						original_file_uri = read_thumbnail_file_texts(thumbnail_path)["Thumb::URI"] or ""
						own_thumbnail.original_file_uri = original_file_uri
					end
					for separator_position in original_file_uri:gmatch("()/") do
						if deleted_file_uris[original_file_uri:sub(1, separator_position - 1)] then
							files.remove_file_or_link(root .. "/" .. thumbnail_path)
							record_thumbnail(thumbnail_path, nil)
							break
						end
					end
					pause()
				end
			end
		end
	end
	local function run_deletion_slice()
		--: returns()
		local run_next_step = run_next_deletion_step
		if not run_next_step then return end
		local slice_end_ms = options.event_loop.now_ms() + MAX_SLICE_MS
		while not run_next_step() do
			if options.event_loop.now_ms() >= slice_end_ms then return options.event_loop.schedule(run_deletion_slice, 0) end
		end
		run_next_deletion_step = nil
	end
	local function forget_previews(deleted_paths)
		--: is(deleted_paths, List(String))
		--: returns()
		for _, path in ipairs(deleted_paths) do deleted_paths_to_process[#deleted_paths_to_process + 1] = path end
		if run_next_deletion_step then return end
		run_next_deletion_step = create_step_function(delete_thumbnails_of_deleted_paths)
		options.event_loop.schedule(run_deletion_slice, 0)
	end
	local function finish_forgetting_previews()
		--: returns()
		local run_next_step = run_next_deletion_step
		if not run_next_step then return end
		while not run_next_step() do end
		run_next_deletion_step = nil
		options.event_loop.schedule(run_deletion_slice, nil)
	end
	remove_thumbnails_of_impermanent_disks()
	return { find_preview = find_preview, forget_previews = forget_previews, finish_forgetting_previews = finish_forgetting_previews }
end

return M
