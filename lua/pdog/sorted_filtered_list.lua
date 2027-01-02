-- Which of the things in a list are shown, and in which order, kept as they change: what changed is filed anew, the others aren't looked at. It draws nothing and knows no kind of thing.
--
--   arranged.new(is_next_or_previous_target) -> Arranged. is_next_or_previous_target(key): whether Next and Previous go to this one, such as an audio file; the answer
--     must not change for a key. nil: they go to none. Those are kept in their order as well, so that finding one doesn't look at the others
--   Contents: what there is, by key. keys(): all of them, in no order. mark(key): another text once anything about it is different; nil: it isn't there
--   Filing: how it's shown. fits(key): whether the filter lets it through. filed_of(key) -> first, value, name: what it's ordered by:
--     those that are first before the others, such as folders before files; then by value, the other way round if is_down, and those without one last either way; then by name; then by key.
--     Numbers come before texts
--   Arranged:
--     show(contents, filing): another order or filter, or the first one: all of it is sorted, O(n log n)
--     came(contents) -> different, new: the same list, as it is now: every key is compared by its mark, and what differs is filed again, O(n + k log n) for k of them.
--       different: the keys that were; new: those of them that weren't there before
--     changed(keys) -> new: the same for a list that says what changed: these are different, new or gone. O(k log n)
--     knows(key): whether it was there when the list was last looked at
--     hold(key, first, value, name): one more that is shown, though it isn't in the contents and whatever the filter says, such as what is dragged over it; nil: none
--     count(), key_at(index), has(key): of what is shown. total(): of what there is
--     find_next_or_previous_target_key(key, step_direction) -> the key of the nearest shown target after this one (step_direction 1) or before it (-1), or nil.
--       For a key that isn't shown: after or before where it was
--     index_of(key) -> its index and true; or, for one that isn't shown, where it was among those that still are, and false
--     stays(key, from_beginning) -> as ui.control's Source has it: after came or changed, for a key that is somewhere else now, the next one after its old place that didn't move; after show, nothing
--       stays in place. from_beginning: nor does it if the key was the first before the change
--   Each call costs O(log n) unless it says otherwise. It keeps a mark, a value and a name for each key, besides what object_store.ordered_keys keeps.
local ordered = require("object_store.ordered_keys")

local M = {}

--: Value = OneOf(String, Number)
local Contents = {} --: is_interface(Contents)
function Contents.keys()
	--: returns(List(String))
end
function Contents.mark(item_key)
	--: is(item_key, String)
	--: returns(Optional(String))
end

--: Filing = {
--:   is_down = Boolean,
--:   filed_of = Function({ String }, { Boolean, Optional(Value), String }),
--:   fits = Function({ String }, { Boolean }),
--: }
--: is_data_type(Filing)
--: NextOrPreviousTargetFinder = { find_next_or_previous_target_key = Function({ String, Number }, { Optional(String) }) }
--: is_data_type(NextOrPreviousTargetFinder)
--: Arranged = {
--:   show = Function({ Contents, Filing }, {}),
--:   came = Function({ Contents }, { List(String), List(String) }),
--:   changed = Function({ List(String) }, { List(String) }),
--:   knows = Function({ String }, { Boolean }),
--:   hold = Function({ Optional(String), Boolean, Optional(Value), String }, {}),
--:   count = Function({}, { Number }),
--:   total = Function({}, { Number }),
--:   key_at = Function({ Number }, { Optional(String) }),
--:   has = Function({ String }, { Boolean }),
--:   find_next_or_previous_target_key = Function({ String, Number }, { Optional(String) }),
--:   index_of = Function({ String }, { Number, Boolean }),
--:   stays = Function({ String, Boolean }, { Optional(String), Boolean }),
--: }
--: extends(Arranged, NextOrPreviousTargetFinder)

local NOTHING = { keys = function() return {} end, mark = function() return nil end } --: is(NOTHING, Contents)

