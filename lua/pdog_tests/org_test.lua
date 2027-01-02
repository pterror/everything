-- Org (lua/documents/org.lua). Whether Emacs reads what was written as it's meant isn't tried here.
local describe_document_blocks = require("pdog_tests.document_block_descriptions")
local documents = require("documents.document")
local neighbors = require("pdog_tests.neighbors")
local org = require("documents.org")
local markup_parsers_and_serializers = require("pdog.startup.markup_parsers_and_serializers")
local support = ...
local eq = support.eq

local tests = {}
local function test(name, run) tests[name] = neighbors.create_test_in_new_neighbors_world(support, run) end

local SAMPLE = [=[
#+title: Made up
#+author: Ann Example
# a comment
#+filetags: :a:b:

* TODO [#A] First *part* :work:x_y:
DEADLINE: <2026-12-26 Sat>
:PROPERTIES:
:ID: some-id
:END:
Some wo/rd, *strong /both/* and =co*de=, ~x=y~ and [[file:a b.org::*H][a *link*]].
A second line, https://example.org/a. a_b 2*3*4 +gone+ \\
broken \(x^2\) $y$ costs $5 or 6$ [[./x.png]]

- one
  more
  - inner
    1. deep
- [X] done
- [ ] to do

  another paragraph
+ other sign

#+begin_src lua :results none
  local x = "*no*"
    ,* star
#+end_src
#+begin_quote
Quoted
#+end_quote
: fixed
:  too

| Name | /Count/ |
|------+-------|
| Pear | 3     |

-----
** Second
Last words.
]=]

local function open(world, content) return (assert(markup_parsers_and_serializers.create_org_parser(world.tools).parse_org_text(content))) end
local SHOWN = [=[
heading1 "First part" strong(part)
paragraph "Some wo/rd, strong both and co*de, x=y and a link. A second line, https://example.org/a. a_b 2*3*4 gone \
broken x^2 y costs 5 or 6 ./x.png" strong(strong both) emphasized(both) code(co*de) code(x=y) link(a link file:a b.org::*H) strong(link) link(https://example.org/a https://example.org/a) struck(gone) formula(x^2) formula(y) formula(5 or 6) image(./x.png ./x.png)
list
 item
  paragraph "one more"
  list
   item
    paragraph "inner"
    list numbered
     item
      paragraph "deep"
 item true
  paragraph "done"
 item false
  paragraph "to do"
  paragraph "another paragraph"
list
 item
  paragraph "other sign"
code lua "local x = \"*no*\"\
  * star"
quote
  paragraph "Quoted"
code "fixed\
 too"
table
 head
  paragraph "Name"
 head
  paragraph "Count" emphasized(Count)
 cell
  paragraph "Pear"
 cell
  paragraph "3"
thematic break
heading2 "Second"
paragraph "Last words."]=]

test("reads", function(world)
	local document = open(world, SAMPLE)
	eq(document.title .. document.author_names[1], "Made upAnn Example", "who and what")
	eq(describe_document_blocks(document.blocks, ""), SHOWN, "blocks")
end)

test("writes_what_reads_the_same", function(world)
	local lost = {}
	local text = markup_parsers_and_serializers.create_org_serializer().serialize_blocks_as_org(open(world, SAMPLE).blocks, function(what) lost[#lost + 1] = what end)
	eq(table.concat(lost, ", "), "", "nothing is lost")
	eq(describe_document_blocks(open(world, text).blocks, ""):gsub("list\n item\n  paragraph \"other", " item\n  paragraph \"other"), SHOWN:gsub("list\n item\n  paragraph \"other", " item\n  paragraph \"other"), "read again")
end)

local ODD = { "*a* /b/ _c_ +d+ =e= ~f~", "* star", "- item", "1. number", "# comment", "#+title: x", ": fixed", "| a |", "[[x]] and [[y][z]]", "https://example.org/x", "\\(x\\) $x$ \\[y\\]", "\\\\", "<<x>>", ":ID: x", "-----", "TODO x :tag:", "a\\", "\195\164 \226\130\172" }
test("signs_are_only_text", function(world)
	local document = open(world, SAMPLE)
	for _, text in ipairs(ODD) do
		for _, wanted in ipairs({ "Last", "Second", "inner", "Pear", "words" }) do
			local found = documents.list_matching_passages(document.blocks, wanted, false)[1]
			local told = world.ask(function(told) return document.create_changed_document({ { discriminator = "replace text", block = found.block, start_byte = found.start_byte, end_byte = found.end_byte, replacement_text = text } }, told) end)
			if told.discriminator == "done" then assert(#documents.list_matching_passages(told.value.value.blocks, text, false) >= 1, wanted .. ": " .. text)
			else assert(wanted == "Pear" and text:find("|") or told.error_message:find("only one line"), wanted .. ": " .. text .. ": " .. told.error_message) end
		end
		local written = markup_parsers_and_serializers.create_org_serializer().serialize_blocks_as_org({ { discriminator = "paragraph", text = text, marks = {} }, { discriminator = "heading", level = 1, text = text, marks = {} }, { discriminator = "code", text = text, marks = {} } }, function(what) error(what) end)
		local again = open(world, written).blocks
		eq(#again .. again[1].text .. "|" .. again[2].text .. "|" .. again[3].text, "3" .. text .. "|" .. text .. "|" .. text, "written: " .. written)
	end
end)

test("changes_only_what_was_asked_for", function(world)
	local document = open(world, SAMPLE)
	local function change(wanted, make)
		local found = documents.list_matching_passages(document.blocks, wanted, false)[1]
		return world.value(function(told) return document.create_changed_document({ make(found) }, told) end).value.content
	end
	eq(change("Last", function(at) return { discriminator = "replace text", block = at.block, start_byte = at.start_byte, end_byte = at.end_byte, replacement_text = "First" } end), (SAMPLE:gsub("Last words", "First words")), "a word")
	eq(change("words", function(at) return { discriminator = "add mark", block = at.block, mark = { discriminator = "style", start_byte = at.start_byte, end_byte = at.end_byte, text_style = "strong" } } end), (SAMPLE:gsub("Last words", "Last *words*")), "a mark")
	eq(change("ord", function(at) return { discriminator = "add mark", block = at.block, mark = { discriminator = "style", start_byte = at.start_byte, end_byte = at.end_byte, text_style = "strong" } } end):find("Last w\226\128\139*ord*\226\128\139s", 1, true) ~= nil, true, "in a word")
	eq(change("strong", function(at) return { discriminator = "remove mark", block = at.block, mark = at.block.marks[1] } end), (SAMPLE:gsub("%*strong /both/%*", "strong /both/")), "without")
	eq(change("Last", function(at) return { discriminator = "insert blocks", previous_block = at.block, blocks = { { discriminator = "paragraph", text = "- new", marks = {} } } } end), SAMPLE:gsub("\n$", "") .. "\n\n\226\128\139- new\n", "a new one")
	eq(change("Second", function(at) return { discriminator = "remove block", block = at.block } end), (SAMPLE:gsub("%*%* Second\n", "")), "a heading less")
end)

return tests
