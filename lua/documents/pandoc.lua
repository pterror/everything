-- Reads, writes and converts documents with pandoc 3 (https://pandoc.org).
--
-- These documents can't be changed in place, because pandoc doesn't say where something was in the source. pandoc runs with --sandbox, as a
-- document from a stranger can name any file. Images beside a document come from the request's image_folder, and those inside it are kept.
-- pandoc says little about what it leaves out, so its output is read again and compared.
local commands = require("commands.process_runner")
local document_diff = require("documents.document_diff")
local document_converter = require("documents.document_converter")
local documents = require("documents.document")
local nested_markup = require("documents.nested_markup")
local folders = require("folders.folder")
local formats = require("documents.formats")
local hash = require("web.hash")
local json = require("web.json")
local pandoc_command = require("commands.made.pandoc")
local path_capabilities = require("commands.path_capabilities")
local results = require("results")
local command_queue = require("repositories.command_queue")
local json_schema = require("net.json_schema")
local pandoc_tree = require("documents.pandoc_tree")
local temporary_files = require("documents.temporary_files")

local pandoc = pandoc_command.itself
local M = {}

-- program: pandoc. typst_path: The program that creates PDFs. nil: PDF isn't a target.
-- comparison_reader: Used if it can read both formats. Otherwise pandoc reads the output itself, which can't find the loss of something
-- that it doesn't read, such as a citation in HTML.
--: PandocOptions = { event_loop = results.EventLoop, program = commands.Program, working_directory = temporary_files.WorkingDirectory, typst_path = Optional(String), comparison_reader = Optional(documents.DocumentReader) }

-- reader_name, writer_name: What pandoc calls the format. nil: It can't read or write it.
--: PandocFormat = { reader_name = Optional(String), writer_name = Optional(String), style_format_ids = List(String), has_contents = Boolean, has_numbered_headings = Boolean }
local PANDOC_FORMAT_BY_ID = {
	markdown = { reader_name = "markdown-smart", writer_name = "markdown-smart-simple_tables-multiline_tables-grid_tables", style_format_ids = {}, has_contents = true, has_numbered_headings = false },
	html = { reader_name = "html", writer_name = "html", style_format_ids = { "css", "template" }, has_contents = true, has_numbered_headings = true },
	docx = { reader_name = "docx+citations", writer_name = "docx", style_format_ids = { "docx" }, has_contents = true, has_numbered_headings = true },
	odt = { reader_name = "odt", writer_name = "odt", style_format_ids = { "odt" }, has_contents = true, has_numbered_headings = false },
	pptx = { reader_name = nil, writer_name = "pptx", style_format_ids = { "pptx" }, has_contents = true, has_numbered_headings = false },
	epub = { reader_name = "epub", writer_name = "epub", style_format_ids = {}, has_contents = true, has_numbered_headings = true },
	pdf = { reader_name = nil, writer_name = "pdf", style_format_ids = { "template" }, has_contents = true, has_numbered_headings = true },
	typst = { reader_name = "typst", writer_name = "typst", style_format_ids = { "template" }, has_contents = true, has_numbered_headings = true },
	latex = { reader_name = "latex", writer_name = "latex", style_format_ids = { "template" }, has_contents = true, has_numbered_headings = true },
	plain = { reader_name = nil, writer_name = "plain", style_format_ids = {}, has_contents = true, has_numbered_headings = false },
	rst = { reader_name = "rst", writer_name = "rst", style_format_ids = {}, has_contents = true, has_numbered_headings = false },
	rtf = { reader_name = "rtf", writer_name = "rtf", style_format_ids = {}, has_contents = true, has_numbered_headings = false },
	org = { reader_name = "org", writer_name = "org", style_format_ids = {}, has_contents = false, has_numbered_headings = false },
	mediawiki = { reader_name = "mediawiki", writer_name = "mediawiki", style_format_ids = {}, has_contents = false, has_numbered_headings = false },
	dokuwiki = { reader_name = "dokuwiki", writer_name = "dokuwiki", style_format_ids = {}, has_contents = false, has_numbered_headings = false },
	textile = { reader_name = "textile", writer_name = "textile", style_format_ids = {}, has_contents = false, has_numbered_headings = false },
	ipynb = { reader_name = "ipynb", writer_name = "ipynb", style_format_ids = {}, has_contents = false, has_numbered_headings = false },
	docbook = { reader_name = "docbook", writer_name = "docbook", style_format_ids = {}, has_contents = false, has_numbered_headings = false },
	jats = { reader_name = "jats", writer_name = "jats", style_format_ids = {}, has_contents = false, has_numbered_headings = false },
	asciidoc = { reader_name = nil, writer_name = "asciidoc", style_format_ids = {}, has_contents = false, has_numbered_headings = false },
	man = { reader_name = "man", writer_name = "man", style_format_ids = {}, has_contents = false, has_numbered_headings = false },
	fb2 = { reader_name = "fb2", writer_name = "fb2", style_format_ids = {}, has_contents = false, has_numbered_headings = false },
}
--: is(PANDOC_FORMAT_BY_ID, Map(String, PandocFormat))
local FORMATS_WITH_IMAGES_INSIDE = { docx = true, odt = true, epub = true, ipynb = true, fb2 = true, rtf = true } --: is(FORMATS_WITH_IMAGES_INSIDE, Set(String))
local FORMATS_NEEDING_IMAGES_INSIDE = { docx = true, odt = true, epub = true, pptx = true, pdf = true, fb2 = true, rtf = true } --: is(FORMATS_NEEDING_IMAGES_INSIDE, Set(String))
local FORMATS_WITH_SUGGESTIONS = { docx = true, markdown = true } --: is(FORMATS_WITH_SUGGESTIONS, Set(String))
-- A text with variables that pandoc fills in (https://pandoc.org/MANUAL.html#templates).
M.TEMPLATE = { name = "template of pandoc", file_extension = "template" } --: is(M.TEMPLATE, documents.DocumentFormat)

local function list_formats(is_wanted)
	--: is(is_wanted, Function({ PandocFormat }, { Boolean }))
	--: returns(List(documents.DocumentFormat))
	local ids, matching_formats = {}, {}
	--: is(ids, List(String)); is(matching_formats, List(documents.DocumentFormat))
	for id, pandoc_format in pairs(PANDOC_FORMAT_BY_ID) do if is_wanted(pandoc_format) then ids[#ids + 1] = id end end
	table.sort(ids)
	for i, id in ipairs(ids) do matching_formats[i] = formats[id] end
	return matching_formats
end
local function find_pandoc_format(format)
	--: is(format, documents.DocumentFormat)
	--: returns(Optional(PandocFormat), String)
	for id, pandoc_format in pairs(PANDOC_FORMAT_BY_ID) do
		local document_format = formats[id]
		if document_format and document_format.name == format.name then return pandoc_format, id end
	end
	return nil, ""
end

local function create_command_queue(options)
	--: is(options, PandocOptions)
	--: returns(command_queue.Runner)
	return command_queue.new({ event_loop = options.event_loop, program = options.program, working_directory = options.working_directory.path_capability, environment = {}, is_busy_message = function() return false end })
end

-- Error messages can be seen by others, and pandoc quotes the document in its own. Keeps only the position.
local function hide_document_text(on_error)
	--: is(on_error, Function({ results.ErrorResult }, {}))
	--: returns(Function({ results.ErrorResult }, {}))
	return function(error_result)
		--: is(error_result, results.ErrorResult)
		if error_result.discriminator ~= "failed" then return on_error(error_result) end
		local position_text = error_result.error_message:match("%(line %d+, column %d+%)")
		on_error(results.failed("pandoc can't do this" .. (position_text and " " .. position_text or "")))
	end
end

local function add_warnings(error_output, data_losses)
	--: is(error_output, String); is(data_losses, List(results.DataLoss))
	--: returns()
	for line in (error_output .. "\n["):gmatch("%[WARNING%]%s*(.-)%s*%f[%[]") do
		-- These warnings aren't about lost content.
		if not line:find("nonempty <title>", 1, true) and not line:find("^Deprecated") then data_losses[#data_losses + 1] = { lost_item_description = "something", identifying_content = line:gsub("%s*\n%s*", " "), reason = "pandoc warns of it" } end
	end
end

local function parse_with_pandoc(queue, operation_sequence, reader_name, content, extra_arguments, callback, on_done)
	--: is(queue, command_queue.Runner); is(operation_sequence, results.OperationSequence); is(reader_name, String); is(content, String); is(extra_arguments, List(pandoc_command.OfPandoc)); is(callback, Function({ results.ErrorResult }, {}))
	--: is(on_done, Function({ pandoc_tree.PandocDocument, String, String }, {}))
	--: returns()
	local arguments = { pandoc.sandbox(nil), pandoc.from(reader_name), pandoc.to("json"), pandoc.track_changes("all") }
	--: is(arguments, List(pandoc_command.OfPandoc))
	for _, argument in ipairs(extra_arguments) do arguments[#arguments + 1] = argument end
	command_queue.ask(queue, operation_sequence, pandoc.call(arguments), { has_side_effects = false, input = content }, hide_document_text(callback), function(output, error_output)
		local pandoc_document, error_message = pandoc_tree.parse(output)
		if not pandoc_document then return callback(results.failed(error_message or "")) end
		on_done(pandoc_document, error_output, output)
	end)
end

function M.create_reader(options)
	--: is(options, PandocOptions)
	--: returns(documents.DocumentReader)
	local queue = create_command_queue(options)
	return { supported_formats = list_formats(function(pandoc_format) return pandoc_format.reader_name ~= nil end), read_document = function(serialized_document, callback)
		--: is(serialized_document, documents.SerializedDocument)
		--: is(callback, results.ResultCallback(results.WithDataLosses(documents.Document)))
		local pandoc_format = find_pandoc_format(serialized_document.format)
		local reader_name = pandoc_format and pandoc_format.reader_name
		if not reader_name then return results.deliver_later(options.event_loop, callback, results.failed(serialized_document.format.name .. " can't be read here")) end
		return command_queue.queued(queue, function(operation_sequence, on_finished)
			--: is(operation_sequence, results.OperationSequence); is(on_finished, results.ResultCallback(results.WithDataLosses(documents.Document)))
			parse_with_pandoc(queue, operation_sequence, reader_name, serialized_document.content, {}, on_finished, function(pandoc_document, error_output)
				local data_losses = {}
				--: is(data_losses, List(results.DataLoss))
				add_warnings(error_output, data_losses)
				local document = { format = serialized_document.format, content = serialized_document.content, title = pandoc_document.title, author_names = pandoc_document.author_names, blocks = pandoc_document.blocks, create_changed_document = nil, suggest_changes = nil, read_embedded_image = nil, find_source_range = nil, link_targets = nil }
				--: is(document, documents.Document)
				on_finished(results.success_with_data_losses(document, data_losses))
			end)
		end, callback)
	end }
end

function M.create_writer(serialize_pandoc_document, options)
	--: is(serialize_pandoc_document, pandoc_tree.PandocDocumentSerializer)
	--: is(options, PandocOptions)
	--: returns(documents.DocumentWriter)
	local queue = create_command_queue(options)
	return { supported_formats = list_formats(function(pandoc_format) return pandoc_format.writer_name ~= nil and pandoc_format.writer_name ~= "pdf" end), write_document = function(new_document, callback)
		--: is(new_document, documents.NewDocument)
		--: is(callback, results.ResultCallback(results.WithDataLosses(String)))
		local pandoc_format = find_pandoc_format(new_document.format)
		local writer_name = pandoc_format and pandoc_format.writer_name
		if not writer_name or writer_name == "pdf" then return results.deliver_later(options.event_loop, callback, results.failed(new_document.format.name .. " can't be written here")) end
		return command_queue.queued(queue, function(operation_sequence, on_finished)
			--: is(operation_sequence, results.OperationSequence); is(on_finished, results.ResultCallback(results.WithDataLosses(String)))
			local data_losses = {}
			--: is(data_losses, List(results.DataLoss))
			local text = serialize_pandoc_document(new_document.blocks, new_document.title, nested_markup.create_data_loss_collecting_callback(data_losses))
			command_queue.ask(queue, operation_sequence, pandoc.call({ pandoc.sandbox(nil), pandoc.from("json"), pandoc.to(writer_name), pandoc.standalone(), pandoc.wrap("none"), pandoc.raw("--output=-") }), { has_side_effects = false, input = text }, hide_document_text(on_finished), function(output, error_output)
				add_warnings(error_output, data_losses)
				local reader_name = pandoc_format and pandoc_format.reader_name
				if not reader_name then return on_finished(results.success_with_data_losses(output, data_losses)) end
				-- pandoc doesn't say what it leaves out.
				parse_with_pandoc(queue, operation_sequence, reader_name, output, {}, on_finished, function(written_document)
					for _, data_loss in ipairs(document_diff.find_data_losses(new_document.blocks, written_document.blocks)) do data_losses[#data_losses + 1] = data_loss end
					on_finished(results.success_with_data_losses(output, data_losses))
				end)
			end)
		end, callback)
	end }
end

local MEDIA_TYPE_BY_EXTENSION = { png = "image/png", jpg = "image/jpeg", jpeg = "image/jpeg", gif = "image/gif", svg = "image/svg+xml", webp = "image/webp" } --: is(MEDIA_TYPE_BY_EXTENSION, Map(String, String))

-- path_from_working_directory: The same folder as seen from where pandoc runs.
--: ImageDirectory = { folder = folders.Folder, path = String, path_from_working_directory = String }
-- Embeds the images that the tree only names, as data URLs, or as files in image_directory if there is one. An image that can't be read
-- becomes its alt text and a data loss.
local function embed_images(document_tree, folder, image_directory, operation_sequence, data_losses, on_error, on_done)
	--: is(document_tree, json.Json); is(folder, Optional(folders.Folder)); is(image_directory, Optional(ImageDirectory)); is(operation_sequence, results.OperationSequence); is(data_losses, List(results.DataLoss)); is(on_error, Function({ results.ErrorResult }, {})); is(on_done, Function({ json.Json }, {}))
	--: returns()
	local image_nodes = pandoc_tree.list_image_nodes(document_tree)
	local function embed_image(image_index)
		--: is(image_index, Number)
		--: returns()
		local image_node = image_nodes[image_index]
		if not image_node then return on_done(document_tree) end
		local image_fields = json_schema.items_from_json(image_node.c) or {}
		local link_target = json_schema.items_from_json(image_fields[3]) or {}
		local destination = json_schema.text_from_json(link_target[1]) or ""
		if destination:find("^data:") then return embed_image(image_index + 1) end
		local function set_destination(new_destination)
			--: is(new_destination, String)
			--: returns()
			image_node.c = { discriminator = "list", items = { image_fields[1] or "", image_fields[2] or "", { discriminator = "list", items = { new_destination, link_target[2] or "" } } } }
			embed_image(image_index + 1)
		end
		if image_directory and destination:sub(1, #image_directory.path) == image_directory.path then return set_destination(image_directory.path_from_working_directory .. destination:sub(#image_directory.path + 1)) end
		local function replace_with_text(error_message)
			--: is(error_message, String)
			--: returns()
			data_losses[#data_losses + 1] = { lost_item_description = "a picture", identifying_content = destination, reason = error_message }
			image_node.t = "Span"
			image_node.c = { discriminator = "list", items = { image_fields[1] or "", image_fields[2] or "" } }
			embed_image(image_index + 1)
		end
		local path = destination:gsub("%%(%x%x)", function(digits) return string.char(tonumber(digits, 16) or 0) end)
		local media_type = MEDIA_TYPE_BY_EXTENSION[(path:match("%.(%w+)$") or ""):lower()]
		if destination:find("^%a[%w+.%-]+:") then return replace_with_text("nothing is fetched from elsewhere") end
		if not folder then return replace_with_text("nobody said where it is") end
		if not media_type then return replace_with_text("this isn't a kind of picture that is known here") end
		local path_parts = {}
		--: is(path_parts, List(String))
		for path_part in path:gmatch("[^/]+") do if path_part ~= "." then path_parts[#path_parts + 1] = path_part end end
		local function find_image(current_folder, part_index)
			--: is(current_folder, folders.Folder); is(part_index, Number)
			--: returns()
			local name = path_parts[part_index] or ""
			if path:find("^/") or folders.find_name_error(name) then return replace_with_text("it isn't in the folder that was handed over") end
			operation_sequence.set_current_operation(folders.get_entry_by_name(current_folder, name, function(entry_result)
				if entry_result.discriminator == "stopped" then return on_error(entry_result) end
				if entry_result.discriminator ~= "done" then return replace_with_text(results.error_message_from_result(entry_result)) end
				local entry = entry_result.value
				if entry.discriminator == "folder" and part_index < #path_parts then return find_image(entry, part_index + 1) end
				if entry.discriminator ~= "file" or part_index < #path_parts then return replace_with_text("it isn't a file") end
				operation_sequence.set_current_operation(entry.file.read(function(reading_result)
					if reading_result.discriminator == "stopped" then return on_error(reading_result) end
					if reading_result.discriminator ~= "done" then return replace_with_text(results.error_message_from_result(reading_result)) end
					if image_directory then
						local image_name = "picture-" .. image_index .. "." .. (path:match("%.(%w+)$") or "")
						local add_file = image_directory.folder.add_file
						if not add_file then return replace_with_text("there is no place to work in") end
						return operation_sequence.set_current_operation(add_file({ name = image_name, content = reading_result.value }, function(adding_result)
							if adding_result.discriminator ~= "done" then return on_error(adding_result) end
							set_destination(image_directory.path_from_working_directory .. image_name)
						end))
					end
					set_destination("data:" .. media_type .. ";base64," .. hash.base64_from_bytes(reading_result.value))
				end))
			end))
		end
		find_image(folder, 1)
	end
	embed_image(1)
end

-- Citations that are written out aren't lost.
local function remove_citations(blocks)
	--: is(blocks, List(documents.DocumentBlock))
	--: returns()
	for _, block in ipairs(documents.list_text_blocks(blocks)) do
		local other_marks = {}
		--: is(other_marks, List(documents.InlineMark))
		for _, mark in ipairs(block.marks) do if mark.discriminator == "citation" then continue else other_marks[#other_marks + 1] = mark end end
		block.marks = other_marks
	end
end

function M.create_converter(options)
	--: is(options, PandocOptions)
	--: returns(document_converter.DocumentConverter)
	local queue, conversion_targets, typst_path = create_command_queue(options), {}, options.typst_path
	--: is(conversion_targets, List(document_converter.ConversionTarget))
	for _, format in ipairs(list_formats(function(pandoc_format) return pandoc_format.writer_name ~= nil and (pandoc_format.writer_name ~= "pdf" or typst_path ~= nil) end)) do
		local pandoc_format = find_pandoc_format(format)
		local style_formats = {}
		--: is(style_formats, List(documents.DocumentFormat))
		for i, id in ipairs(pandoc_format and pandoc_format.style_format_ids or {}) do style_formats[i] = id == "template" and M.TEMPLATE or formats[id] or M.TEMPLATE end
		conversion_targets[#conversion_targets + 1] = { format = format, supported_style_formats = style_formats, has_contents = pandoc_format ~= nil and pandoc_format.has_contents, has_numbered_headings = pandoc_format ~= nil and pandoc_format.has_numbered_headings, has_written_out_citations = true, supports_image_folder = true }
	end
	local finished_converter = nil
	--: is(finished_converter, Optional(document_converter.DocumentConverter))
	local new_converter = { source_formats = list_formats(function(pandoc_format) return pandoc_format.reader_name ~= nil end), targets = conversion_targets, convert = function(request, callback)
		--: is(request, document_converter.ConversionRequest)
		--: is(callback, results.ResultCallback(results.WithDataLosses(document_converter.ConvertedDocument)))
		local error_message = finished_converter and document_converter.find_request_error(finished_converter, request)
		local source_format, source_id = find_pandoc_format(request.original.format)
		local target_format, target_id = find_pandoc_format(request.target.format)
		local reader_name, writer_name = source_format and source_format.reader_name, target_format and target_format.writer_name
		if error_message or not reader_name or not writer_name then return results.deliver_later(options.event_loop, callback, results.failed(error_message or "this can't be converted here")) end
		return command_queue.queued(queue, function(operation_sequence, on_finished)
			--: is(operation_sequence, results.OperationSequence); is(on_finished, results.ResultCallback(results.WithDataLosses(document_converter.ConvertedDocument)))
			local content_by_name, style_document, citation_options = {}, request.style_document, request.citation_options
			--: is(content_by_name, Map(String, String))
			if style_document then
				content_by_name["look." .. style_document.format.file_extension] = style_document.content
				-- With --sandbox, pandoc doesn't read style sheets, so this one is included in the head of the page.
				if style_document.format.file_extension == "css" then content_by_name["look.css"] = "<style>\n" .. style_document.content:gsub("</", "<\\/") .. "\n</style>\n" end
			end
			if citation_options then
				content_by_name["entries.bib"] = citation_options.bibtex_entries
				if citation_options.csl_style then content_by_name["style.csl"] = citation_options.csl_style end
			end
			temporary_files.run_with_files(options.working_directory, content_by_name, operation_sequence, on_finished, function(folder, path_capability, finish)
				--: is(folder, folders.Folder); is(path_capability, path_capabilities.PathCapability); is(finish, Function({ results.Result(results.WithDataLosses(document_converter.ConvertedDocument)) }, {}))
				local citation_arguments, data_losses = {}, {}
				--: is(citation_arguments, List(pandoc_command.OfPandoc)); is(data_losses, List(results.DataLoss))
				local bibliography_path, csl_path = path_capability.create_child("entries.bib"), path_capability.create_child("style.csl")
				if citation_options and bibliography_path then
					citation_arguments[1], citation_arguments[2] = pandoc.citeproc(), pandoc.bibliography(bibliography_path)
					if citation_options.csl_style and csl_path then citation_arguments[3] = pandoc.csl(csl_path) end
				end
				-- PDFs are made with Typst, which fails for a citation that isn't in a bibliography. Without the extension, citations stay plain text.
				local pdf_path = target_id == "pdf" and path_capability.create_child("made.pdf") or nil
				local arguments = { pandoc.sandbox(nil), pandoc.from(reader_name), pandoc.to(target_id == "pdf" and "typst-citations" or writer_name), pandoc.standalone(), pandoc.wrap("none"), pdf_path and pandoc.output(pdf_path) or pandoc.raw("--output=-"), pandoc.track_changes(source_id == "docx" and FORMATS_WITH_SUGGESTIONS[target_id] and "all" or "accept") }
				--: is(arguments, List(pandoc_command.OfPandoc))
				for _, argument in ipairs(citation_arguments) do arguments[#arguments + 1] = argument end
				if request.title then arguments[#arguments + 1] = pandoc.metadata("title=" .. request.title) end
				if request.has_contents then arguments[#arguments + 1] = pandoc.toc(nil) end
				if request.has_numbered_headings then arguments[#arguments + 1] = pandoc.number_sections(nil) end
				if target_id == "html" then
					arguments[#arguments + 1] = pandoc.embed_resources(nil)
					arguments[#arguments + 1] = pandoc.mathml()
				end
				if target_id == "pdf" and typst_path then
					arguments[#arguments + 1] = pandoc.pdf_engine(typst_path)
					-- Typst fails without a font name. This font is built into it.
					arguments[#arguments + 1] = pandoc.variable("mainfont:Libertinus Serif")
				end
				local style_document_path = style_document and path_capability.create_child("look." .. style_document.format.file_extension)
				if style_document and style_document_path then
					if style_document.format.name == M.TEMPLATE.name then arguments[#arguments + 1] = pandoc.template(style_document_path.path)
					elseif style_document.format.file_extension == "css" then arguments[#arguments + 1] = pandoc.include_in_header(style_document_path.path)
					else arguments[#arguments + 1] = pandoc.reference_doc(style_document_path.path) end
				end
				parse_with_pandoc(queue, operation_sequence, reader_name, request.original.content, citation_arguments, finish, function(original_document, reading_error_output, tree_json)
					if citation_options then remove_citations(original_document.blocks) end
					local function compare_with_original(converted_document)
						--: is(converted_document, document_converter.ConvertedDocument)
						--: returns()
						local comparison_reader, target_reader_name = options.comparison_reader, target_format and target_format.reader_name
						local function finish_without_comparison(error_result)
							--: is(error_result, results.ErrorResult)
							--: returns()
							document_converter.finish_conversion_without_comparison(error_result, converted_document, data_losses, finish)
						end
						if comparison_reader and not citation_options and documents.find_format_by_name(comparison_reader.supported_formats, request.original.format.name) and documents.find_format_by_name(comparison_reader.supported_formats, converted_document.format.name) then
							return document_converter.finish_conversion_by_reading_both_documents(comparison_reader, request.original, converted_document, data_losses, operation_sequence, finish)
						end
						if not target_reader_name then return finish(results.success_with_data_losses(converted_document, data_losses)) end
						parse_with_pandoc(queue, operation_sequence, target_reader_name, converted_document.content, {}, finish_without_comparison, function(converted_tree_document) document_converter.finish_conversion_with_document_differences(original_document.blocks, converted_tree_document.blocks, converted_document, data_losses, finish) end)
					end
					local function run_conversion(input)
						--: is(input, String)
						--: returns()
						command_queue.ask(queue, operation_sequence, pandoc.call(arguments), { has_side_effects = false, input = input }, hide_document_text(finish), function(content, error_output)
							add_warnings(citation_options and error_output or reading_error_output .. error_output, data_losses)
							if pdf_path then
								for _, block in ipairs(documents.list_text_blocks(original_document.blocks)) do
									for _, mark in ipairs(block.marks) do
										if mark.discriminator == "citation" then for _, cited_source in ipairs(mark.cited_sources) do data_losses[#data_losses + 1] = { lost_item_description = "that something is cited", identifying_content = cited_source.key, reason = "no list of what is cited was handed over, so it's only a text" } end
										elseif mark.discriminator == "insertion" or mark.discriminator == "deletion" then data_losses[#data_losses + 1] = { lost_item_description = "that something is only suggested", identifying_content = block.text:sub(mark.start_byte + 1, mark.end_byte), reason = "in the PDF it's as if it were accepted" }
										elseif mark.discriminator == "comment" then data_losses[#data_losses + 1] = { lost_item_description = "a comment", identifying_content = mark.text, reason = "pandoc puts none into a PDF" }
										else continue end
									end
								end
								return temporary_files.read_file(folder, "made.pdf", operation_sequence, finish, function(pdf_content) compare_with_original({ content = pdf_content, format = request.target.format, is_compared = false }) end)
							end
							compare_with_original({ content = content, format = request.target.format, is_compared = false })
						end)
					end
					if FORMATS_WITH_IMAGES_INSIDE[source_id] and target_id ~= "pdf" or not FORMATS_NEEDING_IMAGES_INSIDE[target_id] and not request.image_folder then return run_conversion(request.original.content) end
					-- Newer versions of Typst don't know what this version of pandoc writes for a data URL, so images are files.
					local image_directory = nil
					--: is(image_directory, Optional(ImageDirectory))
					if target_id == "pdf" then image_directory = { folder = folder, path = path_capability.path .. "/", path_from_working_directory = (path_capability.path:match("[^/]+$") or "") .. "/" } end
					local function convert_tree(serialized_tree)
						--: is(serialized_tree, String)
						--: returns()
						local document_tree, json_error = json.parse(serialized_tree, pandoc_tree.MAX_JSON_DEPTH)
						if not document_tree then return finish(results.failed(json_error or "")) end
						embed_images(document_tree, request.image_folder, image_directory, operation_sequence, data_losses, finish, function(tree_with_images)
							arguments[2] = pandoc.from("json")
							run_conversion(json.serialize(tree_with_images))
						end)
					end
					local media_path = path_capability.create_child("media")
					if not FORMATS_WITH_IMAGES_INSIDE[source_id] or not media_path then return convert_tree(tree_json) end
					-- With --sandbox, pandoc doesn't pass the images inside a document to Typst.
					local extraction_arguments = { pandoc.sandbox(nil), pandoc.from(reader_name), pandoc.to("json"), pandoc.track_changes("accept"), pandoc.extract_media(media_path) }
					--: is(extraction_arguments, List(pandoc_command.OfPandoc))
					command_queue.ask(queue, operation_sequence, pandoc.call(extraction_arguments), { has_side_effects = false, input = request.original.content }, hide_document_text(finish), function(output) convert_tree(output) end)
				end)
			end)
		end, callback)
	end }
	--: is(new_converter, document_converter.DocumentConverter)
	finished_converter = new_converter
	return new_converter
end

return M
