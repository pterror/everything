-- What the languages have in common that are read as a whole after each change, as what a line means there depends on others: YAML, TOML, INI. (JSON reads only what is looked at: data.json.)
--
--   tree.new(kind, from, to) -> Node, whose places are those of data.language. tree.is_holder(node)
--   tree.add_spot(node, span), add_span: what is empty is one table for all nodes, as there can be hundreds of thousands
--   tree.finish(text, root, comments, twice) -> Read. root: of kind "file", with its items as they were read. It gives them their keys, order and comments. twice: what is wrong with a name that is there twice, or nil if nothing is
--   tree.language(spec) -> a Language (data.language)
--   tree.said(node) -> what it means, as a text that is the same for all that mean the same
--
-- A Spec knows how things are written: each of these gives the parts of an edit, or nil and why not. What they give is read again, and is only used if it says just what was meant and all else means what it did, so that they
-- can leave out what is rare.
--   read(text) -> Read. value(source) -> the Node of a value that stands alone, or nil and why it isn't one, and how many comments are in it
--   set(text, node, source); rename(text, node, name); move(text, a, b): two that follow one another; remove(text, holder, gone): by key
--   add(text, holder, after, new) -> parts, behind how many they really are, as not everything can stand everywhere
--   goes_with(node) -> what goes if this goes, as something can only be there because of what is in it. pieces, copied, source_of, typed_of: as in data.language
local edits = require("text.edit")
local language = require("data.language")
local parts = require("data.edit_parts")
local pieces = require("text.piece_tree")

local M = {}

--: local Entry = language.Entry
--: local Inside = language.ContainerContent
--: local Listed = language.Listed
--: local New = language.New
--: local Part = edits.TextReplacement
--: Span = { from = Number, to = Number }
-- value: of a text, what it says; of others, their source. style: how it's written, in the words of its language. tag, anchor: of YAML, without their marks. comments: those that stand in it by themselves, in the order of the text. same: the one that this is the same as.
-- spots: where else its name stands, as in TOML. spans: all lines that say something of it, if that isn't one piece.
--: Node = { node_type = String, value = String, style = String, tag = String, anchor = String, items = List(Node), comments = List(Span), entry = Entry, over = Optional(Node), inside = Optional(Listed), alias_target = Optional(Node), spots = List(Span), spans = List(Span) }
--: Read = { root = Node, comments = List(Span), starts = List(Entry), mistakes = List(language.Mistake) }
-- A value as a language writes it in one line, whichever it's from; or nil and why it can't.
--: Inline = Function({ Node }, { Optional(String), Optional(String) })
local Spec = {} --: is_interface(Spec)
function Spec.read(file_text, pause)
	--: is(file_text, String); is(pause, Optional(Function({}, {})))
	--: returns(Read)
end
function Spec.value(value_source)
	--: is(value_source, String)
	--: returns(Optional(Node), Optional(String), Number)
end
function Spec.set(file_text, node, value_source)
	--: is(file_text, String); is(node, Node); is(value_source, String)
	--: returns(Optional(List(Part)), Optional(String))
end
function Spec.rename(file_text, node, new_name)
	--: is(file_text, String); is(node, Node); is(new_name, String)
	--: returns(Optional(List(Part)), Optional(String))
end
function Spec.move(file_text, first_node, second_node)
	--: is(file_text, String); is(first_node, Node); is(second_node, Node)
	--: returns(Optional(List(Part)), Optional(String))
end
function Spec.remove(file_text, holder_node, removed_keys)
	--: is(file_text, String); is(holder_node, Node); is(removed_keys, Set(String))
	--: returns(Optional(List(Part)), Optional(String))
end
function Spec.add(file_text, holder_node, preceding_entry_count, new_entries)
	--: is(file_text, String); is(holder_node, Node); is(preceding_entry_count, Number); is(new_entries, List(New))
	--: returns(Optional(List(Part)), Number, Optional(String))
end
function Spec.goes_with(node)
	--: is(node, Node)
	--: returns(Node)
end
function Spec.source_of(typed_text, value_kind)
	--: is(typed_text, String); is(value_kind, String)
	--: returns(Optional(String), Optional(String))