function M.new(is_next_or_previous_target)
	--: is(is_next_or_previous_target, Optional(Function({ String }, { Boolean })))
	--: returns(Arranged)
	local contents, filing = NOTHING, nil --: is(contents, Contents); is(filing, Optional(Filing))
	-- What each key that is shown is ordered by. marks: of everything there is, as it was when it was last filed. total: how many those are.
	local firsts, values, names, marks, total, is_down = {}, {}, {}, {}, 0, false
	--: is(firsts, Set(String)); is(values, Map(String, Value)); is(names, Map(String, String)); is(marks, Map(String, String)); is(total, Number)
	local function before(key, other)
		--: is(key, String); is(other, String)
		local is_first, is_other_first = firsts[key] == true, firsts[other] == true
		if is_first ~= is_other_first then return is_first end
		local one, another = values[key], values[other]
		if one ~= another then
			if one == nil then return false elseif another == nil then return true end
			local is_less = type(one) == "number"
			if type(one) == "number" and type(another) == "number" then is_less = one < another
			elseif type(one) == "string" and type(another) == "string" then is_less = one < another end
			return is_less ~= is_down
		end
		local name, other_name = names[key] or "", names[other] or ""
		if name ~= other_name then return name < other_name end
		return key < other
	end
	--: is(before, ordered.IsKeyBefore)
	local order = ordered.create_ordered_keys(before)
	-- Those of the shown ones that Next and Previous go to.
	local next_or_previous_target_order = ordered.create_ordered_keys(before)
	local held = nil --: is(held, Optional(String))
	-- Since the last came or changed: moved: those that are different. left: of these, the ones that were shown. after: what followed each of them when it was taken out.
	-- After show: spots: where those that aren't shown any more were among the others.
	local moved, left, after, spots, is_new = {}, {}, {}, {}, true
	-- The first key when stays() was last asked: several changes can come before the view asks again.
	local first_before, is_asked = nil, true --: is(first_before, Optional(String))
	--: is(moved, Set(String)); is(left, Set(String)); is(after, Map(String, String)); is(spots, Map(String, Number))

	local function set(key, is_first, value, name)
		--: is(key, String); is(is_first, Boolean); is(value, Optional(Value)); is(name, String)
		--: returns()
		firsts[key], values[key], names[key] = is_first or nil, value, name ~= "" and name or nil
	end
	local function forget(key)
		--: is(key, String)
		--: returns()
		firsts[key], values[key], names[key] = nil, nil, nil
	end
	-- The next one after where it was that hasn't moved.
	local function follower(key)
		--: is(key, String)
		--: returns(Optional(String))
		local next_ = after[key]
		while next_ and moved[next_] do next_ = after[next_] end
		return next_
	end
	-- All are taken out before any is put in again, so that what followed each one is something that stays.
	local function file(keys)
		--: is(keys, List(String))
		--: returns(List(String))
		local now = filing
		moved, left, after, spots, is_new = {}, {}, {}, {}, false
		if is_asked then first_before, is_asked = order.key_at(1), false end
		local new = {} --: is(new, List(String))
		if not now then return new end
		for _, key in ipairs(keys) do
			if key == held or moved[key] then continue end
			moved[key] = true
			local at = order.index_of(key)
			if not at then continue end
			left[key], after[key] = true, order.key_at(at + 1)
			order.remove_key(key)
			next_or_previous_target_order.remove_key(key)
			forget(key)
		end
		for key in pairs(moved) do
			local mark = contents.mark(key)
			if mark and not marks[key] then total, new[#new + 1] = total + 1, key elseif not mark and marks[key] then total = total - 1 end
			marks[key] = mark
			if mark and now.fits(key) then
				set(key, now.filed_of(key))
				order.insert_key(key)
				if is_next_or_previous_target and is_next_or_previous_target(key) then next_or_previous_target_order.insert_key(key) end
			end
		end
		return new
	end

	local function index_of(key)
		--: is(key, String)
		--: returns(Number, Boolean)
		local at = order.index_of(key)
		if at then return at, true end
		if left[key] then
			local next_ = follower(key)
			return next_ and order.index_of(next_) or order.count() + 1, false
		end
		return math.min(spots[key] or 1, order.count() + 1), false
	end

	local own = { show = function(new, how)
		local old = {} --: is(old, List(String))
		for i = 1, order.count() do old[i] = order.key_at(i) or "" end
		local now_held, held_first, held_value, held_name = held, false, nil, "" --: is(held_value, Optional(Value))
		if now_held then held_first, held_value, held_name = firsts[now_held] == true, values[now_held], names[now_held] or "" end
		contents, filing, is_down = new, how, how.is_down
		firsts, values, names, marks, total = {}, {}, {}, {}, 0
		local keys = {} --: is(keys, List(String))
		for _, key in ipairs(new.keys()) do
			local mark = new.mark(key)
			if not mark or marks[key] or key == now_held then continue end
			marks[key], total = mark, total + 1
			if how.fits(key) then
				set(key, how.filed_of(key))
				keys[#keys + 1] = key
			end
		end
		if now_held then
			set(now_held, held_first, held_value, held_name)
			keys[#keys + 1] = now_held
		end
		order.replace_keys(keys)
		if is_next_or_previous_target then
			local next_or_previous_target_keys = {} --: is(next_or_previous_target_keys, List(String))
			for _, key in ipairs(keys) do
				if is_next_or_previous_target(key) then next_or_previous_target_keys[#next_or_previous_target_keys + 1] = key end
			end
			next_or_previous_target_order.replace_keys(next_or_previous_target_keys)
		end
		moved, left, after, spots, is_new = {}, {}, {}, {}, true
		local next_ = order.count() + 1
		for i = #old, 1, -1 do
			local key = old[i] or ""
			local now = order.index_of(key)
			if now then next_ = now else spots[key] = next_ end
		end
	end, came = function(new)
		local before_keys, keys, seen = contents.keys(), {}, {} --: is(keys, List(String)); is(seen, Set(String))
		contents = new
		for _, key in ipairs(new.keys()) do
			seen[key] = true
			if marks[key] ~= new.mark(key) then keys[#keys + 1] = key end
		end
		for _, key in ipairs(before_keys) do if not seen[key] and marks[key] then keys[#keys + 1] = key end end
		return keys, file(keys)
	end, changed = file, knows = function(key) return marks[key] ~= nil end, hold = function(key, is_first, value, name)
		local old = held
		if old then
			order.remove_key(old)
			next_or_previous_target_order.remove_key(old)
			forget(old)
		end
		held = key
		if not key then return end
		set(key, is_first, value, name)
		order.insert_key(key)
		if is_next_or_previous_target and is_next_or_previous_target(key) then next_or_previous_target_order.insert_key(key) end
	end, count = function() return order.count() end, total = function() return total end, key_at = function(index) return order.key_at(index) end, has = function(key) return order.has_key(key) end,
		find_next_or_previous_target_key = function(key, step_direction)
			local is_shown = order.has_key(key)
			-- The shown key that is where this one is, or was.
			local shown_key_at_same_place = is_shown and key or order.key_at((index_of(key)))
			local index = shown_key_at_same_place and next_or_previous_target_order.insertion_index_of(shown_key_at_same_place) or next_or_previous_target_order.count() + 1
			if step_direction < 0 then return next_or_previous_target_order.key_at(index - 1) end
			return next_or_previous_target_order.key_at(is_shown and next_or_previous_target_order.has_key(key) and index + 1 or index)
		end,
		index_of = index_of, stays = function(key, from_beginning)
			if is_new then return nil, true end
			local was_first = key == first_before
			is_asked = true
			if from_beginning and was_first and not is_new then return nil, true end
			if not left[key] or not marks[key] then return nil, false end
			return follower(key), false
		end } --: is(own, Arranged)
	return own
end

return M
