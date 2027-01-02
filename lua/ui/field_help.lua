-- Help while the user types in a field: marks problems, suggests completions, and explains what the text means, based on any number of
-- assistants (writing.language_assistant). This module contains the state and handles the keys. ui.help_popup displays the popup, and
-- ui.element_tree the marks. Pass the result of new() to Field:set_help().
local change_tracking = require("object_store.change_tracking")
local text_edit = require("text.edit")
local assisted_text = require("writing.assisted_text")
local language_assistant = require("writing.language_assistant")
local piece_tree = require("text.piece_tree")
local results = require("results")
local short_markdown = require("documents.short_markdown")
local typed_text_suggesters = require("writing.typed_text_suggester")

local M = {}

local max, min = math.max, math.min

-- In milliseconds. EXPLANATION_DELAY_MS: how long the pointer has to rest before an explanation appears. POPUP_CLOSE_DELAY_MS: how long the
-- popup stays after the pointer has left the text, so that the pointer can reach it (WCAG 2.2, 1.4.13). ITEMS_PER_PAGE: by how many items
-- Page Up and Page Down move.
local EXPLANATION_DELAY_MS, POPUP_CLOSE_DELAY_MS, ITEMS_PER_PAGE = 450, 350, 8
-- If the assistants need longer than this, a message tells the user that they are still searching.
local SEARCH_MESSAGE_DELAY_MS = 700
-- The maximum length of a word that is completed.
local MAX_WORD_BYTES = 200

-- should_mark_problems: mark problems, and explain them when the pointer is over them. The commands work regardless of these settings,
-- except that nothing is marked if should_mark_problems is false.
--: HelpSettings = { should_mark_problems = Boolean, should_suggest_while_typing = Boolean, should_explain_on_hover = Boolean }
-- document_name: what the assistants call the text, also in their changes. get_help_settings: returns the current settings.
-- on_help_changed: called when the marks, the popup or the available features have changed.
-- review_multi_file_changes: lets the user review changes that affect other files, which have the paths of these files as names if the
-- folder of the assistant is known. nil: such changes aren't offered.
-- visit_locations(locations, title): goes to the location if there is only one. Otherwise lets the user choose. nil: only locations in this
-- text are supported.
--: FieldHelpOptions = {
--:   edited_text = text_edit.Text, event_loop = results.EventLoop, document_name = String, get_help_settings = Function({}, { HelpSettings }),
--:   show_message = Function({ String }, {}), on_help_changed = Function({}, {}),
--:   review_multi_file_changes = Optional(Function({ List(language_assistant.FileEdit) }, {})),
--:   visit_locations = Optional(Function({ List(TextLocation), String }, {})),
--: }
--: is_data_type(FieldHelpOptions)
-- spot_path: the path of the file, nil for this text.
--: TextLocation = { spot_path = Optional(String), spot_place = language_assistant.FileTextRange }
-- problem_kind: nil if it isn't about a problem.
--: PopupText = { problem_kind = Optional(language_assistant.DiagnosticSeverity), text = String }
--: PopupItem = { label = String, explanation = Optional(String), text_changes = List(language_assistant.FileEdit) }
--: HelpFeature = OneOf("problems", "complete", "explain", "fix", "definitions", "uses")
--: PopupKind = OneOf("completion", "fixes", "about")
-- start_byte, end_byte: the range that it's about. caret_byte: the position of the caret when the popup opened, or after the last typed
-- letter.
-- active_item_index: 0 if no item is active. captures_item_keys: Up, Down, Enter and Tab are for the items.
-- was_opened_by_pointer: it closes when the pointer moves away, and not when the caret does.
--: HelpPopupContent = {
--:   kind = PopupKind, start_byte = Number, popup_texts = List(PopupText), popup_items = List(PopupItem), active_item_index = Number, captures_item_keys = Boolean, caret_byte = Number,
--:   was_requested_by_command = Boolean, was_opened_by_pointer = Boolean, end_byte = Number,
--: }
-- The fields of control.Key that are needed here.
--: Key = { key_name = Optional(String), is_shift_pressed = Boolean, is_ctrl_pressed = Boolean, is_alt_pressed = Boolean, is_super_pressed = Boolean }

-- The color must not be the only sign of the kind of a problem.
local PROBLEM_LABELS_BY_KIND = { mistake = "Error", doubt = "Warning", hint = "Hint" } --: is(PROBLEM_LABELS_BY_KIND, Map(String, String))
-- Longer explanations are cut off.
local MAX_EXPLANATION_BYTES = 1200

