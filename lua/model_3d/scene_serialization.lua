-- A Scene as a row of numbers and a row of bytes: how it gets from the locked process that read the file (model_3d.sandboxed_model_reader) to
-- the app (model_3d.model_reader). The process may be in the hands of whoever made the file, so `read` believes nothing: what
-- it gives is a Scene as model_3d.scene describes it, or it raises an error.
--
--   flat.write(scene, to): to: { put_number(number), put_text(text), put_bytes(bytes) }, called in the order of the format
--   flat.read(from, most_made) -> Scene, or raises an error whose text says what was wrong
--     from: { take_number() -> the next number, take_text(count), take_bytes(count) -> the next `count` bytes of the row of
--       bytes, count_left() -> how many numbers are left, pause() }. Each take raises an error where nothing is left. pause is
--       called in between wherever work goes on without a take, so that whoever gives it can let something else have its turn
--     most_made: how many bytes the buffers that are "made" may have together
--
-- The format. Nothing in it says what comes next: both sides know the order, and a row that is too short or too long is wrong.
--   a text: its length in bytes as a number, and the bytes in the row of bytes. The bytes of a "made" buffer are there too
--   a flag: 0 or 1. A list: its length, then its items. An optional thing: 0, or 1 and the thing
--   an index: from 1, into a list of the Scene. An optional index: 0 for none. A choice: the place of its name in a list below
--   Scene: the lengths of nodes, meshes, materials, images, cameras, skins, animations and buffers; then the lists buffers,
--     images, materials, cameras, meshes, skins, nodes, each without its length; then roots, places, animations without its
--     length, lacks, front, and the optional avatar. The fields of each are in the order in which `write` puts them.
--
-- What `read` checks, besides the form: every number is finite; every count, offset and size is whole, not negative and
-- below 2^53; a list is no longer than the numbers that are left, so memory is only taken for what was sent; every index
-- names an item that exists; every View lies within its buffer as the Scene says its size (scene.is_within), and an image
-- within its buffer; an attribute has as many elements as its primitive has vertices; names of other files have no part that is
-- "", "." or ".." or contains a slash, a backslash or a NUL; texts for people are UTF-8; the nodes are a forest, in which each
-- node is among the children of its parent exactly once; roots have no parent. `least` and `most` of a primitive don't cross: they are nil.
local json = require("web.json")
local scenes = require("model_3d.scene")

local M = {}

local huge = math.huge
local MOST_WHOLE = 2 ^ 53

local Putting = {} --: is_interface(Putting)
function Putting.put_number(number_to_put)
	--: is(number_to_put, Number)
	--: returns()
end
function Putting.put_text(text_to_put)
	--: is(text_to_put, String)
	--: returns()
end
function Putting.put_bytes(byte_string_to_put)
	--: is(byte_string_to_put, String)
	--: returns()
end
local Taking = {} --: is_interface(Taking)
function Taking.take_number()
	--: returns(Number)
end
function Taking.take_text(text_byte_count)
	--: is(text_byte_count, Number)
	--: returns(String)
end
function Taking.take_bytes(byte_count)
	--: is(byte_count, Number)
	--: returns(String)
end
function Taking.count_left()
	--: returns(Number)
end
function Taking.pause()
	--: returns()
end

local KINDS = { "int8", "uint8", "int16", "uint16", "uint32", "float32" }
local MODES = { "points", "lines", "line_loop", "line_strip", "triangles", "triangle_strip", "triangle_fan" }
local WRAPS = { "repeat", "mirror", "clamp" }
local FILTERS = { "nearest", "linear" }
local ALPHA_MODES = { "opaque", "mask", "blend" }
local PATHS = { "translation", "rotation", "scale", "weights" }
local INTERPOLATIONS = { "linear", "step", "cubic" }
local GAZE_OVERRIDES = { "none", "block", "blend" }
local CONSTRAINT_KINDS = { "rotation", "roll", "aim" }
--: is(GAZE_OVERRIDES, List(String))
--: is(CONSTRAINT_KINDS, List(String))
--: is(KINDS, List(String))
--: is(MODES, List(String))
--: is(WRAPS, List(String))
--: is(FILTERS, List(String))
--: is(ALPHA_MODES, List(String))
--: is(PATHS, List(String))
--: is(INTERPOLATIONS, List(String))

