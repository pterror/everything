-- Constructs the rows of controls beside windows (pdog.window_control_rows).
local arranged_control_sources = require("controls.arranged_control_source")
local change_tracked_control_sources = require("controls.change_tracked_control_source")
local change_tracking = require("object_store.change_tracking")
local combined_action_suggesters = require("actions.combined_action_suggester")
local combined_action_use_history_erasers = require("actions.combined_action_use_history_eraser")
local combined_action_use_recorders = require("actions.combined_action_use_recorder")
local contextual_action_uses = require("actions.contextual_action_use_in_memory")
local coroutine_condition_variable = require("coroutine_condition_variable")
local default_action_suggesters = require("actions.default_action_suggester")
local failures = require("failures")
local folder_action_suggesters = require("actions.folder_action_suggester")
local follow_up_action_suggesters = require("actions.follow_up_action_suggester")
local recently_used_action_suggesters = require("actions.recently_used_action_suggester")
local recently_used_actions = require("actions.recently_used_actions_in_memory")
local revocable_access = require("revocable_access")
local settings_control_arrangement_stores = require("pdog.settings_control_arrangement_store")
local stored_control_arrangement_editors = require("controls.stored_control_arrangement_editor")
local suggested_action_control_sources = require("controls.suggested_action_control_source")
local values = require("web.json_validation")
--: local control_arrangement_stores = require("controls.control_arrangement_store")
--: local json = require("web.json")
--: local program_settings = require("pdog.settings")
--: local settings_editors = require("pdog.settings_editor")
--: local window_control_rows = require("pdog.window_control_rows")

-- Those in the main row aren't suggested, so more are remembered than are suggested.
local MAX_REMEMBERED_ACTION_COUNT = 20
local MAX_REMEMBERED_FOLDER_COUNT = 200
-- Few enough to take in at a glance, and enough for each suggester to have a turn.
local MAX_SHOWN_SUGGESTED_ACTION_COUNT = 6

