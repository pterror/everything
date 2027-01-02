-- What a program sees of a store. docs/store.md has the guarantees and what can't be changed later.
--
-- open(options) returns a StoreManager, or nil and an error message. object_store.open_store opens a store with a worker process and calls
-- process_pending_work itself.
--
-- No function here takes longer than a moment, so a window can call all of them. What takes longer continues in process_pending_work: lists
-- of very many objects, very large changes, and changes while another process writes. Without a worker process, it also indexes and sorts
-- objects and syncs to the disk.
--
-- Each handed-out value is a record of functions that gives access to nothing else, because no field contains the store. Whoever gets one
-- can use all of it, so hand out the one with the least access:
--   StoreManager: Everything. Only it determines who the author is.
--   Store: All objects, or one object and its descendants (create_limited_store), always as the same author.
--   StoredObject: Reads and changes one object, its history, and all that it links to. Of the objects that link to it, only its children.
--   ObjectSnapshot: Reads an object as it is or was. Its links lead to snapshots too.
local c_sqlite = require("c.sqlite")
local content_files = require("object_store.content_files")
local query_results = require("object_store.query_results")
local search_folding = require("unicode.search_folding")
local hash = require("web.hash")
local store_database = require("object_store.store_database")
local memories = require("bind.memory")
local record_encoding = require("object_store.record_encoding")
local property = require("search.property")

local M = {}

-- program: The name of the program, "" for the user. version: Of the program and of whatever else determines what it writes, such as a
-- model.
--: Author = { program = String, version = String }
-- The parts of a description. A ValueReference stands for the value of a field before or after the change, and comes from
-- describe_value_before and describe_value_after of an object. It's looked up when the description is read, so erased values disappear from
-- descriptions too. A value written into a String doesn't.
--: ValueReference = { object_id = String, referenced_field = String, is_after_change = Boolean }
--: DescriptionPart = OneOf(String, ValueReference)
-- What one handed-out record can access. root_id: The object that a limited store is about. as_of_change: The change after which the state
-- is read, nil for the current state.
--: AccessScope = { database = store_database.StoreDatabase, shared_state = SharedState, issued_records = IssuedRecords, author = Author, root_id = Optional(String), as_of_change = Optional(Number), does_not_wait_to_write = Optional(Boolean) }
-- The handed-out records and references, and what each stands for. Anybody can create a table that looks like one, or change its fields.
--: IssuedObject = { scope = AccessScope, id = String }
--: IssuedRecords = { issued_objects = Map(StoredObject, IssuedObject), issued_object_references = Map(Function({}, { StructuredDataReferenceTarget }), IssuedObject), issued_content_references = Map(Function({}, { StructuredDataReferenceTarget }), ContentReference), issued_description_parts = Map(DescriptionPart, ValueReference), issued_contents = Map(Content, ContentReference) }
-- Bytes of any size that never change, such as a picture or a film. hash: SHA-256 as hexadecimal digits. read(offset, byte_count): The
-- offset starts at 0. Returns fewer bytes at the end, or nil and an error message. Waits for the disk, so a window should read little at
-- once.
--: Content = { hash = String, size = Number, read = Function({ Number, Number }, { Optional(String), Optional(String) }), structured_data_reference = StructuredDataReference }
--: ContentReference = { hash = String, size = Number }
-- Receives bytes in pieces. write returns true, or nil and an error message. finish calls its callback later, never before it returns, with
-- the content, or nil and an error message. Neither can be used after finish or cancel.
--: IncomingContent = { write = Function({ String }, { Optional(Boolean), Optional(String) }), finish = Function({ Function({ Optional(Content), Optional(String) }, {}) }, {}), cancel = Function({}, {}) }

-- Lists, records, texts, numbers, booleans, and references to objects and contents. A list has the keys 1, 2, 3 and so on, a record only
-- text keys. Reading gives new tables each time.
-- A reference in it is the structured_data_reference of a StoredObject, ObjectSnapshot or Content. Calling it returns the one that it
-- refers to: exactly one of the fields is set.
--: StructuredDataReferenceTarget = { referenced_stored_object = Optional(StoredObject), referenced_object_snapshot = Optional(ObjectSnapshot), referenced_content = Optional(Content) }
--: StructuredDataReference = Function({}, { StructuredDataReferenceTarget })
--: StructuredData = record_encoding.StructuredDataTree(StructuredDataReferenceTarget)
--: ReferableByStructuredData = { structured_data_reference = StructuredDataReference }
--: extends(StoredObject, ReferableByStructuredData); extends(ObjectSnapshot, ReferableByStructuredData); extends(Content, ReferableByStructuredData)
--: ReaderOfStructuredDataFields = { structured_data = Function({ String }, { Optional(StructuredData) }) }
--: extends(StoredObject, ReaderOfStructuredDataFields); extends(ObjectSnapshot, ReaderOfStructuredDataFields)
--: ReaderOfOneStructuredDataValue = { read_structured_data = Function({}, { Optional(StructuredData) }) }
--: extends(FieldStatement, ReaderOfOneStructuredDataValue); extends(PastValue, ReaderOfOneStructuredDataValue)
-- content: Returns nil if the field has none. list_child_objects takes whether to include deleted objects.
--: ObjectSnapshot = { id = String, structured_data_reference = StructuredDataReference, text = Function({ String }, { Optional(String) }), number = Function({ String }, { Optional(Number) }), flag = Function({ String }, { Optional(Boolean) }),
--:     content = Function({ String }, { Optional(Content) }), structured_data = Function({ String }, { Optional(StructuredData) }),
--:     link = Function({ String }, { Optional(ObjectSnapshot) }), links = Function({ String }, { List(ObjectSnapshot) }), list_child_objects = Function({ Optional(Boolean) }, { List(ObjectSnapshot) }), is_deleted = Function({}, { Boolean }) }
-- What one author says about a field.
-- read_structured_data: A function, because decoding long data takes a while.
--: FieldStatement = { value = Optional(record_encoding.PlainPropertyValue), linked_object_id = Optional(String), content = Optional(Content), read_structured_data = Function({}, { Optional(StructuredData) }), author = Author }
-- A value that a field had. The functions look it up when called. description: Nil if a program reads the change of another author.
-- superseded_by_change: The change that ended it, nil if it's still current.
--: RecordedChange = { change_number = Number, changed_at_unix_seconds = Number, author = Author, description = Optional(String) }
--: PastValue = { read_value = Function({}, { Optional(record_encoding.PlainPropertyValue) }), read_linked_object_id = Function({}, { Optional(String) }), read_content = Function({}, { Optional(Content) }), read_structured_data = Function({}, { Optional(StructuredData) }), author = Author, change_number = Number, changed_at_unix_seconds = Number, description = Optional(String), superseded_by_change = Optional(Number) }
-- list_changed_object_ids: Of the accessible objects that the change wrote to.
--: ChangeEntry = { change_number = Number, changed_at_unix_seconds = Number, author = Author, description = Optional(String), list_changed_object_ids = Function({}, { List(String) }) }
--: extends(ChangeEntry, RecordedChange); extends(PastValue, RecordedChange)
-- Called when a change that had to wait is complete, with an error message if it failed.
--: CompletionCallback = Function({ Optional(String) }, {})
-- Why undo or redo left a field as it is:
--   changed: It was written again since, or undoing would delete the object although the user has written to it since.
--   deleted: The object was deleted since, or the object that it would be a part of is deleted.
--   moved_out: The object no longer belongs to the limited store.
--   already_reverted: It already has the value from before the change.
--   same_value_by_others: The author's statement was removed, but another author's has the same effect, so nothing looks different.
--: UnrevertedReason = OneOf("changed", "deleted", "moved_out", "already_reverted", "same_value_by_others")
--: UnrevertedField = { id = String, field = String, unreverted_reason = UnrevertedReason }
-- changed_object_ids: Of the objects that look different now. undo_change_number: The number of the change that the undo itself is, nil if
-- there was nothing to revert. Then the history has no entry, there is nothing to redo, and the next undo is about the change before.
--: UndoResult = { changed_object_ids = List(String), unreverted_fields = List(UnrevertedField), undo_change_number = Optional(Number) }
-- Called when an undo or redo that had to wait is complete, with an error message or the result.
--: UndoCallback = Function({ Optional(String), Optional(UndoResult) }, {})
-- Undo and redo of the changes made through this record. describe_next_steps returns the descriptions of the change that undo would revert
-- and of the one that redo would apply again. undo_last_change and redo_last_change return nil and call the callback later if they have to
-- wait.
--: UndoHistory = { change = Function({ List(DescriptionPart), Function({}, {}), Optional(CompletionCallback) }, { Boolean }), describe_next_steps = Function({}, { Optional(String), Optional(String) }),
--:     undo_last_change = Function({ Optional(UndoCallback) }, { Optional(UndoResult) }), redo_last_change = Function({ Optional(UndoCallback) }, { Optional(UndoResult) }) }
-- The undo histories of one name on all objects as one: undo reverts the last change of any of them.
--: CombinedUndoHistory = { describe_next_steps = Function({}, { Optional(String), Optional(String) }), undo_last_change = Function({ Optional(UndoCallback) }, { Optional(UndoResult) }), redo_last_change = Function({ Optional(UndoCallback) }, { Optional(UndoResult) }) }
--: extends(UndoHistory, CombinedUndoHistory)
-- set: Nil says that there is no value, whatever programs say. remove_own_statement removes the author's statement, so others' count again.
-- set_content: Takes only a content that this store handed out. Knowing a hash isn't enough.
-- set_structured_data: Takes only references of objects and contents that this store handed out, as set_link and set_content take only
-- those. A snapshot's reference can't be written. Nil says that there is no value. The fields with a fixed meaning (of, where, on, quote, gone, kind, title) hold none. It's stored as one value, and encoding it
-- isn't split into slices.
-- structured_data: From a snapshot, references lead to snapshots.
-- is_field_fixed_by_user_statement: Whether what this store writes to the field would have no effect, as it writes for a program and the user
-- has a statement there.
-- delete: Includes all descendants. restore: Reverts that, including what the same change deleted.
-- add_object_link: Takes the position as text that sorts between those of its neighbors. Adding an object twice only moves it.
-- list_past_values, log: Newest first. They take the change before which to start (nil: from the newest) and the maximum count (default
-- 100).
-- at: Takes a change number and returns the state after that change. 0 is before all changes.
-- restore_state: Writes what one field, or without a field name the whole object, said after that change. Like set, it's part of a change.
--: StoredObject = { id = String, structured_data_reference = StructuredDataReference, text = Function({ String }, { Optional(String) }), number = Function({ String }, { Optional(Number) }), flag = Function({ String }, { Optional(Boolean) }),
--:     link = Function({ String }, { Optional(StoredObject) }), links = Function({ String }, { List(StoredObject) }), content = Function({ String }, { Optional(Content) }), list_child_objects = Function({ Optional(Boolean) }, { List(StoredObject) }), is_deleted = Function({}, { Boolean }),
--:     list_field_statements = Function({ String }, { List(FieldStatement) }), is_field_fixed_by_user_statement = Function({ String }, { Boolean }), create_snapshot = Function({}, { ObjectSnapshot }),
--:     structured_data = Function({ String }, { Optional(StructuredData) }), set_structured_data = Function({ String, Optional(StructuredData) }, {}),
--:     set = Function({ String, Optional(record_encoding.PlainPropertyValue) }, {}), set_link = Function({ String, Optional(StoredObject) }, {}), set_content = Function({ String, Optional(Content) }, {}), remove_own_statement = Function({ String }, {}),
--:     add_object_link = Function({ String, StoredObject, String }, {}), remove_link = Function({ String, StoredObject }, {}), delete = Function({}, {}), restore = Function({}, {}),
--:     describe_value_before = Function({ String }, { DescriptionPart }), describe_value_after = Function({ String }, { DescriptionPart }),
--:     change = Function({ List(DescriptionPart), Function({}, {}), Optional(CompletionCallback) }, { Boolean }), get_undo_history = Function({ String }, { UndoHistory }),
--:     list_past_values = Function({ String, Optional(Number), Optional(Number) }, { List(PastValue) }), at = Function({ Number }, { ObjectSnapshot }),
--:     log = Function({ Optional(Number), Optional(Number) }, { List(ChangeEntry) }), restore_state = Function({ Number, Optional(String) }, {}) }
-- object_type: The `kind` that the objects have, or several, of which each object has one.
-- links: Maps a field to the id of the object it has to link to, or to several ids, all required. with_parts: What the descendants of an
-- object say counts as its own, and each link and condition can match a different one. All links and conditions have to hold. conditions:
-- About fields (search.property). A number in a field can match as a number or a time. Links, "kind" and "where" aren't properties. The
-- caller must not change the conditions afterward. order: The field to sort by, "title" by default. Numbers come first, then case-folded
-- text, then objects without the field.
--: Query = { object_type = Optional(OneOf(String, List(String))), links = Optional(Map(String, OneOf(String, List(String)))), with_parts = Optional(Boolean), conditions = Optional(List(property.Condition)), order = Optional(String) }
-- find_object: Returns nil if the object isn't in this store. get_named_object: Returns the same object for the same name on every device;
-- a limited store has its own names.
-- change(description, run_change, on_complete): Everything that run_change writes is one change, and after an error nothing is written.
-- Nothing can be written outside of a change. Returns whether it's complete. If not, it continues in process_pending_work before all later
-- changes and then calls on_complete. This happens in two cases:
--   - Another process writes, and still did after a moment. run_change runs once nobody else writes, so it has to read what it needs
--     itself.
--   - It takes long. run_change is suspended while writing something and resumed later. Until all of it is stored, all others see the state
--     from before.
-- create_incoming_content: Returns nil and an error message if it can't write.
-- find_last_change_until: Takes Unix seconds. at(change).find_objects searches the state after that change. restore_objects: Writes what
-- all objects said after that change.
--: PastStore = { find_object = Function({ String }, { Optional(ObjectSnapshot) }), find_objects = Function({ Query }, { query_results.QueryResult }) }
--: Store = { create_incoming_content = Function({}, { Optional(IncomingContent), Optional(String) }), find_object = Function({ String }, { Optional(StoredObject) }), create_object = Function({}, { StoredObject }), get_named_object = Function({ String }, { StoredObject }),
--:     change = Function({ List(DescriptionPart), Function({}, {}), Optional(CompletionCallback) }, { Boolean }), get_undo_history = Function({ String }, { UndoHistory }), get_combined_undo_history = Function({ String }, { CombinedUndoHistory }), find_objects = Function({ Query }, { query_results.QueryResult }),
--:     create_limited_store = Function({ StoredObject }, { Store }), log = Function({ Optional(Number), Optional(Number) }, { List(ChangeEntry) }), find_last_change_until = Function({ Number }, { Number }),
--:     at = Function({ Number }, { PastStore }), restore_objects = Function({ Number }, {}) }
-- user_store: The store as the user of the device sees it.
-- create_program_store(author, object): What a program gets: everything, or one object and its descendants.
-- create_program_store_that_never_waits_to_write(author): Everything, for work that nobody waits for. While another process writes, a change is queued at once,
-- not tried for a while first, which would block the caller.
-- detect_external_changes: Returns whether another process changed something, and notifies readers. Call it before each frame, and now and
-- then without one.
-- process_pending_work(max_run_ms): Works for about that long, and returns after how many ms to call it again, or nil if nothing is left.
-- get_pending_change_count: Returns how many changes aren't stored yet, and if the first one is in progress, how many values it has written
-- and of how many, if known. Without these, another process is writing.
-- erase_objects(objects, description, on_complete): Permanently removes the objects, their descendants, all statements about them, and the
-- contents that nothing else has ever referred to. This can't be undone, so the caller has to ask the user first or follow a rule that the
-- user set. Returns like change. The file no longer contains the data a moment later.
-- import_file(path, on_complete): Creates a content from the current bytes of a file and leaves the file. get_pending_import_count: Closing
-- the store loses these.
-- get_content_path: For functions that open files, such as those that decode images. Nobody may write to the file.
-- read_object_ids_written_by_changes(position, skipped_author_program_name): Walks through all objects that changes have written to, oldest change
-- first, so that a caller can follow what is written without ever reading much at once. position: nil for the start, or what the previous
-- call returned. Its three numbers can be stored. What else it has only saves reading again. Returns nil at the end. Ids can repeat, and
-- include deleted objects. Changes of the named program are passed over.
-- get_latest_change_number: 0 before the first change. A position whose change number is higher is at the end.
-- sync(on_synced): Returns whether everything would survive a power failure now. If not, calls on_synced once it would.
-- close: Stores the queued changes and returns how many are lost because another process kept writing for some seconds.
--: StoreManager = { user_store = Store, create_program_store = Function({ Author, Optional(StoredObject) }, { Store }), create_program_store_that_never_waits_to_write = Function({ Author }, { Store }), detect_external_changes = Function({}, { Boolean }), process_pending_work = Function({ Number }, { Optional(Number) }),
--:     import_file = Function({ String, Function({ Optional(Content), Optional(String) }, {}) }, {}), get_pending_import_count = Function({}, { Number }), get_content_path = Function({ Content }, { String }),
--:     erase_objects = Function({ List(StoredObject), List(DescriptionPart), Optional(CompletionCallback) }, { Boolean }), get_pending_change_count = Function({}, { Number, Optional(Number), Optional(Number) }), sync = Function({ Function({}, {}) }, { Boolean }), close = Function({}, { Number }),
--:     read_object_ids_written_by_changes = Function({ Optional(ChangeHistoryReadPosition), String }, { Optional(ChangeHistoryObjectIds) }), get_latest_change_number = Function({}, { Number }) }
--: ChangeHistoryReader = { read_object_ids_written_by_changes = Function({ Optional(ChangeHistoryReadPosition), String }, { Optional(ChangeHistoryObjectIds) }), get_latest_change_number = Function({}, { Number }) }
--: extends(StoreManager, ChangeHistoryReader)
--: ChangeHistoryReadPosition = { next_read_change_number = Number, next_read_byte_offset = Number, next_read_context_object_number = Number, loaded_addresses_written_by_change = Optional(String) }
--: ChangeHistoryObjectIds = { object_ids_written_by_changes = List(String), following_change_history_position = ChangeHistoryReadPosition }
--: StoreOptions = { library = c_sqlite.Library, memory = memories.Memory, path = String, random_bytes = Function({ Number }, { String }), now_unix_seconds = Function({}, { Number }),
--:     content_files = Optional(content_files.ContentFiles), now_ms = Function({}, { Number }), log = Function({ String }, {}), schedule_processing = Optional(Function({}, {})), store_worker = Optional(StoreWorker) }
--: is_data_type(StoreOptions)
-- A worker process that does what takes long. notify_pending_work: There may be work. sync: Calls back with true once everything written
-- until now is on the disk. is_running: False once it has ended; then this process does the work, and unanswered calls get false.
-- store_content(name, path, callback): Runs the store step of content_files there. The callback gets true, the digest, the size and an
-- error message.
local StoreWorker = {} --: is_interface(StoreWorker)
function StoreWorker.store_content(content_name, source_path, on_stored)
	--: is(content_name, String); is(source_path, Optional(String)); is(on_stored, Function({ Boolean, Optional(String), Optional(Number), Optional(String) }, {}))
	--: returns()
