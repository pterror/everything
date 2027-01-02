-- Reads what a file had in the last commit out of the files of a Git repository: gitrepository-layout(5), gitformat-pack(5). Nothing is written, and no `git` runs.
--
--   git_objects.committed(source, decoder, path, known, most) -> found, or raises why it can't be read. path: of the file in the repository, with "/". known: the id that was found before, or ""
--     found: { discriminator = "text", id, bytes }, { discriminator = "same" } if the id is the known one, or { discriminator = "none", why }
--     decoder() -> push(data, emit), of a new decoder of inflate. most: how many bytes an object may have
--   Source: read(name, from, count) -> fewer bytes than count only at the end; nil if there is no such file. list(name) -> the names in a folder, or nil. name: in the repository's folder, such as
--     "objects/pack/pack-1.idx". Both only return once it's there
--
-- Not read: references in reftables, objects of other repositories (objects/info/alternates), and version 1 of pack indexes, which Git hasn't written by itself since 2007. Then there is nothing to compare with.
-- Checksums aren't compared, as a wrong text only leads to wrong marks.
local hash = require("web.hash")
local bit = require("bit")

local M = {}

local Source = {} --: is_interface(Source)
function Source.read(file_path, byte_offset, byte_count)
	--: is(file_path, String); is(byte_offset, Number); is(byte_count, Number)
	--: returns(Optional(String))
end
function Source.list(folder_path)
	--: is(folder_path, String)
	--: returns(Optional(List(String)))
end
--: Push = Function({ String, Function({ String }, {}) }, { Optional(Boolean), Optional(String) })
--: Decoder = Function({}, { Push })
--: Found = OneOf({ discriminator = "text", id = String, bytes = String }, { discriminator = "same" }, { discriminator = "none", why = String })
--: Object = { kind = String, bytes = String }
-- fan: how many objects have an id that begins with at most that byte. count: of all.
--: Pack = { name = String, fan = String, count = Number }

local KINDS = { "commit", "tree", "blob", "tag" }
-- The entries of packs that only say how an object differs from another one: from one so many bytes before it, or from one with that id.
local BEFORE, BY_ID = 6, 7
-- FIRST, PIECE: bytes read at once of an object. SMALL: of HEAD and the like. LONGEST_CHAIN: Git makes chains of at most 4095 differences.
local FIRST, PIECE, SMALL, REFS, LONGEST_CHAIN, DEEPEST_REF = 4096, 65536, 4096, 2 ^ 24, 4095, 5
local FAN_AT, IDS_AT = 8, 8 + 1024

local function number(text, at)
	--: is(text, String); is(at, Number)
	--: returns(Number)
	local a, b, c, d = text:byte(at + 1, at + 4)
	if not d then error("an index ends too early", 0) end
	return (a or 0) * 2 ^ 24 + (b or 0) * 2 ^ 16 + (c or 0) * 256 + d
end
local function hex(bytes)
	--: is(bytes, String)
	--: returns(String)
	return (hash.hex_from_bytes(bytes))
end
local function binary(text)
	--: is(text, String)
	--: returns(String)
	return (hash.bytes_from_hex(text))
