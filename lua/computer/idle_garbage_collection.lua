-- Frees unused memory while the program has nothing else to do.
local M = {}

-- LuaJIT's garbage collector, provided by platform.lua.
-- run_step(): Runs the smallest step, which takes some microseconds. Returns whether it completed a collection.
-- get_completed_collection_count(): Includes the collections that LuaJIT runs by itself during allocations.
-- set_pause(percent): Sets how much memory may be in use when the next collection starts, relative to the end of the previous one. 200
--   means twice as much.
-- set_automatic_collection_threshold(memory_kb): LuaJIT itself doesn't start or continue a collection below this until the end of the next collection.
-- discard_compiled_code(): The code is compiled again when it's needed.
--: LuaCollector = { get_memory_kb = Function({}, { Number }), run_step = Function({}, { Boolean }), get_completed_collection_count = Function({}, { Number }), collect_fully = Function({}, {}), set_pause = Function({ Number }, {}), set_automatic_collection_threshold = Function({ Number }, {}), discard_compiled_code = Function({}, {}) }

-- Decides when memory is freed. The loop that waits for events calls it.
local GarbageCollectionScheduler = {} --: is_interface(GarbageCollectionScheduler)
-- The user has done something. Memory is freed in the next pause.
function GarbageCollectionScheduler.record_user_activity()
	--: returns()
end
-- Something large isn't needed anymore, such as the content of a closed window. should_discard_compiled_code: whether functions referred to it, because compiled code
-- refers to the functions that it was compiled for. Compiling again costs processor time.
function GarbageCollectionScheduler.request_memory_release(should_discard_compiled_code)
	--: is(should_discard_compiled_code, Boolean)
	--: returns()
end
-- Call this before each wait for events with its maximum duration, -1 if it's unlimited. Frees memory for a few milliseconds if it's time for that. Returns how long to
-- wait at most before the next call.
function GarbageCollectionScheduler.collect_garbage_before_waiting(max_wait_ms)
	--: is(max_wait_ms, Number)
	--: returns(Number)
end

local GarbageCollectionSchedulerHolder = {} --: is_interface(GarbageCollectionSchedulerHolder)
GarbageCollectionSchedulerHolder.garbage_collection_scheduler = {} --: is_interface_field(GarbageCollectionSchedulerHolder.garbage_collection_scheduler, GarbageCollectionScheduler)

local IdleGarbageCollection = {} --: is_interface(IdleGarbageCollection)
IdleGarbageCollection.garbage_collection_scheduler = GarbageCollectionSchedulerHolder.garbage_collection_scheduler
--: extends(IdleGarbageCollection, GarbageCollectionSchedulerHolder)
-- Returns whether a collection was completed.
function IdleGarbageCollection.collect_garbage_for_ms(collection_duration_ms)
	--: is(collection_duration_ms, Number)
	--: returns(Boolean)
end
-- For work that produces a lot of garbage.
function IdleGarbageCollection.set_frequent_garbage_collection(is_garbage_collection_frequent)
	--: is(is_garbage_collection_frequent, Boolean)
	--: returns()
end

-- This much garbage is tolerated in a pause. LuaJIT only collects while it allocates, so an idle program would keep the memory of a closed text or a
-- finished copy, which can be hundreds of MB.
local MAX_IDLE_GARBAGE_KB = 32768
-- If there is no pause, such as during a film, garbage is collected between frames when memory has grown by this much. LuaJIT by itself only begins when memory has doubled, and pixels count.
-- The duration of a collection depends on the number of objects and not on their size, so collecting more often costs little if images are most of the memory.
-- With less memory in use, it's collected when memory has doubled, as LuaJIT does.
local MAX_BUSY_GARBAGE_KB = 65536
-- LuaJIT's own collections run during frames, and a large picture that is allocated during a collection makes its next step collect as much as was allocated, which can take 40 ms.
-- So LuaJIT only collects by itself if there is this much more garbage, because the steps between frames are too few. The limit is low because LuaJIT's allocator can't return
-- the memory of freed objects to the system while others lie between them: the process keeps much of its highest use.
-- It has to be more than a large picture, which can take 40 MB.
local ADDITIONAL_GARBAGE_BEFORE_AUTOMATIC_COLLECTION_KB = 65536
-- Without events for IDLE_COLLECTION_DELAY_MS, there is a pause.
local IDLE_COLLECTION_DELAY_MS, COLLECTION_STEP_MS = 400, 3
-- How long after a release its memory is freed a second time. The work that a closed window has started only ends at its next step and keeps its data until then.
local SECOND_COLLECTION_DELAY_MS = 2000
-- DEFAULT_PAUSE_PERCENT is LuaJIT's default.
local DEFAULT_PAUSE_PERCENT, FREQUENT_PAUSE_PERCENT = 200, 125

