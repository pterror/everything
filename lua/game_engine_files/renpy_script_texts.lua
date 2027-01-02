-- The texts in the scripts of games made with Ren'Py (*.rpy), which also have the translations into other languages, in the folder game/tl. Statements are
-- recognized as renpy/parser.py does, as far as they can have texts.
local files = require("files.file")
local game_save = require("game_engine_files.game_save")
local game_texts = require("game_engine_files.game_texts")
local json = require("web.json")
local renpy_string_literals = require("game_engine_files.renpy_string_literals")
local renpy_text_losses = require("game_engine_files.renpy_text_losses")
local results = require("results")

local M = {}

--: local RenpySourceLine = renpy_string_literals.RenpySourceLine
--: local RenpyStringLiteral = renpy_string_literals.RenpyStringLiteral

-- What a line in a block can be. "other": Nothing in which only the statement knows which strings are texts.
--: RenpyBlockCategory = OneOf("statements", "menu", "translated dialogue", "translated strings", "screen", "other")
-- block_language: Of the translations in the block.
--: RenpyBlock = { block_category = RenpyBlockCategory, block_indentation = Number, block_language = Optional(String) }

-- All statements that don't begin dialogue (renpy/parser.py), and those that Ren'Py defines itself (renpy/common/000statements.rpy).
local STATEMENT_KEYWORDS = {
	["if"] = true, ["elif"] = true, ["else"] = true, ["while"] = true, ["for"] = true, pass = true, menu = true, ["return"] = true, jump = true, call = true, scene = true, show = true, camera = true, hide = true,
	with = true, image = true, define = true, default = true, transform = true, python = true, label = true, init = true, rpy = true, screen = true, testcase = true, testsuite = true, translate = true, style = true, early = true,
	play = true, queue = true, stop = true, voice = true, pause = true, nvl = true, window = true, layeredimage = true, old = true, new = true, at = true, on = true, key = true, use = true,
} --: is(STATEMENT_KEYWORDS, Set(String))
-- The statements of screens whose first argument is a text (renpy/screenlang.py).
local SCREEN_TEXT_STATEMENTS = { text = true, textbutton = true, label = true } --: is(SCREEN_TEXT_STATEMENTS, Set(String))

-- text_from_byte, text_to_byte: The source of the text. dialogue_literal: The literal, if it has the rules of Ren'Py's own statements rather than Python's.
--: RenpyScriptTextPlace = { text_from_byte = Number, text_to_byte = Number, dialogue_literal = Optional(RenpyStringLiteral) }
--: FoundRenpyScriptTexts = { script_texts = List(game_texts.GameText), script_text_places = List(RenpyScriptTextPlace), script_unmarked_string_count = Number, script_unknown_statement_count = Number }

