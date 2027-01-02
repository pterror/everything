-- HTML elements in Markdown whose content is Markdown (lua/documents/markdown.lua). An empty line ends an HTML block, so the tags are in separate
-- blocks.
local markdown = require("documents.markdown")
local markup_parsers_and_serializers = require("pdog.startup.markup_parsers_and_serializers")
local sliced_computations = require("pdog.startup.sliced_computations")
local neighbors = require("pdog_tests.neighbors")
local chosen_html_serializer = require("pdog.startup.html_serializer")
local support = ...
local eq = support.eq

local function open(world, content)
	local reader = markdown.create_reader(markup_parsers_and_serializers.create_markdown_parser(chosen_html_serializer.create_html_serializer(), world.tools, markdown.default_syntax), sliced_computations.create_run_in_slices(world.tools))
	return world.value(function(told) return reader.read_document({ content = content, format = reader.supported_formats[1] }, told) end).value
end

-- Such as "details(summary(S) inside) after".
local function describe(blocks)
	local parts = {}
	for i, block in ipairs(blocks) do
		if block.items then
			local items = {}
			for j, item in ipairs(block.items) do items[j] = describe(item.blocks) end
			parts[i] = "list(" .. table.concat(items, ", ") .. ")"
		else parts[i] = block.blocks and (block.group_role or block.discriminator) .. "(" .. describe(block.blocks) .. ")" or block.text end
	end
	return table.concat(parts, " ")
end

local tests = {}
local function test(name, run) tests[name] = neighbors.create_test_in_new_neighbors_world(support, run) end

local DETAILS_START = "<details><summary>S</summary>\n\n"

test("content_is_in_the_element", function(world)
	for source, expected in pairs({
		[DETAILS_START .. "inside\n\n</details>\n\nafter\n"] = "details(summary(S) inside) after",
		[DETAILS_START .. "inside\n</details>\nafter\n"] = "details(summary(S) inside) after",
		["<details open class=\"x>y\">\r\n<summary>S</summary>\r\n\r\ninside\r\n\r\n</details>\r\n"] = "details(summary(S) inside)",
		["<details><summary>S</summary>inside</details>\n\nafter\n"] = "details(summary(S) inside) after",
		[DETAILS_START .. "one\n\n" .. DETAILS_START .. "two\n\n</details>\n\nthree\n\n</details>\n\nafter\n"] = "details(summary(S) one details(summary(S) two) three) after",
		[DETAILS_START .. "one\n\n</details>\n" .. DETAILS_START .. "two\n\n</details>\n"] = "details(summary(S) one) details(summary(S) two)",
		[DETAILS_START .. "```\n</details>\n```\n\n</details>\n\nafter\n"] = "details(summary(S) </details>) after",
		[DETAILS_START .. "<div>\n\n- one\n\n</div></details>\n\nafter\n"] = "details(summary(S) list(one)) after",
		["- " .. DETAILS_START .. "  inside\n\n  </details>\n\nafter\n"] = "list(details(summary(S) inside)) after",
		["> " .. DETAILS_START:gsub("\n$", "") .. ">\n> inside\n>\n> </details>\n\nafter\n"] = "quote(details(summary(S) inside)) after",
		["<figure>\n\none\n\n<figcaption>two</figcaption>\n</figure>\n"] = "figure(one caption(two))",
		["<blockquote>\n\none\n\n</blockquote>\n\nafter\n"] = "quote(one) after",
	}) do eq(describe(open(world, source).blocks), expected, source) end
end)

-- Otherwise the rest of the document would be hidden in <details>.
test("without_an_end_tag", function(world)
	eq(describe(open(world, DETAILS_START .. "one\n\n" .. DETAILS_START .. "two\n").blocks), "details(summary(S)) one details(summary(S)) two", "none")
	eq(describe(open(world, DETAILS_START .. "one</details>\n\ntwo\n").blocks), "details(summary(S)) one two", "at the end of a paragraph")
	eq(describe(open(world, "one\n\n</details>\n\ntwo\n").blocks), "one two", "without a start tag")
end)

test("removing_an_element", function(world)
	local function remove(content, index)
		local document = open(world, content)
		return world.value(function(told) return document.create_changed_document({ { discriminator = "remove block", block = document.blocks[index] } }, told) end).value.content
	end
	eq(remove("before\n\n" .. DETAILS_START .. "inside\n\n</details>\n\nafter\n", 2), "before\n\nafter\n", "<details>")
	eq(remove("before\n\n<figure>x</figure>\n\nafter\n", 2), "before\n\nafter\n", "in one HTML block")
end)

return tests
