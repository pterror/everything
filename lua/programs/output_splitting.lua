-- Splits what a program writes, which arrives in pieces of any size, into its messages.
local M = {}

-- Returns a function that takes the next piece of the output, and calls handle_message with each message that is then complete. The
-- delimiter, a single character, ends a message and isn't part of it.
function M.create_program_output_splitter(delimiter, handle_message)
	--: is(delimiter, String); is(handle_message, Function({ String }, {}))
	--: returns(Function({ String }, {}))
	local message_parts = {} --: is(message_parts, List(String))
	return function(bytes)
		--: is(bytes, String)
		--: returns()
		local start_position = 1
		while true do
			local end_position = bytes:find(delimiter, start_position, true)
			if not end_position then break end
			message_parts[#message_parts + 1] = bytes:sub(start_position, end_position - 1)
			local message_text = table.concat(message_parts)
			message_parts, start_position = {}, end_position + 1
			handle_message(message_text)
		end
		message_parts[#message_parts + 1] = bytes:sub(start_position)
	end
end

return M
