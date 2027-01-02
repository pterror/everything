-- A scene: what a reader makes of a file with a 3D model, and what a drawer turns into frames. It's plain data, without
-- functions, so it can be sent between processes as values. Nothing in it says which format it came from or how it's drawn.
--
-- Every number that refers to an item of a list (`parent`, `mesh`, `material`, `buffer`, ...) is its index in that list
-- of the Scene, counted from 1. Offsets and sizes are bytes, counted from 0. Coordinates are right-handed with Y up, in
-- meters, and angles are radians. A matrix is 16 numbers, column by column, as in glTF and OpenGL.
--
--   scene.multiply(a, b) -> the matrix that applies b first and then a
--   scene.compose(translation, rotation, scale) -> their matrix. rotation is a quaternion: x, y, z, w
--   scene.is_finite(numbers, count) -> whether these are exactly `count` numbers, none NaN or infinite
--   scene.calculate_world_matrices(scene) -> one matrix for each node, which leads from the node's own coordinates to the
--     scene's. Don't change them: a node without a parent gets its own `matrix`, not a copy.
--   scene.measure_component(kind) -> the bytes of one number of this kind, or nil if there's no such kind
--   scene.measure_element(view) -> the bytes of one element of a View, or nil
--   scene.read_numbers(view, memory, pause) -> all numbers of a View, calling pause() every few thousand elements
--   scene.is_within(view, size) -> whether a View is sound and all it names lies within a buffer of `size` bytes. A reader
--     has compared with the size that the file says; this is for whoever has the bytes of a skin or an animation.
--   scene.check_primitive(primitive, bytes) -> Checking. For the process that hands the bytes to a drawer: see below.
local memories = require("bind.memory")

local M = {}

local floor, huge, ldexp = math.floor, math.huge, math.ldexp

-- Where the bytes of a model's numbers come from.
--   "file": `size` bytes of the model's own file, from byte `at`
--   "beside": the first `size` bytes of another file. `name` leads to it from the folder of the model's file, one name of
--     a folder or file after the other. The reader has checked that none is "", "." or ".." or contains a slash, a backslash or a NUL.
--   "made": `bytes`, which the reader had to put together itself. `at` is 0.
--: Buffer = { from = OneOf("file", "beside", "made"), at = Number, size = Number, name = Optional(List(String)), bytes = Optional(String) }

-- Where numbers lie in a buffer. Element i (from 0) starts at byte `at + i * stride` of the buffer and has `parts` numbers
-- of the kind `kind`, one after the other, little-endian: "int8", "uint8", "int16", "uint16", "uint32" or "float32".
-- `at` and `stride` are multiples of the size of one number. `parts` is 1 to 4, or 16 for a matrix.
-- is_normalized: the integers stand for 0 to 1 (unsigned: value / largest) or -1 to 1 (signed: max(value / largest, -1)).
--: View = { buffer = Number, at = Number, stride = Number, count = Number, kind = String, parts = Number, is_normalized = Boolean }

-- mode: "points", "lines", "line_loop", "line_strip", "triangles", "triangle_strip" or "triangle_fan".
-- count: the number of vertices. Every attribute has that many elements.
-- attributes: "position" (3 parts) always; "normal" (3), "tangent" (4: x, y, z and the sign of the bitangent),
--   "texcoord_0", "texcoord_1", ... (2), "color_0", ... (3 or 4), "joints_0", ... and "weights_0", ... (4) if the file has them.
-- targets: the morph targets, each with what it adds to "position", "normal", "tangent" (3 parts here), "texcoord_n" or "color_n".
-- material: nil for the default material.
-- sizes: for each of the boxes the sum of its triangles' areas and that of their perimeters. least, most: the corners of the box around all positions. boxes: the same for every BOX triangles in the order in which
--   they're drawn, six numbers each: least and then most. All nil until somebody who has the bytes has stored what
--   check_primitive calculated.
--: Primitive = { mode = String, count = Number, indices = Optional(View), attributes = Map(String, View), targets = List(Map(String, View)),
--:     material = Optional(Number), least = Optional(List(Number)), most = Optional(List(Number)), boxes = Optional(List(Number)), sizes = Optional(List(Number)) }

-- weights: how much of each morph target is added, unless a node says otherwise.
--: Mesh = { name = String, primitives = List(Primitive), weights = List(Number) }

