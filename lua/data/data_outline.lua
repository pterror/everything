-- What is in a file with data, as a tree that somebody looks at and changes, whatever shows it. The text is the only truth: the tree is read from it, and all that is done is an edit of it. So the text has the
-- undo of both, and either can be shown.
--
--   structure.new({ field, language, description, choice, asking, name, now_ms, wake, say, opened, only_looked, is_derived }) -> Structure. choice, asking: from ui.persistent_state. opened: what out() gave some time. say(text): to the person. key(id): what runs an action, or nil.
--     description: what can be in it (data.description), or nil. Then what isn't set has a line, too, after what is, and typing there sets it; and a line says what is wrong with its value
--     only_looked(): somebody wants to change something while that isn't allowed
--     is_derived (optional): the text was only made to be shown, so values are seen whole, and copied without quotes and escapes
--   Structure: list: for ui.page_description; its items are lines
--     about() -> what the description says of the one that is meant, or nil. pick(key, text): one of the choices of its type
--     line(key) -> Line; whoever asks while drawing is told when it's another one. title(entry) -> what a person calls it. names(line) -> the names that lead there, for one in a list its number, counted from 1
--     let_change(so), can_change(). typing() -> what is being typed, or nil: for a field in the place of what it's for, whose `done` is done(how). give_up() -> whether something was being typed, which is as before now
--     active() -> the entry that is meant. path() -> where that is, as people write it. chosen() -> all that are meant
--     shown(entry): a value as it's seen in a line, a text only in quotes where it could be taken for something else. can_be(entry, kind): whether make(kind) can do it. typed_of(entry): as the language has it. value_of(entry): the same for a single value; how it's written for a record or list. to_text(): the caret of the text goes to where one is here. from_text(): the other way. toggle(key): opens or closes it. press(key): as Enter does there. source(entry): as it's written
--     change(what): the "name" or the "value" is typed; yes becomes no. make(kind): "text" or "number" of what is there. add(), move(by), find(text), next_mistake(). remove(), removing(): what that does, in
--     words, or nil if there's nothing to remove
--     describe(description): what can be in it is that from now on, or nil. show_unset(so): whether what isn't set is seen; what has_all always does
--     doc() -> the text as it's read now (data.language). language.find_document_entry_by_key(doc, key). put(parts, after, kind): changes the text, and nobody is taken there. go_to(key): opens what it's in
--     close(): nobody looks at it any more, so what is still being looked for in the text ends
--     mistakes() -> how many there are, or were before the last change until that is known, or nil if it was never known; wrong() -> what is wrong with the file as a whole, or nil
local asking = require("ui.item_queries")
local changes = require("object_store.change_tracking")
local choices = require("ui.choice")
local controls = require("ui.control")
local descriptions = require("data.description")
local rules_of = require("data.rules")
local json = require("web.json")
local edits = require("text.edit")
local fields = require("ui.text_field")
local language = require("data.language")
local lists = require("ui.list")
local parts = require("data.edit_parts")
local pieces = require("text.piece_tree")
local types = require("net.service_types")

local M = {}

--: local Entry = language.Entry
--: local Doc = language.Doc
--: local Edit = language.Edit
--: Options = { field = fields.Field, language = language.Language, description = Optional(descriptions.Description), choice = choices.ListSelection, query_queue = asking.ItemQueryQueue, name = String, now_ms = Function({}, { Number }), schedule = Function({ Function({}, {}), Number }, {}), show_message = Function({ String }, {}), key = Function({ String }, { Optional(String) }), opened = Optional(List(String)), only_looked = Function({}, {}), is_derived = Optional(Boolean) }
--: is_data_type(Options)
-- count: how many are beside it, with it. over: the line of what it's in, by its number, or 0. is_open: nil if it can't be. in_at, in_key: of what it is in. type, about, why: from the description. unset: it isn't in the file; names: what is missing below in_at, down to it;
-- holds: what counts instead, if that is known.
--: Unset = { names = List(String), default_text = Optional(String) }
--: Line = { entry = Entry, level = Number, count = Number, over = Number, is_expanded = Optional(Boolean), in_at = Number, in_key = String, data_type = Optional(types.DataType), about = Optional(String), error_message = Optional(String), unset = Optional(Unset) }
-- What is being typed: the name or the value of the one at key. of it: is_new: it isn't in the text yet, and comes behind `after` others into what begins at in_at.
--: InlineEdit = { key = String, edited_part = String, field = fields.Field, entry = Optional(Entry), new = Optional(Draft), unset = Optional(Line) }
--: Draft = { in_at = Number, in_key = String, after = Number, name = Optional(String), needs_name = Boolean, level = Number }

-- What is seen of a list or record that is open: a line for each of its items, but for some that are more. As there can be a million, a line is only made when somebody asks. start: how many lines are above its first one.
--: Block = { inside = language.ContainerContent, level = Number, type = Optional(types.DataType), start = Number, has_draft = Boolean, more = List(More), size = Number }
-- An item with others below it. index: its line in the block. own: how many lines it has itself: 0 for what is only shown as what is in it. then_: how many lines come after its own before those of the next item.
--: More = { item = Number, index = Number, own = Number, then_ = Number, inner = Optional(Block) }
-- made, by_key: those lines that somebody has asked for. open: the keys of what is open, and where it begins.
--: Lines = { root = Block, made = Map(Number, Line), by_key = Map(String, Number), open = List(String), opened = List(Number) }

-- What is seen at once of a small file, in lines, so that nobody has to open what would fit anyway; only looked at up to so many bytes.
local ALL_OPEN, SMALL_BYTES = 30, 16384
-- So long others wait while errors are looked for, and so long after a change it goes on with that: whoever types has more to come.
local SLICE_MS, PAUSE_MS = 4, 300
-- The largest text in which the comments that go with an entry are counted while it is only offered.
local COUNTED = 65536
-- The key of what isn't in the text yet; no key of an entry begins so.
local NEW = "new"
-- What the key of a line begins with whose value isn't set.
local UNSET = "unset:"