end
function Spec.typed_of(file_text, entry)
	--: is(file_text, String); is(entry, Entry)
	--: returns(String, Boolean, Optional(String))
end
function Spec.copied(file_text, copied_nodes)
	--: is(file_text, String); is(copied_nodes, List(Node))
	--: returns(String)
end
function Spec.pieces(pasted_text, needs_names)
	--: is(pasted_text, String); is(needs_names, Boolean)
	--: returns(Optional(List(New)), Optional(String))
end

local FAILED, WHOLE = parts.FAILED, language.WHOLE
local lines_between = parts.lines_between

-- Never changed.
local NO_NODES, NO_SPANS = {}, {}
--: is(NO_NODES, List(Node)); is(NO_SPANS, List(Span))

function M.new(kind, from, to)
	--: is(kind, String); is(from, Number); is(to, Number)
	--: returns(Node)
	local holds = kind == "record" or kind == "list" or kind == "file"
	return { node_type = kind, value = "", style = "", tag = "", anchor = "", items = holds and {} or NO_NODES, comments = holds and {} or NO_SPANS, spots = NO_SPANS, spans = NO_SPANS,
		entry = { key = "", node_type = kind, name_from = from, name_to = from, value_from = from, value_to = to, start_byte = from, end_byte = to, first = from, full_end_byte = to, index = 1, count = 0, has_above = false } }
end

