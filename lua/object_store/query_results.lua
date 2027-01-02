-- The lists of objects that store queries return, as sources for views (ui.control). A list holds 4 bytes per object, so any position can
-- be read directly.
--
-- Building a list of very many objects takes longer than a window may be blocked, so it's done in steps: the first ones when the list is
-- first read, the others in process_pending_work.
--
-- - While a list is built for the first time, it shows the objects found so far, in order. Objects that change meanwhile are left out until
--   it's complete.
-- - Up to WORK_LIMITS.max_updated_objects changed objects are moved to their new positions at once. After larger changes, or for another
--   sort field, the list stays as it was until the new one is complete, and can contain objects that no longer match.
-- - Until the store database has sorted the objects by the requested field, they are ordered by title.
local controls = require("ui.control")
local store_database = require("object_store.store_database")
local memories = require("bind.memory")
local property = require("search.property")
local sqlite_database = require("object_store.sqlite_database")

local M = {}

-- Keys are object ids. For an object that the query's is_object_accessible rejects, index_of and name return the same as for an unknown id,
-- because its position or name would reveal its sort key.
-- is_complete(): Returns whether the list is complete and in the requested order. Readers are notified when it is, and when it grows.
-- ids(): Returns the ids of all objects that count() counts, in order. Much faster than calling key_at for each.
--: QueryResult = { count_items = Function({}, { Number }), find_key_at = Function({ Number }, { Optional(String) }), find_index_of = Function({ String }, { Optional(Number), Boolean }), get_name = Function({ String }, { String }), get_font_family = Optional(Function({ String }, { Optional(String) })), is_complete = Function({}, { Boolean }), ids = Function({}, { List(String) }), is_partially_loaded = Optional(Boolean), find_scroll_anchor = Optional(Function({ String }, { Optional(String), Boolean })) }
--: extends(QueryResult, controls.ItemSource); is_data_type(QueryResult)
-- Called with the most parts to read. Returns whether the object matches, or nil if more parts have to be read to know.
--: MatchStepFunction = Function({ Number }, { Optional(Boolean) })
--: LinkCondition = { field = String, id = String }
-- A case-folded condition that the property index has candidates for. position_in_query: Its position among all conditions of the query.
--: IndexedCondition = { condition = property.Condition, position_in_query = Number }
-- object_type_names: nil for all types. sort_field: nil for the title. No object has to use these names yet.
-- links: The object has to have all of them.
-- includes_parts: The parts of an object, and their parts, count as its own. Each link and condition can be met by another one.
-- has_unindexed_conditions: Whether there are conditions that aren't in indexed_conditions.
-- root_object_id: Only this object and its parts are searched. Nothing else is read, because even the time that takes would reveal
--   something about the rest of the store.
-- create_match_step_function(object_number, at_change, former_parts, met_requirement): Checks an object as it was after at_change, or as it
--   is now if that's nil. former_parts has parts that objects had then and may not have now, by the number of the object.
--   met_requirement is known to be met by the object or one of its parts.
-- object_meets_requirement(object_number, requirement_number, at_change): Checks the object without its parts. The requirements are the
--   links, followed by all conditions.
-- is_object_accessible(object_number): Whether anything may be revealed about the object, whether it matches or not.
--: ObjectQuery = { object_type_names = Optional(List(String)), sort_field = Optional(String), links = List(LinkCondition), includes_parts = Boolean, indexed_conditions = List(IndexedCondition), has_unindexed_conditions = Boolean, root_object_id = Optional(String),
--:     create_match_step_function = Function({ Number, Optional(Number), Optional(Map(Number, List(Number))), Optional(Number) }, { MatchStepFunction }), object_meets_requirement = Function({ Number, Number, Optional(Number) }, { Boolean }), is_object_accessible = Function({ Number }, { Boolean }) }
--: is_data_type(ObjectQuery)
--: local Sorted = store_database.SortedPosition
--: ObjectNumberList = { object_numbers = memories.UInt32s, count = Number }
-- step(): Does one piece of work. Returns whether the list is complete.
-- built_list: The objects found so far.
--: ListBuildJob = { step = Function({}, { Boolean }), built_list = ObjectNumberList, sort_field_number = Number, change_log_version = Number }
-- peek(): Returns the current object, or nil at the end. advance(): Moves to the next one.
--: SortedObjectStream = { peek = Function({}, { Optional(Sorted) }), advance = Function({}, {}) }

-- max_updated_objects: The most changed objects that are moved to their new positions at once. After more, the list is rebuilt.
-- rows_per_step, scanned_objects_per_step, checked_objects_per_step: How many table rows are read, objects of a list are scanned, or
--   objects are read one by one in a step. A step takes far less than a millisecond, or a few milliseconds if it reads objects one by one.
-- max_checked_parts: The most parts that are read to update changed objects at once. If there are more, the list is rebuilt.
-- initial_step_count: How many steps run when a list is first read, for at most MAX_INITIAL_WORK_MS. More follow until MIN_INITIAL_WORK_MS.
-- Tests set smaller values.
M.WORK_LIMITS = { max_updated_objects = 64, rows_per_step = 2000, scanned_objects_per_step = 50000, checked_objects_per_step = 50, max_checked_parts = 500, initial_step_count = 6 }
local WORK_LIMITS = M.WORK_LIMITS
local MIN_INITIAL_WORK_MS, MAX_INITIAL_WORK_MS = 4, 12
-- Minimum interval (ms) between notifications that an incomplete list has grown.
local PROGRESS_INTERVAL_MS = 50
-- How many lists of all objects of a type are kept. Queries with many matches are answered by filtering them.
local MAX_CACHED_BASE_LISTS = 6
-- Up to MIN_CANDIDATE_LIMIT candidates, or MAX_CANDIDATE_FRACTION of all objects if that's more, are checked one by one and sorted. With
-- more, filtering the list of all objects is faster, because it's already sorted.
local MIN_CANDIDATE_LIMIT, MAX_CANDIDATE_FRACTION = 500, 1 / 200
-- How many candidates are read from each source in the first round. Doubles with each round.
local INITIAL_LOOKUP_COUNT = 64

local ObjectList = {}
ObjectList.__index = ObjectList
--: NamedObjectList = { cache_key = String, object_list = ObjectList }
local ObjectLists = {}
ObjectLists.__index = ObjectLists
--: ObjectListSnapshot = { object_list = ObjectList, previous_objects = ObjectNumberList, previous_sort_field_number = Number, previous_job = Optional(ListBuildJob), previous_version = Number, was_partial = Boolean }

-- now_ms: A clock of which only differences are used.
-- schedule_processing: Called when process_pending_work has something to do.
-- notify_pending_work: Called when the store database has objects to sort in its own process_pending_work.
function M.create_object_lists(database, memory, now_ms, schedule_processing, notify_pending_work)
	--: is(database, store_database.StoreDatabase)
	--: is(memory, memories.Memory)
	--: is(now_ms, Function({}, { Number }))
	--: is(schedule_processing, Function({}, {}))
	--: is(notify_pending_work, Function({}, {}))
	--: returns(ObjectLists)
	local all, bases, looked = weak_map(), {}, {}
	--: is(looked, List(ObjectListSnapshot))
	--: is(all, Map(ObjectList, Number))
	--: is(bases, List(NamedObjectList))
	-- last_query_by_list: The value of query_count when each list was last read. cached_base_lists: The most recently used one comes first.
	-- snapshots_before_change: The lists that were read during the current change, as they were before.
	return setmetatable({ store_database = database, memory = memory, now_ms = now_ms, schedule_processing = schedule_processing, notify_pending_work = notify_pending_work, last_query_by_list = all, cached_base_lists = bases, query_count = 0, created_list_count = 0, snapshots_before_change = looked }, ObjectLists)
