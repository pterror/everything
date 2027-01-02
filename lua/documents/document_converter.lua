-- Converts documents from one format to another. create_converter combines a reader and a writer; documents.pandoc and
-- documents.libreoffice call other programs.
local document_diff = require("documents.document_diff")
local documents = require("documents.document")
local folders = require("folders.folder")
local results = require("results")

local M = {}

-- supported_style_formats: The formats of a style_document in a request: other documents of the target format, style sheets or templates.
-- The other fields say which options of a request the converter supports.
--: ConversionTarget = { format = documents.DocumentFormat, supported_style_formats = List(documents.DocumentFormat), has_contents = Boolean, has_numbered_headings = Boolean, has_written_out_citations = Boolean, supports_image_folder = Boolean }
-- Writes out the citations and adds a bibliography at the end. csl_style: In CSL (citationstyles.org). nil: The converter's default style.
--: CitationOptions = { bibtex_entries = results.Content(String), csl_style = Optional(String) }
-- A request with an option that the target doesn't support fails.
-- title: nil: The title of the original. style_document: Supplies styles or a template, not text.
-- image_folder: Image addresses in a document such as Markdown are relative to it. Nothing outside it is read, and nothing is fetched. nil:
-- Images that have to be inside the new document are lost.
--: ConversionRequest = { original = documents.SerializedDocument, target = ConversionTarget, title = Optional(results.Content(String)), style_document = Optional(documents.SerializedDocument), has_contents = Boolean, has_numbered_headings = Boolean, citation_options = Optional(CitationOptions), image_folder = Optional(folders.Folder) }
-- is_compared: The new document was read again and compared with the original, so the data losses include everything that
-- document_diff.find_data_losses can find. If false, more can be missing than they say, as in a PDF.
--: ConvertedDocument = { content = results.Content(String), format = documents.DocumentFormat, is_compared = Boolean }
-- Converts each source format to each target.
local DocumentConverter = {} --: is_interface(DocumentConverter)
DocumentConverter.source_formats = {} --: is_interface_field(DocumentConverter.source_formats, List(documents.DocumentFormat))
DocumentConverter.targets = {} --: is_interface_field(DocumentConverter.targets, List(ConversionTarget))
function DocumentConverter.convert(conversion_request, on_document_converted)
	--: is(conversion_request, ConversionRequest)
	--: is(on_document_converted, results.ResultCallback(results.WithDataLosses(ConvertedDocument)))
	--: returns(results.Operation)
end

function M.find_target(converter, format)
	--: is(converter, DocumentConverter); is(format, documents.DocumentFormat)
	--: returns(Optional(ConversionTarget))
	for _, target in ipairs(converter.targets) do if target.format.name == format.name then return target end end
	return nil
end
function M.can_read_format(converter, format)
	--: is(converter, DocumentConverter); is(format, documents.DocumentFormat)
	--: returns(Boolean)
	return documents.find_format_by_name(converter.source_formats, format.name) ~= nil
end

-- Returns why the converter can't fulfill the request, or nil. For implementations of DocumentConverter.
function M.find_request_error(converter, request)
	--: is(converter, DocumentConverter); is(request, ConversionRequest)
	--: returns(Optional(String))
	local source_format, target, style_document = request.original.format, M.find_target(converter, request.target.format), request.style_document
	if not M.can_read_format(converter, source_format) then return source_format.name .. " can't be read here" end
	if not target then return request.target.format.name .. " can't be made here" end
	if style_document and not documents.find_format_by_name(target.supported_style_formats, style_document.format.name) then return ("the look of %s can't come from %s here"):format(target.format.name, style_document.format.name) end
	if request.has_contents and not target.has_contents then return "a table of contents can't be made here" end
	if request.has_numbered_headings and not target.has_numbered_headings then return "headings can't be numbered here" end
	if request.citation_options and not target.has_written_out_citations then return "citations can't be written out here" end
	if request.image_folder and not target.supports_image_folder then return "pictures can't be handed over here" end
	return nil
end