local function convert_markdown_to_text(markdown)
	--: is(markdown, String)
	--: returns(String)
	return short_markdown.get_plain_text(markdown, MAX_EXPLANATION_BYTES)
end

-- Only explanations are in Markdown. The message of a problem can contain a literal "*" or "_".
local function format_popup_text(popup_text)
	--: is(popup_text, PopupText)
	--: returns(String)
	local kind = PROBLEM_LABELS_BY_KIND[popup_text.problem_kind or ""]
	if not kind then return convert_markdown_to_text(popup_text.text) end
	return kind .. ": " .. short_markdown.truncate(popup_text.text:gsub("^%s+", ""):gsub("%s+$", ""), MAX_EXPLANATION_BYTES)
end
M.format_popup_text, M.MAX_EXPLANATION_BYTES = format_popup_text, MAX_EXPLANATION_BYTES

local Help = {}
Help.__index = Help

local function do_nothing()
	--: returns()
end

function M.new(options)
	--: is(options, FieldHelpOptions)
	--: returns(Help)
	local edited_text, on_help_changed = options.edited_text, options.on_help_changed
	local assistants = assisted_text.new({ event_loop = options.event_loop, get_current_text = function() return edited_text.content end, on_problems_changed = on_help_changed })
	local popup, cancel_request, hovered_byte = nil, do_nothing, nil --: is(popup, Optional(HelpPopupContent)); is(cancel_request, Function({}, {})); is(hovered_byte, Optional(Number))
	local close_listeners = {} --: is(close_listeners, List(Function({}, {})))
	-- cancel_request: cancels the request whose result opens the next popup. hover_change_count: changes whenever the pointer moves to
	-- something else.
	local self = setmetatable({ options = options, edited_text = edited_text, assisted_text = assistants, popup = popup, cancel_request = cancel_request, hovered_byte = hovered_byte, hover_change_count = 0, is_popup_hovered = false, has_unhandled_edit = false, close_listeners = close_listeners, stop_following_edits = do_nothing, changes = change_tracking.create_change_log() }, Help)
	self.stop_following_edits = edited_text:subscribe_to_changes(function(start_byte, end_byte, text)
		assistants:on_text_replaced(start_byte, end_byte, text)
		self.has_unhandled_edit = true
		local open_popup = self.popup
		if not open_popup then return end
		-- The previous suggestions stay valid while the user continues the word, until the assistants have returned new ones.
		local length_change, is_change_outdated = #text - (end_byte - start_byte), false
		for _, item in ipairs(open_popup.popup_items) do
			for _, change in ipairs(item.text_changes) do
				if change.relative_path ~= options.document_name or change.end_byte < start_byte then continue end
				if change.start_byte >= end_byte and change.start_byte > start_byte then change.start_byte, change.end_byte = change.start_byte + length_change, change.end_byte + length_change
				elseif change.start_byte <= start_byte and change.end_byte >= end_byte then change.end_byte = change.end_byte + length_change
				else is_change_outdated = true end
			end
		end
		if open_popup.start_byte >= end_byte and open_popup.start_byte > start_byte then open_popup.start_byte = open_popup.start_byte + length_change end
		if is_change_outdated or open_popup.kind ~= "completion" then self:close_popup() end
	end)
	return self
end

-- Adds an assistant and returns a function that removes it. document_name: what this assistant calls the text. nil: the name from the
-- options. folder_path, should_wait: as in writing.assisted_text.
function Help:add_assistant(assistant, document_name, folder_path, should_wait)
	--: is(assistant, language_assistant.LanguageAssistant); is(document_name, Optional(String)); is(folder_path, Optional(String)); is(should_wait, Optional(Boolean))
	--: returns(Function({}, {}))
	local remove = self.assisted_text:add_assistant(assistant, document_name or self.options.document_name, folder_path, should_wait)
	if self.edited_text.can_change then self.assisted_text:start_dormant_assistants() end
	self.options.on_help_changed()
	return remove
end

-- Adds suggestions to those of the assistants: list_typed_text_suggestions(caret) returns them for the text before the caret.
function Help:set_typed_text_suggestion_source(list_typed_text_suggestions)
	--: is(list_typed_text_suggestions, Function({ Number }, { List(typed_text_suggesters.TypedTextSuggestion) }))
	--: returns()
	self.list_typed_text_suggestions = list_typed_text_suggestions
	self.options.on_help_changed()
end

-- As ask_again() in writing.assisted_text.
function Help:request_problems_again(assistant)
	--: is(assistant, Optional(language_assistant.LanguageAssistant))
	--: returns()
	self.assisted_text:refresh_problems(assistant)
