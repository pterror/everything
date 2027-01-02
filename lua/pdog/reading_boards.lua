-- Reads boards for other devices (pdog.board_views).
--
--   reading_boards({ tools, readers, side }) -> a BoardViews. tools: of results. readers: boards.reader's, by format. side: of the device
local board_codec = require("boards.board_codec")
local boards = require("boards.board")
local board_views = require("pdog.board_views")
local carried = require("web.codec")
local json = require("web.json")
local opening_boards = require("pdog.opening_boards")
local readers = require("boards.reader")
local results = require("results")

--: Options = { tools = opening_boards.Tools, readers = Map(String, readers.BoardCodec), side = carried.Endpoint }

-- Each is read whole into memory.
local MOST, AGAIN_MS = 4, 1000

return function(o)
	--: is(o, Options)
	local count, kind, board_kind = 0, board_codec.Item(o.side), board_codec.Board(o.side)
	local own = { change = function(what, told)
		local reader = o.readers[what.format]
		if not reader or count >= MOST then
			local no = { discriminator = "not now", error_message = "Too many boards are being read.", retry_after_ms = AGAIN_MS } --: is(no, results.Result(board_views.Changed))
			local unknown = results.failed("Unsupported board format.") --: is(unknown, results.Result(board_views.Changed))
			return results.deliver_later(o.tools, told, reader and no or unknown)
		end
		count = count + 1
		local steps, stop, is_over = results.create_operation_sequence(), function() end, false --: is(stop, Function({}, {}))
		local function finish(result)
			--: is(result, results.Result(board_views.Changed))
			--: returns()
			if is_over then return end
			is_over, count = true, count - 1
			told(result)
		end
		steps.set_current_operation(what.file.read(function(content)
			if is_over then return end
			if content.discriminator ~= "done" then return finish(content) end
			stop = opening_boards.apply_edits(o.tools, reader, content.value, what.edits, function(new, unfit, why)
				if not new then return finish(results.failed(why or "Can't write this board.")) end
				local out = { content = new, unfit = unfit } --: is(out, board_views.Changed)
				finish(results.success(out))
			end)
		end))
		return { cancel = function()
			stop()
			steps.operation.cancel()
			finish({ discriminator = "stopped" })
		end }
	end, read = function(what, told)
		local reader = o.readers[what.format]
		if not reader then
			local unknown = results.failed("Unsupported board format.") --: is(unknown, results.Result(String))
			return results.deliver_later(o.tools, told, unknown)
		end
		if count >= MOST then
			local later = { discriminator = "not now", error_message = "Too many boards are being read.", retry_after_ms = AGAIN_MS } --: is(later, results.Result(String))
			return results.deliver_later(o.tools, told, later)
		end
		count = count + 1
		local stop, is_over = function() end, false --: is(stop, Function({}, {}))
		local function finish(result)
			--: is(result, results.Result(String))
			--: returns()
			if is_over then return end
			is_over, count = true, count - 1
			stop()
			told(result)
		end
		local function read(content)
			--: is(content, String)
			--: returns()
			local written, trouble = nil, nil --: is(written, Optional(String)); is(trouble, Optional(String))
			stop = opening_boards.sliced(o.tools, function(pause)
				local file, why = reader.read(content, pause)
				if not file then
					trouble = why
					return
				end
				local items = {} --: is(items, List(String))
				for i, one in ipairs(file.board.items) do
					items[i] = json.serialize_surrogateescape(kind.write(one, ""))
					pause()
				end
				-- The items are written above one by one, so that it can pause between them. In a string, the quotes of this key would be escaped.
				local board_without_items = json.serialize_surrogateescape(board_kind.write(boards.replace_board_items(file.board, {}), ""))
				local _, last_byte = board_without_items:find('"items":[', 1, true)
				if last_byte then written = board_without_items:sub(1, last_byte) .. table.concat(items, ",") .. board_without_items:sub(last_byte + 1) end
			end, function() if written then finish(results.success(written)) else finish(results.failed(trouble or "Can't read this board.")) end end)
		end
		local text = what.text
		if text then read(text) else
			local running = what.file.read(function(content)
				if is_over then return end
				if content.discriminator == "done" then read(content.value) else finish(content) end
			end)
			if not is_over and count > 0 then
				local before = stop
				stop = function()
					before()
					running.cancel()
				end
			end
		end
		return { cancel = function() finish({ discriminator = "stopped" }) end }
	end } --: is(own, board_views.BoardViews)
	return own
end
