-- VRM avatars of versions 0 and 1: what model_3d.gltf reads of one, how model_3d.avatar_motion moves it, and how that
-- moves vertices (model_3d.scene_deformation). The models are made up here.
local avatar_motion = require("model_3d.avatar_motion")
local gltf = require("model_3d.gltf")
local json = require("web.json")
local mesh_deformation = require("model_3d.mesh_deformation")
local scene_deformation = require("model_3d.scene_deformation")
local scene_serialization = require("model_3d.scene_serialization")
local support = ...

local eq, memory = support.eq, support.memory

local T = {}

local function near(got, want, what)
	--: is(got, Number); is(want, Number); is(what, String)
	--: returns()
	if math.abs(got - want) > 1e-3 then error(("%s: %.5f, and %.5f was expected"):format(what, got, want), 2) end
end

-- The bytes of these numbers, as the buffer of a glTF file has them.
local function float_bytes(numbers)
	--: is(numbers, List(Number))
	--: returns(String)
	local words = memory.UInt32s(#numbers)
	for at, number in ipairs(numbers) do words:floats():set(at - 1, number) end
	return words:bytes():text(0, 4 * #numbers)
end
local function word_bytes(numbers)
	--: is(numbers, List(Number))
	--: returns(String)
	local words = memory.UInt32s(#numbers)
	for at, number in ipairs(numbers) do words:set(at - 1, number) end
	return words:bytes():text(0, 4 * #numbers)
end

--: TestJsonValue = OneOf(String, Number, Boolean, Map(OneOf(Number, String), TestJsonValue))

-- A Lua table as JSON: a list if it has a first element, and an object otherwise.
local function json_text(value)
	--: is(value, TestJsonValue)
	--: returns(String)
	if type(value) == "string" then return json.serialize_text(value) end
	if type(value) == "number" then return json.serialize_number(value) end
	if type(value) == "boolean" then return tostring(value) end
	local parts = {} --: is(parts, List(String))
	if type(value) ~= "table" then error("this has no JSON") end
	if value[1] ~= nil then
		for _, item in ipairs(value) do parts[#parts + 1] = json_text(item) end
		return "[" .. table.concat(parts, ",") .. "]"
	end
	for name, item in pairs(value) do parts[#parts + 1] = json_text(name) .. ":" .. json_text(item) end
	return "{" .. table.concat(parts, ",") .. "}"
end

-- Nodes as the file numbers them, from 0: 0 the root, 1 the head (1.5 m up), 2 and 3 two bones of hair that stick out to
-- the side of the head, 4 and 5 the eyes, 6 a skinned mesh of one triangle whose third corner hangs on the second hair
-- bone, 7 a node that follows the head's rotation.
local function make_nodes()
	return {
		{ children = { 1, 6, 7 } },
		{ translation = { 0, 1.5, 0 }, children = { 2, 4, 5 } },
		{ translation = { 0.1, 0, 0 }, children = { 3 } },
		{ translation = { 0.2, 0, 0 } },
		{ translation = { 0.03, 0.06, 0.05 } },
		{ translation = { -0.03, 0.06, 0.05 } },
		{ mesh = 0, skin = 0 },
		{ name = "follower" },
	}
end

-- A GLB with these nodes and extensions. The mesh has two morph targets, which move its first corner by 1 along x and y.
local function make_glb(nodes, extensions)
	--: is(nodes, List(Map(String, TestJsonValue))); is(extensions, TestJsonValue)
	--: returns(String)
	local positions = float_bytes({ 0, 1.5, 0, 0.1, 1.5, 0, 0.3, 1.5, 0 })
	local first_target, second_target = float_bytes({ 1, 0, 0, 0, 0, 0, 0, 0, 0 }), float_bytes({ 0, 1, 0, 0, 0, 0, 0, 0, 0 })
	-- Every corner hangs on one joint: the first two on the head, the third on the second hair bone.
	local joints, weights = word_bytes({ 0, 0, 1 }), float_bytes({ 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0 })
	local inverse_bind = float_bytes({ 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, -1.5, 0, 1, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, -0.3, -1.5, 0, 1 })
	local binary = positions .. first_target .. second_target .. joints .. weights .. inverse_bind
	local views, at = {}, 0
	--: is(views, List(TestJsonValue))
	for _, part in ipairs({ positions, first_target, second_target, joints, weights, inverse_bind }) do
		views[#views + 1] = { buffer = 0, byteOffset = at, byteLength = #part }
		at = at + #part
	end
	local text = json_text({ asset = { version = "2.0" }, extensions = extensions, scene = 0, scenes = { { nodes = { 0 } } }, nodes = nodes,
		buffers = { { byteLength = #binary } }, bufferViews = views,
		accessors = { { bufferView = 0, componentType = 5126, count = 3, type = "VEC3", min = { 0, 1.5, 0 }, max = { 0.3, 1.5, 0 } }, { bufferView = 1, componentType = 5126, count = 3, type = "VEC3" },
			{ bufferView = 2, componentType = 5126, count = 3, type = "VEC3" }, { bufferView = 3, componentType = 5121, count = 3, type = "VEC4" },
			{ bufferView = 4, componentType = 5126, count = 3, type = "VEC4" }, { bufferView = 5, componentType = 5126, count = 2, type = "MAT4" } },
		materials = { { name = "skin", pbrMetallicRoughness = { baseColorFactor = { 1, 1, 1, 1 } } } },
		meshes = { { primitives = { { attributes = { POSITION = 0, JOINTS_0 = 3, WEIGHTS_0 = 4 }, material = 0, targets = { { POSITION = 1 }, { POSITION = 2 } } } } } },
		skins = { { joints = { 1, 3 }, inverseBindMatrices = 5 } } })
	text = text .. (" "):rep(-#text % 4)
	return "glTF" .. word_bytes({ 2, 28 + #text + #binary, #text, 0x4E4F534A }) .. text .. word_bytes({ #binary, 0x004E4942 }) .. binary
end

local function make_version_1_glb()
	local nodes = make_nodes()
	nodes[8].extensions = { VRMC_node_constraint = { specVersion = "1.0", constraint = { rotation = { source = 1, weight = 0.5 } } } }
	return make_glb(nodes, {
		VRMC_vrm = { specVersion = "1.0", humanoid = { humanBones = { head = { node = 1 }, leftEye = { node = 4 }, rightEye = { node = 5 } } },
			lookAt = { type = "bone", offsetFromHeadBone = { 0, 0.06, 0 }, rangeMapHorizontalInner = { inputMaxValue = 90, outputScale = 10 }, rangeMapHorizontalOuter = { inputMaxValue = 90, outputScale = 10 },
				rangeMapVerticalDown = { inputMaxValue = 90, outputScale = 10 }, rangeMapVerticalUp = { inputMaxValue = 90, outputScale = 10 } },
			expressions = { preset = { happy = { morphTargetBinds = { { node = 6, index = 0, weight = 0.5 } }, materialColorBinds = { { material = 0, type = "color", targetValue = { 1, 0, 0, 1 } } } } },
				custom = { Wink = { isBinary = true, morphTargetBinds = { { node = 6, index = 1, weight = 1 } } } } } },
		VRMC_springBone = { specVersion = "1.0", colliders = { { node = 1, shape = { sphere = { offset = { 0.2, -0.25, 0 }, radius = 0.1 } } } }, colliderGroups = { { colliders = { 0 } } },
			springs = { { joints = { { node = 2, stiffness = 0.2, gravityPower = 1, dragForce = 0.4, hitRadius = 0.02 }, { node = 3 } }, colliderGroups = { 0 } } } },
	})
end

local function make_version_0_glb()
	return make_glb(make_nodes(), { VRM = { specVersion = "0.0", humanoid = { humanBones = { { bone = "head", node = 1 }, { bone = "leftEye", node = 4 }, { bone = "rightEye", node = 5 } } },
		firstPerson = { lookAtTypeName = "Bone", firstPersonBoneOffset = { x = 0, y = 0.06, z = 0 }, lookAtHorizontalOuter = { xRange = 90, yRange = 10 }, lookAtHorizontalInner = { xRange = 90, yRange = 8 } },
		blendShapeMaster = { blendShapeGroups = { { name = "Joy", presetName = "joy", binds = { { mesh = 0, index = 0, weight = 50 } }, materialValues = { { materialName = "skin", propertyName = "_Color", targetValue = { 1, 0, 0, 1 } } } } } },
		secondaryAnimation = { boneGroups = { { stiffiness = 0.2, gravityPower = 1, gravityDir = { x = 0, y = -1, z = 0 }, dragForce = 0.4, hitRadius = 0.02, bones = { 2 }, colliderGroups = { 0 } } },
			colliderGroups = { { node = 1, colliders = { { offset = { x = 0.2, y = -0.25, z = 0 }, radius = 0.1 } } } } } } })
end

local function read_scene(glb)
	--: is(glb, String)
	local scene, why = gltf.read(gltf.make_source(glb))
	assert(scene, why)
	local buffer = assert(scene.buffers[1])
	local bytes = memory.Bytes(buffer.size)
	bytes:write_string(0, glb:sub(buffer.at + 1, buffer.at + buffer.size))
	return scene, { [1] = bytes:view(0, buffer.size) }
end

-- For computations that aren't sliced.
local function pause() end

-- Lets the motion go on until it rests. Returns after how much time (ms).
local function settle(motion)
	--: is(motion, avatar_motion.AvatarMotion)
	--: returns(Number)
	for step = 1, 600 do
		motion.advance_motion_by_elapsed_ms(1000 / 60, pause)
		if motion.is_avatar_at_rest() then return step * 1000 / 60 end
	end
	error("it doesn't come to rest")
end

local function third_corner(scene, views, pose)
	local deformed = assert(scene_deformation.list_deformed_primitives(scene)[1])
	local deformer = mesh_deformation.create_deformer(scene_deformation.read_vertices(scene, views, deformed, pause), pause)
	local positions = {} --: is(positions, List(Number))
	deformer.deform_vertices(pose.node_matrices, scene_deformation.find_morph_weights(scene, pose, deformed.node_index), positions, {}, pause)
	return positions
end

local function check_avatar(glb, happy_name, inner_eye_degrees)
	--: is(glb, String); is(happy_name, String); is(inner_eye_degrees, Number)
	--: returns()
	local scene, views = read_scene(glb)
	local behavior = assert(scene.avatar, "no avatar")
	eq(behavior.avatar_expressions[1].expression_name, happy_name)
	eq(behavior.avatar_expressions[1].preset, "happy")
	assert(behavior.gaze and behavior.gaze.moves_eye_bones)
	eq(#behavior.spring_bone_chains, 1)
	eq(#behavior.spring_bone_colliders, 1)

	local motion = assert(avatar_motion(scene, support.now_ms, pause))
	eq(motion.is_avatar_at_rest(), false, "the hair hasn't settled")
	-- A model of version 0 faces -Z.
	local front_z = scene.front == 0 and 1 or -1
	motion.set_viewer_position({ 0, 1.56, 3 * front_z })
	eq(motion.advance_motion_by_elapsed_ms(0, pause), true)
	local took_ms = settle(motion)
	assert(took_ms > 100 and took_ms < 5000, "rests after " .. took_ms .. " ms")
	eq(motion.advance_motion_by_elapsed_ms(1000, pause), false, "nothing moves at rest")

	-- Gravity has bent the hair down, and it keeps its length.
	local pose = motion.get_avatar_pose()
	local root, tip = pose.node_matrices[3], pose.node_matrices[4]
	assert(tip[14] < 1.49, "the hair hangs: " .. tip[14])
	near(math.sqrt((tip[13] - root[13]) ^ 2 + (tip[14] - root[14]) ^ 2 + (tip[15] - root[15]) ^ 2), 0.2, "the length of the hair")
	-- The collider keeps the end of the hair out, up to what keeping the hair's length brings it back in, as the
	-- specification does.
	local away = math.sqrt((tip[13] - 0.2) ^ 2 + (tip[14] - 1.25) ^ 2 + tip[15] ^ 2)
	assert(away > 0.115, "the end of the hair is in the collider: " .. away)

	-- The skin follows the hair.
	local corners = third_corner(scene, views, pose)
	near(corners[7], tip[13], "the corner on the hair, x")
	near(corners[8], tip[14], "the corner on the hair, y")

	-- An expression.
	motion.set_chosen_expression(1)
	eq(motion.is_avatar_at_rest(), false)
	eq(motion.advance_motion_by_elapsed_ms(0, pause), true)
	eq(motion.is_avatar_at_rest(), true, "an expression alone takes one step")
	pose = motion.get_avatar_pose()
	near(pose.morph_weights_by_node[7][1], 0.5, "the morph weight")
	near(third_corner(scene, views, pose)[1], 0.5, "the morphed corner, x")
	near(pose.base_color_by_material[1][2], 0, "the material's green")
	motion.set_chosen_expression(0)
	eq(motion.advance_motion_by_elapsed_ms(0, pause), true)
	near(motion.get_avatar_pose().morph_weights_by_node[7][1], 0, "no expression")

	-- The eyes look at a viewer who is to the model's left and front, by 45 degrees.
	motion.set_viewer_position({ 3 * front_z, 1.56, 3.05 * front_z })
	eq(motion.advance_motion_by_elapsed_ms(0, pause), true)
	pose = motion.get_avatar_pose()
	-- The left eye turns outward, the right one inward.
	local left, right = pose.node_matrices[5], pose.node_matrices[6]
	near(math.deg(math.atan2(left[9], left[11])), math.deg(math.atan2(3, 3.05)) * 10 / 90, "the left eye")
	near(math.deg(math.atan2(right[9], right[11])), math.deg(math.atan2(3, 3.05)) * inner_eye_degrees / 90, "the right eye")
	motion.set_gaze_follows_viewer(false)
	eq(motion.advance_motion_by_elapsed_ms(0, pause), true)
	near(motion.get_avatar_pose().node_matrices[5][9], 0, "looking ahead")

	-- Turning the model makes the hair swing, and it comes to rest again. Where it rests can differ, as it can slide
	-- around the collider.
	local before = motion.get_avatar_pose().node_matrices[4]
	motion.turn_model_by_radians(math.pi / 2)
	eq(motion.is_avatar_at_rest(), false)
	motion.advance_motion_by_elapsed_ms(1000 / 60, pause)
	local swinging = motion.get_avatar_pose().node_matrices[4]
	assert(math.abs(swinging[13] - before[13]) + math.abs(swinging[15] - before[15]) > 0.01, "the hair lags behind")
	settle(motion)
	local turned_back = motion.get_avatar_pose()
	root, tip = turned_back.node_matrices[3], turned_back.node_matrices[4]
	assert(tip[14] < 1.49, "the hair hangs: " .. tip[14])
	near(math.sqrt((tip[13] - root[13]) ^ 2 + (tip[14] - root[14]) ^ 2 + (tip[15] - root[15]) ^ 2), 0.2, "the length of the hair")
end

local function eq_tables(got, want, what)
	--: is(got, T); is(want, T); is(what, String)
	--: returns()
	if type(got) ~= "table" or type(want) ~= "table" then return eq(got, want, what) end
	for name, value in pairs(want) do eq_tables(got[name], value, what .. "." .. tostring(name)) end
	for name in pairs(got) do
		if want[name] == nil then error(what .. "." .. tostring(name) .. " wasn't there") end
	end
end

function T.version_1_avatar()
	check_avatar(make_version_1_glb(), "Happy", 10)
end

function T.version_0_avatar()
	check_avatar(make_version_0_glb(), "Joy", 8)
end

function T.binary_expressions_and_constraints()
	local scene = read_scene(make_version_1_glb())
	local behavior = assert(scene.avatar)
	eq(behavior.avatar_expressions[2].expression_name, "Wink")
	eq(behavior.avatar_expressions[2].is_binary, true)
	eq(#behavior.node_constraints, 1)
	eq(behavior.node_constraints[1].constraint_kind, "rotation")
end

function T.the_process_that_reads_a_file_passes_the_avatar_on()
	for _, glb in ipairs({ make_version_0_glb(), make_version_1_glb() }) do
		local scene = read_scene(glb)
		local numbers, texts, next_number, next_text = {}, {}, 0, 0
		--: is(numbers, List(Number)); is(texts, List(String))
		scene_serialization.write(scene, { put_number = function(number) numbers[#numbers + 1] = number end, put_text = function(text) texts[#texts + 1] = text end,
			put_bytes = function(bytes) texts[#texts + 1] = bytes end })
		local function take_text()
			next_text = next_text + 1
			return texts[next_text] or ""
		end
		local again = scene_serialization.read({ take_number = function()
			next_number = next_number + 1
			return numbers[next_number] or 0
		end, take_text = take_text, take_bytes = take_text, count_left = function() return #numbers - next_number end, pause = function() end }, 2 ^ 20)
		eq(next_number, #numbers)
		eq_tables(again.avatar, scene.avatar, "avatar")
	end
end

return T
