-- lua/bind with Box3D: small programs that use it, and what is refused. What claims say is tested for libraries in
-- general in lua/pdog_tests/bind/cases.lua.
local support = ...
local eq = support.eq
local bind, libraries = support.bind()
local collectgarbage = support.collectgarbage
local NATIVE = support.root .. "/native/linux-" .. support.architecture .. "/lib"

local function all(name)
	bind.core.state.is_in_use = false
	local library, problems = bind.all(libraries[name], NATIVE .. name .. ".so")
	return library or error(problems[1].file .. ": " .. problems[1].message)
end
local b3 = require("c.box3d")(all("box3d"))

local refused = support.expect_call_to_fail_with_message_containing

local function point3(x, y, z)
	local point = b3.new.b3Vec3(1)
	point:set_x(0, x)
	point:set_y(0, y)
	point:set_z(0, z)
	return point
end

local function body3(world, type, x, y, z)
	local def = b3.new.b3BodyDef(1)
	def:set_type(0, type)
	def:set_position_x(0, x)
	def:set_position_y(0, y)
	def:set_position_z(0, z)
	return assert(b3.b3CreateBody(world, def))
end

-- A cube of 1 m
local function cube3()
	local points = b3.new.b3Vec3(8)
	for index = 0, 7 do
		points:set_x(index, index % 2 - 0.5)
		points:set_y(index, math.floor(index / 2) % 2 - 0.5)
		points:set_z(index, math.floor(index / 4) - 0.5)
	end
	return assert(b3.b3CreateHull(points, 8))
end

-- Cubes that fall on ground of triangles.
local function tower3(workers)
	local def = b3.new.b3WorldDef(1)
	def:set_workerCount(0, workers)
	local world = assert(b3.b3CreateWorld(def))
	local shape = b3.new.b3ShapeDef(1)
	local mesh = assert(b3.b3CreateGridMesh(20, 20, 2, 1, true))
	assert(b3.b3CreateMeshShape(body3(world, b3.b3_staticBody, 0, 0, 0), shape, mesh, point3(1, 1, 1)))
	local hull, cubes = cube3(), {}
	for index = 1, 40 do
		cubes[index] = body3(world, b3.b3_dynamicBody, index % 4 * 1.5 - 3, 1 + math.floor(index / 4) * 1.5, index % 3 * 0.1)
		assert(b3.b3CreateHullShape(cubes[index], shape, hull))
	end
	return world, cubes, mesh, hull
end

local function places3(cubes)
	local list = {}
	for index, cube in ipairs(cubes) do
		local at = b3.b3Body_GetPosition(cube)
		list[index] = ("%.17g %.17g %.17g"):format(at:get_x(0), at:get_y(0), at:get_z(0))
	end
	return table.concat(list, "\n")
end

local T = {}

T["Box3D: the same steps give the same bits, on one thread and on four"] = function()
	local all_places = {}
	for turn, workers in ipairs({ 1, 4, 4 }) do
		local world, cubes = tower3(workers)
		for _ = 1, 100 do
			b3.b3World_Step(world, 1 / 60, 4)
		end
		all_places[turn] = places3(cubes)
		eq(b3.b3Body_GetPosition(cubes[1]):get_y(0) > 0.4, true)
		b3.b3DestroyWorld(world)
	end
	eq(all_places[2], all_places[1])
	eq(all_places[3], all_places[1])
end

T["Box3D: a callback can use the shape that its call looks for"] = function()
	local world = assert(b3.b3CreateWorld(b3.new.b3WorldDef(1)))
	local sphere, shape_proxy, transform = b3.new.b3Sphere(1), b3.new.b3ShapeProxy(1), b3.new.b3Transform(1)
	sphere:set_radius(0, 1)
	assert(b3.b3CreateSphereShape(body3(world, b3.b3_staticBody, 0, 0, 0), b3.new.b3ShapeDef(1), sphere))
	shape_proxy:set_points(0, point3(0, 0, 0))
	shape_proxy:set_radius(0, 0.5)
	transform:set_q_s(0, 1)
	local overlaps
	b3.b3World_OverlapShape(world, point3(0, 0, 0), shape_proxy, b3.new.b3QueryFilter(1), function()
		overlaps = b3.b3OverlapSphere(sphere, transform, shape_proxy)
		refused("can only be read", shape_proxy.set_points, shape_proxy, 0, point3(1, 1, 1))
		return true
	end)
	eq(overlaps, true)
	b3.b3DestroyWorld(world)