-- who_source: The variable of the character, or a name. nil for the narrator. who_literal: If it's a name.
--: DialogueStatement = { who_source = Optional(String), who_literal = Optional(RenpyStringLiteral), what_literal = RenpyStringLiteral }
-- Returns nil if the line isn't dialogue (say_statement in renpy/parser.py).
local function find_dialogue_statement(source, line)
	--: is(source, String); is(line, RenpySourceLine)
	--: returns(Optional(DialogueStatement))
	local first_literal, second_literal = line.line_string_literals[1], line.line_string_literals[2]
	if not first_literal or first_literal.literal_prefix ~= "" and first_literal.literal_prefix ~= "r" then return nil end
	local who_source, who_literal, what_literal = nil, nil, first_literal --: is(who_source, Optional(String)); is(who_literal, Optional(RenpyStringLiteral))
	local code_before = renpy_string_literals.trim_whitespace(source:sub(line.script_line_start_byte + 1, first_literal.literal_start_byte))
	if code_before == "" then
		-- A name as a string, and maybe attributes of its image.
		if second_literal and source:sub(first_literal.literal_end_byte + 1, second_literal.literal_start_byte):find("^[%w_%-%s@\128-\255]*$") then
			who_literal = first_literal
			who_source, what_literal = renpy_string_literals.find_python_literal_text(source, first_literal), second_literal
			-- "a" with x, or "a" id b, "c"
			if source:find("^%s+with%s", first_literal.literal_end_byte + 1) or source:find("^%s+id%s", first_literal.literal_end_byte + 1) then return nil end
		end
	else
		local first_word = code_before:match("^[%a_\128-\255][%w_\128-\255]*")
		who_source = code_before:match("^[%w_.\128-\255]+")
		if not first_word or STATEMENT_KEYWORDS[first_word] or not who_source or not code_before:find("^[%w_%-%s@\128-\255]*$", #who_source + 1) then return nil end
	end
	local code_behind = renpy_string_literals.trim_whitespace(source:sub(what_literal.literal_end_byte + 1, line.script_line_end_byte))
	if code_behind ~= "" and code_behind:sub(1, 1) ~= "#" and code_behind:sub(1, 1) ~= "(" and not (code_behind:find("^nointeract%f[^%w_]") or code_behind:find("^with%s") or code_behind:find("^id%s")) then return nil end
	return { who_source = who_source, who_literal = who_literal, what_literal = what_literal }
end

local function find_script_texts(source, pause)
	--: is(source, String); is(pause, Function({}, {}))
	--: returns(FoundRenpyScriptTexts)
	local found = { script_texts = {}, script_text_places = {}, script_unmarked_string_count = 0, script_unknown_statement_count = 0 } --: is(found, FoundRenpyScriptTexts)
	local function add_text(role, text, speaker_name, original_text, line, place)
		--: is(role, game_texts.GameTextRole); is(text, String); is(speaker_name, Optional(String)); is(original_text, Optional(String)); is(line, RenpySourceLine); is(place, RenpyScriptTextPlace)
		--: returns()
		-- An empty translation is still to be written.
		if text == "" and role ~= "translation" then return end
		local index = #found.script_texts + 1
		if index > game_texts.MAX_GAME_TEXTS_PER_FILE then error("the file has too many texts", 0) end
		found.script_texts[index] = { game_text_id = ("%d"):format(index), game_text = text, game_text_role = role, speaker_name = speaker_name, text_before_translation = original_text, text_location = ("line %d"):format(line.script_line_number) }
		found.script_text_places[index] = place
	end
	local function add_dialogue_literal(role, literal, speaker_name, original_text, line)
		--: is(role, game_texts.GameTextRole); is(literal, RenpyStringLiteral); is(speaker_name, Optional(String)); is(original_text, Optional(String)); is(line, RenpySourceLine)
		--: returns()
		add_text(role, renpy_string_literals.decode_dialogue_literal(source, literal), speaker_name, original_text, line, { text_from_byte = literal.literal_start_byte, text_to_byte = literal.literal_end_byte, dialogue_literal = literal })
	end
	-- Texts that are marked for translation, and the names of characters, can be in the code of each statement.
	local function add_code_texts(line, literals, whole_expression_role)
		--: is(line, RenpySourceLine); is(literals, List(RenpyStringLiteral)); is(whole_expression_role, Optional(game_texts.GameTextRole))
		--: returns()
		local code_texts = renpy_string_literals.find_python_code_texts(source, line.script_line_start_byte, line.script_line_end_byte, literals)
		found.script_unmarked_string_count = found.script_unmarked_string_count + code_texts.unmarked_string_count
		for _, code_text in ipairs(code_texts.python_code_texts) do
			local role = code_text.python_text_role == "marked for translation" and "interface" or code_text.python_text_role == "character name" and "name" or whole_expression_role or "unclassified"
			--: is(role, game_texts.GameTextRole)
			add_text(role, code_text.python_text, nil, nil, line, { text_from_byte = code_text.text_start_byte, text_to_byte = code_text.text_end_byte, dialogue_literal = nil })
		end
	end
	local function list_literals_from(line, first_index)
		--: is(line, RenpySourceLine); is(first_index, Number)
		--: returns(List(RenpyStringLiteral))
		local literals = {} --: is(literals, List(RenpyStringLiteral))
		for index = first_index, #line.line_string_literals do literals[#literals + 1] = line.line_string_literals[index] end
		return literals
	end

	-- blocks: Those that the line is in, from the outermost one. The lines of each are indented further than block_indentation.
	local blocks = { { block_category = "statements", block_indentation = -1, block_language = nil } } --: is(blocks, List(RenpyBlock))
	local text_before_translation = nil --: is(text_before_translation, Optional(String))
	for line_index, line in ipairs(renpy_string_literals.split_renpy_source(source, pause)) do
		if line_index % 256 == 0 then pause() end
		local block = blocks[#blocks]
		while block and line.script_line_indentation <= block.block_indentation do
			blocks[#blocks] = nil
			block = blocks[#blocks]
		end
		if not block then break end
		local code, category, language = renpy_string_literals.trim_whitespace((line.code_without_comments:gsub("%s+", " "))), block.block_category, block.block_language
		local first_word, inner_category = code:match("^[%a_$][%w_]*") or "", "other" --: is(inner_category, RenpyBlockCategory)
		local first_literal = line.line_string_literals[1]
		if category == "translated strings" then
			local text = first_literal and #line.line_string_literals == 1 and renpy_string_literals.find_python_literal_text(source, first_literal) or nil
			if first_word == "old" then text_before_translation = text
			elseif first_word == "new" and first_literal and text then
				add_text("translation", text, nil, text_before_translation, line, { text_from_byte = first_literal.literal_start_byte, text_to_byte = first_literal.literal_end_byte, dialogue_literal = nil })
			elseif first_literal then found.script_unknown_statement_count = found.script_unknown_statement_count + 1 end
		elseif category == "statements" or category == "menu" or category == "translated dialogue" then
			local translated_language, translated_part = code:match("^translate%s+([%w_\128-\255]+)%s+([%w_\128-\255]+)%s*:?")
			local dialogue = find_dialogue_statement(source, line)
			if category == "menu" and first_literal and code:find(":$") and code:find("^[r\"'`]") then
				-- A choice, maybe with arguments and a condition.
				add_dialogue_literal("choice", first_literal, nil, nil, line)
				add_code_texts(line, list_literals_from(line, 2), nil)
				inner_category = "statements"
			elseif dialogue then
				-- The launcher of Ren'Py writes the original dialogue into the comment above its translation.
				local original_dialogue = nil --: is(original_dialogue, Optional(String))
				local comment = category == "translated dialogue" and line.preceding_comment or nil
				if comment then
					-- It can also be a comment of the translator, in which a string needn't be closed.
					pcall(function()
						local original_line = renpy_string_literals.split_renpy_source(comment, function() end)[1]
						local original_statement = original_line and find_dialogue_statement(comment, original_line)
						if original_statement then original_dialogue = renpy_string_literals.decode_dialogue_literal(comment, original_statement.what_literal) end
					end)
				end
				local who_literal = dialogue.who_literal
				if who_literal and dialogue.who_source then
					add_text("name", dialogue.who_source, nil, nil, line, { text_from_byte = who_literal.literal_start_byte, text_to_byte = who_literal.literal_end_byte, dialogue_literal = nil })
				end
				add_dialogue_literal(language and "translation" or "dialogue", dialogue.what_literal, dialogue.who_source, original_dialogue, line)
			else
				if translated_language and translated_part == "strings" then
					inner_category, language, text_before_translation = "translated strings", translated_language, nil
				elseif translated_language and translated_part ~= "python" and translated_part ~= "style" then
					inner_category, language = "translated dialogue", translated_language
				elseif first_word == "label" or first_word == "if" or first_word == "elif" or first_word == "else" or first_word == "while" then
					inner_category = category == "translated dialogue" and "translated dialogue" or "statements"
				elseif first_word == "init" then
					-- "init python:" contains Python, but "init:" and "init 5:" other statements.
					inner_category = code:find("^init%s*%-?%d*%s*:$") and "statements" or code:find("%f[%w_]screen%f[^%w_]") and "screen" or "other"
				elseif first_word == "menu" then
					inner_category = "menu"
				elseif first_word == "screen" then
					inner_category = "screen"
				elseif first_literal and first_word ~= "$" and not STATEMENT_KEYWORDS[first_word] then
					found.script_unknown_statement_count = found.script_unknown_statement_count + 1
				end
				add_code_texts(line, line.line_string_literals, nil)
			end
		elseif category == "screen" then
			inner_category = first_word == "python" and "other" or "screen"
			if first_literal and SCREEN_TEXT_STATEMENTS[first_word] and first_literal.literal_prefix == "" and source:sub(line.script_line_start_byte + 1, first_literal.literal_start_byte):find("^%s*[%a]+%s+$") then
				-- Arguments of screens are Python.
				local text = renpy_string_literals.find_python_literal_text(source, first_literal)
				if text then add_text("interface", text, nil, nil, line, { text_from_byte = first_literal.literal_start_byte, text_to_byte = first_literal.literal_end_byte, dialogue_literal = nil }) end
				add_code_texts(line, list_literals_from(line, 2), nil)
			else
				add_code_texts(line, line.line_string_literals, nil)
			end
		else
			add_code_texts(line, line.line_string_literals, nil)
		end
		blocks[#blocks + 1] = { block_category = inner_category, block_indentation = line.script_line_indentation, block_language = language }
	end
	return found
end

function M.create_renpy_script_text_format(dependencies)
	--: is(dependencies, game_save.GameFileFormatDependencies)
	--: returns(game_texts.GameTextFormat)
	return { text_format_name = "Ren'Py script", is_text_file_recognized = function(named_file, callback)
		return named_file.game_file.read_part({ from_byte = 0, byte_count = 1024 }, function(result)
			if result.discriminator ~= "done" then return callback(result) end
			local file_name = named_file.game_file_name
			callback(results.success((file_name:find("%.rpym?$") ~= nil) and not result.value:find("%z")))
		end)
	end, read_text_file = function(named_file, callback)
		local operation_sequence = results.create_operation_sequence()
		operation_sequence.set_current_operation(files.read_whole_file(named_file.game_file, function(content_result)
			if content_result.discriminator ~= "done" then return callback(content_result) end
			local content, text_file = content_result.value, nil --: is(text_file, Optional(game_texts.GameTextFile))
			operation_sequence.set_current_operation(dependencies.run_computation_in_slices(function(pause)
				if not json.is_utf8(content) then error("the script isn't valid UTF-8", 0) end
				local found = find_script_texts(content, pause)
				text_file = { unread_text_losses = renpy_text_losses.create_unread_text_losses(found.script_unknown_statement_count, found.script_unmarked_string_count), list_game_texts = game_texts.create_game_text_list_function(dependencies.game_file_event_loop, found.script_texts), create_changed_text_content = function(changes, change_callback)
					local new_content, data_losses = content, {} --: is(data_losses, List(results.DataLoss))
					return dependencies.run_computation_in_slices(function(pause_changes)
						local new_text_by_index, parts, position = game_texts.index_game_text_changes(#found.script_texts, changes), {}, 0
						--: is(parts, List(String))
						-- The places are in the order of the file.
						for index, place in ipairs(found.script_text_places) do
							local new_text = new_text_by_index[index]
							if new_text then
								if not json.is_utf8(new_text) then error("the text isn't valid UTF-8", 0) end
								parts[#parts + 1] = content:sub(position + 1, place.text_from_byte)
								parts[#parts + 1] = place.dialogue_literal and renpy_string_literals.encode_dialogue_literal(new_text, place.dialogue_literal) or renpy_string_literals.encode_python_literal(new_text)
								position = place.text_to_byte
							end
							if index % 1024 == 0 then pause_changes() end
						end
						parts[#parts + 1] = content:sub(position + 1)
						new_content = table.concat(parts)
						data_losses = renpy_text_losses.create_translation_data_losses(found.script_texts, new_text_by_index, true)
					end, function(result)
						if result.discriminator ~= "done" then return change_callback(result) end
						change_callback(results.success_with_data_losses(new_content, data_losses))
					end)
				end }
			end, function(result)
				if result.discriminator ~= "done" then return callback(result) end
				callback(text_file and results.success(text_file) or results.failed("the script can't be read"))
			end))
		end))
		return operation_sequence.operation
	end }
end

return M
