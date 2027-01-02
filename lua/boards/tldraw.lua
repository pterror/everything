-- The boards.reader of tldraw's files, .tldr (https://tldraw.dev), which are JSON. docs/boards.md has what is special about them.
local boards = require("boards.board")
local reader = require("boards.reader")
local record_formats = require("boards.tldraw.record_formats")
local results = require("results")
local tldraw_file_reader = require("boards.tldraw.tldraw_file_reader")
local tldraw_file_writer = require("boards.tldraw.tldraw_file_writer")
local json_schema = require("net.json_schema")
local json = require("web.json")
local version_1_files = require("boards.tldraw.version_1_files")

local M = {}

M.FORMAT = "tldraw"

local VERSION_1_DIFFERENCE = {
	recognized_cause = nil, lost_item_description = "the format of tldraw 1", identifying_content = nil,
	reason = "When this file is changed, it's saved in the current format of tldraw, which tldraw 1 can't open.", changes_missing_since_unix_seconds = nil,
} --: is(VERSION_1_DIFFERENCE, results.DataLoss)

local function create_empty_file_content()
	--: returns(String)
	return record_formats.create_current_file_content("", { record_formats.json_from_fields(record_formats.create_page_record(record_formats.KNOWN_VERSIONS, "page:page", "Page 1", "a1")) }) .. "\n"
end

function M.create_tldraw_board_codec(dependencies)
	--: is(dependencies, reader.BoardReaderDependencies)
	--: returns(reader.BoardCodec)
	-- Returns also the text in the current format, which is another one than content for files of tldraw 1. Changes are made to that text.
	local function read_file(content, pause)
		--: is(content, String); is(pause, Optional(Function({}, {})))
		--: returns(Optional(tldraw_file_reader.TldrawFile), Optional(String), String)
		-- Only files of tldraw 1 have a document with pages. Their version is checked before all of the file is read.
		if not content:find('"tldrawFileFormatVersion"', 1, true) and content:find('"document"', 1, true) then
			local root_fields = json_schema.fields_from_json(json.parse(content))
			if root_fields and version_1_files.is_version_1_file(root_fields) then
				local converted_content = version_1_files.convert_version_1_file(root_fields, pause or function() end)
				local file, error_message = tldraw_file_reader.read_tldraw_file(converted_content, pause)
				local display_differences = file and file.parsed_board.display_differences
				if display_differences then display_differences[#display_differences + 1] = VERSION_1_DIFFERENCE end
				return file, error_message, converted_content
			end
		end
		local file, error_message = tldraw_file_reader.read_tldraw_file(content, pause)
		return file, error_message, content
	end
	local function write_over(file, content, converted_content, board, pause)
		--: is(file, tldraw_file_reader.TldrawFile); is(content, String); is(converted_content, String); is(board, boards.Board); is(pause, Optional(Function({}, {})))
		--: returns(Optional(boards.File), Optional(String))
		local read_only_reason = file.parsed_board.read_only_reason
		if read_only_reason then return nil, read_only_reason end
		local new_content, error_message = tldraw_file_writer.write_tldraw_file(converted_content, file, board, dependencies.random_bytes, pause)
		if not new_content then return nil, error_message end
		-- Nothing has changed: a file of tldraw 1 stays one.
		if new_content == converted_content then new_content = content end
		return { format = M.FORMAT, content = new_content, board = board }, nil
	end
	local function read(content, pause)
		--: is(content, String); is(pause, Optional(Function({}, {})))
		--: returns(Optional(boards.File), Optional(String))
		local file, error_message = read_file(content, pause)
		if not file then return nil, error_message end
		return { format = M.FORMAT, content = content, board = file.parsed_board }, nil
	end
	local function write(content, board, pause)
		--: is(content, String); is(board, boards.Board); is(pause, Optional(Function({}, {})))
		--: returns(Optional(boards.File), Optional(String))
		local file, error_message, converted_content = read_file(content, pause)
		if not file then return nil, error_message end
		return write_over(file, content, converted_content, board, pause)
	end
	local function change(content, edits, pause)
		--: is(content, String); is(edits, List(boards.Edit)); is(pause, Optional(Function({}, {})))
		--: returns(Optional(boards.File), List(boards.Edit), Optional(String))
		local no_edits = {} --: is(no_edits, List(boards.Edit))
		local file, error_message, converted_content = read_file(content, pause)
		if not file then return nil, no_edits, error_message end
		local changed = boards.change(file.parsed_board, edits)
		if pause then pause() end
		local new_file, write_error_message = write_over(file, content, converted_content, changed.board, pause)
		return new_file, new_file and changed.unfit or no_edits, write_error_message
	end
	return { format = M.FORMAT, read = read, write = write, change = change, new = function() return read(create_empty_file_content(), nil) or error("it can be read") end }
end

return M
