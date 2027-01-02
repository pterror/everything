-- What a VRM file says its avatar does (https://github.com/vrm-c/vrm-specification), as a Scene's AvatarBehavior
-- (model_3d.scene): expressions, where the eyes look, spring bones and node constraints. Version 0.x has them under the
-- extension `VRM`, version 1.0 under `VRMC_vrm`, `VRMC_springBone` and `VRMC_node_constraint`. model_3d.gltf calls this
-- in the locked process that reads a file. model_3d.vrm reads what a file says about itself instead.
--
--   vrm_avatar_behavior.read(root, mapping) -> the AvatarBehavior, or nil if the file isn't a VRM
--     root: the fields of the file's JSON. mapping: a VrmSceneMapping: what of the file became what in the Scene
--
-- Where 0.x differs: it faces -Z, and offsets from bones have the opposite sign in Z (its specification calls them
-- left-handed). Weights of morph targets are from 0 to 100, bound to meshes instead of nodes. Colors of materials are
-- sRGB, and materials are named instead of numbered. A texture's offset is counted from the bottom. Spring bones are
-- whole trees below the named nodes, and the last bone of a branch has an end 7 cm beyond it. Where its specification
-- says nothing, such as for values that a file leaves out, this does what UniVRM and three-vrm do.
local json = require("web.json")
local scenes = require("model_3d.scene")

local M = {}

--: local Json = json.Json
-- scene_nodes: the Scene's, in which a node of the file has its number plus 1. node_extensions_by_position: by node, the `extensions` of
-- the file's node. mesh_index_by_file_position, material_index_by_file_position: by a mesh's or material's number in the file plus 1, its number in the Scene.
-- material_name_by_file_position: by a material's number in the file plus 1, its name.
--: VrmSceneMapping = { scene_nodes = List(scenes.Node), node_extensions_by_position = Map(Number, Json), mesh_index_by_file_position = Map(Number, Number),
--:     material_index_by_file_position = Map(Number, Number), material_name_by_file_position = Map(Number, String) }


local EMPTY_FIELDS = {}
--: is(EMPTY_FIELDS, Map(String, Json))
local EMPTY_ITEMS = {}
--: is(EMPTY_ITEMS, List(Json))

local function fields_of(value)
	--: is(value, Optional(Json))
	--: returns(Map(String, Json))
	if type(value) == "table" and value.discriminator == "object" then return value.fields end
	return EMPTY_FIELDS
end

local function items_of(value)
	--: is(value, Optional(Json))
	--: returns(List(Json))
	if type(value) == "table" and value.discriminator == "list" then return value.items end
	return EMPTY_ITEMS
end

local function text_or(value, default)
	--: is(value, Optional(Json)); is(default, String)
	--: returns(String)
	if type(value) == "string" then return value end
	return default
end

local function number_or(value, default)
	--: is(value, Optional(Json)); is(default, Number)
	--: returns(Number)
	if type(value) == "number" then return value end
	return default
end

-- The number in a list of `count` that a number of the file names, counted from 1, or nil.
local function index_of(value, count)
	--: is(value, Optional(Json)); is(count, Number)
	--: returns(Optional(Number))
	if type(value) == "number" and value >= 0 and value < count and value % 1 == 0 then return value + 1 end
	return nil
end

-- The numbers of a list, each that is missing or isn't a number as in `default`, which also says how many.
local function numbers_or(value, default)
	--: is(value, Optional(Json)); is(default, List(Number))
	--: returns(List(Number))
	local items, out = items_of(value), {} --: is(out, List(Number))
	for i, fallback in ipairs(default) do out[i] = number_or(items[i], fallback) end
	return out
end

-- A vector that version 0.x writes as { x, y, z }.
local function xyz_of(value, default)
	--: is(value, Optional(Json)); is(default, List(Number))
	--: returns(List(Number))
	local fields = fields_of(value)
	return { number_or(fields.x, default[1] or 0), number_or(fields.y, default[2] or 0), number_or(fields.z, default[3] or 0) }
end

local function opposite_z(vector)
	--: is(vector, List(Number))
	--: returns(List(Number))
	return { vector[1] or 0, vector[2] or 0, -(vector[3] or 0) }
end

local function linear_from_srgb(value)
	--: is(value, Number)
	--: returns(Number)
	if value <= 0.04045 then return value / 12.92 end
	return ((value + 0.055) / 1.055) ^ 2.4
end

-- Version 0.x's preset names by version 1's, in the order in which expressions are listed.
local PRESETS = { "happy", "angry", "sad", "relaxed", "surprised", "neutral", "aa", "ih", "ou", "ee", "oh", "blink", "blinkLeft", "blinkRight", "lookUp", "lookDown", "lookLeft", "lookRight" }
--: is(PRESETS, List(String))
local PRESET_LABELS = { happy = "Happy", angry = "Angry", sad = "Sad", relaxed = "Relaxed", surprised = "Surprised", neutral = "Neutral", aa = "Mouth: aa", ih = "Mouth: ih",
	ou = "Mouth: ou", ee = "Mouth: ee", oh = "Mouth: oh", blink = "Blink", blinkLeft = "Blink left", blinkRight = "Blink right", lookUp = "Look up", lookDown = "Look down",
	lookLeft = "Look left", lookRight = "Look right" }
--: is(PRESET_LABELS, Map(String, String))
local PRESET_OF_VERSION_0 = { joy = "happy", angry = "angry", sorrow = "sad", fun = "relaxed", neutral = "neutral", a = "aa", i = "ih", u = "ou", e = "ee", o = "oh",
	blink = "blink", blink_l = "blinkLeft", blink_r = "blinkRight", lookup = "lookUp", lookdown = "lookDown", lookleft = "lookLeft", lookright = "lookRight" }
--: is(PRESET_OF_VERSION_0, Map(String, String))

local function read_version_1_expressions(vrm, mapping)
	--: is(vrm, Map(String, Json)); is(mapping, VrmSceneMapping)
	--: returns(List(scenes.AvatarExpression))
	local out = {} --: is(out, List(scenes.AvatarExpression))
	local function add(name, preset, fields)
		--: is(name, String); is(preset, String); is(fields, Map(String, Json))
		--: returns()
		local morphs, colors, transforms = {}, {}, {}
		--: is(morphs, List(scenes.AvatarMorphTargetBind)); is(colors, List(scenes.AvatarMaterialColorBind)); is(transforms, List(scenes.AvatarTextureTransformBind))
		for _, raw in ipairs(items_of(fields.morphTargetBinds)) do
			local bind = fields_of(raw)
			local node, target = index_of(bind.node, #mapping.scene_nodes), bind.index
			if node and type(target) == "number" and target >= 0 and target % 1 == 0 and target < 2 ^ 31 then
				morphs[#morphs + 1] = { morph_node = node, morph_target = target + 1, morph_weight = number_or(bind.weight, 1) }
			end
		end
		for _, raw in ipairs(items_of(fields.materialColorBinds)) do
			local bind = fields_of(raw)
			local material = type(bind.material) == "number" and mapping.material_index_by_file_position[bind.material + 1] or nil
			-- Only the base color is drawn, so the other colors are left out.
			if material and bind.type == "color" then colors[#colors + 1] = { color_material = material, bound_color = numbers_or(bind.targetValue, { 1, 1, 1, 1 }) } end
		end
		for _, raw in ipairs(items_of(fields.textureTransformBinds)) do
			local bind = fields_of(raw)
			local material = type(bind.material) == "number" and mapping.material_index_by_file_position[bind.material + 1] or nil
			if material then transforms[#transforms + 1] = { transform_material = material, bound_uv_scale = numbers_or(bind.scale, { 1, 1 }), bound_uv_offset = numbers_or(bind.offset, { 0, 0 }) } end
		end
		local override = text_or(fields.overrideLookAt, "none")
		out[#out + 1] = { expression_name = name, preset = preset, is_binary = fields.isBinary == true, gaze_override = (override == "block" or override == "blend") and override or "none",
			morph_target_binds = morphs, material_color_binds = colors, texture_transform_binds = transforms }
	end
	local expressions = fields_of(vrm.expressions)
	local presets = fields_of(expressions.preset)
	for _, preset in ipairs(PRESETS) do
		if presets[preset] ~= nil then add(PRESET_LABELS[preset] or preset, preset, fields_of(presets[preset])) end
	end
	local custom, names = fields_of(expressions.custom), {} --: is(names, List(String))
	for name in pairs(custom) do names[#names + 1] = name end
	table.sort(names)
	for _, name in ipairs(names) do add(name, "", fields_of(custom[name])) end
	return out
end

local function read_version_0_expressions(vrm, mapping)
	--: is(vrm, Map(String, Json)); is(mapping, VrmSceneMapping)
	--: returns(List(scenes.AvatarExpression))
	local nodes_of_mesh = {} --: is(nodes_of_mesh, Map(Number, List(Number)))
	for at, node in ipairs(mapping.scene_nodes) do
		local mesh = node.mesh
		if mesh then
			local list = nodes_of_mesh[mesh] or {}
			--: is(list, List(Number))
			list[#list + 1], nodes_of_mesh[mesh] = at, list
		end
	end
	local materials_named = {} --: is(materials_named, Map(String, List(Number)))
	for position, name in pairs(mapping.material_name_by_file_position) do
		local material = mapping.material_index_by_file_position[position]
		if material then
			local list = materials_named[name] or {}
			--: is(list, List(Number))
			list[#list + 1], materials_named[name] = material, list
		end
	end
	local out = {} --: is(out, List(scenes.AvatarExpression))
	-- So that a file can't make a long list out of a short one: each bind of the file becomes one for each node of its mesh.
	local binds_left = 65536
	for _, raw in ipairs(items_of(fields_of(vrm.blendShapeMaster).blendShapeGroups)) do
		local group = fields_of(raw)
		local preset = PRESET_OF_VERSION_0[text_or(group.presetName, "")] or ""
		local name = text_or(group.name, "")
		if name == "" then name = PRESET_LABELS[preset] or "Expression " .. (#out + 1) end
		local morphs, colors, transforms = {}, {}, {}
		--: is(morphs, List(scenes.AvatarMorphTargetBind)); is(colors, List(scenes.AvatarMaterialColorBind)); is(transforms, List(scenes.AvatarTextureTransformBind))
		for _, raw_bind in ipairs(items_of(group.binds)) do
			local bind = fields_of(raw_bind)
			local mesh = type(bind.mesh) == "number" and mapping.mesh_index_by_file_position[bind.mesh + 1] or nil
			local target = bind.index
			if mesh and type(target) == "number" and target >= 0 and target % 1 == 0 and target < 2 ^ 31 then
				for _, node in ipairs(nodes_of_mesh[mesh] or {}) do
					if binds_left > 0 then
						binds_left = binds_left - 1
						morphs[#morphs + 1] = { morph_node = node, morph_target = target + 1, morph_weight = number_or(bind.weight, 100) / 100 }
					end
				end
			end
		end
		for _, raw_value in ipairs(items_of(group.materialValues)) do
			local value = fields_of(raw_value)
			local property = text_or(value.propertyName, "")
			if property == "_Color" or property == "_MainTex_ST" then
				for _, material in ipairs(materials_named[text_or(value.materialName, "")] or {}) do
					if binds_left > 0 then
						binds_left = binds_left - 1
						if property == "_Color" then
							local color = numbers_or(value.targetValue, { 1, 1, 1, 1 })
							colors[#colors + 1] = { color_material = material, bound_color = { linear_from_srgb(color[1] or 1), linear_from_srgb(color[2] or 1), linear_from_srgb(color[3] or 1), color[4] or 1 } }
						else
							local st = numbers_or(value.targetValue, { 1, 1, 0, 0 })
							transforms[#transforms + 1] = { transform_material = material, bound_uv_scale = { st[1] or 1, st[2] or 1 }, bound_uv_offset = { st[3] or 0, 1 - (st[4] or 0) - (st[2] or 1) } }
						end
					end
				end
			end
		end
		out[#out + 1] = { expression_name = name, preset = preset, is_binary = group.isBinary == true, gaze_override = "none", morph_target_binds = morphs,
			material_color_binds = colors, texture_transform_binds = transforms }
	end
	return out
end

-- By the humanoid bone's name, its node.
local function read_bones(vrm, is_version_0, node_count)
	--: is(vrm, Map(String, Json)); is(is_version_0, Boolean); is(node_count, Number)
	--: returns(Map(String, Number))
	local bones, out = fields_of(vrm.humanoid).humanBones, {} --: is(out, Map(String, Number))
	if is_version_0 then
		for _, raw in ipairs(items_of(bones)) do
			local bone = fields_of(raw)
			out[text_or(bone.bone, "")] = index_of(bone.node, node_count)
		end
	else
		for name, raw in pairs(fields_of(bones)) do out[name] = index_of(fields_of(raw).node, node_count) end
	end
	return out
end

local function read_version_1_gaze(vrm, bones)
	--: is(vrm, Map(String, Json)); is(bones, Map(String, Number))
	--: returns(Optional(scenes.AvatarGaze))
	local head = bones.head
	if vrm.lookAt == nil or not head then return nil end
	local look = fields_of(vrm.lookAt)
	local moves_eye_bones = look.type ~= "expression"
	local function range_map(value)
		--: is(value, Optional(Json))
		--: returns(scenes.GazeRangeMap)
		local map = fields_of(value)
		local curve = {} --: is(curve, List(Number))
		return { input_max_degrees = number_or(map.inputMaxValue, 90), output_max = number_or(map.outputScale, moves_eye_bones and 10 or 1), curve = curve }
	end
	return { moves_eye_bones = moves_eye_bones, head_node = head, left_eye = bones.leftEye, right_eye = bones.rightEye,
		offset_from_head = numbers_or(look.offsetFromHeadBone, { 0, 0.06, 0 }), horizontal_inner = range_map(look.rangeMapHorizontalInner),
		horizontal_outer = range_map(look.rangeMapHorizontalOuter), vertical_down = range_map(look.rangeMapVerticalDown), vertical_up = range_map(look.rangeMapVerticalUp) }
end

local function read_version_0_gaze(vrm, bones, node_count)
	--: is(vrm, Map(String, Json)); is(bones, Map(String, Number)); is(node_count, Number)
	--: returns(Optional(scenes.AvatarGaze))
	local first_person = fields_of(vrm.firstPerson)
	local head = index_of(first_person.firstPersonBone, node_count) or bones.head
	if not head then return nil end
	local moves_eye_bones = first_person.lookAtTypeName ~= "BlendShape"
	local function range_map(value)
		--: is(value, Optional(Json))
		--: returns(scenes.GazeRangeMap)
		local map = fields_of(value)
		local keys, curve = items_of(map.curve), {} --: is(curve, List(Number))
		for i = 1, #keys - #keys % 4 do curve[i] = number_or(keys[i], 0) end
		return { input_max_degrees = number_or(map.xRange, 90), output_max = number_or(map.yRange, 10) / (moves_eye_bones and 1 or 100), curve = curve }
	end
	local offset = opposite_z(xyz_of(first_person.firstPersonBoneOffset, { 0, 0.06, 0 }))
	return { moves_eye_bones = moves_eye_bones, head_node = head, left_eye = bones.leftEye, right_eye = bones.rightEye, offset_from_head = offset,
		horizontal_inner = range_map(first_person.lookAtHorizontalInner), horizontal_outer = range_map(first_person.lookAtHorizontalOuter),
		vertical_down = range_map(first_person.lookAtVerticalDown), vertical_up = range_map(first_person.lookAtVerticalUp) }
end

local function read_version_1_springs(extensions, mapping)
	--: is(extensions, Map(String, Json)); is(mapping, VrmSceneMapping)
	--: returns(List(scenes.SpringBoneChain), List(scenes.SpringBoneCollider))
	local nodes = mapping.scene_nodes
	local spring = fields_of(extensions.VRMC_springBone)
	local colliders, collider_at = {}, {}
	--: is(colliders, List(scenes.SpringBoneCollider)); is(collider_at, Map(Number, Number))
	for position, raw in ipairs(items_of(spring.colliders)) do
		local collider = fields_of(raw)
		local node, shape = index_of(collider.node, #nodes), fields_of(collider.shape)
		local is_capsule = shape.capsule ~= nil
		local form = fields_of(is_capsule and shape.capsule or shape.sphere)
		if node and (shape.capsule ~= nil or shape.sphere ~= nil) then
			colliders[#colliders + 1] = { collider_node = node, collider_offset = numbers_or(form.offset, { 0, 0, 0 }), radius = number_or(form.radius, 0),
				capsule_tail = is_capsule and numbers_or(form.tail, { 0, 0, 0 }) or nil }
			collider_at[position] = #colliders
		end
	end
	local groups = items_of(spring.colliderGroups)
	local chains, is_head = {}, {}
	--: is(chains, List(scenes.SpringBoneChain)); is(is_head, Set(Number))
	for _, raw in ipairs(items_of(spring.springs)) do
		local chain = fields_of(raw)
		local joints = {} --: is(joints, List(scenes.SpringBoneJoint))
		local raw_joints = items_of(chain.joints)
		for at = 1, #raw_joints - 1 do
			local joint = fields_of(raw_joints[at])
			local node, tail = index_of(joint.node, #nodes), index_of(fields_of(raw_joints[at + 1]).node, #nodes)
			if node and tail and not is_head[node] then
				is_head[node] = true
				joints[#joints + 1] = { swinging_node = node, tail_node = tail, hit_radius = number_or(joint.hitRadius, 0), stiffness = number_or(joint.stiffness, 1),
					gravity_power = number_or(joint.gravityPower, 0), gravity_direction = numbers_or(joint.gravityDir, { 0, -1, 0 }), drag_force = number_or(joint.dragForce, 0.5) }
			end
		end
		local used, is_used, is_group_taken = {}, {}, {}
		--: is(used, List(Number)); is(is_used, Set(Number)); is(is_group_taken, Set(Number))
		for _, raw_group in ipairs(items_of(chain.colliderGroups)) do
			local group = index_of(raw_group, #groups)
			if group and not is_group_taken[group] then
				is_group_taken[group] = true
				for _, raw_collider in ipairs(items_of(fields_of(groups[group]).colliders)) do
					local at = type(raw_collider) == "number" and collider_at[raw_collider + 1] or nil
					if at and not is_used[at] then used[#used + 1], is_used[at] = at, true end
				end
			end
		end
		if #joints > 0 then chains[#chains + 1] = { chain_joints = joints, colliders = used, chain_center_node = index_of(chain.center, #nodes) } end
	end
	return chains, colliders
end

local function read_version_0_springs(vrm, mapping)
	--: is(vrm, Map(String, Json)); is(mapping, VrmSceneMapping)
	--: returns(List(scenes.SpringBoneChain), List(scenes.SpringBoneCollider))
	local nodes = mapping.scene_nodes
	local animation = fields_of(vrm.secondaryAnimation)
	local colliders, colliders_of_group = {}, {}
	--: is(colliders, List(scenes.SpringBoneCollider)); is(colliders_of_group, List(List(Number)))
	for position, raw in ipairs(items_of(animation.colliderGroups)) do
		local group = fields_of(raw)
		local node, own = index_of(group.node, #nodes), {} --: is(own, List(Number))
		for _, raw_collider in ipairs(items_of(group.colliders)) do
			local collider = fields_of(raw_collider)
			if node then
				colliders[#colliders + 1] = { collider_node = node, collider_offset = opposite_z(xyz_of(collider.offset, { 0, 0, 0 })), radius = number_or(collider.radius, 0), capsule_tail = nil }
				own[#own + 1] = #colliders
			end
		end
		colliders_of_group[position] = own
	end
	local chains, is_taken = {}, {}
	--: is(chains, List(scenes.SpringBoneChain)); is(is_taken, Set(Number))
	for _, raw in ipairs(items_of(animation.boneGroups)) do
		local group = fields_of(raw)
		local stiffness, drag = number_or(group.stiffiness, 1), number_or(group.dragForce, 0.4)
		local gravity_power, gravity_direction = number_or(group.gravityPower, 0), xyz_of(group.gravityDir, { 0, -1, 0 })
		local hit_radius = number_or(group.hitRadius, 0.02)
		local used, is_group_taken = {}, {}
		--: is(used, List(Number)); is(is_group_taken, Set(Number))
		for _, raw_group in ipairs(items_of(group.colliderGroups)) do
			local at = index_of(raw_group, #colliders_of_group)
			if at and not is_group_taken[at] then
				is_group_taken[at] = true
				for _, collider in ipairs(colliders_of_group[at] or {}) do used[#used + 1] = collider end
			end
		end
		local joints = {} --: is(joints, List(scenes.SpringBoneJoint))
		local waiting = {} --: is(waiting, List(Number))
		for _, raw_root in ipairs(items_of(group.bones)) do waiting[#waiting + 1] = index_of(raw_root, #nodes) end
		while #waiting > 0 do
			local at = table.remove(waiting) or 0
			local node = nodes[at]
			-- A node that an earlier root led to is left out with all below it.
			if node and not is_taken[at] then
				is_taken[at] = true
				joints[#joints + 1] = { swinging_node = at, tail_node = node.children[1], hit_radius = hit_radius, stiffness = stiffness, gravity_power = gravity_power,
					gravity_direction = gravity_direction, drag_force = drag }
				for _, child in ipairs(node.children) do waiting[#waiting + 1] = child end
			end
		end
		if #joints > 0 then chains[#chains + 1] = { chain_joints = joints, colliders = used, chain_center_node = index_of(group.center, #nodes) } end
	end
	return chains, colliders
end

local ROLL_AXES = { X = { 1, 0, 0 }, Y = { 0, 1, 0 }, Z = { 0, 0, 1 } }
--: is(ROLL_AXES, Map(String, List(Number)))
local AIM_AXES = { PositiveX = { 1, 0, 0 }, NegativeX = { -1, 0, 0 }, PositiveY = { 0, 1, 0 }, NegativeY = { 0, -1, 0 }, PositiveZ = { 0, 0, 1 }, NegativeZ = { 0, 0, -1 } }
--: is(AIM_AXES, Map(String, List(Number)))

local function read_constraints(mapping)
	--: is(mapping, VrmSceneMapping)
	--: returns(List(scenes.NodeConstraint))
	local out = {} --: is(out, List(scenes.NodeConstraint))
	for at in ipairs(mapping.scene_nodes) do
		local extension = fields_of(fields_of(mapping.node_extensions_by_position[at]).VRMC_node_constraint)
		local constraint = fields_of(extension.constraint)
		local kind = constraint.roll ~= nil and "roll" or constraint.aim ~= nil and "aim" or constraint.rotation ~= nil and "rotation" or nil
		if kind then
			local fields = fields_of(constraint[kind])
			local source = index_of(fields.source, #mapping.scene_nodes)
			local axis = { 0, 0, 0 } --: is(axis, List(Number))
			if kind == "roll" then axis = ROLL_AXES[text_or(fields.rollAxis, "")] or axis
			elseif kind == "aim" then axis = AIM_AXES[text_or(fields.aimAxis, "")] or axis
			end
			local has_axis = kind == "rotation" or axis[1] ~= 0 or axis[2] ~= 0 or axis[3] ~= 0
			if source and source ~= at and has_axis then
				out[#out + 1] = { constrained_node = at, constraint_source_node = source, constraint_kind = kind, axis = axis, constraint_weight = math.max(0, math.min(1, number_or(fields.weight, 1))) }
			end
		end
	end
	return out
end

function M.read(root, mapping)
	--: is(root, Map(String, Json)); is(mapping, VrmSceneMapping)
	--: returns(Optional(scenes.AvatarBehavior))
	local extensions = fields_of(root.extensions)
	local version_1, version_0 = extensions.VRMC_vrm, extensions.VRM
	if version_1 == nil and version_0 == nil then return nil end
	local vrm = fields_of(version_1 or version_0)
	local is_version_0 = version_1 == nil
	local bones = read_bones(vrm, is_version_0, #mapping.scene_nodes)
	local expressions, gaze, chains, colliders = {}, nil, {}, {}
	--: is(expressions, List(scenes.AvatarExpression)); is(gaze, Optional(scenes.AvatarGaze)); is(chains, List(scenes.SpringBoneChain)); is(colliders, List(scenes.SpringBoneCollider))
	if is_version_0 then
		expressions, gaze = read_version_0_expressions(vrm, mapping), read_version_0_gaze(vrm, bones, #mapping.scene_nodes)
		chains, colliders = read_version_0_springs(vrm, mapping)
	else
		expressions, gaze = read_version_1_expressions(vrm, mapping), read_version_1_gaze(vrm, bones)
		chains, colliders = read_version_1_springs(extensions, mapping)
	end
	return { avatar_expressions = expressions, gaze = gaze, spring_bone_chains = chains, spring_bone_colliders = colliders, node_constraints = read_constraints(mapping) }
end

return M
