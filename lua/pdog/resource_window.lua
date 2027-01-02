-- One thing in a window of its own, and what can be done with it: the same on the desktop and in a web page. How the window, its controls and its menu are shown is up to an pdog.presentation.
-- All of them run the same actions, which don't know how they were called.
--
--   window.open(program, thing, saved, told, as, spot, inside, into, wanted): asks the Ways, the first that can show it does; told(own) once there is a window, or told(nil, why)
--     saved: what out() gave some time, or nil
--     as: tries only the Way with this id, which has `asked` (pdog.viewer); nil: tries all Ways without `asked`
--     wanted: a Wanted
--   Own: come_forward(): its window comes before the others. thing: as it is by now. moved(at, name): it's somewhere else. renamed(from, to): something in it is called otherwise. looked(): somebody has changed something about it. out() -> what is to be there again after a new start, as JSON; view(): the part of it that the Way has
--     close(). say(text): beside it. actions() -> what can be done there now, for the palette. did(change, why): something was done from there, as of pdog.undoable_actions
--   Program: what all windows share. people, bindings, slots, layout: as pdog.default_configuration has them, with what the person has changed
--     path_of(at): where it is, as people write it, or nil. says_of(at): what somebody has to know about where it is, such as that it's in the trash, or nil
--     trash: the trash as a place: its address; is_in(thing): it's in the trash; holds(thing): it's an item of it, which put_back(things, own) moves to where it was; empty(own) deletes all of it after asking. nil: there is none here
--     can_cut(thing): also cuts what can't be moved itself. is_missing(thing): it's a link to something that isn't there. empty_text_of(at): what an empty folder there shows, or nil: as any other
--     download(things, own): gives files to the device that the window is shown on, if they are elsewhere. file_with(name, content) -> the address of a file with that for another program, or nil; nil: other programs can't open files of this one. add(name, content, folder_at, own, said): a new file. said: a message for the user about it, or nil
--     kept_at_once(own), edited(own, field, from, to, text): what is written down before anything else happens
--     gone(own, is_lost, out, is_unsaved, is_wanted), left(own): the window isn't there any more, which had `out`; and then, once, that all that was done in it is where it belongs, but for `unsaved`
--     asked: a folder is to be pressed, in any window. offer(things, verb): as pdog.item_transfer. take(given, folder, own): something is put into that folder, or nowhere in particular, in that window
local choosers = require("ui.chooser")
local color_choosers = require("ui.color_chooser")
local rows = require("ui.buttons")
--: local window_control_rows = require("pdog.window_control_rows")
local helds = require("pdog.drop_preview")
local offered = require("pdog.available_actions")
local confirms = require("pdog.confirmation_dialog")
local arounds = require("pdog.window_layout")
local bindings = require("ui.input_bindings")
local changes = require("object_store.change_tracking")
local described = require("web.type_descriptions")
local switches = require("pdog.toggles")
local doing = require("pdog.undoable_actions")
local edits = require("text.edit")
local arranging = require("pdog.list_sorting")
local elements = require("ui.elements")
local fields = require("ui.text_field")
local filling = require("ui.object_fit")
local declared = require("data.declared")
local declared_settings = require("pdog.settings_schema")
local following = require("pdog.folder_watcher")
local droppings = require("pdog.drop_actions")
local handed = require("pdog.item_transfer")
local histories = require("pdog.history")
local invoking = require("actions.action")
local json = require("web.json")
local keeping = require("ui.persistent_state")
local listed = require("pdog.folder_snapshot")
local listing = require("search.item_list")
local kept_json = require("ui.persistent_state_json")
local pdog_look = require("pdog.appearance")
local look_changes = require("pdog.appearance_changes")
local settings_editors = require("pdog.settings_editor")
--: local settings_subjects = require("pdog.settings_subjects_of_windows")
local markings = require("ui.marking_menu")
local planes = require("ui.zoomable_plane")
local palettes = require("ui.palette")
local choosing = require("pdog.value_picker")
local finders = require("pdog.command_palette")
local pendings = require("actions.cancelable_operations")
local presentations = require("pdog.presentation")
local reaching = require("pdog.resource_client")
local recently_closed = require("pdog.recently_closed")
local results = require("results")
local selections = require("window.data_exchange")
local shipped = require("pdog.default_configuration")
local seens = require("pdog.theme")
local neighbors = require("pdog.neighbor_navigation")
local slots = require("actions.menu_slot_assignment")
local text_files = require("pdog.text_files")
local texts = require("unicode.text_operations")
local thing = require("pdog.resource")
local placed = require("actions.new_item_location")
--: local prompts = require("pdog.status_line_text_prompt")
--: local saving = require("pdog.new_item_saving")
local kinds = require("files.file_categories")
local packings = require("files.archive_writer")
local pressing = require("ui.control")
local timers = require("ui.timer")
local toolbars = require("ui.toolbar")
local usages = require("actions.usage_tracker")
local values = require("web.json_validation")
local visits = require("pdog.navigation_history")
local unsaved_file_contents = require("pdog.unsaved_file_contents")
local way = require("pdog.viewer")
local window_history = require("pdog.window_history")
local json_codec_types = require("web.json_codec_types")

local M = {}

-- What stands beside each window while the program can only keep things in memory (docs/program.md).
M.LOSES = "Your changes will be lost when you restart."

--: local Json = json.Json
--: local Thing = thing.Resource
--: local Change = way.Change
--: Asked = { from = ResourceWindow, got = Function({ Optional(Json) }, {}) }
-- What another program asks about the thing, or shows it for (pdog.external_questions). says: who does, as a line. question: in that program's words
-- can_answer: the person can accept or give up now; otherwise nobody waits. accept(own), give_up(own): their answer, from this window, which closes with it
-- is_new: the thing was made for the ask, so that accepting sends it
local Asking = {} --: is_interface(Asking)
Asking.says = {} --: is_interface_field(Asking.says, String)
Asking.question = {} --: is_interface_field(Asking.question, Optional(String))
Asking.is_new = {} --: is_interface_field(Asking.is_new, Boolean)
Asking.can_answer = {} --: is_interface_field(Asking.can_answer, Boolean)
function Asking.accept(answering_window)
	--: is(answering_window, ResourceWindow)
	--: returns()
end
function Asking.give_up(answering_window)
	--: is(answering_window, ResourceWindow)
	--: returns()
end
-- way(): the id of the Way that shows it.
-- is_shared(): its changes are also in the other windows of the same file (way.View)
-- text(), is_unsaved(), save(): as pdog.file_texts has them for what is open
-- reshape(within, cannot), size(): as of ui.window's Opened. is_over(): it had to be placed over another window of ours.
-- through: the path of the link that it was opened by, if this isn't the thing's own path.
-- begin_typing(): turns on Edit, if there is something to edit
-- take_over_finished_step(change, is_redone, has_same_undo_history): Undo or Redo of this change was begun in a window that this one replaced meanwhile (pdog.window_replacements)
-- write_out(told): writes what isn't saved into the thing itself, without asking where. told(why) if it can't; told(nil, true) once it's all there;
--   told(nil, false) if the view saves by itself now, and is_unsaved() says when it has
-- ask_changed(): what Program.asking says of its thing is different
-- against: the address of the file that its text is compared with
-- visits: where somebody was before in this window; nil: no folder was left there.
-- again_here(): a presentation that shows the next thing in this window instead; nil: not here
-- tab_here(): a presentation that shows the next thing as another tab of this window; nil: not here. show_tab(): its window shows it. is_shown_tab(): whether it does
-- select(name): what has this name in it is selected
-- is_place(): it's shown as a place now (way.View): a folder, or a file as what is in it
-- steps: the place that the thing was opened from, for going to its neighbors there (pdog.neighbor_navigation); nil: it offers none. hand(steps): it's another one from now on
-- show_as(id): shows it in the view that this action of the slot group "view" leads to, if it has that one
--: PlaceAction = { id = String, run = Function({}, {}) }
--: is_data_type(PlaceAction)
--: ResourceWindow = {
--:   visits = Optional(visits.Visits),
--:   steps = Optional(neighbors.Stepping),
--:   hand = Function({ Optional(neighbors.Stepping) }, {}),
--:   again_here = Function({}, { Optional(presentations.Presentation) }),
--:   tab_here = Function({}, { Optional(presentations.Presentation) }),
--:   show_tab = Function({}, {}),
--:   drag_tab = Function({ selections.DataSource }, {}),
--:   is_shown_tab = Function({}, { Boolean }),
--:   select = Function({ String }, {}),
--:   is_navigation_container = Function({}, { Boolean }),
--:   show_as = Function({ String }, {}),
--:   against = Optional(String),
--:   write_out = Function({ Function({ Optional(String), Boolean }, {}) }, {}),
--:   begin_typing = Function({}, {}),
--:   ask_changed = Function({}, {}),
--:   is_shared = Function({}, { Boolean }),
--:   placing = Function({}, {}),
--:   through = Optional(String),
--:   find_in_files = Function({ Optional(String) }, {}),
--:   reshape = Function({ planes.WindowRectCallback, Function({}, {}) }, {}),
--:   size = Function({}, { Number, Number }),
--:   is_over = Function({}, {}),
--:   text = Function({}, { Optional(fields.Field) }),
--:   go_to_text = Function({}, { Optional(fields.Field) }),
--:   is_unsaved = Function({}, { Boolean }),
--:   tell_content_shown_in_window = Function({}, { Optional(way.Given) }),
--:   replacing_view_would_lose_unsaved_or_running_work = Function({}, { Boolean }),
--:   save = Function({}, {}),
--:   way = Function({}, { Optional(String) }),
--:   id = Number,
--:   requested_viewer_id = Optional(String),
--:   resource = Thing,
--:   update_address = Function({ String, String }, {}),
--:   renamed = Function({ String, String }, {}),
--:   check_for_changes = Function({}, {}),
--:   go_to = Function({}, {}),
--:   bring_to_front = Function({}, {}),
--:   serialize_state = Function({}, { Json }),
--:   view = Function({}, { Optional(Json) }),
--:   close = Function({}, {}),
--:   show_message = Function({ String }, {}),
--:   show_changed_layer = Function({ String }, {}),
--:   say_until = Function({ String }, { Function({}, {}) }),
--:   on_action_finished = doing.Done,
--:   take_over_finished_step = Function({ way.Change, Boolean, Boolean }, {}),
--:   actions = Function({}, { List(palettes.PaletteItem) }),
--:   folder = Function({}, { Optional(Thing) }),
--: }
-- See pdog.window_replacements.
--: ActionInCurrentWindow = Function({ ResourceWindow, Boolean }, {})
local WindowReplacements = {} --: is_interface(WindowReplacements)
function WindowReplacements.begin_replacement(replaced_window)
	--: is(replaced_window, ResourceWindow)
	--: returns()
end
function WindowReplacements.finish_replacement(replaced_window, new_window, has_same_undo_history)
	--: is(replaced_window, ResourceWindow); is(new_window, Optional(ResourceWindow)); is(has_same_undo_history, Boolean)
	--: returns()
end
function WindowReplacements.run_in_current_window(replaced_window, act_in_current_window)
	--: is(replaced_window, ResourceWindow); is(act_in_current_window, ActionInCurrentWindow)
	--: returns()
end
-- Whether the system offers this program to open files with. set(is_on) -> whether that worked, and why not
local OpenWith = {} --: is_interface(OpenWith)
function OpenWith.is_on()
	--: returns(Boolean)
end
function OpenWith.set(is_enabled)
	--: is(is_enabled, Boolean)
	--: returns(Boolean, Optional(String))
end
-- link_to: the address of a thing, where things are links.
-- has(at): it was cut and hasn't been pasted yet. begin(things) -> what is to be called once they aren't on the clipboard any more. stop() -> what was cut, or nil if nothing was
-- begin(things): also a list that stands for many. stop() -> that list
local Cutting = {} --: is_interface(Cutting)
function Cutting.has(resource_address)
	--: is(resource_address, String)
	--: returns(Boolean)
end
function Cutting.begin(cut_resources)
	--: is(cut_resources, List(Thing))
	--: returns(Function({}, {}))
end
function Cutting.stop()
	--: returns(Optional(List(Thing)))
end
-- share: shows how others can see what is at that path; nil: that can't be done here.
-- indexing_of(path, say): of the folder there; nil: not supported here
-- find_around(path, text, own): opens the search in files for the folder around this file, for this text if it isn't nil; nil: not supported here
-- Where a file is from on the web. is_link: the file holds nothing but the address (.url). is_converted: a browser converted the picture that is at the address
--: Origin = { address = String, is_link = Boolean, is_converted = Boolean }
-- held: shared by all windows. restart() -> what starts the program again in its newer version, or nil if there is none
-- What a window needs of pdog.appearance's Looks. The page has its own (browser_client.browser_appearance).
local Look = {} --: is_interface(Look)
function Look.get_theme(viewer_id, resource_type_name, sensitivity_level)
	--: is(viewer_id, Optional(String)); is(resource_type_name, Optional(String)); is(sensitivity_level, Optional(Number))
	--: returns(seens.Theme)
end
Look.seen_in = {} --: is_interface_field(Look.seen_in, Optional(Function({ Optional(String), Optional(String), Optional(Number), List(String), Boolean, Optional(Map(String, Json)) }, { seens.Theme })))
function Look.is_dark()
	--: returns(Boolean)
end
Look.appearance_editor = {} --: is_interface_field(Look.appearance_editor, look_changes.AppearanceEditor)
Look.settings_editor = {} --: is_interface_field(Look.settings_editor, settings_editors.SettingsEditor)
--: extends(Look, settings_editors.SettingsEditorDependency); extends(pdog_look.Looks, Look)
--: extends(Program, Place); extends(Program, WindowReplacementsDependency)
--: WindowReplacementsDependency = { window_replacements = WindowReplacements }
--: is_data_type(WindowReplacementsDependency)
-- Where a thing is shown, and who is told what becomes of that. is_read_only: nothing can be edited there: the program itself has one for windows of their own.
--: Place = {
--:   is_read_only = Optional(Boolean),
--:   windows = presentations.Presentation,
--:   on_window_closed = Function({ ResourceWindow, Boolean, Json, Boolean, Boolean }, { Boolean }),
--:   on_window_finished_writing = Function({ ResourceWindow }, {}),
--:   on_workspace_restored = Function({ ResourceWindow, String }, {}),
--:   on_window_focused = Function({ ResourceWindow }, {}),
--: }
--: is_data_type(Place)
-- open_inside(thing, presentation, told): shows it in there, in a part of another window (pdog.embedded_viewer); told as by open. nil: not supported here
-- views_of(thing, hear): opens it without a window. hear(ids, why, defaults): its views, as Wanted.views has them; none, and why, if it can't be opened. nil: not supported here. view_setting: as way.Around has it
-- asking(at): what another program asks about the thing there; nil: nothing, or nobody can ask here
-- closing(own, is_lost, go_on): its window is gone, and go_on() is to be called once its view isn't needed for an answer any more
-- to(at, name, own) -> what shows the thing at this address in that window instead, or nil if the window doesn't go to other places or shows it already.
-- into(thing, own, is_any, steps, view, as_tab): shows it in that window instead -> whether that is taken care of; false: the caller opens it. A folder goes there. Anything else does if it turns out to be shown as a place (Own.is_place),
--   which is only known once it has a view; otherwise it gets a window of its own as by Program.open, or a tab of that window with as_tab. is_any: whatever it is, it goes there. steps: of the place that it's opened from; a place gets none. view: as Wanted has it. back(own), forward(own), up(own) -> what goes there, or nil if there is nothing
--   beside(own, by) -> what shows the next thing (1) of the window's stepping there instead, or the one before (-1); nil: it has none. show(own, to): shows that neighbor there. known(own): what its stepping knows the shown thing as
-- The tabs of a window (pdog.tabs). list(own) -> those of its window, for a strip; nil: it has no other. show(own): its window shows it. closes(own): it's about to be closed
--   carries(own, offered) -> what is offered when the thing of that window is dragged, with the window itself as a tab among it. let_go(own, offered): what was dragged from that window was let go where
--   nothing is: each opens in a window of its own, where the pointer is if the desktop tells that. takes(given), joins(given), take(given, own, index): of what is dragged onto its strip or controls
--   actions(own) -> what can be done with the tabs there. open(thing, own, steps, view): opens it as a new tab of that window, with the stepping of the place that it's opened from, in that view (Wanted) if one is given. opens_in(thing, as_place) -> where it opens from another window: "same_tab", "new_tab" or "new_window". as_place: if it turns out to be gone through like a folder
--: TabAction = { id = String, run = Function({}, {}) }
--: is_data_type(TabAction)
local Tabbing = {} --: is_interface(Tabbing)
function Tabbing.list(resource_window)
	--: is(resource_window, ResourceWindow)
	--: returns(Optional(List(presentations.Tab)))
end
function Tabbing.show(resource_window)
	--: is(resource_window, ResourceWindow)
	--: returns()
end
function Tabbing.closes(resource_window)
	--: is(resource_window, ResourceWindow)
	--: returns()
end
function Tabbing.actions(resource_window)
	--: is(resource_window, ResourceWindow)
	--: returns(List(TabAction))
end
function Tabbing.open(resource_to_open, source_window, neighbor_navigation, view_id)
	--: is(resource_to_open, Thing); is(source_window, ResourceWindow); is(neighbor_navigation, Optional(neighbors.Stepping)); is(view_id, Optional(String))
	--: returns()
end
function Tabbing.opens_in(resource_to_open, is_folder_like)
	--: is(resource_to_open, Thing); is(is_folder_like, Optional(Boolean))
	--: returns(String)
end
function Tabbing.takes(data_offer)
	--: is(data_offer, selections.DataOffer)
	--: returns(Optional(String))
end
function Tabbing.joins(data_offer)
	--: is(data_offer, selections.DataOffer)
	--: returns(Boolean)
end
function Tabbing.carries(resource_window, data_source)
	--: is(resource_window, ResourceWindow); is(data_source, selections.DataSource)
	--: returns(selections.DataSource)
end
function Tabbing.let_go(resource_window, data_source)
	--: is(resource_window, ResourceWindow); is(data_source, selections.DataSource)
	--: returns()
end
function Tabbing.take(data_offer, resource_window, tab_index)
	--: is(data_offer, selections.DataOffer); is(resource_window, ResourceWindow); is(tab_index, Optional(Number))
	--: returns()
