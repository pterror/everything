-- Reads places all over a file that is never loaded whole, for a parser that is written as if the bytes were there: it stands still while a
-- part is fetched (create_step_function). For formats whose headers point anywhere in the file, such as PE and ELF.
--
--   window.run(size, need, body, fail): runs body(view). An error in it, also one of the view, ends it with fail(why). The body tells its own result
--     need(at, count, give): give(the bytes from `at`, counted from 0; fewer or "" if they can't be read). It may give at once
--   View: places are counted from 0. Everything is an error if it isn't in the file ("the file is truncated"), so a body needs no checks of its own
--     for that; what it has to limit is how often it asks
--     part(at, count) -> so many bytes. number(at, bytes, is_big) -> a whole number of 1 to 8 bytes without a sign; above 2^53 it's rounded
--     text(at, most) -> the bytes up to a zero byte, at most `most`, also if the file ends before one
--
-- A file from a stranger: at most MOST bytes are fetched for one file, in blocks of BLOCK, and one part has at most MOST_PART.
local tensors = require("model_weights.tensor")

local files = require("files.file")
local results = require("results")
local M = {}

--: View = {
--:   size = Number,
--:   part = Function({ Number, Number }, { String }),
--:   number = Function({ Number, Number, Boolean }, { Number }),
--:   text = Function({ Number, Number }, { String }),
--: }

-- Bytes.
local BLOCK, MOST, MOST_PART = 2 ^ 16, 2 ^ 25, 2 ^ 22
M.CUT = "the file is truncated"
local LARGE = ("its headers are spread over more than %d MiB"):format(MOST / 2 ^ 20)

local floor = math.floor

-- Returns a function that reads a part of the file and calls give with its bytes, as one step of the operation sequence. Nothing is read
-- once is_reading_over() is true. A read that doesn't succeed is passed to handle_read_failure.
function M.create_file_part_request_function(file, operation_sequence, is_reading_over, handle_read_failure)
	--: is(file, files.File); is(operation_sequence, results.OperationSequence); is(is_reading_over, Function({}, { Boolean })); is(handle_read_failure, Function({ results.ErrorResult }, {}))
	--: returns(tensors.ByteRangeReader)
	return function(at, count, give)
		if is_reading_over() then return end
		operation_sequence.set_current_operation(file.read_part({ from_byte = at, byte_count = count }, function(read_result)
			if read_result.discriminator == "done" then return give(read_result.value) end
			handle_read_failure(read_result)
		end))
	end
end

function M.run(size, need, body, fail)
	--: is(size, Number); is(need, tensors.ByteRangeReader); is(body, Function({ View }, {})); is(fail, Function({ String }, {}))
	--: returns()
	local blocks, fetched, is_over = {}, 0, false --: is(blocks, Map(Number, String))
	local go_on = nil --: is(go_on, Optional(Function({}, { Boolean })))
	local function step()
		--: returns()
		local own = go_on
		if is_over or not own then return end
		local worked, why = pcall(function() own() end)
		if not worked and not is_over then
			is_over = true
			fail(why)
		end
	end
	go_on = create_step_function(function(pause)
		local function block(i)
			--: is(i, Number)
			--: returns(String)
			local known = blocks[i]
			if known then return known end
			local wanted = math.min(BLOCK, size - i * BLOCK)
			if fetched + wanted > MOST then error(LARGE, 0) end
			fetched = fetched + wanted
			local got, is_paused = nil, false --: is(got, Optional(String))
			need(i * BLOCK, wanted, function(bytes)
				got = bytes
				if is_paused then step() end
			end)
			if got == nil then
				is_paused = true
				pause()
			end
			local own = got or ""
			if #own < wanted then error(M.CUT, 0) end
			blocks[i] = own
			return own
		end
		local function part(at, count)
			--: is(at, Number); is(count, Number)
			--: returns(String)
			if at < 0 or count < 0 or at ~= floor(at) or count ~= floor(count) or at + count > size then error(M.CUT, 0) end
			if count > MOST_PART then error(LARGE, 0) end
			if count == 0 then return "" end
			local first, last = floor(at / BLOCK), floor((at + count - 1) / BLOCK)
			if first == last then return block(first):sub(at - first * BLOCK + 1, at - first * BLOCK + count) end
			local out = {} --: is(out, List(String))
			for i = first, last do out[#out + 1] = block(i) end
			return table.concat(out):sub(at - first * BLOCK + 1, at - first * BLOCK + count)
		end
		local function number(at, bytes, is_big)
			--: is(at, Number); is(bytes, Number); is(is_big, Boolean)
			--: returns(Number)
			local s, n = part(at, bytes), 0
			for i = 1, bytes do n = n * 256 + (s:byte(is_big and i or bytes + 1 - i) or 0) end
			return n
		end
		local function text(at, most)
			--: is(at, Number); is(most, Number)
			--: returns(String)
			local s = part(at, math.max(0, math.min(most, size - at)))
			return s:match("^[^%z]*") or ""
		end
		local view = { size = size, part = part, number = number, text = text } --: is(view, View)
		body(view)
	end)
	step()
end

return M
