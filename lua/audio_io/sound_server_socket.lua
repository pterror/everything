-- What the connections of both sound servers do with their socket: send queued blocks, and end.
local libc = require("c.libc")
local memories = require("bind.memory")
local socket_event_loops = require("linux.socket_event_loop")

local M = {}

-- queue_block_for_sound_server(block): send_queued_blocks_to_sound_server() sends it, after those that were queued before.
-- watch_sound_server_input(receive): calls receive() when the socket has something. An error that it raises, for what the server sends,
-- ends the connection.
-- disconnect_from_sound_server(reason): ends the connection and calls on_disconnected. close_sound_server_socket() ends it without that.
--: SoundServerSocket = {
--:   queue_block_for_sound_server = Function({ memories.View }, {}),
--:   send_queued_blocks_to_sound_server = Function({}, {}),
--:   watch_sound_server_input = Function({ Function({}, {}) }, {}),
--:   disconnect_from_sound_server = Function({ String }, {}),
--:   close_sound_server_socket = Function({}, {}),
--:   is_sound_server_connection_ended = Function({}, { Boolean }),
--: }
--: is_data_type(SoundServerSocket)

-- socket: connected to the server. watch: as in linux.socket_event_loop. on_disconnected(reason): not called after
-- close_sound_server_socket().
function M.create_sound_server_socket(socket, watch, on_disconnected)
	--: is(socket, socket_event_loops.Socket)
	--: is(watch, Function({ libc.Descriptor, Optional(Function({}, {})), Optional(String) }, {}))
	--: is(on_disconnected, Function({ String }, {}))
	--: returns(SoundServerSocket)
	local unsent_blocks = {} --: is(unsent_blocks, Map(Number, memories.View))
	-- unsent_blocks: from first_unsent_index to last_unsent_index.
	local first_unsent_index, last_unsent_index, is_waiting_to_send, is_ended = 1, 0, false, false
	local on_ready = function() end --: is(on_ready, Function({}, {}))

	local function disconnect(reason)
		--: is(reason, String)
		--: returns()
		if is_ended then return end
		is_ended = true
		socket:close()
		on_disconnected(reason)
	end

	-- Sends as much as the socket accepts, and the rest when it accepts more.
	local function send_queued_blocks()
		--: returns()
		local descriptor = socket.fd
		while not is_ended do
			local block = unsent_blocks[first_unsent_index]
			if not block then break end
			local block_bytes = block:size()
			local sent_bytes, error_message = socket:send_without_waiting(block)
			if not sent_bytes then return disconnect(error_message or "sending failed") end
			if sent_bytes < block_bytes then
				unsent_blocks[first_unsent_index] = block:view(sent_bytes, block_bytes - sent_bytes)
				if not is_waiting_to_send and descriptor then watch(descriptor, on_ready, "both") end
				is_waiting_to_send = true
				return
			end
			unsent_blocks[first_unsent_index] = nil
			first_unsent_index = first_unsent_index + 1
		end
		if is_waiting_to_send and not is_ended and descriptor then watch(descriptor, on_ready) end
		is_waiting_to_send = false
	end

	return { queue_block_for_sound_server = function(block)
		last_unsent_index = last_unsent_index + 1
		unsent_blocks[last_unsent_index] = block
	end, send_queued_blocks_to_sound_server = send_queued_blocks, watch_sound_server_input = function(receive)
		on_ready = function()
			local succeeded, error_message = pcall(receive)
			if not succeeded then disconnect("the sound server sends nonsense: " .. error_message) end
			send_queued_blocks()
		end
		local descriptor = socket.fd
		if descriptor then watch(descriptor, on_ready) end
	end, disconnect_from_sound_server = disconnect, close_sound_server_socket = function()
		if is_ended then return end
		is_ended = true
		socket:close()
	end, is_sound_server_connection_ended = function() return is_ended end }
end

return M
