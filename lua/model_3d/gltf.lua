-- Reads glTF 2.0 (https://registry.khronos.org/glTF/specs/2.0/glTF-2.0.html), as a `.glb` or a `.gltf`, into a Scene.
-- The file comes from strangers: every index, offset, count and length in it is checked before it's used, and nothing
-- here calls itself, so no file decides how deep the stack gets.
--
--   gltf.read(source, most_made) -> Scene, or nil and why not, as a sentence for the user.
--     source: { size, read(at, count) }: the file. read gives exactly `count` bytes from byte `at` (from 0), or nil.
--       Only the JSON is read, and the bytes of what has to be made (below); never the geometry as a whole.
--     most_made: how many bytes the buffers that are "made" may have together, instead of MOST_MADE
--   gltf.make_source(bytes) -> a source for a file that is in memory
--
-- No other file is read and nothing is fetched. A buffer or image in another file is in the Scene with its checked
-- name (scene.Buffer), and whoever has the folder reads it. A file can be shorter than the Scene says:
-- scene.check_primitive compares with the bytes that are really there.
--
-- A View points into the file's own bytes wherever they can be used as they are. Bytes are made for `data:` URIs,
-- for sparse accessors, for accessors without a buffer view (zeros), and for accessors that don't start at a multiple
-- of the size of their numbers.
--
-- A part that is damaged (an accessor out of range, a primitive of a wrong type, a material) is left out, named in
-- `lacks`, and the rest is kept. The file as a whole is refused if it isn't glTF 2, or needs an extension that isn't read here.
--   read: KHR_mesh_quantization, KHR_texture_transform, KHR_materials_unlit; of KHR_materials_pbrSpecularGlossiness the
--     diffuse color and texture; EXT_texture_webp and EXT_texture_avif as images like any other
--   KHR_draco_mesh_compression, EXT_meshopt_compression: only what the file also has uncompressed
--   KHR_texture_basisu: those textures are missing
--   VRM (https://github.com/vrm-c/vrm-specification), an avatar in a binary glTF: version 0 has `VRM`, whose model faces -Z, and version 1
--     `VRMC_vrm`, whose model faces +Z. An MToon material (VRMC_materials_mtoon, or "VRM/MToon" in materialProperties of version 0) is
--     shown in its base color without light, the stand-in that its specification allows; the shade color, rim and outline aren't drawn.
--     Expressions, spring bones, look-at and constraints move nothing here. model_3d.vrm reads what such a file says about itself
-- Morph targets, skins and animations are in the Scene as data. The number types of KHR_mesh_quantization are taken
-- whether or not the file declares the extension, as a View describes them either way.
--
-- Indices of vertices and positions aren't looked at here: scene.check_primitive does that where the bytes are.
local hash = require("web.hash")
local json = require("web.json")
local percent = require("web.percent_encoding")
local scenes = require("model_3d.scene")
local vrm_avatar_behavior = require("model_3d.vrm_avatar_behavior")

local M = {}

local byte, floor = string.byte, math.floor

--: local Json = json.Json
local Source = {} --: is_interface(Source)
Source.size = {} --: is_interface_field(Source.size, Number)
function Source.read(first_byte_offset, byte_count)
	--: is(first_byte_offset, Number)
	--: is(byte_count, Number)
	--: returns(Optional(String))
end
--: Range = { at = Number, size = Number }
--: Container = { text = String, bin = Optional(Range) }
--: BufferView = { buffer = Number, at = Number, size = Number, stride = Optional(Number) }
-- Which accessors something takes. kinds: for each kind of number "plain", "normalized" or "either".
--: Rule = { parts = Map(Number, Boolean), kinds = Map(String, String) }

-- Bytes (256 MiB).
local MOST_MADE = 2 ^ 28
local MOST_WHOLE = 2 ^ 53

local NOT_GLTF = "Can't read this model: not a valid glTF file."
local INCOMPLETE = "Can't read this model: the file is truncated."

local EMPTY = {}
--: is(EMPTY, Map(String, Json))
local NONE = {}
--: is(NONE, List(Json))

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
	if type(value) == "string" then return value end
	return nil
end

-- json.read gives only finite numbers.
local function number_of(value)
	--: is(value, Optional(Json))
	--: returns(Optional(Number))
	if type(value) == "number" then return value end
	return nil
end

-- A count, an offset or a length.
local function whole_of(value)
	--: is(value, Optional(Json))
	--: returns(Optional(Number))
	if type(value) == "number" and value >= 0 and value < MOST_WHOLE and value % 1 == 0 then return value end
	return nil
end

-- These three: `default` if the field is missing, and nil if it's there and wrong.
local function whole_or(value, default)
	--: is(value, Optional(Json))
	--: is(default, Number)
	--: returns(Optional(Number))
	if value == nil then return default end
	return whole_of(value)
end

local function number_or(value, default)
	--: is(value, Optional(Json))
	--: is(default, Number)
	--: returns(Optional(Number))
	if value == nil then return default end
	return number_of(value)
end

local function numbers_or(value, count, default)
	--: is(value, Optional(Json))
	--: is(count, Number)
	--: is(default, List(Number))
	--: returns(Optional(List(Number)))
	if value == nil then return default end
	local items = items_of(value)
	if not items or #items ~= count then return nil end
	local numbers = {}
	--: is(numbers, List(Number))
	for index, item in ipairs(items) do
		if type(item) ~= "number" then return nil end
		numbers[index] = item
	end
	return numbers
end

-- The place in a list of `count` items that a glTF index names, counted from 1.
local function index_of(value, count)
	--: is(value, Optional(Json))
	--: is(count, Number)
	--: returns(Optional(Number))
	local index = whole_of(value)
	if index and index < count then return index + 1 end
	return nil
end

local function name_of(fields)
	--: is(fields, Map(String, Json))
	--: returns(String)
	return text_of(fields.name) or ""
end

-- An unsigned little-endian number of `size` bytes, `at` bytes into a text.
local function number_at(text, at, size)
	--: is(text, String)
	--: is(at, Number)
	--: is(size, Number)
	--: returns(Number)
	local a, b, c, d = byte(text, at + 1, at + size)
	return (a or 0) + (b or 0) * 256 + (c or 0) * 65536 + (d or 0) * 16777216
end

-- The names of folders and a file that a relative URI leads through, or nil if it leads anywhere else than below
-- the folder it starts from: another scheme, a root, a drive, "..". Also nil for what no file is named on some system.
-- "?" and "#" are taken as letters of a name, since files are written with such names and it's no way out.
local function check_name(address)
	--: is(address, String)
	--: returns(Optional(List(String)))
	if address:find("^%a[%w+.-]*:") then return nil end
	local decoded = percent.decode(address)
	if decoded == "" or decoded:find("[%z\\]") or decoded:find("^/") or decoded:find("^%a[%w+.-]*:") then return nil end
	local names = {}
	--: is(names, List(String))
	for name in (decoded .. "/"):gmatch("([^/]*)/") do
		if name == "" or name == "." or name == ".." then return nil end
		names[#names + 1] = name
	end
	return names
end

-- The bytes of a `data:` URI (RFC 2397), or nil if it isn't one.
local function decode_data(address)
	--: is(address, String)
	--: returns(Optional(String))
	if address:sub(1, 5):lower() ~= "data:" then return nil end
	local comma = address:find(",", 1, true)
	if not comma then return nil end
	if address:sub(6, comma - 1):lower():find(";base64$") then return hash.bytes_from_base64(address:sub(comma + 1)) end
	return percent.decode(address:sub(comma + 1))
end

local function is_data(address)
	--: is(address, String)
	--: returns(Boolean)
	return address:sub(1, 5):lower() == "data:"
end

-- The JSON of a file, and where the binary chunk of a `.glb` lies.
local function open(source)
	--: is(source, Source)
	--: returns(Optional(Container), Optional(String))
	local size = source.size
	if not (size >= 0 and size < MOST_WHOLE and size % 1 == 0) then return nil, NOT_GLTF end
	local head = size >= 12 and source.read(0, 12) or nil
	if not head or #head ~= 12 or head:sub(1, 4) ~= "glTF" then
		local text = source.read(0, size)
		if not text or #text ~= size then return nil, INCOMPLETE end
		-- A byte order mark, which the specification allows readers to pass over.
		if text:sub(1, 3) == "\239\187\191" then text = text:sub(4) end
		return { text = text, bin = nil }, nil
	end
	local version, length = number_at(head, 4, 4), number_at(head, 8, 4)
	if version ~= 2 then
		-- A text that happens to begin with these four letters has no version that anybody would recognize.
		if version == 0 or version > 99 then return nil, NOT_GLTF end
		return nil, ("Can't show this model: glTF version %d isn't supported, only version 2."):format(version)
	end
	if length > size or length < 20 then return nil, INCOMPLETE end
	local first = source.read(12, 8)
	if not first or #first ~= 8 then return nil, INCOMPLETE end
	local described = number_at(first, 0, 4)
	-- "JSON", which has to be the first chunk.
	if number_at(first, 4, 4) ~= 0x4E4F534A then return nil, NOT_GLTF end
	if described > length - 20 then return nil, INCOMPLETE end
	local text = source.read(20, described)
	if not text or #text ~= described then return nil, INCOMPLETE end
	local bin = nil --: is(bin, Optional(Range))
	-- Chunks start at multiples of 4. The binary chunk is the second one, if there is one.
	local second_at = 20 + described + (-described) % 4
	if second_at + 8 <= length then
		local second = source.read(second_at, 8)
		if not second or #second ~= 8 then return nil, INCOMPLETE end
		-- "BIN\0"
		if number_at(second, 4, 4) == 0x004E4942 then
			local bin_size = number_at(second, 0, 4)
			if bin_size > length - second_at - 8 then return nil, INCOMPLETE end
			bin = { at = second_at + 8, size = bin_size }
		end
	end
	return { text = text, bin = bin }, nil
end

-- glTF's numbers for the types of components (specification, 3.6.2.2).
local KINDS = { [5120] = "int8", [5121] = "uint8", [5122] = "int16", [5123] = "uint16", [5125] = "uint32", [5126] = "float32" }
--: is(KINDS, Map(Number, String))
-- Matrices of 2 and 3 columns are left out: nothing that is read here takes them.
local PARTS = { SCALAR = 1, VEC2 = 2, VEC3 = 3, VEC4 = 4, MAT4 = 16 }
--: is(PARTS, Map(String, Number))
local MODES = { [0] = "points", "lines", "line_loop", "line_strip", "triangles", "triangle_strip", "triangle_fan" }
--: is(MODES, Map(Number, String))
local WRAPS = { [33071] = "clamp", [33648] = "mirror", [10497] = "repeat" }
--: is(WRAPS, Map(Number, String))
local MAGNIFY = { [9728] = "nearest", [9729] = "linear" }
--: is(MAGNIFY, Map(Number, String))
-- How a texture is read when it's shown smaller, and how between its smaller levels.
local MINIFY = { [9728] = { "nearest" }, [9729] = { "linear" }, [9984] = { "nearest", "nearest" }, [9985] = { "linear", "nearest" },
	[9986] = { "nearest", "linear" }, [9987] = { "linear", "linear" } }
--: is(MINIFY, Map(Number, List(String)))
local ALPHA_MODES = { OPAQUE = "opaque", MASK = "mask", BLEND = "blend" }
--: is(ALPHA_MODES, Map(String, String))
local INTERPOLATIONS = { LINEAR = "linear", STEP = "step", CUBICSPLINE = "cubic" }
--: is(INTERPOLATIONS, Map(String, String))

local function rule(parts, kinds)
	--: is(parts, List(Number))
	--: is(kinds, Map(String, String))
	--: returns(Rule)
	local allowed = {}
	--: is(allowed, Map(Number, Boolean))
	for _, count in ipairs(parts) do allowed[count] = true end
	return { parts = allowed, kinds = kinds }
end

-- What the specification's tables allow (3.7.2.1 for attributes, 3.7.2.2 for morph targets, 3.11 for animations),
-- together with what KHR_mesh_quantization adds to them. By the name without the number of its set.
local ATTRIBUTES = {
	POSITION = rule({ 3 }, { float32 = "plain", int8 = "either", uint8 = "either", int16 = "either", uint16 = "either" }),
	NORMAL = rule({ 3 }, { float32 = "plain", int8 = "normalized", int16 = "normalized" }),
	TANGENT = rule({ 4 }, { float32 = "plain", int8 = "normalized", int16 = "normalized" }),
	TEXCOORD = rule({ 2 }, { float32 = "plain", int8 = "either", uint8 = "either", int16 = "either", uint16 = "either" }),
	COLOR = rule({ 3, 4 }, { float32 = "plain", uint8 = "normalized", uint16 = "normalized" }),
	JOINTS = rule({ 4 }, { uint8 = "plain", uint16 = "plain" }),
	WEIGHTS = rule({ 4 }, { float32 = "plain", uint8 = "normalized", uint16 = "normalized" }),
}
--: is(ATTRIBUTES, Map(String, Rule))
local TARGETS = {
	POSITION = rule({ 3 }, { float32 = "plain", int8 = "either", int16 = "either" }),
	NORMAL = rule({ 3 }, { float32 = "plain", int8 = "normalized", int16 = "normalized" }),
	TANGENT = rule({ 3 }, { float32 = "plain", int8 = "normalized", int16 = "normalized" }),
	TEXCOORD = rule({ 2 }, { float32 = "plain", int8 = "either", int16 = "either", uint8 = "normalized", uint16 = "normalized" }),
	COLOR = rule({ 3, 4 }, { float32 = "plain", int8 = "normalized", int16 = "normalized", uint8 = "normalized", uint16 = "normalized" }),
}
--: is(TARGETS, Map(String, Rule))
-- Which of them come in numbered sets.
local NUMBERED = { TEXCOORD = true, COLOR = true, JOINTS = true, WEIGHTS = true }
--: is(NUMBERED, Map(String, Boolean))
local INDICES = rule({ 1 }, { uint8 = "plain", uint16 = "plain", uint32 = "plain" })
local MATRICES = rule({ 16 }, { float32 = "plain" })
local TIMES = rule({ 1 }, { float32 = "plain" })
local PATHS = {
	translation = rule({ 3 }, { float32 = "plain" }),
	scale = rule({ 3 }, { float32 = "plain" }),
	rotation = rule({ 4 }, { float32 = "plain", int8 = "normalized", uint8 = "normalized", int16 = "normalized", uint16 = "normalized" }),
	weights = rule({ 1 }, { float32 = "plain", int8 = "normalized", uint8 = "normalized", int16 = "normalized", uint16 = "normalized" }),
}
--: is(PATHS, Map(String, Rule))

-- The Scene's name of an attribute and its rule, or nil for one that isn't read, such as an application's own.
local function find_attribute(name, rules)
	--: is(name, String)
	--: is(rules, Map(String, Rule))
	--: returns(Optional(String), Optional(Rule))
	local found = rules[name]
	if found and not NUMBERED[name] then return name:lower(), found end
	local set, number = name:match("^(%u+)_(%d+)$")
	if not set or not number or (#number > 1 and number:sub(1, 1) == "0") then return nil, nil end
	found = rules[set]
	if found and NUMBERED[set] then return set:lower() .. "_" .. number, found end
	return nil, nil
end

-- The texts for `lacks`: for one part, and for several, after their number.
local TEXTS = {
	damaged = { "1 part skipped: invalid data.", " parts skipped: invalid data." },
	outside = { "1 part skipped: its data is outside the file's folder.",
		" parts skipped: their data is outside the file's folder." },
	texture_outside = { "1 texture not loaded: outside the file's folder.", " textures not loaded: outside the file's folder." },
	draco = { "1 primitive skipped: Draco compression isn't supported.",
		" primitives skipped: Draco compression isn't supported." },
	meshopt = { "1 primitive skipped: meshopt compression isn't supported.",
		" primitives skipped: meshopt compression isn't supported." },
	ktx2 = { "1 texture not loaded: KTX2 isn't supported.", " textures not loaded: KTX2 isn't supported." },
	separate = { "1 part skipped: sparse or unaligned accessors in a separate buffer file aren't supported.",
		" parts skipped: sparse or unaligned accessors in a separate buffer file aren't supported." },
	large = { "1 part skipped: too large.", " parts skipped: too large." },
}
--: is(TEXTS, Map(String, List(String)))

-- Extensions that are read, or that only say how a model moves, so that a still one loses nothing without them.
local READ = { KHR_mesh_quantization = true, KHR_texture_transform = true, KHR_materials_unlit = true, VRM = true, VRMC_vrm = true,
	VRMC_materials_mtoon = true, VRMC_springBone = true, VRMC_springBone_extended_collider = true, VRMC_node_constraint = true,
	VRMC_materials_hdr_emissiveMultiplier = true }
--: is(READ, Map(String, Boolean))
-- Those where each missing part or texture gets a notice.
local SAID_BY_PART = { KHR_draco_mesh_compression = true, EXT_meshopt_compression = true, KHR_texture_basisu = true, EXT_texture_webp = true,
	EXT_texture_avif = true }
--: is(SAID_BY_PART, Map(String, Boolean))
local SAID = {
	KHR_materials_pbrSpecularGlossiness = "Specular-glossiness materials are approximated.",
	EXT_mesh_gpu_instancing = "Instanced meshes are shown once.",
}
--: is(SAID, Map(String, String))
local SAID_MINOR = { KHR_lights_punctual = "The file's lights are ignored." }
--: is(SAID_MINOR, Map(String, String))

-- A name from the file, for a message: without control characters and not longer than a line.
local function quote(name)
	--: is(name, String)
	--: returns(String)
	local clean = name:gsub("[%z\1-\31\127]", "")
	if #clean > 80 then
		-- Not in the middle of a character of several bytes.
		local last = 80
		while last > 0 and (byte(clean, last + 1) or 0) >= 0x80 and (byte(clean, last + 1) or 0) < 0xC0 do last = last - 1 end
		clean = clean:sub(1, last) .. "…"
	end
	return "“" .. clean .. "”"
end

local function build(root, source, bin, most_made)
	--: is(root, Map(String, Json))
	--: is(source, Source)
	--: is(bin, Optional(Range))
	--: is(most_made, Number)
	--: returns(scenes.Scene)

	local counts, details, kinds = {}, {}, {}
	--: is(counts, Map(String, Number))
	--: is(details, Map(String, List(String)))
	--: is(kinds, List(String))
	local function lack(kind, detail)
		--: is(kind, String)
		--: is(detail, String)
		--: returns()
		local list = details[kind] or {}
		if #list == 0 then kinds[#kinds + 1] = kind end
		counts[kind] = (counts[kind] or 0) + 1
		list[#list + 1] = detail
		details[kind] = list
	end
	local lacks = {}
	--: is(lacks, List(scenes.SceneWarning))

	-- Buffers. A problem is the kind of lack that everything in the buffer has.
	local file_buffers = items_of(root.buffers) or NONE
	local buffers, buffer_at, buffer_problem, made_left = {}, {}, {}, most_made
	--: is(buffers, List(scenes.Buffer))
	--: is(buffer_at, Map(Number, Number))
	--: is(buffer_problem, Map(Number, String))
	local function make(bytes)
		--: is(bytes, String)
		--: returns(Number)
		made_left = made_left - #bytes
		buffers[#buffers + 1] = { from = "made", at = 0, size = #bytes, name = nil, bytes = bytes }
		return #buffers
	end
	for position, raw in ipairs(file_buffers) do
		local fields = fields_of(raw)
		local size = fields and whole_of(fields.byteLength)
		local address = fields and fields.uri
		if not fields or not size or size < 1 then
			buffer_problem[position] = "damaged"
		elseif address == nil then
			local extensions = fields_of(fields.extensions)
			local meshopt = extensions and fields_of(extensions.EXT_meshopt_compression)
			if position == 1 and bin and size <= bin.size then
				buffers[#buffers + 1] = { from = "file", at = bin.at, size = size, name = nil, bytes = nil }
				buffer_at[position] = #buffers
			elseif meshopt and meshopt.fallback == true then
				buffer_problem[position] = "meshopt"
			else
				buffer_problem[position] = "damaged"
			end
		elseif type(address) ~= "string" then
			buffer_problem[position] = "damaged"
		elseif is_data(address) then
			local bytes = decode_data(address)
			if not bytes or #bytes < size then
				buffer_problem[position] = "damaged"
			elseif size > made_left then
				buffer_problem[position] = "large"
			else
				buffer_at[position] = make(#bytes == size and bytes or bytes:sub(1, size))
			end
		else
			local name = check_name(address)
			if name then
				buffers[#buffers + 1] = { from = "beside", at = 0, size = size, name = name, bytes = nil }
				buffer_at[position] = #buffers
			else
				buffer_problem[position] = "outside"
			end
		end
	end

	local file_views = items_of(root.bufferViews) or NONE
	-- A buffer view, or nil, the kind of lack and what is wrong.
	local function read_buffer_view(value)
		--: is(value, Optional(Json))
		--: returns(Optional(BufferView), String, String)
		local position = index_of(value, #file_views)
		local fields = fields_of(position and file_views[position] or nil)
		if not fields then return nil, "damaged", "a buffer view that doesn't exist" end
		local in_file = index_of(fields.buffer, #file_buffers)
		if not in_file then return nil, "damaged", "a buffer that doesn't exist" end
		local index = buffer_at[in_file]
		local buffer = index and buffers[index]
		if not index or not buffer then return nil, buffer_problem[in_file] or "damaged", "a buffer that can't be used" end
		local at, size = whole_or(fields.byteOffset, 0), whole_of(fields.byteLength)
		if not at or not size or size < 1 or at > buffer.size or size > buffer.size - at then
			return nil, "damaged", "a buffer view that reaches beyond its buffer"
		end
		local stride = nil --: is(stride, Optional(Number))
		if fields.byteStride ~= nil then
			stride = whole_of(fields.byteStride)
			if not stride or stride < 1 then return nil, "damaged", "a buffer view with a wrong stride" end
		end
		return { buffer = index, at = at, size = size, stride = stride }, "", ""
	end

	-- Bytes of a buffer that this process can read, or nil.
	local function read_bytes(index, at, count)
		--: is(index, Number)
		--: is(at, Number)
		--: is(count, Number)
		--: returns(Optional(String))
		local buffer = buffers[index]
		if not buffer then return nil end
		if buffer.from == "made" then
			local bytes = buffer.bytes
			return bytes and bytes:sub(at + 1, at + count)
		elseif buffer.from == "file" then
			local bytes = source.read(buffer.at + at, count)
			if bytes and #bytes == count then return bytes end
		end
		return nil
	end

	local function is_beside(index)
		--: is(index, Number)
		--: returns(Boolean)
		local buffer = buffers[index]
		return buffer ~= nil and buffer.from == "beside"
	end

	-- The bytes of an accessor with those elements replaced that its sparse part names (specification, 3.6.2.3).
	-- base: `count` elements of `element` bytes, `stride` bytes apart. Or nil, the kind of lack and what is wrong.
	local function replace_sparse(base, sparse, count, stride, element)
		--: is(base, String)
		--: is(sparse, Optional(Json))
		--: is(count, Number)
		--: is(stride, Number)
		--: is(element, Number)
		--: returns(Optional(String), String, String)
		local fields = fields_of(sparse)
		local indices, values = fields_of(fields and fields.indices or nil), fields_of(fields and fields.values or nil)
		local changes = fields and whole_of(fields.count)
		if not indices or not values or not changes or changes < 1 or changes > count then
			return nil, "damaged", "a sparse accessor with a wrong count"
		end
		local kind = KINDS[number_of(indices.componentType) or 0]
		if kind ~= "uint8" and kind ~= "uint16" and kind ~= "uint32" then return nil, "damaged", "sparse indices of a wrong type" end
		local index_size = scenes.measure_component(kind or "") or 1
		local index_view, index_kind, index_why = read_buffer_view(indices.bufferView)
		if not index_view then return nil, index_kind, index_why end
		local value_view, value_kind, value_why = read_buffer_view(values.bufferView)
		if not value_view then return nil, value_kind, value_why end
		local index_at, value_at = whole_or(indices.byteOffset, 0), whole_or(values.byteOffset, 0)
		if not index_at or not value_at or index_at > index_view.size or changes > floor((index_view.size - index_at) / index_size)
			or value_at > value_view.size or changes > floor((value_view.size - value_at) / element) then
			return nil, "damaged", "a sparse accessor that reaches beyond its buffer view"
		end
		if is_beside(index_view.buffer) or is_beside(value_view.buffer) then return nil, "separate", "a sparse accessor in a separate file" end
		local index_bytes = read_bytes(index_view.buffer, index_view.at + index_at, changes * index_size)
		local value_bytes = read_bytes(value_view.buffer, value_view.at + value_at, changes * element)
		if not index_bytes or not value_bytes then return nil, "damaged", "a sparse accessor whose bytes can't be read" end
		local pieces, done, last = {}, 0, -1
		--: is(pieces, List(String))
		for change = 0, changes - 1 do
			local index = number_at(index_bytes, change * index_size, index_size)
			if index <= last or index >= count then return nil, "damaged", "sparse indices that don't ascend or are out of range" end
			pieces[#pieces + 1] = base:sub(done + 1, index * stride)
			pieces[#pieces + 1] = value_bytes:sub(change * element + 1, (change + 1) * element)
			done, last = index * stride + element, index
		end
		pieces[#pieces + 1] = base:sub(done + 1)
		return table.concat(pieces), "", ""
	end

	local function read_accessor(fields)
		--: is(fields, Map(String, Json))
		--: returns(Optional(scenes.View), String, String)
		local kind = KINDS[number_of(fields.componentType) or 0]
		local parts = PARTS[text_of(fields.type) or ""]
		local count, offset = whole_of(fields.count), whole_or(fields.byteOffset, 0)
		local size = kind and scenes.measure_component(kind)
		if not kind or not size or not parts or not count or count < 1 or not offset then
			return nil, "damaged", "an accessor with a wrong type or count"
		end
		local element = parts * size
		local is_normalized = fields.normalized == true and kind ~= "float32" and kind ~= "uint32"
		local buffer, at, stride = nil, 0, element
		--: is(buffer, Optional(Number))
		if fields.bufferView ~= nil then
			local view, problem, why = read_buffer_view(fields.bufferView)
			if not view then return nil, problem, why end
			stride = view.stride or element
			if stride < element or stride % size ~= 0 then return nil, "damaged", "an accessor with a wrong stride" end
			if offset > view.size or element > view.size - offset or count - 1 > floor((view.size - offset - element) / stride) then
				return nil, "damaged", "an accessor that reaches beyond its buffer view"
			end
			buffer, at = view.buffer, view.at + offset
		end
		if buffer and fields.sparse == nil and at % size == 0 then
			return { buffer = buffer, at = at, stride = stride, count = count, kind = kind, parts = parts, is_normalized = is_normalized }, "", ""
		end

		if count - 1 > floor((made_left - element) / stride) then return nil, "large", "an accessor whose bytes have to be made and are too many" end
		local span = stride * (count - 1) + element
		local base = nil --: is(base, Optional(String))
		if buffer then
			if is_beside(buffer) then return nil, "separate", "an accessor in a separate file that is sparse or not aligned" end
			base = read_bytes(buffer, at, span)
		else
			base = ("\0"):rep(span)
		end
		if not base then return nil, "damaged", "an accessor whose bytes can't be read" end
		if fields.sparse ~= nil then
			local replaced, problem, why = replace_sparse(base, fields.sparse, count, stride, element)
			if not replaced then return nil, problem, why end
			base = replaced
		end
		return { buffer = make(base), at = 0, stride = stride, count = count, kind = kind, parts = parts, is_normalized = is_normalized }, "", ""
	end

	-- Each accessor is read once, so that what is made for it is made once.
	local file_accessors = items_of(root.accessors) or NONE
	local accessor_views, accessor_problems, accessor_whys = {}, {}, {}
	--: is(accessor_views, Map(Number, scenes.View))
	--: is(accessor_problems, Map(Number, String))
	--: is(accessor_whys, Map(Number, String))
	-- The View of the accessor that a glTF index names, if `allowed` takes it. Or nil, the kind of lack and what is wrong.
	local function find_view(value, allowed)
		--: is(value, Optional(Json))
		--: is(allowed, Rule)
		--: returns(Optional(scenes.View), String, String)
		local position = index_of(value, #file_accessors)
		if not position then return nil, "damaged", "an accessor that doesn't exist" end
		local view, problem = accessor_views[position], accessor_problems[position]
		if not view and not problem then
			local fields = fields_of(file_accessors[position])
			local why = "an accessor that isn't an object"
			problem = "damaged"
			if fields then view, problem, why = read_accessor(fields) end
			if view then
				accessor_views[position] = view
			else
				accessor_problems[position], accessor_whys[position] = problem, why
			end
		end
		if not view then return nil, problem or "damaged", ("accessor %d: %s"):format(position - 1, accessor_whys[position] or "") end
		local takes = allowed.kinds[view.kind]
		if not allowed.parts[view.parts] or not takes or (takes == "plain" and view.is_normalized) or (takes == "normalized" and not view.is_normalized) then
			return nil, "damaged", ("accessor %d: its type isn't allowed here"):format(position - 1)
		end
		return view, "", ""
	end

	-- Images. Each is read once and reported missing once, however many textures use it.
	local file_images = items_of(root.images) or NONE
	local images, image_at, is_image_read = {}, {}, {}
	--: is(images, List(scenes.Image))
	--: is(image_at, Map(Number, Number))
	--: is(is_image_read, Map(Number, Boolean))
	local function read_image(fields)
		--: is(fields, Map(String, Json))
		--: returns(Optional(scenes.Image), String, String)
		local address, name, kind = fields.uri, name_of(fields), text_of(fields.mimeType)
		if type(address) == "string" then
			if is_data(address) then
				local bytes = decode_data(address)
				if not bytes or #bytes < 1 then return nil, "damaged", "a data address that can't be decoded" end
				if #bytes > made_left then return nil, "large", "a picture that is too large" end
				return { name = name, type = kind, buffer = make(bytes), at = 0, size = #bytes, file = nil }, "", ""
			end
			local names = check_name(address)
			if not names then return nil, "texture_outside", "an address that doesn't lead into this file's folder" end
			return { name = name, type = kind, buffer = nil, at = 0, size = 0, file = names }, "", ""
		end
		local view, problem, why = read_buffer_view(fields.bufferView)
		if not view then return nil, problem == "outside" and "texture_outside" or "damaged", why end
		return { name = name, type = kind, buffer = view.buffer, at = view.at, size = view.size, file = nil }, "", ""
	end
	local function find_image(value)
		--: is(value, Optional(Json))
		--: returns(Optional(Number), Boolean)
		local position = index_of(value, #file_images)
		if not position then return nil, true end
		if not is_image_read[position] then
			is_image_read[position] = true
			local fields = fields_of(file_images[position])
			local image, problem, why = nil, "damaged", "not an object"
			if fields then image, problem, why = read_image(fields) end
			if image then
				images[#images + 1] = image
				image_at[position] = #images
			else
				lack(problem, ("image %d: %s"):format(position - 1, why))
			end
		end
		return image_at[position], false
	end
	-- The place of the image in the Scene, or nil; and whether the index itself is wrong.

	local file_textures, file_samplers = items_of(root.textures) or NONE, items_of(root.samplers) or NONE
	local is_ktx2_said = {}
	--: is(is_ktx2_said, Map(Number, Boolean))
	-- A material's reference to a texture. nil and false if there is none or its image can't be read, which `lacks`
	-- says then; nil and true if the reference is wrong.
	local function read_texture(value)
		--: is(value, Optional(Json))
		--: returns(Optional(scenes.Texture), Boolean)
		if value == nil then return nil, false end
		local info = fields_of(value)
		local position = index_of(info and info.index or nil, #file_textures)
		local fields = fields_of(position and file_textures[position] or nil)
		if not info or not position or not fields then return nil, true end
		local set, offset, rotation, scale = whole_or(info.texCoord, 0), { 0, 0 }, 0, { 1, 1 }
		--: is(offset, Optional(List(Number)))
		--: is(rotation, Optional(Number))
		--: is(scale, Optional(List(Number)))
		local info_extensions = fields_of(info.extensions)
		local transform = info_extensions and fields_of(info_extensions.KHR_texture_transform)
		if transform then
			offset, rotation, scale = numbers_or(transform.offset, 2, { 0, 0 }), number_or(transform.rotation, 0), numbers_or(transform.scale, 2, { 1, 1 })
			if transform.texCoord ~= nil then set = whole_of(transform.texCoord) end
		end
		if not set or not offset or not rotation or not scale then return nil, true end

		local from = fields.source
		local extensions = fields_of(fields.extensions)
		if from == nil and extensions then
			local webp, avif = fields_of(extensions.EXT_texture_webp), fields_of(extensions.EXT_texture_avif)
			if webp then
				from = webp.source
			elseif avif then
				from = avif.source
			elseif extensions.KHR_texture_basisu ~= nil then
				if not is_ktx2_said[position] then
					is_ktx2_said[position] = true
					lack("ktx2", ("texture %d"):format(position - 1))
				end
				return nil, false
			end
		end
		local image, is_wrong = find_image(from)
		if not image then return nil, is_wrong end

		local wrap_u, wrap_v = "repeat", "repeat"
		--: is(wrap_u, Optional(String))
		--: is(wrap_v, Optional(String))
		local magnify, minify, between_levels = nil, nil, nil
		--: is(magnify, Optional(String))
		--: is(minify, Optional(String))
		--: is(between_levels, Optional(String))
		if fields.sampler ~= nil then
			local sampler_at = index_of(fields.sampler, #file_samplers)
			local sampler = fields_of(sampler_at and file_samplers[sampler_at] or nil)
			if not sampler then return nil, true end
			wrap_u, wrap_v = WRAPS[number_or(sampler.wrapS, 10497) or 0], WRAPS[number_or(sampler.wrapT, 10497) or 0]
			if sampler.magFilter ~= nil then
				magnify = MAGNIFY[number_of(sampler.magFilter) or 0]
				if not magnify then return nil, true end
			end
			if sampler.minFilter ~= nil then
				local filters = MINIFY[number_of(sampler.minFilter) or 0]
				if not filters then return nil, true end
				minify, between_levels = filters[1], filters[2]
			end
		end
		if not wrap_u or not wrap_v then return nil, true end
		return { image = image, set = set, wrap_u = wrap_u, wrap_v = wrap_v, magnify = magnify, minify = minify, between_levels = between_levels,
			offset = offset, rotation = rotation, scale = scale }, false
	end

	local function read_material(fields)
		--: is(fields, Map(String, Json))
		--: returns(Optional(scenes.Material))
		local pbr = fields.pbrMetallicRoughness == nil and EMPTY or fields_of(fields.pbrMetallicRoughness)
		if not pbr then return nil end
		local base_color, color_from = numbers_or(pbr.baseColorFactor, 4, { 1, 1, 1, 1 }), pbr.baseColorTexture
		local metallic, roughness = number_or(pbr.metallicFactor, 1), number_or(pbr.roughnessFactor, 1)
		local is_unlit = false
		if fields.extensions ~= nil then
			local extensions = fields_of(fields.extensions)
			if not extensions then return nil end
			is_unlit = extensions.KHR_materials_unlit ~= nil or extensions.VRMC_materials_mtoon ~= nil
			-- Used only by a file that has nothing else, as the specification's own material is the better stand-in.
			local glossy = fields_of(extensions.KHR_materials_pbrSpecularGlossiness)
			if glossy and fields.pbrMetallicRoughness == nil then
				base_color, color_from, metallic, roughness = numbers_or(glossy.diffuseFactor, 4, { 1, 1, 1, 1 }), glossy.diffuseTexture, 0, 1
			end
		end
		local normal, occlusion = fields_of(fields.normalTexture), fields_of(fields.occlusionTexture)
		if (fields.normalTexture ~= nil and not normal) or (fields.occlusionTexture ~= nil and not occlusion) then return nil end
		local base_color_texture, is_wrong_1 = read_texture(color_from)
		local metallic_roughness_texture, is_wrong_2 = read_texture(pbr.metallicRoughnessTexture)
		local normal_texture, is_wrong_3 = read_texture(fields.normalTexture)
		local occlusion_texture, is_wrong_4 = read_texture(fields.occlusionTexture)
		local emissive_texture, is_wrong_5 = read_texture(fields.emissiveTexture)
		local normal_scale, occlusion_strength = number_or(normal and normal.scale or nil, 1), number_or(occlusion and occlusion.strength or nil, 1)
		local emissive, alpha_cutoff = numbers_or(fields.emissiveFactor, 3, { 0, 0, 0 }), number_or(fields.alphaCutoff, 0.5)
		local alpha_mode = fields.alphaMode == nil and "opaque" or ALPHA_MODES[text_of(fields.alphaMode) or ""]
		local is_double_sided = fields.doubleSided
		if is_double_sided == nil then is_double_sided = false end
		if is_wrong_1 or is_wrong_2 or is_wrong_3 or is_wrong_4 or is_wrong_5 or type(is_double_sided) ~= "boolean" then return nil end
		if not (base_color and metallic and roughness and normal_scale and occlusion_strength and emissive and alpha_cutoff and alpha_mode) then return nil end
		return { name = name_of(fields), base_color = base_color, base_color_texture = base_color_texture, metallic = metallic, roughness = roughness,
			metallic_roughness_texture = metallic_roughness_texture, normal_texture = normal_texture, normal_scale = normal_scale,
			occlusion_texture = occlusion_texture, occlusion_strength = occlusion_strength, emissive = emissive, emissive_texture = emissive_texture,
			alpha_mode = alpha_mode, alpha_cutoff = alpha_cutoff, is_double_sided = is_double_sided, is_unlit = is_unlit }
	end

	local file_materials = items_of(root.materials) or NONE
	-- VRM 0 says the shader of each material in a list beside them.
	local root_extensions = fields_of(root.extensions)
	local vrm_0 = root_extensions and fields_of(root_extensions.VRM)
	local shaders = vrm_0 and items_of(vrm_0.materialProperties) or NONE
	local materials, material_at = {}, {}
	--: is(materials, List(scenes.Material))
	--: is(material_at, Map(Number, Number))
	for position, raw in ipairs(file_materials) do
		local fields = fields_of(raw)
		local material = fields and read_material(fields)
		local shader = fields_of(shaders[position])
		if material and shader and shader.shader == "VRM/MToon" then material.is_unlit = true end
		if material then
			materials[#materials + 1] = material
			material_at[position] = #materials
		else
			lack("damaged", ("material %d"):format(position - 1))
		end
	end

	-- The Views of a primitive's attributes or of one of its morph targets, by the Scene's names. Or nil, the kind of lack and what is wrong.
	local function read_attributes(value, rules, count)
		--: is(value, Optional(Json))
		--: is(rules, Map(String, Rule))
		--: is(count, Optional(Number))
		--: returns(Optional(Map(String, scenes.View)), String, String)
		local fields = fields_of(value)
		if not fields then return nil, "damaged", "no attributes" end
		local views = {}
		--: is(views, Map(String, scenes.View))
		for name, accessor in pairs(fields) do
			local known, allowed = find_attribute(name, rules)
			if known and allowed then
				local view, problem, why = find_view(accessor, allowed)
				if not view then return nil, problem, name .. ": " .. why end
				count = count or view.count
				if view.count ~= count then return nil, "damaged", name .. " hasn't as many elements as the other attributes" end
				views[known] = view
			end
		end
		return views, "", ""
	end

	local function read_primitive(fields)
		--: is(fields, Map(String, Json))
		--: returns(Optional(scenes.Primitive), String, String)
		local extensions = fields_of(fields.extensions)
		local attribute_fields = fields_of(fields.attributes)
		if extensions and extensions.KHR_draco_mesh_compression ~= nil and attribute_fields then
			-- A file that also has the uncompressed bytes gives the accessor of its positions a buffer view.
			local position = index_of(attribute_fields.POSITION, #file_accessors)
			local accessor = fields_of(position and file_accessors[position] or nil)
			if accessor and accessor.bufferView == nil then return nil, "draco", "compressed with Draco" end
		end
		local mode = MODES[whole_or(fields.mode, 4) or -1]
		if not mode then return nil, "damaged", "a mode that doesn't exist" end
		local attributes, problem, why = read_attributes(fields.attributes, ATTRIBUTES, nil)
		if not attributes then return nil, problem, why end
		local position = attributes.position
		if not position then return nil, "damaged", "no positions" end
		local indices = nil --: is(indices, Optional(scenes.View))
		if fields.indices ~= nil then
			indices, problem, why = find_view(fields.indices, INDICES)
			if not indices then return nil, problem, "indices: " .. why end
		end
		local targets = {}
		--: is(targets, List(Map(String, scenes.View)))
		if fields.targets ~= nil then
			local raw_targets = items_of(fields.targets)
			if not raw_targets then return nil, "damaged", "morph targets that aren't a list" end
			for _, raw in ipairs(raw_targets) do
				local target
				target, problem, why = read_attributes(raw, TARGETS, position.count)
				if not target then return nil, problem, "a morph target: " .. why end
				targets[#targets + 1] = target
			end
		end
		local material = nil --: is(material, Optional(Number))
		if fields.material ~= nil then
			local in_file = index_of(fields.material, #file_materials)
			if not in_file then return nil, "damaged", "a material that doesn't exist" end
			material = material_at[in_file]
		end
		return { mode = mode, count = position.count, indices = indices, attributes = attributes, targets = targets, material = material,
			least = nil, most = nil }, "", ""
	end

	local meshes, mesh_at = {}, {}
	--: is(meshes, List(scenes.Mesh))
	--: is(mesh_at, Map(Number, Number))
	for position, raw in ipairs(items_of(root.meshes) or NONE) do
		local fields = fields_of(raw)
		if fields then
			local primitives, most_targets = {}, 0
			--: is(primitives, List(scenes.Primitive))
			for number, raw_primitive in ipairs(items_of(fields.primitives) or NONE) do
				local primitive_fields = fields_of(raw_primitive)
				local primitive, problem, why = nil, "damaged", "not an object"
				if primitive_fields then primitive, problem, why = read_primitive(primitive_fields) end
				if primitive then
					primitives[#primitives + 1] = primitive
					most_targets = math.max(most_targets, #primitive.targets)
				else
					lack(problem, ("mesh %d, primitive %d: %s"):format(position - 1, number - 1, why))
				end
			end
			local zeros = {}
			--: is(zeros, List(Number))
			for target = 1, most_targets do zeros[target] = 0 end
			local weights = numbers_or(fields.weights, most_targets, zeros)
			if not weights then
				lack("damaged", ("mesh %d: its weights"):format(position - 1))
				weights = zeros
			end
			meshes[#meshes + 1] = { name = name_of(fields), primitives = primitives, weights = weights }
			mesh_at[position] = #meshes
		else
			lack("damaged", ("mesh %d"):format(position - 1))
		end
	end

	local function read_camera(fields)
		--: is(fields, Map(String, Json))
		--: returns(Optional(scenes.Camera))
		local name, perspective, orthographic = name_of(fields), fields_of(fields.perspective), fields_of(fields.orthographic)
		if fields.type == "perspective" and perspective then
			local field, near = number_of(perspective.yfov), number_of(perspective.znear)
			local aspect, far = nil, nil
			--: is(aspect, Optional(Number))
			--: is(far, Optional(Number))
			if not field or not near or field <= 0 or field >= math.pi or near <= 0 then return nil end
			if perspective.aspectRatio ~= nil then
				aspect = number_of(perspective.aspectRatio)
				if not aspect or aspect <= 0 then return nil end
			end
			if perspective.zfar ~= nil then
				far = number_of(perspective.zfar)
				if not far or far <= near then return nil end
			end
			return { discriminator = "perspective", name = name, vertical_field_of_view = field, aspect = aspect, near = near, far = far }
		elseif fields.type == "orthographic" and orthographic then
			local half_width, half_height = number_of(orthographic.xmag), number_of(orthographic.ymag)
			local near, far = number_of(orthographic.znear), number_of(orthographic.zfar)
			if not half_width or not half_height or not near or not far or half_width == 0 or half_height == 0 or near < 0 or far <= near then return nil end
			return { discriminator = "orthographic", name = name, half_width = math.abs(half_width), half_height = math.abs(half_height), near = near, far = far }
		end
		return nil
	end

	local cameras, camera_at = {}, {}
	--: is(cameras, List(scenes.Camera))
	--: is(camera_at, Map(Number, Number))
	for position, raw in ipairs(items_of(root.cameras) or NONE) do
		local fields = fields_of(raw)
		local camera = fields and read_camera(fields)
		if camera then
			cameras[#cameras + 1] = camera
			camera_at[position] = #cameras
		else
			lack("damaged", ("camera %d"):format(position - 1))
		end
	end

	-- Nodes keep their places, so a node of the file and a node of the Scene have the same number, plus 1.
	local file_nodes = items_of(root.nodes) or NONE
	local node_count = #file_nodes

	local skins, skin_at = {}, {}
	--: is(skins, List(scenes.Skin))
	--: is(skin_at, Map(Number, Number))
	local function read_skin(fields)
		--: is(fields, Map(String, Json))
		--: returns(Optional(scenes.Skin), String)
		local joints = {}
		--: is(joints, List(Number))
		for _, raw in ipairs(items_of(fields.joints) or NONE) do
			local joint = index_of(raw, node_count)
			if not joint then return nil, "a joint that doesn't exist" end
			joints[#joints + 1] = joint
		end
		if #joints < 1 then return nil, "no joints" end
		local inverse_bind, root_node = nil, nil
		--: is(inverse_bind, Optional(scenes.View))
		--: is(root_node, Optional(Number))
		if fields.inverseBindMatrices ~= nil then
			local view, _, why = find_view(fields.inverseBindMatrices, MATRICES)
			if not view then return nil, why end
			if view.count < #joints then return nil, "fewer matrices than joints" end
			inverse_bind = view
		end
		if fields.skeleton ~= nil then
			root_node = index_of(fields.skeleton, node_count)
			if not root_node then return nil, "a skeleton that doesn't exist" end
		end
		return { name = name_of(fields), joints = joints, inverse_bind = inverse_bind, root = root_node }, ""
	end
	for position, raw in ipairs(items_of(root.skins) or NONE) do
		local fields = fields_of(raw)
		local skin, why = nil, "not an object"
		if fields then skin, why = read_skin(fields) end
		if skin then
			skins[#skins + 1] = skin
			skin_at[position] = #skins
		else
			lack("damaged", ("skin %d: %s"):format(position - 1, why))
		end
	end

	local IDENTITY_POSE = { translation = { 0, 0, 0 }, rotation = { 0, 0, 0, 1 }, scale = { 1, 1, 1 } }
	--: is(IDENTITY_POSE, scenes.Pose)
	local file_mesh_count, file_camera_count, file_skin_count = #(items_of(root.meshes) or NONE), #(items_of(root.cameras) or NONE), #(items_of(root.skins) or NONE)
	local nodes, parents, node_extensions = {}, {}, {}
	--: is(nodes, List(scenes.Node))
	--: is(parents, Map(Number, Number))
	--: is(node_extensions, Map(Number, Json))
	local function lack_node(position, what)
		--: is(position, Number)
		--: is(what, String)
		--: returns()
		lack("damaged", ("node %d: %s"):format(position - 1, what))
	end
	-- The place in the Scene of the mesh, camera or skin that a node names.
	local function find(value, count, at, position, what)
		--: is(value, Optional(Json))
		--: is(count, Number)
		--: is(at, Map(Number, Number))
		--: is(position, Number)
		--: is(what, String)
		--: returns(Optional(Number))
		if value == nil then return nil end
		local in_file = index_of(value, count)
		if not in_file then lack_node(position, what .. " that doesn't exist") end
		return in_file and at[in_file]
	end
	for position, raw in ipairs(file_nodes) do
		local fields = fields_of(raw)
		if not fields then
			lack_node(position, "not an object")
			fields = EMPTY
		end
		local matrix, pose = nil, nil
		--: is(matrix, Optional(List(Number)))
		--: is(pose, Optional(scenes.Pose))
		if fields.matrix ~= nil then
			matrix = numbers_or(fields.matrix, 16, {})
		else
			local translation, rotation, scale = numbers_or(fields.translation, 3, { 0, 0, 0 }), numbers_or(fields.rotation, 4, { 0, 0, 0, 1 }),
				numbers_or(fields.scale, 3, { 1, 1, 1 })
			if translation and rotation and scale then
				pose = { translation = translation, rotation = rotation, scale = scale }
				matrix = scenes.compose(translation, rotation, scale)
			end
		end
		-- Numbers that are finite one by one can still multiply to one that isn't.
		if not matrix or not scenes.is_finite(matrix, 16) then
			lack_node(position, "its transform")
			pose = IDENTITY_POSE
			matrix = scenes.compose(pose.translation, pose.rotation, pose.scale)
		end
		node_extensions[position] = fields.extensions
		local weights = nil --: is(weights, Optional(List(Number)))
		local raw_weights = items_of(fields.weights)
		if raw_weights then
			weights = numbers_or(fields.weights, #raw_weights, {})
			if not weights then lack_node(position, "its weights") end
		end
		local mesh = find(fields.mesh, file_mesh_count, mesh_at, position, "a mesh")
		local camera = find(fields.camera, file_camera_count, camera_at, position, "a camera")
		local skin = find(fields.skin, file_skin_count, skin_at, position, "a skin")
		-- A node that a second node claims stays with the first.
		local below = {}
		--: is(below, List(Number))
		for _, raw_child in ipairs(items_of(fields.children) or NONE) do
			local child = index_of(raw_child, node_count)
			if not child or child == position or parents[child] then
				lack_node(position, "a child that doesn't exist, is the node itself or has a parent already")
			else
				parents[child] = position
				below[#below + 1] = child
			end
		end
		-- LuaJIT gives a table room for every field that it's made with, in powers of two: 448 bytes with all nine fields,
		-- 256 with these. So what most nodes don't have is set only where it's there.
		local node = { name = name_of(fields), parent = nil, children = below, matrix = matrix, pose = pose }
		--: is(node, scenes.Node)
		if mesh then node.mesh = mesh end
		if camera then node.camera = camera end
		if skin then node.skin = skin end
		if weights then node.weights = weights end
		nodes[position] = node
		-- Nothing reads a node of the file again, so each can go as soon as the Scene has its own.
		file_nodes[position] = false
	end

	-- Whatever no node without a parent leads to lies on a circle of parents, or below one. Such nodes are cut loose from
	-- each other and belong to no place, so they aren't shown.
	local is_reached, waiting, reached = {}, {}, 0
	--: is(is_reached, Map(Number, Boolean))
	--: is(waiting, List(Number))
	for position = 1, node_count do
		if not parents[position] then waiting[#waiting + 1] = position end
	end
	while #waiting > 0 do
		local position = table.remove(waiting) or 0
		is_reached[position] = true
		reached = reached + 1
		local node = nodes[position]
		for _, child in ipairs(node and node.children or {}) do waiting[#waiting + 1] = child end
	end
	if reached < node_count then lack("damaged", ("%d nodes that are their own ancestors, or below such"):format(node_count - reached)) end
	for position, node in ipairs(nodes) do
		if is_reached[position] then
			node.parent = parents[position]
		else
			node.children = {}
		end
	end

	local animations = {}
	--: is(animations, List(scenes.Animation))
	for position, raw in ipairs(items_of(root.animations) or NONE) do
		local fields = fields_of(raw)
		local samplers = items_of(fields and fields.samplers or nil) or NONE
		local channels = {}
		--: is(channels, List(scenes.Channel))
		local function read_channel(channel)
			--: is(channel, Map(String, Json))
			--: returns(Optional(scenes.Channel), String)
			local target = fields_of(channel.target)
			local sampler_at = index_of(channel.sampler, #samplers)
			local sampler = fields_of(sampler_at and samplers[sampler_at] or nil)
			if not target or not sampler then return nil, "no target or sampler" end
			-- Without a node it's for an extension to say what is animated.
			if target.node == nil then return nil, "" end
			local node, path = index_of(target.node, node_count), text_of(target.path) or ""
			local allowed = PATHS[path]
			local interpolation = sampler.interpolation == nil and "linear" or INTERPOLATIONS[text_of(sampler.interpolation) or ""]
			if not node or not allowed or not interpolation then return nil, "a wrong node, path or interpolation" end
			local times, _, times_why = find_view(sampler.input, TIMES)
			if not times then return nil, times_why end
			local values, _, values_why = find_view(sampler.output, allowed)
			if not values then return nil, values_why end
			local each = values.count / (times.count * (interpolation == "cubic" and 3 or 1))
			if each % 1 ~= 0 or (path ~= "weights" and each ~= 1) then return nil, "not as many values as times" end
			return { node = node, path = path, times = times, values = values, interpolation = interpolation }, ""
		end
		if fields then
			for number, raw_channel in ipairs(items_of(fields.channels) or NONE) do
				local channel_fields = fields_of(raw_channel)
				local channel, why = nil, "not an object"
				if channel_fields then channel, why = read_channel(channel_fields) end
				if channel then
					channels[#channels + 1] = channel
				elseif why ~= "" then
					lack("damaged", ("animation %d, channel %d: %s"):format(position - 1, number - 1, why))
				end
			end
			animations[#animations + 1] = { name = name_of(fields), channels = channels }
		else
			lack("damaged", ("animation %d"):format(position - 1))
		end
	end

	-- Places: glTF's scenes. A file without any shows all its nodes.
	local places, place_at = {}, {}
	--: is(places, List(scenes.Place))
	--: is(place_at, Map(Number, Number))
	local file_scenes = items_of(root.scenes) or NONE
	for position, raw in ipairs(file_scenes) do
		local fields = fields_of(raw)
		if fields then
			local roots, is_listed = {}, {}
			--: is(roots, List(Number))
			--: is(is_listed, Map(Number, Boolean))
			for _, raw_root in ipairs(items_of(fields.nodes) or NONE) do
				local node = index_of(raw_root, node_count)
				if node and is_reached[node] and not parents[node] and not is_listed[node] then
					is_listed[node] = true
					roots[#roots + 1] = node
				else
					lack("damaged", ("scene %d: a node that doesn't exist, has a parent or is listed twice"):format(position - 1))
				end
			end
			places[#places + 1] = { name = name_of(fields), roots = roots }
			place_at[position] = #places
		else
			lack("damaged", ("scene %d"):format(position - 1))
		end
	end
	if #file_scenes == 0 then
		local roots = {}
		--: is(roots, List(Number))
		for position = 1, node_count do
			if not parents[position] then roots[#roots + 1] = position end
		end
		places[1] = { name = "", roots = roots }
	end
	local first = places[1]
	if root.scene ~= nil then
		local in_file = index_of(root.scene, #file_scenes)
		if not in_file then lack("damaged", "the default scene doesn't exist") end
		first = in_file and places[place_at[in_file] or 0] or first
	end

	for _, kind in ipairs(kinds) do
		local count, texts = counts[kind] or 0, TEXTS[kind] or {}
		local text = count == 1 and texts[1] or count .. (texts[2] or "")
		lacks[#lacks + 1] = { warning_category = kind, text = text or "", count = count, is_minor = false, details = details[kind] or {} }
	end
	for _, raw in ipairs(items_of(root.extensionsUsed) or NONE) do
		local name = text_of(raw)
		if name and not READ[name] and not SAID_BY_PART[name] then
			local said = SAID[name]
			local text = said or SAID_MINOR[name] or quote(name) .. " isn't supported."
			lacks[#lacks + 1] = { warning_category = "extension", text = text, count = 1, is_minor = said == nil, details = { name } }
		end
	end

	local material_names = {} --: is(material_names, Map(Number, String))
	for position, raw in ipairs(file_materials) do
		local fields = fields_of(raw)
		material_names[position] = fields and name_of(fields) or ""
	end
	local avatar = vrm_avatar_behavior.read(root, { scene_nodes = nodes, node_extensions_by_position = node_extensions, mesh_index_by_file_position = mesh_at, material_index_by_file_position = material_at, material_name_by_file_position = material_names })

	return { nodes = nodes, roots = first and first.roots or {}, places = places, meshes = meshes, materials = materials, images = images,
		cameras = cameras, skins = skins, animations = animations, buffers = buffers, lacks = lacks, front = vrm_0 and math.pi or 0, avatar = avatar }
end

-- Why a file that requires this extension can't be shown, or nil if it can.
local function refuse(name, root, has_bin)
	--: is(name, String)
	--: is(root, Map(String, Json))
	--: is(has_bin, Boolean)
	--: returns(Optional(String))
	if READ[name] or name == "KHR_texture_basisu" or name == "EXT_texture_webp" or name == "EXT_texture_avif" then return nil end
	if name == "KHR_draco_mesh_compression" then
		-- Shown if every primitive that is compressed also has its bytes uncompressed: then the accessor of its positions has a buffer view.
		local accessors = items_of(root.accessors) or NONE
		for _, mesh in ipairs(items_of(root.meshes) or NONE) do
			local mesh_fields = fields_of(mesh)
			for _, primitive in ipairs(items_of(mesh_fields and mesh_fields.primitives or nil) or NONE) do
				local fields = fields_of(primitive)
				local extensions, attributes = fields_of(fields and fields.extensions or nil), fields_of(fields and fields.attributes or nil)
				if extensions and extensions.KHR_draco_mesh_compression ~= nil then
					local position = index_of(attributes and attributes.POSITION or nil, #accessors)
					local accessor = fields_of(position and accessors[position] or nil)
					if not accessor or accessor.bufferView == nil then
						return "Can't show this model: Draco compression isn't supported."
					end
				end
			end
		end
		return nil
	end
	if name == "EXT_meshopt_compression" then
		-- Shown if every buffer view that is compressed names a buffer that has the bytes uncompressed.
		local buffers = items_of(root.buffers) or NONE
		for _, view in ipairs(items_of(root.bufferViews) or NONE) do
			local fields = fields_of(view)
			local extensions = fields_of(fields and fields.extensions or nil)
			if fields and extensions and extensions.EXT_meshopt_compression ~= nil then
				local position = index_of(fields.buffer, #buffers)
				local buffer = fields_of(position and buffers[position] or nil)
				if not buffer or (buffer.uri == nil and not (position == 1 and has_bin)) then
					return "Can't show this model: meshopt compression isn't supported."
				end
			end
		end
		return nil
	end
	return "Can't show this model: the required extension " .. quote(name) .. " isn't supported."
end

-- The fields of a file's JSON and where its binary chunk lies, or nil, nil and why not. The text of the JSON
-- is held only in here, so that it can go while the Scene is built.
local function describe(source)
	--: is(source, Source)
	--: returns(Optional(Map(String, Json)), Optional(Range), Optional(String))
	local container, why = open(source)
	if not container then return nil, nil, why or NOT_GLTF end
	if not json.is_utf8(container.text) then return nil, nil, NOT_GLTF end
	local root = fields_of(json.parse(container.text))
	if not root then return nil, nil, NOT_GLTF end
	return root, container.bin, nil
end

function M.read(source, most_made)
	--: is(source, Source)
	--: is(most_made, Optional(Number))
	--: returns(Optional(scenes.Scene), Optional(String))
	local root, bin, why = describe(source)
	local asset = fields_of(root and root.asset or nil)
	if not root or not asset then return nil, why or NOT_GLTF end
	-- A file says the version it's written in, and may say the least that a reader has to know (specification, 3.2).
	local version, least = text_of(asset.version), text_of(asset.minVersion)
	if not version or not version:find("^%d+%.%d+$") then return nil, NOT_GLTF end
	if not version:find("^2%.") then
		return nil, ("Can't show this model: glTF version %s isn't supported, only version 2."):format(version)
	end
	if least and least ~= "2.0" then
		return nil, "Can't show this model: it needs a glTF version newer than 2.0."
	end
	for _, raw in ipairs(items_of(root.extensionsRequired) or NONE) do
		local refusal = refuse(text_of(raw) or "", root, bin ~= nil)
		if refusal then return nil, refusal end
	end
	return build(root, source, bin, most_made or MOST_MADE), nil
end

function M.make_source(bytes)
	--: is(bytes, String)
	--: returns(Source)
	return {
		size = #bytes,
		read = function(at, count)
			--: is(at, Number)
			--: is(count, Number)
			if at < 0 or count < 0 or at + count > #bytes then return nil end
			return bytes:sub(at + 1, at + count)
		end,
	}
end

M.Source = Source

return M
