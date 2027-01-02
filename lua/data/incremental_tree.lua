-- A large text of a language that is read as a whole (data.syntax_tree), read in parts instead: only those that somebody looks at, and after a change only the one that it's in. What can't be cut (data.safe_split_points) is read as a whole as before, and so
-- is all of it for what goes beyond one part and its neighbors, such as renaming what is cut itself.
--
--   split.language(whole, { cut, form, has_sections, is_alone }) -> a Language (data.language) that gives the same as `whole`. cut(text), form(text, path): of data.safe_split_points
--   split.is_cut(language, text) -> whether it would be read in parts, for a text of any size
local cuts = require("data.safe_split_points")
local edits = require("text.edit")
local language = require("data.language")
local parts = require("data.edit_parts")
local pieces = require("text.piece_tree")

local M = {}

--: local Cut = cuts.Cut
--: local Doc = language.Doc
--: local Edit = language.Edit
--: local Entry = language.Entry
--: local Inside = language.ContainerContent
--: local Mistake = language.Mistake
-- has_sections: what stands above the first line in brackets is in the record itself, and what stands below one is in that.
-- is_alone(text): whether what a part says never depends on others, even if something is wrong in it.
--: Options = { cut = Function({ String, language.Pause }, { Optional(cuts.Held) }), form = Function({ String, String }, { Optional(String), Optional(Number), Optional(List(String)) }), has_sections = Boolean, is_alone = Function({ String }, { Boolean }) }
--: is_data_type(Options)
-- One text, which can be a part of several documents, as those before a change have most of it, too. doc: while it's read. insides: of the parts that it is, in the places of the whole.
--: Core = { text = String, doc = Optional(Doc), mistakes = Optional(List(Mistake)), insides = Map(Part, Map(Number, Inside)) }
-- entries, items: how many are in it, once that is known. entries_before, items_before: in the parts above of the same list or record. inner: of one that is cut itself.
--: Part = { from = Number, to = Number, path = String, core = Core, entries = Number, items = Number, is_known = Boolean, entries_before = Number, items_before = Number, inner = Optional(Whole) }
-- A list or record that is cut, or the file. frame: itself, as an entry.
-- where: the parts of names that somebody has seen.
--: Whole = { where = Map(String, Part), key = String, kind = String, parts = List(Part), is_counted = Boolean, frame = Optional(Entry), inside = Optional(Inside), over = Optional(Whole), over_part = Optional(Part) }
-- cores: its parts by their texts, which are used again when it's read as a whole after a change.
--: Made = { cores = Map(String, Core), text = String, top = Whole, part_at = Function({ Number }, { Part, Whole }), alone = Function({ Entry }, { Optional(Part), Optional(Whole) }), inner_doc = Function({ Part }, { Doc }), to_part = Function({ Part, Whole, Entry }, { Entry }) }

local WHOLE = language.WHOLE
-- Why a part can't do something that the whole may.
local NOT_HERE = "not in this part"
local floor, max, min = math.floor, math.max, math.min
-- What is smaller is read at once in a few milliseconds. So many parts stay read.
local LEAST, MOST_READ = 32768, 8
-- A part that has grown to so many bytes is cut again.
local MOST = 65536

local holds_others = language.holds_others
-- What was made of a document of any such language, for what is asked with it. The document has it, and tells it here when it's asked: in a weak table by document it would never be
-- freed, as its functions lead back to the document.
local answer = nil --: is(answer, Optional(Made))
local function made_of(doc)
	--: is(doc, Doc)
	--: returns(Optional(Made))
	local tell = doc.tell_parts
	if not tell then return nil end
	tell()
	local made = answer
	answer = nil
	return made
end
-- By the function that reads, which others that take more pasted languages have, too.
local asked = weak_map() --: is(asked, Map(Function({ pieces.PieceTree, Optional(language.Before), language.Pause }, { Doc }), Options))

