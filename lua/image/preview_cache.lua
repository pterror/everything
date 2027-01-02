-- Creates previews of images, videos and other files through a persistent cache, so that they aren't created again after each start. The
-- storage depends on the system: image.thumbnails has the one that the file managers of Linux use.
local image_reader = require("image.image_reader")
local pixel_images = require("draw.pixel_image")
local results = require("results")
local video_source = require("video.media_source")

local M = {}

--: local Image = pixel_images.PixelImage
-- store_preview(image, image_info, callback): Stores the preview of the file in the state in which it was found. image: nil if no preview
-- can be created. Calls callback(bytes) with the stored file, even if it couldn't be written.
--: StorePreview = Function({ Optional(Image), Optional(image_reader.ImageInfo), Function({ Optional(String) }, {}) }, {})
-- bytes: The content of an image file, or nil if there is none. At least 3/4 of the requested size, unless the original is smaller. Any
-- program may have written it.
-- image_info: What was known about the original when the preview was created, or nil.
-- has_failed: It's known that no preview can be created.
-- requested_side_px: The side length that a new preview should have.
-- store_preview: nil where nothing may be stored, such as for files on a removable disk.
--: CachedPreview = { bytes = Optional(String), image_info = Optional(image_reader.ImageInfo), has_failed = Boolean, requested_side_px = Number, store_preview = Optional(StorePreview) }
--: is_data_type(CachedPreview)
-- find_preview(path, side, callback): Calls callback(cached_preview) for the file in its current state. side: The largest displayed side in
-- device pixels.
-- forget_previews(paths): Deletes the previews of files that were deleted for good, whichever program made them, and for folders among
-- them those of the files that were in them. It returns at once and does the work later, in short slices.
-- finish_forgetting_previews(): Does what is left of that work before it returns, for when the program ends.
local PreviewCache = {} --: is_interface(PreviewCache)
function PreviewCache.find_preview(file_path, max_displayed_side_px, on_preview_found)
	--: is(file_path, String)
	--: is(max_displayed_side_px, Number)
	--: is(on_preview_found, Function({ CachedPreview }, {}))
	--: returns()
end
function PreviewCache.forget_previews(deleted_paths)
	--: is(deleted_paths, List(String))
	--: returns()
end
function PreviewCache.finish_forgetting_previews()
	--: returns()
end
-- image_info: Describes the original, not the preview.
--: CreatedPreview = { preview_image = Optional(Image), preview_text = Optional(String), image_info = Optional(image_reader.ImageInfo) }
-- create_preview(first_bytes, read_content, side, callback): Calls callback(file_preview), or callback(nil) if it can't create one.
--: CreatePreview = Function({ String, Function({ results.ResultCallback(String) }, {}), Number, Function({ Optional(CreatedPreview) }, {}) }, {})

--: ReadImage = Function({ video_source.MediaSource, image_reader.ImageReadOptions, image_reader.ImageReadCallback }, { image_reader.Request })

-- How many bytes create_preview gets as first_bytes.
local FIRST_BYTES = 4096

-- wrap_with_cache(preview_cache, path, create_preview): Returns a CreatePreview that uses the cached preview if there is one, and stores
-- new ones. create_preview also decodes the cached files, so that untrusted bytes are only decoded in one place.
function M.wrap_with_cache(preview_cache, path, create_preview)
	--: is(preview_cache, PreviewCache)
	--: is(path, String)
	--: is(create_preview, CreatePreview)
	--: returns(CreatePreview)
	local function create_cached_preview(first_bytes, read_content, side_px, callback)
		--: is(first_bytes, String)
		--: is(read_content, Function({ results.ResultCallback(String) }, {}))
		--: is(side_px, Number)
		--: is(callback, Function({ Optional(CreatedPreview) }, {}))
		local function create_preview_from_cached(bytes, preview_callback)
			--: is(bytes, String)
			--: is(preview_callback, Function({ Optional(CreatedPreview) }, {}))
			--: returns()
			local content = results.success(bytes) --: is(content, results.Result(String))
			create_preview(bytes:sub(1, FIRST_BYTES), function(content_callback) content_callback(content) end, side_px, preview_callback)
		end
		preview_cache.find_preview(path, side_px, function(cached_preview)
			local store_preview = cached_preview.store_preview
			local function create_and_store_preview()
				if not store_preview then return create_preview(first_bytes, read_content, side_px, callback) end
				-- Only store a failure if the content was read. Otherwise the file has another type, or may be readable later.
				local has_read_content = false
				create_preview(first_bytes, function(content_callback)
					read_content(function(content_result)
						has_read_content = content_result.discriminator == "done"
						content_callback(content_result)
					end)
				end, cached_preview.requested_side_px, function(file_preview)
					local preview_image = file_preview and file_preview.preview_image
					if not file_preview and has_read_content then return store_preview(nil, nil, function() callback(nil) end) end
					if not preview_image then return callback(file_preview) end
					-- The image wasn't reduced, so creating the preview again is as fast as reading a stored one.
					if preview_image.width < cached_preview.requested_side_px and preview_image.height < cached_preview.requested_side_px then
						if preview_image.width <= side_px and preview_image.height <= side_px then return callback(file_preview) end
						return create_preview(first_bytes, read_content, side_px, callback)
					end
					store_preview(preview_image, file_preview and file_preview.image_info, function(bytes)
						if not bytes then return create_preview(first_bytes, read_content, side_px, callback) end
						create_preview_from_cached(bytes, callback)
					end)
				end)
			end
			local bytes = cached_preview.bytes
			if cached_preview.has_failed then return callback(nil) end
			if not bytes then return create_and_store_preview() end
			create_preview_from_cached(bytes, function(file_preview)
				-- The cached file is damaged, or create_preview doesn't produce images for this type.
				if file_preview and file_preview.preview_image then callback(file_preview) else create_and_store_preview() end
			end)
		end)
	end
	--: is(create_cached_preview, CreatePreview)
	return create_cached_preview
end

-- REQUESTED_SIDE_PX: The size in lists, so that previews stored for them are found.
-- MAX_PREVIEW_SIDE_PX: More than any stored preview has.
local REQUESTED_SIDE_PX, MAX_PREVIEW_SIDE_PX = 320, 1024

-- read_cached_preview(preview_cache, path, read_image, callback): Calls callback(image, image_info) with the cached preview, or
-- callback(nil, nil). Doesn't create one. For the placeholder of image.large_image.
function M.read_cached_preview(preview_cache, path, read_image, callback)
	--: is(preview_cache, PreviewCache)
	--: is(path, String)
	--: is(read_image, ReadImage)
	--: is(callback, Function({ Optional(Image), Optional(image_reader.ImageInfo) }, {}))
	--: returns()
	preview_cache.find_preview(path, REQUESTED_SIDE_PX, function(cached_preview)
		local bytes = cached_preview.bytes
		if not bytes then return callback(nil, nil) end
		read_image({ bytes = bytes }, { max_output_size = { width = MAX_PREVIEW_SIDE_PX, height = MAX_PREVIEW_SIDE_PX } }, function(image) callback(image, image and cached_preview.image_info) end)
	end)
end

M.PreviewCache = PreviewCache

return M
