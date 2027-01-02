-- How an avatar (a Scene's AvatarBehavior, model_3d.scene) moves over time, as its specification says
-- (https://github.com/vrm-c/vrm-specification): in this order, where the eyes look, the chosen expression, node
-- constraints and then spring bones, from the rest pose, as nothing here moves the humanoid bones. It's only numbers:
-- whoever draws applies the poses that it gives (model_3d.mesh_deformation).
--
--   avatar_motion(scene, now_ms, pause) -> an AvatarMotion, or nil if the scene has no avatar
--     now_ms(): a clock, to give spring bones up if a file's are too many to keep up with
--     pause: a file decides how long setting up and advancing take, so both call their pause() every few
--       milliseconds, where the computation can be interrupted (media.sliced_computation). While advance is paused,
--       only the other functions may be called, except get_avatar_pose; what they set shows with the next advance
--
-- Positions are in the scene's coordinates. Turning the model turns it around the vertical axis through the origin,
-- where a VRM stands, in a room in which gravity and the spring bones' inertia are: so hair swings when the model is
-- turned. Spring bones are simulated in steps of a sixtieth of a second, whatever is drawn.
local scenes = require("model_3d.scene")

local abs, atan2, cos, sin, sqrt, floor, max, min, pi = math.abs, math.atan2, math.cos, math.sin, math.sqrt, math.floor, math.max, math.min, math.pi

-- The presets of the expressions that turn the eyes (a Scene's AvatarExpression).
local GAZE_PRESETS = { lookUp = true, lookDown = true, lookLeft = true, lookRight = true }
--: is(GAZE_PRESETS, Set(String))
-- How far beyond its node the end of a spring bone is that names no other node (meters).
local END_OF_LAST_SPRING_BONE = 0.07
-- A step of the spring bones (seconds), and the most of them for one advance: time beyond that is left out, so that a
-- busy moment doesn't make a long catch-up.
local STEP_SECONDS, MOST_STEPS = 1 / 60, 6
-- The spring bones are at rest when no end of one has moved farther than this in any of so many steps (meters).
local RESTING_DISTANCE, RESTING_STEPS = 5e-6, 10
-- For how long one step of the spring bones may compute (ms), and after how many tests of a bone against a collider
-- the clock is looked at.
local LONGEST_STEP_MS, TESTS_BETWEEN_LOOKS = 50, 4096
-- How many nodes, constraints and binds are gone through between two calls of pause.
local ITEMS_BETWEEN_PAUSES = 64

-- node_matrices: for each node, from its coordinates to the scene's. morph_weights_by_node: for the nodes whose morph
-- targets expressions change, all weights. base_color_by_material: for the materials whose color expressions change.
-- texture_transform_by_material: scale x, y and offset x, y, in place of those of the material's texture transform, for
-- the materials whose transform expressions change.
--: AvatarPose = { node_matrices = List(List(Number)), morph_weights_by_node = Map(Number, List(Number)), base_color_by_material = Map(Number, List(Number)),
--:     texture_transform_by_material = Map(Number, List(Number)) }
local AvatarMotion = {} --: is_interface(AvatarMotion)
-- 0 for none, otherwise an index into the behavior's expressions.
function AvatarMotion.set_chosen_expression(expression_index)
	--: is(expression_index, Number)
	--: returns()
end
function AvatarMotion.set_gaze_follows_viewer(is_following)
	--: is(is_following, Boolean)
	--: returns()
end
-- Where the viewer's eye is, in the model's coordinates.
function AvatarMotion.set_viewer_position(viewer_position)
	--: is(viewer_position, List(Number))
	--: returns()
end
-- radians: counterclockwise seen from above.
function AvatarMotion.turn_model_by_radians(radians)
	--: is(radians, Number)
	--: returns()
end
-- Goes on by this much time (ms). Returns whether the pose is another one than it last returned.
function AvatarMotion.advance_motion_by_elapsed_ms(elapsed_ms, pause)
	--: is(elapsed_ms, Number); is(pause, Function({}, {}))
	--: returns(Boolean)
end
-- Whether nothing moves until something is changed with one of the functions above.
function AvatarMotion.is_avatar_at_rest()
	--: returns(Boolean)
end
function AvatarMotion.get_avatar_pose()
	--: returns(AvatarPose)
end

-- Vectors are three numbers, and quaternions are x, y, z, w of length 1.
local function normalize(x, y, z)
	--: is(x, Number); is(y, Number); is(z, Number)
	--: returns(Number, Number, Number)
	local length = sqrt(x * x + y * y + z * z)
	if length > 0 and length < math.huge then return x / length, y / length, z / length end
	return 0, 0, 0
end

local function multiply_quaternions(a, b)
	--: is(a, List(Number)); is(b, List(Number))
	--: returns(List(Number))
	local ax, ay, az, aw = a[1] or 0, a[2] or 0, a[3] or 0, a[4] or 1
	local bx, by, bz, bw = b[1] or 0, b[2] or 0, b[3] or 0, b[4] or 1
	return { aw * bx + ax * bw + ay * bz - az * by, aw * by - ax * bz + ay * bw + az * bx, aw * bz + ax * by - ay * bx + az * bw, aw * bw - ax * bx - ay * by - az * bz }
end

local function invert_quaternion(q)
	--: is(q, List(Number))
	--: returns(List(Number))
	return { -(q[1] or 0), -(q[2] or 0), -(q[3] or 0), q[4] or 1 }
end

local function quaternion_around(x, y, z, radians)
	--: is(x, Number); is(y, Number); is(z, Number); is(radians, Number)
	--: returns(List(Number))
	local s = sin(radians / 2)
	return { x * s, y * s, z * s, cos(radians / 2) }
end

local function rotate_vector(q, x, y, z)
	--: is(q, List(Number)); is(x, Number); is(y, Number); is(z, Number)
	--: returns(Number, Number, Number)
	local qx, qy, qz, qw = q[1] or 0, q[2] or 0, q[3] or 0, q[4] or 1
	local tx, ty, tz = 2 * (qy * z - qz * y), 2 * (qz * x - qx * z), 2 * (qx * y - qy * x)
	return x + qw * tx + qy * tz - qz * ty, y + qw * ty + qz * tx - qx * tz, z + qw * tz + qx * ty - qy * tx
end

-- The smallest rotation that takes the direction of the first to that of the second. Both have length 1.
local function quaternion_between(ax, ay, az, bx, by, bz)
	--: is(ax, Number); is(ay, Number); is(az, Number); is(bx, Number); is(by, Number); is(bz, Number)
	--: returns(List(Number))
	local w = 1 + ax * bx + ay * by + az * bz
	local x, y, z = ay * bz - az * by, az * bx - ax * bz, ax * by - ay * bx
	if w < 1e-9 then
		-- Opposite: half a turn around any direction across.
		if abs(ax) > abs(az) then x, y, z = -ay, ax, 0 else x, y, z = 0, -az, ay end
		w = 0
	end
	local length = sqrt(x * x + y * y + z * z + w * w)
	if length == 0 then return { 0, 0, 0, 1 } end
	return { x / length, y / length, z / length, w / length }
end

local function slerp(a, b, part)
	--: is(a, List(Number)); is(b, List(Number)); is(part, Number)
	--: returns(List(Number))
	local dot = 0
	for i = 1, 4 do dot = dot + (a[i] or 0) * (b[i] or 0) end
	local sign = dot < 0 and -1 or 1
	dot = dot * sign
	local from_a, from_b = 1 - part, part * sign
	if dot < 0.9995 then
		local angle = math.acos(dot)
		from_a, from_b = sin((1 - part) * angle) / sin(angle), sin(part * angle) / sin(angle) * sign
	end
	local x, y, z, w = from_a * (a[1] or 0) + from_b * (b[1] or 0), from_a * (a[2] or 0) + from_b * (b[2] or 0), from_a * (a[3] or 0) + from_b * (b[3] or 0), from_a * (a[4] or 0) + from_b * (b[4] or 0)
	local length = sqrt(x * x + y * y + z * z + w * w)
	return { x / length, y / length, z / length, w / length }
end

-- The translation, rotation and scale that a matrix without shear is made of.
local function decompose(m)
	--: is(m, List(Number))
	--: returns(List(Number), List(Number), List(Number))
	local m1, m2, m3, m5, m6, m7, m9, m10, m11 = m[1] or 0, m[2] or 0, m[3] or 0, m[5] or 0, m[6] or 0, m[7] or 0, m[9] or 0, m[10] or 0, m[11] or 0
	local sx, sy, sz = sqrt(m1 * m1 + m2 * m2 + m3 * m3), sqrt(m5 * m5 + m6 * m6 + m7 * m7), sqrt(m9 * m9 + m10 * m10 + m11 * m11)
	if m1 * (m6 * m11 - m7 * m10) - m5 * (m2 * m11 - m3 * m10) + m9 * (m2 * m7 - m3 * m6) < 0 then sx = -sx end
	local r1, r2, r3 = sx ~= 0 and m1 / sx or 1, sx ~= 0 and m2 / sx or 0, sx ~= 0 and m3 / sx or 0
	local r5, r6, r7 = sy ~= 0 and m5 / sy or 0, sy ~= 0 and m6 / sy or 1, sy ~= 0 and m7 / sy or 0
	local r9, r10, r11 = sz ~= 0 and m9 / sz or 0, sz ~= 0 and m10 / sz or 0, sz ~= 0 and m11 / sz or 1
	local x, y, z, w
	local trace = r1 + r6 + r11
	if trace > 0 then
		local s = sqrt(trace + 1) * 2
		x, y, z, w = (r7 - r10) / s, (r9 - r3) / s, (r2 - r5) / s, s / 4
	elseif r1 > r6 and r1 > r11 then
		local s = sqrt(max(0, 1 + r1 - r6 - r11)) * 2
		x, y, z, w = s / 4, (r5 + r2) / s, (r9 + r3) / s, (r7 - r10) / s
	elseif r6 > r11 then
		local s = sqrt(max(0, 1 + r6 - r1 - r11)) * 2
		x, y, z, w = (r5 + r2) / s, s / 4, (r10 + r7) / s, (r9 - r3) / s
	else
		local s = sqrt(max(0, 1 + r11 - r1 - r6)) * 2
		x, y, z, w = (r9 + r3) / s, (r10 + r7) / s, s / 4, (r2 - r5) / s
	end
	return { m[13] or 0, m[14] or 0, m[15] or 0 }, { x, y, z, w }, { sx, sy, sz }
end

local function transform_point(m, x, y, z)
	--: is(m, List(Number)); is(x, Number); is(y, Number); is(z, Number)
	--: returns(Number, Number, Number)
	return (m[1] or 0) * x + (m[5] or 0) * y + (m[9] or 0) * z + (m[13] or 0), (m[2] or 0) * x + (m[6] or 0) * y + (m[10] or 0) * z + (m[14] or 0),
		(m[3] or 0) * x + (m[7] or 0) * y + (m[11] or 0) * z + (m[15] or 0)
end

-- The same for an affine matrix whose columns are independent; nil for one that flattens.
local function transform_point_back(m, x, y, z)
	--: is(m, List(Number)); is(x, Number); is(y, Number); is(z, Number)
	--: returns(Number, Number, Number)
	x, y, z = x - (m[13] or 0), y - (m[14] or 0), z - (m[15] or 0)
	local a, b, c, d, e, f, g, h, i = m[1] or 0, m[5] or 0, m[9] or 0, m[2] or 0, m[6] or 0, m[10] or 0, m[3] or 0, m[7] or 0, m[11] or 0
	local determinant = a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g)
	if determinant == 0 then return 0, 0, 0 end
	return (x * (e * i - f * h) - b * (y * i - f * z) + c * (y * h - e * z)) / determinant,
		(a * (y * i - f * z) - x * (d * i - f * g) + c * (d * z - y * g)) / determinant,
		(a * (e * z - y * h) - b * (d * z - y * g) + x * (d * h - e * g)) / determinant
end

-- The value of a gaze's curve (a GazeRangeMap's) at a time from 0 to 1.
local function evaluate_curve(keys, time)
	--: is(keys, List(Number)); is(time, Number)
	--: returns(Number)
	local count = floor(#keys / 4)
	if count == 0 then return time end
	if time <= (keys[1] or 0) then return keys[2] or 0 end
	for key = 1, count - 1 do
		local at = 4 * key - 4
		local t0, v0, out0, t1, v1, in1 = keys[at + 1] or 0, keys[at + 2] or 0, keys[at + 4] or 0, keys[at + 5] or 0, keys[at + 6] or 0, keys[at + 7] or 0
		if time <= t1 and t1 > t0 then
			local span = t1 - t0
			local s = (time - t0) / span
			local s2, s3 = s * s, s * s * s
			return (2 * s3 - 3 * s2 + 1) * v0 + (s3 - 2 * s2 + s) * out0 * span + (-2 * s3 + 3 * s2) * v1 + (s3 - s2) * in1 * span
		end
	end
	return keys[4 * count - 2] or 0
end

local function map_gaze_angle(range_map, degrees)
	--: is(range_map, scenes.GazeRangeMap); is(degrees, Number)
	--: returns(Number)
	local most = max(0.001, range_map.input_max_degrees)
	return evaluate_curve(range_map.curve, min(abs(degrees), most) / most) * range_map.output_max
end

-- A spring bone as it's simulated: rest_axis: toward its end, in its own coordinates at rest. bone_length: in the scene. The
-- end is at (tail_x, tail_y, tail_z) and was at (before_x, ...), in the room, or in the coordinates of `inertia_center_node`.
--: SpringBoneState = { joint = scenes.SpringBoneJoint, chain_collider_numbers = List(Number), inertia_center_node = Optional(Number), rest_axis = List(Number), bone_length = Number,
--:     tail_x = Number, tail_y = Number, tail_z = Number, before_x = Number, before_y = Number, before_z = Number }

return function(scene, now_ms, pause_during_setup)
	--: is(scene, scenes.Scene); is(now_ms, Function({}, { Number })); is(pause_during_setup, Function({}, {}))
	--: returns(Optional(AvatarMotion))
	local behavior = scene.avatar
	if not behavior then return nil end
	local nodes = scene.nodes

	-- The pause of the setup or of the advance that runs now.
	local pause, items_since_pause = pause_during_setup, 0
	local function count_item_and_pause()
		items_since_pause = items_since_pause + 1
		if items_since_pause >= ITEMS_BETWEEN_PAUSES then
			items_since_pause = 0
			pause()
		end
	end

	-- Parents before their children.
	local parents_first = {} --: is(parents_first, List(Number))
	for at, node in ipairs(nodes) do
		count_item_and_pause()
		if not node.parent then parents_first[#parents_first + 1] = at end
	end
	local next_of_parents_first = 1
	while next_of_parents_first <= #parents_first do
		local node = nodes[parents_first[next_of_parents_first] or 0]
		for _, child in ipairs(node and node.children or {}) do parents_first[#parents_first + 1] = child end
		next_of_parents_first = next_of_parents_first + 1
		count_item_and_pause()
	end

	local rest_translation, rest_rotation, rest_scale, rest_local, rest_world, rest_world_rotation = {}, {}, {}, {}, {}, {}
	--: is(rest_translation, List(List(Number))); is(rest_rotation, List(List(Number))); is(rest_scale, List(List(Number)))
	--: is(rest_local, List(List(Number))); is(rest_world, Map(Number, List(Number))); is(rest_world_rotation, Map(Number, List(Number)))
	for at, node in ipairs(nodes) do
		count_item_and_pause()
		local pose = node.pose
		if pose then
			rest_translation[at], rest_rotation[at], rest_scale[at] = pose.translation, pose.rotation, pose.scale
		else
			rest_translation[at], rest_rotation[at], rest_scale[at] = decompose(node.matrix)
		end
		rest_local[at] = node.matrix
	end
	for _, at in ipairs(parents_first) do
		count_item_and_pause()
		local node = nodes[at]
		local parent = node and node.parent
		local above, above_rotation = parent and rest_world[parent], parent and rest_world_rotation[parent]
		local own = rest_local[at] or {}
		rest_world[at] = above and scenes.multiply(above, own) or own
		rest_world_rotation[at] = above_rotation and multiply_quaternions(above_rotation, rest_rotation[at] or {}) or rest_rotation[at] or {}
	end

	-- What differs from the rest pose: rotations by node, and the matrices of all nodes.
	local rotations = {} --: is(rotations, Map(Number, List(Number)))
	local world, world_rotation = {}, {}
	--: is(world, Map(Number, List(Number))); is(world_rotation, Map(Number, List(Number)))
	local function place_node(at)
		--: is(at, Number)
		--: returns()
		local node = nodes[at]
		if not node then return end
		local parent, turned = node.parent, rotations[at]
		local own = turned and scenes.compose(rest_translation[at] or {}, turned, rest_scale[at] or {}) or rest_local[at] or {}
		local rotation = turned or rest_rotation[at] or {}
		local above, above_rotation = parent and world[parent], parent and world_rotation[parent]
		world[at] = above and scenes.multiply(above, own) or own
		world_rotation[at] = above_rotation and multiply_quaternions(above_rotation, rotation) or rotation
	end
	local function place_all_nodes()
		for _, at in ipairs(parents_first) do
			place_node(at)
			count_item_and_pause()
		end
	end

	-- The constraints, each after those that move what it looks at or what it hangs from.
	local constraints = {} --: is(constraints, List(scenes.NodeConstraint))
	-- The nearest constraint on a node or above it.
	local nearest_constraint = {} --: is(nearest_constraint, Map(Number, scenes.NodeConstraint))
	do
		local on_node = {} --: is(on_node, Map(Number, scenes.NodeConstraint))
		for _, constraint in ipairs(behavior.node_constraints) do
			on_node[constraint.constrained_node] = constraint
			count_item_and_pause()
		end
		for _, at in ipairs(parents_first) do
			count_item_and_pause()
			local node = nodes[at]
			local parent = node and node.parent
			nearest_constraint[at] = on_node[at] or parent and nearest_constraint[parent]
		end
		local is_waiting, is_placed = {}, {}
		--: is(is_waiting, Map(Number, Boolean)); is(is_placed, Map(Number, Boolean))
		for _, first in ipairs(behavior.node_constraints) do
			local waiting = { first } --: is(waiting, List(scenes.NodeConstraint))
			while #waiting > 0 do
				count_item_and_pause()
				local constraint = waiting[#waiting]
				if not constraint then break end
				local at = constraint.constrained_node
				if is_placed[at] or on_node[at] ~= constraint then
					table.remove(waiting)
				elseif is_waiting[at] then
					-- What it waits for is placed now, or waits for it in turn, in a circle, which is left as it is.
					table.remove(waiting)
					is_placed[at] = true
					constraints[#constraints + 1] = constraint
				else
					is_waiting[at] = true
					local node = nodes[at]
					local parent = node and node.parent
					local of_source, of_parent = nearest_constraint[constraint.constraint_source_node], parent and nearest_constraint[parent]
					if of_source and not is_waiting[of_source.constrained_node] then waiting[#waiting + 1] = of_source end
					if of_parent and not is_waiting[of_parent.constrained_node] then waiting[#waiting + 1] = of_parent end
				end
			end
		end
	end

	-- The nodes at or below a constrained one that have their matrix of this advance. The others have theirs from
	-- place_all_nodes, as no constraint is on or above them.
	local has_final_world_matrix = {} --: is(has_final_world_matrix, Set(Number))
	-- Gives a node and those above it the matrices that the constraints applied so far make them, for an aim
	-- constraint, which looks at where something is. As constraints are applied each after those above it, what is
	-- above `at` doesn't change again, so each node is placed once, however deep the chain.
	local function place_with_ancestors(at)
		--: is(at, Number)
		--: returns()
		local path, above = {}, at --: is(path, List(Number)); is(above, Optional(Number))
		while above and nearest_constraint[above] and not has_final_world_matrix[above] do
			path[#path + 1] = above
			local node = nodes[above]
			above = node and node.parent
			count_item_and_pause()
		end
		for i = #path, 1, -1 do
			local one = path[i] or 0
			place_node(one)
			-- `at` may still get its own constraint.
			if i > 1 then has_final_world_matrix[one] = true end
			count_item_and_pause()
		end
	end

	local function apply_constraint(constraint)
		--: is(constraint, scenes.NodeConstraint)
		--: returns()
		local at, source = constraint.constrained_node, constraint.constraint_source_node
		local own, source_rest = rest_rotation[at] or {}, rest_rotation[source] or {}
		local source_now = rotations[source] or source_rest
		local ax, ay, az = constraint.axis[1] or 0, constraint.axis[2] or 0, constraint.axis[3] or 0
		local target = own
		if constraint.constraint_kind == "rotation" then
			target = multiply_quaternions(own, multiply_quaternions(invert_quaternion(source_rest), source_now))
		elseif constraint.constraint_kind == "roll" then
			local in_parent = multiply_quaternions(multiply_quaternions(source_rest, multiply_quaternions(invert_quaternion(source_rest), source_now)), invert_quaternion(source_rest))
			local delta = multiply_quaternions(multiply_quaternions(invert_quaternion(own), in_parent), own)
			local bx, by, bz = rotate_vector(delta, ax, ay, az)
			local from_to = quaternion_between(ax, ay, az, bx, by, bz)
			target = multiply_quaternions(own, multiply_quaternions(invert_quaternion(from_to), delta))
		else
			place_with_ancestors(at)
			place_with_ancestors(source)
			local node = nodes[at]
			local parent = node and node.parent
			local above = parent and world_rotation[parent] or { 0, 0, 0, 1 }
			local rest_here = multiply_quaternions(above, own)
			local fx, fy, fz = rotate_vector(rest_here, ax, ay, az)
			local here, there = world[at] or {}, world[source] or {}
			local tx, ty, tz = normalize((there[13] or 0) - (here[13] or 0), (there[14] or 0) - (here[14] or 0), (there[15] or 0) - (here[15] or 0))
			if tx == 0 and ty == 0 and tz == 0 then return end
			local from_to = quaternion_between(fx, fy, fz, tx, ty, tz)
			target = multiply_quaternions(invert_quaternion(above), multiply_quaternions(from_to, rest_here))
		end
		rotations[at] = slerp(own, target, constraint.constraint_weight)
	end

	-- Spring bones, by node.
	local spring_state_by_node, has_springs = {}, false
	--: is(spring_state_by_node, Map(Number, SpringBoneState))
	for _, chain in ipairs(behavior.spring_bone_chains) do
		for _, joint in ipairs(chain.chain_joints) do
			count_item_and_pause()
			local at = joint.swinging_node
			local own = rest_world[at]
			if own then
				local ox, oy, oz
				local tail = joint.tail_node and rest_world[joint.tail_node]
				if tail then
					ox, oy, oz = transform_point_back(own, tail[13] or 0, tail[14] or 0, tail[15] or 0)
				else
					local from_parent = rest_translation[at] or {}
					ox, oy, oz = normalize(from_parent[1] or 0, from_parent[2] or 0, from_parent[3] or 0)
					ox, oy, oz = ox * END_OF_LAST_SPRING_BONE, oy * END_OF_LAST_SPRING_BONE, oz * END_OF_LAST_SPRING_BONE
				end
				local x, y, z = transform_point(own, ox, oy, oz)
				local dx, dy, dz = x - (own[13] or 0), y - (own[14] or 0), z - (own[15] or 0)
				local length = sqrt(dx * dx + dy * dy + dz * dz)
				local axis_x, axis_y, axis_z = normalize(ox, oy, oz)
				if length > 1e-6 and length < math.huge then
					local center = chain.chain_center_node
					local center_rest = center and rest_world[center]
					if center_rest then x, y, z = transform_point_back(center_rest, x, y, z) end
					spring_state_by_node[at] = { joint = joint, chain_collider_numbers = chain.colliders, inertia_center_node = center_rest and center or nil, rest_axis = { axis_x, axis_y, axis_z }, bone_length = length,
						tail_x = x, tail_y = y, tail_z = z, before_x = x, before_y = y, before_z = z }
					has_springs = true
				end
			end
		end
	end

	-- heading: how far the model is turned; simulated_heading: where the spring bones have followed it to.
	local heading, simulated_heading, accumulated_seconds, still_steps = 0, 0, 0, 0
	local chosen_expression, is_following, viewer_position = 0, true, nil --: is(viewer_position, Optional(List(Number)))
	-- is_changed: something was set since the last advance.
	local is_changed, are_springs_resting, are_springs_given_up = true, not has_springs, false
	local expression_rotations = {} --: is(expression_rotations, Map(Number, List(Number)))
	local morph_weights_by_node, base_color_by_material, texture_transform_by_material = {}, {}, {}
	--: is(morph_weights_by_node, Map(Number, List(Number))); is(base_color_by_material, Map(Number, List(Number))); is(texture_transform_by_material, Map(Number, List(Number)))
	-- The matrices that the last pose had, and whether any differs now.
	local last_returned_matrices = {} --: is(last_returned_matrices, Map(Number, List(Number)))
	local last_returned_morph_weights = {} --: is(last_returned_morph_weights, Map(Number, List(Number)))
	local last_returned_material_values = ""

	local front_z = scene.front == 0 and 1 or -1

	-- The turns of the eye bones, and the weights of the expressions that turn the eyes, by their presets' names.
	local function compute_gaze(target, is_following_now)
		--: is(target, Optional(List(Number))); is(is_following_now, Boolean)
		--: returns(Map(String, Number))
		local weights = {} --: is(weights, Map(String, Number))
		for at in pairs(expression_rotations) do rotations[at] = nil end
		expression_rotations = {}
		local gaze = behavior.gaze
		if not gaze or not target or not is_following_now then return weights end
		local head, head_rest = world[gaze.head_node], rest_world_rotation[gaze.head_node]
		if not head or not head_rest then return weights end
		local offset = gaze.offset_from_head
		local ox, oy, oz = transform_point(head, offset[1] or 0, offset[2] or 0, offset[3] or 0)
		local space = multiply_quaternions(world_rotation[gaze.head_node] or {}, invert_quaternion(head_rest))
		local x, y, z = rotate_vector(invert_quaternion(space), (target[1] or 0) - ox, (target[2] or 0) - oy, (target[3] or 0) - oz)
		-- left: the model's, which is up crossed with its front.
		local left, ahead = x * front_z, z * front_z
		local yaw, pitch = math.deg(atan2(left, ahead)), math.deg(atan2(-y, sqrt(left * left + ahead * ahead)))
		local vertical = pitch > 0 and gaze.vertical_down or gaze.vertical_up
		if gaze.moves_eye_bones then
			local function turn_eye(eye, horizontal)
				--: is(eye, Optional(Number)); is(horizontal, scenes.GazeRangeMap)
				--: returns()
				local rest = eye and rest_world_rotation[eye]
				if not eye or not rest then return end
				local by_yaw = math.rad(map_gaze_angle(horizontal, yaw)) * (yaw > 0 and 1 or -1)
				local by_pitch = math.rad(map_gaze_angle(vertical, pitch)) * (pitch > 0 and 1 or -1)
				local in_model = multiply_quaternions(quaternion_around(0, 1, 0, by_yaw), quaternion_around(front_z, 0, 0, by_pitch))
				local turned = multiply_quaternions(rest_rotation[eye] or {}, multiply_quaternions(invert_quaternion(rest), multiply_quaternions(in_model, rest)))
				rotations[eye], expression_rotations[eye] = turned, turned
			end
			turn_eye(gaze.left_eye, yaw > 0 and gaze.horizontal_outer or gaze.horizontal_inner)
			turn_eye(gaze.right_eye, yaw > 0 and gaze.horizontal_inner or gaze.horizontal_outer)
		else
			weights[yaw > 0 and "lookLeft" or "lookRight"] = map_gaze_angle(gaze.horizontal_outer, yaw)
			weights[pitch > 0 and "lookDown" or "lookUp"] = map_gaze_angle(vertical, pitch)
		end
		return weights
	end

	-- The scale and offset of a material's own texture transform, which an expression's are a change from.
	local function material_texture_transform(material_index)
		--: is(material_index, Number)
		--: returns(List(Number))
		local material = scene.materials[material_index]
		local texture = material and material.base_color_texture
		if not texture then return { 1, 1, 0, 0 } end
		return { texture.scale[1] or 1, texture.scale[2] or 1, texture.offset[1] or 0, texture.offset[2] or 0 }
	end

	local function apply_expressions(gaze_weights, chosen_now)
		--: is(gaze_weights, Map(String, Number)); is(chosen_now, Number)
		--: returns()
		local chosen = behavior.avatar_expressions[chosen_now]
		local is_gaze_overridden = chosen ~= nil and chosen.gaze_override ~= "none"
		local function weight_of(index, expression)
			--: is(index, Number); is(expression, scenes.AvatarExpression)
			--: returns(Number)
			local weight = index == chosen_now and 1 or 0
			if GAZE_PRESETS[expression.preset] and not is_gaze_overridden then weight = max(weight, gaze_weights[expression.preset] or 0) end
			weight = max(0, min(1, weight))
			if expression.is_binary then weight = weight > 0.5 and 1 or 0 end
			return weight
		end
		local morphs, colors, transforms = {}, {}, {}
		--: is(morphs, Map(Number, List(Number))); is(colors, Map(Number, List(Number))); is(transforms, Map(Number, List(Number)))
		for _, expression in ipairs(behavior.avatar_expressions) do
			for _, bind in ipairs(expression.morph_target_binds) do
				count_item_and_pause()
				local node = nodes[bind.morph_node]
				local mesh = node and node.mesh and scene.meshes[node.mesh]
				if node and mesh and bind.morph_target <= #mesh.weights then
					local weights = morphs[bind.morph_node]
					if not weights then
						weights = {}
						for target, fallback in ipairs(mesh.weights) do
							weights[target] = node.weights and node.weights[target] or fallback
							count_item_and_pause()
						end
						morphs[bind.morph_node] = weights
					end
				end
			end
			for _, bind in ipairs(expression.material_color_binds) do
				count_item_and_pause()
				local material = scene.materials[bind.color_material]
				if material and not colors[bind.color_material] then colors[bind.color_material] = { material.base_color[1] or 1, material.base_color[2] or 1, material.base_color[3] or 1, material.base_color[4] or 1 } end
			end
			for _, bind in ipairs(expression.texture_transform_binds) do
				count_item_and_pause()
				if not transforms[bind.transform_material] then transforms[bind.transform_material] = material_texture_transform(bind.transform_material) end
			end
		end
		-- What expressions change starts from 0 for morph targets, and from the material's own values otherwise.
		for _, expression in ipairs(behavior.avatar_expressions) do
			for _, bind in ipairs(expression.morph_target_binds) do
				count_item_and_pause()
				local weights = morphs[bind.morph_node]
				if weights and weights[bind.morph_target] then weights[bind.morph_target] = 0 end
			end
		end
		for index, expression in ipairs(behavior.avatar_expressions) do
			local weight = weight_of(index, expression)
			if weight > 0 then
				for _, bind in ipairs(expression.morph_target_binds) do
					count_item_and_pause()
					local weights = morphs[bind.morph_node]
					local before = weights and weights[bind.morph_target]
					if weights and before then weights[bind.morph_target] = before + weight * bind.morph_weight end
				end
				for _, bind in ipairs(expression.material_color_binds) do
					count_item_and_pause()
					local material, color = scene.materials[bind.color_material], colors[bind.color_material]
					if material and color then
						for i = 1, 4 do color[i] = (color[i] or 0) + weight * ((bind.bound_color[i] or 0) - (material.base_color[i] or 1)) end
					end
				end
				for _, bind in ipairs(expression.texture_transform_binds) do
					count_item_and_pause()
					local transform, own = transforms[bind.transform_material], material_texture_transform(bind.transform_material)
					if transform then
						transform[1] = (transform[1] or 1) + weight * ((bind.bound_uv_scale[1] or 1) - (own[1] or 1))
						transform[2] = (transform[2] or 1) + weight * ((bind.bound_uv_scale[2] or 1) - (own[2] or 1))
						transform[3] = (transform[3] or 0) + weight * ((bind.bound_uv_offset[1] or 0) - (own[3] or 0))
						transform[4] = (transform[4] or 0) + weight * ((bind.bound_uv_offset[2] or 0) - (own[4] or 0))
					end
				end
			end
		end
		morph_weights_by_node, base_color_by_material, texture_transform_by_material = morphs, colors, transforms
	end

	-- One step of all spring bones, with the model turned by `angle`. The matrices of the other nodes are placed.
	local function step_springs(angle)
		--: is(angle, Number)
		--: returns()
		local to_room = quaternion_around(0, 1, 0, angle)
		local from_room = invert_quaternion(to_room)
		local colliders = {} --: is(colliders, Map(Number, List(Number)))
		local function collider_in_room(index)
			--: is(index, Number)
			--: returns(Optional(List(Number)))
			local known = colliders[index]
			if known then return known end
			local collider = behavior.spring_bone_colliders[index]
			local matrix = collider and world[collider.collider_node]
			if not collider or not matrix then return nil end
			local offset, tail = collider.collider_offset, collider.capsule_tail or collider.collider_offset
			local x, y, z = rotate_vector(to_room, transform_point(matrix, offset[1] or 0, offset[2] or 0, offset[3] or 0))
			local tx, ty, tz = rotate_vector(to_room, transform_point(matrix, tail[1] or 0, tail[2] or 0, tail[3] or 0))
			local placed = { x, y, z, tx - x, ty - y, tz - z, collider.radius }
			colliders[index] = placed
			return placed
		end
		local farthest, tests, computed_ms, began = 0, 0, 0, now_ms()
		-- Counts a test of a bone against a collider, or a node. Returns whether the step has computed for too long.
		local function is_spring_step_over_time_limit()
			--: returns(Boolean)
			tests = tests + 1
			if tests % TESTS_BETWEEN_LOOKS ~= 0 then return false end
			computed_ms = computed_ms + now_ms() - began
			if computed_ms > LONGEST_STEP_MS then return true end
			pause()
			began = now_ms()
			return false
		end
		for _, at in ipairs(parents_first) do
			local spring = spring_state_by_node[at]
			if spring then
				rotations[at] = nil
				place_node(at)
				local joint = spring.joint
				local here, rest_here = world[at] or {}, world_rotation[at] or {}
				local head_x, head_y, head_z = rotate_vector(to_room, here[13] or 0, here[14] or 0, here[15] or 0)
				local center = spring.inertia_center_node
				local center_matrix = center and world[center]
				local x, y, z, before_x, before_y, before_z = spring.tail_x, spring.tail_y, spring.tail_z, spring.before_x, spring.before_y, spring.before_z
				if center_matrix then
					x, y, z = rotate_vector(to_room, transform_point(center_matrix, x, y, z))
					before_x, before_y, before_z = rotate_vector(to_room, transform_point(center_matrix, before_x, before_y, before_z))
				end
				local axis = spring.rest_axis
				local toward_x, toward_y, toward_z = rotate_vector(to_room, rotate_vector(rest_here, axis[1] or 0, axis[2] or 0, axis[3] or 0))
				local keeps = 1 - max(0, min(1, joint.drag_force))
				local stiff, heavy = STEP_SECONDS * joint.stiffness, STEP_SECONDS * joint.gravity_power
				local gravity = joint.gravity_direction
				local next_x = x + (x - before_x) * keeps + toward_x * stiff + (gravity[1] or 0) * heavy
				local next_y = y + (y - before_y) * keeps + toward_y * stiff + (gravity[2] or 0) * heavy
				local next_z = z + (z - before_z) * keeps + toward_z * stiff + (gravity[3] or 0) * heavy
				local length = spring.bone_length
				local function keep_length()
					local dx, dy, dz = normalize(next_x - head_x, next_y - head_y, next_z - head_z)
					if dx == 0 and dy == 0 and dz == 0 then dx, dy, dz = toward_x, toward_y, toward_z end
					next_x, next_y, next_z = head_x + dx * length, head_y + dy * length, head_z + dz * length
				end
				keep_length()
				for _, index in ipairs(spring.chain_collider_numbers) do
					local collider = collider_in_room(index)
					if collider then
						local cx, cy, cz, sx, sy, sz = collider[1] or 0, collider[2] or 0, collider[3] or 0, collider[4] or 0, collider[5] or 0, collider[6] or 0
						local dx, dy, dz = next_x - cx, next_y - cy, next_z - cz
						local square = sx * sx + sy * sy + sz * sz
						if square > 0 then
							local along = max(0, min(1, (dx * sx + dy * sy + dz * sz) / square))
							dx, dy, dz = dx - sx * along, dy - sy * along, dz - sz * along
						end
						local away = sqrt(dx * dx + dy * dy + dz * dz)
						local inside = (collider[7] or 0) + joint.hit_radius - away
						if inside > 0 and away > 0 then
							next_x, next_y, next_z = next_x + dx / away * inside, next_y + dy / away * inside, next_z + dz / away * inside
							keep_length()
						end
					end
					if is_spring_step_over_time_limit() then are_springs_given_up = true return end
				end
				farthest = max(farthest, abs(next_x - x), abs(next_y - y), abs(next_z - z))
				if center_matrix then
					local bx, by, bz = transform_point_back(center_matrix, rotate_vector(from_room, x, y, z))
					local ax, ay, az = transform_point_back(center_matrix, rotate_vector(from_room, next_x, next_y, next_z))
					spring.before_x, spring.before_y, spring.before_z, spring.tail_x, spring.tail_y, spring.tail_z = bx, by, bz, ax, ay, az
				else
					spring.before_x, spring.before_y, spring.before_z, spring.tail_x, spring.tail_y, spring.tail_z = x, y, z, next_x, next_y, next_z
				end
				local dx, dy, dz = rotate_vector(invert_quaternion(rest_here), rotate_vector(from_room, next_x - head_x, next_y - head_y, next_z - head_z))
				dx, dy, dz = normalize(dx, dy, dz)
				rotations[at] = multiply_quaternions(rest_rotation[at] or {}, quaternion_between(axis[1] or 0, axis[2] or 0, axis[3] or 0, dx, dy, dz))
				place_node(at)
			else
				place_node(at)
			end
			if is_spring_step_over_time_limit() then are_springs_given_up = true return end
		end
		if farthest > RESTING_DISTANCE then still_steps = 0 else still_steps = still_steps + 1 end
	end

	local function advance(elapsed_ms, pause_advance)
		--: is(elapsed_ms, Number); is(pause_advance, Function({}, {}))
		--: returns(Boolean)
		pause = pause_advance
		-- What is set while this is paused is for the next advance.
		local heading_now, chosen_now, is_following_now, viewer_now = heading, chosen_expression, is_following, viewer_position
		local is_turned = heading_now ~= simulated_heading
		if is_turned and has_springs and not are_springs_given_up then are_springs_resting, still_steps = false, 0 end
		if not is_changed and are_springs_resting then
			simulated_heading = heading_now
			return false
		end
		is_changed = false
		for _, constraint in ipairs(constraints) do
			rotations[constraint.constrained_node] = nil
			count_item_and_pause()
		end
		for at in pairs(expression_rotations) do rotations[at] = nil end
		place_all_nodes()
		apply_expressions(compute_gaze(viewer_now, is_following_now), chosen_now)
		has_final_world_matrix = {}
		for _, constraint in ipairs(constraints) do
			apply_constraint(constraint)
			count_item_and_pause()
		end
		if has_springs and not are_springs_resting and not are_springs_given_up then
			place_all_nodes()
			accumulated_seconds = min(accumulated_seconds + elapsed_ms / 1000, MOST_STEPS * STEP_SECONDS)
			local steps = floor(accumulated_seconds / STEP_SECONDS + 1e-6)
			accumulated_seconds = max(0, accumulated_seconds - steps * STEP_SECONDS)
			local from = simulated_heading
			for step = 1, steps do
				simulated_heading = from + (heading_now - from) * step / steps
				step_springs(simulated_heading)
				if are_springs_given_up then break end
			end
			if still_steps >= RESTING_STEPS or are_springs_given_up then are_springs_resting, accumulated_seconds = true, 0 end
		end
		if are_springs_given_up then
			for at in pairs(spring_state_by_node) do rotations[at] = nil end
			are_springs_resting = true
		end
		place_all_nodes()

		local is_other = false
		for at, matrix in pairs(world) do
			count_item_and_pause()
			local before = last_returned_matrices[at]
			if not before then
				is_other = true
			else
				for i = 1, 16 do
					if abs((before[i] or 0) - (matrix[i] or 0)) > 1e-7 then is_other = true break end
				end
			end
			if is_other then break end
		end
		for at, weights in pairs(morph_weights_by_node) do
			local before = last_returned_morph_weights[at]
			for target, weight in ipairs(weights) do
				count_item_and_pause()
				if not before or abs((before[target] or 0) - weight) > 1e-5 then is_other = true end
			end
		end
		local said = {} --: is(said, List(String))
		for _, by_material in ipairs({ base_color_by_material, texture_transform_by_material }) do
			local materials = {} --: is(materials, List(Number))
			for material in pairs(by_material) do materials[#materials + 1] = material end
			table.sort(materials)
			for _, material in ipairs(materials) do
				count_item_and_pause()
				for _, value in ipairs(by_material[material] or {}) do said[#said + 1] = ("%.6f"):format(value) end
			end
		end
		local materials_now = table.concat(said, " ")
		if materials_now ~= last_returned_material_values then is_other, last_returned_material_values = true, materials_now end
		if is_other then
			for at, matrix in pairs(world) do last_returned_matrices[at] = matrix end
			for at, weights in pairs(morph_weights_by_node) do last_returned_morph_weights[at] = weights end
		end
		return is_other
	end

	local own = { set_chosen_expression = function(index)
		if index ~= chosen_expression then chosen_expression, is_changed = index, true end
	end, set_gaze_follows_viewer = function(now)
		if now ~= is_following then is_following, is_changed = now, true end
	end, set_viewer_position = function(position)
		local before = viewer_position
		if not before or before[1] ~= position[1] or before[2] ~= position[2] or before[3] ~= position[3] then
			viewer_position = { position[1] or 0, position[2] or 0, position[3] or 0 }
			if behavior.gaze and is_following then is_changed = true end
		end
	end, turn_model_by_radians = function(radians)
		heading = heading + radians
	end, advance_motion_by_elapsed_ms = advance, is_avatar_at_rest = function()
		return not is_changed and are_springs_resting and heading == simulated_heading
	end, get_avatar_pose = function()
		local matrices = {} --: is(matrices, List(List(Number)))
		for at in ipairs(nodes) do matrices[at] = world[at] or rest_world[at] or rest_local[at] or {} end
		return { node_matrices = matrices, morph_weights_by_node = morph_weights_by_node, base_color_by_material = base_color_by_material,
			texture_transform_by_material = texture_transform_by_material }
	end }
	--: is(own, AvatarMotion)
	return own
end
