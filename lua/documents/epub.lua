-- Reads EPUB 2 and 3 files, which can be changed in place. Each chapter is an XHTML file that documents.html reads and changes.
--
-- The blocks are those of all chapters in reading order. The table of contents is a separate file, which stays as it is when a heading
-- changes. Encrypted chapters can't be read.
local zip_archive = require("documents.archive")
local documents = require("documents.document")
local document_parsing_session = require("documents.document_parsing_session")
local html = require("documents.html")
local percent_encoding = require("web.percent_encoding")
local results = require("results")
local source_mapped_document = require("documents.source_mapped_document")
local source_mapped_xml = require("documents.source_mapped_xml")
local zip_format = require("files.formats.zip")

local M = {}

M.FORMAT = { name = "EPUB", file_extension = "epub" } --: is(M.FORMAT, documents.DocumentFormat)

local find_child_element, list_child_elements = source_mapped_xml.find_child_element, source_mapped_xml.list_child_elements

-- Resolves a URL in this file of the archive to the path of another file.
local function resolve_path(base_path, relative_url)
	--: is(base_path, String); is(relative_url, String)
	--: returns(String)
	relative_url = relative_url:gsub("[?#].*$", ""):gsub("%%(%x%x)", function(hexadecimal_digits) return string.char(tonumber(hexadecimal_digits, 16) or 0) end)
	local path_parts = {}
	--: is(path_parts, List(String))
	for path_part in ((base_path:match("^(.*/)") or "") .. relative_url):gmatch("[^/]+") do
		if path_part == ".." then table.remove(path_parts) elseif path_part ~= "." then path_parts[#path_parts + 1] = path_part end
	end
	return table.concat(path_parts, "/")
end

local function parse_root_element(text)
	--: is(text, String)
	--: returns(Optional(source_mapped_xml.SourceElement))
	local document_node = source_mapped_xml.parse(text, "XML")
	return document_node and list_child_elements(document_node, nil)[1]
end

function M.create_reader(html_document_syntax, dependencies, run_in_slices)
	--: is(html_document_syntax, source_mapped_document.DocumentSyntax); is(dependencies, zip_format.ZipFormatDependencies)
	--: is(run_in_slices, results.RunInSlices)
	--: returns(documents.DocumentReader)
	return { supported_formats = { M.FORMAT }, read_document = function(serialized_document, callback)
		--: is(serialized_document, documents.SerializedDocument)
		--: is(callback, results.ResultCallback(results.WithDataLosses(documents.Document)))
		local operation_sequence = results.create_operation_sequence()
		operation_sequence.set_current_operation(zip_archive.open_zip_content(dependencies, serialized_document.content, function(opening_result)
			if opening_result.discriminator ~= "done" then return callback(opening_result) end
			local archive = opening_result.value
			local chapter_paths, chapter_texts, title, author_names = {}, {}, nil, {}
			--: is(chapter_paths, List(String)); is(chapter_texts, List(String)); is(title, Optional(String)); is(author_names, List(String))
			local function finish()
				local function parse_chapters(part_texts, pause_if_slice_is_over)
					--: is(part_texts, List(String)); is(pause_if_slice_is_over, Optional(Function({}, {})))
					--: returns(Optional(source_mapped_document.ParsedDocument), Optional(String))
					local parsed_document = source_mapped_document.create_parsed_document()
					parsed_document.title = title
					for _, author_name in ipairs(author_names) do parsed_document.author_names[#parsed_document.author_names + 1] = author_name end
					for chapter_index, text in ipairs(part_texts) do
						local error_message = html.add_page(parsed_document, chapter_index, text, true, pause_if_slice_is_over)
						if error_message then return nil, (chapter_paths[chapter_index] or "") .. ": " .. error_message end
					end
					return parsed_document, nil
				end
				-- The chapters are changed as HTML.
				local syntax = {
					parse = parse_chapters,
					escape_text = html_document_syntax.escape_text,
					escape_first_text = html_document_syntax.escape_first_text,
					create_mark_edits = html_document_syntax.create_mark_edits,
					create_unmark_edits = html_document_syntax.create_unmark_edits,
					serialize_blocks = html_document_syntax.serialize_blocks,
					create_suggestion_edits = html_document_syntax.create_suggestion_edits,
					complete_edits = html_document_syntax.complete_edits,
				}
				--: is(syntax, source_mapped_document.DocumentSyntax)
				operation_sequence.set_current_operation(document_parsing_session.read_document_in_slices(run_in_slices, serialized_document.content, false, function(session, content)
					local initial_parsed_document, error_message = syntax.parse(chapter_texts, session.pause_if_slice_is_over)
					if not initial_parsed_document then return nil, error_message or "" end
					return source_mapped_document.create_document(dependencies, M.FORMAT, syntax, { content = content, part_texts = chapter_texts, parsed_document = initial_parsed_document, is_text = false, pack_parts = function(new_chapter_texts, _, pack_callback)
						local content_by_path = {}
						--: is(content_by_path, Map(String, String))
						for chapter_index, text in ipairs(new_chapter_texts) do if text ~= chapter_texts[chapter_index] then content_by_path[chapter_paths[chapter_index] or ""] = text end end
						return archive.write(content_by_path, pack_callback)
					end, add_format_functions = function(document, parsed_document)
						local chapter_index_by_path = {} --: is(chapter_index_by_path, Map(String, Number))
						for chapter_index, chapter_path in ipairs(chapter_paths) do chapter_index_by_path[chapter_path] = chapter_index end
						document.link_targets = source_mapped_document.find_link_targets(parsed_document, function(chapter_index, relative_url)
							local fragment = relative_url:match("#(.+)$")
							return relative_url:sub(1, 1) == "#" and chapter_index or chapter_index_by_path[resolve_path(chapter_paths[chapter_index] or "", relative_url)], fragment and percent_encoding.decode(fragment)
						end)
						document.read_embedded_image = function(image_mark, read_callback)
							local image_place = parsed_document.mark_places[image_mark]
							if not image_place then return results.deliver_later(dependencies, read_callback, results.failed("the image isn't in this EPUB")) end
							return archive.read(resolve_path(chapter_paths[image_place.part_index] or "", image_mark.destination), read_callback)
						end
					end }), nil
				end, callback))
			end
			local function read_next(chapter_index)
				--: is(chapter_index, Number)
				--: returns()
				local chapter_path = chapter_paths[chapter_index]
				if not chapter_path then return finish() end
				operation_sequence.set_current_operation(archive.read(chapter_path, function(chapter_result)
					if chapter_result.discriminator ~= "done" then return callback(chapter_result) end
					chapter_texts[chapter_index] = chapter_result.value
					read_next(chapter_index + 1)
				end))
			end
			operation_sequence.set_current_operation(archive.read("META-INF/container.xml", function(container_result)
				if container_result.discriminator ~= "done" then return callback(results.failed("it isn't an EPUB")) end
				local container_element = parse_root_element(container_result.value)
				local rootfiles_element = container_element and find_child_element(container_element, "rootfiles")
				local rootfile_element = rootfiles_element and find_child_element(rootfiles_element, "rootfile")
				local package_path = rootfile_element and source_mapped_xml.find_attribute_by_local_name(rootfile_element, "full-path")
				if not package_path then return callback(results.failed("it isn't an EPUB")) end
				operation_sequence.set_current_operation(archive.read(package_path, function(package_result)
					if package_result.discriminator ~= "done" then return callback(package_result) end
					local package_element = parse_root_element(package_result.value)
					local manifest, spine, metadata_element = package_element and find_child_element(package_element, "manifest"), package_element and find_child_element(package_element, "spine"), package_element and find_child_element(package_element, "metadata")
					if not manifest or not spine then return callback(results.failed("it isn't an EPUB")) end
					for _, metadata_item in ipairs(metadata_element and list_child_elements(metadata_element, nil) or {}) do
						local item_text = source_mapped_xml.get_text_content(package_result.value, metadata_item, false):match("^%s*(.-)%s*$") or ""
						if metadata_item.name == "title" and not title and item_text ~= "" then title = item_text end
						if metadata_item.name == "creator" and item_text ~= "" then author_names[#author_names + 1] = item_text end
					end
					local href_by_item_id = {}
					--: is(href_by_item_id, Map(String, String))
					for _, manifest_item in ipairs(list_child_elements(manifest, "item")) do
						if (source_mapped_xml.find_attribute_by_local_name(manifest_item, "media-type") or "") == "application/xhtml+xml" and not (" " .. (source_mapped_xml.find_attribute_by_local_name(manifest_item, "properties") or "") .. " "):find(" nav ", 1, true) then href_by_item_id[source_mapped_xml.find_attribute_by_local_name(manifest_item, "id") or ""] = source_mapped_xml.find_attribute_by_local_name(manifest_item, "href") end
					end
					for _, spine_item in ipairs(list_child_elements(spine, "itemref")) do
						local href = href_by_item_id[source_mapped_xml.find_attribute_by_local_name(spine_item, "idref") or ""]
						if href then chapter_paths[#chapter_paths + 1] = resolve_path(package_path, href) end
					end
					if #chapter_paths == 0 then return callback(results.failed("it has no text chapters")) end
					read_next(1)
				end))
			end))
		end))
		return operation_sequence.operation
	end }
end

return M