local function places_of(names)
	--: is(names, List(String))
	--: returns(Map(String, Number))
	local places = {}
	--: is(places, Map(String, Number))
	for place, name in ipairs(names) do places[name] = place end
	return places
end

local KIND_AT, MODE_AT, WRAP_AT, FILTER_AT = places_of(KINDS), places_of(MODES), places_of(WRAPS), places_of(FILTERS)
local ALPHA_MODE_AT, PATH_AT, INTERPOLATION_AT = places_of(ALPHA_MODES), places_of(PATHS), places_of(INTERPOLATIONS)
local GAZE_OVERRIDE_AT, CONSTRAINT_KIND_AT = places_of(GAZE_OVERRIDES), places_of(CONSTRAINT_KINDS)

function M.write(scene, to)
	--: is(scene, scenes.Scene)
	--: is(to, Putting)
	--: returns()
	local number, put_text = to.put_number, to.put_text
	local function text(value)
		--: is(value, String)
		--: returns()
		number(#value)
		put_text(value)
	end
	local function flag(value)
		--: is(value, Boolean)
		--: returns()
		number(value and 1 or 0)
	end
	local function choice(places, name)
		--: is(places, Map(String, Number))
		--: is(name, String)
		--: returns()
		number(places[name] or error("the Scene has a name that isn't one of the format: " .. name, 0))
	end
	local function optional_choice(places, name)
		--: is(places, Map(String, Number))
		--: is(name, Optional(String))
		--: returns()
		if name then choice(places, name) else number(0) end
	end
	local function optional_number(value)
		--: is(value, Optional(Number))
		--: returns()
		number(value and 1 or 0)
		if value then number(value) end
	end
	local function row(values, count)
		--: is(values, List(Number))
		--: is(count, Number)
		--: returns()
		if #values ~= count then error(("the Scene has %d numbers where the format has %d"):format(#values, count), 0) end
		for _, value in ipairs(values) do number(value) end
	end
	local function numbers(values)
		--: is(values, List(Number))
		--: returns()
		number(#values)
		for _, value in ipairs(values) do number(value) end
	end
	local function optional_names(names)
		--: is(names, Optional(List(String)))
		--: returns()
		number(names and 1 or 0)
		if names then
			number(#names)
			for _, name in ipairs(names) do text(name) end
		end
	end
	local function view(value)
		--: is(value, scenes.View)
		--: returns()
		number(value.buffer)
		number(value.at)
		number(value.stride)
		number(value.count)
		choice(KIND_AT, value.kind)
		number(value.parts)
		flag(value.is_normalized)
	end
	local function optional_view(value)
		--: is(value, Optional(scenes.View))
		--: returns()
		number(value and 1 or 0)
		if value then view(value) end
	end
	local function views(by_name)
		--: is(by_name, Map(String, scenes.View))
		--: returns()
		local count = 0
		for _ in pairs(by_name) do count = count + 1 end
		number(count)
		for name, value in pairs(by_name) do
			text(name)
			view(value)
		end
	end
	local function optional_texture(texture)
		--: is(texture, Optional(scenes.Texture))
		--: returns()
		number(texture and 1 or 0)
		if not texture then return end
		number(texture.image)
		number(texture.set)
		choice(WRAP_AT, texture.wrap_u)
		choice(WRAP_AT, texture.wrap_v)
		optional_choice(FILTER_AT, texture.magnify)
		optional_choice(FILTER_AT, texture.minify)
		optional_choice(FILTER_AT, texture.between_levels)
		row(texture.offset, 2)
		number(texture.rotation)
		row(texture.scale, 2)
	end

	number(#scene.nodes)
	number(#scene.meshes)
	number(#scene.materials)
	number(#scene.images)
	number(#scene.cameras)
	number(#scene.skins)
	number(#scene.animations)
	number(#scene.buffers)
	for _, buffer in ipairs(scene.buffers) do
		number(buffer.from == "file" and 1 or buffer.from == "beside" and 2 or 3)
		number(buffer.at)
		number(buffer.size)
		if buffer.from == "beside" then
			optional_names(buffer.name)
		elseif buffer.from == "made" then
			to.put_bytes(buffer.bytes or "")
		end
	end
	for _, image in ipairs(scene.images) do
		text(image.name)
		number(image.type and 1 or 0)
		if image.type then text(image.type) end
		number(image.buffer or 0)
		number(image.at)
		number(image.size)
		optional_names(image.file)
	end
	for _, material in ipairs(scene.materials) do
		text(material.name)
		row(material.base_color, 4)
		optional_texture(material.base_color_texture)
		number(material.metallic)
		number(material.roughness)
		optional_texture(material.metallic_roughness_texture)
		optional_texture(material.normal_texture)
		number(material.normal_scale)
		optional_texture(material.occlusion_texture)
		number(material.occlusion_strength)
		row(material.emissive, 3)
		optional_texture(material.emissive_texture)
		choice(ALPHA_MODE_AT, material.alpha_mode)
		number(material.alpha_cutoff)
		flag(material.is_double_sided)
		flag(material.is_unlit)
	end
	for _, camera in ipairs(scene.cameras) do
		if camera.discriminator == "perspective" then
			number(1)
			text(camera.name)
			number(camera.vertical_field_of_view)
			optional_number(camera.aspect)
			number(camera.near)
			optional_number(camera.far)
		else
			number(2)
			text(camera.name)
			number(camera.half_width)
			number(camera.half_height)
			number(camera.near)
			number(camera.far)
		end
	end
	for _, mesh in ipairs(scene.meshes) do
		text(mesh.name)
		number(#mesh.primitives)
		for _, primitive in ipairs(mesh.primitives) do
			choice(MODE_AT, primitive.mode)
			number(primitive.count)
			optional_view(primitive.indices)
			views(primitive.attributes)
			number(#primitive.targets)
			for _, target in ipairs(primitive.targets) do views(target) end
			number(primitive.material or 0)
		end
		numbers(mesh.weights)
	end
	for _, skin in ipairs(scene.skins) do
		text(skin.name)
		numbers(skin.joints)
		optional_view(skin.inverse_bind)
		number(skin.root or 0)
	end
	for _, node in ipairs(scene.nodes) do
		text(node.name)
		number(node.parent or 0)
		numbers(node.children)
		row(node.matrix, 16)
		local pose = node.pose
		number(pose and 1 or 0)
		if pose then
			row(pose.translation, 3)
			row(pose.rotation, 4)
			row(pose.scale, 3)
		end
		number(node.mesh or 0)
		number(node.camera or 0)
		number(node.skin or 0)
		local weights = node.weights
		number(weights and 1 or 0)
		if weights then numbers(weights) end
	end
	numbers(scene.roots)
	number(#scene.places)
	for _, place in ipairs(scene.places) do
		text(place.name)
		numbers(place.roots)
	end
	for _, animation in ipairs(scene.animations) do
		text(animation.name)
		number(#animation.channels)
		for _, channel in ipairs(animation.channels) do
			number(channel.node)
			choice(PATH_AT, channel.path)
			view(channel.times)
			view(channel.values)
			choice(INTERPOLATION_AT, channel.interpolation)
		end
	end
	number(#scene.lacks)
	for _, lack in ipairs(scene.lacks) do
		text(lack.warning_category)
		text(lack.text)
		number(lack.count)
		flag(lack.is_minor)
		number(#lack.details)
		for _, detail in ipairs(lack.details) do text(detail) end
	end
	number(scene.front)
	local avatar = scene.avatar
	number(avatar and 1 or 0)
	if not avatar then return end
	number(#avatar.avatar_expressions)
	for _, expression in ipairs(avatar.avatar_expressions) do
		text(expression.expression_name)
		text(expression.preset)
		flag(expression.is_binary)
		choice(GAZE_OVERRIDE_AT, expression.gaze_override)
		number(#expression.morph_target_binds)
		for _, bind in ipairs(expression.morph_target_binds) do
			number(bind.morph_node)
			number(bind.morph_target)
			number(bind.morph_weight)
		end
		number(#expression.material_color_binds)
		for _, bind in ipairs(expression.material_color_binds) do
			number(bind.color_material)
			row(bind.bound_color, 4)
		end
		number(#expression.texture_transform_binds)
		for _, bind in ipairs(expression.texture_transform_binds) do
			number(bind.transform_material)
			row(bind.bound_uv_scale, 2)
			row(bind.bound_uv_offset, 2)
		end
	end
	local gaze = avatar.gaze
	number(gaze and 1 or 0)
	if gaze then
		flag(gaze.moves_eye_bones)
		number(gaze.head_node)
		number(gaze.left_eye or 0)
		number(gaze.right_eye or 0)
		row(gaze.offset_from_head, 3)
		for _, range_map in ipairs({ gaze.horizontal_inner, gaze.horizontal_outer, gaze.vertical_down, gaze.vertical_up }) do
			number(range_map.input_max_degrees)
			number(range_map.output_max)
			numbers(range_map.curve)
		end
	end
	number(#avatar.spring_bone_chains)
	for _, chain in ipairs(avatar.spring_bone_chains) do
		number(#chain.chain_joints)
		for _, joint in ipairs(chain.chain_joints) do
			number(joint.swinging_node)
			number(joint.tail_node or 0)
			number(joint.hit_radius)
			number(joint.stiffness)
			number(joint.gravity_power)
			row(joint.gravity_direction, 3)
			number(joint.drag_force)
		end
		numbers(chain.colliders)
		number(chain.chain_center_node or 0)
	end
	number(#avatar.spring_bone_colliders)
	for _, collider in ipairs(avatar.spring_bone_colliders) do
		number(collider.collider_node)
		row(collider.collider_offset, 3)
		number(collider.radius)
		local capsule_tail = collider.capsule_tail
		number(capsule_tail and 1 or 0)
		if capsule_tail then row(capsule_tail, 3) end
	end
	number(#avatar.node_constraints)
	for _, constraint in ipairs(avatar.node_constraints) do
		number(constraint.constrained_node)
		number(constraint.constraint_source_node)
		choice(CONSTRAINT_KIND_AT, constraint.constraint_kind)
		row(constraint.axis, 3)
		number(constraint.constraint_weight)
	end
end

function M.read(from, most_made)
	--: is(from, Taking)
	--: is(most_made, Number)
	--: returns(scenes.Scene)
	local take, count_left, pause = from.take_number, from.count_left, from.pause
	local function refuse(what)
		--: is(what, String)
		--: returns()
		error(what, 0)
	end
	local function number()
		local value = take()
		if value ~= value or value == huge or value == -huge then refuse("a number that is none") end
		return value
	end
	local function whole()
		local value = take()
		if not (value >= 0 and value < MOST_WHOLE and value % 1 == 0) then refuse("a count or place that isn't a whole number") end
		return value
	end
	-- Each item of every list takes at least one number, so a length that passes this takes no more memory than its row did.
	local function length()
		local count = whole()
		if count > count_left() then refuse("a list that is longer than what was sent") end
		return count
	end
	local function flag()
		local value = take()
		if value ~= 0 and value ~= 1 then refuse("a flag that is neither 0 nor 1") end
		return value == 1
	end
	local function text()
		local value = from.take_text(whole())
		if not json.is_utf8(value) then refuse("a text that isn't UTF-8") end
		return value
	end
	local function index(count)
		--: is(count, Number)
		--: returns(Number)
		local value = whole()
		if value < 1 or value > count then refuse("an index of something that isn't there") end
		return value
	end
	local function optional_index(count)
		--: is(count, Number)
		--: returns(Optional(Number))
		local value = whole()
		if value > count then refuse("an index of something that isn't there") end
		if value == 0 then return nil end
		return value
	end
	local function choice(names)
		--: is(names, List(String))
		--: returns(String)
		local name = names[take()]
		if not name then refuse("a choice that isn't offered") end
		return name or ""
	end
	local function optional_choice(names)
		--: is(names, List(String))
		--: returns(Optional(String))
		local place = take()
		if place == 0 then return nil end
		local name = names[place]
		if not name then refuse("a choice that isn't offered") end
		return name
	end
	local function optional_number()
		--: returns(Optional(Number))
		if not flag() then return nil end
		return number()
	end
	local function row(count)
		--: is(count, Number)
		--: returns(List(Number))
		local values = {}
		--: is(values, List(Number))
		for place = 1, count do values[place] = number() end
		return values
	end
	local function numbers()
		return row(length())
	end
	local function indices(count)
		--: is(count, Number)
		--: returns(List(Number))
		local values = {}
		--: is(values, List(Number))
		for place = 1, length() do values[place] = index(count) end
		return values
	end
	local function optional_names()
		--: returns(Optional(List(String)))
		if not flag() then return nil end
		local names = {}
		--: is(names, List(String))
		for place = 1, length() do
			local name = from.take_text(whole())
			if name == "" or name == "." or name == ".." or name:find("[/\\%z]") then refuse("a name of a file that leads elsewhere") end
			names[place] = name
		end
		if #names == 0 then refuse("a name of a file without parts") end
		return names
	end

	local node_count, mesh_count, material_count, image_count = length(), length(), length(), length()
	local camera_count, skin_count, animation_count, buffer_count = length(), length(), length(), length()

	local buffers, made = {}, 0
	--: is(buffers, List(scenes.Buffer))
	for place = 1, buffer_count do
		local kind, at, size = take(), whole(), whole()
		if at + size >= MOST_WHOLE then refuse("a buffer that ends nowhere") end
		if kind == 1 then
			buffers[place] = { from = "file", at = at, size = size, name = nil, bytes = nil }
		elseif kind == 2 then
			local name = optional_names()
			if not name or at ~= 0 then refuse("a buffer in another file without its name") end
			buffers[place] = { from = "beside", at = 0, size = size, name = name, bytes = nil }
		elseif kind == 3 then
			-- Before its bytes are taken.
			made = made + size
			if at ~= 0 or made > most_made then refuse("more made bytes than are allowed") end
			buffers[place] = { from = "made", at = 0, size = size, name = nil, bytes = from.take_bytes(size) }
		else
			refuse("a buffer of a kind that isn't known")
		end
	end

	local function view()
		--: returns(scenes.View)
		local buffer = index(buffer_count)
		local at, stride, count = whole(), whole(), whole()
		local kind, parts, is_normalized = choice(KINDS), whole(), flag()
		local value = { buffer = buffer, at = at, stride = stride, count = count, kind = kind, parts = parts, is_normalized = is_normalized }
		--: is(value, scenes.View)
		local described, component = buffers[buffer], scenes.measure_component(kind)
		if not described or not component or not scenes.is_within(value, described.size) or at % component ~= 0 or stride % component ~= 0 then
			refuse("numbers that lie outside of their buffer")
		end
		return value
	end
	local function optional_view()
		--: returns(Optional(scenes.View))
		if not flag() then return nil end
		return view()
	end
	-- count: how many elements each has to have.
	local function views(count)
		--: is(count, Optional(Number))
		--: returns(Map(String, scenes.View))
		local by_name = {}
		--: is(by_name, Map(String, scenes.View))
		for _ = 1, length() do
			local name = from.take_text(whole())
			if not (name:find("^%l+$") or name:find("^%l+_%d+$")) or by_name[name] then refuse("an attribute with a wrong name, or twice") end
			local value = view()
			if count and value.count ~= count then refuse("an attribute with another number of elements than there are vertices") end
			by_name[name] = value
		end
		return by_name
	end

	local images = {}
	--: is(images, List(scenes.Image))
	for place = 1, image_count do
		local name = text()
		local kind = nil --: is(kind, Optional(String))
		if flag() then kind = text() end
		local buffer, at, size, file = optional_index(buffer_count), whole(), whole(), optional_names()
		local described = buffer and buffers[buffer]
		if (buffer == nil) == (file == nil) or described and (at > described.size or size > described.size - at) then
			refuse("a picture that lies outside of its buffer, or has none")
		end
		images[place] = { name = name, type = kind, buffer = buffer, at = at, size = size, file = file }
	end

	local function optional_texture()
		--: returns(Optional(scenes.Texture))
		if not flag() then return nil end
		local image, set = index(image_count), whole()
		local wrap_u, wrap_v = choice(WRAPS), choice(WRAPS)
		local magnify, minify, between_levels = optional_choice(FILTERS), optional_choice(FILTERS), optional_choice(FILTERS)
		local offset, rotation, scale = row(2), number(), row(2)
		local texture = { image = image, set = set, wrap_u = wrap_u, wrap_v = wrap_v, magnify = magnify, minify = minify, between_levels = between_levels,
			offset = offset, rotation = rotation, scale = scale }
		--: is(texture, scenes.Texture)
		return texture
	end

	local materials = {}
	--: is(materials, List(scenes.Material))
	for place = 1, material_count do
		local name, base_color, base_color_texture = text(), row(4), optional_texture()
		local metallic, roughness, metallic_roughness_texture = number(), number(), optional_texture()
		local normal_texture, normal_scale = optional_texture(), number()
		local occlusion_texture, occlusion_strength = optional_texture(), number()
		local emissive, emissive_texture = row(3), optional_texture()
		local alpha_mode, alpha_cutoff, is_double_sided, is_unlit = choice(ALPHA_MODES), number(), flag(), flag()
		materials[place] = { name = name, base_color = base_color, base_color_texture = base_color_texture, metallic = metallic, roughness = roughness,
			metallic_roughness_texture = metallic_roughness_texture, normal_texture = normal_texture, normal_scale = normal_scale,
			occlusion_texture = occlusion_texture, occlusion_strength = occlusion_strength, emissive = emissive, emissive_texture = emissive_texture,
			alpha_mode = alpha_mode, alpha_cutoff = alpha_cutoff, is_double_sided = is_double_sided, is_unlit = is_unlit }
	end

	local cameras = {}
	--: is(cameras, List(scenes.Camera))
	for place = 1, camera_count do
		local kind, name = take(), text()
		if kind == 1 then
			local vertical_field_of_view, aspect, near, far = number(), optional_number(), number(), optional_number()
			cameras[place] = { discriminator = "perspective", name = name, vertical_field_of_view = vertical_field_of_view, aspect = aspect, near = near, far = far }
		elseif kind == 2 then
			local half_width, half_height, near, far = number(), number(), number(), number()
			cameras[place] = { discriminator = "orthographic", name = name, half_width = half_width, half_height = half_height, near = near, far = far }
		else
			refuse("a camera of a kind that isn't known")
		end
	end

	local meshes = {}
	--: is(meshes, List(scenes.Mesh))
	for place = 1, mesh_count do
		local name, primitives = text(), {}
		--: is(primitives, List(scenes.Primitive))
		for at = 1, length() do
			local mode, count, indices_view = choice(MODES), whole(), optional_view()
			local attributes = views(count)
			local position = attributes.position
			if count < 1 or not position or position.parts ~= 3 then refuse("a primitive without positions") end
			if indices_view and (indices_view.parts ~= 1 or not (indices_view.kind == "uint8" or indices_view.kind == "uint16" or indices_view.kind == "uint32")) then
				refuse("indices that aren't unsigned integers")
			end
			local targets = {}
			--: is(targets, List(Map(String, scenes.View)))
			for target = 1, length() do targets[target] = views(count) end
			primitives[at] = { mode = mode, count = count, indices = indices_view, attributes = attributes, targets = targets,
				material = optional_index(material_count), least = nil, most = nil }
		end
		meshes[place] = { name = name, primitives = primitives, weights = numbers() }
	end

	local skins = {}
	--: is(skins, List(scenes.Skin))
	for place = 1, skin_count do
		local name, joints, inverse_bind, root = text(), indices(node_count), optional_view(), optional_index(node_count)
		skins[place] = { name = name, joints = joints, inverse_bind = inverse_bind, root = root }
	end

	local nodes = {}
	--: is(nodes, List(scenes.Node))
	for place = 1, node_count do
		local name, parent, children, matrix = text(), optional_index(node_count), indices(node_count), row(16)
		local pose = nil --: is(pose, Optional(scenes.Pose))
		if flag() then
			local translation, rotation, scale = row(3), row(4), row(3)
			pose = { translation = translation, rotation = rotation, scale = scale }
		end
		local mesh, camera, skin = optional_index(mesh_count), optional_index(camera_count), optional_index(skin_count)
		local weights = nil --: is(weights, Optional(List(Number)))
		if flag() then weights = numbers() end
		-- As model_3d.gltf makes them: only with the fields that most nodes have, which takes 256 bytes instead of 448.
		local node = { name = name, parent = parent, children = children, matrix = matrix, pose = pose }
		--: is(node, scenes.Node)
		if mesh then node.mesh = mesh end
		if camera then node.camera = camera end
		if skin then node.skin = skin end
		if weights then node.weights = weights end
		nodes[place] = node
	end

	-- A forest. First: the children of a node are exactly the nodes that name it as their parent, each once.
	local is_child, waiting, reached = {}, {}, 0
	--: is(is_child, Map(Number, Boolean))
	--: is(waiting, List(Number))
	for place, node in ipairs(nodes) do
		for _, child in ipairs(node.children) do
			local below = nodes[child]
			if not below or below.parent ~= place or is_child[child] then refuse("a child of a node that has another parent, or twice") end
			is_child[child] = true
		end
		pause()
	end
	for place, node in ipairs(nodes) do
		if node.parent and not is_child[place] then refuse("a node that isn't among the children of its parent") end
		if not node.parent then waiting[#waiting + 1] = place end
	end
	-- Then: following parents ends. With the above, each node is entered at most once from those without a parent, and one that is
	-- never entered has parents that go in a circle.
	while #waiting > 0 do
		local node = nodes[table.remove(waiting) or 0]
		reached = reached + 1
		for _, child in ipairs(node and node.children or {}) do waiting[#waiting + 1] = child end
		pause()
	end
	if reached ~= node_count then refuse("nodes whose parents go in a circle") end

	local function roots()
		--: returns(List(Number))
		local list, is_listed = indices(node_count), {}
		--: is(is_listed, Map(Number, Boolean))
		for _, root in ipairs(list) do
			local node = nodes[root]
			if not node or node.parent or is_listed[root] then refuse("a root that has a parent, or twice") end
			is_listed[root] = true
		end
		return list
	end

	local first_roots, places = roots(), {}
	--: is(places, List(scenes.Place))
	for place = 1, length() do
		local name = text()
		places[place] = { name = name, roots = roots() }
	end

	local animations = {}
	--: is(animations, List(scenes.Animation))
	for place = 1, animation_count do
		local name, channels = text(), {}
		--: is(channels, List(scenes.Channel))
		for at = 1, length() do
			local node, path, times, values, interpolation = index(node_count), choice(PATHS), view(), view(), choice(INTERPOLATIONS)
			channels[at] = { node = node, path = path, times = times, values = values, interpolation = interpolation }
		end
		animations[place] = { name = name, channels = channels }
	end

	local lacks = {}
	--: is(lacks, List(scenes.SceneWarning))
	for place = 1, length() do
		local kind, said, count, is_minor, details = text(), text(), whole(), flag(), {}
		--: is(details, List(String))
		for at = 1, length() do details[at] = text() end
		lacks[place] = { warning_category = kind, text = said, count = count, is_minor = is_minor, details = details }
	end

	local function range_map()
		--: returns(scenes.GazeRangeMap)
		local input_max_degrees, output_max, curve = number(), number(), numbers()
		if #curve % 4 ~= 0 then refuse("a curve whose keys aren't four numbers each") end
		return { input_max_degrees = input_max_degrees, output_max = output_max, curve = curve }
	end
	local function read_expression()
		--: returns(scenes.AvatarExpression)
		local name, preset, is_binary, gaze_override = text(), text(), flag(), choice(GAZE_OVERRIDES)
		local morph_target_binds, material_color_binds, texture_transform_binds = {}, {}, {}
		--: is(morph_target_binds, List(scenes.AvatarMorphTargetBind)); is(material_color_binds, List(scenes.AvatarMaterialColorBind)); is(texture_transform_binds, List(scenes.AvatarTextureTransformBind))
		for place = 1, length() do morph_target_binds[place] = { morph_node = index(node_count), morph_target = whole(), morph_weight = number() } end
		for place = 1, length() do material_color_binds[place] = { color_material = index(material_count), bound_color = row(4) } end
		for place = 1, length() do texture_transform_binds[place] = { transform_material = index(material_count), bound_uv_scale = row(2), bound_uv_offset = row(2) } end
		return { expression_name = name, preset = preset, is_binary = is_binary, gaze_override = gaze_override, morph_target_binds = morph_target_binds,
			material_color_binds = material_color_binds, texture_transform_binds = texture_transform_binds }
	end
	local function read_avatar()
		--: returns(scenes.AvatarBehavior)
		local expressions, chains, colliders, constraints = {}, {}, {}, {}
		--: is(expressions, List(scenes.AvatarExpression)); is(chains, List(scenes.SpringBoneChain)); is(colliders, List(scenes.SpringBoneCollider)); is(constraints, List(scenes.NodeConstraint))
		for place = 1, length() do expressions[place] = read_expression() end
		local gaze = nil --: is(gaze, Optional(scenes.AvatarGaze))
		if flag() then
			local moves_eye_bones, head, left_eye, right_eye, offset_from_head = flag(), index(node_count), optional_index(node_count), optional_index(node_count), row(3)
			local horizontal_inner, horizontal_outer, vertical_down, vertical_up = range_map(), range_map(), range_map(), range_map()
			gaze = { moves_eye_bones = moves_eye_bones, head_node = head, left_eye = left_eye, right_eye = right_eye, offset_from_head = offset_from_head,
				horizontal_inner = horizontal_inner, horizontal_outer = horizontal_outer, vertical_down = vertical_down, vertical_up = vertical_up }
		end
		for place = 1, length() do
			local joints = {}
			--: is(joints, List(scenes.SpringBoneJoint))
			for at = 1, length() do
				local node, tail = index(node_count), optional_index(node_count)
				joints[at] = { swinging_node = node, tail_node = tail, hit_radius = number(), stiffness = number(), gravity_power = number(), gravity_direction = row(3), drag_force = number() }
				pause()
			end
			local used = {}
			--: is(used, List(Number))
			local count = length()
			-- The list of colliders comes after the chains, so these are compared with it below.
			for at = 1, count do used[at] = whole() end
			chains[place] = { chain_joints = joints, colliders = used, chain_center_node = optional_index(node_count) }
		end
		for place = 1, length() do
			local node, offset, radius = index(node_count), row(3), number()
			local capsule_tail = nil --: is(capsule_tail, Optional(List(Number)))
			if flag() then capsule_tail = row(3) end
			colliders[place] = { collider_node = node, collider_offset = offset, radius = radius, capsule_tail = capsule_tail }
		end
		for _, chain in ipairs(chains) do
			for _, collider in ipairs(chain.colliders) do
				if collider < 1 or collider > #colliders then refuse("a collider that isn't there") end
			end
			pause()
		end
		for place = 1, length() do
			local node, source, kind, axis, weight = index(node_count), index(node_count), choice(CONSTRAINT_KINDS), row(3), number()
			constraints[place] = { constrained_node = node, constraint_source_node = source, constraint_kind = kind, axis = axis, constraint_weight = weight }
		end
		return { avatar_expressions = expressions, gaze = gaze, spring_bone_chains = chains, spring_bone_colliders = colliders, node_constraints = constraints }
	end

	local front = number()
	local avatar = nil --: is(avatar, Optional(scenes.AvatarBehavior))
	if flag() then avatar = read_avatar() end
	local scene = { nodes = nodes, roots = first_roots, places = places, meshes = meshes, materials = materials, images = images, cameras = cameras,
		skins = skins, animations = animations, buffers = buffers, lacks = lacks, front = front, avatar = avatar }
	--: is(scene, scenes.Scene)
	return scene
end

M.Putting, M.Taking = Putting, Taking

return M