end
-- What the program does with the trash (pdog.trash_actions's, for a window).
local Trashing = {} --: is_interface(Trashing)
Trashing.at = {} --: is_interface_field(Trashing.at, String)
Trashing.title = {} --: is_interface_field(Trashing.title, String)
function Trashing.is_in(trashed_resource)
	--: is(trashed_resource, Thing)
	--: returns(Boolean)
end
function Trashing.holds(resource_to_check)
	--: is(resource_to_check, Thing)
	--: returns(Boolean)
end
function Trashing.put_back(trashed_resources, requesting_window)
	--: is(trashed_resources, List(Thing)); is(requesting_window, ResourceWindow)
	--: returns()
end
function Trashing.empty(requesting_window)
	--: is(requesting_window, ResourceWindow)
	--: returns()
end
-- A folder above something (pdog.navigation). selected_entry_name: what the next folder on the way back down, or the thing itself, is called in it; "": nothing has a name there.
--: ParentFolder = { parent_folder_address = String, parent_folder_name = String, selected_entry_name = String }
--: is_data_type(ParentFolder)
local Travel = {} --: is_interface(Travel)
Travel.again = {} --: is_interface_field(Travel.again, Optional(Function({ ResourceWindow }, {})))
function Travel.prepare_navigation_to_address(target_address, target_name, resource_window)
	--: is(target_address, String); is(target_name, String); is(resource_window, ResourceWindow)
	--: returns(Optional(Function({}, {})))
end
function Travel.get_current_entry(resource_window)
	--: is(resource_window, ResourceWindow)
	--: returns(neighbors.Known)
end
function Travel.prepare_navigation_to_neighbor(resource_window, step_offset)
	--: is(resource_window, ResourceWindow); is(step_offset, Number)
	--: returns(Optional(Function({}, {})))
end
function Travel.show_neighbor(resource_window, neighbor_entry)
	--: is(resource_window, ResourceWindow); is(neighbor_entry, neighbors.Known)
	--: returns()
end
function Travel.navigate_into(target_resource, resource_window, is_any_resource, neighbor_navigation, view_id, opens_new_tab)
	--: is(target_resource, Thing); is(resource_window, ResourceWindow); is(is_any_resource, Optional(Boolean)); is(neighbor_navigation, Optional(neighbors.Stepping)); is(view_id, Optional(String)); is(opens_new_tab, Optional(Boolean))
	--: returns(Boolean)
end
function Travel.prepare_navigation_back(resource_window)
	--: is(resource_window, ResourceWindow)
	--: returns(Optional(Function({}, {})))
end
function Travel.forward(resource_window)
	--: is(resource_window, ResourceWindow)
	--: returns(Optional(Function({}, {})))
end
function Travel.list_parent_folders(resource_address)
	--: is(resource_address, String)
	--: returns(List(ParentFolder))
end
function Travel.show_in_parent_folder(resource_window, resource_address, folder_levels_up, open_destination)
	--: is(resource_window, ResourceWindow); is(resource_address, String); is(folder_levels_up, Number); is(open_destination, Optional(String))
	--: returns()
end
-- What is asked of a thing instead of the view that it opens with. Both go by the actions with the slot group "view" (pdog.default_configuration) that the opened view offers.
--   view: the id of the one whose view is shown from the start, and no other before it
--   views(ids, defaults): no window is opened; it hears the views that the thing has: the one that it opens with, then the others in the order in which they're offered; and by id, the way.Default of those that a setting can make the usual one. Not called if no Way shows it
--   apart: given with `into`: only what is shown as a place (way.View) is shown there. Anything else is shown in apart.into, or in the program's own presentation, with the state apart.saved instead of `saved`.
--     opened(own): for who opens it (pdog.program): that was so
--: Apart = {
--:   saved_state = Optional(Json),
--:   target_presentation = Optional(presentations.Presentation),
--:   opened = Optional(Function({ ResourceWindow }, {})),
--: }
--: is_data_type(Apart)
--: ViewRequest = {
--:   view = Optional(String),
--:   views = Optional(Function({ List(String), Map(String, way.Default) }, {})),
--:   on_view_opened_without_window = Optional(Function({ way.View }, {})),
--:   fallback_target = Optional(Apart),
--: }
--: is_data_type(ViewRequest)
--: Program = {
--:   create_window_control_rows = Optional(Function({ String, Function({}, { settings_editors.SettingsSubject }) }, { Optional(window_control_rows.WindowControlRows) })),
--:   on_tab_settings_changed = Function({}, {}),
--:   settings_subjects_of_windows = settings_subjects.SettingsSubjectsOfWindows,
--:   travel = Optional(Travel),
--:   steps_in = Optional(Function({ String, Map(String, String), Map(String, String) }, { neighbors.Stepping })),
--:   tabs = Optional(Tabbing),
--:   is_read_only = Optional(Boolean),
--:   find_external_question = Optional(Function({ String }, { Optional(Asking) })),
--:   window_replacements = WindowReplacements,
--:   loses = Optional(Function({}, { Boolean })),
--:   on_window_closing = Optional(Function({ ResourceWindow, Boolean, Function({}, {}) }, {})),
--:   open_inside = Optional(Function({ Thing, presentations.Presentation, Function({ Optional(ResourceWindow), String }, {}) }, {})),
--:   open_licenses = Optional(Function({ ResourceWindow }, {})),
--:   compare = Optional(Function({ Thing, Thing, Optional(ResourceWindow) }, {})),
--:   open_again = Optional(Function({ Thing, Optional(ResourceWindow), Optional(neighbors.Stepping), Optional(String) }, {})),
--:   views_of = Optional(Function({ Thing, Function({ List(String), String, Map(String, way.Default) }, {}) }, {})),
--:   find_default_view_setting = Optional(Function({ String }, { Optional(way.ViewSetting) })),
--:   new_item_saving = saving.NewItemSaving, save_prompt_host = prompts.StatusLinePromptHost, create_save_prompt_view = Function({ prompts.StatusLinePromptViewDependencies }, { prompts.StatusLinePromptView }),
--:   continue_window_with_saved_file = Optional(Function({ ResourceWindow, String, Function({ Boolean }, {}), Function({}, {}) }, {})),
--:   finish_adding_saved_file = Optional(Function({ Optional(ResourceWindow), Optional(Change), String }, {})),
--:   is_draft = Function({ String }, { Boolean }),
--:   create_files_with_shown_content = Function({ List(Thing), Boolean, Function({ Map(Number, String) }, {}) }, {}),
--:   large_selections = Optional(way.Manys),
--:   sample = Optional(Function({ List(String), listed.Listed, String }, { List(Thing) })),
--:   unpack = Optional(Function({ List(Thing), Optional(ResourceWindow), doing.Done }, {})),
--:   open_represented_folder = Optional(Function({ Thing, Optional(Function({ String, Function({ String }, {}) }, {})), Function({ String }, {}), Function({ Thing }, {}) }, { Boolean })),
--:   mount_image = Optional(Function({ String, Function({ String }, {}), Function({ Thing }, {}) }, {})),
--:   pack = Optional(Function({ List(Thing), String, String, String, Optional(ResourceWindow), doing.Done }, {})),
--:   pack_formats = Optional(Function({}, { List(packings.ArchiveFormat) })),
--:   list = Optional(Function({ String, Optional(listed.Listed), Function({ Optional(listed.Listed), String }, {}), Optional(Boolean) }, {})),
--:   measure = Optional(Function({ String }, { Optional(listing.Listing) })),
--:   follow_link = Optional(Function({ String, String, Function({ String }, {}) }, {})),
--:   move = Optional(Function({ List(Thing), String, Optional(ResourceWindow), doing.Done }, {})),
--:   delete = Optional(Function({ List(Thing), ResourceWindow }, {})),
--:   trash = Optional(Trashing),
--:   drop_preview = Optional(helds.Held),
--:   restart = Optional(Function({}, { Optional(Function({}, {})) })),
--:   reopen_closed = Optional(Function({}, { Optional(recently_closed.ReopenClosedAction) })),
--:   history = Optional(histories.Record),
--:   open_history = Optional(Function({ String }, {})),
--:   origin_of = Optional(Function({ String }, { Optional(Origin) })),
--:   open_link = Optional(Function({ String, Function({ String }, {}) }, {})),
--:   download_from = Optional(Function({ String, String, ResourceWindow, Boolean }, {})),
--:   kept_view = Optional(Function({ String }, { Optional(Json) })), keep_view = Optional(Function({ String, Json }, {})),
--:   color_dialog = Optional(color_choosers.ColorDialog), palette = Optional(List(color_choosers.NamedColor)), pick_color = Optional(color_choosers.ScreenColorPicker),
--:   confirm = Function({ confirms.Asked }, {}),
--:   download = Optional(Function({ List(Thing), ResourceWindow }, {})),
--:   find_around = Optional(Function({ String, Optional(String), ResourceWindow }, {})),
--:   indexing_of = Function({ String, Function({ String }, {}) }, { Optional(way.Indexing) }),
--:   files_at = Function({ String, Function({ String }, {}) }, { Optional(way.Files) }),
--:   change_files = Optional(way.ChangeFiles),
--:   cut_state = Cutting,
--:   stop_copying = Function({ ResourceWindow }, { Boolean }),
--:   clock = Function({}, { arranging.Clock }),
--:   format_property = Optional(arranging.PropertyFormatter),
--:   share = Optional(Function({ String, ResourceWindow }, {})),
--:   link_to = Optional(Function({ Thing }, { String })),
--:   find_live_config_file = Function({ String }, { Optional(way.Applied) }),
--:   resource_client = reaching.ResourceClient,
--:   types = described.TypeDescriptions,
--:   viewers = List(way.Viewer),
--:   people = Map(String, shipped.Person),
--:   bindings = bindings.BindingIndex,
--:   follow = following.Follow,
--:   display_path_from_address = Function({ String }, { Optional(String) }),
--:   says_of = Function({ String }, { Optional(String) }),
--:   can_cut = Optional(Function({ Thing }, { Boolean })),
--:   is_broken_link = Optional(Function({ Thing }, { Boolean })),
--:   empty_text_of = Optional(Function({ String }, { Optional(String) })),
--:   file_with = Optional(Function({ String, String }, { Optional(String) })),
--:   create_file = Function({ String, doing.Content, Optional(String), Optional(ResourceWindow), Optional(String) }, {}),
--:   save_state_immediately = Function({ ResourceWindow }, {}),
--:   edited = Function({ ResourceWindow, String, String, Optional(edits.Edit), fields.Field }, {}),
--:   texts = Function({ String }, { Map(String, fields.SavedFieldState) }),
--:   adopt = Function({ String, String, fields.SavedFieldState }, {}),
--:   buttons = { max_button_count = Number, changes = List(String), offers = List(String), groups = List(offered.Group), keeps_more = Optional(Boolean) },
--:   first_slots = Map(String, List(String)),
--:   layout = arounds.Layout,
--:   appearance = Look,
--:   open_look = Function({ ResourceWindow }, {}),
--:   undoable_actions = doing.UndoableActions,
--:   find_thumbnail = Function({ Thing }, { Optional(way.Thumbnail) }),
--:   refresh_thumbnails = Function({ List(Thing) }, {}),
--:   usage = usages.UsageTracker,
--:   slots = slots.SlotAssigner,
--:   windows = presentations.Presentation,
--:   person_of = Function({ Function({}, { seens.Theme }) }, { elements.UserPreferences }),
--:   now_ms = Function({}, { Number }),
--:   log = Function({ String }, {}),
--:   save = Function({}, {}),
--:   open_with = Optional(OpenWith),
--:   switches = List(switches.ActionSwitch),
--:   open = Function({ Thing, Optional(neighbors.Stepping), Optional(String) }, {}),
--:   open_as = Function({ Thing, String, Optional(ResourceWindow) }, {}),
--:   open_command_palette = Function({ Optional(ResourceWindow) }, {}),
--:   go_to_symbol = Optional(Function({ ResourceWindow }, { Optional(Function({}, {})) })),
--:   revisit_text = Optional(Function({ fields.Field, Optional(way.Files), Boolean }, { Optional(Function({}, {})) })),
--:   go_to_location = Optional(Function({ ResourceWindow }, { Optional(Function({}, {})) })),
--:   place_actions = Optional(Function({ ResourceWindow }, { List(PlaceAction) })),
--:   switch = Optional(Function({ ResourceWindow, Boolean }, { Optional(Function({}, {})) })),
--:   pick_folder = Function({ ResourceWindow, Function({ Optional(Json) }, {}) }, {}),
--:   choose = Function({ ResourceWindow, finders.SearchableList }, {}),
--:   folders = Function({ ResourceWindow }, { Number }),
--:   pending_folder_pick = Optional(Asked),
--:   offer = Function({ List(Thing), String, Optional(ResourceWindow) }, { selections.DataSource, Optional(unsaved_file_contents.CapturedFileContents) }),
--:   drop_actions = droppings.Drops,
--:   find_accepted_media_type = Function({ selections.DataOffer }, { Optional(String) }),
--:   handle_drop_or_paste = Function({ selections.DataOffer, Optional(Thing), Optional(ResourceWindow), Optional(Function({}, {})), Optional(presentations.Spot) }, {}),
--:   on_window_closed = Function({ ResourceWindow, Boolean, Json, Boolean, Boolean }, { Boolean }),
--:   quit = Function({}, {}),
--:   on_window_finished_writing = Function({ ResourceWindow }, {}),
--:   on_workspace_restored = Function({ ResourceWindow, String }, {}),
--:   on_window_focused = Function({ ResourceWindow }, {}),
--: }
--: is_data_type(Program); extends(Program, settings_subjects.SettingsSubjectsOfWindowsDependency)

--: Offered = { id = String, what = List(Thing) }

-- Something that somebody is asked to type.
-- at: where it stands in the window; nil: where the name of the window's own thing is
-- What was copied last, if the view makes it only when somebody pastes: content is there once it was made.
--: Lent = { is_made = Boolean, make = Function({ Function({}, {}) }, {}) }
-- is_offered: as presentation's offer_ends. ends: where the part of the name that is usually changed ends, in bytes.
--: Typed = { is_offered = Optional(Boolean), at = Optional(pressing.Box), is_wide = Boolean, label = String, field = fields.Field, got = Function({ Optional(Json) }, {}) }

-- Some files are replaced all the time.
local MAX_FIRST_BYTES_RETRIES = 4
-- How long something said stays, at least and for each word of a longer text, so that it can be read (ms).
local SAID_MS, SAID_WORD_MS = 5000, 350
-- Something in progress, which ends with "…", stays until the next message; at most this long, if there is none.
local PROGRESS_MS = 120000
-- As long as a second press counts as part of a double click (ms), as in ui.input.
local DOUBLE_MS = 400
-- So many characters of a path are seen beside a thing; of a longer one it's the end.
local PATH = 80
-- How long a control beside the window shows that it has copied something (ms).
local COPIED_MS = 1500
-- So many are opened at once.
local MOST_WINDOWS = 50
-- The endings of files that have all of a disk in them, which "Mount" shows as a drive.
local DISK_IMAGES = { iso = true, img = true, ISO = true, IMG = true } --: is(DISK_IMAGES, Set(String))
-- A longer file isn't read to compare another one with it.
local MOST_COMPARED = 100 * 2 ^ 20
-- Kinds of files (files.file_categories) that aren't text, apart from the formats that are.
local NO_TEXT = { image = true, video = true, audio = true, archive = true, model = true, font = true } --: is(NO_TEXT, Set(String))
local TEXT_AFTER_ALL = { svg = true, gltf = true, obj = true, ply = true, step = true, stp = true, usda = true, dae = true } --: is(TEXT_AFTER_ALL, Set(String))
-- By the name, as nobody wants each file read for a menu.
local function may_be_text(types, one)
	--: is(types, described.TypeDescriptions); is(one, Thing)
	--: returns(Boolean)
	return thing.find_part_of_type(types, one, "files.file.File") ~= nil and (not NO_TEXT[kinds.category_id_from_file_name(one.name)] or TEXT_AFTER_ALL[kinds.file_extension_from_name(one.name)] == true)
end
M.MOST_WINDOWS = MOST_WINDOWS
-- After this time, undoing is said to be going on.
local STEPPING_MS = 500
-- How often it's looked where the item is whose name is offered, and how many times.
local OFFER_MS, OFFER_TRIES = 30, 20
-- After this time, saving is said to be going on.
local SAVING_MS = 500
-- So many steps can be taken back after a new start.
local MOST_KEPT = 100
-- How much more is seen through at a time, of 1.
local CLEARER = 0.1
local KIND = "folders.folder.Folder"
-- Before a view in the list of "Open as…": files of that kind open so by the settings; or they don't.
local USUAL, NOT_USUAL = { symbol_text = "✓" }, {} --: is(USUAL, palettes.ItemThumbnail); is(NOT_USUAL, palettes.ItemThumbnail)
-- So far, in logical pixels, a pointer still points at the same.
local STILL = 8
local count = 0

-- saved_tab_settings: as the window's state has them.
local function create_tab_settings_store(saved_tab_settings, change_log, program)
	--: is(saved_tab_settings, Optional(Json)); is(change_log, changes.ChangeLog); is(program, Program)
	--: returns(settings_editors.TabSettingsStore)
	local tab_settings = {} --: is(tab_settings, Map(String, Json))
	pcall(function() if saved_tab_settings ~= nil then tab_settings = values.expect_fields(saved_tab_settings) end end)
	return { read_tab_settings = function()
		change_log:record_read("tab settings")
		return tab_settings
	end, write_tab_settings = function(new_tab_settings)
		tab_settings = new_tab_settings
		change_log:record_change("tab settings")
		program.on_tab_settings_changed()
		program.save()
	end }
end

-- The end of a long path says more than its beginning.
local function end_of(path)
	--: is(path, String)
	--: returns(String)
	local last = texts.last_code_points(path, PATH)
	return last == path and path or "…" .. last
end

function M.create_changed_layer_message(layer_description)
	--: is(layer_description, String)
	--: returns(String)
	return "Changed in: " .. layer_description
end

-- into: shows it instead of the program's own presentation (Own.again_here).
function M.open(expected_content_size_json_codec, file_byte_range_codec, program, first, saved, told, as, spot, inside, into, wanted)
	--: is(expected_content_size_json_codec, json_codec_types.ExpectedContentSizeJsonCodec)
	--: is(file_byte_range_codec, json_codec_types.FileByteRangeCodec); is(wanted, Optional(ViewRequest))
	--: is(into, Optional(presentations.Presentation))
	--: is(inside, Optional(Place))
	--: is(spot, Optional(presentations.Spot))
	--: is(as, Optional(String))
	--: is(program, Program)
	--: is(first, Thing)
	--: is(saved, Optional(Json))
	--: is(told, Function({ Optional(ResourceWindow), String }, {}))
	--: returns()
	local place = inside or program --: is(place, Place)
	local shows_in = into or place.windows --: is(shows_in, presentations.Presentation)
	local function present(options)
		--: is(options, presentations.WindowOptions)
		--: returns(Optional(presentations.Window), Optional(String))
		local window, why = shows_in.open(options)
		-- It holds what was in the window before, and that what was there before it.
		into, shows_in = nil, place.windows
		return window, why
	end
	local reach, types, people = program.resource_client, program.types, program.people
	local context_of_latest_viewer = nil --: is(context_of_latest_viewer, Optional(way.ViewerContext))
	local mine, own_fields = first, type(saved) == "table" and saved.discriminator == "object" and saved.fields or {}
	--: is(mine, Thing); is(own_fields, Map(String, Json))
	-- Before a view is shown: where, by Wanted.apart.
	local function settle(new)
		--: is(new, way.View)
		--: returns()
		local apart = wanted and wanted.fallback_target
		if not apart or new.is_place then return end
		local state = apart.saved_state
		shows_in, own_fields = apart.target_presentation or place.windows, type(state) == "table" and state.discriminator == "object" and state.fields or {}
	end
	-- Unsaved text is stored by address, so only the window of the thing itself restores it.
	local typed_before, given = as and {} or program.texts(first.address), own_fields.kept --: is(typed_before, Map(String, fields.SavedFieldState))
	-- The file that this one is compared with, by a window that only does that.
	local against_at, against_name = nil, "" --: is(against_at, Optional(String))
	local said_against = own_fields.against
	if type(said_against) == "table" and said_against.discriminator == "object" then
		local at, name = said_against.fields.at, said_against.fields.name
		if type(at) == "string" and type(name) == "string" then against_at, against_name = at, name end
	else end
	local function title_of(name)
		--: is(name, String)
		--: returns(String)
		if against_at then return name .. " compared with " .. against_name end
		for _, one in ipairs(program.viewers) do if one.id == as and one.on_demand_options then return one.on_demand_options.title(name) end end
		return name
	end
	local before = given and kept_json.read(given) or { list_selections = {}, scroll_positions = {}, text_fields = {}, focus_by_scope = {} } --: is(before, keeping.SavedUiState)
	for name, one in pairs(before.text_fields) do
		-- Earlier versions kept texts with the window.
		if not typed_before[name] then
			typed_before[name] = one
			program.adopt(first.address, name, one)
		end
	end
	before.text_fields = typed_before
	local kept, beside_kept = keeping.new(before), keeping.new(nil)
	local view, view_way, own, opened = nil, nil, nil, nil
	-- WindowOptions' window_closing_would_stop_playback_or_program of the window that is shown.
	local check_closing_would_stop_playback_or_program = nil --: is(check_closing_would_stop_playback_or_program, Optional(Function({}, { Boolean })))
	-- What nests things in this window's view, once its options are made.
	local nester = nil --: is(nester, Optional(presentations.Nester))
	--: is(view, Optional(way.View)); is(view_way, Optional(way.Viewer)); is(own, Optional(ResourceWindow)); is(opened, Optional(presentations.Window))
	local noted = changes.create_change_log()
	local function look_key(at)
		--: is(at, String)
		--: returns(String)
		return program.display_path_from_address(at) or at
	end
	-- The settings of this tab. They stay with it when it shows something else (pdog.navigation).
	local tab_settings_store = create_tab_settings_store(own_fields.tab_settings, noted, program)
	-- type_name: that the settings of the window's thing are asked by.
	local function get_settings_subject(type_name)
		--: is(type_name, String)
		--: returns(settings_editors.SettingsSubject)
		return { subject_type_name = type_name, address_key = look_key(mine.address), tab_settings_store = tab_settings_store }
	end
	-- How opaque this window is at least, because it's over another one of ours and couldn't be read otherwise.
	local least_opacity = nil --: is(least_opacity, Optional(Number))
	-- The look of the window's own thing as a thing of that type, with what the settings say for the states the window is in. Another thing, such as one in a folder, is in no state.
	local function seen_as(id, at, least)
		--: is(id, Optional(String)); is(at, String); is(least, Optional(Number))
		--: returns(seens.Theme)
		local in_window = program.appearance.seen_in
		if at ~= mine.address then return program.appearance.get_theme(id, look_key(at)) end
		noted:record_read("over")
		if not in_window then return program.appearance.get_theme(id, look_key(at), least) end
		local window, shown = opened, view
		local state = window and window.state
		return in_window(id, look_key(at), least, state and state().names or {}, shown ~= nil and shown.is_paper == true, tab_settings_store.read_tab_settings())
	end
	local function seen_now()
		--: returns(seens.Theme)
		return seen_as(view_way and view_way.id, mine.address, least_opacity)
	end
	local function stay_readable()
		--: returns()
		least_opacity = declared_settings.READABLE
		noted:record_change("over")
	end
	local person_here = program.person_of(seen_now)
	-- What ends with the window.
	local stops = {} --: is(stops, List(Function({}, {})))
	-- A view that somebody asked for beside the usual one, such as that of the settings, isn't what the settings are for.
	if not as and not inside then stops[1] = program.settings_subjects_of_windows.add_window(function() return mine.address end, function() return view_way and get_settings_subject(view_way.id) or nil end) end

	-- What was done here --------------------------------------------------------------------------------

	local done, undone = {}, {}
	--: is(done, List(Change)); is(undone, List(Change))
	-- What the record of all steps (pdog.history) is told of these. Made once the functions that it calls are there.
	local past = nil --: is(past, Optional(window_history.Past))
	-- What the drop would do, while something is held over it.
	local dropping = ""
	local said, said_timer = "", nil --: is(said_timer, Optional(timers.Timer))
	-- Why a Way that is for this kind of thing can't show it, while another one does.
	local refused = nil --: is(refused, Optional(String))
	local function say(text)
		--: is(text, String)
		--: returns()
		said = text
		noted:record_change("said")
		local before, words = said_timer, 0
		for _ in text:gmatch("%S+") do words = words + 1 end
		if before then kept:get_timer_queue():cancel_timer(before) end
		said_timer = kept:get_timer_queue():schedule_after(text:match("…$") and PROGRESS_MS or math.max(SAID_MS, words * SAID_WORD_MS), function()
			said = ""
			noted:record_change("said")
		end)
	end
	-- Beside what is said otherwise, so that neither hides the other.
	local changed_layer_message, changed_layer_timer = "", nil --: is(changed_layer_timer, Optional(timers.Timer))
	local function show_changed_layer(layer_description)
		--: is(layer_description, String)
		--: returns()
		local previous_timer = changed_layer_timer
		changed_layer_message = M.create_changed_layer_message(layer_description)
		noted:record_change("said")
		if previous_timer then kept:get_timer_queue():cancel_timer(previous_timer) end
		changed_layer_timer = kept:get_timer_queue():schedule_after(SAID_MS, function()
			changed_layer_message = ""
			noted:record_change("said")
		end)
	end
	local message_functions = { say_until = function(text)
		--: is(text, String)
		say(text)
		return function() if said == text then say("") end end
	end, show_changed_layer = show_changed_layer }
	local function get_shown_message()
		--: returns(String)
		return said .. (said ~= "" and changed_layer_message ~= "" and " · " or "") .. changed_layer_message
	end
	local is_saving = false
	local is_copied, copied_timer = false, nil --: is(copied_timer, Optional(timers.Timer))
	local function show_copied()
		is_copied = true
		noted:record_change("copied")
		local before = copied_timer
		if before then kept:get_timer_queue():cancel_timer(before) end
		copied_timer = kept:get_timer_queue():schedule_after(COPIED_MS, function()
			is_copied = false
			noted:record_change("copied")
		end)
	end
	-- The last ones that can still be told of after the program has ended; nothing that was done before one that can't.
	local function told_of(list)
		--: is(list, List(Change))
		--: returns(Json)
		local first, out = #list + 1, {} --: is(out, List(Json))
		for i = #list, math.max(1, #list - MOST_KEPT + 1), -1 do
			local one = list[i]
			if not one or not one.kept then break end
			first = i
		end
		for i = first, #list do
			local one = list[i]
			local ask = one and one.kept
			if one and ask then out[#out + 1] = past and past.kept(one, ask()) or ask() end
		end
		return { discriminator = "list", items = out }
	end
	local offer_name = nil --: is(offer_name, Optional(Function({ String }, {})))
	-- What somebody has just brought about here is chosen, so that it's found and the next thing can be done with it.
	local function show_brought(change, is_forth)
		--: is(change, Change); is(is_forth, Boolean)
		--: returns()
		local own_things, brought, names = view and view.things, change.brought, {} --: is(names, List(String))
		if not own_things or not brought then return end
		local here = look_key(mine.address)
		for _, one in ipairs(brought(is_forth)) do if look_key(one.folder_at) == here then names[#names + 1] = one.name end end
		local only, offer = names[1], offer_name
		if #names > 0 then own_things.came(names, is_forth and change.offers_name and #names == 1 and only and offer and function() offer(only) end or nil) end
	end
	local function add_done(change)
		--: is(change, Change)
		--: returns()
		done[#done + 1], undone = change, {}
		noted:record_change("done")
		if past then past.did(change) end
		if own then program.save_state_immediately(own) end
	end
	-- A change's text begins with a verb, as in "rename “sea”". What has none here is what an action is called.
	local PAST = { add = "Added", crop = "Cropped", copy = "Copied", create = "Created", compress = "Compressed", convert = "Converted", extract = "Extracted", import = "Imported", install = "Installed", move = "Moved", put = "Put", remove = "Removed", rename = "Renamed", save = "Saved", uninstall = "Uninstalled", update = "Updated" } --: is(PAST, Map(String, String))
	local function finish_action_here(change, why)
		--: is(change, Optional(Change)); is(why, String)
		--: returns()
		if change then
			add_done(change)
			show_brought(change, true)
			-- Redoing it isn't adding something new.
			change.offers_name = nil
			local verb, rest = change.text:match("^(%l+)(.*)$")
			local past = verb and PAST[verb]
			say(past and rest and past .. rest or "Done: " .. change.text)
		end
		if why ~= "" then say(why) end
	end
	local function did(change, why)
		local this_window = own
		if not this_window then return finish_action_here(change, why) end
		program.window_replacements.run_in_current_window(this_window, function(current_window)
			if current_window == this_window then finish_action_here(change, why) else current_window.on_action_finished(change, why) end
		end)
	end
	--: is(did, doing.Done)
	-- One after the other. One that couldn't be taken back stays the next one, so that nobody takes back something older without knowing.
	local is_stepping, more = false, {} --: is(more, List(Boolean))
	local failed = nil --: is(failed, Optional(Change))
	local stepping = nil --: is(stepping, Optional(Change))
	local function step(is_forth)
		--: is(is_forth, Boolean)
		--: returns()
		if is_stepping then more[#more + 1] = is_forth return end
		local list, other = done, undone
		if is_forth then list, other = undone, done end
		local last = list[#list]
		if not last then return end
		is_stepping, stepping = true, last
		local waiting = kept:get_timer_queue():schedule_after(STEPPING_MS, function()
			local key = last.stop and bindings.find_command_key_label(program.bindings, "cancel")
			say((is_forth and "Redoing: " or "Undoing: ") .. last.text .. "…" .. (key and " To stop, press " .. key .. "." or ""))
		end)
		local go = is_forth and last.forth or last.back
		local function finish_step(why)
			--: is(why, Optional(String))
			--: returns()
			is_stepping, stepping, failed = false, nil, nil
			if why == way.STOPPED then
				more = {}
				say((is_forth and "Redo" or "Undo") .. " stopped halfway: " .. last.text .. ". " .. (is_forth and "Redo" or "Undo") .. " again to finish.")
			elseif why then
				failed, more = last, {}
				if past then past.troubled(last, why) end
				say((is_forth and "Can't redo: " or "Can't undo: ") .. last.text .. ". " .. why)
			else
				-- It can be another list by now, if something was done meanwhile.
				list = is_forth and undone or done
				for i = #list, 1, -1 do if list[i] == last then table.remove(list, i) break end end
				other = is_forth and done or undone
				other[#other + 1] = last
				show_brought(last, is_forth)
				say((is_forth and "Redone: " or "Undone: ") .. last.text)
			end
			noted:record_change("done")
			if past then past.changed() end
			if own then program.save_state_immediately(own) end
			local next_ = table.remove(more, 1)
			if next_ ~= nil then step(next_) end
		end
		go(function(why)
			kept:get_timer_queue():cancel_timer(waiting)
			local this_window = own
			if why or not this_window then return finish_step(why) end
			program.window_replacements.run_in_current_window(this_window, function(current_window, has_same_undo_history)
				if current_window == this_window then finish_step(nil) else current_window.take_over_finished_step(last, is_forth, has_same_undo_history) end
			end)
		end)
	end
	-- What a thing remembers by itself, such as typing, comes first, as that is the last that was done as long as there is some.
	local function step_of(is_forth)
		--: is(is_forth, Boolean)
		--: returns(Optional(String), Optional(Function({}, {})))
		local list = is_forth and undone or done
		local history, last = view and view.history, list[#list]
		if history and history.can(is_forth) then return history.text, function()
			-- What stood in the way has been said there.
			if history.step(is_forth) then say((is_forth and "Redone: " or "Undone: ") .. history.text) end
		end end
		if not last then return nil end
		return last.text, function() step(is_forth) end
	end

	-- Asking for what an action still needs -------------------------------------------------------------------

	local work = pendings.create_operations()
	local typed, is_offering = nil, false --: is(typed, Optional(Typed))
	-- A background color that is shown but not chosen yet.
	local trying = nil --: is(trying, Optional(Number))
	local function try(color)
		--: is(color, Optional(Number))
		if color == trying then return end
		trying = color
		noted:record_change("trying")
	end
	--: is(try, color_choosers.ColorPreviewCallback)
	local function end_offer()
		local now = typed
		if not now or not now.is_offered then return end
		typed = nil
		noted:record_change("typed")
		now.got(nil)
	end
	local function ask_text(param, asking, got)
		--: is(param, invoking.ActionParameter)
		--: is(asking, invoking.ArgumentRequest)
		--: is(got, Function({ Optional(Json) }, {}))
		if param.value_type ~= "text" and param.value_type ~= "password" then return false end
		local person, what = people[asking.action.id], asking.arguments.what
		local first_one = nil --: is(first_one, Optional(Json))
		if type(what) == "table" then
			if what.discriminator == "list" then first_one = what.items[1] else first_one = nil end
		end
		local _, old_name = thing.split_entry_address(type(first_one) == "string" and first_one or "")
		local proposes = param.get_initial_text
		local begins = proposes and proposes(asking.arguments) or person and person.begins_with == "name" and old_name or ""
		beside_kept:discard_state("typed")
		local field = beside_kept:get_text_field("typed", { text = begins, now_ms = program.now_ms, is_password = param.value_type == "password" or nil })
		-- What comes after the last dot says what it is, and is rarely what somebody wants to change. "photos.tar.gz" is a "photos.tar" that was packed once more.
		local stem = begins:match("^(.+)%.tar%.[^.]+$") or begins:match("^(.+)%.[^.]+$") or begins
		-- A proposed text can be a title that isn't a file's name, such as one that ends with the time "18.45.40".
		if proposes and begins:find("%.%d+$") then stem = begins end
		field:select(0, texts.utf8_byte_count(stem))
		if not is_offering then field:request_focus() end
		local label = param.label or person and (person.asks or person.label) or ""
		local own_things, now_open, at = view and view.things, opened, nil --: is(at, Optional(pressing.Box))
		if own_things and now_open and person and person.begins_with and first_one ~= mine.address then
			at = now_open.box(function(path)
				local there = own_things.at({ path })
				return there ~= nil and there.address == first_one
			end)
		end
		local new = { is_offered = is_offering, at = at, is_wide = false, label = label, field = field, got = got } --: is(new, Typed)
		typed = new
		asking.cancelable_operation.set_cancel_callback(function()
			typed = nil
			noted:record_change("typed")
		end)
		noted:record_change("typed")
		return true
	end
	--: is(ask_text, invoking.ArgumentRequestHandler)
	-- at: where in the window; nil: with the other controls.
	local function ask_text_at(label, text, at, got, typing, is_secret)
		--: is(label, String); is(text, String); is(at, Optional(pressing.Box)); is(got, Function({ String }, {})); is(typing, Optional(Function({ Optional(String) }, {}))); is(is_secret, Optional(Boolean))
		--: returns()
		beside_kept:discard_state("typed")
		local field = beside_kept:get_text_field("typed", { text = text, now_ms = program.now_ms, is_password = is_secret or nil, on_text_changed = typing and function(read)
			--: is(read, Function({}, { String }))
			typing(read())
		end or nil })
		field:select(0, texts.utf8_byte_count(text))
		field:request_focus()
		local new = { at = at, is_wide = false, label = label, field = field, got = function(value) if type(value) == "string" then got(value) elseif typing then typing(nil) end end } --: is(new, Typed)
		typed = new
		noted:record_change("typed")
	end
	-- A text that isn't shown while it's typed, such as a passphrase.
	local function ask_secret(label, got)
		--: is(label, String); is(got, Function({ String }, {}))
		--: returns()
		ask_text_at(label, "", nil, got, nil, true)
	end
	local function ask_line(label, text, got)
		--: is(label, String); is(text, String); is(got, Function({ String }, {}))
		--: returns()
		ask_text_at(label, text, nil, got)
	end
	-- A text to be read, chosen and copied.
	local function show_text(label, text)
		--: is(label, String); is(text, String)
		--: returns()
		beside_kept:discard_state("typed")
		local field = beside_kept:get_text_field("typed", { text = text, now_ms = program.now_ms })
		field:select(0, texts.utf8_byte_count(text))
		field:request_focus()
		local new = { at = nil, is_wide = true, label = label, field = field, got = function() end } --: is(new, Typed)
		typed = new
		noted:record_change("typed")
	end
	-- The next folder that is pressed, wherever it's seen: for whoever has the pointer in hand.
	local function ask_press(param, asking, got)
		--: is(param, invoking.ActionParameter)
		--: is(asking, invoking.ArgumentRequest)
		--: is(got, Function({ Optional(Json) }, {}))
		local from = own
		if param.value_type ~= KIND or asking.trigger.input_surface ~= "menu" or not from or program.folders(from) == 0 then return false end
		local new = { from = from, got = function(value)
			program.pending_folder_pick = nil
			got(value)
		end } --: is(new, Asked)
		program.pending_folder_pick = new
		asking.cancelable_operation.set_cancel_callback(function() if program.pending_folder_pick == new then program.pending_folder_pick = nil end end)
		say("Click the destination folder")
		return true
	end
	--: is(ask_press, invoking.ArgumentRequestHandler)
	local function ask_palette(param, _, got)
		--: is(param, invoking.ActionParameter)
		--: is(got, Function({ Optional(Json) }, {}))
		if param.value_type ~= KIND or not own then return false end
		program.pick_folder(own, got)
		return true
	end
	--: is(ask_palette, invoking.ArgumentRequestHandler)
	local function ask_choice(param, asking, got)
		--: is(param, invoking.ActionParameter)
		--: is(asking, invoking.ArgumentRequest)
		--: is(got, Function({ Optional(Json) }, {}))
		local person, for_given = people[asking.action.id], param.resolve_with_arguments
		param = for_given and for_given(asking.arguments) or param
		if not param.choices or not own then return false end
		program.choose(own, choosing.create_choice_list(person and person.label or "", param.label or person and person.asks or "", param, function(value) got(value) end))
		return true
	end
	--: is(ask_choice, invoking.ArgumentRequestHandler)
	local function ask_view(param, asking, got)
		local ask = view and view.ask
		return ask ~= nil and ask(param, asking, got)
	end
	--: is(ask_view, invoking.ArgumentRequestHandler)
	local is_window_closed = false --: is(is_window_closed, Boolean)
	local save_prompt_view = program.create_save_prompt_view({ prompt_host = program.save_prompt_host, prompt_clock_ms = program.now_ms, on_view_outdated = function() noted:record_change("typed") end,
		get_prompt_text_field = function(options) return beside_kept:get_text_field("place", options) end, discard_prompt_text_field = function() beside_kept:discard_state("place") end })
	local save_requesting_window = { prompt_view = save_prompt_view, saved_item_address = function() return mine.address end, show_save_message = say, record_done_change = add_done, is_window_closed = function() return is_window_closed end,
		bring_window_to_front = function()
			local asking_window = own
			if asking_window then asking_window.bring_to_front() end
		end } --: is(save_requesting_window, saving.SaveRequestingWindow)
	local function ask_place(param, asking, got)
		--: is(param, invoking.ActionParameter)
		--: is(asking, invoking.ArgumentRequest)
		--: is(got, Function({ Optional(Json) }, {}))
		if param.value_type ~= placed.VALUE_TYPE then return false end
		asking.cancelable_operation.set_cancel_callback(program.new_item_saving.choose_new_item_location(save_requesting_window, param, asking.arguments, got))
		return true
	end
	--: is(ask_place, invoking.ArgumentRequestHandler)
	local invoke = invoking.create_invoker({ request_argument = invoking.combine_argument_request_handlers({ ask_view, ask_choice, ask_text, ask_place, ask_press, ask_palette }), start_operation = work.start_operation })
	-- What can be done --------------------------------------------------------------------------------------

	local function chosen()
		--: returns(List(Thing))
		local own_things = view and view.things
		return own_things and own_things.list_selected_resources() or {}
	end
	local function many_of(what)
		--: is(what, List(Thing))
		--: returns(Optional(way.Many))
		local many = program.large_selections
		return many and many.of(what) or nil
	end
	local function count_of(what)
		--: is(what, List(Thing))
		--: returns(Number)
		local many = many_of(what)
		return many and many.count or #what
	end
	-- Stops making the things that an action was asked for.
	local preparing = nil --: is(preparing, Optional(Function({}, {})))
	-- Where something goes that is put here: the one folder that it's about, if it's about one.
	local function place_among(what)
		--: is(what, List(Thing))
		--: returns(Optional(Thing))
		local one = what[1]
		return one and #what == 1 and thing.find_part_of_type(types, one, KIND) or nil
	end
	-- Of what an action is asked for, the address of what "Show in folder" goes up from: the one thing that is somewhere else than in what this window shows, such as a search result, or else what
	-- the window shows. nil: these are things that it shows the contents of, which are in their folder already.
	local function find_address_to_show_in_parent_folder(what)
		--: is(what, List(Thing))
		--: returns(Optional(String))
		local one = what[1]
		if one == mine then return not program.is_draft(mine.address) and mine.address or nil end
		if not one or #what ~= 1 then return nil end
		local folder_at = thing.split_entry_address(one.address)
		if not folder_at or thing.strip_version(folder_at) == thing.strip_version(mine.address) then return nil end
		local folder_path = program.display_path_from_address(folder_at)
		return (not folder_path or folder_path ~= program.display_path_from_address(mine.address)) and one.address or nil
	end
	local function clipboard()
		--: returns(Optional(selections.DataOffer))
		local given = opened and opened.clipboard()
		return given and program.find_accepted_media_type(given) and given or nil
	end
	local function after(context)
		--: is(context, invoking.ActionContext)
		--: returns(doing.Done)
		return function(change, why)
			--: is(change, Optional(Change))
			--: is(why, String)
			did(change, why)
			context.finish()
		end
	end

	-- What is copied or dragged. The view has to make the content before it closes, as the copy stays on the clipboard without the window.
	local lent = nil --: is(lent, Optional(Lent))
	local function offered_of(what, verb)
		--: is(what, List(Thing)); is(verb, String)
		--: returns(selections.DataSource)
		local is_own_thing = #what == 1 and what[1] == mine
		local offered, captured_file_contents = program.offer(what, verb, is_own_thing and own or nil)
		if captured_file_contents then
			local copy_in_the_making = { is_made = false, make = function() end } --: is(copy_in_the_making, Lent)
			copy_in_the_making.make = function(done)
				--: is(done, Function({}, {}))
				--: returns()
				captured_file_contents.read_captured_files(function()
					copy_in_the_making.is_made = true
					done()
				end)
			end
			lent = copy_in_the_making
		end
		local tabbing, as_tab = program.tabs, own
		if verb == "carry" then
			local on_offer_ended = offered.on_offer_ended
			offered.on_offer_ended = function(reason)
				program.drop_actions.on_drag_from_this_program_ended()
				if on_offer_ended then on_offer_ended(reason) end
				if reason == "dropped outside" and tabbing and as_tab then tabbing.let_go(as_tab, offered) end
			end
		end
		if verb == "carry" and tabbing and as_tab then
			-- The window's own thing, dragged: on the tabs or controls of another window it's this window that goes there, not a second one of the same file.
			if not inside and is_own_thing then return tabbing.carries(as_tab, offered) end
		end
		return offered
	end

	-- What was changed of the look, which is another one for all windows.
	local function look_change(text, step)
		--: is(text, String); is(step, settings_editors.SettingsChangeStep)
		--: returns(Change)
		if step.changed_layer_description then text = text .. " (" .. step.changed_layer_description .. ")" end
		return { text = text, kept = function() return step.serialize_settings_change(text) end, back = function(told) told(step.undo_settings_change()) end, forth = function(told) told(step.redo_settings_change()) end }
	end
	-- What is behind the transparent parts of the thing; nil: it has none, or something else is there instead of a color.
	local function background_chooser()
		--: returns(Optional(choosers.Chooser))
		local now_behind = view and view.behind and view.behind()
		if not now_behind then return nil end
		local look = program.appearance
		local function set(says, mode, color)
			--: is(says, String); is(mode, String); is(color, Optional(Number))
			--: returns()
			try(nil)
			local step, why = look.appearance_editor.change_appearance_of_thing(get_settings_subject(view_way and view_way.id or "interface"), function(layer)
				local all, own = { layer.transparent_picture_background.create_change(mode) }, layer.colors.picture_background --: is(all, List(declared.Change))
				if mode == "color" and (color ~= nil or own.explicit_value ~= nil) then all[2] = own.create_change(color) end
				return all
			end)
			did(step and look_change(says, step) or nil, why)
		end
		local label = (people.background_color and people.background_color.label or "background_color"):gsub("…$", "")
		local own_color = seen_now().picture_background
		return color_choosers.create_color_chooser({ id = "background_color", label = label, get_color = function()
			if now_behind ~= "color" or not own_color then return nil end
			return own_color
		end, set_color = function(color) set("change background color", "color", color) end, list_other_choices = function()
			return { { id = "nothing", label = "Transparent", is_checked = now_behind == "nothing" }, { id = "checkerboard", label = "Checkerboard", is_checked = now_behind == "checkerboard" }, { id = "theme", label = "Theme color", is_checked = now_behind == "color" and not own_color } }
		end, select_other_choice = function(id) set("change background", id == "theme" and "color" or id, nil) end, palette = program.palette or {}, prompt_for_text = function(asks, text, typing, got) ask_text_at(asks, text, nil, got, typing) end,
			open_color_dialog = program.color_dialog, pick_screen_color = program.pick_color, preview_color = try, show_message = say })
	end
	local function choosers_now()
		--: returns(List(choosers.Chooser))
		local all, background = {}, background_chooser() --: is(all, List(choosers.Chooser))
		for _, one in ipairs(view and view.choosers and view.choosers() or {}) do all[#all + 1] = one end
		if background then all[#all + 1] = background end
		return all
	end
	local function look_actions(add)
		--: is(add, Function({ String, Function({ invoking.ActionContext }, {}) }, {}))
		--: returns()
		local now_view, by = view, view_way
		if not now_view or not by then return end
		local look, key, id = program.appearance, look_key(mine.address), by.id
		local appearance_editor, subject = look.appearance_editor, get_settings_subject(id)
		local function plain_label(name)
			--: is(name, String)
			--: returns(String)
			return ((people[name] and people[name].label or name):gsub("…$", ""))
		end
		local function offer(name, change)
			--: is(name, String); is(change, Function({}, { Optional(settings_editors.SettingsChangeStep), String }))
			--: returns()
			add(name, function(context)
				local step, why = change()
				local label = people[name] and people[name].label or name
				did(step and look_change("“" .. label .. "”", step) or nil, why)
				context.finish()
			end)
		end
		-- Only where the program draws the text itself.
		local own_text = now_view.text and now_view.text() or nil
		if own_text then
			local editor, is_code = look.get_theme("text", key).editor, own_text.code_options ~= nil
			local function in_code(value)
				--: is(value, Optional(Boolean))
				--: returns(Boolean)
				if value == nil then return is_code end
				return value
			end
			local function shows(name, is_on, change)
				--: is(name, String); is(is_on, Boolean); is(change, Function({ declared_settings.TextEditor }, { declared.Change }))
				--: returns()
				offer((is_on and "hide_" or "show_") .. name, function() return appearance_editor.change_text_editor_setting(get_settings_subject("text"), change) end)
			end
			local numbers, wraps, marks, guides = not in_code(editor.line_numbers.value), not editor.wrap_lines.value, not editor.change_markers.value, not in_code(editor.indent_guides.value)
			local spaces, same, place, stays = not editor.visible_whitespace.value, not editor.selection_match_highlights.value, not in_code(editor.cursor_position.value), not editor.cursor_position_always_visible.value
			shows("line_numbers", not numbers, function(own) return own.line_numbers.create_change(numbers) end)
			shows("wrap", not wraps, function(own) return own.wrap_lines.create_change(wraps) end)
			shows("changed_lines", not marks, function(own) return own.change_markers.create_change(marks) end)
			shows("indent_guides", not guides, function(own) return own.indent_guides.create_change(guides) end)
			shows("whitespace", not spaces, function(own) return own.visible_whitespace.create_change(spaces) end)
			shows("same_word", not same, function(own) return own.selection_match_highlights.create_change(same) end)
			shows("position", not place, function(own) return own.cursor_position.create_change(place) end)
			if not place then shows("position_always", not stays, function(own) return own.cursor_position_always_visible.create_change(stays) end) end
		end
		-- Also for a picture, as what is beside it and the menus are as clear as all else.
		if seen_now().window > 0 then
			offer("more_clear", function() return appearance_editor.increase_window_transparency(subject, CLEARER) end)
			offer("all_clear", function() return appearance_editor.increase_window_transparency(subject, 1) end)
		end
		if seen_now().window < 1 then offer("less_clear", function() return appearance_editor.increase_window_transparency(subject, -CLEARER) end) end
		local now_behind = now_view.behind and now_view.behind()
		if now_behind then
			for _, one in ipairs({ "nothing", "color", "checkerboard" }) do
				if one ~= now_behind then offer("behind_" .. one, function() return appearance_editor.change_appearance_of_thing(subject, function(layer) return { layer.transparent_picture_background.create_change(one) } end) end) end
			end
		end
		if now_behind then add("behind_picture", function(context)
			local before = seen_now().background
			ask_line(people.behind_picture and people.behind_picture.asks or "", before and before.file or "", function(text)
				local file = text:match("^%s*(.-)%s*$") or ""
				if not texts.starts_with(file, "/") and not texts.starts_with(file, "~/") then return say("Enter a path that starts with / or ~/") end
				local step, why = appearance_editor.change_appearance_of_thing(subject, function(layer) return { layer.transparent_picture_background.create_change("picture"), layer.background_picture.path.create_change(file) } end)
				did(step and look_change("“" .. plain_label("behind_picture") .. "”", step) or nil, why)
			end)
			context.finish()
		end) end
		local clicks_through, now_window = seen_now().through, opened
		local wide, high = 0, 0
		if now_window then wide, high = now_window.size() end
		if way.get_input_region(now_view, seen_now(), wide, high) then
			offer(clicks_through and "not_click_through" or "click_through", function() return appearance_editor.change_appearance_of_thing(subject, function(layer) return { layer.click_through_empty_space.create_change(not clicks_through) } end) end)
		end
		local now_mode = now_view.mode and now_view.mode()
		if now_mode then
			local next_mode = filling.FIT_MODES[1] or now_mode
			for i, one in ipairs(filling.FIT_MODES) do
				if one == now_mode then next_mode = filling.FIT_MODES[i + 1] or next_mode
				else offer("mode_" .. one, function() return appearance_editor.change_appearance_of_thing(subject, function(layer) return { layer.picture.scaling_mode.create_change(one) } end) end) end
			end
			add("next_mode", function(context)
				local step, why = appearance_editor.change_appearance_of_thing(subject, function(layer) return { layer.picture.scaling_mode.create_change(next_mode) } end)
				local label = plain_label("mode_" .. next_mode)
				did(step and look_change("“" .. label .. "”", step) or nil, why)
				context.finish()
			end)
			if filling.is_nine_patch(now_mode) then add("nine_patch_edges", function(context)
				ask_line(people.nine_patch_edges and people.nine_patch_edges.asks or "", table.concat(seen_now().insets or {}, " "), function(text)
					local all = {} --: is(all, List(Number))
					local worked, given = pcall(function() return json.parse_surrogateescape("[" .. (text:match("^%s*(.-)%s*$") or ""):gsub("[%s,]+", ",") .. "]") end)
					if not worked then given = nil end --: is(given, Optional(Json))
					local items = type(given) == "table" and given.discriminator == "list" and given.items or nil
					for _, size in ipairs(items or {}) do if type(size) == "number" and size >= 0 and size <= declared_settings.MOST_EDGE and size % 1 == 0 then all[#all + 1] = size end end
					if not items or #all ~= #items or #all ~= 0 and #all ~= 1 and #all ~= 4 then return say("Enter 1 or 4 whole numbers: top, right, bottom, left") end
					local one = all[1]
					if #all == 1 and one then all = { one, one, one, one } end
					local step, why = appearance_editor.change_appearance_of_thing(subject, function(layer) return { layer.picture.nine_patch_edges_pixels.create_change(#all == 4 and all or nil) } end)
					did(step and look_change("“" .. plain_label("nine_patch_edges") .. "”", step) or nil, why)
				end)
				context.finish()
			end) end
		end
		if appearance_editor.has_appearance_of_thing(subject) then
			offer("look_for_type", function() return appearance_editor.move_appearance_to_type(subject) end)
			offer("look_for_all", function() return appearance_editor.move_appearance_to_all(subject) end)
			offer("look_usual", function() return appearance_editor.remove_appearance_of_thing(subject) end)
		end
		if look.is_dark() then offer("look_light", function() return appearance_editor.change_color_scheme(subject, "light") end) else offer("look_dark", function() return appearance_editor.change_color_scheme(subject, "dark") end) end
		if appearance_editor.find_chosen_color_scheme() then offer("look_desktop", function() return appearance_editor.change_color_scheme(subject, nil) end) end
		local has_buttons = not seen_now().hides("actions") or not seen_now().hides("more")
		offer(has_buttons and "hide_buttons" or "show_buttons", function()
			return appearance_editor.change_appearance_everywhere(subject, function(layer)
				local to, so = layer.window_controls, not has_buttons
				return { to.action_buttons.create_change(so), to.menu_button.create_change(so), to.editing_tools.create_change(so), to.unsaved_changes_buttons.create_change(so) }
			end)
		end)
		add("marking_opacity", function(context)
			ask_line(people.marking_opacity and people.marking_opacity.asks or "", tostring(math.floor(seen_now().marking_opacity * 1000 + 0.5) / 10), function(text)
				local part = json.parse_surrogateescape((text:gsub("[%s%%]+$", "")))
				if type(part) == "number" and part >= 0 and part <= 100 then
					local step, why = appearance_editor.change_appearance_everywhere(subject, function(layer) return { layer.opacity.marking_menu.create_change(part / 100) } end)
					did(step and look_change("“" .. (people.marking_opacity and people.marking_opacity.label or ""):gsub("…$", "") .. "”", step) or nil, why)
				else say("Enter a number from 0 to 100") end
			end)
			context.finish()
		end)
		local indexing = program.indexing_of("/", say)
		if indexing then add("indexed_folders", function(context)
			indexing.open()
			context.finish()
		end) end
		add("edit_look", function(context)
			if own then program.open_look(own) end
			context.finish()
		end)
		local open_licenses = program.open_licenses
		if open_licenses then add("licenses", function(context)
			if own then open_licenses(own) end
			context.finish()
		end) end
		local with = program.open_with
		if with then
			local is_on = with.is_on()
			add(is_on and "not_open_with" or "open_with", function(context)
				local ok, why = with.set(not is_on)
				say(not ok and "Can't change the “Open with” menus: " .. (why or "") or is_on and "Removed from “Open with” menus" or "Added to “Open with” menus")
				context.finish()
			end)
		end
		for _, switch in ipairs(program.switches) do
			local is_on = switch.is_turned_on()
			add(is_on and switch.turns_off or switch.turns_on, function(context)
				say(switch.change_to(not is_on))
				context.finish()
			end)
		end
	end

	-- What it can be edited with here, or nil.
	local function tools_here()
		--: returns(Optional(List(way.Tool)))
		if inside and inside.is_read_only then return nil end
		return view and view.tools
	end
	-- The tool in the hand, while the thing is edited.
	local editing = nil --: is(editing, Optional(way.Tool))
	-- which: nil: the first tool.
	local function edit(is_begun, which)
		--: is(is_begun, Boolean); is(which, Optional(way.Tool))
		--: returns()
		local before, tools = editing, tools_here()
		editing = nil
		if before then before.finish() end
		local first_tool = is_begun and (which or tools and tools[1]) or nil
		if first_tool then
			-- Such as how to begin that.
			if not before then say("") end
			editing = first_tool
			first_tool.activate()
		end
		noted:record_change("editing")
		program.save()
	end
	past = window_history.new({ record = program.history, name = function() return mine.name end, at = function() return mine.address end, lists = function() return done, undone end,
		history = function() return view and view.history end, failed = function() return failed end, saved = function()
			if not view then return nil, nil end
			return own_fields.done or { discriminator = "list", items = {} }, own_fields.undone
		end, step = function(is_forth)
			local tool = editing
			-- What is just being done with a tool isn't a step yet.
			if tool then
				tool.cancel_current_operation()
				if not tool.is_active_after_undo then edit(false, nil) end
			end
			local _, go = step_of(is_forth)
			if go then go() end
		end })
	stops[#stops + 1] = function() if past then past.close() end end
	local function own_actions(what)
		--: is(what, List(Thing))
		--: returns(List(invoking.Action), Set(String))
		local out, is_self, needs_all = {}, what[1] == mine, {}
		--: is(out, List(invoking.Action)); is(needs_all, Set(String))
		local function add(id, run)
			--: is(id, String)
			--: is(run, Function({ invoking.ActionContext }, {}))
			--: returns()
			out[#out + 1] = { id = id, required_parameters = {}, run = function(_, context) run(context) end }
		end
		local function now(run)
			--: is(run, Function({}, {}))
			--: returns(Function({ invoking.ActionContext }, {}))
			return function(context)
				run()
				context.finish()
			end
		end
		-- needs_all: of many things that only a few stand for, all are made first.
		local function add_for_all(id, run)
			--: is(id, String)
			--: is(run, Function({ invoking.ActionContext }, {}))
			--: returns()
			add(id, run)
			needs_all[id] = true
		end
		-- Each opens a window.
		local function each(open)
			--: is(open, Function({ Thing }, {}))
			--: returns()
			if count_of(what) > MOST_WINDOWS then return say(("Can't open %d windows at once. Select at most %d items."):format(count_of(what), MOST_WINDOWS)) end
			for _, one in ipairs(what) do open(one) end
		end
		local travel, here = program.travel, own
		local tabbing = not inside and program.tabs or nil
		-- What is opened from here can go to its neighbors here: -> for(one): the stepping that goes along with that one. A folder gets none, as it's a place itself.
		local function steps_here()
			--: returns(Function({ Thing }, { Optional(neighbors.Stepping) }))
			local own_things = not is_self and view and view.things or nil
			local make = own_things and own_things.steps
			local steps = make and make() or nil
			return function(one) return not thing.find_part_of_type(types, one, KIND) and steps or nil end
		end
		-- Shows a place where the settings and the window say, as a folder that is opened from here.
		local function open_place(place)
			--: is(place, Thing)
			--: returns()
			local where = tabbing and tabbing.opens_in(place, false) or nil
			if travel and here and not inside and (not tabbing or where == "same_tab") and travel.navigate_into(place, here, where == "same_tab", nil, nil, false) then return end
			if here and tabbing and where == "new_tab" then return tabbing.open(place, here, nil) end
			program.open(place, nil)
		end
		if not is_self then add("open", now(function()
			-- What stands for a place, such as a drive, is opened as that place.
			local led, lead = #what == 1 and what[1] or nil, program.open_represented_folder
			if led and lead and lead(led, ask_secret, say, open_place) then return end
			local only, steps_for = #what == 1 and what[1], steps_here()
			local steps = only and steps_for(only) or nil
			local where = only and tabbing and tabbing.opens_in(only, false) or nil
			-- A file can turn out to be gone through like a folder (travel.into): then it goes on here, if folders do.
			local goes = not tabbing or where == "same_tab" or only and tabbing.opens_in(only, true) == "same_tab"
			if only and travel and here and not inside and goes and travel.navigate_into(only, here, where == "same_tab", steps, nil, where == "new_tab") then return end
			if only and here and tabbing and where == "new_tab" then return tabbing.open(only, here, steps) end
			each(function(one) program.open(one, steps_for(one)) end)
		end)) end
		-- Of anything in a list, not only of a file: which views a thing has is its Ways' to say.
		local views_of, only_one = program.views_of, #what == 1 and not is_self and what[1] or nil
		if views_of and only_one then
			local one = only_one
			-- how: nil: where "Open" opens it; "new_tab", "new_window": where the actions of those names do.
			local function open_in(id, how)
				--: is(id, String); is(how, Optional(String))
				--: returns()
				local where = how or tabbing and tabbing.opens_in(one, false) or nil
				-- Opened from the list like any other: with the list's stepping.
				local steps = steps_here()(one)
				-- In a view that is a place, such as the archive's, it goes on here, if folders do.
				local goes = not how and (not tabbing or where == "same_tab" or tabbing.opens_in(one, true) == "same_tab")
				if goes and travel and here and not inside and travel.navigate_into(one, here, where == "same_tab", steps, id, where == "new_tab") then return end
				if here and tabbing and where == "new_tab" and (not how or here.tab_here()) then return tabbing.open(one, here, steps, id) end
				local again = program.open_again
				if how == "new_window" and again then return again(one, own, steps, id) end
				program.open(one, steps, id)
			end
			add("open_as", function(context)
				views_of(one, function(ids, why, defaults)
					context.finish()
					local from, person = own, people.open_as
					if context.cancelable_operation.is_operation_canceled() or not from or not person then return end
					if #ids < 2 then return say(why ~= "" and why or "“" .. one.name .. "” has only one view.") end
					-- kind: what the views with a setting call the file's kind; "": they differ, as for a card in a JSON file.
					local kind = nil --: is(kind, Optional(String))
					for _, id in ipairs(ids) do
						local default = defaults[id]
						if default then kind = (kind == nil or kind == default.label) and default.label or "" end
					end
					local function nothing(words)
						--: is(words, String)
						--: returns(String)
						return "No results for “" .. words .. "”"
					end
					-- The views as lines, with a mark on the one that the settings open such files in. run_of(id): what a line does, or nil if it isn't listed.
					local function lines(words, run_of)
						--: is(words, String); is(run_of, Function({ String }, { Optional(Function({ Optional(String) }, {})) }))
						--: returns(List(palettes.PaletteItem))
						local out = {} --: is(out, List(palettes.PaletteItem))
						for _, id in ipairs(ids) do
							local label, default, run = people[id] and people[id].label or id, defaults[id], run_of(id)
							if run and finders.matches(label, words) then
								out[#out + 1] = { key = "view " .. id, label = label, get_thumbnail = function() return default and default.is_now and USUAL or NOT_USUAL end, run = function() run(nil) end, run_in_location = run }
							end
						end
						return out
					end
					local always = kind == nil and "" or kind == "" and "Always open files of this kind as…" or "Always open " .. kind .. " files as…"
					local function choose_default()
						--: returns()
						program.choose(from, { title = always, help = person.asks or "", nothing = nothing, ask = function(words, give)
							give(lines(words, function(id)
								local default = defaults[id]
								return default and function()
									default.set()
									say("“" .. (people[id] and people[id].label or id) .. "” is now the default for " .. default.label .. " files.")
								end
							end))
							return nil
						end })
					end
					program.choose(from, { title = person.label, help = person.asks or "", nothing = nothing, ask = function(words, give)
						local out = lines(words, function(id) return function(how) open_in(id, how) end end)
						if always ~= "" and finders.matches(always, words) then out[#out + 1] = { key = "always", label = always, is_last = true, run = choose_default } end
						give(out)
						return nil
					end })
				end)
			end)
		end
		if tabbing and here then
			local tabs = tabbing
			if here.tab_here() then add("open_in_new_tab", now(function()
				local steps_for = steps_here()
				each(function(one) tabs.open(one, here, steps_for(one)) end)
			end)) end
			for _, one in ipairs(tabs.actions(here)) do add(one.id, now(one.run)) end
		end
		if travel and here and not inside then
			local back, forward = travel.prepare_navigation_back(here), travel.forward(here)
			local field, revisit = is_self and here.text(), program.revisit_text
			if field and revisit then
				local files = program.files_at(here.resource.address, say)
				back, forward = revisit(field, files, false) or back, revisit(field, files, true) or forward
			end
			if back then add("go_back", now(back)) end
			if forward then add("go_forward", now(forward)) end
			local before, after = is_self and travel.prepare_navigation_to_neighbor(here, -1), is_self and travel.prepare_navigation_to_neighbor(here, 1)
			if before then add("previous_item", now(before)) end
			if after then add("next_item", now(after)) end
		end
		-- "Show in folder": of one thing that is somewhere else than in what this window shows, such as a search result, that thing; else of what the window shows. Nothing for what this window shows
		-- the contents of, as that is there already.
		if travel and not inside and own then
			local by, address_to_show_in_folder = own, find_address_to_show_in_parent_folder(what)
			if address_to_show_in_folder and travel.list_parent_folders(address_to_show_in_folder)[1] then
				out[#out + 1] = { id = "go_to_parent", required_parameters = {}, run = function(args, context)
					local open_destination = args.open_destination
					travel.show_in_parent_folder(by, address_to_show_in_folder, 1, type(open_destination) == "string" and open_destination or nil)
					context.finish()
				end }
			end
		end
		local open_again = program.open_again
		if open_again then add("open_again", now(function()
			local steps_for = steps_here()
			each(function(one) open_again(one, own, steps_for(one)) end)
		end)) end
		local compare, one_file, other_file = program.compare, what[1], what[2]
		if compare and #what == 2 and one_file and other_file and may_be_text(types, one_file) and may_be_text(types, other_file) then
			add("compare", now(function() compare(one_file, other_file, own) end))
		end
		local can_move = #what > 0
		for _, one in ipairs(what) do can_move = can_move and one.can.move_to == true and thing.split_entry_address(one.address) ~= nil end
		local function offer(verb)
			--: is(verb, String)
			local now_open = opened
			if not now_open then return end
			-- As the keys do: what is selected in the text comes before the file.
			local field = is_self and own and own.text()
			local text = field and field:copy_selection(verb == "take")
			if text then return now_open.copy(selections.create_text_source(text)) end
			local offered = offered_of(what, verb)
			if verb == "take" then
				local ended = program.cut_state.begin(what)
				offered.on_offer_ended = function() ended() end
			else program.cut_state.stop() end
			now_open.copy(offered)
			say((verb == "take" and "Cut: " or "Copied: ") .. (#what == 1 and what[1] and what[1].name or count_of(what) .. " items"))
		end
		add("copy", now(function() offer("copy") end))
		local download, are_files = program.download, #what > 0
		for _, one in ipairs(what) do are_files = are_files and thing.find_part_of_type(program.types, one, "files.file.File") ~= nil end
		if download and own and are_files then
			local by = own
			add_for_all("download", now(function() download(what, by) end))
		end
		local paths = {} --: is(paths, List(String))
		for _, one in ipairs(what) do paths[#paths + 1] = program.display_path_from_address(one.address) end
		local first_path = paths[1]
		if first_path and #paths == #what then
			add("copy_path", function(context)
				local now_open, many = opened, many_of(what)
				-- A draft has no path that another program should get (docs/capture.md).
				program.create_files_with_shown_content(what, true, function(created_paths)
					local all = {} --: is(all, List(String))
					for i = 1, many and many.count or 0 do
						local path = many and program.display_path_from_address(many.at(i))
						if path then all[#all + 1] = path end
					end
					if not many then for i, path in ipairs(paths) do all[i] = created_paths[i] or path end end
					if now_open then now_open.copy(selections.create_text_source(table.concat(all, "\n"))) end
					-- The control says so itself, and what is said would hide the name next to it.
					if context.trigger.input_surface == "control" then show_copied() else say("Copied: " .. (#paths == 1 and end_of(first_path) or count_of(what) .. " paths")) end
					context.finish()
				end)
			end)
			local share = program.share
			if share and own and #paths == 1 then
				local by = own
				add("share", now(function()
					program.create_files_with_shown_content(what, false, function(created_paths) share(created_paths[1] or first_path, by) end)
				end))
			end
			local only_one = #paths == 1 and what[1]
			local origin = only_one and program.origin_of and program.origin_of(only_one.address)
			if origin and only_one then
				local address, by, open_link, download_from = origin.address, own, program.open_link, program.download_from
				if open_link and origin.is_link then add("open_link", now(function() open_link(address, say) end)) end
				add("copy_link", now(function()
					if opened then opened.copy(selections.create_text_source(address)) end
					say("Copied: " .. address)
				end))
				local folder_at = thing.split_entry_address(only_one.address)
				if download_from and by and folder_at and (origin.is_link or origin.is_converted) then
					add(origin.is_link and "download_link" or "download_original", now(function() download_from(address, folder_at, by, is_self) end))
				end
			end
			local find_around, field = program.find_around, is_self and own and own.text()
			if find_around and field and own then
				local by, from, to = own, field.edited_text:selection()
				local text = to > from and to - from <= 200 and field.edited_text:get_text_range(from, to) or nil
				add("find_in_files", now(function() find_around(first_path, text and not text:find("[\r\n]") and text or nil, by) end))
			end
			local only = #what == 1 and what[1]
			local indexing = only and first_path and thing.find_part_of_type(program.types, only, KIND) and program.indexing_of(first_path, say)
			if indexing and indexing.can_add() then add("index_folder", now(indexing.add)) end
			if is_self then add("show_path", now(function() show_text(people.show_path and people.show_path.asks or "", first_path) end)) end
		end
		for _, by in ipairs(program.viewers) do
			local asked, fits, id = by.on_demand_options, #what > 0 and not as, by.id
			if asked then
				for _, one in ipairs(what) do fits = fits and thing.find_part_of_type(types, one, by.supported_type_name) ~= nil and asked.fits(one.name, one == mine and view_way and view_way.id or nil, one.address) end
				if fits then add(asked.action, now(function() each(function(one) program.open_as(one, id, own) end) end)) end
			end
		end
		local can_cut = program.can_cut
		local is_cuttable = can_cut ~= nil and #what > 0
		for _, one in ipairs(what) do is_cuttable = is_cuttable and can_cut ~= nil and can_cut(one) end
		if can_move or is_cuttable then add("take", now(function() offer("take") end)) end
		-- What is an archive by its name, as nobody wants each file read for a menu, or by what shows it.
		local unpack, are_archives = program.unpack, #what > 0
		for _, one in ipairs(what) do
			are_archives = are_archives and thing.find_part_of_type(types, one, "files.file.File") ~= nil and thing.split_entry_address(one.address) ~= nil and (kinds.category_id_from_file_name(one.name) == "archive" or one == mine and view_way ~= nil and view_way.id == "archive")
		end
		if unpack and are_archives then add("unpack", now(function() unpack(what, own, did) end)) end
		-- A file that has a disk in it, by its name.
		local mount_image, image = program.mount_image, #what == 1 and what[1] or nil
		local image_path = image and thing.find_part_of_type(types, image, "files.file.File") ~= nil and DISK_IMAGES[image.name:match("%.(%w+)$") or ""] and program.display_path_from_address(image.address) or nil
		if mount_image and image_path then add("mount_disk_image", now(function() mount_image(image_path, say, open_place) end)) end
		-- A new archive beside the first of them, of what is on a disk of this computer.
		local pack, first_one = program.pack, what[1]
		local beside_at = first_one and thing.split_entry_address(first_one.address)
		if pack and first_one and beside_at and #paths == #what then
			local choices, endings = {}, {} --: is(choices, List(invoking.ParameterChoice)); is(endings, Map(String, String))
			local formats = program.pack_formats
			for i, one in ipairs(formats and formats() or {}) do choices[i], endings[one.format_id] = { value = one.format_id, label = one.format_label, secondary_text = one.archive_extension }, one.archive_extension end
			-- One is called as it is, without what says its kind, and several as the folder that they're in.
			local _, around_name = thing.split_entry_address(beside_at)
			-- The title of a screenshot draft isn't a file's name, and ends with the time "18.45.40".
			local is_screenshot_title = program.is_draft(first_one.address) and first_one.name:find("%.%d+$") ~= nil
			if program.is_draft(first_one.address) then around_name = nil end
			local proposed = #what == 1 and ((is_screenshot_title or thing.find_part_of_type(types, first_one, KIND)) and first_one.name or first_one.name:match("^(.+)%.[^.]+$") or first_one.name) or around_name or ""
			if proposed == "" then proposed = "Archive" end
			out[#out + 1] = { id = "compress", required_parameters = {
				{ name = "format", value_type = "choice", label = "Archive format", choices = choices },
				{ name = "name", value_type = "text", get_initial_text = function(given)
					local format = given.format
					return proposed .. (type(format) == "string" and endings[format] or "")
				end },
			}, run = function(given, context)
				local format, name = given.format, given.name
				local ending = type(format) == "string" and endings[format] or nil
				if type(format) == "string" and type(name) == "string" and ending and name ~= "" then
					if name:find("/", 1, true) then say("A name can't contain “/”.") else
						pack(what, beside_at, (texts.lowercase_ascii(name) .. "/"):find(texts.lowercase_ascii(ending) .. "/", 1, true) and name or name .. ending, format, own, did)
					end
				end
				context.finish()
			end }
			needs_all.compress = true
		end
		-- What is in the trash can't go there again; an item of it can be put back, and the trash itself emptied.
		local trashing, by_own = program.trash, own
		local is_in_trash, can_put_back = false, trashing ~= nil and #what > 0
		for _, one in ipairs(what) do
			is_in_trash = is_in_trash or trashing ~= nil and trashing.is_in(one)
			can_put_back = can_put_back and trashing ~= nil and trashing.holds(one)
		end
		if can_move and not is_in_trash then
			add_for_all("remove", function(context) program.undoable_actions.remove(what, after(context)) end)
		end
		if trashing and by_own and can_put_back then add_for_all("put_back", now(function() trashing.put_back(what, by_own) end)) end
		if trashing and by_own and mine.address == trashing.at then add("empty_trash", now(function() trashing.empty(by_own) end)) end
		-- From a folder, the trash is gone to as another folder is, so that Back leads here again. From elsewhere it's the program's "trash", which opens it beside.
		local travel_there = program.travel
		local go_to_trash = trashing and by_own and travel_there and is_self and travel_there.prepare_navigation_to_address(trashing.at, trashing.title, by_own)
		if go_to_trash then add("trash", now(go_to_trash)) end
		local delete, can_delete = program.delete, #what > 0 and #paths == #what
		-- Links can't be moved yet, but they can be deleted.
		for _, one in ipairs(what) do can_delete = can_delete and (one.can.move_to == true or one.type_name == thing.LINK) and thing.split_entry_address(one.address) ~= nil end
		if delete and own and can_delete then
			local by = own
			add_for_all("delete_permanently", now(function() delete(what, by) end))
		end
		local given, here = clipboard(), place_among(what)
		if given and own and (is_self or here) then
			local to, window = own, opened
			-- Asked for again: chosen in the search, this window doesn't have the keyboard, and what it had been offered is no longer valid.
			add("put", now(function()
				if not window then return end
				window.read_clipboard(function(current)
					if current and program.find_accepted_media_type(current) then program.handle_drop_or_paste(current, here, to, nil) else say("Nothing to paste.") end
				end)
			end))
		end
		-- What is just being done with a tool isn't a step yet.
		local function put_away()
			if not editing then return end
			local tool = editing
			tool.cancel_current_operation()
			if not tool.is_active_after_undo then edit(false, nil) end
		end
		if step_of(false) then add("undo", now(function()
			put_away()
			local _, step = step_of(false)
			if step then step() end
		end)) end
		if step_of(true) then add("redo", now(function()
			put_away()
			local _, step = step_of(true)
			if step then step() end
		end)) end
		local open_history = program.open_history
		-- Of one thing in a list, the steps that name it; else those of what the window shows.
		if open_history then add("show_history", now(function() open_history(not is_self and #what == 1 and what[1] and what[1].name or mine.name) end)) end
		local lost = failed
		if lost then add("give_up_step", now(function()
			for _, list in ipairs({ done, undone }) do
				if list[#list] == lost then table.remove(list) end
			end
			failed = nil
			noted:record_change("done")
			if past then past.changed() end
			if own then program.save_state_immediately(own) end
		end)) end
		local ask, asked_in = is_self and not inside and program.find_external_question and program.find_external_question(mine.address) or nil, own
		if ask and ask.can_answer and asked_in then
			add(ask.is_new and "send_ask" or "accept_ask", now(function() ask.accept(asked_in) end))
			add(ask.is_new and "not_send_ask" or "give_up_ask", now(function() ask.give_up(asked_in) end))
		end
		if is_self and tools_here() then
			if editing then add("apply", now(function() edit(false, nil) end)) else add("edit", now(function() edit(true, nil) end)) end
			for _, tool in ipairs(tools_here() or {}) do if people[tool.id] and tool ~= editing then add(tool.id, now(function() edit(true, tool) end)) end end
			local in_hand, all_tools = editing, tools_here() or {}
			if in_hand and #all_tools > 1 then
				local function step(by)
					--: is(by, Number)
					--: returns(Function({ invoking.ActionContext }, {}))
					return now(function()
						local at = 1
						for i, tool in ipairs(all_tools) do if tool == in_hand then at = i end end
						edit(true, all_tools[(at - 1 + by) % #all_tools + 1])
					end)
				end
				add("next_tool", step(1))
				add("previous_tool", step(-1))
			end
		end
		local reload = is_self and view and view.reload or nil
		if reload then add("reload", now(function()
			say("Reloading…")
			reload(function(why) say(why or "Reloaded") end)
		end)) end
		if is_self then look_actions(add) end
		if is_self and opened then
			for _, tool in ipairs(opened.presentation_actions) do add(tool.id, function(context)
				local at = context.trigger.position_px
				tool.run(at and { x = at.x, y = at.y } or nil)
				context.finish()
			end) end
		end
		for _, one in ipairs(is_self and choosers_now() or {}) do
			add(one.id, now(function() if opened then opened.open_chooser(one.id) end end))
		end
		add("find", now(function() program.open_command_palette(own) end))
		local to_symbol = is_self and own and program.go_to_symbol and program.go_to_symbol(own)
		if to_symbol then add("go_to_symbol", now(to_symbol)) end
		local to_location = own and program.go_to_location and program.go_to_location(own)
		if to_location then add("go_to_location", now(to_location)) end
		for _, one in ipairs(own and program.place_actions and program.place_actions(own) or {}) do add(one.id, now(one.run)) end
		local switch, from = program.switch, own
		if switch and from then
			local to_any, to_same = switch(from, false), switch(from, true)
			if to_any then add("switch_window", now(to_any)) end
			if to_same then add("switch_same", now(to_same)) end

		end
		local restart = program.restart and program.restart()
		if restart then add("restart", now(restart)) end
		local last_closed = program.reopen_closed and program.reopen_closed()
		if last_closed then add("reopen_closed", now(last_closed.run)) end
		add("quit", now(program.quit))
		local fills = opened and opened.maximize
		if fills then add("maximize", now(fills)) end
		add("close", now(function() if own then own.close() end end))
		local zoom = is_self and view and view.zoom or nil
		if zoom then
			add("larger", now(function() zoom(1.25) end))
			add("smaller", now(function() zoom(0.8) end))
			add("reset_zoom", now(function() zoom(nil) end))
		end
		return out, needs_all
	end

	-- All that a person can do with these, by id, in which order, and which of it needs all of many things.
	local function actions_for(what)
		--: is(what, List(Thing))
		--: returns(Map(String, invoking.Action), List(String), Set(String))
		local out, order = {}, {}
		--: is(out, Map(String, invoking.Action)); is(order, List(String))
		local function add(all)
			--: is(all, List(invoking.Action))
			--: returns()
			for _, one in ipairs(all) do if people[one.id] and not out[one.id] then out[one.id], order[#order + 1] = one, one.id end end
		end
		if view and what[1] == mine then add(view.actions()) end
		local own_ones, needs_all = own_actions(what)
		add(own_ones)
		local mover = program.move
		local of_things = program.undoable_actions.actions_of(what, did, mover and own and function(all, folder_at, told) mover(all, folder_at, own, told) end or nil)
		for i, one in ipairs(of_things) do
			if not out[one.id] then needs_all[one.id] = true end
			-- A function that can't be taken back asks first, as "Delete permanently" does.
			local person = people[one.id]
			local question = person and person.question
			if person and question then
				of_things[i] = { id = one.id, required_parameters = one.required_parameters, run = function(args, context)
					local is_run, only = false, what[1]
					local named = #what == 1 and only and "“" .. only.name .. "”" or #what .. " items"
					local counts, more = person.question_counts, 0
					local counted = counts and counts.property
					for _, one_of in ipairs(counts and what or {}) do
						local properties = one_of.value.properties
						for _, own in ipairs(counts and properties ~= nil and values.is_list(properties) and values.expect_items(properties) or {}) do
							local fields = type(own) == "table" and own.discriminator == "object" and own.fields or nil
							local number = fields and fields.name == counted and fields.number
							if type(number) == "number" then more = more + number end
						end
					end
					if counts and more == 1 then named = named .. counts.one elseif counts and more > 1 then named = named .. (counts.many[1] or "") .. more .. (counts.many[2] or "") end
					program.confirm({ is_destructive = true, question = (question[1] or "") .. named .. (question[2] or ""), description = person.about or "", yes = (person.label:gsub("…$", "")), run = function()
						is_run = true
						one.run(args, context)
					end, closed = function() if not is_run then context.finish() end end })
				end }
			end
		end
		add(of_things)
		return out, order, needs_all
	end
	-- While a press is handled: what actions_for answered for these things. Several actions can be bound to one press, as to a step of the wheel, and each that isn't there asks for the same.
	-- It ends when one of them runs, as that can change what there is.
	--: PressedActions = { pressed_on = List(Thing), actions_there = Map(String, invoking.Action), offered_for_all = Set(String) }
	local is_pressed, answered = false, nil --: is(answered, Optional(PressedActions))
	local function actions_now(what)
		--: is(what, List(Thing))
		--: returns(Map(String, invoking.Action), Set(String))
		local known = answered
		local is_same = known ~= nil and #known.pressed_on == #what
		for i, one in ipairs(is_same and known and known.pressed_on or {}) do is_same = is_same and one == what[i] end
		if known and is_same then return known.actions_there, known.offered_for_all end
		local actions, _, needs_all = actions_for(what)
		if is_pressed then answered = { pressed_on = what, actions_there = actions, offered_for_all = needs_all } end
		return actions, needs_all
	end

	local function is_destructive(id)
		--: is(id, String)
		--: returns(Optional(Boolean))
		local person = people[id]
		return person and person.shows_danger
	end
	-- An action's label as this window words it: the view's own wording where it has one (way.View's label), else the usual one. Until the view is shown there is only the
	-- usual one: a view gets its own wording for what it builds when it is used (a chooser's choices), not for what it asks while it opens.
	local function word_action(id)
		--: is(id, String)
		--: returns(String)
		local person = people[id]
		local own_label = view and view.label
		return own_label and own_label(id) or person and person.label or id
	end
	local function label_of(id)
		--: is(id, String)
		--: returns(String)
		local label = word_action(id)
		-- What is taken back has to be seen before it is.
		local what = id == "undo" and step_of(false) or id == "redo" and step_of(true) or id == "give_up_step" and failed and "“" .. failed.text .. "”" or nil
		local last_closed = id == "reopen_closed" and program.reopen_closed and program.reopen_closed()
		if last_closed then what = "“" .. last_closed.name .. "”" end
		return what and label .. " " .. what or label
	end
	-- The sign that an action is known by. One that the view words itself has none: the sign belongs to the usual label.
	local function sign_of(id)
		--: is(id, String)
		--: returns(Optional(String))
		local person, own_label = people[id], view and view.label
		if own_label and own_label(id) then return nil end
		return person and person.sign
	end

	-- Which habits these belong to: those of what shows them, and those of all.
	local function contexts_of(what)
		--: is(what, List(Thing))
		--: returns(List(String), String)
		local one = what[1]
		-- A thing inside this one has the slots of its type where shipped has some, as a running app has other actions than a file.
		local id = what[1] == mine and view_way and view_way.id or one and thing.find_part_of_type(types, one, KIND) and what[1] == mine and "folder" or one and program.first_slots[one.type_name] and one.type_name or "thing"
		return { "type:" .. id, "everywhere" }, id
	end

	-- The action that led to the view that is shown. nil: it's the one it opened with.
	local shown_as = nil --: is(shown_as, Optional(String))
	local function is_view(id)
		--: is(id, String)
		--: returns(Boolean)
		local person = people[id]
		return person ~= nil and person.slot_group == "view"
	end
	-- Of the view that is shown.
	local own_control_rows, own_control_rows_view_id = nil, nil --: is(own_control_rows, Optional(window_control_rows.WindowControlRows)); is(own_control_rows_view_id, Optional(String))
	local function find_own_control_rows()
		--: returns(Optional(window_control_rows.WindowControlRows))
		local create_window_control_rows, now_way = program.create_window_control_rows, view_way
		if inside or not create_window_control_rows or not now_way then return nil end
		if own_control_rows_view_id ~= now_way.id then own_control_rows, own_control_rows_view_id = create_window_control_rows(now_way.id, function() return get_settings_subject(now_way.id) end), now_way.id end
		return own_control_rows
	end
	-- Of the folder that what is shown is in. A draft is in no folder of the person's.
	local function find_open_folder_address()
		--: returns(Optional(String))
		if program.is_draft(mine.address) then return nil end
		local folder_address = thing.split_entry_address(mine.address)
		return folder_address and thing.strip_version(folder_address) or nil
	end
	local run
	function run(id, what, trigger, more)
		--: is(id, String)
		--: is(what, List(Thing))
		--: is(trigger, invoking.ActionTrigger)
		--: is(more, Optional(invoking.ActionArguments))
		--: returns(Boolean)
		local actions, needs_all = actions_now(what)
		local action, many = actions[id], program.large_selections
		if not action then return false end
		answered = nil
		if not is_offering then end_offer() end
		if many and needs_all[id] and many.of(what) then
			if preparing then preparing() end
			local is_done, count = false, count_of(what)
			local stop = many.whole(what, function(all)
				is_done, preparing = true, nil
				say("")
				-- What was offered went by a few of them.
				if not run(id, all, trigger, more) then say("Not available for all selected items.") end
			end)
			if not is_done then
				preparing = stop
				say(("Preparing %d items…"):format(count))
			end
			return true
		end
		if not is_offering and not (people[id] and people[id].is_excluded_from_quick_access) then
			program.usage.record_use((contexts_of(what)), id, nil)
			local own_control_rows = what[1] == mine and find_own_control_rows()
			if own_control_rows then own_control_rows.create_window_action_use_recorder(find_open_folder_address).record_action_use(id) end
		end
		local all, given = {}, {}
		--: is(all, List(Json)); is(given, invoking.ActionArguments)
		for i, one in ipairs(what) do all[i] = one.address end
		for name, value in pairs(more or {}) do given[name] = value end
		given.what = { discriminator = "list", items = all }
		if is_view(id) and what[1] == mine then shown_as = id end
		invoke(action, given, trigger)
		return true
	end

	-- As pdog.viewer's Around has them.
	local function save_item_and_continue_window(new_item_content_request, on_changes_taken, on_save_finished)
		--: is(new_item_content_request, way.NewItemContentRequest); is(on_changes_taken, Function({ Boolean }, {})); is(on_save_finished, Function({}, {}))
		--: returns()
		local continue_window, asking_window = program.continue_window_with_saved_file, own
		if not continue_window or not asking_window then
			say("Not saved: this window can't save a copy.")
			return on_save_finished()
		end
		program.new_item_saving.save_new_item({ save_requesting_window = save_requesting_window, new_item_content_request = new_item_content_request, on_save_abandoned = on_save_finished,
			on_file_written = function(saved_address) continue_window(asking_window, saved_address, on_changes_taken, on_save_finished) end })
	end
	local function save_item_into_folder(new_item_content_request, on_save_finished)
		--: is(new_item_content_request, way.NewItemContentRequest); is(on_save_finished, Function({}, {}))
		--: returns()
		program.new_item_saving.save_new_item({ save_requesting_window = save_requesting_window, new_item_content_request = new_item_content_request, on_save_abandoned = on_save_finished,
			on_file_written = function(_, creation_change)
				local finish_adding = program.finish_adding_saved_file
				if finish_adding then finish_adding(own, creation_change, new_item_content_request.chosen_location.new_item_folder_address) end
				on_save_finished()
			end })
	end

	-- The action is already asking for the name, but the folder keeps the keyboard, so that everything else can be done as if it weren't.
	offer_name = function(name)
		--: is(name, String)
		--: returns()
		if not program.bindings.first_key_by_command_id["begin rename"] then return end
		local tries, last = 0, nil --: is(last, Optional(pressing.Box))
		local function look()
			local window, own_things = opened, view and view.things
			local all = own_things and own_things.list_selected_resources() or {}
			local one = all[1]
			if not window or not own_things or typed or #all ~= 1 or not one or one.name ~= name then return end
			local box, before = window.box(function(path)
				local there = own_things.at({ path })
				return there ~= nil and there.address == one.address
			end), last
			tries = tries + 1
			-- It's drawn first, and can still be scrolled into view.
			if box and before and box.x == before.x and box.y == before.y then
				is_offering = true
				run("rename", { one }, { input_surface = "key", position_px = nil }, nil)
				is_offering = false
			elseif tries < OFFER_TRIES then
				last = box
				kept:get_timer_queue():schedule_after(OFFER_MS, look)
			end
		end
		look()
	end

	-- What is meant ---------------------------------------------------------------------------------------------

	-- What lies there: a thing in this one, which is then chosen, or this one itself.
	local function what_at(paths)
		--: is(paths, List(String))
		--: returns(List(Thing))
		local own_things = view and view.things
		local one = own_things and own_things.at(paths)
		if not one or not own_things then return { mine } end
		local all = own_things.list_selected_resources()
		if many_of(all) and own_things.has(one) then return all end
		for _, each in ipairs(all) do if each.address == one.address then return all end end
		own_things.choose(one)
		return { one }
	end
	local function meant(event, id)
		--: is(event, bindings.CommandEvent)
		--: is(id, Optional(String))
		--: returns(List(Thing))
		local x, y, now_open = event.pointer_x, event.pointer_y, opened
		local person = id and people[id]
		if event.control_id or person and person.is_here then return { mine } end
		if x and y and now_open then return what_at(now_open.list_element_paths_at(x, y)) end
		local all = chosen()
		-- With things selected that are in what is shown, "Show in folder" is about what is shown, as Alt+Up is in file managers.
		if id == "go_to_parent" and not find_address_to_show_in_parent_folder(all) then return { mine } end
		if #all > 0 then return all end
		if view and view.things and person and person.only_chosen then return {} end
		return { mine }
	end

	-- Which action is in which slot of the marking menu.
	local function in_slots(what, order)
		--: is(what, List(Thing)); is(order, List(String))
		--: returns(Map(Number, String))
		local contexts, id = contexts_of(what)
		local initial = {} --: is(initial, Map(Number, String))
		for slot, one in ipairs(program.first_slots[id] or program.first_slots[""] or {}) do initial[slot] = one end
		return program.slots.assign_slots(contexts, order, initial)
	end
	local function is_here(id)
		--: is(id, String)
		--: returns(Boolean)
		local person = people[id]
		return person ~= nil and person.is_here == true
	end
	-- What is chosen in it, or else the thing itself.
	local function picked()
		--: returns(List(Thing))
		local all = chosen()
		return #all > 0 and all or { mine }
	end
	-- All that can be done now: with what is chosen, and with the window.
	local function offered_now()
		--: returns(List(Offered))
		local out, known = {}, {} --: is(out, List(Offered)); is(known, Set(String))
		local function add(what, wants_here)
			--: is(what, List(Thing)); is(wants_here, Boolean)
			--: returns()
			local _, order = actions_for(what)
			for _, id in ipairs(order) do
				-- "go_to_parent" is about the selected thing where that is elsewhere, and else about what the window shows.
				if known[id] or is_here(id) ~= wants_here and not (wants_here and id == "go_to_parent") then continue end
				known[id] = true
				out[#out + 1] = { id = id, what = what }
			end
		end
		add(picked(), false)
		add({ mine }, true)
		return out
	end

	-- Each view offers all others, so the next one is the first after it that is offered.
	local function next_view()
		--: returns(Optional(String))
		local actions, offers, at = actions_for({ mine }), program.buttons.offers, 0
		-- If it's still offered, going there was refused.
		for i, id in ipairs(offers) do if id == shown_as and not actions[id] then at = i end end
		for i = 1, #offers do
			local id = offers[(at + i - 1) % #offers + 1]
			if id and is_view(id) and actions[id] then return id end
		end
		return nil
	end
	local function key_of(id)
		--: is(id, String)
		--: returns(Optional(String))
		local is_in_text = view ~= nil and view.text ~= nil and view.text() ~= nil
		local own = bindings.find_command_key_label(program.bindings, id, is_in_text)
		if not own and is_view(id) and id == next_view() then return bindings.find_command_key_label(program.bindings, "next view", is_in_text) end
		return own
	end
	local function open_menu(event)
		--: is(event, bindings.CommandEvent)
		--: returns(Boolean)
		local window = opened
		if not window or typed then return false end
		local what, point = meant(event, nil), view and view.point
		if point and what[1] == mine and event.pointer_x and event.pointer_y and not event.control_id then point(window.box, event.pointer_x, event.pointer_y) end
		local actions, order = actions_for(what)
		local contexts, items = contexts_of(what), {} --: is(items, Map(Number, markings.MarkingMenuItem))
		local arranged = in_slots(what, order)
		for slot, one in pairs(arranged) do if actions[one] then items[slot] = { id = one, label = label_of(one), icon_name = sign_of(one), shortcut_text = key_of(one), is_destructive = is_destructive(one) } end end
		local others = {} --: is(others, List(markings.MarkingMenuItem))
		local is_in_slot = {} --: is(is_in_slot, Set(String))
		for _, one in pairs(items) do is_in_slot[one.id] = true end
		for _, one in ipairs(order) do if not is_in_slot[one] then others[#others + 1] = { id = one, label = label_of(one), icon_name = sign_of(one), shortcut_text = key_of(one), is_destructive = is_destructive(one) } end end
		local w, h = window.size()
		local x, y = event.pointer_x or w / 2, event.pointer_y or h / 2
		window.open_menu(x, y, event.is_button_pressed, items, others, function(how, chosen_id, slot)
			if how == "place" then return program.slots.place_action(contexts[1] or "", chosen_id, slot) end
			run(chosen_id, what, { input_surface = "menu", position_px = { x = x, y = y } }, nil)
		end)
		return true
	end
	-- What can be done with what is chosen in the view, for whoever shows it beside the view (presentation.Beside): the actions that the menu has for it, in the menu's order.
	local for_chosen = { actions = function()
		local own_things = view and view.things
		local what, out = own_things and own_things.list_selected_resources() or {}, {} --: is(out, List(presentations.Offer))
		if #what == 0 then return out end
		local actions, order = actions_for(what)
		for _, id in ipairs(order) do
			if actions[id] and not is_here(id) then out[#out + 1] = { id = id, label = label_of(id), is_destructive = is_destructive(id) == true } end
		end
		return out
	end, run = function(id)
		local own_things = view and view.things
		local what = own_things and own_things.list_selected_resources() or {}
		if #what > 0 then run(id, what, { input_surface = "control", position_px = nil }, nil) end
	end } --: is(for_chosen, { actions = Function({}, { List(presentations.Offer) }), run = Function({ String }, {}) })

	-- Whatever can be bound: the actions, and what only a window has.
	local function commands()
		--: returns(bindings.Commands)
		local out = {} --: is(out, bindings.Commands)
		for id in pairs(people) do
			out[id] = { run = function(event)
				local what = meant(event, id)
				return #what > 0 and run(id, what, { input_surface = event.control_id and "control" or "key", position_px = nil }, nil)
			end }
		end
		-- An action that the settings bind with its arguments runs with them, on what the action alone would run on.
		for _, there in pairs(program.bindings.bindings_by_input) do
			for _, one in ipairs(there) do
				local id, args = one.command_id, one.arguments
				if not id or not args or out[one.id] or not people[id] then continue end
				out[one.id] = { run = function(event)
					local what = meant(event, id)
					return #what > 0 and run(id, what, { input_surface = event.control_id and "control" or "key", position_px = nil }, args)
				end }
			end
		end
		-- What a key does while it's held is the view's, as what a drag does (Around.drag_of).
		for id in pairs(program.bindings.active_while_pressed_command_ids) do
			-- An action whose key can be held also runs once, where something other than a key runs it.
			local action = out[id]
			out[id] = { run = function(event)
				local hold, is_down, input = view and view.hold, event.is_down, event.pointer_input
				if is_down == nil and action then return action.run(event) end
				-- Whatever can be moved in the window pans with this key, unless the view has its own way.
				if id == "pan view" and is_down ~= nil and not typed then
					local is_used = hold ~= nil and hold(id, is_down, input)
					local pan = opened and opened.pan
					if pan and not (is_down and is_used) then is_used = pan(is_down) or is_used end
					return is_used
				end
				-- The key of a pointer input also counts while a tool is in the hand, which had the key before the bindings.
				if not hold or is_down == nil or is_down and (typed or editing and not event.pointer_input) then return false end
				return hold(id, is_down, event.pointer_input)
			end }
		end
		out.menu = { run = function(event)
			end_offer()
			return open_menu(event)
		end }
		out["begin rename"] = { run = function(event)
			local now, text, press = typed, event.text, event.input
			if not now or not now.is_offered then return false end
			now.is_offered = false
			local field = now.field
			local whole = field:get_text()
			local stem = whole:match("^(.+)%.[^.]+$") or whole
			if text then
				field:update_text(text .. (whole:match("^.+(%.[^.]+)$") or ""))
				field:select(texts.utf8_byte_count(text), texts.utf8_byte_count(text))
			-- As in a field in which this is selected.
			elseif press == "left" or press == "home" then field:select(0, 0)
			elseif press == "right" then field:select(texts.utf8_byte_count(stem), texts.utf8_byte_count(stem))
			elseif press == "end" then field:select(texts.utf8_byte_count(whole), texts.utf8_byte_count(whole)) end
			field:request_focus()
			noted:record_change("typed")
			return true
		end }
		out.cancel = { run = function(event)
			if work.cancel_latest() then return true end
			if preparing then
				preparing()
				preparing = nil
				say("")
				return true
			end
			local stop = stepping and stepping.stop
			if stop then
				stop()
				return true
			end
			local mine_now = own
			if mine_now and program.stop_copying(mine_now) then return true end
			if editing then
				if editing.yields_escape and not event.is_fallback_pass then return false end
				if not editing.cancel_current_operation() then edit(false, nil) end
				return true
			end
			if program.pending_folder_pick then
				program.pending_folder_pick.got(nil)
				return true
			end
			local open_save_prompt = program.save_prompt_host.find_open_text_prompt()
			if open_save_prompt then
				open_save_prompt.cancel_prompt()
				return true
			end
			local was_cut = program.cut_state.stop()
			if was_cut then
				-- What isn't shown as cut any more must not be moved by pasting it.
				if opened then opened.copy((program.offer(was_cut, "copy"))) end
				say("Cut canceled")
				return true
			end
			local cancel = view and view.cancel
			if cancel and cancel() then return true end
			return opened ~= nil and opened.hide_controls()
		end }
		out.carry = { run = function(event)
			return opened ~= nil and opened.drag(offered_of(meant(event, nil), "carry"), event.control_id)
		end }
		out["move window"] = { run = function() return opened ~= nil and opened.move() end }
		-- What isn't a text, pasted while one is being typed: that is nothing for the text.
		out["put beside"] = { run = function()
			local given, to = clipboard(), own
			if not given or not to or selections.find_text_type(given.media_types) then return false end
			program.handle_drop_or_paste(given, nil, to, nil)
			return true
		end }
		out["say how to edit"] = { run = function()
			local tools, get = tools_here(), view and view.text
			local field = get and get()
			if not field or field:is_editable() then return false end
			local key = key_of("edit")
			say(not tools and "This file is read-only" or key and "View only. Press " .. key .. " to edit." or "View only. Choose “" .. label_of("edit") .. "” to edit.")
			return true
		end }
		out["next view"] = { run = function()
			local id = next_view()
			return id ~= nil and run(id, { mine }, { input_surface = "key", position_px = nil }, nil)
		end }
		for id, action in pairs({ ["previous item by arrow"] = "previous_item", ["next item by arrow"] = "next_item" }) do
			out[id] = { run = function()
				local here = own
				if not here or here.text() then return false end
				return run(action, { mine }, { input_surface = "key", position_px = nil }, nil)
			end }
		end
		out["say nothing to save"] = { run = function()
			local unsaved = view and view.unsaved
			if not unsaved or unsaved() or actions_for({ mine }).save then return false end
			say("No changes to save")
			return true
		end }
		out.apply = { run = function()
			if not editing then return false end
			edit(false, nil)
			return true
		end }
		return out
	end
	local function press(name, is_in_text, event)
		--: is(name, String); is(is_in_text, Boolean); is(event, bindings.CommandEvent)
		--: returns(Boolean)
		local tool = editing
		if tool and tool.press and not is_in_text and tool.press(name) then return true end
		-- It means something in a list, and elsewhere the middle button does other things.
		if name == "item:middle" and meant(event, nil)[1] == mine then return false end
		is_pressed, answered = true, nil
		local is_used = bindings.run_bound_command(program.bindings, commands(), "thing", name, is_in_text, event)
		is_pressed, answered = false, nil
		return is_used
	end

	-- What is said and asked beside it ----------------------------------------------------------------------------------------

	local function says_now()
		--: returns(Optional(String))
		noted:record_read("editing")
		noted:record_read("refused")
		if editing and editing.usage_hint ~= "" then return editing.usage_hint end
		noted:record_read("saving")
		local now = view
		if not now then return refused end
		if is_saving then return "Saving…" end
		local says, unsaved = now.get_status_message, now.unsaved
		return says and says() or refused or unsaved and unsaved() and "Unsaved changes" or nil
	end
	-- For example "6000 × 4000 · 7.3 MB".
	local function about_now()
		--: returns(Optional(String))
		local out, now = {}, view --: is(out, List(String))
		local about = now and now.about and now.about() or nil
		if about then out[1] = about end
		for _, part in ipairs(arranging.columns) do
			-- The size is that of the file, not of what is to be saved.
			local text = part.id == "size" and not (now and now.unsaved and now.unsaved()) and arranging.text(arranging.FOLDER, part, arranging.supply(listed.snapshot_from_items({ mine })), mine.name, program.format_property, nil) or ""
			if text ~= "" then out[#out + 1] = text end
		end
		return out[1] and table.concat(out, " · ") or nil
	end
	-- The rows of buttons, and the menu with everything (pdog.default_configuration, `beside`).
	local function add_buttons(out)
		--: is(out, List(presentations.Control))
		--: returns()
		local function button(id, is_on)
			--: is(id, String); is(is_on, Optional(Boolean))
			--: returns(rows.ButtonDescription)
			return { id = id, label = label_of(id), icon_name = sign_of(id), description = people[id] and people[id].about, shortcut_text = key_of(id), is_checked = is_on, is_destructive = is_destructive(id) }
		end
		local function press_one(id)
			--: is(id, String)
			--: returns()
			local what = picked()
			if is_here(id) or id == "go_to_parent" and not find_address_to_show_in_parent_folder(what) then what = { mine } end
			run(id, what, { input_surface = "control", position_px = nil }, nil)
		end
		local function add(id, label, is_kept, list, is_cut)
			--: is(id, String); is(label, String); is(is_kept, Boolean); is(list, Function({}, { List(rows.ButtonDescription) })); is(is_cut, Optional(Boolean))
			--: returns()
			out[#out + 1] = { is_cut = is_cut, id = id, label = label, lines = {}, is_kept = is_kept, buttons = list, run = press_one }
		end
		noted:record_read("editing")
		local now_view, is_unsaved = view, view and view.unsaved and view.unsaved() or false
		if now_view and editing then
			add("tools", "Tools", true, function()
				local all = {} --: is(all, List(rows.ButtonDescription))
				for _, tool in ipairs(now_view.tools or {}) do
					if people[tool.id] then all[#all + 1] = button(tool.id, tool == editing) end
				end
				all[#all + 1] = button("apply", nil)
				return all
			end)
		end
		if is_unsaved then
			add("changes", "Unsaved changes", true, function()
				noted:record_read("done")
				local actions, all = actions_for({ mine }), {} --: is(all, List(rows.ButtonDescription))
				for _, id in ipairs(program.buttons.changes) do if actions[id] then all[#all + 1] = button(id, nil) end end
				return all
			end)
		end
		-- What has a control of its own here.
		local has_own = { apply = editing ~= nil } --: is(has_own, Map(String, Boolean))
		for _, one in ipairs(out) do
			has_own[one.id] = true
			for _, part in ipairs(one.toolbar and one.toolbar.list_items() or {}) do has_own[part.id] = true end
			if one.id ~= "name" then for _, each in ipairs(program.bindings.bindings_by_input["thing " .. (one.id:match("^%a+") or "") .. ":click"] or {}) do has_own[each.id] = true end end
		end
		if is_unsaved then for _, id in ipairs(program.buttons.changes) do has_own[id] = true end end
		local own_control_rows = find_own_control_rows()
		if own_control_rows then
			-- The button that opens everything, those of the tools, and those that viewers add for an action.
			-- "Done editing" ("apply") is with the tools, and only there in edit mode.
			local has_other_button_by_action_id = { all_actions = true, apply = true } --: is(has_other_button_by_action_id, Map(String, Boolean))
			if now_view and editing then for _, tool in ipairs(now_view.tools or {}) do has_other_button_by_action_id[tool.id] = true end end
			for _, by in ipairs(program.viewers or {}) do
				local asked = by.on_demand_options
				if asked and asked.control and has_own[asked.control] then has_other_button_by_action_id[asked.action] = true end
			end
			out[#out + 1] = { id = "actions", label = "Actions", lines = {}, is_kept = false, run = press_one, control_rows_of_window = { window_control_rows = own_control_rows, show_control_row_error = say, read_open_folder_address = find_open_folder_address, is_window_content_being_edited = now_view ~= nil and editing ~= nil, has_window_button_outside_control_rows = function(action_id) return has_own[action_id] == true or has_other_button_by_action_id[action_id] == true end, describe_action_buttons = function()
				noted:record_read("done")
				local actions = actions_for({ mine })
				return function(action_id)
					if not people[action_id] then return nil end
					local button_description = button(action_id, nil)
					button_description.is_button_disabled = actions[action_id] == nil
					return button_description
				end
			end } }
		else add("actions", "Actions", false, function()
			noted:record_read("done")
			local what, all = picked(), {} --: is(all, List(rows.ButtonDescription))
			local actions, order = actions_for(what)
			-- Next to a folder, "Move to trash" would look as if it meant what is in it.
			local is_all = now_view ~= nil and now_view.things ~= nil and what[1] == mine
			local is_shown = {} --: is(is_shown, Map(String, Boolean))
			local function is_left_out(id)
				--: is(id, String)
				--: returns(Boolean)
				local person = people[id]
				return not actions[id] or has_own[id] == true or is_shown[id] == true or is_all and person ~= nil and person.only_chosen == true
			end
			for _, id in ipairs(program.buttons.offers) do
				if not is_left_out(id) then all[#all + 1], is_shown[id] = button(id, nil), true end
			end
			for _, id in ipairs(offered.list_most_used_actions(in_slots(what, order), is_left_out, program.buttons.max_button_count)) do all[#all + 1] = button(id, nil) end
			return all
		end, true) end
		local everything = { id = "more", label = people.all_actions and people.all_actions.label or "", is_icon_only = true, get_value_text = function() return nil end, is_always_visible = function() return false end, list_groups = function()
			local ids = {} --: is(ids, List(String))
			for i, one in ipairs(offered_now()) do ids[i] = one.id end
			return offered.groups(ids, program.buttons.groups, function(id) return { id = id, label = label_of(id), icon_name = sign_of(id), secondary_text = key_of(id), is_checked = false, is_destructive = is_destructive(id) } end)
		end, select_choice = press_one } --: is(everything, choosers.Chooser)
		out[#out + 1] = { id = "more", label = everything.label, sign = sign_of("all_actions"), lines = {}, is_kept = false, chooser = everything }
	end

	-- The controls for going to the neighbors of the thing, for the stepping that they were made for; items_end: what ends listening to it.
	local items_of, items_bar, items_end = nil, nil, nil --: is(items_of, Optional(neighbors.Stepping)); is(items_bar, Optional(toolbars.Toolbar)); is(items_end, Optional(Function({}, {})))
	-- Set from when a folder is dragged out of this window's path until that drag ends: a drop on this window does nothing.
	local is_dragging_folder_out_of_own_path = false
	-- A folder that is dragged out of the path is to be seen or handed to something, not moved: other programs aren't offered a move, a list of files takes it only with Ctrl or Shift
	-- (pdog.drop_actions), and let go on the desktop it opens there.
	local function drag_folder_out_of_path(folder, control_id)
		--: is(folder, ParentFolder); is(control_id, String)
		--: returns()
		local window, by, tabbing = opened, own, program.tabs
		if not window then return end
		local one = { address = folder.parent_folder_address, versioned_address = folder.parent_folder_address, type_name = "folders.folder.Subfolder", name = folder.parent_folder_name, value = {}, can = {} } --: is(one, Thing)
		local offered = program.offer({ one }, "carry")
		local media_types = { handed.DRAGGED_OUT_OF_FOLDER_PATH } --: is(media_types, List(String))
		for _, media_type in ipairs(offered.media_types) do media_types[#media_types + 1] = media_type end
		is_dragging_folder_out_of_own_path = true
		local dragged = { media_types = media_types, media_types_to_store = offered.media_types_to_store, allows_move = false, provide_data = offered.provide_data } --: is(dragged, selections.DataSource)
		dragged.on_offer_ended = function(end_reason)
			is_dragging_folder_out_of_own_path = false
			program.drop_actions.on_drag_from_this_program_ended()
			if end_reason == "dropped outside" and tabbing and by then tabbing.let_go(by, dragged) end
		end
		if not window.drag(dragged, control_id) then is_dragging_folder_out_of_own_path = false end
	end
	local function controls()
		--: returns(List(presentations.Control))
		for _, what in ipairs({ "name", "said", "typed", "copied", "dropping", "ask" }) do noted:record_read(what) end
		local out, says_place, now = {}, program.says_of(mine.address), typed --: is(out, List(presentations.Control))
		local folder = thing.find_part_of_type(types, mine, KIND)
		local into = folder and folder.versioned_address
		local save_prompt_control = not now and save_prompt_view.build_prompt_control(type(into) == "string" and into or nil) or nil
		if save_prompt_control then
			out[#out + 1] = save_prompt_control
		elseif now then
			if now.is_offered and get_shown_message() ~= "" then out[#out + 1] = { id = "said", label = get_shown_message(), lines = {}, is_kept = true } end
			out[#out + 1] = { id = "typed", offer_ends = now.is_offered and end_offer or nil, label = now.label, lines = {}, is_kept = true, at = now.at, is_wide = now.is_wide, field = now.field, on_editing_finished = function(text)
				--: is(text, Optional(String))
				typed = nil
				noted:record_change("typed")
				now.got(text)
			end }
		elseif dropping ~= "" then out[#out + 1] = { id = "said", label = dropping, lines = {}, is_kept = true }
		elseif get_shown_message() ~= "" then out[#out + 1] = { id = "said", label = get_shown_message(), lines = {}, is_kept = true }
		elseif mine.name ~= "" then
			local says, path = says_now(), program.display_path_from_address(mine.address)
			local lines = {} --: is(lines, List(String))
			if says_place then lines[#lines + 1] = says_place end
			if program.cut_state.has(mine.address) then lines[#lines + 1] = "Cut" end
			if says then lines[#lines + 1] = says end
			local is_kept, tells = #lines > 0, view and (not editing or editing.usage_hint == "") and view.notes
			if tells then
				local notes, stays = tells()
				if notes then lines[#lines + 1], is_kept = notes, is_kept or stays end
			end
			-- The folders above, for the path at the name, from the top down. They're listed only once the path is shown.
			local travel_above, shown_by, address_to_show_in_folder = not inside and program.travel or nil, own, mine.address
			local list_parent_folder_links = travel_above and shown_by and not program.is_draft(address_to_show_in_folder) and function()
				--: returns(List(presentations.ParentFolderLink))
				local folders_above, links = travel_above.list_parent_folders(address_to_show_in_folder), {} --: is(links, List(presentations.ParentFolderLink))
				for levels_up = #folders_above, 1, -1 do
					local folder = folders_above[levels_up]
					if not folder then continue end
					links[#links + 1] = { linked_folder_name = folder.parent_folder_name, show_linked_folder = function(open_destination)
						--: is(open_destination, Optional(String))
						--: returns()
						travel_above.show_in_parent_folder(shown_by, address_to_show_in_folder, levels_up, open_destination)
					end, drag_linked_folder = function(control_id)
						--: is(control_id, String)
						--: returns()
						drag_folder_out_of_path(folder, control_id)
					end }
				end
				return links
			end or nil
			out[#out + 1] = { id = "name", label = title_of(mine.name), lines = lines, more = path and end_of(path), about = about_now(), is_kept = is_kept, list_parent_folder_links = list_parent_folder_links }
		end
		local named, path = out[#out], program.display_path_from_address(mine.address)
		-- What another program asks about it stays in sight for as long as it's open, and says so when nobody waits any more.
		local ask = not as and not inside and program.find_external_question and program.find_external_question(mine.address) or nil
		if ask then
			local question = ask.question
			out[#out + 1] = { id = "ask", label = ask.says, lines = question and { question } or {}, is_kept = true, buttons = function()
				local all = {} --: is(all, List(rows.ButtonDescription))
				local yes, no = ask.is_new and "send_ask" or "accept_ask", ask.is_new and "not_send_ask" or "give_up_ask"
				if ask.can_answer then all[1], all[2] = { id = yes, label = label_of(yes), shortcut_text = key_of(yes) }, { id = no, label = label_of(no), shortcut_text = key_of(no) } end
				return all
			end, run = function(id) run(id, { mine }, { input_surface = "control", position_px = nil }, nil) end }
		end
		if not as and not inside and program.loses and program.loses() then out[#out + 1] = { id = "loses", label = M.LOSES, lines = {}, is_kept = true } end
		if path then
			local copies = people.copy_path and people.copy_path.label or ""
			out[#out + 1] = { id = "copy_path", label = is_copied and "Copied" or copies, lines = {}, is_done = is_copied, is_kept = is_copied or named ~= nil and named.id == "name" and named.is_kept }
		end
		for _, by in ipairs(not as and program.viewers or {}) do
			local asked = by.on_demand_options
			local id = asked and asked.control
			if asked and id and thing.find_part_of_type(types, mine, by.supported_type_name) and asked.fits(mine.name, view_way and view_way.id or nil, mine.address) then
				local person = people[asked.action]
				out[#out + 1] = { id = id, label = person and person.label or "", lines = {}, is_kept = false }
			end
		end
		for _, one in ipairs(choosers_now()) do
			out[#out + 1] = { id = one.id, label = one.label, sign = sign_of(one.id), lines = {}, is_kept = one.is_always_visible(), chooser = one }
		end
		for _, one in ipairs(view and view.toolbars and view.toolbars() or {}) do
			out[#out + 1] = { id = one.id, label = one.label, lines = {}, is_kept = false, toolbar = one, run = function(id) run(id, { mine }, { input_surface = "control", position_px = nil }, nil) end }
		end
		local travel = not inside and program.travel
		local shown_by = own
		local steps = travel and shown_by and shown_by.again_here() and shown_by.steps or nil
		if steps ~= items_of then
			if items_end then items_end() end
			items_of, items_bar, items_end = steps, nil, nil
			if steps and travel then
				items_bar = neighbors.toolbar(steps, label_of, key_of, function()
					local here = own
					return here and travel.get_current_entry(here) or { at = mine.address, name = mine.name }
				end, function(to)
					local here = own
					if here then travel.show_neighbor(here, to) end
				end, function() noted:record_change("name") end, function() return find_own_control_rows() == nil end)
				local follow = steps.follow
				local stop = follow and follow(function() noted:record_change("name") end)
				if stop then items_end, stops[#stops + 1] = stop, stop end
			end
		end
		if items_bar then out[#out + 1] = { id = items_bar.id, label = items_bar.label, lines = {}, is_kept = false, toolbar = items_bar, run = function(id) run(id, { mine }, { input_surface = "control", position_px = nil }, nil) end } end
		out[#out + 1] = { id = "handle", label = mine.name, lines = {}, is_kept = false }
		local tabbing = not inside and program.tabs
		local tabs = tabbing and own and tabbing.list(own)
		if tabs then out[#out + 1] = { id = "tabs", label = "Tabs", lines = {}, is_kept = true, tabs = tabs } end
		add_buttons(out)
		-- In edit mode, all of them stay wherever the pointer is: one that went away would move others.
		if view and editing then for _, one in ipairs(out) do one.is_kept = true end end
		local hides, left = seen_now().hides, {} --: is(left, List(presentations.Control))
		for _, one in ipairs(out) do if not hides(one.id) or one.id == "said" or one.id == "typed" or one.id == "ask" or one.id == "loses" or one.id == "more" and program.buttons.keeps_more then left[#left + 1] = one end end
		return left
	end

	-- The window ------------------------------------------------------------------------------------------------------

	-- Which one is seen here: asked for again whenever something else is shown, as whatever is done is done to that one.
	local reads = false
	-- hear: gets the result of writing the file -> what is to be told instead. Until then it says that it's being saved, if that takes longer.
	local function told_saving(hear)
		--: is(hear, results.ResultCallback(Boolean))
		--: returns(results.ResultCallback(Boolean))
		local is_ended = false
		kept:get_timer_queue():schedule_after(SAVING_MS, function()
			if is_ended then return end
			is_saving = true
			noted:record_change("saving")
		end)
		return function(result)
			is_ended = true
			if is_saving then
				is_saving = false
				noted:record_change("saving")
			end
			hear(result)
		end
	end
	local function see_again()
		local own_thing = mine
		reach.find_resource(own_thing.address, function(found)
			if found.discriminator ~= "done" then return end
			local one = thing.read(types, found.value.type_name, found.value.value)
			if one then own_thing.versioned_address, own_thing.value = found.value.address, one.value end
		end)
	end

	-- What the search window lists for this window: all that can be done now.
	local function palette_items()
		--: returns(List(palettes.PaletteItem))
		local all, scores, out = offered_now(), {}, {} --: is(scores, Map(String, Number)); is(out, List(palettes.PaletteItem))
		-- What is done often comes first, and else the order stays.
		for i, one in ipairs(all) do scores[one.id] = program.usage.estimate_usage_share((contexts_of(one.what)), one.id) - i * 1e-6 end
		table.sort(all, function(a, b) return (scores[a.id] or 0) > (scores[b.id] or 0) end)
		for _, each in ipairs(all) do
			local id, what = each.id, each.what
			if id == "find" then continue end
			local one = what[1]
			-- Ctrl+Enter and Shift+Enter, as on anything else that opens somewhere.
			local run_in_location = id == "go_to_parent" and function(open_destination)
				--: is(open_destination, String)
				--: returns()
				run(id, what, { input_surface = "palette", position_px = nil }, { open_destination = open_destination })
			end or nil
			out[#out + 1] = { run_in_location = run_in_location, key = "do " .. id, is_destructive = is_destructive(id), is_last = people[id] and people[id].is_last, label = label_of(id), alternative_palette_item_names = people[id] and people[id].alternative_action_names, search_terms = people[id] and people[id].words, secondary_text = people[id] and people[id].about or one and (#what > 1 and count_of(what) .. " items" or one.name) or "", shortcut_text = key_of(id), run = function() run(id, what, { input_surface = "palette", position_px = nil }, nil) end }
		end
		local places = view and view.places
		for _, one in ipairs(places and places() or {}) do out[#out + 1] = { key = "go " .. one.key, label = one.label, search_terms = one.words, secondary_text = one.note, run = one.go } end
		return out
	end
	local function begin_editing(new)
		--: is(new, way.View)
		--: returns()
		local tools = tools_here() or {}
		if saved ~= nil then for _, tool in ipairs(tools) do if tool.id == own_fields.editing then edit(true, tool) end end
		elseif new.begins_editing or tools[1] and seen_now().edit_on_open then edit(true, nil) end
	end
	-- The options for the window of a view with what the presentation puts around it: a preview of what is chosen in it, and things nested in parts of it. close(): closes the window.
	local function with_parts(options, new, close)
		--: is(options, presentations.WindowOptions); is(new, way.View); is(close, Function({}, {}))
		--: returns(presentations.WindowOptions)
		local side, preview_beside, open_inside, own_things = new.side_preview, place.windows.preview_beside, program.open_inside, new.things
		if side and preview_beside and open_inside and own_things then
			options = preview_beside({ main_window_options = options, preview_panel = side, contained_items = own_things, actions = for_chosen.actions, run = for_chosen.run, person = person_here, window = function() return opened end, close = close, open = function(one, windows, hear)
				open_inside(one, windows, function(other, why) hear(other ~= nil, why) end)
			end })
		end
		local nest_in = place.windows.nest_in
		-- Not in what is nested itself: one level is enough.
		if nest_in and open_inside and not inside then
			options, nester = nest_in({ options = options, person = person_here, window = function() return opened end, close = close, open = function(one, windows, hear)
				open_inside(one, windows, function(other, why)
					local field = other and other.text()
					hear(other ~= nil, why, field and function() field:request_focus() end or nil)
				end)
			end })
		end
		return options
	end
	-- Adds the changes that the window's state has under this name. One after the other, as each only makes sense after those before it.
	local function add_saved_changes(name, list, new, by)
		--: is(name, String); is(list, List(Change)); is(new, way.View); is(by, way.Viewer)
		--: returns()
		pcall(function()
			for _, one in ipairs(values.expect_items(own_fields[name])) do
				local step = program.appearance.appearance_editor.change_from_saved(one, get_settings_subject(by.id))
				local change = step and look_change(values.expect_text(values.expect_fields(one).text), step) or program.undoable_actions.again(one) or new.again and new.again(one)
				if not change then return false end
				list[#list + 1] = change
			end
			return true
		end)
	end
	local function show(new, by)
		--: is(new, way.View)
		--: is(by, way.Viewer)
		--: returns()
		view, view_way = new, by
		program.settings_subjects_of_windows.report_change()
		add_saved_changes("done", done, new, by)
		add_saved_changes("undone", undone, new, by)
		local remembered = {} --: is(remembered, Map(String, Json))
		for _, name in ipairs(program.windows.REMEMBERED) do remembered[name] = own_fields[name] end
		count = count + 1
		local stop_following = nil --: is(stop_following, Optional(Function({}, {})))
		-- What is there under its name can be another one by now.
		local function looked()
			new.check_for_changes()
			-- One that reads the thing sees it when that is there.
			if not reads then see_again() end
		end
		--: is(looked, following.Hear)
		local function follow()
			local before = stop_following
			if before then before() end
			local folder_at, name = thing.split_entry_address(mine.address)
			stop_following = folder_at and program.follow(folder_at, name, looked) or nil
		end
		-- With `as`, the text isn't the content of the file, so nothing may be replaced in it.
		local now_own = { find_in_files = function(text) if new.find_in_files then new.find_in_files(text) end end, reshape = function(within, cannot)
			local window = opened
			if window then window.move_and_resize(within, cannot) else cannot() end
		end, size = function()
			local window = opened
			if not window then return 0, 0 end
			return window.size()
		end, is_over = stay_readable, requested_viewer_id = as, against = against_at, text = function() return not as and new.text and new.text() or nil end, go_to_text = function()
			if as then return nil end
			local now, shows = new.text and new.text() or nil, new.go_to_text
			return now or shows and shows() or nil
		end, is_shared = function() return new.is_shared == true end, is_unsaved = function() return new.unsaved ~= nil and new.unsaved() end, replacing_view_would_lose_unsaved_or_running_work = function()
			-- A window of something else than the thing itself, such as of its metadata or of a comparison, isn't brought back by Back, and one that another program waits for has to stay.
			local is_asked_about = program.find_external_question and program.find_external_question(mine.address)
			return new.unsaved ~= nil and new.unsaved() or check_closing_would_stop_playback_or_program ~= nil and check_closing_would_stop_playback_or_program() or as ~= nil or against_at ~= nil or is_asked_about ~= nil
		end, tell_content_shown_in_window = function()
			local tell = new.given
			return tell and tell() or nil
		end, save = function() run("save", { mine }, { input_surface = "key", position_px = nil }, nil) end, way = function() return view_way and view_way.id end, id = count, resource = mine, update_address = function(at, name)
			mine = { address = at, versioned_address = at, type_name = mine.type_name, name = name, value = mine.value, can = mine.can }
			if own then own.resource = mine end
			if context_of_latest_viewer then context_of_latest_viewer.resource = mine end
			see_again()
			noted:record_change("name")
			program.settings_subjects_of_windows.report_change()
			if opened then opened.set_title(title_of(name)) end
			follow()
		end, renamed = function(from, to) if new.things then new.things.renamed(from, to) end end, check_for_changes = looked, go_to = function()
			local window = opened
			if window then window.switch_to_window() end
		end, bring_to_front = function()
			local window, tabbing = opened, program.tabs
			if tabbing and own then tabbing.show(own) end
			if window then window.request_activation() end
		end, view = new.serialize_state, serialize_state = function()
			-- What is typed is written down by itself (pdog.edited_texts).
			local out, spots = new.serialize_state(), kept:create_saved_state_without_text_fields()
			local fields_out = { at = mine.address, kept = kept_json.write(spots) } --: is(fields_out, Map(String, Json))
			if out ~= nil then fields_out.view = out end
			if as then fields_out.as = as end
			local own_tab_settings_store = get_settings_subject(by.id).tab_settings_store
			local tab_settings = own_tab_settings_store and own_tab_settings_store.read_tab_settings() or {} --: is(tab_settings, Map(String, Json))
			if next(tab_settings) ~= nil then fields_out.tab_settings = { discriminator = "object", fields = tab_settings } end
			if against_at then fields_out.against = own_fields.against end
			if editing then fields_out.editing = editing.id end
			if own and own.through then fields_out.through = own.through end
			local before = own and own.visits and own.visits.out()
			if before ~= nil then fields_out.visits = before end
			local steps = own and own.steps
			local steps_out = steps and steps.out
			local from = steps_out and steps_out()
			if from ~= nil then fields_out.steps = from end
			fields_out.done, fields_out.undone = told_of(done), told_of(undone)
			for name, one in pairs(remembered) do fields_out[name] = one end
			local now_open = opened
			if now_open then
				local w, h = now_open.size()
				fields_out.w, fields_out.h = w, h
			end
			return { discriminator = "object", fields = fields_out }
		end, close = function()
			local tabbing = program.tabs
			if tabbing and own then tabbing.closes(own) end
			if opened then opened.close() end
		end, placing = function() noted:record_change("typed") end, ask_changed = function() noted:record_change("ask") end, begin_typing = function() run("edit", { mine }, { input_surface = "key", position_px = nil }, nil) end, write_out = function(told)
			-- A draft has no file that `save` could write: what the view would give to another program is its content.
			local given = program.is_draft(mine.address) and new.given and new.given() or nil
			if given then
				return given.write(function(bytes)
					if not bytes then return told("the window returned no content", false) end
					reach.find_resource(mine.address, function(found)
						if found.discriminator ~= "done" then return told(results.error_message_from_result(found), false) end
						local one = thing.read(types, found.value.type_name, found.value.value)
						local now = one and thing.find_part_of_type(types, one, by.supported_type_name)
						local at = now and now.value.at
						if type(at) ~= "string" then return told("its path no longer points to a file", false) end
						reach.call(at, "replace", bytes, function(got) told(got.discriminator ~= "done" and results.error_message_from_result(got) or nil, true) end)
					end)
				end)
			end
			local save = actions_for({ mine }).save
			if not save or #save.required_parameters > 0 then return told("save or discard the changes first", false) end
			run("save", { mine }, { input_surface = "key", position_px = nil }, nil)
			told(nil, false)
		end, show_message = say, show_changed_layer = message_functions.show_changed_layer, say_until = message_functions.say_until, on_action_finished = did, take_over_finished_step = function(change, is_redone, has_same_undo_history)
			local from, to = is_redone and undone or done, is_redone and done or undone
			-- What it was opened with still has the step where it was before.
			if has_same_undo_history then table.remove(from) end
			to[#to + 1] = change
			noted:record_change("done")
			say((is_redone and "Redone: " or "Undone: ") .. change.text)
			if past then past.changed() end
			if own then program.save_state_immediately(own) end
		end, actions = palette_items, visits = nil, steps = nil, hand = function(steps)
			if own then own.steps = steps end
			noted:record_change("name")
			program.save()
		end, again_here = function()
			local window = opened
			local replace = window and window.replace
			if not replace then return nil end
			return { nest_in = place.windows.nest_in, preview_beside = place.windows.preview_beside, REMEMBERED = place.windows.REMEMBERED, open_palette = place.windows.open_palette, open = replace }
		end, tab_here = function()
			local add = opened and opened.open_tab
			if not add or inside then return nil end
			return { nest_in = place.windows.nest_in, preview_beside = place.windows.preview_beside, REMEMBERED = place.windows.REMEMBERED, open_palette = place.windows.open_palette, open = add }
		end, show_tab = function()
			local come = opened and opened.come
			if come then come() end
		end, drag_tab = function(offered)
			if opened then opened.drag(offered, "tabs") end
		end, is_shown_tab = function()
			local is_front = opened and opened.is_active_tab
			return not is_front or is_front()
		end, select = function(name) if new.things then new.things.came({ name }, nil) end end, is_navigation_container = function() return new.is_place == true end, show_as = function(id) run(id, { mine }, { input_surface = "key", position_px = nil }, nil) end, folder = function() return thing.find_part_of_type(types, mine, KIND) end } --: is(now_own, ResourceWindow)
		own = now_own
		local over_paths, over_x, over_y = {}, 0, 0 --: is(over_paths, List(String)); is(over_x, Number); is(over_y, Number)
		-- Where the pointer was when what it holds was given a place here. That moves other things, and one that comes to lie under the pointer isn't meant.
		local aimed = nil --: is(aimed, Optional({ x = Number, y = Number }))
		local function target()
			--: returns(Optional(Thing))
			-- What it would go into: a folder that is seen here, or this one.
			local own_things = new.things
			local one = own_things and own_things.at(over_paths)
			-- All of the trash is one target: nothing goes into a folder that was trashed.
			local trashing = program.trash
			if trashing and mine.address == trashing.at then return mine end
			return one and thing.find_part_of_type(types, one, KIND) or thing.find_part_of_type(types, mine, KIND)
		end
		local first_size, w, h = nil, own_fields.w, own_fields.h --: is(first_size, Optional(presentations.Size))
		if type(w) == "number" and type(h) == "number" and w >= 1 and h >= 1 then
			first_size = { width = math.floor(w), height = math.floor(h) }
		end
		-- What is held over a folder is shown in it, but only once it's held where it would go into that folder and not one in it.
		local arrived = nil --: is(arrived, Optional(way.Held))
		local function show_held(given)
			--: is(given, Optional(selections.DataOffer))
			--: returns()
			local own_things, held = new.things, program.drop_preview
			local show = own_things and own_things.held
			if not held or not show then return end
			if not given then
				held.leave()
				aimed, arrived = nil, nil
				return show(nil)
			end
			local to, here = target(), thing.find_part_of_type(types, mine, KIND)
			-- Shown once, it stays in its place, so that nothing moves while a folder is aimed at.
			if not to or not here or to.address ~= here.address then return end
			held.over(given, function(name, small)
				arrived = { name = name, small = small }
				show_held(given)
			end)
			local now = arrived
			if not now then return end
			arrived, aimed = nil, { x = over_x, y = over_y }
			show(now)
		end
		-- Whether that was so at the last movement (pdog.dragged_items).
		local would_drop_put_folder_into_itself = false
		local function show_drop(text)
			--: is(text, String)
			--: returns()
			if text == dropping then return end
			dropping = text
			noted:record_change("dropping")
		end
		local options = { window_closing_would_stop_playback_or_program = new.closing_would_stop_playback_or_program, spot = spot, person = person_here, title = title_of(mine.name), ui_state = kept, view = new, initial_size = first_size, page = function() return program.layout(new.page(), palette_items) end, get_theme = seen_now, controls = controls, press = press,
			saved_presentation_state = remembered, remember = function(name, one)
				remembered[name] = one
				program.save()
			end, restored = function(workspace) place.on_workspace_restored(now_own, workspace) end, on_focused = function()
				place.on_window_focused(now_own)
				-- The folders in it aren't watched.
				if new.things then looked() end
			end,
			move_refused = function() say("This desktop can't move a window by its handle. Hold Super and drag the window.") end, on_user_interaction = program.save,
			hover = function(paths)
				local own_things = new.things
				local ask = own_things and own_things.hover
				return ask and ask(paths) or nil
			end,
			handle_pick_click = function(paths)
				local asked = program.pending_folder_pick
				if not asked then return false end
				local one = what_at(paths)[1]
				local folder = one and thing.find_part_of_type(types, one, KIND)
				if folder then asked.got(folder.versioned_address) else say("Not a folder. To cancel, press " .. (bindings.find_command_key_label(program.bindings, "cancel") or "Esc") .. ".") end
				return true
			end,
			passing = { on_drag_moved = function(paths, x, y)
				over_x, over_y = x, y
				local there = aimed
				if there and math.abs(there.x - x) + math.abs(there.y - y) < STILL then return end
				aimed, over_paths = nil, paths
				local own_things = new.things
				if own_things then own_things.over(paths) end
			end, find_draggable_content = function(paths)
				-- While it's edited, the hand is for that.
				if editing or not bindings.is_bound(program.bindings, "carry", "thing", "thing:drag") then return nil, nil end
				local what = what_at(paths)
				local where = what[1] ~= mine and paths[1] or ""
				return offered_of(what, "carry"), where
			end, copied = function() return nil end, find_accepted_media_type = function(given, is_dragged)
				if not is_dragged then return nil end
				local is_dragged_out_of_folder_path = given.media_types[handed.DRAGGED_OUT_OF_FOLDER_PATH] == true
				-- It's taken, so that it isn't a drop on the desktop, and then nothing is done with it.
				if is_dragged_out_of_folder_path and is_dragging_folder_out_of_own_path then return handed.OWN end
				local as, to = program.find_accepted_media_type(given), target()
				would_drop_put_folder_into_itself = program.drop_actions.is_drop_of_folder_into_itself(given, to)
				if would_drop_put_folder_into_itself then return nil end
				-- A list of files doesn't show it as held there until a key says what would happen.
				if is_dragged_out_of_folder_path and not program.drop_actions.verb(given, to) then show_held(nil) else show_held(given) end
				local shows, does = given.set_drop_effect, program.drop_actions.verb(given, to)
				if shows and does then shows((does == "move" or does == "trash") and "move" or does == "link" and "link" or "copy") end
				show_drop(as and program.drop_actions.text(given, to) or "")
				return as
			end, on_drag_over_changed = function(is_acceptable_data_over_window, is_any_data_over_window)
				if is_acceptable_data_over_window then return end
				local own_things = new.things
				if own_things then own_things.over(nil) end
				show_held(nil)
				-- Not every desktop shows with the pointer that nothing can be dropped there.
				show_drop(is_any_data_over_window and would_drop_put_folder_into_itself and "Can't be put into itself" or "")
			end, on_drop_or_paste = function(given, at)
				if given.media_types[handed.DRAGGED_OUT_OF_FOLDER_PATH] then
					-- A view that isn't being edited takes it as it takes a dropped file.
					local to, add_to_shown_view = target(), editing and new.add_folder_dragged_out_of_path or nil
					local is_own = is_dragging_folder_out_of_own_path
					local is_drop_ignored = is_own or to and not program.drop_actions.verb(given, to)
					if is_drop_ignored or add_to_shown_view and not to then
						if not is_drop_ignored and add_to_shown_view then add_to_shown_view(given) else given.finish_reading() end
						show_drop("")
						if new.things then new.things.over(nil) end
						return
					end
				end
				local target_folder = target()
				program.drop_actions.check_is_drop_of_folder_into_itself(given, target_folder, function(would_put_folder_into_itself)
					if would_put_folder_into_itself then return given.finish_reading() end
					program.handle_drop_or_paste(given, target_folder, now_own, nil, at)
				end)
				if new.things then new.things.over(nil) end
			end },
			drop_beside = not inside and program.tabs and { takes = function(given)
				local tabs = program.tabs
				return tabs and tabs.takes(given)
			end, joins = function(given)
				local tabs = program.tabs
				return tabs ~= nil and tabs.joins(given)
			end, take = function(given, index)
				local tabs = program.tabs
				if given.media_types[handed.DRAGGED_OUT_OF_FOLDER_PATH] and is_dragging_folder_out_of_own_path then return given.finish_reading() end
				if tabs then tabs.take(given, now_own, index) else given.finish_reading() end
			end } or nil,
			on_closed = function(is_lost)
				is_window_closed = true
				local function go_on()
					local closing = new.closing
					if preparing then preparing() end
					if closing then closing() end
					local out, stop = now_own.serialize_state(), stop_following
					if stop then stop() end
					for _, each in ipairs(stops) do each() end
					local is_unsaved = new.unsaved ~= nil and new.unsaved()
					if place.on_window_closed(now_own, is_lost, out, is_unsaved, is_unsaved or #done > 0 or #undone > 0) and opened then opened.forget() end
					local last = lent
					if last and not last.is_made then return last.make(function() new.close(function() place.on_window_finished_writing(now_own) end) end) end
					new.close(function() place.on_window_finished_writing(now_own) end)
				end
				-- Another program asks about a thing in a window of its own, not about one that is shown inside another.
				local asked = not inside and program.on_window_closing
				if asked then asked(now_own, is_lost, go_on) else go_on() end
			end } --: is(options, presentations.WindowOptions)
		options = with_parts(options, new, now_own.close)
		check_closing_would_stop_playback_or_program = options.window_closing_would_stop_playback_or_program
		local window, why = present(options)
		if not window then
			new.close(way.do_nothing)
			return told(nil, why or "there is no window")
		end
		opened = window
		-- The page may have been made while the window opened, before there was one whose state it could follow.
		noted:record_change("over")
		if not as then kept:set_field_edit_callback(function(name, how, edit, field) program.edited(now_own, name, how, edit, field) end) end
		follow()
		begin_editing(new)
		-- It can hold the view that this one has replaced, and that the one before it.
		local tell = told
		told = way.do_nothing
		tell(now_own, "")
	end
	-- The content of another file, now and whenever it changes.
	local function follow_text(at, name, hear)
		--: is(at, String); is(name, String); is(hear, Function({ Optional(String), String }, {}))
		--: returns(Function({}, {}))
		local is_over = false
		local function read()
			reach.find_resource(at, function(found)
				if is_over then return end
				local one = found.discriminator == "done" and thing.read(types, found.value.type_name, found.value.value) or nil
				local file = one and thing.find_part_of_type(types, one, "files.file.File")
				local file_at, size = file and file.value.at, file and file.value.size_bytes
				if found.discriminator ~= "done" then return hear(nil, results.error_message_from_result(found)) end
				if type(file_at) ~= "string" then return hear(nil, "it isn't a file.") end
				if type(size) == "number" and size > MOST_COMPARED then return hear(nil, "it's larger than 100 MB.") end
				reach.call(file_at, "read", nil, function(got)
					if is_over then return end
					if got.discriminator ~= "done" then return hear(nil, results.error_message_from_result(got)) end
					local bytes = got.value.value
					if type(bytes) == "string" then hear(bytes, "") else hear(nil, "it has no readable content.") end
				end)
			end)
		end
		--: is(read, following.Hear)
		local folder_at = thing.split_entry_address(at)
		local stop = folder_at and program.follow(folder_at, name, read) or nil
		read()
		return function()
			is_over = true
			if stop then stop() end
		end
	end

	-- A view was opened for what is `wanted` (Wanted), and nothing of it has been shown yet.
	local function begin_as(new, by, of)
		--: is(new, way.View); is(by, way.Viewer); is(of, ViewRequest)
		--: returns()
		local on_view_opened_without_window = of.on_view_opened_without_window
		-- The caller has the view from now on, and closes it.
		if on_view_opened_without_window then return on_view_opened_without_window(new) end
		local hear, id, shows = of.views, of.view, new.shows_as
		local now = shows and shows()
		if hear then
			local ids, has = {}, {} --: is(ids, List(String)); is(has, Set(String))
			if now and is_view(now) then ids[1] = now end
			for _, one in ipairs(new.actions()) do has[one.id] = true end
			for _, one in ipairs(program.buttons.offers) do if is_view(one) and has[one] and one ~= now then ids[#ids + 1] = one end end
			local defaults, default_of = {}, new.default_of --: is(defaults, Map(String, way.Default))
			for _, one in ipairs(ids) do defaults[one] = default_of and default_of(one) end
			new.close(way.do_nothing)
			return hear(ids, defaults)
		end
		local action = nil --: is(action, Optional(invoking.Action))
		for _, one in ipairs(new.actions()) do if one.id == id and #one.required_parameters == 0 then action = one end end
		if not id or not action then
			settle(new)
			show(new, by)
			if id and id ~= now then say("“" .. label_of(id) .. "” isn't available for “" .. mine.name .. "”.") end
			return
		end
		local started, is_shown = work.start_operation(), false
		shown_as = id
		action.run({}, { trigger = { input_surface = "key", position_px = nil }, cancelable_operation = started, finish = function()
			started.mark_finished()
			if is_shown then return end
			is_shown = true
			settle(new)
			show(new, by)
		end })
	end

	local content, readers = nil, {}
	--: is(content, Optional(results.Result(String))); is(readers, List(results.ResultCallback(String)))
	local function ask_way(i)
		--: is(i, Number)
		--: returns()
		local by = program.viewers[i]
		if not by then return told(nil, refused or "Can't open “" .. mine.name .. "”: unsupported file type.") end
		local part = thing.find_part_of_type(types, mine, by.supported_type_name)
		if not part or (by.on_demand_options and by.id or nil) ~= as or against_at and by.id ~= "text" then
			ask_way(i + 1)
			return
		end
		-- Which one it is that was read or written here last: only that one is ever replaced.
		local exact_at = nil --: is(exact_at, Optional(String))
		reads = false
		-- hear(at, found, one): the address of the file as it is now, which changes with its content; nil: there is none.
		-- What a call that wrote the file has given is at another address than the file, but the hash at its end is the same as long as the file is (web.resource_server).
		local function mark_of(at)
			--: is(at, String)
			--: returns(Optional(String))
			local mark = at:match("#(%x+)$")
			return mark
		end
		local function find_now(hear)
			--: is(hear, Function({ Optional(String), results.Result(reaching.Found), Optional(Thing) }, {}))
			--: returns()
			reach.find_resource(mine.address, function(found)
				if found.discriminator ~= "done" then return hear(nil, found, nil) end
				local one = thing.read(types, found.value.type_name, found.value.value)
				local now = one and thing.find_part_of_type(types, one, by.supported_type_name)
				local at = now and now.value.at
				hear(type(at) == "string" and at or nil, found, one)
			end)
		end
		-- A file object only reads the version of the file that it was created for. So if reading fails and the file was replaced
		-- meanwhile, the first bytes are read from the new version.
		local function read_first_bytes_of_current_file(hear)
			--: is(hear, results.ResultCallback(String))
			--: returns()
			local function read_version(versioned_file_address, remaining_retry_count)
				--: is(versioned_file_address, String); is(remaining_retry_count, Number)
				--: returns()
				reach.call(versioned_file_address, "read_part", file_byte_range_codec.write({ from_byte = 0, byte_count = way.BEGINS }, ""), function(got)
					if got.discriminator ~= "done" then
						if remaining_retry_count == 0 then return hear(got) end
						return find_now(function(current_file_address)
							if not current_file_address or current_file_address == versioned_file_address then return hear(got) end
							read_version(current_file_address, remaining_retry_count - 1)
						end)
					end
					local value = got.value.value
					if type(value) ~= "string" then return hear(results.failed("The file has no readable content.")) end
					hear(results.success(value))
				end)
			end
			read_version(part.versioned_address, MAX_FIRST_BYTES_RETRIES)
		end
		local function read_again(hear)
			--: is(hear, results.ResultCallback(String))
			--: returns()
			reads = true
			local own_thing = mine
			find_now(function(at, found, one)
				if found.discriminator ~= "done" then return hear(found) end
				if not at then return hear(results.failed("The path no longer points to a file.")) end
				reach.call(at, "read", nil, function(got)
					if got.discriminator ~= "done" then return hear(got) end
					local value = got.value.value
					if type(value) ~= "string" then return hear(results.failed("The file has no readable content.")) end
					exact_at = at
					if one then own_thing.versioned_address, own_thing.value = found.value.address, one.value end
					hear(results.success(value))
				end)
			end)
		end
		-- take(bytes, is_last) -> whether to go on. As the content is now, even if it was read before.
		local function read_parts(take, hear)
			--: is(take, Function({ String, Boolean }, { Boolean })); is(hear, results.ResultCallback(Boolean))
			--: returns()
			reads = true
			local own_thing = mine
			find_now(function(at, found, one)
				if found.discriminator ~= "done" then return hear(found) end
				if not at then return hear(results.failed("The path no longer points to a file.")) end
				local now = one and thing.find_part_of_type(types, one, by.supported_type_name)
				local size, from = now and now.value.size_bytes, 0
				local function go_on()
					--: returns()
					reach.call(at, "read_part", file_byte_range_codec.write({ from_byte = from, byte_count = text_files.PART }, ""), function(got)
						if got.discriminator ~= "done" then return hear(got) end
						local value = got.value.value
						if type(value) ~= "string" then return hear(results.failed("The file has no readable content.")) end
						from = from + text_files.PART
						local is_last = type(size) ~= "number" or from >= size
						local goes_on = take(value, is_last)
						if goes_on and not is_last then return go_on() end
						exact_at = at
						if one then own_thing.versioned_address, own_thing.value = found.value.address, one.value end
						hear(results.success(true))
					end)
				end
				go_on()
			end)
		end
		local function has_become(value)
			--: is(value, Json)
			--: returns()
			local new_at = type(value) == "table" and value.discriminator == "object" and value.fields.at or nil
			exact_at = type(new_at) == "string" and new_at or nil
			see_again()
		end
		-- next_bytes() -> bytes; nil after the last; or nil and why there are none. Nothing is replaced unless all is written.
		local function replace_parts(next_bytes, hear)
			--: is(next_bytes, Function({}, { Optional(String), Optional(String) })); is(hear, results.ResultCallback(Boolean))
			--: returns()
			local at = exact_at
			if not at then return hear(results.failed("The file hasn't been loaded.")) end
			hear = told_saving(hear)
			reach.call(at, "replace_in_chunks", expected_content_size_json_codec.write({ size_bytes = nil }, ""), function(begun)
				if begun.discriminator ~= "done" then return hear(begun) end
				local value = begun.value.value
				local writing = type(value) == "table" and value.discriminator == "object" and value.fields.at or nil
				if type(writing) ~= "string" then return hear(results.failed("Large files can't be saved here.")) end
				local function give_up(result)
					--: is(result, results.Result(Boolean))
					--: returns()
					reach.call(writing, "cancel", nil, function() hear(result) end)
				end
				local function go_on()
					--: returns()
					local bytes, why = next_bytes()
					if why then return give_up(results.failed(why)) end
					if bytes then
						reach.call(writing, "write", bytes, function(got) if got.discriminator == "done" then go_on() else give_up(got) end end)
						return
					end
					reach.call(writing, "finish", nil, function(got)
						if got.discriminator ~= "done" then return give_up(got) end
						has_become(got.value.value)
						hear(results.success(true))
					end)
				end
				go_on()
			end)
		end
		-- As it was when it was asked for first: several Ways look at it before one of them shows it.
		local function read_once(hear)
			--: is(hear, results.ResultCallback(String))
			--: returns()
			local there = content
			if there then return hear(there) end
			readers[#readers + 1] = hear
			if #readers > 1 then return end
			read_again(function(result)
				local all = readers
				content, readers = result, {}
				for _, each in ipairs(all) do each(result) end
			end)
		end
		local size_now = part.value.size_bytes
		local is_long = type(size_now) == "number" and size_now > text_files.PART
		local frame = { move_and_resize = function(within, cannot)
			local one = opened
			if one then one.move_and_resize(within, cannot) else cannot() end
		end, schedule_after = function(ms, f) kept:get_timer_queue():schedule_after(ms, f) end } --: is(frame, planes.ResizableWindow)
		local function make_room(w, h)
			--: is(w, Number); is(h, Number)
			--: returns(Function({}, {}))
			local one = opened
			if not one then return function() end end
			local before_w, before_h = one.size()
			local dx, dy, now_w, now_h = 0, 0, before_w, before_h
			one.move_and_resize(function(room)
				now_w, now_h = math.max(before_w, math.min(w, room.width)), math.max(before_h, math.min(h, room.height))
				if now_w == before_w and now_h == before_h then return nil end
				-- Its top left corner stays unless the screen ends there.
				dx, dy = math.min(0, math.max(room.x, room.x + room.width - now_w)), math.min(0, math.max(room.y, room.y + room.height - now_h))
				return { x = dx, y = dy, width = now_w, height = now_h }
			end, function() end)
			return function()
				if opened ~= one or now_w == before_w and now_h == before_h then return end
				local is_w, is_h = one.size()
				if math.abs(is_w - now_w) > 1 or math.abs(is_h - now_h) > 1 then return end
				one.move_and_resize(function() return { x = -dx, y = -dy, width = before_w, height = before_h } end, function() end)
			end
		end
		local function copied(hear)
			--: is(hear, selections.DataOfferCallback)
			--: returns()
			if opened then opened.read_clipboard(hear) end
		end
		local function arrange(kind, arranged)
			--: is(kind, String); is(arranged, arranging.Arranged)
			--: returns()
			local step, why = program.appearance.appearance_editor.arrange_list(get_settings_subject(kind), kind, arranged)
			if step and step.changed_layer_description then show_changed_layer(step.changed_layer_description) end
			if why ~= "" then say(why) end
		end
		local function change_model(f)
			--: is(f, Function({ declared_settings.Model }, { declared.Change }))
			--: returns()
			local step, why = program.appearance.appearance_editor.change_appearance_of_thing(get_settings_subject("model"), function(layer) return { f(layer.model) } end)
			if step and step.changed_layer_description then show_changed_layer(step.changed_layer_description) end
			if why ~= "" then say(why) end
		end
		-- A click waits to see whether it becomes a double click, but only if that does something else.
		local click_timer = nil --: is(click_timer, Optional(timers.Timer))
		local function click(p)
			--: is(p, pressing.PressEvent)
			--: returns()
			local all, waiting = kept:get_timer_queue(), click_timer
			if waiting then all:cancel_timer(waiting) end
			click_timer = nil
			local event = { pointer_x = nil, pointer_y = nil, is_button_pressed = false, control_id = nil } --: is(event, bindings.CommandEvent)
			if p.press_count == 2 and press("content:double", false, event) then return end
			local by_press = program.bindings.bindings_by_input
			if not by_press["thing content:click"] then return end
			if not by_press["thing content:double"] then
				press("content:click", false, event)
			elseif p.press_count == 1 then
				click_timer = all:schedule_after(DOUBLE_MS, function()
					click_timer = nil
					press("content:click", false, event)
				end)
			end
		end
		local follow_link = program.follow_link
		local compared_at, against = against_at, nil --: is(against, Optional(way.Against))
		if compared_at then against = { name = against_name, follow = function(hear) return follow_text(compared_at, against_name, hear) end } end
		local viewer_context = { against = against, is_draft = program.is_draft(mine.address), follow_link = follow_link and function(address) follow_link(mine.address, address, say) end or nil, color_dialog = program.color_dialog, pick_color = program.pick_color, ask_text = function(label, text, at, got) ask_text_at(label, text, at and { x = at.x, y = at.y, width = at.width, height = at.height } or nil, got) end, begin_edit = function() if not editing then edit(true, nil) end end, timers = kept:get_timer_queue(), click = click, press = function(input) return press(input, false, { pointer_x = nil, pointer_y = nil, is_button_pressed = false, control_id = nil }) end, refuse = function(why)
			refused = why
			noted:record_change("refused")
		end, drag_of = function(input, among)
			for _, one in ipairs(program.bindings.bindings_by_input["thing " .. input] or {}) do
				local is_meant = among == nil
				for _, id in ipairs(among or {}) do is_meant = is_meant or id == one.id end
				if is_meant then return one.id end
			end
			return nil
		end, files = program.files_at(mine.address, say), arrange = arrange, change_model = change_model, arrange_all = function(kind, what)
			local step, why = program.appearance.appearance_editor.arrange_all_lists(get_settings_subject(kind), kind, what)
			did(step and look_change("“" .. label_of(what .. "_for_all") .. "”", step) or nil, why)
		end, is_missing = program.is_broken_link, empty_text = program.empty_text_of and program.empty_text_of(mine.address) or nil, confirm = program.confirm, choose_among = function(title, items) if own then program.choose(own, finders.searchable_list_from_items(title, items)) end end, kept_view = program.kept_view, keep_view = program.keep_view, change_files = program.change_files, starts_still = inside ~= nil or wanted ~= nil and (wanted.views ~= nil or wanted.on_view_opened_without_window ~= nil), goes_on = own_fields.goes_on == true, nest = not inside and program.open_inside ~= nil and place.windows.nest_in ~= nil and function(one, hear)
			local now = nester
			return now and now(one, hear)
		end or nil, has_side_preview = program.open_inside ~= nil and place.windows.preview_beside ~= nil, clock = program.clock, written = program.format_property, list = program.list, steps_in = program.steps_in, measure = program.measure, sample = program.sample, is_cut = function(at) return program.cut_state.has(at) end, link_to = program.link_to, view_setting = program.find_default_view_setting, opens = function(p) return bindings.is_bound(program.bindings, "open", "thing", bindings.input_from_press_event(p)) end, frame = frame, make_room = make_room, window_size = function()
			local window = opened
			if not window then return 0, 0 end
			return window.size()
		end, applied = program.find_live_config_file(mine.address), resource = mine, viewed_part = part, saved_state = own_fields.view, resource_client = reach, types = types, person = person_here, kept = kept, now_ms = program.now_ms, log = program.log, show_message = say, did = add_done, get_theme = function(id, one) return seen_as(id, one.address, nil) end, tried_background = function()
			noted:record_read("trying")
			return trying
		end, on_state_changed = program.save, edited = function(is_begun) edit(is_begun, nil) end, copied = copied, copy = function(offered) if opened then opened.copy(offered) end end,
			read_again = read_again, version = function() return exact_at end, knows = function(version) exact_at, reads = version, true end, is_still = function(version, hear)
				local own_thing = mine
				find_now(function(at, found, one)
					local so = at ~= nil and (at == version or mark_of(at) ~= nil and mark_of(at) == mark_of(version))
					-- Another window can have written it.
					if found.discriminator ~= "done" then return hear(false) end
					if so and one then own_thing.versioned_address, own_thing.value = found.value.address, one.value end
					hear(so)
				end)
			end, replace = function(bytes, hear)
				local at = exact_at
				if not at then return hear(results.failed("The file hasn't been loaded.")) end
				local tell = told_saving(hear)
				reach.call(at, "replace", bytes, function(got)
					if got.discriminator ~= "done" then return tell(got) end
					has_become(got.value.value)
					tell(results.success(true))
				end)
			end, read_parts = function(is_again, take, hear)
				if is_again or is_long then return read_parts(take, hear) end
				read_once(function(got)
					if got.discriminator ~= "done" then return hear(got) end
					take(got.value, true)
					hear(results.success(true))
				end)
			end,
			replace_parts = part.can.replace_in_chunks and part.value.is_size_needed_first ~= true and replace_parts or nil, note = function() if own then program.save_state_immediately(own) end end, key = function(id) return bindings.find_command_key_label(program.bindings, id) end, sign = function(id)
				local one = people[id]
				return one and one.sign
			end, label = word_action, get_address = function() return mine.address end, follow = function(folder_at, name, hear) stops[#stops + 1] = program.follow(folder_at, name, function() hear() end) end, add = function(name, bytes, said) program.create_file(name, bytes, (thing.split_entry_address(mine.address)), own, said) end,
			add_to = program.finish_adding_saved_file and save_item_into_folder or nil, save_as = program.continue_window_with_saved_file and save_item_and_continue_window or nil,
			put_in_trash = function(bytes, hear) program.undoable_actions.put_in_trash(mine.address, bytes, function(why) hear(why) end) end,
			small = program.find_thumbnail, small_again = program.refresh_thumbnails, run = function(id, what) run(id, what, { input_surface = "key", position_px = nil }, nil) end, begins = read_first_bytes_of_current_file, read = read_once } --: is(viewer_context, way.ViewerContext)
		context_of_latest_viewer = viewer_context
		by.open(viewer_context, function(new)
				if new then
					-- Only for the Ways that were asked: a view has the text in its own form, and this could be another long one.
					content = nil
					if wanted then return begin_as(new, by, wanted) end
					settle(new)
					return show(new, by)
				end
				ask_way(i + 1)
			end)
	end
	ask_way(1)
end

M.Asking, M.OpenWith, M.Cutting, M.Look, M.Tabbing, M.Trashing, M.Travel = Asking, OpenWith, Cutting, Look, Tabbing, Trashing, Travel
return M
