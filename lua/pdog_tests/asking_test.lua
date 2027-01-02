-- Questions whose answers come at once, later or never (ui.item_queries), and that what waits for them keeps its order.
local askings = require("ui.item_queries")
local controls = require("ui.control")
local handed = require("pdog_tests.handed")
local support = ... or error("lua/pdog_tests/run.lua runs this", 0)
--: is(support, handed.Support)

local eq = require("pdog_tests.assert_values_are_identical")

local T = {}

local KEYS = { "a", "b", "c", "d", "e" }

-- All items are here; the answers come only when `come` is called, one at a time.
--: Late = { asking = askings.ItemQueryQueue, asked = askings.ItemQueries, come = Function({}, { Boolean }) }
local function late()
	--: returns(Late)
	local source = support.create_text_list_item_source(KEYS)
	--: is(source, controls.ItemSource)
	local now, held, asking = askings.create_immediate_queries(source), {}, askings.new()
	--: is(held, List(Function({}, {})))
	local asked = asking:create_queries({
		find_key_at_delta = function(from, by, f)
			held[#held + 1] = function()
				local key = now.find_key_at_delta(from, by)
				f(key)
			end
		end,
		list_keys_between = function(a, b, f) held[#held + 1] = function() f(now.list_keys_between(a, b)) end end,
		list_all_keys = function(f) held[#held + 1] = function() f(now.list_all_keys()) end end,
		find_next_by_name_prefix = function(text, from, after, f)
			held[#held + 1] = function()
				local key = now.find_next_by_name_prefix(text, from, after)
				f(key)
			end
		end,
		list_existing_keys = function(keys, f) held[#held + 1] = function() f(now.list_existing_keys(keys)) end end,
	})
	return { asking = asking, asked = asked, come = function()
		local one = table.remove(held, 1)
		if one then one() end
		return one ~= nil
	end }
end

function T.what_was_done_later_waits_for_the_answer()
	--: returns()
	local l, did = late(), {}
	--: is(did, List(String))
	l.asked.find_key_at_delta(nil, 1, function(key) did[#did + 1] = "first " .. (key or "none") end)
	l.asked.run_after_pending_queries(function() did[#did + 1] = "turn" end)
	l.asked.list_all_keys(function(keys) did[#did + 1] = #keys .. " keys" end)
	l.asking:process_queries()
	eq(table.concat(did, ", "), "") eq(l.asking:is_busy(), true)
	l.come()
	eq(table.concat(did, ", "), "first a, turn")
	l.come()
	eq(table.concat(did, ", "), "first a, turn, 5 keys") eq(l.asking:is_busy(), false)
	eq(l.come(), false, "nothing was asked twice")
end

function T.what_an_answer_asks_comes_before_what_waited()
	--: returns()
	local l, did = late(), {}
	--: is(did, List(String))
	l.asked.find_key_at_delta("a", 1, function(key)
		l.asked.find_key_at_delta(key, 1, function(other) did[#did + 1] = other or "none" end)
	end)
	l.asked.run_after_pending_queries(function() did[#did + 1] = "turn" end)
	l.asking:process_queries()
	while l.come() do end
	eq(table.concat(did, ", "), "c, turn")
end

function T.what_comes_after_a_change_waits_for_its_end()
	--: returns()
	local l, did, ends = late(), {}, {}
	--: is(did, List(String))
	--: is(ends, List(Function({}, {})))
	l.asked.run_blocking_change(function(done)
		did[#did + 1] = "sent"
		ends[1] = done
	end)
	eq(table.concat(did, ", "), "sent", "at once, as nothing was waiting")
	l.asked.run_after_pending_queries(function() did[#did + 1] = "turn" end)
	eq(table.concat(did, ", "), "sent") eq(l.asking:is_busy(), true)
	local ended = ends[1] or error("it wasn't asked", 0)
	ended()
	eq(table.concat(did, ", "), "sent, turn") eq(l.asking:is_busy(), false)
	ended()
	eq(table.concat(did, ", "), "sent, turn", "an end counts once")
end

function T.what_is_let_go_does_not_happen_and_nothing_hangs()
	--: returns()
	local l, did = late(), {}
	--: is(did, List(String))
	l.asked.find_key_at_delta(nil, 1, function() did[#did + 1] = "answer" end)
	l.asked.run_after_pending_queries(function() did[#did + 1] = "turn" end)
	l.asking:process_queries()
	l.asking:cancel_all_queries()
	eq(l.asking:is_busy(), false)
	l.asked.run_after_pending_queries(function() did[#did + 1] = "after" end)
	eq(table.concat(did, ", "), "after")
	l.asked.find_key_at_delta("b", 1, function(key) did[#did + 1] = key or "none" end)
	l.asking:process_queries()
	l.come()
	eq(table.concat(did, ", "), "after", "the answer that was let go of comes late, and isn't taken for the next one")
	l.come()
	eq(table.concat(did, ", "), "after, c")
end

return T
