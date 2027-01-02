-- Assigns actions to the slots of a marking menu: first the initial ones, later those that are used most. Assignments change rarely,
-- because users learn the directions.
-- Based on ~/git/interact, packages/actions (adaptiveSlots), which gives the reasons.
local usage_trackers = require("actions.usage_tracker")

local M = {}

-- serialized_initial_slots: The initial assignment that this one started from; nil: saved by a version that didn't store it.
--: ContextSlots = { action_ids_by_slot = Map(Number, String), user_placed_action_ids = Set(String), serialized_initial_slots = Optional(String) }
--: SlotsByContext = Map(String, ContextSlots)
-- is_manual_placement_only(id): Returns whether only place_action can give this action a slot.
-- find_group(id): Returns the action's group. Actions of the same group share one slot, which shows one that is available.
-- slots_by_context: The saved state, initially {}. It's modified in place. on_slots_changed(): Called when it has to be saved.
--: SlotAssignmentOptions = { is_manual_placement_only = Function({ String }, { Boolean }), find_group = Function({ String }, { Optional(String) }), slot_count = Number, usage_tracker = usage_trackers.UsageTracker, slots_by_context = SlotsByContext, on_slots_changed = Function({}, {}) }
--: is_data_type(SlotAssignmentOptions)
-- assign_slots(contexts, available, initial_action_ids): Returns the action ids by slot, from 1. contexts: As in actions.usage_tracker; the
--   slots belong to the first one. The slot of an action that isn't available stays empty, unless another one of its group is. If
--   initial_action_ids differs from the last call, the context starts again from it, unless the user has placed an action there.
-- place_action(context, id, slot): Puts the action into this slot permanently. If it had a slot before, the action that it replaces moves
--   there. Does nothing before the first assign_slots for this context.
--: SlotAssigner = { assign_slots = Function({ List(String), List(String), Map(Number, String) }, { Map(Number, String) }), place_action = Function({ String, String, Number }, {}) }

-- REPLACEMENT_RATIO: An action replaces the least used one if its share of use is more than this many times as large.
-- INITIAL_WEIGHT: The number of uses that the initial actions start with.
local REPLACEMENT_RATIO, INITIAL_WEIGHT = 2, 5

