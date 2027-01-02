-- Which sources of the search window are asked for a typed text, and how well actions fit it (pdog.palette_sources), with the actions and the scope words that the app ships with.
local default_configuration = require("pdog.default_configuration")
local search_sources = require("pdog.palette_sources")
local text_operations = require("unicode.text_operations")
local support = ...
local eq = support.eq
local T = {}

local function create_shipped_sources()
	local sources = {}
	for source_id, shipped_source in pairs(default_configuration.sources) do
		sources[#sources + 1] = { id = source_id, label = shipped_source.label, scope = shipped_source.scope, activation_condition = "always", open = function() end }
	end
	return sources
end

local function find_query(queries, source_id)
	for _, query in ipairs(queries) do if query.queried_source.id == source_id then return query end end
	return nil
end

-- A name of an action can begin with a scope word of another source, such as "Task manager", "Sound connections" or "Audio apps and devices".
function T.each_action_is_found_by_its_label_and_its_alternative_names()
	local sources = create_shipped_sources()
	for action_id, action in pairs(default_configuration.people) do
		for _, name in ipairs({ action.label, unpack(action.alternative_action_names or {}) }) do
			local actions_query = find_query(search_sources.assign_search_texts(sources, name), "actions")
			-- "Action" is the source's own scope word.
			if not name:lower():find("^actions? ") then eq(actions_query and actions_query.text_for_queried_source, name) end
			local folded_words = {}
			for word in text_operations.lowercase_ascii(name):gmatch("%S+") do folded_words[#folded_words + 1] = word end
			eq(search_sources.find_best_name_fit({ action.label, unpack(action.alternative_action_names or {}) }, folded_words), 1)
			for _, word in ipairs(folded_words) do assert((" " .. action.label .. " " .. (action.words or "")):lower():find(" " .. word, 1, true), action_id .. " isn't matched by " .. word) end
		end
	end
end

function T.a_scope_word_at_the_start_leaves_the_whole_text_to_the_other_sources()
	local sources = create_shipped_sources()
	local queries, has_explicit_scope = search_sources.assign_search_texts(sources, "task manager")
	eq(has_explicit_scope, false)
	eq(#queries, #sources)
	eq(find_query(queries, "tasks").text_for_queried_source, "manager")
	eq(find_query(queries, "files").text_for_queried_source, "task manager")
	-- Without a space after it, it's the beginning of a word.
	eq(find_query(search_sources.assign_search_texts(sources, "task"), "tasks").text_for_queried_source, "task")
end

function T.an_explicit_scope_asks_only_its_sources()
	local sources = create_shipped_sources()
	local queries, has_explicit_scope = search_sources.assign_search_texts(sources, "call In:task manager")
	eq(has_explicit_scope, true)
	eq(#queries, 1)
	eq(queries[1].queried_source.id .. ": " .. queries[1].text_for_queried_source, "tasks: call manager")
	eq(#search_sources.assign_search_texts(sources, "in:nowhere manager"), 0)
end

return T
