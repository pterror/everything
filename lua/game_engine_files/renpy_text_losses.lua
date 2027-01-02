-- What reading and changing the texts of a game made with Ren'Py loses, for both of its formats.
local game_texts = require("game_engine_files.game_texts")
local results = require("results")

local M = {}

function M.create_unread_text_losses(unknown_statement_count, other_string_count)
	--: is(unknown_statement_count, Number); is(other_string_count, Number)
	--: returns(List(results.DataLoss))
	local unread_text_losses = {} --: is(unread_text_losses, List(results.DataLoss))
	if unknown_statement_count > 0 then
		unread_text_losses[1] = { recognized_cause = nil, lost_item_description = ("the texts in %d statements"):format(unknown_statement_count), identifying_content = nil, reason = "these statements aren't part of Ren'Py or couldn't be recognized", changes_missing_since_unix_seconds = nil }
	end
	if other_string_count > 0 then
		unread_text_losses[#unread_text_losses + 1] = { recognized_cause = nil, lost_item_description = ("%d strings in code"):format(other_string_count), identifying_content = nil, reason = "nothing marks them as texts that the game shows", changes_missing_since_unix_seconds = nil }
	end
	return unread_text_losses
end

-- What changing a text that isn't a translation does. Ren'Py finds the translation of dialogue by a checksum of the statement, and of other texts by the text.
-- is_dialogue_found_by_text: Whether the first is the case for this file.
function M.create_translation_data_losses(script_texts, new_text_by_index, is_dialogue_found_by_text)
	--: is(script_texts, List(game_texts.GameText)); is(new_text_by_index, Map(Number, String)); is(is_dialogue_found_by_text, Boolean)
	--: returns(List(results.DataLoss))
	for index in pairs(new_text_by_index) do
		local script_text = script_texts[index]
		if script_text and script_text.game_text_role ~= "translation" and (script_text.game_text_role ~= "dialogue" or is_dialogue_found_by_text) then
			return { { recognized_cause = nil, lost_item_description = "the translations of the changed texts into other languages, if the game has any", identifying_content = nil, reason = "Ren'Py finds the translation of a text by the original text, so it shows the changed text in these languages too", changes_missing_since_unix_seconds = nil } }
		end
	end
	return {}
end

return M
