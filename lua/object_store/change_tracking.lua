-- Tracks which parts of an object were read and changed, independently of any UI. An object has a ChangeLog. It calls record_read(key)
-- where it returns something, and record_change(key) where it changes something. There are two ways to learn of changes:
--
--   A reader that uses little, such as a part of a UI, runs inside track_reads. It is notified once when something that it read there
--     changes.
--   A reader that uses much, such as an index of all songs, remembers `version` and later calls list_changed_keys_since(version).
--
-- The object chooses its keys, such as the ID of a song. Reading the key "*" depends on every recorded change.
local M = {}

-- How many changes a log keeps. list_changed_keys_since returns nil for older versions.
local MAX_LOGGED_CHANGES = 4096

local ChangeLog = {}
ChangeLog.__index = ChangeLog

-- The readers of one key. readers_by_key is the map that has this entry. The entry is removed with its last reader, so unread keys cost
-- nothing.
-- on_readers_removed: of the ChangeLog.
--: KeyReaders = { is_reader = Map(ChangeReader, Boolean), reader_count = Number, key = String, readers_by_key = Map(String, KeyReaders), on_readers_removed = Optional(Function({}, {})) }
-- read_keys: the entries that contain this reader, for removing it before it runs again.
--: ChangeReader = { is_invalidated = Boolean, read_keys = List(KeyReaders), on_invalidated = Function({ ChangeReader }, {}) }

local current_reader = nil
--: is(current_reader, Optional(ChangeReader))

-- on_readers_removed(): Called when a key has lost its last reader, for freeing what nothing shows anymore. A reader that runs again also causes this, just before it reads the key again, so
-- is_key_read only tells later whether the key is still needed.
function M.create_change_log(on_readers_removed)
	--: is(on_readers_removed, Optional(Function({}, {})))
	--: returns(ChangeLog)
	local log, readers = {}, {}
	--: is(log, Map(Number, String))
	--: is(readers, Map(String, KeyReaders))
	return setmetatable({ version = 0, log = log, readers = readers, on_readers_removed = on_readers_removed }, ChangeLog)
end

-- on_invalidated(reader): Called once after each track_reads, when a key that was read there changes. reader.is_invalidated is already
-- true.
function M.create_change_reader(on_invalidated)
	--: is(on_invalidated, Function({ ChangeReader }, {}))
	--: returns(ChangeReader)
	local read_keys = {}
	--: is(read_keys, List(KeyReaders))
	return { is_invalidated = false, read_keys = read_keys, on_invalidated = on_invalidated }
end

function M.stop_tracking_reads(reader)
	--: is(reader, ChangeReader)
	--: returns()
	for _, key_readers in ipairs(reader.read_keys) do
		if key_readers.is_reader[reader] then
			key_readers.is_reader[reader], key_readers.reader_count = nil, key_readers.reader_count - 1
			if key_readers.reader_count == 0 and key_readers.readers_by_key[key_readers.key] == key_readers then
				key_readers.readers_by_key[key_readers.key] = nil
				if key_readers.on_readers_removed then key_readers.on_readers_removed() end
			end
		end
	end
	reader.read_keys = {}
end

-- Calls callback() and makes the reader depend on exactly the keys that it reads. Returns its result, or nil and the error if it fails.
function M.track_reads(reader, callback)
	--: is(reader, ChangeReader); is(callback, Function({}, { T }))
	--: returns(Optional(T), Optional(String))
	M.stop_tracking_reads(reader)
	reader.is_invalidated = false
	local previous_reader = current_reader
	current_reader = reader
	local has_succeeded, result_or_error = pcall(callback)
	current_reader = previous_reader
	if not has_succeeded then return nil, result_or_error end
	return result_or_error, nil
end

-- Returns the result of callback(), without making the current reader depend on what it reads. Throws if it fails or returns nil.
function M.run_untracked(callback)
	--: is(callback, Function({}, { Optional(T) }))
	--: returns(T)
	local previous_reader = current_reader
	current_reader = nil
	local has_succeeded, result_or_error = pcall(callback)
	current_reader = previous_reader
	if not has_succeeded then error(result_or_error, 0) end
	if result_or_error == nil then error("nothing was returned", 0) end
	return result_or_error
end

function ChangeLog:record_read(key)
	--: is(key, String)
	--: returns()
	local reader = current_reader
	if not reader then return end
	local existing_key_readers = self.readers[key]
	local key_readers = existing_key_readers or { is_reader = {}, reader_count = 0, key = key, readers_by_key = self.readers, on_readers_removed = self.on_readers_removed }
	--: is(key_readers, KeyReaders)
	if not key_readers.is_reader[reader] then
		key_readers.is_reader[reader], key_readers.reader_count = true, key_readers.reader_count + 1
		reader.read_keys[#reader.read_keys + 1] = key_readers
	end
	if not existing_key_readers then self.readers[key] = key_readers end
end

function ChangeLog:is_key_read(key)
	--: is(key, String)
	--: returns(Boolean)
	return self.readers[key] ~= nil
end

-- Notifies the readers of a key without logging a change. For state that is derived from the objects, such as the progress of a list.
function ChangeLog:notify_readers(key)
	--: is(self, ChangeLog)
	--: is(key, String)
	--: returns()
	local key_readers = self.readers[key]
	if not key_readers then return end
	-- A reader that runs again records its reads anew, so the entry isn't needed anymore.
	self.readers[key] = nil
	for reader in pairs(key_readers.is_reader) do
		if not reader.is_invalidated then
			reader.is_invalidated = true
			reader.on_invalidated(reader)
		end
	end
	if self.on_readers_removed then self.on_readers_removed() end
end

function ChangeLog:record_change(key)
	--: is(key, String)
	--: returns()
	self.version = self.version + 1
	self.log[self.version] = key
	self.log[self.version - MAX_LOGGED_CHANGES] = nil
	self:notify_readers(key)
	self:notify_readers("*")
end

-- Notifies all readers. Faster than record_change for each key if there are very many. list_changed_keys_since returns nil for all versions
-- before this call.
function ChangeLog:record_change_to_all_keys()
	--: returns()
	local keys, log = {}, {}
	--: is(keys, List(String))
	--: is(log, Map(Number, String))
	self.version, self.log = self.version + MAX_LOGGED_CHANGES + 1, log
	for key in pairs(self.readers) do keys[#keys + 1] = key end
	for _, key in ipairs(keys) do self:notify_readers(key) end
end

-- Returns the keys that changed after this version, oldest first and with repetitions. Returns nil if the log doesn't go back that far:
-- then anything may have changed.
function ChangeLog:list_changed_keys_since(version)
	--: is(version, Number)
	--: returns(Optional(List(String)))
	if version < self.version - MAX_LOGGED_CHANGES then return nil end
	local keys = {}
	--: is(keys, List(String))
	for changed_version = version + 1, self.version do keys[#keys + 1] = self.log[changed_version] end
	return keys
end

M.ChangeLog = ChangeLog

return M
