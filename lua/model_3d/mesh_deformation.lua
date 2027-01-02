-- The vertices of a primitive as a pose moves them: morph targets and then the skin, as glTF says
-- (https://registry.khronos.org/glTF/specs/2.0/glTF-2.0.html, "Skins" and "Morph Targets"). It's only numbers, so the
-- app and a web page use it alike, whatever their bytes come from.
--
--   mesh_deformation.create_deformer(vertices, pause) -> a MeshDeformer. vertices: a DeformableVertices, whose lists aren't changed
--     deformer.deform_vertices(node_matrices, morph_weights, positions, normals, pause) -> whether the vertices are other ones than
--       the last time. If so, `positions` and, if the primitive has normals, `normals` are filled, three numbers a
--       vertex: in the scene's coordinates with a skin, in the mesh's without
--     node_matrices: for each node, from its coordinates to the scene's. morph_weights: one for each morph target
--   mesh_deformation.list_moved_vertices(position_deltas, normal_deltas, pause) -> a MorphTargetDeltas of the vertices
--     that a morph target moves. The deltas: three numbers a vertex, either may be nil
-- A file decides how long each of these takes, so each calls pause() every few milliseconds, where the computation can be
-- interrupted (media.sliced_computation).
local scenes = require("model_3d.scene")

local M = {}

local abs, min, sqrt = math.abs, math.min, math.sqrt

-- What one morph target adds: to the vertices with these numbers, counted from 1, three numbers each to their positions
-- and three to their normals.
--: MorphTargetDeltas = { vertex_numbers = List(Number), position_deltas = List(Number), normal_deltas = List(Number) }
-- positions, normals: three numbers a vertex. joint_numbers, joint_weights: influences_per_vertex numbers a vertex, each
-- an index into joint_nodes, counted from 0, and how much that joint moves the vertex. inverse_bind_matrices: for each
-- joint, from the mesh's coordinates to the joint's. Without a skin, joint_nodes is empty.
--: DeformableVertices = { vertex_count = Number, positions = List(Number), normals = Optional(List(Number)), morph_targets = List(MorphTargetDeltas),
--:     joint_nodes = List(Number), inverse_bind_matrices = List(List(Number)), influences_per_vertex = Number, joint_numbers = List(Number), joint_weights = List(Number) }
--: MeshDeformer = { deform_vertices = Function({ List(List(Number)), List(Number), List(Number), List(Number), Function({}, {}) }, { Boolean }) }

-- A matrix or a morph weight that differs by less than this moves nothing that is seen.
local SAME = 1e-6
-- How many vertices, and joints, are computed between two calls of pause. Each of these blocks is a loop of its own, so
-- that the loops that LuaJIT compiles have no call that yields.
local VERTICES_BETWEEN_PAUSES, JOINTS_BETWEEN_PAUSES = 1024, 64

function M.list_moved_vertices(position_deltas, normal_deltas, pause)
	--: is(position_deltas, Optional(List(Number))); is(normal_deltas, Optional(List(Number))); is(pause, Function({}, {}))
	--: returns(MorphTargetDeltas)
	local numbers, positions, normals = {}, {}, {}
	--: is(numbers, List(Number)); is(positions, List(Number)); is(normals, List(Number))
	local count = math.floor(math.max(position_deltas and #position_deltas or 0, normal_deltas and #normal_deltas or 0) / 3)
	for vertex = 1, count do
		if vertex % VERTICES_BETWEEN_PAUSES == 0 then pause() end
		local at = 3 * vertex - 3
		local px, py, pz = position_deltas and position_deltas[at + 1] or 0, position_deltas and position_deltas[at + 2] or 0, position_deltas and position_deltas[at + 3] or 0
		local nx, ny, nz = normal_deltas and normal_deltas[at + 1] or 0, normal_deltas and normal_deltas[at + 2] or 0, normal_deltas and normal_deltas[at + 3] or 0
		if px ~= 0 or py ~= 0 or pz ~= 0 or nx ~= 0 or ny ~= 0 or nz ~= 0 then
			local moved = #numbers
			numbers[moved + 1] = vertex
			positions[3 * moved + 1], positions[3 * moved + 2], positions[3 * moved + 3] = px, py, pz
			normals[3 * moved + 1], normals[3 * moved + 2], normals[3 * moved + 3] = nx, ny, nz
		end
	end
	return { vertex_numbers = numbers, position_deltas = positions, normal_deltas = normals }
end

function M.create_deformer(vertices, pause_during_setup)
	--: is(vertices, DeformableVertices); is(pause_during_setup, Function({}, {}))
	--: returns(MeshDeformer)
	local count, influences = vertices.vertex_count, vertices.influences_per_vertex
	local is_skinned = #vertices.joint_nodes > 0
	-- The joints that some vertex hangs on: only their movement changes anything.
	local used, is_used = {}, {}
	--: is(used, List(Number)); is(is_used, Set(Number))
	if is_skinned then
		for first = 1, count * influences, VERTICES_BETWEEN_PAUSES do
			for at = first, min(count * influences, first + VERTICES_BETWEEN_PAUSES - 1) do
				local joint = (vertices.joint_numbers[at] or 0) + 1
				if (vertices.joint_weights[at] or 0) > 0 and vertices.joint_nodes[joint] and not is_used[joint] then used[#used + 1], is_used[joint] = joint, true end
			end
			pause_during_setup()
		end
	end
	-- For each used joint, from the mesh's coordinates to the scene's: 12 numbers, column by column, at 12 * (joint - 1).
	local joint_matrices, is_given = {}, false
	--: is(joint_matrices, Map(Number, Number))
	local last_weights = {} --: is(last_weights, List(Number))
	local morphed_positions, morphed_normals = {}, {}
	--: is(morphed_positions, List(Number)); is(morphed_normals, List(Number))

	local function deform_vertices(node_matrices, morph_weights, positions, normals, pause)
		--: is(node_matrices, List(List(Number))); is(morph_weights, List(Number)); is(positions, List(Number)); is(normals, List(Number))
		--: is(pause, Function({}, {}))
		--: returns(Boolean)
		local is_other = not is_given
		for target = 1, #vertices.morph_targets do
			local weight = morph_weights[target] or 0
			if abs(weight - (last_weights[target] or 0)) > SAME then is_other = true end
		end
		for number, joint in ipairs(used) do
			if number % JOINTS_BETWEEN_PAUSES == 0 then pause() end
			local node, inverse = node_matrices[vertices.joint_nodes[joint] or 0], vertices.inverse_bind_matrices[joint]
			if node then
				local product = inverse and scenes.multiply(node, inverse) or node
				local start = 12 * (joint - 1)
				for column = 0, 3 do
					for row = 1, 3 do
						local place, value = start + 3 * column + row, product[4 * column + row] or 0
						local before = joint_matrices[place]
						if not before or abs(before - value) > SAME then is_other, joint_matrices[place] = true, value end
					end
				end
			end
		end
		if not is_other then return false end
		is_given = true
		for target = 1, #vertices.morph_targets do last_weights[target] = morph_weights[target] or 0 end

		local base_normals = vertices.normals
		for first = 1, 3 * count, 3 * VERTICES_BETWEEN_PAUSES do
			for at = first, min(3 * count, first + 3 * VERTICES_BETWEEN_PAUSES - 1) do
				morphed_positions[at] = vertices.positions[at] or 0
				if base_normals then morphed_normals[at] = base_normals[at] or 0 end
			end
			pause()
		end
		for target, deltas in ipairs(vertices.morph_targets) do
			local weight = morph_weights[target] or 0
			if weight ~= 0 then
				local moved_count = #deltas.vertex_numbers
				for first = 1, moved_count, VERTICES_BETWEEN_PAUSES do
					for moved = first, min(moved_count, first + VERTICES_BETWEEN_PAUSES - 1) do
						local vertex = deltas.vertex_numbers[moved] or 0
						for axis = 1, 3 do
							local at, from = 3 * vertex - 3 + axis, 3 * moved - 3 + axis
							morphed_positions[at] = (morphed_positions[at] or 0) + weight * (deltas.position_deltas[from] or 0)
							if base_normals then morphed_normals[at] = (morphed_normals[at] or 0) + weight * (deltas.normal_deltas[from] or 0) end
						end
					end
					pause()
				end
			end
		end
		if not is_skinned then
			for first = 1, 3 * count, 3 * VERTICES_BETWEEN_PAUSES do
				for at = first, min(3 * count, first + 3 * VERTICES_BETWEEN_PAUSES - 1) do
					positions[at] = morphed_positions[at] or 0
					if base_normals then normals[at] = morphed_normals[at] or 0 end
				end
				pause()
			end
			return true
		end

		local function skin_vertex(vertex)
			--: is(vertex, Number)
			--: returns()
			local a, b, c, d, e, f, g, h, i, j, k, l = 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
			local total = 0
			for influence = 1, influences do
				local at = vertex * influences + influence
				local weight = vertices.joint_weights[at] or 0
				local joint = (vertices.joint_numbers[at] or 0) + 1
				if weight > 0 and is_used[joint] then
					local start = 12 * (joint - 1)
					a, b, c = a + weight * (joint_matrices[start + 1] or 0), b + weight * (joint_matrices[start + 2] or 0), c + weight * (joint_matrices[start + 3] or 0)
					d, e, f = d + weight * (joint_matrices[start + 4] or 0), e + weight * (joint_matrices[start + 5] or 0), f + weight * (joint_matrices[start + 6] or 0)
					g, h, i = g + weight * (joint_matrices[start + 7] or 0), h + weight * (joint_matrices[start + 8] or 0), i + weight * (joint_matrices[start + 9] or 0)
					j, k, l = j + weight * (joint_matrices[start + 10] or 0), k + weight * (joint_matrices[start + 11] or 0), l + weight * (joint_matrices[start + 12] or 0)
					total = total + weight
				end
			end
			local at = 3 * vertex
			local x, y, z = morphed_positions[at + 1] or 0, morphed_positions[at + 2] or 0, morphed_positions[at + 3] or 0
			if total > 0 then
				-- The weights of a vertex are to add up to 1; a file's rounded ones don't exactly.
				positions[at + 1], positions[at + 2], positions[at + 3] = (a * x + d * y + g * z + j) / total, (b * x + e * y + h * z + k) / total, (c * x + f * y + i * z + l) / total
			else
				positions[at + 1], positions[at + 2], positions[at + 3] = x, y, z
			end
			if base_normals then
				local nx, ny, nz = morphed_normals[at + 1] or 0, morphed_normals[at + 2] or 0, morphed_normals[at + 3] or 0
				if total > 0 then nx, ny, nz = a * nx + d * ny + g * nz, b * nx + e * ny + h * nz, c * nx + f * ny + i * nz end
				local length = sqrt(nx * nx + ny * ny + nz * nz)
				if length > 0 then nx, ny, nz = nx / length, ny / length, nz / length end
				normals[at + 1], normals[at + 2], normals[at + 3] = nx, ny, nz
			end
		end
		for first = 0, count - 1, VERTICES_BETWEEN_PAUSES do
			for vertex = first, min(count, first + VERTICES_BETWEEN_PAUSES) - 1 do skin_vertex(vertex) end
			pause()
		end
		return true
	end

	return { deform_vertices = deform_vertices }
end

return M
