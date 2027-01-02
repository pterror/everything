-- Renders texts of other devices (pdog.rendered_texts) with the reader that windows have.
--
--   rendering_texts({ tools, path_of, web, can_change }) -> a RenderedTexts. tools: of results. path_of(file): where one of the files that the device got is, or nil. can_change: whether the device may change files
--     web: nil: nothing is loaded from the web. may(path, address), get(address, path, is_once, told): as pdog.web_loading has it. allow(path, done): all pictures of that file; done(why)
local chat_pieces = require("pdog.chat_pieces")
local documents = require("documents.document")
local files = require("files.file")
local formats = require("pdog.document_formats")
local formatted = require("pdog.formatted_document_types")
local zips = require("files.formats.zip")
local html = require("pages.html")
local in_memory = require("files.memory_file")
local links = require("pdog.link_targets")
local recognized = require("pdog.content_detection")
local recognizing = require("media.format_detection")

local remote_pictures = require("pdog.remote_images")
local rendered_texts = require("pdog.rendered_texts")
local results = require("results")
local text_files = require("pdog.text_files")
local tree = require("pages.dom_tree")
local user_agent_styles = require("pages.user_agent_styles")
local way = require("pdog.viewer")
--: local document_page_converter = require("pages.document_page_converter")


local Web = {} --: is_interface(Web)
function Web.may(document_file_path, picture_url)
	--: is(document_file_path, Optional(String)); is(picture_url, String)
	--: returns(Boolean)
end
function Web.get(picture_url, document_file_path, is_allowed_only_once, on_picture_loaded)
	--: is(picture_url, String); is(document_file_path, Optional(String)); is(is_allowed_only_once, Boolean); is(on_picture_loaded, remote_pictures.Heard)
	--: returns(results.Operation)
end
function Web.allow(document_file_path, on_pictures_allowed)
	--: is(document_file_path, String); is(on_pictures_allowed, Function({ Optional(String) }, {}))
	--: returns()
end
--: Held = { format = String, file = files.File, changed = Optional(Number), size = Optional(Number), document = documents.Document }
--: extends(zips.ZipFormatDependencies, results.EventLoop); extends(Options, results.SlicedComputationDependency)
--: Options = { run_computation_in_slices = results.RunInSlices, document_readers_by_format_id = Map(String, formats.DocumentReaderWithFormat), document_page_converter = document_page_converter.DocumentPageConverter, tools = zips.ZipFormatDependencies, path_of = Function({ files.File }, { Optional(String) }), web = Optional(Web), can_change = Boolean }
--: is_data_type(Options)
--: extends(Options, formats.DocumentDisplayDependencies)

-- In bytes. A browser lays out all of it at once.
local LONGEST = 4 * 2 ^ 20
-- An archive, most of which is pictures.
local LONGEST_PACKED = 64 * 2 ^ 20
local CHAT = "sillytavern_chat"


local function sheet(converter)
	--: is(converter, document_page_converter.DocumentPageConverter)
	--: returns(String)
	local css = converter.create_document_css({ text_color = "inherit", secondary_text_color = "var(--pale)", background_color = "none", raised_background_color = "var(--raised)", border_color = "var(--line)", accent_color = "var(--accent)", font_size_px = 16, font_families = "FONT", code_font_size_ratio = 0.9, monospace_font_families = "var(--code-font, ui-monospace, monospace)",
		string_color = "inherit", number_color = "inherit", comment_color = "inherit", name_color = "inherit", insertion_color = "transparent", deletion_color = "transparent", comment_highlight_color = "transparent" })
	return (css:gsub("html {[^}]*}", ":host { line-height: 1.5 }", 1):gsub("\nbody {", "\n.body {", 1))
end