end

-- Lists of object numbers -------------------------------------------------------------------------------------------------

local function create_number_list(memory)
	--: is(memory, memories.Memory)
	--: returns(ObjectNumberList)
	local number_list = { object_numbers = memory.UInt32s(64), count = 0 }
	--: is(number_list, ObjectNumberList)
	return number_list
end

local function reserve_capacity(memory, list, count)
	--: is(memory, memories.Memory)
	--: is(list, ObjectNumberList)
	--: is(count, Number)
	--: returns()
	if count <= list.object_numbers:size() then return end
	local larger = memory.UInt32s(count * 2)
	larger:copy(0, list.object_numbers, 0, list.count)
	list.object_numbers = larger
end

local function append_number(memory, list, object_number)
	--: is(memory, memories.Memory)
	--: is(list, ObjectNumberList)
	--: is(object_number, Number)
	--: returns()
	if list.count == list.object_numbers:size() then reserve_capacity(memory, list, list.count + 1) end
	list.object_numbers:set(list.count, object_number)
	list.count = list.count + 1
end

-- Returns the 0-based position at which the object belongs. get_sort_key(object_number): Returns the sort key of an object in the list.
local function insertion_index_of(list, sorted_object, get_sort_key)
	--: is(list, ObjectNumberList)
	--: is(sorted_object, Sorted)
	--: is(get_sort_key, Function({ Number }, { sqlite_database.SqliteValue }))
	--: returns(Number)
	local low, high = 0, list.count
	while low < high do
		local middle = math.floor((low + high) / 2)
		local other_number = list.object_numbers:get(middle)
		if store_database.comes_before(get_sort_key(other_number), other_number, sorted_object.sort_key, sorted_object.object_number) then low = middle + 1 else high = middle end
	end
	return low
end

-- Removes objects from the 0-based position start_index on.
local function remove_objects(list, removed_objects, start_index)
	--: is(list, ObjectNumberList)
	--: is(removed_objects, Map(Number, Boolean))
	--: is(start_index, Number)
	--: returns()
	local object_numbers, target_index, source_index = list.object_numbers, start_index, start_index
	-- Moves each run of remaining objects as a whole.
	for i = start_index, list.count - 1 do
		if removed_objects[object_numbers:get(i)] then
			if target_index ~= source_index then object_numbers:copy(target_index, object_numbers, source_index, i - source_index) end
			target_index, source_index = target_index + i - source_index, i + 1
		end
	end
	if target_index ~= source_index then object_numbers:copy(target_index, object_numbers, source_index, list.count - source_index) end
	list.count = target_index + list.count - source_index
end

local function is_sorted_before(a, b)
	--: is(a, Sorted)
	--: is(b, Sorted)
	--: returns(Boolean)
	return store_database.comes_before(a.sort_key, a.object_number, b.sort_key, b.object_number)
end

