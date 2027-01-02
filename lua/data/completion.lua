-- Help while somebody writes a file with data as text: what is wrong in it, which names and values can be there, and what they are for.
--
--   helping.new({ tools, description }) -> a LanguageAssistant for the files that data.languages knows. description(name, doc): what is known of what can be in that file (data.description), which is read as doc (data.language), or nil; asked anew each time, as a schema can come later
--
-- It works in slices of SLICE_MS. All names and choices that begin with what is typed are told, however many there are.
local descriptions = require("data.description")
local helpers = require("writing.language_assistant")
local language = require("data.language")
local languages = require("data.languages")
local parts = require("data.edit_parts")
local pieces = require("text.piece_tree")
local results = require("results")
local rules = require("data.rules")
local types = require("net.service_types")

local M = {}

--: Options = { event_loop = results.EventLoop, description = Function({ String, language.Doc }, { Optional(descriptions.Description) }) }
--: is_data_type(Options)
--: local Doc = language.Doc
--: local Entry = language.Entry
--: local Type = types.DataType
--: local Pause = Function({}, {})
-- What is known of a place: the entry there, what it's in and what that may have, and what it may be itself.
--: Known = { entry = Entry, inside = language.ContainerContent, within = Optional(Type), type = Optional(Type), about = Optional(String) }

local SLICE_MS = 4
-- More choices than this aren't offered as fixes.
local MOST_FIXES = 12
local OLD = "this text was changed or closed since"

-- What stands between a name and its value; "=" in all others.
local BETWEEN = { json = ": ", jsonl = ": ", jsonc = ": ", yaml = ": ", toml = " = " } --: is(BETWEEN, Map(String, String))
local function name_source(id, name)
	--: is(id, String); is(name, String)
	--: returns(String)
	if id == "yaml" and name:find("^[%a_$][%w_$./-]*$") or id == "toml" and name:find("^[%w_-]+$") or not BETWEEN[id] then return name end
	return parts.quoted(name)
end

