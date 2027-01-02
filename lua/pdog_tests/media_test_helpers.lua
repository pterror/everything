-- create_media_test_renderers(support) -> painter(world), mixer(world): the plain Lua media renderer and mixer; and
-- assert_near(got, wanted, most, what): an error if got differs from wanted by more than most.
return function(support)
	local memory = support.memory
	local function painter(world) return require("media.lua_renderer")(world.tools, memory, nil) end
	local function mixer(world) return require("media.lua_mixer")(world.tools, memory) end
	local function assert_near(got, wanted, most, what) assert(got and math.abs(got - wanted) <= most, ("%s: %s and not %s"):format(what or "it is", tostring(got), wanted)) end
	return painter, mixer, assert_near
end
