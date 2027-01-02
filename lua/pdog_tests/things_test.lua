-- What changed (object_store.change_tracking), keys in order (object_store.text_sorted_keys), and plain data as text (object_store.lua_table_text).
local changes = require("object_store.change_tracking")
local plain = require("object_store.lua_table_text")
local sorted = require("object_store.text_sorted_keys")

local T = {}

local eq = require("pdog_tests.assert_values_are_identical")

function T.a_reader_is_told_once_of_what_it_read()
	--: returns()
	local noted, told = changes.create_change_log(), 0
	local reader = changes.create_change_reader(function() told = told + 1 end)
	local function read()
		--: returns(Boolean)
		noted:record_read("a")
		return true
	end
	changes.track_reads(reader, read)
	noted:record_change("b") eq(told, 0, "another key")
	noted:record_change("a") noted:record_change("a") eq(told, 1, "once")
	noted:record_change("a") eq(told, 1, "until it has read again")
	changes.track_reads(reader, read)
	changes.stop_tracking_reads(reader)
	noted:record_change("a") eq(told, 1, "forgotten")
	eq(next(noted.readers), nil, "nothing is left of it")
end

function T.what_was_written_since()
	--: returns()
	local noted = changes.create_change_log()
	noted:record_change("a")
	local version = noted.version
	noted:record_change("b") noted:record_change("c")
	eq(table.concat(noted:list_changed_keys_since(version) or {}, " "), "b c")
	for _ = 1, 5000 do noted:record_change("d") end
	eq(noted:list_changed_keys_since(version), nil, "too long ago")
end

-- Numbers that look random and are the same each time.
local function numbers(seed)
	--: is(seed, Number)
	--: returns(Function({ Number }, { Number }))
	return function(count)
		--: is(count, Number)
		seed = (seed * 16807) % 2147483647
		return seed % count + 1
	end
end

function T.sorted_is_the_same_as_sorting_all_of_it()
	--: returns()
	local words, noted, random = {}, changes.create_change_log(), numbers(5)
	--: is(words, Map(String, String))
	for i = 1, 300 do words["k" .. i] = "word " .. random(80) end
	local function keys()
		--: returns(List(String))
		local all = {}
		--: is(all, List(String))
		for key in pairs(words) do all[#all + 1] = key end
		return all
	end
	local index, wanted = sorted.create_sorted_keys(noted, keys, function(key) return words[key] end), ""
	for step = 1, 200 do
		-- One, a few, or more than are moved one by one.
		for _ = 1, ({ 1, 5, 60 })[random(3)] or 1 do
			local key = "k" .. random(320)
			words[key] = random(4) > 1 and "Word " .. random(80) or nil
			noted:record_change(key)
		end
		if random(3) == 1 then
			wanted = ({ "", "word 1", "word 12", "7" })[random(4)] or ""
		end
		local all = keys()
		table.sort(all, function(a, b)
			--: is(a, String)
			--: is(b, String)
			return (words[a] or ""):lower() .. "\0" .. a < (words[b] or ""):lower() .. "\0" .. b
		end)
		local n = 0
		for _, key in ipairs(all) do
			if (words[key] or ""):lower():find(wanted, 1, true) then
				n = n + 1
				eq(index:key_at(wanted, n), key, "step " .. step .. ", place " .. n)
				eq(index:index_of(wanted, key), n, "index")
			end
		end
		eq(index:count(wanted), n, "count")
	end
end

function T.what_is_gone_has_the_place_where_it_was()
	--: returns()
	local words, noted = { a = "a", b = "b", c = "c", d = "d" }, changes.create_change_log()
	--: is(words, Map(String, String))
	local wanted = ""
	local index = sorted.create_sorted_keys(noted, function() return { "a", "b", "c", "d" } end, function(key) return words[key] end)
	local function place(key)
		--: is(key, String)
		--: returns(String)
		local at, there = index:index_of(wanted, key)
		return at .. (there and "" or " gone")
	end
	words.b = nil
	noted:record_change("b")
	eq(place("b"), "2 gone") eq(index:key_at(wanted, 2), "c")
	words.d = nil
	noted:record_change("d")
	eq(place("d"), "3 gone") eq(index:count(wanted), 2)
	words.b = "b"
	noted:record_change("b")
	eq(place("b"), "2") eq(place("d"), "4 gone")
	-- What a search leaves out after it was changed was where it was, not where it would be now.
	words.a, words.b, words.c = "x a", "x b", "x c"
	noted:record_change("a") noted:record_change("b") noted:record_change("c")
	wanted = "x"
	eq(index:count(wanted), 3)
	words.b = "z"
	noted:record_change("b")
	eq(place("b"), "2 gone") eq(index:count(wanted), 2)
	wanted = "" eq(place("b"), "3")
end

function T.plain_data_as_text_and_back()
	--: returns()
	local value = { text = "a \"quote\", \\ and\nline\r\0001 “ü”", list = { 1, 2.5, -1e300, 0.1 }, ["end"] = true, empty = {},
		inner = { ["not a word"] = false, [7] = "seven" } }
	--: is(value, plain.SerializableValue)
	local text = plain.serialize_value(value)
	local back = plain.parse_value(text)
	assert(back ~= nil)
	eq(plain.serialize_value(back), text)
	assert(type(back) == "table")
	eq(back.text, "a \"quote\", \\ and\nline\r\0001 “ü”")
end

function T.what_isnt_plain_data_is_refused()
	--: returns()
	for _, text in ipairs({ "", "{", "{ 1, 2", '"no end', "os.exit()", "{ a = 1 }", "1 2", "{ [1 = 2 }", '{ ["a"] = }' }) do
		local value, why = plain.parse_value(text)
		eq(value, nil, text)
		assert(why)
	end
end

return T
