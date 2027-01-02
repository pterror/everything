-- Converts files of Word, Excel and PowerPoint and similar formats with LibreOffice, without a window. PDFs look as they do in LibreOffice.
--
-- LibreOffice doesn't say what it leaves out. A document can name other files and web addresses, and whether LibreOffice loads them depends
-- on its version and settings (26.8 loads neither when converting). So nothing is converted unless the program is sandboxed: it gets no
-- network and only the files in the working directory, which should contain nothing else.
local commands = require("commands.process_runner")
local document_diff = require("documents.document_diff")
local document_converter = require("documents.document_converter")
local documents = require("documents.document")
local formats = require("documents.formats")
local folders = require("folders.folder")
local soffice_command = require("commands.made.soffice")
local path_capabilities = require("commands.path_capabilities")
local results = require("results")
local command_queue = require("repositories.command_queue")
local temporary_files = require("documents.temporary_files")

local soffice = soffice_command.itself
local M = {}

-- First bytes by file extension. LibreOffice reads a file whose content doesn't match its name as plain text.
local SIGNATURES = { docx = "PK", odt = "PK", xlsx = "PK", ods = "PK", pptx = "PK", odp = "PK", doc = "\208\207\17\224", rtf = "{\\rtf" } --: is(SIGNATURES, Map(String, String))

-- program: soffice. working_directory: Also has its settings while it runs, so it never uses the user's.
-- comparison_reader: Reads the original and the new document to compare them. Without one that can read both formats, is_compared is false.
--: LibreOfficeOptions = { event_loop = results.EventLoop, program = commands.Program, working_directory = temporary_files.WorkingDirectory, comparison_reader = Optional(documents.DocumentReader) }

-- For extensions that aren't enough to choose the filter. CSV: commas, quotation marks, UTF-8, from the first row.
local EXPORT_FILTERS = { txt = "txt:Text (encoded):UTF8", csv = "csv:Text - txt - csv (StarCalc):44,34,76,1", html = "html:HTML (StarWriter):UTF8" } --: is(EXPORT_FILTERS, Map(String, String))

