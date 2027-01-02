-- Results of asynchronous operations. A function that takes a ResultCallback returns at once and calls it exactly once, later, from the
-- event loop. docs/interfaces.md, "Results", has the rules for interfaces.
local M = {}

-- Result.discriminator:
--   "done": it happened; value is the result
--   "failed": it didn't happen, and retrying won't help. Interfaces say where it can have happened partly
--   "not now": it didn't happen, but can work later
--   "unclear": it's unknown whether it happened, so a retry could do it twice
--   "stopped": it didn't happen, because the caller canceled it in time
-- error_message: a reason for the user
--: function Success(T) return { discriminator = "done", value = T } end
--: Failed = { discriminator = "failed", error_message = String }
-- retry_after_ms: Delay before a retry, or nil if unknown.
--: Unavailable = { discriminator = "not now", error_message = String, retry_after_ms = Optional(Number) }
--: UnknownOutcome = { discriminator = "unclear", error_message = String }
--: Canceled = { discriminator = "stopped" }
--: ErrorResult = OneOf(Failed, Unavailable, UnknownOutcome, Canceled)
--: function Result(T) return OneOf(Success(T), Failed, Unavailable, UnknownOutcome, Canceled) end
--: function ResultCallback(T) return Function({ Result(T) }, {}) end
-- total: nil if unknown.
--: Progress = { completed_count = Number, total_count = Optional(Number), unit = OneOf("bytes", "files", "pages", "versions", "pictures", "rows", "seconds") }
-- cancel(): Requests an end. The ResultCallback is still called, usually with "stopped", but any result is possible.
-- subscribe_to_progress(callback): Reports progress from then on. nil if no progress is known.
local Operation = {} --: is_interface(Operation)
function Operation.cancel()
	--: returns()
end
Operation.subscribe_to_progress = {} --: is_interface_field(Operation.subscribe_to_progress, Optional(Function({ Function({ Progress }, {}) }, {})))
-- Something that a successful operation couldn't keep or read.
-- content: User-written text that identifies it. It must not be repeated in lost_item_description or reason, so that logs can omit it.
-- changes_missing_since_unix_seconds: Only changes since then can be missing.
-- recognized_cause: For losses that callers react to. "unlisted folder": A folder couldn't be listed; identifying_content is its path.
--   "unsearched contents": Files were only searched by name. "uncopied file": A file wasn't copied; identifying_content is its path. nil for
--   all others.
--: DataLoss = { recognized_cause = Optional(OneOf("unlisted folder", "unsearched contents", "uncopied file")), lost_item_description = String, identifying_content = Optional(Content(String)), reason = String, changes_missing_since_unix_seconds = Optional(Number) }
--: function WithDataLosses(T) return { value = T, data_losses = List(DataLoss) } end
-- The functions from Content to Key mark types in annotations. The type checker treats each as its argument.
-- lua/web/codecs_from_annotations reads them, but not those on functions, whose effects it takes from InterfaceFunctionEffects.

-- Written or made by a user. Logs omit it unless asked for it. Names aren't content.
--: function Content(T) return T end
-- Never logged and never cached.
--: function Confidential(T) return T end
-- Changes nothing observable. Implies Idempotent, excludes Destructive. Functions without a mark count as neither read-only nor idempotent.
--: function ReadOnly(F) return F end
-- ReadOnly, and the result depends only on the arguments and the object, so it can be cached forever.
--: function ImmutableResult(F) return F end
-- Repeating it has the same effect as doing it once, also if the repetition fails.
--: function Idempotent(F) return F end
-- Destroys something that the interface can't restore.
--: function Destructive(F) return F end
-- The same for the functions of interfaces that are declared as code (docs/types.md, "Interfaces"), by the member. Fields that are left out say that it isn't known.
--: InterfaceFunctionEffects = {
--:   changes_nothing_observable = Optional(True), always_returns_same_result = Optional(True), is_safe_to_repeat = Optional(True), destroys_irrecoverably = Optional(True),
--: }
-- Identifies an item among its siblings; stable and unique there.
--: function Key(T) return T end
-- The answer to "needs login".
--: Credentials = { user_name = String, password = Confidential(String) }
-- One part of a long list, in the order of the list.
-- data_losses: Items that exist or may exist but can't be read.
-- list_more: Fetches the next part. nil in the last one.
--: function ListPage(T) return { items = List(T), data_losses = List(DataLoss), list_more = Optional(Function({ ResultCallback(ListPage(T)) }, { Operation })) } end
--: function ContentWriter(T) return { write = Function({ Content(String), ResultCallback(NoValue) }, { Operation }), finish = Function({ ResultCallback(T) }, { Operation }), cancel = Function({ ResultCallback(NoValue) }, { Operation }) } end
-- can_have_missed_events: Whether events may have been missed since the interruption.
--: SubscriptionStart = { can_have_missed_events = Boolean }
-- The beginning and the interruption of a subscription as values, for events that are sent or logged.
--: SubscriptionStarted = { discriminator = "started", can_have_missed_events = Boolean }
--: extends(SubscriptionStarted, SubscriptionStart)
--: SubscriptionInterrupted = { discriminator = "interrupted", error_message = String }
-- on_started: Called when listening begins, and again after each interruption.
-- on_interrupted: Called with the reason when nothing can be received for now. Listening resumes by itself.
--: function EventListener(T) return { on_event = Function({ T }, {}), on_interrupted = Function({ String }, {}), on_started = Function({ SubscriptionStart }, {}) } end
-- The value of an operation that succeeds without a result.
--: NoValue = {}
local EventLoop = {} --: is_interface(EventLoop)
function EventLoop.now_ms()
	--: returns(Number)
