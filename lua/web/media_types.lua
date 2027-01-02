-- Media types by file name extension.
local M = {}

-- media_types_text: The content of data/net/media-types.txt. Returns a function that returns the media type for a file name, or nil if the
-- name doesn't tell it.
function M.create_media_type_finder(media_types_text)
	--: is(media_types_text, String)
	--: returns(Function({ String }, { Optional(String) }))
	local media_types_by_extension = {} --: is(media_types_by_extension, Map(String, String))
	for line in media_types_text:gmatch("[^\n]+") do
		local media_type, extensions = line:match("^([^#\t][^\t]*)\t(.*)$")
		if media_type and extensions then for extension in extensions:gmatch("%S+") do media_types_by_extension[extension] = media_type end end
	end
	return function(file_name)
		local extension = file_name:match("%.([^.]+)$")
		return extension and media_types_by_extension[extension:lower()] or nil
	end
end

return M