local function is_real(line)
	--: is(line, Line)
	--: returns(Boolean)
	return line.entry.key ~= NEW and line.unset == nil
end

local function blank(key, name)
	--: is(key, String); is(name, Optional(String))
	--: returns(Entry)
	return { key = key, node_type = "nothing", name = name, name_from = 0, name_to = 0, value_from = 0, value_to = 0, start_byte = 0, end_byte = 0, first = 0, full_end_byte = 0, index = 0, count = 0, has_above = false }
end

-- So many bytes of a value are seen; all of it where it's typed.
local LONG, SHORT = 400, 32

local function begin_of(text, most)
	--: is(text, String); is(most, Number)
	--: returns(String)
	return #text > most and text:sub(1, most):gsub("[\192-\255]?[\128-\191]*$", "") .. "…" or text
end

local holds_others = language.holds_others

function M.new(o)
	--: is(o, Options)
	local field, choice, noted = o.field, o.choice, changes.create_change_log()
	local long = o.is_derived and math.huge or LONG
	-- Read once somebody looks: the file may be shown as text, and be large.
	local doc, is_begun = o.language.read(pieces.from_text(""), nil, nil), false
	-- Where the text was changed since `doc` was read: what was there from `from` to `to`, which is longer by `by` now.
	--: Edited = { from = Number, to = Number, by = Number }
	local edited = nil --: is(edited, Optional(Edited))
	-- Where what is open begins, which goes along with what is typed before it; and by key, what is to be open once the text is read again.
	local opened, to_open = {}, {}
	--: is(opened, Set(Number)); is(to_open, Set(String))
	local is_read, can_change, is_all_open = false, false, false
	local typing = nil --: is(typing, Optional(InlineEdit))
	local list, now_seen = nil, nil --: is(list, Optional(lists.ListBox)); is(now_seen, Optional(Lines))
	for _, key in ipairs(o.opened or {}) do to_open[key] = true end
	local described, shows_unset = o.description, false
	local type_names = described and described.names or {} --: is(type_names, types.NamedTypes)
	local rules = rules_of.new(o.language, described)
	-- By key, as what isn't set begins nowhere.
	local unset_open = {} --: is(unset_open, Set(String))
	for _, key in ipairs(o.opened or {}) do if key:sub(1, #UNSET) == UNSET then unset_open[key] = true end end
	for _, name in ipairs(not o.opened and described and described.initially_expanded_paths or {}) do unset_open[UNSET .. "/" .. name], to_open["/0/" .. name] = true, true end
	is_all_open = o.opened == nil and field.edited_text.content.byte_count <= SMALL_BYTES

	-- The lines -----------------------------------------------------------------------------------

	-- The one value of the file isn't a line of its own if others are in it.
	local function top_of(now)
		--: is(now, Doc)
		--: returns(language.ContainerContent, Optional(Entry))
		local whole = now.get_container_content(language.WHOLE, "")
		local one = whole.entry(1)
		return whole, whole.count == 1 and one and holds_others(one) and one or nil
	end
	-- everything: what is closed, too.
	local function lay_out(everything)
		--: is(everything, Boolean)
		--: returns(Lines)
		local whole, top = top_of(doc)
		local draft = typing and typing.new
		local made, by_key, open, opened_now = {}, {}, {}, {}
		--: is(made, Map(Number, Line)); is(by_key, Map(String, Number)); is(open, List(String)); is(opened_now, List(Number))
		local places = {} --: is(places, List(Number))
		for at in pairs(opened) do places[#places + 1] = at end
		table.sort(places)
		-- The items that have others below them: those that are open, what the file is as a whole, and what something new comes behind.
		local function with_more(inside)
			--: is(inside, language.ContainerContent)
			--: returns(List(Number))
			local out, seen = {}, {} --: is(out, List(Number)); is(seen, Set(Number))
			local function put(i)
				--: is(i, Number)
				--: returns()
				if not seen[i] then seen[i], out[#out + 1] = true, i end
			end
			if everything or is_all_open then
				for i = 1, inside.size do
					local one = inside.item(i)
					if one and holds_others(one) then put(i) end
				end
			else
				local low, high = 1, #places + 1
				while low < high do
					local middle = math.floor((low + high) / 2)
					if (places[middle] or 0) <= inside.at then low = middle + 1 else high = middle end
				end
				while (places[low] or math.huge) <= inside.ends do
					local at = places[low] or 0
					local i = inside.item_at(at)
					local one = inside.item(i)
					local is_it = one and holds_others(one) and one.value_from == at
					if is_it then put(i) end
					low = low + 1
					-- What is open further in is asked for there.
					while is_it and one and (places[low] or math.huge) < one.value_to do low = low + 1 end
				end
			end
			if top and inside == whole then put(whole.item_at(top.start_byte)) end
			if draft and draft.in_at == inside.at and draft.after > 0 then
				local after = inside.entry(draft.after)
				if after then put(inside.item_at(after.start_byte)) end
			end
			table.sort(out)
			return out
		end
		local function put(index, line)
			--: is(index, Number); is(line, Line)
			--: returns()
			made[index], by_key[line.entry.key] = line, index
		end
		local function block_of(inside, level, given_type, path, start)
			--: is(inside, language.ContainerContent); is(level, Number); is(given_type, Optional(types.DataType)); is(path, List(String)); is(start, Number)
			--: returns(Block)
			local type_ = rules.within(doc, inside, given_type)
			local is_here = draft ~= nil and draft.in_at == inside.at
			local function put_new(index)
				--: is(index, Number)
				--: returns()
				put(index, { entry = blank(NEW, draft and draft.name), level = level, count = inside.count + 1, over = start, is_expanded = nil, in_at = inside.at, in_key = inside.key })
			end
			local before = is_here and draft and draft.after == 0 and 1 or 0
			if before == 1 then put_new(start + 1) end
			local more = {} --: is(more, List(More))
			for _, i in ipairs(with_more(inside)) do
				local one = inside.item(i)
				if not one then break end
				local index, own, inner = before + i, one == top and 0 or 1, nil --: is(inner, Optional(Block))
				local is_open = holds_others(one) and (everything or is_all_open or opened[one.value_from] == true)
				if own == 0 then inner = block_of(doc.get_container_content(one.value_from, one.key), level, type_, path, start + index - 1)
				elseif is_open then
					open[#open + 1], opened_now[#opened_now + 1] = one.key, one.value_from
					local own_path, name = { unpack(path) }, one.name --: is(own_path, List(String))
					if type_ then own_path[#own_path + 1] = name or tostring(one.index - 1) end
					inner = block_of(doc.get_container_content(one.value_from, one.key), level + 1, (rules.child(inside, type_, name)), own_path, start + index)
				end
				local then_ = inner and inner.size or 0
				if own == 1 and is_here and draft and draft.after == one.index and one.index > 0 then
					then_ = then_ + 1
					put_new(start + index + then_)
				end
				more[#more + 1] = { item = i, index = index, own = own, then_ = then_, inner = inner }
				before = before + own - 1 + then_
			end
			local size = before + inside.size
			-- What the description has besides, at the place that `path` leads to; `names` of it aren't in the file.
			local function rest(level_, own_type, own_path, names, is_there, over)
				--: is(level_, Number); is(own_type, Optional(types.DataType)); is(own_path, List(String)); is(names, List(String)); is(is_there, Set(String)); is(over, Number)
				--: returns()
				local all = descriptions.fields(own_type)
				for i, one in ipairs(all) do
					if is_there[one.name] then continue end
					local own, missing = { unpack(own_path) }, { unpack(names) } --: is(own, List(String)); is(missing, List(String))
					own[#own + 1], missing[#missing + 1] = one.name, one.name
					local key, is_open = UNSET .. "/" .. table.concat(own, "/"), nil --: is(is_open, Optional(Boolean))
					local one_type = descriptions.plain(one.data_type, type_names)
					local inner = descriptions.find_container_type(one_type, type_names, "record", function() return nil end)
					local count = #descriptions.fields(inner)
					-- What a schema says can go on without end.
					if count > 0 then is_open = everything and described ~= nil and described.has_all or unset_open[key] == true end
					local usual = one.default_value
					local holds = described and described.find_default_text(own) or usual ~= nil and (type(usual) == "string" and usual or json.serialize(usual)) or nil
					local entry = blank(key, one.name)
					entry.index, entry.count = i, count
					size = size + 1
					put(start + size, { entry = entry, level = level_, count = #all, over = over, is_expanded = is_open, in_at = inside.at, in_key = inside.key, data_type = one_type, about = one.description, unset = { names = missing, default_text = holds } })
					if is_open then rest(level_ + 1, inner, own, missing, {}, start + size) end
				end
			end
			if inside.node_type == "record" and type_ and (shows_unset or described and described.has_all) then
				local is_there = {} --: is(is_there, Set(String))
				for _, one in ipairs(language.entries(inside)) do is_there[one.name or ""] = true end
				rest(level, type_, path, {}, is_there, start)
			end
			return { inside = inside, level = level, type = type_, start = start, has_draft = is_here and draft ~= nil and draft.after == 0, more = more, size = size }
		end
		return { root = block_of(whole, 1, described and described.data_type, {}, 0), made = made, by_key = by_key, open = open, opened = opened_now }
	end
	-- The last of them that begins at this line or before; is_item: at this item.
	local function more_at(block, i, is_item)
		--: is(block, Block); is(i, Number); is(is_item, Boolean)
		--: returns(Optional(More))
		local low, high = 0, #block.more
		while low < high do
			local middle = math.floor((low + high + 1) / 2)
			local one = block.more[middle]
			if one and (is_item and one.item or one.index) <= i then low = middle else high = middle - 1 end
		end
		return block.more[low]
	end
	local function line_in(all, index)
		--: is(all, Lines); is(index, Number)
		--: returns(Optional(Line))
		local there, block = all.made[index], all.root
		if there or index < 1 or index > block.size then return there end
		while true do
			-- Drafts and what isn't set are made already, so it's an item.
			local i = index - block.start
			local more = more_at(block, i, false)
			local item, inner, is_open = i - (block.has_draft and 1 or 0), nil, nil --: is(inner, Optional(Block)); is(is_open, Optional(Boolean))
			if more then
				local further = i - more.index + 1 - more.own
				item = more.item
				if further > more.then_ then item = item + further - more.then_ elseif further > 0 then inner = more.inner else is_open = more.inner ~= nil end
			end
			if inner then
				block = inner
				continue
			end
			local inside, type_ = block.inside, block.type
			local one = inside.item(item)
			if not one then return nil end
			local own_type, about, why = rules.said(doc, inside, type_, one)
			local line = { entry = one, level = block.level, count = inside.count, over = block.start, is_expanded = nil, in_at = inside.at, in_key = inside.key, data_type = own_type, about = about, error_message = why } --: is(line, Line)
			if holds_others(one) then line.is_expanded = is_open == true end
			all.made[index], all.by_key[one.key] = line, index
			return line
		end
	end
	local function index_in(all, key)
		--: is(all, Lines); is(key, String)
		--: returns(Optional(Number))
		local there, block = all.by_key[key], all.root
		if there then return there end
		while true do
			local item = block.inside.item_of(key)
			local one = item and block.inside.item(item)
			if not item or not one then return nil end
			local more = more_at(block, item, true)
			local inner = more and more.item == item and more.inner or nil
			if one.key == key then
				if inner and more and more.own == 0 then return nil end
				local index = item + (block.has_draft and 1 or 0)
				if more then index = more.item == item and more.index or more.index + more.own - 1 + more.then_ + item - more.item end
				all.by_key[key] = block.start + index
				return block.start + index
			end
			if not inner then return nil end
			block = inner
		end
	end
	local function all_lines()
		--: returns(List(Line))
		local out, all = {}, lay_out(true) --: is(out, List(Line))
		for i = 1, all.root.size do out[i] = line_in(all, i) end
		return out
	end

	-- The lines as they are now.
	local function up_to_date()
		--: returns(Lines)
		noted:record_read("lines")
		field:get_edit_revision()
		local content, was = field.edited_text.content, now_seen
		if content ~= doc.content and not (is_begun and pieces.is_equal(content, doc.content)) then
			local before, change = nil, edited --: is(before, Optional(language.Before))
			if is_begun and change then
				if content.byte_count == doc.content.byte_count + change.by then before = { doc = doc, from = change.from, to = change.to, by = change.by } end
			end
			doc, is_begun, is_read, edited = o.language.read(content, before, nil), true, false, nil
		end
		if is_read and was then return was end
		for key in pairs(to_open) do
			local one = language.find_document_entry_by_key(doc, key)
			if one and holds_others(one) then opened[one.value_from] = true end
		end
		to_open = {}
		local new = lay_out(false)
		if is_all_open and new.root.size > ALL_OPEN then
			is_all_open = false
			new = lay_out(false)
		end
		for _, at in ipairs(new.opened) do opened[at] = true end
		is_all_open, now_seen, is_read = false, new, true
		return new
	end
	local function again()
		is_read = false
		noted:record_change("lines")
	end
	field.edited_text:subscribe_to_changes(function(a, b, s)
		-- Whoever changes the text needn't be this: a stroke that is given up undoes its edit there (ui.persistent_state).
		again()
		-- Derived text is replaced as a whole, so offsets can't be mapped. Open entries are found again by key, including those that don't exist yet.
		local seen_before = o.is_derived and now_seen
		if seen_before and is_begun then
			for _, key in ipairs(seen_before.open) do to_open[key] = true end
			for _, key in ipairs(o.opened or {}) do if not language.find_document_entry_by_key(doc, key) then to_open[key] = true end end
		end
		local by, then_, all = #s - (b - a), {}, edited
		--: is(then_, Set(Number))
		for at in pairs(opened) do
			if at < a then then_[at] = true elseif at >= b then then_[at + by] = true end
		end
		opened = then_
		if not all then
			edited = { from = a, to = b, by = by }
			return
		end
		local further = math.max(0, b - all.to - all.by)
		edited = { from = math.min(a, all.from), to = all.to + further, by = all.by + by }
	end)
	local function key_at(i)
		--: is(i, Number)
		--: returns(Optional(String))
		local line = line_in(up_to_date(), i)
		return line and line.entry.key
	end
	local function line_of(key)
		--: is(key, String)
		--: returns(Optional(Line))
		local all = up_to_date()
		return line_in(all, index_in(all, key) or 0)
	end
	local function names_to(line)
		--: is(line, Line)
		--: returns(List(String))
		local all, out = up_to_date(), {} --: is(out, List(String))
		local one = line --: is(one, Optional(Line))
		while one do
			table.insert(out, 1, one.entry.name or tostring(one.entry.index))
			one = line_in(all, one.over)
		end
		return out
	end

	local last_index = 1
	local source = { count_items = function() return up_to_date().root.size end, find_key_at = key_at, find_index_of = function(key)
		local index = index_in(up_to_date(), key)
		if index then
			last_index = index
			return index, true
		end
		return last_index, false
	end, get_name = function(key)
		local line = line_of(key)
		if not line then return "" end
		local one = line.entry
		if one.name then return one.name end
		if one.node_type == "comment" or not holds_others(one) then return (o.language.typed_of(doc, one)) end
		return tostring(one.index - 1)
	end } --: is(source, controls.ItemSource)

	local function title(one)
		--: is(one, Entry)
		--: returns(String)
		if one.node_type == "comment" then return "comment" end
		return one.name and "“" .. one.name .. "”" or "item " .. one.index - 1
	end
	local function only_as_text(done)
		--: is(done, String)
		--: returns(String)
		local key = o.key("as_text")
		return "Comments can only be " .. done .. " in the text view" .. (key and " (" .. key .. ")" or "")
	end

	-- What is meant -------------------------------------------------------------------------------

	local function active()
		--: returns(Optional(Line))
		local key = choice.active_key
		local line = key and line_of(key) or nil
		if line then return line end
		local there = key and key_at(math.min((source.find_index_of(key)) or 1, source.count_items()))
		return there and line_of(there) or nil
	end
	local function chosen()
		--: returns(List(Entry))
		local out, now = {}, list
		--: is(out, List(Entry))
		for _, key in ipairs(now and now:list_selected_keys() or {}) do
			local line = line_of(key)
			if line and is_real(line) then out[#out + 1] = line.entry end
		end
		if #out == 0 then
			local line = active()
			if line and is_real(line) then out[1] = line.entry end
		end
		return out
	end
	local function choose(key)
		--: is(key, Optional(String))
		--: returns()
		if not key or not line_of(key) then return end
		choice:set_selected_keys_and_activate_first({ key })
	end
	local function value_of(one)
		--: is(one, Entry)
		--: returns(String)
		if holds_others(one) then return doc.get_text_range(one.value_from, one.value_to) end
		-- A text with CR or another control character is typed as its source, and copied as what it says.
		local said, _, text = o.language.typed_of(doc, one)
		return text or said
	end
	-- Opens all that a byte is in, and goes there.
	local function reveal(at)
		--: is(at, Number)
		--: returns()
		up_to_date()
		local path, _, top = doc.around(at), top_of(doc)
		for i, one in ipairs(path) do if i < #path and one ~= top then opened[one.value_from] = true end end
		again()
		local last = path[#path]
		if last and last ~= top then choose(last.key) end
	end
	local function to_text()
		local line = active()
		if not line or not is_real(line) then return end
		local one, caret = line.entry, field.edited_text.caret
		if caret < one.start_byte or caret > one.end_byte or holds_others(one) and caret > one.value_from then field.edited_text:select(one.value_from, one.value_from) end
	end

	-- Changing ------------------------------------------------------------------------------------

	local function ask_list() if list then list:request_focus() end end
	local function may()
		if can_change then return true end
		o.only_looked()
		return false
	end
	-- kind: what was done, for the undo. now_open: what is to be open then, by key, besides what stays where it is.
	local function apply(edit, why, kind, now_open)
		--: is(edit, Optional(Edit)); is(why, Optional(String)); is(kind, String); is(now_open, Optional(Set(String)))
		--: returns(Boolean)
		if not edit then
			o.show_message(why or "")
			return false
		end
		to_text()
		if now_open then to_open = now_open end
		local made, after = parts.with_line_ends(field.edited_text.content, edit.parts, edit.after)
		field.edited_text:replace_ranges(made, kind, { { anchor = after, caret = after } })
		field:record_change()
		again()
		if edit.key then
			reveal(after)
			choose(edit.key)
		end
		return true
	end
	local function stop_typing()
		typing = nil
		noted:record_change("typing")
		again()
	end
	local function type_at(key, what, text, entry, new, unset)
		--: is(key, String); is(what, String); is(text, String); is(entry, Optional(Entry)); is(new, Optional(Draft)); is(unset, Optional(Line))
		--: returns()
		local own = fields.new({ text = text, now_ms = o.now_ms }, nil)
		own.edited_text:select(0, #text)
		own:request_focus()
		typing = { key = key, edited_part = what, field = own, entry = entry, new = new, unset = unset }
		noted:record_change("typing")
		again()
		choice:set_selected_keys_and_activate_first({ key })
	end
	local function toggle(line, is_open)
		--: is(line, Line); is(is_open, Boolean)
		--: returns()
		if line.unset then unset_open[line.entry.key] = is_open or nil else opened[line.entry.value_from] = is_open or nil end
		again()
	end
	-- Puts a value where there was none.
	local function set_unset(line, text)
		--: is(line, Line); is(text, String)
		--: returns(Boolean)
		local unset, type_ = line.unset, line.data_type
		if not unset or not type_ then return false end
		local kind = descriptions.node_type_from_data_type(type_)
		local source, why = o.language.source_of(text, kind)
		if not source then
			o.show_message(why or "")
			return false
		end
		local names = unset.names
		local new = { { name = names[1], source = source } } --: is(new, List(language.New))
		if #names > 1 then
			-- What it has to be in is given as JSON, which every language takes.
			local inner, ends = (kind == "text" or not (tonumber(text) or text == "true" or text == "false")) and parts.quoted(text) or text, ""
			local around = ""
			for _, name in ipairs(names) do around, ends = around .. "{ " .. parts.quoted(name) .. ": ", ends .. " }" end
			local wrapped, no = o.language.pieces(around .. inner .. ends, true)
			if not wrapped then
				o.show_message(no or "")
				return false
			end
			new = wrapped
		end
		local edit, no = doc.add(line.in_at, line.in_key, doc.get_container_content(line.in_at, line.in_key).count, new)
		local now_open, key = {}, edit and edit.key --: is(now_open, Set(String))
		for i = 2, #names do
			if not key then break end
			now_open[key] = true
			key = key .. "/" .. (names[i] or "")
		end
		if not apply(edit, no, "edit “" .. (line.entry.name or "") .. "”", now_open) then return false end
		choose(key)
		return true
	end
	-- One of the choices of its type.
	local function pick(line, text)
		--: is(line, Line); is(text, String)
		--: returns()
		if line.unset then
			set_unset(line, text)
			return
		end
		local source, why = o.language.source_of(text, line.data_type and descriptions.node_type_from_data_type(line.data_type) or "")
		if not source then return o.show_message(why or "") end
		local edit, no = doc.set(line.entry, source)
		apply(edit, no, "edit " .. title(line.entry), nil)
	end
	local function change(what)
		--: is(what, String)
		--: returns()
		local line = active()
		if not line or line.entry.key == NEW or not may() then return end
		local one, unset = line.entry, line.unset
		if one.node_type == "comment" then return o.show_message(only_as_text("edited")) end
		local options = descriptions.choices(line.data_type)
		if options and what == "value" then
			local now = unset and unset.default_text or not unset and o.language.typed_of(doc, one) or ""
			local at = 0
			for i, each in ipairs(options) do if each == now then at = i end end
			return pick(line, options[at % #options + 1] or "")
		end
		if unset then
			if what == "name" then return o.show_message("Not set. Edit its value to set it.") end
			if line.is_expanded ~= nil and not descriptions.takes_value(line.data_type) then return toggle(line, not line.is_expanded) end
			return type_at(one.key, "value", unset.default_text or "", nil, nil, line)
		end
		if what == "name" then
			local name = one.name
			if not name then return o.show_message("Array items have no key.") end
			return type_at(one.key, "name", name, one, nil)
		end
		if holds_others(one) then return toggle(line, not line.is_expanded) end
		if one.node_type == "yes or no" then
			local said = o.language.typed_of(doc, one)
			local edit, why = doc.set(one, said:lower() == "true" and "false" or "true")
			apply(edit, why, "edit " .. title(one), nil)
			return
		end
		local said = o.language.typed_of(doc, one)
		if one.node_type == "same" then o.show_message("Replaces the alias " .. said .. " here only.") end
		type_at(one.key, "value", said, one, nil)
	end

	-- Whether what was typed is in the text; if not, why is said.
	local function commit(now)
		--: is(now, InlineEdit)
		--: returns(Boolean)
		local text, one, new = now.field:get_text(), now.entry, now.new
		if new then
			local typed_source, why = o.language.source_of(text, "")
			if not typed_source then
				o.show_message(why or "")
				return false
			end
			local edit, no = doc.add(new.in_at, new.in_key, new.after, { { name = new.name, source = typed_source } })
			return apply(edit, no, "add " .. (new.name and "“" .. new.name .. "”" or "an item"), nil)
		end
		local unset = now.unset
		if unset then return unset.unset ~= nil and text == (unset.unset.default_text or "") or set_unset(unset, text) end
		if not one then return true end
		if now.edited_part == "name" then
			if text == one.name then return true end
			local edit, no = doc.rename(one, text)
			return apply(edit, no, "rename " .. title(one), nil)
		end
		local said, is_source = o.language.typed_of(doc, one)
		if text == said then return true end
		local typed_source, why = o.language.source_of(text, one.node_type == "text" and is_source and "" or one.node_type)
		if not typed_source then
			o.show_message(why or "")
			return false
		end
		local edit, no = doc.set(one, typed_source)
		return apply(edit, no, "edit " .. title(one), nil)
	end
	local function done(how)
		--: is(how, String)
		--: returns()
		local now = typing
		if not now then return end
		local new, text = now.new, now.field:get_text()
		if how == "escape" then
			stop_typing()
			if new then choice:set_active_key(key_at(math.min(last_index, source.count_items()))) end
			return ask_list()
		end
		if new and now.edited_part == "name" then
			-- Somebody went elsewhere before there was anything.
			if how == "left" then return stop_typing() end
			for _, other in ipairs(language.entries(doc.get_container_content(new.in_at, new.in_key))) do
				if other.name == text then
					o.show_message("“" .. text .. "” already exists.")
					now.field:request_focus()
					return again()
				end
			end
			new.name = text
			return type_at(NEW, "value", "", nil, new)
		end
		if how == "left" and new and text == "" then return stop_typing() end
		if commit(now) or how == "left" then
			stop_typing()
			if how ~= "left" then ask_list() end
		else
			now.field:request_focus()
			again()
		end
	end

	-- Where something new goes: into what is open or empty, else behind the one that is meant.
	local function place()
		--: returns(language.ContainerContent, Number, Number)
		local line = active()
		if line then
			local one, inside = line.entry, doc.get_container_content(line.in_at, line.in_key)
			if line.unset then return inside, inside.count, line.level - #line.unset.names + 1 end
			if holds_others(one) and (line.is_expanded or one.count == 0) then
				opened[one.value_from] = true
				inside = doc.get_container_content(one.value_from, one.key)
				return inside, inside.count, line.level + 1
			end
			if one.index > 0 then return inside, one.index, line.level end
			local before = 0
			for _, other in ipairs(language.entries(inside)) do if other.start_byte < one.start_byte then before = other.index end end
			return inside, before, line.level
		end
		local whole, top = top_of(doc)
		if top then return doc.get_container_content(top.value_from, top.key), 0, 1 end
		return whole, 0, 1
	end
	local function add()
		if not may() then return end
		if typing then done("left") end
		local inside, after, level = place()
		local new = { in_at = inside.at, in_key = inside.key, after = after, name = nil, needs_name = inside.node_type == "record", level = level } --: is(new, Draft)
		type_at(NEW, new.needs_name and "name" or "value", "", nil, new)
	end
	local function paste(text)
		--: is(text, String)
		--: returns()
		if not may() then return end
		local inside, after = place()
		local new, why = o.language.pieces(text, inside.node_type == "record")
		if not new then return o.show_message(why or "") end
		local edit, no = doc.add(inside.at, inside.key, after, new)
		apply(edit, no, "paste items", nil)
	end
	local function names_of(all)
		--: is(all, List(Entry))
		--: returns(String)
		local first = all[1]
		return #all == 1 and first and title(first) or #all .. " items"
	end
	-- What a removal does, in words.
	local function removal(all, lost)
		--: is(all, List(Entry)); is(lost, Number)
		--: returns(String)
		for _, one in ipairs(all) do if one.node_type == "comment" then lost = lost - 1 end end
		return names_of(all) .. (lost <= 0 and "" or " and " .. (#all == 1 and "its " or "their ") .. (lost == 1 and "comment" or lost .. " comments"))
	end
	local function remove(all)
		--: is(all, List(Entry))
		--: returns(Optional(String))
		if not may() then return nil end
		if #all == 0 then return nil end
		local edit, why = doc.remove(all)
		local said = removal(all, edit and edit.lost or 0)
		if not apply(edit, why, "delete " .. names_of(all), nil) then return nil end
		return said
	end
	local function delete()
		local said, key = remove(chosen()), o.key("undo")
		if said then o.show_message("Deleted " .. said .. (key and " · " .. key .. ": undo" or "")) end
	end
	local function move(by)
		--: is(by, Number)
		--: returns()
		local line = active()
		if not line or not is_real(line) or not may() then return end
		local one, inside = line.entry, doc.get_container_content(line.in_at, line.in_key)
		if one.node_type == "comment" then return o.show_message(only_as_text("moved")) end
		local other = inside.entry(one.index + by)
		if not other then return end
		local now_open = {} --: is(now_open, Set(String))
		for _, key in ipairs(up_to_date().open) do
			for _, pair in ipairs({ { one.key, other.key }, { other.key, one.key } }) do
				local from, to = pair[1] or "", pair[2] or ""
				if key == from or key:sub(1, #from + 1) == from .. "/" then now_open[one.name and key or to .. key:sub(#from + 1)] = true end
			end
		end
		local edit, why = doc.move(one, by)
		apply(edit, why, "move " .. title(one), now_open)
	end
	local function make(kind)
		--: is(kind, String)
		--: returns()
		local line = active()
		if not line or not is_real(line) or not may() then return end
		local one = line.entry
		local said = o.language.typed_of(doc, one)
		local new_source, why = o.language.source_of(said, kind)
		if not new_source then return o.show_message(why or "") end
		local edit, no = doc.set(one, new_source)
		apply(edit, no, "edit " .. title(one), nil)
	end

	-- The list -------------------------------------------------------------------------------------

	local function first_key(e)
		--: is(e, controls.Key)
		--: returns(Boolean)
		-- What a field has no use for is for nobody else either, but for going to the next.
		if typing then return e.key_name ~= "tab" and not (e.is_ctrl_pressed or e.is_super_pressed) end
		if e.is_ctrl_pressed or e.is_super_pressed or e.is_shift_pressed then return false end
		local key, line = e.key_name, active()
		if e.is_alt_pressed then
			if key ~= "up" and key ~= "down" then return false end
			move(key == "up" and -1 or 1)
			return true
		end
		if key == "delete" then if not e.is_repeat then delete() end
		elseif key == "insert" then add()
		elseif not line then return false
		elseif key == "right" then
			if line.is_expanded == false and (line.unset or line.entry.count > 0) then toggle(line, true)
			elseif line.is_expanded then choose(key_at((source.find_index_of(line.entry.key) or 0) + 1)) end
		elseif key == "left" then
			if line.is_expanded then toggle(line, false) else choose(key_at(line.over)) end
		elseif key == "f2" or key == "enter" then
			if not e.is_repeat then
				if holds_others(line.entry) then toggle(line, not line.is_expanded) else change("value") end
			end
		elseif e.text == " " and line.entry.node_type == "yes or no" and can_change then change("value")
		else return false end
		return true
	end
	local KEPT = { enter = true, f2 = true, delete = true, insert = true } --: is(KEPT, Set(String))
	local made = lists.new({ name = o.name, item_source = source, source_queries = o.query_queue:create_queries_for_source(source), list_selection = choice, open_items = function(keys)
		local key = keys[1]
		local line = key and line_of(key)
		if not line then return end
		if holds_others(line.entry) then toggle(line, not line.is_expanded) else change("value") end
	end, on_key_before_list = first_key, should_capture_key = function(e)
		if e.is_ctrl_pressed or e.is_super_pressed or e.is_shift_pressed then return false end
		if e.is_alt_pressed then return e.key_name == "up" or e.key_name == "down" end
		return KEPT[e.key_name or ""] == true
	end, get_copied_text = function(cut)
		local all = {} --: is(all, List(Entry))
		for _, one in ipairs(chosen()) do if one.node_type ~= "comment" then all[#all + 1] = one end end
		if #all == 0 then return nil end
		local text = o.language.copied(doc, all)
		if o.is_derived then
			local values = {} --: is(values, List(String))
			for i, one in ipairs(all) do values[i] = value_of(one) end
			text = table.concat(values, "\n")
		end
		local said = names_of(all)
		if cut then
			local gone = remove(all)
			if not gone then return nil end
			said = gone
		end
		o.show_message((cut and "Cut " or "Copied ") .. said)
		return text
	end, paste_text = paste, get_tree_position = function(key)
		local line = line_of(key)
		if not line then return nil, nil end
		local level, is_open = { depth = line.level, sibling_index = math.max(1, line.entry.index), sibling_count = line.count }, line.is_expanded --: is(level, controls.TreePosition)
		if line.entry.count == 0 and not line.unset then is_open = nil end
		return level, is_open
	end, on_press_before_list = nil })
	list = made

	-- What is wrong ---------------------------------------------------------------------------------

	-- checked: what was found, and in which text. checking: where somebody is on the way.
	--: Checked = { doc = Doc, all = List(rules_of.Found) }
	local is_closed = false
	local checked, checking, wants_next = nil, nil, false --: is(checked, Optional(Checked)); is(checking, Optional(Checked))
	local function next_mistake() end
	-- What is known of the text as it is, or nil: then it's on the way, and whoever looks is told once it's there.
	local function check()
		--: returns(Optional(Checked))
		up_to_date()
		local known, now = checked, checking
		if known and known.doc == doc then return known end
		if now and now.doc == doc then return nil end
		local own, ends_ms, is_first = { doc = doc, all = {} }, 0, true --: is(own, Checked)
		checking, wants_next = own, false
		local go_on = create_step_function(function(pause)
			local function rest() if o.now_ms() >= ends_ms then pause() end end
			local all = {} --: is(all, List(rules_of.Found))
			for _, one in ipairs(rules.mistakes(own.doc, rest)) do
				local entry = one.entry
				-- What is wrong with the whole is said by wrong().
				if not entry or entry.key ~= "/0" or not holds_others(entry) then all[#all + 1] = one end
				rest()
			end
			own.all = all
		end)
		local function go()
			--: returns()
			-- What is there now is begun with once somebody looks at it.
			if checking ~= own or is_closed then return end
			if not is_first and field.edited_text.content ~= own.doc.content then
				checking = nil
				return
			end
			ends_ms = o.now_ms() + SLICE_MS
			if not go_on() then
				o.schedule(go, o.now_ms() + (is_first and known and PAUSE_MS or 0))
				is_first = false
				return
			end
			checked, checking = own, nil
			if is_first then return end
			noted:record_change("lines")
			if wants_next then next_mistake() end
		end
		go()
		return checked == own and own or nil
	end
	-- Takes the person to the one after where they are.
	function next_mistake()
		local now = check()
		if not now then
			wants_next = true
			return o.show_message("Checking for errors…")
		end
		wants_next = false
		local line, all, _, top = active(), {}, top_of(doc)
		--: is(all, List(rules_of.Found))
		-- What is wrong with the whole is said by wrong(), and has no line to go to.
		for _, one in ipairs(now.all) do if not top or one.at ~= top.value_from then all[#all + 1] = one end end
		local from, first = line and line.entry.value_from or -1, all[1]
		if not first then
			local unchecked = described and described.unchecked or {}
			return o.show_message(top and top.error_message or #unchecked > 0 and "No errors. Schema keywords not checked: " .. table.concat(unchecked, ", ") .. "." or "No errors.")
		end
		for _, one in ipairs(all) do
			if one.at > from then
				first = one
				break
			end
		end
		reveal(first.at)
		o.show_message(first.why)
	end
	-- The next line with that in its name, its value, or what is said of it, whether it's set and open or not.
	local function find_line(wanted)
		--: is(wanted, String)
		--: returns(Boolean)
		local all, now, from = all_lines(), choice.active_key, 0
		for i, line in ipairs(all) do if line.entry.key == now then from = i end end
		for i = 1, #all do
			local at = (from + i - 1) % #all + 1
			local line = all[at]
			if not line then break end
			local one, unset = line.entry, line.unset
			local said = (one.name or "") .. "\n" .. (line.about or "") .. "\n" .. (unset and unset.default_text or not unset and not holds_others(one) and doc.get_text_range(one.value_from, one.value_to) or "")
			if not said:lower():find(wanted, 1, true) then continue end
			local level = line.level
			for j = at - 1, 1, -1 do
				local other = all[j]
				if other and other.level < level then
					level = other.level
					toggle(other, true)
				end
			end
			again()
			choose(one.key)
			return true
		end
		return false
	end

	return { doc = function()
		up_to_date()
		return doc
	end, describe = function(new)
		--: is(new, Optional(descriptions.Description))
		described, type_names, checked, checking = new, new and new.names or {}, nil, nil
		rules = rules_of.new(o.language, new)
		again()
	end, show_unset = function(so)
		--: is(so, Boolean)
		shows_unset = so
		again()
	end, entry_of = function(key)
		up_to_date()
		return language.find_document_entry_by_key(doc, key)
	end, put = function(all, after, kind)
		--: is(all, List(edits.TextReplacement)); is(after, Number); is(kind, String)
		local made, place = parts.with_line_ends(field.edited_text.content, all, after)
		field.edited_text:replace_ranges(made, kind, { { anchor = place, caret = place } })
		field:record_change()
		again()
	end, go_to = function(key)
		--: is(key, String)
		up_to_date()
		local one = language.find_document_entry_by_key(doc, key)
		if not one then return end
		reveal(one.start_byte)
		choose(key)
	end, about = function()
		local line = active()
		return line and line.about
	end, pick = function(key, text)
		--: is(key, String); is(text, String)
		local line = line_of(key)
		if not line or not may() then return end
		choose(key)
		pick(line, text)
	end, list = made, line = line_of, names = names_to, title = title, let_change = function(so)
		--: is(so, Boolean)
		if not so and typing then done("left") end
		can_change = so
		again()
	end, can_change = function()
		noted:record_read("lines")
		return can_change
	end, typing = function()
		noted:record_read("typing")
		return typing
	end, done = done, give_up = function()
		if not typing then return false end
		done("escape")
		return true
	end, toggle = function(key)
		--: is(key, String)
		local line = line_of(key)
		if line and line.is_expanded ~= nil then toggle(line, not line.is_expanded) end
	end, press = function(key)
		--: is(key, String)
		choose(key)
		change("value")
	end, active = function()
		local line = active()
		return line and is_real(line) and line.entry or nil
	end, chosen = chosen, path = function()
		up_to_date()
		choice:get_active_key()
		local line = active()
		if not line or line.entry.key == NEW then return "" end
		if line.unset then return (line.entry.key:sub(#UNSET + 2):gsub("/", ".")) end
		local out, path, _, top = "", doc.around(line.entry.start_byte), top_of(doc)
		for _, one in ipairs(path) do
			local name = one.name
			if one == top or one.node_type == "comment" then continue end
			if not name then out = out .. "[" .. one.index - 1 .. "]"
			elseif name:find("^[%a_][%w_%-]*$") then out = out .. (out ~= "" and "." or "") .. name
			else out = out .. '["' .. name .. '"]' end
			if one.key == line.entry.key then break end
		end
		return out
	end, close = function() is_closed = true end, to_text = to_text, from_text = function()
		reveal(field.edited_text.caret)
		ask_list()
	end, change = change, make = make, add = add, remove = delete, move = move, removing = function()
		local all = chosen()
		if #all == 0 then return nil end
		-- This is asked whenever actions are shown. In a large text, how many comments go too is only said after it.
		local edit = doc.content.byte_count <= COUNTED and doc.remove(all) or nil
		return "Delete " .. removal(all, edit and edit.lost or 0)
	end, find = function(text)
		--: is(text, String)
		if text == "" then return end
		local line, all, wanted = active(), doc.whole():lower(), text:lower()
		local from = line and line.entry.key ~= NEW and (holds_others(line.entry) and line.entry.value_from or line.entry.end_byte) or 0
		local at = all:find(wanted, from + 1, true) or all:find(wanted, 1, true)
		if described and find_line(wanted) then return end
		if not at then return o.show_message("“" .. text .. "” not found.") end
		reveal(at - 1)
	end, next_mistake = next_mistake, mistakes = function()
		local now = check() or checked
		return now and #now.all
	end, wrong = function()
		up_to_date()
		local _, top = top_of(doc)
		return top and (top.error_message or described and rules.missing(doc, top, descriptions.plain(described.data_type, type_names)))
	end, typed_of = function(one)
		--: is(one, Entry)
		return o.language.typed_of(doc, one)
	end, value_of = value_of, can_be = function(one, kind)
		--: is(one, Entry); is(kind, String)
		return o.language.source_of((o.language.typed_of(doc, one)), kind) ~= nil
	end, shown = function(one)
		--: is(one, Entry)
		if holds_others(one) then return begin_of(o.language.glimpse(doc, one), SHORT) end
		local source = begin_of(doc.get_text_range(one.value_from, one.value_to), long)
		if one.node_type ~= "text" then return source end
		local said, is_source, lines = o.language.typed_of(doc, one)
		-- CR LF and a lone CR end a line as LF does: only what is shown, the value keeps them.
		if lines then lines = lines:gsub("\r\n?", "\n") end
		if lines and not lines:find("[%z\1-\8\11-\31]") then return begin_of(lines:gsub("\n+$", ""), long) end
		if is_source or said == "" or said:find("^%s") or said:find("%s$") then return source end
		local _, would_be = o.language.source_of(said, "")
		return (would_be == "text" or o.is_derived) and begin_of(said, long) or source
	end, out = function()
		local out = {} --: is(out, List(String))
		for _, key in ipairs(up_to_date().open) do out[#out + 1] = key end
		for key in pairs(unset_open) do out[#out + 1] = key end
		return out
	end }
end

return M