-- rotation: a quaternion of length 1: x, y, z, w.
--: Pose = { translation = List(Number), rotation = List(Number), scale = List(Number) }

-- matrix: from the node's coordinates to its parent's. pose: the same as translation, rotation and scale, if the file
-- has it in that form; animations change these. children: in the file's order; each has this node as its `parent`.
--: Node = { name = String, parent = Optional(Number), children = List(Number), matrix = List(Number), pose = Optional(Pose),
--:     mesh = Optional(Number), camera = Optional(Number), skin = Optional(Number), weights = Optional(List(Number)) }

-- An image as it's stored (PNG, JPEG, ...): `size` bytes of a buffer from byte `at`, or a file of its own, if `file` isn't nil:
-- its checked name, as for a Buffer that is "beside". type: its media type, if the model's file says it.
--: Image = { name = String, type = Optional(String), buffer = Optional(Number), at = Number, size = Number, file = Optional(List(String)) }

-- set: which of the texture coordinates it's read with: 0 for "texcoord_0".
-- wrap_u, wrap_v: "repeat", "mirror" or "clamp". magnify: "nearest" or "linear"; minify: the same; between_levels: "nearest" or
--   "linear" if smaller levels of the texture are to be used. Each is nil if the file leaves it open.
-- offset, rotation, scale: applied to the coordinates before reading, as KHR_texture_transform says: scaled, then turned
--   counter-clockwise around the origin, then moved.
--: Texture = { image = Number, set = Number, wrap_u = String, wrap_v = String, magnify = Optional(String), minify = Optional(String),
--:     between_levels = Optional(String), offset = List(Number), rotation = Number, scale = List(Number) }

-- glTF's metallic-roughness material. Colors are linear and not multiplied with alpha; those of color textures are sRGB.
-- base_color: red, green, blue, alpha. emissive: red, green, blue.
-- metallic_roughness_texture: roughness in green, metalness in blue. occlusion_texture: in red.
-- alpha_mode: "opaque", "mask" (visible where alpha is at least alpha_cutoff) or "blend".
-- is_unlit: shown in its base color, without light.
--: Material = { name = String, base_color = List(Number), base_color_texture = Optional(Texture), metallic = Number, roughness = Number,
--:     metallic_roughness_texture = Optional(Texture), normal_texture = Optional(Texture), normal_scale = Number,
--:     occlusion_texture = Optional(Texture), occlusion_strength = Number, emissive = List(Number), emissive_texture = Optional(Texture),
--:     alpha_mode = String, alpha_cutoff = Number, is_double_sided = Boolean, is_unlit = Boolean }

-- A camera looks along its node's negative Z axis, with Y up.
-- vertical_field_of_view: the angle from the bottom to the top of the frame. aspect: width by height, nil for that of
-- the frame. far: nil for no limit. half_width, half_height: of what an orthographic camera sees.
--: Perspective = { discriminator = "perspective", name = String, vertical_field_of_view = Number, aspect = Optional(Number), near = Number, far = Optional(Number) }
--: Orthographic = { discriminator = "orthographic", name = String, half_width = Number, half_height = Number, near = Number, far = Number }
--: Camera = OneOf(Perspective, Orthographic)

-- joints: nodes. inverse_bind: one matrix (16 parts, float32) for each joint, from the mesh's coordinates to the joint's;
-- nil for identity matrices. root: the node that the file names as the skeleton's root.
--: Skin = { name = String, joints = List(Number), inverse_bind = Optional(View), root = Optional(Number) }

-- path: "translation", "rotation", "scale" or "weights", of the node. times: seconds, ascending, 1 part.
-- interpolation: "linear", "step" or "cubic". values: for each time one value, or with "cubic" three: the tangent
-- before, the value, the tangent after. A value is 3 parts, 4 for a rotation, or for "weights" as many elements of 1 part
-- as the node's mesh has morph targets, which no reader has compared.
--: Channel = { node = Number, path = String, times = View, values = View, interpolation = String }
--: Animation = { name = String, channels = List(Channel) }

-- Something that the file has and the Scene doesn't, or not completely. text: for the user. count: how many parts it's about,
-- which text already says. is_minor: not worth showing unless the user asks what is missing. details: one line for each
-- part, which names it as the file does, for somebody who repairs the file.
--: SceneWarning = { warning_category = String, text = String, count = Number, is_minor = Boolean, details = List(String) }