end

-- Must be called when a read-only text becomes editable.
function Help:prepare_for_editing()
	--: returns()
	self.assisted_text:start_dormant_assistants()
end

-- Returns the changes with names that are independent of the assistant: document_name for this text, and paths for other files.
local function rename_text_changes(self, text_changes, attached_assistant)
	--: is(self, Help); is(text_changes, List(language_assistant.FileEdit)); is(attached_assistant, assisted_text.AttachedAssistant)
	--: returns(List(language_assistant.FileEdit))
	local renamed_changes = {} --: is(renamed_changes, List(language_assistant.FileEdit))
	for i, text_change in ipairs(text_changes) do
		renamed_changes[i] = { relative_path = text_change.relative_path == attached_assistant.relative_path and self.options.document_name or (attached_assistant.folder_path or "") .. "/" .. text_change.relative_path, start_byte = text_change.start_byte, end_byte = text_change.end_byte, new_text = text_change.new_text }
	end
	return renamed_changes
end

-- Returns the problems to mark in a range, sorted. The list is empty if the user has turned marks off.
function Help:list_problems_in_range(start_byte, end_byte)
	--: is(start_byte, Number); is(end_byte, Number)
	--: returns(List(assisted_text.LocatedProblem))
	if not self.options.get_help_settings().should_mark_problems then return {} end
	return self.assisted_text:get_problems_between(start_byte, end_byte)
end

-- Returns whether a command makes sense at the moment.
function Help:is_feature_available(feature)
	--: is(feature, HelpFeature)
	--: returns(Boolean)
	if not self.assisted_text:has_assistants() then return feature == "complete" and self.list_typed_text_suggestions ~= nil and self.edited_text.can_change end
	if feature == "problems" then return self.options.get_help_settings().should_mark_problems end
	if feature == "definitions" or feature == "uses" then
		return self.assisted_text:can_any_assistant(function(text)
			--: is(text, language_assistant.OpenText)
			return (feature == "uses" and text.find_references or feature == "definitions" and text.find_definitions) ~= nil
		end)
	end
	return self.edited_text.can_change or feature == "explain"
end

local function set_popup(self, popup)
	--: is(self, Help); is(popup, Optional(HelpPopupContent))
	--: returns()
	if not popup and not self.popup then return end
	self.popup = popup
	self.changes:record_change("")
	self.options.on_help_changed()
end

function Help:close_popup()
	--: returns()
	self.cancel_request()
	self.cancel_request, self.is_popup_hovered = do_nothing, false
	set_popup(self, nil)
end

-- Problems -----------------------------------------------------------------------------------

local function create_problem_texts(located_problems)
	--: is(located_problems, List(assisted_text.LocatedProblem))
	--: returns(List(PopupText))
	local popup_texts = {} --: is(popup_texts, List(PopupText))
	for i, located_problem in ipairs(located_problems) do popup_texts[i] = { problem_kind = located_problem.problem.diagnostic_severity, text = located_problem.problem.message } end
	return popup_texts
end

-- Returns whether all of these changes can be applied from here.
local function can_apply_changes(self, text_changes)
	--: is(self, Help); is(text_changes, List(language_assistant.FileEdit))
	--: returns(Boolean)
	if self.options.review_multi_file_changes then return true end
	for _, text_change in ipairs(text_changes) do if text_change.relative_path ~= self.options.document_name then return false end end
	return true
end

