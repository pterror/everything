-- pdog.sorted_filtered_list: which is the next or previous target of Next and Previous, against looking at every shown key.
local arranged = require("pdog.sorted_filtered_list")
local support = ... or error("lua/pdog_tests/run.lua runs this", 0)
local eq = support.eq

local T = {}

function T.the_next_and_previous_target_stay_right_while_the_list_changes()
	local function is_target(key)
		--: is(key, String)
		--: returns(Boolean)
		return key:find("song", 1, true) ~= nil
	end
	local arranged_list = arranged.new(is_target)
	local marks, hidden_text = {}, nil --: is(marks, Map(String, String)); is(hidden_text, Optional(String))
	local contents = { keys = function()
		local keys = {} --: is(keys, List(String))
		for key in pairs(marks) do keys[#keys + 1] = key end
		return keys
	end, mark = function(key) return marks[key] end }
	local is_down = false
	local function filing()
		return { is_down = is_down, fits = function(key)
			local text = hidden_text
			return not text or not key:find(text, 1, true)
		end, filed_of = function(key) return false, key, key end }
	end
	-- Every key that is or was there is asked about, so also those that are filtered out or gone.
	local every_key_ever_added = {} --: is(every_key_ever_added, List(String))
	local function compare_with_every_shown_key(what)
		--: is(what, String)
		--: returns()
		for _, key in ipairs(every_key_ever_added) do
			local index, is_shown = arranged_list.index_of(key)
			local next_key, previous_key = nil, nil --: is(next_key, Optional(String)); is(previous_key, Optional(String))
			for i = is_shown and index + 1 or index, arranged_list.count() do
				local one = arranged_list.key_at(i)
				if one and is_target(one) then
					next_key = one
					break
				end
			end
			for i = index - 1, 1, -1 do
				local one = arranged_list.key_at(i)
				if one and is_target(one) then
					previous_key = one
					break
				end
			end
			eq(arranged_list.find_next_or_previous_target_key(key, 1), next_key, what .. ": after " .. key)
			eq(arranged_list.find_next_or_previous_target_key(key, -1), previous_key, what .. ": before " .. key)
		end
	end
	for i = 1, 40 do
		local key = ("%02d %s"):format(i, i % 7 == 0 and "song" or "note")
		marks[key], every_key_ever_added[#every_key_ever_added + 1] = "1", key
	end
	arranged_list.show(contents, filing())
	compare_with_every_shown_key("shown")
	marks["00 song"], every_key_ever_added[#every_key_ever_added + 1] = "1", "00 song"
	marks["07 song"], marks["08 note"] = nil, "2"
	arranged_list.changed({ "00 song", "07 song", "08 note" })
	compare_with_every_shown_key("changed")
	arranged_list.hold("20 song 2", false, "20 song 2", "20 song 2")
	every_key_ever_added[#every_key_ever_added + 1] = "20 song 2"
	compare_with_every_shown_key("held")
	arranged_list.hold(nil, false, nil, "")
	compare_with_every_shown_key("let go")
	is_down = true
	arranged_list.show(contents, filing())
	compare_with_every_shown_key("the other way round")
	hidden_text = "song"
	arranged_list.show(contents, filing())
	compare_with_every_shown_key("targets filtered out")
	hidden_text = "1"
	arranged_list.show(contents, filing())
	compare_with_every_shown_key("some filtered out")
	eq(arranged.new().find_next_or_previous_target_key("01 note", 1), nil, "a list without targets")
end

return T
