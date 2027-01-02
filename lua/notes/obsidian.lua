-- Vaults of Obsidian (https://obsidian.md): files of Markdown that link to each other by their names. What it says about its format is at https://obsidian.md/help.
--
--   obsidian.open({ markdown_parser, markdown_serializer, tools, clock, name, folder, boards, unfinished }, told): tells the notebook.Notebook. clock: day_names.clock. What is removed goes to ".trash", as one can choose in Obsidian
--     boards: of boards.canvas. A canvas is a note, too, as it links to others: its cards that show a file, and links in its texts, go along when that is renamed
-- What it's made of:
--   obsidian.notation({ markdown_parser, markdown_serializer, clock, settings, boards }) -> a Notation. settings: what is in files of the vault, by path: those of obsidian.settings_needed(what is known of them)
--   obsidian.settings_needed(settings) -> the paths of others that count, such as the template of daily notes, or {}
--   obsidian.is_note(path), obsidian.is_canvas(path), obsidian.is_hidden(path)
--
-- Which note "[[Pears]]" is, if there are several: the one with that path, else the one in the same folder, else the one with the shortest path. Obsidian doesn't document that, and it wasn't tried, so this
-- can be wrong. A link that we write to a name that is there twice always has the whole path, and is clear.
-- Tasks: those of the community plugin Tasks, which is what most people have for dates: "📅 2026-12-26", "✅ 2026-12-26", "⏫". Without a date it's a usual box.
-- What Obsidian has and this doesn't know, and leaves: Dataview, Templater and what other plugins read, Bases, boxes with other signs than " " and "x".
local markdown_interfaces = require("documents.markdown_interfaces")
local readers = require("boards.reader")
local days = require("times.days")
local boxes = require("notes.checkbox_tasks")
local canvases = require("notes.canvases")
local day_names = require("notes.day_names")
local documents = require("documents.document")
local folders = require("folders.folder")
local front = require("notes.front_matter")
local json = require("web.json")
local keepings = require("notes.notebook_backend")
local in_folder = require("notes.note_folder")
local kept = require("notes.notebook_implementation")
--: local markdown = require("documents.markdown")
local notebooks = require("notes.notebook")
local noted = require("notes.markdown")
local paths = require("notes.paths")
local property = require("search.property")
local results = require("results")
local schema = require("net.json_schema")
local tasks = require("tasks.task")

local M = {}

--: local Head = keepings.Head
--: local Index = keepings.Index
--: local Placed = keepings.Placed
--: HeadingThere = { level = Number, text = String, block = documents.DocumentBlock }
--: Settings = Map(String, String)
-- markdown_parser, markdown_serializer: For the syntax M.OBSIDIAN_MARKDOWN_SYNTAX.
--: Options = { markdown_parser = markdown_interfaces.MarkdownParser, markdown_serializer = markdown_interfaces.MarkdownSerializer, clock = day_names.Clock, settings = Settings, boards = readers.BoardCodec }
--: extends(Options, markdown_interfaces.MarkdownParserAndSerializer); is_data_type(Options)

local APP, DAILY = ".obsidian/app.json", ".obsidian/daily-notes.json"
local RULES = { lists = { tag = true, alias = true, cssclasses = true }, written = { tag = "tags", alias = "aliases" } } --: is(RULES, front.Rules)
local folded = keepings.folded

function M.is_note(path)
	--: is(path, String)
	--: returns(Boolean)
	return path:lower():find("%.md$") ~= nil
end
function M.is_canvas(path)
	--: is(path, String)
	--: returns(Boolean)
	return path:lower():find("%.canvas$") ~= nil
end
function M.is_hidden(path)
	--: is(path, String)
	--: returns(Boolean)
	return ("/" .. path):find("/%.") ~= nil
end

local function fields_of(settings, path)
	--: is(settings, Settings); is(path, String)
	--: returns(schema.Fields)
	local value = json.parse(settings[path] or "")
	return value ~= nil and schema.fields_from_json(value) or {}
end
function M.settings_needed(settings)
	--: is(settings, Settings)
	--: returns(List(String))
	if not settings[APP] and not settings[DAILY] then return { APP, DAILY } end
	local template = schema.text_from_json(fields_of(settings, DAILY).template)
	if not template or template == "" then return {} end
	return { M.is_note(template) and template or template .. ".md" }
end

-- Letters, digits, "_", "-", "/" and all that isn't ASCII, but not only digits.
function M.take_tag(text, at)
	--: is(text, String); is(at, Number)
	local name = text:match("^[%w_%-/\128-\255]+", at)
	if not name then return nil, nil end
	-- Signs of General Punctuation and of CJK end one.
	local stop = name:find("\226[\128\129][\128-\191]") or name:find("\227\128[\128-\191]") or name:find("\239\188[\129-\143]")
	if stop then name = name:sub(1, stop - 1) end
	if not name:find("[^%d]") then return nil, nil end
	return name, at + #name
end
--: is(M.take_tag, boxes.Take)

local OWN = { serialize_mark = noted.delimiters_from_mark, escape_syntax_characters = function(text)
	local said = (" " .. text):gsub("([%s(])#(%S)", "%1\\#%2"):gsub("==", "\\=\\="):gsub("%%%%", "\\%%\\%%"):gsub("%^([%w%-]+)$", "\\^%1"):gsub("%^([%w%-]+\n)", "\\^%1")
	return said:sub(2)
end } --: is(OWN, markdown.MarkdownSerializerExtension)
M.OBSIDIAN_MARKDOWN_SYNTAX = noted.create_syntax_rules({ noted.comment_block }, { noted.block_name, noted.wikilink, noted.highlight("=="), noted.comment, noted.tag(M.take_tag) }, OWN, true)

-- What isn't only a text there is written so that it is one; notes.store_notebook has the same signs.
M.OWN = OWN
-- A heading as a link has it.
local function heading_name(text)
	--: is(text, String)
	--: returns(Optional(String))
	return (text:gsub("[#|^%[%]\\:]", " "):gsub("%%%%", " "):gsub("%s+", " "):match("^ ?(.-) ?$"))
end
-- Obsidian's stripHeading: these signs make no difference.
local function compared(text)
	--: is(text, String)
	--: returns(String, Number)
	return (" " .. text .. " "):gsub("[!\"#$%%&()*+,.:;<=>?@^`{|}~/%[%]\\\r\n]", " "):gsub("%s+", " ")
end
local function same_heading(a, b)
	--: is(a, String); is(b, String)
	--: returns(Boolean)
	return folded(compared(a)) == folded(compared(b))
end


function M.notation(options)
	--: is(options, Options)
	--: returns(keepings.Notation)
	local clock, settings = options.clock, options.settings
	local app, daily = fields_of(settings, APP), fields_of(settings, DAILY)
	local link_format, uses_markdown = schema.text_from_json(app.newLinkFormat) or "shortest", app.useMarkdownLinks == true
	local new_folder = schema.text_from_json(app.newFileLocation) == "folder" and schema.text_from_json(app.newFileFolderPath) or ""
	local day_format = schema.text_from_json(daily.format) or ""
	local daily_folder = (schema.text_from_json(daily.folder) or ""):gsub("^/+", ""):gsub("/+$", "")
	local names, no_days = day_names.moment(day_format ~= "" and day_format or "YYYY-MM-DD")

	local function day_at(key)
		--: is(key, String)
		--: returns(Optional(days.Day))
		local before = daily_folder == "" and "" or daily_folder .. "/"
		if not names or key:sub(1, #before) ~= before then return nil end
		return names.read((paths.split(key:sub(#before + 1))))
	end

	local function read(key, content)
		--: is(key, String); is(content, String)
		--: returns(Optional(keepings.Read), Optional(String))
		if M.is_canvas(key) then
			local board, text, places, links, problem = canvases.read(options.markdown_parser, options.boards, content)
			if not board or not text or not places or not links then return nil, problem end
			local within = paths.folder(key)
			local said = {}
			--: is(said, List(property.Property))
			if within ~= "" then said[1] = { discriminator = "text", name = "folder", text = within } end
			return { title = (paths.split(paths.name(key))), properties = said, day = nil, document = text, reading = places, links = links, sayings = {}, tasks = {}, board = board }, nil
		end
		local document, reading, why = options.markdown_parser.parse_markdown(content)
		if not document or not reading then return nil, why end
		local properties = noted.with_tags(front.read(content), document)
		local folder, all = paths.folder(key), {}
		--: is(all, List(keepings.RawTask))
		if folder ~= "" then properties[#properties + 1] = { discriminator = "text", name = "folder", text = folder } end
		for i, box in ipairs(noted.tasks(document, reading, content)) do all[i] = boxes.read(options.markdown_parser, box, M.take_tag) end
		local links = noted.links(document, reading)
		for _, one in ipairs(front.links(content)) do
			links[#links + 1] = { block = nil, from_byte = 0, to_byte = 0, property_name = one.name, is_embedded = false, address = one.address, from_source = one.from_source, to_source = one.to_source }
		end
		return { title = (paths.split(paths.name(key))), properties = properties, day = day_at(key), document = document, reading = reading, links = links, sayings = {}, tasks = all, board = nil }, nil
	end

	-- The file that is meant by this from there, or nil. is_note: whether it's a note
	local function find(index, folder, written)
		--: is(index, Index); is(folder, String); is(written, String)
		--: returns(Optional(String), Optional(Boolean))
		if written:find("^%.%.?/") or written:sub(1, 1) == "/" then
			local path = paths.resolve(folder, written)
			if not path then return nil end
			local small = folded(path)
			for _, head in ipairs(index.called[small:gsub("%.md$", "")] or {}) do if folded(head.key) == small or folded(head.key) == small .. ".md" then return head.key, true end end
			for _, key in ipairs(index.files_called[paths.name(small)] or {}) do if folded(key) == small then return key, false end end
			return nil
		end
		local small = folded(written)
		local candidates, is_note = {}, true
		--: is(candidates, List(String))
		for _, head in ipairs(index.called[small] or index.called[small:gsub("%.md$", "")] or {}) do candidates[#candidates + 1] = head.key end
		if #candidates == 0 then
			is_note = false
			for _, key in ipairs(index.files_called[paths.name(small)] or {}) do
				if ("/" .. folded(key)):sub(-#small - 1) == "/" .. small then candidates[#candidates + 1] = key end
			end
		end
		-- One whose whole path that is.
		local best = nil
		--: is(best, Optional(String))
		for _, key in ipairs(candidates) do
			local whole = folded(key)
			if whole == small or whole == small .. ".md" then return key, is_note end
			if not best then best = key
			else
				local is_near, was_near = paths.folder(key) == folder, paths.folder(best) == folder
				if is_near and not was_near or is_near == was_near and (#key < #best or #key == #best and key < best) then best = key end
			end
		end
		return best, is_note
	end

	local function meaning(index, key, address)
		--: is(index, Index); is(key, String); is(address, String)
		--: returns(keepings.Meaning)
		local inner = address:match("^%[%[(.*)%]%]$")
		if not inner and (address:find("^%a[%w+.%-]*:") or address:find("^//")) then return { discriminator = "address", address = address } end
		local written = (inner or noted.decoded(address)):gsub("\194\160", " ")
		local target, part = written:match("^([^#]*)#?(.*)$")
		target = (target or ""):match("^%s*(.-)%s*$") or ""
		local own_part = part and part ~= "" and part or nil
		if target == "" then return { discriminator = "note", key = key, part = own_part } end
		local found, is_note = find(index, paths.folder(key), target)
		if not found then return { discriminator = "nothing yet", title = paths.name(target:gsub("%.[mM][dD]$", "")) } end
		if is_note then return { discriminator = "note", key = found, part = own_part } end
		return { discriminator = "file", key = found }
	end

	-- How the file is called in a link from there, without a doubt.
	local function called(index, from_key, key, is_relative)
		--: is(index, Index); is(from_key, String); is(key, String); is(is_relative, Boolean)
		--: returns(String)
		local without = M.is_note(key) and key:sub(1, -4) or key
		if is_relative then
			local way = paths.relative(paths.folder(from_key), without)
			return way:find("^%.%./") and way or "./" .. way
		end
		if link_format ~= "absolute" then
			local short, small = paths.name(without), folded(paths.name(without))
			local count = 0
			for _, head in ipairs(index.called[small] or {}) do if folded(paths.name(head.key)) == small .. ".md" or folded(paths.name(head.key)) == small then count = count + 1 end end
			if not M.is_note(key) then count = count + #(index.files_called[small] or {}) end
			if count <= 1 then return short end
		end
		if link_format ~= "absolute" and not without:find("/", 1, true) then return "/" .. without end
		return without
	end

	local function goal_of(index, key, meant, is_relative)
		--: is(index, Index); is(key, String); is(meant, keepings.Meaning); is(is_relative, Boolean)
		--: returns(Optional(String), Optional(String))
		if meant.discriminator == "note" then
			if meant.key == key and meant.part then return "", meant.part end
			return called(index, key, meant.key, is_relative), meant.part
		elseif meant.discriminator == "file" then return called(index, key, meant.key, is_relative), nil
		elseif meant.discriminator == "nothing yet" then return meant.title, nil
		else return nil, nil end
	end
	-- A path as Markdown has it: with its ending.
	local function in_markdown(target, meant)
		--: is(target, String); is(meant, keepings.Meaning)
		--: returns(String)
		if target == "" then return "" end
		if meant.discriminator == "file" or M.is_canvas(target) then return noted.encoded(target) else return noted.encoded(target .. ".md") end
	end

	local function link(index, key, meant, text, is_embedded)
		--: is(index, Index); is(key, String); is(meant, keepings.Meaning); is(text, String); is(is_embedded, Boolean)
		--: returns(Optional(String), Optional(String))
		if M.is_canvas(key) then return nil, "a link on a canvas is a card of the board, or in the text of one" end
		if meant.discriminator == "address" then return (is_embedded and "!" or "") .. "[" .. text:gsub("[%[%]\\*_`]", "\\%0") .. "](" .. noted.percent_encode_external_url(meant.address) .. ")", nil end
		local target, part = goal_of(index, key, meant, link_format == "relative")
		if not target then return nil, "links can't point there" end
		if text:find("[%[%]\n]") then return nil, "this text can't be in a link in Obsidian" end
		local problem = nil
		--: is(problem, Optional(String))
		if meant.discriminator == "nothing yet" then problem = paths.problem(target, "#^[]") else problem = nil end
		if problem then return nil, problem end
		if uses_markdown then return noted.serialize_link({ is_embedded = is_embedded, is_wiki = false, target = in_markdown(target, meant), part = part and noted.encoded(part), text = text, tail = "" }), nil end
		local whole = target .. (part and "#" .. part or "")
		return noted.serialize_link({ is_embedded = is_embedded, is_wiki = true, target = target, part = part, text = (text ~= whole and not (is_embedded and text == paths.name(target))) and text or nil, tail = "" }), nil
	end

	local function relink_text(index, key, written, meant)
		--: is(index, Index); is(key, String); is(written, String); is(meant, keepings.Meaning)
		--: returns(Optional(String), Optional(String))
		local form = noted.parse(written)
		if not form then return nil, "a link has a form that can't be changed here: " .. written:sub(1, 80) end
		local target, part = goal_of(index, key, meant, form.target:find("^%.%.?/") ~= nil)
		if not target then return nil, "links can't point there" end
		if form.is_wiki then
			form.target, form.part = target, part
			if form.target == "" and not part then form.target = called(index, key, key, false) end
		else form.target, form.part = in_markdown(target, meant), part and noted.encoded(part) end
		return noted.serialize_link(form), nil
	end
	local function relink(index, key, written, meant)
		--: is(index, Index); is(key, String); is(written, String); is(meant, keepings.Meaning)
		--: returns(Optional(String), Optional(String))
		if not M.is_canvas(key) then return relink_text(index, key, written, meant) end
		if not canvases.is_card(written) then return canvases.in_text(written, function(text) return relink_text(index, key, text, meant) end) end
		if meant.discriminator == "note" then return canvases.card(written, meant.key, meant.part) elseif meant.discriminator == "file" then return canvases.card(written, meant.key, nil) else return nil, "a card shows a file that is there" end
	end

	local function headings(read_)
		--: is(read_, keepings.Read)
		--: returns(List(HeadingThere))
		local all = {}
		--: is(all, List(HeadingThere))
		for _, block in ipairs(documents.list_text_blocks(read_.document.blocks)) do
			if block.discriminator == "heading" then all[#all + 1] = { level = block.level, text = block.text, block = block } else continue end
		end
		return all
	end
	local function find_part(read_, part)
		--: is(read_, keepings.Read); is(part, String)
		--: returns(Optional(documents.DocumentBlock))
		local name = part:match("^#?%^([%w%-]+)$")
		if name then return noted.block_names(read_.document.content, read_.document, read_.reading)[name] end
		-- "#One#Two" is the first Two below One.
		local at, level, found = 0, 0, nil
		--: is(found, Optional(documents.DocumentBlock))
		local all = headings(read_)
		for one in part:gmatch("[^#]+") do
			local next_at = nil
			--: is(next_at, Optional(Number))
			for i = at + 1, #all do
				local own = all[i]
				if own and not next_at then
					if at > 0 and own.level <= level then break end
					if same_heading(own.text, one) then next_at = i end
				end
			end
			local own = next_at and all[next_at]
			if not next_at or not own then return nil end
			at, level, found = next_at, own.level, own.block
		end
		return found
	end

	local function name_part(content, read_, block)
		--: is(content, String); is(read_, keepings.Read); is(block, documents.DocumentBlock)
		--: returns(Optional(String), Optional(String), Optional(String))
		if read_.board then return nil, nil, "links can't point to a part of a canvas" end
		if block.discriminator == "heading" then
			local name = heading_name(block.text) or ""
			if name ~= "" and find_part(read_, name) == block then return name, content, nil end
			-- With those that it's below.
			local above = {}
			--: is(above, List(HeadingThere))
			for _, one in ipairs(headings(read_)) do
				while #above > 0 and (above[#above] or one).level >= one.level do table.remove(above) end
				above[#above + 1] = one
				if one.block == block then
					local texts = {}
					--: is(texts, List(String))
					for i, own in ipairs(above) do texts[i] = heading_name(own.text) or "" end
					local whole = table.concat(texts, "#")
					if find_part(read_, whole) == block then return whole, content, nil end
				end
			end
			return nil, nil, "an earlier heading has the same name"
		end
		local name, said, why = noted.name_block(content, read_, block)
		return name and "^" .. name, said, why
	end

	-- Whether another note or file has this path; those that differ only in small and capital letters are one on some computers.
	local function is_taken(index, path, but)
		--: is(index, Index); is(path, String); is(but, String)
		--: returns(Boolean)
		local small = folded(path)
		for _, head in ipairs(index.called[small:gsub("%.md$", "")] or {}) do if folded(head.key) == small and head.key ~= but then return true end end
		for _, key in ipairs(index.files_called[paths.name(small)] or {}) do if folded(key) == small and key ~= but then return true end end
		return false
	end

	local function set(index, head, taken, put)
		--: is(index, Index); is(head, Head); is(taken, List(property.Property)); is(put, List(property.Property))
		--: returns(Optional(Placed), Optional(String))
		local folder, before, after = paths.folder(head.key), {}, {}
		--: is(before, List(property.Property)); is(after, List(property.Property))
		local in_front = {}
		--: is(in_front, Set(String))
		local is_canvas = M.is_canvas(head.key)
		if not is_canvas then for _, one in ipairs(property.list_texts((front.read(head.content)), property.names.tag)) do in_front[one] = true end end
		for _, one in ipairs(taken) do
			if one.name == "folder" then
				if one.discriminator ~= "text" or one.text ~= folder then return nil, "it isn't in that folder" end
				folder = ""
			elseif one.name == property.names.tag and one.discriminator == "text" and not in_front[one.text] then return nil, ("#%s is in the text of the note, so it can only be removed there"):format(one.text)
			else before[#before + 1] = one end
		end
		for _, one in ipairs(put) do
			if one.name == "folder" then
				if one.discriminator ~= "text" then return nil, "a folder has to be a text" end
				if folder ~= "" then return nil, "a note in Obsidian can only be in one folder" end
				for part in one.text:gmatch("[^/]+") do
					local problem = paths.problem(part, "")
					if problem then return nil, problem end
				end
				folder = one.text:gsub("^/+", ""):gsub("/+$", "")
			elseif one.name == property.names.tag then
				if one.discriminator ~= "text" then return nil, "a tag has to be a non-empty text" end
				local name, ends = M.take_tag(one.text, 1)
				if not name or ends ~= #one.text + 1 then return nil, ("%q can't be a tag in Obsidian"):format(one.text) end
				after[#after + 1] = one
			else after[#after + 1] = one end
		end
		if is_canvas and #before + #after > 0 then return nil, "a canvas can't have properties" end
		local content, why = head.content, nil
		--: is(content, Optional(String)); is(why, Optional(String))
		if not is_canvas then content, why = front.change(head.content, before, after, RULES) end
		if not content then return nil, why end
		local key = paths.join(folder, paths.name(head.key))
		if key ~= head.key and is_taken(index, key, head.key) then return nil, "there is already a note with this name in " .. folder end
		return { key = key, content = content }, nil
	end

	local function add(index, new)
		--: is(index, Index); is(new, keepings.NewText)
		--: returns(Optional(Placed), Optional(String))
		local folder, title, others, text = new_folder, new.title, {}, new.text
		--: is(others, List(property.Property))
		for _, one in ipairs(new.properties) do if one.name == "folder" and one.discriminator == "text" then folder = one.text else others[#others + 1] = one end end
		local day = new.day
		if day then
			if not names then return nil, no_days end
			local whole = paths.join(daily_folder, names.write(day))
			folder, title = paths.folder(whole), paths.name(whole)
			local template = schema.text_from_json(daily.template) or ""
			local own = settings[M.is_note(template) and template or template .. ".md"]
			if own then
				local _, hour, minute = clock.local_time_from_unix_seconds(clock.now_unix_seconds())
				local filled = own:gsub("{{%s*title%s*}}", function() return title or "" end):gsub("{{%s*date%s*}}", function() return days.format_day_as_iso_8601_date(day) end):gsub("{{%s*time%s*}}", function() return ("%02d:%02d"):format(hour, minute) end)
				text = filled:gsub("{{%s*date%s*:([^{}]*)}}", function(format)
					local other = day_names.moment(tostring(format))
					return other and other.write(day) or nil
				end) .. text
			end
		end
		local base, number, ending = title or "Untitled", 0, new.board and ".canvas" or ".md"
		local problem = paths.problem(base, "#^[]")
		if problem then return nil, problem end
		local key = paths.join(folder, base .. ending)
		while is_taken(index, key, "") do
			if title then return nil, "there is already a note with this title" end
			number = number + 1
			key = paths.join(folder, base .. " " .. number .. ending)
		end
		if new.board then
			if #others > 0 then return nil, "a canvas can't have properties" end
			return { key = key, content = new.board }, nil
		end
		if text ~= "" and not text:find("\n$") then text = text .. "\n" end
		local content, why = front.change(text, {}, others, RULES)
		if not content then return nil, why end
		return { key = key, content = content }, nil
	end

	local own = { board_format = options.boards.format, read = read, names_of = function(key)
		-- "c", "b/c" and "a/b/c" for "a/b/c.md".
		local all, small = {}, folded(key):gsub("%.md$", "")
		--: is(all, List(String))
		local at = #small + 1
		while true do
			local slash = small:sub(1, at - 1):match("^.*()/")
			if not slash then break end
			all[#all + 1] = small:sub(slash + 1)
			at = slash
		end
		all[#all + 1] = small
		return all
	end, meaning = meaning, find_part = find_part, name_part = name_part, link = link, relink = relink, retitle = function(index, head, title)
		local problem = paths.problem(title, "#^[]")
		if problem then return nil, problem end
		local key = paths.join(paths.folder(head.key), title .. (head.key:match("%.%w+$") or ".md"))
		if is_taken(index, key, head.key) then return nil, "there is already a note with this title" end
		return { key = key, content = head.content }, nil
	end, set = set, add = add, write_blocks = function(blocks, lose) return options.markdown_serializer.serialize_blocks_as_markdown(blocks, lose, 1) end, jot = function(index, text)
		local written = noted.markdown_from_plain_text(options.markdown_serializer, text)
		local today = (clock.local_time_from_unix_seconds(clock.now_unix_seconds()))
		if not names then return add(index, { title = nil, day = nil, text = written, properties = {} }) end
		for _, head in ipairs(index.heads) do
			local day = head.read.day
			if day and days.day_number_from_day(day) == days.day_number_from_day(today) then return { key = head.key, content = noted.appended(head.content, written) }, nil end
		end
		local placed, why = add(index, { title = nil, day = today, text = "", properties = {} })
		if not placed then return nil, why end
		return { key = placed.key, content = noted.appended(placed.content, written) }, nil
	end, has_days = names ~= nil, say = function() return nil, "parts of notes can't have properties in Obsidian" end, do_task = function(content, task, doing) return boxes.apply_task_change(options.markdown_serializer, content, task, doing, M.take_tag, clock) end } --: is(own, keepings.Notation)
	return own
end

-- What a vault needs to be opened. unfinished: as in notes.notebook_implementation
-- markdown_parser, markdown_serializer: For the syntax M.OBSIDIAN_MARKDOWN_SYNTAX.
--: Vault = { markdown_parser = markdown_interfaces.MarkdownParser, markdown_serializer = markdown_interfaces.MarkdownSerializer, tools = results.EventLoop, clock = day_names.Clock, name = String, folder = folders.Folder, boards = readers.BoardCodec, unfinished = Optional(kept.Unfinished) }
--: extends(Vault, markdown_interfaces.MarkdownParserAndSerializer)
function M.open(vault, told)
	--: is(vault, Vault); is(told, results.ResultCallback(notebooks.Notebook))
	--: returns(results.Operation)
	local steps, tools = results.create_operation_sequence(), vault.tools
	steps.set_current_operation(in_folder.read(tools, vault.folder, M.settings_needed({}), function(first)
		if first.discriminator ~= "done" then return told(first) end
		local settings = first.value
		steps.set_current_operation(in_folder.read(tools, vault.folder, M.settings_needed(settings), function(more)
			if more.discriminator ~= "done" then return told(more) end
			for path, content in pairs(more.value) do settings[path] = content end
			-- "./": beside the note that shows it; but here it's for all of them.
			local files_in = (schema.text_from_json(fields_of(settings, APP).attachmentFolderPath) or ""):gsub("^%./.*$", ""):gsub("^/+", ""):gsub("/+$", "")
			local keeping = in_folder.create_notebook_backend({ tools = tools, now_unix_seconds = vault.clock.now_unix_seconds, folder = vault.folder, is_note = function(path) return M.is_note(path) or M.is_canvas(path) end, is_hidden = M.is_hidden, trash = ".trash", files_in = files_in })
			told(results.success(kept({ tools = tools, name = vault.name, keeping = keeping, notation = M.notation({ markdown_parser = vault.markdown_parser, markdown_serializer = vault.markdown_serializer, clock = vault.clock, settings = settings, boards = vault.boards }), unfinished = vault.unfinished })))
		end))
	end))
	return steps.operation
end

return M
