-- Reads and writes the SQLite file of a store: the current statements about each object, their history, and the changes that made them.
-- It doesn't check who may see or write what. object_store.store does that, so programs must never get this. docs/store.md has the
-- guarantees.
--
-- - Objects, names (of fields, object types and programs) and changes are numbers here. A statement has an address (object, field, source,
--   item) and a value, encoded as in record_encoding. Source 0 is the user, item 0 a single value, change 0 the time before all changes.
-- - An at_change parameter selects the state after that change. nil: The current state.
-- - Statements are only written inside the callback of make_change.
-- - `changes` is notified of everything that is written, also by other processes once detect_external_changes has found it. Its keys are
--   object ids, "parts/" and the id of an object whose parts changed, "doing/" and an undo name, and "doing/any" for all undo names.
-- - process_pending_work does what would take too long in a change: it updates the property index (see is_unindexed) and sorts the objects
--   of a type by another field (see is_sorted).
local property_index = require("search.property_index")
local c_sqlite = require("c.sqlite")
local changes = require("object_store.change_tracking")
local memories = require("bind.memory")
local record_encoding = require("object_store.record_encoding")
local property = require("search.property")
local sqlite_database = require("object_store.sqlite_database")
local search_folding = require("unicode.search_folding")
local hash = require("web.hash")

local M = {}

--: local Statement = record_encoding.EncodedStatement
--: local Address = record_encoding.StatementAddress
--: StoreDatabaseOptions = { library = c_sqlite.Library, memory = memories.Memory, path = String, random_bytes = Function({ Number }, { String }), now_unix_seconds = Function({}, { Number }),
--:     now_ms = Function({}, { Number }), is_helped = Optional(Boolean) }
--: is_data_type(StoreDatabaseOptions)
-- encoded_description: Can be set until the callback of make_change returns. undo_name: "" if the change can't be undone by name.
--: NewChange = { encoded_description = String, program_name = String, program_version = String, undo_name = String }
-- has_waited: Whether the change has already waited in a queue. If another process is writing, make_change then returns at once.
-- max_run_ms: After this time, the change is paused at the next pause_if_due(), and continue_change has to be called.
--: ChangeTiming = { has_waited = Boolean, max_run_ms = Number }
-- applied: It can be undone. undone: It can be redone. settled: Neither.
--: UndoState = OneOf("applied", "undone", "settled")
--: UndoDirection = OneOf("undo", "redo")
-- When a value was current. ended_by_change: nil if it still is.
--: StatementPeriod = { began_by_change = Number, ended_by_change = Optional(Number) }
-- position_key: Sorts the item among the others of its set.
--: SetItem = { item_number = Number, position_key = String }
--: StoredChange = { change_number = Number, made_at_unix_seconds = Number, encoded_description = String, program_name = String, program_version = String, encoded_addresses = String }
--: ChangedAddresses = { change_number = Number, encoded_addresses = String }
--: extends(StoredChange, ChangedAddresses)
-- undo_name_number: 0 for none. undone_change: The change that this one undoes, or 0.
--: ChangeOrigin = { undo_name_number = Number, undone_change = Number }
-- undone_change: The change that this one undoes, or 0.
-- address_parts, address_chunks: The encoded addresses written so far. Many parts are joined into a chunk.
-- last_object_number: The object of the previous address, which the encoding of the next one refers to.
-- first_new_object_number: Objects from this number on were created during this change.
-- difference_counts: By encoded address, the length of the chain of differences that the replaced value had, for when it's replaced again.
--: ActiveChange = { change_number = Number, undo_name = String, undone_change = Number, address_parts = List(String), address_chunks = List(String), last_object_number = Number, first_new_object_number = Number, difference_counts = Map(String, Number) }
-- A row of the table `sorted` (object type, field, sort key) or `links` (field, target) for an object.
--: ListRow = { table = String, first_key = Number, second_key = Number, value = Optional(sqlite_database.SqliteValue) }
--: ListRowsByKey = Map(String, ListRow)
--: SetItemAddress = { field = Number, item = Number }
-- The position of an object in a sort order.
--: SortedPosition = { object_number = Number, sort_key = sqlite_database.SqliteValue }
--: SortOrder = { type_name_number = Number, field = Number }
--: SearchableObject = { object_number = Number, properties = List(property.Property) }
--: PreparedStatementsByName = Map(String, sqlite_database.PreparedStatement)
-- Everything that belongs to one database connection. While a change is paused, reads use another connection, which doesn't see the change.
--: ConnectionState = { database = sqlite_database.Database, prepared_statements = PreparedStatementsByName, cached_records = Map(Number, List(Statement)), last_change_by_object = Map(Number, Number), cached_record_count = Number,
--:     unflushed_records = Map(Number, List(Statement)), previous_list_rows = Map(Number, ListRowsByKey), set_items_by_object = Map(Number, List(SetItemAddress)), is_field_written = Map(Number, Boolean), unflushed_record_count = Number,
--:     id_by_object_number = Map(Number, String), object_number_by_id = Map(String, Number), name_number_by_text = Map(String, Number), name_by_number = Map(Number, String), origin_by_change = Map(Number, ChangeOrigin),
--:     sort_fields_by_type = Map(Number, List(Number)), orders_fingerprint = Optional(String), unsorted_orders = List(SortOrder), cached_searchable_object = Optional(SearchableObject), active_change = Optional(ActiveChange) }
-- A change that runs in steps.
-- suspend(): Pauses it. Called at the first opportunity after suspend_at_ms.
-- expected_value_count: nil if unknown.
-- connection_state: Its connection while it's paused.
-- finish_change(): Returns whether the change was stored, or throws its error.
--: PausableChange = { resume = Function({}, { Boolean }), suspend = Function({}, {}), suspend_at_ms = Number, written_value_count = Number, expected_value_count = Optional(Number), connection_state = Optional(ConnectionState), finish_change = Function({}, { Boolean }) }

-- The user_version of the file. A store with another version isn't opened.
local VERSION = 6
-- Added to format 6 without changing its number, so that versions without structured data can still open the store. They leave these tables
-- as they are, so what those versions write is looked at later (rebuild_data_derived_from_object_written_by_other_version).
-- objects_with_structured_data: The objects that have ever had structured data. changed: things.changed as of the last write by a version
-- that knows structured data, so another number there means that another version wrote the object.
-- structured_data_references: The objects that each object refers to in the effective value of a field. Like links, for structured data.
local STRUCTURED_DATA_TABLES_SQL = [[
create table if not exists objects_with_structured_data (object_number integer primary key, change_number_of_last_known_write integer);
create table if not exists structured_data_references (referring_object_number, field_name_number, referenced_object_number,
	primary key (referring_object_number, field_name_number, referenced_object_number)) without rowid;
create index if not exists structured_data_reference_targets on structured_data_references (field_name_number, referenced_object_number, referring_object_number);
]]
-- sorted: The objects of each type by title, and by each other field that a list was requested by (see orders). Without deleted objects.
-- orders.is_made: 0 while the objects are still being sorted by that field. They are processed in the order of their titles, and `value`
--   and `thing` are the position of the last one.
-- links: The objects that link to each object, including deleted ones.
-- unread: Objects whose entry in the property index is outdated. `done` is no longer used.
-- changes.n: The order in which changes arrived in this store. place and number: Identify a change in every copy of the store.
-- contents: All contents that a change has ever referred to. object_store.content_files has the files.
-- uses: The objects that have ever referred to a content. Stores that were upgraded from version 5 also have object 0 here, for every
--   content that they had then, because it wasn't known which objects referred to it. No object has that number, so erasing never removes
--   these contents.
-- dropped: Erased contents whose files may still exist, and when they were erased.
-- store.has_erased: The write-ahead log can still contain erased data.
-- changes.undone: 1 if undone by the change undone_by, 2 if it can't be undone or redone. undoes: The change that this one undoes.
local TABLES_SQL = [[
create table store (place integer not null, last integer not null, settled integer not null, has_erased integer not null default 0);
create table names (n integer primary key, text text not null unique);
create table things (n integer primary key, id text not null unique, changed integer, record blob not null default x'');
create table long (thing, field, source, value blob not null, primary key (thing, field, source)) without rowid;
create table items (thing, field, source, item, made integer not null, value blob not null, primary key (thing, field, source, item)) without rowid;
create table past (thing, field, source, item, ended, made integer not null, value blob not null, primary key (thing, field, source, item, ended)) without rowid;
create table changes (n integer primary key, place integer not null, number integer not null, time integer not null, program integer not null,
	version integer not null, says blob not null, doing integer, undone integer not null default 0, wrote blob not null,
	undoes integer not null default 0, undone_by integer not null default 0);
create index doings on changes (doing, undone, n) where doing is not null;
create table sorted (kind, field, value, thing, primary key (kind, field, value, thing)) without rowid;
create table links (field, target, thing, primary key (field, target, thing)) without rowid;
create table orders (kind, field, is_made integer not null, value, thing, primary key (kind, field)) without rowid;
create table unread (thing integer primary key, done integer not null);
create table contents (hash blob primary key, size integer not null) without rowid;
create table uses (hash blob, thing, primary key (hash, thing)) without rowid;
create index used on uses (thing);
create table dropped (hash blob primary key, time integer not null) without rowid;
]] .. property_index.TABLES_SQL

local SQL = {
	last = "select last from store",
	advance = "update store set last = ?",
	store_log = "pragma wal_checkpoint(passive)",
	log_length = "pragma wal_checkpoint(noop)",
	store_all_log = "pragma wal_checkpoint(restart)",
	settle = "update store set settled = settled + 1",
	name = "select n from names where text = ?",
	names = "select n from names",
	text = "select text from names where n = ?",
	add_name = "insert into names (text) values (?) returning n",
	find = "select n from things where id = ?",
	newest = "select max(n) from things",
	thing = "select id, changed, record from things where n = ?",
	ids = "select n, id from things where n between ? and ?",
	add_thing = "insert into things (id) values (?) returning n",
	keep_record = "update things set record = ?, changed = ? where n = ?",
	long = "select value from long where thing = ? and field = ? and source = ?",
	keep_long = "insert or replace into long values (?, ?, ?, ?)",
	drop_long = "delete from long where thing = ? and field = ? and source = ?",
	item = "select made, value from items where thing = ? and field = ? and source = ? and item = ?",
	items = "select field, source, item, value from items where thing = ? and field = ?",
	all_items = "select field, source, item, value from items where thing = ?",
	keep_item = "insert or replace into items values (?, ?, ?, ?, ?, ?)",
	drop_item = "delete from items where thing = ? and field = ? and source = ? and item = ?",
	after = "select made, ended, value from past where thing = ? and field = ? and source = ? and item = ? and ended > ? order by ended",
	before = "select made, ended from past where thing = ? and field = ? and source = ? and item = ? and ended < ? order by ended desc limit ?",
	keep_past = "insert into past (thing, field, source, item, ended, made, value) values (?, ?, ?, ?, ?, ?, ?)",
	drop_past = "delete from past where thing = ? and field = ? and source = ? and item = ? and ended = ?",
	next_past = "select field, source, item from past where thing = ? and (field, source, item) > (?, ?, ?) order by field, source, item limit 1",
	change = "select time, says, program, version, wrote from changes where n = ?",
	add_change = "insert into changes (n, place, number, time, program, version, says, doing, wrote, undoes) values (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
	maker = "select doing, undoes from changes where n = ?",
	undone_by = "select undone_by from changes where n = ?",
	wrote_since = "select n, wrote from changes where n > ? and n <= ? order by n limit ?",
	number_and_program_of_change_from = "select n, program from changes where n >= ? order by n limit 1",
	written_addresses_of_change = "select wrote from changes where n = ?",
	until_time = "select n from changes where time <= ? order by n desc limit 1",
	back = "select n from changes where doing = ? and undone = 0 order by n desc limit 1",
	forth = "select n from changes where doing = ? and undone = 1 order by n limit 1",
	all_back = "select doing, n from changes where doing is not null and undone = 0 order by n desc",
	all_forth = "select doing, undone_by from changes where doing is not null and undone = 1 order by undone_by desc",
	mark = "update changes set undone = ?, undone_by = ? where n = ?",
	no_forth = "update changes set undone = 2 where doing = ? and undone = 1",
	add_sorted = "insert or ignore into sorted values (?, ?, ?, ?)",
	drop_sorted = "delete from sorted where kind = ? and field = ? and value = ? and thing = ?",
	add_links = "insert or ignore into links values (?, ?, ?)",
	drop_links = "delete from links where field = ? and target = ? and thing = ?",
	linking = "select thing from links where field = ?1 and target = ?2 and thing > ?3 union select referring_object_number from structured_data_references where field_name_number = ?1 and referenced_object_number = ?2 and referring_object_number > ?3 order by 1 limit ?4",
	add_object_with_structured_data = "insert or ignore into objects_with_structured_data values (?, ?)",
	has_structured_data = "select 1 from objects_with_structured_data where object_number = ?",
	keep_structured_data_change = "update objects_with_structured_data set change_number_of_last_known_write = (select changed from things where n = ?1) where object_number = ?1",
	drop_object_with_structured_data = "delete from objects_with_structured_data where object_number = ?",
	references_of_field = "select referenced_object_number from structured_data_references where referring_object_number = ? and field_name_number = ?",
	add_reference = "insert or ignore into structured_data_references values (?, ?, ?)",
	drop_reference = "delete from structured_data_references where referring_object_number = ? and field_name_number = ? and referenced_object_number = ?",
	drop_references = "delete from structured_data_references where referring_object_number = ?",
	is_written_by_other_version = "select 1 from objects_with_structured_data s join things t on t.n = s.object_number where s.object_number = ? and t.changed is not s.change_number_of_last_known_write",
	next_written_by_other_version = "select s.object_number from objects_with_structured_data s join things t on t.n = s.object_number where s.object_number > ? and t.changed is not s.change_number_of_last_known_write order by s.object_number limit ?",
	first_sorted = "select thing, value from sorted where kind = ? and field = ? order by value, thing limit ?",
	next_sorted = "select thing, value from sorted where kind = ? and field = ? and (value, thing) > (?, ?) order by value, thing limit ?",
	orders = "select kind, field, is_made from orders",
	add_order = "insert or ignore into orders values (?, ?, ?, null, null)",
	order = "select value, thing from orders where kind = ? and field = ?",
	order_until = "update orders set value = ?, thing = ? where kind = ? and field = ?",
	order_made = "update orders set is_made = 1, value = null, thing = null where kind = ? and field = ?",
	add_unread = "insert or replace into unread values (?, 0)",
	next_unread = "select thing from unread order by thing limit ?",
	unread_after = "select thing from unread where thing > ? order by thing limit ?",
	drop_unread = "delete from unread where thing = ?",
	is_content = "select 1 from contents where hash = ?",
	add_content = "insert or ignore into contents values (?, ?)",
	is_unread = "select 1 from unread where thing = ?",
	add_use = "insert or ignore into uses values (?, ?)",
	uses_of = "select hash from uses where thing = ?",
	is_used = "select 1 from uses where hash = ? limit 1",
	drop_uses = "delete from uses where thing = ?",
	drop_content = "delete from contents where hash = ?",
	add_dropped = "insert or replace into dropped values (?, ?)",
	next_dropped = "select hash, time from dropped limit 1",
	drop_dropped = "delete from dropped where hash = ?",
	erase_record = "update things set record = x'', changed = null where n = ?",
	erase_long = "delete from long where thing = ?",
	erase_items = "delete from items where thing = ?",
	erase_past = "delete from past where thing = ?",
	restart_orders = "update orders set value = null, thing = null where thing = ? and is_made = 0",
	has_erased = "select has_erased from store",
	set_erased = "update store set has_erased = ?",
	empty_log = "pragma wal_checkpoint(truncate)",
}
--: is(SQL, Map(String, String))

