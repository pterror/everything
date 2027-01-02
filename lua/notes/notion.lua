-- The pages of one data source of Notion (https://developers.notion.com, data/net/notion.json), as notes: Notion has no smaller whole of which a list can be had. It's on Notion's servers, so without a network everything is "not now".
--
--   notion.open({ markdown_parser, markdown_serializer, tools, clock, name, connection, data_source_id, poll_ms, unfinished }, told): tells the notebook.Notebook
--     connection: with notion.sign(secret) as net.routes' sign, and notion.HEADERS. unfinished: as in notes.notebook_implementation
--
-- A page has exactly the properties that the data source has columns for, by their names; a column "Tags" with several values is "tag". Texts, numbers, boxes, dates, choices and addresses can be read and changed. What people, files,
-- relations, formulas and the like say isn't told, and stays. The text is what Notion gives as Markdown (its "v2"); tags of its own in it, such as <callout>, stay as they stand there.
-- A change of the text replaces the text that was read, which Notion itself looks for: if somebody changed something in it meanwhile, nothing happens, and what they added before or after it stays. Of the properties only those are sent that change, but nothing keeps somebody else from changing the same one between looking and writing.
-- Links lead to pages. Notion's Markdown doesn't say which heading is which, so a link to one is told as lost, and can't be made. Not built: files, comments, more than one data source.
-- Nothing of this was tried with Notion itself, only with a stand-in made from its description.
local markdown_interfaces = require("documents.markdown_interfaces")
local by_id = require("notes.id_linked_notes")
local dates = require("documents.timestamps")
local day_names = require("notes.day_names")
local days = require("times.days")
local documents = require("documents.document")
local header = require("notes.header")
local http = require("net.http")
local json = require("web.json")
local keepings = require("notes.notebook_backend")
local kept = require("notes.notebook_implementation")
local markdown = require("documents.markdown")
local notebooks = require("notes.notebook")
local noted = require("notes.markdown")
local outcomes = require("services.results_from_responses")
local property = require("search.property")
local results = require("results")
local schema = require("net.json_schema")
local service = require("services.notion")
local services = require("net.service")
local rfc3339 = require("services.rfc3339")

local M = {}

--: local Running = results.Operation
--: local Json = json.Json
--: local Write = keepings.Write
-- markdown_parser, markdown_serializer: For the syntax M.NOTION_MARKDOWN_SYNTAX.
--: Options = { markdown_parser = markdown_interfaces.MarkdownParser, markdown_serializer = markdown_interfaces.MarkdownSerializer, tools = results.EventLoop, clock = day_names.Clock, name = String, connection = services.Connection, data_source_id = String, poll_ms = Number, unfinished = Optional(kept.Unfinished) }
--: extends(Options, markdown_interfaces.MarkdownParserAndSerializer)
-- By name: what kind of column it is.
--: Columns = Map(String, String)

M.HEADERS = { { "Notion-Version", "2026-12-01" } } --: is(M.HEADERS, List(http.HeaderField))

local MOST = 100
-- Notion rounds the time of a change to the minute.
local ROUNDED_SECONDS = 120
-- It takes about three requests in a second, and says when it takes the next.
local TRIES = 6
-- The most bytes in one piece of a text; Notion counts 2000 characters.
local PIECE = 1900
local CHANGED, GONE = keepings.NOTE_CHANGED_SINCE_LOADED_MESSAGE, keepings.NOTE_NO_LONGER_EXISTS_MESSAGE
-- What a page says that Notion told only a part of.
local PARTIAL = "only a part"
local TAG = property.names.tag
local KINDS = { rich_text = "text", select = "text", status = "text", multi_select = "text", url = "text", email = "text", phone_number = "text", number = "number", checkbox = "yes or no", date = "text or time" } --: is(KINDS, Map(String, String))

function M.sign(secret)
	--: is(secret, String)
	--: returns(Function({ http.ClientRequest, List(List(String)) }, { Optional(http.ClientRequest), Optional(String) }))
	return function(request)
		local headers = {}
		--: is(headers, List(http.HeaderField))
		for i, one in ipairs(request.headers) do headers[i] = one end
		headers[#headers + 1] = { "Authorization", "Bearer " .. secret }
		return { method = request.method, target = request.target, headers = headers, body = request.body, idle_timeout_ms = request.idle_timeout_ms }, nil
	end
end

local function object(fields)
	--: is(fields, schema.Fields)
	--: returns(Json)
	return { discriminator = "object", fields = fields }
end
local NOTHING = { discriminator = "null" } --: is(NOTHING, Json)

local function is_day(text)
	--: is(text, String)
	--: returns(Boolean)
	local year, month, day = text:match("^(%d%d%d%d)-(%d%d)-(%d%d)$")
	return year ~= nil and days.is_valid_day({ year = tonumber(year) or 0, month = tonumber(month or "") or 0, day = tonumber(day or "") or 0 })
end
local function called(column)
	--: is(column, String)
	--: returns(String)
	local small = column:lower()
	return (small == "tags" or small == "tag") and TAG or column
end

local field = schema.get_field_from_json_object
local function plain(value)
	--: is(value, Optional(Json))
	--: returns(String)
	local out = {}
	--: is(out, List(String))
	for i, one in ipairs(schema.items_from_json(value) or {}) do out[i] = schema.text_from_json(field(one, "plain_text")) or "" end
	return table.concat(out)
end

-- What one value of a page says, or nothing.
local function said_by(column, value)
	--: is(column, String); is(value, Json)
	--: returns(List(property.Property))
	local all, name = {}, called(column)
	--: is(all, List(property.Property))
	local kind = schema.text_from_json(field(value, "type")) or ""
	local own, text = field(value, kind), nil
	--: is(text, Optional(String))
	if kind == "rich_text" then text = plain(own)
	elseif kind == "select" or kind == "status" then text = schema.text_from_json(field(own, "name"))
	elseif kind == "url" or kind == "email" or kind == "phone_number" then text = schema.text_from_json(own)
	elseif kind == "multi_select" then
		for _, one in ipairs(schema.items_from_json(own) or {}) do all[#all + 1] = { discriminator = "text", name = name, text = schema.text_from_json(field(one, "name")) or "" } end
	elseif kind == "number" then
		local number = schema.number_from_json(own)
		if number then all[1] = { discriminator = "number", name = name, number = number } end
	elseif kind == "checkbox" then all[1] = { discriminator = "yes or no", name = name, is_true = own == true }
	elseif kind == "date" then
		local start = schema.text_from_json(field(own, "start"))
		-- One with an end is a span, which no property is.
		if start and not schema.text_from_json(field(own, "end")) then
			local seconds = rfc3339.unix_seconds_from_timestamp(start)
			if seconds then all[1] = { discriminator = "time", name = name, unix_seconds = seconds } else text = start end
		end
	end
	if text and text ~= "" then all[1] = { discriminator = "text", name = name, text = text } end
	return all
end

local function title_of(page)
	--: is(page, service.Page)
	--: returns(String)
	for _, value in pairs(page.properties) do
		if field(value, "type") == "title" then return (plain(field(value, "title")):gsub("%s*[\r\n]+%s*", " ")) end
	end
	return ""
end
local function content_of(page, text, is_partial)
	--: is(page, service.Page); is(text, String); is(is_partial, Boolean)
	--: returns(String)
	local all = { property.create_title_property(title_of(page)) }
	--: is(all, List(property.Property))
	for column, value in pairs(page.properties) do for _, one in ipairs(said_by(column, value)) do all[#all + 1] = one end end
	if is_partial then all[#all + 1] = { discriminator = "yes or no", name = PARTIAL, is_true = true } end
	return header.serialize_note(all, text)
end

-- As Notion wants a text: in pieces that aren't too long, and not in the middle of a letter.
local function rich(text)
	--: is(text, String)
	--: returns(Json)
	local items = {}
	--: is(items, List(Json))
	while text ~= "" do
		local stop = math.min(PIECE, #text)
		while stop < #text and (text:byte(stop + 1) or 0) >= 128 and (text:byte(stop + 1) or 0) < 192 do stop = stop - 1 end
		items[#items + 1] = object({ type = "text", text = object({ content = text:sub(1, stop) }) })
		text = text:sub(stop + 1)
	end
	return { discriminator = "list", items = items }
end
-- What a column has to be sent for these; none: it's emptied.
local function value_for(kind, all)
	--: is(kind, String); is(all, List(property.Property))
	--: returns(Json)
	local first, value = all[1], NOTHING
	--: is(value, Json)
	if kind == "multi_select" then
		local items = {}
		--: is(items, List(Json))
		for _, one in ipairs(all) do if one.discriminator == "text" then items[#items + 1] = object({ name = one.text }) else return object({ [kind] = NOTHING }) end end
		value = { discriminator = "list", items = items }
	elseif kind == "rich_text" then value = rich(first and first.discriminator == "text" and first.text or "")
	elseif kind == "checkbox" then value = first ~= nil and first.discriminator == "yes or no" and first.is_true
	elseif not first then value = NOTHING
	elseif first.discriminator == "number" then value = first.number
	elseif first.discriminator == "time" then value = object({ start = dates.serialize(first.unix_seconds) })
	elseif first.discriminator == "yes or no" then value = first.is_true
	elseif kind == "select" or kind == "status" then value = object({ name = first.text })
	elseif kind == "date" then value = object({ start = first.text })
	else value = first.text end
	return object({ [kind] = value })
end

local function key_in(address)
	--: is(address, String)
	--: returns(Optional(String))
	if not address:find("^https://[%w%-.]*notion%.%a+/") and not address:find("^/%x+$") then return nil end
	local digits = (address:gsub("%?.*$", "")):match("(%x+)$") or address:gsub("%-", ""):match("(%x+)$")
	return digits and #digits >= 32 and digits:sub(-32):lower() or nil
end
local function key_of(id)
	--: is(id, String)
	--: returns(String)
	return (id:gsub("%-", ""):lower())
end

-- <mention url="…">Name</mention>, and what else leads somewhere in one line.
local LEADS = { mention = true, page = true, database = true, folder = true } --: is(LEADS, Set(String))
local tag = { trigger_characters = "<", parse = function(text, at, run)
	local name, more = text:match("^<(%l+)( [^<>]*)>", at)
	local after = at + (name and more and #name + #more + 2 or 0)
	local address = more and (" " .. more):match(' url="([^"]*)"')
	if not name or not LEADS[name] or not more or not address or not run.can_link then return nil end
	local function make(from_byte, to_byte) return { discriminator = "link", start_byte = from_byte, end_byte = to_byte, destination = address, title = nil } end
	--: is(make, markdown.MarkFactory)
	if more:find("/%s*$") then
		run.add_inline_mark(make, at, at, after, after)
		run.add_inline_text(address, at, after, false, "tag")
		return after
	end
	local called_so, closing = text:match("^([^<]*)(</%l+>)", after)
	if not called_so or not closing then return nil end
	local ends = after + #called_so
	run.add_inline_mark(make, at, after, ends, ends + #closing)
	return ends + #closing
end } --: is(tag, markdown.InlineRule)
local usual_paragraph = markdown.block_rules.paragraph
-- A page inside of this one stands alone in a line, and isn't HTML that nobody reads.
local page_inside = { parse = function(lines, number, inside)
	local line = lines[number]
	local name = line and line.text:match("^<(%l+) [^<>]*url=")
	if not name or not LEADS[name] or not usual_paragraph then return nil end
	return usual_paragraph.parse(lines, number, inside)
end, ends_paragraph = function() return false end } --: is(page_inside, markdown.BlockRule)

local OWN = { serialize_mark = noted.delimiters_from_mark, escape_syntax_characters = function(text)
	return (text:gsub("%[%^", "\\[^"))
end } --: is(OWN, markdown.MarkdownSerializerExtension)
M.NOTION_MARKDOWN_SYNTAX = noted.create_syntax_rules({ page_inside }, { tag }, OWN, true)

function M.open(options, told)
	--: is(options, Options); is(told, results.ResultCallback(notebooks.Notebook))
	--: returns(results.Operation)
	local tools, connection = options.tools, options.connection

	-- start(done): asks once. What isn't possible now is tried again some times, as nothing was done then.
	local function ask(steps, is_change, fail, start, next_)
		--: is(steps, results.OperationSequence); is(is_change, Boolean); is(fail, Function({ results.ErrorResult }, {})); is(start, Function({ Function({ Optional(T), services.CallOutcome }, {}) }, { Running })); is(next_, Function({ T }, {}))
		--: returns()
		local count = 0
		local function try()
			--: returns()
			if steps.is_canceled() then return fail({ discriminator = "stopped" }) end
			count = count + 1
			steps.set_current_operation(start(function(answer, outcome)
				if answer ~= nil then return next_(answer) end
				local after_ms = outcome.discriminator == "not now" and outcome.retry_after_ms or nil
				if after_ms and count < TRIES then return tools.schedule(try, tools.now_ms() + math.max(after_ms, 1)) end
				fail(outcomes.error_result_from_outcome(outcome, is_change))
			end))
		end
		try()
	end

	-- As it is now: nil if there is none. text: what Notion gave of it
	local function look_at(steps, key, fail, next_)
		--: is(steps, results.OperationSequence); is(key, String); is(fail, Function({ results.ErrorResult }, {})); is(next_, Function({ Optional(service.Page), String, String }, {}))
		--: returns()
		steps.set_current_operation(service.get_page(connection, { page_id = key }, function(first, outcome)
			if not first and outcome.discriminator == "refused" then return next_(nil, "", "") end
			local function go_on(page)
				--: is(page, service.Page)
				--: returns()
				ask(steps, false, fail, function(done) return service.get_markdown(connection, { page_id = key, markdown_version = "v2" }, done) end, function(got) next_(page, content_of(page, got.markdown, got.truncated), got.markdown) end)
			end
			if first then return go_on(first) end
			if outcome.discriminator ~= "not now" then return fail(outcomes.error_result_from_outcome(outcome, false)) end
			ask(steps, false, fail, function(done) return service.get_page(connection, { page_id = key }, done) end, go_on)
		end))
	end

	local function list(heard)
		--: is(heard, results.ResultCallback(List(keepings.Listed)))
		--: returns(Running)
		local steps, all = results.create_operation_sequence(), {}
		--: is(all, List(keepings.Listed))
		local function go_on(cursor)
			--: is(cursor, Optional(String))
			--: returns()
			ask(steps, false, heard, function(done) return service.list_pages(connection, { data_source_id = options.data_source_id, body = { page_size = MOST, start_cursor = cursor, result_type = "page" } }, done) end, function(answer)
				for _, page in ipairs(answer.results) do
					if page.in_trash then continue end
					local key, edited = key_of(page.id), page.last_edited_time or ""
					local changed_at = rfc3339.unix_seconds_from_timestamp(edited)
					local version = changed_at and options.clock.now_unix_seconds() - changed_at > ROUNDED_SECONDS and edited .. content_of(page, "", false) or ""
					all[#all + 1] = { key = key, is_note = true, version = version, name = nil, read = function(told_)
						local own = results.create_operation_sequence()
						look_at(own, key, told_, function(found, content) if found and not found.in_trash then told_(results.success(content)) else told_(results.failed(GONE)) end end)
						return own.operation
					end }
				end
				if answer.has_more and answer.next_cursor then go_on(answer.next_cursor) else heard(results.success(all)) end
			end)
		end
		go_on(nil)
		return steps.operation
	end

	local steps = results.create_operation_sequence()
	ask(steps, false, told, function(done) return service.get_data_source(connection, { data_source_id = options.data_source_id }, done) end, function(source)
		local columns, title_column = {}, ""
		--: is(columns, Columns)
		-- How the column is called that has a property with this name.
		local column_of = {}
		--: is(column_of, Map(String, String))
		for name, column in pairs(source.properties) do
			columns[name] = column.type
			if column.type == "title" then title_column = name elseif KINDS[column.type] then column_of[called(name)] = name end
		end
		-- What has to be sent so that a page that says `was` says `said`.
		local function changes(was, said)
			--: is(was, List(property.Property)); is(said, List(property.Property))
			--: returns(Map(String, Json))
			local out, of, had = {}, {}, {}
			--: is(out, Map(String, Json)); is(of, Map(String, List(property.Property))); is(had, Map(String, List(property.Property)))
			local function sort(all, into)
				--: is(all, List(property.Property)); is(into, Map(String, List(property.Property)))
				--: returns()
				for _, one in ipairs(all) do
					local own = into[one.name] or {}
					own[#own + 1] = one
					into[one.name] = own
				end
			end
			sort(was, had)
			sort(said, of)
			for name, column in pairs(column_of) do
				local before, now = had[name] or {}, of[name] or {}
				if header.serialize_note(before, "") ~= header.serialize_note(now, "") then out[column] = value_for(columns[column] or "", now) end
			end
			if header.title(was) ~= header.title(said) then out[title_column] = object({ title = rich(header.title(said)) }) end
			return out
		end

		local function write(change, heard)
			--: is(change, Write); is(heard, results.ResultCallback(keepings.Wrote))
			--: returns(Running)
			local own, before, after = results.create_operation_sequence(), change.before, change.after
			-- Told with what Notion made of it.
			local function finish(key)
				--: is(key, String)
				--: returns()
				look_at(own, key, function(trouble) heard({ discriminator = "unclear", error_message = "it was written, but then an error occurred: " .. results.error_message_from_result(trouble) }) end, function(_, content) 					local wrote = { key = key, content = content } --: is(wrote, keepings.Wrote)
					heard(results.success(wrote))
				end)
			end
			local said, body_from = header.read(after or "")
			local text = (after or ""):sub(body_from + 1)
			local none = {}
			--: is(none, List(property.Property))
			local key = change.key
			if not key then
				ask(own, true, heard, function(done) return service.add_page(connection, { body = { parent = { type = "data_source_id", data_source_id = options.data_source_id }, properties = changes(none, said), markdown = text, markdown_version = "v2" } }, done) end, function(page) finish(key_of(page.id)) end)
				return own.operation
			end
			look_at(own, key, heard, function(page, content, text_there)
				if not page then return heard(results.failed(GONE)) end
				if before and page.in_trash then return heard(results.failed(GONE)) end
				if before and before ~= content then return heard(results.failed(CHANGED)) end
				if not before and not page.in_trash then return heard(results.failed("it already exists")) end
				if not after then return ask(own, true, heard, function(done) return service.change_page(connection, { page_id = key, body = { in_trash = true } }, done) end, function() heard(results.success(keepings.create_write_result(""))) end) end
				local was = header.read(content)
				for _, one in ipairs(was) do if one.name == PARTIAL then return heard(results.failed("Notion only returned a part of this page, so it can't be changed here")) end end
				local function unclear(trouble)
					--: is(trouble, results.ErrorResult)
					--: returns()
					heard({ discriminator = "unclear", error_message = "a part of it was written, but then an error occurred: " .. results.error_message_from_result(trouble) })
				end
				local function put_properties(fail)
					--: is(fail, Function({ results.ErrorResult }, {}))
					--: returns()
					local wanted = changes(was, said)
					if next(wanted) == nil then return finish(key) end
					ask(own, true, fail, function(done) return service.change_page(connection, { page_id = key, body = { properties = wanted } }, done) end, function() finish(key) end)
				end
				local function put_text(fail)
					--: is(fail, Function({ results.ErrorResult }, {}))
					--: returns()
					if text == text_there then return put_properties(fail) end
					ask(own, true, fail, function(done)
						-- Where there is nothing yet, there is nothing to look for. If somebody writes there first, both are in it.
						if text_there == "" then return service.change_markdown(connection, { page_id = key, body = { type = "insert_content", markdown_version = "v2", insert_content = { content = text, position = { type = "end" } } } }, done) end
						return service.change_markdown(connection, { page_id = key, body = { type = "update_content", markdown_version = "v2", update_content = { content_updates = { { old_str = text_there, new_str = text } } } } }, done)
					end, function() put_properties(unclear) end)
				end
				if page.in_trash then ask(own, true, heard, function(done) return service.change_page(connection, { page_id = key, body = { in_trash = false } }, done) end, function() put_text(unclear) end) else put_text(heard) end
			end)
			return own.operation
		end

		local only_one = { [PARTIAL] = true }
		--: is(only_one, Set(String))
		for name, column in pairs(column_of) do if columns[column] ~= "multi_select" then only_one[name] = true end end
		local keeping = { list = list, write = write, write_all = nil, add_file = nil, is_heard_late = true, follow = function(tell)
			--: is(tell, Function({ Optional(String) }, {}))
			local is_over = false
			local function look()
				--: returns()
				if is_over then return end
				tell()
				tools.schedule(look, tools.now_ms() + options.poll_ms)
			end
			tools.schedule(look, tools.now_ms() + options.poll_ms)
			return { cancel = function() is_over = true end }
		end } --: is(keeping, keepings.Keeping)
		local scheme = { written = function(key) return "https://www.notion.so/" .. key end, read = key_in, nothing = nil, title_in = nil } --: is(scheme, by_id.Scheme)
		told(results.success(kept({ tools = tools, name = options.name, keeping = keeping, unfinished = options.unfinished, notation = by_id.notation({ markdown_parser = options.markdown_parser, markdown_serializer = options.markdown_serializer, clock = options.clock, scheme = scheme, take_tag = nil, headings = nil, has_parts = false, can_have = function(one)
			local column = column_of[one.name]
			local kind = column and KINDS[columns[column] or ""]
			if not column or not kind then return "these pages don't have the column " .. one.name end
			if kind == "text or time" then
				if one.discriminator == "time" then return nil end
				if one.discriminator ~= "text" or not is_day(one.text) then return one.name .. " is a day there, such as \"2026-12-26\", or a time" end
				return nil
			end
			if one.discriminator ~= kind then return ("%s is a %s there"):format(one.name, kind) end
			if one.discriminator == "text" and one.text == "" then return one.name .. " can't be empty there" end
			if one.discriminator == "text" and (columns[column] == "select" or columns[column] == "multi_select" or columns[column] == "status") and one.text:find(",", 1, true) then return "a choice in Notion can't have a comma" end
			return nil
		end, only_one = only_one, always = {}, shows_notes = false, has_days = false, to_dos = false }) })))
	end)
	return steps.operation
end

return M
