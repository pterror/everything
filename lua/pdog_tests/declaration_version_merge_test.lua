-- Merging versions of the files that say what is declared (declared_state.declaration_version_merge), and deciding single entries (declared_state.target_entry_decision).
local data_file_entries = require("declared_state.data_file_entries")
local declaration_layers = require("declared_state.declaration_layers")
local declaration_version_merge = require("declared_state.declaration_version_merge")
local entry_documents = require("declared_state.declared_entry_document")
local entry_states = require("declared_state.declared_entry_state")
local languages = require("data.languages")
local target_entry_decision = require("declared_state.target_entry_decision")
local support = ...
local eq = support.eq
local T = {}

local find_format = require("pdog_tests.data_file_format_lookup")
local DOCUMENT_FORMATS = { toml_document_format = find_format("a.toml"), json_document_format = find_format("a.json") }
local PATH, LAYERS = "layers/everywhere/app.toml", "[everywhere]\npriority = 0\n"

-- Returns the merged files and the keys of the entries in conflict.
local function merge_files(common_files, current_files, other_files, conflict_handling)
	local merged = declaration_version_merge.merge_declaration_versions(DOCUMENT_FORMATS, common_files, current_files, other_files, conflict_handling or "declare alternatives")
	local keys = {}
	for i, conflict in ipairs(merged.declaration_merge_conflicts) do keys[i] = entry_states.entry_key_from_path(conflict.conflicting_file_entry_path) end
	return merged.merged_declaration_files, table.concat(keys, " ")
end
local function create_files(text) return { ["layers.toml"] = LAYERS, [PATH] = text } end
local function merge(common, current, other, conflict_handling)
	local files, conflicts = merge_files(create_files(common), create_files(current), create_files(other), conflict_handling)
	return files[PATH], conflicts