end
local function is_id(text)
	--: is(text, String)
	--: returns(Boolean)
	return (#text == 40 or #text == 64) and not text:find("%X")
end

-- What a difference makes of the bytes that it's for.
local function patched(before, delta, most)
	--: is(before, String); is(delta, String); is(most, Number)
	--: returns(String)
	local at = 1
	local function size()
		--: returns(Number)
		local value, by = 0, 1
		while true do
			local byte = delta:byte(at)
			if not byte then error("a difference ends too early", 0) end
			at, value, by = at + 1, value + byte % 128 * by, by * 128
			if byte < 128 then return value end
		end
	end
	local from, to = size(), size()
	if from ~= #before or to > most then error(to > most and "it's too large" or "a difference is for another object", 0) end
	local out, made = {}, 0 --: is(out, List(String))
	while at <= #delta do
		local what, piece = delta:byte(at) or 0, ""
		at = at + 1
		if what >= 128 then
			local place, count = 0, 0
			for i = 0, 6 do
				if bit.band(what, bit.lshift(1, i)) ~= 0 then
					local byte = delta:byte(at) or 0
					at = at + 1
					if i < 4 then place = place + byte * 256 ^ i else count = count + byte * 256 ^ (i - 4) end
				end
			end
			if count == 0 then count = 65536 end
			piece = before:sub(place + 1, place + count)
			if #piece ~= count then error("a difference takes more than there is", 0) end
		else
			piece = delta:sub(at, at + what - 1)
			at = at + what
			if what == 0 or #piece ~= what then error("a difference is broken", 0) end
		end
		out[#out + 1], made = piece, made + #piece
		if made > to then error("a difference makes more than it says", 0) end
	end
	if made ~= to then error("a difference makes less than it says", 0) end
	return table.concat(out)
end

function M.committed(source, decoder, path, known, most)
	--: is(source, Source); is(decoder, Decoder); is(path, String); is(known, String); is(most, Number)
	--: returns(Found)
	local packs = nil --: is(packs, Optional(List(Pack)))

	-- Unpacks what begins at a byte of a file, up to `size` bytes, or all of it if that's nil. begins: what was read from there already.
	local function unpacked(name, at, begins, size)
		--: is(name, String); is(at, Number); is(begins, String); is(size, Optional(Number))
		--: returns(String)
		local own, out, made, piece = decoder(), {}, 0, begins --: is(out, List(String))
		if size and size > most then error("it's too large", 0) end
		while true do
			local ok, why = own(piece, function(part)
				out[#out + 1], made = part, made + #part
				if made > (size or most + 64) then error("it's larger than it says", 0) end
			end)
			-- In a pack, the next object follows, which isn't a part of this.
			if size and made == size then break end
			if not ok then error(why or "", 0) end
			at = at + #piece
			piece = source.read(name, at, PIECE) or ""
			if piece == "" then break end
		end
		if size and made ~= size then error("an object ends too early", 0) end
		return table.concat(out)
	end

	local function loose(id)
		--: is(id, String)
		--: returns(Optional(Object))
		local name = "objects/" .. id:sub(1, 2) .. "/" .. id:sub(3)
		local begins = source.read(name, 0, PIECE)
		if not begins then return nil end
		local all = unpacked(name, 0, begins, nil)
		local kind, size, at = all:match("^(%l+) (%d+)%z()")
		if not kind or not at or #all - at + 1 ~= tonumber(size) then error("an object is broken", 0) end
		local own = { kind = kind, bytes = all:sub(at) } --: is(own, Object)
		return own
	end

	local function all_packs()
		--: returns(List(Pack))
		local all = packs
		if all then return all end
		all = {} --: is(all, List(Pack))
		for _, one in ipairs(source.list("objects/pack") or {}) do
			local name = one:match("^(pack%-%x+)%.idx$")
			local begins = name and source.read("objects/pack/" .. one, 0, IDS_AT)
			if name and begins and #begins == IDS_AT and begins:sub(1, 8) == "\255tOc\0\0\0\2" then
				all[#all + 1] = { name = "objects/pack/" .. name, fan = begins:sub(FAN_AT + 1), count = number(begins, IDS_AT - 4) }
			end
		end
		packs = all
		return all
	end

	-- Where in a pack an object is.
	local function place_in(pack, id)
		--: is(pack, Pack); is(id, String)
		--: returns(Optional(Number))
		local index, wide = pack.name .. ".idx", #id
		local first = id:byte() or 0
		local low, high = first > 0 and number(pack.fan, (first - 1) * 4) or 0, number(pack.fan, first * 4)
		while low < high do
			-- A few at once, so that the last steps need no more reading.
			local from = high - low <= 128 and low or math.floor((low + high) / 2)
			local count = math.min(high - from, high - low <= 128 and 128 or 1)
			local some = source.read(index, IDS_AT + from * wide, count * wide) or ""
			if #some ~= count * wide then error("an index ends too early", 0) end
			local found = nil --: is(found, Optional(Number))
			for i = 0, count - 1 do if some:sub(i * wide + 1, (i + 1) * wide) == id then found = from + i end end
			if found then
				-- After all ids, four bytes for each with a checksum, and then the places.
				local places = IDS_AT + pack.count * (wide + 4)
				local place = number(source.read(index, places + found * 4, 4) or "", 0)
				if place < 2 ^ 31 then return place end
				local long = source.read(index, places + pack.count * 4 + (place - 2 ^ 31) * 8, 8) or ""
				return number(long, 0) * 2 ^ 32 + number(long, 4)
			end
			if count > 1 or high - low <= 128 then return nil end
			if some < id then low = from + 1 else high = from end
		end
		return nil
	end

	local function find(id)
		--: is(id, String)
		--: returns(Optional(Pack), Number)
		local wanted, all = binary(id), all_packs()
		for i, pack in ipairs(all) do
			local place = place_in(pack, wanted)
			if place then
				-- What belongs together is mostly in the same one.
				table.remove(all, i)
				table.insert(all, 1, pack)
				return pack, place
			end
		end
		return nil, 0
	end

	local function packed(pack, place, wide)
		--: is(pack, Pack); is(place, Number); is(wide, Number)
		--: returns(Object)
		local name, deltas = pack.name .. ".pack", {} --: is(deltas, List(String))
		while #deltas <= LONGEST_CHAIN do
			local begins = source.read(name, place, FIRST) or ""
			local at = 1
			local function byte()
				--: returns(Number)
				local one = begins:byte(at)
				if not one then error("a pack ends too early", 0) end
				at = at + 1
				return one
			end
			local one = byte()
			local kind, size, by = math.floor(one / 16) % 8, one % 16, 16
			while one >= 128 do
				one = byte()
				size, by = size + one % 128 * by, by * 128
			end
			if kind == BEFORE then
				one = byte()
				local back = one % 128
				while one >= 128 do
					one = byte()
					back = (back + 1) * 128 + one % 128
				end
				if back == 0 or back > place then error("a pack is broken", 0) end
				deltas[#deltas + 1] = unpacked(name, place + at - 1, begins:sub(at), size)
				place = place - back
			elseif kind == BY_ID then
				local id = begins:sub(at, at + wide - 1)
				deltas[#deltas + 1] = unpacked(name, place + at - 1 + wide, begins:sub(at + wide), size)
				local other = place_in(pack, id)
				if not other then error("a pack is incomplete", 0) end
				place = other
			else
				local what = KINDS[kind]
				if not what then error("a pack is broken", 0) end
				local bytes = unpacked(name, place + at - 1, begins:sub(at), size)
				for i = #deltas, 1, -1 do bytes = patched(bytes, deltas[i] or "", most) end
				local own = { kind = what, bytes = bytes } --: is(own, Object)
				return own
			end
		end
		error("a pack has a chain without an end", 0)
	end

	local function object(id, kind)
		--: is(id, String); is(kind, String)
		--: returns(String)
		local own = loose(id)
		if not own then
			local pack, place = find(id)
			if pack then own = packed(pack, place, #id / 2) end
		end
		if not own then error("an object is missing", 0) end
		if own.kind ~= kind then error("an object is of another kind", 0) end
		return own.bytes
	end

	-- The commit that HEAD leads to; nil: there is none yet.
	local function head()
		--: returns(Optional(String))
		local name = "HEAD"
		for _ = 1, DEEPEST_REF do
			local said = (source.read(name, 0, SMALL) or ""):match("^[^\r\n]*") or ""
			if is_id(said) then return said end
			local other = said:match("^ref: *(refs/.+)$")
			if other then name = other
			else
				local wanted, all = name, source.read("packed-refs", 0, REFS) or ""
				for id, one in all:gmatch("(%x+) ([^\r\n]+)") do if one == wanted and is_id(id) then return id end end
				return nil
			end
		end
		return nil
	end

	local commit = head()
	if not commit then return { discriminator = "none", why = "there is no commit" } end
	local id = object(commit, "commit"):match("^tree (%x+)\n")
	if not id or not is_id(id) then error("a commit is broken", 0) end
	local wide, names = #id / 2, {} --: is(names, List(String))
	for one in path:gmatch("[^/]+") do names[#names + 1] = one end
	for i, name in ipairs(names) do
		local tree, at, found, mode = object(id, "tree"), 1, nil, ""
		--: is(found, Optional(String)); is(mode, String)
		while at <= #tree and not found do
			local own_mode, own_name, after = tree:match("^(%d+) ([^%z]+)%z()", at)
			if not own_mode or not own_name or not after then error("a folder is broken", 0) end
			if own_name == name then found, mode = tree:sub(after, after + wide - 1), own_mode end
			at = after + wide
		end
		-- 100: of a file. Links and other repositories (120, 160) aren't followed.
		local is_right = i == #names and mode:sub(1, 3) == "100" or i < #names and mode == "40000"
		if not found or not is_right then return { discriminator = "none", why = "it isn't in the last commit" } end
		id = hex(found)
	end
	if id == known then return { discriminator = "same" } end
	local bytes = object(id, "blob")
	-- Git LFS keeps only a note about the file there.
	if #bytes < 1024 and bytes:find("version https://git-lfs", 1, true) == 1 then return { discriminator = "none", why = "Git LFS keeps its content elsewhere" } end
	return { discriminator = "text", id = id, bytes = bytes }
end

M.Source = Source
return M