function M.language(whole, o)
	--: is(whole, language.Language); is(o, Options)
	--: returns(language.Language)
	-- The parts that are read, the last one that was asked for at the end.
	local open = {} --: is(open, List(Core))
	local function doc_of(core)
		--: is(core, Core)
		--: returns(Doc)
		local there = core.doc
		if there and open[#open] == core then return there end
		for i, one in ipairs(open) do
			if one == core then
				table.remove(open, i)
				break
			end
		end
		open[#open + 1] = core
		local first = open[1]
		if #open > MOST_READ and first then
			table.remove(open, 1)
			first.doc, first.insides = nil, {}
		end
		local doc = there or whole.read(pieces.from_text(core.text), nil, nil)
		core.doc = doc
		return doc
	end
	local function core_of(text)
		--: is(text, String)
		--: returns(Core)
		return { text = text, doc = nil, mistakes = nil, insides = {} }
	end
	local function part_of(from, to, path, core, count)
		--: is(from, Number); is(to, Number); is(path, String); is(core, Core); is(count, Optional(Number))
		--: returns(Part)
		return { from = from, to = to, path = path, core = core, entries = count or 0, items = count or 0, is_known = count ~= nil, entries_before = 0, items_before = 0, inner = nil }
	end

	local function document(content, text, top, cores)
		--: is(content, pieces.PieceTree); is(text, String); is(top, Whole); is(cores, Map(String, Core))
		--: returns(Doc)
		-- What the part has of the list or record that it's a part of.
		local function own_inside(part)
			--: is(part, Part)
			--: returns(Inside)
			local doc = doc_of(part.core)
			if part.path == "" then return doc.get_container_content(WHOLE, "") end
			local one = language.find_document_entry_by_key(doc, part.path)
			return one and doc.get_container_content(one.value_from, one.key) or doc.get_container_content(WHOLE, "")
		end
		-- Whether the text of a part has this in a place where one of its own names can be.
		local function can_have(part, name)
			--: is(part, Part); is(name, String)
			--: returns(Boolean)
			local own, at = part.core.text, 1
			if name == "" then return true end
			while true do
				local found, last = own:find(name, at, true)
				if not found or not last then return false end
				if not o.has_sections or part.from == 0 or own:sub(math.max(1, found - 20), found - 1):find("%[[ \t\"']*$") then return true end
				at = last + 1
			end
		end
		local function counted(all)
			--: is(all, Whole)
			--: returns()
			if all.is_counted then return end
			local entries, items = 0, 0
			for _, one in ipairs(all.parts) do
				if not one.is_known then
					local inside = own_inside(one)
					one.entries, one.items, one.is_known = inside.count, inside.size, true
				end
				one.entries_before, one.items_before = entries, items
				entries, items = entries + one.entries, items + one.items
			end
			all.is_counted = true
		end
		local function size_of(all)
			--: is(all, Whole)
			--: returns(Number, Number)
			counted(all)
			local last = all.parts[#all.parts]
			if not last then return 0, 0 end
			return last.entries_before + last.entries, last.items_before + last.items
		end
		-- A key of the part as one of the whole, or the other way round.
		local function key_from(part, all, key)
			--: is(part, Part); is(all, Whole); is(key, String)
			--: returns(String)
			local path = part.path
			if key == path then return all.key end
			if key:sub(1, #path + 1) ~= path .. "/" then return key end
			local step, further = key:match("^([^/]*)(.*)$", #path + 2)
			step, further = step or "", further or ""
			local comment, without = step:match("^~c(%d+)$"), step:match("^~0n(%d+)$")
			if comment then step = "~c" .. (tonumber(comment) or 0) + part.items_before
			elseif without then step = "~0n" .. (tonumber(without) or 0) + part.entries_before
			elseif all.kind ~= "record" then step = tostring((tonumber(step) or 0) + part.entries_before) end
			return all.key .. "/" .. step .. further
		end
		local function key_to(part, all, key)
			--: is(part, Part); is(all, Whole); is(key, String)
			--: returns(String)
			if key == all.key then return part.path end
			local step, further = key:match("^([^/]*)(.*)$", #all.key + 2)
			step, further = step or "", further or ""
			local comment, without = step:match("^~c(%d+)$"), step:match("^~0n(%d+)$")
			if comment then step = "~c" .. (tonumber(comment) or 0) - part.items_before
			elseif without then step = "~0n" .. (tonumber(without) or 0) - part.entries_before
			elseif all.kind ~= "record" then step = tostring((tonumber(step) or 0) - part.entries_before) end
			return part.path .. "/" .. step .. further
		end
		-- is_own: it's directly in what is cut.
		local function from_part(part, all, one, is_own)
			--: is(part, Part); is(all, Whole); is(one, Entry); is(is_own, Boolean)
			--: returns(Entry)
			local out = language.copy_document_entry_with_shifted_byte_positions(one, part.from)
			out.key = key_from(part, all, one.key)
			if is_own and one.index > 0 then out.index = one.index + part.entries_before end
			return out
		end
		local function to_part(part, all, one)
			--: is(part, Part); is(all, Whole); is(one, Entry)
			--: returns(Entry)
			local out = language.copy_document_entry_with_shifted_byte_positions(one, -part.from)
			out.key = key_to(part, all, one.key)
			if one.index > 0 and not out.key:find("/", #part.path + 2, true) then out.index = one.index - part.entries_before end
			return out
		end
		local function insides_of(part)
			--: is(part, Part)
			--: returns(Map(Number, Inside))
			local core = part.core
			doc_of(core)
			local there = core.insides[part]
			if not there then
				there = {}
				core.insides[part] = there
			end
			return there
		end
		-- All of one that is in the part, in the places of the whole.
		local function whole_inside(part, all, inside, is_own)
			--: is(part, Part); is(all, Whole); is(inside, Inside); is(is_own, Boolean)
			--: returns(Inside)
			local items, entries = {}, {} --: is(items, List(Entry)); is(entries, List(Entry))
			for i = 1, inside.size do
				local one = inside.item(i)
				if not one then break end
				local own = from_part(part, all, one, is_own)
				items[i] = own
				if one.index > 0 then entries[#entries + 1] = own end
			end
			return language.create_container_content({ at = inside.at + part.from, key = key_from(part, all, inside.key), kind = inside.node_type, items = items, entries = entries, ends = inside.ends + part.from, is_closed = inside.is_closed })
		end
		-- Those of a part, as they are in the whole. -2: no list or record begins there.
		local function own_items(part, all)
			--: is(part, Part); is(all, Whole)
			--: returns(Inside)
			local known = insides_of(part)
			local there = known[-2]
			if there then return there end
			there = whole_inside(part, all, own_inside(part), true)
			known[-2] = there
			if all.kind == "record" then for i = 1, there.count do
				local one = there.entry(i)
				if one then all.where[one.key] = part end
			end end
			return there
		end

		local frame_of
		-- The part whose sum of those before is below i.
		local function part_with(all, i, by_items)
			--: is(all, Whole); is(i, Number); is(by_items, Boolean)
			--: returns(Optional(Part))
			local low, high = 1, #all.parts
			while low < high do
				local middle = floor((low + high + 1) / 2)
				local one = all.parts[middle]
				if one and (by_items and one.items_before or one.entries_before) < i then low = middle else high = middle - 1 end
			end
			return all.parts[low]
		end
		local function part_near(all, place)
			--: is(all, Whole); is(place, Number)
			--: returns(Optional(Part))
			local low, high = 1, #all.parts
			while low < high do
				local middle = floor((low + high + 1) / 2)
				local one = all.parts[middle]
				if one and one.from <= place then low = middle else high = middle - 1 end
			end
			return all.parts[low]
		end
		local function inside_of(all)
			--: is(all, Whole)
			--: returns(Inside)
			local there = all.inside
			if there then return there end
			local count, size = size_of(all)
			local is_file = all.kind == "file"
			local frame = not is_file and frame_of(all) or nil
			local function item(i)
				--: is(i, Number)
				--: returns(Optional(Entry))
				local part = i >= 1 and i <= size and part_with(all, i, true) or nil
				if not part then return nil end
				local inner = part.inner
				return inner and frame_of(inner) or own_items(part, all).item(i - part.items_before)
			end
			local own = { at = frame and frame.value_from or WHOLE, key = all.key, node_type = all.kind, count = count, size = size, entry = function(i)
				--: is(i, Number)
				local part = i >= 1 and i <= count and part_with(all, i, false) or nil
				if not part then return nil end
				local inner = part.inner
				return inner and frame_of(inner) or own_items(part, all).entry(i - part.entries_before)
			end, item = item, item_at = function(place)
				--: is(place, Number)
				local part = part_near(all, place)
				if not part then return 0 end
				local inner = part.inner
				if inner then return part.items_before + (frame_of(inner).start_byte <= place and 1 or 0) end
				return part.items_before + own_items(part, all).item_at(place)
			end, item_of = function(key)
				--: is(key, String)
				if key:sub(1, #all.key + 1) ~= all.key .. "/" then return nil end
				local step = key:match("^[^/]*", #all.key + 2) or ""
				local comment = tonumber(step:match("^~c(%d+)$") or "")
				if comment then return comment <= size and comment or nil end
				if all.kind ~= "record" then
					local i = tonumber(step)
					local part = i and i < count and part_with(all, i + 1, false) or nil
					if not part or not i then return nil end
					if part.inner then return part.items_before + 1 end
					local found = own_items(part, all).item_of(key)
					return found and part.items_before + found
				end
				local own_key = all.key .. "/" .. step
				local seen = all.where[own_key]
				if seen then
					local found = own_items(seen, all).item_of(key)
					return found and seen.items_before + found
				end
				-- The name as it stands there, unless it has something that can be written in two ways.
				local name = step:gsub("~1", "/"):gsub("~0", "~"):gsub("~d%d+$", "")
				if name:find("[%c\\\"'\128-\255]") or name:find("^~n%d+$") then name = "" end
				for _, part in ipairs(all.parts) do
					local inner = part.inner
					if inner then if inner.key == own_key then return part.items_before + 1 end
					elseif can_have(part, name) then
						local found = own_items(part, all).item_of(key)
						if found then return part.items_before + found end
					end
				end
				return nil
			end, ends = frame and frame.value_to or #text, is_closed = true, listed = nil } --: is(own, Inside)
			all.inside = own
			return own
		end
		-- The first or last part that isn't cut, and what it's a part of.
		local function leaf_of(all, is_last)
			--: is(all, Whole); is(is_last, Boolean)
			--: returns(Optional(Part), Whole)
			local now = all
			while true do
				local one = now.parts[is_last and #now.parts or 1]
				local inner = one and one.inner
				if not inner then return one, now end
				now = inner
			end
		end
		function frame_of(all)
			--: is(all, Whole)
			--: returns(Entry)
			local there = all.frame
			if there then return there end
			local first, holder = leaf_of(all, false)
			local last = all.parts[#all.parts]
			assert(first and last)
			-- Where one begins with another that is cut, the part has both in it.
			local path, now = first.path, holder --: is(now, Optional(Whole))
			while now and now ~= all do path, now = path:match("^(.*)/") or "", now.over end
			local begin, inner = language.find_document_entry_by_key(doc_of(first.core), path), last.inner
			-- In TOML, each part has the way to where it is in it, and so what ends there.
			local deepest = inner and leaf_of(inner, true)
			if deepest and deepest.path ~= "/0" then last, inner = deepest, nil end
			local ending = inner and frame_of(inner) or language.find_document_entry_by_key(doc_of(last.core), last == deepest and "/0" or last.path)
			assert(begin and ending)
			local out = language.copy_document_entry_with_shifted_byte_positions(begin, first.from)
			out.key, out.count = all.key, (size_of(all))
			local over, over_part, off = all.over, all.over_part, inner and 0 or last.from
			-- What a comment behind the last one ends is a part of what that one is in, but not of its value.
			-- The value of what stands in several places of a TOML text ends with the first.
			if inner or last.path == "/0" or last == deepest then out.value_to = max(out.value_to, (inner and ending.end_byte or ending.value_to) + off) end
			out.end_byte = max(out.end_byte, out.value_to, over and ending.full_end_byte + off or ending.end_byte + off)
			out.full_end_byte = max(out.full_end_byte, ending.full_end_byte + off)
			if over and over_part then
				counted(over)
				out.index = over_part.entries_before + 1
			end
			all.frame = out
			return out
		end

		local top_inside = nil --: is(top_inside, Optional(Inside))
		local function file()
			--: returns(Inside)
			if top.kind == "file" then return inside_of(top) end
			local there = top_inside
			if there then return there end
			local frame, items, entries = frame_of(top), {}, {} --: is(items, List(Entry)); is(entries, List(Entry))
			local first, last = leaf_of(top, false), leaf_of(top, true)
			for i, part in ipairs({ first, last }) do
				local inside, is_past = doc_of(part.core).get_container_content(WHOLE, ""), false
				for k = 1, inside.size do
					local one = inside.item(k)
					if not one then break end
					if one.key == "/0" then
						is_past = true
						if i == 1 then items[#items + 1], entries[1] = frame, frame end
						if i == 1 then break end
					elseif i == 1 or is_past then
						local own = language.copy_document_entry_with_shifted_byte_positions(one, part.from)
						if one.node_type == "comment" then own.key = "/~c" .. #items + 1 end
						items[#items + 1] = own
						if own.index > 0 then entries[#entries + 1] = own end
					end
				end
			end
			local out = language.create_container_content({ at = WHOLE, key = "", kind = "file", items = items, entries = entries, ends = #text, is_closed = true })
			top_inside = out
			return out
		end
		-- The part that isn't cut and has this place in it, and what it's a part of.
		local function part_at(place)
			--: is(place, Number)
			--: returns(Part, Whole)
			local now = top
			while true do
				local one = part_near(now, place)
				assert(one)
				local inner = one.inner
				if not inner then return one, now end
				now = inner
			end
		end
		-- The part that has all of the entry, or nil: then it's cut itself, or of the file.
		local function alone(one)
			--: is(one, Entry)
			--: returns(Optional(Part), Optional(Whole))
			local part, all = part_at(one.start_byte)
			if one.key:sub(1, #all.key + 1) ~= all.key .. "/" or all.kind ~= "file" and #all.key == 0 then return nil, nil end
			return part, all
		end

		local function inside(at, key)
			--: is(at, Number); is(key, String)
			--: returns(Inside)
			if at == WHOLE then return file() end
			local now = top
			while true do
				if now.kind ~= "file" and frame_of(now).value_from == at then return inside_of(now) end
				local part = part_near(now, at)
				assert(part)
				local inner = part.inner
				if not inner then
					local known = insides_of(part)
					local there = known[at] or whole_inside(part, now, doc_of(part.core).get_container_content(at - part.from, key), false)
					known[at] = there
					return there
				end
				now = inner
			end
		end

		-- Changes -------------------------------------------------------------------------------------

		local function as_whole()
			--: returns(Doc)
			return whole.read(content, nil, nil)
		end
		-- Parts that follow one another, as one.
		local function together(all, i, k)
			--: is(all, Whole); is(i, Number); is(k, Number)
			--: returns(Optional(Part))
			local first, last = all.parts[i], all.parts[k]
			for j = i, k do if not all.parts[j] or all.parts[j].inner then return nil end end
			if not first or not last then return nil end
			if i == k then return first end
			local out = part_of(first.from, last.to, first.path, core_of(text:sub(first.from + 1, last.to)), nil)
			out.entries_before, out.items_before = first.entries_before, first.items_before
			return out
		end
		--: Do = Function({ Doc }, { Optional(Edit), Optional(String) })
		-- The same edit in the whole, if the part still has something in it.
		local function in_part(part, all, act)
			--: is(part, Part); is(all, Whole); is(act, Do)
			--: returns(Optional(Edit), Optional(String))
			local edit, why = act(doc_of(part.core))
			if not edit then return nil, why end
			for _, one in ipairs(edit.parts) do if o.has_sections and part.from > 0 and one.pos == 0 and one.inserted:find("%S") and not one.inserted:find("^%s*%[") then return nil, NOT_HERE end end
			local new = parts.apply_parts(part.core.text, parts.in_order(edit.parts))
			local form = new and o.form(new, part.path)
			if not form and new ~= text then
				-- It may stand differently among the others than alone.
				local held = new and language.find_document_entry_by_key(whole.read(pieces.from_text(new), nil, nil), part.path)
				if part.path ~= "" and (not held or held.count == 0) then return nil, NOT_HERE end
			end
			local made = {} --: is(made, List(edits.TextReplacement))
			for i, one in ipairs(edit.parts) do made[i] = { pos = one.pos + part.from, removed = one.removed, inserted = one.inserted } end
			local key = edit.key
			return { parts = made, key = key and key_from(part, all, key), after = edit.after + part.from, lost = edit.lost }, nil
		end
		local function joined(all)
			--: is(all, List(Edit))
			--: returns(Optional(Edit), Optional(String))
			local first = all[1]
			if not first then return nil, parts.NO_CHANGE end
			local made, lost, before = {}, 0, 0 --: is(made, List(edits.TextReplacement))
			for i, edit in ipairs(all) do
				lost = lost + edit.lost
				for _, one in ipairs(edit.parts) do
					made[#made + 1] = one
					if i > 1 and one.pos < first.after then before = before + #one.inserted - #one.removed end
				end
			end
			made = parts.in_order(made)
			if #made == 0 then return nil, parts.NO_CHANGE end
			return { parts = made, key = first.key, after = first.after + before, lost = lost }, nil
		end
		local function place_of(all, part)
			--: is(all, Whole); is(part, Part)
			--: returns(Number)
			for i, one in ipairs(all.parts) do if one == part then return i end end
			return 0
		end
		-- What only the whole can do, or say why it can't be done.
		local function or_whole(edit, why, act)
			--: is(edit, Optional(Edit)); is(why, Optional(String)); is(act, Do)
			--: returns(Optional(Edit), Optional(String))
			if edit or why ~= NOT_HERE then return edit, why end
			return act(as_whole())
		end
		local function has_name(all, name)
			--: is(all, Whole); is(name, String)
			--: returns(Boolean)
			return inside_of(all).item_of(all.key .. "/" .. language.escape_name_for_document_entry_key(name)) ~= nil
		end
		-- The part and what is behind it in it, for what is new in one that is cut or in a part; nil if that can't be said of a single one.
		local function to_place(at, key, after, new)
			--: is(at, Number); is(key, String); is(after, Number); is(new, List(language.New))
			--: returns(Optional(Part), Optional(Whole), Optional(language.Place))
			local now = top
			while true do
				if now.kind == "file" or frame_of(now).value_from ~= at then
					local part = part_near(now, at)
					if not part then return nil, nil, nil end
					local inner = part.inner
					if not inner then return part, now, { at = at - part.from, key = key_to(part, now, key), after = after, new = new } end
					now = inner
					continue
				end
				counted(now)
				local part = part_with(now, max(1, after), false)
				if not part or part.inner then return nil, nil, nil end
				local own = own_inside(part)
				local all, taken = {}, {} --: is(all, List(language.New)); is(taken, Set(String))
				for i, one in ipairs(new) do
					local name = one.name
					if name and now.kind == "record" then
						local free, n = name, 2
						while not one.allows_repeated_name and (taken[free] or has_name(now, free)) do free, n = name .. " " .. n, n + 1 end
						taken[free], name = true, free
					end
					all[i] = { name = name, source = one.source, allows_repeated_name = one.allows_repeated_name }
				end
				return part, now, { at = own.at, key = own.key, after = after - part.entries_before, new = all }
			end
		end
		-- Each part does what is its own.
		--: Group = { part = Part, all = Whole, values = List(language.Value), places = List(language.Place) }
		local function group_of(groups, part, all)
			--: is(groups, List(Group)); is(part, Part); is(all, Whole)
			--: returns(Group)
			for i = #groups, 1, -1 do
				local one = groups[i]
				if one and one.part == part then return one end
			end
			local new = { part = part, all = all, values = {}, places = {} } --: is(new, Group)
			groups[#groups + 1] = new
			return new
		end
		local function each_group(groups, act)
			--: is(groups, List(Group)); is(act, Function({ Group, Doc }, { Optional(Edit), Optional(String) }))
			--: returns(Optional(Edit), Optional(String))
			local out = {} --: is(out, List(Edit))
			for _, one in ipairs(groups) do
				local edit, why = in_part(one.part, one.all, function(doc) return act(one, doc) end)
				if edit then out[#out + 1] = edit elseif why ~= parts.NO_CHANGE then return nil, why end
			end
			return joined(out)
		end

		local function set_all(values)
			--: is(values, List(language.Value))
			--: returns(Optional(Edit), Optional(String))
			local groups = {} --: is(groups, List(Group))
			for _, one in ipairs(values) do
				local part, all = alone(one.entry)
				if not part or not all then return as_whole().set_all(values) end
				local own = group_of(groups, part, all)
				own.values[#own.values + 1] = { entry = to_part(part, all, one.entry), source = one.source }
			end
			local edit, why = each_group(groups, function(own, doc) return doc.set_all(own.values) end)
			return or_whole(edit, why, function(doc) return doc.set_all(values) end)
		end
		local function add_all(places)
			--: is(places, List(language.Place))
			--: returns(Optional(Edit), Optional(String))
			local groups = {} --: is(groups, List(Group))
			for _, one in ipairs(places) do
				local part, all, place = to_place(one.at, one.key, one.after, one.new)
				if not part or not all or not place then return as_whole().add_all(places) end
				local own = group_of(groups, part, all)
				own.places[#own.places + 1] = place
			end
			local edit, why = each_group(groups, function(own, doc) return doc.add_all(own.places) end)
			return or_whole(edit, why, function(doc) return doc.add_all(places) end)
		end
		local mistakes = nil --: is(mistakes, Optional(List(Mistake)))
		local doc = { content = content, get_text_range = function(from, to) return text:sub(from + 1, to) end, whole = function() return text end, get_container_content = inside, around = function(place)
			--: is(place, Number)
			local out, now = {}, top --: is(out, List(Entry))
			-- Before the first word of a part, one is still in what is above.
			local lowest, over = part_at(place)
			local all = doc_of(lowest.core).around(place - lowest.from)
			local begin = all[#all]
			if lowest.from > 0 and begin and (begin.start_byte > place - lowest.from or begin.key == lowest.path and lowest ~= over.parts[1] and own_items(lowest, over).item_at(place) == 0) then place = lowest.from - 1 end
			while true do
				local part = part_near(now, place)
				if not part then return out end
				local inner = part.inner
				if now.kind ~= "file" then out[#out + 1] = frame_of(now) end
				if inner then
					now = inner
					continue
				end
				local own = doc_of(part.core).around(place - part.from)
				local first = own[1]
				-- A comment that belongs to nothing.
				if first and top.kind ~= "file" and first.key ~= "/0" then
					local all = file()
					return { all.item(all.item_at(place)) }
				end
				-- Where a TOML list of tables goes on, the name of the list stands in the first line of the part, too.
				local deepest = own[#own]
				if deepest and deepest.key == part.path and part ~= now.parts[1] then
					local items = own_items(part, now)
					out[#out + 1] = items.item(items.item_at(place))
				end
				for _, one in ipairs(own) do if #one.key > #part.path then out[#out + 1] = from_part(part, now, one, not one.key:find("/", #part.path + 2, true)) end end
				return out
			end
		end, mistakes = function(pause)
			--: is(pause, Optional(Function({}, {})))
			local known = mistakes
			if known then return known end
			local out = {} --: is(out, List(Mistake))
			local function look(all)
				--: is(all, Whole)
				--: returns()
				for _, part in ipairs(all.parts) do
					local inner, core = part.inner, part.core
					if inner then
						look(inner)
						continue
					end
					local own = core.mistakes
					if not own then
						-- Not to keep all of them.
						own = (core.doc or whole.read(pieces.from_text(core.text), nil, nil)).mistakes(nil)
						core.mistakes = own
						if pause then pause() end
					end
					for _, one in ipairs(own) do out[#out + 1] = { byte_offset = one.byte_offset + part.from, error_message = one.error_message } end
				end
			end
			look(top)
			mistakes = out
			return out
		end, found = function() return mistakes end, apart = nil, set = function(entry, source)
			--: is(entry, Entry); is(source, String)
			local part, all = alone(entry)
			if not part or not all then return as_whole().set(entry, source) end
			local edit, why = in_part(part, all, function(own) return own.set(to_part(part, all, entry), source) end)
			return or_whole(edit, why, function(own) return own.set(entry, source) end)
		end, set_all = set_all, add_all = add_all, rename = function(entry, name)
			--: is(entry, Entry); is(name, String)
			local part, all = alone(entry)
			if not part or not all then return as_whole().rename(entry, name) end
			if all.kind == "record" and entry.key == all.key .. "/" .. (entry.key:match("[^/]*$") or "") and has_name(all, name) and entry.name ~= name then return nil, "“" .. name .. "” already exists." end
			local edit, why = in_part(part, all, function(own) return own.rename(to_part(part, all, entry), name) end)
			return or_whole(edit, why, function(own) return own.rename(entry, name) end)
		end, move = function(entry, by)
			--: is(entry, Entry); is(by, Number)
			local part, all = alone(entry)
			if not part or not all then return as_whole().move(entry, by) end
			local own, is_direct = part, not entry.key:find("/", #all.key + 2, true) --: is(own, Optional(Part))
			if is_direct then
				counted(all)
				local other = part_with(all, entry.index + by, false)
				if entry.index + by < 1 or entry.index + by > size_of(all) then return nil, "Can't move further." end
				local i, k = place_of(all, part), other and place_of(all, other) or 0
				own = together(all, min(i, k), max(i, k))
			end
			if not own then return as_whole().move(entry, by) end
			local with = own
			local edit, why = in_part(with, all, function(doc_) return doc_.move(to_part(with, all, entry), by) end)
			return or_whole(edit, why, function(doc_) return doc_.move(entry, by) end)
		end, remove = function(all_)
			--: is(all_, List(Entry))
			local first, home, low, high = nil, nil, 0, 0 --: is(first, Optional(Part)); is(home, Optional(Whole))
			local count = 0
			for _, one in ipairs(all_) do
				local part, all = alone(one)
				if not part or not all or home and home ~= all then return as_whole().remove(all_) end
				local i = place_of(all, part)
				low, high = first and min(low, i) or i, max(high, i)
				first, home = first or part, all
				if one.index > 0 and not one.key:find("/", #all.key + 2, true) then count = count + 1 end
			end
			local all = home
			if not all then return nil, parts.NO_CHANGE end
			-- Who is meant then: the one behind the first that go, which can be in the next part.
			local going, after = {}, 0 --: is(going, Set(String)); is(after, Number)
			for _, one in ipairs(all_) do
				if one.index > 0 and not one.key:find("/", #all.key + 2, true) then
					going[one.key], after = true, after == 0 and one.index or min(after, one.index)
				end
			end
			local begins = after
			local behind = after > 0 and inside_of(all).entry(after) or nil
			while behind and going[behind.key] do
				after = after + 1
				behind = inside_of(all).entry(after)
			end
			local function gone(edit_of)
				--: is(edit_of, Part)
				--: returns(Optional(Edit), Optional(String))
				local there = {} --: is(there, List(Entry))
				for i, one in ipairs(all_) do there[i] = to_part(edit_of, all, one) end
				return in_part(edit_of, all, function(own) return own.remove(there) end)
			end
			counted(all)
			-- One of them has to stay, so that it's known how it's written.
			while true do
				local own = together(all, low, high)
				local a, b = all.parts[low], all.parts[high]
				if not own or not a or not b then break end
				if count < b.entries_before + b.entries - a.entries_before then
					local edit = gone(own)
					if not edit then break end
					if behind and behind.start_byte >= own.to then
						local by = 0
						for _, one in ipairs(edit.parts) do by = by + #one.inserted - #one.removed end
						edit.key = all.kind == "record" and behind.key or all.key .. "/" .. begins - 1
						edit.after = (holds_others(behind) and behind.start_byte or behind.value_from) + by
					end
					return edit, nil
				end
				if low > 1 then low = low - 1 elseif high < #all.parts then high = high + 1 else break end
			end
			return or_whole(nil, NOT_HERE, function(own) return own.remove(all_) end)
		end, add = function(at, key, after, new)
			--: is(at, Number); is(key, String); is(after, Number); is(new, List(language.New))
			return add_all({ { at = at, key = key, after = after, new = new } })
		end } --: is(doc, Doc)
		local made = { cores = cores, text = text, top = top, part_at = part_at, alone = alone, inner_doc = function(part) return doc_of(part.core) end, to_part = to_part } --: is(made, Made)
		doc.tell_parts = function() answer = made end
		return doc
	end
	-- The wholes in its parts know where they are.
	local function linked(all)
		--: is(all, Whole)
		--: returns(Whole)
		for _, one in ipairs(all.parts) do
			local inner = one.inner
			if inner then inner.over, inner.over_part = all, one end
		end
		return all
	end

	local function built(text, held, key, known, new)
		--: is(text, String); is(held, cuts.Held); is(key, String); is(known, Map(String, Core)); is(new, Map(String, Core))
		--: returns(Whole)
		local out = { where = {}, key = key, kind = held.kind, parts = {}, is_counted = false, frame = nil, inside = nil, over = nil, over_part = nil } --: is(out, Whole)
		for i, one in ipairs(held.cuts) do
			local inner = one.inner
			if inner then
				local path = inner.cuts[1] and inner.cuts[1].path or ""
				local part = part_of(one.from, one.to, one.path, core_of(""), 1)
				part.inner = built(text, inner, key .. (path:match("/[^/]*$") or ""), known, new)
				out.parts[i] = part
			else
				local source = text:sub(one.from + 1, one.to)
				local core = known[source] or new[source] or core_of(source)
				new[source] = core
				out.parts[i] = part_of(one.from, one.to, one.path, core, one.count)
			end
		end
		return linked(out)
	end
	-- The same with another text in the part that the change is in, or nil if that may change what others are. is_broken: the whole can't be cut any more, so it's only right if something in the part is wrong now; then what is behind it is read as before.
	local function changed(was, text, before, is_broken)
		--: is(was, Made); is(text, String); is(before, language.Before); is(is_broken, Boolean)
		--: returns(Optional(Whole))
		local from, to, by = before.from, before.to, before.by
		local part = was.part_at(from)
		local new = text:sub(part.from + 1, part.to + by)
		if from < part.from or to >= part.to or from == part.from and part.from > 0 or #new > MOST then return nil end
		local core, form, count, names = core_of(new), o.form(new, part.path)
		if is_broken then
			if not o.is_alone(new) or #doc_of(core).mistakes(nil) == 0 or not language.find_document_entry_by_key(doc_of(core), part.path) then return nil end
			count = nil
		else
			local form_was, _, names_were = o.form(part.core.text, part.path)
			if not form or form ~= form_was then return nil end
			local there = {} --: is(there, Set(String))
			for _, name in ipairs(names_were or {}) do there[name] = true end
			for _, name in ipairs(names or {}) do if not there[name] and was.text:find(name, 1, true) then return nil end end
		end
		local function copied(all)
			--: is(all, Whole)
			--: returns(Whole)
			local out = { where = {}, key = all.key, kind = all.kind, parts = {}, is_counted = false, frame = nil, inside = nil, over = nil, over_part = nil } --: is(out, Whole)
			for i, one in ipairs(all.parts) do
				local inner, own = one.inner, nil --: is(own, Optional(Part))
				local off = one.from > part.from and by or 0
				if one == part then own = part_of(one.from, one.to + by, one.path, core, count)
				else
					own = part_of(one.from + off, one.to + (one.to > to and by or 0), one.path, one.core, one.is_known and one.entries or nil)
					own.items = one.items
				end
				if inner then own.inner = copied(inner) end
				out.parts[i] = own
			end
			return linked(out)
		end
		return copied(was.top)
	end
	local function read(content, before, pause)
		--: is(content, pieces.PieceTree); is(before, Optional(language.Before)); is(pause, language.Pause)
		--: returns(Doc)
		if content.byte_count < LEAST then return whole.read(content, before, pause) end
		local text = pieces.get_text(content)
		local was = before and made_of(before.doc)
		local top = was and before and changed(was, text, before, false) or nil
		local cores = was and was.cores or {} --: is(cores, Map(String, Core))
		if not top then
			local held = o.cut(text, pause)
			if held then
				local new = {} --: is(new, Map(String, Core))
				top = built(text, held, held.kind == "file" and "" or "/0", cores, new)
				cores = new
			elseif was and before then top = changed(was, text, before, true) end
			if not top then return whole.read(content, before, pause) end
		end
		return document(content, text, top, cores)
	end

	-- What is asked of the whole with an entry, of the part that has it.
	local function near(doc, entry)
		--: is(doc, Doc); is(entry, Entry)
		--: returns(Optional(Doc), Entry)
		local made = made_of(doc)
		if not made then return doc, entry end
		local part, all = made.alone(entry)
		if part and all then return made.inner_doc(part), made.to_part(part, all, entry) end
		return nil, entry
	end
	local out = { read = read, source_of = whole.source_of, typed_of = function(doc, entry)
		--: is(doc, Doc); is(entry, Entry)
		local own, one = near(doc, entry)
		return whole.typed_of(own or doc, one)
	end, glimpse = function(doc, entry)
		--: is(doc, Doc); is(entry, Entry)
		local own, one = near(doc, entry)
		if own then return whole.glimpse(own, one) end
		-- What is seen of it is in its first part.
		local inside, seen = doc.get_container_content(entry.value_from, entry.key), {} --: is(seen, List(String))
		local long = 0
		for i = 1, inside.count do
			local each = inside.entry(i)
			if not each or long > 200 then break end
			local said = (each.name and each.name .. ": " or "") .. (holds_others(each) and (each.node_type == "list" and "[" or "{") or "")
			local inner, inner_one = near(doc, each)
			said = said .. (inner and whole.glimpse(inner, inner_one) or "") .. (holds_others(each) and (each.node_type == "list" and "]" or "}") or "")
			seen[#seen + 1], long = said, long + #said
		end
		return table.concat(seen, ", ")
	end, copied = function(doc, entries)
		--: is(doc, Doc); is(entries, List(Entry))
		local home, all = nil, {} --: is(home, Optional(Doc)); is(all, List(Entry))
		for i, one in ipairs(entries) do
			local own, inner = near(doc, one)
			if not own or home and home ~= own then return whole.copied(whole.read(doc.content, nil, nil), entries) end
			home, all[i] = own, inner
		end
		return home and whole.copied(home, all) or ""
	end, pieces = whole.pieces } --: is(out, language.Language)
	asked[read] = o
	return out
end

function M.can_split_text(spoken, text)
	--: is(spoken, language.Language); is(text, String)
	--: returns(Boolean)
	local o = asked[spoken.read]
	return o ~= nil and o.cut(text, nil) ~= nil
end

return M