-- For a converter that compares what it made with the original, to say what was lost. All end the conversion by calling finish.
function M.finish_conversion_with_document_differences(original_blocks, converted_blocks, converted_document, data_losses, finish)
	--: is(original_blocks, List(documents.DocumentBlock)); is(converted_blocks, List(documents.DocumentBlock))
	--: is(converted_document, ConvertedDocument); is(data_losses, List(results.DataLoss)); is(finish, Function({ results.Result(results.WithDataLosses(ConvertedDocument)) }, {}))
	--: returns()
	for _, data_loss in ipairs(document_diff.find_data_losses(original_blocks, converted_blocks)) do data_losses[#data_losses + 1] = data_loss end
	converted_document.is_compared = true
	finish(results.success_with_data_losses(converted_document, data_losses))
end
-- error_result: why one of the two couldn't be read. The conversion still succeeded unless it was stopped.
function M.finish_conversion_without_comparison(error_result, converted_document, data_losses, finish)
	--: is(error_result, results.ErrorResult); is(converted_document, ConvertedDocument); is(data_losses, List(results.DataLoss)); is(finish, Function({ results.Result(results.WithDataLosses(ConvertedDocument)) }, {}))
	--: returns()
	if error_result.discriminator == "stopped" then return finish(error_result) end
	finish(results.success_with_data_losses(converted_document, data_losses))
end
-- comparison_reader: reads the format of the original and that of the converted document.
function M.finish_conversion_by_reading_both_documents(comparison_reader, original, converted_document, data_losses, operation_sequence, finish)
	--: is(comparison_reader, documents.DocumentReader); is(original, documents.SerializedDocument); is(converted_document, ConvertedDocument); is(data_losses, List(results.DataLoss))
	--: is(operation_sequence, results.OperationSequence); is(finish, Function({ results.Result(results.WithDataLosses(ConvertedDocument)) }, {}))
	--: returns()
	operation_sequence.set_current_operation(comparison_reader.read_document(original, function(original_result)
		if original_result.discriminator ~= "done" then return M.finish_conversion_without_comparison(original_result, converted_document, data_losses, finish) end
		operation_sequence.set_current_operation(comparison_reader.read_document({ content = converted_document.content, format = converted_document.format }, function(converted_result)
			if converted_result.discriminator ~= "done" then return M.finish_conversion_without_comparison(converted_result, converted_document, data_losses, finish) end
			M.finish_conversion_with_document_differences(original_result.value.value.blocks, converted_result.value.value.blocks, converted_document, data_losses, finish)
		end))
	end))
end

function M.create_converter(event_loop, reader, writer)
	--: is(event_loop, results.EventLoop); is(reader, documents.DocumentReader); is(writer, documents.DocumentWriter)
	--: returns(DocumentConverter)
	local targets = {}
	--: is(targets, List(ConversionTarget))
	for i, format in ipairs(writer.supported_formats) do targets[i] = { format = format, supported_style_formats = {}, has_contents = false, has_numbered_headings = false, has_written_out_citations = false, supports_image_folder = false } end
	local finished_converter = nil
	--: is(finished_converter, Optional(DocumentConverter))
	local converter = { source_formats = reader.supported_formats, targets = targets, convert = function(request, callback)
		--: is(request, ConversionRequest)
		--: is(callback, results.ResultCallback(results.WithDataLosses(ConvertedDocument)))
		local error_message = finished_converter and M.find_request_error(finished_converter, request)
		if error_message then return results.deliver_later(event_loop, callback, results.failed(error_message)) end
		local operation_sequence = results.create_operation_sequence()
		operation_sequence.set_current_operation(reader.read_document(request.original, function(reading_result)
			if reading_result.discriminator ~= "done" then return callback(reading_result) end
			local original_document = reading_result.value.value
			operation_sequence.set_current_operation(writer.write_document({ format = request.target.format, title = request.title or original_document.title, blocks = original_document.blocks }, function(writing_result)
				if writing_result.discriminator ~= "done" then return callback(writing_result) end
				local data_losses, content = {}, writing_result.value.value
				--: is(data_losses, List(results.DataLoss))
				for _, data_loss in ipairs(reading_result.value.data_losses) do data_losses[#data_losses + 1] = data_loss end
				for _, data_loss in ipairs(writing_result.value.data_losses) do data_losses[#data_losses + 1] = data_loss end
				if original_document.read_embedded_image then
					for _, block in ipairs(documents.list_text_blocks(original_document.blocks)) do
						for _, mark in ipairs(block.marks) do if mark.discriminator == "image" and not mark.destination:find("^%a+:") then data_losses[#data_losses + 1] = { lost_item_description = "a picture", identifying_content = mark.destination, reason = "only its address is in the new document" } else continue end end
					end
				end
				local format = documents.find_format_by_name(reader.supported_formats, request.target.format.name)
				-- The reader can't read the new format.
				if not format then
					local converted_document = { content = content, format = request.target.format, is_compared = false } --: is(converted_document, ConvertedDocument)
					return callback(results.success_with_data_losses(converted_document, data_losses))
				end
				operation_sequence.set_current_operation(reader.read_document({ content = content, format = format }, function(reading_again_result)
					if reading_again_result.discriminator == "stopped" then return callback(reading_again_result) end
					local converted_document = { content = content, format = request.target.format, is_compared = false } --: is(converted_document, ConvertedDocument)
					if reading_again_result.discriminator ~= "done" then return callback(results.success_with_data_losses(converted_document, data_losses)) end
					for _, data_loss in ipairs(document_diff.find_data_losses(original_document.blocks, reading_again_result.value.value.blocks)) do data_losses[#data_losses + 1] = data_loss end
					converted_document.is_compared = true
					callback(results.success_with_data_losses(converted_document, data_losses))
				end))
			end))
		end))
		return operation_sequence.operation
	end }
	--: is(converter, DocumentConverter)
	finished_converter = converter
	return converter
end

M.DocumentConverter = DocumentConverter
M.document_converter_function_effects = {
	[DocumentConverter.convert] = { changes_nothing_observable = true },
}
--: is(M.document_converter_function_effects, Map(InterfaceMember, results.InterfaceFunctionEffects))

return M
