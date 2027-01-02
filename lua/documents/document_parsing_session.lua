-- Parses documents of unknown origin without blocking the event loop, and limits how much a parser creates from them.
local documents = require("documents.document")
local results = require("results")

local M = {}

-- Blocks, list items, table cells and marks. Showing one takes up to a few kilobytes of memory, and a file can have one in each two bytes.
M.MAX_DOCUMENT_PARTS = 200000
-- How many calls of pause_if_slice_is_over there are for each look at the clock.
local CALLS_PER_PAUSE = 16
-- For markup languages. Their parsers copy the lines of a block for each level of nesting.
local MAX_MARKUP_BYTES = 2 ^ 24
local MAX_MARKUP_LINES = 2 ^ 19

-- What a parser is given while it reads one document.
local DocumentParsingSession = {} --: is_interface(DocumentParsingSession)
-- The parser calls this at least once for each few kilobytes that it goes through.
function DocumentParsingSession.pause_if_slice_is_over()
	--: returns()
end
-- Counts blocks, list items, table cells and marks. Returns false once the document has too many: the parser then adds no more.
function DocumentParsingSession.count_document_parts(added_part_count)
	--: is(added_part_count, Number)
	--: returns(Boolean)
end
-- Reports something in the document that the Document doesn't have. Equal ones become one data loss with their number.
-- singular_description, plural_description: Such as "a drawing" and "drawings".
function DocumentParsingSession.report_unread_content(singular_description, plural_description, unread_content_reason)
	--: is(singular_description, String); is(plural_description, String); is(unread_content_reason, String)
	--: returns()
end
M.DocumentParsingSession = DocumentParsingSession

local function find_markup_end(content, pause)
	--: is(content, String); is(pause, Function({}, {}))
	--: returns(Number)
	local position = 0
	for _ = 1, MAX_MARKUP_LINES do
		pause()
		local line_end = content:find("\n", position + 1, true)
		if not line_end or line_end > MAX_MARKUP_BYTES then return MAX_MARKUP_BYTES end
		position = line_end
	end
	return position
end

--: UnreadContent = { singular_description = String, plural_description = String, unread_content_reason = String, unread_part_count = Number }

-- Calls parse_document(session, content) in slices. It returns nil and the reason if the content doesn't have the format.
-- has_lines: It's a markup language whose structure consists of lines. What follows the longest supported document is left out then.
function M.read_document_in_slices(run_in_slices, content, has_lines, parse_document, callback)
	--: is(run_in_slices, results.RunInSlices); is(content, String); is(has_lines, Boolean); is(parse_document, Function({ DocumentParsingSession, String }, { documents.Document, Nil }, { Nil, String })); is(callback, results.ResultCallback(results.WithDataLosses(documents.Document)))
	--: returns(results.Operation)
	--: ParsingOutcome = { successfully_parsed_document = Optional(documents.Document), parsing_error = Optional(String), unread_contents = List(UnreadContent) }
	local outcome = { successfully_parsed_document = nil, parsing_error = nil, unread_contents = {} } --: is(outcome, ParsingOutcome)
	return run_in_slices(function(yield)
		local calls_until_pause, remaining_part_count, unread_contents, unread_content_by_key = CALLS_PER_PAUSE, M.MAX_DOCUMENT_PARTS, {}, {} --: is(unread_contents, List(UnreadContent)); is(unread_content_by_key, Map(String, UnreadContent))
		local session = { pause_if_slice_is_over = function()
			calls_until_pause = calls_until_pause - 1
			if calls_until_pause > 0 then return end
			calls_until_pause = CALLS_PER_PAUSE
			yield()
		end, count_document_parts = function(added_part_count)
			remaining_part_count = remaining_part_count - added_part_count
			return remaining_part_count >= 0
		end, report_unread_content = function(singular_description, plural_description, unread_content_reason)
			local key = singular_description .. "\0" .. unread_content_reason
			local known_content = unread_content_by_key[key]
			if known_content then
				known_content.unread_part_count = known_content.unread_part_count + 1
				return
			end
			local unread_content = { singular_description = singular_description, plural_description = plural_description, unread_content_reason = unread_content_reason, unread_part_count = 1 } --: is(unread_content, UnreadContent)
			unread_content_by_key[key], unread_contents[#unread_contents + 1] = unread_content, unread_content
		end } --: is(session, DocumentParsingSession)
		local parsed_content = has_lines and content:sub(1, find_markup_end(content, session.pause_if_slice_is_over)) or content
		local document, error_message = parse_document(session, parsed_content)
		if document and (remaining_part_count < 0 or #content > #parsed_content) then
			document.blocks[#document.blocks + 1] = { discriminator = "unknown", description = "The document is too long, so a part of it isn't shown." }
			session.report_unread_content("a part of the document", "parts of the document", "the document is too long")
		end
		outcome.successfully_parsed_document, outcome.parsing_error, outcome.unread_contents = document, error_message, unread_contents
	end, function(result)
		if result.discriminator ~= "done" then return callback(result) end
		local document, data_losses = outcome.successfully_parsed_document, {} --: is(data_losses, List(results.DataLoss))
		if not document then return callback(results.failed(outcome.parsing_error or "it can't be read")) end
		for i, unread_content in ipairs(outcome.unread_contents) do
			local count = unread_content.unread_part_count
			data_losses[i] = { lost_item_description = count == 1 and unread_content.singular_description or ("%d %s"):format(count, unread_content.plural_description), reason = unread_content.unread_content_reason }
		end
		callback(results.success_with_data_losses(document, data_losses))
	end)
end

return M
