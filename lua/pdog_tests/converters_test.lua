-- Writers of documents (lua/documents): the same test for each impl. What the reader finds in what was written is what was there before, or the writer has said that it's lost.
local comparing = require("documents.document_diff")
local documents = require("documents.document")
local formats = require("documents.formats")
local neighbors = require("pdog_tests.neighbors")
local chosen_html_serializer = require("pdog.startup.html_serializer")
local html = require("documents.html")
local markdown = require("documents.markdown")
local markup_parsers_and_serializers = require("pdog.startup.markup_parsers_and_serializers")
local sliced_computations = require("pdog.startup.sliced_computations")
local support = ...
local samples = require("pdog_tests.document_samples")(support)

local function our_reader(world)
	return documents.create_combined_reader(world.tools, { markdown.create_reader(markup_parsers_and_serializers.create_markdown_parser(chosen_html_serializer.create_html_serializer(), world.tools, markdown.default_syntax), sliced_computations.create_run_in_slices(world.tools)), html.create_reader(html.create_html_document_syntax(chosen_html_serializer.create_html_serializer()), world.tools, sliced_computations.create_run_in_slices(world.tools)) })
end
local function original(world, name) return { content = samples.FORMATS[name](world).content, format = formats[name] } end
local function read(world, reader, what) return world.value(function(told) return reader.read_document(what, told) end) end
local function named(losses)
	local all = {}
	for i, one in ipairs(losses) do all[i] = one.lost_item_description .. (one.identifying_content and ": " .. one.identifying_content:gsub("%s+", " ") or "") .. " (" .. one.reason .. ")" end
	return table.concat(all, "\n")
end

local WRITERS = {
	markdown = function(world) return { writer = markdown.create_writer(markup_parsers_and_serializers.create_markdown_serializer(chosen_html_serializer.create_html_serializer(), markdown.default_syntax), world.tools), format = formats.markdown } end,
	html = function(world) return { writer = html.create_writer(chosen_html_serializer.create_html_serializer(), world.tools), format = formats.html, loses = "p. 3" } end,
}
return neighbors.each(support, WRITERS, { a_new_document_says_the_same = function(world, own, eq)
	local before = read(world, our_reader(world), original(world, "markdown")).value
	local written = world.value(function(told) return own.writer.write_document({ format = own.format, title = "Made up", blocks = before.blocks }, told) end)
	local after = read(world, our_reader(world), { content = written.value, format = own.format }).value
	local lost = {}
	for line in (named(comparing.find_data_losses(before.blocks, after.blocks)) .. "\n"):gmatch("([^\n]+)\n") do lost[#lost + 1] = line end
	for _, line in ipairs(lost) do assert(named(written.data_losses):find(line:match("^(.*) %("), 1, true), "lost, and not said: " .. line .. "\nsaid: " .. named(written.data_losses)) end
	eq(after.title, "Made up", "title")
end, pictures_keep_their_size_and_alternative_text = function(world, own, eq)
	local source = "| <img src=\"a.png\" width=\"128\" height='50%' alt=\"It's a cat | dog\"> | ![b](b.png) |\n|---|---|\n\nText <img src=c.png height=9 alt=cat title=\"alt=5\"> more\n"
	local function pictures(content, format)
		local all = {}
		for _, block in ipairs(documents.list_text_blocks(read(world, our_reader(world), { content = content, format = format }).value.blocks)) do for _, mark in ipairs(block.marks) do
			all[#all + 1] = table.concat({ mark.discriminator, mark.destination, block.text:sub(mark.start_byte + 1, mark.end_byte), mark.title or "-", mark.html_width or "-", mark.html_height or "-" }, ", ")
		end end
		return table.concat(all, "\n")
	end
	local expected = "image, a.png, It's a cat | dog, -, 128, 50%\nimage, b.png, b, -, -, -\nimage, c.png, cat, alt=5, -, 9"
	eq(pictures(source, formats.markdown), expected, "read")
	local before = read(world, our_reader(world), { content = source, format = formats.markdown }).value
	local written = world.value(function(told) return own.writer.write_document({ format = own.format, title = nil, blocks = before.blocks }, told) end)
	eq(#written.data_losses, 0, "losses")
	eq(pictures(written.value, own.format), expected, "written and read again")
end, spaces_in_a_row_come_back = function(world, own, eq)
	local texts, blocks = { "a  b", "a \t b", "one", "a\nb" }, {}
	-- Markdown has no way to begin or end a paragraph with a space.
	if own.format == formats.html then for _, text in ipairs({ " a", "a ", " ", "a\n  b  \nc" }) do texts[#texts + 1] = text end end
	for i, text in ipairs(texts) do blocks[i] = { discriminator = "paragraph", text = text, marks = {} } end
	blocks[#blocks + 1] = { discriminator = "heading", level = 2, text = "a  strong  one", marks = { { discriminator = "style", start_byte = 2, end_byte = 10, text_style = "strong" } } }
	texts[#texts + 1] = own.format == formats.html and "a  strong  one" or nil
	local written = world.value(function(told) return own.writer.write_document({ format = own.format, title = nil, blocks = blocks }, told) end)
	eq(#written.data_losses, 0, "losses")
	local after = documents.list_text_blocks(read(world, our_reader(world), { content = written.value, format = own.format }).value.blocks)
	for i, text in ipairs(texts) do eq(after[i].text, text, "text " .. i) end
	if own.format == formats.html then eq(written.value:find("<p>one</p>", 1, true) ~= nil, true, "no style where nothing would be lost") end
end })
