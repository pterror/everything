-- The archives in which games made with Ren'Py keep their files (*.rpa), for files.archive, which presents them as folders. They can only be read. Only the code of Ren'Py describes the format
-- (renpy/loader.py): a line with the offset of the index, the contents, and the index, which is a compressed pickle.
--
-- A changed file doesn't have to go into the archive: the game uses the file with the same path in its folder "game" instead.
--
-- Version 1, from before 2009, isn't supported: its index is in another file (*.rpi).
local bit = require("bit")
local files = require("files.file")
local pickled_objects = require("game_engine_files.pickled_objects")
local python_pickle = require("game_engine_files.python_pickle")
local results = require("results")
local utf8 = require("unicode.utf8")

--: local archives = require("files.archive")

-- A piece of a file's content: these bytes, or a range of the archive if they are nil.
--: RenpyArchivePiece = { archived_piece_bytes = Optional(String), archived_piece_start_byte = Number, archived_piece_byte_count = Number }
--: RenpyArchiveContent = { archived_pieces = List(RenpyArchivePiece), archived_content_error = Optional(String) }
-- pickled_bytes: nil if the value isn't bytes.
--: ReadPickledBytes = { pickled_bytes = Optional(String) }
-- index_mask: Each offset and size in the index was combined with it by XOR.
--: RenpyArchiveHeader = { index_start_byte = Number, index_mask = Number }

-- Limits for damaged and malicious archives. An archive with 100,000 files has an index of a few megabytes.
local MAX_INDEX_BYTES = 2 ^ 26
-- Ren'Py itself writes one range. Lists in a pickle can be shared, so that a long one for each file would take too much memory.
local MAX_RANGES_PER_FILE = 16
local MAX_ARCHIVED_FILES = 2 ^ 20
local HEADER_BYTES = 40

local function parse_header(header)
	--: is(header, String)
	--: returns(Optional(RenpyArchiveHeader))
	local offset_digits, mask_digits = header:match("^RPA%-3%.0 (%x+) (%x+)")
	if not offset_digits then offset_digits, mask_digits = header:match("^RPA%-2%.0 (%x+)%s"), "0" end
	local index_start_byte, index_mask = tonumber(offset_digits or "", 16), tonumber(mask_digits or "", 16)
	if not index_start_byte or not index_mask or index_start_byte >= 2 ^ 53 or index_mask >= 2 ^ 32 then return nil end
	return { index_start_byte = index_start_byte, index_mask = index_mask }
end

-- The bytes of a text in which each character is a byte.
local function bytes_from_latin_1_text(text)
	--: is(text, String)
	--: returns(Optional(String))
	local parts = {} --: is(parts, List(String))
	for index, code_point in ipairs((utf8.decode_lossy(text))) do
		if code_point > 255 then return nil end
		parts[index] = string.char(code_point)
	end
	return table.concat(parts)
end

-- Returns the bytes of this value, which Python 3 writes in protocol 2 as the call of a function with a text, or nil if it has no bytes.
local function find_pickled_bytes(pickle, value)
	--: is(pickle, python_pickle.ParsedPickle); is(value, Number)
	--: returns(Optional(String))
	local category = pickle.get_category(value)
	if category == "bytes" then return pickle.get_bytes(value) end
	if category == "text" then return bytes_from_latin_1_text(pickle.get_bytes(value)) end
	local class_name = category == "object" and pickle.find_class_name(value)
	local arguments = class_name and pickled_objects.find_value_by_role(pickle, value, "arguments")
	if not arguments or pickle.count_uses(arguments) > 2 then return nil end
	local encoded_text = pickled_objects.list_pickled_elements(pickle, arguments)[1]
	if not encoded_text and (class_name == "__builtin__.bytes" or class_name == "builtins.bytes") then return "" end
	if class_name ~= "_codecs.encode" or not encoded_text or pickle.get_category(encoded_text) ~= "text" then return nil end
	return bytes_from_latin_1_text(pickle.get_bytes(encoded_text))
end

