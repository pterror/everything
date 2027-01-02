-- Creates a files.file.File from content in memory.
-- on_content_replaced(content): Called with the new content when the file is replaced. nil: the file is read-only. With it, a
--   files.container_formats.ContainerFormat can change an archive that is only in memory.
local files = require("files.file")
local results = require("results")

local function create_memory_file(event_loop, content, on_content_replaced)
	--: is(event_loop, results.EventLoop); is(content, String); is(on_content_replaced, Optional(Function({ String }, {})))
	--: returns(files.File)
	local file = { size_bytes = #content, data_losses_on_change = {}, is_same_as = function(_) return false end, read = function(callback) return results.deliver_later(event_loop, callback, results.success(content)) end,
		read_part = function(range, callback) return results.deliver_later(event_loop, callback, results.success(content:sub(range.from_byte + 1, range.from_byte + range.byte_count))) end } --: is(file, files.File)
	file.is_same_as = function(other_file) return other_file == file end
	if on_content_replaced then
		file.replace = function(new_content, callback)
			on_content_replaced(new_content)
			return results.deliver_later(event_loop, callback, results.success(create_memory_file(event_loop, new_content, on_content_replaced)))
		end
	end
	return file
end

return create_memory_file