end
function StoreWorker.notify_pending_work()
	--: returns()
end
function StoreWorker.sync(on_synced)
	--: is(on_synced, Function({ Boolean }, {}))
	--: returns()
end
function StoreWorker.is_running()
	--: returns(Boolean)
end
function StoreWorker.close()
	--: returns()
end
-- run(has_waited, max_run_ms): Returns whether the change is complete. After max_run_ms, it's suspended.
--: QueuedChange = { run = Function({ Boolean, Number }, { Boolean }), on_complete = CompletionCallback }
-- What all records of one manager share. queued_changes: Oldest first. notify_database_work: Something was written that has to be indexed,
-- sorted or synced.
--: SharedState = { now_ms = Function({}, { Number }), object_lists = query_results.ObjectLists, queued_changes = List(QueuedChange), schedule_processing = Function({}, {}), notify_database_work = Function({}, {}), log = Function({ String }, {}),
--:     content_storage = Optional(content_files.ContentFiles), queue_content = Function({ String, Optional(String), Function({ Optional(Content), Optional(String) }, {}), Optional(String) }, {}) }

local USER_AUTHOR = { program = "", version = "" }
--: is(USER_AUTHOR, Author)

-- How deeply children can be nested.
local MAX_PARENT_DEPTH = 100
-- Of a value in a description.
local MAX_QUOTED_CHARACTERS = 60
local DEFAULT_MAX_COUNT = 100
-- The fields that docs/store.md gives a fixed meaning.
local FIELDS_WITH_FIXED_MEANING = { of = true, where = true, on = true, quote = true, gone = true, kind = true, title = true }
--: is(FIELDS_WITH_FIXED_MEANING, Set(String))
-- How long close waits for another process without progress, to store queued changes.
local CLOSE_TIMEOUT_MS = 5000
-- max_change_run_ms: How long a change runs before it's suspended and continued in process_pending_work. Tests make it small.
M.WORK_LIMITS = { max_change_run_ms = 30 }
local WORK_LIMITS = M.WORK_LIMITS
-- How often readers are notified of the progress of a change.
local PROGRESS_INTERVAL_MS = 100
-- How long until the next attempt when another process is in the way or has to finish something first.
local RETRY_DELAY_MS = 20

-- Reading -----------------------------------------------------------------------------------------------------------------

-- 0 for the user, nil for a program that has never written anything.
local function find_source_number(scope)
	--: is(scope, AccessScope)
	--: returns(Optional(Number))
	if scope.author.program == "" then return 0 end
	return scope.database:find_name_number(scope.author.program)
end

local function is_object_accessible(scope, id)
	--: is(scope, AccessScope)
	--: is(id, String)
	--: returns(Boolean)
	local root_id = scope.root_id
	if not root_id or id == root_id then return true end
	local database = scope.database
	local object_number, root_number = database:find_object_number(id), database:find_object_number(root_id)
	for _ = 1, MAX_PARENT_DEPTH do
		object_number = object_number and database:get_parent(object_number, nil)
		if not object_number then return false end
		if object_number == root_number then return true end
	end
	return false
end

-- The effective value of a field, encoded.
local function get_encoded_value(scope, id, field)
	--: is(scope, AccessScope)
	--: is(id, String); is(field, String)
	--: returns(Optional(String))
	local database = scope.database
	-- A change that writes much usually reads much first, so it can be suspended here too.
	database:pause_if_due()
	database.changes:record_read(id)
	if field ~= "title" and not is_object_accessible(scope, id) then error("only the title of this can be read here", 0) end
	local object_number, field_number = database:find_object_number(id), database:find_name_number(field)
	if not object_number or not field_number then return nil end
	return (database:get_effective_value(object_number, field_number, 0, scope.as_of_change))
end

local function get_plain_value(scope, id, field)
	--: is(scope, AccessScope)
	--: is(id, String); is(field, String)
	--: returns(Optional(record_encoding.PlainPropertyValue))
	local value = get_encoded_value(scope, id, field)
	return value and record_encoding.decode_plain_value(value)
end

local function get_text(scope, id, field)
	--: is(scope, AccessScope)
	--: is(id, String); is(field, String)
	--: returns(Optional(String))
	local value = get_plain_value(scope, id, field)
	if type(value) == "string" then return value end
	return nil
end

local function get_number(scope, id, field)
	--: is(scope, AccessScope)
	--: is(id, String); is(field, String)
	--: returns(Optional(Number))
	local value = get_plain_value(scope, id, field)
	if type(value) == "number" then return value end
	return nil
end

local function get_boolean(scope, id, field)
	--: is(scope, AccessScope)
	--: is(id, String); is(field, String)
	--: returns(Optional(Boolean))
	local value = get_plain_value(scope, id, field)
	if type(value) == "boolean" then return value end
	return nil
end

local function get_linked_object_id(scope, value)
	--: is(scope, AccessScope)
	--: is(value, Optional(String))
	--: returns(Optional(String))
	local object_number = value and record_encoding.decode_link(value)
	return object_number and scope.database:get_object_id(object_number)
end

local function create_content(scope, value)
	--: is(scope, AccessScope)
	--: is(value, Optional(String))
	--: returns(Optional(Content))
	if not value then return nil end
	local digest, size = record_encoding.decode_content_reference(value)
	local files = scope.shared_state.content_storage
	if not digest then return nil end
	local content = nil
	--: is(content, Optional(Content))
	-- The tables in issued_records must not hold what is their own key, or it would never be collected.
	local function structured_data_reference() return { referenced_content = content } end
	--: is(structured_data_reference, StructuredDataReference)
	local new_content = { hash = hash.hex_from_bytes(digest), size = size, read = function(offset, byte_count)
			--: is(offset, Number); is(byte_count, Number)
			if not files then return nil, "this store was opened without its contents" end
			return files:read_content(digest, offset, byte_count)
		end, structured_data_reference = structured_data_reference }
	--: is(new_content, Content)
	content = new_content
	scope.issued_records.issued_contents[new_content] = { hash = digest, size = size }
	scope.issued_records.issued_content_references[structured_data_reference] = { hash = digest, size = size }
	return new_content
end

