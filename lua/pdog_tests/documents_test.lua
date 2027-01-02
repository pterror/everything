-- Documents (lua/documents/document.lua): the same tests for each Reader whose Documents can be changed, with the same text in each format, and those that every Reader and Writer has to pass.
local documents = require("documents.document")
local neighbors = require("pdog_tests.neighbors")
local support = ...

local samples = require("pdog_tests.document_samples")(support)
local FORMATS, CHECKS, changed_files = samples.FORMATS, {}, samples.changed_files

local function format_of(reader, name) return assert(documents.find_format_by_name(reader.supported_formats, name)) end
local function read(world, own, content)
	return world.value(function(told) return own.reader.read_document({ content = content or own.content, format = format_of(own.reader, own.format) }, told) end).value
end
local function change(world, document, ...)
	local changes = { ... }
	return world.value(function(told) return document.create_changed_document(changes, told) end)
end
local function only(document, wanted)
	local found = documents.list_matching_passages(document.blocks, wanted, false)
	assert(#found == 1, ("%q is there %d times"):format(wanted, #found))
	return found[1]
end
local function new_text(passage, text) return { discriminator = "replace text", block = passage.block, start_byte = passage.start_byte, end_byte = passage.end_byte, replacement_text = text } end
local function marks(block, is)
	local all = {}
	for _, mark in ipairs(block.marks) do if mark.discriminator == is then all[#all + 1] = mark end end
	return all
end
local function texts(document)
	local all = {}
	for i, block in ipairs(documents.list_text_blocks(document.blocks)) do all[i] = block.text end
	return all
end
-- What is different between two texts: as much of both as isn't the same at the beginning or the end.
local function differing(before, after)
	local from, last = 1, 0
	while from <= #before and before:byte(from) == after:byte(from) do from = from + 1 end
	while last < #before - from + 1 and last < #after - from + 1 and before:byte(#before - last) == after:byte(#after - last) do last = last + 1 end
	return before:sub(from, #before - last), after:sub(from, #after - last)
end
local function differing_source(world, own, before, after)
	if own.is_text then return differing(before, after) end
	local changed = changed_files(world, before, after)
	assert(#changed == 1, "there are " .. #changed .. " changed files")
	return differing(changed[1].before, changed[1].after)
end

function CHECKS.what_it_says(world, own, eq)
	local document = read(world, own)
	eq(document.title, "Made up", "title")
	local first = document.blocks[1]
	eq(first.discriminator .. first.level .. first.text, "heading1First part", "heading")
	local paragraph = only(document, "Some world, a strong word and a link.").block
	eq(#marks(paragraph, "style"), 2, "looks")
	local emphasized, link, citation, note, code = marks(paragraph, "style")[1], marks(paragraph, "link")[1], marks(paragraph, "citation")[1], marks(paragraph, "footnote")[1], marks(paragraph, "code")[1]
	eq(paragraph.text:sub(emphasized.start_byte + 1, emphasized.end_byte), "wor", "emphasized")
	eq(link.destination .. " " .. link.title .. " " .. paragraph.text:sub(link.start_byte + 1, link.end_byte), "https://example.org/a There a link", "link")
	eq(citation.cited_sources[1].key, "doe99", "citation")
	eq(documents.plain_text_from_blocks(note.blocks), "The note.", "note")
	eq(paragraph.text:sub(code.start_byte + 1, code.end_byte), "code", "code")
	local kinds = {}
	for _, block in ipairs(document.blocks) do
		if block.discriminator ~= "unknown" then kinds[#kinds + 1] = block.discriminator end
	end
	eq(table.concat(kinds, " "), "heading paragraph list table quote code paragraph", "blocks")
	local list, rows = document.blocks[3], document.blocks[4].rows
	eq(#list.items .. tostring(list.is_ordered), "2false", "list")
	eq(documents.plain_text_from_blocks(rows[2][1].blocks) .. #rows .. tostring(rows[1][1].is_header) .. tostring(rows[2][1].is_header), "Pear2truefalse", "table")
end

function CHECKS.one_word_changes_only_that_word(world, own, eq)
	local document = read(world, own)
	for _, case in ipairs({ { "strong", "bold" }, { "First", "Second" }, { "Pear", "Plum" }, { "Quoted", "Said" }, { "two", "2" }, { "return", "local" }, { "Last", "Some" }, { "The note", "A note" }, { "a link", "one" } }) do
		local told = change(world, document, new_text(only(document, case[1]), case[2]))
		eq(#told.data_losses, 0, case[1] .. ": losses")
		local before, after = differing_source(world, own, document.content, told.value.content)
		assert(#before <= #case[1] + 1 and #after <= #case[2] + (own.format == "Word (docx)" and 27 or 0), ("%s: %q became %q"):format(case[1], before, after))
		local wanted, got = texts(document), texts(told.value)
		eq(#got, #wanted, "how many texts")
		for i, text in ipairs(wanted) do
			local passage = only(document, case[1])
			if documents.list_text_blocks(document.blocks)[i] == passage.block then text = text:sub(1, passage.start_byte) .. case[2] .. text:sub(passage.end_byte + 1) end
			eq(got[i], text, "text " .. i)
		end
		eq(#marks(only(told.value, ", and code").block, "citation"), 1, "the citation is still there")
	end
	-- What was read stays as it was.
	eq(document.content, own.content, "the old one")
end

function CHECKS.a_word_that_is_split_by_a_look(world, own, eq)
	local document = read(world, own)
	local told = change(world, document, new_text(only(document, "world"), "globe"))
	local block = only(told.value, "Some globe, a strong word").block
	eq(#marks(block, "link") + #marks(block, "footnote") + #marks(block, "citation"), 3, "the other marks")
	-- It looks like its first letter now, so all of it is emphasized. That is said.
	local look = marks(block, "style")[1]
	eq(look and block.text:sub(look.start_byte + 1, look.end_byte), "globe", "emphasized")
	-- A part that has only one look changes without any loss.
	told = change(world, document, new_text(only(document, "ld, a"), "k, a"))
	eq(#told.data_losses, 0, "losses")
	look = marks(only(told.value, "work, a").block, "style")[1]
	eq(look.end_byte - look.start_byte, 3, "still only three letters")
end

function CHECKS.signs_of_the_format_are_only_text(world, own, eq)
	local document = read(world, own)
	for _, text in ipairs({ "a*b*c", "<b>&amp; &lt;", "[x](y)", "`q` _r_ __s__ ~~t~~", "\\*", "# no | cell ^[n] $x$", "]]> --> \"'", "\195\164\226\130\172\240\159\152\128", "https://example.org/_a_ @doe99" }) do
		for _, where in ipairs({ "strong", "Last", "Pear", "First" }) do
			local told = world.ask(function(told) return document.create_changed_document({ new_text(only(document, where), text) }, told) end)
			assert(told.discriminator == "done", where .. ": " .. text .. ": " .. (told.error_message or told.discriminator))
			eq(#documents.list_matching_passages(told.value.value.blocks, text, false), 1, where .. ": " .. text)
		end
	end
end

function CHECKS.marks_come_and_go(world, own, eq)
	local document = read(world, own)
	for _, mark in ipairs({ { discriminator = "style", text_style = "strong" }, { discriminator = "style", text_style = "emphasized" }, { discriminator = "style", text_style = "struck" }, { discriminator = "style", text_style = "highlighted" }, { discriminator = "code" }, { discriminator = "link", destination = "https://example.org/b?c=d&e=f" } }) do
		local passage = only(document, "words & more")
		mark.start_byte, mark.end_byte = passage.start_byte, passage.end_byte
		local with = change(world, document, { discriminator = "add mark", block = passage.block, mark = mark }).value
		local block = only(with, "Last words & more.").block
		eq(#block.marks, 1, mark.discriminator)
		local got = block.marks[1]
		eq(got.discriminator .. (got.text_style or got.destination or "") .. got.start_byte .. "-" .. got.end_byte, mark.discriminator .. (mark.text_style or mark.destination or "") .. "5-17", "what was asked for")
		local without = change(world, with, { discriminator = "remove mark", block = block, mark = got }).value
		eq(#only(without, "Last words & more.").block.marks, 0, mark.discriminator .. " is gone")
	end
	-- Taking the look of a part of a word away leaves the word.
	local block = only(document, "Some world").block
	local plain = change(world, document, { discriminator = "remove mark", block = block, mark = marks(block, "style")[1] }).value
	eq(#marks(only(plain, "Some world").block, "style"), 1, "only the other look is left")
	local passage = only(document, "Quoted")
	local add_note = { discriminator = "add mark", block = passage.block, mark = { discriminator = "footnote", start_byte = passage.end_byte, end_byte = passage.end_byte, blocks = { { discriminator = "paragraph", text = "Another note.", marks = {} } } } }
	local noted = change(world, document, add_note).value
	local note = marks(only(noted, "Quoted words.").block, "footnote")[1]
	eq(note.start_byte .. documents.plain_text_from_blocks(note.blocks), "6Another note.", "a new note")
	eq(documents.plain_text_from_blocks(marks(only(noted, "Some world").block, "footnote")[1].blocks), "The note.", "the old one is as it was")
	-- The number of a footnote depends only on the document that is changed, and not on one that was made from it.
	if own.is_text then eq(change(world, document, add_note).value.content, noted.content, "the same change again") end
	local gone = change(world, noted, { discriminator = "remove mark", block = only(noted, "Quoted words.").block, mark = note }).value
	eq(#documents.list_matching_passages(gone.blocks, "Another note", false), 0, "the note is gone with its text")
end

function CHECKS.blocks_come_and_go(world, own, eq)
	local document = read(world, own)
	local count = #documents.list_text_blocks(document.blocks)
	local quote = document.blocks[5]
	local more = change(world, document, { discriminator = "insert blocks", previous_block = document.blocks[2], blocks = { { discriminator = "heading", level = 2, text = "New part", marks = {} }, { discriminator = "paragraph", text = "New & strong", marks = { { discriminator = "style", text_style = "strong", start_byte = 6, end_byte = 12 } } } } }).value
	eq(more.blocks[3].discriminator .. more.blocks[3].level .. more.blocks[3].text .. more.blocks[4].text .. more.blocks[4].marks[1].start_byte, "heading2New partNew & strong6", "added")
	eq(#documents.list_text_blocks(more.blocks), count + 2, "and nothing else")
	local again = change(world, more, { discriminator = "remove block", block = more.blocks[3] }, { discriminator = "remove block", block = more.blocks[4] }).value
	eq(table.concat(texts(again), "|"), table.concat(texts(document), "|"), "removed again")
	local first = change(world, document, { discriminator = "insert blocks", previous_block = nil, blocks = { { discriminator = "paragraph", text = "Before all.", marks = {} } } }).value
	eq(first.blocks[1].text .. first.blocks[2].text, "Before all.First part", "at the beginning")
	eq(first.title, "Made up", "the title is still there")
	local list = change(world, document, { discriminator = "insert blocks", previous_block = quote, blocks = { { discriminator = "list", is_ordered = false, first_item_number = 1, items = { { blocks = { { discriminator = "paragraph", text = "x", marks = {} } } }, { blocks = { { discriminator = "paragraph", text = "y", marks = {} } } } } } } }).value
	eq(#only(list, "x").block.text, 1, "a list")
end

function CHECKS.suggestions(world, own, eq)
	local document = read(world, own)
	local suggestion = { author_name = "Somebody & <Co>", suggested_at_unix_seconds = 1700000000, text_replacements = { new_text(only(document, "words & more"), "word") } }
	local told = world.value(function(told) return document.suggest_changes(suggestion, told) end)
	local block = only(told.value, "Last words & more").block
	eq(block.text, "Last words & moreword.", "both are there")
	eq(documents.get_text_with_suggestions_accepted(block), "Last word.", "as if it were accepted")
	local gone, new = marks(block, "deletion")[1], marks(block, "insertion")[1]
	eq(gone.author_name, "Somebody & <Co>", "by whom")
	eq(new.suggested_at_unix_seconds, 1700000000, "when")
	local accepted = change(world, told.value, { discriminator = "accept suggestion", block = block, mark = gone }, { discriminator = "accept suggestion", block = block, mark = new }).value
	eq(texts(accepted)[#texts(accepted)], "Last word.", "accepted")
	eq(#only(accepted, "Last word.").block.marks, 0, "no marks are left")
	local rejected = change(world, told.value, { discriminator = "reject suggestion", block = block, mark = gone }, { discriminator = "reject suggestion", block = block, mark = new }).value
	eq(#only(rejected, "Last words & more.").block.marks, 0, "rejected")
end

function CHECKS.what_cannot_be(world, own, eq)
	local document = read(world, own)
	local other = read(world, own)
	eq(world.ask(function(told) return document.create_changed_document({ new_text(only(other, "strong"), "x") }, told) end).discriminator, "failed", "of another document")
	local passage = only(document, "strong")
	eq(world.ask(function(told) return document.create_changed_document({ { discriminator = "replace text", block = passage.block, start_byte = 5, end_byte = 9999, replacement_text = "x" } }, told) end).discriminator, "failed", "outside of the text")
	eq(world.ask(function(told) return document.create_changed_document({ new_text(passage, "x"), new_text(passage, "y") }, told) end).discriminator, "failed", "twice the same place")
	-- Several changes at once are all about the document as it was.
	local both = change(world, document, new_text(only(document, "strong"), "very strong"), new_text(only(document, "Some"), "S"), new_text(only(document, "Pear"), "")).value
	eq(#documents.list_matching_passages(both.blocks, "S world, a very strong word", false), 1, "several")
	eq(#documents.list_matching_passages(both.blocks, "Pear", false), 0, "an empty cell")
end

-- Whatever is changed where: either the text is exactly what it should be then, or it says that it can't.
function CHECKS.random_changes(world, own, eq)
	local state, document, done, failed = 7, read(world, own), 0, {}
	local function random(count)
		state = (state * 1103515245 + 12345) % 2 ^ 31
		return math.floor(state / 65536) % count
	end
	local PARTS = { "a", " ", "*", "_", "&", "<", ">", "`", "[", "]", "\\", "|", "#", "-", "1.", "\195\164", "word", "\240\159\152\128", "~", "$", "^", "@", "!", ":", "  " }
	for _ = 1, 150 do
		local all = documents.list_text_blocks(document.blocks)
		local block = all[random(#all) + 1]
		local starts = {}
		for at in (block.text .. "x"):gmatch("()[^\128-\191]") do starts[#starts + 1] = at - 1 end
		local from = random(#starts) + 1
		local to = math.min(#starts, from + random(6))
		local text = {}
		for i = 1, random(5) do text[i] = PARTS[random(#PARTS) + 1] end
		local new = table.concat(text)
		local wanted = block.text:sub(1, starts[from]) .. new .. block.text:sub(starts[to] + 1)
		local number
		for i, one in ipairs(all) do if one == block then number = i end end
		local result = world.ask(function(told) return document.create_changed_document({ { discriminator = "replace text", block = block, start_byte = starts[from], end_byte = starts[to], replacement_text = new } }, told) end)
		if result.discriminator == "done" then
			done = done + 1
			local got = documents.list_text_blocks(result.value.value.blocks)
			eq(#got, #all, "as many texts")
			for i, one in ipairs(got) do eq(one.text, i == number and wanted or all[i].text, "text " .. i) end
			document = result.value.value
		else failed[#failed + 1] = ("%q: %q instead of %q: %s"):format(block.text:sub(1, 60), new, block.text:sub(starts[from] + 1, starts[to]), result.error_message or result.discriminator) end
	end
	assert(done >= 120, done .. " of 150 worked:\n" .. table.concat(failed, "\n"))
end

local tests = neighbors.each(support, FORMATS, CHECKS)

-- What somebody else made of it becomes suggestions in the first. What is different is the same for all, whatever format the other has.
tests.two_versions_become_suggestions = neighbors.create_test_in_new_neighbors_world(support, function(world, eq)
	local comparing = require("documents.document_diff")
	local markdown = FORMATS.markdown(world)
	local newer = read(world, markdown, (markdown.content:gsub("a %*%*strong%*%* word", "a very **strong** term"):gsub("Pear", "Plum"):gsub("Quoted words%.", "Quoted words, and more."):gsub("%- two", "- two\n- three"):gsub("<!%-%-.-Last[^\n]*", "")))
	for _, name in ipairs({ "markdown", "html", "epub", "docx" }) do
		local own = FORMATS[name](world)
		local before = read(world, own)
		local counts, whole = { same = 0, changed = 0, added = 0, removed = 0 }, {}
		local differences = comparing.compare_blocks(before.blocks, newer.blocks)
		for _, one in ipairs(differences) do
			counts[one.discriminator] = counts[one.discriminator] + 1
			if one.discriminator == "changed" then
				local old, new = "", ""
				for _, part in ipairs(one.parts) do
					if part.discriminator ~= "added" then old = old .. part.text end
					if part.discriminator ~= "removed" then new = new .. part.text end
				end
				eq(old, one.before.text, "the parts are the old text")
				eq(new, one.after.text, "and the new one")
				whole[#whole + 1] = one.after.text
			end
		end
		-- "Pear" and "Plum" have nothing in common.
eq(counts.changed .. " " .. counts.added .. " " .. counts.removed, "2 2 2", name .. ": what is different")
		-- How a citation is said is calculated in some formats, so nobody can suggest what Markdown has there.
		local other = change(world, before, new_text(only(before, "a strong word"), "a very strong term"), new_text(only(before, "Quoted words"), "Quoted words, and more"), new_text(only(before, "link"), "")).value
		differences, whole = comparing.compare_blocks(before.blocks, other.blocks), {}
		for _, one in ipairs(differences) do if one.discriminator == "changed" then whole[#whole + 1] = one.after.text end end
		eq(#whole, 2, "of the same format")
		local suggested = world.value(function(told) return before.suggest_changes({ text_replacements = comparing.create_text_changes(differences), author_name = "Somebody", suggested_at_unix_seconds = 1700000000 }, told) end).value
		local all = {}
		for _, block in ipairs(documents.list_text_blocks(suggested.blocks)) do all[documents.get_text_with_suggestions_accepted(block)] = true end
		for _, text in ipairs(whole) do assert(all[text], name .. ": it isn't suggested: " .. text) end
	end
end)

return tests