end
function EventLoop.schedule(handler, time_ms)
	--: is(handler, Function({}, {})); is(time_ms, Optional(Number))
	--: returns()
end
-- Runs calculate(yield) without blocking the event loop. calculate calls yield() at least every few milliseconds. If it raises an error, the
-- operation fails.
--: RunInSlices = Function({ Function({ Function({}, {}) }, {}), ResultCallback(NoValue) }, { Operation })
--: SlicedComputationDependency = { run_computation_in_slices = RunInSlices }
--: is_data_type(SlicedComputationDependency)
-- random_bytes(count): From a source that can't be predicted.
local EventLoopWithRandom = {} --: is_interface(EventLoopWithRandom)
EventLoopWithRandom.now_ms = EventLoop.now_ms
EventLoopWithRandom.schedule = EventLoop.schedule
function EventLoopWithRandom.random_bytes(byte_count)
	--: is(byte_count, Number)
	--: returns(String)
end
--: extends(EventLoopWithRandom, EventLoop)
-- Several operations, one after another, as one Operation.
-- set_current_operation(operation): Sets the one that cancel() reaches. Cancels it at once if the sequence was canceled before.
local OperationSequence = {} --: is_interface(OperationSequence)
function OperationSequence.set_current_operation(current_operation)
	--: is(current_operation, Operation)
	--: returns()
end
OperationSequence.operation = {} --: is_interface_field(OperationSequence.operation, Operation)
function OperationSequence.is_canceled()
	--: returns(Boolean)
end
local OperationSequenceWithProgress = {} --: is_interface(OperationSequenceWithProgress)
OperationSequenceWithProgress.set_current_operation = OperationSequence.set_current_operation
OperationSequenceWithProgress.operation = OperationSequence.operation
OperationSequenceWithProgress.is_canceled = OperationSequence.is_canceled
function OperationSequenceWithProgress.report_progress(progress)
	--: is(progress, Progress)
	--: returns()
end
--: extends(OperationSequenceWithProgress, OperationSequence)

M.success_without_value = { discriminator = "done", value = {} } --: is(M.success_without_value, Success(NoValue))

function M.success(value)
	--: is(value, T)
	--: returns(Success(T))
	return { discriminator = "done", value = value }
end
function M.success_with_list_page(items, list_more, data_losses)
	--: is(data_losses, Optional(List(DataLoss)))
	--: is(items, List(T)); is(list_more, Optional(Function({ ResultCallback(ListPage(T)) }, { Operation })))
	--: returns(Success(ListPage(T)))
	local list_page = { items = items, data_losses = data_losses or {}, list_more = list_more } --: is(list_page, ListPage(T))
	return { discriminator = "done", value = list_page }