end
-- Both computers have to get the same declarations, whichever of them merges.
local function read_statements(text)
	local document, lines = entry_documents.read_declared_entry_document(DOCUMENT_FORMATS, text or ""), {}
	for key, entry in pairs(document.stated_entry_by_key) do lines[#lines + 1] = key .. "=" .. entry_states.canonical_text_from_entry_state(entry.stated_entry_state) end
	for key, entry in pairs(document.undecided_entry_by_key) do
		for _, alternative in ipairs(entry.entry_state_alternatives) do lines[#lines + 1] = key .. "?" .. entry_states.canonical_text_from_entry_state(alternative.alternative_entry_state) end
	end
	table.sort(lines)
	return table.concat(lines, "\n")
end
local function merge_both_ways(common, current, other)
	local text, conflicts = merge(common, current, other)
	local reverse_text, reverse_conflicts = merge(common, other, current)
	eq(read_statements(text), read_statements(reverse_text))
	eq(conflicts, reverse_conflicts)
	return text, conflicts
end

function T.both_sides_keep_their_comments()
	local text, conflicts = merge("[entries]\na = 1\nb = 1\nc = 1\nd = 1\n", "# mine\n[entries]\na = 2\nb = 1\nc = 1\nd = 1\n", "[entries]\na = 1\nb = 1\nc = 1\nd = 2 # theirs\n")
	eq(text, "# mine\n[entries]\na = 2\nb = 1\nc = 1\nd = 2 # theirs\n")
	eq(conflicts, "")
	-- Lines next to each other can't be merged as text, but entries can.
	text, conflicts = merge("[entries]\na = 1\nb = 1\n", "# mine\n[entries]\na = 2\nb = 1\n", "[entries]\na = 1\nb = 2\n")
	eq(text, "# mine\n[entries]\na = 2\nb = 2\n")
	eq(conflicts, "")
end

function T.the_same_entry_changed_twice()
	local common, current, other = "[entries]\na = 1\nb = 1\n", "[entries]\na = 2\nb = 1\n", "[entries]\na = 3\nb = 3\n"
	local text, conflicts = merge_both_ways(common, current, other)
	eq(text, "[entries]\nb = 3\n\n[undecided]\na = [{ value = 2 }, { value = 3 }]\n")
	eq(conflicts, "/a")
	-- Undoing keeps what is there now.
	text, conflicts = merge(common, current, other, "keep current state")
	eq(text, "[entries]\na = 2\nb = 3\n")
	eq(conflicts, "/a")
	-- Changed, and declared as absent or not declared any more.
	conflicts = select(2, merge_both_ways(common, current, "[absent]\na = true\n\n[entries]\nb = 1\n"))
	eq(conflicts, "/a")
	text, conflicts = merge_both_ways(common, current, "[entries]\nb = 1\n")
	eq(conflicts, "/a")
	-- Merging the undecided entry with an unchanged version, a decision and a third value.
	eq(read_statements((merge_both_ways(common, text, common))), read_statements(text))
	local decided_text, decided_conflicts = merge(text, text, "[entries]\na = 9\nb = 1\n")
	eq(decided_text, "[entries]\na = 9\nb = 1\n") eq(decided_conflicts, "")
	conflicts = select(2, merge_both_ways(common, text, "[entries]\na = 7\nb = 1\n"))
	eq(conflicts, "/a")
end

function T.lists_merge_by_item()
	local text, conflicts = merge_both_ways('[entries]\nl = ["a", "b", "c"]\n', '[entries]\nl = ["a", "x", "b", "c"]\n', '[entries]\nl = ["a", "b", "C"]\n')
	eq(conflicts, "")
	eq(text, '[entries]\nl = ["a", "x", "b", "C"]\n')
	-- Only one of two changes is in conflict: the other one is in both alternatives.
	text, conflicts = merge_both_ways('[entries]\nl = ["a", "b", "c", "d"]\n', '[entries]\nl = ["A", "b", "c", "d", "e"]\n', '[entries]\nl = ["AA", "b", "c", "d"]\n')
	eq(conflicts, "/l")
	eq(text, '[undecided]\nl = [{ value = ["A", "b", "c", "d", "e"] }, { value = ["AA", "b", "c", "d", "e"] }]\n')
end

function T.a_value_against_a_record()
	local common = "[entries]\na = 1\nb = 1\n"
	local text, conflicts = merge_both_ways(common, "[entries]\na = 2\nb = 1\n", "[entries]\nb = 2\n[entries.a]\nx = 1\ny = 2\n")
	eq(conflicts:find("/a", 1, true) ~= nil, true)
	local document = entry_documents.read_declared_entry_document(DOCUMENT_FORMATS, text)
	eq(#document.undecided_entry_by_key["/a"].entry_state_alternatives, 2) eq(#document.undecidable_stated_entries, 0)
	eq(document.stated_entry_by_key["/b"].stated_entry_state.expected_entry_value.decimal_integer_text, "2")
end

function T.a_value_against_a_record_with_more_than_values()
	local common, value_text = "[entries]\na = 1\nb = 1\n", "[entries]\na = 2\nb = 1\n"
	for _, record_text in ipairs({
		"[entries]\nb = 2\n[absent.a]\nx = true\n", "[entries]\nb = 2\n[entries.a]\ny = 1\n[absent.a]\nx = true\n", "[entries]\nb = 2\n[undecided.a]\nx = [{ value = 1 }, { value = 2 }]\n",
	}) do
		local text, conflicts = merge_both_ways(common, value_text, record_text)
		eq(conflicts, "/a")
		local document = entry_documents.read_declared_entry_document(DOCUMENT_FORMATS, text)
		eq(#document.undecidable_stated_entries, 0)
		assert(#document.undecided_entry_by_key["/a"].entry_state_alternatives >= 2, text)
		eq(document.stated_entry_by_key["/b"].stated_entry_state.expected_entry_value.decimal_integer_text, "2")
	end
end

function T.an_unreadable_entry_holds_back_only_itself()
	local common, broken = "[entries]\na = 1\nb = 1\n", "[entries]\na = 1\nb = 1\n\n[absent]\na = true\n"
	for _, texts in ipairs({ { broken, "[entries]\na = 1\nb = 2\n" }, { "[entries]\na = 1\nb = 2\n", broken } }) do
		local text, conflicts = merge(common, texts[1], texts[2])
		eq(text, "[entries]\na = 1\nb = 2\n\n[absent]\na = true\n")
		eq(conflicts, "")
		-- Corrected on one side, while the other one changed something else.
		local other_change = "[entries]\na = 1\nb = 3\n\n[absent]\na = true\n"
		text, conflicts = merge_both_ways(broken, "[entries]\na = 5\nb = 1\n", other_change)
		eq(read_statements(text), read_statements("[entries]\na = 5\nb = 3\n"))
		eq(conflicts, "")
	end
end

-- Whatever two versions did: both computers declare the same afterwards, and what one version did is in the result or listed as a conflict.
function T.no_change_is_lost_without_being_listed()
	local seed = 11
	local function random(count)
		seed = (seed * 16807) % 2147483647
		return seed % count + 1
	end
	local PATHS = { { "a" }, { "a", "x" }, { "a", "y" }, { "b" }, { "c", "x" }, { "c", "y", "z" }, { "d" } }
	local null = { discriminator = "null" }
	local function create_state()
		local kind = random(5)
		if kind == 1 then return entry_states.entry_is_absent end
		if kind == 2 then return entry_states.create_value_state({ discriminator = "declared list", declared_list_items = { "i" .. random(3), "j", "k" .. random(3), random(4) == 1 and null or nil } }) end
		return entry_states.create_value_state("v" .. random(4))
	end
	local function change(text)
		for _ = 1, random(4) do
			local path, kind = PATHS[random(#PATHS)], random(6)
			local states, undecided_entries = {}, {}
			if kind == 1 then states[1] = { stated_entry_path = path, stated_entry_state = nil }
			elseif kind == 2 then undecided_entries[1] = { undecided_entry_path = path, entry_state_alternatives = { { alternative_entry_state = create_state() }, { alternative_entry_state = nil } } }
			else states[1] = { stated_entry_path = path, stated_entry_state = create_state() } end
			text = entry_documents.edit_declared_entry_document(DOCUMENT_FORMATS, text, states, undecided_entries) or text
		end
		return text
	end
	local function read(text)
		local document, statements = entry_documents.read_declared_entry_document(DOCUMENT_FORMATS, text or ""), {}
		eq(#document.undecidable_stated_entries, 0, text)
		for key, entry in pairs(document.stated_entry_by_key) do statements[key] = entry_states.canonical_text_from_entry_state(entry.stated_entry_state) end
		for key, entry in pairs(document.undecided_entry_by_key) do
			local texts = {}
			for i, alternative in ipairs(entry.entry_state_alternatives) do texts[i] = entry_states.canonical_text_from_entry_state(alternative.alternative_entry_state) end
			table.sort(texts)
			statements[key] = table.concat(texts, "|")
		end
		return statements
	end
	for _ = 1, 1500 do
		local common = change(change("# declared\n[entries]\n"))
		local current, other = change(common), change(common)
		local text, conflicts = merge_both_ways(common, current, other)
		local common_statements, merged_statements, what = read(common), read(text), table.concat({ common, current, other, text or "" }, "\n=====\n")
		local version_statements = { read(current), read(other) }
		for i, statements in ipairs(version_statements) do
			local keys = {}
			for _, map in ipairs({ common_statements, statements }) do for key in pairs(map) do keys[key] = true end end
			for key in pairs(keys) do
				if statements[key] == common_statements[key] or merged_statements[key] == statements[key] then continue end
				local is_listed = false
				for conflict_key in conflicts:gmatch("%S+") do is_listed = is_listed or key == conflict_key or key:sub(1, #conflict_key + 1) == conflict_key .. "/" end
				-- Two changes of one list can both be in the result, which equals neither then.
				local opposite_statement = version_statements[3 - i][key]
				local is_list_merged = opposite_statement and opposite_statement ~= common_statements[key] and merged_statements[key] and merged_statements[key] ~= opposite_statement
				assert(is_listed or is_list_merged, key .. " of version " .. i .. " is lost:\n" .. what)
			end
		end
	end
end

function T.files_that_cannot_be_read_or_were_deleted()
	-- Nothing can be said about single entries of a broken file: both texts stay, the same on both computers.
	local text, conflicts = merge("[entries]\na = 1\n", "[entries]\na = \n", "[entries]\na = 2\n")
	eq(text, (merge("[entries]\na = 1\n", "[entries]\na = 2\n", "[entries]\na = \n")))
	eq(text, "<<<<<<<\n[entries]\na = \n=======\n[entries]\na = 2\n>>>>>>>\n")
	eq(conflicts, entry_states.entry_key_from_path({}))
	eq((merge("[entries]\na = 1\n", "[entries]\na = \n", "[entries]\na = 2\n", "keep current state")), "[entries]\na = \n")
	text, conflicts = merge("[entries]\na = 1\n", nil, "[entries]\na = 1\n")
	eq(text, nil) eq(conflicts, "")
	text, conflicts = merge_both_ways("[entries]\na = 1\n", nil, "[entries]\na = 2\n")
	eq(conflicts, "/a")
	eq(#entry_documents.read_declared_entry_document(DOCUMENT_FORMATS, text).undecided_entry_by_key["/a"].entry_state_alternatives, 2)
end

function T.layers()
	-- Undecided in one layer: the others stay as they are.
	local function layers(text) return { ["layers.toml"] = text } end
	local files, conflicts = merge_files(layers("[a]\npriority = 1\n[b]\npriority = 2\n"), layers("[a]\npriority = 3\n[b]\npriority = 2\n"), layers("[a]\npriority = 4\n[b]\npriority = 5\n"))
	eq(conflicts, "/a/priority")
	local list = assert(declaration_layers.read_declaration_layers(DOCUMENT_FORMATS, files["layers.toml"]))
	eq(#list.readable_declaration_layers, 1) eq(list.readable_declaration_layers[1].declaration_layer_priority, 5) eq(type(list.unreadable_layer_reasons.a), "string")
	-- A layer that one version removed and the other one still uses stays.
	local used = { ["layers.toml"] = LAYERS, [PATH] = "[entries]\na = 2\n" }
	files = merge_files({ ["layers.toml"] = LAYERS, [PATH] = "[entries]\na = 1\n" }, {}, used)
	assert(files["layers.toml"]:find("everywhere", 1, true))
end

function T.file_names_are_safe()
	for _, name in ipairs({ "a/b", "..", ".git", "ä b", "100%", "A" }) do
		local path = declaration_layers.declaration_file_path_from_location({ located_declaration_layer_name = name, located_declaration_target_key = name })
		assert(path:find("^layers/[%w_-][%w._%%-]*/[%w._%%-]+%.toml$") or path:find("^layers/%%[%w._%%-]*/[%w._%%-]+%.toml$"), path)
		local location = assert(declaration_layers.declaration_location_from_file_path(path))
		eq(location.located_declaration_layer_name, name) eq(location.located_declaration_target_key, name)
	end
end

function T.documents_keep_their_formatting()
	local value = entry_states.create_value_state
	local text = "# top\n[entries]\na = 1 # one\n\n[entries.t]\n  b  = 'x'\n"
	local function edit(source, path, state) return assert(entry_documents.edit_declared_entry_document(DOCUMENT_FORMATS, source, { { stated_entry_path = path, stated_entry_state = state } }, {})) end
	eq(edit(text, { "t", "b" }, value("y")), (text:gsub("'x'", "'y'")))
	local added = edit(text, { "c" }, entry_states.entry_is_absent)
	eq(edit(added, { "c" }, nil), text)
	local document = entry_documents.read_declared_entry_document(DOCUMENT_FORMATS, added)
	eq(document.stated_entry_by_key["/c"].stated_entry_state.expected_entry_value, nil)
	-- The same entry with a value and absent.
	document = entry_documents.read_declared_entry_document(DOCUMENT_FORMATS, "[entries]\na = 1\n[absent]\na = true\n")
	eq(entry_states.entry_key_from_path(document.undecidable_stated_entries[1].unreadable_entry_path), "/a")
end

function T.a_record_is_declared_as_its_entries()
	local function record(fields) return entry_states.create_value_state({ discriminator = "declared record", declared_record_fields = fields }) end
	local function edit(text, path, state) return assert(entry_documents.edit_declared_entry_document(DOCUMENT_FORMATS, text, { { stated_entry_path = path, stated_entry_state = state } }, {})) end
	local state = record({ x = "1", y = { discriminator = "null" }, z = { discriminator = "declared record", declared_record_fields = { q = true } } })
	eq(read_statements(edit("", { "a" }, state)), "/a/x=s1:1\n/a/y=null;\n/a/z/q=true;")
	-- Entries that the record doesn't have go away, and entries next to it stay.
	eq(read_statements(edit("[entries]\nb = 'k'\n[entries.a]\nold = 1\n[undecided.a]\nx = [{ value = 1 }, { absent = true }]\n", { "a" }, state)), "/a/x=s1:1\n/a/y=null;\n/a/z/q=true;\n/b=s1:k")
	eq(read_statements("[json]\na = '{\"x\": null, \"y\": \"1\"}'\n"), "/a/x=null;\n/a/y=s1:1")
end

-- D: declared, T: target, A: agreed, O: original. "-" is absent, "" is nothing.
function T.every_situation_of_an_entry()
	local function state(text)
		if text == "" then return nil end
		return text == "-" and entry_states.entry_is_absent or entry_states.create_value_state(text)
	end
	for _, row in ipairs({
		{ "x", "x", "", "", "already in agreement" }, { "x", "x", "y", "y", "already in agreement" }, { "-", "-", "x", "x", "already in agreement" },
		{ "x", "-", "", "", "write to target" }, { "x", "y", "", "", "conflict" }, { "-", "y", "", "", "conflict" },
		{ "x", "y", "y", "-", "write to target" }, { "-", "y", "y", "-", "write to target" }, { "x", "-", "-", "-", "write to target" },
		{ "x", "y", "x", "-", "declare target state" }, { "x", "-", "x", "-", "declare target state" },
		{ "x", "y", "z", "-", "conflict" }, { "x", "-", "z", "-", "conflict" }, { "-", "y", "z", "-", "conflict" },
		{ "", "x", "x", "y", "restore state before declaration" }, { "", "x", "x", "-", "restore state before declaration" }, { "", "-", "-", "y", "restore state before declaration" },
		{ "", "x", "x", "x", "forget agreement" }, { "", "y", "x", "-", "forget agreement" }, { "", "y", "x", "", "forget agreement" }, { "", "x", "x", "", "forget agreement" },
	}) do
		eq(target_entry_decision.decide_target_entry({ current_declared_state = state(row[1]), current_target_state = state(row[2]), agreed_entry_state = state(row[3]), state_before_declaration = state(row[4]) }), row[5], table.concat(row, "|"))
	end
end

return T