function M.create_slot_assigner(options)
	--: is(options, SlotAssignmentOptions)
	--: returns(SlotAssigner)
	local slot_count, usage_tracker, slots_by_context = options.slot_count, options.usage_tracker, options.slots_by_context
	local function get_context_slots(context, initial_action_ids)
		--: is(context, String)
		--: is(initial_action_ids, Map(Number, String))
		--: returns(ContextSlots)
		local context_slots, parts = slots_by_context[context], {} --: is(parts, List(String))
		for slot = 1, slot_count do parts[slot] = initial_action_ids[slot] or "" end
		local serialized_initial_slots = table.concat(parts, " ")
		if context_slots and context_slots.serialized_initial_slots == serialized_initial_slots then return context_slots end
		if context_slots and next(context_slots.user_placed_action_ids) then
			context_slots.serialized_initial_slots = serialized_initial_slots
			options.on_slots_changed()
			return context_slots
		end
		local new_context_slots = { action_ids_by_slot = {}, user_placed_action_ids = {}, serialized_initial_slots = serialized_initial_slots } --: is(new_context_slots, ContextSlots)
		for slot = 1, slot_count do
			local id = initial_action_ids[slot]
			if id then
				new_context_slots.action_ids_by_slot[slot] = id
				if not context_slots then usage_tracker.record_use({ context }, id, INITIAL_WEIGHT) end
			end
		end
		slots_by_context[context] = new_context_slots
		options.on_slots_changed()
		return new_context_slots
	end
	return {
		assign_slots = function(contexts, available, initial_action_ids)
			local context, assigned_action_ids = contexts[1], {}
			--: is(assigned_action_ids, Map(Number, String))
			if not context then return assigned_action_ids end
			local context_slots, current_action_ids, remaining_action_ids, unassigned_action_ids = get_context_slots(context, initial_action_ids), {}, {}, {}
			--: is(current_action_ids, Set(String)); is(remaining_action_ids, Set(String)); is(unassigned_action_ids, List(String))
			local groups_with_slot = {} --: is(groups_with_slot, Set(String))
			for slot = 1, slot_count do
				local id = context_slots.action_ids_by_slot[slot]
				local group = id and options.find_group(id)
				current_action_ids[id or ""] = true
				if group then groups_with_slot[group] = true end
			end
			for _, id in ipairs(available) do
				remaining_action_ids[id] = true
				local group = options.find_group(id)
				if not current_action_ids[id] and not options.is_manual_placement_only(id) and not (group and groups_with_slot[group]) then
					unassigned_action_ids[#unassigned_action_ids + 1] = id
					if group then groups_with_slot[group] = true end
				end
			end
			local order_by_action_id = {} --: is(order_by_action_id, Map(String, Number))
			for i, id in ipairs(unassigned_action_ids) do order_by_action_id[id] = i end
			table.sort(unassigned_action_ids, function(a, b)
				local score, other_score = usage_tracker.estimate_usage_share(contexts, a), usage_tracker.estimate_usage_share(contexts, b)
				if score ~= other_score then return score > other_score end
				return (order_by_action_id[a] or 0) < (order_by_action_id[b] or 0)
			end)
			local has_changed = false
			for slot = 1, slot_count do
				if not context_slots.action_ids_by_slot[slot] and unassigned_action_ids[1] then context_slots.action_ids_by_slot[slot], has_changed = table.remove(unassigned_action_ids, 1), true end
			end
			for _, candidate_id in ipairs(unassigned_action_ids) do
				local least_used_slot, min_score = nil, math.huge
				--: is(least_used_slot, Optional(Number)); is(min_score, Number)
				for slot = 1, slot_count do
					local id = context_slots.action_ids_by_slot[slot]
					local score = id and not context_slots.user_placed_action_ids[id] and usage_tracker.estimate_usage_share(contexts, id) or math.huge
					if score < min_score then least_used_slot, min_score = slot, score end
				end
				if not least_used_slot or usage_tracker.estimate_usage_share(contexts, candidate_id) <= REPLACEMENT_RATIO * min_score then break end
				context_slots.action_ids_by_slot[least_used_slot], has_changed = candidate_id, true
			end
			if has_changed then options.on_slots_changed() end
			for slot = 1, slot_count do
				local id = context_slots.action_ids_by_slot[slot]
				if id and remaining_action_ids[id] then assigned_action_ids[slot], remaining_action_ids[id] = id, nil end
			end
			for slot = 1, slot_count do
				local id = context_slots.action_ids_by_slot[slot]
				if not id or assigned_action_ids[slot] then continue end
				local group = options.find_group(id)
				if not group then continue end
				for _, other_id in ipairs(available) do
					if remaining_action_ids[other_id] and options.find_group(other_id) == group then
						assigned_action_ids[slot], remaining_action_ids[other_id] = other_id, nil
						break
					end
				end
			end
			return assigned_action_ids
		end,
		place_action = function(context, id, slot)
			local context_slots, previous_slot = slots_by_context[context], nil
			--: is(previous_slot, Optional(Number))
			if not context_slots then return end
			local group = options.find_group(id)
			for other_slot = 1, slot_count do
				local current_id = context_slots.action_ids_by_slot[other_slot]
				if group and current_id and options.find_group(current_id) == group then previous_slot = other_slot end
			end
			for other_slot = 1, slot_count do if context_slots.action_ids_by_slot[other_slot] == id then previous_slot = other_slot end end
			if previous_slot then context_slots.action_ids_by_slot[previous_slot] = context_slots.action_ids_by_slot[slot] end
			context_slots.action_ids_by_slot[slot], context_slots.user_placed_action_ids[id] = id, true
			options.on_slots_changed()
		end,
	}
end

return M
