-- The interface of the files in which games keep a player's progress, whichever engine wrote them: what is in a save, as a tree, and the content of the
-- same file with some of it changed.
--
-- Saves come from strangers. Reading one never runs code from it, and fails if it would take too much memory.
local files = require("files.file")
local json = require("web.json")
local results = require("results")

local M = {}

-- What the formats for files of games use. run_computation_in_slices: So that reading a large file doesn't block the app.
--: GameFileFormatDependencies = { game_file_event_loop = results.EventLoop, run_computation_in_slices = results.RunInSlices }
--: is_data_type(GameFileFormatDependencies)
--: extends(GameFileFormatDependencies, results.SlicedComputationDependency)

--: local Operation = results.Operation

-- The number of entries in one part of a list of entries.
M.MAX_SAVE_ENTRIES_PER_PAGE = 1000
-- As in CPython, as converting more digits takes too long.
M.MAX_INTEGER_DIGITS = 4300

-- save_integer_digits: In decimal, with "-" in front of a negative integer, as it can be larger than a Number can hold exactly.
-- child_container_id: For GameSave.list_save_entries. A container can be inside itself, and the same one can be in many places; then it has the same ID
--   in all of them, and a change of its entries changes all of them.
-- container_category: "mapping": its entries have names. "sequence": they have an order. "set": neither. "object": an object of a class; its
--   entries are its fields, followed by its items if it's also a list or a mapping.
-- container_class_name: The name that the game's code gives the class, or nil if it's an ordinary container of the language.
-- "uninterpreted": A value that this code doesn't understand. It stays as it is. value_description: What is known of it, for the user.
--: GameSaveValue = OneOf(
--:   { discriminator = "text", save_text = results.Content(String) },
--:   { discriminator = "bytes", save_bytes = results.Content(String) },
--:   { discriminator = "integer", save_integer_digits = String },
--:   { discriminator = "float", save_float = Number },
--:   { discriminator = "boolean", save_boolean = Boolean },
--:   { discriminator = "null" },
--:   { discriminator = "container", child_container_id = String, container_category = OneOf("mapping", "sequence", "set", "object"), container_class_name = Optional(String), child_entry_count = Number },
--:   { discriminator = "uninterpreted", value_description = String }
--: )
-- save_entry_id: Identifies the entry in this GameSave, for changes.
-- save_entry_name: nil in sequences and sets.
-- value_at_time_of_saving: Only for entries with a name. If the game doesn't start with the value that the player saw when saving, but goes back to an earlier one and runs the code
--   since then again, this is what the player saw, and save_entry_value is the earlier one. So the game can change the value again right after loading.
--   nil if they are the same.
-- is_value_replaceable, is_entry_removable: Whether create_changed_content supports it.
--: GameSaveEntry = { save_entry_id = String, save_entry_name = Optional(String), save_entry_value = GameSaveValue, value_at_time_of_saving = Optional(GameSaveValue), is_value_replaceable = Boolean, is_entry_removable = Boolean }

--: NewGameSaveValue = OneOf(
--:   { discriminator = "text", new_save_text = String },
--:   { discriminator = "integer", new_save_integer_digits = String },
--:   { discriminator = "float", new_save_float = Number },
--:   { discriminator = "boolean", new_save_boolean = Boolean },
--:   { discriminator = "null" }
--: )
-- "insert entry": preceding_entry_id: The entry of the same container after which the new one is inserted, or nil for the beginning.
--   inserted_entry_name: nil in sequences and sets. Has to be new there.
--: GameSaveChange = OneOf(
--:   { discriminator = "replace value", changed_entry_id = String, replacement_value = NewGameSaveValue },
--:   { discriminator = "remove entry", removed_entry_id = String },
--:   { discriminator = "insert entry", receiving_container_id = String, preceding_entry_id = Optional(String), inserted_entry_name = Optional(String), inserted_value = NewGameSaveValue }
--: )

-- A snapshot of one file. IDs are only valid in the GameSave that they come from.
-- root_container_id: The container of everything.
-- reading_data_losses: What of the file isn't understood. It's kept when the file is changed.
-- list_save_entries(container_id, callback)
-- create_changed_content(changes, callback): Returns the whole content of the file with these changes, and everything else as it was. Without changes, that is
--   the same content. The data losses say what the game does differently with the changed file, such as asking whether to trust it. Each change refers to the
--   save as it was read, so several can refer to the same container. Fails if the game wouldn't load the file with the changes.
local GameSave = {} --: is_interface(GameSave)
GameSave.root_container_id = {} --: is_interface_field(GameSave.root_container_id, String)
GameSave.reading_data_losses = {} --: is_interface_field(GameSave.reading_data_losses, List(results.DataLoss))
function GameSave.list_save_entries(listed_container_id, on_save_entries_result)
	--: is(listed_container_id, String)
	--: is(on_save_entries_result, results.ResultCallback(results.ListPage(GameSaveEntry)))
	--: returns(Operation)
end
function GameSave.create_changed_content(save_changes, on_changed_save_content_result)
	--: is(save_changes, List(GameSaveChange))
	--: is(on_changed_save_content_result, results.ResultCallback(results.WithDataLosses(results.Content(String))))
	--: returns(Operation)
end

-- Implements one file format.
-- is_save_recognized(file, callback): Whether the file looks like this format. It can still be damaged. Only reads a little.
-- read_save(file, callback)
local GameSaveFormat = {} --: is_interface(GameSaveFormat)
GameSaveFormat.save_format_name = {} --: is_interface_field(GameSaveFormat.save_format_name, String)
function GameSaveFormat.is_save_recognized(save_file, on_save_recognized_result)
	--: is(save_file, files.File)
	--: is(on_save_recognized_result, results.ResultCallback(Boolean))
	--: returns(Operation)
end
function GameSaveFormat.read_save(save_file, on_save_read_result)
	--: is(save_file, files.File)
	--: is(on_save_read_result, results.ResultCallback(GameSave))
	--: returns(Operation)
end

-- Returns an error message if a new value can't be stored, or nil.
function M.find_new_save_value_error(new_save_value)
	--: is(new_save_value, NewGameSaveValue)
	--: returns(Optional(String))
	if new_save_value.discriminator == "integer" then
		local digits = new_save_value.new_save_integer_digits
		if not digits:find("^%-?%d+$") then return "“" .. digits .. "” isn't an integer" end
		if #digits > M.MAX_INTEGER_DIGITS then return "the integer is too long" end
	elseif new_save_value.discriminator == "float" then
		local number = new_save_value.new_save_float
		if number ~= number or math.abs(number) == math.huge then return "the number isn't finite" end
	elseif new_save_value.discriminator == "text" then
		if not json.is_utf8(new_save_value.new_save_text) then return "the text isn't valid UTF-8" end
	else
		return nil
	end
	return nil
end

M.GameSave, M.GameSaveFormat = GameSave, GameSaveFormat
M.game_save_interface_function_effects = {
	[GameSave.list_save_entries] = { changes_nothing_observable = true },
	[GameSave.create_changed_content] = { changes_nothing_observable = true },
	[GameSaveFormat.is_save_recognized] = { changes_nothing_observable = true },
	[GameSaveFormat.read_save] = { changes_nothing_observable = true },
}
--: is(M.game_save_interface_function_effects, Map(InterfaceMember, results.InterfaceFunctionEffects))

return M