-- Where two texts begin and end to differ: from, to in the first, and the text that the second has there.
local function difference(a, b)
	--: is(a, String); is(b, String)
	--: returns(helpers.TextEdit)
	local most = math.min(#a, #b)
	local function same(at, count)
		--: is(at, Function({ Number }, { Boolean })); is(count, Number)
		--: returns(Number)
		local low, high = 0, count
		while low < high do
			local middle = math.floor((low + high + 1) / 2)
			if at(middle) then low = middle else high = middle - 1 end
		end
		return low
	end
	local from = same(function(n) return a:sub(1, n) == b:sub(1, n) end, most)
	local behind = same(function(n) return a:sub(#a - n + 1) == b:sub(#b - n + 1) end, most - from)
	return { start_byte = from, end_byte = #a - behind, new_text = b:sub(from + 1, #b - behind) }
end

function M.new(o)
	--: is(o, Options)
	--: returns(helpers.LanguageAssistant)
	local tools, is_closed = o.event_loop, false
	-- Does it in slices, and tells what comes out.
	local function sliced(work, told)
		--: is(work, Function({ Pause }, { results.Result(T) })); is(told, results.ResultCallback(T))
		--: returns(results.Operation)
		local is_stopped, ends_ms, result = false, 0, nil --: is(result, Optional(results.Result(T)))
		local go_on = create_step_function(function(pause)
			result = work(function() if tools.now_ms() >= ends_ms then pause() end end)
		end)
		local function go()
			--: returns()
			if is_stopped then return told({ discriminator = "stopped" }) end
			ends_ms = tools.now_ms() + SLICE_MS
			if not go_on() then return tools.schedule(go, tools.now_ms()) end
			told(result or { discriminator = "failed", error_message = "no result" })
		end
		tools.schedule(go, tools.now_ms())
		return { cancel = function() is_stopped = true end, subscribe_to_progress = nil }
	end

	local function text_of(name, format, content, doc)
		--: is(name, String); is(format, languages.Format); is(content, String); is(doc, Doc)
		--: returns(helpers.OpenText)
		local spoken, is_old = format.language, false
		local function rules_now()
			--: returns(rules.Rules)
			return rules.new(spoken, o.description(name, doc))
		end
		-- The way to the entry that `is_it` holds for, among those around a byte.
		local function known_at(now, at, own_rules, is_it)
			--: is(now, Doc); is(at, Number); is(own_rules, rules.Rules); is(is_it, Function({ Entry }, { Boolean }))
			--: returns(Optional(Known))
			local inside, type_ = now.get_container_content(language.WHOLE, ""), own_rules.top()
			for _, one in ipairs(now.around(at)) do
				local within = own_rules.within(now, inside, type_)
				local own_type, about = own_rules.child(inside, within, one.name)
				if is_it(one) then return { entry = one, inside = inside, within = within, type = own_type, about = about } end
				if not language.holds_others(one) then return nil end
				inside, type_ = now.get_container_content(one.value_from, one.key), own_type
			end
			return nil
		end
		-- At most to the end of the line, and at least one byte where there is one.
		local function place(from, to)
			--: is(from, Number); is(to, Number)
			--: returns(Number, Number)
			local ends = doc.get_text_range(from, math.min(to, from + 400)):find("[\r\n]")
			if ends and ends > 1 then to = from + ends - 1 end
			if to > from then return from, to end
			return from, math.min(from + 1, #content)
		end
		local function problem_of(one)
			--: is(one, rules.Found)
			--: returns(helpers.TextProblem)
			local entry, type_ = one.entry, one.type
			local from, to = one.at, one.at
			if not entry then
				for _, each in ipairs(doc.around(one.at)) do if each.value_from == one.at then entry = each end end
			end
			if entry then
				local is_name = entry.name ~= nil and entry.name_to > entry.name_from and entry.node_type ~= "mistake" and (language.holds_others(entry) or not type_)
				if is_name then from, to = entry.name_from, entry.name_to
				elseif not language.holds_others(entry) then from, to = entry.value_from, entry.value_to end
			end
			from, to = place(from, to)
			local choices, fixes = type_ and descriptions.choices(type_) or nil, {} --: is(fixes, List(helpers.ProblemFix))
			if choices and type_ and entry and #choices <= MOST_FIXES then
				for _, choice in ipairs(choices) do
					local source = spoken.source_of(choice, descriptions.node_type_from_data_type(type_))
					if source then fixes[#fixes + 1] = { title = "Change to " .. choice, file_edits = { { relative_path = name, start_byte = entry.value_from, end_byte = entry.value_to, new_text = source } } } end
				end
			end
			return { start_byte = from, end_byte = to, diagnostic_severity = one.entry and "doubt" or "mistake", message = one.why, list_fixes = function(told) return results.deliver_later(tools, told, results.success(fixes)) end }
		end

		-- Which bytes a name or value takes the place of that is chosen at this byte: the one there, or as much of a word as there is.
		local function replaced(at)
			--: is(at, Number)
			--: returns(Number, Number)
			for _, one in ipairs(doc.around(at)) do
				if one.name and one.name_from <= at and at <= one.name_to and one.name_to > one.name_from and one.node_type ~= "mistake" then return one.name_from, one.name_to end
				if not language.holds_others(one) and one.node_type ~= "mistake" and one.node_type ~= "comment" and one.value_from <= at and at <= one.value_to then return one.value_from, one.value_to end
			end
			local begins, ends = math.max(0, at - 400), math.min(#content, at + 400)
			local before, after = doc.get_text_range(begins, at), doc.get_text_range(at, ends)
			local word = before:match("[\"']?[%w_$@./-]*$") or ""
			-- In a list, or before a value, what is there isn't a word yet.
			if word == "-" then word = "" end
			local rest = after:match("^[%w_$@./-]*") or ""
			local quote = word:match("^[\"']")
			if quote and after:sub(#rest + 1, #rest + 1) == quote then rest = rest .. quote end
			return at - #word, at + #rest
		end
		local function completions(at, pause)
			--: is(at, Number); is(pause, Pause)
			--: returns(List(helpers.Completion))
			local own_rules, out = rules_now(), {} --: is(out, List(helpers.Completion))
			if not own_rules.top() then return out end
			local from, to = replaced(at)
			local typed = content:sub(from + 1, at):gsub("^[\"']", ""):lower()
			-- Something that isn't in the text is put there, and read: so it's known what can be there also while something is missing.
			local mark = "x0"
			while content:find(mark, 1, true) do mark = mark .. "0" end
			local between = BETWEEN[format.id] or "="
			local value_of = spoken.source_of(mark, "text") or mark
			local function add(label, source, about)
				--: is(label, String); is(source, String); is(about, Optional(String))
				--: returns()
				if label:sub(1, #typed):lower() ~= typed then return end
				out[#out + 1] = { label = label, explanation = about, file_edits = { { relative_path = name, start_byte = from, end_byte = to, new_text = source } } }
			end
			local function look(source, wants_name, behind)
				--: is(source, String); is(wants_name, Boolean); is(behind, String)
				--: returns(Boolean)
				local new = pieces.replace_text_range(doc.content, from, to, source)
				local now = spoken.read(new, { doc = doc, from = from, to = to, by = #source - (to - from) }, pause)
				local known = known_at(now, from, own_rules, function(one)
					-- Files with a name in each line can have one without a value, too; whoever chooses it wants to go on with that.
					local is_whole = BETWEEN[format.id] ~= nil or behind ~= "" or doc.get_text_range(to, math.min(#content, to + 80)):find("^[\"' \t]*[%]:=]") ~= nil
					if one.node_type == "mistake" or one.name == mark and not is_whole then return false end
					return one.name == mark or not wants_name and one.node_type == "text" and (spoken.typed_of(now, one)) == mark
				end)
				if not known then return false end
				if known.entry.name ~= mark then
					local type_ = known.type
					for _, choice in ipairs(descriptions.choices(type_) or {}) do
						local own = type_ and spoken.source_of(choice, descriptions.node_type_from_data_type(type_))
						if own then add(choice, own, nil) end
					end
					return true
				end
				local inside = known.inside
				for _, field in ipairs(descriptions.fields(known.within)) do
					pause()
					local key = inside.key .. "/" .. language.escape_name_for_document_entry_key(field.name)
					if not inside.item_of(key) then add(field.name, name_source(format.id, field.name) .. behind, field.description) end
				end
				return true
			end
			local name_there = name_source(format.id, mark)
			-- With a name in front of a value, that is all there is to it. What isn't one can be a value, or a name whose value doesn't follow yet.
			if not look(name_there, true, "") then
				look(value_of, false, "")
				look(name_there .. between .. value_of, true, between)
			end
			return out
		end
		local function explanation(at)
			--: is(at, Number)
			--: returns(String)
			local own_rules = rules_now()
			local known = known_at(doc, at, own_rules, function(one)
				return one.name ~= nil and one.name_from <= at and at < one.name_to or not language.holds_others(one) and one.node_type ~= "comment" and one.value_from <= at and at < one.value_to
			end)
			local out = {} --: is(out, List(String))
			if known then
				out[#out + 1] = known.about
				out[#out + 1] = known.entry.info_message
			end
			return table.concat(out, "\n\n")
		end

		local function refused(told)
			--: is(told, results.ResultCallback(T))
			--: returns(results.Operation)
			return results.deliver_later(tools, told, { discriminator = "failed", error_message = OLD })
		end
		local function edited(edits, new_content, told)
			--: is(edits, List(helpers.TextEdit)); is(new_content, Optional(String)); is(told, results.ResultCallback(helpers.OpenText))
			--: returns(results.Operation)
			is_old = true
			local first, last = edits[1], edits[#edits]
			return sliced(function(pause)
				if not first or not last then return results.success(text_of(name, format, content, doc)) end
				local new, by = doc.content, 0
				for i = #edits, 1, -1 do
					local one = edits[i]
					if one then new, by = pieces.replace_text_range(new, one.start_byte, one.end_byte, one.new_text), by + #one.new_text - (one.end_byte - one.start_byte) end
				end
				local read = spoken.read(new, { doc = doc, from = first.start_byte, to = last.end_byte, by = by }, pause)
				return results.success(text_of(name, format, new_content or pieces.get_text(new), read))
			end, told)
		end
		return { relative_path = name, content = content, list_problems = function(told)
			if is_old then return refused(told) end
			return sliced(function(pause)
				local out = {} --: is(out, List(helpers.TextProblem))
				for i, one in ipairs(rules_now().mistakes(doc, pause)) do
					out[i] = problem_of(one)
					pause()
				end
				table.sort(out, function(a, b) return a.start_byte < b.start_byte end)
				return results.success(out)
			end, told)
		end, replace_content = function(new, told)
			if is_old then return refused(told) end
			return edited(new == content and {} or { difference(content, new) }, new, told)
		end, apply_text_edits = function(edits, told)
			if is_old then return refused(told) end
			return edited(edits, nil, told)
		end, close = function(told)
			is_old = true
			return results.deliver_later(tools, told, results.success_without_value)
		end, complete = function(at, told)
			if is_old then return refused(told) end
			return sliced(function(pause) return results.success(completions(at, pause)) end, told)
		end, explain = function(at, told)
			if is_old then return refused(told) end
			return sliced(function(_) return results.success(explanation(at)) end, told)
		end, find_definitions = nil, find_references = nil, rename = nil }
	end
	return { open = function(new, told)
		local format = languages.find_format_by_file_name(new.relative_path:match("[^/]*$") or new.relative_path)
		if is_closed or not format then return results.deliver_later(tools, told, { discriminator = "failed", error_message = is_closed and "it's closed" or "unsupported file name" }) end
		return sliced(function(pause) return results.success(text_of(new.relative_path, format, new.content, format.language.read(pieces.from_text(new.content), nil, pause))) end, told)
	end, close = function(told)
		is_closed = true
		return results.deliver_later(tools, told, results.success_without_value)
	end }
end

return M
