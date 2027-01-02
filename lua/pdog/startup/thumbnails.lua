-- Where the thumbnails of images and videos are kept between two starts, for pdog.thumbnails.
--
--   thumbnails(open_preview_cache, memory_allocator, app_settings, log_message, get_path_from_address, viewers) -> a smalls.Kept, or nil if there is no place for them
--     get_path_from_address(at): the path of a file on this computer, or nil: nothing is kept of others. viewers: the one with the id "picture" reads what was kept
--: local abilities = require("computer.platform_interface")
local looks = require("image.preview_cache")
local memories = require("bind.memory")
local pixel_images = require("draw.pixel_image")
local results = require("results")
local settings = require("pdog.settings")
local smalls = require("pdog.thumbnails")
local way = require("pdog.viewer")

-- What image.preview_cache keeps are PNG files.
local PNG = "\137PNG\r\n\26\n"

return function(open_preview_cache, memory_allocator, app_settings, log_message, get_path_from_address, viewers)
	--: is(open_preview_cache, Function({ abilities.PreviewStoreOptions }, { Optional(looks.PreviewCache), Optional(String) })); is(memory_allocator, memories.Memory); is(app_settings, settings.Settings)
	--: is(log_message, Function({ String }, {})); is(get_path_from_address, Function({ String }, { Optional(String) })); is(viewers, List(way.Viewer))
	local function most_bytes() return app_settings.now().max_thumbnails_megabytes.value * 1000000 end
	local found, why = open_preview_cache({ permanent_drives = nil, get_max_size_bytes = most_bytes })
	if not found then
		log_message("Thumbnails can't be kept: " .. (why or "unknown error"))
		return nil
	end
	local kept, of_picture = found, nil --: is(of_picture, Optional(way.Viewer))
	for _, one in ipairs(viewers) do if one.id == "picture" then of_picture = one end end
	local function image_of(small)
		--: is(small, way.Thumbnail)
		--: returns(Optional(pixel_images.PixelImage))
		local picture = small.picture
		if not picture then return nil end
		local px, count = picture.pixels, picture.width * picture.height
		local own = memory_allocator.UInt32s(count)
		for i = 0, count - 1 do own:set(i, px:get(i)) end
		return { pixels = own, width = picture.width, height = picture.height }
	end
	local function around(at, small)
		--: is(at, String); is(small, Function({ String, Function({ results.ResultCallback(String) }, {}), Number, Function({ Optional(way.Thumbnail) }, {}), way.ThumbnailRequest }, {}))
		--: returns(Function({ String, Function({ results.ResultCallback(String) }, {}), Number, Function({ Optional(way.Thumbnail) }, {}), way.ThumbnailRequest }, {}))
		local path = most_bytes() > 0 and get_path_from_address(at) or nil
		if not path then return small end
		return function(begins, read, side, told, of)
			local last = nil --: is(last, Optional(way.Thumbnail))
			looks.wrap_with_cache(kept, path, function(first, read_it, wanted, hear)
				-- What was kept is a picture, whatever the file is.
				local make = first:sub(1, #PNG) == PNG and of_picture and of_picture.create_thumbnail or small
				make(first, read_it, wanted, function(new)
					last = new
					hear(new and { preview_image = image_of(new), preview_text = new.text, image_info = nil })
				end, of)
			end)(begins, read, side, function(look) told(look and last) end)
		end
	end
	local made = { around = around, forget = function(paths)
		--: is(paths, List(String))
		kept.forget_previews(paths)
	end, finish_forgetting_thumbnails = function() kept.finish_forgetting_previews() end } --: is(made, smalls.Kept)
	return made
end