-- Inserts objects that aren't in the list yet. Sorts new_objects.
local function insert_objects(memory, list, new_objects, get_sort_key)
	--: is(memory, memories.Memory)
	--: is(list, ObjectNumberList)
	--: is(new_objects, List(Sorted))
	--: is(get_sort_key, Function({ Number }, { sqlite_database.SqliteValue }))
	--: returns()
	table.sort(new_objects, is_sorted_before)
	local insertion_indexes = {}
	--: is(insertion_indexes, List(Number))
	for i, new_object in ipairs(new_objects) do insertion_indexes[i] = insertion_index_of(list, new_object, get_sort_key) end
	reserve_capacity(memory, list, list.count + #new_objects)
	local object_numbers, end_index = list.object_numbers, list.count
	-- Backwards, so that no object is overwritten before it has been moved.
	for i = #new_objects, 1, -1 do
		local insertion_index, new_object = insertion_indexes[i] or 0, new_objects[i]
		object_numbers:copy(insertion_index + i, object_numbers, insertion_index, end_index - insertion_index)
		if new_object then object_numbers:set(insertion_index + i - 1, new_object.object_number) end
		end_index = insertion_index
	end
	list.count = list.count + #new_objects
end

-- Keeps the first occurrence of each object.
local function remove_duplicates(memory, list, max_object_number)
	--: is(memory, memories.Memory)
	--: is(list, ObjectNumberList)
	--: is(max_object_number, Number)
	--: returns()
	local seen_marks, object_numbers, kept_count = memory.Bytes(max_object_number + 1), list.object_numbers, 0
	for i = 0, list.count - 1 do
		local object_number = object_numbers:get(i)
		if seen_marks:get(object_number) == 0 then
			seen_marks:set(object_number, 1)
			object_numbers:set(kept_count, object_number)
			kept_count = kept_count + 1
		end
	end
	list.count = kept_count
end

-- Sorting in steps --------------------------------------------------------------------------------------------------------

local function create_table_stream(database, type_number, sort_field_number)
	--: is(database, store_database.StoreDatabase)
	--: is(type_number, Number); is(sort_field_number, Number)
	--: returns(SortedObjectStream)
	local page, page_index, last_object = {}, 1, nil
	--: is(page, List(Sorted))
	--: is(last_object, Optional(Sorted))
	local is_end = false
	local function fill()
		if page_index <= #page or is_end then return end
		local next_page = {}
		--: is(next_page, List(Sorted))
		database:for_each_sorted_object(type_number, sort_field_number, last_object, math.ceil(WORK_LIMITS.rows_per_step / 4), function(object_number, get_sort_key)
			local sorted_object = { object_number = object_number, sort_key = get_sort_key() }
			--: is(sorted_object, Sorted)
			next_page[#next_page + 1] = sorted_object
		end)
		page, page_index, last_object, is_end = next_page, 1, next_page[#next_page], #next_page == 0
	end
	local stream = { peek = function()
			fill()
			return page[page_index]
		end, advance = function() page_index = page_index + 1 end }
	--: is(stream, SortedObjectStream)
	return stream
end

-- Sorts objects that no table has sorted, in runs of 500 that merge_streams can combine.
local function create_run_sorter()
	--: returns({ add = Function({ Sorted }, {}), streams = Function({}, { List(SortedObjectStream) }) })
	local streams, run = {}, {}
	--: is(streams, List(SortedObjectStream))
	--: is(run, List(Sorted))
	local function finish()
		local sorted_run, run_index = run, 1
		table.sort(sorted_run, is_sorted_before)
		local stream = { peek = function() return sorted_run[run_index] end, advance = function() run_index = run_index + 1 end }
		--: is(stream, SortedObjectStream)
		if #sorted_run > 0 then streams[#streams + 1] = stream end
		run = {}
	end
	return { add = function(sorted_object)
			--: is(sorted_object, Sorted)
			run[#run + 1] = sorted_object
			if #run == 500 then finish() end
		end, streams = function()
			finish()
			return streams
		end }
end

local function merge_streams(streams)
	--: is(streams, List(SortedObjectStream))
	--: returns(SortedObjectStream)
	-- A binary heap, so that few streams are compared for each object.
	local heap = {}
	--: is(heap, List({ sorted_object = Sorted, stream = SortedObjectStream }))
	local function sift_down(i)
		--: is(i, Number)
		--: returns()
		while true do
			local smallest_entry, smallest_index = heap[i], i
			for child = 2 * i, 2 * i + 1 do
				local child_entry = heap[child]
				if child_entry and smallest_entry and is_sorted_before(child_entry.sorted_object, smallest_entry.sorted_object) then smallest_entry, smallest_index = child_entry, child end
			end
			local moved = heap[i]
			if smallest_index == i or not smallest_entry or not moved then return end
			heap[i], heap[smallest_index], i = smallest_entry, moved, smallest_index
		end
	end
	for _, stream in ipairs(streams) do
		local sorted_object = stream.peek()
		if sorted_object then heap[#heap + 1] = { sorted_object = sorted_object, stream = stream } end
	end
	for i = math.floor(#heap / 2), 1, -1 do sift_down(i) end
	local stream = { peek = function()
			local top = heap[1]
			return top and top.sorted_object
		end, advance = function()
			local top = heap[1]
			if not top then return end
			top.stream.advance()
			local next_object = top.stream.peek()
			if next_object then
				top.sorted_object = next_object
			else
				local last_entry = table.remove(heap)
				if last_entry and heap[1] then heap[1] = last_entry end
			end
			sift_down(1)
		end }
	--: is(stream, SortedObjectStream)
	return stream
end

-- Jobs --------------------------------------------------------------------------------------------------------------------

local get_base_list

local function create_job(self, sort_field_number, step, built_list)
	--: is(self, ObjectList)
	--: is(sort_field_number, Number)
	--: is(step, Function({}, { Boolean }))
	--: is(built_list, ObjectNumberList)
	--: returns(ListBuildJob)
	return { step = step, built_list = built_list, sort_field_number = sort_field_number, change_log_version = self.object_lists.store_database.changes.version }
end

-- Reads the objects of the given types from the tables, where they are already sorted.
local function create_full_list_job(self, type_numbers, sort_field_number)
	--: is(self, ObjectList)
	--: is(type_numbers, List(Number))
	--: is(sort_field_number, Number)
	--: returns(ListBuildJob)
	local database, memory = self.object_lists.store_database, self.object_lists.memory
	local built_list, first_type_number = create_number_list(memory), type_numbers[1]
	if not first_type_number then return create_job(self, sort_field_number, function() return true end, built_list) end
	if #type_numbers == 1 then
		local last_object = nil
		--: is(last_object, Optional(Sorted))
		return create_job(self, sort_field_number, function()
			local count = 0
			database:for_each_sorted_object(first_type_number, sort_field_number, last_object, WORK_LIMITS.rows_per_step, function(object_number, get_sort_key)
				count = count + 1
				append_number(memory, built_list, object_number)
				if count == WORK_LIMITS.rows_per_step then last_object = { object_number = object_number, sort_key = get_sort_key() } end
			end)
			return count < WORK_LIMITS.rows_per_step
		end, built_list)
	end
	local streams, merged_stream = {}, nil
	--: is(streams, List(SortedObjectStream))
	--: is(merged_stream, Optional(SortedObjectStream))
	return create_job(self, sort_field_number, function()
		local next_type_number = type_numbers[#streams + 1]
		if next_type_number then
			streams[#streams + 1] = create_table_stream(database, next_type_number, sort_field_number)
			return false
		end
		local stream = merged_stream or merge_streams(streams)
		merged_stream = stream
		for _ = 1, math.ceil(WORK_LIMITS.rows_per_step / 4) do
			local sorted_object = stream.peek()
			if not sorted_object then return true end
			append_number(memory, built_list, sorted_object.object_number)
			stream.advance()
		end
		return false
	end, built_list)
end

-- To be called when a job copies another list. That one can have got another sort field since the job was created, and can contain objects
-- that were never sorted by the requested one.
local function copy_sort_field(self, source_list)
	--: is(self, ObjectList)
	--: is(source_list, ObjectList)
	--: returns()
	local build_job = self.build_job
	if build_job then build_job.sort_field_number = source_list.sort_field_number end
end

-- Keeps those objects of the base list that are in the set of each link and of each indexed condition.
local function create_filter_job(self, base_list, sort_field_number)
	--: is(self, ObjectList)
	--: is(base_list, ObjectList)
	--: is(sort_field_number, Number)
	--: returns(ListBuildJob)
	local database, memory, query = self.object_lists.store_database, self.object_lists.memory, self.query
	local built_list, mark_count = create_number_list(memory), database:get_max_object_number() + 1
	local gathering_steps, object_sets = {}, {}
	--: is(gathering_steps, List(Function({}, { Boolean })))
	--: is(object_sets, List(memories.Bytes))
	-- page(after, set): Adds the next objects to the set. Returns the last number that it read, or nil at the end.
	local function add_set(read_page)
		--: is(read_page, Function({ Number, memories.Bytes }, { Optional(Number) }))
		--: returns()
		local object_set, last_number = memory.Bytes(mark_count), 0
		object_sets[#object_sets + 1] = object_set
		gathering_steps[#gathering_steps + 1] = function()
			local reached_number = read_page(last_number, object_set)
			last_number = reached_number or last_number
			return reached_number == nil
		end
	end
	local function add_to_set(object_set, object_numbers)
		--: is(object_set, memories.Bytes)
		--: is(object_numbers, List(Number))
		--: returns(Optional(Number))
		for _, object_number in ipairs(object_numbers) do if object_number < mark_count then object_set:set(object_number, 1) end end
		return #object_numbers == WORK_LIMITS.rows_per_step and object_numbers[WORK_LIMITS.rows_per_step] or nil
	end
	for _, link in ipairs(query.links) do
		local field_number, target_number = database:find_name_number(link.field), database:find_object_number(link.id)
		if not field_number or not target_number then return create_job(self, sort_field_number, function() return true end, built_list) end
		add_set(function(after, object_set) return add_to_set(object_set, database:list_linking_objects(field_number, target_number, after, WORK_LIMITS.rows_per_step)) end)
	end
	local unindexed_set, requirement_numbers = nil, {}
	--: is(unindexed_set, Optional(memories.Bytes)); is(requirement_numbers, List(Number))
	for i = 1, #query.links do requirement_numbers[i] = i end
	for _, indexed_condition in ipairs(query.indexed_conditions) do
		for _, condition_cursor in ipairs(database.property_index:create_condition_cursors(indexed_condition.condition)) do
			requirement_numbers[#requirement_numbers + 1] = #query.links + indexed_condition.position_in_query
			-- 1: matches. 3: may match.
			add_set(function(_, object_set)
				local candidates, is_end, are_certain = condition_cursor.read_next_candidates(WORK_LIMITS.rows_per_step)
				for _, object_number in ipairs(candidates) do if object_number < mark_count and (are_certain or object_set:get(object_number) == 0) then object_set:set(object_number, are_certain and 1 or 3) end end
				return not is_end and 0 or nil
			end)
		end
	end
	if #query.indexed_conditions > 0 then
		-- Read before the index: an object that is indexed meanwhile is in this set, in the results of the index, or in both.
		local object_set, last_number = memory.Bytes(mark_count), 0
		unindexed_set = object_set
		table.insert(gathering_steps, 1, function()
			local reached_number = add_to_set(object_set, database:list_unindexed_objects(last_number, WORK_LIMITS.rows_per_step))
			last_number = reached_number or last_number
			return reached_number == nil
		end)
	end
	-- Adds the parents of the matching objects to each set, and their parents. 2: this object or one of its parts matches, and its parents
	-- have been added. That is certain except for objects that changed since, which finish_job updates.
	local function propagate_to_parents(i, object_set)
		--: is(i, Number)
		--: is(object_set, memories.Bytes)
		--: returns()
		local object_number, requirement_number, is_link = 0, requirement_numbers[i] or i, i <= #query.links
		gathering_steps[#gathering_steps + 1] = function()
			local end_number, checked_count = math.min(mark_count - 1, object_number + WORK_LIMITS.scanned_objects_per_step), 0
			while object_number < end_number and checked_count < WORK_LIMITS.checked_objects_per_step do
				object_number = object_number + 1
				local is_unindexed = not is_link and unindexed_set ~= nil and unindexed_set:get(object_number) == 1
				local mark = object_set:get(object_number)
				if mark == 1 or mark == 3 or mark == 0 and is_unindexed then
					checked_count = checked_count + 1
					local is_certain = not is_unindexed and mark == 1
					local parent_number = (is_certain or query.object_meets_requirement(object_number, requirement_number, nil)) and object_number or nil
					--: is(parent_number, Optional(Number))
					if not parent_number then object_set:set(object_number, 0) end
					while parent_number and parent_number < mark_count and object_set:get(parent_number) ~= 2 do
						object_set:set(parent_number, 2)
						parent_number = not database:is_deleted(parent_number, nil) and database:get_parent(parent_number, nil) or nil
					end
				end
			end
			return object_number >= mark_count - 1
		end
	end
	if query.includes_parts then for i, object_set in ipairs(object_sets) do propagate_to_parents(i, object_set) end end
	local gathering_index, next_index, end_index = 1, 0, 0
	local copied_list, match_step, are_sets_sufficient = create_number_list(memory), nil, not query.has_unindexed_conditions
	--: is(match_step, Optional(MatchStepFunction))
	return create_job(self, sort_field_number, function()
		local gathering_step = gathering_steps[gathering_index]
		if gathering_step then
			if gathering_step() then gathering_index = gathering_index + 1 end
			return false
		end
		if gathering_index == #gathering_steps + 1 then
			-- A copy, because the base list can change before this job ends.
			if not base_list:refresh_and_check_built() then
				base_list:run_build_step()
				return false
			end
			copied_list.object_numbers, copied_list.count, gathering_index = memory.UInt32s(math.max(base_list.visible_objects.count, 1)), base_list.visible_objects.count, gathering_index + 1
			copied_list.object_numbers:copy(0, base_list.visible_objects.object_numbers, 0, copied_list.count)
			copy_sort_field(self, base_list)
			return false
		end
		local object_numbers, checked_count = copied_list.object_numbers, 0
		end_index = math.min(copied_list.count, next_index + WORK_LIMITS.scanned_objects_per_step)
		while next_index < end_index and checked_count < WORK_LIMITS.checked_objects_per_step do
			local object_number = object_numbers:get(next_index)
			local is_match, is_certain = true, are_sets_sufficient
			for i = 1, #object_sets do
				local object_set = object_sets[i]
				if query.includes_parts then
					is_match = is_match and object_set ~= nil and object_number < mark_count and object_set:get(object_number) == 2
				-- The sets of the links come first. Objects that aren't indexed yet have to be checked.
				elseif object_set and (object_number >= mark_count or object_set:get(object_number) == 0) then
					is_match = is_match and i > #query.links and unindexed_set ~= nil and (object_number >= mark_count or unindexed_set:get(object_number) == 1)
					is_certain = false
				elseif object_set and i > #query.links and (object_set:get(object_number) == 3 or unindexed_set and unindexed_set:get(object_number) == 1) then
					is_certain = false
				end
			end
			if is_match and not is_certain then
				checked_count = checked_count + 1
				local continue_matching = match_step or query.create_match_step_function(object_number, nil, nil, nil)
				local belongs = continue_matching(WORK_LIMITS.checked_objects_per_step)
				match_step = belongs == nil and continue_matching or nil
				if match_step then return false end
				is_match = belongs == true
			end
			next_index = next_index + 1
			if is_match then append_number(memory, built_list, object_number) end
		end
		return next_index >= copied_list.count
	end, built_list)
end

-- Returns a step function that appends the merged streams to the list.
local function create_merge_step_function(memory, streams, built_list)
	--: is(memory, memories.Memory)
	--: is(streams, List(SortedObjectStream))
	--: is(built_list, ObjectNumberList)
	--: returns(Function({}, { Boolean }))
	local stream = merge_streams(streams)
	return function()
		for _ = 1, WORK_LIMITS.rows_per_step do
			local sorted_object = stream.peek()
			if not sorted_object then return true end
			append_number(memory, built_list, sorted_object.object_number)
			stream.advance()
		end
		return false
	end
end

-- Finds the matches through the link or condition with the fewest candidates. Reads from all in turn, more in each round, until one has no
-- more, then checks and sorts its candidates. If all have too many, continues as create_filter_job.
local function create_index_job(self, base_list, sort_field_number)
	--: is(self, ObjectList); is(base_list, ObjectList); is(sort_field_number, Number)
	--: returns(ListBuildJob)
	local database, memory, query = self.object_lists.store_database, self.object_lists.memory, self.query
	local built_list, run_sorter, max_candidate_count = create_number_list(memory), create_run_sorter(), math.max(MIN_CANDIDATE_LIMIT, database:get_max_object_number() * MAX_CANDIDATE_FRACTION)
	-- read_next(count): Returns the next candidates, and whether they were the last ones.
	-- requirement_number: As in ObjectQuery.object_meets_requirement.
	--: CandidateSource = { read_next = Function({ Number }, { List(Number), Boolean }), candidates = List(Number), requirement_number = Number }
	local candidate_sources, unindexed_objects = {}, {}
	--: is(candidate_sources, List(CandidateSource)); is(unindexed_objects, List(Number))
	for i, link in ipairs(query.links) do
		local field_number, target_number, last_number = database:find_name_number(link.field), database:find_object_number(link.id), 0
		if not field_number or not target_number then return create_job(self, sort_field_number, function() return true end, built_list) end
		candidate_sources[#candidate_sources + 1] = { read_next = function(count)
			local candidates = database:list_linking_objects(field_number, target_number, last_number, count)
			last_number = candidates[#candidates] or last_number
			return candidates, #candidates < count
		end, candidates = {}, requirement_number = i }
	end
	for _, indexed_condition in ipairs(query.indexed_conditions) do
		for _, condition_cursor in ipairs(database.property_index:create_condition_cursors(indexed_condition.condition)) do
			candidate_sources[#candidate_sources + 1] = { read_next = function(count)
				local candidates, is_end = condition_cursor.read_next_candidates(count)
				return candidates, is_end
			end, candidates = {}, requirement_number = #query.links + indexed_condition.position_in_query }
		end
	end
	local source_index, lookup_count, is_any_left, last_unindexed_number, are_unindexed_known, chosen_source, run_merge_step, match_step = 0, INITIAL_LOOKUP_COUNT, false, 0, #query.indexed_conditions == 0, nil, nil, nil
	--: is(is_any_left, Boolean); is(chosen_source, Optional(CandidateSource)); is(run_merge_step, Optional(Function({}, { Boolean }))); is(match_step, Optional(MatchStepFunction))
	-- The objects to check, each once: the candidates, and with includes_parts also everything that they are part of.
	local checked_candidates, candidate_index, objects_to_check, known_objects, checked_count = {}, 0, {}, {}, 0
	--: is(checked_candidates, Map(Number, Boolean)); is(objects_to_check, List(Number)); is(known_objects, Map(Number, Boolean))
	local function fall_back_to_filtering()
		local next_job, previous_job = create_filter_job(self, base_list, sort_field_number), self.build_job
		-- finish_job has to update the objects that changed since the first job was created.
		if previous_job then next_job.change_log_version = previous_job.change_log_version end
		self.build_job = next_job
		if self.is_partial then self.visible_objects = next_job.built_list end
		return false
	end
	return create_job(self, sort_field_number, function()
		if run_merge_step then return run_merge_step() end
		if not are_unindexed_known then
			local object_numbers = database:list_unindexed_objects(last_unindexed_number, WORK_LIMITS.rows_per_step)
			for _, object_number in ipairs(object_numbers) do unindexed_objects[#unindexed_objects + 1] = object_number end
			last_unindexed_number, are_unindexed_known = object_numbers[#object_numbers] or last_unindexed_number, #object_numbers < WORK_LIMITS.rows_per_step
			if #unindexed_objects > max_candidate_count then return fall_back_to_filtering() end
			return false
		end
		local candidate_source = chosen_source
		if not candidate_source then
			source_index = source_index + 1
			if source_index > #candidate_sources then
				if not is_any_left then return fall_back_to_filtering() end
				source_index, lookup_count, is_any_left = 1, lookup_count * 2, false
			end
			local current_source = candidate_sources[source_index]
			if not current_source or #current_source.candidates > max_candidate_count then return false end
			is_any_left = true
			local candidates, is_end = current_source.read_next(math.min(lookup_count, WORK_LIMITS.rows_per_step))
			for _, object_number in ipairs(candidates) do current_source.candidates[#current_source.candidates + 1] = object_number end
			if is_end and #current_source.candidates <= max_candidate_count then
				chosen_source = current_source
				for _, object_number in ipairs(unindexed_objects) do current_source.candidates[#current_source.candidates + 1] = object_number end
			end
			return false
		end
		for _ = 1, WORK_LIMITS.checked_objects_per_step do
			local object_number = objects_to_check[checked_count + 1]
			if object_number then
				local continue_matching = match_step or query.create_match_step_function(object_number, nil, nil, query.includes_parts and candidate_source.requirement_number or nil)
				local is_match = continue_matching(WORK_LIMITS.checked_objects_per_step)
				match_step = is_match == nil and continue_matching or nil
				if match_step then return false end
				checked_count = checked_count + 1
				if is_match then run_sorter.add({ object_number = object_number, sort_key = database:get_sort_key(object_number, sort_field_number, nil) }) end
				continue
			end
			candidate_index = candidate_index + 1
			local candidate = candidate_source.candidates[candidate_index]
			if not candidate then
				run_merge_step = create_merge_step_function(memory, run_sorter.streams(), built_list)
				return false
			end
			if checked_candidates[candidate] then continue end
			checked_candidates[candidate] = true
			if not query.includes_parts then objects_to_check[#objects_to_check + 1] = candidate
			elseif not database:is_deleted(candidate, nil) and query.object_meets_requirement(candidate, candidate_source.requirement_number, nil) then
				local parent_number = candidate
				--: is(parent_number, Optional(Number))
				while parent_number and not known_objects[parent_number] do
					objects_to_check[#objects_to_check + 1], known_objects[parent_number] = parent_number, true
					parent_number = not database:is_deleted(parent_number, nil) and database:get_parent(parent_number, nil) or nil
				end
			end
		end
		return false
	end, built_list)
end


-- Finds the matches among an object and its parts, and their parts, without reading anything else in the store.
local function create_subtree_job(self, root_id, sort_field_number)
	--: is(self, ObjectList)
	--: is(root_id, String)
	--: is(sort_field_number, Number)
	--: returns(ListBuildJob)
	local database, memory, create_match_step_function = self.object_lists.store_database, self.object_lists.memory, self.query.create_match_step_function
	local built_list, run_sorter, parent_field_number, root_number = create_number_list(memory), create_run_sorter(), database:find_name_number("of"), database:find_object_number(root_id)
	if not root_number then return create_job(self, sort_field_number, function() return true end, built_list) end
	local found_objects, known_objects, parent_index, checked_count, last_part_number = { root_number }, { [root_number] = true }, 1, 0, 0
	--: is(known_objects, Map(Number, Boolean))
	local run_merge_step, match_step = nil, nil
	--: is(run_merge_step, Optional(Function({}, { Boolean })))
	--: is(match_step, Optional(MatchStepFunction))
	return create_job(self, sort_field_number, function()
		if run_merge_step then return run_merge_step() end
		-- Checks the objects found so far before it reads the parts of the next one.
		for _ = 1, WORK_LIMITS.checked_objects_per_step do
			local object_number = found_objects[checked_count + 1]
			if not object_number then break end
			local continue_matching = match_step or create_match_step_function(object_number, nil, nil, nil)
			local is_match = continue_matching(WORK_LIMITS.checked_objects_per_step)
			match_step = is_match == nil and continue_matching or nil
			if match_step then return false end
			checked_count = checked_count + 1
			if is_match then run_sorter.add({ object_number = object_number, sort_key = database:get_sort_key(object_number, sort_field_number, nil) }) end
		end
		local object_number = found_objects[parent_index]
		if checked_count < #found_objects then return false end
		if object_number and parent_field_number then
			local parts = database:list_linking_objects(parent_field_number, object_number, last_part_number, WORK_LIMITS.checked_objects_per_step)
			for _, part in ipairs(parts) do
				if not known_objects[part] and self.query.is_object_accessible(part) then found_objects[#found_objects + 1], known_objects[part] = part, true end
			end
			last_part_number = parts[WORK_LIMITS.checked_objects_per_step] or 0
			if not parts[WORK_LIMITS.checked_objects_per_step] then parent_index = parent_index + 1 end
			return false
		end
		run_merge_step = create_merge_step_function(memory, run_sorter.streams(), built_list)
		return false
	end, built_list)
end

-- Builds a list as it was after a change: the current list without all objects that changed since, plus those of them that matched then.
local function create_past_list_job(self, current_list, change_number, sort_field_number)
	--: is(self, ObjectList)
	--: is(current_list, ObjectList)
	--: is(change_number, Number)
	--: is(sort_field_number, Number)
	--: returns(ListBuildJob)
	local database, memory, query = self.object_lists.store_database, self.object_lists.memory, self.query
	local built_list, run_sorter, changed_objects, known_objects, past_parts_by_parent = create_number_list(memory), create_run_sorter(), {}, {}, {}
	--: is(past_parts_by_parent, Map(Number, List(Number)))
	--: is(changed_objects, List(Number))
	--: is(known_objects, Map(Number, Boolean))
	local phase, checked_count, copied_change_number, next_position, copied_list = 1, 0, 0, 0, create_number_list(memory)
	local sorted_stream, match_step, climbed_count = nil, nil, 0
	--: is(sorted_stream, Optional(SortedObjectStream))
	--: is(match_step, Optional(MatchStepFunction))
	-- The last change that past_parts_by_parent covers.
	local covered_change_number = 0
	-- The parents of a part, then and now, can match because of it.
	local function add_parents(object_number)
		--: is(object_number, Number)
		--: returns()
		for _, parent_number in ipairs({ database:get_parent(object_number, change_number) or 0, database:get_parent(object_number, copied_change_number) or 0 }) do
			if parent_number ~= 0 and not known_objects[parent_number] then changed_objects[#changed_objects + 1], known_objects[parent_number] = parent_number, true end
		end
		local parent_number = database:get_parent(object_number, change_number)
		if not parent_number then return end
		local past_parts = past_parts_by_parent[parent_number] or {}
		past_parts[#past_parts + 1] = object_number
		past_parts_by_parent[parent_number] = past_parts
	end
	-- The sort keys at the time when the list was copied, because they can change while this job runs.
	local function get_sort_key_at_copy(object_number)
		--: is(object_number, Number)
		--: returns(sqlite_database.SqliteValue)
		return database:get_sort_key(object_number, sort_field_number, copied_change_number)
	end
	return create_job(self, sort_field_number, function()
		if phase == 1 then
			if not current_list:refresh_and_check_built() then
				current_list:run_build_step()
				return false
			end
			copied_list.object_numbers, copied_list.count = memory.UInt32s(math.max(current_list.visible_objects.count, 1)), current_list.visible_objects.count
			copied_list.object_numbers:copy(0, current_list.visible_objects.object_numbers, 0, copied_list.count)
			copy_sort_field(self, current_list)
			sort_field_number, copied_change_number, phase, next_position = current_list.sort_field_number, database.last_notified_change, 2, change_number
			covered_change_number = copied_change_number
		elseif phase == 2 then
			local reached_change_number = database:for_each_changed_object(next_position, covered_change_number, WORK_LIMITS.checked_objects_per_step, function(object_number)
				--: is(object_number, Number)
				if not known_objects[object_number] then changed_objects[#changed_objects + 1], known_objects[object_number] = object_number, true end
			end)
			if reached_change_number then next_position = reached_change_number else phase = query.includes_parts and 3 or 4 end
		elseif phase == 3 then
			for _ = 1, WORK_LIMITS.checked_objects_per_step do
				local object_number = changed_objects[climbed_count + 1]
				if not object_number then
					phase = 4
					return false
				end
				climbed_count = climbed_count + 1
				add_parents(object_number)
			end
		elseif phase == 4 then
			for _ = 1, WORK_LIMITS.checked_objects_per_step do
				local object_number = changed_objects[checked_count + 1]
				if not object_number then break end
				local continue_matching = match_step or query.create_match_step_function(object_number, change_number, past_parts_by_parent, nil)
				local is_match = continue_matching(WORK_LIMITS.checked_objects_per_step)
				match_step = is_match == nil and continue_matching or nil
				if match_step then return false end
				-- A part that was moved away after covered_change_number is neither among the current parts nor in past_parts_by_parent,
				-- so the newer changes are read first.
				local newest_change_number = not is_match and query.includes_parts and database:get_last_change_number() or covered_change_number
				if newest_change_number > covered_change_number then
					phase, next_position, covered_change_number = 2, covered_change_number, newest_change_number
					return false
				end
				checked_count = checked_count + 1
				if is_match then run_sorter.add({ object_number = object_number, sort_key = database:get_sort_key(object_number, sort_field_number, change_number) }) end
			end
			if checked_count == #changed_objects then sorted_stream, phase, next_position = merge_streams(run_sorter.streams()), 5, 0 end
		else
			local merged_stream = sorted_stream
			for _ = 1, WORK_LIMITS.checked_objects_per_step do
				local sorted_object = merged_stream and merged_stream.peek()
				-- After the last changed object, the rest of the list follows, also in several steps.
				local insertion_index = sorted_object and insertion_index_of(copied_list, sorted_object, get_sort_key_at_copy) or copied_list.count
				local end_index = math.min(insertion_index, next_position + WORK_LIMITS.scanned_objects_per_step)
				for i = next_position, end_index - 1 do
					local object_number = copied_list.object_numbers:get(i)
					if not known_objects[object_number] then append_number(memory, built_list, object_number) end
				end
				next_position = math.max(next_position, end_index)
				if next_position < insertion_index then return false end
				if not sorted_object then return true end
				append_number(memory, built_list, sorted_object.object_number)
				if merged_stream then merged_stream.advance() end
			end
		end
		return false
	end, built_list)
end

-- Lists -------------------------------------------------------------------------------------------------------------------

-- Falls back to the title while no object has the requested field.
local function get_requested_sort_field(self)
	--: is(self, ObjectList)
	--: returns(Number)
	local database, sort_field_name = self.object_lists.store_database, self.query.sort_field
	return sort_field_name and database:find_name_number(sort_field_name) or database:find_name_number("title") or 0
end

-- Returns the numbers of the object types, and the field by which they can be sorted now. Requests the missing sort orders.
local function request_sorting(self)
	--: is(self, ObjectList)
	--: returns(List(Number), Number)
	local database, query, sort_field_number = self.object_lists.store_database, self.query, get_requested_sort_field(self)
	local type_numbers = {}
	--: is(type_numbers, List(Number))
	if query.root_object_id then return type_numbers, sort_field_number end
	if query.object_type_names then
		for _, type_name in ipairs(query.object_type_names) do
			local type_number = database:find_name_number(type_name)
			if type_number and #database:list_sort_fields(type_number) > 0 then type_numbers[#type_numbers + 1] = type_number end
		end
	else
		type_numbers = database:list_object_types()
	end
	local is_sorted = true
	for _, type_number in ipairs(type_numbers) do
		if not database:is_sorted(type_number, sort_field_number) then
			if not database:is_being_sorted(type_number, sort_field_number) then
				database:request_order(type_number, sort_field_number)
				self.object_lists.notify_pending_work()
				self.object_lists.schedule_processing()
			end
			is_sorted = database:is_sorted(type_number, sort_field_number) and is_sorted
		end
	end
	return type_numbers, is_sorted and sort_field_number or database:find_name_number("title") or 0
end

-- Computed each time instead of stored, so it can't be outdated.
local function is_up_to_date(self)
	--: is(self, ObjectList)
	--: returns(Boolean)
	return self.build_job == nil and self.change_log_version >= 0 and self.sort_field_number == get_requested_sort_field(self)
end

local function start_job(self)
	--: is(self, ObjectList)
	--: returns()
	local query, change_number = self.query, self.at_change
	local type_numbers, sort_field_number = request_sorting(self)
	local base_list = self.base_list
	if change_number and base_list then
		self.build_job = create_past_list_job(self, base_list, change_number, sort_field_number)
	elseif query.root_object_id then
		self.build_job = create_subtree_job(self, query.root_object_id, sort_field_number)
	elseif base_list then
		local has_index_conditions = #query.links + #query.indexed_conditions > 0
		self.build_job = has_index_conditions and create_index_job(self, base_list, sort_field_number) or create_filter_job(self, base_list, sort_field_number)
	else
		self.build_job = create_full_list_job(self, type_numbers, sort_field_number)
	end
	self.object_lists.schedule_processing()
end

local function create_sort_key_function(self)
	--: is(self, ObjectList)
	--: returns(Function({ Number }, { sqlite_database.SqliteValue }))
	local database, sort_field_number = self.object_lists.store_database, self.sort_field_number
	return function(object_number)
		--: is(object_number, Number)
		return database:get_sort_key(object_number, sort_field_number, nil)
	end
end

-- Returns the objects that changed after a version, or nil if there are too many or the change can affect other objects.
local function list_changed_objects(self, version)
	--: is(self, ObjectList)
	--: is(version, Number)
	--: returns(Optional(Map(Number, Boolean)))
	local database, changed_objects, count = self.object_lists.store_database, {}, 0
	--: is(changed_objects, Map(Number, Boolean))
	local with_parts = self.query.includes_parts
	local function add_changed_object(changed_number)
		--: is(changed_number, Optional(Number))
		--: returns()
		local object_number = changed_number
		while object_number and not changed_objects[object_number] and count <= WORK_LIMITS.max_updated_objects do
			changed_objects[object_number], count = true, count + 1
			object_number = with_parts and database:get_parent(object_number, nil) or nil
		end
	end
	local keys = database.changes:list_changed_keys_since(version)
	if not keys then return nil end
	for _, key in ipairs(keys) do
		-- Keys with a slash aren't object ids: "parts/" and an id for an object whose parts changed, "doing/" for undo.
		if key:find("/", 1, true) then
			if key:sub(1, 6) == "parts/" then
				if self.query.root_object_id then return nil end
				if with_parts then add_changed_object(database:find_object_number(key:sub(7))) end
			end
		else
			add_changed_object(database:find_object_number(key))
		end
		if count > WORK_LIMITS.max_updated_objects then return nil end
	end
	return changed_objects
end

-- Moves changed objects to their current positions. Returns false and changes nothing if too many parts have to be read.
local function update_changed_objects(self, changed_objects)
	--: is(self, ObjectList)
	--: is(changed_objects, Map(Number, Boolean))
	--: returns(Boolean)
	if next(changed_objects) == nil then return true end
	local matching_objects, remaining_part_checks = {}, WORK_LIMITS.max_checked_parts
	--: is(matching_objects, List(Sorted))
	for object_number in pairs(changed_objects) do
		local continue_matching = self.query.create_match_step_function(object_number, nil, nil, nil)
		local is_match = continue_matching(WORK_LIMITS.checked_objects_per_step)
		while is_match == nil do
			remaining_part_checks = remaining_part_checks - WORK_LIMITS.checked_objects_per_step
			if remaining_part_checks <= 0 then return false end
			is_match = continue_matching(WORK_LIMITS.checked_objects_per_step)
		end
		if is_match then matching_objects[#matching_objects + 1] = { object_number = object_number, sort_key = self.object_lists.store_database:get_sort_key(object_number, self.sort_field_number, nil) } end
	end
	remove_objects(self.visible_objects, changed_objects, 0)
	insert_objects(self.object_lists.memory, self.visible_objects, matching_objects, create_sort_key_function(self))
	return true
end

function ObjectList:notify_readers()
	--: returns()
	self.notified_at_ms = self.object_lists.now_ms()
	self.object_lists.store_database.changes:notify_readers(self.change_log_key)
end

local function finish_job(self, job)
	--: is(self, ObjectList)
	--: is(job, ListBuildJob)
	--: returns()
	local database, lists = self.object_lists.store_database, self.object_lists
	self.visible_objects, self.sort_field_number, self.build_job, self.is_partial = job.built_list, job.sort_field_number, nil, false
	-- A list of the past doesn't change, except for which of its objects may be shown.
	if self.at_change then
		self.change_log_version = database.changes.version
		return
	end
	local changed_objects = list_changed_objects(self, job.change_log_version)
	if changed_objects and update_changed_objects(self, changed_objects) then
		self.change_log_version = database.changes.version
	else
		remove_duplicates(lists.memory, self.visible_objects, database:get_max_object_number())
		self.change_log_version = job.change_log_version
		start_job(self)
	end
end

function ObjectList:run_build_step()
	--: returns()
	local job = self.build_job
	if not job then return end
	local previous_count = job.built_list.count
	local is_over = job.step()
	if self.is_partial and next(self.deferred_objects) ~= nil then remove_objects(job.built_list, self.deferred_objects, previous_count) end
	if is_over then
		finish_job(self, job)
		self:notify_readers()
	elseif self.is_partial and job.built_list.count > 0 and self.object_lists.now_ms() - self.notified_at_ms >= PROGRESS_INTERVAL_MS then
		self:notify_readers()
	end
end

local function run_initial_steps(self)
	--: is(self, ObjectList)
	--: returns()
	local lists, steps = self.object_lists, 0
	local start_ms = lists.now_ms()
	while self.build_job and lists.now_ms() - start_ms < (steps < WORK_LIMITS.initial_step_count and MAX_INITIAL_WORK_MS or MIN_INITIAL_WORK_MS) do
		steps = steps + 1
		self:run_build_step()
	end
end

-- Returns whether no job is left. The list can still have another order than the requested one.
function ObjectList:refresh_and_check_built()
	--: returns(Boolean)
	self:refresh()
	return self.build_job == nil
end

-- Applies all changes since the last call, or starts a job that does.
function ObjectList:refresh()
	--: returns()
	local database, lists = self.object_lists.store_database, self.object_lists
	local version = database.changes.version
	-- During a change, the list has to be complete for the code that continues writing. It's discarded afterwards, because the change can
	-- fail.
	if database.active_change then
		database:flush()
		local snapshot = { object_list = self, previous_objects = self.visible_objects, previous_sort_field_number = self.sort_field_number, previous_job = self.build_job, previous_version = self.change_log_version, was_partial = self.is_partial }
		--: is(snapshot, ObjectListSnapshot)
		lists.snapshots_before_change[#lists.snapshots_before_change + 1] = snapshot
		self.is_partial = false
		start_job(self)
		-- A step can replace the job.
		local job, is_over = self.build_job, false
		while job and not is_over do
			is_over = job.step()
			job = self.build_job
		end
		if job then self.visible_objects, self.sort_field_number = job.built_list, job.sort_field_number end
		self.build_job, self.change_log_version, self.is_partial = nil, -1, false
		return
	end
	if self.change_log_version < 0 then
		local deferred_objects = {}
		--: is(deferred_objects, Map(Number, Boolean))
		self.visible_objects, self.is_partial, self.change_log_version, self.deferred_objects = create_number_list(lists.memory), true, version, deferred_objects
		start_job(self)
		local job = self.build_job
		if job then self.visible_objects, self.sort_field_number = job.built_list, job.sort_field_number end
		return run_initial_steps(self)
	end
	local is_outdated = false
	if self.change_log_version ~= version then
		if self.at_change then
			-- A list of the past only has to be rebuilt for a limited store, because which objects belong to that can have changed.
			is_outdated = self.query.root_object_id ~= nil
		else
			local changed_objects = list_changed_objects(self, self.change_log_version)
			if not changed_objects then
				-- Shows the objects found so far until the new list is complete.
				if self.is_partial then self.is_partial, self.build_job = false, nil end
				is_outdated = true
			elseif self.is_partial then
				-- Added again by finish_job. A reader may have read them already, and would get them a second time at another position.
				remove_objects(self.visible_objects, changed_objects, 0)
				for object_number in pairs(changed_objects) do self.deferred_objects[object_number] = true end
			else
				-- Uses the current order of the list, even if the changed objects have not been sorted by the requested field yet.
				is_outdated = not update_changed_objects(self, changed_objects)
				request_sorting(self)
			end
		end
		self.change_log_version = version
	end
	if self.build_job or not is_outdated and is_up_to_date(self) then return end
	local _, sort_field_number = request_sorting(self)
	if is_outdated or sort_field_number ~= self.sort_field_number then
		start_job(self)
		run_initial_steps(self)
	end
end

local function create_list(lists, query, base_list, change_number)
	--: is(lists, ObjectLists)
	--: is(query, ObjectQuery)
	--: is(base_list, Optional(ObjectList))
	--: is(change_number, Optional(Number))
	--: returns(ObjectList)
	lists.created_list_count = lists.created_list_count + 1
	-- visible_objects: While is_partial, the same list as the job's built_list.
	-- change_log_version: The version of the change log that visible_objects reflects, or -1 if it hasn't been built.
	-- deferred_objects: Changed while is_partial, and left out until the list is complete.
	local deferred_objects = {}
	--: is(deferred_objects, Map(Number, Boolean))
	local self = setmetatable({ object_lists = lists, query = query, base_list = base_list, at_change = change_number, change_log_key = "list/" .. lists.created_list_count, visible_objects = create_number_list(lists.memory), sort_field_number = 0,
		change_log_version = -1, build_job = nil, is_partial = false, deferred_objects = deferred_objects, notified_at_ms = 0 }, ObjectList)
	--: is(self.build_job, Optional(ListBuildJob))
	return self
end

-- Returns the list of all objects of a type, which other lists are built from.
function get_base_list(lists, query)
	--: is(lists, ObjectLists)
	--: is(query, ObjectQuery)
	--: returns(ObjectList)
	local type_names, database = query.object_type_names, lists.store_database
	local cache_key = table.concat(type_names or {}, "\1") .. "\0" .. (query.sort_field or "")
	for i, cached_list in ipairs(lists.cached_base_lists) do
		if cached_list.cache_key == cache_key then
			table.insert(lists.cached_base_lists, 1, (table.remove(lists.cached_base_lists, i)))
			return cached_list.object_list
		end
	end
	local base_query = { object_type_names = type_names, sort_field = query.sort_field, links = {}, includes_parts = false, indexed_conditions = {}, has_unindexed_conditions = false, root_object_id = nil,
		create_match_step_function = function(object_number, change_number)
			local type_number = database:get_object_type(object_number, change_number)
			local is_of_queried_type = not type_names
			for _, type_name in ipairs(type_names or {}) do is_of_queried_type = is_of_queried_type or type_number ~= 0 and type_number == database:find_name_number(type_name) end
			local is_match = not database:is_deleted(object_number, change_number) and is_of_queried_type and database:had_statements(object_number, change_number)
			return function() return is_match end
		end, object_meets_requirement = function() return true end, is_object_accessible = function() return true end }
	--: is(base_query, ObjectQuery)
	local cached_list = { cache_key = cache_key, object_list = create_list(lists, base_query, nil, nil) }
	--: is(cached_list, NamedObjectList)
	table.insert(lists.cached_base_lists, 1, cached_list)
	lists.cached_base_lists[MAX_CACHED_BASE_LISTS + 1] = nil
	return cached_list.object_list
end

local function create_query_result(self)
	--: is(self, ObjectList)
	--: returns(QueryResult)
	local lists, database = self.object_lists, self.object_lists.store_database
	local function refresh_for_reading()
		database.changes:record_read("*")
		database.changes:record_read(self.change_log_key)
		lists.query_count = lists.query_count + 1
		lists.last_query_by_list[self] = lists.query_count
		self:refresh()
		if not is_up_to_date(self) then lists.schedule_processing() end
	end
	local function get_sort_key(object_number)
		--: is(object_number, Number)
		--: returns(sqlite_database.SqliteValue)
		return database:get_sort_key(object_number, self.sort_field_number, self.at_change)
	end
	local list = { count_items = function()
			refresh_for_reading()
			return self.visible_objects.count
		end, find_key_at = function(i)
			refresh_for_reading()
			if i < 1 or i > self.visible_objects.count then return nil end
			return database:get_object_id(self.visible_objects.object_numbers:get(i - 1))
		end, find_index_of = function(id)
			refresh_for_reading()
			local object_number = database:find_object_number(id)
			local can_reach = object_number ~= nil and self.query.is_object_accessible(object_number)
			local object_numbers = self.visible_objects.object_numbers
			if can_reach then for i = 0, self.visible_objects.count - 1 do if object_numbers:get(i) == object_number then return i + 1, true end end end
			-- Its position isn't known yet. The same result for inaccessible objects, so that it doesn't reveal that they exist.
			if self.is_partial then return nil, false end
			if not object_number or not can_reach then return 1, false end
			return insertion_index_of(self.visible_objects, { object_number = object_number, sort_key = get_sort_key(object_number) }, get_sort_key) + 1, false
		end, get_name = function(id)
			refresh_for_reading()
			local object_number = database:find_object_number(id)
			if not object_number or not self.query.is_object_accessible(object_number) then return "" end
			local sort_key = get_sort_key(object_number)
			return type(sort_key) == "string" and sort_key or type(sort_key) == "number" and tostring(sort_key) or ""
		end, is_complete = function()
			refresh_for_reading()
			return is_up_to_date(self)
		end, ids = function()
			refresh_for_reading()
			return database:list_object_ids(self.visible_objects.object_numbers, self.visible_objects.count)
		end }
	--: is(list, QueryResult)
	return list
end

function ObjectLists:get_object_list(query)
	--: is(query, ObjectQuery)
	--: returns(ObjectList)
	if query.root_object_id then return create_list(self, query, nil, nil) end
	local base_list = get_base_list(self, query)
	if #query.indexed_conditions + #query.links == 0 and not query.has_unindexed_conditions then return base_list end
	return create_list(self, query, base_list, nil)
end

function ObjectLists:find_objects(query)
	--: is(query, ObjectQuery)
	--: returns(QueryResult)
	return create_query_result(self:get_object_list(query))
end

-- Returns the matches as they were after a change.
function ObjectLists:find_past_objects(query, change_number)
	--: is(query, ObjectQuery)
	--: is(change_number, Number)
	--: returns(QueryResult)
	return create_query_result(create_list(self, query, self:get_object_list(query), change_number))
end

-- Restores the lists that were read during a change, because it can be suspended or fail. They then follow its changes like any other list.
function ObjectLists:restore_lists_after_change()
	--: returns()
	for i = #self.snapshots_before_change, 1, -1 do
		local snapshot = self.snapshots_before_change[i]
		if snapshot then
			local object_list = snapshot.object_list
			object_list.visible_objects, object_list.sort_field_number, object_list.build_job, object_list.change_log_version, object_list.is_partial = snapshot.previous_objects, snapshot.previous_sort_field_number, snapshot.previous_job, snapshot.previous_version, snapshot.was_partial
		end
	end
	if self.snapshots_before_change[1] then
		local no_snapshots = {}
		--: is(no_snapshots, List(ObjectListSnapshot))
		self.snapshots_before_change = no_snapshots
	end
end

-- Continues building lists for about the given time, at least one step, the most recently read list first. Returns whether there is more to
-- do.
function ObjectLists:process_pending_work(duration_ms)
	--: is(duration_ms, Number)
	--: returns(Boolean)
	local start_ms = self.now_ms()
	-- Refreshes all incomplete lists each time, because what they waited for may have been done.
	local incomplete_lists = {}
	--: is(incomplete_lists, List(ObjectList))
	for object_list in pairs(self.last_query_by_list) do if not is_up_to_date(object_list) then incomplete_lists[#incomplete_lists + 1] = object_list end end
	for _, object_list in ipairs(incomplete_lists) do object_list:refresh() end
	repeat
		local most_recent_list, most_recent_query = nil, -1
		--: is(most_recent_list, Optional(ObjectList))
		for object_list, query_number in pairs(self.last_query_by_list) do if object_list.build_job and query_number > most_recent_query then most_recent_list, most_recent_query = object_list, query_number end end
		if not most_recent_list then return false end
		most_recent_list:refresh()
		most_recent_list:run_build_step()
	until self.now_ms() - start_ms >= duration_ms
	return true
end

return M