local function create_converter(options, source_format_ids, target_format_ids, application_option, known_loss_by_extension)
	--: is(options, LibreOfficeOptions); is(source_format_ids, List(String)); is(target_format_ids, List(String)); is(application_option, soffice_command.OfSoffice); is(known_loss_by_extension, Map(String, results.DataLoss))
	--: returns(document_converter.DocumentConverter)
	local runner = command_queue.new({ event_loop = options.event_loop, program = options.program, working_directory = options.working_directory.path_capability, environment = {}, is_busy_message = function() return false end })
	local conversion_targets, source_formats = {}, {}
	--: is(conversion_targets, List(document_converter.ConversionTarget)); is(source_formats, List(documents.DocumentFormat))
	for _, id in ipairs(target_format_ids) do
		local format = formats[id]
		if format then conversion_targets[#conversion_targets + 1] = { format = format, supported_style_formats = {}, has_contents = false, has_numbered_headings = false, has_written_out_citations = false, supports_image_folder = false } end
	end
	for _, id in ipairs(source_format_ids) do source_formats[#source_formats + 1] = formats[id] end
	local finished_converter = nil
	--: is(finished_converter, Optional(document_converter.DocumentConverter))
	local new_converter = { source_formats = source_formats, targets = conversion_targets, convert = function(request, callback)
		--: is(request, document_converter.ConversionRequest)
		--: is(callback, results.ResultCallback(results.WithDataLosses(document_converter.ConvertedDocument)))
		local error_message = finished_converter and document_converter.find_request_error(finished_converter, request)
		if not options.program.is_sandboxed then error_message = "LibreOffice has to be shut in" end
		if request.title then error_message = error_message or "a title can't be given here" end
		local signature = SIGNATURES[request.original.format.file_extension]
		if signature and request.original.content:sub(1, #signature) ~= signature then error_message = error_message or "this isn't " .. request.original.format.name end
		if error_message then return results.deliver_later(options.event_loop, callback, results.failed(error_message)) end
		local original, format = request.original, request.target.format
		return command_queue.queued(runner, function(operation_sequence, on_finished)
			--: is(operation_sequence, results.OperationSequence); is(on_finished, results.ResultCallback(results.WithDataLosses(document_converter.ConvertedDocument)))
			local source_name = "original." .. original.format.file_extension
			local content_by_name = {}
			--: is(content_by_name, Map(String, String))
			content_by_name[source_name] = original.content
			temporary_files.run_with_files(options.working_directory, content_by_name, operation_sequence, on_finished, function(folder, path_capability, finish)
				--: is(folder, folders.Folder); is(path_capability, path_capabilities.PathCapability); is(finish, Function({ results.Result(results.WithDataLosses(document_converter.ConvertedDocument)) }, {}))
				local source_path, output_path = path_capability.create_child(source_name), path_capability.create_child("made")
				if not source_path or not output_path then return finish(results.failed("this place can't be given to a program")) end
				local command_call = soffice.call({ application_option, soffice.headless(), soffice.norestore(), soffice.nolockcheck(), soffice.env_UserInstallation("file://" .. path_capability.path .. "/settings"), soffice.convert_to_(EXPORT_FILTERS[format.file_extension] or format.file_extension), soffice.outdir(), soffice.path(output_path), soffice.path(source_path) })
				-- The variables make it draw without a window and without the graphics card.
				command_queue.ask(runner, operation_sequence, command_call, { has_side_effects = false, environment = { "HOME=" .. path_capability.path, "SAL_DISABLE_OPENCL=1", "SAL_USE_VCLPLUGIN=svp" } }, finish, function(_, error_output)
					operation_sequence.set_current_operation(folder.list(function(listing_result)
						if listing_result.discriminator ~= "done" then return finish(listing_result) end
						local output_folder = nil
						--: is(output_folder, Optional(folders.Folder))
						for _, entry in ipairs(listing_result.value.items) do if entry.discriminator == "folder" then if entry.name == "made" then output_folder = entry end else continue end end
						-- The exit code is 0 even if it couldn't read the file.
						if not output_folder then return finish(results.failed(error_output:match("Error: ([^\n]+)") or "LibreOffice made nothing")) end
						temporary_files.read_file(output_folder, "original." .. format.file_extension, operation_sequence, finish, function(content)
							local converted_document, data_losses, reader = { content = content, format = format, is_compared = false }, {}, options.comparison_reader
							--: is(converted_document, document_converter.ConvertedDocument); is(data_losses, List(results.DataLoss))
							data_losses[1] = known_loss_by_extension[format.file_extension]
							if not reader or not documents.find_format_by_name(reader.supported_formats, original.format.name) or not documents.find_format_by_name(reader.supported_formats, format.name) then return finish(results.success_with_data_losses(converted_document, data_losses)) end
							document_converter.finish_conversion_by_reading_both_documents(reader, original, converted_document, data_losses, operation_sequence, finish)
						end)
					end))
				end)
			end)
		end, callback)
	end }
	--: is(new_converter, document_converter.DocumentConverter)
	finished_converter = new_converter
	return new_converter
end

function M.create_text_converter(options)
	--: is(options, LibreOfficeOptions)
	--: returns(document_converter.DocumentConverter)
	return create_converter(options, { "docx", "odt", "doc", "rtf", "html", "plain" }, { "pdf", "docx", "odt", "doc", "rtf", "html", "epub", "plain" }, soffice.writer(), {})
end
function M.create_spreadsheet_converter(options)
	--: is(options, LibreOfficeOptions)
	--: returns(document_converter.DocumentConverter)
	return create_converter(options, { "xlsx", "ods", "csv" }, { "pdf", "xlsx", "ods", "csv" }, soffice.calc(), { csv = { lost_item_description = "all but the values in the first table", reason = "CSV has no more than that" } })
end
function M.create_presentation_converter(options)
	--: is(options, LibreOfficeOptions)
	--: returns(document_converter.DocumentConverter)
	return create_converter(options, { "pptx", "odp" }, { "pdf", "pptx", "odp" }, soffice.impress(), {})
end

return M
