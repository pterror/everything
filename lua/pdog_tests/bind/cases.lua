-- What random calls seldom come to, each on purpose:
--
--   luajit lua/pdog_tests/bind/run.lua cases <victim library>
--
-- Prints the first that went wrong.
local outside = ...
local collectgarbage = outside.collectgarbage
local bind = require("bind.core")(outside.for_bind())
local v, new, c
do
	local names = { "open", "close", "read" }
	local libc = assert(require("bind.library")(require("bind.libraries")(outside.root .. "/").libc, outside.read,
		outside.platform))
	local describe = require("bind.wrappers").describe
	c = bind.load(describe(libc:derive(names).library), nil, "libc").calls
	local library = assert(require("bind.library")(outside.victim, outside.read, outside.platform))
	local derived = library:derive(outside.victim_names())
	for _, missing in ipairs(derived.missing) do
		error(missing.name .. ": " .. missing.question)
	end
	local loaded = bind.load(describe(derived.library), assert(bind.open(outside.arguments[1], "victim")), "victim")
	v, new = {}, loaded.new
	for name, call in pairs(loaded.calls) do
		v[(name:gsub("%.", "_"))] = call
	end
end

local function eq(got, wanted)
	if got ~= wanted then
		error("expected " .. tostring(wanted) .. ", got " .. tostring(got), 2)
	end
end
local function refused(text, f, ...)
	local ok, why = pcall(f, ...)
	if ok or not tostring(why):find(text, 1, true) then
		error("expected the error: " .. text .. ", got: " .. tostring(why), 2)
	end
end
local function clean()
	for _ = 1, 4 do
		collectgarbage()
		bind.count()
	end
end
local function box(text)
	return v.v_box_copy(bind.memory.view(text))
end
local function hooks_with(visit)
	local hooks = v.v_hooks_create()
	v.v_hooks_on_visit(hooks, visit)
	return hooks
end
-- Gives freed memory other contents.
local function churn()
	clean()
	for _ = 1, 50 do
		box("zzz")
	end
	clean()
end

