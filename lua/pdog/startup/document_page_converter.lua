-- Chooses the converters that turn documents into pages, for windows and for the browser.
local document_block_converters = require("documents.document_block_converters")
local document_content_kinds = require("documents.document_content_kinds")
local document_conversion = require("documents.document_conversion")
local document_page_converters = require("pages.document_page_converter")
local documents = require("documents.document")
local dom_tree = require("pages.dom_tree")
local from_document = require("pages.from_document")

local M = {}

function M.create_document_page_converter()
	--: returns(document_page_converters.DocumentPageConverter)
	return {
		convert_document_to_page = function(document, page_options)
			local pause = page_options.pause_page_conversion
			local document_links, blocks_by_element = from_document.create_document_links(document.link_targets or {}), {}
			--: is(blocks_by_element, Map(dom_tree.Element, documents.DocumentBlock))
			local function record_source_block(element, block)
				--: is(element, dom_tree.Element); is(block, documents.DocumentBlock)
				--: returns()
				blocks_by_element[element] = block
				if pause then pause() end
			end
			local block_converters = from_document.create_dom_block_converters(document_links.get_block_id, page_options.get_syntax_tree, record_source_block)
			local mark_converters = from_document.create_dom_mark_converters(document_links.get_document_link_url, page_options.get_image_replacement)
			local content_kinds = document_content_kinds.built_in
			--: is(content_kinds, document_content_kinds.DocumentContentKinds(documents.DocumentBlock, documents.InlineMark))
			if pause then
				local built_in = document_content_kinds.built_in
				content_kinds = { get_built_in_document_block = built_in.get_built_in_document_block, visit_document_block_content = function(block, visit_blocks, visit_text)
					pause()
					built_in.visit_document_block_content(block, visit_blocks, visit_text)
				end, get_marked_text_range = built_in.get_marked_text_range, is_marked_text_replaced = built_in.is_marked_text_replaced, get_footnote_mark = built_in.get_footnote_mark, visit_inline_mark_content = built_in.visit_inline_mark_content }
			end
			local body_nodes = document_conversion.convert_document_blocks(document.blocks, {
				document_content_kinds = content_kinds,
				convert_block = function(block, context)
					local element = document_block_converters.convert_document_block(block, block_converters, context)
					record_source_block(element, block)
					return { element }
				end,
				create_marked_text_handler = function(text_nodes, convert_text_segment, context)
					return from_document.create_dom_marked_text_handler(text_nodes, convert_text_segment, function(mark)
						if pause then pause() end
						return document_block_converters.convert_inline_mark(mark, mark_converters, context)
					end)
				end,
				convert_footnotes = from_document.create_dom_footnote_nodes,
			})
			document_links.set_target_ids(blocks_by_element)
			return from_document.create_page_from_nodes(body_nodes), blocks_by_element
		end,
		create_document_css = from_document.create_style_sheet,
	}
end

return M
