-- Divides texts and tables that are so long that laying one of them out would block the window for too long. A view lays out one paragraph,
-- code block or table at a time (pages.page_layout), and only the visible ones.
local document_parsing_session = require("documents.document_parsing_session")
local documents = require("documents.document")
local line_based_markup = require("documents.line_based_markup")

local M = {}

--: local Block = documents.DocumentBlock
--: local Mark = documents.InlineMark
--: local TextBlock = documents.TextBlock

-- A block's layout effort is about proportional to its bytes, with these amounts added for the other things in it. The maximum takes
-- about 0.1 s.
local MAX_LAYOUT_EFFORT = 2 ^ 15
local LAYOUT_EFFORT_PER_MARK = 6
local LAYOUT_EFFORT_PER_LINE = 16
local LAYOUT_EFFORT_PER_BLOCK = 16

local LongBlockDivider = {}
LongBlockDivider.__index = LongBlockDivider

function LongBlockDivider.new(session, link_targets, text_source_maps)
	--: is(session, document_parsing_session.DocumentParsingSession); is(link_targets, List(documents.LinkTarget)); is(text_source_maps, line_based_markup.TextSourceMaps)
	local targets_by_link = {} --: is(targets_by_link, Map(Mark, TextBlock))
	for _, link_target in ipairs(link_targets) do targets_by_link[link_target.link] = link_target.block end
	return setmetatable({ session = session, link_targets = link_targets, targets_by_link = targets_by_link, text_source_maps = text_source_maps }, LongBlockDivider)
end

-- Moves the end of a piece to the last line end or space in it, or at least between two characters.
local function find_division_offset(text, piece_start, piece_end, is_code)
	--: is(text, String); is(piece_start, Number); is(piece_end, Number); is(is_code, Boolean)
	--: returns(Number)
	if piece_end >= #text then return #text end
	local first_offset = piece_start + math.ceil((piece_end - piece_start) / 2)
	for offset = piece_end, first_offset, -1 do if text:byte(offset) == 10 then return offset end end
	if not is_code then for offset = piece_end, first_offset, -1 do if text:byte(offset) == 32 then return offset end end end
	local offset = piece_end
	while offset > piece_start + 1 and offset > piece_end - 4 and (text:byte(offset + 1) or 0) >= 128 and (text:byte(offset + 1) or 0) < 192 do offset = offset - 1 end
	return offset
end

