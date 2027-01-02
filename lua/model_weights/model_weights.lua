-- What a file of model weights says about itself, whichever of the formats here it has: GGUF (model_weights.gguf) or safetensors (model_weights.safetensors).
-- Only the header is read, never the tensor data, so a file of 20 GB takes as long as one of 20 MB.
--
--   reading.is_named(name) -> whether the name ends like one of these
--   reading.matches(begins) -> whether a file that begins like this is one of these
--   reading.read(file, name, told) -> a Running: told(done(Read)); done(nil) for a file of another format; failed for one of these that is damaged, with the reason as a fragment
--   reading.show(file, name, told) -> the same as { json, open }, or done(nil)
--   reading.write_json(read) -> what is shown of it, for the view of data files: the facts first, then everything in the file, then the tensors as a list of records
--   reading.find_by(others) -> a files.file_search ReadProperties: these of files that are named as weights, and what `others` reads of the rest
--   Read: facts: nil where the file doesn't say it. entries: metadata.entries'. open: the entries that are unfolded at first, as the view of data files names them
--   Found by (search.property): format, title, architecture, quantization, base_model; parameter_count, tensor_count, context_length_tokens, network_rank, network_alpha
--
-- The parsers are checked Lua on strings, as those for image metadata, so a file that is made to break them can at most raise an error, and no locked
-- process is used. Headers over 64 MiB are refused.
local bytes = require("image.metadata.bytes")
local entries = require("image.metadata.entries")
local file_finding = require("files.file_search")
local files = require("files.file")
local gguf = require("model_weights.gguf")
local json = require("web.json")
local random_access_reader = require("executable_files.random_access_reader")
local property = require("search.property")
local results = require("results")
local safetensors = require("model_weights.safetensors")
local tensors = require("model_weights.tensor")

local M = {}

--: local Entry = entries.MetadataEntry
-- quantization: of a GGUF its file type ("Q4_K_M"), otherwise the type of most parameters. present_bytes: of a truncated file, how much is there; expected_bytes: how much there should be.
--: Facts = {
--:   format = String,
--:   name = Optional(String),
--:   architecture = Optional(String),
--:   quantization = Optional(String),
--:   base_model = Optional(String),
--:   context_length = Optional(Number),
--:   network_rank = Optional(Number),
--:   network_alpha = Optional(Number),
--:   resolution = Optional(String),
--:   parameters = Number,
--:   tensor_count = Number,
--:   data_bytes = Number,
--:   present_bytes = Optional(Number),
--:   expected_bytes = Number,
--: }
--: local Shown = entries.JsonDocumentView
--: Read = {
--:   facts = Facts,
--:   entries = List(Entry),
--:   open = List(String),
--: }

-- Has to change when `find_by` returns something else for the same file.
local VERSION = "weights 1"
-- Bytes of the beginning, read at once: most headers without a vocabulary fit.
local FIRST = 2 ^ 16
-- Bytes of a text to find by.
local MOST_TO_FIND = 1000

function M.is_named(name)
	--: is(name, String)
	--: returns(Boolean)
	local ending = (name:match("%.([^.]+)$") or ""):lower()
	return ending == "gguf" or ending == "safetensors"
end

function M.matches(begins)
	--: is(begins, String)
	--: returns(Boolean)
	return gguf.matches(begins) or safetensors.matches(begins)
end

local function fill(facts, all, size, ends_at)
	--: is(facts, Facts); is(all, List(tensors.Tensor)); is(size, Number); is(ends_at, Number)
	--: returns()
	local sum = tensors.sum(all)
	facts.parameters, facts.tensor_count, facts.data_bytes, facts.expected_bytes = sum.parameters, #all, sum.size_bytes, ends_at
	facts.quantization = facts.quantization or sum.types[1]
	if ends_at > size then facts.present_bytes = size end
end

local function begin(format)
	--: is(format, String)
	--: returns(Facts)
	local facts = { format = format, parameters = 0, tensor_count = 0, data_bytes = 0, expected_bytes = 0 } --: is(facts, Facts)
	return facts
end

