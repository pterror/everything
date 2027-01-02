-- Creates a ContainerFormat whose content is a read-only collection of ranges of the file, described by properties instead of paths.
local embedded_part_list = require("files.embedded_part_list")
local collections = require("files.collection")
local files = require("files.file")
local container_formats = require("files.container_formats")
local property = require("search.property")
local results = require("results")

--: local Operation = results.Operation
-- list_embedded_parts(operation_sequence, file, size_bytes, on_failed, continuation)
--: EmbeddedPartsFormatOptions = { event_loop = results.EventLoop, name = String, is_recognized = Function({ files.File, results.ResultCallback(Boolean) }, { Operation }), list_embedded_parts = Function({ results.OperationSequence, files.File, Number, Function({ results.ErrorResult }, {}), Function({ embedded_part_list.EmbeddedPartList }, {}) }, {}) }
--: is_data_type(EmbeddedPartsFormatOptions)

return function(options)
	--: is(options, EmbeddedPartsFormatOptions)
	--: returns(container_formats.ContainerFormat)
	local event_loop = options.event_loop
	--: EmbeddedFileOrigin = { outer_file = files.File, from_byte = Number, byte_count = Number }
	local origin_by_file = weak_map() --: is(origin_by_file, Map(files.File, EmbeddedFileOrigin))

	local function embedded_file_from_part(outer_file, part)
		--: is(outer_file, files.File)
		--: is(part, embedded_part_list.EmbeddedPart)
		--: returns(files.File)
		local outer_unpacked_bytes_before = outer_file.unpacked_bytes_before_start
		local file = { is_same_as = function(other_file)
			local other_origin = origin_by_file[other_file]
			return other_origin ~= nil and other_origin.from_byte == part.from_byte and other_origin.byte_count == part.byte_count and outer_file.is_same_as(other_origin.outer_file)
		end, size_bytes = part.byte_count, changed_at_unix_seconds = nil, is_program = nil, unpacked_bytes_before_start = outer_unpacked_bytes_before and outer_unpacked_bytes_before + part.from_byte, data_losses_on_change = {}, read = function() error("it's set below") end, read_part = function(range, callback)
			local available_byte_count = math.max(0, math.min(range.byte_count, part.byte_count - range.from_byte))
			return outer_file.read_part({ from_byte = part.from_byte + (available_byte_count > 0 and range.from_byte or 0), byte_count = available_byte_count }, function(result)
				if result.discriminator == "done" and #result.value ~= available_byte_count then callback(results.failed("the file is shorter than expected")) else callback(result) end
			end)
		end, list_properties = function(callback) return results.deliver_later(event_loop, callback, results.success(part.properties)) end } --: is(file, files.File)
		file.read = function(callback) return files.read_whole_file(file, callback) end
		origin_by_file[file] = { outer_file = outer_file, from_byte = part.from_byte, byte_count = part.byte_count }
		return file
	end

	return { name = options.name, is_recognized = options.is_recognized, read_inner_content = function(file, callback)
		local operation_sequence = results.create_operation_sequence()
		operation_sequence.set_current_operation(files.find_file_size(file, function(size_result)
			if size_result.discriminator ~= "done" then return callback(size_result) end
			options.list_embedded_parts(operation_sequence, file, size_result.value, callback, function(part_list)
				local embedded_files = {}
				--: is(embedded_files, List(files.File))
				for i, part in ipairs(part_list.parts) do embedded_files[i] = embedded_file_from_part(file, part) end
				local function list_files(list_callback)
					--: is(list_callback, results.ResultCallback(results.ListPage(files.File)))
					--: returns(Operation)
					return results.deliver_later(event_loop, list_callback, results.success_with_list_page(embedded_files, nil))
				end
				local collection = { find_items = function(conditions, find_callback) return collections.find_matching_files(list_files, conditions, find_callback) end, list_property_names = function(names_callback) return collections.list_property_names_of_files(list_files, names_callback) end } --: is(collection, collections.Collection)
				local data_losses = {}
				--: is(data_losses, List(results.DataLoss))
				for _, data_loss in ipairs(file.data_losses_on_change) do data_losses[#data_losses + 1] = data_loss end
				for _, data_loss in ipairs(part_list.data_losses_on_part_change) do data_losses[#data_losses + 1] = data_loss end
				local inner_content = { discriminator = "files", collection = collection, problems = part_list.problems, data_losses_on_inner_change = data_losses } --: is(inner_content, container_formats.InnerContent)
				callback(results.success(inner_content))
			end)
		end))
		return operation_sequence.operation
	end }
end