-- What a browser shows as a picture. Nothing else is handed out, as the device chooses the address.
local PICTURES = { "\137PNG", "\255\216\255", "GIF8", "BM" } --: is(PICTURES, List(String))
local function is_picture(bytes)
	--: is(bytes, String)
	--: returns(Boolean)
	for _, one in ipairs(PICTURES) do if bytes:sub(1, #one) == one then return true end end
	return bytes:sub(1, 4) == "RIFF" and bytes:sub(9, 12) == "WEBP" or bytes:sub(5, 8) == "ftyp" or recognizing.detect_image_format(bytes) == "SVG"
end

return function(o)
	--: is(o, Options)
	local tools, web = o.tools, o.web
	local readers, converter = o.document_readers_by_format_id, o.document_page_converter
	local css = sheet(converter)
	-- The last archive that was read, for the pictures in it.
	local held = nil --: is(held, Optional(Held))
	local function path_of(file)
		--: is(file, Optional(files.File))
		--: returns(Optional(String))
		return file and o.path_of(file) or nil
	end
	local function fail(told, why)
		--: is(told, Function({ results.ErrorResult }, {})); is(why, String)
		--: returns(results.Operation)
		tools.schedule(function() told({ discriminator = "failed", error_message = why }) end, tools.now_ms())
		return { cancel = function() end }
	end
	local TOO_LARGE, UNKNOWN = "This file is too large to format.", "Unsupported format."
	-- The document in an archive. is_kept: for its pictures.
	local function read_packed(file, format, is_kept, told)
		--: is(file, files.File); is(format, String); is(is_kept, Boolean); is(told, results.ResultCallback(documents.Document))
		--: returns(results.Operation)
		local one, now, steps = readers[format], held, results.create_operation_sequence()
		if now and now.format == format and now.file.is_same_as(file) and now.changed == file.changed_at_unix_seconds and now.size == file.size_bytes then return results.deliver_later(tools, told, results.success(now.document)) end
		if not one then return fail(told, UNKNOWN) end
		if (file.size_bytes or 0) > LONGEST_PACKED then return fail(told, TOO_LARGE) end
		steps.set_current_operation(file.read(function(content)
			if content.discriminator ~= "done" then return told(content) end
			steps.set_current_operation(one.reader_for_document_format.read_document({ content = content.value, format = one.document_format }, function(result)
				if result.discriminator ~= "done" then return told(result) end
				if is_kept then held = { format = format, file = file, changed = file.changed_at_unix_seconds, size = file.size_bytes, document = result.value.value } end
				told(results.success(result.value.value))
			end))
		end))
		return steps.operation
	end
	-- prepare(body, pause): runs in slices, as the conversion does. found(body, sources, document)
	local function rendered_of(text, format, file, instead, told, prepare, found)
		--: is(text, String); is(format, String); is(file, Optional(files.File)); is(instead, Optional(document_page_converter.GetImageReplacement)); is(told, Function({ results.ErrorResult }, {})); is(prepare, Function({ tree.Element, Function({}, {}) }, {})); is(found, Function({ tree.Element, Map(tree.Element, documents.DocumentBlock), documents.Document }, {}))
		--: returns(results.Operation)
		local one, steps = readers[format], results.create_operation_sequence()
		if #text > LONGEST then return fail(told, TOO_LARGE) end
		local function render(document)
			--: is(document, documents.Document)
			--: returns()
			local body, sources = nil, {} --: is(body, Optional(tree.Element)); is(sources, Map(tree.Element, documents.DocumentBlock))
			steps.set_current_operation(o.run_computation_in_slices(function(pause)
				local page, blocks_by_element = converter.convert_document_to_page(document, { get_syntax_tree = function() return nil end, get_image_replacement = instead, pause_page_conversion = pause })
				local page_body = tree.list_descendant_elements_by_name(page.root, "body")[1]
				if page_body then prepare(page_body, pause) end
				body, sources = page_body, blocks_by_element
			end, function(result)
				if result.discriminator ~= "done" then return told(result) end
				if not body then return told(results.failed("It's empty.")) end
				found(body, sources, document)
			end))
		end
		if file and formatted.PACKED[format] then steps.set_current_operation(read_packed(file, format, true, function(result) if result.discriminator == "done" then render(result.value) else told(result) end end))
		elseif not one then return fail(told, UNKNOWN)
		else steps.set_current_operation(one.reader_for_document_format.read_document({ content = text, format = one.document_format }, function(result) if result.discriminator == "done" then render(result.value.value) else told(result) end end)) end
		return steps.operation
	end
	-- A list or a quote has no text itself, but what is in it has.
	local function first_text(element, sources)
		--: is(element, tree.Element); is(sources, Map(tree.Element, documents.DocumentBlock))
		--: returns(Optional(documents.TextBlock))
		for _, one in ipairs(tree.list_descendant_elements(element)) do
			local block = sources[one]
			if not block then continue end
			if block.discriminator == "paragraph" then if block.text ~= "" then return block end
			elseif block.discriminator == "heading" then if block.text ~= "" then return block end
			elseif block.discriminator == "code" then if block.text ~= "" then return block end
			else end
		end
		return nil
	end
	-- body: of a page from the converter. Gives its HTML for the other device. Each dir="auto" is replaced by the direction: Chromium 157 looks
	-- at all of an element's content again for each element that its parser adds to it, so a long document took it quadratic time.
	local function handed_out_html(body, pause)
		--: is(body, tree.Element); is(pause, Optional(Function({}, {})))
		--: returns(String)
		body.name, body.attributes.class = "div", "body"
		if body.attributes.dir == "auto" then body.attributes.dir = user_agent_styles.is_content_right_to_left(body) and "rtl" or "ltr" end
		for _, element in ipairs(tree.list_descendant_elements(body)) do
			if pause then pause() end
			local at = element.attributes
			if element.name == "img" then at["data-src"], at.src = at.src, nil end
			if at.href and not links.is_followed(at.href) then at.href = nil end
			if at.dir == "auto" then at.dir = user_agent_styles.is_content_right_to_left(element) and "rtl" or "ltr" end
		end
		return html.serialize(body, pause)
	end
	local function read_rendered(text, format, file, after, instead, told)
		--: is(text, String); is(format, String); is(file, Optional(files.File)); is(after, Optional(String)); is(instead, document_page_converter.GetImageReplacement); is(told, results.ResultCallback(rendered_texts.Rendered))
		--: returns(results.Operation)
		local body_html = ""
		return rendered_of(text, format, file, instead, told, function(body, pause) body_html = handed_out_html(body, pause) end, function()
			local rendered = { html = body_html, css = css, next = after } --: is(rendered, rendered_texts.Rendered)
			told(results.success(rendered))
		end)
	end
	local own = { read = function(what, told)
		local path = path_of(what.file)
		local function instead(address)
			local remote = links.loaded(address)
			if not remote or not web or what.is_once or web.may(path, remote) then return nil end
			local offer = links.offer(remote)
			local own = { label = offer.label, target_url = o.can_change and offer.target_url or nil } --: is(own, Optional(document_page_converter.ImageReplacementLink))
			return own
		end
		--: is(instead, document_page_converter.GetImageReplacement)
		local file = what.file
		if what.format == CHAT and file then
			local steps = results.create_operation_sequence()
			steps.set_current_operation(chat_pieces.read(file, what.from, function(piece)
				if piece.discriminator ~= "done" then return told(piece) end
				steps.set_current_operation(read_rendered(piece.value.markdown, "chat_markdown", nil, piece.value.next, instead, told))
			end))
			return steps.operation
		end
		return read_rendered(what.text, what.format, file, nil, instead, told)
	end, read_beginning = function(wanted, told)
		local file, one, steps = wanted.file, readers[wanted.format == CHAT and "chat_markdown" or wanted.format], results.create_operation_sequence()
		if not one then return fail(told, UNKNOWN) end
		local function render(document)
			--: is(document, documents.Document)
			--: returns()
			local body = tree.list_descendant_elements_by_name(converter.convert_document_to_page(formats.beginning(document), { get_syntax_tree = function() return nil end, get_image_replacement = nil }).root, "body")[1]
			if not body or #document.blocks == 0 then return told(results.failed("It's empty.")) end
			for _, element in ipairs(tree.list_descendant_elements_by_name(body, "img")) do
				local alt = element.attributes.alt
				element.name, element.attributes = "span", {}
				if alt then tree.append_child(element, tree.create_text(alt)) end
			end
			local rendered = { html = handed_out_html(body, nil), css = css, next = nil } --: is(rendered, rendered_texts.Rendered)
			told(results.success(rendered))
		end
		if wanted.format == CHAT then
			steps.set_current_operation(file.read_part({ from_byte = 0, byte_count = recognized.MOST_BYTES }, function(begins)
				if begins.discriminator ~= "done" then return told(begins) end
				if not recognized.is(begins.value, CHAT) then return told(results.failed("It isn't a chat.")) end
				steps.set_current_operation(chat_pieces.read(file, nil, function(piece)
					if piece.discriminator ~= "done" then return told(piece) end
					steps.set_current_operation(one.reader_for_document_format.read_document({ content = piece.value.markdown, format = one.document_format }, function(result) if result.discriminator == "done" then render(result.value.value) else told(result) end end))
				end))
			end))
			return steps.operation
		end
		if formatted.PACKED[wanted.format] then return read_packed(file, wanted.format, false, function(result) if result.discriminator == "done" then render(result.value) else told(result) end end) end
		local function read(bytes)
			--: is(bytes, Number)
			--: returns()
			steps.set_current_operation(file.read_part({ from_byte = 0, byte_count = bytes }, function(part)
				if part.discriminator ~= "done" then return told(part) end
				local content = text_files.whole_letters(part.value, #part.value)
				if not text_files.is_text(content) then return told(results.failed("Its encoding isn't UTF-8.")) end
				steps.set_current_operation(one.reader_for_document_format.read_document({ content = content, format = one.document_format }, function(result)
					if result.discriminator ~= "done" then return told(result) end
					-- Such as a page with a long head.
					if #result.value.value.blocks == 0 and bytes < LONGEST and #part.value == bytes then return read(LONGEST) end
					render(result.value.value)
				end))
			end))
		end
		read(way.BEGINS)
		return steps.operation
	end, find_block = function(wanted, told)
		return rendered_of(wanted.text, wanted.format, nil, nil, told, function() end, function(body, sources, document)
			local count, block = 0, nil --: is(count, Number); is(block, Optional(documents.TextBlock))
			for _, node in ipairs(body.child_nodes) do
				if node.discriminator == "element" then
					count = count + 1
					if count >= wanted.number and not block then block = first_text(node, sources) end
				else end
			end
			local find = document.find_source_range
			if not find or not block then return told(results.success(nil)) end
			local text, to = block.text, 1
			while to < #text and (text:byte(to + 1) or 0) >= 0x80 and (text:byte(to + 1) or 0) < 0xC0 do to = to + 1 end
			find({ block = block, start_byte = 0, end_byte = to }, function(result)
				if result.discriminator == "done" then told(results.success(result.value.start_byte)) else told(result) end
			end)
		end)
	end, load_picture = function(wanted, told)
		local remote, file = links.loaded(wanted.address), wanted.file
		if not remote and file and formatted.PACKED[wanted.format] then
			local steps = results.create_operation_sequence()
			steps.set_current_operation(read_packed(file, wanted.format, true, function(result)
				if result.discriminator ~= "done" then return told(result) end
				local one, read = formats.pictures(result.value)[wanted.address], result.value.read_embedded_image
				if not one or not read then return told(results.failed("It isn't in the document.")) end
				steps.set_current_operation(read(one, function(found)
					if found.discriminator ~= "done" then return told(found) end
					if not is_picture(found.value) then return told(results.failed("Unsupported image format.")) end
					told(results.success(in_memory(tools, found.value)))
				end))
			end))
			return steps.operation
		end
		if not web or not remote then return results.deliver_later(tools, told, results.failed("It isn't on the web.")) end
		if wanted.is_once and not o.can_change then return results.deliver_later(tools, told, results.failed("This device can only view.")) end
		return web.get(remote, path_of(wanted.file), wanted.is_once, function(bytes, why)
			if not bytes then return told(results.failed(why or "It can't be loaded.")) end
			if not is_picture(bytes) then return told(results.failed("Unsupported image format.")) end
			told(results.success(in_memory(tools, bytes)))
		end)
	end } --: is(own, rendered_texts.RenderedTexts)
	if web and o.can_change then own.allow_pictures = function(file, told)
		local path = path_of(file)
		if not path then return results.deliver_later(tools, told, results.failed("It isn't a file on the computer.")) end
		web.allow(path, function(why) told(why and results.failed(why) or results.success_without_value) end)
		return { cancel = function() end }
	end end
	return own
end
