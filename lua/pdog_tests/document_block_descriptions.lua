-- describe_document_blocks(blocks, indentation) -> the blocks of a document as lines of text, for tests to compare: a line each with kind and text, its marks, and what is
-- in it further in.
local documents = require("documents.document")

local function describe_document_blocks(blocks, indentation)
	local lines = {}
	for _, block in ipairs(blocks) do
		local text_block = documents.text_block_from_block(block)
		local line = indentation .. block.discriminator .. (block.level or "") .. (block.language and " " .. block.language or "") .. (block.group_role and " " .. block.group_role or "") .. (block.is_ordered and " numbered" or "")
		if text_block then
			line = line .. " " .. ("%q"):format(text_block.text)
			for _, mark in ipairs(text_block.marks) do line = line .. " " .. (mark.text_style or mark.discriminator) .. "(" .. text_block.text:sub(mark.start_byte + 1, mark.end_byte) .. (mark.destination and " " .. mark.destination or "") .. ")" end
			lines[#lines + 1] = line
		elseif block.discriminator == "list" then
			lines[#lines + 1] = line
			for _, item in ipairs(block.items) do lines[#lines + 1] = indentation .. " item" .. (item.is_checked ~= nil and " " .. tostring(item.is_checked) or "") .. "\n" .. describe_document_blocks(item.blocks, indentation .. "  ") end
		elseif block.discriminator == "table" then
			lines[#lines + 1] = line
			for _, row in ipairs(block.rows) do for _, cell in ipairs(row) do lines[#lines + 1] = indentation .. (cell.is_header and " head" or " cell") .. (cell.column_span > 1 and " " .. cell.column_span .. " wide" or "") .. "\n" .. describe_document_blocks(cell.blocks, indentation .. "  ") end end
		else
			local child_blocks = documents.list_child_blocks(block)
			lines[#lines + 1] = line .. (#child_blocks > 0 and "\n" .. describe_document_blocks(child_blocks, indentation .. "  ") or "")
		end
	end
	return table.concat(lines, "\n")
end

return describe_document_blocks