local CASES = {
	{ "memory that C allocates and the caller frees is copied, and freed at once", function()
		local before = v.v_alive()
		eq(v.v_new_copy_of_text("copied"), "copied")
		eq(v.v_new_copy_of_text(""), nil)
		local bytes = v.v_new_bytes_with_length_output(3)
		eq(bytes.length, 3)
		eq(bytes:get(2), 3)
		eq(v.v_new_bytes_with_length_output(0), nil)
		local count, written = v.v_write_new_bytes(4)
		eq(count, 4)
		eq(written:get(3), 4)
		eq(v.v_write_new_bytes(0), nil)
		eq(v.v_write_new_bytes_and_length(2):get(1), 2)
		eq(v.v_write_new_bytes_and_length(0), nil)
		local is_done, no_message = v.v_fail_with_new_message(0)
		eq(is_done, true)
		eq(no_message, nil)
		local has_worked, message, error_number = v.v_fail_with_new_message(1)
		eq(has_worked, false)
		eq(message, nil)
		eq(error_number, 1)
		eq(v.v_alive(), before)
	end },
	{ "a pointer that C moves forward is a String and how much of it is behind", function()
		local before = v.v_alive()
		local words, offset = {}, 0
		while true do
			local word, next_offset = v.v_take_next_word("one two  three", offset)
			if not word then break end
			words[#words + 1], offset = word, next_offset
		end
		eq(table.concat(words, ","), "one,two,three")
		eq(offset, 14)
		refused("offset", v.v_take_next_word, "one", 4)
		refused("offset", v.v_take_next_word, "one", -1)
		refused("zero byte", v.v_take_next_word, "one\0two", 0)
		local byte, next_offset, remaining = v.v_take_next_byte("a\0b", 1)
		eq(byte, 0)
		eq(next_offset, 2)
		eq(remaining, 1)
		eq(v.v_take_next_byte("a", 1), nil)
		local value, after = v.v_take_two_bytes("\1\2\3", 0)
		eq(value, 258)
		eq(after, 2)
		eq(v.v_take_two_bytes("\1\2\3", 2), nil)
		refused("outside of what was passed", v.v_move_past_end, "one", 0)
		eq(v.v_alive(), before)
	end },
	{ "something of C's isn't ended by closing it", function()
		local group = v.v_group_create()
		v.v_group_grow(group)
		local one = v.v_group_peek(group, 0)
		v.v_box_destroy(one)
		eq(one:is_open(), false)
		eq(v.v_box_sum(v.v_group_peek(group, 0)) > 0, true)
		-- With a reference of ours it is.
		v.v_box_destroy(v.v_group_get(group, 0))
		eq(v.v_box_name(v.v_group_peek(group, 0)), "box 1")
	end },
	{ "nothing is kept by what it needs", function()
		local group = v.v_group_create()
		v.v_group_grow(group)
		refused("one argument needs the other", v.v_group_add, group, v.v_group_peek(group, 0))
		refused("one argument needs the other", v.v_group_add, group, v.v_box_inner(v.v_group_peek(group, 0)))
	end },
	{ "what a call writes to isn't given with what it has", function()
		local group, one = v.v_group_create(), box("one")
		eq(v.v_group_add(group, one), true)
		refused("one argument needs the other", v.v_group_drop_first, group, one)
		eq(v.v_group_count(group), 1)
		eq(v.v_group_drop_first(group, box("one")), v.v_box_sum(one))
		eq(v.v_group_count(group), 0)
	end },
	{ "what is shown of an object can't be written, and keeps it", function()
		local group = v.v_group_create()
		eq(v.v_group_item(group), nil)
		eq(v.v_group_label(group), nil)
		v.v_group_grow(group)
		eq(v.v_group_label(group), "full")
		local item = v.v_group_item(group)
		refused("can only be read", item.set_weight, item, 0, 1)
		refused("can only be read", v.v_items_fill, item)
		group = nil
		churn()
		eq(item:get_weight(0), 42)
	end },
	{ "flags of several bits", function()
		eq(v.v_flags(25, 0, 0), 250)
		refused("only allowed flags", v.v_flags, 8, 0, 0)
		refused("only allowed flags", v.v_flags, 16, 0, 0)
	end },
	{ "calls inside of calls have their own callbacks", function()
		local outer, inner = v.v_group_create(), v.v_group_create()
		local order = {}
		local group
		local inside = hooks_with(function()
			order[#order + 1] = "inner"
			return 0
		end)
		local outside_ = hooks_with(function()
			order[#order + 1] = "outer"
			-- C is in the middle of all that callbacks of this library are connected to.
			refused("in use by a call", v.v_hooks_run, inside, inner, 1)
			group = v.v_group_create()
			v.v_group_grow(group)
			return 0
		end)
		v.v_hooks_run(outside_, outer, 2)
		eq(v.v_group_count(group), 1)
		v.v_hooks_run(inside, inner, 1)
		eq(table.concat(order, " "), "outer outer inner")
	end },
	{ "no callback runs after one that failed", function()
		local group = v.v_group_create()
		v.v_group_grow(group)
		local count = 0
		local hooks = hooks_with(function()
			count = count + 1
			error("number " .. count, 0)
		end)
		refused("number 1", v.v_hooks_run, hooks, group, 5)
		eq(count, 1)
	end },
	{ "what a callback was shown ends with it", function()
		local group = v.v_group_create()
		v.v_group_add(group, box("abc"))
		local late, seen
		local count = 0
		v.v_hooks_run(hooks_with(function(one)
			count = count + 1
			-- The first is the group's.
			if count == 2 then
				late, seen = one, v.v_box_bytes(one)
				refused("only passed to a callback", v.v_box_inner, one)
			end
			return 0
		end), group, 1)
		churn()
		eq(seen:text(0, 3), "\0\1\2")
		refused("is closed", v.v_box_sum, late)
	end },
	{ "what a callback was shown needs the arguments of the call", function()
		local keeper = v.v_group_create()
		-- In functions, so that nothing is left on the stack.
		local function run()
			local group = v.v_group_create()
			v.v_group_add(group, box("abcdefgh"))
			local count = 0
			v.v_hooks_run(hooks_with(function(one)
				count = count + 1
				if count == 4 then
					v.v_group_add(keeper, one)
				end
				return 0
			end), group, 2)
		end
		run()
		churn()
		eq(v.v_group_count(keeper), 1)
		-- A handle without a reference would have to keep what keeps it.
		refused("only passed to a callback", v.v_group_peek, keeper, 0)
		eq(v.v_box_bytes(v.v_group_get(keeper, 0)):text(0, 8), "abcdefgh")
		-- It keeps the hooks now, and they a function that mentions it. That is never freed otherwise.
		keeper = nil
	end },
	{ "calls that call back can run often", function()
		local group = v.v_group_create()
		v.v_group_grow(group)
		local count = 0
		local hooks = hooks_with(function()
			count = count + 1
			return 0
		end)
		for _ = 1, 1000 do
			v.v_hooks_run(hooks, group, 1)
		end
		eq(count, 2000)
	end },
	{ "a library that says it wrote too much", function()
		refused("more than there was room for", v.v_lie, new.Bytes(3))
	end },
	{ "a descriptor that somebody else closed", function()
		local number = outside.next_descriptor()
		local old = assert(c.open("/dev/null", 0))
		outside.close(number)
		local own = assert(c.open("/dev/zero", 0))
		eq(old == own, false)
		refused("isn't owned by Lua", c.close, old)
		eq(c.read(own, new.Bytes(3)), 3)
		eq(outside.next_descriptor() == number, false)
	end },
	{ "what is loaded later belongs to the same library", function()
		local describe = require("bind.wrappers").describe
		local file = assert(bind.open(outside.arguments[1], "victim"))
		local library = assert(require("bind.library")(outside.victim, outside.read, outside.platform))
		local first = bind.load(describe(library:derive({ "v_group_create" }).library), file, "victim")
		local second = bind.load(describe(library:derive({ "v_group_count", "v_group_destroy" }).library), file, "victim")
		local group = first.calls.v_group_create()
		eq(second.calls.v_group_count(group), 0)
		-- Another copy of it doesn't.
		refused("a v_group_t expected", v.v_group_count, group)
		second.calls.v_group_destroy(group)
		eq(group:is_open(), false)
	end },
	{ "a digest tells contents apart", function()
		local path = outside.temporary()
		local seen = {}
		for _, text in ipairs({ "", "a", "b", "a\0", "aaaaaaaa", "aaaaaaaa\0", "aaaaaaab", ("x"):rep(65536), ("x"):rep(65537),
			("x"):rep(65536) .. "y", ("x"):rep(131072) }) do
			outside.write(path, text)
			local digest = bind.digest(path)
			eq(#digest, 16)
			eq(seen[digest], nil)
			seen[digest] = true
			eq(bind.digest(path), digest)
		end
		eq(bind.digest(path .. ".nothing"), "")
		eq(bind.open(path .. ".nothing", "x"), nil)
		eq(assert(bind.open(path, "x")).bytes(), ("x"):rep(131072))
		outside.remove(path)
	end },
	{ "a text in a field ends there", function()
		local label = new.v_label_t(1)
		eq(v.v_label_size(label), 0)
		label:set_text(0, "abc")
		eq(v.v_label_size(label), 3)
		refused("a String of at most 3 bytes", label.set_text, label, 0, "abcd")
		v.v_label_fill(label)
		refused("without a zero byte", v.v_label_size, label)
	end },
	{ "no bits become anything but a number", function()
		-- LuaJIT writes nil, false and its addresses as NaNs with other bits.
		local numbers, doubles = new.Floats(1), new.Doubles(1)
		local bytes, more = numbers:bytes(), doubles:bytes()
		local count = 0
		for high = 0xf7, 0xff do
			for low = 0, 255 do
				for _, rest in ipairs({ 0, 1, 255 }) do
					for at = 0, 5 do more:set(at, rest) end
					bytes:set(0, rest) bytes:set(1, rest) bytes:set(2, low) bytes:set(3, high)
					more:set(6, low) more:set(7, high)
					for _, value in ipairs({ numbers:get(0), doubles:get(0) }) do
						count = count + (type(value) == "number" and 1 or 0)
					end
				end
			end
		end
		eq(count, 9 * 256 * 3 * 2)
		refused("a NaN with extra bits", v.v_add, new.Floats(1), numbers)
		for _, value in ipairs({ 0, -0.5, 1 / 0, -1 / 0, 2 ^ -140 }) do
			numbers:set(0, value) doubles:set(0, value)
			eq(numbers:get(0), value) eq(doubles:get(0), value)
		end
		numbers:set(0, 0 / 0) doubles:set(0, 0 / 0)
		assert(numbers:get(0) ~= numbers:get(0) and doubles:get(0) ~= doubles:get(0))
		v.v_add(new.Floats(1), numbers)
	end },
	{ "memories of one struct fit each other", function()
		local surface, points, corners = new.v_surface_t(1), new.v_point_t(3), new.Int32s(6)
		for index = 0, 2 do points:set_x(index, 10 ^ index) end
		for index = 0, 5 do corners:set(index, index % 3) end
		surface:set_points(0, points)
		surface:set_corners(0, corners)
		eq(v.v_surface_sum(surface), 222)
		-- Colors have the length of the corners, in triangles.
		surface:set_colors(0, new.Bytes(1))
		refused("a different length", v.v_surface_sum, surface)
		surface:set_colors(0, new.Bytes(2))
		eq(v.v_surface_sum(surface), 222)
		surface:set_colors(0, nil)
		eq(v.v_surface_sum(surface), 222)
		for _, wrong in ipairs({ 3, -1 }) do
			corners:set(5, wrong)
			refused("each has to be less", v.v_surface_sum, surface)
		end
		surface:set_corners(0, new.Int32s(5))
		refused("needs a multiple of 3", v.v_surface_sum, surface)

		local grid = new.v_grid_t(1)
		grid:set_across(0, 3)
		grid:set_down(0, 4)
		grid:set_heights(0, new.Floats(12))
		grid:set_cells(0, new.Bytes(6))
		eq(v.v_grid_sum(grid), 0)
		grid:set_cells(0, new.Bytes(5))
		refused("needs 6 elements, and has 5", v.v_grid_sum, grid)
		grid:set_down(0, 3)
		refused("needs 9 elements, and has 12", v.v_grid_sum, grid)

		local parts = new.v_parts_t(1)
		refused("1 to 4 in all", v.v_parts_sum, parts)
		parts:set_some(0, new.v_item_t(3))
		eq(v.v_parts_sum(parts), 0)
		parts:set_others(0, new.v_item_t(2))
		refused("1 to 4 in all", v.v_parts_sum, parts)
	end },
	{ "an object in a field", function()
		local frames, keeper = new.v_frame_t(2), box("abc")
		frames:set_box(0, keeper)
		refused("has to be set", v.v_frames_sum, frames)
		frames:set_box(1, box("de"))
		clean()
		eq(v.v_frames_sum(frames), 5)
		v.v_box_destroy(keeper)
		refused("", v.v_frames_sum, frames)
	end },
	{ "values that have to do with each other", function()
		local function point(x, y)
			local at = new.v_point_t(1)
			at:set_x(0, x)
			at:set_y(0, y)
			return at
		end
		eq(v.v_line(point(1, 1), point(4, 1), point(1, 0), true), 3)
		refused("farther", v.v_line, point(1, 1), point(1, 1.005), point(1, 0), true)
		refused("length has to be 1", v.v_line, point(1, 1), point(4, 1), point(1, 1), true)
		refused("true", v.v_line, point(1, 1), point(4, 1), point(1, 0), false)
		local loop = new.v_point_t(3)
		for index = 0, 2 do loop:set_x(index, index) end
		eq(v.v_loop(loop), 3)
		loop:set_x(2, 0)
		refused("farther", v.v_loop, loop)
		refused("", v.v_loop, new.v_point_t(2))
	end },
	{ "a callback gets structs that no register has room for", function()
		local seen = {}
		eq(v.v_weigh(function(solid, index, _, other, share, last)
			seen[#seen + 1] = table.concat({ solid:get_x(0), solid:get_y(0), solid:get_z(0), solid:get_kind(0), index, other:get_x(0),
				other:get_z(0), other:get_kind(0), share, last }, " ")
			return index + 1
		end), 10203)
		eq(seen[3], "2 0.5 -2 2 2 102 300 -1 0.25 -5")
		refused("10", v.v_weigh, function() return 11 end)
		refused("", v.v_weigh, function() return 0 / 0 end)
	end },
	{ "what isn't finished can't be used, and what was done isn't forgotten", function()
		local one, other, tape = v.v_thing_create(new.v_thing_def_t(1)), v.v_thing_create(new.v_thing_def_t(1)), v.v_tape_create()
		v.v_thing_limit(one, 0, 1)
		eq(v.v_tape_length(tape), 0)
		v.v_thing_record(one, tape)
		refused("", v.v_tape_length, tape)
		v.v_thing_stop(other)
		refused("", v.v_tape_length, tape)
		refused("since v_thing_record", v.v_thing_limit, one, 0, 1)
		v.v_thing_limit(other, 0, 1)
		v.v_thing_stop(one)
		eq(v.v_tape_length(tape), 1)
		-- Whoever has the thing's next id isn't held to that.
		v.v_thing_destroy(one)
		local next = v.v_thing_create(new.v_thing_def_t(1))
		v.v_thing_limit(next, 0, 1)
		v.v_thing_destroy(next)
		v.v_thing_destroy(other)
	end },
	{ "what is asked about what something belongs to", function()
		local def = new.v_thing_def_t(1)
		local plain = v.v_thing_create(def)
		def:set_is_round(0, true)
		local round = v.v_thing_create(def)
		eq(v.v_thing_ask_outer(round), 1)
		refused("v_thing_kind", v.v_thing_ask_outer, plain)
		def:set_is_round(0, false)
		def:set_inside(0, round)
		eq(v.v_thing_ask_outer(v.v_thing_create(def)), 1)
		v.v_thing_destroy(plain)
		v.v_thing_destroy(round)
	end },
	{ "memories can't overlap", function()
		local all = new.Floats(4)
		refused("overlap", v.v_add, all, all)
		refused("overlap", v.v_add, all:subarray(0, 3), all:subarray(1, 3))
		v.v_add(all:subarray(0, 2), all:subarray(2, 2))
	end },
	{ "an id is the same as long as it's there, and can't be used after that", function()
		local def = new.v_thing_def_t(1)
		eq(def:get_name(0), nil)
		def:set_name(0, "one")
		def:set_user(0, 2 ^ 40 + 1)
		local one = v.v_thing_create(def)
		def:set_inside(0, one)
		eq(def:get_inside(0), one)
		local two = v.v_thing_create(def)
		eq(one == two, false)
		eq(v.v_thing_inside(two), one)
		eq(v.v_thing_inside(one), nil)
		eq(({ [one] = "first" })[v.v_thing_inside(two)], "first")
		eq(v.v_thing_user(two), 2 ^ 40 + 1)
		local list = new.v_thing_ts(5)
		eq(v.v_things(list, 5), 2)
		eq(list:get_id(1), two)
		eq(list:get_id(2), nil)
		v.v_thing_destroy(one)
		eq(one:is_open() or two:is_open(), false)
		refused("the v_thing_t is gone", v.v_thing_at, two)
		refused("set_inside: the v_thing_t is gone", def.set_inside, def, 0, two)
		refused("def.inside: the v_thing_t doesn't exist", v.v_thing_create, def)
		def:set_inside(0, nil)
		-- The same place, another generation.
		local three = v.v_thing_create(def)
		eq(three == one, false)
		eq(one:is_open(), false)
		v.v_thing_destroy(three)
		refused("a v_thing_t expected", v.v_thing_at, def)
	end },
	{ "values", function()
		local def = new.v_thing_def_t(2)
		local low, high = def:get_bits(1)
		eq(low, 2 ^ 32 - 1)
		eq(high, 2 ^ 32 - 1)
		eq(def:get_high(1), 1)
		eq(def.set_cookie, nil)
		eq(def.set_outline_count, nil)
		eq(def:get_outline_corners_x(1, 0), -1)
		refused("index 3", def.get_outline_corners_x, def, 1, 3)
		def:set_low(0, 2)
		refused("it can't be larger than .high", v.v_thing_create, def)
		def:set_low(0, 0)
		refused("a number from", def.set_low, def, 0, 1 / 0)
		def:set_at_x(0, -101)
		refused("v_point_is_good rejects it", v.v_thing_create, def)
		def:set_at_x(0, 1)
		def:set_is_round(0, true)
		local thing = v.v_thing_create(def)
		eq(v.v_thing_at(thing):get_x(0), 1)
		local to = new.v_point_t(1)
		to:set_y(0, 0.5)
		v.v_thing_move(thing, to)
		eq(v.v_thing_at(thing):get_y(0), 0.5)
		to:set_x(0, -200)
		refused("rejects it", v.v_thing_move, thing, to)
		refused("at least 1 elements", v.v_thing_move, thing, new.v_point_t(0))
		v.v_thing_set_bits(thing, 5, 2 ^ 32 - 1)
		low, high = v.v_thing_bits(thing)
		eq(low, 5)
		eq(high, 2 ^ 32 - 1)
		refused("a whole number from 0", v.v_thing_set_bits, thing, 5, 2 ^ 32)
		refused("it can't be larger than high", v.v_thing_limit, thing, 1, 0)
		refused("a number from", v.v_outline, 0 / 0)
		eq(v.v_outline(3):get_corners_y(0, 2), 3)
		refused("can only", new.v_outline_t(1).set_count or function() error("can only be read") end)
		v.v_thing_destroy(thing)
	end },
	{ "what the library is asked", function()
		local def = new.v_thing_def_t(1)
		local plain = v.v_thing_create(def)
		def:set_is_round(0, true)
		local round = v.v_thing_create(def)
		def:set_inside(0, plain)
		local inner = v.v_thing_create(def)
		eq(v.v_thing_corner(round, 1):get_x(0), 1)
		refused("v_thing_kind has to return 1 for it", v.v_thing_corner, plain, 1)
		refused("less than what v_thing_corners returns", v.v_thing_corner, round, 3)
		refused("a whole number from 0", v.v_thing_corner, round, -1)
		refused("it can't be the same as other", v.v_thing_join, plain, plain)
		local pair = v.v_thing_join(plain, inner)
		eq(v.v_pair_kind(pair), 7)
		eq(v.v_thing_join(plain, inner) == pair, false)
		refused("the v_pair_t is gone", v.v_pair_kind, pair)
		refused("it belongs to another one", v.v_thing_join, plain, round)
		v.v_thing_destroy(plain)
		v.v_thing_destroy(round)
	end },
	{ "what only holds until the next call is copied", function()
		local def = new.v_thing_def_t(1)
		def:set_name(0, "a name")
		local thing = v.v_thing_create(def)
		v.v_moved()
		v.v_thing_move(thing, new.v_point_t(1))
		local moved = v.v_moved()
		eq(v.v_moved():get_events(0):size(), 0)
		local events = moved:get_events(0)
		eq(events:size(), 1)
		eq(v.v_moved():get_count(0), 0)
		eq(events:get_thing(0), thing)
		v.v_thing_destroy(thing)
		clean()
		eq(events:get_name(0), "a name")
		eq(events:get_thing(0):is_open(), false)
	end },
	{ "an id keeps what it was given until it's gone", function()
		clean()
		local before = bind.count()
		local def = new.v_thing_def_t(1)
		local thing = v.v_thing_create(def)
		def:set_inside(0, thing)
		local inner = v.v_thing_create(def)
		v.v_thing_keep(inner, box("kept"))
		local touched = 0
		v.v_thing_on_touch(inner, function() touched = touched + 1 return 1 end)
		churn()
		eq(bind.count(), before + 1)
		eq(v.v_things_touch(), 1)
		v.v_thing_destroy(thing)
		eq(v.v_things_touch(), 0)
		clean()
		eq(bind.count(), before)
		eq(touched, 1)
	end },
	{ "structs come to a callback, and no id is used in it", function()
		local def = new.v_thing_def_t(1)
		def:set_at_x(0, 0.25)
		def:set_at_y(0, -0.5)
		def:set_bits(0, 7, 9)
		def:set_user(0, 11)
		local one, two = v.v_thing_create(def), v.v_thing_create(def)
		local seen = {}
		v.v_each(function(thing, at, place, share, low, high, user)
			seen[#seen + 1] = thing
			eq(at:get_x(0), 0.25)
			eq(at:get_y(0), -0.5)
			eq(place:get_x(0), 0.1)
			eq(place:get_y(0), -place:get_z(0))
			eq(place:get_y(0) >= 0, true)
			eq(share, 0.5)
			eq(low * 100 + high, 709)
			eq(user, 11)
			refused("no v_thing_t can be used while a call", v.v_thing_at, one)
			refused("no v_thing_t can be used while a call", one.is_open, one)
			return #seen
		end)
		eq(seen[1], one)
		eq(seen[2], two)
		refused("on purpose", v.v_each, function() error("on purpose") end)
		eq(one:is_open(), true)
		-- Each call has one of its own.
		for _ = 1, 2000 do
			v.v_each(function() return 0 end)
		end
		v.v_thing_destroy(one)
		v.v_thing_destroy(two)
	end },
	{ "callbacks in a struct", function()
		local def = new.v_thing_def_t(1)
		def:set_name(0, "drawn")
		local thing = v.v_thing_create(def)
		local draw = new.v_draw_t(1)
		v.v_draw(draw)
		local points, text = 0, nil
		draw:set_point(0, function(at) points = points + 1 + at:get_x(0) end)
		v.v_draw(draw)
		eq(points, 1)
		draw:set_text(0, function(own) text = own end)
		draw:set_flags(0, 1)
		v.v_draw(draw)
		eq(text, "drawn")
		draw:set_text(0, function() error("on purpose") end)
		refused("on purpose", v.v_draw, draw)
		draw:set_text(0, nil)
		draw:set_point(0, nil)
		churn()
		v.v_draw(draw)
		eq(points, 3)
		v.v_thing_destroy(thing)
	end },
	{ "bytes that only the library writes", function()
		local bytes = new.Bytes
		local image = bytes(v.v_things_save(nil))
		refused("exactly what v_things_save wrote", v.v_things_load, image)
		eq(v.v_things_save(image), 4)
		v.v_things_load(image)
		refused("can only be read", function() image:set(0, 1) end)
		refused("can only be read", v.v_things_save, image)
		refused("exactly what v_things_save wrote", v.v_things_load, image:subarray(0, 3))
		refused("exactly what v_things_save wrote", v.v_things_load, image:subarray(1, 3))
		refused("exactly what v_things_save wrote", v.v_things_load, bind.view("Z[\\]"))
		local small = bytes(3)
		eq(v.v_things_save(small), 4)
		small:set(0, 1)
		refused("exactly what v_things_save wrote", v.v_things_load, small)
		local def = new.v_thing_def_t(1)
		def:set_name(0, "spelled")
		local thing = v.v_thing_create(def)
		local letters = v.v_thing_letters(thing)
		eq(letters:text(0, letters:size()), "spelled")
		v.v_thing_spell(thing, letters)
		refused("exactly what v_thing_letters wrote", v.v_thing_spell, thing, image)
		v.v_thing_destroy(thing)
	end },
	{ "an object in our own memory", function()
		clean()
		local before = bind.count()
		local heap = v.v_heap_create()
		churn()
		eq(v.v_heap_add(heap), 1)
		eq(v.v_heap_add(heap), 2)
		v.v_heap_destroy(heap)
		refused("is closed", v.v_heap_add, heap)
		v.v_heap_create()
		clean()
		eq(bind.count(), before)
	end },
	{ "fields of an object", function()
		local film = v.v_film_new()
		eq(v.v_film_t_width(film), 40)
		eq(v.v_film_t_start(film), -2 ^ 63)
		eq(v.v_film_t_speed(film), 1.5)
		eq(v.v_film_t_rate_den(film), 1001)
		eq(v.v_film_t_sizes(film, 2), 3)
		for _, wrong in ipairs({ -1, 3, 0.5, 2 ^ 32, 0 / 0 }) do
			refused("a whole number from 0 to 2", v.v_film_t_sizes, film, wrong)
		end
		-- As many bytes as the other field says, and only an address if there is one.
		eq(v.v_film_t_rows(film, 0):text(0, 4), "rows")
		eq(v.v_film_t_rows(film, 0):size(), 4)
		eq(v.v_film_t_rows(film, 1), nil)
		v.v_film_turn(film, 2)
		eq(v.v_film_t_rows(film, 0):size(), 2)
		v.v_film_turn(film, -1)
		refused("can't have a size", v.v_film_t_rows, film, 0)
		-- Writing.
		eq(v.v_film_t_rate_set_num(film, -5), nil)
		eq(v.v_film_t_rate_num(film), -5)
		refused("a whole number from", v.v_film_t_rate_set_num, film, 2 ^ 31)
		refused("v_film_t.rows.0 has to return NULL for it", v.v_film_t_set_width, film, 10)
		v.v_film_turn(film, 0)
		v.v_film_t_set_width(film, 10)
		eq(v.v_film_t_width(film), 10)
		refused("a whole number from 1 to 100", v.v_film_t_set_width, film, 101)
		v.v_film_end(film)
		refused("is closed", v.v_film_t_width, film)
		refused("is closed", v.v_film_t_set_state, film, 0)
		refused("a v_film_t expected", v.v_film_t_width, v.v_group_create())
	end },
	{ "objects and addresses in the fields of an object", function()
		local film = v.v_film_new()
		eq(v.v_film_t_maker_name(film), nil)
		eq(v.v_film_t_maker_year(film), nil)
		refused("there are fewer than that", v.v_film_t_pictures, film, 0)
		eq(v.v_film_add(film, 7), 1)
		eq(v.v_film_add(film, 0), 2)
		eq(v.v_film_t_maker_name(film), "somebody")
		eq(v.v_film_t_maker_year(film), 1999)
		eq(v.v_film_t_pictures_title(film, 0), "a title")
		eq(v.v_film_t_pictures_title(film, 1), nil)
		refused("there are fewer than that", v.v_film_t_pictures_title, film, 2)
		local picture = v.v_film_t_pictures(film, 0)
		refused("there are fewer than that", v.v_film_t_pictures, film, 2)
		eq(v.v_picture_t_width(picture), 7)
		eq(v.v_picture_t_share(picture), 0.5)
		eq(v.v_picture_t_rate_num(picture), 7)
		-- It lies in the film, which stays as long.
		v.v_film_end(film)
		refused("is closed", v.v_film_t_width, film)
		churn()
		eq(v.v_picture_t_title(picture), "a title")
	end },
	{ "what a union holds", function()
		local parcel = v.v_parcel_new()
		eq(v.v_parcel_t_holds_number(parcel), 7)
		eq(v.v_parcel_t_holds_set_number(parcel, 9), nil)
		eq(v.v_parcel_t_holds_loose(parcel), 9)
		refused("v_parcel_t.kind has to be 1", v.v_parcel_t_holds_text, parcel)
		refused("v_parcel_t.kind has to be 2", v.v_parcel_t_holds_maker_name, parcel)
		refused("v_parcel_t.kind has to be 2", v.v_parcel_t_holds_maker_year, parcel)
		refused("v_parcel_t.kind has to be 3", v.v_parcel_t_holds_list_slips_kind, parcel, 0)
		refused("v_tag_t.kind has to be 2", v.v_parcel_t_tag_picture_width, parcel)
		v.v_parcel_fill(parcel, 1)
		eq(v.v_parcel_t_holds_text(parcel), "in the parcel")
		-- It would be taken for the address of a text.
		refused("v_parcel_t.kind has to be 0", v.v_parcel_t_holds_set_number, parcel, 9)
		refused("v_parcel_t.kind has to be 0", v.v_parcel_t_holds_number, parcel)
		v.v_parcel_fill(parcel, 2)
		refused("v_parcel_t.kind has to be 1", v.v_parcel_t_holds_text, parcel)
		eq(v.v_parcel_t_holds_maker_name(parcel), "its maker")
		eq(v.v_parcel_t_holds_maker_year(parcel), 2001)
		-- Unions in a list that is in a union: each has its own.
		v.v_parcel_fill(parcel, 3)
		eq(v.v_parcel_t_holds_list_count(parcel), 3)
		refused("there are fewer than that", v.v_parcel_t_holds_list_slips_text, parcel, 3)
		eq(v.v_parcel_t_holds_list_slips_kind(parcel, 2), 2)
		eq(v.v_parcel_t_holds_list_slips_text(parcel, 1), "a text")
		refused("v_slip_t.kind has to be 1", v.v_parcel_t_holds_list_slips_text, parcel, 0)
		eq(v.v_parcel_t_holds_list_slips_maker_name(parcel, 0), "a slip")
		refused("v_slip_t.kind mustn't be 1", v.v_parcel_t_holds_list_slips_maker_name, parcel, 1)
		eq(v.v_parcel_t_others_text(parcel, 0), "a text")
		eq(v.v_parcel_t_others_maker_year(parcel, 1), 1999)
		refused("v_slip_t.kind has to be 1", v.v_parcel_t_others_text, parcel, 1)
		-- As many bytes as two numbers multiplied, and always as many.
		local bytes, colors = v.v_parcel_t_stamp_bytes_0(parcel), v.v_parcel_t_stamp_bytes_1(parcel)
		eq(bytes:size(), 15)
		eq(bytes:get(14), 0xab)
		eq(colors:size(), 16)
		eq(colors:get(15), 0xcd)
		v.v_parcel_fill(parcel, 0)
		eq(bytes:get(14), 0xab)
		eq(v.v_parcel_t_stamp_bytes_0(parcel), nil)
		eq(v.v_parcel_t_stamp_bytes_1(parcel), nil)
		-- NULL on the way.
		v.v_parcel_fill(parcel, 4)
		refused("a length of -5 times -2", v.v_parcel_t_stamp_bytes_0, parcel)
		eq(v.v_parcel_t_holds_list_slips_text(parcel, 1), nil)
		v.v_parcel_end(parcel)
		refused("is closed", v.v_parcel_t_holds_text, parcel)
	end },
	{ "conditions about fields, and parameters that are fields", function()
		local film = v.v_film_new()
		eq(v.v_film_tell_not(film), 0)
		v.v_film_t_set_state(film, 1)
		refused("v_film_t.state", v.v_film_tell_not, film)
		v.v_film_t_set_state(film, 2)
		eq(v.v_film_tell_not(film), 2)
		refused("v_film_state", v.v_film_t_set_state, film, 0)
		refused("one of the allowed values", v.v_film_t_set_state, v.v_film_new(), 3)
		eq(v.v_film_size(film), 44)
		eq(v.v_film_long(film), 8)
		v.v_film_turn(film, -5)
		eq(v.v_film_long(film), -10)
		v.v_film_turn(film, 4)
		v.v_film_turn(film, 0)
		refused("v_film_t.rows.0", v.v_film_size, film)
		-- A failure, its reason, and a text that is given back.
		local done, text, why = v.v_film_tell(film)
		eq(done, false)
		eq(text, nil)
		eq(why, -2)
		v.v_film_add(film, 1)
		done, text = v.v_film_tell(film)
		eq(done, true)
		eq(text, "somebody")
		local count
		count, why = v.v_film_add(film, 13)
		eq(count, nil)
		eq(why, -13)
	end },
	{ "an object that C puts into a place", function()
		clean()
		local before = v.v_alive()
		local code, film, why = v.v_film_open(-9)
		eq(code, nil)
		eq(film, nil)
		eq(why, -9)
		code, film = v.v_film_open(3)
		eq(code, 3)
		eq(v.v_film_t_width(film), 40)
		eq(v.v_alive(), before + 1)
		v.v_film_end(film)
		eq(v.v_alive(), before)
		v.v_film_open(0)
		churn()
		eq(v.v_alive(), before)
	end },
	{ "threads of the library, or callbacks that they would call", function()
		local def = new.v_thing_def_t(1)
		def:set_threads(0, 2)
		refused("Lua can't be called from those", v.v_thing_create, def)
		def:set_threads(0, 1)
		v.v_thing_destroy(v.v_thing_create(def))
	end },
	{ "what was called for an object counts for each object of the call, and is never forgotten", function()
		local unrelated_box, first, second = box("unrelated_box"), v.v_locker_create(), v.v_locker_create()
		eq(v.v_locker_look(second), 0)
		v.v_empty_two_lockers(unrelated_box, first, second)
		refused("since v_empty_two_lockers was called", v.v_locker_look, first)
		refused("since v_empty_two_lockers was called", v.v_locker_look, second)
		refused("since v_empty_two_lockers was called", v.v_empty_two_lockers, unrelated_box, v.v_locker_create(), second)
		-- The drawer is the locker's, so C would still have it after Lua's last handle is gone.
		refused("Lua created and owns", v.v_drawer_empty, v.v_locker_drawer(first))
		eq(v.v_drawer_look(v.v_locker_drawer(first)), 0)
	end },
	{ "a product of 64-bit numbers doesn't overflow", function()
		local rows = new.v_row_buffer_t(1)
		rows:set_row_bytes(0, bind.memory.Bytes(4096))
		rows:set_row_count(0, 1)
		local function progress() return 0 end
		eq(v.v_sum_first_bytes_of_rows(rows, progress), 0)
		for _, count in ipairs({ 2, 2 ^ 51, 2 ^ 52, 2 ^ 53 - 1 }) do
			rows:set_row_count(0, count)
			refused("it can't be larger than", v.v_sum_first_bytes_of_rows, rows, progress)
		end
	end },
	{ "what a running call only reads can't be changed or kept", function()
		local rows, values = new.v_row_buffer_t(1), bind.memory.Bytes(4096)
		values:set(0, 7)
		rows:set_row_bytes(0, values)
		rows:set_row_count(0, 1)
		local sum = v.v_sum_first_bytes_of_rows(rows, function()
			refused("can only be read", rows.set_row_bytes, rows, 0, bind.memory.Bytes(1))
			refused("can only be read", rows.set_row_count, rows, 0, 2)
			refused("can only be read", values.set, values, 0, 1)
			refused("in use by a call", v.v_box_create, values)
			return 0
		end)
		eq(sum, 7)
		rows:set_row_count(0, 0)
		values:set(0, 8)
		eq(values:get(0), 8)
	end },
	{ "a struct that a running call only reads can be read by another call", function()
		local rows, values, nested_sum = new.v_row_buffer_t(1), bind.memory.Bytes(4096), nil
		values:set(0, 7)
		rows:set_row_bytes(0, values)
		rows:set_row_count(0, 1)
		eq(v.v_sum_first_bytes_of_rows(rows, function()
			nested_sum = v.v_sum_first_bytes_of_rows(rows, function() return 0 end)
			return 0
		end), 7)
		eq(nested_sum, 7)
	end },
	{ "C can keep memory that something else has while a running call reads it", function()
		local rows, values, created_box = new.v_row_buffer_t(1), bind.memory.Bytes(4096), nil
		rows:set_row_bytes(0, values)
		rows:set_row_count(0, 1)
		local first_box = v.v_box_create(values)
		v.v_sum_first_bytes_of_rows(rows, function()
			created_box = v.v_box_create(values)
			return 0
		end)
		eq(v.v_box_sum(created_box), v.v_box_sum(first_box))
	end },
	{ "an error in a callback outside of a call is raised by the next call, and nothing if there is none", function()
		local rows = new.v_row_buffer_t(1)
		rows:set_row_bytes(0, bind.memory.Bytes(1))
		local function destroy_locker(destruction_callback)
			local locker = v.v_locker_create()
			v.v_locker_set_destruction_callback(locker, destruction_callback)
			locker = nil
			outside.forget_compiled()
			clean()
		end
		local function call_with_callback() return v.v_sum_first_bytes_of_rows(rows, function() return 0 end) end
		destroy_locker(function() end)
		eq(call_with_callback(), 0)
		destroy_locker(function() end)
		destroy_locker(function() error("the destruction failed", 0) end)
		refused("the destruction failed", call_with_callback)
		eq(call_with_callback(), 0)
	end },
	{ "what an object's destruction changes is changed before a call checks it", function()
		local rows = new.v_row_buffer_t(1)
		rows:set_row_bytes(0, bind.memory.Bytes(4096))
		rows:set_row_count(0, 1)
		local was_destroyed = false
		-- Collected without a handle left, so that it's destroyed at the start of a later call.
		local function leave_locker()
			v.v_locker_set_destruction_callback(v.v_locker_create(), function()
				was_destroyed = true
				rows:set_row_count(0, 1000)
			end)
		end
		leave_locker()
		outside.forget_compiled()
		for _ = 1, 4 do collectgarbage() end
		eq(was_destroyed, false)
		refused("it can't be larger than", v.v_sum_first_bytes_of_rows, rows, function() return 0 end)
		eq(was_destroyed, true)
	end },
	{ "what C writes its output with can't be replaced while it does", function()
		local report, output, other_output = new.v_report_t(1), new.v_report_output_t(1), new.v_report_output_t(1)
		report:set_report_number(0, 3)
		eq(v.v_report_write(report, function()
			refused("can only be read", v.v_report_write, report, function() return 0 end, other_output)
			-- This would set the writer to NULL, as it isn't Lua's.
			refused("can only be read", v.v_report_get_number, report)
			return 0
		end, output), 1)
		eq(output:get_output_bytes(0):text(0, 6), "report")
		eq(v.v_report_get_number(report), 3)
	end },
	{ "memory that C puts into a struct is always released, and only copied if it's whole", function()
		local raster, before = new.v_raster_t(1), v.v_alive()
		for _ = 1, 2 do
			eq(v.v_raster_make(raster, false, false), true)
			eq(raster:get_cell_bytes(0):text(0, raster:get_cell_bytes(0):size()), ("g"):rep(12))
			eq(raster:get_raster_width(0), 3)
			eq(v.v_alive(), before)
		end
		local is_made, error_number = v.v_raster_make(raster, true, false)
		eq(is_made, false)
		eq(error_number, 1)
		eq(raster:get_cell_bytes(0), nil)
		refused("size", v.v_raster_make, raster, false, true)
		eq(raster:get_cell_bytes(0), nil)
		eq(v.v_alive(), before)
		eq(v.v_raster_make(raster, false, false), true)
	end },
}

for _, case in ipairs(CASES) do
	local ok, why = xpcall(case[2], outside.traceback)
	if not ok then
		outside.print(case[1] .. ": " .. tostring(why))
		outside.exit(false)
	end
end
CASES = nil
outside.forget_compiled()
clean()
if bind.count() ~= 0 or v.v_alive() ~= 0 then
	outside.print(bind.count() .. " objects left here, and " .. v.v_alive() .. " in C")
	outside.exit(false)
end
outside.print("all cases passed")