-- Overwrites deleted data in the file.
local SECURE_DELETE_SQL = "pragma secure_delete = on"

-- Longer values have rows of their own, so that changing a title doesn't rewrite a long text.
local MAX_INLINE_VALUE_BYTES = 1000
-- The most differences in a row before a past value is stored completely.
local MAX_DIFFERENCE_COUNT = 1000
local MAX_CACHED_RECORDS = 2000
-- The same values as in object_store.sqlite_database.
local BUSY_TIMEOUT_MS, OPENING_BUSY_TIMEOUT_MS = 50, 5000
local MAX_UNFLUSHED_RECORDS = 1000
local MAX_CACHED_ORIGINS = 1000
-- With a worker process, this process only checkpoints from this many pages of 4 KB on. The worker can't restart the log while changes are
-- written without a pause, and the log would fill the disk.
local AUTOCHECKPOINT_PAGES = 16000
-- While the worker is checkpointing, this process can't. From this size on, changes wait until the whole log has been checkpointed.
local MAX_LOG_PAGES = 64000
local MAX_SORT_KEY_BYTES = 200
local MAX_ADDRESS_PARTS = 4096
-- Above this size, all readers are notified instead of those of each changed object.
local MAX_NOTIFIED_ADDRESS_BYTES = 50000
-- Limits for one step of process_pending_work, because other processes can't write meanwhile: how many objects it sorts or indexes, and
-- after how many ms it stops indexing. Tests set a smaller number.
M.WORK_LIMITS = { objects_per_step = 200 }
local WORK_LIMITS = M.WORK_LIMITS
local INDEXING_STEP_MS = 10
local StoreDatabase = {}
StoreDatabase.__index = StoreDatabase

local function clear_caches(self)
	--: is(self, StoreDatabase)
	--: returns()
	self.cached_records, self.last_change_by_object, self.cached_record_count, self.id_by_object_number, self.object_number_by_id, self.name_number_by_text, self.name_by_number, self.origin_by_change, self.cached_origin_count = {}, {}, 0, {}, {}, {}, {}, {}, 0
end

