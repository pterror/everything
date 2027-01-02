-- Gives shapes order keys (boards.tldraw.order_keys) so that they have a wanted order, and as many as possible keep the key they have.
local order_keys = require("boards.tldraw.order_keys")

local M = {}

-- current_order_key: nil: it has none yet.
--: OrderedShape = { ordered_shape_id = String, current_order_key = Optional(String) }

-- Returns which of these shapes can keep their keys: those at a longest possible series of positions with ascending keys.
local function find_shapes_that_keep_their_keys(shapes)
	--: is(shapes, List(OrderedShape))
	--: returns(Set(Number))
	-- last_positions[n]: the position with the smallest key at which an ascending series of n keys ends.
	local last_positions, positions_before, keeps_key = {}, {}, {} --: is(last_positions, List(Number)); is(positions_before, Map(Number, Number)); is(keeps_key, Set(Number))
	local function get_last_key(length)
		--: is(length, Number)
		--: returns(String)
		local shape = shapes[last_positions[length] or 0]
		return shape and shape.current_order_key or ""
	end
	for position, shape in ipairs(shapes) do
		local order_key = shape.current_order_key
		if not order_key or not order_keys.is_order_key(order_key) then continue end
		local low, high = 0, #last_positions
		while low < high do
			local length = math.ceil((low + high) / 2)
			if get_last_key(length) < order_key then low = length else high = length - 1 end
		end
		positions_before[position], last_positions[low + 1] = last_positions[low], position
	end
	local position = last_positions[#last_positions]
	while position do
		keeps_key[position], position = true, positions_before[position]
	end
	return keeps_key
end

-- shapes: from back to front. Returns the new key of each shape that can't keep its own, by its id.
function M.create_missing_order_keys(shapes)
	--: is(shapes, List(OrderedShape))
	--: returns(Map(String, String))
	local new_keys, is_in_order = {}, true --: is(new_keys, Map(String, String))
	for i, shape in ipairs(shapes) do
		local shape_before = shapes[i - 1]
		local key, key_before = shape.current_order_key, shape_before and shape_before.current_order_key or ""
		-- tldraw sorts shapes with the same key by their ids.
		if not key or key < key_before or key == key_before and shape_before and shape.ordered_shape_id < shape_before.ordered_shape_id then is_in_order = false end
	end
	if is_in_order then return new_keys end
	local keeps_key, low_key, pending_shapes = find_shapes_that_keep_their_keys(shapes), nil, {} --: is(low_key, Optional(String)); is(pending_shapes, List(OrderedShape))
	local function give_keys_to_pending_shapes(high_key)
		--: is(high_key, Optional(String))
		--: returns()
		local keys = order_keys.create_order_keys_between(low_key, high_key, #pending_shapes) or {}
		for i, shape in ipairs(pending_shapes) do new_keys[shape.ordered_shape_id] = keys[i] end
		pending_shapes = {}
	end
	for position, shape in ipairs(shapes) do
		if keeps_key[position] then
			give_keys_to_pending_shapes(shape.current_order_key)
			low_key = shape.current_order_key
		else pending_shapes[#pending_shapes + 1] = shape end
	end
	give_keys_to_pending_shapes(nil)
	return new_keys
end

return M