-- Returns where each piece of the text ends, and about the effort of all.
local function list_piece_ends(text, marks, is_code, pause)
	--: is(text, String); is(marks, List(Mark)); is(is_code, Boolean); is(pause, Function({}, {}))
	--: returns(List(Number), Number)
	local mark_starts, piece_ends, piece_start, piece_effort, total_effort, mark_index = {}, {}, 0, 0, 0, 1 --: is(mark_starts, List(Number)); is(piece_ends, List(Number)); is(piece_start, Number); is(piece_effort, Number); is(total_effort, Number); is(mark_index, Number)
	for i, mark in ipairs(marks) do mark_starts[i] = mark.start_byte end
	table.sort(mark_starts)
	local offset, next_line_end = 0, (text:find("\n", 1, true) or math.huge) - 1 --: is(offset, Number); is(next_line_end, Number)
	while offset < #text do
		pause()
		local max_offset = math.min(#text, offset + math.max(1, MAX_LAYOUT_EFFORT - piece_effort))
		local next_offset, added_effort = math.max(offset, math.min(max_offset, next_line_end, mark_starts[mark_index] or math.huge)), 0
		piece_effort = piece_effort + next_offset - offset
		if mark_starts[mark_index] and (mark_starts[mark_index] or 0) <= next_offset then mark_index, added_effort = mark_index + 1, LAYOUT_EFFORT_PER_MARK
		elseif next_line_end <= next_offset then next_line_end, added_effort = (text:find("\n", next_line_end + 2, true) or math.huge) - 1, LAYOUT_EFFORT_PER_LINE end
		piece_effort, offset = piece_effort + added_effort, next_offset
		if piece_effort >= MAX_LAYOUT_EFFORT and offset > piece_start and offset < #text then
			-- No line ends between there and here, so next_line_end stays.
			offset = find_division_offset(text, piece_start, offset, is_code)
			piece_ends[#piece_ends + 1], total_effort, piece_start, piece_effort = offset, total_effort + piece_effort, offset, 0
			while (mark_starts[mark_index - 1] or -1) >= offset do mark_index = mark_index - 1 end
		end
	end
	piece_ends[#piece_ends + 1] = #text
	return piece_ends, total_effort + piece_effort
end

local function copy_mark(mark, start_byte, end_byte)
	--: is(mark, Mark); is(start_byte, Number); is(end_byte, Number)
	--: returns(Optional(Mark))
	-- The others stand for something that is shown once, or apply to a text that isn't this long.
	if mark.discriminator == "style" then return { discriminator = "style", start_byte = start_byte, end_byte = end_byte, text_style = mark.text_style }
	elseif mark.discriminator == "code" then return { discriminator = "code", start_byte = start_byte, end_byte = end_byte }
	elseif mark.discriminator == "link" then return { discriminator = "link", start_byte = start_byte, end_byte = end_byte, destination = mark.destination, title = mark.title }
	elseif mark.discriminator == "insertion" then return { discriminator = "insertion", start_byte = start_byte, end_byte = end_byte, author_name = mark.author_name, suggested_at_unix_seconds = mark.suggested_at_unix_seconds }
	elseif mark.discriminator == "deletion" then return { discriminator = "deletion", start_byte = start_byte, end_byte = end_byte, author_name = mark.author_name, suggested_at_unix_seconds = mark.suggested_at_unix_seconds }
	else return nil end
end

function LongBlockDivider:copy_source_map(source_map, piece_start, piece_end)
	--: is(source_map, line_based_markup.TextSourceMap); is(piece_start, Number); is(piece_end, Number)
	--: returns(line_based_markup.TextSourceMap)
	local text_offsets, source_bytes, are_exact = {}, {}, {} --: is(text_offsets, List(Number)); is(source_bytes, List(Number)); is(are_exact, List(Boolean))
	for i = line_based_markup.find_last_index_up_to(source_map.text_offsets, piece_start), #source_map.text_offsets do
		local text_offset, is_exact = source_map.text_offsets[i] or 0, source_map.are_exact[i] or false
		if text_offset >= piece_end then break end
		local cut_byte_count = math.max(0, piece_start - text_offset)
		text_offsets[#text_offsets + 1], source_bytes[#source_bytes + 1], are_exact[#are_exact + 1] = text_offset + cut_byte_count - piece_start, (source_map.source_byte_offsets[i] or 0) + (is_exact and cut_byte_count or 0), is_exact
		self.session.pause_if_slice_is_over()
	end
	return { text_offsets = text_offsets, source_byte_offsets = source_bytes, are_exact = are_exact }
end

-- Adds the block, or several ones that have its text. The block itself is the first one, so links to it stay valid. Returns the effort.
function LongBlockDivider:add_text_block(block_list, block)
	--: is(block_list, List(Block)); is(block, TextBlock)
	--: returns(Number)
	local text, marks, pause = block.text, block.marks, self.session.pause_if_slice_is_over
	for _, mark in ipairs(marks) do if mark.discriminator == "footnote" then mark.blocks = self:divide_blocks(mark.blocks) else continue end end
	if block.discriminator ~= "code" then
		-- Each of them becomes an element as well.
		local _, line_break_count = text:gsub("\n", "\n")
		if line_break_count > 0 and not self.session.count_document_parts(line_break_count) then
			text = text:gsub("\n", " ")
			block.text = text
		end
	else end
	block_list[#block_list + 1] = block
	if #text + (#text + 1) * LAYOUT_EFFORT_PER_LINE + #marks * LAYOUT_EFFORT_PER_MARK < MAX_LAYOUT_EFFORT then return #text + #marks * LAYOUT_EFFORT_PER_MARK + LAYOUT_EFFORT_PER_BLOCK end
	local piece_ends, effort = list_piece_ends(text, marks, block.discriminator == "code", pause)
	if #piece_ends == 1 then return effort + LAYOUT_EFFORT_PER_BLOCK end
	self.session.report_unread_content("the unity of a long text", "the unity of long texts", "they are divided, as they would take too long to show")
	local piece_starts, piece_marks = {}, {} --: is(piece_starts, List(Number)); is(piece_marks, List(List(Mark)))
	for piece = 1, #piece_ends do piece_starts[piece], piece_marks[piece] = piece_ends[piece - 1] or 0, {} end
	for _, mark in ipairs(marks) do
		local first_piece, mark_start, mark_end = line_based_markup.find_last_index_up_to(piece_starts, mark.start_byte), mark.start_byte, mark.end_byte
		for piece = first_piece, #piece_starts do
			local piece_start, piece_end = piece_starts[piece] or 0, piece_ends[piece] or 0
			if piece > first_piece and piece_start >= mark_end then break end
			local own_marks, clipped_start, clipped_end = piece_marks[piece] or {}, math.max(mark_start, piece_start) - piece_start, math.min(mark_end, piece_end) - piece_start
			if piece == first_piece then
				mark.start_byte, mark.end_byte = clipped_start, clipped_end
				own_marks[#own_marks + 1] = mark
			else
				local copied_mark = copy_mark(mark, clipped_start, clipped_end)
				if not copied_mark or not self.session.count_document_parts(1) then break end
				own_marks[#own_marks + 1] = copied_mark
				local target_block = self.targets_by_link[mark]
				if target_block and copied_mark.discriminator == "link" then
					local link_target = { link = copied_mark, block = target_block } --: is(link_target, documents.LinkTarget)
					self.link_targets[#self.link_targets + 1] = link_target
				else end
			end
		end
		pause()
	end
	local source_map = self.text_source_maps[block]
	for piece, piece_start in ipairs(piece_starts) do
		local piece_end, own_marks = piece_ends[piece] or 0, piece_marks[piece] or {}
		local piece_text, piece_block = text:sub(piece_start + 1, piece_end), block --: is(piece_block, TextBlock)
		-- The space or line end at which it's divided isn't shown.
		if piece_end < #text and piece_text:find("[ \n]$") then
			piece_text = piece_text:sub(1, -2)
			for _, mark in ipairs(own_marks) do mark.start_byte, mark.end_byte = math.min(mark.start_byte, #piece_text), math.min(mark.end_byte, #piece_text) end
		end
		if piece == 1 then block.text, block.marks = piece_text, own_marks
		else
			if block.discriminator == "code" then piece_block = { discriminator = "code", text = piece_text, marks = own_marks, language = block.language } else piece_block = { discriminator = "paragraph", text = piece_text, marks = own_marks } end
			self.session.count_document_parts(1)
			block_list[#block_list + 1] = piece_block
		end
		if source_map then self.text_source_maps[piece_block] = self:copy_source_map(source_map, piece_start, piece_end) end
		pause()
	end
	return effort + LAYOUT_EFFORT_PER_BLOCK
end

-- Divides a long table between its rows. The cells of a row that is too long itself are added one after the other.
function LongBlockDivider:add_table(block_list, table_block)
	--: is(block_list, List(Block)); is(table_block, documents.TableBlock)
	--: returns(Number)
	local rows, rows_effort, total_effort, spanned_row_count, is_divided = {}, 0, 0, 0, false --: is(rows, List(List(documents.DocumentTableCell))); is(rows_effort, Number); is(total_effort, Number); is(spanned_row_count, Number); is(is_divided, Boolean)
	local function finish_table()
		--: returns()
		if #rows > 0 then block_list[#block_list + 1] = { discriminator = "table", rows = rows } end
		rows, rows_effort, spanned_row_count = {}, 0, 0
	end
	for _, row in ipairs(table_block.rows) do
		local row_effort, max_row_span = 0, 1 --: is(row_effort, Number); is(max_row_span, Number)
		for _, cell in ipairs(row) do
			local cell_blocks, cell_effort = self:divide_blocks(cell.blocks)
			cell.blocks, row_effort, max_row_span = cell_blocks, row_effort + cell_effort + LAYOUT_EFFORT_PER_BLOCK * cell.column_span, math.max(max_row_span, cell.row_span)
		end
		total_effort = total_effort + row_effort
		if rows_effort + row_effort > MAX_LAYOUT_EFFORT and (spanned_row_count == 0 or rows_effort + row_effort > 2 * MAX_LAYOUT_EFFORT) then
			is_divided = true
			finish_table()
		end
		if row_effort > MAX_LAYOUT_EFFORT then for _, cell in ipairs(row) do for _, block in ipairs(cell.blocks) do block_list[#block_list + 1] = block end end
		else rows[#rows + 1], rows_effort, spanned_row_count = row, rows_effort + row_effort, math.max(spanned_row_count - 1, max_row_span - 1, 0) end
		self.session.pause_if_slice_is_over()
	end
	if is_divided then self.session.report_unread_content("the unity of a long table", "the unity of long tables", "they are divided, as they would take too long to show") end
	finish_table()
	return total_effort
end

-- Returns the blocks with long ones divided, also those within others, and their effort.
function LongBlockDivider:divide_blocks(blocks)
	--: is(blocks, List(Block))
	--: returns(List(Block), Number)
	local block_list, effort = {}, 0 --: is(block_list, List(Block)); is(effort, Number)
	for _, block in ipairs(blocks) do
		local text_block = documents.text_block_from_block(block)
		if text_block then effort = effort + self:add_text_block(block_list, text_block)
		elseif block.discriminator == "table" then effort = effort + self:add_table(block_list, block)
		else
			if block.discriminator == "quote" or block.discriminator == "group" then
				local child_blocks, child_effort = self:divide_blocks(block.blocks)
				block.blocks, effort = child_blocks, effort + child_effort
			elseif block.discriminator == "list" then
				for _, item in ipairs(block.items) do
					local item_blocks, item_effort = self:divide_blocks(item.blocks)
					item.blocks, effort = item_blocks, effort + item_effort + LAYOUT_EFFORT_PER_BLOCK
				end
			else effort = effort + LAYOUT_EFFORT_PER_BLOCK end
			block_list[#block_list + 1] = block
		end
		self.session.pause_if_slice_is_over()
	end
	return block_list, effort
end

-- Returns the blocks of a document with long ones divided. Changes the blocks, and adds to link_targets and text_source_maps what belongs to
-- the new ones.
function M.divide_long_blocks(blocks, link_targets, text_source_maps, session)
	--: is(blocks, List(Block)); is(link_targets, List(documents.LinkTarget)); is(text_source_maps, line_based_markup.TextSourceMaps); is(session, document_parsing_session.DocumentParsingSession)
	--: returns(List(Block))
	return (LongBlockDivider.new(session, link_targets, text_source_maps):divide_blocks(blocks))
end

return M