end

T["Box3D: what is gone, and what a shape needs"] = function()
	local world, cubes, mesh, hull = tower3(1)
	refused("b3Body_GetType", b3.b3CreateMeshShape, cubes[1], b3.new.b3ShapeDef(1), mesh, point3(1, 1, 1))
	-- A shape has its own copy of a hull, but not of a mesh, which therefore stays in C as long as the shape.
	b3.b3DestroyHull(hull)
	b3.b3DestroyMesh(mesh)
	eq(mesh:is_open(), false)
	refused("", b3.b3CreateHullShape, cubes[1], b3.new.b3ShapeDef(1), hull)
	for _ = 1, 60 do
		b3.b3World_Step(world, 1 / 60, 4)
	end
	eq(b3.b3Body_GetPosition(cubes[1]):get_y(0) > 0.4, true)
	b3.b3DestroyBody(cubes[1])
	refused("gone", b3.b3Body_GetPosition, cubes[1])
	b3.b3DestroyWorld(world)
	refused("gone", b3.b3Body_GetPosition, cubes[2])
end

T["Box3D: height fields, rays and drawing call back"] = function()
	local world = assert(b3.b3CreateWorld(b3.new.b3WorldDef(1)))
	local field, heights = b3.new.b3HeightFieldDef(1), b3.new.Floats(9)
	heights:set(4, 2)
	field:set_countX(0, 3)
	field:set_countZ(0, 3)
	field:set_heights(0, heights)
	field:set_scale_x(0, 5)
	field:set_scale_y(0, 1)
	field:set_scale_z(0, 5)
	field:set_globalMinimumHeight(0, -10)
	field:set_globalMaximumHeight(0, 10)
	field:set_materialIndices(0, b3.new.Bytes(4))
	local hill = assert(b3.b3CreateHeightField(field))
	local ground = assert(b3.b3CreateHeightFieldShape(body3(world, b3.b3_staticBody, 0, 0, 0), b3.new.b3ShapeDef(1), hill))
	field:set_heights(0, b3.new.Floats(8))
	refused("needs 9 elements", b3.b3CreateHeightField, field)
	local hits = {}
	b3.b3World_CastRay(world, point3(5, 9, 5), point3(0, -20, 0), b3.new.b3QueryFilter(1), function(shape, at)
		eq(shape, ground)
		hits[#hits + 1] = at:get_y(0)
		return 1
	end)
	eq(#hits, 1)
	eq(math.abs(hits[1] - 2) < 0.02, true)
	-- C gives a transform of 28 bytes on the stack here.
	local ball, sphere = body3(world, b3.b3_dynamicBody, 1, 7, 3), b3.new.b3Sphere(1)
	sphere:set_radius(0, 0.5)
	assert(b3.b3CreateSphereShape(ball, b3.new.b3ShapeDef(1), sphere))
	b3.b3Body_SetName(ball, "ball")
	local draw, seen = b3.new.b3DebugDraw(1), {}
	draw:set_DrawTransformFcn(0, function(transform)
		seen[#seen + 1] = transform:get_p_x(0) .. " " .. transform:get_p_y(0) .. " " .. transform:get_p_z(0) .. " "
			.. transform:get_q_s(0)
	end)
	draw:set_drawMass(0, true)
	b3.b3World_Draw(world, draw, 1, 2 ^ 32 - 1)
	eq(table.concat(seen, "\n"), "1 7 3 1")
	b3.b3DestroyWorld(world)
end

T["Box3D: a recording is played again"] = function()
	local world = tower3(1)
	local recording = assert(b3.b3CreateRecording(0))
	b3.b3World_StartRecording(world, recording)
	for _ = 1, 60 do
		b3.b3World_Step(world, 1 / 60, 4)
	end
	b3.b3World_StopRecording(world)
	local data = assert(b3.b3Recording_GetData(recording))
	local player, frames = assert(b3.b3RecPlayer_Create(data, 1)), 0
	while b3.b3RecPlayer_StepFrame(player) do
		frames = frames + 1
	end
	eq(frames, 60)
	eq(b3.b3RecPlayer_HasDiverged(player), false)
	refused("has to be exactly what b3Recording_GetData wrote", b3.b3RecPlayer_Create, b3.new.Bytes(100), 1)
	b3.b3RecPlayer_Destroy(player)
	b3.b3DestroyWorld(world)
end

return T