-- on_garbage_collected(): Called after each collection of the scheduler, when weak_map() no longer contains what was collected.
function M.create_idle_garbage_collection(collector, now_ms, on_garbage_collected)
	--: is(collector, LuaCollector); is(now_ms, Function({}, { Number })); is(on_garbage_collected, Function({}, {}))
	--: returns(IdleGarbageCollection)
	-- The least memory since the last collection, as LuaJIT also collects by itself. 0 before the first one.
	local min_memory_kb, is_collection_frequent = 0, false
	-- What was in use after compiled code was discarded and everything was collected, or less if it was less later. Compiled code keeps only what is in use beyond that.
	local memory_after_compiled_code_discard_kb = MAX_IDLE_GARBAGE_KB
	-- A collection doesn't free what is allocated between its steps. memory_after_last_step_kb: nil if no collection is in progress.
	local memory_after_last_step_kb, allocated_during_collection_kb = nil, 0 --: is(memory_after_last_step_kb, Optional(Number))
	local last_recorded_collection_count = collector.get_completed_collection_count()
	local function calculate_busy_garbage_limit_kb()
		--: returns(Number)
		-- Nothing was collected yet.
		if min_memory_kb == 0 then return MAX_BUSY_GARBAGE_KB end
		return math.min(MAX_BUSY_GARBAGE_KB, math.max(MAX_IDLE_GARBAGE_KB, min_memory_kb))
	end
	local function postpone_automatic_collection()
		--: returns()
		if not is_collection_frequent then collector.set_automatic_collection_threshold(min_memory_kb + calculate_busy_garbage_limit_kb() + ADDITIONAL_GARBAGE_BEFORE_AUTOMATIC_COLLECTION_KB) end
	end
	-- Returns whether LuaJIT itself has completed a collection since the last call. Without this, memory in use could grow beyond the threshold for LuaJIT's own collections,
	-- and LuaJIT would start the next one right after each.
	local function record_automatic_collection()
		--: returns(Boolean)
		local collection_count = collector.get_completed_collection_count()
		if collection_count == last_recorded_collection_count then return false end
		last_recorded_collection_count, min_memory_kb = collection_count, collector.get_memory_kb()
		memory_after_last_step_kb, allocated_during_collection_kb = nil, 0
		postpone_automatic_collection()
		return true
	end
	-- Can take longer than duration_ms, because the end of the mark phase can't be divided into steps.
	local function collect_garbage_for_ms(duration_ms)
		--: is(duration_ms, Number)
		--: returns(Boolean)
		record_automatic_collection()
		local previous_memory_kb = memory_after_last_step_kb
		if previous_memory_kb then allocated_during_collection_kb = allocated_during_collection_kb + math.max(0, collector.get_memory_kb() - previous_memory_kb) end
		local until_ms = now_ms() + duration_ms
		repeat
			if collector.run_step() then
				-- Otherwise each collection would raise the limit for the next one.
				min_memory_kb = math.max(1, collector.get_memory_kb() - allocated_during_collection_kb)
				memory_after_last_step_kb, allocated_during_collection_kb = nil, 0
				last_recorded_collection_count = collector.get_completed_collection_count()
				return true
			end
		until now_ms() >= until_ms
		memory_after_last_step_kb = collector.get_memory_kb()
		postpone_automatic_collection()
		return false
	end

	-- Returns nil if there is little to free, or otherwise a function that continues the collection for a number of milliseconds and returns whether it's complete.
	local function create_idle_collector(was_release_requested, should_discard_compiled_code)
		--: is(was_release_requested, Boolean); is(should_discard_compiled_code, Boolean)
		--: returns(Optional(Function({ Number }, { Boolean })))
		local memory_kb = collector.get_memory_kb()
		if memory_kb - (was_release_requested and 0 or min_memory_kb) < MAX_IDLE_GARBAGE_KB then return nil end
		-- The first pass may have started long ago. Only the next one finds objects that have become garbage since.
		local pass_count, has_flushed = 0, false
		return function(duration_ms)
			if not collect_garbage_for_ms(duration_ms) then return false end
			local previous_memory_kb = memory_kb
			pass_count, memory_kb = pass_count + 1, collector.get_memory_kb()
			-- LuaJIT's buffer for concatenated strings, which is as long as the longest one, only shrinks by half with each collection.
			if pass_count < 2 or previous_memory_kb - memory_kb >= MAX_IDLE_GARBAGE_KB / 8 then return false end
			-- Compiling again makes the next windows open later, so it has to be worth it.
			if should_discard_compiled_code and not has_flushed and memory_kb - memory_after_compiled_code_discard_kb > MAX_IDLE_GARBAGE_KB then
				collector.discard_compiled_code()
				pass_count, has_flushed = 0, true
				return false
			end
			memory_after_compiled_code_discard_kb = has_flushed and memory_kb or math.min(memory_after_compiled_code_discard_kb, memory_kb)
			return true
		end
	end

	-- is_clean: whether memory was freed since the last activity. continue_idle_collection: nil if none is in progress. is_busy_collection_running: between frames.
	local continue_idle_collection = nil --: is(continue_idle_collection, Optional(Function({ Number }, { Boolean })))
	local is_busy_collection_running, was_release_requested, is_code_discard_requested, is_clean = false, false, false, true
	local last_activity_ms, second_collection_ms = now_ms(), nil --: is(second_collection_ms, Optional(Number))
	local function collect_garbage_above_limit_for_ms(duration_ms)
		--: is(duration_ms, Number)
		--: returns()
		if not is_busy_collection_running and collector.get_memory_kb() - min_memory_kb < calculate_busy_garbage_limit_kb() then return end
		is_busy_collection_running = not collect_garbage_for_ms(duration_ms)
		if not is_busy_collection_running then on_garbage_collected() end
	end
	local garbage_collection_scheduler = { record_user_activity = function() last_activity_ms, is_clean = now_ms(), false end, request_memory_release = function(should_discard_compiled_code)
		was_release_requested, is_code_discard_requested, is_clean = true, is_code_discard_requested or should_discard_compiled_code, false
	end,
		collect_garbage_before_waiting = function(max_wait_ms)
			if record_automatic_collection() then is_busy_collection_running = false end
			if max_wait_ms == 0 then
				-- Work is waiting, such as making previews, and it can go on for seconds.
				collect_garbage_above_limit_for_ms(COLLECTION_STEP_MS)
				return 0
			end
			local start_ms, memory_kb = now_ms(), collector.get_memory_kb()
			if memory_kb < min_memory_kb then min_memory_kb = memory_kb end
			postpone_automatic_collection()
			local function limit_wait(limit_ms)
				--: is(limit_ms, Number)
				--: returns(Number)
				return max_wait_ms < 0 and limit_ms or math.min(max_wait_ms, limit_ms)
			end
			-- Timers and answers of other processes leave garbage without any activity of the user.
			if memory_kb - min_memory_kb >= MAX_IDLE_GARBAGE_KB and not continue_idle_collection and (max_wait_ms < 0 or max_wait_ms >= IDLE_COLLECTION_DELAY_MS) then is_clean = false end
			local collection_deadline_ms = second_collection_ms
			if not is_clean then collection_deadline_ms = last_activity_ms + IDLE_COLLECTION_DELAY_MS end
			if collection_deadline_ms and start_ms >= collection_deadline_ms then
				local is_second_collection_due = second_collection_ms ~= nil and start_ms >= second_collection_ms
				continue_idle_collection = create_idle_collector(was_release_requested or is_second_collection_due, is_code_discard_requested)
				if was_release_requested then second_collection_ms = start_ms + SECOND_COLLECTION_DELAY_MS elseif is_second_collection_due then second_collection_ms = nil end
				was_release_requested, is_code_discard_requested, is_clean, collection_deadline_ms = false, false, true, second_collection_ms
			end
			if continue_idle_collection then
				if not continue_idle_collection(COLLECTION_STEP_MS) then return 0 end
				continue_idle_collection, is_busy_collection_running = nil, false
				on_garbage_collected()
			else
				-- At most half of the remaining time, so that the next frame isn't late.
				collect_garbage_above_limit_for_ms(max_wait_ms < 0 and COLLECTION_STEP_MS or math.min(COLLECTION_STEP_MS, max_wait_ms / 2))
				if max_wait_ms > 0 then max_wait_ms = math.max(0, math.ceil(max_wait_ms - (now_ms() - start_ms))) end
				if is_busy_collection_running then return limit_wait(COLLECTION_STEP_MS) end
			end
			return collection_deadline_ms and limit_wait(math.max(0, math.ceil(collection_deadline_ms - now_ms()))) or max_wait_ms
		end } --: is(garbage_collection_scheduler, GarbageCollectionScheduler)
	return { collect_garbage_for_ms = collect_garbage_for_ms, garbage_collection_scheduler = garbage_collection_scheduler, set_frequent_garbage_collection = function(is_frequent)
		is_collection_frequent = is_frequent
		collector.set_pause(is_frequent and FREQUENT_PAUSE_PERCENT or DEFAULT_PAUSE_PERCENT)
		-- The new pause only applies after the end of a collection.
		if is_frequent then collector.collect_fully() end
	end }
end

M.GarbageCollectionScheduler, M.GarbageCollectionSchedulerHolder, M.IdleGarbageCollection = GarbageCollectionScheduler, GarbageCollectionSchedulerHolder, IdleGarbageCollection

return M