function M.add_spot(node, span)
	--: is(node, Node); is(span, Span)
	--: returns()
	if node.spots == NO_SPANS then node.spots = { span } else node.spots[#node.spots + 1] = span end
end
function M.add_span(node, span)
	--: is(node, Node); is(span, Span)
	--: returns()
	if node.spans == NO_SPANS then node.spans = { span } else node.spans[#node.spans + 1] = span end
end

-- Moves all of `comments` to the node, and empties the list.
function M.move_comments_to_syntax_tree_node(node, comments)
	--: is(node, Node); is(comments, List(Span))
	--: returns()
	for i, comment in ipairs(comments) do
		node.comments[#node.comments + 1] = comment
		comments[i] = nil
	end
end

-- For a language whose comments are above what they are about: when a line with something begins at line_start_byte, waiting_comments are those since the last such line. Those
-- right above it, without an empty line between, are about it and stay in waiting_comments; the others move to `node`. Comments at the very beginning of the file are about all of
-- it and move, too. line_start_byte counts from 0, as in a Span. first_non_blank_position: where the first byte of the file that is not blank is, counted from 1 as string.find does.
-- Returns where the entry of this line begins with its comments, and where the last comment that moved ends, or 0.
function M.move_detached_comments_to_syntax_tree_node(text, waiting_comments, line_start_byte, first_non_blank_position, node)
	--: is(text, String); is(waiting_comments, List(Span)); is(line_start_byte, Number); is(first_non_blank_position, Number); is(node, Node)
	--: returns(Number, Number)
	local first_byte, first_attached = line_start_byte, #waiting_comments + 1
	for i = #waiting_comments, 1, -1 do
		local comment = waiting_comments[i]
		local _, line_break_count = text:sub((comment and comment.to or 0) + 1, first_byte):gsub("\n", "")
		if not comment or line_break_count > 1 then break end
		first_byte, first_attached = comment.from, i
	end
	-- What a file begins with is about all of it, and stays if its first entry goes.
	if first_byte < first_non_blank_position then first_byte, first_attached = line_start_byte, #waiting_comments + 1 end
	local last_moved_end = 0
	for _ = 1, first_attached - 1 do
		local comment = table.remove(waiting_comments, 1)
		if comment then
			node.comments[#node.comments + 1] = comment
			last_moved_end = math.max(last_moved_end, comment.to)
		end
	end
	return first_byte, last_moved_end
end

-- Ends a list or record that is written in brackets. Its comments are added to all_comments, those of the file.
-- Returns the node and the position after it, counted from 1.
function M.finish_bracketed_syntax_tree_node(node, last_byte, error_message, all_comments)
	--: is(node, Node); is(last_byte, Number); is(error_message, Optional(String)); is(all_comments, List(Span))
	--: returns(Node, Number)
	node.entry.value_to, node.entry.end_byte, node.entry.full_end_byte, node.entry.error_message = last_byte, last_byte, last_byte, error_message
	for _, comment in ipairs(node.comments) do all_comments[#all_comments + 1] = comment end
	return node, last_byte + 1
end

function M.is_holder(node)
	--: is(node, Node)
	--: returns(Boolean)
	return node.node_type == "record" or node.node_type == "list" or node.node_type == "file"
end
local is_holder = M.is_holder

function M.finish(text, root, comments, twice, pause)
	--: is(text, String); is(root, Node); is(comments, List(Span)); is(twice, Optional(String)); is(pause, Optional(Function({}, {})))
	--: returns(Read)
	local starts, mistakes, is_sorted, last_at = {}, {}, true, -1
	--: is(starts, List(Entry)); is(mistakes, List(language.Mistake))
	local function start(entry)
		--: is(entry, Entry)
		--: returns()
		if entry.start_byte < last_at then is_sorted = false end
		last_at = entry.start_byte
		starts[#starts + 1] = entry
	end
	local begins = text:find("%S") or 0
	local function hold(node)
		--: is(node, Node)
		--: returns()
		local own, items, entries, names = node.entry, {}, {}, {}
		--: is(items, List(Entry)); is(entries, List(Entry)); is(names, Map(String, Number))
		local at, held, before = 1, node.comments, nil
		--: is(before, Optional(Entry))
		-- Those before a place; next_from: where what they could belong to begins.
		local function comments_until(place, entry)
			--: is(place, Number); is(entry, Optional(Entry))
			--: returns()
			local first_of = at
			local one, last = held[at], before
			if one and last and one.from < place and one.from >= last.end_byte and lines_between(text, last.full_end_byte + 1, one.from) == 0 then
				last.trailing_comment, last.full_end_byte = text:sub(one.from + 1, one.to), one.to
				at, first_of = at + 1, at + 1
			end
			while true do
				local each = held[at]
				if not each or each.from >= place then break end
				at = at + 1
			end
			-- What a file begins with is about all of it, and stays if its first entry goes.
			local top = held[first_of]
			if entry and not (top and first_of < at and top.from + 1 == begins) then
				for i = at - 1, first_of, -1 do
					local each = held[i]
					if not each or lines_between(text, each.to + 1, entry.first) > 1 then break end
					entry.first, entry.has_above = each.from, true
				end
			end
			for i = first_of, at - 1 do
				local each = held[i]
				if not each then break end
				local new = { key = own.key .. "/~c" .. #items + 1, node_type = "comment", name = nil, name_from = each.from, name_to = each.from, value_from = each.from, value_to = each.to, start_byte = each.from, end_byte = each.to, first = each.from, full_end_byte = each.to, index = 0, count = 0, comma = nil, has_above = false, trailing_comment = nil, error_message = nil, info_message = nil } --: is(new, Entry)
				items[#items + 1] = new
				start(new)
			end
		end
		for i, item in ipairs(node.items) do
			local entry = item.entry
			if pause then pause() end
			comments_until(entry.start_byte, entry)
			local step = node.node_type == "record" and (entry.name or "~n" .. i) or tostring(i - 1)
			local times = (names[step] or 0) + 1
			names[step] = times
			if times > 1 and entry.name and not entry.error_message then entry.error_message = twice end
			item.over, entry.index, entry.count, entry.node_type = node, i, #item.items, item.node_type
			entry.key = own.key .. "/" .. language.escape_name_for_document_entry_key(step) .. (times > 1 and "~d" .. times or "")
			items[#items + 1], entries[i] = entry, entry
			start(entry)
			local why = entry.error_message
			if why then mistakes[#mistakes + 1] = { byte_offset = entry.value_from, error_message = why } end
			if is_holder(item) then
				hold(item)
				local last = item.items[#item.items]
				if last and item.style == "block" then entry.full_end_byte = math.max(entry.full_end_byte, last.entry.full_end_byte) end
			end
			before = entry
		end
		comments_until(math.huge, nil)
		local is_whole = node.node_type == "file"
		local in_brackets = node.style == "flow"
		node.inside = { at = is_whole and WHOLE or own.value_from, key = own.key, kind = node.node_type, items = items, entries = entries, ends = in_brackets and own.value_to - 1 or own.value_to, is_closed = true }
	end
	hold(root)
	if not is_sorted then
		local place = {} --: is(place, Map(Entry, Number))
		for i, one in ipairs(starts) do place[one] = i end
		table.sort(starts, function(a, b)
			if a.start_byte ~= b.start_byte then return a.start_byte < b.start_byte end
			return (place[a] or 0) < (place[b] or 0)
		end)
		table.sort(mistakes, function(a, b) return a.byte_offset < b.byte_offset end)
	end
	return { root = root, comments = comments, starts = starts, mistakes = mistakes }
end

-- What it means ----------------------------------------------------------------------------------

-- One of those that are to be in a list or record: node, or what it means.
--: Want = { name = String, node = Optional(Node), said = String }

local function said_of(node, changed)
	--: is(node, Node); is(changed, Map(Node, List(Want)))
	--: returns(String)
	if node.node_type == "nothing" then return "nothing" elseif node.node_type == "yes or no" then return node.value:lower() end
	if not is_holder(node) then return node.node_type .. " " .. node.tag .. " " .. #node.value .. ":" .. node.value end
	local out, wanted = { node.node_type, " ", node.tag, "(" }, changed[node]
	--: is(out, List(String))
	local function put(name, said)
		--: is(name, String); is(said, String)
		--: returns()
		out[#out + 1], out[#out + 2], out[#out + 3], out[#out + 4] = #name .. ":", name, "=", said
	end
	if wanted then for _, one in ipairs(wanted) do put(one.name, one.node and said_of(one.node, changed) or one.said) end
	else for _, one in ipairs(node.items) do put(one.entry.name or "", said_of(one, changed)) end end
	out[#out + 1] = ")"
	return table.concat(out)
end
local UNCHANGED = {} --: is(UNCHANGED, Map(Node, List(Want)))
function M.canonical_text_from_node(node)
	--: is(node, Node)
	--: returns(String)
	return said_of(node, UNCHANGED)
end

local function wants_of(node)
	--: is(node, Node)
	--: returns(List(Want))
	local out = {} --: is(out, List(Want))
	for i, one in ipairs(node.items) do out[i] = { name = one.entry.name or "", node = one, said = "" } end
	return out
end

-- The way to a node, by which one it is in each.
local function way_to(node)
	--: is(node, Node)
	--: returns(List(Number))
	local out, now = {}, node --: is(out, List(Number)); is(now, Optional(Node))
	while now and now.over do
		table.insert(out, 1, now.entry.index)
		now = now.over
	end
	return out
end
local function at_way(root, way)
	--: is(root, Node); is(way, List(Number))
	--: returns(Optional(Node))
	local now = root --: is(now, Optional(Node))
	for _, i in ipairs(way) do now = now and now.items[i] end
	return now
end

-- In one line, up to where nobody looks any more.
local function glimpse_of(node)
	--: is(node, Node)
	--: returns(String)
	local out, long = {}, 0
	--: is(out, List(String))
	local function put(text)
		--: is(text, String)
		--: returns()
		out[#out + 1], long = text, long + #text
	end
	local function look(one, is_inner)
		--: is(one, Node); is(is_inner, Boolean)
		--: returns()
		if not is_holder(one) then return put((#one.value > 200 and one.value:sub(1, 200) or one.value):gsub("%s+", " ")) end
		if is_inner then put(one.node_type == "list" and "[" or "{") end
		for i, inner in ipairs(one.items) do
			if long > 200 then return end
			if i > 1 then put(", ") end
			if inner.entry.name then put(inner.entry.name .. ": ") end
			look(inner, true)
		end
		if is_inner then put(one.node_type == "list" and "]" or "}") end
	end
	look(node, false)
	return table.concat(out)
end

function M.language(spec)
	--: is(spec, Spec)
	--: returns(language.Language)
	-- The last ones that were read: what was read to see whether an edit is right is asked for right after it's done.
	local known = {} --: is(known, List({ text = String, read = Read }))
	local function read_of(text, pause)
		--: is(text, String); is(pause, Optional(Function({}, {})))
		--: returns(Read)
		local first, second = known[1], known[2]
		if first and first.text == text then return first.read end
		if second and second.text == text then
			known = { second, first }
			return second.read
		end
		local read = spec.read(text, pause)
		table.insert(known, 1, { text = text, read = read })
		known[3] = nil
		return read
	end

	-- The last ones, by which Read they are of.
	local keyed, keys = nil, {} --: is(keyed, Optional(Read)); is(keys, Map(String, Node))
	local function nodes_by_key(now, pause)
		--: is(now, Read); is(pause, Optional(Function({}, {})))
		--: returns(Map(String, Node))
		if keyed == now then return keys end
		local new = {} --: is(new, Map(String, Node))
		local function note(node)
			--: is(node, Node)
			--: returns()
			new[node.entry.key] = node
			if pause then pause() end
			for _, one in ipairs(node.items) do note(one) end
		end
		note(now.root)
		keyed, keys = now, new
		return new
	end

	local function read(content, _, pause)
		--: is(content, pieces.PieceTree); is(pause, language.Pause)
		--: is(_, Optional(language.Before))
		--: returns(language.Doc)
		local text = pieces.get_text(content)
		local now = read_of(text, pause)
		local root, node_of, by_place = now.root, nodes_by_key(now, pause), {}
		--: is(by_place, Map(Number, Node))
		local function note(node)
			--: is(node, Node)
			--: returns()
			if pause then pause() end
			if is_holder(node) then by_place[node.node_type == "file" and WHOLE or node.entry.value_from] = node end
			for _, one in ipairs(node.items) do note(one) end
		end
		note(root)
		local empty = { at = 0, key = "", kind = "file", items = {}, entries = {}, ends = #text, is_closed = true } --: is(empty, Listed)
		local insides = {} --: is(insides, Map(Number, Inside))

		-- lost: how many comments go, or come if it's below 0. The edit, if the text then says that: `changed` in the lists and records in it, and as it did elsewhere. holder: where the entry is that it was about, and index: which one there.
		local function done(made, changed, lost, holder, index)
			--: is(made, List(Part)); is(changed, Map(Node, List(Want))); is(lost, Number); is(holder, List(Number)); is(index, Number)
			--: returns(Optional(language.Edit), Optional(String))
			made = parts.in_order(made)
			if #made == 0 then return nil, parts.NO_CHANGE end
			local new = parts.apply_parts(text, made)
			if not new then return nil, FAILED end
			local then_ = read_of(new, nil)
			if #then_.mistakes > #now.mistakes then
				local old = {} --: is(old, Set(String))
				for _, one in ipairs(now.mistakes) do old[one.error_message] = true end
				for _, one in ipairs(then_.mistakes) do if not old[one.error_message] then return nil, "Can't do this: " .. one.error_message end end
				return nil, FAILED
			end
			if #then_.comments ~= #now.comments - lost or said_of(then_.root, UNCHANGED) ~= said_of(root, changed) then return nil, FAILED end
			local over = at_way(then_.root, holder)
			local one = over and (over.items[math.min(index, #over.items)] or over)
			local entry = one and one.entry
			return { parts = made, key = entry and entry.key or nil, after = entry and (one and is_holder(one) and entry.start_byte or entry.value_from) or 0, lost = lost > 0 and lost or 0 }, nil
		end

		-- Into several lists and records, each once.
		local function add_all(places)
			--: is(places, List(language.Place))
			--: returns(Optional(language.Edit), Optional(String))
			local made, changed, come, first, index = {}, {}, 0, nil, 0
			--: is(made, List(Part)); is(changed, Map(Node, List(Want))); is(first, Optional(Node))
			for _, place in ipairs(places) do
				local over, after, new = by_place[place.at], place.after, place.new
				if not over or changed[over] then return nil, FAILED end
				local names, all = {}, {}
				--: is(names, Set(String)); is(all, List(New))
				for _, one in ipairs(over.items) do names[one.entry.name or ""] = true end
				for i, one in ipairs(new) do
					local name = one.name
					if over.node_type == "record" then
						if not name then return nil, "Items here need a key." end
						local own, n = name, 2
						while names[own] and not one.allows_repeated_name do own, n = name .. " " .. n, n + 1 end
						names[own], name = true, own
					else name = nil end
					all[i] = { name = name, source = one.source, allows_repeated_name = one.allows_repeated_name }
				end
				local own_made, really, why = spec.add(text, over, after, all)
				if not own_made then return nil, why end
				for _, each in ipairs(own_made) do made[#made + 1] = each end
				local wants = wants_of(over)
				for i, one in ipairs(all) do
					local node, no, comments = spec.value(one.source)
					if not node then return nil, no end
					come = come + comments
					table.insert(wants, really + i, { name = one.name or "", node = nil, said = M.canonical_text_from_node(node) })
				end
				changed[over] = wants
				if not first then first, index = over, really + #all end
			end
			if not first then return nil, parts.NO_CHANGE end
			return done(made, changed, -come, way_to(first), index)
		end
		local doc = { content = content, get_text_range = function(from, to) return text:sub(from + 1, to) end, whole = function() return text end, get_container_content = function(at, _)
			--: is(at, Number)
			local node, there = by_place[at], insides[at]
			there = there or language.create_container_content(node and node.inside or empty)
			insides[at] = there
			return there
		end, around = function(place)
			--: is(place, Number)
			local starts = now.starts
			-- A place before all of them is taken to be in the first one.
			local out, found = {}, starts[math.max(1, language.find_index_of_last_document_entry_starting_at_or_before(starts, place))]
			--: is(out, List(Entry))
			if not found then return out end
			local node = node_of[found.key]
			local over = node and node.over or not node and node_of[found.key:match("^(.*)/~c%d+$") or ""] or nil --: is(over, Optional(Node))
			out[1] = found
			while over and over.node_type ~= "file" do
				table.insert(out, 1, over.entry)
				over = over.over
			end
			return out
		end, mistakes = function(_) return now.mistakes end, found = function() return now.mistakes end, set = function(entry, source)
			--: is(entry, Entry); is(source, String)
			local node = node_of[entry.key]
			local over = node and node.over
			if not node or not over then return nil, FAILED end
			local made, why = spec.set(text, node, source)
			if not made then return nil, why end
			local wants, new = wants_of(over), spec.value(source)
			local want = wants[entry.index]
			if want and new then want.node, want.said = nil, M.canonical_text_from_node(new) end
			local edit, no = done(made, { [over] = wants }, 0, way_to(over), entry.index)
			if edit or node.node_type ~= "mistake" then return edit, no end
			-- What is broken may become anything, as long as all else stays.
			made = parts.in_order(made)
			local changed = parts.apply_parts(text, made)
			local then_ = changed and read_of(changed)
			local other = then_ and at_way(then_.root, way_to(node))
			if not other or not want then return nil, no end
			want.said = M.canonical_text_from_node(other)
			return done(made, { [over] = wants }, 0, way_to(over), entry.index)
		end, set_all = function(all)
			--: is(all, List(language.Value))
			local made, changed, first, index = {}, {}, nil, 0
			--: is(made, List(Part)); is(changed, Map(Node, List(Want))); is(first, Optional(Node))
			for _, one in ipairs(all) do
				local node = node_of[one.entry.key]
				local over = node and node.over
				if not node or not over then return nil, FAILED end
				local own, why = spec.set(text, node, one.source)
				if not own then return nil, why end
				for _, each in ipairs(own) do made[#made + 1] = each end
				local wants, new = changed[over] or wants_of(over), spec.value(one.source)
				local want = wants[one.entry.index]
				if want and new then want.node, want.said = nil, M.canonical_text_from_node(new) end
				changed[over] = wants
				if not first then first, index = over, one.entry.index end
			end
			if not first then return nil, parts.NO_CHANGE end
			return done(made, changed, 0, way_to(first), index)
		end, rename = function(entry, name)
			--: is(entry, Entry); is(name, String)
			local node = node_of[entry.key]
			local over = node and node.over
			if not node or not over or over.node_type ~= "record" then return nil, "Array items have no key." end
			for _, one in ipairs(over.items) do if one.entry.name == name and one ~= node then return nil, "“" .. name .. "” already exists." end end
			local made, why = spec.rename(text, node, name)
			if not made then return nil, why end
			local wants = wants_of(over)
			local want = wants[entry.index]
			if want then want.name = name end
			return done(made, { [over] = wants }, 0, way_to(over), entry.index)
		end, move = function(entry, by)
			--: is(entry, Entry); is(by, Number)
			local node = node_of[entry.key]
			local over = node and node.over
			local other = over and over.items[entry.index + by]
			if not node or not over or not other then return nil, "Can't move further." end
			local a, b = node, other
			if by < 0 then a, b = other, node end
			local made, why = spec.move(text, a, b)
			if not made then return nil, why end
			local wants = wants_of(over)
			local i, k = a.entry.index, b.entry.index
			wants[i], wants[k] = wants[k], wants[i]
			return done(made, { [over] = wants }, 0, way_to(over), entry.index + by)
		end, remove = function(all)
			--: is(all, List(Entry))
			local groups, order, going = {}, {}, {}
			--: is(groups, Map(Node, Set(String))); is(order, List(Node)); is(going, Set(Node))
			for _, entry in ipairs(all) do
				local node = node_of[entry.key]
				if node and entry.node_type ~= "comment" then going[spec.goes_with(node)] = true end
			end
			local function goes(node)
				--: is(node, Optional(Node))
				--: returns(Boolean)
				while node do
					if going[node] then return true end
					node = node.over
				end
				return false
			end
			for _, entry in ipairs(all) do
				local node, over, key = node_of[entry.key], nil, entry.key --: is(over, Optional(Node))
				if entry.node_type == "comment" then over = node_of[entry.key:match("^(.*)/~c%d+$") or ""]
				elseif node then
					local whole = spec.goes_with(node)
					over, key = whole.over, whole.entry.key
				end
				if not over or goes(over) then continue end
				local known = groups[over]
				local gone = known or {} --: is(gone, Set(String))
				gone[key] = true
				if not known then groups[over], order[#order + 1] = gone, over end
			end
			local made, changed, first_index = {}, {}, 1
			--: is(made, List(Part)); is(changed, Map(Node, List(Want)))
			for i, over in ipairs(order) do
				local gone, wants, inside = groups[over] or {}, {}, over.inside or empty
				--: is(wants, List(Want))
				local own, why = spec.remove(text, over, gone)
				if not own then return nil, why end
				for _, one in ipairs(own) do made[#made + 1] = one end
				for _, one in ipairs(over.items) do if not gone[one.entry.key] then wants[#wants + 1] = { name = one.entry.name or "", node = one, said = "" } end end
				changed[over] = wants
				if i == 1 then
					local before = 0
					for _, item in ipairs(inside.items) do
						if gone[item.key] then break end
						if item.index > 0 then before = item.index end
					end
					first_index = before + 1
				end
			end
			local first, lost = order[1], 0
			if not first then return nil, parts.NO_CHANGE end
			-- What is put back in the same place doesn't go.
			made = parts.in_order(made)
			for _, one in ipairs(now.comments) do
				for _, part in ipairs(made) do if one.from >= part.pos and one.to <= part.pos + #part.removed and not part.inserted:find(text:sub(one.from + 1, one.to), 1, true) then lost = lost + 1 end end
			end
			return done(made, changed, lost, way_to(first), first_index)
		end, add_all = add_all, add = function(at, key, after, new) return add_all({ { at = at, key = key, after = after, new = new } }) end }
		--: is(doc, language.Doc)
		return doc
	end

	local own = { read = read, source_of = spec.source_of, typed_of = function(doc, entry) return spec.typed_of(doc.whole(), entry) end, glimpse = function(doc, entry)
		--: is(doc, language.Doc); is(entry, Entry)
		local node = nodes_by_key(read_of(doc.whole()))[entry.key]
		return node and glimpse_of(node) or ""
	end, copied = function(doc, entries)
		--: is(doc, language.Doc); is(entries, List(Entry))
		local text = doc.whole()
		local by_key, nodes = nodes_by_key(read_of(text)), {}
		--: is(nodes, List(Node))
		for _, one in ipairs(entries) do nodes[#nodes + 1] = by_key[one.key] end
		return spec.copied(text, nodes)
	end, pieces = spec.pieces } --: is(own, language.Language)
	return own
end

M.Spec = Spec
return M
