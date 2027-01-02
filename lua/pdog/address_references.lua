-- Keepers that hold things by their keys (pdog.persistent_references) and are asked by where the things are: each of these takes a keeper that knows nothing of places, and gives the
-- same keeper to those who ask with an address or a path. So what is kept stays with a thing that another program moved, and nobody tells the keeper of a move. docs/kept.md
--
--   kept_places.written(raw, keeping, at_of, path_of) -> an pdog.edited_texts Written_ that is asked by path, or by address for what has no path (pdog.program's key_of)
--   kept_places.visits(raw, keeping) -> an pdog.navigation_history Visits, asked and answering by address
--   kept_places.in_store(raw, keeping, hold) -> a search.stored_editable_properties InStore, asked and answering by address. What `raw` has under an address that a source of
--     `keeping` takes is put under its key the first time everything is listed. hold(keys): these have properties, once they're known
local keepings = require("pdog.persistent_references")
local settable = require("search.editable_properties")
local settable_in_store = require("search.stored_editable_properties")
local visits = require("pdog.navigation_history")
local written = require("pdog.edited_texts")

local M = {}

function M.wrap_edited_texts(raw, keeping, at_of, path_of)
	--: is(raw, written.Written_); is(keeping, keepings.Keeping); is(at_of, Function({ String }, { String })); is(path_of, Function({ String }, { Optional(String) }))
	--: returns(written.Written_)
	local function key(place)
		--: is(place, String)
		--: returns(String)
		return place:sub(1, 1) == "/" and keeping.key(at_of(place)) or place
	end
	local function place(kept)
		--: is(kept, String)
		--: returns(String)
		local at = keeping.at(kept)
		return path_of(at) or at
	end
	-- What an earlier version kept by path.
	raw.moved(function(kept)
		local now = key(kept)
		return now ~= kept and now or nil
	end)
	-- Unsaved texts stay however long ago they were written.
	keeping.hold(raw.unsaved())
	local own = { stands = function(at, how, is_unsaved) raw.stands(key(at), how, is_unsaved) end, took = function(at) raw.took(key(at)) end, left = function(at, how, is_unsaved, is_wanted) raw.left(key(at), how, is_unsaved, is_wanted) end,
		forget = function(is_gone) raw.forget(function(kept) return is_gone(place(kept)) end) end, unsaved = function()
			local out = {} --: is(out, List(String))
			for i, kept in ipairs(raw.unsaved()) do out[i] = place(kept) end
			return out
		end, is_unsaved = function(at) return raw.is_unsaved(key(at)) end, texts = function(at) return raw.texts(key(at)) end, heard = function(at, name, how, edit, field) raw.heard(key(at), name, how, edit, field) end,
		adopt = function(at, name, saved) raw.adopt(key(at), name, saved) end, before = function(at) return raw.before(key(at)) end, count_kept_view_states = function(at) return raw.count_kept_view_states(key(at)) end, closed = function(at, how, is_unsaved, is_wanted) raw.closed(key(at), how, is_unsaved, is_wanted) end,
		settle = raw.settle, rewrite_texts_typed_since_start = raw.rewrite_texts_typed_since_start, moved = function(after)
			raw.moved(function(kept)
				local now = after(place(kept))
				return now and key(now) or nil
			end)
		end, out = raw.out } --: is(own, written.Written_)
	return own
end

function M.visits(raw, keeping)
	--: is(raw, visits.Visits); is(keeping, keepings.Keeping)
	--: returns(visits.Visits)
	local function kept(entry)
		--: is(entry, visits.Entry)
		--: returns(visits.Entry)
		local out = { address = keeping.key(entry.address), name = entry.name, view = entry.view, kept = entry.kept, steps = entry.steps, w = entry.w, h = entry.h, place = entry.place } --: is(out, visits.Entry)
		return out
	end
	local own = { left = function(entry) raw.left(kept(entry)) end, next = function(is_forth)
		local entry = raw.next(is_forth)
		if not entry then return nil end
		keeping.look(entry.address)
		local out = { address = keeping.at(entry.address), name = entry.name, view = entry.view, kept = entry.kept, steps = entry.steps, w = entry.w, h = entry.h, place = entry.place } --: is(out, visits.Entry)
		return out
	end, went = function(is_forth, entry) raw.went(is_forth, kept(entry)) end, drop = raw.drop, update_moved_addresses = function(after)
		raw.update_moved_addresses(function(key)
			local now, name = after(keeping.at(key))
			if now then return keeping.key(now), name end
			return nil, nil
		end)
	end, out = raw.out } --: is(own, visits.Visits)
	return own
end

function M.in_store(raw, keeping, hold)
	--: is(raw, settable_in_store.EditablePropertyStore); is(keeping, keepings.Keeping); is(hold, Function({ List(String) }, {}))
	--: returns(settable_in_store.EditablePropertyStore)
	-- For reading: nothing is kept anew by being asked about.
	local function known(at)
		--: is(at, String)
		--: returns(String)
		return keeping.key_at(at) or at
	end
	local own = { get_editable_properties = function(at)
		local out = { list_properties = function(told) return raw.get_editable_properties(known(at)).list_properties(told) end, set_property = function(property, told) return raw.get_editable_properties(keeping.key(at)).set_property(property, told) end,
			add_another_property = function(property, told) return raw.get_editable_properties(keeping.key(at)).add_another_property(property, told) end, remove_property = function(property, told) return raw.get_editable_properties(known(at)).remove_property(property, told) end } --: is(out, settable.EditableProperties)
		return out
	end, list_items_with_properties = function(told)
		raw.list_items_with_properties(function(all)
			local moves, keys = {}, {} --: is(moves, List(settable_in_store.PropertyMove)); is(keys, List(String))
			for _, one in ipairs(all) do
				local key = keepings.is_key(one.key) and one.key or keeping.key(one.key)
				if key ~= one.key then moves[#moves + 1] = { source_key = one.key, destination_key = key } end
				if keepings.is_key(key) then keys[#keys + 1] = key end
			end
			hold(keys)
			local function tell()
				--: returns()
				local out = {} --: is(out, List(settable_in_store.ItemProperties))
				for i, one in ipairs(all) do out[i] = { key = keeping.at(keepings.is_key(one.key) and one.key or keeping.key(one.key)), properties = one.properties } end
				told(out)
			end
			if #moves == 0 then return tell() end
			raw.move_properties(moves, "Keep properties by what a thing is, not where it is", function() tell() end)
		end)
	end, get_properties = function(at) return raw.get_properties(known(at)) end, replace_all_properties = function(all, says, with, told)
		local out = {} --: is(out, List(settable_in_store.ItemProperties))
		for i, one in ipairs(all) do out[i] = { key = #one.properties > 0 and keeping.key(one.key) or known(one.key), properties = one.properties } end
		return raw.replace_all_properties(out, says, with, told)
	end, move_properties = function(moves, says, told)
		local out = {} --: is(out, List(settable_in_store.PropertyMove))
		for i, one in ipairs(moves) do out[i] = { source_key = known(one.source_key), destination_key = keeping.key(one.destination_key) } end
		return raw.move_properties(out, says, told)
	end, subscribe_to_changed_items = function(hear)
		local stop = raw.subscribe_to_changed_items(function(keys)
			local out = {} --: is(out, List(String))
			for i, key in ipairs(keys) do out[i] = keeping.at(key) end
			hear(out)
		end)
		-- A thing that is elsewhere has its properties there now, and where it was has none.
		local stop_moves = keeping.follow(function(moves)
			local out = {} --: is(out, List(String))
			for _, one in ipairs(moves) do
				out[#out + 1] = one.from
				out[#out + 1] = one.to
			end
			hear(out)
		end)
		return function()
			stop()
			stop_moves()
		end
	end, record_recent_property = raw.record_recent_property, list_recent_properties = raw.list_recent_properties } --: is(own, settable_in_store.EditablePropertyStore)
	return own
end

return M