-- What comes before everything that the file has, in the words of its format.
local function list_facts(facts, type_label)
	--: is(facts, Facts); is(type_label, String)
	--: returns(List(Entry))
	local out = {} --: is(out, List(Entry))
	local function add_number(name, n)
		--: is(name, String); is(n, Optional(Number))
		--: returns()
		if n then out[#out + 1] = entries.create_json_entry(name, json.serialize_number(n)) end
	end
	entries.add_text(out, "Format", facts.format)
	local present = facts.present_bytes
	if present then entries.add_text(out, "Truncated file", tensors.write_bytes(present) .. " of " .. tensors.write_bytes(facts.expected_bytes)) end
	entries.add_text(out, "Name", facts.name)
	entries.add_text(out, "Architecture", facts.architecture)
	entries.add_text(out, "Base model", facts.base_model)
	if facts.tensor_count > 0 then entries.add_text(out, "Parameters", tensors.write_count(facts.parameters)) end
	entries.add_text(out, type_label, facts.quantization)
	add_number("Context length", facts.context_length)
	add_number("Network rank", facts.network_rank)
	add_number("Network alpha", facts.network_alpha)
	entries.add_text(out, "Resolution", facts.resolution)
	if facts.tensor_count > 0 then entries.add_text(out, "Tensor data", tensors.write_bytes(facts.data_bytes)) end
	return out
end

local function finish(facts, type_label, metadata, all)
	--: is(facts, Facts); is(type_label, String); is(metadata, List(Entry)); is(all, List(tensors.Tensor))
	--: returns(Read)
	local out = list_facts(facts, type_label)
	if #metadata > 0 then out[#out + 1] = entries.create_group_entry("Metadata", metadata) end
	out[#out + 1] = entries.create_json_entry("Tensors", tensors.write_rows(all))
	local read = { facts = facts, entries = out, open = #metadata > 0 and { "/0/Metadata" } or {} } --: is(read, Read)
	return read
end

local function read_gguf(header, size)
	--: is(header, gguf.Header); is(size, Number)
	--: returns(Read)
	local facts = begin("GGUF " .. header.version .. (header.is_big_endian and ", big-endian" or ""))
	local function text_of(key)
		--: is(key, String)
		--: returns(Optional(String))
		local one = header.by_key[key]
		local text = one and one.text
		return text and text ~= "" and bytes.utf8_from_utf8_or_latin1(text) or nil
	end
	local function number_of(key)
		--: is(key, String)
		--: returns(Optional(Number))
		local one = header.by_key[key]
		return one and one.number or nil
	end
	local architecture = text_of("general.architecture")
	facts.name, facts.architecture, facts.base_model = text_of("general.name"), architecture, text_of("general.base_model.0.name")
	local file_type = number_of("general.file_type")
	facts.quantization = file_type and gguf.name_file_type(file_type) or nil
	facts.context_length = architecture and number_of(architecture .. ".context_length") or nil
	-- An adapter: general.type is "adapter", and its rank is only in the shapes.
	facts.network_alpha = number_of("adapter.lora.alpha")
	fill(facts, header.tensors, size, header.ends_at)
	local metadata = {} --: is(metadata, List(Entry))
	for i, one in ipairs(header.pairs) do metadata[i] = entries.create_json_entry(bytes.utf8_from_utf8_or_latin1(one.key), one.value.json) end
	return finish(facts, "Quantization", metadata, header.tensors)
end

-- What trainers write: sd-scripts (ss_…) and the Stability AI model specification (modelspec.…).
local function read_safetensors(header, size)
	--: is(header, safetensors.Header); is(size, Number)
	--: returns(Read)
	local facts, by_key, metadata = begin("safetensors"), {}, {} --: is(by_key, Map(String, String)); is(metadata, List(Entry))
	for i, one in ipairs(header.metadata) do
		by_key[one.key] = one.value
		metadata[i] = entries.create_entry_from_text(one.key, one.value)
	end
	local function text_of(key)
		--: is(key, String)
		--: returns(Optional(String))
		local text = by_key[key]
		return text and text ~= "" and text ~= "None" and text or nil
	end
	facts.name = text_of("modelspec.title") or text_of("ss_output_name")
	facts.architecture = text_of("modelspec.architecture") or text_of("ss_base_model_version")
	facts.base_model = text_of("ss_sd_model_name")
	facts.network_rank, facts.network_alpha = tonumber(text_of("ss_network_dim") or ""), tonumber(text_of("ss_network_alpha") or "")
	facts.resolution = text_of("modelspec.resolution") or text_of("ss_resolution")
	fill(facts, header.tensors, size, header.ends_at)
	return finish(facts, "Data type", metadata, header.tensors)
end

local function read(file, name, told, is_brief)
	--: is(file, files.File); is(name, Optional(String)); is(told, results.ResultCallback(Optional(Read))); is(is_brief, Boolean)
	--: returns(results.Operation)
	local steps, size, is_over = results.create_operation_sequence(), file.size_bytes, false
	if not size then
		told(results.success(nil))
		return steps.operation
	end
	local part = random_access_reader.create_file_part_request_function(file, steps, function() return is_over end, function(got)
		is_over = true
		told(got)
	end)
	local first = math.min(size, FIRST)
	part(0, first, function(begins)
		-- The readers ask for the beginning again.
		local function need(at, count, give)
			--: is(at, Number); is(count, Number); is(give, Function({ String }, {}))
			if at + count <= #begins then return give(begins:sub(at + 1, at + count)) end
			part(at, count, give)
		end
		--: is(need, tensors.ByteRangeReader)
		local function fail(why)
			--: is(why, Optional(String))
			--: returns()
			if not is_over then told(results.failed(why or "the file is damaged")) end
		end
		local ending = name and (name:match("%.([^.]+)$") or ""):lower() or ""
		if gguf.matches(begins) or ending == "gguf" then
			return gguf.read(size, need, function(header, why)
				if not header then return fail(why) end
				if not is_over then told(results.success(read_gguf(header, size))) end
			end, is_brief)
		end
		if safetensors.matches(begins) or ending == "safetensors" then
			return safetensors.read(size, need, function(header, why)
				if not header then return fail(why) end
				if not is_over then told(results.success(read_safetensors(header, size))) end
			end)
		end
		told(results.success(nil))
	end)
	return steps.operation
end

function M.read(file, name, told)
	--: is(file, files.File); is(name, Optional(String)); is(told, results.ResultCallback(Optional(Read)))
	--: returns(results.Operation)
	return read(file, name, told, false)
end

-- What pdog.viewers.file_header takes.
function M.read_json_view(file, name, told)
	--: is(file, files.File); is(name, Optional(String)); is(told, results.ResultCallback(Optional(Shown)))
	--: returns(results.Operation)
	return read(file, name, function(found)
		if found.discriminator ~= "done" then return told(found) end
		local own = found.value
		local shown = nil --: is(shown, Optional(Shown))
		if own then shown = { json = entries.serialize_entries(own.entries), open = own.open } end
		told(results.success(shown))
	end, false)
end

function M.write_json(read_)
	--: is(read_, Read)
	--: returns(String)
	return entries.serialize_entries(read_.entries)
end

local function list_properties(facts)
	--: is(facts, Facts)
	--: returns(List(property.Property))
	local out = {} --: is(out, List(property.Property))
	local function add_text(name, text)
		--: is(name, String); is(text, Optional(String))
		--: returns()
		-- Not in the middle of a character.
		if text and #text > MOST_TO_FIND then text = text:sub(1, MOST_TO_FIND):gsub("[\192-\255]?[\128-\191]*$", "") end
		if text then out[#out + 1] = { discriminator = "text", name = name, text = text } end
	end
	local function add_number(name, n)
		--: is(name, String); is(n, Optional(Number))
		--: returns()
		if n and n == n and math.abs(n) ~= math.huge then out[#out + 1] = { discriminator = "number", name = name, number = n } end
	end
	add_text("format", facts.format:match("^%S+"))
	add_text(property.names.title, facts.name)
	add_text("architecture", facts.architecture)
	add_text("quantization", facts.quantization)
	add_text("base_model", facts.base_model)
	if facts.tensor_count > 0 then add_number("parameter_count", facts.parameters) end
	add_number("tensor_count", facts.tensor_count)
	add_number("context_length_tokens", facts.context_length)
	add_number("network_rank", facts.network_rank)
	add_number("network_alpha", facts.network_alpha)
	return out
end

function M.find_by(others)
	--: is(others, file_finding.PropertyReader)
	--: returns(file_finding.PropertyReader)
	local function read_properties(file, name, told)
		--: is(file, files.File); is(name, Optional(String)); is(told, results.ResultCallback(Optional(List(property.Property))))
		if not name or not M.is_named(name) then return others.read_properties(file, name, told) end
		return read(file, name, function(found)
			-- Without them, the file can still be found by its name.
			if found.discriminator == "failed" then return told(results.success(nil)) end
			if found.discriminator ~= "done" then return told(found) end
			local own = found.value
			told(results.success(own and list_properties(own.facts) or nil))
		end, true)
	end
	--: is(read_properties, file_finding.ReadPropertiesFunction)
	local own = { reader_version = others.reader_version .. ", " .. VERSION, read_properties = read_properties } --: is(own, file_finding.PropertyReader)
	return own
end

return M