return function(dependencies)
	--: is(dependencies, pickled_objects.PickledFileFormatDependencies)
	--: returns(archives.ArchiveCodec)
	local event_loop = dependencies.game_file_event_loop
	local content_by_item = weak_map() --: is(content_by_item, Map(archives.ArchiveItem, RenpyArchiveContent))

	-- ranges: The value of a file in the index. bytes_by_value: The values that were read already, as many files can share a large one.
	local function read_archived_content(pickle, header, ranges, archive_size_bytes, bytes_by_value)
		--: is(pickle, python_pickle.ParsedPickle); is(header, RenpyArchiveHeader); is(ranges, Number); is(archive_size_bytes, Optional(Number)); is(bytes_by_value, Map(Number, ReadPickledBytes))
		--: returns(RenpyArchiveContent, Number)
		local pieces, size_bytes = {}, 0 --: is(pieces, List(RenpyArchivePiece))
		local function fail(error_message)
			--: is(error_message, String)
			--: returns(RenpyArchiveContent, Number)
			return { archived_pieces = {}, archived_content_error = error_message }, 0
		end
		local function read_number(value)
			--: is(value, Optional(Number))
			--: returns(Optional(Number))
			local digits = value and pickle.get_category(value) == "integer" and pickle.find_decimal_digits(value)
			local number = digits and #digits <= 16 and tonumber(digits)
			if not number or number < 0 or number >= 2 ^ 53 then return nil end
			local low_bits = number % 2 ^ 32
			return number - low_bits + bit.bxor(low_bits, header.index_mask) % 2 ^ 32
		end
		if pickle.count_uses(ranges) > MAX_RANGES_PER_FILE then return fail("the archive has too many parts for it") end
		for _, range in ipairs(pickled_objects.list_pickled_elements(pickle, ranges)) do
			if pickle.count_uses(range) > 3 then return fail("the archive has no position for it") end
			local parts = pickled_objects.list_pickled_elements(pickle, range)
			local start_byte, byte_count, beginning = read_number(parts[1]), read_number(parts[2]), parts[3]
			if not start_byte or not byte_count then return fail("the archive has no position for it") end
			if archive_size_bytes and start_byte + byte_count > archive_size_bytes then return fail("it's truncated") end
			-- The first bytes can be in the index.
			if beginning and pickle.get_category(beginning) ~= "none" then
				local read_bytes = bytes_by_value[beginning] or { pickled_bytes = find_pickled_bytes(pickle, beginning) } --: is(read_bytes, ReadPickledBytes)
				bytes_by_value[beginning] = read_bytes
				local beginning_bytes = read_bytes.pickled_bytes
				if not beginning_bytes then return fail("its first bytes can't be read") end
				pieces[#pieces + 1] = { archived_piece_bytes = beginning_bytes, archived_piece_start_byte = 0, archived_piece_byte_count = #beginning_bytes }
				size_bytes = size_bytes + #beginning_bytes
			end
			pieces[#pieces + 1] = { archived_piece_bytes = nil, archived_piece_start_byte = start_byte, archived_piece_byte_count = byte_count }
			size_bytes = size_bytes + byte_count
		end
		if #pieces == 0 then return fail("the archive has no position for it") end
		return { archived_pieces = pieces, archived_content_error = nil }, size_bytes
	end

	local function list_items(operation_sequence, file, fail, continuation)
		--: is(operation_sequence, results.OperationSequence); is(file, files.File); is(fail, Function({ results.ErrorResult }, {})); is(continuation, Function({ archives.ArchiveListing }, {}))
		--: returns()
		operation_sequence.set_current_operation(file.read_part({ from_byte = 0, byte_count = HEADER_BYTES }, function(header_result)
			if header_result.discriminator ~= "done" then return fail(header_result) end
			local header = parse_header(header_result.value)
			if not header then return fail(results.failed("it isn't a Ren'Py archive of version 2 or 3")) end
			-- Games may append something, so only the decompressed size has to fit.
			operation_sequence.set_current_operation(file.read_part({ from_byte = header.index_start_byte, byte_count = MAX_INDEX_BYTES }, function(index_result)
				if index_result.discriminator ~= "done" then return fail(index_result) end
				local compressed_index, listing = index_result.value, { items = {}, problems = {}, data_losses_on_archive_change = {} } --: is(listing, archives.ArchiveListing)
				operation_sequence.set_current_operation(dependencies.run_computation_in_slices(function(pause)
					local pickle, error_message = dependencies.parse_pickle(dependencies.zlib_data_codec.decompress_zlib_data(compressed_index, MAX_INDEX_BYTES, pause, true), pause)
					if not pickle then error("the archive is damaged: " .. (error_message or "its index can't be read"), 0) end
					local index = pickle.root_use.pickle_value
					if pickle.get_category(index) ~= "dictionary" then error("the archive is damaged: its index isn't a dictionary", 0) end
					local path, use_count, bytes_by_value = nil, 0, {} --: is(path, Optional(String)); is(bytes_by_value, Map(Number, ReadPickledBytes))
					pickled_objects.for_each_pickle_use(pickle, index, function(use)
						use_count = use_count + 1
						if use_count % 1024 == 0 then pause() end
						local archived_path = path
						if use.pickle_use_role == "dictionary key" then
							path = pickled_objects.is_pickled_text(pickle, use.pickle_value) and pickle.get_bytes(use.pickle_value) or nil
							if not path then listing.problems[#listing.problems + 1] = "a file without a name can't be read" end
						elseif archived_path then
							if #listing.items >= MAX_ARCHIVED_FILES then error("the archive has too many files", 0) end
							local content, size_bytes = read_archived_content(pickle, header, use.pickle_value, file.size_bytes, bytes_by_value)
							local item = { path = archived_path, discriminator = "file", size_bytes = size_bytes, changed_at_unix_seconds = nil, is_program = nil, link_target = nil, file_id = nil } --: is(item, archives.ArchiveItem)
							content_by_item[item] = content
							listing.items[#listing.items + 1] = item
						end
						return true
					end)
				end, function(result)
					if result.discriminator ~= "done" then return fail(result) end
					continuation(listing)
				end))
			end))
		end))
	end

	local function open_item_content(file, item)
		--: is(file, files.File); is(item, archives.ArchiveItem)
		--: returns(archives.ArchiveItemContent)
		local content = assert(content_by_item[item])
		return { unpacked_bytes_before_item = file.unpacked_bytes_before_start, read_part = function(range, callback)
			if content.archived_content_error then return results.deliver_later(event_loop, callback, results.failed(content.archived_content_error)) end
			local operation_sequence, read_parts = results.create_operation_sequence(), {} --: is(read_parts, List(String))
			-- piece_start_byte: The offset of the piece in the content of the item.
			local function read_from_piece(piece_index, piece_start_byte)
				--: is(piece_index, Number); is(piece_start_byte, Number)
				--: returns()
				local piece = content.archived_pieces[piece_index]
				while piece and piece_start_byte + piece.archived_piece_byte_count <= range.from_byte do
					piece_index, piece_start_byte = piece_index + 1, piece_start_byte + piece.archived_piece_byte_count
					piece = content.archived_pieces[piece_index]
				end
				local skipped_byte_count = math.max(0, range.from_byte - piece_start_byte)
				local wanted_byte_count = piece and math.min(piece.archived_piece_byte_count, range.from_byte + range.byte_count - piece_start_byte) - skipped_byte_count or 0
				if not piece or piece_start_byte >= range.from_byte + range.byte_count then return callback(results.success(table.concat(read_parts))) end
				local next_start_byte = piece_start_byte + piece.archived_piece_byte_count
				if piece.archived_piece_bytes then
					read_parts[#read_parts + 1] = piece.archived_piece_bytes:sub(skipped_byte_count + 1, skipped_byte_count + wanted_byte_count)
					return read_from_piece(piece_index + 1, next_start_byte)
				end
				operation_sequence.set_current_operation(file.read_part({ from_byte = piece.archived_piece_start_byte + skipped_byte_count, byte_count = wanted_byte_count }, function(part_result)
					if part_result.discriminator ~= "done" then return callback(part_result) end
					if #part_result.value ~= wanted_byte_count then return callback(results.failed("the archive is incomplete")) end
					read_parts[#read_parts + 1] = part_result.value
					read_from_piece(piece_index + 1, next_start_byte)
				end))
			end
			-- The callback must not be called before this returns, which it would be for bytes from the index.
			operation_sequence.set_current_operation(results.deliver_later(event_loop, function() read_from_piece(1, 0) end, results.success("")))
			return operation_sequence.operation
		end }
	end

	return { name = "Ren'Py archive", needs_size_in_advance = false, can_write_in_chunks = false, can_store_links = false, can_store_is_program = false, can_store_hard_links = false, list_items = list_items, open_item_content = open_item_content, encode_change = nil, is_recognized = function(file, callback)
		return file.read_part({ from_byte = 0, byte_count = HEADER_BYTES }, function(result)
			if result.discriminator ~= "done" then return callback(result) end
			callback(results.success(parse_header(result.value) ~= nil))
		end)
	end }
end
