-- Creates tables from the rows of RTF files, whose cells have positions instead of spans (RTF 1.9.1, "Table Definitions").
local documents = require("documents.document")

local M = {}

-- right_edge_twips: nil if the file doesn't say.
-- is_merged_with_previous_cell, is_merged_with_cell_above: The cell is a part of that one.
--: RtfCellDefinition = { right_edge_twips = Optional(Number), is_merged_with_previous_cell = Boolean, is_merged_with_cell_above = Boolean }
--: RtfRowDefinition = { left_edge_twips = Number, cell_definitions = List(RtfCellDefinition), is_header_row = Boolean }
--: RtfCellContent = { cell_blocks = List(documents.DocumentBlock), cell_alignment = Optional(String) }
--: RtfTableRow = { row_definition = RtfRowDefinition, cell_contents = List(RtfCellContent) }

-- Word moves edges that are closer together than this into one column. 20 twips are a point.
local MAX_EDGE_DISTANCE_TWIPS = 30
-- Word itself allows 63 columns.
local MAX_COLUMN_COUNT = 200

function M.create_row_definition()
	--: returns(RtfRowDefinition)
	return { left_edge_twips = 0, cell_definitions = {}, is_header_row = false }
end

-- Returns the positions at which a column ends, in ascending order, or nil if the rows don't say or there are too many.
local function list_column_edges(table_rows)
	--: is(table_rows, List(RtfTableRow))
	--: returns(Optional(List(Number)))
	local all_edges, column_edges = {}, {} --: is(all_edges, List(Number)); is(column_edges, List(Number))
	local is_known_edge = {} --: is(is_known_edge, Set(Number))
	for _, table_row in ipairs(table_rows) do
		for i = 1, #table_row.cell_contents do
			local cell_definition = table_row.row_definition.cell_definitions[i]
			local right_edge = cell_definition and cell_definition.right_edge_twips
			if not right_edge then return nil end
			if not is_known_edge[right_edge] then is_known_edge[right_edge], all_edges[#all_edges + 1] = true, right_edge end
		end
	end
	table.sort(all_edges, function(edge, other_edge) return edge < other_edge end)
	for _, edge in ipairs(all_edges) do if #column_edges == 0 or edge - (column_edges[#column_edges] or 0) > MAX_EDGE_DISTANCE_TWIPS then column_edges[#column_edges + 1] = edge end end
	if #column_edges > MAX_COLUMN_COUNT then return nil end
	return column_edges
end

function M.create_table_block(table_rows)
	--: is(table_rows, List(RtfTableRow))
	--: returns(documents.TableBlock)
	local column_edges = list_column_edges(table_rows)
	-- Returns the number of the column that ends nearest to this position.
	local function find_column(edge)
		--: is(edge, Number)
		--: returns(Number)
		local low, high = 1, column_edges and #column_edges or 1
		while low < high do
			local middle = math.floor((low + high + 1) / 2)
			if column_edges and (column_edges[middle] or 0) <= edge then low = middle else high = middle - 1 end
		end
		return low
	end
	local rows, cell_by_first_column = {}, {} --: is(rows, List(List(documents.DocumentTableCell))); is(cell_by_first_column, Map(Number, documents.DocumentTableCell))
	for _, table_row in ipairs(table_rows) do
		local cells, row_cell_by_first_column, next_column = {}, {}, 1 --: is(cells, List(documents.DocumentTableCell)); is(row_cell_by_first_column, Map(Number, documents.DocumentTableCell)); is(next_column, Number)
				for i, cell_content in ipairs(table_row.cell_contents) do
			local cell_definition = table_row.row_definition.cell_definitions[i]
			local right_edge, first_column = cell_definition and cell_definition.right_edge_twips, next_column
			local column_span = column_edges and right_edge and math.max(1, find_column(right_edge) - first_column + 1) or 1
			next_column = first_column + column_span
			local merged_cell = nil --: is(merged_cell, Optional(documents.DocumentTableCell))
			if cell_definition and cell_definition.is_merged_with_previous_cell and #cells > 0 then
				merged_cell = cells[#cells]
				if merged_cell then merged_cell.column_span = merged_cell.column_span + column_span end
			elseif cell_definition and cell_definition.is_merged_with_cell_above then
				merged_cell = cell_by_first_column[first_column]
				if merged_cell then merged_cell.row_span, row_cell_by_first_column[first_column] = merged_cell.row_span + 1, merged_cell end
			end
			if merged_cell then
				for _, block in ipairs(cell_content.cell_blocks) do merged_cell.blocks[#merged_cell.blocks + 1] = block end
			else
				local cell = { blocks = cell_content.cell_blocks, is_header = table_row.row_definition.is_header_row, align = cell_content.cell_alignment, column_span = column_span, row_span = 1 } --: is(cell, documents.DocumentTableCell)
				cells[#cells + 1], row_cell_by_first_column[first_column] = cell, cell
			end
		end
		rows[#rows + 1], cell_by_first_column = cells, row_cell_by_first_column
	end
	return { discriminator = "table", rows = rows }
end

return M