end
-- The first page of a list that is all in memory. The other pages are delivered through the event loop as they are asked for.
-- data_losses_of_first_page: the other pages have none.
function M.success_with_first_page_of_list(event_loop, all_items, page_size, data_losses_of_first_page)
	--: is(event_loop, EventLoop); is(all_items, List(T)); is(page_size, Number); is(data_losses_of_first_page, List(DataLoss))
	--: returns(Success(ListPage(T)))
	local function create_page(first_index, data_losses)
		--: is(first_index, Number); is(data_losses, List(DataLoss))
		--: returns(Success(ListPage(T)))
		local items = {} --: is(items, List(T))
		for i = first_index, math.min(first_index + page_size - 1, #all_items) do items[#items + 1] = all_items[i] end
		local list_more = nil --: is(list_more, Optional(Function({ ResultCallback(ListPage(T)) }, { Operation })))
		if first_index + page_size <= #all_items then list_more = function(callback) return M.deliver_later(event_loop, callback, create_page(first_index + page_size, {})) end end
		return M.success_with_list_page(items, list_more, data_losses)
	end
	return create_page(1, data_losses_of_first_page)
end
function M.success_with_data_losses(value, data_losses)
	--: is(data_losses, List(DataLoss))
	--: is(value, T)
	--: returns(Success(WithDataLosses(T)))
	local value_with_data_losses = { value = value, data_losses = data_losses } --: is(value_with_data_losses, WithDataLosses(T))
	return { discriminator = "done", value = value_with_data_losses }
end
function M.failed(error_message)
	--: is(error_message, String)
	--: returns(Failed)
	return { discriminator = "failed", error_message = error_message }
end

-- Returns the reason for the user.
function M.error_message_from_result(error_result)
	--: is(error_result, ErrorResult)
	--: returns(String)
	if error_result.discriminator == "stopped" then return "it was stopped" end
	return error_result.error_message
end

-- Returns an Operation that delivers the result after this call has returned. cancel() delivers the same result at once.
function M.deliver_later(event_loop, callback, result)
	--: is(event_loop, EventLoop)
	--: is(callback, ResultCallback(T)); is(result, Result(T))
	--: returns(Operation)
	local is_delivered = false
	local function deliver()
		if is_delivered then return end
		is_delivered = true
		callback(result)
	end
	event_loop.schedule(deliver, event_loop.now_ms())
	return { cancel = deliver }
end

function M.create_operation_sequence()
	--: returns(OperationSequence)
	local current_operation, is_canceled = nil, false
	--: is(current_operation, Optional(Operation))
	return { set_current_operation = function(operation)
		current_operation = operation
		if is_canceled then operation.cancel() end
	end, is_canceled = function() return is_canceled end, operation = { cancel = function()
		is_canceled = true
		local operation_to_cancel = current_operation
		if operation_to_cancel then operation_to_cancel.cancel() end
	end } }
end

function M.create_operation_sequence_with_progress()
	--: returns(OperationSequenceWithProgress)
	local operation_sequence, progress_callbacks = M.create_operation_sequence(), {}
	--: is(progress_callbacks, List(Function({ Progress }, {})))
	return { set_current_operation = operation_sequence.set_current_operation, is_canceled = operation_sequence.is_canceled, operation = { cancel = operation_sequence.operation.cancel, subscribe_to_progress = function(callback) progress_callbacks[#progress_callbacks + 1] = callback end },
		report_progress = function(progress) for _, callback in ipairs(progress_callbacks) do callback(progress) end end }
end

-- Fetches all parts of a list and delivers them as one, with all their data losses.
function M.list_all_with_data_losses(list, callback)
	--: is(list, Function({ ResultCallback(ListPage(T)) }, { Operation })); is(callback, ResultCallback(WithDataLosses(List(T))))
	--: returns(Operation)
	local operation_sequence, items, data_losses = M.create_operation_sequence(), {}, {}
	--: is(items, List(T)); is(data_losses, List(DataLoss))
	local function on_list_page(result)
		--: is(result, Result(ListPage(T)))
		if result.discriminator ~= "done" then return callback(result) end
		for _, item in ipairs(result.value.items) do items[#items + 1] = item end
		for _, data_loss in ipairs(result.value.data_losses) do data_losses[#data_losses + 1] = data_loss end
		local list_more = result.value.list_more
		if list_more then operation_sequence.set_current_operation(list_more(on_list_page)) else callback(M.success_with_data_losses(items, data_losses)) end
	end
	--: is(on_list_page, ResultCallback(ListPage(T)))
	operation_sequence.set_current_operation(list(on_list_page))
	return operation_sequence.operation
end
-- Like list_all_with_data_losses, but ignores the data losses.
function M.list_all_ignoring_data_losses(list, callback)
	--: is(list, Function({ ResultCallback(ListPage(T)) }, { Operation })); is(callback, ResultCallback(List(T)))
	--: returns(Operation)
	return M.list_all_with_data_losses(list, function(result) if result.discriminator == "done" then callback({ discriminator = "done", value = result.value.value }) else callback(result) end end)
end

-- Returns a listener that passes events on to the given one, but drops repeated on_started calls, repeated on_interrupted calls with the
-- same message, and events that come while interrupted.
function M.create_order_enforcing_listener(listener)
	--: is(listener, EventListener(T))
	--: returns(EventListener(T))
	local is_receiving, last_error_message = false, nil
	--: is(last_error_message, Optional(String))
	return { on_started = function(subscription_start)
		if is_receiving then return end
		is_receiving, last_error_message = true, nil
		listener.on_started(subscription_start)
	end, on_event = function(value) if is_receiving then listener.on_event(value) end end, on_interrupted = function(error_message)
		if error_message == last_error_message then return end
		is_receiving, last_error_message = false, error_message
		listener.on_interrupted(error_message)
	end }
end

M.Operation = Operation
M.EventLoop = EventLoop
M.EventLoopWithRandom = EventLoopWithRandom
M.OperationSequence = OperationSequence
M.OperationSequenceWithProgress = OperationSequenceWithProgress
return M