local function read_orders(self)
	--: is(self, StoreDatabase)
	--: returns()
	local sort_fields_by_type, unsorted_orders = {}, {}
	--: is(sort_fields_by_type, Map(Number, List(Number)))
	--: is(unsorted_orders, List(SortOrder))
	local query, order_numbers = self:get_prepared_statement("orders"), {}
	--: is(order_numbers, List(Number))
	query:for_each_row({}, function()
		for i = 1, 3 do order_numbers[#order_numbers + 1] = query:get_number(i) or 0 end
		local type_number = query:get_number(1) or 0
		local fields = sort_fields_by_type[type_number] or {}
		fields[#fields + 1] = query:get_number(2) or 0
		sort_fields_by_type[type_number] = fields
		if query:get_number(3) == 0 then unsorted_orders[#unsorted_orders + 1] = { type_name_number = type_number, field = query:get_number(2) or 0 } end
		return false
	end)
	local fingerprint = table.concat(order_numbers, " ")
	if fingerprint ~= self.orders_fingerprint then self.sort_fields_by_type, self.unsorted_orders, self.orders_fingerprint = sort_fields_by_type, unsorted_orders, fingerprint end
end

function M.open_store_database(options)
	--: is(options, StoreDatabaseOptions)
	--: returns(Optional(StoreDatabase), Optional(String))
	local function describe_other_version(version)
		--: is(version, Number)
		--: returns(String)
		return "cannot open " .. options.path .. ": made by " .. (version < VERSION and "an older" or "a newer") .. " version of the app (its format is " .. version .. ", this version reads " .. VERSION .. ")"
	end
	-- Opening the file for writing would already change it.
	local existing_version, read_error = sqlite_database.read_user_version(options.library, options.path)
	if read_error then return nil, read_error end
	if existing_version and existing_version ~= 0 and existing_version ~= VERSION then return nil, describe_other_version(existing_version) end
	local database, error_message = sqlite_database.open_database(options.library, options.path)
	if not database then return nil, error_message end
	local opened_database, version = database, 0
	local is_opened, opening_error = pcall(function()
		opened_database:set_busy_timeout_ms(OPENING_BUSY_TIMEOUT_MS)
		opened_database:execute(SECURE_DELETE_SQL)
		local version_statement = opened_database:prepare("pragma user_version")
		version_statement:read_first_row({})
		version = version_statement:get_number(1) or 0
		if version == 0 then
			local is_done = opened_database:run_transaction(function()
				-- Another process may have created the tables since.
				version_statement:read_first_row({})
				version = version_statement:get_number(1) or 0
				if version ~= 0 then return end
				opened_database:execute(TABLES_SQL)
				opened_database:execute("pragma user_version = " .. VERSION)
				-- A random name for this copy of the store, unique among all copies. Name number 0 stays free for the user.
				local copy_name_statement = opened_database:prepare(SQL.add_name or "")
				copy_name_statement:read_first_row({ hash.hex_from_bytes(options.random_bytes(16)) })
				opened_database:prepare("insert into store (place, last, settled) values (?, 0, 0)"):execute({ copy_name_statement:get_number(1) or 0 })
				version = VERSION
			end)
			if not is_done then error("another process is writing", 0) end
		end
		opened_database:set_busy_timeout_ms(BUSY_TIMEOUT_MS)
	end)
	if not is_opened then
		opened_database:close()
		return nil, "cannot open " .. options.path .. ": " .. opening_error
	elseif version ~= VERSION then
		opened_database:close()
		return nil, describe_other_version(version)
	end
	local has_structured_data_tables, table_creation_error = pcall(function()
		if opened_database:prepare("select 1 from sqlite_master where name = 'structured_data_reference_targets'"):read_first_row({}) then return end
		opened_database:set_busy_timeout_ms(OPENING_BUSY_TIMEOUT_MS)
		if not opened_database:run_transaction(function() opened_database:execute(STRUCTURED_DATA_TABLES_SQL) end) then error("another process is writing", 0) end
		opened_database:set_busy_timeout_ms(BUSY_TIMEOUT_MS)
	end)
	if not has_structured_data_tables then
		opened_database:close()
		return nil, "cannot open " .. options.path .. ": " .. table_creation_error
	end
	local cached_records, unflushed_records, previous_list_rows, id_by_object_number, object_number_by_id, name_number_by_text, name_by_number, sort_fields_by_type, prepared_statements, unsorted_orders, requested_orders = {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}
	local last_change_by_object, set_items_by_object, is_field_written, origin_by_change = {}, {}, {}, {}
	--: is(origin_by_change, Map(Number, ChangeOrigin))
	--: is(last_change_by_object, Map(Number, Number))
	--: is(set_items_by_object, Map(Number, List(SetItemAddress)))
	--: is(is_field_written, Map(Number, Boolean))
	--: is(requested_orders, List(SortOrder))
	--: is(cached_records, Map(Number, List(Statement)))
	--: is(unflushed_records, Map(Number, List(Statement)))
	--: is(previous_list_rows, Map(Number, ListRowsByKey))
	--: is(id_by_object_number, Map(Number, String))
	--: is(object_number_by_id, Map(String, Number))
	--: is(name_number_by_text, Map(String, Number))
	--: is(name_by_number, Map(Number, String))
	--: is(sort_fields_by_type, Map(Number, List(Number)))
	--: is(prepared_statements, PreparedStatementsByName)
	--: is(unsorted_orders, List(SortOrder))
	local opened_store = nil
	--: is(opened_store, Optional(StoreDatabase))
	local new_property_index = property_index.create_property_index({ query_from_sql = function(sql)
		local store_database = opened_store or error("not open yet", 0)
		local existing_statement = store_database.prepared_statements[sql]
		if existing_statement then return existing_statement end
		local statement = store_database.database:prepare(sql)
		store_database.prepared_statements[sql] = statement
		return statement
	end, get_name_id = function(name, is_new)
		local store_database = opened_store
		if not store_database then return nil end
		if is_new then return store_database:ensure_name_number(name) end
		return store_database:find_name_number(name)
	end, list_name_ids = function() return opened_store and opened_store:list_name_numbers() or {} end, now_ms = options.now_ms })
	local self = setmetatable({ property_index = new_property_index, database = opened_database, random_bytes = options.random_bytes, now_unix_seconds = options.now_unix_seconds, memory = options.memory, prepared_statements = prepared_statements,
		changes = changes.create_change_log(), checked_other_version_writes_up_to_change = 0, full_check_after_object_number = nil, cached_records = cached_records, last_change_by_object = last_change_by_object, set_items_by_object = set_items_by_object, is_field_written = is_field_written, cached_record_count = 0, unflushed_records = unflushed_records, unflushed_record_count = 0, previous_list_rows = previous_list_rows, id_by_object_number = id_by_object_number, object_number_by_id = object_number_by_id,
		name_number_by_text = name_number_by_text, name_by_number = name_by_number, sort_fields_by_type = sort_fields_by_type, active_change = nil, last_notified_change = 0, place = 0, unsorted_orders = unsorted_orders, requested_orders = requested_orders, cached_searchable_object = nil,
		is_helped = options.is_helped == true, max_log_pages = MAX_LOG_PAGES, origin_by_change = origin_by_change, cached_origin_count = 0, orders_fingerprint = nil, library = options.library, path = options.path,
		now_ms = options.now_ms, pausable_change = nil, spare_connection = nil }, StoreDatabase)
	--: is(self.orders_fingerprint, Optional(String))
	--: is(self.pausable_change, Optional(PausableChange))
	--: is(self.spare_connection, Optional(ConnectionState))
	--: is(self.active_change, Optional(ActiveChange))
	--: is(self.cached_searchable_object, Optional(SearchableObject))
	opened_store = self
	for name, sql in pairs(SQL) do self.prepared_statements[name] = opened_database:prepare(sql) end
	local place_statement = opened_database:prepare("select place from store")
	place_statement:read_first_row({})
	self.place = place_statement:get_number(1) or 0
	self.last_notified_change = self:get_last_change_number()
	-- Another version may have written any object since the store was last open here, so all are looked at once.
	self.checked_other_version_writes_up_to_change, self.full_check_after_object_number = self.last_notified_change, 0
	--: is(self.full_check_after_object_number, Optional(Number))
	read_orders(self)
	-- An automatic checkpoint waits for the disk twice, which would delay a change. The worker does it instead.
	if options.is_helped then opened_database:execute(("pragma wal_autocheckpoint = %d"):format(AUTOCHECKPOINT_PAGES)) end
	return self
end

function StoreDatabase:close()
	--: returns()
	self.database:close()
	if self.spare_connection then self.spare_connection.database:close() end
end

function StoreDatabase:get_prepared_statement(name)
	--: is(name, String)
	--: returns(sqlite_database.PreparedStatement)
	local query = self.prepared_statements[name]
	if not query then error("no query " .. name, 0) end
	return query
end

function StoreDatabase:get_last_change_number()
	--: returns(Number)
	local statement = self:get_prepared_statement("last")
	statement:read_first_row({})
	return statement:get_number(1) or 0
end

-- Makes all changes so far survive a power failure. Returns false and does nothing if another process is writing.
function StoreDatabase:sync_to_disk()
	--: returns(Boolean)
	self.database:execute("pragma synchronous = full")
	local has_succeeded, is_done = pcall(function() return self.database:run_transaction(function() self:get_prepared_statement("settle"):execute({}) end) end)
	self.database:execute("pragma synchronous = normal")
	if not has_succeeded then error(is_done, 0) end
	return is_done
end

-- Moves the write-ahead log into the database file and waits for the disk, which can take long but blocks no one. For the worker.
-- Returns the number of pages in the log, and whether all of them were moved.
function StoreDatabase:checkpoint_log()
	--: returns(Number, Boolean)
	local query = self:get_prepared_statement("store_log")
	query:read_first_row({})
	local page_count, moved_page_count = query:get_number(2) or 0, query:get_number(3) or 0
	return page_count, query:get_number(1) == 0 and page_count == moved_page_count
end

-- Names and objects -------------------------------------------------------------------------------------------------------

function StoreDatabase:find_name_number(text)
	--: is(text, String)
	--: returns(Optional(Number))
	local known_number = self.name_number_by_text[text]
	if known_number then return known_number end
	local query = self:get_prepared_statement("name")
	if not query:read_first_row({ text }) then return nil end
	local name_number = query:get_number(1) or 0
	self.name_number_by_text[text], self.name_by_number[name_number] = name_number, text
	return name_number
end

function StoreDatabase:ensure_name_number(text)
	--: is(text, String)
	--: returns(Number)
	if not record_encoding.is_utf8(text) then error("not a name: it isn't UTF-8", 0) end
	local known_number = self:find_name_number(text)
	if known_number then return known_number end
	local query = self:get_prepared_statement("add_name")
	query:read_first_row({ text })
	local name_number = query:get_number(1) or 0
	self.name_number_by_text[text], self.name_by_number[name_number] = name_number, text
	return name_number
end

function StoreDatabase:list_name_numbers()
	--: returns(List(Number))
	local name_numbers, query = {}, self:get_prepared_statement("names")
	--: is(name_numbers, List(Number))
	query:for_each_row({}, function()
		name_numbers[#name_numbers + 1] = query:get_number(1) or 0
		return false
	end)
	return name_numbers
end

function StoreDatabase:get_name(name_number)
	--: is(name_number, Number)
	--: returns(String)
	local known_text = self.name_by_number[name_number]
	if known_text then return known_text end
	local query = self:get_prepared_statement("text")
	query:read_first_row({ name_number })
	local text = query:get_text_or_blob(1) or ""
	self.name_number_by_text[text], self.name_by_number[name_number] = name_number, text
	return text
end

-- Returns "" for the user.
function StoreDatabase:get_program_name(name_number)
	--: is(name_number, Number)
	--: returns(String)
	return name_number == 0 and "" or self:get_name(name_number)
end

function StoreDatabase:find_object_number(id)
	--: is(id, String)
	--: returns(Optional(Number))
	local known_number = self.object_number_by_id[id]
	if known_number then return known_number end
	local query = self:get_prepared_statement("find")
	if not query:read_first_row({ id }) then return nil end
	local object_number = query:get_number(1) or 0
	self.object_number_by_id[id], self.id_by_object_number[object_number] = object_number, id
	return object_number
end

-- Creates a number for an unknown id too, because a link can refer to an object without statements.
function StoreDatabase:ensure_object_number(id)
	--: is(id, String)
	--: returns(Number)
	local known_number = self:find_object_number(id)
	if known_number then return known_number end
	local query = self:get_prepared_statement("add_thing")
	query:read_first_row({ id })
	local object_number = query:get_number(1) or 0
	self.object_number_by_id[id], self.id_by_object_number[object_number] = object_number, id
	return object_number
end

function StoreDatabase:get_object_id(object_number)
	--: is(object_number, Number)
	--: returns(String)
	local known_id = self.id_by_object_number[object_number]
	if known_id then return known_id end
	local query = self:get_prepared_statement("thing")
	query:read_first_row({ object_number })
	local id = query:get_text_or_blob(1) or ""
	self.object_number_by_id[id], self.id_by_object_number[object_number] = object_number, id
	return id
end

-- Returns the ids in the order of the numbers.
function StoreDatabase:list_object_ids(object_numbers, count)
	--: is(object_numbers, memories.UInt32s)
	--: is(count, Number)
	--: returns(List(String))
	local ids, index_by_object_number, query, lowest_number, highest_number = {}, {}, self:get_prepared_statement("ids"), math.huge, 0
	--: is(ids, List(String))
	--: is(index_by_object_number, Map(Number, Number))
	for i = 0, count - 1 do
		local object_number = object_numbers:get(i)
		lowest_number, highest_number = math.min(lowest_number, object_number), math.max(highest_number, object_number)
		ids[i + 1], index_by_object_number[object_number] = "", i + 1
	end
	-- Reading a range of the table is much faster than single lookups, unless most of its rows aren't needed.
	if highest_number - lowest_number > count * 8 then
		for i = 1, count do ids[i] = self:get_object_id(object_numbers:get(i - 1)) end
		return ids
	end
	query:for_each_row({ lowest_number, highest_number }, function()
		local index = index_by_object_number[query:get_number(1) or 0]
		if index then ids[index] = query:get_text_or_blob(2) or "" end
		return false
	end)
	return ids
end

function StoreDatabase:was_ever_changed(object_number)
	--: is(object_number, Number)
	--: returns(Boolean)
	self:get_statements(object_number)
	return self.unflushed_records[object_number] ~= nil or self.last_change_by_object[object_number] ~= nil
end

-- Current statements ------------------------------------------------------------------------------------------------------

-- Returns whether nothing referred to the object before the current change.
function StoreDatabase:is_new_in_change(object_number)
	--: is(object_number, Number)
	--: returns(Boolean)
	local current = self.active_change
	return current ~= nil and object_number >= current.first_new_object_number and not self:was_ever_changed(object_number)
end

function StoreDatabase:get_statements(object_number)
	--: is(object_number, Number)
	--: returns(List(Statement))
	local known_statements = self.unflushed_records[object_number] or self.cached_records[object_number]
	if known_statements then return known_statements end
	local query = self:get_prepared_statement("thing")
	local is_found = query:read_first_row({ object_number })
	local statements, id = record_encoding.decode_record(is_found and query:get_text_or_blob(3) or ""), is_found and query:get_text_or_blob(1)
	if self.cached_record_count >= MAX_CACHED_RECORDS then self.cached_records, self.last_change_by_object, self.cached_record_count, self.id_by_object_number, self.object_number_by_id = {}, {}, 0, {}, {} end
	self.cached_records[object_number], self.cached_record_count, self.last_change_by_object[object_number] = statements, self.cached_record_count + 1, query:get_number(2)
	-- The id is usually needed as well.
	if id then self.id_by_object_number[object_number], self.object_number_by_id[id] = id, object_number end
	return statements
end

local function find_statement(self, object_number, field, source)
	--: is(self, StoreDatabase)
	--: is(object_number, Number); is(field, Number); is(source, Number)
	--: returns(Optional(Statement), Optional(Number))
	for i, statement in ipairs(self:get_statements(object_number)) do
		if statement.field == field and statement.source == source then return statement, i end
	end
	return nil
end

local function read_complete_value(self, object_number, statement)
	--: is(self, StoreDatabase)
	--: is(object_number, Number)
	--: is(statement, Statement)
	--: returns(String)
	if statement.encoded_value ~= "o" then return statement.encoded_value end
	local query = self:get_prepared_statement("long")
	query:read_first_row({ object_number, statement.field, statement.source })
	return query:get_text_or_blob(1) or record_encoding.ENCODED_NULL
end

-- Returns the value, the change that wrote it, and the number of differences in a row that lead back from it.
local function get_current_value(self, object_number, field, source, item)
	--: is(self, StoreDatabase)
	--: is(object_number, Number); is(field, Number); is(source, Number); is(item, Number)
	--: returns(Optional(String), Optional(Number), Optional(Number))
	if item == 0 then
		local statement = find_statement(self, object_number, field, source)
		if statement then return read_complete_value(self, object_number, statement), statement.written_by_change, statement.difference_count end
	else
		local query = self:get_prepared_statement("item")
		if query:read_first_row({ object_number, field, source, item }) then return query:get_text_or_blob(2), query:get_number(1), 0 end
	end
	return nil
end

-- History -----------------------------------------------------------------------------------------------------------------

function StoreDatabase:get_statement_value(object_number, field, source, item, at_change)
	--: is(object_number, Number); is(field, Number); is(source, Number); is(item, Number)
	--: is(at_change, Optional(Number))
	--: returns(Optional(String), Optional(Number))
	if not at_change then
		local value, written_by_change = get_current_value(self, object_number, field, source, item)
		return value, written_by_change
	end
	local current_value, current_change = get_current_value(self, object_number, field, source, item)
	if current_value and current_change and current_change <= at_change then return current_value, current_change end
	local requested_change, complete_value, differences, written_by_change = at_change, nil, {}, nil
	--: is(complete_value, Optional(String))
	--: is(differences, List(String))
	--: is(written_by_change, Optional(Number))
	-- The first value that ended after the change is the right one, if it had begun by then. If it's a difference, the following ones are
	-- needed too, up to a complete value.
	local query, is_complete, had_begun = self:get_prepared_statement("after"), false, true
	query:for_each_row({ object_number, field, source, item, requested_change }, function()
		local value = query:get_text_or_blob(3) or ""
		if not written_by_change then
			written_by_change = query:get_number(1) or 0
			had_begun = written_by_change <= requested_change
			if not had_begun then return true end
		end
		if record_encoding.is_difference(value) then
			differences[#differences + 1] = value
			return false
		end
		complete_value, is_complete = value, true
		return true
	end)
	if not had_begun then return nil end
	if not is_complete then
		-- The current value began later, so without a past value there was none at that time.
		if not current_value or not written_by_change then return nil end
		complete_value = current_value
	end
	local value = complete_value or ""
	if differences[1] then value = record_encoding.apply_differences(differences, value) end
	return value, written_by_change
end

-- Returns each address that ever had a value once. field: Only addresses of this field.
function StoreDatabase:list_statement_addresses(object_number, field)
	--: is(object_number, Number)
	--: is(field, Optional(Number))
	--: returns(List(Address))
	local addresses, known_addresses = {}, {}
	--: is(addresses, List(Address))
	--: is(known_addresses, Map(String, Boolean))
	local function add_address(address_field, source, item)
		--: is(address_field, Number); is(source, Number); is(item, Number)
		--: returns()
		local key = address_field .. " " .. source .. " " .. item
		if known_addresses[key] or field and address_field ~= field then return end
		known_addresses[key] = true
		addresses[#addresses + 1] = { object_number = object_number, field = address_field, source = source, item = item }
	end
	for _, statement in ipairs(self:get_statements(object_number)) do add_address(statement.field, statement.source, 0) end
	local items = self:get_prepared_statement(field and "items" or "all_items")
	items:for_each_row(field and { object_number, field } or { object_number }, function()
		add_address(items:get_number(1) or 0, items:get_number(2) or 0, items:get_number(3) or 0)
		return false
	end)
	-- Jumps from address to address instead of reading the whole history of each.
	local query, last_field, last_source, last_item = self:get_prepared_statement("next_past"), field or 0, -1, 0
	while query:read_first_row({ object_number, last_field, last_source, last_item }) do
		last_field, last_source, last_item = query:get_number(1) or 0, query:get_number(2) or 0, query:get_number(3) or 0
		if field and last_field ~= field then break end
		add_address(last_field, last_source, last_item)
	end
	return addresses
end

-- Returns up to max_count periods of the address that began before the change `before`, the latest first.
function StoreDatabase:list_statement_periods(address, before, max_count)
	--: is(address, Address)
	--: is(before, Number); is(max_count, Number)
	--: returns(List(StatementPeriod))
	local periods = {}
	--: is(periods, List(StatementPeriod))
	local object_number, field, source, item = address.object_number, address.field, address.source, address.item
	-- The period that contains the change `before` can have begun earlier.
	local after = self:get_prepared_statement("after")
	if after:read_first_row({ object_number, field, source, item, before - 1 }) then
		local written_by_change = after:get_number(1) or 0
		if written_by_change < before then periods[1] = { began_by_change = written_by_change, ended_by_change = after:get_number(2) } end
	else
		local _, written_by_change = get_current_value(self, object_number, field, source, item)
		if written_by_change and written_by_change < before then periods[1] = { began_by_change = written_by_change, ended_by_change = nil } end
	end
	local query = self:get_prepared_statement("before")
	query:for_each_row({ object_number, field, source, item, before, max_count }, function()
		periods[#periods + 1] = { began_by_change = query:get_number(1) or 0, ended_by_change = query:get_number(2) }
		return #periods >= max_count
	end)
	return periods
end

-- Returns the user's value, or else the one that a program wrote last, with the change that wrote it and its source.
function StoreDatabase:get_effective_value(object_number, field, item, at_change)
	--: is(object_number, Number); is(field, Number); is(item, Number)
	--: is(at_change, Optional(Number))
	--: returns(Optional(String), Number, Number)
	local value, written_by_change, effective_source = nil, -1, 0
	--: is(value, Optional(String))
	local user_value, user_change = self:get_statement_value(object_number, field, 0, item, at_change)
	if user_value and user_change then return user_value, user_change, 0 end
	if not at_change and item == 0 then
		for _, statement in ipairs(self:get_statements(object_number)) do
			if statement.field == field and statement.source ~= 0 and statement.written_by_change > written_by_change then value, written_by_change, effective_source = read_complete_value(self, object_number, statement), statement.written_by_change, statement.source end
		end
		return value, written_by_change, effective_source
	end
	local function consider_source(source)
		--: is(source, Number)
		--: returns()
		local source_value, source_change = self:get_statement_value(object_number, field, source, item, at_change)
		if source_value and source_change and source_change > written_by_change then value, written_by_change, effective_source = source_value, source_change, source end
	end
	if at_change then
		for _, address in ipairs(self:list_statement_addresses(object_number, field)) do
			if address.item == item and address.source ~= 0 then consider_source(address.source) end
		end
	else
		local items = self:get_prepared_statement("items")
		local sources = {}
		--: is(sources, List(Number))
		items:for_each_row({ object_number, field }, function()
			if items:get_number(3) == item then sources[#sources + 1] = items:get_number(2) or 0 end
			return false
		end)
		for _, source in ipairs(sources) do consider_source(source) end
	end
	return value, written_by_change, effective_source
end

-- Returns the items of a set, unsorted.
function StoreDatabase:list_set_items(object_number, field, at_change)
	--: is(object_number, Number); is(field, Number)
	--: is(at_change, Optional(Number))
	--: returns(List(SetItem))
	local set_items, known_items = {}, {}
	--: is(set_items, List(SetItem))
	--: is(known_items, Map(Number, Boolean))
	local item_numbers = {}
	--: is(item_numbers, List(Number))
	if at_change then
		for _, address in ipairs(self:list_statement_addresses(object_number, field)) do item_numbers[#item_numbers + 1] = address.item end
	else
		local query = self:get_prepared_statement("items")
		query:for_each_row({ object_number, field }, function()
			item_numbers[#item_numbers + 1] = query:get_number(3) or 0
			return false
		end)
	end
	for _, item in ipairs(item_numbers) do
		if item ~= 0 and not known_items[item] then
			known_items[item] = true
			local value = self:get_effective_value(object_number, field, item, at_change)
			local position_key = value and record_encoding.decode_plain_value(value)
			if type(position_key) == "string" then set_items[#set_items + 1] = { item_number = item, position_key = position_key } end
		end
	end
	return set_items
end

-- Sort orders and links ---------------------------------------------------------------------------------------------------

function StoreDatabase:is_deleted(object_number, at_change)
	--: is(object_number, Number)
	--: is(at_change, Optional(Number))
	--: returns(Boolean)
	local deleted_field = self:find_name_number("gone")
	return deleted_field ~= nil and (self:get_effective_value(object_number, deleted_field, 0, at_change)) == "t"
end

-- Returns 0 if the object has no type.
function StoreDatabase:get_object_type(object_number, at_change)
	--: is(object_number, Number)
	--: is(at_change, Optional(Number))
	--: returns(Number)
	local field = self:find_name_number("kind")
	local value = field and self:get_effective_value(object_number, field, 0, at_change)
	local type_name = value and record_encoding.decode_plain_value(value)
	return type(type_name) == "string" and self:find_name_number(type_name) or 0
end

-- Returns at most the given number of bytes, without splitting a UTF-8 character.
local function truncate_text(text, max_bytes)
	--: is(text, String)
	--: is(max_bytes, Number)
	--: returns(String)
	while max_bytes < #text and (text:byte(max_bytes + 1) or 0) % 256 >= 128 and (text:byte(max_bytes + 1) or 0) < 192 do max_bytes = max_bytes - 1 end
	return text:sub(1, max_bytes)
end

M.truncate_text = truncate_text

-- Numbers sort first, then texts, case-folded, then objects without a value.
function StoreDatabase:get_sort_key(object_number, field, at_change)
	--: is(object_number, Number); is(field, Number)
	--: is(at_change, Optional(Number))
	--: returns(sqlite_database.SqliteValue)
	local value = self:get_effective_value(object_number, field, 0, at_change)
	local plain_value = value and record_encoding.decode_plain_value(value)
	if type(plain_value) == "number" then return plain_value end
	if type(plain_value) == "string" then return search_folding.fold_for_search(truncate_text(plain_value, MAX_SORT_KEY_BYTES)) end
	return sqlite_database.blob_from_bytes("")
end

local function get_type_rank(value)
	--: is(value, sqlite_database.SqliteValue)
	--: returns(Number)
	return type(value) == "number" and 1 or type(value) == "string" and 2 or 3
end

-- Compares two positions in the same way as the primary key of the table `sorted`.
function M.comes_before(value, object_number, other_value, other_object_number)
	--: is(value, sqlite_database.SqliteValue); is(other_value, sqlite_database.SqliteValue)
	--: is(object_number, Number); is(other_object_number, Number)
	--: returns(Boolean)
	if type(value) == "number" and type(other_value) == "number" and value ~= other_value then return value < other_value end
	if type(value) == "string" and type(other_value) == "string" and value ~= other_value then return value < other_value end
	local rank, other_rank = get_type_rank(value), get_type_rank(other_value)
	if rank ~= other_rank then return rank < other_rank end
	return object_number < other_object_number
end

local function discard_unflushed(self)
	--: is(self, StoreDatabase)
	--: returns()
	self.unflushed_records, self.previous_list_rows, self.set_items_by_object, self.is_field_written, self.unflushed_record_count = {}, {}, {}, {}, 0
end

-- Returns the rows that the object should have in `sorted` and `links`, by a key that identifies the row. Only inside a change.
local function list_rows_of_object(self, object_number)
	--: is(self, StoreDatabase)
	--: is(object_number, Number)
	--: returns(ListRowsByKey)
	local rows_by_key = {}
	--: is(rows_by_key, ListRowsByKey)
	local statements = self:get_statements(object_number)
	local items = self.set_items_by_object[object_number]
	if not items then
		local set_items = {}
		--: is(set_items, List(SetItemAddress))
		local query = self:get_prepared_statement("all_items")
		query:for_each_row({ object_number }, function()
			set_items[#set_items + 1] = { field = query:get_number(1) or 0, item = query:get_number(3) or 0 }
			return false
		end)
		items = set_items
		self.set_items_by_object[object_number] = set_items
	end
	if #statements == 0 and #items == 0 then return rows_by_key end
	local function add_link(field, linked_object_number)
		--: is(field, Number); is(linked_object_number, Number)
		--: returns()
		rows_by_key["l" .. field .. " " .. linked_object_number] = { table = "links", first_key = field, second_key = linked_object_number, value = nil }
	end
	for _, statement in ipairs(statements) do
		local target = record_encoding.decode_link(statement.encoded_value) and self:get_effective_value(object_number, statement.field, 0, nil)
		target = target and record_encoding.decode_link(target)
		if target then add_link(statement.field, target) end
	end
	for _, set_item in ipairs(items) do
		local value = self:get_effective_value(object_number, set_item.field, set_item.item, nil)
		if value and value ~= record_encoding.ENCODED_NULL then add_link(set_item.field, set_item.item) end
	end
	if self:is_deleted(object_number, nil) then return rows_by_key end
	local type_number = self:get_object_type(object_number, nil)
	for _, field in ipairs(self.sort_fields_by_type[type_number] or {}) do
		local value = self:get_sort_key(object_number, field, nil)
		local sort_key_text = type(value) == "number" and ("n%.17g"):format(value) or type(value) == "string" and "s" .. value or ""
		rows_by_key["s" .. type_number .. " " .. field .. " " .. sort_key_text] = { table = "sorted", first_key = type_number, second_key = field, value = value }
	end
	return rows_by_key
end

local function add_order(self, type_number, field, is_made)
	--: is(self, StoreDatabase)
	--: is(type_number, Number); is(field, Number)
	--: is(is_made, Boolean)
	--: returns()
	self:get_prepared_statement("add_order"):execute({ type_number, field, is_made and 1 or 0 })
	-- If the change fails, the table in the database is unchanged, but this one isn't, so it has to be read again.
	self.orders_fingerprint = "unknown"
	local order = { type_name_number = type_number, field = field }
	--: is(order, SortOrder)
	if not is_made then self.unsorted_orders[#self.unsorted_orders + 1] = order end
	local fields = self.sort_fields_by_type[type_number] or {}
	fields[#fields + 1] = field
	self.sort_fields_by_type[type_number] = fields
end

-- Makes the rows of a field in structured_data_references match its effective value.
local function update_structured_data_references(self, object_number, field)
	--: is(self, StoreDatabase)
	--: is(object_number, Number); is(field, Number)
	--: returns()
	local value = self:get_effective_value(object_number, field, 0, nil)
	local previous_referenced_objects, query = {}, self:get_prepared_statement("references_of_field")
	--: is(previous_referenced_objects, Map(Number, Boolean))
	query:for_each_row({ object_number, field }, function()
		previous_referenced_objects[query:get_number(1) or 0] = true
		return false
	end)
	for _, target in ipairs(value and record_encoding.is_structured_data(value) and record_encoding.list_structured_data_references(value).referenced_object_numbers or {}) do
		if previous_referenced_objects[target] then previous_referenced_objects[target] = nil else self:get_prepared_statement("add_reference"):execute({ object_number, field, target }) end
	end
	for target in pairs(previous_referenced_objects) do self:get_prepared_statement("drop_reference"):execute({ object_number, field, target }) end
end

local function flush_records(self, change_number)
	--: is(self, StoreDatabase)
	--: is(change_number, Number)
	--: returns()
	local object_numbers = {}
	--: is(object_numbers, List(Number))
	for object_number in pairs(self.unflushed_records) do object_numbers[#object_numbers + 1] = object_number end
	-- In the order of the tables, which is about three times as fast.
	table.sort(object_numbers)
	for _, object_number in ipairs(object_numbers) do
		self:pause_if_due()
		local statements = self:get_statements(object_number)
		self:get_prepared_statement("keep_record"):execute({ sqlite_database.blob_from_bytes(record_encoding.encode_record(statements)), change_number, object_number })
		self:get_prepared_statement("keep_structured_data_change"):execute({ object_number })
		-- Every type is sorted by title from its first object on, so that every object is in a list.
		local type_number = self:get_object_type(object_number, nil)
		if not self.sort_fields_by_type[type_number] then add_order(self, type_number, self:ensure_name_number("title"), true) end
		self:get_prepared_statement("add_unread"):execute({ object_number })
		if self.cached_searchable_object and self.cached_searchable_object.object_number == object_number then self.cached_searchable_object = nil end
		local previous_rows, current_rows = self.previous_list_rows[object_number] or {}, list_rows_of_object(self, object_number)
		for key, row in pairs(previous_rows) do
			if not current_rows[key] then
				self:get_prepared_statement("drop_" .. row.table):execute(row.value and { row.first_key, row.second_key, row.value, object_number } or { row.first_key, row.second_key, object_number })
			end
		end
		for key, row in pairs(current_rows) do
			-- While the type is being sorted by a field, the previous row may not exist yet.
			if not previous_rows[key] or row.table == "sorted" and not self:is_sorted(row.first_key, row.second_key) then
				self:get_prepared_statement("add_" .. row.table):execute(row.value and { row.first_key, row.second_key, row.value, object_number } or { row.first_key, row.second_key, object_number })
			end
		end
	end
	discard_unflushed(self)
end

-- Makes everything written so far visible to queries, during a change.
function StoreDatabase:flush()
	--: returns()
	if self.active_change then flush_records(self, self.active_change.change_number) end
end

function StoreDatabase:list_unsorted_orders()
	--: returns(List(SortOrder))
	return self.unsorted_orders
end

-- Includes fields by which the objects are still being sorted.
function StoreDatabase:list_sort_fields(type_number)
	--: is(type_number, Number)
	--: returns(List(Number))
	local no_fields = {}
	--: is(no_fields, List(Number))
	return self.sort_fields_by_type[type_number] or no_fields
end

function StoreDatabase:is_being_sorted(type_number, field)
	--: is(type_number, Number); is(field, Number)
	--: returns(Boolean)
	for _, order in ipairs(self.unsorted_orders) do if order.type_name_number == type_number and order.field == field then return true end end
	return false
end

function StoreDatabase:get_max_object_number()
	--: returns(Number)
	local query = self:get_prepared_statement("newest")
	query:read_first_row({})
	return query:get_number(1) or 0
end

function StoreDatabase:is_sorted(type_number, field)
	--: is(type_number, Number); is(field, Number)
	--: returns(Boolean)
	local is_reference_listed = false
	for _, sort_field in ipairs(self.sort_fields_by_type[type_number] or {}) do is_reference_listed = is_reference_listed or sort_field == field end
	for _, order in ipairs(self.unsorted_orders) do if order.type_name_number == type_number and order.field == field then return false end end
	return is_reference_listed
end

-- Returns all types that any object ever had.
function StoreDatabase:list_object_types()
	--: returns(List(Number))
	local type_numbers = {}
	--: is(type_numbers, List(Number))
	for type_number in pairs(self.sort_fields_by_type) do type_numbers[#type_numbers + 1] = type_number end
	table.sort(type_numbers)
	return type_numbers
end

-- Returns false without calling run_transaction_body if another process is writing.
local function try_transaction(self, run_transaction_body)
	--: is(self, StoreDatabase)
	--: is(run_transaction_body, Function({}, {}))
	--: returns(Boolean)
	self.database:set_busy_timeout_ms(0)
	local has_succeeded, is_done = pcall(function() return self.database:run_transaction(run_transaction_body) end)
	self.database:set_busy_timeout_ms(BUSY_TIMEOUT_MS)
	if not has_succeeded then error(is_done, 0) end
	return is_done
end

-- Requests that process_pending_work sorts the objects of a type by a field from now on. If another process is writing,
-- retry_requested_orders has to be called later.
function StoreDatabase:request_order(type_number, field)
	--: is(type_number, Number); is(field, Number)
	--: returns()
	for _, order in ipairs(self.requested_orders) do if order.type_name_number == type_number and order.field == field then return end end
	local function add_requested_order()
		read_orders(self)
		for _, sort_field in ipairs(self.sort_fields_by_type[type_number] or {}) do if sort_field == field then return end end
		local title_field = self:ensure_name_number("title")
		-- No object has this type yet. Later ones have to be sorted by title too.
		if not self.sort_fields_by_type[type_number] then add_order(self, type_number, title_field, true) end
		if field ~= title_field then add_order(self, type_number, field, false) end
	end
	if self.active_change then return add_requested_order() end
	if try_transaction(self, add_requested_order) then return end
	local requested_order = { type_name_number = type_number, field = field }
	--: is(requested_order, SortOrder)
	self.requested_orders[#self.requested_orders + 1] = requested_order
end

-- Returns whether all requested orders are complete. Until then, it has to be called repeatedly, because another process may do the
-- sorting without telling this one.
function StoreDatabase:retry_requested_orders()
	--: returns(Boolean)
	if self.active_change then return false end
	local orders_to_retry = self.requested_orders
	self.requested_orders = {}
	for _, order in ipairs(orders_to_retry) do self:request_order(order.type_name_number, order.field) end
	if self.unsorted_orders[1] then read_orders(self) end
	return self.requested_orders[1] == nil and self.unsorted_orders[1] == nil
end

-- Calls callback(object_number, get_sort_key) for the next max_count objects of a type in the order of a field.
-- after: The last position of the previous call, or nil to start. No query stays open between calls, so changes are possible.
function StoreDatabase:for_each_sorted_object(type_number, field, after, max_count, callback)
	--: is(type_number, Number); is(field, Number); is(max_count, Number)
	--: is(after, Optional(SortedPosition))
	--: is(callback, Function({ Number, Function({}, { sqlite_database.SqliteValue }) }, {}))
	--: returns()
	local query = self:get_prepared_statement(after and "next_sorted" or "first_sorted")
	local function get_sort_key()
		--: returns(sqlite_database.SqliteValue)
		return query:get_number(2) or query:is_blob(2) and sqlite_database.blob_from_bytes("") or query:get_text_or_blob(2) or ""
	end
	query:for_each_row(after and { type_number, field, after.sort_key, after.object_number, max_count } or { type_number, field, max_count }, function()
		callback(query:get_number(1) or 0, get_sort_key)
		return false
	end)
end

-- Returns the object that this one is a part of.
function StoreDatabase:get_parent(object_number, at_change)
	--: is(object_number, Number)
	--: is(at_change, Optional(Number))
	--: returns(Optional(Number))
	local parent_field = self:find_name_number("of")
	local value = parent_field and self:get_effective_value(object_number, parent_field, 0, at_change)
	return value and record_encoding.decode_link(value) or nil
end

-- Returns up to max_count objects with numbers above `after` that link to the target through the field, by number.
function StoreDatabase:list_linking_objects(field, target, after, max_count)
	--: is(field, Number); is(target, Number); is(after, Number); is(max_count, Number)
	--: returns(List(Number))
	local object_numbers = {}
	--: is(object_numbers, List(Number))
	-- Links written by the current change aren't in the table before a flush.
	if self.is_field_written[field] then self:flush() end
	local query = self:get_prepared_statement("linking")
	query:for_each_row({ field, target, after, max_count }, function()
		object_numbers[#object_numbers + 1] = query:get_number(1) or 0
		return false
	end)
	return object_numbers
end

-- Searching ---------------------------------------------------------------------------------------------------------------

-- Returns the properties that conditions can match, see search.property.
local function list_properties(self, object_number, at_change)
	--: is(self, StoreDatabase); is(object_number, Number); is(at_change, Optional(Number))
	--: returns(List(property.Property))
	local properties, seen_fields, type_field, location_field = {}, {}, self:find_name_number("kind"), self:find_name_number("where")
	--: is(properties, List(property.Property))
	--: is(seen_fields, Map(Number, Boolean))
	local function add_property(field)
		--: is(field, Number)
		--: returns()
		if seen_fields[field] or field == type_field or field == location_field then return end
		seen_fields[field] = true
		local value = self:get_effective_value(object_number, field, 0, at_change)
		local plain_value = value and record_encoding.decode_plain_value(value)
		if value and record_encoding.is_structured_data(value) then
			local texts = record_encoding.list_structured_data_texts(value)
			if #texts > 0 then plain_value = table.concat(texts, "\n") end
		end
		if plain_value == nil then return end
		local name = self:get_name(field)
		if type(plain_value) == "string" then properties[#properties + 1] = { discriminator = "text", name = name, text = plain_value }
		elseif type(plain_value) == "boolean" then properties[#properties + 1] = { discriminator = "yes or no", name = name, is_true = plain_value }
		else
			-- The store doesn't record whether a number is a time.
			properties[#properties + 1] = { discriminator = "number", name = name, number = plain_value }
			properties[#properties + 1] = { discriminator = "time", name = name, unix_seconds = plain_value }
		end
	end
	if at_change then
		for _, address in ipairs(self:list_statement_addresses(object_number, nil)) do if address.item == 0 then add_property(address.field) end end
	else
		for _, statement in ipairs(self:get_statements(object_number)) do add_property(statement.field) end
	end
	return properties
end

-- Returns case-folded properties, for property.matches_case_folded_conditions.
function StoreDatabase:get_searchable_properties(object_number, at_change)
	--: is(object_number, Number); is(at_change, Optional(Number))
	--: returns(List(property.Property))
	if at_change or self.active_change then return property.case_fold_properties(list_properties(self, object_number, at_change)) end
	local cached_object = self.cached_searchable_object
	if cached_object and cached_object.object_number == object_number then return cached_object.properties end
	local properties = not self:is_unindexed(object_number) and self.property_index:read_record(object_number) or property.case_fold_properties(list_properties(self, object_number, nil))
	local searchable_object = { object_number = object_number, properties = properties }
	--: is(searchable_object, SearchableObject)
	self.cached_searchable_object = searchable_object
	return properties
end

function StoreDatabase:is_unindexed(object_number)
	--: is(object_number, Number)
	--: returns(Boolean)
	return self:get_prepared_statement("is_unread"):read_first_row({ object_number })
end

-- Returns up to max_count objects with numbers above `after` whose index entries are outdated.
function StoreDatabase:list_unindexed_objects(after, max_count)
	--: is(after, Number); is(max_count, Number)
	--: returns(List(Number))
	local object_numbers = {}
	--: is(object_numbers, List(Number))
	local query = self:get_prepared_statement("unread_after")
	query:for_each_row({ after, max_count }, function()
		object_numbers[#object_numbers + 1] = query:get_number(1) or 0
		return false
	end)
	return object_numbers
end

local function sort_next_objects(self, type_number, field)
	--: is(self, StoreDatabase)
	--: is(type_number, Number); is(field, Number)
	--: returns()
	local order, object_numbers, last_position = self:get_prepared_statement("order"), {}, nil
	--: is(object_numbers, List(Number))
	--: is(last_position, Optional(SortedPosition))
	if not order:read_first_row({ type_number, field }) then return end
	local object_number = order:get_number(2)
	if object_number then last_position = { object_number = object_number, sort_key = order:get_number(1) or order:is_blob(1) and sqlite_database.blob_from_bytes("") or order:get_text_or_blob(1) or "" } end
	self:for_each_sorted_object(type_number, self:find_name_number("title") or 0, last_position, WORK_LIMITS.objects_per_step, function(sorted_object_number, get_sort_key)
		object_numbers[#object_numbers + 1] = sorted_object_number
		last_position = { object_number = sorted_object_number, sort_key = get_sort_key() }
	end)
	for _, sorted_object_number in ipairs(object_numbers) do self:get_prepared_statement("add_sorted"):execute({ type_number, field, self:get_sort_key(sorted_object_number, field, nil), sorted_object_number }) end
	local reached_position = last_position
	if reached_position and #object_numbers == WORK_LIMITS.objects_per_step then
		self:get_prepared_statement("order_until"):execute({ reached_position.sort_key, reached_position.object_number, type_number, field })
	else
		self:get_prepared_statement("order_made"):execute({ type_number, field })
		read_orders(self)
	end
end

-- A version of the app without structured data leaves the references as they were when it writes an object, and indexes the object without
-- the texts in structured data. This makes both right again, and does nothing if no such version wrote the object.
local function rebuild_data_derived_from_object_written_by_other_version(self, object_number)
	--: is(self, StoreDatabase)
	--: is(object_number, Number)
	--: returns()
	if not self:get_prepared_statement("is_written_by_other_version"):read_first_row({ object_number }) then return end
	-- The caches can be from before that version wrote.
	clear_caches(self)
	self.cached_searchable_object = nil
	self:get_prepared_statement("drop_references"):execute({ object_number })
	local addresses = self:list_statement_addresses(object_number, nil)
	for _, address in ipairs(addresses) do
		if address.item == 0 then update_structured_data_references(self, object_number, address.field) end
	end
	if #addresses > 0 then self:get_prepared_statement("add_unread"):execute({ object_number }) end
	self:get_prepared_statement("keep_structured_data_change"):execute({ object_number })
	self.changes:record_change(self:get_object_id(object_number))
end

-- Whether objects were written since rebuild_data_derived_from_object_written_by_other_version last looked for what other versions wrote.
local function has_unchecked_writes_of_other_versions(self)
	--: is(self, StoreDatabase)
	--: returns(Boolean)
	return self.full_check_after_object_number ~= nil or self.checked_other_version_writes_up_to_change < self:get_last_change_number()
end

-- Looks at some of these objects. Only inside a transaction.
local function check_some_writes_of_other_versions(self)
	--: is(self, StoreDatabase)
	--: returns()
	local object_numbers = {}
	--: is(object_numbers, List(Number))
	local after_object_number = self.full_check_after_object_number
	if after_object_number then
		local query = self:get_prepared_statement("next_written_by_other_version")
		query:for_each_row({ after_object_number, WORK_LIMITS.objects_per_step }, function()
			object_numbers[#object_numbers + 1] = query:get_number(1) or 0
			return false
		end)
		self.full_check_after_object_number = object_numbers[WORK_LIMITS.objects_per_step]
	else
		local last_change_number = self:get_last_change_number()
		local reached_change = self:for_each_changed_object(self.checked_other_version_writes_up_to_change, last_change_number, WORK_LIMITS.objects_per_step, function(object_number)
			--: is(object_number, Number)
			object_numbers[#object_numbers + 1] = object_number
		end)
		self.checked_other_version_writes_up_to_change = reached_change or last_change_number
	end
	for _, object_number in ipairs(object_numbers) do rebuild_data_derived_from_object_written_by_other_version(self, object_number) end
end

-- Sorts or indexes some objects, and makes up for what other versions wrote. Returns whether there may be more to do, and whether another process was writing. Then nothing was done,
-- because changes have priority.
function StoreDatabase:process_pending_work()
	--: returns(Boolean, Boolean)
	if self.active_change then return false, false end
	-- detect_external_changes doesn't report orders that other processes have requested.
	read_orders(self)
	local next_order = self.unsorted_orders[1]
	local query = self:get_prepared_statement("next_unread")
	local has_unchecked = has_unchecked_writes_of_other_versions(self)
	if not has_unchecked and not next_order and not query:read_first_row({ 1 }) then return false, false end
	local is_done = try_transaction(self, function()
		self:detect_external_changes()
		read_orders(self)
		if has_unchecked_writes_of_other_versions(self) then return check_some_writes_of_other_versions(self) end
		local order = self.unsorted_orders[1]
		if order then return sort_next_objects(self, order.type_name_number, order.field) end
		local object_numbers, until_ms = {}, self.now_ms() + INDEXING_STEP_MS
		--: is(object_numbers, List(Number))
		query:for_each_row({ WORK_LIMITS.objects_per_step }, function()
			object_numbers[#object_numbers + 1] = query:get_number(1) or 0
			return false
		end)
		for i, object_number in ipairs(object_numbers) do
			if i > 1 and self.now_ms() >= until_ms then break end
			self.property_index:set_properties(object_number, not self:is_deleted(object_number, nil) and list_properties(self, object_number, nil) or nil)
			self:get_prepared_statement("drop_unread"):execute({ object_number })
		end
	end)
	return true, not is_done
end

-- Changes -----------------------------------------------------------------------------------------------------------------

local function notify_changed_objects(self, change_number, encoded_addresses)
	--: is(self, StoreDatabase)
	--: is(change_number, Number)
	--: is(encoded_addresses, String)
	--: returns()
	local parent_field, last_object_number = self:find_name_number("of"), 0
	record_encoding.for_each_address(encoded_addresses, function(object_number, field, source)
		--: is(object_number, Number); is(field, Number); is(source, Number)
		if object_number ~= last_object_number then
			last_object_number = object_number
			self.changes:record_change(self:get_object_id(object_number))
		end
		if field ~= parent_field then return end
		for _, at_change in ipairs({ change_number - 1, change_number }) do
			local value = self:get_statement_value(object_number, field, source, 0, at_change)
			local target = value and record_encoding.decode_link(value)
			if target then self.changes:record_change("parts/" .. self:get_object_id(target)) end
		end
	end)
end

function StoreDatabase:detect_external_changes()
	--: returns(Boolean)
	-- Sorting isn't recorded as a change.
	if self.unsorted_orders[1] then read_orders(self) end
	local last_change_number = self:get_last_change_number()
	if last_change_number == self.last_notified_change then return false end
	local new_changes = {}
	--: is(new_changes, List(ChangedAddresses))
	local query = self:get_prepared_statement("wrote_since")
	query:for_each_row({ self.last_notified_change, last_change_number, 2 ^ 31 }, function()
		new_changes[#new_changes + 1] = { change_number = query:get_number(1) or 0, encoded_addresses = query:get_text_or_blob(2) or "" }
		return false
	end)
	clear_caches(self)
	read_orders(self)
	self.last_notified_change, self.cached_searchable_object = last_change_number, nil
	local address_bytes = 0
	for _, new_change in ipairs(new_changes) do address_bytes = address_bytes + #new_change.encoded_addresses end
	if address_bytes > MAX_NOTIFIED_ADDRESS_BYTES then
		self.changes:record_change_to_all_keys()
		return true
	end
	for _, new_change in ipairs(new_changes) do notify_changed_objects(self, new_change.change_number, new_change.encoded_addresses) end
	-- The addresses don't tell which undo names are affected.
	self.changes:record_change("doing/*")
	self.changes:record_change("doing/any")
	return true
end

-- Keeps the log from filling the disk if changes are written faster than the disk can checkpoint them.
local function checkpoint_long_log(self)
	--: is(self, StoreDatabase)
	--: returns()
	local log_statement = self:get_prepared_statement("log_length")
	log_statement:read_first_row({})
	local page_count = log_statement:get_number(2) or 0
	if page_count < self.max_log_pages then return end
	self.database:set_busy_timeout_ms(OPENING_BUSY_TIMEOUT_MS)
	local full_checkpoint = self:get_prepared_statement("store_all_log")
	full_checkpoint:read_first_row({})
	self.database:set_busy_timeout_ms(BUSY_TIMEOUT_MS)
	-- If a reader blocked the checkpoint, waits until the log has grown further, so that not every change has to wait.
	self.max_log_pages = full_checkpoint:get_number(1) == 0 and MAX_LOG_PAGES or page_count + AUTOCHECKPOINT_PAGES
end

local function get_connection_state(self)
	--: is(self, StoreDatabase)
	--: returns(ConnectionState)
	return { database = self.database, prepared_statements = self.prepared_statements, cached_records = self.cached_records, last_change_by_object = self.last_change_by_object, cached_record_count = self.cached_record_count,
		unflushed_records = self.unflushed_records, previous_list_rows = self.previous_list_rows, set_items_by_object = self.set_items_by_object, is_field_written = self.is_field_written, unflushed_record_count = self.unflushed_record_count, id_by_object_number = self.id_by_object_number, object_number_by_id = self.object_number_by_id,
		name_number_by_text = self.name_number_by_text, name_by_number = self.name_by_number, origin_by_change = self.origin_by_change, sort_fields_by_type = self.sort_fields_by_type, orders_fingerprint = self.orders_fingerprint, unsorted_orders = self.unsorted_orders,
		cached_searchable_object = self.cached_searchable_object, active_change = self.active_change }
end

local function set_connection_state(self, connection_state)
	--: is(self, StoreDatabase)
	--: is(connection_state, ConnectionState)
	--: returns()
	self.database, self.prepared_statements, self.cached_records, self.last_change_by_object, self.cached_record_count = connection_state.database, connection_state.prepared_statements, connection_state.cached_records, connection_state.last_change_by_object, connection_state.cached_record_count
	self.unflushed_records, self.previous_list_rows, self.set_items_by_object, self.is_field_written, self.unflushed_record_count = connection_state.unflushed_records, connection_state.previous_list_rows, connection_state.set_items_by_object, connection_state.is_field_written, connection_state.unflushed_record_count
	self.id_by_object_number, self.object_number_by_id, self.name_number_by_text, self.name_by_number, self.origin_by_change = connection_state.id_by_object_number, connection_state.object_number_by_id, connection_state.name_number_by_text, connection_state.name_by_number, connection_state.origin_by_change
	self.sort_fields_by_type, self.orders_fingerprint, self.unsorted_orders, self.cached_searchable_object, self.active_change = connection_state.sort_fields_by_type, connection_state.orders_fingerprint, connection_state.unsorted_orders, connection_state.cached_searchable_object, connection_state.active_change
end

-- Makes reads use another connection, which has the state before the paused change. Returns false if none can be opened.
local function switch_connection(self, pausable_change)
	--: is(self, StoreDatabase)
	--: is(pausable_change, PausableChange)
	--: returns(Boolean)
	local own_state, spare_state = get_connection_state(self), self.spare_connection
	local has_succeeded, is_switched = pcall(function()
		if spare_state then
			set_connection_state(self, spare_state)
		else
			local database = sqlite_database.open_database(self.library, self.path)
			if not database then return false end
			database:execute(SECURE_DELETE_SQL)
			local prepared_statements = {}
			--: is(prepared_statements, PreparedStatementsByName)
			for name, sql in pairs(SQL) do prepared_statements[name] = database:prepare(sql) end
			if self.is_helped then database:execute(("pragma wal_autocheckpoint = %d"):format(AUTOCHECKPOINT_PAGES)) end
			self.database, self.prepared_statements = database, prepared_statements
		end
		-- The caches belong to the other connection, or are outdated.
		discard_unflushed(self)
		clear_caches(self)
		self.orders_fingerprint, self.cached_searchable_object, self.active_change = nil, nil, nil
		read_orders(self)
		return true
	end)
	if not has_succeeded then is_switched = nil end
	if is_switched then
		self.spare_connection, pausable_change.connection_state = nil, own_state
	else
		set_connection_state(self, own_state)
	end
	return is_switched == true
end

-- Continues the paused change for about the given time. Returns whether it's stored now. Throws its error if it failed.
function StoreDatabase:continue_change(duration_ms)
	--: is(duration_ms, Number)
	--: returns(Boolean)
	local pausable_change = self.pausable_change
	if not pausable_change then error("no change is under way", 0) end
	pausable_change.suspend_at_ms = self.now_ms() + duration_ms
	local connection_state = pausable_change.connection_state
	if connection_state then
		self.spare_connection, pausable_change.connection_state = get_connection_state(self), nil
		set_connection_state(self, connection_state)
	end
	while not pausable_change.resume() do
		if switch_connection(self, pausable_change) then return false end
		-- Without another connection, nothing could be read during a pause, so the change runs to its end.
		pausable_change.suspend_at_ms = math.huge
	end
	self.pausable_change = nil
	return pausable_change.finish_change()
end

-- Pauses the current change if its time is up. Meanwhile, others read the state before it.
function StoreDatabase:pause_if_due()
	--: returns()
	local pausable_change = self.pausable_change
	if pausable_change and self.active_change and self.now_ms() >= pausable_change.suspend_at_ms then pausable_change.suspend() end
end

-- Returns how many values the unfinished change has written, and of how many if that's known. Returns nil if there is none.
function StoreDatabase:get_change_progress()
	--: returns(Optional(Number), Optional(Number))
	local pausable_change = self.pausable_change
	if not pausable_change then return nil end
	return pausable_change.written_value_count, pausable_change.expected_value_count
end

function StoreDatabase:set_expected_value_count(count)
	--: is(count, Number)
	--: returns()
	if self.pausable_change then self.pausable_change.expected_value_count = count end
end

-- Stores everything that write_changes writes as one change, or nothing if it throws an error, which is thrown again. Returns true when
-- it's stored. Returns false if another process is writing, and write_changes wasn't called, or if the time was up. In that case
-- pausable_change is set, and continue_change has to be called until it returns true.
function StoreDatabase:make_change(new_change, write_changes, timing)
	--: is(new_change, NewChange)
	--: is(write_changes, Function({}, {}))
	--: is(timing, ChangeTiming)
	--: returns(Boolean)
	if self.active_change then error("a change inside of a change", 0) end
	if self.pausable_change then return false end
	local encoded_addresses, change_number, is_done, error_message = "", 0, false, nil --: is(error_message, Optional(String))
	local database = self.database
	local function run()
		local has_succeeded, is_done_or_why = pcall(function()
			return database:run_transaction(function()
				-- The write lock is held from here on, so write_changes reads the latest state.
				self:detect_external_changes()
				read_orders(self)
				change_number = self:get_last_change_number() + 1
				local address_parts, address_chunks, difference_counts = {}, {}, {}
				--: is(address_parts, List(String))
				--: is(address_chunks, List(String))
				--: is(difference_counts, Map(String, Number))
				local highest_number_statement = self:get_prepared_statement("newest")
				highest_number_statement:read_first_row({})
				local active_change = { change_number = change_number, undo_name = new_change.undo_name, undone_change = 0, address_parts = address_parts, address_chunks = address_chunks, last_object_number = 0, first_new_object_number = (highest_number_statement:get_number(1) or 0) + 1, difference_counts = difference_counts }
				--: is(active_change, ActiveChange)
				self.active_change = active_change
				write_changes()
				flush_records(self, change_number)
				encoded_addresses = table.concat(active_change.address_chunks) .. table.concat(active_change.address_parts)
				if encoded_addresses == "" then return end
				local undo_name_number = new_change.undo_name ~= "" and self:ensure_name_number(new_change.undo_name) or nil
				if undo_name_number then self:get_prepared_statement("no_forth"):execute({ undo_name_number }) end
				self:get_prepared_statement("add_change"):execute({ change_number, self.place, change_number, self.now_unix_seconds(), new_change.program_name == "" and 0 or self:ensure_name_number(new_change.program_name),
					self:ensure_name_number(new_change.program_version), sqlite_database.blob_from_bytes(new_change.encoded_description), undo_name_number or sqlite_database.NULL, sqlite_database.blob_from_bytes(encoded_addresses), active_change.undone_change })
				self:get_prepared_statement("advance"):execute({ change_number })
			end)
		end)
		if has_succeeded then is_done = is_done_or_why else error_message = is_done_or_why end
	end
	local function finish()
		--: returns(Boolean)
		self.active_change = nil
		if timing.has_waited then database:set_busy_timeout_ms(BUSY_TIMEOUT_MS) end
		if not is_done and not error_message then return false end
		if error_message or encoded_addresses == "" then
			-- The caches can contain what the failed change wrote.
			discard_unflushed(self)
			clear_caches(self)
			read_orders(self)
			self.cached_searchable_object = nil
		end
		if error_message then error(error_message, 0) end
		if encoded_addresses == "" then return true end
		-- What this process wrote doesn't have to be looked at.
		if self.checked_other_version_writes_up_to_change == change_number - 1 then self.checked_other_version_writes_up_to_change = change_number end
		if self.is_helped then checkpoint_long_log(self) end
		self.last_notified_change = change_number
		if #encoded_addresses > MAX_NOTIFIED_ADDRESS_BYTES then self.changes:record_change_to_all_keys() else notify_changed_objects(self, change_number, encoded_addresses) end
		if new_change.undo_name ~= "" then
			self.changes:record_change("doing/" .. new_change.undo_name)
			self.changes:record_change("doing/any")
		end
		return true
	end
	if timing.has_waited then database:set_busy_timeout_ms(0) end
	local function pause() end
	local pausable_change = { resume = function() return true end, suspend = pause, suspend_at_ms = 0, written_value_count = 0, expected_value_count = nil, connection_state = nil, finish_change = finish }
	--: is(pausable_change, PausableChange)
	pausable_change.resume = create_step_function(function(suspend)
		pausable_change.suspend = suspend
		run()
	end)
	self.pausable_change = pausable_change
	return self:continue_change(timing.max_run_ms)
end

local function get_change_origin(self, change_number)
	--: is(self, StoreDatabase)
	--: is(change_number, Number)
	--: returns(ChangeOrigin)
	local known_origin = self.origin_by_change[change_number]
	if known_origin then return known_origin end
	local query = self:get_prepared_statement("maker")
	query:read_first_row({ change_number })
	local origin = { undo_name_number = query:get_number(1) or 0, undone_change = query:get_number(2) or 0 }
	--: is(origin, ChangeOrigin)
	self.origin_by_change[change_number], self.cached_origin_count = origin, self.cached_origin_count + 1
	if self.cached_origin_count > MAX_CACHED_ORIGINS then self.origin_by_change, self.cached_origin_count = { [change_number] = origin }, 1 end
	return origin
end

-- Returns the change that a value originally comes from. A change that undoes another one can restore an older value, which still belongs
-- to the change that wrote it first.
function StoreDatabase:find_original_change(address, value, written_by_change)
	--: is(address, Address)
	--: is(value, String); is(written_by_change, Number)
	--: returns(Number)
	local current_writer = written_by_change
	while true do
		local active_change = self.active_change
		local undone_change = active_change and current_writer == active_change.change_number and active_change.undone_change or get_change_origin(self, current_writer).undone_change
		if undone_change == 0 then return current_writer end
		local previous_value, previous_writer = self:get_statement_value(address.object_number, address.field, address.source, address.item, undone_change - 1)
		if previous_value ~= value or not previous_writer then return current_writer end
		current_writer = previous_writer
	end
end

-- Returns whether undoing another undo name could remove the value. Writing the same value again must then be recorded too.
local function can_be_undone_by_others(self, address, value, written_by_change)
	--: is(self, StoreDatabase)
	--: is(address, Address)
	--: is(value, String); is(written_by_change, Number)
	--: returns(Boolean)
	local active_change = self.active_change
	if not active_change or active_change.undo_name == "" or written_by_change == active_change.change_number then return false end
	local undo_name_number = get_change_origin(self, self:find_original_change(address, value, written_by_change)).undo_name_number
	return undo_name_number ~= 0 and undo_name_number ~= self:find_name_number(active_change.undo_name)
end

-- value: nil removes the statement. is_new: Record the statement as written now even if the value is the same.
function StoreDatabase:write_statement(object_number, field, source, item, value, is_new)
	--: is(object_number, Number); is(field, Number); is(source, Number); is(item, Number)
	--: is(value, Optional(String))
	--: is(is_new, Optional(Boolean))
	--: returns()
	local active_change = self.active_change
	if not active_change then error("nothing is written outside of a change", 0) end
	self:pause_if_due()
	if self.pausable_change then self.pausable_change.written_value_count = self.pausable_change.written_value_count + 1 end
	local change_number = active_change.change_number
	local old_value, written_by_change, difference_count = get_current_value(self, object_number, field, source, item)
	if old_value == value and (not old_value or not written_by_change or written_by_change == change_number
		or not is_new and not can_be_undone_by_others(self, { object_number = object_number, field = field, source = source, item = item }, old_value, written_by_change)) then return end
	local replaced_current_value = old_value
	-- get_object_type looks up the number of the type.
	local type_name = value and field == self:find_name_number("kind") and record_encoding.decode_plain_value(value)
	if type(type_name) == "string" then self:ensure_name_number(type_name) end
	if value then
		local content_hash, size = record_encoding.decode_content_reference(value)
		if content_hash then
			self:get_prepared_statement("add_content"):execute({ sqlite_database.blob_from_bytes(content_hash), size })
			self:get_prepared_statement("add_use"):execute({ sqlite_database.blob_from_bytes(content_hash), object_number })
		end
		if record_encoding.is_structured_data(value) then
			for _, reference in ipairs(record_encoding.list_structured_data_references(value).referenced_contents) do
				self:get_prepared_statement("add_content"):execute({ sqlite_database.blob_from_bytes(reference.referenced_content_digest), reference.referenced_content_size_bytes })
				self:get_prepared_statement("add_use"):execute({ sqlite_database.blob_from_bytes(reference.referenced_content_digest), object_number })
			end
			self:get_prepared_statement("add_object_with_structured_data"):execute({ object_number, change_number })
		end
	end
	-- Not only when this value or the replaced one is structured data: removing or adding a statement can make another author's structured
	-- data the effective value, or stop it from being that.
	local may_change_structured_data_references = item == 0 and (replaced_current_value ~= nil and record_encoding.is_structured_data(replaced_current_value)
		or self:get_prepared_statement("has_structured_data"):read_first_row({ object_number }))
	if self.unflushed_record_count >= MAX_UNFLUSHED_RECORDS and not self.unflushed_records[object_number] then flush_records(self, change_number) end
	local is_first_write = false
	--: is(is_first_write, Boolean)
	if not self.unflushed_records[object_number] then
		self:get_statements(object_number)
		is_first_write = self.last_change_by_object[object_number] ~= change_number
		-- A new object has no rows in any table yet.
		local is_new_object = object_number >= active_change.first_new_object_number and not self:was_ever_changed(object_number)
		local no_statements, no_rows = {}, {}
		--: is(no_statements, List(Statement))
		--: is(no_rows, ListRowsByKey)
		self.previous_list_rows[object_number] = is_new_object and no_rows or list_rows_of_object(self, object_number)
		self.unflushed_records[object_number], self.unflushed_record_count = is_new_object and no_statements or self:get_statements(object_number), self.unflushed_record_count + 1
		if self.cached_records[object_number] then self.cached_records[object_number], self.cached_record_count = nil, self.cached_record_count - 1 end
	end
	if written_by_change ~= change_number then
		if #active_change.address_parts >= MAX_ADDRESS_PARTS then active_change.address_chunks[#active_change.address_chunks + 1], active_change.address_parts = table.concat(active_change.address_parts), {} end
		active_change.address_parts[#active_change.address_parts + 1] = record_encoding.encode_address({ object_number = object_number, field = field, source = source, item = item }, active_change.last_object_number)
		active_change.last_object_number = object_number
	end
	local address_key, was_written_before = record_encoding.encode_address({ object_number = object_number, field = field, source = source, item = item }, 0), false
	--: is(was_written_before, Boolean)
	if written_by_change == change_number or not written_by_change and not is_first_write then
		-- This change may have written here before. The value from before the change may then be stored as a difference from the value
		-- that is replaced now.
		local query = self:get_prepared_statement("after")
		old_value, written_by_change, difference_count, was_written_before = nil, nil, 0, true
		if query:read_first_row({ object_number, field, source, item, change_number - 1 }) then
			difference_count = active_change.difference_counts[address_key]
			old_value, written_by_change = self:get_statement_value(object_number, field, source, item, change_number - 1)
			self:get_prepared_statement("drop_past"):execute({ object_number, field, source, item, change_number })
		end
	end
	local new_difference_count, began_by_change = 0, change_number
	if old_value and written_by_change and old_value == value and was_written_before then
		-- The value from before the change is back.
		new_difference_count, began_by_change = difference_count or 0, written_by_change
	elseif old_value and written_by_change then
		if (difference_count or 0) > 0 then active_change.difference_counts[address_key] = difference_count end
		local difference = value and item == 0 and (difference_count or 0) < MAX_DIFFERENCE_COUNT and record_encoding.encode_difference(old_value, value) or nil
		if difference then new_difference_count = (difference_count or 0) + 1 end
		self:get_prepared_statement("keep_past"):execute({ object_number, field, source, item, change_number, written_by_change, sqlite_database.blob_from_bytes(difference or old_value) })
	end
	self.is_field_written[field] = true
	if item ~= 0 then
		self.set_items_by_object[object_number] = nil
		if value then
			self:get_prepared_statement("keep_item"):execute({ object_number, field, source, item, began_by_change, sqlite_database.blob_from_bytes(value) })
		else
			self:get_prepared_statement("drop_item"):execute({ object_number, field, source, item })
		end
		return
	end
	local statements = self.unflushed_records[object_number] or {}
	local statement, statement_index = find_statement(self, object_number, field, source)
	if statement and statement.encoded_value == "o" and not (value and #value > MAX_INLINE_VALUE_BYTES) then self:get_prepared_statement("drop_long"):execute({ object_number, field, source }) end
	if not value then
		if statement_index then table.remove(statements, statement_index) end
		if may_change_structured_data_references then update_structured_data_references(self, object_number, field) end
		return
	end
	if #value > MAX_INLINE_VALUE_BYTES then self:get_prepared_statement("keep_long"):execute({ object_number, field, source, sqlite_database.blob_from_bytes(value) }) end
	local new_statement = { field = field, source = source, written_by_change = began_by_change, difference_count = new_difference_count, encoded_value = #value > MAX_INLINE_VALUE_BYTES and "o" or value }
	--: is(new_statement, Statement)
	statements[statement_index or #statements + 1] = new_statement
	if may_change_structured_data_references then update_structured_data_references(self, object_number, field) end
end

-- Erasing -----------------------------------------------------------------------------------------------------------------

-- Permanently removes all statements about an object, their history, and the contents that no other object has ever referred to. Only
-- inside a change. The object keeps its number, because links and past changes refer to it.
function StoreDatabase:erase_object(object_number)
	--: is(object_number, Number)
	--: returns()
	local active_change = self.active_change
	if not active_change then error("nothing is erased outside of a change", 0) end
	self:flush()
	self:pause_if_due()
	for _, row in pairs(list_rows_of_object(self, object_number)) do
		self:get_prepared_statement("drop_" .. row.table):execute(row.value and { row.first_key, row.second_key, row.value, object_number } or { row.first_key, row.second_key, object_number })
	end
	self.set_items_by_object[object_number] = nil
	local hashes, content_uses = {}, self:get_prepared_statement("uses_of")
	--: is(hashes, List(String))
	content_uses:for_each_row({ object_number }, function()
		hashes[#hashes + 1] = content_uses:get_text_or_blob(1) or ""
		return false
	end)
	self.property_index:set_properties(object_number, nil)
	for _, name in ipairs({ "drop_uses", "drop_unread", "erase_record", "erase_long", "erase_items", "erase_past", "restart_orders", "drop_references", "drop_object_with_structured_data" }) do self:get_prepared_statement(name):execute({ object_number }) end
	for _, content_hash in ipairs(hashes) do
		if not self:get_prepared_statement("is_used"):read_first_row({ sqlite_database.blob_from_bytes(content_hash) }) then
			self:get_prepared_statement("drop_content"):execute({ sqlite_database.blob_from_bytes(content_hash) })
			self:get_prepared_statement("add_dropped"):execute({ sqlite_database.blob_from_bytes(content_hash), self.now_unix_seconds() })
		end
	end
	self:get_prepared_statement("set_erased"):execute({ 1 })
	if self.cached_records[object_number] then self.cached_records[object_number], self.cached_record_count = nil, self.cached_record_count - 1 end
	self.last_change_by_object[object_number] = nil
	if self.cached_searchable_object and self.cached_searchable_object.object_number == object_number then self.cached_searchable_object = nil end
	-- Recorded like any other change, so that all readers of the object are notified.
	active_change.address_parts[#active_change.address_parts + 1] = record_encoding.encode_address({ object_number = object_number, field = self:ensure_name_number("gone"), source = 0, item = 0 }, active_change.last_object_number)
	active_change.last_object_number = object_number
end

-- Does the next step after erasing: calls remove_content(hash, erased_at_unix_seconds) for an erased content, or finally empties the log.
-- Returns whether there is more to do, and whether another process prevented this step.
function StoreDatabase:finish_erasing(remove_content)
	--: is(remove_content, Function({ String, Number }, {}))
	--: returns(Boolean, Boolean)
	if self.active_change or self.pausable_change then return false, false end
	local query = self:get_prepared_statement("next_dropped")
	if query:read_first_row({}) then
		local content_hash, erased_at_unix_seconds = query:get_text_or_blob(1) or "", query:get_number(2) or 0
		return true, not try_transaction(self, function()
			if not self:is_known_content(content_hash) then remove_content(content_hash, erased_at_unix_seconds) end
			self:get_prepared_statement("drop_dropped"):execute({ sqlite_database.blob_from_bytes(content_hash) })
		end)
	end
	local erased_statement = self:get_prepared_statement("has_erased")
	if not erased_statement:read_first_row({}) or erased_statement:get_number(1) == 0 then return false, false end
	local empty_log_statement = self:get_prepared_statement("empty_log")
	self.database:set_busy_timeout_ms(0)
	empty_log_statement:read_first_row({})
	local is_locked = empty_log_statement:get_number(1) ~= 0
	self.database:set_busy_timeout_ms(BUSY_TIMEOUT_MS)
	-- If something is erased before this succeeds, has_erased is set again.
	if is_locked or not try_transaction(self, function() self:get_prepared_statement("set_erased"):execute({ 0 }) end) then return true, true end
	return false, false
end

-- Returns whether a change has ever referred to the content. The answer only stays true inside a change or run_exclusively.
function StoreDatabase:is_known_content(hash)
	--: is(hash, String)
	--: returns(Boolean)
	return self:get_prepared_statement("is_content"):read_first_row({ sqlite_database.blob_from_bytes(hash) })
end

-- Calls callback while no other process can write, without recording a change. Returns false without calling it if another process is
-- writing.
function StoreDatabase:run_exclusively(callback)
	--: is(callback, Function({}, {}))
	--: returns(Boolean)
	return try_transaction(self, callback)
end

function StoreDatabase:get_change(change_number)
	--: is(change_number, Number)
	--: returns(Optional(StoredChange))
	local query = self:get_prepared_statement("change")
	if not query:read_first_row({ change_number }) then return nil end
	local made_at_unix_seconds, encoded_description, program_number, version_number, encoded_addresses = query:get_number(1) or 0, query:get_text_or_blob(2) or "", query:get_number(3) or 0, query:get_number(4) or 0, query:get_text_or_blob(5) or ""
	return { change_number = change_number, made_at_unix_seconds = made_at_unix_seconds, encoded_description = encoded_description, program_name = self:get_program_name(program_number), program_version = self:get_name(version_number), encoded_addresses = encoded_addresses }
end

-- Calls callback(object_number) for everything that up to max_count changes after after_change, until last_change, wrote to. An object can
-- come several times. Returns the last of these changes, or nil if there was none.
function StoreDatabase:for_each_changed_object(after_change, last_change, max_count, callback)
	--: is(after_change, Number); is(last_change, Number); is(max_count, Number)
	--: is(callback, Function({ Number }, {}))
	--: returns(Optional(Number))
	local query, reached_change = self:get_prepared_statement("wrote_since"), nil
	--: is(reached_change, Optional(Number))
	query:for_each_row({ after_change, last_change, max_count }, function()
		reached_change = query:get_number(1)
		record_encoding.for_each_address(query:get_text_or_blob(2) or "", function(object_number)
			--: is(object_number, Number)
			callback(object_number)
		end)
		return false
	end)
	return reached_change
end

-- Reads some of what changes wrote, from a position on: the change, how many bytes of it have been read, and the object of the last address
-- read. Returns nil if there's nothing at or after the position. Otherwise the numbers of the objects, which can repeat, and the position
-- after them. A change of the program skipped_program_name is passed over.
-- already_loaded_addresses_written_by_change: All of what the change at change_number wrote, if an earlier call returned it as following_loaded_addresses_written_by_change, which it
-- does until the change has been read to its end. SQLite reads a whole value to return a part of it, so reading it from the database for each part
-- would take time that grows with the square of its size.
--: ChangeHistoryObjectNumbers = { changed_object_numbers = List(Number), following_change_number = Number, following_byte_offset = Number, following_context_object_number = Number, following_loaded_addresses_written_by_change = Optional(String) }
local MAX_CHANGE_ADDRESS_PART_BYTES = 16384
function StoreDatabase:read_object_numbers_written_by_changes(change_number, byte_offset, context_object_number, already_loaded_addresses_written_by_change, skipped_program_name)
	--: is(change_number, Number); is(byte_offset, Number); is(context_object_number, Number); is(already_loaded_addresses_written_by_change, Optional(String)); is(skipped_program_name, String)
	--: returns(Optional(ChangeHistoryObjectNumbers))
	local found_change_number, addresses_written_by_change, is_skipped = change_number, already_loaded_addresses_written_by_change, false
	if not addresses_written_by_change then
		local author_query = self:get_prepared_statement("number_and_program_of_change_from")
		if not author_query:read_first_row({ change_number }) then return nil end
		found_change_number = author_query:get_number(1) or 0
		is_skipped = self:get_program_name(author_query:get_number(2) or 0) == skipped_program_name
	end
	local object_numbers = {}
	--: is(object_numbers, List(Number))
	local written_objects_part = { changed_object_numbers = object_numbers, following_change_number = found_change_number + 1, following_byte_offset = 0, following_context_object_number = 0, following_loaded_addresses_written_by_change = nil }
	--: is(written_objects_part, ChangeHistoryObjectNumbers)
	if is_skipped then return written_objects_part end
	if not addresses_written_by_change then
		local query = self:get_prepared_statement("written_addresses_of_change")
		query:read_first_row({ found_change_number })
		addresses_written_by_change = query:get_text_or_blob(1) or ""
	end
	local part = addresses_written_by_change:sub(byte_offset + 1, byte_offset + MAX_CHANGE_ADDRESS_PART_BYTES + record_encoding.MAX_ADDRESS_ENTRY_BYTES)
	local read_bytes, last_object_number = record_encoding.for_each_object_in_address_part(part, MAX_CHANGE_ADDRESS_PART_BYTES, context_object_number, function(object_number)
		--: is(object_number, Number)
		object_numbers[#object_numbers + 1] = object_number
	end)
	if byte_offset + read_bytes < #addresses_written_by_change then
		written_objects_part.following_change_number, written_objects_part.following_byte_offset, written_objects_part.following_context_object_number = found_change_number, byte_offset + read_bytes, last_object_number
		written_objects_part.following_loaded_addresses_written_by_change = addresses_written_by_change
	end
	return written_objects_part
end

-- Returns 0 if there is none.
function StoreDatabase:find_last_change_until(unix_seconds)
	--: is(unix_seconds, Number)
	--: returns(Number)
	local query = self:get_prepared_statement("until_time")
	return query:read_first_row({ unix_seconds }) and query:get_number(1) or 0
end

-- Returns whether the object has or had any statement at that time.
function StoreDatabase:had_statements(object_number, at_change)
	--: is(object_number, Number)
	--: is(at_change, Optional(Number))
	--: returns(Boolean)
	for _, statement in ipairs(self:get_statements(object_number)) do if not at_change or statement.written_by_change <= at_change then return true end end
	for _, address in ipairs(self:list_statement_addresses(object_number, nil)) do if self:get_statement_value(object_number, address.field, address.source, address.item, at_change) then return true end end
	return false
end

-- Returns the change that the next undo or redo is about. For "redo", that is the change that was undone.
function StoreDatabase:find_next_undo_step(undo_name, direction)
	--: is(undo_name, String)
	--: is(direction, UndoDirection)
	--: returns(Optional(Number))
	local undo_name_number = self:find_name_number(undo_name)
	local query = self:get_prepared_statement(direction == "redo" and "forth" or "back")
	if not undo_name_number or not query:read_first_row({ undo_name_number }) then return nil end
	return query:get_number(1)
end

-- Returns 0 if the change wasn't undone.
function StoreDatabase:get_undoing_change(change_number)
	--: is(change_number, Number)
	--: returns(Number)
	local query = self:get_prepared_statement("undone_by")
	return query:read_first_row({ change_number }) and query:get_number(1) or 0
end

-- Records that the current change undoes the change change_number. To be called before anything is written.
function StoreDatabase:set_undone_change(change_number)
	--: is(change_number, Number)
	--: returns()
	if self.active_change then self.active_change.undone_change = change_number end
end

function StoreDatabase:is_current_change(change_number)
	--: is(change_number, Number)
	--: returns(Boolean)
	return self.active_change ~= nil and self.active_change.change_number == change_number
end

function StoreDatabase:has_written()
	--: returns(Boolean)
	local active_change = self.active_change
	return active_change ~= nil and (active_change.address_parts[1] ~= nil or active_change.address_chunks[1] ~= nil)
end

-- Returns the undo name that the next undo or redo is about, among those that is_accepted(undo_name) accepts, and the change that made it,
-- or for "redo" the change that undid it.
function StoreDatabase:find_last_undo_name(is_accepted, direction)
	--: is(is_accepted, Function({ String }, { Boolean }))
	--: is(direction, UndoDirection)
	--: returns(Optional(String), Optional(Number))
	local query, checked_names, found_name, found_change = self:get_prepared_statement(direction == "redo" and "all_forth" or "all_back"), {}, nil, nil
	--: is(checked_names, Map(Number, Boolean))
	--: is(found_name, Optional(String))
	--: is(found_change, Optional(Number))
	query:for_each_row({}, function()
		local undo_name_number = query:get_number(1) or 0
		if checked_names[undo_name_number] then return false end
		checked_names[undo_name_number] = true
		local undo_name = self:get_name(undo_name_number)
		if is_accepted(undo_name) then found_name, found_change = undo_name, query:get_number(2) end
		return found_name ~= nil
	end)
	return found_name, found_change
end

-- Sets what can be done about the change change_number. Only inside a change: "undone" records the current one as the change that undid it.
function StoreDatabase:set_undo_state(change_number, undo_state)
	--: is(change_number, Number)
	--: is(undo_state, UndoState)
	--: returns()
	local active_change = self.active_change
	local stored_state = undo_state == "applied" and 0 or undo_state == "undone" and 1 or 2
	self:get_prepared_statement("mark"):execute({ stored_state, undo_state == "undone" and active_change and active_change.change_number or 0, change_number })
end

M.StoreDatabase = StoreDatabase

return M
