-- What a VRM file says about itself (https://github.com/vrm-c/vrm-specification): an avatar in a binary glTF, with `VRM` (version 0) or
-- `VRMC_vrm` (version 1) among the extensions of its JSON. model_3d.gltf shows the model; this reads who made it, what may be done with it, and
-- what it has that isn't animated here, for the view of pdog.viewers.file_header and for the search.
--
--   vrm.is_named(name) -> whether the name ends in .vrm
--   vrm.matches(begins) -> whether a file that begins like this is a binary glTF, which a VRM is; only reading tells whether it's an avatar
--   vrm.is_avatar(begins) -> whether a file that begins like this is a VRM, if `begins` has all of its JSON; false if it's cut within it. LOOKED: as many bytes are enough for
--     the JSON of most avatars
--   vrm.read(file, name, told) -> a Running: told(done(Read)); done(nil) for a file that isn't a VRM; failed for a damaged one, with the reason as a fragment
--   vrm.show(file, name, told) -> the same as { json, open }, or done(nil), as pdog.viewers.file_header takes it
--   vrm.icon(file, told) -> told(done(the bytes of the image file that the avatar names as its thumbnail)), or done(nil)
--   vrm.find_by(others) -> a files.file_search ReadProperties: these of files named .vrm, and what `others` reads of the rest
--   Read: facts; entries: metadata.entries'; open: the entries that are unfolded at first
--   Found by (search.property): format ("VRM"), title, author (one for each), version
--
-- Of the file, the first 20 bytes, the JSON (at most MOST_JSON) and the thumbnail (at most MOST_ICON) are read, never the geometry. The JSON
-- of an avatar has a megabyte or more, nearly all of it meshes: it isn't read as a whole. `find` goes through the text to the few values
-- that are wanted, and only those go through web.json, which checks them. A file that is made to mislead `find` gets other values read or
-- none; every offset and length is compared with the file's size before bytes are asked for.
local bytes = require("image.metadata.bytes")
local entries = require("image.metadata.entries")
local file_finding = require("files.file_search")
local files = require("files.file")
local json = require("web.json")
local property = require("search.property")
local results = require("results")

local M = {}

local byte = string.byte

--: local Json = json.Json
--: local Entry = entries.MetadataEntry
-- version: 0 or 1. thumbnail: where the image file lies in the file, if it names one that is there.
--: Range = { at = Number, size = Number }
--: Facts = { version = Number, name = Optional(String), authors = List(String), model_version = Optional(String), thumbnail = Optional(Range) }
--: local Shown = entries.JsonDocumentView
--: Read = { facts = Facts, entries = List(Entry), open = List(String) }

-- Has to change when `find_by` returns something else for the same file.
local VERSION = "vrm 1"
local MOST_JSON, MOST_ICON = 2 ^ 26, 2 ^ 25
-- Bytes of a text to find by.
local MOST_TO_FIND = 1000
-- How deep a value that is read may be: nothing that is read here has more.
local DEEPEST = 12
local NONE = {} --: is(NONE, Map(String, Json))
local QUOTE, BACKSLASH, OPEN, CLOSE, OPEN_LIST, CLOSE_LIST, COMMA, COLON = 34, 92, 123, 125, 91, 93, 44, 58

function M.is_named(name)
	--: is(name, String)
	--: returns(Boolean)
	return name:lower():find("%.vrm$") ~= nil
end

function M.matches(begins)
	--: is(begins, String)
	--: returns(Boolean)
	return begins:sub(1, 4) == "glTF"
end

local function fields_of(value)
	--: is(value, Optional(Json))
	--: returns(Optional(Map(String, Json)))
	if type(value) == "table" and value.discriminator == "object" then return value.fields end
	return nil
end

local function items_of(value)
	--: is(value, Optional(Json))
	--: returns(Optional(List(Json)))
	if type(value) == "table" and value.discriminator == "list" then return value.items end
	return nil
end

local function text_of(value)
	--: is(value, Optional(Json))
	--: returns(Optional(String))
	if type(value) == "string" and value ~= "" then return value end
	return nil
end

-- A whole number from 0 that a place in a list can be.
local function place_of(value)
	--: is(value, Optional(Json))
	--: returns(Optional(Number))
	if type(value) == "number" and value >= 0 and value < 2 ^ 31 and value % 1 == 0 then return value end
	return nil
end

local function space(text, at)
	--: is(text, String); is(at, Number)
	--: returns(Number)
	while true do
		local c = byte(text, at)
		if c ~= 32 and c ~= 10 and c ~= 13 and c ~= 9 then return at end
		at = at + 1
	end
end

-- The first byte after the text whose quote is at `at`, or nil if it doesn't end.
local function after_text(text, at)
	--: is(text, String); is(at, Number)
	--: returns(Optional(Number))
	local i = at + 1
	while true do
		local c = byte(text, i)
		if not c then return nil end
		if c == QUOTE then return i + 1 end
		i = i + (c == BACKSLASH and 2 or 1)
	end
end

-- The first byte after the value that begins at `at`, without looking at what it is, or nil if the text ends within it.
local function after_value(text, at)
	--: is(text, String); is(at, Number)
	--: returns(Optional(Number))
	local c = byte(text, at)
	if c == QUOTE then return after_text(text, at) end
	if c ~= OPEN and c ~= OPEN_LIST then
		local i = at
		while true do
			local d = byte(text, i)
			if not d then return nil end
			if d == COMMA or d == CLOSE or d == CLOSE_LIST or d == 32 or d == 10 or d == 13 or d == 9 then return i end
			i = i + 1
		end
	end
	local deep, i = 0, at
	while true do
		local d = byte(text, i)
		if not d then return nil end
		if d == QUOTE then
			local past = after_text(text, i)
			if not past then return nil end
			i = past
		else
			if d == OPEN or d == OPEN_LIST then deep = deep + 1 elseif d == CLOSE or d == CLOSE_LIST then deep = deep - 1 end
			i = i + 1
			if deep == 0 then return i end
		end
	end
end

-- Goes through the object or list that begins at `at`: take(name or place from 0, where the value begins) for each, until it returns true.
local function each(text, at, take)
	--: is(text, String); is(at, Number); is(take, Function({ Optional(String), Number, Number }, { Boolean }))
	--: returns()
	local first = byte(text, at)
	if first ~= OPEN and first ~= OPEN_LIST then return end
	local i, place = space(text, at + 1), 0
	while true do
		local c = byte(text, i)
		if not c or c == CLOSE or c == CLOSE_LIST then return end
		local name = nil --: is(name, Optional(String))
		if first == OPEN then
			if c ~= QUOTE then return end
			local past = after_text(text, i)
			if not past then return end
			name = text:sub(i + 1, past - 2)
			i = space(text, past)
			if byte(text, i) ~= COLON then return end
			i = space(text, i + 1)
		end
		if take(name, place, i) then return end
		local past = after_value(text, i)
		if not past then return end
		i, place = space(text, past), place + 1
		if byte(text, i) == COMMA then i = space(text, i + 1) end
	end
end

-- Where the value with this name begins in the object at `at`, or nil.
local function find(text, at, wanted)
	--: is(text, String); is(at, Optional(Number)); is(wanted, String)
	--: returns(Optional(Number))
	local found = nil --: is(found, Optional(Number))
	if not at then return nil end
	each(text, at, function(name, _, value)
		if name ~= wanted then return false end
		found = value
		return true
	end)
	return found
end

-- Where the item at this place, from 0, begins in the list at `at`, or nil.
local function item(text, at, wanted)
	--: is(text, String); is(at, Optional(Number)); is(wanted, Number)
	--: returns(Optional(Number))
	local found = nil --: is(found, Optional(Number))
	if not at or byte(text, at) ~= OPEN_LIST then return nil end
	each(text, at, function(_, place, value)
		if place ~= wanted then return false end
		found = value
		return true
	end)
	return found
end

local function count(text, at)
	--: is(text, String); is(at, Optional(Number))
	--: returns(Number)
	local all = 0
	if not at then return 0 end
	each(text, at, function()
		all = all + 1
		return false
	end)
	return all
end

-- The value there, checked, or nil if there is none or it's deeper or longer than what an avatar says about itself.
local function value_at(text, at)
	--: is(text, String); is(at, Optional(Number))
	--: returns(Optional(Json), Optional(String))
	if not at then return nil, nil end
	local value, after = json.parse_at(text, at, DEEPEST)
	if value == nil then return nil, nil end
	return value, text:sub(at, after - 1)
end

local function plural(n, one, many)
	--: is(n, Number); is(one, String); is(many, String)
	--: returns(String)
	return n .. " " .. (n == 1 and one or many)
end

local LICENSES = { Redistribution_Prohibited = "Redistribution prohibited", CC0 = "CC0", CC_BY = "CC BY", CC_BY_NC = "CC BY-NC", CC_BY_SA = "CC BY-SA", CC_BY_NC_SA = "CC BY-NC-SA",
	CC_BY_ND = "CC BY-ND", CC_BY_NC_ND = "CC BY-NC-ND", Other = "Other" } --: is(LICENSES, Map(String, String))
local USERS = { onlyauthor = "Only the author", explicitlylicensedperson = "Only explicitly licensed persons", onlyseparatelylicensedperson = "Only separately licensed persons",
	everyone = "Everyone" } --: is(USERS, Map(String, String))
local COMMERCIAL = { personalNonProfit = "Personal, non-profit", personalProfit = "Personal, for profit", corporation = "Corporations" } --: is(COMMERCIAL, Map(String, String))
local MODIFICATION = { prohibited = "Not allowed", allowModification = "Allowed", allowModificationRedistribution = "Allowed, with redistribution" } --: is(MODIFICATION, Map(String, String))

-- What the JSON of a binary glTF says as a VRM, or nil if it isn't one. bin: where the binary part lies in the file.
local function read_json(text, bin, is_brief)
	--: is(text, String); is(bin, Optional(Range)); is(is_brief, Boolean)
	--: returns(Optional(Read))
	local top = space(text, 1)
	local extensions = find(text, top, "extensions")
	local one, zero = find(text, extensions, "VRMC_vrm"), find(text, extensions, "VRM")
	local own = one or zero
	if not own then return nil end
	local version = one and 1 or 0
	local meta, meta_text = value_at(text, find(text, own, "meta"))
	-- Both versions require it, and without it the defaults below would stand for what the file never said.
	if not fields_of(meta) then error("its metadata is missing or damaged", 0) end
	local f = fields_of(meta) or NONE
	local facts = { version = version, name = text_of(version == 1 and f.name or f.title), authors = {}, model_version = text_of(f.version), thumbnail = nil } --: is(facts, Facts)
	if version == 1 then
		for _, raw in ipairs(items_of(f.authors) or {}) do
			local author = text_of(raw)
			if author then facts.authors[#facts.authors + 1] = author end
		end
	else
		facts.authors[1] = text_of(f.author)
	end
	local out = {} --: is(out, List(Entry))
	if is_brief then return { facts = facts, entries = out, open = {} } end

	local spec = text_of((value_at(text, find(text, own, "specVersion"))))
	entries.add_text(out, "Format", version == 1 and "VRM " .. (spec or "1.0") or "VRM 0.x")
	entries.add_text(out, "Name", facts.name)
	entries.add_text(out, "Version", facts.model_version)
	entries.add_text(out, #facts.authors == 1 and "Author" or "Authors", table.concat(facts.authors, ", "))
	entries.add_text(out, "Copyright", text_of(f.copyrightInformation))
	entries.add_text(out, "Contact", text_of(f.contactInformation))
	local references = {} --: is(references, List(String))
	for _, raw in ipairs(items_of(f.references) or { f.reference }) do references[#references + 1] = text_of(raw) end
	entries.add_text(out, #references == 1 and "Reference" or "References", table.concat(references, ", "))
	if version == 1 then
		entries.add_text(out, "License", text_of(f.licenseUrl))
		entries.add_text(out, "Other license", text_of(f.otherLicenseUrl))
		entries.add_text(out, "Third-party licenses", text_of(f.thirdPartyLicenses))
	else
		local license = text_of(f.licenseName)
		entries.add_text(out, "License", license and (LICENSES[license] or license))
		entries.add_text(out, "Other license", text_of(f.otherLicenseUrl))
		entries.add_text(out, "Other permissions", text_of(f.otherPermissionUrl))
	end

	-- What may be done with the avatar. Version 1 has a default for each, which holds where the file is silent; version 0 has none.
	local permissions = {} --: is(permissions, List(Entry))
	local function allowed(value, default)
		--: is(value, Optional(Json)); is(default, Optional(Boolean))
		--: returns(Optional(String))
		if value == nil then value = default end
		if value == true or value == "Allow" then return "Allowed" end
		if value == false or value == "Disallow" then return "Not allowed" end
		return nil
	end
	if version == 1 then
		entries.add_text(permissions, "Avatar use", USERS[(text_of(f.avatarPermission) or "onlyAuthor"):lower()])
		entries.add_text(permissions, "Violent usage", allowed(f.allowExcessivelyViolentUsage, false))
		entries.add_text(permissions, "Sexual usage", allowed(f.allowExcessivelySexualUsage, false))
		entries.add_text(permissions, "Commercial usage", COMMERCIAL[text_of(f.commercialUsage) or "personalNonProfit"])
		entries.add_text(permissions, "Political or religious usage", allowed(f.allowPoliticalOrReligiousUsage, false))
		entries.add_text(permissions, "Antisocial or hate usage", allowed(f.allowAntisocialOrHateUsage, false))
		entries.add_text(permissions, "Credit", (text_of(f.creditNotation) or "required") == "unnecessary" and "Not required" or "Required")
		entries.add_text(permissions, "Redistribution", allowed(f.allowRedistribution, false))
		entries.add_text(permissions, "Modification", MODIFICATION[text_of(f.modification) or "prohibited"])
	else
		entries.add_text(permissions, "Avatar use", USERS[(text_of(f.allowedUserName) or ""):lower()])
		entries.add_text(permissions, "Violent usage", allowed(f.violentUssageName, nil))
		entries.add_text(permissions, "Sexual usage", allowed(f.sexualUssageName, nil))
		entries.add_text(permissions, "Commercial usage", allowed(f.commercialUssageName, nil))
	end
	if #permissions > 0 then out[#out + 1] = entries.create_group_entry("Permissions", permissions) end

	-- What an avatar has beyond a model. What of it moves is read by model_3d.vrm_avatar_behavior.
	local avatar, names = {}, {} --: is(avatar, List(Entry)); is(names, List(String))
	local humanoid = find(text, own, "humanoid")
	entries.add_text(avatar, "Humanoid bones", tostring(count(text, find(text, humanoid, "humanBones"))))
	-- expressions: all of them; `names` has the first 1000.
	local springs, colliders, expressions, look_at = 0, 0, 0, nil --: is(look_at, Optional(String))
	if version == 1 then
		local said = find(text, own, "expressions")
		for _, kind in ipairs({ "preset", "custom" }) do
			each(text, find(text, said, kind) or 0, function(name)
				expressions = expressions + 1
				if name and #names < 1000 then names[#names + 1] = bytes.utf8_from_utf8_or_latin1(name) end
				return false
			end)
		end
		local spring = find(text, extensions, "VRMC_springBone")
		springs, colliders = count(text, find(text, spring, "springs")), count(text, find(text, spring, "colliders"))
		look_at = text_of((value_at(text, find(text, find(text, own, "lookAt"), "type"))))
	else
		each(text, find(text, find(text, own, "blendShapeMaster"), "blendShapeGroups") or 0, function(_, _, at)
			local name = text_of((value_at(text, find(text, at, "name")))) or text_of((value_at(text, find(text, at, "presetName"))))
			expressions = expressions + 1
			if #names < 1000 then names[#names + 1] = name or "?" end
			return false
		end)
		local secondary = find(text, own, "secondaryAnimation")
		springs = count(text, find(text, secondary, "boneGroups"))
		each(text, find(text, secondary, "colliderGroups") or 0, function(_, _, at)
			colliders = colliders + count(text, find(text, at, "colliders"))
			return false
		end)
		look_at = text_of((value_at(text, find(text, find(text, own, "firstPerson"), "lookAtTypeName"))))
	end
	if expressions > 0 then entries.add_text(avatar, "Expressions", tostring(expressions)) end
	if springs > 0 then entries.add_text(avatar, "Spring bones", plural(springs, "chain", "chains") .. (colliders > 0 and ", " .. plural(colliders, "collider", "colliders") or "")) end
	if look_at then entries.add_text(avatar, "Look-at", look_at) end
	local generator = text_of((value_at(text, find(text, find(text, top, "asset"), "generator"))))
	local exporter = text_of((value_at(text, find(text, own, "exporterVersion"))))
	entries.add_text(avatar, "Exporter", exporter or generator)

	-- The thumbnail: version 1 names an image, version 0 a texture, which names one. Only one that lies in the binary part is taken.
	local image = place_of(f.thumbnailImage)
	if version == 0 then
		local texture = place_of(f.texture)
		image = texture and place_of((value_at(text, find(text, item(text, find(text, top, "textures"), texture), "source"))))
	end
	local picture = image and fields_of((value_at(text, item(text, find(text, top, "images"), image))))
	local view_at = picture and place_of(picture.bufferView)
	local view = view_at and fields_of((value_at(text, item(text, find(text, top, "bufferViews"), view_at))))
	if view and bin and (view.buffer == nil or view.buffer == 0) then
		local at, size = place_of(view.byteOffset == nil and 0 or view.byteOffset), place_of(view.byteLength)
		if at and size and size >= 1 and size <= MOST_ICON and at + size <= bin.size then
			facts.thumbnail = { at = bin.at + at, size = size }
			local kind = (text_of(picture and picture.mimeType) or ""):match("^image/(%w+)$")
			entries.add_text(avatar, "Thumbnail", (kind and kind:upper() .. ", " or "") .. (size < 1000 and size .. " B" or size < 1e6 and ("%.1f kB"):format(size / 1000) or ("%.1f MB"):format(size / 1e6)))
		end
	end
	for _, entry in ipairs(avatar) do out[#out + 1] = entry end
	if #names > 0 then
		local listed = {} --: is(listed, List(String))
		for i, name in ipairs(names) do listed[i] = json.serialize_text(name) end
		out[#out + 1] = entries.create_json_entry("Expression names", "[" .. table.concat(listed, ", ") .. "]")
	end
	if meta_text then out[#out + 1] = entries.create_json_entry("meta", meta_text) end
	return { facts = facts, entries = out, open = { "/0/Permissions" } }
end

local function little(text, at)
	--: is(text, String); is(at, Number)
	--: returns(Number)
	local a, b, c, d = byte(text, at, at + 3)
	return (a or 0) + (b or 0) * 256 + (c or 0) * 65536 + (d or 0) * 16777216
end

M.LOOKED = 2 ^ 23

function M.is_avatar(begins)
	--: is(begins, String)
	--: returns(Boolean)
	if begins:sub(1, 4) ~= "glTF" or begins:sub(17, 20) ~= "JSON" or little(begins, 5) ~= 2 then return false end
	local length = little(begins, 13)
	if 20 + length > #begins then return false end
	local text = begins:sub(21, 20 + length)
	local extensions = find(text, space(text, 1), "extensions")
	return (find(text, extensions, "VRMC_vrm") or find(text, extensions, "VRM")) ~= nil
end

local function read(file, told, is_brief)
	--: is(file, files.File); is(told, results.ResultCallback(Optional(Read))); is(is_brief, Boolean)
	--: returns(results.Operation)
	local steps, size = results.create_operation_sequence(), file.size_bytes
	if not size or size < 20 then
		told(results.success(nil))
		return steps.operation
	end
	steps.set_current_operation(file.read_part({ from_byte = 0, byte_count = 20 }, function(head)
		if head.discriminator ~= "done" then return told(head) end
		local begins = head.value
		if #begins ~= 20 or begins:sub(1, 4) ~= "glTF" or begins:sub(17, 20) ~= "JSON" then return told(results.success(nil)) end
		local length = little(begins, 13)
		if little(begins, 5) ~= 2 then return told(results.success(nil)) end
		if length > size - 20 then return told(results.failed("the file is truncated")) end
		if length > MOST_JSON then return told(results.failed(("its description has %d MiB, more than %d MiB"):format(math.ceil(length / 2 ^ 20), MOST_JSON / 2 ^ 20))) end
		steps.set_current_operation(file.read_part({ from_byte = 20, byte_count = length }, function(got)
			if got.discriminator ~= "done" then return told(got) end
			local text = got.value
			if #text ~= length then return told(results.failed("the file is truncated")) end
			if not json.is_utf8(text) then return told(results.failed("its description isn't UTF-8")) end
			-- The binary part follows: its length, "BIN\0", its bytes. What the file says is longer than the file is cut to the file.
			local function finish(bin)
				--: is(bin, Optional(Range))
				--: returns()
				local worked, found_or_why = pcall(function() return read_json(text, bin, is_brief) or false end)
				if not worked then return told(results.failed(found_or_why)) end
				local found = found_or_why
				told(results.success(found or nil))
			end
			local after = 20 + length
			if is_brief or after + 8 > size then return finish(nil) end
			steps.set_current_operation(file.read_part({ from_byte = after, byte_count = 8 }, function(chunk)
				local begun = chunk.discriminator == "done" and chunk.value or ""
				if #begun ~= 8 or begun:sub(5, 8) ~= "BIN\0" then return finish(nil) end
				finish({ at = after + 8, size = math.min(little(begun, 1), size - after - 8) })
			end))
		end))
	end))
	return steps.operation
end

function M.read(file, _, told)
	--: is(file, files.File); is(told, results.ResultCallback(Optional(Read)))
	--: is(_, Optional(String))
	--: returns(results.Operation)
	return read(file, told, false)
end

function M.read_metadata_json(file, _, told)
	--: is(file, files.File); is(told, results.ResultCallback(Optional(Shown)))
	--: is(_, Optional(String))
	--: returns(results.Operation)
	return read(file, function(found)
		if found.discriminator ~= "done" then return told(found) end
		local own = found.value
		local shown = nil --: is(shown, Optional(Shown))
		if own then shown = { json = entries.serialize_entries(own.entries), open = own.open } end
		told(results.success(shown))
	end, false)
end

function M.icon(file, told)
	--: is(file, files.File); is(told, results.ResultCallback(Optional(String)))
	--: returns(results.Operation)
	local steps = results.create_operation_sequence()
	steps.set_current_operation(read(file, function(found)
		local own = found.discriminator == "done" and found.value or nil
		local range = own and own.facts.thumbnail
		if not range then return told(results.success(nil)) end
		steps.set_current_operation(file.read_part({ from_byte = range.at, byte_count = range.size }, function(got)
			if got.discriminator ~= "done" or #got.value ~= range.size then return told(results.success(nil)) end
			told(results.success(got.value))
		end))
	end, false))
	return steps.operation
end

function M.find_by(others)
	--: is(others, file_finding.PropertyReader)
	--: returns(file_finding.PropertyReader)
	local function read_properties(file, name, told)
		--: is(file, files.File); is(name, Optional(String)); is(told, results.ResultCallback(Optional(List(property.Property))))
		if not name or not M.is_named(name) then return others.read_properties(file, name, told) end
		return read(file, function(found)
			-- Without them, the file can still be found by its name.
			if found.discriminator == "failed" then return told(results.success(nil)) end
			if found.discriminator ~= "done" then return told(found) end
			local own = found.value
			if not own then return told(results.success(nil)) end
			local out = { { discriminator = "text", name = "format", text = "VRM" } } --: is(out, List(property.Property))
			local function add(key, text)
				--: is(key, String); is(text, Optional(String))
				--: returns()
				-- Not in the middle of a character.
				if text and #text > MOST_TO_FIND then text = text:sub(1, MOST_TO_FIND):gsub("[\192-\255]?[\128-\191]*$", "") end
				if text then out[#out + 1] = { discriminator = "text", name = key, text = text } end
			end
			add(property.names.title, own.facts.name)
			for _, author in ipairs(own.facts.authors) do add("author", author) end
			add("version", own.facts.model_version)
			told(results.success(out))
		end, true)
	end
	--: is(read_properties, file_finding.ReadPropertiesFunction)
	local own = { reader_version = others.reader_version .. ", " .. VERSION, read_properties = read_properties } --: is(own, file_finding.PropertyReader)
	return own
end

return M