-- read_object(id): Returns what a reference to an object is read as.
local function decode_structured_data_for_scope(scope, value, read_object)
	--: is(scope, AccessScope)
	--: is(value, Optional(String))
	--: is(read_object, Function({ String }, { StructuredDataReference }))
	--: returns(Optional(StructuredData))
	if not value or not record_encoding.is_structured_data(value) then return nil end
	return record_encoding.decode_structured_data(value, function(object_number)
		--: is(object_number, Number)
		return read_object(scope.database:get_object_id(object_number))
	end, function(digest, size)
		--: is(digest, String); is(size, Number)
		local content = create_content(scope, record_encoding.encode_content_reference(digest, size))
		if not content then error("the stored data is incomplete", 0) end
		return content.structured_data_reference
	end)
end

-- The ids of a set, sorted by position.
local function list_linked_object_ids(scope, id, field)
	--: is(scope, AccessScope)
	--: is(id, String); is(field, String)
	--: returns(List(String))
	get_encoded_value(scope, id, field)
	local database, ids, position_keys = scope.database, {}, {}
	--: is(ids, List(String))
	--: is(position_keys, Map(String, String))
	local object_number, field_number = database:find_object_number(id), database:find_name_number(field)
	if not object_number or not field_number then return ids end
	for _, set_item in ipairs(database:list_set_items(object_number, field_number, scope.as_of_change)) do
		local linked_object_id = database:get_object_id(set_item.item_number)
		ids[#ids + 1], position_keys[linked_object_id] = linked_object_id, set_item.position_key
	end
	table.sort(ids, function(a, b)
		--: is(a, String)
		--: is(b, String)
		if position_keys[a] == position_keys[b] then return a < b end
		return (position_keys[a] or "") < (position_keys[b] or "")
	end)
	return ids
end

-- What is on it, by their ids.
local function list_child_object_ids(scope, id, with_deleted)
	--: is(scope, AccessScope)
	--: is(id, String)
	--: is(with_deleted, Optional(Boolean))
	--: returns(List(String))
	get_encoded_value(scope, id, "of")
	local database, as_of_change, ids, checked = scope.database, scope.as_of_change, {}, {}
	--: is(ids, List(String))
	--: is(checked, Map(Number, Boolean))
	database.changes:record_read("parts/" .. id)
	local object_number, parent_field = database:find_object_number(id), database:find_name_number("of")
	if not object_number or not parent_field then return ids end
	local function add_if_child(child_number)
		--: is(child_number, Number)
		--: returns()
		if checked[child_number] then return end
		checked[child_number] = true
		local value = database:get_effective_value(child_number, parent_field, 0, as_of_change)
		if value and record_encoding.decode_link(value) == object_number and (with_deleted or not database:is_deleted(child_number, as_of_change)) then ids[#ids + 1] = database:get_object_id(child_number) end
	end
	for _, child_number in ipairs(database:list_linking_objects(parent_field, object_number, 0, 2 ^ 31)) do add_if_child(child_number) end
	-- An object that was a child then and isn't one any more has changed since.
	if as_of_change then database:for_each_changed_object(as_of_change, 2 ^ 53, 2 ^ 31, add_if_child) end
	table.sort(ids)
	return ids
end

-- Words -------------------------------------------------------------------------------------------------------------------

-- Encodes a description. The parts are 0, a length and text; 1 or 2, an object and a field, for its value before or after the change; and
-- 3 and a change, for the description of that change.
local function encode_description(scope, description)
	--: is(scope, AccessScope)
	--: is(description, List(DescriptionPart))
	--: returns(String)
	local database, encoded_parts = scope.database, {}
	--: is(encoded_parts, List(String))
	for i, part in ipairs(description) do
		if type(part) == "string" then
			if not record_encoding.is_utf8(part) then error("not words: they aren't UTF-8", 0) end
			encoded_parts[i] = "\0" .. record_encoding.encode_leb128(#part) .. part
		else
			local reference = scope.issued_records.issued_description_parts[part]
			if not reference then error("words come from the `before` and `after` of a thing", 0) end
			encoded_parts[i] = (reference.is_after_change and "\2" or "\1") .. record_encoding.encode_leb128(database:ensure_object_number(reference.object_id)) .. record_encoding.encode_leb128(database:ensure_name_number(reference.referenced_field))
		end
	end
	return table.concat(encoded_parts)
end

-- Shortens a value for a description, which is one line: a title fits, of a text only the beginning.
local function shorten_quote(value)
	--: is(value, String)
	--: returns(String)
	-- A character has at most 4 bytes, so this is enough to see whether there are more.
	local line = store_database.truncate_text(value, MAX_QUOTED_CHARACTERS * 8):gsub("%s+", " ")
	local position, character_count = 1, 0
	while position <= #line do
		if character_count == MAX_QUOTED_CHARACTERS then return line:sub(1, position - 1) .. "…" end
		character_count, position = character_count + 1, position + 1
		while (line:byte(position) or 0) >= 128 and (line:byte(position) or 0) < 192 do position = position + 1 end
	end
	return #value > MAX_QUOTED_CHARACTERS * 8 and line .. "…" or line
end

local function decode_description(scope, change_number)
	--: is(scope, AccessScope)
	--: is(change_number, Number)
	--: returns(Optional(String))
	local database, texts = scope.database, {}
	--: is(texts, List(String))
	local change = database:get_change(change_number)
	if not change then return nil end
	-- Descriptions by others can say more than a program may know.
	if scope.author.program ~= "" and change.program_name ~= scope.author.program then return nil end
	local encoded, position = change.encoded_description, 1
	while position <= #encoded do
		local part_kind, operand, field_number = encoded:byte(position), 0, 0
		position = position + 1
		operand, position = record_encoding.decode_leb128(encoded, position)
		if part_kind == 0 then
			texts[#texts + 1] = encoded:sub(position, position + operand - 1)
			position = position + operand
		elseif part_kind == 3 then
			texts[#texts + 1] = decode_description(scope, operand) or "…"
		else
			field_number, position = record_encoding.decode_leb128(encoded, position)
			local value = nil
			--: is(value, Optional(String))
			-- An object that was accessible when this was written may not be any more.
			if database:get_name(field_number) == "title" or is_object_accessible(scope, database:get_object_id(operand)) then value = database:get_effective_value(operand, field_number, 0, part_kind == 2 and change_number or change_number - 1) end
			local plain_value = value and record_encoding.decode_plain_value(value)
			texts[#texts + 1] = plain_value ~= nil and shorten_quote(tostring(plain_value)) or "…"
		end
	end
	return table.concat(texts)
end

-- History -----------------------------------------------------------------------------------------------------------------

local function create_change_entry(scope, change_number)
	--: is(scope, AccessScope)
	--: is(change_number, Number)
	--: returns(Optional(ChangeEntry))
	local change = scope.database:get_change(change_number)
	if not change then return nil end
	local encoded_addresses = change.encoded_addresses
	return { change_number = change_number, changed_at_unix_seconds = change.made_at_unix_seconds, author = { program = change.program_name, version = change.program_version }, description = decode_description(scope, change_number),
		list_changed_object_ids = function()
			local ids, known_objects = {}, {}
			--: is(ids, List(String))
			--: is(known_objects, Map(Number, Boolean))
			record_encoding.for_each_address(encoded_addresses, function(object_number)
				--: is(object_number, Number)
				if known_objects[object_number] then return end
				known_objects[object_number] = true
				local id = scope.database:get_object_id(object_number)
				if is_object_accessible(scope, id) then ids[#ids + 1] = id end
			end)
			return ids
		end }
end

-- Reads the last changes from the objects' own history, so a long history of others costs nothing.
local function list_changes_to_objects(scope, ids, before_change, max_count)
	--: is(scope, AccessScope)
	--: is(ids, List(String))
	--: is(before_change, Number); is(max_count, Number)
	--: returns(List(ChangeEntry))
	local database, known_changes, change_numbers, entries = scope.database, {}, {}, {}
	--: is(known_changes, Map(Number, Boolean))
	--: is(change_numbers, List(Number))
	--: is(entries, List(ChangeEntry))
	local function add_change(change_number)
		--: is(change_number, Optional(Number))
		--: returns()
		if change_number and change_number < before_change and not known_changes[change_number] then change_numbers[#change_numbers + 1], known_changes[change_number] = change_number, true end
	end
	for _, id in ipairs(ids) do
		database.changes:record_read(id)
		local object_number = database:find_object_number(id)
		for _, address in ipairs(object_number and database:list_statement_addresses(object_number, nil) or {}) do
			for _, period in ipairs(database:list_statement_periods(address, before_change, max_count)) do
				add_change(period.began_by_change)
				add_change(period.ended_by_change)
			end
		end
	end
	table.sort(change_numbers, function(a, b)
		--: is(a, Number)
		--: is(b, Number)
		return a > b
	end)
	for i = 1, math.min(#change_numbers, max_count) do entries[#entries + 1] = create_change_entry(scope, change_numbers[i] or 0) end
	return entries
end

-- The ids of an object and all its descendants, including deleted ones but not those that were moved elsewhere. The object is first.
local function list_object_tree_ids(scope, root_id)
	--: is(scope, AccessScope)
	--: is(root_id, String)
	--: returns(List(String))
	local database, ids, known_ids = scope.database, { root_id }, { [root_id] = true }
	--: is(known_ids, Map(String, Boolean))
	local parent_field, index = database:find_name_number("of"), 1
	while ids[index] do
		local id = ids[index] or ""
		database.changes:record_read("parts/" .. id)
		local object_number = database:find_object_number(id)
		for _, child_number in ipairs(object_number and parent_field and database:list_linking_objects(parent_field, object_number, 0, 2 ^ 31) or {}) do
			local child_id = database:get_object_id(child_number)
			local value = database:get_effective_value(child_number, parent_field or 0, 0, nil)
			if not known_ids[child_id] and value and record_encoding.decode_link(value) == object_number then ids[#ids + 1], known_ids[child_id] = child_id, true end
		end
		index = index + 1
	end
	return ids
end

local function list_store_changes(scope, before_change, max_count)
	--: is(scope, AccessScope)
	--: is(before_change, Number); is(max_count, Number)
	--: returns(List(ChangeEntry))
	if scope.root_id then return list_changes_to_objects(scope, list_object_tree_ids(scope, scope.root_id), before_change, max_count) end
	scope.database.changes:record_read("*")
	local entries, change_number = {}, math.min(before_change - 1, scope.database:get_last_change_number())
	--: is(entries, List(ChangeEntry))
	while change_number > 0 and #entries < max_count do
		entries[#entries + 1] = create_change_entry(scope, change_number)
		change_number = change_number - 1
	end
	return entries
end

local function list_past_values(scope, id, field, before_change, max_count, read_object)
	--: is(scope, AccessScope)
	--: is(id, String); is(field, String)
	--: is(before_change, Number); is(max_count, Number)
	--: is(read_object, Function({ String }, { StructuredDataReference }))
	--: returns(List(PastValue))
	get_encoded_value(scope, id, field)
	local database, past_values, newest_values = scope.database, {}, {}
	--: is(past_values, List(PastValue))
	--: is(newest_values, List(PastValue))
	local object_number, field_number = database:find_object_number(id), database:find_name_number(field)
	if not object_number or not field_number then return newest_values end
	for _, address in ipairs(database:list_statement_addresses(object_number, field_number)) do
		if address.item == 0 then
			for _, period in ipairs(database:list_statement_periods(address, before_change, max_count)) do
				local change_number, change = period.began_by_change, database:get_change(period.began_by_change)
				local function read_statement() return (database:get_statement_value(object_number, field_number, address.source, 0, change_number)) end
				if change then
					local past_value = { read_value = function()
							local encoded_value = read_statement()
							return encoded_value and record_encoding.decode_plain_value(encoded_value)
						end, read_linked_object_id = function() return get_linked_object_id(scope, read_statement()) end, read_content = function() return create_content(scope, read_statement()) end,
						read_structured_data = function() return decode_structured_data_for_scope(scope, read_statement(), read_object) end,
						author = { program = change.program_name, version = change.program_version }, change_number = change_number, changed_at_unix_seconds = change.made_at_unix_seconds, description = decode_description(scope, change_number), superseded_by_change = period.ended_by_change }
					--: is(past_value, PastValue)
					past_values[#past_values + 1] = past_value
				end
			end
		end
	end
	table.sort(past_values, function(a, b)
		--: is(a, PastValue)
		--: is(b, PastValue)
		return a.change_number > b.change_number
	end)
	for i = 1, math.min(#past_values, max_count) do newest_values[i] = past_values[i] end
	return newest_values
end

-- Writing -----------------------------------------------------------------------------------------------------------------

-- The author of the change in progress in each open store.
local current_authors = weak_map()
--: is(current_authors, Map(store_database.StoreDatabase, Author))

-- Whether an object existed and doesn't any more, because it was deleted or its creation was reverted.
local function is_deleted_or_reverted(database, object_number)
	--: is(database, store_database.StoreDatabase)
	--: is(object_number, Number)
	--: returns(Boolean)
	return database:is_deleted(object_number, nil) or database:was_ever_changed(object_number) and not database:had_statements(object_number, nil)
end

local function write_value(scope, id, field, linked_object_id, value)
	--: is(scope, AccessScope)
	--: is(id, String); is(field, String)
	--: is(linked_object_id, Optional(String))
	--: is(value, Optional(String))
	--: returns()
	local database, root_id = scope.database, scope.root_id
	local author = current_authors[database]
	if not author then error("nothing is written outside of a change", 0) end
	if author ~= scope.author then error("this change belongs to a different author", 0) end
	local object_number = database:ensure_object_number(id)
	local source_number = scope.author.program == "" and 0 or database:ensure_name_number(scope.author.program)
	if root_id and not is_object_accessible(scope, id) then
		-- An object that others wrote to, or that is only linked to until now, can't be claimed by writing to it.
		if not database:is_new_in_change(object_number) then error("this can't be changed here", 0) end
		if is_deleted_or_reverted(database, database:ensure_object_number(root_id)) then error("what this would be on is deleted", 0) end
		-- What is created in a limited store belongs to its object.
		database:write_statement(object_number, database:ensure_name_number("of"), source_number, 0, record_encoding.encode_link(database:ensure_object_number(root_id)))
	end
	-- Otherwise a program could move objects out of a limited store or into it.
	if root_id and field == "of" then
		local parent_number = value and record_encoding.decode_link(value)
		if id == root_id or linked_object_id or not parent_number or not is_object_accessible(scope, database:get_object_id(parent_number)) then error("this can't be moved out of here", 0) end
	end
	database:write_statement(object_number, database:ensure_name_number(field), source_number, linked_object_id and database:ensure_object_number(linked_object_id) or 0, value)
end

-- Deletes an object and its descendants, but not what is deleted already, so restore_object knows what was deleted together.
local function delete_object(scope, id)
	--: is(scope, AccessScope)
	--: is(id, String)
	--: returns()
	local database, deletion_change = scope.database, nil
	--: is(deletion_change, Optional(Number))
	for i, descendant_id in ipairs(list_object_tree_ids(scope, id)) do
		local object_number, deleted_field = database:find_object_number(descendant_id), database:find_name_number("gone")
		local value, change_number = nil, 0
		--: is(value, Optional(String))
		if object_number and deleted_field then value, change_number = database:get_effective_value(object_number, deleted_field, 0, nil) end
		if i == 1 and value == "t" then deletion_change = change_number end
		-- Deleting something deleted repeats the statement for all that was deleted with it. Otherwise, restoring wouldn't restore all of
		-- it.
		if i == 1 or value ~= "t" or change_number == deletion_change then write_value(scope, descendant_id, "gone", nil, record_encoding.encode_value(true)) end
	end
end

local function restore_object(scope, id)
	--: is(scope, AccessScope)
	--: is(id, String)
	--: returns()
	if get_boolean(scope, id, "gone") ~= true then return end
	local database, object_number, deleted_field, source_number = scope.database, scope.database:find_object_number(id), scope.database:find_name_number("gone"), find_source_number(scope)
	if not object_number or not deleted_field then return end
	local _, deletion_change = database:get_effective_value(object_number, deleted_field, 0, nil)
	local parent_number, tree_ids, is_circle = database:get_parent(object_number, nil), list_object_tree_ids(scope, id), false
	-- Objects can be nested in a circle, and are then restored together.
	for _, descendant_id in ipairs(tree_ids) do is_circle = is_circle or database:find_object_number(descendant_id) == parent_number end
	if parent_number and not is_circle and is_deleted_or_reverted(database, parent_number) then error("what this is on is deleted", 0) end
	for _, descendant_id in ipairs(tree_ids) do
		local descendant_number = database:find_object_number(descendant_id) or 0
		local value, change_number = database:get_effective_value(descendant_number, deleted_field, 0, nil)
		if value == "t" and change_number == deletion_change then
			if source_number and database:get_statement_value(descendant_number, deleted_field, source_number, 0, nil) then write_value(scope, descendant_id, "gone", nil, nil) end
			-- Another author deleted it.
			if database:is_deleted(descendant_number, nil) then write_value(scope, descendant_id, "gone", nil, record_encoding.ENCODED_NULL) end
		end
	end
end

-- The id of an object that a caller wants to link to. A link gives access to its target, so the caller must have been able to get that
-- object
-- itself: from the same store and as the same author. Knowing an id isn't enough.
local function check_object_can_be_linked(scope, issued)
	--: is(scope, AccessScope)
	--: is(issued, Optional(IssuedObject))
	--: returns(String)
	if not issued then error("this is no thing of this store", 0) end
	local issuing_scope = issued.scope
	if issuing_scope.author ~= scope.author or issuing_scope.root_id and issuing_scope.root_id ~= scope.root_id then error("this is a thing of another store than this one", 0) end
	return issued.id
end

local function get_linkable_object_id(scope, object)
	--: is(scope, AccessScope)
	--: is(object, StoredObject)
	--: returns(String)
	return check_object_can_be_linked(scope, scope.issued_records.issued_objects[object])
end

local function encode_structured_data_for_scope(scope, structured_data)
	--: is(scope, AccessScope)
	--: is(structured_data, StructuredData)
	--: returns(String)
	local database, issued_records, files = scope.database, scope.issued_records, scope.shared_state.content_storage
	return record_encoding.encode_structured_data(structured_data, function(item)
		local content_reference = issued_records.issued_content_references[item]
		if not content_reference then return record_encoding.encode_object_reference_item(database:ensure_object_number(check_object_can_be_linked(scope, issued_records.issued_object_references[item]))) end
		if not files then error("this store was opened without its contents", 0) end
		if not database:is_known_content(content_reference.hash) and not files:has_content(content_reference.hash) then error("this content no longer exists, because it was never used", 0) end
		return record_encoding.encode_content_reference_item(content_reference.hash, content_reference.size)
	end)
end

-- Runs the queued changes first, so changes apply in the order in which they were made. has_waited: Don't wait for another process, not
-- even a moment. max_run_ms: Approximate. Returns whether the queue is empty.
local function run_queued_changes(database, shared_state, has_waited, max_run_ms)
	--: is(database, store_database.StoreDatabase)
	--: is(shared_state, SharedState)
	--: is(has_waited, Boolean)
	--: is(max_run_ms, Number)
	--: returns(Boolean)
	local started_at_ms = shared_state.now_ms()
	while shared_state.queued_changes[1] and not current_authors[database] do
		local first = shared_state.queued_changes[1]
		if not first.run(has_waited, max_run_ms) or shared_state.now_ms() - started_at_ms >= max_run_ms then break end
	end
	return #shared_state.queued_changes == 0
end

-- Returns whether the change is complete. on_complete is called only if it isn't.
local function run_or_queue_change(scope, undo_name, create_encoded_description, run_change, on_complete)
	--: is(scope, AccessScope)
	--: is(undo_name, String)
	--: is(create_encoded_description, Function({}, { String }))
	--: is(run_change, Function({}, {}))
	--: is(on_complete, Optional(CompletionCallback))
	--: returns(Boolean)
	local database, shared_state = scope.database, scope.shared_state
	if current_authors[database] then error("a change inside of a change", 0) end
	local new_change = { encoded_description = "", program_name = scope.author.program, program_version = scope.author.version, undo_name = undo_name }
	--: is(new_change, store_database.NewChange)
	local has_started = false
	-- Returns nil and an error message if the change failed.
	local function attempt_change(has_waited, max_run_ms)
		--: is(has_waited, Boolean)
		--: is(max_run_ms, Number)
		--: returns(Optional(OneOf("done", "waiting")), Optional(String))
		local ok, outcome_or_error = pcall(function()
			local is_done
			if has_started then
				current_authors[database] = scope.author
				is_done = database:continue_change(max_run_ms)
			else
				is_done = database:make_change(new_change, function()
					current_authors[database], has_started = scope.author, true
					run_change()
					new_change.encoded_description = create_encoded_description()
				end, { has_waited = has_waited or scope.does_not_wait_to_write == true, max_run_ms = max_run_ms })
			end
			return is_done and "done" or "waiting"
		end)
		current_authors[database] = nil
		shared_state.object_lists:restore_lists_after_change()
		if not ok then return nil, outcome_or_error end
		return outcome_or_error, nil
	end
	-- A change in progress continues only in process_pending_work.
	if not database.pausable_change and run_queued_changes(database, shared_state, true, WORK_LIMITS.max_change_run_ms) then
		local outcome, error_message = attempt_change(false, WORK_LIMITS.max_change_run_ms)
		if outcome == "done" then
			shared_state.notify_database_work()
			return true
		end
		if not outcome then error(error_message or "", 0) end
	end
	local queued_change = { on_complete = on_complete or function() end, run = function(has_waited, max_run_ms)
			--: is(has_waited, Boolean)
			--: is(max_run_ms, Number)
			local outcome, error_message = attempt_change(has_waited, max_run_ms)
			if outcome == "waiting" then return false end
			table.remove(shared_state.queued_changes, 1)
			shared_state.notify_database_work()
			database.changes:notify_readers("waiting")
			if on_complete then on_complete(error_message) elseif error_message then shared_state.log("a change that had to wait failed: " .. error_message) end
			return true
		end }
	--: is(queued_change, QueuedChange)
	shared_state.queued_changes[#shared_state.queued_changes + 1] = queued_change
	database.changes:notify_readers("waiting")
	shared_state.schedule_processing()
	return false
end

-- What undo finds at an address: the current value with the change that wrote it, whether that's as the reverted change left it, and the
-- value from before that change with the change that wrote it.
--: UndoTarget = { current_value = Optional(String), current_change = Optional(Number), is_unchanged_since = Boolean, reverted_value = Optional(String), reverted_value_change = Optional(Number) }

-- What undoing its creation does to an object. It exists only because of that change, so it's deleted with all its descendants, including
-- what programs wrote to it and added to it. It's kept if the user has written to it or to a descendant since. No fate means that nobody
-- else wrote to it, so removing the statements is enough.
-- created_objects: The objects that the change created. is_change_statement(address, value, written_by): Whether that change wrote the
-- statement and nobody has since.
--: ObjectFate = OneOf("keep", "delete")
--: ObjectFates = Map(Number, ObjectFate)
local function determine_object_fates(scope, created_objects, is_change_statement)
	--: is(scope, AccessScope)
	--: is(created_objects, Map(Number, Boolean))
	--: is(is_change_statement, Function({ record_encoding.StatementAddress, String, Number }, { Boolean }))
	--: returns(ObjectFates)
	local database, source_number, fates = scope.database, find_source_number(scope), {}
	--: is(fates, ObjectFates)
	local parent_field = database:find_name_number("of")
	-- Considers only the statements about this object.
	local function get_fate_by_other_statements(object_number)
		--: is(object_number, Number)
		--: returns(Optional(ObjectFate))
		local found_fate = nil
		--: is(found_fate, Optional(ObjectFate))
		for _, address in ipairs(database:list_statement_addresses(object_number, nil)) do
			local value, change_number = database:get_statement_value(object_number, address.field, address.source, address.item, nil)
			if value and change_number and not is_change_statement(address, value, change_number) then
				if address.source == 0 or address.source == source_number then return "keep" end
				found_fate = "delete"
			end
		end
		return found_fate
	end
	-- The outermost ancestor that the same change created.
	local function find_outermost_created_parent(start_number)
		--: is(start_number, Number)
		--: returns(Number)
		local object_number = start_number
		for _ = 1, MAX_PARENT_DEPTH do
			local parent_number = database:get_parent(object_number, nil)
			if not parent_number or not created_objects[parent_number] or parent_number == start_number then break end
			object_number = parent_number
		end
		return object_number
	end
	for object_number in pairs(created_objects) do
		database:pause_if_due()
		local fate, outermost_number = get_fate_by_other_statements(object_number), find_outermost_created_parent(object_number)
		for _, child_number in ipairs(parent_field and database:list_linking_objects(parent_field, object_number, 0, 2 ^ 31) or {}) do
			if not created_objects[child_number] and database:get_parent(child_number, nil) == object_number then
				fate = fate or "delete"
				for _, descendant_id in ipairs(list_object_tree_ids(scope, database:get_object_id(child_number))) do
					if get_fate_by_other_statements(database:find_object_number(descendant_id) or 0) == "keep" then fate = "keep" end
				end
			end
		end
		if fate and fates[outermost_number] ~= "keep" then fates[outermost_number] = fate end
	end
	local all_fates = {}
	--: is(all_fates, ObjectFates)
	for object_number in pairs(created_objects) do
		local fate = fates[find_outermost_created_parent(object_number)]
		if fate then all_fates[object_number] = fate end
	end
	return all_fates
end

-- Reverts what a change wrote, as part of another change. What was written since stays, as does what is deleted now.
local function revert_change(scope, change_number, encoded_addresses, result)
	--: is(scope, AccessScope)
	--: is(change_number, Number)
	--: is(encoded_addresses, String)
	--: is(result, UndoResult)
	--: returns()
	local database = scope.database
	local parent_field, deleted_field = database:find_name_number("of"), database:find_name_number("gone")
	local noted = {}
	--: is(noted, Map(String, Boolean))
	local function note_changed(object_number)
		--: is(object_number, Number)
		--: returns()
		local id = database:get_object_id(object_number)
		if noted[id] then return end
		noted[id], result.changed_object_ids[#result.changed_object_ids + 1] = true, id
	end
	local function note_unreverted(object_number, field_number, reason)
		--: is(object_number, Number); is(field_number, Number)
		--: is(reason, UnrevertedReason)
		--: returns()
		local id = database:get_object_id(object_number)
		local key = id .. field_number .. reason
		if noted[key] then return end
		local unreverted_field = { id = id, field = database:get_name(field_number), unreverted_reason = reason }
		--: is(unreverted_field, UnrevertedField)
		noted[key], result.unreverted_fields[#result.unreverted_fields + 1] = true, unreverted_field
	end
	-- Whether the current statement is still what that change left, and nobody has written it again.
	local function is_change_statement(address, value, written_by)
		--: is(address, record_encoding.StatementAddress)
		--: is(value, String); is(written_by, Number)
		--: returns(Boolean)
		if written_by == change_number then return true end
		local value_then, written_by_then = database:get_statement_value(address.object_number, address.field, address.source, address.item, change_number)
		return value_then ~= nil and value_then == value and written_by_then ~= nil and database:find_original_change(address, value, written_by) == database:find_original_change(address, value_then, written_by_then)
	end
	local function is_unchanged_since(address)
		--: is(address, record_encoding.StatementAddress)
		--: returns(Boolean)
		local value, written_by = database:get_statement_value(address.object_number, address.field, address.source, address.item, nil)
		if value and written_by then return is_change_statement(address, value, written_by) end
		return database:get_statement_value(address.object_number, address.field, address.source, address.item, change_number) == nil
	end
	-- Reads the current statement and the one before the change.
	local function read_undo_target(address)
		--: is(address, record_encoding.StatementAddress)
		--: returns(UndoTarget)
		local current_value, current_change = database:get_statement_value(address.object_number, address.field, address.source, address.item, nil)
		local previous_value, previous_change = database:get_statement_value(address.object_number, address.field, address.source, address.item, change_number - 1)
		local target = { current_value = current_value, current_change = current_change, is_unchanged_since = is_unchanged_since(address), reverted_value = previous_value, reverted_value_change = previous_change }
		--: is(target, UndoTarget)
		return target
	end
	-- Each is needed twice, and reading one costs as much as writing. Only for the parent and the deletion, so object and source identify
	-- it.
	local deletion_targets, parent_targets = {}, {}
	--: is(deletion_targets, Map(Number, UndoTarget))
	--: is(parent_targets, Map(Number, UndoTarget))
	local function get_statement_key(address)
		--: is(address, record_encoding.StatementAddress)
		--: returns(Number)
		return address.source * 2 ^ 32 + address.object_number
	end
	-- Computed before anything is reverted, because the objects can depend on each other.
	-- unreverted_reasons: Why nothing of an object is reverted. created_objects: Exist only since the change. present_objects: Exist and
	-- aren't deleted. returning_objects: Deleted or missing now, but not after the undo. disappearing_objects: The opposite. new_parents:
	-- The parent after the undo, 0 for none.
	local unreverted_reasons, created_objects, present_objects, returning_objects, disappearing_objects, new_parents, visited, value_count = {}, {}, {}, {}, {}, {}, {}, 0
	--: is(unreverted_reasons, Map(Number, UnrevertedReason))
	--: is(created_objects, Map(Number, Boolean))
	--: is(present_objects, Map(Number, Boolean))
	--: is(returning_objects, Map(Number, Boolean))
	--: is(disappearing_objects, Map(Number, Boolean))
	--: is(new_parents, Map(Number, Number))
	--: is(visited, Map(Number, Boolean))
	record_encoding.for_each_address(encoded_addresses, function(object_number, field_number, source_number, item_number)
		--: is(object_number, Number); is(field_number, Number); is(source_number, Number); is(item_number, Number)
		database:pause_if_due()
		value_count = value_count + 1
		if not visited[object_number] then
			visited[object_number] = true
			local was_there = database:had_statements(object_number, change_number - 1)
			local is_there = database:had_statements(object_number, nil)
			present_objects[object_number] = is_there and not database:is_deleted(object_number, nil)
			if is_there and not is_object_accessible(scope, database:get_object_id(object_number)) then
				unreverted_reasons[object_number] = "moved_out"
			elseif present_objects[object_number] and not was_there then
				created_objects[object_number] = true
			elseif not is_there and was_there then
				returning_objects[object_number] = true
			end
		end
		if item_number ~= 0 or field_number ~= parent_field and field_number ~= deleted_field or unreverted_reasons[object_number] then return end
		local address = { object_number = object_number, field = field_number, source = source_number, item = item_number }
		--: is(address, record_encoding.StatementAddress)
		local target = read_undo_target(address)
		local targets = field_number == parent_field and parent_targets or deletion_targets
		targets[get_statement_key(address)] = target
		if not target.is_unchanged_since then return end
		local previous_value = target.reverted_value
		if field_number == parent_field then
			new_parents[object_number] = previous_value and record_encoding.decode_link(previous_value) or 0
		elseif previous_value ~= "t" then
			returning_objects[object_number] = returning_objects[object_number] or not present_objects[object_number]
		elseif present_objects[object_number] then
			disappearing_objects[object_number] = true
		end
	end)
	database:set_expected_value_count(value_count)
	-- Whether an object will exist and not be deleted. depth: Objects can be nested in a circle.
	local function will_be_present(object_number, depth)
		--: is(object_number, Number); is(depth, Number)
		--: returns(Boolean)
		local is_present = present_objects[object_number]
		if is_present == nil then is_present = not is_deleted_or_reverted(database, object_number) end
		if disappearing_objects[object_number] or unreverted_reasons[object_number] == "deleted" or not (is_present or returning_objects[object_number]) then return false end
		if not returning_objects[object_number] or depth > MAX_PARENT_DEPTH then return true end
		local parent_number = new_parents[object_number] or database:get_parent(object_number, nil) or 0
		return parent_number == 0 or will_be_present(parent_number, depth + 1)
	end
	for object_number in pairs(visited) do
		database:pause_if_due()
		local new_parent = new_parents[object_number] or 0
		-- A deleted object stays as it is, and nothing is restored into a deleted parent.
		if not unreverted_reasons[object_number] and (not present_objects[object_number] and not returning_objects[object_number] or returning_objects[object_number] and not will_be_present(object_number, 0)
			or new_parent ~= 0 and not created_objects[object_number] and not disappearing_objects[object_number] and not will_be_present(new_parent, 0)) then
			unreverted_reasons[object_number] = "deleted"
		end
	end
	local fates = determine_object_fates(scope, created_objects, function(address, value, written_by)
		if written_by == change_number then return true end
		-- What was added to an object since can be older than that change.
		local _, written_by_then = database:get_statement_value(address.object_number, address.field, address.source, address.item, change_number)
		return written_by_then == change_number and is_change_statement(address, value, written_by)
	end)
	-- A removed statement no longer has a change that wrote it.
	local removed_statements, handled_deletions = {}, {}
	--: is(removed_statements, Map(String, Boolean))
	-- By get_statement_key: deletions that were already handled. A change can have written an address twice.
	--: is(handled_deletions, Map(Number, Boolean))
	record_encoding.for_each_address(encoded_addresses, function(object_number, field_number, source_number, item_number)
		--: is(object_number, Number); is(field_number, Number); is(source_number, Number); is(item_number, Number)
		local reason = unreverted_reasons[object_number]
		if reason then
			-- A deletion can be reverted even if another author deleted the object before. The object stays deleted then.
			local statement_key = source_number * 2 ^ 32 + object_number
			if field_number == deleted_field and handled_deletions[statement_key] then return end
			local deletion_target = field_number == deleted_field and deletion_targets[statement_key]
			if reason ~= "deleted" or not deletion_target or not deletion_target.is_unchanged_since or deletion_target.reverted_value ~= "t" then return note_unreverted(object_number, field_number, reason) end
		end
		if fates[object_number] == "keep" then return note_unreverted(object_number, field_number, "changed") end
		if fates[object_number] then return end
		local address = { object_number = object_number, field = field_number, source = source_number, item = item_number }
		--: is(address, record_encoding.StatementAddress)
		local known_target = item_number == 0 and (field_number == parent_field and parent_targets[get_statement_key(address)] or field_number == deleted_field and deletion_targets[get_statement_key(address)]) or nil
		if known_target then
			-- The address was written twice and is already reverted, so the value read before is outdated.
			local targets = field_number == parent_field and parent_targets or deletion_targets
			targets[get_statement_key(address)] = nil
			if field_number == deleted_field then handled_deletions[get_statement_key(address)] = true end
		end
		local target = known_target or read_undo_target(address)
		local current_value, current_change, previous_value = target.current_value, target.current_change, target.reverted_value
		if current_change and database:is_current_change(current_change) or not current_value and removed_statements[record_encoding.encode_address(address, 0)] then return end
		if not target.is_unchanged_since then return note_unreverted(object_number, field_number, current_value == previous_value and "already_reverted" or "changed") end
		if current_value == previous_value and current_change == target.reverted_value_change then return end
		local effective_value_before = database:get_effective_value(object_number, field_number, item_number, nil)
		database:write_statement(object_number, field_number, source_number, item_number, previous_value, true)
		if not previous_value then removed_statements[record_encoding.encode_address(address, 0)] = true end
		if effective_value_before ~= (database:get_effective_value(object_number, field_number, item_number, nil)) then note_changed(object_number) else note_unreverted(object_number, field_number, "same_value_by_others") end
	end)
	for object_number, fate in pairs(fates) do
		if fate == "delete" and not database:is_deleted(object_number, nil) then
			local parent_number = database:get_parent(object_number, nil)
			if not parent_number or not created_objects[parent_number] then
				for _, descendant_id in ipairs(list_object_tree_ids(scope, database:get_object_id(object_number))) do
					if not database:is_deleted(database:find_object_number(descendant_id) or 0, nil) then note_changed(database:find_object_number(descendant_id) or 0) end
				end
				delete_object(scope, database:get_object_id(object_number))
			end
		end
	end
end

-- Undo is a change like any other, so it can be synchronized and appears in the history. Redo reverts the undo.
local function undo_or_redo(scope, undo_name, direction, on_complete)
	--: is(scope, AccessScope)
	--: is(undo_name, String)
	--: is(direction, store_database.UndoDirection)
	--: is(on_complete, Optional(UndoCallback))
	--: returns(Optional(UndoResult))
	local database, changed_object_ids, unreverted_fields = scope.database, {}, {}
	--: is(changed_object_ids, List(String))
	--: is(unreverted_fields, List(UnrevertedField))
	local result = { changed_object_ids = changed_object_ids, unreverted_fields = unreverted_fields, undo_change_number = nil }
	--: is(result, UndoResult)
	local target_change = 0
	local is_done = run_or_queue_change(scope, "", function()
		local prefix = direction == "redo" and "again: " or "take back: "
		return "\0" .. record_encoding.encode_leb128(#prefix) .. prefix .. "\3" .. record_encoding.encode_leb128(target_change)
	end, function()
		-- Read only here, because another process may have changed something until now.
		target_change = database:find_next_undo_step(undo_name, direction) or 0
		local reverted_change = direction == "redo" and database:get_undoing_change(target_change) or target_change
		local change = database:get_change(reverted_change)
		if not change then return end
		database:set_undone_change(reverted_change)
		revert_change(scope, reverted_change, change.encoded_addresses, result)
		-- If there was nothing to revert, the next undo is about another change. Otherwise, nobody could ever get past this one.
		local has_written = database:has_written()
		if has_written then result.undo_change_number = database:get_last_change_number() + 1 end
		database:set_undo_state(target_change, not has_written and "settled" or direction == "redo" and "applied" or "undone")
	end, function(error_message)
		database.changes:record_change("doing/" .. undo_name)
		database.changes:record_change("doing/any")
		if on_complete then on_complete(error_message, not error_message and result or nil) end
	end)
	database.changes:record_change("doing/" .. undo_name)
	database.changes:record_change("doing/any")
	return is_done and result or nil
end

-- Writes what the author of this scope said after a change. The user also says what others said then, if they say something else now. So
-- the object looks as it did, and no program's statements change.
local function restore_object_state(scope, id, change_number, only_field)
	--: is(scope, AccessScope)
	--: is(id, String)
	--: is(change_number, Number)
	--: is(only_field, Optional(String))
	--: returns()
	local database, source_number, is_user = scope.database, find_source_number(scope), scope.author.program == ""
	local object_number, field_number, parent_field = database:find_object_number(id), only_field and database:find_name_number(only_field), database:find_name_number("of")
	if object_number and database:was_ever_changed(object_number) and not is_object_accessible(scope, id) then error("this can't be changed here", 0) end
	if not object_number or not source_number or only_field and not field_number then return end
	-- Its statements stay, so it can be restored.
	if is_user and not only_field and not database:had_statements(object_number, change_number) then
		if database:had_statements(object_number, nil) and not database:is_deleted(object_number, nil) then delete_object(scope, id) end
		return
	end
	local addresses = database:list_statement_addresses(object_number, field_number)
	local function restore_statement(address, value)
		--: is(address, record_encoding.StatementAddress)
		--: is(value, Optional(String))
		--: returns()
		write_value(scope, id, database:get_name(address.field), address.item ~= 0 and database:get_object_id(address.item) or nil, value)
	end
	for _, address in ipairs(addresses) do
		-- Objects in a limited store stay in it.
		if address.source == source_number and not (scope.root_id and address.field == parent_field) then
			local value = database:get_statement_value(object_number, address.field, source_number, address.item, change_number)
			if value ~= database:get_statement_value(object_number, address.field, source_number, address.item, nil) then restore_statement(address, value) end
		end
	end
	if not is_user then return end
	for _, address in ipairs(addresses) do
		if address.source ~= 0 and not (scope.root_id and address.field == parent_field) then
			local value = database:get_effective_value(object_number, address.field, address.item, change_number)
			if value ~= (database:get_effective_value(object_number, address.field, address.item, nil)) then restore_statement(address, value or record_encoding.ENCODED_NULL) end
		end
	end
end

-- What is handed out ------------------------------------------------------------------------------------------------------

local create_object_snapshot, create_stored_object, create_store

function create_object_snapshot(scope, id)
	--: is(scope, AccessScope)
	--: is(id, String)
	--: returns(ObjectSnapshot)
	local function create_snapshots(ids)
		--: is(ids, List(String))
		--: returns(List(ObjectSnapshot))
		local snapshots = {}
		--: is(snapshots, List(ObjectSnapshot))
		for i, linked_object_id in ipairs(ids) do snapshots[i] = create_object_snapshot(scope, linked_object_id) end
		return snapshots
	end
	local snapshot = nil
	--: is(snapshot, Optional(ObjectSnapshot))
	local new_snapshot = {
		id = id,
		structured_data_reference = function() return { referenced_object_snapshot = snapshot } end,
		text = function(field) return get_text(scope, id, field) end,
		number = function(field) return get_number(scope, id, field) end,
		flag = function(field) return get_boolean(scope, id, field) end,
		link = function(field)
			local linked_object_id = get_linked_object_id(scope, get_encoded_value(scope, id, field))
			return linked_object_id and create_object_snapshot(scope, linked_object_id)
		end,
		links = function(field) return create_snapshots(list_linked_object_ids(scope, id, field)) end,
		content = function(field) return create_content(scope, get_encoded_value(scope, id, field)) end,
		structured_data = function(field)
			return decode_structured_data_for_scope(scope, get_encoded_value(scope, id, field), function(referenced_id)
				--: is(referenced_id, String)
				return create_object_snapshot(scope, referenced_id).structured_data_reference
			end)
		end,
		list_child_objects = function(with_deleted) return create_snapshots(list_child_object_ids(scope, id, with_deleted)) end,
		is_deleted = function() return get_boolean(scope, id, "gone") == true end,
	}
	--: is(new_snapshot, ObjectSnapshot)
	snapshot = new_snapshot
	return new_snapshot
end

local function create_past_scope(scope, change_number)
	--: is(scope, AccessScope)
	--: is(change_number, Number)
	--: returns(AccessScope)
	return { database = scope.database, shared_state = scope.shared_state, issued_records = scope.issued_records, author = scope.author, root_id = scope.root_id, as_of_change = change_number }
end

-- Undo reverts only what was done through this record, so its name is only valid within what the record is about.
local function create_undo_history(scope, subject_id, name)
	--: is(scope, AccessScope)
	--: is(subject_id, String); is(name, String)
	--: returns(UndoHistory)
	if not record_encoding.is_utf8(name) then error("not a name: it isn't UTF-8", 0) end
	local undo_name = table.concat({ scope.author.program, subject_id, name }, "\0")
	local database = scope.database
	return {
		change = function(description, run_change, on_complete) return run_or_queue_change(scope, undo_name, function() return encode_description(scope, description) end, run_change, on_complete) end,
		describe_next_steps = function()
			database.changes:record_read("doing/" .. undo_name)
			database.changes:record_read("doing/*")
			local undo_change, redo_change = database:find_next_undo_step(undo_name, "undo"), database:find_next_undo_step(undo_name, "redo")
			return undo_change and decode_description(scope, undo_change), redo_change and decode_description(scope, redo_change)
		end,
		undo_last_change = function(on_complete) return undo_or_redo(scope, undo_name, "undo", on_complete) end,
		redo_last_change = function(on_complete) return undo_or_redo(scope, undo_name, "redo", on_complete) end,
	}
end

-- All undo histories of one name by this author, on any object: undo reverts the last change of all of them.
local function create_combined_undo_history(scope, name)
	--: is(scope, AccessScope)
	--: is(name, String)
	--: returns(CombinedUndoHistory)
	local database, author_prefix, name_suffix = scope.database, scope.author.program .. "\0", "\0" .. name
	local function is_accessible_undo_name(undo_name)
		--: is(undo_name, String)
		--: returns(Boolean)
		local subject_id = undo_name:sub(1, #author_prefix) == author_prefix and undo_name:sub(-#name_suffix) == name_suffix and undo_name:sub(#author_prefix + 1, -#name_suffix - 1)
		return subject_id and (subject_id == "" or is_object_accessible(scope, subject_id)) or false
	end
	local function find_last_name(direction)
		--: is(direction, store_database.UndoDirection)
		--: returns(Optional(String))
		database.changes:record_read("doing/any")
		local undo_name, change_number = database:find_last_undo_name(is_accessible_undo_name, direction)
		local _, newest_change = database:find_last_undo_name(is_accessible_undo_name, "undo")
		-- After a new change, nobody expects redo to apply what was undone before it.
		if direction == "redo" and change_number and newest_change and newest_change > change_number then return nil end
		return undo_name
	end
	local function undo_or_redo_last(direction, on_complete)
		--: is(direction, store_database.UndoDirection)
		--: is(on_complete, Optional(UndoCallback))
		--: returns(Optional(UndoResult))
		local undo_name = find_last_name(direction)
		return undo_name and undo_or_redo(scope, undo_name, direction, on_complete) or nil
	end
	return {
		describe_next_steps = function()
			local undo_name, redo_name = find_last_name("undo"), find_last_name("redo")
			local undo_change, redo_change = undo_name and database:find_next_undo_step(undo_name, "undo"), redo_name and database:find_next_undo_step(redo_name, "redo")
			return undo_change and decode_description(scope, undo_change), redo_change and decode_description(scope, redo_change)
		end,
		undo_last_change = function(on_complete) return undo_or_redo_last("undo", on_complete) end,
		redo_last_change = function(on_complete) return undo_or_redo_last("redo", on_complete) end,
	}
end

function create_stored_object(scope, id)
	--: is(scope, AccessScope)
	--: is(id, String)
	--: returns(StoredObject)
	local function create_stored_objects(ids)
		--: is(ids, List(String))
		--: returns(List(StoredObject))
		local objects = {}
		--: is(objects, List(StoredObject))
		for i, linked_object_id in ipairs(ids) do objects[i] = create_stored_object(scope, linked_object_id) end
		return objects
	end
	local function create_value_reference(field, is_after_change)
		--: is(field, String)
		--: is(is_after_change, Boolean)
		-- A value that can't be read can't be read through a description either.
		if field ~= "title" and scope.database:find_object_number(id) and scope.database:was_ever_changed(scope.database:find_object_number(id) or 0) and not is_object_accessible(scope, id) then
			error("only the title of this can be read here", 0)
		end
		local reference = { object_id = id, referenced_field = field, is_after_change = is_after_change }
		--: is(reference, DescriptionPart)
		scope.issued_records.issued_description_parts[reference] = { object_id = id, referenced_field = field, is_after_change = is_after_change }
		return reference
	end
	local function read_referenced_object(referenced_id)
		--: is(referenced_id, String)
		--: returns(StructuredDataReference)
		return create_stored_object(scope, referenced_id).structured_data_reference
	end
	local object = nil
	--: is(object, Optional(StoredObject))
	local function structured_data_reference() return { referenced_stored_object = object } end
	--: is(structured_data_reference, StructuredDataReference)
	local new_object = {
		id = id,
		structured_data_reference = structured_data_reference,
		text = function(field) return get_text(scope, id, field) end,
		number = function(field) return get_number(scope, id, field) end,
		flag = function(field) return get_boolean(scope, id, field) end,
		link = function(field)
			local linked_object_id = get_linked_object_id(scope, get_encoded_value(scope, id, field))
			return linked_object_id and create_stored_object(scope, linked_object_id)
		end,
		links = function(field) return create_stored_objects(list_linked_object_ids(scope, id, field)) end,
		content = function(field) return create_content(scope, get_encoded_value(scope, id, field)) end,
		list_child_objects = function(with_deleted) return create_stored_objects(list_child_object_ids(scope, id, with_deleted)) end,
		is_deleted = function() return get_boolean(scope, id, "gone") == true end,
		list_field_statements = function(field)
			get_encoded_value(scope, id, field)
			local database, statements = scope.database, {}
			--: is(statements, List(FieldStatement))
			local object_number, field_number = database:find_object_number(id), database:find_name_number(field)
			if not object_number or not field_number then return statements end
			for _, address in ipairs(database:get_statements(object_number)) do
				local value, written_by = nil, nil
				if address.field == field_number then value, written_by = database:get_statement_value(object_number, field_number, address.source, 0, nil) end
				local change = written_by and database:get_change(written_by)
				if value and change then
					statements[#statements + 1] = { value = record_encoding.decode_plain_value(value), linked_object_id = get_linked_object_id(scope, value), content = create_content(scope, value),
						read_structured_data = function() return decode_structured_data_for_scope(scope, value, read_referenced_object) end, author = { program = change.program_name, version = change.program_version } }
				end
			end
			table.sort(statements, function(a, b)
				--: is(a, FieldStatement)
				--: is(b, FieldStatement)
				return a.author.program < b.author.program
			end)
			return statements
		end,
		is_field_fixed_by_user_statement = function(field)
			get_encoded_value(scope, id, field)
			local database = scope.database
			local object_number, field_number = database:find_object_number(id), database:find_name_number(field)
			if scope.author.program == "" or not object_number or not field_number then return false end
			return database:get_statement_value(object_number, field_number, 0, 0, nil) ~= nil
		end,
		structured_data = function(field) return decode_structured_data_for_scope(scope, get_encoded_value(scope, id, field), read_referenced_object) end,
		set_structured_data = function(field, structured_data)
			if structured_data == nil then return write_value(scope, id, field, nil, record_encoding.ENCODED_NULL) end
			if FIELDS_WITH_FIXED_MEANING[field] then error("this field holds no structured data: " .. field, 0) end
			-- Encoding gives numbers to the referenced objects, which only a change may do.
			if current_authors[scope.database] ~= scope.author then error("nothing is written outside of a change of this author", 0) end
			write_value(scope, id, field, nil, encode_structured_data_for_scope(scope, structured_data))
		end,
		create_snapshot = function() return create_object_snapshot(scope, id) end,
		set = function(field, value)
			if value == nil then write_value(scope, id, field, nil, record_encoding.ENCODED_NULL) else write_value(scope, id, field, nil, record_encoding.encode_value(value)) end
		end,
		set_link = function(field, linked_object)
			local linked_object_id = linked_object and get_linkable_object_id(scope, linked_object)
			local database = scope.database
			if linked_object_id and field == "of" and is_deleted_or_reverted(database, database:ensure_object_number(linked_object_id)) then error("what this would be on is deleted", 0) end
			write_value(scope, id, field, nil, linked_object_id and record_encoding.encode_link(scope.database:ensure_object_number(linked_object_id)) or record_encoding.ENCODED_NULL)
		end,
		set_content = function(field, content)
			if not content then return write_value(scope, id, field, nil, record_encoding.ENCODED_NULL) end
			local reference, database, files = scope.issued_records.issued_contents[content], scope.database, scope.shared_state.content_storage
			if not reference or not files then error("this is no content of this store", 0) end
			-- A content that nothing refers to is deleted some time later. During a change, nobody can delete it.
			if not database:is_known_content(reference.hash) and not files:has_content(reference.hash) then error("this content no longer exists, because it was never used", 0) end
			write_value(scope, id, field, nil, record_encoding.encode_content_reference(reference.hash, reference.size))
		end,
		remove_own_statement = function(field) write_value(scope, id, field, nil, nil) end,
		add_object_link = function(field, linked_object, position) write_value(scope, id, field, get_linkable_object_id(scope, linked_object), record_encoding.encode_value(position)) end,
		remove_link = function(field, linked_object) write_value(scope, id, field, get_linkable_object_id(scope, linked_object), record_encoding.ENCODED_NULL) end,
		delete = function() delete_object(scope, id) end,
		restore = function() restore_object(scope, id) end,
		describe_value_before = function(field) return create_value_reference(field, false) end,
		describe_value_after = function(field) return create_value_reference(field, true) end,
		change = function(description, run_change, on_complete) return run_or_queue_change(scope, "", function() return encode_description(scope, description) end, run_change, on_complete) end,
		get_undo_history = function(name) return create_undo_history(scope, id, name) end,
		list_past_values = function(field, before_change, max_count) return list_past_values(scope, id, field, before_change or math.huge, max_count or DEFAULT_MAX_COUNT, read_referenced_object) end,
		at = function(change_number) return create_object_snapshot(create_past_scope(scope, change_number), id) end,
		log = function(before_change, max_count)
			get_encoded_value(scope, id, "of")
			return list_changes_to_objects(scope, { id }, before_change or 2 ^ 53, max_count or DEFAULT_MAX_COUNT)
		end,
		restore_state = function(change_number, field) restore_object_state(scope, id, change_number, field) end,
	}
	--: is(new_object, StoredObject)
	object = new_object
	scope.issued_records.issued_objects[new_object] = { scope = scope, id = id }
	scope.issued_records.issued_object_references[structured_data_reference] = { scope = scope, id = id }
	return new_object
end

-- Finding -----------------------------------------------------------------------------------------------------------------

-- Whether a statement of another descendant can make the condition false, so all of them have to be known.
local function needs_whole_tree(condition)
	--: is(condition, property.Condition)
	--: returns(Boolean)
	if condition.discriminator == "not" then return true end
	if condition.discriminator ~= "any of" then return false end
	for _, nested_condition in ipairs(condition.conditions) do if needs_whole_tree(nested_condition) then return true end end
	return false
end

-- Translates a query for query_results.
local function create_object_query(scope, query)
	--: is(scope, AccessScope)
	--: is(query, Query)
	--: returns(query_results.ObjectQuery)
	local database, root_id, includes_parts, links = scope.database, scope.root_id, query.with_parts == true, {}
	local object_types, object_type_names = query.object_type, nil
	--: is(object_type_names, Optional(List(String)))
	-- Copied, as the caller can change its list later.
	if type(object_types) == "string" then object_type_names = { object_types }
	elseif object_types then
		local copied_names = {}
		--: is(copied_names, List(String))
		for i, name in ipairs(object_types) do copied_names[i] = name end
		object_type_names = copied_names
	end
	local function is_of_queried_type(object_number, as_of_change)
		--: is(object_number, Number); is(as_of_change, Optional(Number))
		--: returns(Boolean)
		local queried_names = object_type_names
		if not queried_names then return true end
		local own_type = database:get_object_type(object_number, as_of_change)
		if own_type == 0 then return false end
		for _, name in ipairs(queried_names) do if own_type == database:find_name_number(name) then return true end end
		return false
	end
	--: is(links, List(query_results.LinkCondition))
	-- Copied, because the caller can change its table later.
	for field, ids in pairs(query.links or {}) do
		local required_ids = type(ids) == "string" and { ids } or ids
		--: is(required_ids, List(String))
		for _, id in ipairs(required_ids) do links[#links + 1] = { field = field, id = id } end
	end
	-- indexed_conditions: Those that the index can find objects by. whole_tree_conditions: Those that need all descendants.
	local conditions, indexed_conditions, whole_tree_conditions, has_unindexed_conditions = {}, {}, {}, false
	--: is(conditions, List(property.Condition)); is(indexed_conditions, List(query_results.IndexedCondition)); is(whole_tree_conditions, List(property.Condition))
	for _, condition in ipairs(property.case_fold_conditions(query.conditions or {})) do
		if includes_parts and needs_whole_tree(condition) then whole_tree_conditions[#whole_tree_conditions + 1], has_unindexed_conditions = condition, true else
			conditions[#conditions + 1] = condition
			-- Creating cursors already queries the index of the whole store. For a smaller store, even the time would reveal something.
			if not root_id and database.property_index:create_condition_cursors(condition)[1] then indexed_conditions[#indexed_conditions + 1] = { condition = condition, position_in_query = #conditions } else has_unindexed_conditions = true end
		end
	end
	-- Whether an object by itself meets a requirement: one of the links, or after them, one of the conditions.
	-- A name or object that doesn't exist yet can be created later, so it's looked up each time.
	local function object_meets_requirement(object_number, requirement_number, as_of_change)
		--: is(object_number, Number); is(requirement_number, Number)
		--: is(as_of_change, Optional(Number))
		--: returns(Boolean)
		local link = links[requirement_number]
		if not link then
			return property.matches_case_folded_conditions(database:get_searchable_properties(object_number, as_of_change), { conditions[requirement_number - #links] }) == true
		end
		local field_number, linked_number = database:find_name_number(link.field), database:find_object_number(link.id)
		if not field_number or not linked_number then return false end
		local single_value = database:get_effective_value(object_number, field_number, 0, as_of_change)
		if single_value and record_encoding.decode_link(single_value) == linked_number then return true end
		if single_value and record_encoding.is_structured_data(single_value) then
			for _, referenced_number in ipairs(record_encoding.list_structured_data_references(single_value).referenced_object_numbers) do if referenced_number == linked_number then return true end end
		end
		local item_value = database:get_effective_value(object_number, field_number, linked_number, as_of_change)
		return item_value ~= nil and item_value ~= record_encoding.ENCODED_NULL
	end
	local requirement_count = #links + #conditions
	local function never_matches() return false end
	--: is(never_matches, query_results.MatchStepFunction)
	local function always_matches() return true end
	--: is(always_matches, query_results.MatchStepFunction)
	local function create_match_step_function(object_number, as_of_change, changed_children, met_requirement)
		--: is(object_number, Number); is(met_requirement, Optional(Number))
		--: is(as_of_change, Optional(Number))
		--: is(changed_children, Optional(Map(Number, List(Number))))
		--: returns(query_results.MatchStepFunction)
		if database:is_deleted(object_number, as_of_change) or root_id and not is_object_accessible(scope, database:get_object_id(object_number)) then return never_matches end
		if not is_of_queried_type(object_number, as_of_change) then return never_matches end
		if requirement_count + #whole_tree_conditions == 0 then return database:had_statements(object_number, as_of_change) and always_matches or never_matches end
		local missing_requirements, parent_field = {}, database:find_name_number("of")
		--: is(missing_requirements, List(Number))
		for i = 1, requirement_count do if i ~= met_requirement and not object_meets_requirement(object_number, i, as_of_change) then missing_requirements[#missing_requirements + 1] = i end end
		if #missing_requirements == 0 and #whole_tree_conditions == 0 then return always_matches end
		if not includes_parts then return never_matches end
		local tree_numbers, known_objects, tree_index, last_child, tree_properties = { object_number }, { [object_number] = true }, 1, 0, {}
		--: is(tree_properties, List(property.Property))
		if #whole_tree_conditions > 0 then for i, own_property in ipairs(database:get_searchable_properties(object_number, as_of_change)) do tree_properties[i] = own_property end end
		if not parent_field then return #missing_requirements == 0 and property.matches_case_folded_conditions(tree_properties, whole_tree_conditions) == true and always_matches or never_matches end
		--: is(tree_numbers, List(Number))
		--: is(known_objects, Map(Number, Boolean))
		local function check_child(child_number)
			--: is(child_number, Number)
			--: returns()
			if known_objects[child_number] or database:get_parent(child_number, as_of_change) ~= tree_numbers[tree_index] or database:is_deleted(child_number, as_of_change) then return end
			tree_numbers[#tree_numbers + 1], known_objects[child_number] = child_number, true
			for i = #missing_requirements, 1, -1 do if object_meets_requirement(child_number, missing_requirements[i] or 0, as_of_change) then table.remove(missing_requirements, i) end end
			if #whole_tree_conditions > 0 then for _, child_property in ipairs(database:get_searchable_properties(child_number, as_of_change)) do tree_properties[#tree_properties + 1] = child_property end end
		end
		return function(max_count)
			local parent_number = tree_numbers[tree_index]
			if not parent_number then return false end
			local child_numbers = database:list_linking_objects(parent_field, parent_number, last_child, max_count)
			for _, child_number in ipairs(child_numbers) do check_child(child_number) end
			local last_listed = child_numbers[max_count]
			if last_listed then
				last_child = last_listed
			else
				for _, child_number in ipairs(changed_children and changed_children[parent_number] or {}) do check_child(child_number) end
				tree_index, last_child = tree_index + 1, 0
			end
			if #missing_requirements == 0 and #whole_tree_conditions == 0 then return true end
			if not tree_numbers[tree_index] then return #missing_requirements == 0 and property.matches_case_folded_conditions(tree_properties, whole_tree_conditions) == true end
			return nil
		end
	end
	return { object_type_names = object_type_names, sort_field = query.order, links = links, includes_parts = includes_parts, indexed_conditions = indexed_conditions, has_unindexed_conditions = has_unindexed_conditions, root_object_id = root_id, create_match_step_function = create_match_step_function, object_meets_requirement = object_meets_requirement,
		is_object_accessible = function(object_number) return is_object_accessible(scope, database:get_object_id(object_number)) end }
end

function create_store(scope)
	--: is(scope, AccessScope)
	--: returns(Store)
	local database, root_id = scope.database, scope.root_id
	local function is_accessible_id(id)
		--: is(id, String)
		--: returns(Boolean)
		local object_number = database:find_object_number(id)
		return object_number ~= nil and database:was_ever_changed(object_number) and is_object_accessible(scope, id)
	end
	return {
		find_object = function(id) return is_accessible_id(id) and create_stored_object(scope, id) or nil end,
		create_incoming_content = function()
			local files, shared_state = scope.shared_state.content_storage, scope.shared_state
			if not files then return nil, "this store was opened without its contents" end
			local incoming, error_message = files:create_incoming_file()
			if not incoming then return nil, error_message end
			local is_finished, first_error = false, nil
			--: is(first_error, Optional(String))
			return {
				write = function(bytes)
					if is_finished then return nil, "this is over" end
					local ok, append_error = incoming:append(bytes)
					first_error = first_error or append_error
					return ok, append_error
				end,
				finish = function(on_complete)
					if is_finished then error("this is over", 0) end
					is_finished = true
					incoming:close()
					-- Part of the bytes would be a different content.
					if first_error then
						files:remove_incoming_file(incoming.name)
					end
					shared_state.queue_content(incoming.name, nil, on_complete, first_error)
				end,
				cancel = function()
					if is_finished then return end
					is_finished = true
					incoming:close()
					files:remove_incoming_file(incoming.name)
				end,
			}
		end,
		create_object = function() return create_stored_object(scope, hash.hex_from_bytes(database.random_bytes(16))) end,
		-- A limited store has its own names. Otherwise, a program could find out what exists outside.
		get_named_object = function(name) return create_stored_object(scope, hash.hex_from_bytes(hash.sha256((root_id and "in " .. root_id .. "\0" or "") .. name)):sub(1, 32)) end,
		change = function(description, run_change, on_complete) return run_or_queue_change(scope, "", function() return encode_description(scope, description) end, run_change, on_complete) end,
		get_undo_history = function(name) return create_undo_history(scope, root_id or "", name) end,
		get_combined_undo_history = function(name) return create_combined_undo_history(scope, name) end,
		find_objects = function(query)
			return scope.shared_state.object_lists:find_objects(create_object_query(scope, query))
		end,
		create_limited_store = function(object)
			local id = get_linkable_object_id(scope, object)
			if not is_object_accessible(scope, id) then error("this isn't in here", 0) end
			return create_store({ database = database, shared_state = scope.shared_state, issued_records = scope.issued_records, author = scope.author, root_id = id, as_of_change = nil })
		end,
		log = function(before_change, max_count) return list_store_changes(scope, before_change or 2 ^ 53, max_count or DEFAULT_MAX_COUNT) end,
		find_last_change_until = function(unix_seconds) return database:find_last_change_until(unix_seconds) end,
		at = function(change_number)
			local past_scope = create_past_scope(scope, change_number)
			return {
				find_object = function(id) return is_accessible_id(id) and create_object_snapshot(past_scope, id) or nil end,
				find_objects = function(query) return scope.shared_state.object_lists:find_past_objects(create_object_query(scope, query), change_number) end,
			}
		end,
		restore_objects = function(change_number)
			local object_numbers, known_objects = {}, {}
			--: is(object_numbers, List(Number))
			--: is(known_objects, Map(Number, Boolean))
			database:for_each_changed_object(change_number, 2 ^ 53, 2 ^ 31, function(object_number)
				--: is(object_number, Number)
				if not known_objects[object_number] then object_numbers[#object_numbers + 1], known_objects[object_number] = object_number, true end
			end)
			for _, object_number in ipairs(object_numbers) do
				local id = database:get_object_id(object_number)
				if is_object_accessible(scope, id) then restore_object_state(scope, id, change_number, nil) end
			end
		end,
	}
end

function M.open(options)
	--: is(options, StoreOptions)
	--: returns(Optional(StoreManager), Optional(String))
	local opened_database, error_message = store_database.open_store_database({ library = options.library, memory = options.memory, path = options.path, random_bytes = options.random_bytes, now_unix_seconds = options.now_unix_seconds,
		now_ms = options.now_ms, is_helped = options.store_worker ~= nil })
	if not opened_database then return nil, error_message end
	local database, issued_objects, issued_description_parts, issued_contents = opened_database, weak_map(), weak_map(), weak_map()
	local issued_object_references, issued_content_references = weak_map(), weak_map()
	--: is(issued_object_references, Map(Function({}, { StructuredDataReferenceTarget }), IssuedObject))
	--: is(issued_content_references, Map(Function({}, { StructuredDataReferenceTarget }), ContentReference))
	--: is(issued_contents, Map(Content, ContentReference))
	--: is(issued_objects, Map(StoredObject, IssuedObject))
	--: is(issued_description_parts, Map(DescriptionPart, ValueReference))
	local issued_records = { issued_objects = issued_objects, issued_object_references = issued_object_references, issued_content_references = issued_content_references, issued_description_parts = issued_description_parts, issued_contents = issued_contents }
	--: is(issued_records, IssuedRecords)
	local queued_changes = {}
	--: is(queued_changes, List(QueuedChange))
	local schedule_processing, store_worker = options.schedule_processing or function() end, options.store_worker
	-- Waiting for this process to sync, without a worker process.
	local sync_callbacks = {}
	--: is(sync_callbacks, List(Function({}, {})))
	local function is_worker_running()
		--: returns(Boolean)
		return store_worker ~= nil and store_worker.is_running()
	end
	local function notify_pending_work() if store_worker and store_worker.is_running() then store_worker.notify_pending_work() else schedule_processing() end end
	local user_scope = nil
	--: is(user_scope, Optional(AccessScope))
	-- import_jobs: Contents that this process stores, without a worker process.
	local files, import_jobs, pending_import_count, progress_notified_at_ms = options.content_files, {}, 0, 0
	--: is(import_jobs, List({ step = content_files.StoreContentStep, done = Function({ Optional(String), Optional(Number), Optional(String) }, {}) }))
	-- earlier_error: The content is already lost. This is also reported later rather than at once.
	local function queue_content(name, path, on_complete, earlier_error)
		--: is(name, String)
		--: is(path, Optional(String))
		--: is(on_complete, Function({ Optional(Content), Optional(String) }, {}))
		--: is(earlier_error, Optional(String))
		--: returns()
		local refusal = earlier_error or not files and "this store was opened without its contents" or nil
		if not files or refusal then
			import_jobs[#import_jobs + 1] = { step = function() return true, nil, nil, refusal end, done = function(_, _, import_error) on_complete(nil, import_error) end }
			return schedule_processing()
		end
		pending_import_count = pending_import_count + 1
		local function finish(digest, size, error_message)
			--: is(digest, Optional(String)); is(size, Optional(Number)); is(error_message, Optional(String))
			--: returns()
			pending_import_count = pending_import_count - 1
			database.changes:notify_readers("taking")
			on_complete(digest and user_scope and create_content(user_scope, record_encoding.encode_content_reference(digest, size or 0)) or nil, error_message)
		end
		local function store_in_this_process()
			import_jobs[#import_jobs + 1] = { step = files:create_store_step_function(name, path), done = finish }
			schedule_processing()
		end
		database.changes:notify_readers("taking")
		if not store_worker or not store_worker.is_running() then return store_in_this_process() end
		store_worker.store_content(name, path, function(is_done, digest, size, import_error) if is_done then finish(digest, size, import_error) else store_in_this_process() end end)
	end
	local shared_state = { now_ms = options.now_ms, object_lists = query_results.create_object_lists(database, options.memory, options.now_ms, schedule_processing, notify_pending_work), queued_changes = queued_changes, schedule_processing = schedule_processing, notify_database_work = notify_pending_work, log = options.log,
		content_storage = files, queue_content = queue_content }
	--: is(shared_state, SharedState)
	user_scope = { database = database, shared_state = shared_state, issued_records = issued_records, author = USER_AUTHOR, root_id = nil, as_of_change = nil }
	local function create_author_copy(author)
		--: is(author, Author)
		--: returns(Author)
		if author.program == "" or author.program:find("\0", 1, true) then error("a program needs a name", 0) end
		if not record_encoding.is_utf8(author.program .. "\n" .. author.version) then error("not a name: it isn't UTF-8", 0) end
		-- Copied, so nobody can change the author afterward.
		return { program = author.program, version = author.version }
	end
	return {
		user_store = create_store({ database = database, shared_state = shared_state, issued_records = issued_records, author = USER_AUTHOR, root_id = nil, as_of_change = nil }),
		create_program_store = function(author, object)
			local program_author = create_author_copy(author)
			local issued_object = object and issued_objects[object]
			if object and not issued_object then error("this is no thing of this store", 0) end
			return create_store({ database = database, shared_state = shared_state, issued_records = issued_records, author = program_author, root_id = issued_object and issued_object.id, as_of_change = nil })
		end,
		create_program_store_that_never_waits_to_write = function(author)
			return create_store({ database = database, shared_state = shared_state, issued_records = issued_records, author = create_author_copy(author), root_id = nil, as_of_change = nil, does_not_wait_to_write = true })
		end,
		detect_external_changes = function()
			local has_changed = database:detect_external_changes()
			-- Another version may have written, which has to be made up for.
			if has_changed then notify_pending_work() end
			return has_changed
		end,
		erase_objects = function(objects, description, on_complete)
			--: is(objects, List(StoredObject)); is(description, List(DescriptionPart)); is(on_complete, Optional(CompletionCallback))
			local scope = { database = database, shared_state = shared_state, issued_records = issued_records, author = USER_AUTHOR, root_id = nil, as_of_change = nil }
			--: is(scope, AccessScope)
			local ids = {} --: is(ids, List(String))
			for i, object in ipairs(objects) do
				local issued_object = issued_objects[object]
				if not issued_object then error("this is no thing of this store", 0) end
				ids[i] = issued_object.id
			end
			return run_or_queue_change(scope, "", function() return encode_description(scope, description) end, function()
				for _, id in ipairs(ids) do
					for _, descendant_id in ipairs(list_object_tree_ids(scope, id)) do
						local object_number = database:find_object_number(descendant_id)
						if object_number then database:erase_object(object_number) end
					end
				end
			end, on_complete)
		end,
		read_object_ids_written_by_changes = function(position, skipped_author_program_name)
			local written_objects_part = database:read_object_numbers_written_by_changes(position and position.next_read_change_number or 1, position and position.next_read_byte_offset or 0, position and position.next_read_context_object_number or 0, position and position.loaded_addresses_written_by_change, skipped_author_program_name)
			if not written_objects_part then return nil end
			local ids = {}
			--: is(ids, List(String))
			for i, object_number in ipairs(written_objects_part.changed_object_numbers) do ids[i] = database:get_object_id(object_number) end
			return { object_ids_written_by_changes = ids, following_change_history_position = { next_read_change_number = written_objects_part.following_change_number, next_read_byte_offset = written_objects_part.following_byte_offset, next_read_context_object_number = written_objects_part.following_context_object_number, loaded_addresses_written_by_change = written_objects_part.following_loaded_addresses_written_by_change } }
		end,
		get_latest_change_number = function()
			database.changes:record_read("*")
			return database:get_last_change_number()
		end,
		import_file = function(path, on_complete) queue_content(files and files:create_incoming_name() or "", path, on_complete) end,
		get_pending_import_count = function()
			database.changes:record_read("taking")
			return pending_import_count
		end,
		get_content_path = function(content)
			local reference = issued_contents[content]
			if not reference or not files then error("this is no content of this store", 0) end
			return files:get_path(reference.hash)
		end,
		process_pending_work = function(max_run_ms)
			local started_at_ms = options.now_ms()
			-- In the order of importance: the user's changes, then the lists on the screen, then what nobody notices.
			local is_queue_empty = run_queued_changes(database, shared_state, true, max_run_ms)
			local has_paused_change = database.pausable_change ~= nil
			if has_paused_change and started_at_ms - progress_notified_at_ms >= PROGRESS_INTERVAL_MS then
				progress_notified_at_ms = started_at_ms
				database.changes:notify_readers("waiting")
			end
			-- Lists that wait for objects to be sorted.
			local has_no_requested_orders = database:retry_requested_orders()
			if not has_no_requested_orders and store_worker then store_worker.notify_pending_work() end
			-- Each kind of work gets its share.
			local has_more_work, is_locked = shared_state.object_lists:process_pending_work(has_paused_change and 0 or max_run_ms), false
			-- One piece per call: someone waits for it, but not for the next frame.
			local import_job = import_jobs[1]
			if import_job then
				local is_done, digest, size, import_error = import_job.step()
				if is_done then
					table.remove(import_jobs, 1)
					import_job.done(digest, size, import_error)
				end
			end
			-- At least one step, however long the rest took.
			if not has_more_work and is_queue_empty and not is_worker_running() then
				do
					has_more_work, is_locked = database:finish_erasing(function(digest, erased_at_unix_seconds)
						--: is(digest, String); is(erased_at_unix_seconds, Number)
						if files then files:remove_erased_content(digest, erased_at_unix_seconds) end
					end)
				end
				if not has_more_work then repeat has_more_work, is_locked = database:process_pending_work() until not has_more_work or is_locked or options.now_ms() - started_at_ms >= max_run_ms end
				if sync_callbacks[1] and database:sync_to_disk() then
					local callbacks = sync_callbacks
					sync_callbacks = {}
					for _, callback in ipairs(callbacks) do callback() end
				end
				if is_locked then has_more_work = false end
				is_locked = is_locked or sync_callbacks[1] ~= nil
			end
			-- Lists can now use what was just sorted.
			if has_more_work or has_paused_change or import_jobs[1] or shared_state.object_lists:process_pending_work(0) then return 0 end
			return (is_locked or not is_queue_empty or not database:retry_requested_orders()) and RETRY_DELAY_MS or nil
		end,
		get_pending_change_count = function()
			database.changes:record_read("waiting")
			return #queued_changes, database:get_change_progress()
		end,
		sync = function(on_synced)
			if not is_worker_running() and not database.pausable_change and database:sync_to_disk() then return true end
			local function sync_later()
				sync_callbacks[#sync_callbacks + 1] = on_synced
				schedule_processing()
			end
			if store_worker and store_worker.is_running() then store_worker.sync(function(is_synced) if is_synced then on_synced() else sync_later() end end) else sync_later() end
			return false
		end,
		close = function()
			local last_progress_at_ms, queued_count = options.now_ms(), #queued_changes
			while not run_queued_changes(database, shared_state, false, CLOSE_TIMEOUT_MS) and options.now_ms() - last_progress_at_ms < CLOSE_TIMEOUT_MS do
				-- The timeout only counts without progress.
				if #queued_changes < queued_count or database.pausable_change then last_progress_at_ms, queued_count = options.now_ms(), #queued_changes end
			end
			if queued_changes[1] then options.log(#queued_changes .. " changes are lost, as another process was writing all the time") end
			if pending_import_count > 0 then options.log(pending_import_count .. " contents weren't in yet and are lost") end
			if store_worker then store_worker.close() end
			database:close()
			return #queued_changes
		end,
	}
end

M.StoreWorker = StoreWorker
return M
