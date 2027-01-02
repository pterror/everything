-- Writes text with marks for formats that nest markup, such as Markdown and HTML. Marks can overlap in a Document, but not in these
-- formats, so an overlapping mark is closed and opened again.
local documents = require("documents.document")
--: local results = require("results")
local nested_text_marks = require("documents.nested_text_marks")

-- What to write for a mark.
-- replacement: What to write in place of the marked text, or nil to write the text itself.
--: MarkMarkup = { opening = String, closing = String, replacement = Optional(String) }
--: MarkupRange = { start_byte = Number, end_byte = Number, mark_markup = MarkMarkup }
--: extends(MarkupRange, documents.MarkedTextRange)
-- Creates a handler that writes to the list. The function escapes a text without marks.
--: NestedMarkupWriterConstructor = Function({ List(String), Function({ String }, { String }) }, { nested_text_marks.MarkedTextHandler(MarkupRange) })
-- Writes a text with marks of this type as markup: serialize_text_with_marks(text, marks, escape_text, create_mark_markup).
-- create_mark_markup(mark, marked_text): Returns nil to write the text without the mark.
--: function TextWithMarksSerializer(K) return Function({ String, List(K), Function({ String }, { String }), Function({ K, String }, { Optional(MarkMarkup) }) }, { String }) end
-- Reports what a format can't express: the description of the lost item, the reason and optionally its content, as in results.DataLoss.
--: DataLossCallback = Function({ String, String, Optional(String) }, {})

local M = {}

local function get_range_of_markup(markup_range)
	--: is(markup_range, MarkupRange)
	--: returns(documents.MarkedTextRange)
	return markup_range
end

local function is_text_of_markup_replaced(markup_range)
	--: is(markup_range, MarkupRange)
	--: returns(Boolean)
	return markup_range.mark_markup.replacement ~= nil
end

-- K: The type of the marks, which can have kinds that a library user has added.
-- create_mark_markup(mark, marked_text): Returns nil to write the text without the mark.
function M.serialize_nested_marks(create_nested_markup_writer, text, marks, get_marked_text_range, escape_text, create_mark_markup)
	--: is(create_nested_markup_writer, NestedMarkupWriterConstructor)
	--: is(text, String); is(marks, List(K)); is(get_marked_text_range, Function({ K }, { documents.MarkedTextRange })); is(escape_text, Function({ String }, { String })); is(create_mark_markup, Function({ K, String }, { Optional(MarkMarkup) }))
	--: returns(String)
	if #marks == 0 then return (escape_text(text)) end
	local sorted_marks = {}
	--: is(sorted_marks, List(K))
	for i, mark in ipairs(marks) do sorted_marks[i] = mark end
	if #sorted_marks > 1 then table.sort(sorted_marks, function(mark, other_mark)
		--: is(mark, K); is(other_mark, K)
		local a, b = get_marked_text_range(mark), get_marked_text_range(other_mark)
		if a.start_byte ~= b.start_byte then return a.start_byte < b.start_byte end
		-- An empty mark comes before the marks that begin at the same place.
		if (a.start_byte == a.end_byte) ~= (b.start_byte == b.end_byte) then return a.start_byte == a.end_byte end
		return a.end_byte > b.end_byte
	end) end
	local markup_ranges, replaced_end_byte = {}, 0
	--: is(markup_ranges, List(MarkupRange))
	for _, mark in ipairs(sorted_marks) do
		local marked_range = get_marked_text_range(mark)
		-- A mark within a replacement is part of it already.
		if marked_range.start_byte >= replaced_end_byte then
			local mark_markup = create_mark_markup(mark, text:sub(marked_range.start_byte + 1, marked_range.end_byte))
			if mark_markup then
				markup_ranges[#markup_ranges + 1] = { start_byte = marked_range.start_byte, end_byte = marked_range.end_byte, mark_markup = mark_markup }
				if mark_markup.replacement then replaced_end_byte = marked_range.end_byte end
			end
		end
	end
	local markup_segments = {} --: is(markup_segments, List(String))
	nested_text_marks.nest_marks(text, markup_ranges, get_range_of_markup, is_text_of_markup_replaced, create_nested_markup_writer(markup_segments, escape_text))
	return table.concat(markup_segments)
end

-- Returns what messages call this type of mark or block.
-- serialize(report_data_loss) returns a text, and calls report_data_loss for each thing that the text can't express.
-- Returns the text, and what was lost first and why, or nil if nothing was.
function M.serialize_and_return_first_data_loss(serialize)
	--: is(serialize, Function({ DataLossCallback }, { String }))
	--: returns(String, Optional(String))
	local data_loss_message = nil
	--: is(data_loss_message, Optional(String))
	local function report_data_loss(lost_item, reason) data_loss_message = data_loss_message or lost_item .. ": " .. reason end
	--: is(report_data_loss, DataLossCallback)
	local text = serialize(report_data_loss)
	return text, data_loss_message
end

-- A callback that a serializer reports each loss to, which adds it to data_losses.
function M.create_data_loss_collecting_callback(data_losses)
	--: is(data_losses, List(results.DataLoss))
	--: returns(DataLossCallback)
	local function collect_data_loss(lost_item, reason, content) data_losses[#data_losses + 1] = { lost_item_description = lost_item, identifying_content = content, reason = reason } end
	--: is(collect_data_loss, DataLossCallback)
	return collect_data_loss
end

return M
