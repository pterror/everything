-- In which order the things in a list are, which of them are shown, and what is said about each: as data for each kind of list, and what makes of it what pdog.sorted_filtered_list files by. It doesn't draw anything.
--
--   Kind: what can be shown, sorted and filtered in one kind of list, such as folders (arranging.FOLDER). Nothing in it is a function
--     label: what such lists are called, as a plural. parts, groups, sort, layout: below. has_folders: some of its things contain others, which can come first. can_items_have_thumbnails: else there is no place for them. words_in: the property that the words of the filter have to be in; nil: any
--     default_filter: the filter (below) that a list of this kind is shown with where the settings don't say one; nil: everything is shown
--     squares_by: the id of the part, a number, that is the area of each thing in the layout "squares" (pdog.treemap); nil: the kind has no such layout
--   Part: something that is known about a thing, such as its size. It can be a column of the list, a line below the names of the tiles, and what the list is sorted by; "sort_by_" and "show_" with its id are
--     the actions for it (shipped.people). name: as properties are called, with the unit at the end. wide: its column, in heights of the text.
--     begins_down: people expect the newest and the largest first, but names from A
--     of: it's inside the files of these kinds (files.file_categories' ids, separated by spaces), so it's only known once a file was read (files.file_property_cache); nil: the list says it of each.
--       An entry with a dot is an ending instead (".gguf"), for files that have no kind of their own.
--     is_count: a count that can be large, written short: "7.24 B", "495 M"
--       It's offered where there are such files. with: another property that is said with it, as "1920 × 1080"; it's then sorted by the product of both
--     column_bar_scale: a column of it also shows each number as a bar; nil: it doesn't. unknown_value_text: what is said of a thing that it isn't known of; nil: nothing
--     measured: it's the thing with all that it contains, so it's only known once that was measured, which begins when somebody shows the part or sorts by it (pdog.folder_size_measurement)
--     summed: of several things it's said as their sum (arranging.summed); else as what all of them have, or from the least to the most
--     offered: the supply says whether it has it at all (its `offers`), as only a folder in a repository has a status there; nil: every list of the kind has it
--     whole: of a summed part: the id of the measured part that is the same with all that a thing contains. A sum takes that where it's known, and is "at least" where a thing
--       that contains others has none
--     set: it's a property that people set (search.editable_properties). Such a part comes from a More; it's read when somebody looks at it, sorts by it or filters by it (Supply's want)
--   Group: choices of the filter, of which one or several can be on. id: what the filter calls it. name: the property that they are about
--     is: "text": the property is one of the chosen. Each choice is shown with how many things have it, and those that none has aren't shown.
--       "time": it's from `days` days before today on, and before `to_days`. "number": it's from `from` to `to`, both inclusive. Of these, one choice is on at most
--     of: as a Part's: the property is inside the files of these kinds. The group is offered where there are such files, each choice with how many have it, once all of them are read
--       While one of its choices is on, a file of these kinds that wasn't read yet is hidden, as nobody knows whether it fits
--     A choice with has = false: the files of these kinds that were read and don't have the property
--     one, many: of a choice of a "text" group: what one thing and several things with it are called after their count, as "image" and "images"; nil: they aren't counted (arranging.summed)
--   Supply: what a list has, by key, for all of this. keys(), mark(key): as pdog.sorted_filtered_list's Contents. name(key): what people call it. is_folder(key)
--     value(key, part): what it has for the part with this id; nil: unknown. sorts(key, part): what it's sorted by. said(key, name): the text property with this name, for counting
--     properties(key): what the filter compares. text(key, part, count): for people, where it isn't what `written` makes of the value; nil: it is. count: as in arranging.text
--     want(key, part): somebody looks at this part of it, so if it has to be read, it's read before others. there(kinds): whether it has things of one of these kinds
--     reading: of what has to be read. left(kinds) -> how many things of these kinds aren't read yet. all(kinds): reads them all. stop(): no more are read
--     is_read(key): what is inside it is known
--     want, there, reading, is_read: nil: nothing has to be read
--     is_least(key, part): what value(key, part) says is a lower bound, as of a folder with parts that can't be read; nil: never
--     offers(part): whether it has the part with this id, for a part that is `offered`; nil: none of them
--     pieces(text): the pieces of the filter's text (TypedPiece), if the supply knows some of them as more than words, such as "rating:>3" for a part that people set
--       (pdog.property_columns); nil: it's words with blanks between them
--     suggest(text, caret): how the piece of the filter's text at this byte could go on (a Suggestion), where `pieces` knows names; nil: nothing is offered
--   More: parts that the kind doesn't say, as somebody else has them of the things of a list: the properties that people set (pdog.property_columns)
--     kind(base) -> the Kind with them, for one list. label(id): what the action "sort_by_" or "show_" with the id of such a part is called; nil: it isn't one
--     open(kind, thing_of, came) -> an Opened, for a list that is shown. thing_of(key): the thing with this key of the list, or nil. came(key): what it has is known now
--     Opened: supply(inner) -> the Supply that also has these parts. again(keys): these may have others now; nil: all. close()
--   Read: what was read of the things of one list: known(key), want(key, is_first), stop(): as files.file_property_cache has them, by the list's keys
--   arranging.supply(listed, read) -> the Supply of what is in a folder (pdog.folder_snapshot), with its names as keys. read: a Read; nil: nothing is read
--   arranging.offered(kind, supply) -> the parts that it has something for
--   arranging.read_names(kind) -> the names of the properties that have to be read from inside files for its parts and groups
--   arranging.read_kinds(kind, sort, filter) -> the kinds of files that have to be read to sort and filter like this, separated by spaces; "": none
--   arranging.counts(group, supply) -> for a group with `of`: by the id of each choice, how many things that were read have it
--   arranging.orders(kind, supply) -> the ids it can be sorted by: "name", and each offered part; without a supply, each part
--   Layout: a map: as: "tiles", "list", or "squares" for a kind with squares_by; tiles, list: the ids of the parts that each shows, separated by spaces. preview: whether what is chosen is shown beside them, "true" or "false"; preview_wide: how wide that is (logical pixels). What isn't said is as in the kind's layout
--   arranging.shown(kind, layout) -> the parts that it shows, in the order of the kind's
--   arranging.find_choice_label(kind, property_name, property_value) -> what the kind's groups call this value; nil: they don't name it
--   arranging.text(kind, part, supply, key, written, count) -> for people; "": unknown. written: ui words, as pdog.display_text' of; nil: as it is. count: how many items a folder has, if known
--   arranging.summed(kind, supply, keys, written) -> a Summed: what the things with these keys have together, from what the supply knows now; nothing is read or measured for it
--     kinds: how many there are of each choice of the kind's "text" groups, such as "9 images, 4 videos, 1 folder"; "": the kind has none that are counted
--     lines: one for each part that says something of them: label, and text, such as "at least 4.2 GB" or "Mar 3 – Dec 27"
--     unread: the keys of those that have a part which isn't read yet, so that a line can say more once they are (supply.want)
--   arranging.by_name(name, is_plain) -> the value for names. Digits count as numbers, so that "2" comes before "10", and a name comes before the same with more behind it, whatever its ending is.
--     is_plain: lexicographic instead, byte by byte
--   Sort: a map: by: the id of an order; direction: "ascending" or "descending"; names: "natural" or "plain"; folders: "mixed" or "first". What isn't said is as in the kind's sort.
--     Unknown values come last in both directions. What has equal values is sorted by name.
--   Filter: a map as well: text: words that have to be in the name; and for each group its id: the ids of the choices that are on, separated by spaces. {} lets everything through
--   arranging.filing(kind, supply, sort, filter, clock) -> an arranged.Filing. supply(): the one of now, each time. clock: now and the start of today, in Unix seconds
--   arranging.conditions(kind, filter, clock, pieces) -> conditions for search.property, as the search has them. pieces: a Supply's, or nil

--   arranging.says(kind, filter) -> for people, such as: Images, Last 7 days, “sea”. "": it says nothing
local arranged = require("pdog.sorted_filtered_list")
local full_bar_value_trackers = require("pdog.full_bar_value_tracker")
local kinds = require("files.file_categories")
local json = require("web.json")
local listed = require("pdog.folder_snapshot")
local property = require("search.property")
local texts = require("unicode.text_operations")
local thing = require("pdog.resource")

local M = {}

--: local Json = json.Json
--: local Listed = listed.Listed
--: local Value = arranged.Value
--: Part = {
--:   id = String,
--:   name = String,
--:   label = String,
--:   wide = Number,
--:   begins_down = Boolean,
--:   of = Optional(String),
--:   with = Optional(String),
--:   is_count = Optional(Boolean),
--:   measured = Optional(Boolean),
--:   column_bar_scale = Optional(full_bar_value_trackers.ColumnBarScale),
--:   unknown_value_text = Optional(String),
--:   summed = Optional(Boolean),
--:   whole = Optional(String),
--:   set = Optional(Boolean),
--:   offered = Optional(Boolean),
--: }
--: Choice = {
--:   id = String,
--:   label = String,
--:   days = Optional(Number),
--:   to_days = Optional(Number),
--:   from = Optional(Number),
--:   to = Optional(Number),
--:   has = Optional(Boolean),
--:   one = Optional(String),
--:   many = Optional(String),
--: }
--: Group = {
--:   id = String,
--:   label = String,
--:   name = String,
--:   discriminator = OneOf("text", "time", "number"),
--:   choices = List(Choice),
--:   of = Optional(String),
--: }
--: Kind = {
--:   id = String,
--:   label = String,
--:   parts = List(Part),
--:   groups = List(Group),
--:   sort = Map(String, String),
--:   layout = Map(String, String),
--:   has_folders = Boolean,
--:   can_items_have_thumbnails = Boolean,
--:   words_in = Optional(String),
--:   squares_by = Optional(String),
--:   default_filter = Optional(Map(String, String)),
--: }
-- A piece of a filter's text. from, to: the first byte and the one after its last, as string.sub counts. conditions: what it compares, if the supply knows it as more than a
-- word; colon: then, the byte after the colon behind its name. word: as it is typed.
--: TypedPiece = {
--:   from = Number,
--:   to = Number,
--:   colon = Optional(Number),
--:   conditions = Optional(List(property.Condition)),
--:   word = String,
--: }
-- How a piece that is being typed could go on. label: what the piece would be. note: what that is, or nil. from_byte, to_byte, text: `text` would stand in place of
-- these bytes of the typed text, from 0. is_value: a value for a name that is typed, and not a name for a word that may be meant as a word.
--: Suggestion = {
--:   label = String,
--:   note = Optional(String),
--:   from_byte = Number,
--:   to_byte = Number,
--:   text = String,
--:   is_value = Boolean,
--: }
--: Reading = {
--:   left = Function({ String }, { Number }),
--:   all = Function({ String }, {}),
--:   stop = Function({}, {}),
--: }
local Read = {} --: is_interface(Read)
function Read.known(list_item_key)
	--: is(list_item_key, String)
	--: returns(Optional(List(property.Property)))
end
function Read.want(list_item_key, has_priority)
	--: is(list_item_key, String); is(has_priority, Boolean)
	--: returns()
end
function Read.stop()
	--: returns()
end
local Supply = {} --: is_interface(Supply); extends(Supply, arranged.Contents)
function Supply.keys()
	--: returns(List(String))
end
function Supply.mark(list_item_key)
	--: is(list_item_key, String)
	--: returns(Optional(String))
end
function Supply.name(list_item_key)
	--: is(list_item_key, String)
	--: returns(String)
end
function Supply.is_folder(list_item_key)
	--: is(list_item_key, String)
	--: returns(Boolean)
end
function Supply.value(list_item_key, item_property_id)
	--: is(list_item_key, String); is(item_property_id, String)
	--: returns(Optional(Value))
end
function Supply.sorts(list_item_key, item_property_id)
	--: is(list_item_key, String); is(item_property_id, String)
	--: returns(Optional(Value))
end
function Supply.said(list_item_key, item_property_id)
	--: is(list_item_key, String); is(item_property_id, String)
	--: returns(Optional(String))
end
function Supply.properties(list_item_key)
	--: is(list_item_key, String)
	--: returns(List(property.Property))
end
function Supply.text(list_item_key, item_property_id, max_count)
	--: is(list_item_key, String); is(item_property_id, String); is(max_count, Optional(Number))
	--: returns(Optional(String))
end
Supply.want = {} --: is_interface_field(Supply.want, Optional(Function({ String, String }, {})))
Supply.there = {} --: is_interface_field(Supply.there, Optional(Function({ String }, { Boolean })))
Supply.reading = {} --: is_interface_field(Supply.reading, Optional(Reading))
Supply.is_read = {} --: is_interface_field(Supply.is_read, Optional(Function({ String }, { Boolean })))
Supply.is_least = {} --: is_interface_field(Supply.is_least, Optional(Function({ String, String }, { Boolean })))
Supply.pieces = {} --: is_interface_field(Supply.pieces, Optional(Function({ String }, { List(TypedPiece) })))
Supply.suggest = {} --: is_interface_field(Supply.suggest, Optional(Function({ String, Number }, { List(Suggestion) })))
Supply.offers = {} --: is_interface_field(Supply.offers, Optional(Function({ String }, { Boolean })))
--: Line = {
--:   label = String,
--:   text = String,
--: }
--: Summed = {
--:   kinds = String,
--:   lines = List(Line),
--:   unread = List(String),
--: }
local Opened = {} --: is_interface(Opened)
function Opened.supply(base_item_supply)
	--: is(base_item_supply, Supply)
	--: returns(Supply)
end
function Opened.again(changed_item_keys)
	--: is(changed_item_keys, Optional(List(String)))
	--: returns()
end
function Opened.close()
	--: returns()
end
local More = {} --: is_interface(More)
function More.kind(base_item_kind)
	--: is(base_item_kind, Kind)
	--: returns(Kind)
end
function More.label(item_property_id)
	--: is(item_property_id, String)
	--: returns(Optional(String))
end
function More.open(item_kind, find_resource_by_item_key, on_item_properties_read)
	--: is(item_kind, Kind); is(find_resource_by_item_key, Function({ String }, { Optional(thing.Resource) })); is(on_item_properties_read, Function({ String }, {}))
	--: returns(Opened)
end
--: PropertyFormatter = Function({ String, Optional(Json) }, { Optional(String) })
-- What the look of a folder says of this.
--: Arranged = {
--:   sort = Optional(Map(String, String)),
--:   filter = Optional(Map(String, String)),
--:   layout = Optional(Map(String, String)),
--: }
--: Clock = {
--:   now_unix_seconds = Number,
--:   midnight = Number,
--: }

M.SORT = { by = "name", direction = "ascending", names = "natural", folders = "mixed" }
--: is(M.SORT, Map(String, String))
M.LAYOUT = { as = "tiles", tiles = "size", list = "size date type", preview = "false", preview_wide = "320" }
--: is(M.LAYOUT, Map(String, String))

M.TIMES = {
	{ id = "today", label = "Today", days = 0, to_days = nil, from = nil, to = nil },
	{ id = "week", label = "Last 7 days", days = 6, to_days = nil, from = nil, to = nil },
	{ id = "month", label = "Last 30 days", days = 29, to_days = nil, from = nil, to = nil },
	{ id = "year", label = "Last 12 months", days = 364, to_days = nil, from = nil, to = nil },
	{ id = "older", label = "Older than 12 months", days = nil, to_days = 364, from = nil, to = nil },
}
--: is(M.TIMES, List(Choice))
M.TIME_IDS = {} --: is(M.TIME_IDS, List(String))
for i, one in ipairs(M.TIMES) do M.TIME_IDS[i] = one.id end

-- Bytes.
M.SIZES = {
	{ id = "small", label = "Under 1 MB", days = nil, to_days = nil, from = nil, to = 1e6 - 1 },
	{ id = "medium", label = "1 to 100 MB", days = nil, to_days = nil, from = 1e6, to = 1e8 },
	{ id = "large", label = "Over 100 MB", days = nil, to_days = nil, from = 1e8 + 1, to = nil },
}
--: is(M.SIZES, List(Choice))
M.SIZE_IDS = {} --: is(M.SIZE_IDS, List(String))
for i, one in ipairs(M.SIZES) do M.SIZE_IDS[i] = one.id end

-- Seconds. The bounds are those of video sites' own filter: under 4 minutes, 4 to 20, over 20.
M.LENGTHS = {
	{ id = "short", label = "Under 4 min", from = nil, to = 240 - 1e-6 },
	{ id = "medium", label = "4 to 20 min", from = 240, to = 1200 },
	{ id = "long", label = "Over 20 min", from = 1200 + 1e-6, to = nil },
	{ id = "none", label = "No length", has = false },
}
--: is(M.LENGTHS, List(Choice))
-- Megapixels: width times height, as the column of dimensions is sorted, so a portrait and a landscape image of the same size are in the same choice. The bounds are between
-- common sizes: under 1 MP are icons, thumbnails and 720p video; up to 5 MP screenshots and 1080p to 1440p video; up to 20 MP 4K video and phone photos; above that, camera photos.
M.RESOLUTIONS = {
	{ id = "small", label = "Under 1 MP", from = nil, to = 1 - 1e-9 },
	{ id = "medium", label = "1 to 5 MP", from = 1, to = 5 },
	{ id = "large", label = "5 to 20 MP", from = 5 + 1e-9, to = 20 },
	{ id = "huge", label = "Over 20 MP", from = 20 + 1e-9, to = nil },
	{ id = "none", label = "No dimensions", has = false },
}
--: is(M.RESOLUTIONS, List(Choice))

-- As repositories.folder_state has them.
M.STATUSES = {
	{ id = "conflicted", label = "Conflicted" },
	{ id = "changed", label = "Changed" },
	{ id = "new", label = "New" },
	{ id = "ignored", label = "Ignored" },
}
--: is(M.STATUSES, List(Choice))

local file_kinds = {} --: is(file_kinds, List(Choice))
for i, one in ipairs(kinds.categories) do file_kinds[i] = { id = one.id, label = one.label, days = nil, to_days = nil, from = nil, to = nil, one = one.count_noun_singular, many = one.count_noun_plural } end

-- Files of model weights (model_weights.model_weights), which files.file_categories has no kind for.
local WEIGHTS = ".gguf .safetensors"
M.columns = {
	{ id = "size", name = "size_bytes", label = "Size", wide = 5.5, begins_down = true, summed = true, whole = "contained" },
	{ id = "date", name = "changed_at_unix_seconds", label = "Date modified", wide = 10, begins_down = true },
	{ id = "type", name = "kind", label = "Type", wide = 8.5, begins_down = false },
	{ id = "length", name = "length_seconds", label = "Length", wide = 5, begins_down = true, of = "video audio", summed = true },
	{ id = "dimensions", name = "width_px", label = "Dimensions", wide = 7.5, begins_down = true, of = "image video", with = "height_px" },
	{ id = "frame_rate", name = "frames_per_second", label = "Frame rate", wide = 5.5, begins_down = true, of = "video" },
	{ id = "font_family", name = "font_family", label = "Family", wide = 11, begins_down = false, of = "font" },
	{ id = "font_style", name = "font_style", label = "Style", wide = 8, begins_down = false, of = "font" },
	{ id = "architecture", name = "architecture", label = "Architecture", wide = 9, begins_down = false, of = WEIGHTS },
	{ id = "parameters", name = "parameter_count", label = "Parameters", wide = 6.5, begins_down = true, of = WEIGHTS, is_count = true },
	{ id = "quantization", name = "quantization", label = "Quantization", wide = 7.5, begins_down = false, of = WEIGHTS },
	{ id = "context_length", name = "context_length_tokens", label = "Context length", wide = 8, begins_down = true, of = WEIGHTS },
	{ id = "contained", name = "contained_bytes", label = "Size with contents", wide = 9, begins_down = true, measured = true, summed = true },
	-- Of pdog.repository_signs.
	{ id = "repository", name = "repository_status", label = "Repository status", wide = 8, begins_down = false, offered = true },
}
--: is(M.columns, List(Part))

M.FOLDER = { id = "folder", label = "Folders", parts = M.columns, sort = M.SORT, layout = M.LAYOUT, has_folders = true, can_items_have_thumbnails = true, words_in = property.names.title, squares_by = "contained", groups = {
	{ id = "kinds", label = "Type", name = "kind", discriminator = "text", choices = file_kinds },
	{ id = "modified", label = "Date modified", name = "changed_at", discriminator = "time", choices = M.TIMES },
	{ id = "size", label = "Size", name = "size_bytes", discriminator = "number", choices = M.SIZES },
	{ id = "length", label = "Length", name = "length_seconds", discriminator = "number", choices = M.LENGTHS, of = "video audio" },
	{ id = "resolution", label = "Resolution", name = "megapixels", discriminator = "number", choices = M.RESOLUTIONS, of = "image video" },
	{ id = "repository", label = "Repository status", name = "repository_status", discriminator = "text", choices = M.STATUSES },
} }
--: is(M.FOLDER, Kind)

local function natural(text)
	--: is(text, String)
	--: returns(String)
	-- The count of digits before them makes longer numbers larger. The zero keeps them where digits are among other characters.
	text = texts.lowercase_ascii(text)
	if not text:find("%d") then return text end
	local out = {} --: is(out, List(String))
	for before, digits in text:gmatch("(%D*)(%d+)") do
		local number = digits:gsub("^0+", "")
		out[#out + 1] = before .. "0" .. tostring(1000 + texts.utf8_byte_count(number)) .. number
	end
	out[#out + 1] = text:match("%d(%D+)$") or ""
	return table.concat(out)
end

local function by_name(name, is_plain)
	--: is(name, String); is(is_plain, Boolean)
	--: returns(String)
	if is_plain then return name end
	local stem, ending = name:match("^(.+)(%.[^.]*)$")
	return natural(stem or name) .. "\0" .. natural(ending or "") .. "\0" .. name
end
M.by_name = by_name

local places = {} --: is(places, Map(String, Number))
for i, one in ipairs(kinds.categories) do places[one.id] = i end

-- Whether a word is one of those in a text of words with spaces between.
local function is_among(word, words)
	--: is(word, String); is(words, String)
	--: returns(Boolean)
	return (" " .. words .. " "):find(" " .. word .. " ", 1, true) ~= nil
end
-- Whether a thing is one of those that a part's or a group's `of` says: by its kind, or by the ending of its name.
local function is_of(kind, name, of)
	--: is(kind, String); is(name, String); is(of, String)
	--: returns(Boolean)
	return is_among(kind, of) or kind ~= "folder" and of:find(".", 1, true) ~= nil and is_among("." .. kinds.file_extension_from_name(name), of)
end

local read_parts = {} --: is(read_parts, Map(String, Part))
for _, one in ipairs(M.columns) do if one.of then read_parts[one.id] = one end end

local function read_value(known, name)
	--: is(known, List(property.Property)); is(name, String)
	--: returns(Optional(Value))
	for _, one in ipairs(known) do
		if one.name == name then
			if one.discriminator == "number" then return one.number elseif one.discriminator == "text" then return one.text elseif one.discriminator == "time" then return one.unix_seconds end
		end
	end
	return nil
end

function M.supply(all, read)
	--: is(all, Listed); is(read, Optional(Read))
	--: returns(Supply)
	local function kind_of(key)
		--: is(key, String)
		--: returns(String)
		return all.is_folder(all.index[key] or 0) and "folder" or kinds.category_id_from_file_name(key)
	end
	local function value(key, part)
		--: is(key, String); is(part, String)
		--: returns(Optional(Value))
		local i = all.index[key] or 0
		if part == "size" then return all.size(i) elseif part == "date" then return all.changed_at(i) elseif part == "type" then return all.is_folder(i) and "Folder" or kinds.type_label_from_file_name(key) end
		local one, known = read_parts[part], read and read.known(key)
		return one and known and read_value(known, one.name) or nil
	end
	local function has(key, part)
		--: is(key, String); is(part, Part)
		--: returns(Boolean)
		return is_of(kind_of(key), key, part.of or "")
	end
	local kinds_there = nil --: is(kinds_there, Optional(Set(String)))
	local reading = read and { left = function(wanted)
		local n = 0
		if not read then return 0 end
		for _, key in ipairs(all.names) do if is_of(kind_of(key), key, wanted) and not read.known(key) then n = n + 1 end end
		return n
	end, all = function(wanted)
		if not read then return end
		for _, key in ipairs(all.names) do if is_of(kind_of(key), key, wanted) then read.want(key, false) end end
	end, stop = read.stop } or nil
	--: is(reading, Optional(Reading))
	local own = { keys = function() return all.names end, mark = function(key)
		local i = all.index[key]
		-- Another mark once it was read, so that it's filed again.
		return i and all.mark(i) .. (read and read.known(key) and "+" or "") or nil
	end, name = function(key) return key end, is_folder = function(key) return all.is_folder(all.index[key] or 0) end, value = value, sorts = function(key, part)
		local one, known = read_parts[part], read and read.known(key)
		local with = one and one.with
		if one and with and known then
			local a, b = read_value(known, one.name), read_value(known, with)
			return type(a) == "number" and type(b) == "number" and a * b or nil
		end
		if part ~= "type" then
			-- A text from inside a file is sorted as it's searched: "bold" beside "Bold".
			local own = value(key, part)
			return one and type(own) == "string" and texts.lowercase_ascii(own) or own
		end
		return tostring(10 + (places[kind_of(key)] or 80)) .. " " .. (all.is_folder(all.index[key] or 0) and "" or kinds.file_extension_from_name(key))
	end, said = function(key, name) return name == "kind" and kind_of(key) or nil end, properties = function(key)
		local i = all.index[key] or 0
		local out, size, changed = { property.create_title_property(key), { discriminator = "text", name = "kind", text = kind_of(key) } }, all.size(i), all.changed_at(i)
		--: is(out, List(property.Property))
		if size then out[#out + 1] = { discriminator = "number", name = "size_bytes", number = size } end
		if changed then out[#out + 1] = { discriminator = "time", name = "changed_at", unix_seconds = changed } end
		for _, one in ipairs(read and read.known(key) or {}) do out[#out + 1] = one end
		return out
	end, text = function(key, part, count)
		local one, known = read_parts[part], read and read.known(key)
		local with = one and one.with
		if one and with and known then
			local a, b = read_value(known, one.name), read_value(known, with)
			return a and b and tostring(a) .. " × " .. tostring(b) or ""
		end
		if part ~= "size" or not all.is_folder(all.index[key] or 0) then return nil end
		return count and (count == 1 and "1 item" or json.serialize_number(count) .. " items") or ""
	end, want = read and function(key, part)
		local one = read_parts[part]
		if one and read and has(key, one) then read.want(key, true) end
	end or nil, there = function(wanted)
		local there = kinds_there
		if not there then
			there = {}
			for _, key in ipairs(all.names) do
				local kind = kind_of(key)
				there[kind] = true
				if kind ~= "folder" then there["." .. kinds.file_extension_from_name(key)] = true end
			end
			kinds_there = there
		end
		for kind in wanted:gmatch("%S+") do if there[kind] then return true end end
		return false
	end, reading = reading, is_read = read and function(key) return read ~= nil and read.known(key) ~= nil end or nil } --: is(own, Supply)
	return own
end

function M.read_names(kind)
	--: is(kind, Kind)
	--: returns(List(String))
	local out, taken = {}, {} --: is(out, List(String)); is(taken, Set(String))
	local function add(name)
		--: is(name, Optional(String))
		--: returns()
		if name and not taken[name] then out[#out + 1], taken[name] = name, true end
	end
	for _, part in ipairs(kind.parts) do
		if part.of then
			add(part.name)
			add(part.with)
		end
	end
	for _, group in ipairs(kind.groups) do if group.of then add(group.name) end end
	return out
end

function M.read_kinds(kind, sort, filter)
	--: is(kind, Kind); is(sort, Map(String, String)); is(filter, Map(String, String))
	--: returns(String)
	local out, by = {}, sort.by or kind.sort.by --: is(out, List(String))
	for _, part in ipairs(kind.parts) do if part.id == by then out[#out + 1] = part.of end end
	for _, group in ipairs(kind.groups) do if (filter[group.id] or "") ~= "" then out[#out + 1] = group.of end end
	return table.concat(out, " ")
end

-- Whether a number is what a choice of a "number" group says.
local function is_within(one, number)
	--: is(one, Choice); is(number, Optional(Number))
	--: returns(Boolean)
	if one.has == false then return number == nil end
	local from, to = one.from, one.to
	return number ~= nil and (not from or number >= from) and (not to or number <= to)
end

function M.counts(group, supply)
	--: is(group, Group); is(supply, Supply)
	--: returns(Map(String, Number))
	local counts, wanted, is_read = {}, group.of, supply.is_read --: is(counts, Map(String, Number))
	if not wanted or not is_read then return counts end
	for _, key in ipairs(supply.keys()) do
		if not is_of(supply.said(key, "kind") or "", supply.name(key), wanted) or not is_read(key) then continue end
		local value = read_value(supply.properties(key), group.name)
		local number = type(value) == "number" and value or nil
		for _, one in ipairs(group.choices) do if is_within(one, number) then counts[one.id] = (counts[one.id] or 0) + 1 end end
	end
	return counts
end

function M.list_available_columns(kind, supply)
	--: is(kind, Kind); is(supply, Supply)
	--: returns(List(Part))
	local out, there, offers = {}, supply.there, supply.offers --: is(out, List(Part))
	for _, part in ipairs(kind.parts) do
		if part.offered then
			if offers and offers(part.id) then out[#out + 1] = part end
		elseif not part.of or there and there(part.of) then out[#out + 1] = part end
	end
	return out
end

function M.list_sort_keys(kind, supply)
	--: is(kind, Kind); is(supply, Optional(Supply))
	--: returns(List(String))
	local out = { "name" } --: is(out, List(String))
	for _, part in ipairs(supply and M.list_available_columns(kind, supply) or kind.parts) do out[#out + 1] = part.id end
	return out
end

function M.list_visible_columns(kind, layout)
	--: is(kind, Kind); is(layout, Map(String, String))
	--: returns(List(Part))
	local as = layout.as or kind.layout.as or ""
	local wanted, out = {}, {} --: is(wanted, Set(String)); is(out, List(Part))
	for id in (layout[as] or kind.layout[as] or ""):gmatch("%S+") do wanted[id] = true end
	for _, one in ipairs(kind.parts) do if wanted[one.id] then out[#out + 1] = one end end
	return out
end

-- As model_weights.tensor writes counts, without zeros at the end: thousands (k), millions (M), billions (B), trillions (T).
local SHORT = { { from = 1e12, letter = "T" }, { from = 1e9, letter = "B" }, { from = 1e6, letter = "M" }, { from = 1e3, letter = "k" } }
-- A value of a part, for people.
local function said(part, value, written)
	--: is(part, Part); is(value, Value); is(written, Optional(PropertyFormatter))
	--: returns(String)
	if part.is_count and type(value) == "number" then
		for _, one in ipairs(SHORT) do
			local n = value / one.from
			if n >= 1 then return json.serialize_number(n < 100 and math.floor(n * 100 + 0.5) / 100 or math.floor(n + 0.5)) .. " " .. one.letter end
		end
	end
	return written and written(part.name, value) or tostring(value)
end
function M.find_choice_label(kind, property_name, property_value)
	--: is(kind, Kind); is(property_name, String); is(property_value, Value)
	--: returns(Optional(String))
	for _, group in ipairs(kind.groups) do
		if group.discriminator ~= "text" or group.name ~= property_name then continue end
		for _, choice in ipairs(group.choices) do if choice.id == property_value then return choice.label end end
	end
	return nil
end
function M.text(kind, part, supply, key, written, count)
	--: is(kind, Kind); is(part, Part); is(supply, Supply); is(key, String); is(written, Optional(PropertyFormatter)); is(count, Optional(Number))
	--: returns(String)
	local own = supply.text(key, part.id, count)
	if own then return own end
	local value = supply.value(key, part.id)
	if value == nil then return part.unknown_value_text or "" end
	return M.find_choice_label(kind, part.id, value) or said(part, value, written)
end

function M.summed(kind, supply, keys, written)
	--: is(kind, Kind); is(supply, Supply); is(keys, List(String)); is(written, Optional(PropertyFormatter))
	--: returns(Summed)
	local counted = {} --: is(counted, List(String))
	for _, group in ipairs(kind.groups) do
		if group.discriminator ~= "text" then continue end
		local counts = {} --: is(counts, Map(String, Number))
		for _, key in ipairs(keys) do
			local text = supply.said(key, group.name)
			if text then counts[text] = (counts[text] or 0) + 1 end
		end
		for _, one in ipairs(group.choices) do
			local count, single, several = counts[one.id] or 0, one.one, one.many
			if count > 0 and single and several then counted[#counted + 1] = json.serialize_number(count) .. " " .. (count == 1 and single or several) end
		end
	end
	local wholes = {} --: is(wholes, Set(String))
	for _, part in ipairs(kind.parts) do if part.whole then wholes[part.whole] = true end end
	local lines, unread, is_unread, is_read, is_least = {}, {}, {}, supply.is_read, supply.is_least --: is(lines, List(Line)); is(unread, List(String)); is(is_unread, Set(String))
	for _, part in ipairs(M.list_available_columns(kind, supply)) do
		if wholes[part.id] then continue end
		local of, whole = part.of, part.whole
		-- sum, least: of a summed part. first, last: the keys of those with the least and the most, by what they're sorted by.
		local sum, least, known, first, last, low, high = 0, false, 0, nil, nil, nil, nil
		--: is(first, Optional(String)); is(last, Optional(String)); is(low, Optional(Value)); is(high, Optional(Value))
		for _, key in ipairs(keys) do
			if of then
				if not is_of(supply.said(key, "kind") or "", supply.name(key), of) then continue end
				if is_read and not is_read(key) then
					if not is_unread[key] then unread[#unread + 1], is_unread[key] = key, true end
					least = true
					continue
				end
			end
			if part.summed then
				local value = whole and supply.value(key, whole) or nil
				if value ~= nil and whole and is_least and is_least(key, whole) then least = true end
				-- What contains others says nothing of them by itself.
				if value == nil and not (whole and supply.is_folder(key)) then value = supply.value(key, part.id) end
				if type(value) == "number" then sum, known = sum + value, known + 1 else least = least or whole ~= nil end
				continue
			end
			local by = supply.sorts(key, part.id)
			if by == nil then continue end
			known = known + 1
			if type(by) == "number" and (type(low) ~= "number" or by < low) or type(by) == "string" and (type(low) ~= "string" or by < low) then first, low = key, by end
			if type(by) == "number" and (type(high) ~= "number" or by > high) or type(by) == "string" and (type(high) ~= "string" or by > high) then last, high = key, by end
		end
		if known == 0 then continue end
		if part.summed then
			local text = said(part, sum, written)
			lines[#lines + 1] = { label = part.label, text = least and "at least " .. text or text }
		elseif first and last then
			local from, to = M.text(kind, part, supply, first, written, nil), M.text(kind, part, supply, last, written, nil)
			if low == high or from == to then lines[#lines + 1] = { label = part.label, text = from }
			elseif type(low) == "number" then lines[#lines + 1] = { label = part.label, text = from .. " – " .. to } end
		end
	end
	return { kinds = table.concat(counted, ", "), lines = lines, unread = unread }
end

local DAY = 86400
function M.conditions(kind, filter, clock, pieces)
	--: is(kind, Kind); is(filter, Map(String, String)); is(clock, Clock); is(pieces, Optional(Function({ String }, { List(TypedPiece) })))
	--: returns(List(property.Condition))
	local out = {} --: is(out, List(property.Condition))
	if pieces then
		for _, piece in ipairs(pieces(filter.text or "")) do
			local own = piece.conditions
			if own then for _, one in ipairs(own) do out[#out + 1] = one end else out[#out + 1] = { discriminator = "text has", name = kind.words_in, text = piece.word } end
		end
	else for word in (filter.text or ""):gmatch("%S+") do out[#out + 1] = { discriminator = "text has", name = kind.words_in, text = word } end end
	for _, group in ipairs(kind.groups) do
		local chosen = filter[group.id] or ""
		if group.discriminator == "text" then
			local any = {} --: is(any, List(property.Condition))
			for id in chosen:gmatch("%S+") do any[#any + 1] = { discriminator = "text is", name = group.name, text = id } end
			if #any > 0 then out[#out + 1] = { discriminator = "any of", conditions = any } end
			continue
		end
		for _, one in ipairs(group.choices) do
			if one.id ~= chosen then continue end
			local from, to = one.days, one.to_days
			if group.discriminator == "time" then out[#out + 1] = { discriminator = "time from before", name = group.name, from_unix_seconds = from and clock.midnight - from * DAY or nil, before_unix_seconds = to and clock.midnight - to * DAY or nil }
			elseif one.has == false then
				local any = {} --: is(any, List(property.Condition))
				for word in (group.of or ""):gmatch("%S+") do any[#any + 1] = { discriminator = "text is", name = "kind", text = word } end
				if #any > 0 then out[#out + 1] = { discriminator = "any of", conditions = any } end
				out[#out + 1] = { discriminator = "not", condition = { discriminator = "has", name = group.name } }
			else out[#out + 1] = { discriminator = "number from to", name = group.name, min_number = one.from, max_number = one.to } end
		end
	end
	return property.case_fold_conditions(out)
end

-- Whether a condition compares the property of this name.
local function is_about(condition, name)
	--: is(condition, property.Condition); is(name, String)
	--: returns(Boolean)
	if condition.discriminator == "not" then return is_about(condition.condition, name) end
	if condition.discriminator == "any of" then
		for _, one in ipairs(condition.conditions) do if is_about(one, name) then return true end end
		return false
	end
	return condition.name == name
end

function M.filing(kind, supply, sort, filter, clock)
	--: is(kind, Kind); is(supply, Function({}, { Supply })); is(sort, Map(String, String)); is(filter, Map(String, String)); is(clock, Clock)
	--: returns(arranged.Filing)
	local by, is_plain, is_first = sort.by or kind.sort.by or "name", sort.names == "plain", kind.has_folders and sort.folders == "first"
	local is_part = false
	for _, part in ipairs(kind.parts) do is_part = is_part or part.id == by end
	local conditions, typed_by = M.conditions(kind, filter, clock, nil), nil --: is(typed_by, Optional(Function({ String }, { List(TypedPiece) })))
	-- The parts that people set which the list is sorted by, and which the filter compares: they're read of each thing that is asked about.
	local set_by, set_in = nil, {} --: is(set_by, Optional(String)); is(set_in, List(String))
	for _, part in ipairs(kind.parts) do if part.set and part.id == by then set_by = part.id end end
	-- What the supply makes of the filter's words is known once it's there, and is another with another supply.
	local function conditions_of(now)
		--: is(now, Supply)
		--: returns(List(property.Condition))
		local typed = now.pieces
		if typed == typed_by then return conditions end
		typed_by, conditions, set_in = typed, M.conditions(kind, filter, clock, typed), {}
		for _, part in ipairs(kind.parts) do
			if not part.set then continue end
			for _, one in ipairs(conditions) do
				if is_about(one, part.name) then
					set_in[#set_in + 1] = part.id
					break
				end
			end
		end
		return conditions
	end
	-- The kinds of files whose insides the filter is about: one that wasn't read yet doesn't fit, whatever is chosen.
	local read_kinds = M.read_kinds(kind, { by = "name" }, filter)
	local function is_known(now, key)
		--: is(now, Supply); is(key, String)
		--: returns(Boolean)
		local is_read = now.is_read
		return read_kinds == "" or not is_read or not is_of(now.said(key, "kind") or "", now.name(key), read_kinds) or is_read(key)
	end
	local own = { is_down = sort.direction == "descending", filed_of = function(key)
		local now = supply()
		local name = by_name(now.name(key), is_plain)
		local is_folder = is_first and now.is_folder(key)
		-- The name is the value where it's sorted by, so that it goes the other way round too.
		if not is_part then return is_folder, name, "" end
		local want = now.want
		if want and set_by then want(key, set_by) end
		return is_folder, now.sorts(key, by), name
	end, fits = function(key)
		local now = supply()
		local all, want = conditions_of(now), now.want
		if want then for _, id in ipairs(set_in) do want(key, id) end end
		return #all == 0 or is_known(now, key) and property.matches_case_folded_conditions(property.case_fold_properties(now.properties(key)), all) == true
	end } --: is(own, arranged.Filing)
	return own
end

function M.describe_filter(kind, filter)
	--: is(kind, Kind); is(filter, Map(String, String))
	--: returns(String)
	local out = {} --: is(out, List(String))
	for _, group in ipairs(kind.groups) do
		local chosen = {} --: is(chosen, Set(String))
		for id in (filter[group.id] or ""):gmatch("%S+") do chosen[id] = true end
		for _, one in ipairs(group.choices) do if chosen[one.id] then out[#out + 1] = one.label end end
	end
	local words = (filter.text or ""):match("^%s*(.-)%s*$") or ""
	if words ~= "" then out[#out + 1] = "“" .. words .. "”" end
	return table.concat(out, ", ")
end

M.Read, M.Supply, M.Opened, M.More = Read, Supply, Opened, More
return M
