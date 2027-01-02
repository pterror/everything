-- The interface of the files in which games have the texts that they show, whichever engine they are for: what the texts are, and the content of the same file
-- with some of them changed.
--
-- These files come from strangers. Reading one never runs code from it, and fails if it would take too much memory.
local files = require("files.file")
local results = require("results")

local M = {}

--: local Operation = results.Operation

-- The number of texts in one part of a list of texts.
M.MAX_GAME_TEXTS_PER_PAGE = 1000
-- The number of texts in one file.
M.MAX_GAME_TEXTS_PER_FILE = 2 ^ 20

-- What the game uses a text for.
-- "dialogue": What somebody says, or the narrator. "choice": What the player can choose. "name": Of a person, a thing or a place. "interface": In menus, and
-- messages of the game itself. "translation": In another language, of text_before_translation. "plugin data": Only an extension of the game knows whether it's shown, and a
-- change can break the extension. "code": Statements of a programming language, which can have texts inside.
-- "unclassified": It's not known what the game does with it.
--: GameTextRole = OneOf("dialogue", "choice", "name", "description", "interface", "translation", "plugin data", "code", "unclassified")

-- game_text_id: Identifies the text in this GameTextFile, for changes.
-- speaker_name: Who says it, as the game's author wrote it, which can be the name of a variable. nil if it isn't known.
-- text_before_translation: For a translation, the text that it replaces.
-- text_location: Where it is in the file, for the user.
--: GameText = { game_text_id = String, game_text = results.Content(String), game_text_role = GameTextRole, speaker_name = Optional(results.Content(String)), text_before_translation = Optional(results.Content(String)), text_location = String }
--: GameTextChange = { changed_game_text_id = String, new_game_text = String }

-- A snapshot of one file. IDs are only valid in the GameTextFile that they come from.
-- unread_text_losses: What in the file can have texts that list_game_texts lacks.
-- list_game_texts(callback): In the order of the file.
-- create_changed_text_content(changes, callback): Returns the whole content of the file with these changes, and everything else as it was. nil if this format can
--   only be read.
local GameTextFile = {} --: is_interface(GameTextFile)
GameTextFile.unread_text_losses = {} --: is_interface_field(GameTextFile.unread_text_losses, List(results.DataLoss))
function GameTextFile.list_game_texts(on_game_texts_result)
	--: is(on_game_texts_result, results.ResultCallback(results.ListPage(GameText)))
	--: returns(Operation)
end
GameTextFile.create_changed_text_content = {} --: is_interface_field(GameTextFile.create_changed_text_content, Optional(Function({ List(GameTextChange), results.ResultCallback(results.WithDataLosses(results.Content(String))) }, { Operation })))

-- game_file_name: Without its folder. Some engines give files their meaning by their names.
--: NamedGameFile = { game_file_name = String, game_file = files.File }

-- Implements the files of one engine.
-- is_text_file_recognized(named_file, callback): Whether the file looks like this format. It can still be damaged. Only reads a little.
-- read_text_file(named_file, callback)
local GameTextFormat = {} --: is_interface(GameTextFormat)
GameTextFormat.text_format_name = {} --: is_interface_field(GameTextFormat.text_format_name, String)
function GameTextFormat.is_text_file_recognized(recognized_game_file, on_text_file_recognized_result)
	--: is(recognized_game_file, NamedGameFile)
	--: is(on_text_file_recognized_result, results.ResultCallback(Boolean))
	--: returns(Operation)
end
function GameTextFormat.read_text_file(read_game_file, on_text_file_read_result)
	--: is(read_game_file, NamedGameFile)
	--: is(on_text_file_read_result, results.ResultCallback(GameTextFile))
	--: returns(Operation)
end

-- Implements list_game_texts for a list. The ID of each text has to be its index in it.
function M.create_game_text_list_function(event_loop, game_texts)
	--: is(event_loop, results.EventLoop); is(game_texts, List(GameText))
	--: returns(Function({ results.ResultCallback(results.ListPage(GameText)) }, { Operation }))
	return function(callback)
		local function list_page(first_index, page_callback)
			--: is(first_index, Number); is(page_callback, results.ResultCallback(results.ListPage(GameText)))
			--: returns(Operation)
			local page_texts = {} --: is(page_texts, List(GameText))
			for index = first_index, math.min(#game_texts, first_index + M.MAX_GAME_TEXTS_PER_PAGE - 1) do page_texts[#page_texts + 1] = game_texts[index] end
			local next_index = first_index + M.MAX_GAME_TEXTS_PER_PAGE
			return results.deliver_later(event_loop, page_callback, results.success_with_list_page(page_texts, next_index <= #game_texts and function(next_page_callback) return list_page(next_index, next_page_callback) end or nil, nil))
		end
		return list_page(1, callback)
	end
end
-- Returns the changes by the index of the text in such a list. Raises an error for the user if one isn't possible.
function M.index_game_text_changes(game_text_count, changes)
	--: is(game_text_count, Number); is(changes, List(GameTextChange))
	--: returns(Map(Number, String))
	local new_text_by_index = {} --: is(new_text_by_index, Map(Number, String))
	for _, change in ipairs(changes) do
		local index = change.changed_game_text_id:find("^%d+$") and tonumber(change.changed_game_text_id) or 0
		if index < 1 or index > game_text_count then error("the file doesn't contain the text “" .. change.changed_game_text_id .. "”", 0) end
		if new_text_by_index[index] then error("there are two changes of the same text", 0) end
		new_text_by_index[index] = change.new_game_text
	end
	return new_text_by_index
end

M.GameTextFile, M.GameTextFormat = GameTextFile, GameTextFormat
M.game_texts_interface_function_effects = {
	[GameTextFile.list_game_texts] = { changes_nothing_observable = true },
	[GameTextFile.create_changed_text_content] = { changes_nothing_observable = true },
	[GameTextFormat.is_text_file_recognized] = { changes_nothing_observable = true },
	[GameTextFormat.read_text_file] = { changes_nothing_observable = true },
}
--: is(M.game_texts_interface_function_effects, Map(InterfaceMember, results.InterfaceFunctionEffects))

return M