-- default_suggested_action_ids_by_view_id: our own selection (pdog.default_configuration). find_action_label(id): the action's label.
-- show_changed_layer(layer_description): tells the person that their change went to a preset.
return function(settings, settings_editor, default_main_row_control_ids_by_view_id, default_suggested_action_ids_by_view_id, find_action_label, show_changed_layer)
	--: is(settings, program_settings.Settings); is(settings_editor, settings_editors.SettingsEditor); is(default_main_row_control_ids_by_view_id, Map(String, List(String)))
	--: is(default_suggested_action_ids_by_view_id, Map(String, List(String))); is(find_action_label, Function({ String }, { String })); is(show_changed_layer, Function({ String }, {}))
	--: returns(window_control_rows.CreateWindowControlRows)
	return function(saved_action_use)
		local view_id = saved_action_use.view_id_of_shown_type
		local default_arranged_control_ids = default_main_row_control_ids_by_view_id[view_id]
		if not default_arranged_control_ids then return nil end
		local create_condition_variable = coroutine_condition_variable.create_condition_variable
		local setting_change = create_condition_variable()
		local function create_access()
			--: returns(revocable_access.RevocableAccess)
			return revocable_access.create_revocable_access(failures.access_revoked)
		end
		local function wrap_with_new_revocable_access(create_implementation)
			--: is(create_implementation, Function({ D }, { T }))
			--: returns(Function({ D }, { T }))
			return revocable_access.wrap_constructor_with_revocable_proxy(create_access(), create_implementation)
		end
		settings.follow(function()
			setting_change.resume_waiting_tasks()
			return {}
		end)
		-- read_settings_subject(): what the window shows now.
		local function create_control_arrangement(read_settings_subject)
			--: is(read_settings_subject, Function({}, { settings_editors.SettingsSubject }))
			--: returns(control_arrangement_stores.ControlArrangementDependency)
			local control_arrangement_store = settings_control_arrangement_stores.create_settings_control_arrangement_store({ create_condition_variable = function() return setting_change end, control_arrangement_setting = {
				read_arranged_control_ids_setting = function() return settings_editor.read_settings_of_thing(read_settings_subject()).window_main_row_controls.value[view_id] end,
				change_arranged_control_ids_setting = function(new_arranged_control_ids)
					local settings_subject, names, new_items = read_settings_subject(), { "window_main_row_controls", view_id }, {} --: is(names, List(String)); is(new_items, List(json.Json))
					for i, control_id in ipairs(new_arranged_control_ids or {}) do new_items[i] = control_id end
					local layer_table, rejection_message = settings_editor.choose_layer_table_to_change({ names }, { settings_subject = settings_subject, settings_group = "thing", usual_thing_kind = nil, is_kept_to_thing = false, is_dark_appearance = false })
					if not layer_table then return rejection_message end
					local step, error_message = settings_editor.change_layer_table(layer_table, { { names = names, value = new_arranged_control_ids and { discriminator = "list", items = new_items } or nil } }, settings_subject, nil)
					if not step then return error_message end
					if step.changed_layer_description then show_changed_layer(step.changed_layer_description) end
					return nil
				end,
			} })
			return { control_arrangement_store = control_arrangement_store, default_arranged_control_ids = default_arranged_control_ids }
		end

		-- What the suggestions are learned from ---------------------------------------------------------------

		local recently_used_actions_reader, recently_used_action_recorder, recently_used_action_eraser = recently_used_actions.create_in_memory_recently_used_actions({ saved_recently_used_action_ids = saved_action_use.saved_recently_used_action_ids,
			max_remembered_action_count = MAX_REMEMBERED_ACTION_COUNT, save_recently_used_action_ids = saved_action_use.save_recently_used_action_ids, create_condition_variable = create_condition_variable })
		-- One saved value for each suggester that counts, so that one more or less leaves the others' as they are.
		local saved_action_use_histories_by_history_name = {} --: is(saved_action_use_histories_by_history_name, Map(String, json.Json))
		pcall(function()
			for history_name, saved_history in pairs(values.expect_fields(saved_action_use.saved_contextual_action_use)) do saved_action_use_histories_by_history_name[history_name] = saved_history end
		end)
		local function create_revocable_proxy(implementation)
			--: is(implementation, T)
			--: returns(T)
			return revocable_access.create_revocable_proxy(create_access(), implementation)
		end
		local function create_contextual_action_use(history_name, max_remembered_context_count)
			--: is(history_name, String); is(max_remembered_context_count, Number)
			return contextual_action_uses.create_in_memory_contextual_action_use({ saved_action_use_history = saved_action_use_histories_by_history_name[history_name], max_remembered_context_count = max_remembered_context_count,
				save_action_use_history = function(action_use_history)
					saved_action_use_histories_by_history_name[history_name] = action_use_history
					local saved_history_fields = {} --: is(saved_history_fields, Map(String, json.Json))
					for name, saved_history in pairs(saved_action_use_histories_by_history_name) do saved_history_fields[name] = saved_history end
					saved_action_use.save_contextual_action_use({ discriminator = "object", fields = saved_history_fields })
				end })
		end
		-- The contexts are actions, of which there are only so many.
		local follow_up_reader, follow_up_history_recorder, follow_up_history_eraser = create_contextual_action_use("follow_up", math.huge)
		local folder_reader, folder_history_recorder, folder_history_eraser = create_contextual_action_use("folder", MAX_REMEMBERED_FOLDER_COUNT)
		local follow_up_recorder, read_previously_used_action_id, previously_used_action_eraser = follow_up_action_suggesters.create_follow_up_action_use_recorder({ contextual_action_use_recorder = follow_up_history_recorder })
		recently_used_actions_reader, recently_used_action_recorder, recently_used_action_eraser = create_revocable_proxy(recently_used_actions_reader), create_revocable_proxy(recently_used_action_recorder), create_revocable_proxy(recently_used_action_eraser)
		follow_up_reader, follow_up_history_recorder, follow_up_history_eraser = create_revocable_proxy(follow_up_reader), create_revocable_proxy(follow_up_history_recorder), create_revocable_proxy(follow_up_history_eraser)
		folder_reader, folder_history_recorder, folder_history_eraser = create_revocable_proxy(folder_reader), create_revocable_proxy(folder_history_recorder), create_revocable_proxy(folder_history_eraser)
		follow_up_recorder, previously_used_action_eraser = create_revocable_proxy(follow_up_recorder), create_revocable_proxy(previously_used_action_eraser)
		local all_action_use_history_erasers = { recently_used_action_eraser, follow_up_history_eraser, folder_history_eraser, previously_used_action_eraser }

		local action_use_history_changes, action_use_history_change = change_tracking.create_change_log(), create_condition_variable()
		local function report_action_use_history_change()
			--: returns()
			action_use_history_changes:record_change("action use history")
			action_use_history_change.resume_waiting_tasks()
		end

		-- The suggesters --------------------------------------------------------------------------------------

		local follow_up_suggester = wrap_with_new_revocable_access(follow_up_action_suggesters.create_follow_up_action_suggester)({ contextual_action_use_reader = follow_up_reader, read_previously_used_action_id = read_previously_used_action_id,
			describe_follow_up_suggestion_reason = function(previous_action_id) return "You often use this after “" .. find_action_label(previous_action_id) .. "”" end })
		local recently_used_suggester = wrap_with_new_revocable_access(recently_used_action_suggesters.create_recently_used_action_suggester)({ recently_used_actions_reader = recently_used_actions_reader, recently_used_suggestion_reason = "You used this recently" })
		local default_suggester = wrap_with_new_revocable_access(default_action_suggesters.create_default_action_suggester)({ default_suggested_action_ids = default_suggested_action_ids_by_view_id[view_id] or {}, default_suggestion_reason = "Suggested for this type of file",
			has_action_been_used = function(action_id)
				local recent_actions = recently_used_actions_reader.read_recently_used_actions()
				for _, used_action_id in ipairs(recent_actions and recent_actions.recently_used_action_ids or {}) do
					if used_action_id == action_id then return true end
				end
				return false
			end })

		local function create_change_tracked_control_source(followed_control_source)
			return wrap_with_new_revocable_access(change_tracked_control_sources.create_change_tracked_control_source)({ followed_control_source = followed_control_source })
		end
		return { action_use_history_eraser = wrap_with_new_revocable_access(combined_action_use_history_erasers.create_combined_action_use_history_eraser)({ action_use_history_erasers = all_action_use_history_erasers,
			report_action_use_history_erased = report_action_use_history_change }), report_tab_settings_change = setting_change.resume_waiting_tasks, create_rows_of_window = function(read_settings_subject)
			local control_arrangement = create_control_arrangement(read_settings_subject)
			local function create_arranged_control_source()
				return wrap_with_new_revocable_access(arranged_control_sources.create_arranged_control_source)(control_arrangement)
			end
			local main_row_action_id_source = create_arranged_control_source()
			return {
			main_row_control_source = create_change_tracked_control_source(create_arranged_control_source()),
			main_row_arrangement_editor = wrap_with_new_revocable_access(stored_control_arrangement_editors.create_stored_control_arrangement_editor)(control_arrangement),
			create_suggested_action_row = function(window_for_suggestions)
				local folder_suggester = wrap_with_new_revocable_access(folder_action_suggesters.create_folder_action_suggester)({ contextual_action_use_reader = folder_reader,
					read_open_folder_address = window_for_suggestions.read_open_folder_address, folder_suggestion_reason = "You often use this in this folder" })
				local window_action_suggester = wrap_with_new_revocable_access(combined_action_suggesters.create_combined_action_suggester)({
					-- In the order in which they take turns, and in which their reasons count.
					action_suggesters = { follow_up_suggester, folder_suggester, recently_used_suggester, default_suggester },
					is_action_suggestible = function(action_id)
						local main_row = main_row_action_id_source.read_control_source_snapshot()
						for _, main_row_action_id in ipairs(main_row and main_row.supplied_control_ids or {}) do
							if main_row_action_id == action_id then return false end
						end
						return window_for_suggestions.can_window_offer_action(action_id)
					end,
				})
				return {
					suggested_action_control_source = wrap_with_new_revocable_access(suggested_action_control_sources.create_suggested_action_control_source)({ action_suggester = window_action_suggester,
						action_use_history_change = action_use_history_change, record_action_suggestion_read = function() action_use_history_changes:record_read("action use history") end }),
					window_action_suggester = window_action_suggester,
					-- The row shows the first this many that fit, so the suggesters give all that they have.
					max_shown_suggested_action_count = MAX_SHOWN_SUGGESTED_ACTION_COUNT,
				}
			end,
			create_window_action_use_recorder = function(read_open_folder_address)
				local folder_recorder = wrap_with_new_revocable_access(folder_action_suggesters.create_folder_action_use_recorder)({ contextual_action_use_recorder = folder_history_recorder, read_open_folder_address = read_open_folder_address })
				return wrap_with_new_revocable_access(combined_action_use_recorders.create_combined_action_use_recorder)({ action_use_recorders = { follow_up_recorder, folder_recorder, recently_used_action_recorder },
					report_action_use_recorded = report_action_use_history_change })
			end,
			}
		end }
	end
end
