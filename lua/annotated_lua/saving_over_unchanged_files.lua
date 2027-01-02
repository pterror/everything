-- How the commands here save files: only over what they read. source_edits is lua/text/source_edits.lua, handed in by the command, as its tests hand it one of their own.
--
--   create_native_path_unchanged_file_writer(source_edits, programs, hash_bytes) -> write(native_path, expected_hash, new_text) -> whether it was written, and if not why
--     programs: as `programs` of a command's `outside`, called only once something is written
--   write_changes_over_unchanged_files(source_edits, disk, hash_bytes, changes, report): writes each { path, before, after } of changes over what is still
--     `before`, and tells report(message) each that isn't written
local function create_native_path_unchanged_file_writer(source_edits, programs, hash_bytes)
	local disk
	return function(native_path, expected_hash, new_text)
		disk = disk or programs().files
		local path, why = disk.path_from_native_path(native_path)
		if not path then
			return nil, why or "it isn't there"
		end
		return source_edits.write_if_unchanged(disk, hash_bytes, path, expected_hash, new_text)
	end
end

local function write_changes_over_unchanged_files(source_edits, disk, hash_bytes, changes, report)
	for _, change in ipairs(changes) do
		local is_written, error_message = source_edits.write_if_unchanged(disk, hash_bytes, change.path, hash_bytes(change.before), change.after)
		if not is_written then report(change.path .. ": not written: " .. (error_message or "")) end
	end
end

return { create_native_path_unchanged_file_writer = create_native_path_unchanged_file_writer, write_changes_over_unchanged_files = write_changes_over_unchanged_files }