-- callback: receives the fixes for the problems at a position when they are known.
local function find_fixes(self, byte_offset, callback)
	--: is(self, Help); is(byte_offset, Number); is(callback, Function({ List(assisted_text.LocatedProblem), List(PopupItem) }, {}))
	--: returns(Function({}, {}))
	local is_over = false
	local running = {} --: is(running, List(results.Operation))
	local stop = self.assisted_text:wait_for_current_problems(function()
		local located_problems = self.assisted_text:get_problems_at(byte_offset)
		local pending_count, items_by_problem = #located_problems, {} --: is(items_by_problem, List(List(PopupItem)))
		if pending_count == 0 then return callback(located_problems, {}) end
		for i, located_problem in ipairs(located_problems) do
			items_by_problem[i] = {}
			running[#running + 1] = located_problem.problem.list_fixes(function(result)
				--: is(result, results.Result(List(language_assistant.ProblemFix)))
				local popup_items = {} --: is(popup_items, List(PopupItem))
				for _, fix in ipairs(result.discriminator == "done" and result.value or {}) do
					local text_changes = rename_text_changes(self, fix.file_edits, located_problem.attached_assistant)
					if can_apply_changes(self, text_changes) then popup_items[#popup_items + 1] = { label = fix.title, explanation = nil, text_changes = text_changes } end
				end
				items_by_problem[i], pending_count = popup_items, pending_count - 1
				if pending_count > 0 or is_over then return end
				is_over = true
				local fixes = {} --: is(fixes, List(PopupItem))
				for _, problem_items in ipairs(items_by_problem) do for _, item in ipairs(problem_items) do fixes[#fixes + 1] = item end end
				callback(located_problems, fixes)
			end)
		end
	end)
	return function()
		is_over = true
		stop()
		for _, operation in ipairs(running) do operation.cancel() end
	end
end

-- Returns the byte range of the word around an offset.
function Help:get_word_range_at(byte_offset)
	--: is(byte_offset, Number)
	--: returns(Number, Number)
	local content = self.edited_text.content
	local search_start = max(0, byte_offset - MAX_WORD_BYTES)
	local word_start, word_end = piece_tree.get_text_range(content, search_start, byte_offset):match("[%w_\128-\255]*$"), piece_tree.get_text_range(content, byte_offset, min(content.byte_count, byte_offset + MAX_WORD_BYTES)):match("^[%w_\128-\255]*")
	return byte_offset - #(word_start or ""), byte_offset + #(word_end or "")
end

-- Shows the problems at a position immediately, and adds the explanation of the assistants when it arrives.
local function show_information(self, byte_offset, by_pointer, with_explanation)
	--: is(self, Help); is(byte_offset, Number); is(by_pointer, Boolean); is(with_explanation, Boolean)
	--: returns()
	self:close_popup()
	local located_problems = self:list_problems_in_range(byte_offset, byte_offset)
	local first_problem, explanations, fix_items = located_problems[1], {}, {} --: is(explanations, List(PopupText)); is(fix_items, List(PopupItem))
	local word_start, word_end = self:get_word_range_at(byte_offset)
	local popup = { kind = "about", start_byte = first_problem and first_problem.start_byte or word_start, end_byte = first_problem and first_problem.end_byte or word_end, popup_texts = create_problem_texts(located_problems), popup_items = {}, active_item_index = 0, captures_item_keys = false, caret_byte = self.edited_text.caret, was_requested_by_command = not by_pointer, was_opened_by_pointer = by_pointer } --: is(popup, HelpPopupContent)
	local function shown_now()
		-- The popup was closed in the meantime.
		if self.popup ~= popup and #popup.popup_texts > 0 then return end
		local texts = create_problem_texts(located_problems)
		for _, popup_text in ipairs(explanations) do texts[#texts + 1] = popup_text end
		popup.popup_texts, popup.popup_items = texts, fix_items
		if #texts > 0 then set_popup(self, popup) end
	end
	if first_problem then set_popup(self, popup) end
	local stop_fixes, stop_explaining = do_nothing, do_nothing --: is(stop_fixes, Function({}, {})); is(stop_explaining, Function({}, {}))
	if first_problem and self.edited_text.can_change then
		stop_fixes = find_fixes(self, byte_offset, function(_, items)
			fix_items = items
			shown_now()
		end)
	end
	if with_explanation then
		stop_explaining = self.assisted_text:request_answers(function(text, told_one)
			--: is(text, language_assistant.OpenText); is(told_one, results.ResultCallback(String))
			local explain = text.explain
			return explain and explain(byte_offset, told_one)
		end, function(answers, error_messages)
			--: is(answers, List(assisted_text.AssistantAnswer(String))); is(error_messages, List(String))
			for _, assistant_answer in ipairs(answers) do if assistant_answer.answer_value:find("%S") then explanations[#explanations + 1] = { problem_kind = nil, text = assistant_answer.answer_value } end end
			shown_now()
			if not by_pointer and #popup.popup_texts == 0 then self.options.show_message(error_messages[1] or "No information") end
		end, by_pointer)
	end
	self.cancel_request = function()
		stop_fixes()
		stop_explaining()
	end
end

-- Moves the caret to the next problem (1) or the previous one (-1) and explains it.
function Help:select_adjacent_problem(direction)
	--: is(direction, Number)
	--: returns()
	self:close_popup()
	local edited_text = self.edited_text
	self.cancel_request = self.assisted_text:wait_for_current_problems(function(is_whole)
		local problems = self.assisted_text.problems
		local first_problem, last_problem, target_problem = problems[1], problems[#problems], nil --: is(target_problem, Optional(assisted_text.LocatedProblem))
		if not first_problem or not last_problem then return self.options.show_message(self.assisted_text:list_error_messages()[1] or is_whole and "No errors" or "Still checking for errors") end
		for _, located_problem in ipairs(problems) do
			if direction > 0 and located_problem.start_byte > edited_text.caret then
				target_problem = located_problem
				break
			elseif direction < 0 and located_problem.start_byte < edited_text.caret then target_problem = located_problem end
		end
		target_problem = target_problem or direction > 0 and first_problem or last_problem
		edited_text:select(target_problem.start_byte, target_problem.start_byte)
		show_information(self, target_problem.start_byte, false, false)
		self.options.on_help_changed()
	end)
end

function Help:show_explanation()
	--: returns()
	show_information(self, self.edited_text.caret, false, true)
end

function Help:show_fixes()
	--: returns()
	self:close_popup()
	local caret, edited_text = self.edited_text.caret, self.edited_text
	self.cancel_request = find_fixes(self, caret, function(located_problems, items)
		--: is(located_problems, List(assisted_text.LocatedProblem)); is(items, List(PopupItem))
		local first_problem = located_problems[1]
		if not first_problem then return self.options.show_message("No error here") end
		if #items == 0 then return self.options.show_message("No fixes available") end
		set_popup(self, { kind = "fixes", start_byte = first_problem.start_byte, end_byte = first_problem.end_byte, popup_texts = create_problem_texts(located_problems), popup_items = items, active_item_index = 1, captures_item_keys = true, caret_byte = edited_text.caret, was_requested_by_command = true, was_opened_by_pointer = false })
	end)
end

-- Places -------------------------------------------------------------------------------------

-- find(text, position, callback): asks one assistant for locations. Returns nil if the assistant doesn't support this. empty_message: the
-- message if there are no locations. title: that of the list if there are several.
local function find_locations(self, title, empty_message, request_locations)
	--: is(self, Help); is(title, String); is(empty_message, String)
	--: is(request_locations, Function({ language_assistant.OpenText, Number, results.ResultCallback(List(language_assistant.FileTextRange)) }, { Optional(results.Operation) }))
	--: returns()
	self:close_popup()
	local edited_text, options, has_answer = self.edited_text, self.options, false
	local caret, is_message_shown = edited_text.caret, false
	local stop = self.assisted_text:request_answers(function(text, told_one)
		--: is(text, language_assistant.OpenText); is(told_one, results.ResultCallback(List(language_assistant.FileTextRange)))
		return request_locations(text, caret, told_one)
	end, function(answers, error_messages)
		--: is(answers, List(assisted_text.AssistantAnswer(List(language_assistant.FileTextRange)))); is(error_messages, List(String))
		has_answer = true
		local all_locations, is_known = {}, {} --: is(all_locations, List(TextLocation)); is(is_known, Set(String))
		for _, assistant_answer in ipairs(answers) do
			for _, text_place in ipairs(assistant_answer.answer_value) do
				local folder, path = assistant_answer.answered_by.folder_path, nil --: is(path, Optional(String))
				if text_place.relative_path ~= assistant_answer.answered_by.relative_path then
					if not folder then continue end
					path = folder .. "/" .. text_place.relative_path
				end
				local key = (path or "") .. "\0" .. text_place.start_byte
				if is_known[key] or not path and text_place.end_byte > edited_text:length() then continue end
				is_known[key], all_locations[#all_locations + 1] = true, { spot_path = path, spot_place = text_place }
			end
		end
		if #all_locations == 0 then return options.show_message(error_messages[1] or empty_message) end
		if is_message_shown then options.show_message("") end
		local visit_locations, own_locations = options.visit_locations, {} --: is(own_locations, List(TextLocation))
		if visit_locations then return visit_locations(all_locations, title) end
		for _, text_location in ipairs(all_locations) do if not text_location.spot_path then own_locations[#own_locations + 1] = text_location end end
		local first_location = own_locations[1]
		if not first_location then return options.show_message(empty_message) end
		edited_text:select(first_location.spot_place.start_byte, first_location.spot_place.end_byte)
		options.on_help_changed()
	end)
	options.event_loop.schedule(function()
		if has_answer then return end
		is_message_shown = true
		options.show_message("Searching…")
	end, options.event_loop.now_ms() + SEARCH_MESSAGE_DELAY_MS)
	self.cancel_request = function()
		if is_message_shown and not has_answer then options.show_message("") end
		has_answer = true
		stop()
	end
end

function Help:go_to_definition()
	--: returns()
	find_locations(self, "Definitions", "No definition found", function(text, byte_offset, callback)
		local find = text.find_definitions
		return find and find(byte_offset, callback)
	end)
end

function Help:list_uses()
	--: returns()
	find_locations(self, "Uses", "No uses found", function(text, byte_offset, callback)
		local find = text.find_references
		return find and find(byte_offset, callback)
	end)
end

-- Completing ---------------------------------------------------------------------------------

local function request_completions(self, is_called)
	--: is(self, Help); is(is_called, Boolean)
	--: returns()
	self.cancel_request()
	local edited_text = self.edited_text
	local caret = edited_text.caret
	local function show_completions(answers, error_messages)
		--: is(answers, List(assisted_text.AssistantAnswer(List(language_assistant.Completion)))); is(error_messages, List(String))
		if edited_text.caret ~= caret then return end
		local items, start_byte, is_known = {}, caret, {} --: is(items, List(PopupItem)); is(is_known, Set(String))
		for _, assistant_answer in ipairs(answers) do
			for _, completion in ipairs(assistant_answer.answer_value) do
				local text_changes = rename_text_changes(self, completion.file_edits, assistant_answer.answered_by)
				if is_known[completion.label] or not can_apply_changes(self, text_changes) then continue end
				is_known[completion.label] = true
				for _, change in ipairs(text_changes) do
					if change.relative_path == self.options.document_name and change.start_byte <= caret and caret <= change.end_byte then start_byte = min(start_byte, change.start_byte) end
				end
				items[#items + 1] = { label = completion.label, explanation = completion.explanation, text_changes = text_changes }
			end
		end
		local list_typed_text_suggestions = self.list_typed_text_suggestions
		for _, suggestion in ipairs(list_typed_text_suggestions and list_typed_text_suggestions(caret) or {}) do
			local label, typed_text_replacement = suggestion.suggestion_label, suggestion.typed_text_replacement
			if is_known[label] then continue end
			is_known[label] = true
			local replaced_start_byte = caret - typed_text_replacement.replaced_byte_count_before_caret
			start_byte = min(start_byte, replaced_start_byte)
			items[#items + 1] = { label = label, explanation = nil, text_changes = { { relative_path = self.options.document_name, start_byte = replaced_start_byte, end_byte = caret, new_text = typed_text_replacement.replacement_for_typed_text } } }
		end
		-- Don't suggest what is already in the text, unless the user has asked for suggestions.
		local single_item = #items == 1 and items[1]
		local change = single_item and single_item.text_changes[1]
		if change and not is_called and edited_text:get_text_range(change.start_byte, change.end_byte) == change.new_text then items = {} end
		if #items == 0 then
			if is_called and not self.popup then self.options.show_message(error_messages[1] or "No suggestions") end
			return self:close_popup()
		end
		set_popup(self, { kind = "completion", start_byte = start_byte, end_byte = caret, popup_texts = {}, popup_items = items, active_item_index = is_called and 1 or 0, captures_item_keys = true, caret_byte = caret, was_requested_by_command = is_called, was_opened_by_pointer = false })
	end
	-- With no assistant, request_answers would never answer.
	if not self.assisted_text:has_assistants() then
		self.cancel_request = do_nothing
		return show_completions({}, {})
	end
	self.cancel_request = self.assisted_text:request_answers(function(text, told_one)
		--: is(text, language_assistant.OpenText); is(told_one, results.ResultCallback(List(language_assistant.Completion)))
		local complete = text.complete
		return complete and complete(caret, told_one)
	end, show_completions, not is_called)
end

local function has_single_caret(self)
	--: is(self, Help)
	--: returns(Boolean)
	local edited_text = self.edited_text
	return #edited_text.selected == 1 and edited_text.anchor == edited_text.caret
end

function Help:show_completions()
	--: returns()
	self:close_popup()
	if has_single_caret(self) then request_completions(self, true) end
end

-- Must be called after the user has typed something.
function Help:handle_typed_text(typed_text)
	--: is(typed_text, String)
	--: returns()
	if self.popup or not self.options.get_help_settings().should_suggest_while_typing or not self.edited_text.can_change or not has_single_caret(self) then return end
	if typed_text:find("^[%w_$\"']$") or typed_text:find("^[\128-\255]") then request_completions(self, false) end
end

-- Returns the items that match what the user has typed of the word so far.
local function filter_items(self, popup)
	--: is(self, Help); is(popup, HelpPopupContent)
	--: returns(List(PopupItem))
	local items, edited_text = {}, self.edited_text --: is(items, List(PopupItem))
	local typed_text = piece_tree.get_text_range(edited_text.content, popup.start_byte, min(edited_text.caret, popup.start_byte + MAX_WORD_BYTES)):gsub("^[\"']", ""):lower()
	for _, item in ipairs(popup.popup_items) do if item.label:sub(1, #typed_text):lower() == typed_text then items[#items + 1] = item end end
	return items
end

-- Must be called after each change of the text or the selection.
function Help:handle_field_change()
	--: returns()
	local popup, edited_text, was_edited = self.popup, self.edited_text, self.has_unhandled_edit
	self.has_unhandled_edit = false
	if not popup or popup.was_opened_by_pointer and not was_edited then return end
	if not was_edited and popup.caret_byte == edited_text.caret and has_single_caret(self) then return end
	if popup.kind ~= "completion" or not was_edited or not has_single_caret(self) or edited_text.caret <= popup.start_byte and not popup.was_requested_by_command or edited_text.caret < popup.start_byte then return self:close_popup() end
	popup.popup_items, popup.caret_byte = filter_items(self, popup), edited_text.caret
	popup.active_item_index = min(popup.was_requested_by_command and 1 or 0, #popup.popup_items)
	self.changes:record_change("")
	request_completions(self, popup.was_requested_by_command)
end

-- Applies the changes of an item and closes the popup.
function Help:apply_item(item_index)
	--: is(item_index, Number)
	--: returns()
	local popup, edited_text, name = self.popup, self.edited_text, self.options.document_name
	local item = popup and popup.popup_items[item_index]
	if not popup or not item then return end
	local text_changes, is_own_text = {}, true --: is(text_changes, List(language_assistant.FileEdit))
	for i, change in ipairs(item.text_changes) do
		text_changes[i] = change
		is_own_text = is_own_text and change.relative_path == name
	end
	self:close_popup()
	if not edited_text.can_change then return end
	local review_multi_file_changes = self.options.review_multi_file_changes
	if not is_own_text then
		if review_multi_file_changes then review_multi_file_changes(text_changes) end
		return
	end
	table.sort(text_changes, function(a, b) return a.start_byte < b.start_byte end)
	local replacements, caret, length_change, previous_end = {}, edited_text.caret, 0, 0 --: is(replacements, List(text_edit.TextReplacement))
	local old_caret = caret
	for i, text_change in ipairs(text_changes) do
		if text_change.start_byte < previous_end or text_change.end_byte > edited_text:length() then return end
		replacements[i] = { pos = text_change.start_byte, removed = edited_text:get_text_range(text_change.start_byte, text_change.end_byte), inserted = text_change.new_text }
		previous_end = text_change.end_byte
		-- If the text at the caret was replaced, move the caret to the end of the new text.
		if text_change.start_byte <= old_caret and old_caret <= text_change.end_byte then caret = text_change.start_byte + length_change + #text_change.new_text elseif text_change.end_byte < old_caret then caret = caret + #text_change.new_text - (text_change.end_byte - text_change.start_byte) end
		length_change = length_change + #text_change.new_text - (text_change.end_byte - text_change.start_byte)
	end
	local selection = { anchor = caret, caret = caret } --: is(selection, text_edit.Selection)
	if #replacements > 0 then edited_text:replace_ranges(replacements, popup.kind == "completion" and "completion" or "fix", { selection }) end
	self.options.on_help_changed()
end

-- Returns the content of the popup as text for screen readers, or "" if there is no popup.
function Help:get_announcement()
	--: returns(String)
	self.changes:record_read("")
	local popup = self.popup
	if not popup then return "" end
	local active, count, parts = popup.popup_items[popup.active_item_index], #popup.popup_items, {} --: is(parts, List(String))
	if active then return active.label .. ", " .. popup.active_item_index .. " of " .. count .. (active.explanation and ". " .. convert_markdown_to_text(active.explanation) or "") end
	for i, text in ipairs(popup.popup_texts) do parts[i] = format_popup_text(text) end
	if popup.kind == "completion" then parts[#parts + 1] = count == 1 and "1 suggestion" or count .. " suggestions" end
	return table.concat(parts, ". ")
end

-- Keys and the pointer -----------------------------------------------------------------------

-- Returns whether a key is for the popup.
function Help:should_capture_key(event)
	--: is(event, Key)
	--: returns(Boolean)
	local popup = self.popup
	if not popup or event.is_ctrl_pressed or event.is_alt_pressed or event.is_super_pressed or event.is_shift_pressed then return false end
	if event.key_name == "escape" then return true end
	if not popup.captures_item_keys or #popup.popup_items == 0 then return false end
	if event.key_name == "enter" or event.key_name == "tab" then return popup.active_item_index > 0 end
	return event.key_name == "up" or event.key_name == "down" or event.key_name == "page_up" or event.key_name == "page_down"
end

function Help:handle_key(event)
	--: is(event, Key)
	--: returns(Boolean)
	local popup = self.popup
	if not popup or not self:should_capture_key(event) then return false end
	local count, active, key = #popup.popup_items, popup.active_item_index, event.key_name
	if key == "escape" then self:close_popup()
	elseif key == "enter" or key == "tab" then self:apply_item(active)
	else
		if key == "down" then active = active % count + 1 elseif key == "up" then active = active <= 1 and count or active - 1
		elseif key == "page_down" then active = min(count, max(active, 1) + ITEMS_PER_PAGE) else active = max(1, active - ITEMS_PER_PAGE) end
		popup.active_item_index = active
		self.changes:record_change("")
	end
	return true
end

local function run_after_pointer_rest(self, delay_ms, callback)
	--: is(self, Help); is(delay_ms, Number); is(callback, Function({}, {}))
	--: returns()
	local hover_change_count = self.hover_change_count
	self.options.event_loop.schedule(function() if self.hover_change_count == hover_change_count then callback() end end, self.options.event_loop.now_ms() + delay_ms)
end

-- Must be called when the pointer moves over the text. byte_offset: nil if it isn't over the text. replacement_markdown: explains what is
-- displayed there instead of the text, such as folded lines.
function Help:handle_pointer_hover(byte_offset, replacement_markdown)
	--: is(byte_offset, Optional(Number)); is(replacement_markdown, Optional(String))
	--: returns()
	if byte_offset == self.hovered_byte then return end
	self.hovered_byte, self.hover_change_count = byte_offset, self.hover_change_count + 1
	local popup = self.popup
	if popup and not popup.was_opened_by_pointer or popup and byte_offset and byte_offset >= popup.start_byte and byte_offset <= popup.end_byte then return end
	if popup then run_after_pointer_rest(self, POPUP_CLOSE_DELAY_MS, function() if not self.is_popup_hovered then self:close_popup() end end) end
	if not byte_offset or not replacement_markdown and not self.assisted_text:has_assistants() then return end
	run_after_pointer_rest(self, EXPLANATION_DELAY_MS, function()
		local current_popup, help_settings = self.popup, self.options.get_help_settings()
		if current_popup and not current_popup.was_opened_by_pointer or self.is_popup_hovered then return end
		if replacement_markdown then
			self:close_popup()
			local help_popup_content = { kind = "about", start_byte = byte_offset, end_byte = byte_offset, popup_texts = { { problem_kind = nil, text = replacement_markdown } }, popup_items = {}, active_item_index = 0, captures_item_keys = false, caret_byte = self.edited_text.caret, was_requested_by_command = false, was_opened_by_pointer = true } --: is(help_popup_content, HelpPopupContent)
			return set_popup(self, help_popup_content)
		end
		if help_settings.should_explain_on_hover or #self:list_problems_in_range(byte_offset, byte_offset) > 0 then show_information(self, byte_offset, true, help_settings.should_explain_on_hover) end
	end)
end

-- Must be called when the pointer enters or leaves the popup, which stays open while the pointer is over it.
function Help:set_popup_hovered(is_hovered)
	--: is(is_hovered, Boolean)
	--: returns()
	self.is_popup_hovered, self.hover_change_count, self.hovered_byte = is_hovered, self.hover_change_count + 1, nil
	local popup = self.popup
	if not is_hovered and popup and popup.was_opened_by_pointer then run_after_pointer_rest(self, POPUP_CLOSE_DELAY_MS, function() self:close_popup() end) end
end

function Help:close()
	--: returns()
	self.cancel_request()
	self.hover_change_count, self.popup = self.hover_change_count + 1, nil
	self.stop_following_edits()
	self.assisted_text:close()
	for _, on_help_closed in ipairs(self.close_listeners) do on_help_closed() end
end

-- on_help_closed(): called when this help is closed, for whoever keeps something for as long as it's open.
function Help:add_close_listener(on_help_closed)
	--: is(on_help_closed, Function({}, {}))
	--: returns()
	self.close_listeners[#self.close_listeners + 1] = on_help_closed
end

M.Help = Help

return M
