-- Writes the cover art that is inside a media file (video.video_reader's cover image) into a PNG file of its own, for the desktop, which is given its address over
-- MPRIS ("mpris:artUrl", pdog.mpris_service). A picture beside the media file, such as a folder's cover.jpg, isn't looked for.
--
-- The files are in a directory that only this pdog writes to, inside one that all running pdogs share, and it holds an exclusive lock on its directory as long as
-- it runs. So no such file outlives it for longer than until the next pdog starts, and that one removes none that a running pdog uses: delete_cover_art_directory
-- removes the files when pdog quits, and a directory that nothing has locked, left by a pdog that ended without that, is removed by the next one that starts.
--
--   create_mpris_cover_art_files(open_video, encode_png, create_private_directories, list_directory, write_private_file, remove_file_or_link,
--       remove_empty_directory, lock_directory_exclusively, shared_cover_art_directory_path, own_cover_art_directory_name) -> provide_cover_art_file, delete_cover_art_directory
--     open_video: linux.system's open_film. encode_png: image.encoded_image_cache's encode_as_png. write_private_file(path, bytes) -> whether the file was
--     created, with these bytes, for this user only to read. lock_directory_exclusively: computer.platform_interface's. The other functions on files are
--     files.file_system's. own_cover_art_directory_name: the start of this pdog's directory's name
--     provide_cover_art_file(media_file_path, announce_cover_art_file): calls announce_cover_art_file(image_file_path, remove_cover_art_file) later, if the media
--       file has cover art that could be read and written
--     delete_cover_art_directory(): removes this pdog's files, and nothing is written after it
local video_readers = require("video.video_reader")
local media_source = require("video.media_source")
local pixel_images = require("draw.pixel_image")
local results = require("results")
local path = require("path")

-- A desktop shows it small, and a larger one takes longer to encode.
local MAX_COVER_ART_SIDE_PIXELS = 512

local floor, max, min = math.floor, math.max, math.min

return function(open_video, encode_png, create_private_directories, list_directory, write_private_file, remove_file_or_link, remove_empty_directory, lock_directory_exclusively, shared_cover_art_directory_path, own_cover_art_directory_name)
	--: is(open_video, Function({ media_source.MediaSource, video_readers.VideoOpenedCallback }, {})); is(encode_png, Function({ pixel_images.PixelImage, results.ResultCallback(String) }, { results.Operation }))
	--: is(create_private_directories, Function({ String }, { Optional(Boolean), Optional(String) })); is(list_directory, Function({ String }, { Optional(List(path.DirectoryEntry)), Optional(String) }))
	--: is(write_private_file, Function({ String, String }, { Boolean })); is(remove_file_or_link, Function({ String }, { Optional(Boolean), Optional(String) }))
	--: is(remove_empty_directory, Function({ String }, { Optional(Boolean), Optional(String) })); is(lock_directory_exclusively, Function({ String }, { Optional(Function({}, {})) }))
	--: is(shared_cover_art_directory_path, String); is(own_cover_art_directory_name, String)
	--: returns(Function({ String, Function({ String, Function({}, {}) }, {}) }, {}), Function({}, {}))
	local own_cover_art_directory_path, unlock_own_cover_art_directory = nil, nil --: is(own_cover_art_directory_path, Optional(String)); is(unlock_own_cover_art_directory, Optional(Function({}, {})))
	local cover_art_file_count, is_cover_art_deleted = 0, false

	local function remove_locked_cover_art_directory(directory_path, unlock_directory)
		--: is(directory_path, String); is(unlock_directory, Function({}, {}))
		--: returns()
		for _, entry in ipairs(list_directory(directory_path) or {}) do remove_file_or_link(directory_path .. "/" .. entry.name) end
		remove_empty_directory(directory_path)
		unlock_directory()
	end

	local function find_or_create_own_cover_art_directory()
		--: returns(Optional(String))
		local existing = own_cover_art_directory_path
		if existing then return existing end
		-- The name may be taken, or a pdog that is starting may take the new directory for an abandoned one before it is locked.
		for attempt = 1, 3 do
			local directory_path = ("%s/%s-%d"):format(shared_cover_art_directory_path, own_cover_art_directory_name, attempt)
			local unlock_directory = create_private_directories(directory_path) and lock_directory_exclusively(directory_path) or nil
			if unlock_directory then
				own_cover_art_directory_path, unlock_own_cover_art_directory = directory_path, unlock_directory
				return directory_path
			end
		end
		return nil
	end

	for _, entry in ipairs(list_directory(shared_cover_art_directory_path) or {}) do
		local directory_path = shared_cover_art_directory_path .. "/" .. entry.name
		local unlock_directory = entry.file_type == "dir" and lock_directory_exclusively(directory_path) or nil
		if unlock_directory then remove_locked_cover_art_directory(directory_path, unlock_directory) end
	end

	local function write_cover_art_file(cover_image_bytes, announce_cover_art_file)
		--: is(cover_image_bytes, String); is(announce_cover_art_file, Function({ String, Function({}, {}) }, {}))
		--: returns()
		local directory_path = find_or_create_own_cover_art_directory()
		if not directory_path then return end
		-- A name of its own for each, as desktops keep pictures by their address.
		cover_art_file_count = cover_art_file_count + 1
		local image_file_path = ("%s/%d.png"):format(directory_path, cover_art_file_count)
		if write_private_file(image_file_path, cover_image_bytes) then announce_cover_art_file(image_file_path, function() remove_file_or_link(image_file_path) end) end
	end

	local function provide_cover_art_file(media_file_path, announce_cover_art_file)
		--: is(media_file_path, String); is(announce_cover_art_file, Function({ String, Function({}, {}) }, {}))
		--: returns()
		open_video({ path = media_file_path, bytes = nil }, function(opened_media_file)
			if not opened_media_file then return end
			local cover_image_size = opened_media_file.cover_image_size
			if not cover_image_size then return opened_media_file:close() end
			local cover_image_scale = min(1, MAX_COVER_ART_SIDE_PIXELS / max(cover_image_size.width, cover_image_size.height))
			local scaled_cover_image_size = { width = max(1, floor(cover_image_size.width * cover_image_scale + 0.5)), height = max(1, floor(cover_image_size.height * cover_image_scale + 0.5)) } --: is(scaled_cover_image_size, video_readers.FrameSize)
			opened_media_file:read_cover_image(scaled_cover_image_size, function(cover_image)
				opened_media_file:close()
				if not cover_image then return end
				encode_png(cover_image, function(encoded)
					-- pdog may have quit meanwhile.
					if encoded.discriminator ~= "done" or is_cover_art_deleted then return end
					write_cover_art_file(encoded.value, announce_cover_art_file)
				end)
			end)
		end)
	end

	local function delete_cover_art_directory()
		--: returns()
		is_cover_art_deleted = true
		local directory_path, unlock_directory = own_cover_art_directory_path, unlock_own_cover_art_directory
		own_cover_art_directory_path, unlock_own_cover_art_directory = nil, nil
		if directory_path and unlock_directory then remove_locked_cover_art_directory(directory_path, unlock_directory) end
	end

	return provide_cover_art_file, delete_cover_art_directory
end
