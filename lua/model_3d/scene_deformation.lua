-- Which primitives of an avatar's scene a pose moves by their vertices, and their vertices out of the file's bytes, for
-- model_3d.mesh_deformation.
--
--   scene_deformation.list_deformed_primitives(scene) -> a DeformedPrimitive for each primitive that has a skin or morph
--     targets, of each shown node that has its mesh. None for a scene without an avatar
--   scene_deformation.read_vertices(scene, views, deformed_primitive, pause) -> its DeformableVertices. Only for a
--     primitive that scene.check_primitive found sound. views: for each buffer, by its index, the memory with all of it.
--     pause: called every few milliseconds, as in model_3d.mesh_deformation
--   scene_deformation.find_morph_weights(scene, pose, node_index) -> the weights of the morph targets of this node's mesh
local avatar_motion = require("model_3d.avatar_motion")
local memories = require("bind.memory")
local mesh_deformation = require("model_3d.mesh_deformation")
local on_card = require("model_3d.gpu_scene")
local scenes = require("model_3d.scene")

local M = {}

--: DeformedPrimitive = { node_index = Number, primitive_number = Number, primitive = scenes.Primitive, primitive_vertex_count = Number, is_skinned = Boolean }

function M.find_morph_weights(scene, pose, node_index)
	--: is(scene, scenes.Scene); is(pose, Optional(avatar_motion.AvatarPose)); is(node_index, Number)
	--: returns(List(Number))
	local node = scene.nodes[node_index]
	local mesh = node and node.mesh and scene.meshes[node.mesh]
	return pose and pose.morph_weights_by_node[node_index] or node and node.weights or mesh and mesh.weights or {}
end

function M.list_deformed_primitives(scene)
	--: is(scene, scenes.Scene)
	--: returns(List(DeformedPrimitive))
	local out = {} --: is(out, List(DeformedPrimitive))
	if not scene.avatar then return out end
	on_card.each_shown(scene, function(node_index, node, mesh)
		local skin = node.skin and scene.skins[node.skin]
		for number, primitive in ipairs(mesh.primitives) do
			local attributes = primitive.attributes
			local is_skinned = skin ~= nil and attributes.joints_0 ~= nil and attributes.weights_0 ~= nil
			local is_drawn = primitive.mode == "triangles" or primitive.mode == "triangle_strip" or primitive.mode == "triangle_fan"
			if is_drawn and (is_skinned or #primitive.targets > 0) then
				out[#out + 1] = { node_index = node_index, primitive_number = number, primitive = primitive, primitive_vertex_count = primitive.count, is_skinned = is_skinned }
			end
		end
	end)
	return out
end

function M.read_vertices(scene, views, deformed_primitive, pause)
	--: is(scene, scenes.Scene); is(views, Map(Number, memories.View)); is(deformed_primitive, DeformedPrimitive); is(pause, Function({}, {}))
	--: returns(mesh_deformation.DeformableVertices)
	local primitive, count = deformed_primitive.primitive, deformed_primitive.primitive_vertex_count
	local function read(view, parts)
		--: is(view, Optional(scenes.View)); is(parts, Number)
		--: returns(Optional(List(Number)))
		local memory = view and views[view.buffer]
		if not view or not memory or view.parts ~= parts or view.count ~= count or not scenes.is_within(view, memory:size()) then return nil end
		return scenes.read_numbers(view, memory, pause)
	end
	local attributes = primitive.attributes
	local targets = {} --: is(targets, List(mesh_deformation.MorphTargetDeltas))
	for index, target in ipairs(primitive.targets) do
		targets[index] = mesh_deformation.list_moved_vertices(read(target.position, 3), read(target.normal, 3), pause)
	end

	local joint_nodes, inverse_bind_matrices, joint_numbers, joint_weights = {}, {}, {}, {}
	--: is(joint_nodes, List(Number)); is(inverse_bind_matrices, List(List(Number))); is(joint_numbers, List(Number)); is(joint_weights, List(Number))
	local influences = 0
	local node = scene.nodes[deformed_primitive.node_index]
	local skin = deformed_primitive.is_skinned and node and node.skin and scene.skins[node.skin]
	if skin then
		local sets = {} --: is(sets, List({ set_joint_numbers = List(Number), set_joint_weights = List(Number) }))
		for set = 0, 1 do
			local joints, weights = read(attributes["joints_" .. set], 4), read(attributes["weights_" .. set], 4)
			if joints and weights then sets[#sets + 1] = { set_joint_numbers = joints, set_joint_weights = weights } end
		end
		influences = 4 * #sets
		for vertex = 0, count - 1 do
			if vertex % 1024 == 0 then pause() end
			for number, set in ipairs(sets) do
				for part = 1, 4 do
					local at = vertex * influences + 4 * (number - 1) + part
					joint_numbers[at], joint_weights[at] = set.set_joint_numbers[4 * vertex + part] or 0, set.set_joint_weights[4 * vertex + part] or 0
				end
			end
		end
		if influences > 0 then
			for joint, node_index in ipairs(skin.joints) do joint_nodes[joint] = node_index end
		end
		local inverse = skin.inverse_bind
		local memory = inverse and views[inverse.buffer]
		if inverse and memory and inverse.parts == 16 and inverse.kind == "float32" and scenes.is_within(inverse, memory:size()) then
			local numbers = scenes.read_numbers(inverse, memory, pause)
			for joint = 1, math.min(#skin.joints, inverse.count) do
				local matrix = {} --: is(matrix, List(Number))
				for part = 1, 16 do matrix[part] = numbers[16 * (joint - 1) + part] or 0 end
				inverse_bind_matrices[joint] = matrix
			end
		end
	end
	return { vertex_count = count, positions = read(attributes.position, 3) or {}, normals = read(attributes.normal, 3), morph_targets = targets,
		joint_nodes = joint_nodes, inverse_bind_matrices = inverse_bind_matrices, influences_per_vertex = influences, joint_numbers = joint_numbers, joint_weights = joint_weights }
end

return M