-- What an avatar does besides being a model: what VRM adds to glTF, without VRM's names and versions, so that what moves it
-- (model_3d.avatar_motion) doesn't depend on the format. Distances are meters and angles are degrees here.
--
-- An expression sets morph targets of nodes, and colors and texture coordinates of materials, each toward a value by the
-- expression's weight. preset: its name among those that VRM 1 defines, such as "happy", "blink" or "lookLeft", or "".
-- is_binary: its weight counts as 1 above 0.5 and as 0 otherwise. gaze_override: what it does to the expressions that turn
-- the eyes while it's used: "none", "block" (they're off) or "blend" (they're weakened by its weight).
--: AvatarMorphTargetBind = { morph_node = Number, morph_target = Number, morph_weight = Number }
--: AvatarMaterialColorBind = { color_material = Number, bound_color = List(Number) }
--: AvatarTextureTransformBind = { transform_material = Number, bound_uv_scale = List(Number), bound_uv_offset = List(Number) }
--: AvatarExpression = { expression_name = String, preset = String, is_binary = Boolean, gaze_override = String,
--:     morph_target_binds = List(AvatarMorphTargetBind), material_color_binds = List(AvatarMaterialColorBind), texture_transform_binds = List(AvatarTextureTransformBind) }
--
-- How far an eye turns, or how much of an expression is used, for an angle to what is looked at: the angle, at most
-- input_max_degrees, as a part of it, then `curve` (keys of four numbers: time, value, tangent in, tangent out, as a cubic
-- spline; none: a straight line), times output_max: degrees for eye bones, a weight for expressions.
--: GazeRangeMap = { input_max_degrees = Number, output_max = Number, curve = List(Number) }
-- moves_eye_bones: the eyes are nodes that turn; otherwise the expressions "lookLeft" and so on are used. offset_from_head:
-- from the head node to between the eyes, in the head's coordinates. inner: toward the nose. outer: away from it.
--: AvatarGaze = { moves_eye_bones = Boolean, head_node = Number, left_eye = Optional(Number), right_eye = Optional(Number), offset_from_head = List(Number),
--:     horizontal_inner = GazeRangeMap, horizontal_outer = GazeRangeMap, vertical_down = GazeRangeMap, vertical_up = GazeRangeMap }
--
-- A spring bone: a node that swings, as hair does. Its end is at `tail_node`, or 7 cm beyond it if that is nil. gravity_direction
-- is in the scene's coordinates. A chain's joints swing against its colliders. chain_center_node: the inertia is that of movement
-- relative to this node instead of to the room.
--: SpringBoneJoint = { swinging_node = Number, tail_node = Optional(Number), hit_radius = Number, stiffness = Number, gravity_power = Number, gravity_direction = List(Number), drag_force = Number }
--: SpringBoneChain = { chain_joints = List(SpringBoneJoint), colliders = List(Number), chain_center_node = Optional(Number) }
-- A sphere around `collider_offset` in the node's coordinates, or a capsule from there to capsule_tail.
--: SpringBoneCollider = { collider_node = Number, collider_offset = List(Number), radius = Number, capsule_tail = Optional(List(Number)) }
--
-- `constrained_node` takes its rotation from `constraint_source_node`, by `constraint_weight` from 0 to 1. constraint_kind: "rotation", "roll" (only around
-- `axis`, one of the constrained node's own) or "aim" (`axis` points at the source).
--: NodeConstraint = { constrained_node = Number, constraint_source_node = Number, constraint_kind = String, axis = List(Number), constraint_weight = Number }
--
--: AvatarBehavior = { avatar_expressions = List(AvatarExpression), gaze = Optional(AvatarGaze), spring_bone_chains = List(SpringBoneChain),
--:     spring_bone_colliders = List(SpringBoneCollider), node_constraints = List(NodeConstraint) }

-- One of several sets of nodes to show, if the file has more than one.
--: Place = { name = String, roots = List(Number) }

-- roots: the nodes to show, with all below them: those of the place that the file names as the default. None of them has a parent.
-- The nodes are a forest: each has at most one parent, and following parents ends.
-- front: the angle around Y from +Z to where the model's front looks: 0 as glTF has it, pi for one that faces -Z.
--: Scene = { nodes = List(Node), roots = List(Number), places = List(Place), meshes = List(Mesh), materials = List(Material),
--:     images = List(Image), cameras = List(Camera), skins = List(Skin), animations = List(Animation), buffers = List(Buffer),
--:     lacks = List(SceneWarning), front = Number, avatar = Optional(AvatarBehavior) }

--: More = { discriminator = "more" }
--: Sound = { discriminator = "sound", least = List(Number), most = List(Number), boxes = List(Number), sizes = List(Number) }
--: Damaged = { discriminator = "damaged", why = String }
--: Checked = OneOf(More, Sound, Damaged)
--: Checking = { check_more = Function({ Number }, { Checked }) }

local SIZES = { int8 = 1, uint8 = 1, int16 = 2, uint16 = 2, uint32 = 4, float32 = 4 }
--: is(SIZES, Map(String, Number))

function M.measure_component(kind)
	--: is(kind, String)
	--: returns(Optional(Number))
	return SIZES[kind]
end

function M.measure_element(view)
	--: is(view, View)
	--: returns(Optional(Number))
	local size = SIZES[view.kind]
	return size and size * view.parts
end

function M.is_finite(numbers, count)
	--: is(numbers, List(Number))
	--: is(count, Number)
	--: returns(Boolean)
	if #numbers ~= count then return false end
	for _, number in ipairs(numbers) do
		if number ~= number or number == huge or number == -huge then return false end
	end
	return true
end

function M.multiply(a, b)
	--: is(a, List(Number))
	--: is(b, List(Number))
	--: returns(List(Number))
	local product = {}
	--: is(product, List(Number))
	for column = 0, 3 do
		local b1, b2, b3, b4 = b[column * 4 + 1] or 0, b[column * 4 + 2] or 0, b[column * 4 + 3] or 0, b[column * 4 + 4] or 0
		for row = 1, 4 do
			product[column * 4 + row] = (a[row] or 0) * b1 + (a[row + 4] or 0) * b2 + (a[row + 8] or 0) * b3 + (a[row + 12] or 0) * b4
		end
	end
	return product
end

-- A rotation that isn't of length 1 is brought to it, and one of length 0 turns nothing.
function M.compose(translation, rotation, scale)
	--: is(translation, List(Number))
	--: is(rotation, List(Number))
	--: is(scale, List(Number))
	--: returns(List(Number))
	local x, y, z, w = rotation[1] or 0, rotation[2] or 0, rotation[3] or 0, rotation[4] or 1
	local length = math.sqrt(x * x + y * y + z * z + w * w)
	if length > 0 and length < huge then
		x, y, z, w = x / length, y / length, z / length, w / length
	else
		x, y, z, w = 0, 0, 0, 1
	end
	local sx, sy, sz = scale[1] or 1, scale[2] or 1, scale[3] or 1
	-- Given as locals: with constants in it, LuaJIT makes the table from a template that takes 96 bytes more for each.
	local zero, one = 0, 1
	return {
		(1 - 2 * (y * y + z * z)) * sx, 2 * (x * y + z * w) * sx, 2 * (x * z - y * w) * sx, zero,
		2 * (x * y - z * w) * sy, (1 - 2 * (x * x + z * z)) * sy, 2 * (y * z + x * w) * sy, zero,
		2 * (x * z + y * w) * sz, 2 * (y * z - x * w) * sz, (1 - 2 * (x * x + y * y)) * sz, zero,
		translation[1] or 0, translation[2] or 0, translation[3] or 0, one,
	}
end

-- Walks down from the nodes without a parent with a list of its own, so the depth of the nodes doesn't matter. A node is
-- entered once, through its parent, so this also ends for nodes that aren't a forest; those that no node without a
-- parent leads to keep their own matrix.
function M.calculate_world_matrices(scene)
	--: is(scene, Scene)
	--: returns(List(List(Number)))
	local nodes, worlds, waiting, is_placed = scene.nodes, {}, {}, {}
	--: is(worlds, List(List(Number)))
	--: is(waiting, List(Number))
	--: is(is_placed, Map(Number, Boolean))
	for index, node in ipairs(nodes) do
		worlds[index] = node.matrix
		if not node.parent then
			waiting[#waiting + 1] = index
			is_placed[index] = true
		end
	end
	while #waiting > 0 do
		local index = table.remove(waiting) or 0
		local node, world = nodes[index], worlds[index]
		if node and world then
			for _, child in ipairs(node.children) do
				local below = nodes[child]
				if below and below.parent == index and not is_placed[child] then
					is_placed[child] = true
					worlds[child] = M.multiply(world, below.matrix)
					waiting[#waiting + 1] = child
				end
			end
		end
	end
	return worlds
end

local MOST_WHOLE = 2 ^ 53

local function is_whole(number)
	--: is(number, Number)
	--: returns(Boolean)
	return number >= 0 and number < MOST_WHOLE and number % 1 == 0
end

function M.is_within(view, size)
	--: is(view, View)
	--: is(size, Number)
	--: returns(Boolean)
	local component = SIZES[view.kind]
	if not component or not (is_whole(view.at) and is_whole(view.stride) and is_whole(view.count) and is_whole(view.parts)) then return false end
	local element = component * view.parts
	if view.parts < 1 or view.parts > 16 or view.count < 1 or view.stride < element then return false end
	return view.at <= size and element <= size - view.at and view.count - 1 <= floor((size - view.at - element) / view.stride)
end

-- Each reads one number at a byte of a memory, or gives nil for a float that is NaN or infinite.
local READ = {
	uint8 = function(bytes, at)
		--: is(bytes, memories.View)
		--: is(at, Number)
		return bytes:get(at)
	end,
	int8 = function(bytes, at)
		--: is(bytes, memories.View)
		--: is(at, Number)
		local value = bytes:get(at)
		return value < 128 and value or value - 256
	end,
	uint16 = function(bytes, at)
		--: is(bytes, memories.View)
		--: is(at, Number)
		return bytes:get(at) + bytes:get(at + 1) * 256
	end,
	int16 = function(bytes, at)
		--: is(bytes, memories.View)
		--: is(at, Number)
		local value = bytes:get(at) + bytes:get(at + 1) * 256
		return value < 32768 and value or value - 65536
	end,
	uint32 = function(bytes, at)
		--: is(bytes, memories.View)
		--: is(at, Number)
		return bytes:get(at) + bytes:get(at + 1) * 256 + bytes:get(at + 2) * 65536 + bytes:get(at + 3) * 16777216
	end,
	-- IEEE 754 binary32: 1 bit of sign, 8 of exponent, 23 of fraction.
	float32 = function(bytes, at)
		--: is(bytes, memories.View)
		--: is(at, Number)
		local third, fourth = bytes:get(at + 2), bytes:get(at + 3)
		local exponent = fourth % 128 * 2 + floor(third / 128)
		if exponent == 255 then return nil end
		local fraction = third % 128 * 65536 + bytes:get(at + 1) * 256 + bytes:get(at)
		local value = exponent == 0 and ldexp(fraction, -149) or ldexp(fraction + 8388608, exponent - 150)
		return fourth < 128 and value or -value
	end,
}
--: is(READ, Map(String, Function({ memories.View, Number }, { Optional(Number) })))

-- The largest value of the normalized integers, which stands for 1.
local LARGEST = { int8 = 127, uint8 = 255, int16 = 32767, uint16 = 65535 }
--: is(LARGEST, Map(String, Number))

local MORE = { discriminator = "more" }
-- How many triangles a box of a primitive is around.
M.BOX = 128

local ELEMENTS_BETWEEN_PAUSES = 1024
-- All numbers of a View, element after element, as the numbers they stand for (so after `is_normalized`). The View has to
-- lie within `memory` (is_within). A float that is NaN or infinite counts as 0.
function M.read_numbers(view, memory, pause)
	--: is(view, View); is(memory, memories.View); is(pause, Function({}, {}))
	--: returns(List(Number))
	local read, component = READ[view.kind], SIZES[view.kind] or 1
	local largest = view.is_normalized and LARGEST[view.kind] or nil
	local numbers = {} --: is(numbers, List(Number))
	if not read then return numbers end
	local at = 0
	for first = 0, view.count - 1, ELEMENTS_BETWEEN_PAUSES do
		for element = first, math.min(view.count, first + ELEMENTS_BETWEEN_PAUSES) - 1 do
			local start = view.at + element * view.stride
			for part = 0, view.parts - 1 do
				local number = read(memory, start + part * component) or 0
				if largest then number = math.max(number / largest, -1) end
				at = at + 1
				numbers[at] = number
			end
		end
		pause()
	end
	return numbers
end

-- How many vertices are drawn for a primitive: three for each triangle.
function M.count_drawn(primitive)
	--: is(primitive, Primitive)
	--: returns(Number)
	local indices = primitive.indices
	local count = indices and indices.count or primitive.count
	if primitive.mode == "triangles" then return count - count % 3 end
	return count >= 3 and 3 * (count - 2) or 0
end
--: is(MORE, More)

-- For the process that passes a primitive's bytes on to a drawer, which is the only one that sees them all. The Scene may
-- come from a process that a broken file has taken over, so nothing in the primitive is relied on here.
--
-- bytes: for each buffer that the primitive's Views name, by its index, the memory with the whole buffer.
-- checking.check_more(elements) -> goes on for at most so many indices and vertices, and says where it is:
--   { discriminator = "more" }: call again
--   { discriminator = "sound", least, most }: every View lies within its buffer, every index is below the number of vertices, and every
--     position is a finite number. least, most: the corners of the box around all positions, as the numbers the attribute
--     stands for (so after `is_normalized`). boxes, sizes: as a Primitive has them. The same answer from then on.
--   { discriminator = "damaged", why }: not so, and the primitive mustn't be drawn. The same answer from then on.
-- What the first call costs besides depends on the number of attributes, not of vertices.
function M.check_primitive(primitive, bytes)
	--: is(primitive, Primitive)
	--: is(bytes, Map(Number, memories.View))
	--: returns(Checking)
	local result = MORE --: is(result, Checked)
	local function damage(why)
		--: is(why, String)
		--: returns()
		if result.discriminator ~= "more" then return end
		result = { discriminator = "damaged", why = why }
	end
	local count = primitive.count

	local function examine(view, what)
		--: is(view, View)
		--: is(what, String)
		--: returns()
		local memory = bytes[view.buffer]
		if not memory then
			damage(what .. ": the buffer isn't there")
		elseif not M.is_within(view, memory:size()) then
			damage(what .. ": beyond the end of the buffer")
		end
	end

	local position, indices = primitive.attributes.position, primitive.indices
	if not is_whole(count) or count < 1 then damage("it has no vertices") end
	for name, view in pairs(primitive.attributes) do
		examine(view, name)
		if view.count ~= count then damage(name .. ": not as many elements as there are vertices") end
	end
	for _, target in ipairs(primitive.targets) do
		for name, view in pairs(target) do
			examine(view, "a morph target's " .. name)
			if view.count ~= count then damage("a morph target's " .. name .. ": not as many elements as there are vertices") end
		end
	end
	if not position or position.parts ~= 3 then damage("it has no positions") end
	if indices then
		examine(indices, "indices")
		if indices.parts ~= 1 or not (indices.kind == "uint8" or indices.kind == "uint16" or indices.kind == "uint32") then
			damage("the indices aren't unsigned integers")
		end
	end

	local index_memory, read_index = indices and bytes[indices.buffer], indices and READ[indices.kind]
	local position_memory, read_position = position and bytes[position.buffer], position and READ[position.kind]
	local largest = position and position.is_normalized and LARGEST[position.kind] or nil
	local next_index, next_vertex, next_triangle = 0, 0, 0
	local boxes, sizes = {}, {}
	--: is(boxes, List(Number)); is(sizes, List(Number))
	local least, most = { huge, huge, huge }, { -huge, -huge, -huge }
	--: is(least, List(Number))
	--: is(most, List(Number))

	local function check_more(elements)
		--: is(elements, Number)
		--: returns(Checked)
		if result.discriminator ~= "more" then return result end
		local left = elements
		if indices and index_memory and read_index then
			local at, stride, last = indices.at, indices.stride, indices.count
			while left > 0 and next_index < last do
				local index = read_index(index_memory, at + next_index * stride)
				if not index or index >= count then
					damage(("index %d is %d, and there are %d vertices"):format(next_index, index or 0, count))
					return result
				end
				next_index, left = next_index + 1, left - 1
			end
			if next_index < last then return result end
		end
		if not (position and position_memory and read_position) then
			damage("it has no positions")
			return result
		end
		local at, stride, component = position.at, position.stride, SIZES[position.kind] or 1
		local least_x, least_y, least_z = least[1] or huge, least[2] or huge, least[3] or huge
		local most_x, most_y, most_z = most[1] or -huge, most[2] or -huge, most[3] or -huge
		while left > 0 and next_vertex < count do
			local start = at + next_vertex * stride
			local x, y, z = read_position(position_memory, start), read_position(position_memory, start + component), read_position(position_memory, start + 2 * component)
			if not (x and y and z) then
				damage(("the position of vertex %d isn't a finite number"):format(next_vertex))
				return result
			end
			if largest then
				x, y, z = math.max(x / largest, -1), math.max(y / largest, -1), math.max(z / largest, -1)
			end
			if x < least_x then least_x = x end
			if y < least_y then least_y = y end
			if z < least_z then least_z = z end
			if x > most_x then most_x = x end
			if y > most_y then most_y = y end
			if z > most_z then most_z = z end
			next_vertex, left = next_vertex + 1, left - 1
		end
		least[1], least[2], least[3] = least_x, least_y, least_z
		most[1], most[2], most[3] = most_x, most_y, most_z
		if next_vertex < count then return result end
		-- Every index and position was found sound above.
		local triangles, mode = M.count_drawn(primitive) / 3, primitive.mode
		local index_at, index_stride = indices and indices.at or 0, indices and indices.stride or 0
		while left > 0 and next_triangle < triangles do
			local box = math.floor(next_triangle / M.BOX) * 6
			local ends = math.min(triangles, (box / 6 + 1) * M.BOX)
			local lx, ly, lz = boxes[box + 1] or huge, boxes[box + 2] or huge, boxes[box + 3] or huge
			local mx, my, mz = boxes[box + 4] or -huge, boxes[box + 5] or -huge, boxes[box + 6] or -huge
			local area, around = sizes[box / 3 + 1] or 0, sizes[box / 3 + 2] or 0
			while left > 0 and next_triangle < ends do
				local ax, ay, az, bx, by, bz = 0, 0, 0, 0, 0, 0
				for corner = 0, 2 do
					local element = next_triangle + corner
					if mode == "triangles" then
						element = 3 * next_triangle + corner
					elseif mode == "triangle_fan" and corner == 0 then
						element = 0
					end
					local vertex = index_memory and read_index and read_index(index_memory, index_at + element * index_stride) or element
					local start = at + vertex * stride
					local x, y, z = read_position(position_memory, start) or 0, read_position(position_memory, start + component) or 0, read_position(position_memory, start + 2 * component) or 0
					if largest then
						x, y, z = math.max(x / largest, -1), math.max(y / largest, -1), math.max(z / largest, -1)
					end
					if x < lx then lx = x end
					if y < ly then ly = y end
					if z < lz then lz = z end
					if x > mx then mx = x end
					if y > my then my = y end
					if z > mz then mz = z end
					-- The first two corners, and then the sides from the third.
					if corner == 0 then ax, ay, az = x, y, z elseif corner == 1 then bx, by, bz = x, y, z
					else ax, ay, az, bx, by, bz = ax - x, ay - y, az - z, bx - x, by - y, bz - z end
				end
				local nx, ny, nz, cx, cy, cz = ay * bz - az * by, az * bx - ax * bz, ax * by - ay * bx, ax - bx, ay - by, az - bz
				area = area + math.sqrt(nx * nx + ny * ny + nz * nz) / 2
				around = around + math.sqrt(ax * ax + ay * ay + az * az) + math.sqrt(bx * bx + by * by + bz * bz) + math.sqrt(cx * cx + cy * cy + cz * cz)
				next_triangle, left = next_triangle + 1, left - 3
			end
			boxes[box + 1], boxes[box + 2], boxes[box + 3], boxes[box + 4], boxes[box + 5], boxes[box + 6] = lx, ly, lz, mx, my, mz
			sizes[box / 3 + 1], sizes[box / 3 + 2] = area, around
		end
		if next_triangle >= triangles then
			result = { discriminator = "sound", least = least, most = most, boxes = boxes, sizes = sizes }
		end
		return result
	end

	return { check_more = check_more }
end

return M
