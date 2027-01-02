-- The program: the open things, each in its own window (pdog.resource_window), which actions are on which controls, and all state that is restored at the next start. It only accesses the system
-- through its options.
--
--   program.new(options) -> Program_; options:
--     reach; ways: the first one that supports a thing is used; windows: ui.window's; person; smalls: pdog.thumbnails
--     action_switches: pdog.toggles'
--     open_with: nil: the system doesn't support it, or it isn't ready yet
--     share(path, bindings): opens the window for sharing what is there with other devices -> nil, or why it can't
--     shipped: the defaults: people, bindings, slots, layout. look: pdog.appearance's. settings: pdog.settings'. licenses: the folder with the licenses of what this program has from others. settings_file(): the path of its file, which is created if necessary, or nil and why. applied(path): if the program uses the file as a setting, its pdog.viewer description
--     present(bindings) -> the pdog.presentation for the windows of things
--     copies: pdog.clipboard_history' Copies. places: addresses that aren't on the disk, such as the clipboard history: their names, and what is shown there when they're empty. shelf: pdog.shelf's OnShelf. properties: pdog.set_properties'; nil: properties can't be set here
--     trash: files.trash' Trash. date_text(): the current local time, such as "2026-12-26T21:15:00". shown(path): the path as displayed to users. file_with(name, content): the path of a file with this content for another program, or nil. home: the path of the user's home folder. own(): the path of the folder for things that are pasted without a target, which is created if necessary, or nil and why
--     is_file(path), read_file(path): access the disk, for paths that other programs pass to this one
--     find: creates an pdog.open_folder_search for some roots. folder(path): the folder there
--     given_place(key) -> the path of a folder of the program's own for files that are made for other programs, which is there then, or nil
--     open_place(address, told): the folder on another machine at this address (folders.remote_folders), for pdog.remote_file_transfer; nil: none are reached
--     open_inside: pdog.resource_opener's, and room(path): how many bytes can still be written there, or nil; both for pdog.local_file_operations
--     packing: files.archive_writer's, for "Compress…"; nil: no archives are made here
--     anywhere: for calling up the search window while another program has the keyboard. keys(): a keys.global_shortcuts.GlobalShortcuts, or nil where the system has none. hint: what to tell a person who has to set the key
--       themselves, with the command for it. nil: that can't be done here
--     sources: what the search window searches besides the actions, the recently opened things and the files (pdog.palette_sources); nil: nothing
--     history: the record of what was done and can be undone (pdog.history), which the windows tell of their steps; nil: there is none
--     journal: the state from the last run. now_unix_seconds, now_ms, wake: as in linux.system. log(message)
--   Program_: start(): restores the windows of the last run; opens the command palette if there were none. asked(paths, token): the program was started, possibly while already running, to open these files and folders; without any, it opens the command palette. token: as for ui.window's in_name_of, or nil. is_opening(): a window is being opened, or something is still being written
--     follow_keys(): asks the desktop for the keys from anywhere once more. offered_without_window(ids) -> those of these actions that can be done now without a window, and "find", with their labels
--     stays(): whether it's to go on without a window, until quit() is called. say(text): shows a message beside the front window. show_changed_layer(layer_description): says there which layer a change of settings went to. quit(): ends the program, and all windows are restored next time. is_ending(): whether that was called, or the desktop has ended. finish(): saves what isn't saved yet. rewrite_texts_typed_since_start(): as pdog.edited_texts'
--     open_list(listed): opens the command palette with this list (finder's Listed). open(at, name): in a window. front() -> the path of what the front window shows, or nil
--     confirm(asked): as in pdog.confirmation_dialog. small(at): the preview of a thing in the command palette, or nil until it's known
--     act(id, args, token, asker, done): does an action that was asked for from outside (`pdog do`). args: a JSON object as text, or "". asker: pdog.external_questions' Asker, who gets its
--       result. done(): other windows may open
--
-- Windows that the user closes aren't restored. Those that were open when the program ended, by "Quit", a crash or a shutdown, are.
local offered = require("pdog.available_actions")
local arranging = require("pdog.list_sorting")
local asking = require("pdog.external_questions")
local external_question_sources = require("pdog.external_question_source")
local pixel_images = require("draw.pixel_image")
local switches = require("pdog.toggles")
local arounds = require("pdog.window_layout")
local bindings = require("ui.input_bindings")
local color_choosers = require("ui.color_chooser")
local changes = require("object_store.change_tracking")
local confirms = require("pdog.confirmation_dialog")
local copying = require("pdog.clipboard_history")
local remote_places = require("pdog.remote_locations")
local set_properties = require("pdog.set_properties")
local saved_searches = require("pdog.saved_searches")
local shelves = require("pdog.shelf")
local starting_extensions = require("pdog.startup.extensions")
local starts = require("pdog.open_requests")
local described = require("web.type_descriptions")
local declared = require("data.declared")
local deleting = require("pdog.permanent_deletion")
local trash_places = require("pdog.trash_actions")
local doing = require("pdog.undoable_actions")
--: local new_item_saving_module = require("pdog.new_item_saving")
--: local parsing = require("pdog.typed_save_path_parsing")
--: local destination_lookup = require("pdog.save_destination_lookup")
--: local replacing = require("pdog.existing_file_replacement_decision")
--: local item_access = require("pdog.read_only_item_access")
--: local prompts = require("pdog.status_line_text_prompt")
local files_here = require("pdog.local_file_operations")
local packings = require("files.archive_writer")
local elements = require("ui.elements")
local finders = require("pdog.command_palette")
local disk_folder = require("folders.disk_folder")
local folders = require("folders.folder")
local following = require("pdog.folder_watcher")
local dropping = require("pdog.drop_actions")
--: local containing_folders = require("pdog.find_item_containing_folder")
--: local dragged_items = require("pdog.dragged_items")
local handed = require("pdog.item_transfer")
local histories = require("pdog.history")
local manys = require("pdog.large_selection")
local hash = require("web.hash")
local journals = require("pdog.journal")
local json = require("web.json")
local listed = require("pdog.folder_snapshot")
local listing = require("search.item_list")
local lists = require("draw.display_list")
local indexed_folders = require("pdog.indexed_folders")
local key_setting = require("pdog.key_setting")
local looking = require("pdog.open_folder_search")
local looks = require("pdog.appearance")
--: local settings_editors = require("pdog.settings_editor")
--: local settings_subjects = require("pdog.settings_subjects_of_windows")
local markings = require("ui.marking_menu")
local links = require("pdog.link_targets")
local next_to = require("pdog.adjacent_window_position")
local open_windows = require("pdog.open_windows")
local opener = require("pdog.resource_opener")
local symbols = require("pdog.symbols")
local palettes = require("ui.palette")
local reaching = require("pdog.resource_client")
local global_keys = require("keys.global_shortcuts")
local notices = require("pdog.notice_window")
local placed = require("window.saved_position")
local recently_closed = require("pdog.recently_closed")
local pasting = require("pdog.clipboard_actions")
local percent = require("web.percent_encoding")
local origins = require("pdog.download_origin")
local results = require("results")
local helds = require("pdog.drop_preview")
local stands = require("window.desktop_window_positions")
local hidings = require("pdog.hiding")
local drop_surfaces = require("pdog.drop_surface")
local seens = require("pdog.theme")
local selections = require("window.data_exchange")
local shipped = require("pdog.default_configuration")
local slots = require("actions.menu_slot_assignment")
local sources = require("pdog.palette_sources")
local smalls = require("pdog.thumbnails")
local link_files = require("files.internet_shortcuts")
local naming = require("data_transfer.suggested_file_names")
local property = require("search.property")
local taking = require("data_transfer.received_data")
local texts_at = require("pdog.file_texts")
local thing = require("pdog.resource")
local presentations = require("pdog.presentation")
local typing = require("ui.text_field_renderer")
local own_settings = require("pdog.settings")
local thing_windows = require("pdog.resource_window")
-- pdog.startup.main chooses what implements these.
--: local unsaved_changes_copies = require("pdog.unsaved_changes_in_copies")
--: local unsaved_file_contents = require("pdog.unsaved_file_contents")
--: local unsaved_changes_offers = require("pdog.offers_with_unsaved_changes")
--: local unsaved_changes_writing = require("pdog.copying_with_unsaved_changes")
--: local draft_actions = require("pdog.undoable_actions_for_drafts")
--: local draft_files_module = require("pdog.draft_files")
--: local draft_access_module = require("pdog.draft_access_for_actions")
--: local draft_keeping = require("pdog.drafts_set_aside")
--: local execute_permission = require("files.execute_permission")
--: local remote_file_transfers = require("pdog.remote_file_transfer")
--: local screenshot_draft_storages = require("image.screenshot_draft_storage")
--: local shown_file_replacing = require("pdog.replacing_shown_files")
local stepping = require("pdog.neighbor_navigation")
local travels = require("pdog.navigation")
local versions_of = require("pdog.versions")
local visits = require("pdog.navigation_history")
local ui_windows = require("ui.window")
--: local window_control_rows = require("pdog.window_control_rows")
local trashes = require("files.trash")
local usages = require("actions.usage_tracker")
local values = require("web.json_validation")
local way = require("pdog.viewer")
local written = require("pdog.edited_texts")
local keepings = require("pdog.persistent_references")
local json_codec_types = require("web.json_codec_types")
--: local disk = require("pdog.disk")

local M = {}

--: local Json = json.Json
--: local Thing = thing.Resource
--: local Own = thing_windows.ResourceWindow
--: Shipped = {
--:   anywhere = Map(String, global_keys.ShortcutTrigger),
--:   sources = Map(String, shipped.Source),
--:   most_buttons = Number,
--:   changes = List(String),
--:   offers = List(String),
--:   groups = List(offered.Group),
--:   people = Map(String, shipped.Person),
--:   bindings = List(bindings.Binding),
--:   drops = Map(String, String),
--:   slots = Map(String, List(String)),
--:   layout = arounds.Layout,
--:   blank = pixel_images.PixelImage,
--: }
--: is_data_type(Shipped)
-- indexes: folders: pdog.indexed_folders'. open(bindings, pending): opens pdog.indexed_window -> nil, or why it can't
--: Indexes = { folders = indexed_folders.IndexedFolders, open = Function({ bindings.BindingIndex, Optional(String) }, { Optional(String) }) }
--: is_data_type(Indexes)
-- has(path): whether that folder is one. set(path, is_one) -> nil, or why it couldn't be kept has_texts(path): whether the texts of its files are found, too, as it has an index
local Notebooks = {} --: is_interface(Notebooks)
function Notebooks.has(folder_path)
	--: is(folder_path, String)
	--: returns(Boolean)
end
function Notebooks.set(folder_path, is_notebook_folder)
	--: is(folder_path, String); is(is_notebook_folder, Boolean)
	--: returns(Optional(String))
end
function Notebooks.has_texts(path)
	--: is(path, String)
	--: returns(Boolean)
end
-- hint(what, action, preferred): how the person sets a key where the desktop gives none. what: what it does, for people; action: the id of the one that it starts, nil for search
local Anywhere = {} --: is_interface(Anywhere)
Anywhere.keys = {} --: is_interface_field(Anywhere.keys, Optional(Function({}, { global_keys.GlobalShortcuts })))
function Anywhere.hint(shortcut_purpose, action_id, preferred_shortcut_trigger)
	--: is(shortcut_purpose, String); is(action_id, Optional(String)); is(preferred_shortcut_trigger, Optional(global_keys.ShortcutTrigger))
	--: returns(String)
end
-- first: the same as run, and it tells when what must be over before other windows open is over.
-- by: the same as run, with what lets its window come to the front (window.window's ask_to_show)
-- asked: for one that only another program can start, as it takes arguments and whoever asked gets its result (docs/asking.md): what was given, by the names of its needs,
--   that token, who asked, and what `first` gets. It calls the asker's finish itself
-- of: the name of what it concerns.
--: General = {
--:   of = Optional(String),
--:   label = Optional(String),
--:   id = String,
--:   run = Function({}, {}),
--:   first = Optional(Function({ Function({}, {}) }, {})),
--:   by = Optional(Function({ Optional(String) }, {})),
--:   asked = Optional(Function({ Map(String, Json), Optional(String), asking.Asker, Function({}, {}) }, {})),
--: }
--: is_data_type(General)
-- target_of(at): the address of what a link leads to, with every link on the way resolved; the same address if there is none, or if the target doesn't exist
-- pick_color: as in pdog.viewer. copy_color(): picks a color and copies it as text, without a window. lists: actions that open lists that aren't folders (pdog.startup.lists)
-- capture_screen(told): takes a picture of all screens (pdog.startup.capture): told(the content of its draft file, nil, what the person should know about it or nil,
--   what to call with the path of that file or nil); told(nil, why); told(nil, nil): the person refused. nil: not possible here
-- write_file(path, bytes): writes a file where another program asked for one; why, if it can't. nil: not here
-- blank_picture(): the content of a PNG file with nothing on it, to draw on; nil: none can be made here
-- create_external_question_source(question_access): Also returns a function to call when the questions, or what is known about them, may have changed.
-- drafts(): the path of the folder for things that have no place yet, which is created if necessary, or nil and why. drafts_path: the same path, whether or not it exists
-- drafts_set_aside: for Undo. wait_until_screenshot_draft_is_stored(path, on_stored), create_png_of_screenshot_draft(path, on_png_created): image.screenshot_draft_storage's
-- origin_of: pdog.download_origin'. open_link(address, told): in the browser. told(why) if it can't. download: pdog.downloads'
-- is_gone(at): pdog.address_resolution's: nothing was at this address when it was looked for last; nil: nobody looks
-- stands(): window.desktop_window_positions' DesktopWindowService, or nil
-- versions: check(told): told() once the program's files are newer than what runs. restart(): it's to start again once it has ended. nil: neither is possible
-- loses_changes(): whether what is changed now is gone when the computer starts anew (pdog.startup.main)
--: Options = {
--:   loses_changes = Function({}, { Boolean }),
--:   remote = Optional(remote_places.Places),
--:   licenses = Optional(String),
--:   drop_draft = Function({ String }, {}),
--:   blank_picture = Optional(Function({}, { String })),
--:   write_file = Optional(Function({ String, String }, { Optional(String) })),
--:   settings_subjects_of_windows = settings_subjects.SettingsSubjectsOfWindows,
--:   update_paths_in_settings_of_browsers = Function({ Function({ String }, { Optional(String) }) }, {}),
--:   create_control_rows_of_file_type = Optional(window_control_rows.CreateWindowControlRows),
--:   create_external_question_source = Function({ external_question_sources.ExternalQuestionAccess }, { external_question_sources.ExternalQuestionSource, Function({}, {}) }),
--:   capture_screen = Optional(Function({ Function({ Optional(String), Optional(String), Optional(String), Optional(Function({ Optional(String) }, {})) }, {}) }, {})),
--:   drafts = Function({}, { Optional(String), Optional(String) }),
--:   drafts_path = String,
--:   create_unsaved_changes_in_copies = Function({ unsaved_changes_copies.UnsavedChangesInCopiesDependencies }, { unsaved_changes_copies.UnsavedChangesInCopies }),
--:   unsaved_file_contents_constructor = Function({ unsaved_file_contents.UnsavedFileContentsDependencies }, { unsaved_file_contents.UnsavedFileContents }),
--:   unsaved_changes_offers_constructor = Function({ unsaved_changes_offers.OtherProgramAccessForCopies, unsaved_file_contents.UnsavedFileContents, Function({ String, unsaved_file_contents.CapturedFile, Function({ Optional(String) }, {}) }, {}) }, { unsaved_changes_offers.UnsavedChangesInOffers }),
--:   unsaved_changes_writing_constructor = Function({ unsaved_changes_writing.DiskFileAccessForCopies, Map(String, unsaved_file_contents.CapturedFile) }, { doing.Files }),
--:   remove_file_or_link_of_computer = Function({ String }, { Optional(String) }),
--:   copy_execute_permission = Function({ String, String }, { Optional(String) }),
--:   create_undoable_actions_for_drafts = Function({ draft_actions.DraftAccess }, { draft_actions.UndoableActionsForDrafts }),
--:   create_draft_files = Function({ draft_files_module.DraftFilesDependencies }, { draft_files_module.DraftFiles }),
--:   screenshot_draft_file_extension = String,
--:   create_draft_access = Function({ draft_access_module.DraftAccessDependencies }, { draft_actions.DraftAccess }),
--:   create_shown_file_replacer = Function({ shown_file_replacing.ShownFileReplacerDependencies }, { draft_actions.ShownFileReplacer }),
--:   drafts_set_aside = draft_keeping.DraftsSetAside,
--:   window_replacements = thing_windows.WindowReplacements,
--:   wait_until_screenshot_draft_is_stored = Function({ String, Function({ Optional(String) }, {}) }, {}),
--:   create_png_of_screenshot_draft = Function({ String, Function({ Optional(String), String }, {}) }, {}),
--:   identifier_of_running_program = String,
--:   move_all = Optional(Function({ String, String, List(folders.EntryMoveRequest), Function({ List(folders.MovedEntry), String }, {}) }, {})),
--:   given_place = Function({ String }, { Optional(String) }),
--:   open_inside = Function({ opener.Inside, results.ResultCallback(folders.Folder) }, { results.Operation }),
--:   open_place = Optional(Function({ String, results.ResultCallback(folders.Folder) }, { results.Operation })),
--:   room = Function({ String }, { Optional(Number) }),
--:   packing = Optional(packings.ArchivePacker),
--:   list = Function({ String, Optional(listed.Listed), Function({ Optional(listed.Listed), String }, {}), Optional(Boolean) }, {}),
--:   measure = Optional(Function({ String }, { Optional(listing.Listing) })),
--:   mount_image = Optional(Function({ String, Function({ Optional(String), String }, {}) }, {})),
--:   file_system_of = Function({ String }, { Optional(Number) }),
--:   versions = Optional(versions_of.Versions),
--:   stands = Function({}, { Optional(stands.DesktopWindowService) }),
--:   hiding = hidings.Hiding,
--:   origin_of = Optional(Function({ String }, { Optional(thing_windows.Origin) })),
--:   open_link = Optional(Function({ String, Function({ String }, {}) }, {})),
--:   is_gone = Optional(Function({ String }, { Boolean })),
--:   find_item_containing_folder = containing_folders.FindItemContainingFolder,
--:   create_random_name = Function({}, { String }),
--:   dragged_items = dragged_items.DraggedItems,
--:   keeping = Optional(keepings.Keeping),
--:   download = Optional(Function({ String, Function({ Optional(pasting.Downloaded), Optional(String) }, {}) }, { results.Operation })),
--:   target_of = Function({ String }, { String }),
--:   color_dialog = Optional(color_choosers.ColorDialog), palette = Optional(List(color_choosers.NamedColor)), pick_color = Optional(color_choosers.ScreenColorPicker),
--:   copy_color = Optional(Function({}, {})),
--:   lists = Optional(List(General)),
--:   notebooks = Optional(Notebooks),
--:   anywhere = Optional(Anywhere),
--:   sources = Optional(List(sources.Source)),
--:   indexes = Optional(Indexes),
--:   copies = copying.Copies,
--:   places = Map(String, saved_searches.Place),
--:   shelf = shelves.OnShelf,
--:   properties = Optional(set_properties.SetProperties),
--:   started_extensions = Optional(starting_extensions.StartedExtensions),
--:   conditions = Optional(Function({ Function({}, { List(String) }) }, { finders.Conditions })),
--:   searches = Optional(saved_searches.SavedSearches),
--:   hold_ending = Optional(Function({ Boolean }, {})),
--:   clock = Function({}, { arranging.Clock }),
--:   written = Optional(arranging.PropertyFormatter),
--:   open_with = Optional(thing_windows.OpenWith),
--:   action_switches = List(switches.ActionSwitch),
--:   present = Function({ bindings.BindingIndex }, { presentations.Presentation }),
--:   reach = reaching.ResourceClient,
--:   types = described.TypeDescriptions,
--:   ways = List(way.Viewer),
--:   smalls = smalls.Smalls,
--:   shipped = Shipped,
--:   look = looks.Looks,
--:   settings_file = Function({}, { Optional(String), String }),
--:   settings = own_settings.Settings,
--:   applied = Function({ String }, { Optional(way.Applied) }),
--:   share = Optional(Function({ String, bindings.BindingIndex }, { Optional(String) })),
--:   windows = ui_windows.Windows,
--:   person = elements.UserPreferences,
--:   person_of = Optional(Function({ Function({}, { seens.Theme }) }, { elements.UserPreferences })),
--:   trash = trashes.Trash,
--:   shown = Function({ String }, { String }),
--:   file_with = Function({ String, String }, { Optional(String) }),
--:   follow = following.Follow,
--:   date_text = Function({}, { String }),
--:   home = String,
--:   parse_typed_save_path = Function({ String }, { Optional(parsing.ParsedSavePath), String }),
--:   create_read_only_item_access = Function({ reaching.ResourceClient, described.TypeDescriptions }, { item_access.ReadOnlyItemAccess }),
--:   create_save_destination_lookup = Function({ destination_lookup.SaveDestinationLookupDependencies }, { destination_lookup.SaveDestinationLookup }),
--:   create_existing_file_replacement_decision = Function({ replacing.ReplacementDecisionDependencies }, { replacing.ReplacementDecision }),
--:   create_status_line_prompt_host = Function({ Function({}, {}) }, { prompts.StatusLinePromptHost }),
--:   create_status_line_prompt_view = Function({ prompts.StatusLinePromptViewDependencies }, { prompts.StatusLinePromptView }),
--:   create_new_item_saving = Function({ new_item_saving_module.NewItemSavingDependencies }, { new_item_saving_module.NewItemSaving }),
--:   own = Function({}, { Optional(String), Optional(String) }),
--:   is_file = Function({ String }, { Boolean }),
--:   read_file = Function({ String }, { Optional(String), Optional(String) }),
--:   kind = Function({ String }, { Optional(String) }),
--:   make_folders = Function({ String }, { Optional(String) }),
--:   entry_transfers = disk_folder.EntryTransfers,
--:   folder = Function({ String }, { folders.Folder }),
--:   find = Function({ Function({}, { List(looking.Root) }) }, { looking.Look }),
--:   journal = journals.Journal,
--:   history = Optional(histories.Record),
--:   now_unix_seconds = Function({}, { Number }),
--:   now_ms = Function({}, { Number }),
--:   wake = Function({ Function({}, {}), Optional(Number) }, {}),
--:   log = Function({ String }, {}),
--: }
--: is_data_type(Options); extends(Options, settings_subjects.SettingsSubjectsOfWindowsDependency)
--: extends(Options, thing_windows.WindowReplacementsDependency); extends(Options, containing_folders.FindItemContainingFolderDependency); extends(Options, dragged_items.DraggedItemsDependency)
--: extends(Options, draft_keeping.DraftsSetAsideDependency); extends(Options, screenshot_draft_storages.StoredScreenshotDraftAccess); extends(Options, execute_permission.CopyExecutePermissionDependency)
--: extends(Options, remote_file_transfers.RandomNameDependency)
--: extends(thing_windows.ResourceWindow, deleting.From)
--: extends(thing_windows.ResourceWindow, settings_editors.ShowChangedLayerDependency); extends(Program, settings_editors.ShowChangedLayerDependency)
--: extends(thing_windows.ResourceWindow, trash_places.From)
--: Program = {
--:   remote_changed = Function({ String }, {}),
--:   look_again = Function({ String }, {}),
--:   act = Function({ String, String, Optional(String), asking.Asker, Function({}, {}) }, {}),
--:   capture_screen = Function({}, {}),
--:   show_waiting = Function({}, {}),
--:   follow_keys = Function({}, {}),
--:   offered_without_window = Function({ List(String) }, { List(OfferedAction) }),
--:   dropped = Function({ selections.DataOffer, Optional(presentations.Spot) }, {}),
--:   stays = Function({}, { Boolean }),
--:   start = Function({}, {}),
--:   say = Function({ String }, {}),
--:   show_changed_layer = Function({ String }, {}),
--:   key_binding_index = bindings.BindingIndex,
--:   external_question_source = external_question_sources.ExternalQuestionSource,
--:   notify = Function({ String, Function({}, {}) }, {}),
--:   asked = Function({ List(String), Optional(String) }, {}),
--:   show_shelf = Function({ Optional(String) }, {}),
--:   toggle_windows = Function({}, {}),
--:   is_opening = Function({}, { Boolean }),
--:   quit = Function({}, {}),
--:   is_ending = Function({}, { Boolean }),
--:   finish = Function({}, {}),
--:   rewrite_all_typed_texts = Function({}, {}),
--:   open_list = Function({ finders.SearchableList }, { Optional(finders.Finder) }),
--:   open = Function({ String, String }, {}),
--:   front = Function({}, { Optional(String) }),
--:   confirm = Function({ confirms.Asked }, {}),
--:   small = Function({ String }, { Optional(palettes.ItemThumbnail) }),
--:   search = looking.Look,
--:   searched_folders = Function({}, { List(String) }),
--: }
--: extends(Program, external_question_sources.ExternalQuestionSourceDependency)
-- key: pdog.persistent_references's, of the file or folder.
--: Recent = { key = String, is_folder = Boolean }
--: OfferedAction = { offered_id = String, offered_label = String }

local KIND = "folders.folder.Folder"
-- The delay between a change and saving it (ms). Typed text is saved immediately.
local KEEP_MS = 1000

local function nothing() end
local MOST_RECENT = 30
-- When the program starts, how long each window waits for the previous one (ms).
local PATIENCE_MS = 300
-- How often, and after how long, a new window is asked again for its place.
-- How far a reopened window is moved from one that covers its place: about the height of a title bar (logical pixels).
local TITLE_BAR = 32
local PLACE_TRIES, PLACE_AGAIN_MS = 10, 50
-- How long another program may take to say where something is from. What it gives itself may take longer.
local ANSWER_MS = 1000
-- What the program has just closed, such as the search window, fades out for this long on some desktops, and would be in a picture of the screen (as in pdog.eyedropper).
local FADED_MS = 200
-- Where a file is from, as browsers, wget and curl write it down (freedesktop.org, CommonExtendedAttributes).
-- The delay until a message says that something is being opened, and the interval for repeating it, because messages in windows disappear by themselves (ms).
local LOADING_MS, AGAIN_MS = 600, 4000

local function object(fields)
	--: is(fields, Map(String, Json))
	--: returns(Json)
	return { discriminator = "object", fields = fields }
end

local function name_of(path)
	--: is(path, String)
	--: returns(String)
	return path:match("([^/]+)/*$") or path
end

-- Identifies a thing in the saved state.
local function key_of(disk_addresses, at)
	--: is(disk_addresses, disk.DiskAddresses); is(at, String)
	--: returns(String)
	return disk_addresses.path_from_address(at) or at:match("^[^#]*") or at
end

function M.new(folder_change_json_codecs, disk_addresses, expected_content_size_json_codec, file_byte_range_codec, o)
	--: is(folder_change_json_codecs, json_codec_types.FolderChangeJsonCodecs)
	--: is(disk_addresses, disk.DiskAddresses)
	--: is(expected_content_size_json_codec, json_codec_types.ExpectedContentSizeJsonCodec)
	--: is(file_byte_range_codec, json_codec_types.FileByteRangeCodec); is(o, Options)
	--: returns(Program)
	local reach, all, recent, is_due, is_ending, opening = o.reach, {}, {}, false, false, 0
	--: is(all, List(Own)); is(recent, List(Recent)); is(opening, Number)
	-- not_shown: things that couldn't be opened this time, for example because a disk isn't connected. They're kept for the next start.
	local not_shown, left = {}, {} --: is(not_shown, List(Json)); is(left, List(Json))
	-- waiting: things that don't have their window yet, by index in `left`. leaving: closed windows whose last changes aren't finished yet, by number. put_away: the ones that the user has closed.
	local waiting, leaving, put_away = {}, {}, {} --: is(waiting, Map(Number, Json)); is(leaving, Map(Number, Json)); is(put_away, Set(Number))
	-- The text in the command palette, if it's open.
	local finding = nil --: is(finding, Optional(String))
	local finder = nil --: is(finder, Optional(finders.Finder))
	local use_state, slot_state = {}, {}
	local recently_used_action_ids_by_view_id = {} --: is(recently_used_action_ids_by_view_id, Map(String, List(String)))
	local saved_contextual_action_use_by_view_id = {} --: is(saved_contextual_action_use_by_view_id, Map(String, Json))
	-- As in the table `desktop` of the settings: whether a key of the desktop calls up the search window, and whether the program stays when its last window closes. Both are off until the person turns them on.
	-- drops: whether what is dropped where no window is opens here (pdog.drop_surface). Off as well, as it takes clicks.
	local has_key, stays, drops = false, false, false --: is(has_key, Boolean); is(stays, Boolean); is(drops, Boolean)
	-- Whether they have been told that what they copy is remembered.
	local knows_copies, introduction = false, nil --: is(knows_copies, Boolean); is(introduction, Optional(String))
	-- What was picked in the search window, by the text that was typed for it.
	local chosen_state = sources.no_choices()
	--: is(use_state, usages.UsageByContext); is(slot_state, slots.SlotsByContext)

	-- Saved state ---------------------------------------------------------------------------------------------

	-- What lasts beyond a run has each thing as its key, so that it's the same thing after another program moved it. Without it, a thing is kept as its address.
	local kept = o.keeping or require("pdog.persistent_references").new({})
	-- Where a kept thing is by now, as its address, after a look at whether it's still where it was.
	local function at_now(key)
		--: is(key, String)
		--: returns(String)
		kept.look(key)
		return kept.at(key)
	end
	local function kept_visits(was)
		--: is(was, Optional(Json))
		--: returns(visits.Visits)
		return require("pdog.address_references").visits(visits.new(was), kept)
	end
	local function recent_path(one)
		--: is(one, Recent)
		--: returns(Optional(String))
		return disk_addresses.path_from_address(kept.at(one.key))
	end
	-- A window's state as it's written, with the key of its thing where its address is. The state of a window that isn't open stays so, as its thing can be moved meanwhile.
	local function with_at(state, at_of)
		--: is(state, Json); is(at_of, Function({ String }, { String }))
		--: returns(Json)
		if type(state) ~= "table" or state.discriminator ~= "object" or type(state.fields.at) ~= "string" then return state end
		local fields = {} --: is(fields, Map(String, Json))
		for name, one in pairs(state.fields) do fields[name] = one end
		fields.at = at_of(values.expect_text(state.fields.at))
		return { discriminator = "object", fields = fields }
	end
	local saved = o.journal:load()
	pcall(function()
		if saved == nil then return end
		-- Saved state contains the names of types. These have been renamed since.
		local contexts_by_former_name = {
			["type:finding.listing.Row"] = "type:search.item_list.Row",
			["type:running.program_rows.Row"] = "type:processes.program_rows.Row",
		} --: is(contexts_by_former_name, Map(String, String))
		local f = values.expect_fields(saved)
		if f.windows ~= nil then left = values.expect_items(f.windows) end
		if f.finding ~= nil then finding = values.expect_text(f.finding) end

		if f.knows_copies ~= nil then knows_copies = values.expect_boolean(f.knows_copies) end
		if f.recent ~= nil then
			for _, one in ipairs(values.expect_items(f.recent)) do
				local r = values.expect_fields(one)
				recent[#recent + 1] = { key = values.expect_text(r.key), is_folder = values.expect_boolean(r.is_folder) }
			end
		end
		if f.use ~= nil then
			for name, one in pairs(values.expect_fields(f.use)) do
				local c, uses = values.expect_fields(one), {} --: is(uses, Map(String, usages.ActionUsage))
				for id, use in pairs(values.expect_fields(c.uses)) do
					local u = values.expect_fields(use)
					uses[id] = { weight = values.expect_number(u.weight), last_use_clock = values.expect_number(u.at) }
				end
				use_state[contexts_by_former_name[name] or name] = { clock = values.expect_number(c.clock), usage_by_action_id = uses }
			end
		end
		if f.recently_used_actions ~= nil then
			for view_id, saved_action_ids in pairs(values.expect_fields(f.recently_used_actions)) do
				local action_ids = {} --: is(action_ids, List(String))
				for i, action_id in ipairs(values.expect_items(saved_action_ids)) do action_ids[i] = values.expect_text(action_id) end
				recently_used_action_ids_by_view_id[view_id] = action_ids
			end
		end
		if f.contextual_action_use ~= nil then
			for view_id, contextual_action_use in pairs(values.expect_fields(f.contextual_action_use)) do saved_contextual_action_use_by_view_id[view_id] = contextual_action_use end
		end
		if f.chosen ~= nil then
			local function uses_of(one)
				--: is(one, Optional(Json))
				--: returns(sources.Uses)
				local c, uses = values.expect_fields(one), {} --: is(uses, Map(String, sources.Use))
				for id, use in pairs(values.expect_fields(c.uses)) do
					local u = values.expect_fields(use)
					uses[id] = { weight = values.expect_number(u.weight), at = values.expect_number(u.at) }
				end
				return { clock = values.expect_number(c.clock), uses = uses }
			end
			local c = values.expect_fields(f.chosen)
			-- A list, as the order says which text goes first once there are too many.
			for _, one in ipairs(values.expect_items(c.typed)) do
				local t = values.expect_fields(one)
				local text = values.expect_text(t.text)
				chosen_state.typed[text] = uses_of(t.uses)
				chosen_state.order[#chosen_state.order + 1] = text
			end
			chosen_state.all = uses_of(c.all)
		end
		if f.slots ~= nil then
			for name, one in pairs(values.expect_fields(f.slots)) do
				local s, ids, placed = values.expect_fields(one), {}, {} --: is(ids, Map(Number, String)); is(placed, Set(String))
				for slot, id in pairs(values.expect_fields(s.ids)) do
					local at = tonumber(slot)
					-- Actions that no longer exist lose their slot.
					if at and o.shipped.people[values.expect_text(id)] then ids[at] = values.expect_text(id) end
				end
				for _, id in ipairs(values.expect_items(s.placed)) do placed[values.expect_text(id)] = true end
				slot_state[contexts_by_former_name[name] or name] = { action_ids_by_slot = ids, user_placed_action_ids = placed, serialized_initial_slots = s.began ~= nil and values.expect_text(s.began) or nil }
			end
		end
		if f.settings ~= nil then o.settings.restore(f.settings) end
	end)

	local save_soon = nil --: is(save_soon, Optional(Function({}, {})))
	local done_in = require("pdog.address_references").wrap_edited_texts(written.new({ journal = o.journal, saved = type(saved) == "table" and saved.discriminator == "object" and saved.fields.written or nil, now_unix_seconds = o.now_unix_seconds, now_ms = o.now_ms, wake = o.wake, changed = function() if save_soon then save_soon() end end, trouble = function(why)
		o.log("Unsaved changes can't be backed up: " .. why)
		for _, one in ipairs(all) do one.show_message("Can't back up unsaved changes: " .. why .. ". Save the file to keep them.") end
	end }), kept, function(path) return disk_addresses.entry_address_from_path(reach, path) end, disk_addresses.path_from_address)
	local draft_files = o.create_draft_files({ drafts_folder_path = o.drafts_path, path_from_address = disk_addresses.path_from_address, does_file_exist = function(path) return o.kind(path) ~= nil end, get_persistent_key = kept.key, find_persistent_key = kept.key_at,
		saved_screenshot_titles = type(saved) == "table" and saved.discriminator == "object" and saved.fields.screenshot_draft_titles or nil })
	-- Its entries have a key as their address.
	local closed = recently_closed.new({ saved_state = type(saved) == "table" and saved.discriminator == "object" and saved.fields.closed or nil, now_unix_seconds = o.now_unix_seconds })
	-- Windows, by id, that end without the person having closed them for good or bad: what they showed is answered, or they open anew.
	local is_passing = {} --: is(is_passing, Set(Number))
	-- Those that are shown in a part of another window (open_inside); whether their state is in done_in.
	local insides = {} --: is(insides, Map(Own, Boolean))
	-- done(): it's on the disk, or failed.
	-- What a tab's state says about its window (pdog.tabs), once there are tabs.
	local tab_state = function(_, out) return out end --: is(tab_state, Function({ Own, Json }, { Json }))
	local take_as = function(_) return nil end --: is(take_as, Function({ selections.DataOffer }, { Optional(String) }))
	local take_tabs = function(_, _) end --: is(take_tabs, Function({ selections.DataOffer, Own }, {}))
	local end_tabs = function(_) end --: is(end_tabs, Function({ List(Own) }, {}))
	local put_out = function(_, _, _) end --: is(put_out, Function({ String, Own, Optional(presentations.Spot) }, {}))
	local function keep(done)
		--: is(done, Function({}, {}))
		--: returns()
		local open, lines, use, placed_in = {}, {}, {}, {}
		--: is(open, List(Json)); is(lines, List(Json)); is(use, Map(String, Json)); is(placed_in, Map(String, Json))
		for i, one in ipairs(all) do open[i] = tab_state(one, one.serialize_state()) end
		local function written_out()
			--: returns()
			for i, one in ipairs(open) do open[i] = with_at(one, kept.key) end
		end
		for one in pairs(insides) do
			local key, is_elsewhere = key_of(disk_addresses, one.resource.address), false
			for _, other in ipairs(all) do is_elsewhere = is_elsewhere or one.is_shared() and other.is_shared() and key_of(disk_addresses, other.resource.address) == key end
			if not is_elsewhere then
				insides[one] = true
				done_in.stands(key, one.serialize_state(), one.is_unsaved())
			end
		end
		local numbers = {} --: is(numbers, List(Number))
		for number in pairs(leaving) do numbers[#numbers + 1] = number end
		table.sort(numbers)
		for _, number in ipairs(numbers) do open[#open + 1] = leaving[number] end
		for i in ipairs(left) do open[#open + 1] = waiting[i] end
		for _, one in ipairs(not_shown) do open[#open + 1] = one end
		written_out()
		for i, one in ipairs(recent) do lines[i] = object({ key = one.key, is_folder = one.is_folder }) end
		for name, context in pairs(use_state) do
			local uses = {} --: is(uses, Map(String, Json))
			for id, one in pairs(context.usage_by_action_id) do uses[id] = object({ weight = one.weight, at = one.last_use_clock }) end
			use[name] = object({ clock = context.clock, uses = object(uses) })
		end
		for name, own in pairs(slot_state) do
			local ids, placed = {}, {} --: is(ids, Map(String, Json)); is(placed, List(Json))
			for slot, id in pairs(own.action_ids_by_slot) do ids[tostring(slot)] = id end
			for id in pairs(own.user_placed_action_ids) do placed[#placed + 1] = id end
			placed_in[name] = object({ ids = object(ids), placed = { discriminator = "list", items = placed }, began = own.serialized_initial_slots or "" })
		end

		local function uses_out(own)
			--: is(own, sources.Uses)
			--: returns(Json)
			local uses = {} --: is(uses, Map(String, Json))
			for id, one in pairs(own.uses) do uses[id] = object({ weight = one.weight, at = one.at }) end
			return object({ clock = own.clock, uses = object(uses) })
		end
		local typed = {} --: is(typed, List(Json))
		for _, text in ipairs(chosen_state.order) do
			local own = chosen_state.typed[text]
			if own then typed[#typed + 1] = object({ text = text, uses = uses_out(own) }) end
		end
		local recently_used_actions = {} --: is(recently_used_actions, Map(String, Json))
		for view_id, action_ids in pairs(recently_used_action_ids_by_view_id) do
			local saved_action_ids = {} --: is(saved_action_ids, List(Json))
			for i, action_id in ipairs(action_ids) do saved_action_ids[i] = action_id end
			recently_used_actions[view_id] = { discriminator = "list", items = saved_action_ids }
		end
		if not is_ending then finding = finder and finder.words() end
		o.journal:keep(object({ screenshot_draft_titles = draft_files.serialize_screenshot_titles(), recently_used_actions = object(recently_used_actions), contextual_action_use = object(saved_contextual_action_use_by_view_id), settings = o.settings.out(), finding = finding, knows_copies = knows_copies, written = done_in.out(), closed = closed.serialize_state(), windows = { discriminator = "list", items = open }, recent = { discriminator = "list", items = lines }, use = object(use), chosen = object({ typed = { discriminator = "list", items = typed }, all = uses_out(chosen_state.all) }), slots = object(placed_in) }), done)
	end
	-- At logout, windows are told to end, and what changed in the last second would be lost.
	local hold_ending = o.hold_ending or function() end
	local function keep_now()
		if not is_due then return end
		is_due = false
		keep(function() hold_ending(is_due) end)
	end
	local function save()
		if is_due or is_ending then return end
		is_due = true
		hold_ending(true)
		o.wake(keep_now, o.now_ms() + KEEP_MS)
	end
	-- What they have to know about the clipboard history has been shown.
	local function introduced()
		knows_copies, introduction = true, nil
		save()
	end
	save_soon = save
	o.settings.changed(save)
	local usage = usages.create_usage_tracker(use_state, save)
	local chosen = sources.create_choice_history(chosen_state, save)
	local by_use = slots.create_slot_assigner({ is_manual_placement_only = function(id)
		local person = o.shipped.people[id]
		return person ~= nil and person.is_excluded_from_quick_access == true
	end, find_group = function(id)
		local person = o.shipped.people[id]
		return person and person.slot_group
	end, slot_count = markings.SLOT_COUNT, usage_tracker = usage, slots_by_context = slot_state, on_slots_changed = save })
	-- Those who have this table look into it each time, so it stays the same one when the settings change.
	local bound = bindings.create_binding_index(o.shipped.bindings, {}, nil)
	o.settings.follow(function(settings)
		local own_keys, own_pointer = settings.key_bindings.value, settings.pointer_bindings.value
		local new = bindings.create_binding_index(key_setting.with_own(o.shipped.bindings, key_setting.named(own_keys, own_pointer), function(id) return o.shipped.people[key_setting.action_of(id)] ~= nil end), own_keys, own_pointer)
		bound.bindings_by_input, bound.first_key_by_command_id, bound.applies_in_text_by_command_id, bound.active_while_pressed_command_ids, bound.pointer_inputs_by_key = new.bindings_by_input, new.first_key_by_command_id, new.applies_in_text_by_command_id, new.active_while_pressed_command_ids, new.pointer_inputs_by_key
		typing.set_key_bindings(own_keys)
		return {}
	end)
	local window_control_rows_by_view_id = {} --: is(window_control_rows_by_view_id, Map(String, window_control_rows.WindowControlRowsOfFileType))
	local function create_rows_of_window(view_id, read_settings_subject)
		--: is(view_id, String); is(read_settings_subject, Function({}, { settings_editors.SettingsSubject }))
		--: returns(Optional(window_control_rows.WindowControlRows))
		local create_window_control_rows = o.create_control_rows_of_file_type
		local rows_of_view = window_control_rows_by_view_id[view_id] or create_window_control_rows and create_window_control_rows({
			view_id_of_shown_type = view_id, saved_recently_used_action_ids = recently_used_action_ids_by_view_id[view_id] or {}, saved_contextual_action_use = saved_contextual_action_use_by_view_id[view_id],
			save_recently_used_action_ids = function(action_ids)
				recently_used_action_ids_by_view_id[view_id] = action_ids
				save()
			end,
			save_contextual_action_use = function(contextual_action_use)
				saved_contextual_action_use_by_view_id[view_id] = contextual_action_use
				save()
			end,
		}) or nil
		window_control_rows_by_view_id[view_id] = rows_of_view
		return rows_of_view and rows_of_view.create_rows_of_window(read_settings_subject)
	end
	local function erase_action_suggestion_history()
		--: returns()
		for _, rows_of_view in pairs(window_control_rows_by_view_id) do rows_of_view.action_use_history_eraser.erase_action_use_history() end
		-- Also what is saved for the types that no window has shown since the start.
		for view_id in pairs(recently_used_action_ids_by_view_id) do recently_used_action_ids_by_view_id[view_id] = nil end
		for view_id in pairs(saved_contextual_action_use_by_view_id) do saved_contextual_action_use_by_view_id[view_id] = nil end
		save()
	end
	-- Set below, as it asks first.
	local ask_to_clear_action_suggestion_history = nil --: is(ask_to_clear_action_suggestion_history, Optional(Function({}, {})))
	local windows = o.present(bound)
	local key_setter = nil --: is(key_setter, Optional(key_setting.Setter))

	-- Open things ------------------------------------------------------------------------------------------------

	local function remember(at, is_folder)
		--: is(at, String)
		--: is(is_folder, Boolean)
		--: returns()
		if not disk_addresses.path_from_address(at) then return end
		local key = kept.key(at)
		for i, one in ipairs(recent) do
			if one.key == key then
				table.remove(recent, i)
				break
			end
		end
		table.insert(recent, 1, { key = key, is_folder = is_folder })
		if #recent > MOST_RECENT then table.remove(recent) end
		save()
	end
	-- The new path of something that was at `path`, after `from` was renamed to `to`; nil if it isn't affected.
	local function after(path, from, to)
		--: is(path, String); is(from, String); is(to, String)
		--: returns(Optional(String))
		if path == from then return to end
		return path:sub(1, #from + 1) == from .. "/" and to .. path:sub(#from + 1) or nil
	end
	local open_place = o.open_place
	local here = files_here(disk_addresses, { between = open_place and require("pdog.remote_file_transfer")(disk_addresses, { create_random_name = o.create_random_name, reach = reach, folder = o.folder, place = open_place }) or nil, entry_transfers = o.entry_transfers, reach = reach, folder = o.folder, trash = o.trash, open_inside = o.open_inside, room = o.room, wake = o.wake, now_ms = o.now_ms, packing = o.packing })
	-- Files for other programs with what things in an archive are, which have no path (docs/archives.md): each is unpacked once for the version of the archive that it's in.
	local function files_of(things, told)
		--: is(things, List(Thing)); is(told, Function({ Optional(List(String)) }, {}))
		--: returns()
		local paths = {} --: is(paths, List(String))
		local function go_on(i)
			--: is(i, Number)
			--: returns()
			local one = things[i]
			if not one then return told(paths) end
			local place = disk_addresses.inside_of(thing.strip_version(one.address)) and o.given_place(hash.hex_from_bytes(hash.sha256(one.versioned_address)):sub(1, 24))
			if not place then return told(nil) end
			local path = place .. "/" .. one.name
			paths[i] = path
			if o.kind(path) then return go_on(i + 1) end
			local running = here.copy(one, disk_addresses.folder_address_from_path(reach, place), one.name, function(why)
				if why then
					o.log("Can't unpack “" .. one.name .. "” for another program: " .. why)
					return told(nil)
				end
				go_on(i + 1)
			end)
			if not running then told(nil) end
		end
		go_on(1)
	end
	local tools = { now_ms = o.now_ms, wake = o.wake, now_unix_seconds = o.now_unix_seconds } --: is(tools, manys.Tools)
	local many = { of = manys.find_large_selection, whole = function(list, told) return manys.collect_all_items(list, tools, told) end } --: is(many, way.Manys)
	local move_all = o.move_all
	-- Shows a window's thing again where it is by now (travel's again), going through the folder it was opened from where that is by now. after(at) -> the new address of what has moved, or nil.
	-- nil until there is travel.
	local again_at = nil --: is(again_at, Optional(Function({ Own, Function({ String }, { Optional(String), Optional(String) }) }, {})))
	-- A file or folder, with all that is in it, is at another address: this program moved it, or another one did and it was found again (pdog.persistent_references). Whatever keeps
	-- a thing by its key needs nothing here; this is for what shows a thing, and for what is kept by path because people write it so (the settings).
	local function after_move(from_at, to_at)
		--: is(from_at, String); is(to_at, String)
		--: returns()
		local from, to = disk_addresses.path_from_address(from_at), disk_addresses.path_from_address(to_at)
		if not from or not to then return end
		local elsewhere = {} --: is(elsewhere, List(Own))
		for _, one in ipairs(all) do
			local path = disk_addresses.path_from_address(one.resource.address)
			local now = path and after(path, from, to)
			if now then
				one.update_address(now == to and to_at or disk_addresses.entry_address_from_path(reach, now), name_of(now))
				elsewhere[#elsewhere + 1] = one
			end
			if path and from:match("^(.*)/") == path and to:match("^(.*)/") == path then one.renamed(name_of(from), name_of(to)) end
		end
		o.shelf.moved(from, to, after)
		local function moved_to(at)
			--: is(at, String)
			--: returns(Optional(String), Optional(String))
			local path = disk_addresses.path_from_address(at)
			local now = path and after(path, from, to)
			if now then return now == to and to_at or disk_addresses.entry_address_from_path(reach, now), name_of(now) end
			return nil, nil
		end
		local trouble = o.look.appearance_editor.update_moved_addresses(function(path) return after(path, from, to) end)
		if trouble then o.log("The settings of " .. from .. " can't be changed: " .. trouble) end
		o.update_paths_in_settings_of_browsers(function(path) return after(path, from, to) end)
		-- Only once everything that is kept by the address has the new one, as the new view asks for it there.
		local show_again = again_at
		if show_again then for _, one in ipairs(elsewhere) do show_again(one, moved_to) end end
		save()
	end
	kept.follow(function(moves)
		for _, one in ipairs(moves) do
			local to = one.to
			if to then after_move(one.from, to) end
		end
	end)
	local function create_undoable_actions(files)
		--: is(files, doing.Files)
		--: returns(doing.UndoableActions)
		return doing.new({ find_item_containing_folder = o.find_item_containing_folder, folder_change_json_codecs = folder_change_json_codecs, many = many, move_all = move_all and function(from_at, to_at, items, told)
		local from, to = disk_addresses.path_from_address(from_at), disk_addresses.path_from_address(to_at)
		if not from or not to then return told({}, "Moving several items at once isn't supported here.") end
		move_all(from, to, items, told)
	end or nil, path_of = disk_addresses.path_from_address, files = files, resource_client = reach, types = o.types, is_user_facing_function = function(name)
		local person = o.shipped.people[name]
		return person ~= nil and person.of_interface == true
	end, on_resource_moved = function(from_at, to_at)
		kept.moved(from_at, to_at)
		after_move(from_at, to_at)
	end, on_folder_content_changed = function(folder_at)
		local path = disk_addresses.path_from_address(folder_at)
		for _, one in ipairs(all) do if disk_addresses.path_from_address(one.resource.address) == path then one.check_for_changes() end end
	end, another = function(at)
		local path = disk_addresses.path_from_address(at)
		local folder = path and path:match("^(.*)/")
		for _, one in ipairs(all) do
			local own = disk_addresses.path_from_address(one.resource.address)
			if own and (own == path or own == (folder == "" and "/" or folder)) then one.check_for_changes() end
		end
	end })
	end
	local work = create_undoable_actions(here)

	local texts = texts_at.new({ folder = o.folder, written = done_in, now_ms = o.now_ms, at_of = function(path) return disk_addresses.entry_address_from_path(reach, path) end, windows = function()
		local out = {} --: is(out, Map(String, texts_at.Open))
		for _, one in ipairs(all) do
			local path = disk_addresses.path_from_address(one.resource.address)
			-- Of several windows with one file, one where it's a text.
			if path and (not out[path] or one.text()) then out[path] = { field = one.text, is_unsaved = one.is_unsaved, save = one.save } end
		end
		return out
	end })
	-- Until all windows of the last run are open again. What is asked for before start() waits, too.
	local program, is_starting = nil, true --: is(program, Optional(thing_windows.Program)); is(is_starting, Boolean)
	local function notice(text, clicked)
		--: is(text, String); is(clicked, Optional(Function({}, {})))
		--: returns(Optional(Function({}, {})))
		local close, why = notices.open({ seen = function() return o.look.get_theme(nil, nil) end, bindings = bound, windows = o.windows, person = o.person, now_ms = o.now_ms, wake = o.wake, log = o.log }, text, clicked)
		if why then o.log(why) end
		return close
	end

	-- For things that take long to open, such as remote files, or the first picture while a virus scanner checks the program. The message is shown in the front window, or in its own if there is none.
	local slow, said_in, close_notice = {}, nil, nil --: is(slow, List(String)); is(said_in, Optional(Own)); is(close_notice, Optional(Function({}, {})))
	-- How many questions are open (pdog.confirmation_dialog). The notice in a window of its own would lie on one that the opening itself asks, such as for a password.
	local open_questions = 0
	local function tell_slow()
		--: returns()
		local first, front, close = slow[1], all[#all], close_notice
		if close and (not first or front or open_questions > 0) then
			close()
			close_notice = nil
		end
		if not first or is_ending then
			if said_in then said_in.show_message("") end
			said_in = nil
			return
		end
		local text = #slow == 1 and "Opening “" .. first .. "”…" or "Opening " .. #slow .. " items…"
		if front then
			front.show_message(text)
			said_in = front
			o.wake(tell_slow, o.now_ms() + AGAIN_MS)
		elseif not close_notice and open_questions == 0 then close_notice = notice(text, nil) end
	end
	-- Returns a function to call once it's open or has failed.
	local function loading(name)
		--: is(name, String)
		--: returns(Function({}, {}))
		local is_over, is_slow = false, false
		o.wake(function()
			if is_over then return end
			slow[#slow + 1], is_slow = name, true
			tell_slow()
		end, o.now_ms() + LOADING_MS)
		return function()
			is_over = true
			if not is_slow then return end
			for i, one in ipairs(slow) do if one == name then table.remove(slow, i) break end end
			tell_slow()
		end
	end

	-- as: the id of a Way with `asked`, or nil (see thing_window.open).
	-- How many windows were opened so far, including those that are closed.
	local opened_count = 0
	-- The desktop knows a new window only after a moment. If it decides the sizes itself, as for tiled windows, nothing is changed.
	local function put_next_to(by, new)
		--: is(by, Own); is(new, Own)
		--: returns()
		local tries = 0
		local go = function() end --: is(go, Function({}, {}))
		local function again()
			tries = tries + 1
			if tries < PLACE_TRIES then o.wake(go, o.now_ms() + PLACE_AGAIN_MS) end
		end
		go = function()
			by.reshape(function(from)
				new.reshape(function(room)
					local wide, high = by.size()
					local w, h = new.size()
					-- Without the positions, both rooms begin at 0. A new window is usually placed in the middle, over the other one.
					if from.x == 0 and from.y == 0 and room.x == 0 and room.y == 0 then
						new.is_over()
						return nil
					end
					local box, is_over = next_to(room, { x = room.x - from.x, y = room.y - from.y, width = wide, height = high }, w, h)
					if is_over then new.is_over() end
					return box
				end, again)
				return nil
			end, again)
		end
		go()
	end
	local function through_of(saved)
		--: is(saved, Json)
		--: returns(Optional(String))
		local worked, path = pcall(function() return values.expect_text(values.expect_fields(saved).through) end)
		if not worked then path = nil end
		return path
	end
	-- spot: where a new window should be. is_again: also if there's a window with it. Those of the last run are opened as they were, so with `before` it's the same.
	-- Windows, by id, whose things were permanently deleted, so nothing may be kept of them.
	local is_deleted = {} --: is(is_deleted, Map(Number, Boolean))
	local function find_thing(at, name, told)
		--: is(at, String); is(name, String); is(told, Function({ Optional(Thing), String }, {}))
		--: returns()
		reach.find_resource(at, function(found)
			if found.discriminator ~= "done" then return told(nil, name .. ": " .. results.error_message_from_result(found)) end
			local one = thing.read(o.types, found.value.type_name, found.value.value)
			if not one then return told(nil, "Can't open “" .. name .. "”.") end
			if one.type_name == thing.LINK then return told(nil, "Can't open “" .. name .. "”: the link's target “" .. values.expect_text(one.value.link_target) .. "” doesn't exist.") end
			-- The result includes the available functions, but its address or name can be missing.
			local own = { address = thing.strip_version(at), versioned_address = found.value.address, type_name = one.type_name, name = draft_files.find_shown_name(at, one.name ~= "" and one.name or name), value = one.value, can = one.can } --: is(own, Thing)
			told(own, "")
		end)
	end
	-- The folder at a path of this computer, as a thing to be shown.
	local function find_folder(path, say, opened)
		--: is(path, String); is(say, Function({ String }, {})); is(opened, Function({ Thing }, {}))
		--: returns()
		find_thing(disk_addresses.entry_address_from_path(reach, path), path:match("([^/]+)/*$") or path, function(place, why)
			if not place then return say(why) end
			opened(place)
		end)
	end
	-- A thing that stands for a place, such as a drive (disks.drive_rows), is opened as that place -> whether it's such a thing. Its open_place tells the path of the folder,
	-- after making it reachable; one that is locked has unlock_place, which takes the passphrase that ask(label, got) gets from the person (nil: nobody can be asked here).
	-- opened(place): the folder, to be shown; say(why): it couldn't be.
	local function lead(one, ask, say, opened)
		--: is(one, Thing); is(ask, Optional(Function({ String, Function({ String }, {}) }, {}))); is(say, Function({ String }, {})); is(opened, Function({ Thing }, {}))
		--: returns(Boolean)
		local can_open, can_unlock = one.can.open_place == true, one.can.unlock_place == true
		if not can_open and not can_unlock then return false end
		-- Without a version: what can be done with it is another thing after each step.
		local at = thing.strip_version(one.address)
		local function open()
			--: returns()
			reach.call(at, "open_place", nil, function(result)
				if result.discriminator ~= "done" then return say(results.error_message_from_result(result)) end
				local path = result.value.value
				if type(path) ~= "string" then return say("Can't open “" .. one.name .. "”.") end
				find_folder(path, say, opened)
			end)
		end
		if can_open then
			open()
			return true
		end
		if not ask then
			say("Can't open “" .. one.name .. "”: it's locked. Unlock it in “Drives”.")
			return true
		end
		ask("Passphrase for “" .. one.name .. "”", function(secret)
			reach.call(at, "unlock_place", secret, function(result)
				if result.discriminator ~= "done" then return say(results.error_message_from_result(result)) end
				open()
			end)
		end)
		return true
	end
	-- What was done in a view that is closed now. all: the windows without this one.
	local function keep_closed(own, out, is_unsaved, is_wanted)
		--: is(own, Own); is(out, Json); is(is_unsaved, Boolean); is(is_wanted, Boolean)
		--: returns()
		local key, is_elsewhere = key_of(disk_addresses, own.resource.address), false
		for _, one in ipairs(all) do is_elsewhere = is_elsewhere or one ~= own and one.is_shared() and key_of(disk_addresses, one.resource.address) == key end
		-- The next window of the file isn't for comparing.
		if own.against then
			local rest = {} --: is(rest, Map(String, Json))
			for name, one in pairs(values.expect_fields(out)) do if name ~= "against" then rest[name] = one end end
			out = object(rest)
		end
		if own.requested_viewer_id or is_deleted[own.id] then -- Nothing of it is kept.
		elseif not own.is_shared() then done_in.left(key, out, is_unsaved, is_wanted)
		-- What isn't saved is still in the other window.
		elseif not is_elsewhere then done_in.closed(key, out, is_unsaved, is_wanted) end
	end
	-- For a view that uses a thing without opening it (pdog.viewer).
	local function key_inside(at)
		--: is(at, String)
		--: returns(String)
		return key_of(disk_addresses, o.target_of(o.shelf.real_at(at)))
	end
	local function kept_view(at)
		--: is(at, String)
		--: returns(Optional(Json))
		local was = done_in.before(key_inside(at))
		return type(was) == "table" and was.discriminator == "object" and was.fields.view or nil
	end
	local function keep_view(at, view)
		--: is(at, String); is(view, Json)
		--: returns()
		local key = key_inside(at)
		if done_in.is_unsaved(key) then return end
		for _, one in ipairs(all) do if key_of(disk_addresses, one.resource.address) == key then return end end
		for one in pairs(insides) do if key_of(disk_addresses, one.resource.address) == key then return end end
		local was, new = done_in.before(key), {} --: is(new, Map(String, Json))
		if type(was) == "table" and was.discriminator == "object" then for name, value in pairs(was.fields) do new[name] = value end else new = {} end
		new.view = view
		done_in.closed(key, object(new), false, true)
	end
	-- It isn't one of `all`: it's restored with what it's in, if at all, and what counts windows doesn't count it.
	local function open_inside(one, windows, told)
		--: is(one, Thing); is(windows, presentations.Presentation); is(told, Function({ Optional(Own), String }, {}))
		--: returns()
		local at, now = o.target_of(o.shelf.real_at(one.address)), program
		-- At the address that a window of the file has, the one by its path: a file on a board is reached through its vault, and a text is the same in two views only if they have the same address (pdog.open_text).
		local path = disk_addresses.path_from_address(at)
		if path then at = disk_addresses.entry_address_from_path(reach, path) end
		find_thing(at, one.name, function(found, why)
			if not found or not now or is_ending then return told(nil, why) end
			local was = done_in.before(key_of(disk_addresses, at))
			thing_windows.open(expected_content_size_json_codec, file_byte_range_codec, now, found, was, function(own, trouble)
				if own and was then done_in.took(key_of(disk_addresses, at)) end
				if own then insides[own] = false end
				told(own, trouble)
			end, nil, nil, { windows = windows, on_window_closed = function(own, _, out, is_unsaved, is_wanted)
				if insides[own] then done_in.took(key_of(disk_addresses, own.resource.address)) end
				insides[own] = nil
				keep_closed(own, out, is_unsaved, is_wanted)
				return false
			end, on_window_finished_writing = nothing, on_workspace_restored = nothing, on_window_focused = nothing })
		end)
	end
	-- The pdog.neighbor_navigation of folders that have no window, or none any more. Required here, as this function is at LuaJIT's limit of 60 upvalues.
	local places = require("pdog.folder_neighbors").create_neighbor_navigation_factory({ list = function(at, before, told) o.list(at, before, told) end, clock = o.clock, follow = o.follow, at_of = function(path) return disk_addresses.entry_address_from_path(reach, path) end, seen = function(id, path) return o.look.get_theme(id, o.shown(path)) end })
	-- into: the presentation that shows it, instead of a window of its own (Own.again_here)
	-- onto: the window it was dropped on. The end of a drag gives no window the keyboard: one that shows it already only comes forward, and nothing happens if that is `onto` itself.
	-- wanted.apart: with `into`: only what is shown as a place (Own.is_place) is shown there. Anything else opens as without `before`, `is_again` and `into`: a window that shows it already comes forward;
	--   otherwise it's shown in apart.into, or in a window of its own, and apart.opened(its window) is called. apart.saved is filled in here.
	local function open_at(at, name, before, told, as, spot, is_again, into, onto, wanted)
		--: is(wanted, Optional(thing_windows.ViewRequest))
		--: is(at, String); is(name, String); is(before, Optional(Json)); is(told, Function({ Optional(Own), String }, {}))
		--: is(as, Optional(String)); is(spot, Optional(presentations.Spot)); is(is_again, Optional(Boolean))
		--: is(into, Optional(presentations.Presentation)); is(onto, Optional(Own))
		--: returns()
		local apart = wanted and wanted.fallback_target
		--: is(onto, Optional(Own))
		--: is(into, Optional(presentations.Presentation))
		--: is(is_again, Optional(Boolean))
		--: is(spot, Optional(presentations.Spot))
		--: is(as, Optional(String))
		--: is(at, String); is(name, String)
		--: is(before, Optional(Json))
		--: is(told, Function({ Optional(Own), String }, {}))
		at = o.shelf.real_at(at)
		-- A web address is the browser's to show, wherever it's opened from.
		if links.is_web(at) then
			local open_link = o.open_link
			if not open_link then return told(nil, "Can't open “" .. name .. "”: no browser can be asked here.") end
			open_link(at:sub(1, 2) == "//" and "https:" .. at or at, function(why) notice(why, nil) end)
			return told(nil, "")
		end
		-- So saving never replaces a link by a file.
		local asked_path = disk_addresses.path_from_address(at)
		at = o.target_of(at)
		local path = disk_addresses.path_from_address(at)
		local through = asked_path ~= path and asked_path or nil
		for _, one in ipairs(all) do
			if path and (apart and not one.is_navigation_container() or not is_again and not before) and one.requested_viewer_id == as and not one.against and disk_addresses.path_from_address(one.resource.address) == path then
				one.through = through
				if onto then
					if one ~= onto then one.bring_to_front() end
					return told(one, "")
				end
				one.bring_to_front()
				if wanted and wanted.view then one.show_as(wanted.view) end
				-- Hyprland and sway only mark it as urgent then.
				one.go_to()
				return told(one, "")
			end
		end
		if is_ending then
			-- With `before`, the caller keeps the state.
			if not before then
				local fields = { at = at } --: is(fields, Map(String, Json))
				if as then fields.as = as end
				not_shown[#not_shown + 1] = object(fields)
			end
			return told(nil, "")
		end
		-- Its state from the last run if it couldn't be opened at the start, or from when its window was closed, and whether it's the latter.
		local function kept_state()
			--: returns(Optional(Json), Boolean)
			for _, one in ipairs(not_shown) do
				local worked, there = pcall(function() return values.expect_text(values.expect_fields(one).at) end)
				if not worked then there = nil end
				if path and there and values.expect_fields(one).as == as and values.expect_fields(one).against == nil and disk_addresses.path_from_address(kept.at(there)) == path then return one, false end
			end
			if as then return nil, false end
			local put_away = done_in.before(key_of(disk_addresses, at))
			return put_away, put_away ~= nil
		end
		local was, is_put_away = before, false --: is(was, Optional(Json)); is(is_put_away, Boolean)
		if was == nil then was, is_put_away = kept_state() end
		local own_was, own_put_away = nil, false --: is(own_was, Optional(Json)); is(own_put_away, Boolean)
		if apart then own_was, own_put_away = kept_state() end
		opening = opening + 1
		local loaded = loading(name)
		local function finish(own, why)
			--: is(own, Optional(Own)); is(why, String)
			--: returns()
			opening = opening - 1
			loaded()
			if own then
				local is_apart = apart ~= nil and not own.is_navigation_container()
				local given, had = before, was
				if is_apart then given, had, is_put_away = nil, own_was, own_put_away end
				local from = given and values.expect_fields(given).steps
				if given then own.visits = kept_visits(values.expect_fields(given).visits) end
				if from ~= nil then own.hand(places.read(from)) end
				if through then own.through = through elseif had then own.through = through_of(had) end
				if is_put_away then done_in.took(key_of(disk_addresses, at)) end
				if not given and not as then closed.returned(kept.key_at(at) or thing.strip_version(at)) end
				all[#all + 1] = own
				opened_count = opened_count + 1
				for i, one in ipairs(not_shown) do if one == had then table.remove(not_shown, i) break end end
				save()
				remember(own.resource.address, own.folder() ~= nil)
				local opened = apart and apart.opened
				if is_apart and opened then opened(own) end
			else o.log(why) end
			told(own, why)
		end
		find_thing(at, name, function(one, why)
			local now = program
			if not one or not now then return finish(nil, why) end
			local asked = wanted --: is(asked, Optional(thing_windows.ViewRequest))
			if wanted and apart then asked = { view = wanted.view, views = wanted.views, fallback_target = { saved_state = own_was, target_presentation = apart.target_presentation, opened = nil } } end
			thing_windows.open(expected_content_size_json_codec, file_byte_range_codec, now, one, was, finish, as, spot, nil, into, asked)
		end)
	end

	local find_for_tab = function(own) end --: is(find_for_tab, Function({ Own }, {}))
	-- Required here, as this function is at LuaJIT's limit of 60 upvalues.
	local tab_groups = require("pdog.tabs").new({ open = function(at, name, state, into, told, wanted, spot) open_at(at, name, state, told, nil, spot, true, into, nil, wanted) end, get_desktop_window_service = o.stands, prompt_for_new_tab = function(own) find_for_tab(own) end,
		find_window_by_id = function(id)
			for _, one in ipairs(all) do if one.id == id then return one end end
			return nil
		end, find_accepted_media_type = function(given) return take_as(given) end, open_dropped_files_as_tabs = function(given, onto) take_tabs(given, onto) end,
		quietly = function(own) is_passing[own.id] = true end, open_dragged_items_in_new_windows = function(text, own, spot) put_out(text, own, spot) end, on_state_changed = save, now_ms = o.now_ms, opens_in = function(one, as_place)
			local now = o.settings.now().tabs
			return (as_place or thing.find_part_of_type(o.types, one, KIND)) and now.open_folder_in.value or now.open_file_in.value
		end })
	tab_state, end_tabs = tab_groups.state, tab_groups.ending
	-- The trash as a place (pdog.trash_actions), once what it asks with is there.
	local trash_place = nil --: is(trash_place, Optional(trash_places.TrashPlace))
	-- Asked for here, as this function has as many of the file's modules as LuaJIT lets it use.
	local TRASH = require("pdog.trash_actions").PLACE
	local travel = travels.new({ window_replacements = o.window_replacements, add_as_tab_beside_window = function(new, beside) tab_groups.join(new, beside, nil) end, visits = kept_visits, can_be_navigation_container = function(at) return at == TRASH or require("pdog.list_types").navigation_container_addresses[at] == true or require("pdog.saved_searches").is_at(at) or require("pdog.disk_navigation").can_be_navigation_container(disk_addresses, at) end, parent_of = function(at)
		return require("pdog.disk_navigation").parent_of(disk_addresses, reach, at, function(inside)
			if trash_place then return trash_place.above(inside) end
			return nil, ""
		end)
	end, types = o.types, open = function(at, name, state, into, told, from, wanted)
		-- It takes the place among the tabs that the one before it has.
		local slot = from and tab_groups.find_tab_slot(from) or nil
		local apart, asked = wanted and wanted.fallback_target, wanted --: is(asked, Optional(thing_windows.ViewRequest))
		if wanted and apart then
			local beside = apart.target_presentation
			asked = { view = wanted.view, views = wanted.views, fallback_target = { saved_state = nil, target_presentation = beside, opened = function(new) if beside and from then tab_groups.join(new, from, nil) end end } }
		end
		open_at(at, name, state, function(new, why)
			if new and not (apart and not new.is_navigation_container()) then tab_groups.place_tab_in_slot(slot, new) end
			told(new, why)
		end, nil, nil, true, into, nil, asked)
	end, find_saved_state = function(at) return done_in.before(key_of(disk_addresses, at)) end, on_resource_reopened = function(at) done_in.took(key_of(disk_addresses, at)) end, quietly = function(own, is_quiet) is_passing[own.id] = is_quiet or nil end, steps_of = places.read, is_only_tab = function(own) return tab_groups.tabbing.list(own) == nil end })

	-- Opens a closed window again, as it was.
	-- Its state, but beside a window of the same size that has its place, so that both are seen.
	local function in_free_place(state)
		--: is(state, Json)
		--: returns(Json)
		local fields = {} --: is(fields, Map(String, Json))
		for name, one in pairs(values.expect_fields(state)) do fields[name] = one end
		local place = placed.placement_from_json(fields.place)
		if not place then return state end
		local taken = {} --: is(taken, List(placed.WindowPlacement))
		for _, one in ipairs(all) do
			local its = placed.placement_from_json(values.expect_fields(one.serialize_state()).place)
			if its and its.monitor_connector_name == place.monitor_connector_name and its.workspace == place.workspace and math.abs(its.width - place.width) <= 1 and math.abs(its.height - place.height) <= 1 then taken[#taken + 1] = its end
		end
		local is_free = false
		while not is_free do
			is_free = true
			for _, its in ipairs(taken) do
				if math.abs(its.x - place.x) <= 1 and math.abs(its.y - place.y) <= 1 then
					place.x, place.y, is_free = place.x + TITLE_BAR, place.y + TITLE_BAR, false
				end
			end
		end
		fields.place = placed.json_from_placement(place)
		return object(fields)
	end
	local function reopen(entry)
		--: is(entry, recently_closed.Entry)
		--: returns()
		closed.remove_entry(entry)
		local at = at_now(entry.address)
		local path = disk_addresses.path_from_address(at)
		if kept.is_missing(entry.address) or path and o.kind(path) == nil then
			save()
			notice("Can't reopen “" .. entry.name .. "”: the file no longer exists.", nil)
			return
		end
		if at == shelves.PLACE then for _, one in ipairs(all) do if one.resource.address == at then
			one.bring_to_front()
			return one.go_to()
		end end end
		-- A tab comes back into its window, if that is still there.
		tab_groups.restoring(entry.state, function(into)
			open_at(at, path and name_of(path) or entry.name, into and entry.state or in_free_place(entry.state), function(own, trouble)
				tab_groups.finish_tab_restoration(entry.state, own, into ~= nil)
				if own then
					if not entry.requested_viewer_id then done_in.took(key_of(disk_addresses, own.resource.address)) end
					if into then tab_groups.tabbing.show(own) end
				else
					notice(trouble ~= "" and trouble or "Can't reopen “" .. entry.name .. "”.", nil)
				end
			end, entry.requested_viewer_id, nil, true, into)
		end)
	end
	local function reopen_last()
		--: returns(Optional(recently_closed.ReopenClosedAction))
		local last = closed.list_entries()[1]
		if not last then return nil end
		return { name = last.name, run = function() reopen(last) end }
	end

	-- The shelf opens anew each time, so that it's on the workspace that the person is on, where they may be dragging something just now.
	local reopening, shelf_token, shows_shelf = nil, nil, false --: is(reopening, Optional(Number)); is(shelf_token, Optional(String)); is(shows_shelf, Boolean)
	local function show_shelf(token)
		--: is(token, Optional(String))
		--: returns()
		shelf_token = token or shelf_token
		for _, one in ipairs(all) do
			if one.resource.address == shelves.PLACE then
				reopening = one.id
				is_passing[one.id] = true
				return one.close()
			end
		end
		-- As it was, but not where it was: its place includes the workspace.
		local before = done_in.before(shelves.PLACE)
		local fields = {} --: is(fields, Map(String, Json))
		if before then for name, one in pairs(values.expect_fields(before)) do if name ~= "place" then fields[name] = one end end end
		fields.at = shelves.PLACE
		open_at(shelves.PLACE, shelves.TITLE, object(fields), function(own, why)
			local by = shelf_token
			shelf_token = nil
			if own and by then
				o.windows:set_activation_token(by)
				own.bring_to_front()
			elseif not own then o.log(why) end
		end)
	end

	-- Pasting and dropping ------------------------------------------------------------------------------------------

	-- Without a target folder: saves it in the folder for such things (own) and opens it in a window.
	local function own_folder(told)
		--: is(told, Function({ Optional(String), String }, {}))
		--: returns()
		local path, why = o.own()
		if not path then return told(nil, why or "") end
		told(disk_addresses.folder_address_from_path(reach, path), "")
	end
	-- A copy has the unsaved changes of what is copied (pdog.unsaved_changes_in_copies).
	-- Set below, as it uses what is made here.
	local actions_for_drafts = nil --: is(actions_for_drafts, Optional(draft_actions.UndoableActionsForDrafts))
	local unsaved_changes_in_copies = o.create_unsaved_changes_in_copies({
		set_copied_drafts_aside = function(undoable_actions, captured_files) return actions_for_drafts and actions_for_drafts.set_copied_drafts_aside(undoable_actions, captured_files) or undoable_actions end,
		create_unsaved_file_contents_reader = function(list_open_file_windows)
			return o.unsaved_file_contents_constructor({
				list_open_file_windows = list_open_file_windows, list_paths_with_kept_unsaved_changes = done_in.unsaved, count_kept_view_states_of_path = done_in.count_kept_view_states,
				open_view_without_window = function(key, on_opened)
					local at = key:sub(1, 1) == "/" and disk_addresses.entry_address_from_path(reach, key) or key
					find_thing(at, name_of(key), function(found, why)
						local now = program
						if not found or not now then return on_opened(nil, why) end
						-- With what its window was closed with, as that is what it opens with.
						thing_windows.open(expected_content_size_json_codec, file_byte_range_codec, now, found, done_in.before(key_of(disk_addresses, at)), function(_, trouble) on_opened(nil, trouble) end, nil, nil, nil, nil, { on_view_opened_without_window = function(view) on_opened(view, "") end })
					end)
				end,
				is_draft_path = function(path) return draft_files.is_draft_address(disk_addresses.entry_address_from_path(reach, path)) end,
				is_file_known_to_be_missing = function(key) return key:sub(1, 1) == "/" and o.kind(key) == nil end,
			})
		end,
		create_offers_with_unsaved_changes = o.unsaved_changes_offers_constructor, create_files_writing_unsaved_changes = o.unsaved_changes_writing_constructor,
		disk_file_access_for_copies = {
			folder_change_json_codecs = folder_change_json_codecs,
			underlying_file_operations = here, path_from_address = disk_addresses.path_from_address, resource_client_for_writing_copies = reach,
			key_of_file_address = function(at)
				local real = o.shelf.real_at(at)
				return disk_addresses.path_from_address(real) or thing.strip_version(real)
			end,
			folder_address_of_disk_path = function(path) return disk_addresses.folder_address_from_path(reach, path) end,
			file_address_of_disk_path = function(path) return disk_addresses.entry_address_from_path(reach, path) end,
			write_bytes_to_disk_path = function(path, bytes)
				local write = o.write_file
				if not write then return "files can't be written here" end
				return write(path, bytes)
			end,
			copy_execute_permission = o.copy_execute_permission, remove_file_at_disk_path = o.remove_file_or_link_of_computer,
			create_folder_for_copies = function()
				local path = o.given_place(o.create_random_name())
				return path, path and "" or "A folder for the copies can't be created."
			end,
		},
		other_program_access_for_copies = {
			running_instance_identifier = o.identifier_of_running_program, show_path_to_other_programs = o.shown,
			create_file_for_other_programs = function(name, bytes, original_path)
				local path = o.file_with(name, bytes)
				local why = path and o.copy_execute_permission(original_path, path)
				if why then o.log("“" .. name .. "” can't be made executable: " .. why) end
				return path
			end, report_unsaved_changes_problem = function(why) notice(why, nil) end,
		},
		list_resource_windows = function() return all end,
		find_thing_by_file_key = function(key, on_found) find_thing(key:sub(1, 1) == "/" and disk_addresses.entry_address_from_path(reach, key) or key, name_of(key), on_found) end,
		program_undoable_actions = work, create_undoable_actions_over_files = create_undoable_actions,
	})
	do
		local function list_windows_of_file(at)
			--: is(at, String)
			--: returns(List(Own))
			local windows = {} --: is(windows, List(Own))
			for _, one in ipairs(all) do
				if not one.against and key_of(disk_addresses, one.resource.address) == key_of(disk_addresses, at) then windows[#windows + 1] = one end
			end
			return windows
		end
		local shown_file_replacer = o.create_shown_file_replacer({
			window_replacements = o.window_replacements, list_windows_of_file = list_windows_of_file, kept_file_states = done_in, key_of_file_address = function(address) return key_of(disk_addresses, address) end, report_replacement_problem = function(why) notice(why, nil) end,
			set_window_is_being_replaced = function(window, is_being_replaced) is_passing[window.id] = is_being_replaced or nil end,
			open_file_window = function(at, state, into, window, on_opened)
				local slot = into and tab_groups.find_tab_slot(window) or nil
				open_at(at, name_of(key_of(disk_addresses, at)), state, function(new, why)
					if new then tab_groups.place_tab_in_slot(slot, new) end
					on_opened(new, why)
				end, window.requested_viewer_id, nil, true, into)
			end,
		})
		actions_for_drafts = o.create_undoable_actions_for_drafts(o.create_draft_access({
			draft_files = draft_files, drafts_set_aside = o.drafts_set_aside, shown_file_replacer = shown_file_replacer, unsaved_changes_in_copies = unsaved_changes_in_copies, underlying_undoable_actions = work,
			kept_file_states = done_in, large_selection_access = many, key_of_file_address = function(address) return key_of(disk_addresses, address) end, draft_address_of_path = function(path) return disk_addresses.entry_address_from_path(reach, path) end,
			folder_address_of_path = function(path) return disk_addresses.folder_address_from_path(reach, path) end, create_address_in_folder = function(folder_address, name) return thing.in_folder(reach, folder_address, name) end,
			list_windows_of_file = list_windows_of_file, is_external_question_open = function(at)
				local find_external_question = program and program.find_external_question
				return find_external_question ~= nil and find_external_question(at) ~= nil
			end,
			wait_until_screenshot_draft_is_stored = o.wait_until_screenshot_draft_is_stored, create_png_of_screenshot_draft = o.create_png_of_screenshot_draft, create_drafts_folder = o.drafts,
			write_draft_file = function(path, bytes)
				local write = o.write_file
				if not write then return "files can't be written here" end
				return write(path, bytes)
			end,
			delete_draft_file = o.drop_draft, does_draft_path_exist = function(path) return o.kind(path) ~= nil end, tell_file_moved = kept.moved,
			remove_from_recent_lists = function(at)
				local key = kept.key(at)
				closed.forget(function(one) return one == key end)
				for i = #recent, 1, -1 do
					local one = recent[i]
					if one and one.key == key then table.remove(recent, i) end
				end
			end,
			adjust_png_encoding_count = function(by) opening = opening + by end, on_kept_draft_data_changed = save,
		}))
		work = actions_for_drafts.handle_drafts(work)
	end
	local pasted = pasting.new({ stays = function(one)
		-- A draft becomes a file where it's put, with what its window shows (pdog.undoable_actions_for_drafts).
		local stays_on_shelf = o.shelf.stays
		return draft_files.is_existing_draft(one.address) or stays_on_shelf ~= nil and stays_on_shelf(one)
	end, many = many, download = o.download, resource_client = reach, types = o.types, work = work, key = function(at)
		at = o.shelf.real_at(at)
		return disk_addresses.path_from_address(at) or at
	end, cancel_key = function() return bindings.find_command_key_label(bound, "cancel") end, adjust_active_operation_count = function(by) opening = opening + by end, log = o.log, schedule = o.wake, now_ms = o.now_ms, own_folder = own_folder, open = function(at, name, told, spot, onto) open_at(at, name, nil, told, nil, spot, nil, nil, onto) end, prepare_copy_with_unsaved_changes = unsaved_changes_in_copies.prepare_copy_of_things })
	local add, copy = pasted.create_file, pasted.copy
	local dropping_here = dropping.new({ dragged_items = o.dragged_items, keys = o.shipped.drops, can_link = true, holds = o.shelf.holds, trashes = function(at) return at == TRASH end, is_copy_only_offer = unsaved_changes_in_copies.is_offer_with_unshared_unsaved_changes })
	local held = helds.new({ small_at = function(path, told)
		--: is(path, String); is(told, Function({ way.Thumbnail }, {}))
		--: returns(Function({}, {}))
		local at, ask = disk_addresses.entry_address_from_path(reach, path), nothing --: is(ask, Function({}, {}))
		local reader = changes.create_change_reader(function() o.wake(ask, o.now_ms()) end)
		ask = function()
			local small = changes.track_reads(reader, function() return o.smalls.find_thumbnail_by_address(at) end)
			if small then told(small) end
		end
		ask()
		return function()
			o.wake(ask, nil)
			changes.stop_tracking_reads(reader)
		end
	end, small = o.smalls.of_bytes, most_bytes = function() return o.settings.now().max_drag_preview_megabytes.value * 1000000 end, now_ms = o.now_ms, wake = o.wake })
	-- is_read: called once `given` isn't needed any more.
	-- spot: where what is opened should be.
	local function take(given, folder, from, is_read, spot, into)
		--: is(spot, Optional(presentations.Spot))
		--: is(into, Optional(Own))
		--: is(given, selections.DataOffer); is(folder, Optional(Thing)); is(from, Optional(Own))
		--: is(is_read, Optional(Function({}, {})))
		--: returns()
		if into and given.media_types[handed.OWN] then
			return given.read(handed.OWN, function(text)
				given.finish_reading()
				local _, ats = handed.read(text or "")
				for _, at in ipairs(ats) do tab_groups.open_at(at, name_of(at), into) end
			end)
		end
		local does = dropping_here.verb(given, folder)
		given = held.of(given)
		--: is(given, selections.DataOffer)
		--: is(folder, Optional(Thing))
		--: is(from, Optional(Own))
		--: is(is_read, Optional(Function({}, {})))
		local folder_at = folder and o.shelf.real(folder).versioned_address
		if folder and o.shelf.holds(folder.address) then
			return o.shelf.take(given, function(change, why)
				if from then from.on_action_finished(change, why) elseif why ~= "" then o.log(why) end
				if is_read then is_read() end
			end)
		end
		local many_ones, many_verb = manys.find_offered_selection(given.media_types)
		if many_ones and folder_at then
			given.finish_reading()
			pasted.put_list(many_ones, many_verb, folder_at, from, does)
			if is_read then is_read() end
			return
		end
		if given.media_types[handed.OWN] and not unsaved_changes_in_copies.is_offer_with_unshared_unsaved_changes(given.media_types) then
			-- Before the offer is finished with.
			local captured_file_contents = unsaved_changes_in_copies.find_captured_contents_of_offer(given.media_types)
			opening = opening + 1
			return given.read(handed.OWN, function(text)
				given.finish_reading()
				if text and folder_at and given.media_types[shelves.MARK] then o.shelf.handed(text, does) end
				if text then pasted.insert_transferred_items(text, folder_at, from, spot, does, captured_file_contents) end
				opening = opening - 1
				if is_read then is_read() end
			end)
		end
		opening = opening + 1
		taking.read_items(given, { path_exists = function(path) return o.is_file(path) or o.kind(path) == "dir" end, schedule_timeout = function(fn) o.wake(fn, o.now_ms() + ANSWER_MS) end }, function(came, why)
			opening = opening - 1
			if is_read then is_read() end
			if why and from then from.show_message(why) end
			local stamp = o.date_text():gsub("T", " "):gsub(":", ".")
			local function told(change, trouble) if from then from.on_action_finished(change, trouble) elseif trouble ~= "" then o.log(trouble) end end
			--: is(told, doing.Done)
			-- All of them are one step to undo.
			local found, left = {}, 0 --: is(found, List(Thing)); is(left, Number)
			for _, one in ipairs(came) do if one.path and folder_at then left = left + 1 end end
			for _, one in ipairs(came) do
				local path, bytes, text, link = one.path, one.bytes, one.text, one.link
				if path then
					local at = disk_addresses.entry_address_from_path(reach, path)
					-- Without a target folder, a file is only opened where it is.
					if not folder_at and into then
						tab_groups.open_at(at, name_of(path), into)
						continue
					end
					if not folder_at then
						open_at(at, name_of(path), nil, function(_, trouble)
							if trouble ~= "" then if from then from.show_message(trouble) else o.log(trouble) end end
						end, nil, spot)
						continue
					end
					opening = opening + 1
					reach.find_resource(at, function(result)
						opening, left = opening - 1, left - 1
						local there = result.discriminator == "done" and thing.read(o.types, result.value.type_name, result.value.value) or nil
						if there then found[#found + 1] = { address = at, versioned_address = result.discriminator == "done" and result.value.address or at, type_name = there.type_name, name = name_of(path), value = there.value, can = there.can }
						else told(nil, name_of(path) .. ": " .. (result.discriminator ~= "done" and results.error_message_from_result(result) or "can't read the file.")) end
						if left > 0 or #found == 0 then return end
						if does == "trash" then work.remove(found, told)
						elseif does == "move" then pasted.move(found, folder_at, from, told)
						elseif does == "link" then work.link(found, folder_at, told)
						else copy(found, folder_at, from, told) end
					end)
				elseif does == "trash" then continue
				elseif bytes then
					local source = one.source_url
					local name = naming.of_bytes(one.name, source, one.media_type) or "Image " .. stamp .. naming.file_extension_from_media_type(one.media_type)
					-- Without network access there's nothing to offer.
					local said = source and o.download and one.is_converted and "Pasted the browser's converted copy. “Download original” gets the original file." or nil
					add(name, bytes, folder_at, from, nil, said, source and origins.properties(source, one.is_converted == true) or nil, spot)
				elseif link then add(link_files.create_shortcut_file_name(link, one.title), link_files.create_shortcut_content(link), folder_at, from, nil, nil, nil, spot)
				elseif text then add("Text " .. stamp .. (one.media_type == "text/html" and ".html" or ".txt"), text, folder_at, from, nil, nil, nil, spot) end
			end
		end)
	end
	take_tabs = function(given, onto) take(given, nil, onto, nil, nil, onto) end
	put_out = function(text, own, spot) pasted.insert_transferred_items(text, nil, own, spot, nil) end

	local function takes(given)
		--: is(given, selections.DataOffer)
		--: returns(Optional(String))
		return given.media_types[handed.OWN] and handed.OWN or taking.type_of(given.media_types)
	end
	take_as = takes

	-- Search ----------------------------------------------------------------------------------------------------------

	local function small_in_finder(at)
		--: is(at, String)
		--: returns(Optional(palettes.ItemThumbnail))
		local small = o.smalls.find_thumbnail_by_address(at)
		return small and { image = small.picture, text = small.text } or nil
	end
	-- The folders to search: recently opened ones, and the one for pasted things. Folders inside another one of them are left out.
	local function roots()
		--: returns(List(looking.Root))
		local paths, out = {}, {} --: is(paths, List(String)); is(out, List(looking.Root))
		local own = o.own()
		if own then paths[1] = own end
		for _, one in ipairs(recent) do
			local path = one.is_folder and recent_path(one)
			if path and o.kind(path) == "dir" then paths[#paths + 1] = path end
		end
		for i, path in ipairs(paths) do
			local is_inside = false
			for k, other in ipairs(paths) do is_inside = is_inside or k ~= i and (path:sub(1, #other + 1) == other .. "/" or path == other and k < i) end
			if not is_inside then out[#out + 1] = { at = disk_addresses.folder_address_from_path(reach, path), name = name_of(path), folder = o.folder(path), path = path } end
		end
		return out
	end
	local look = o.find(roots)
	local function short(path)
		--: is(path, String)
		--: returns(String)
		return path:sub(1, #o.home + 1) == o.home .. "/" and "~" .. path:sub(#o.home + 1) or path
	end
	-- base: the folder that ./ and ../ go from; nil: the home folder.
	local function complete(typed, told, base)
		--: is(typed, String)
		--: is(told, Function({ List(finders.Known) }, {}))
		--: is(base, Optional(String))
		--: returns()
		-- A copied path often ends with a line break, which a field of one line has as a space: it's left out if nothing begins with the name that ends so.
		local bare, tell = typed:match("^(.-)%s+$"), told
		if bare then told = function(all) if #all > 0 then tell(all) else complete(bare, tell, base) end end end
		-- As it's pasted from elsewhere: in quotation marks, or as a file:// address.
		local quote = typed:match("^[\"']")
		if quote then typed = typed:sub(2):gsub(quote .. "$", "") end
		if typed:sub(1, 7) == "file://" then typed = percent.decode(typed:sub(8)) end
		local from = base or o.home
		while typed:sub(1, 3) == "../" do typed, from = typed:sub(4), from:match("^(.+)/[^/]+$") or "/" end
		if typed:sub(1, 2) == "./" or from ~= (base or o.home) then typed = (from == "/" and "" or from) .. "/" .. typed:gsub("^%./", "") end
		local path = typed == "~" and o.home .. "/" or typed:sub(1, 2) == "~/" and o.home .. typed:sub(2) or typed
		local place, begins = path:match("^(.*/)([^/]*)$")
		if not place or not begins then return told({}) end
		if o.kind(place) ~= "dir" then return told({}) end
		local folder_at, out = disk_addresses.folder_address_from_path(reach, place == "/" and place or (place:gsub("/+$", ""))), {}
		--: is(out, List(finders.Known))
		if begins == "" and place ~= "/" then
			local own = place:gsub("/+$", "")
			out[1] = { at = disk_addresses.entry_address_from_path(reach, own), name = name_of(own), is_folder = true, note = short(own) }
		end
		o.list(folder_at, nil, function(all)
			local names, wanted = {}, begins:lower() --: is(names, List(String))
			for _, name in ipairs(all and all.names or {}) do
				if name:lower():sub(1, #begins) == wanted and (begins:sub(1, 1) == "." or name:sub(1, 1) ~= ".") then names[#names + 1] = name end
			end
			table.sort(names, function(a, b) return a:lower() < b:lower() end)
			for _, name in ipairs(names) do
				local at = all and all.index[name]
				if all and at then out[#out + 1] = { at = thing.in_folder(reach, folder_at, name), name = name, is_folder = all.is_folder(at), note = short(place .. name) } end
			end
			told(out)
			-- What is hidden is only offered once its name is begun.
		end, begins ~= "")
	end

	-- If all windows are on workspaces that aren't visible, the user is told, because otherwise the program would seem not to have started.
	-- The compositor can say it again for each window, as after it was restarted: the new message replaces the last one.
	local hidden_on, close_hidden = {}, nil --: is(hidden_on, Map(Number, String)); is(close_hidden, Optional(Function({}, {})))
	local function tell_hidden()
		--: returns()
		if is_starting or is_ending or finder or #all == 0 then return end
		local names, is_named = {}, {} --: is(names, List(String)); is(is_named, Set(String))
		for _, one in ipairs(all) do
			local name = hidden_on[one.id]
			if not name then return end
			if not is_named[name] then names[#names + 1], is_named[name] = name, true end
		end
		table.sort(names, function(a, b) return (tonumber(a) or math.huge) < (tonumber(b) or math.huge) or tonumber(a) == tonumber(b) and a < b end)
		local many, last = #all, table.remove(names) or ""
		hidden_on = {}
		if close_hidden then close_hidden() end
		close_hidden = notice((many == 1 and "1 window" or many .. " windows") .. " restored on " .. (#names == 0 and "workspace " .. last or "workspaces " .. table.concat(names, ", ") .. " and " .. last), function()
				local front = all[#all]
				if front then front.go_to() end
			end)
	end
	local drop_surface = nil --: is(drop_surface, Optional(drop_surfaces.DropSurface))
	local function follow_drops()
		local surface = drop_surface
		if not drops then
			if surface then surface.close() end
			return
		end
		if not surface then
			surface = drop_surfaces.new({ windows = o.windows, person = o.person, stands = o.stands, seen = function() return o.look.get_theme(nil, nil) end, takes = takes, take = function(given, spot) take(given, nil, nil, nil, spot) end,
				problem = function(why) notice("Can't accept drops on the desktop: " .. why, nil) end, log = o.log, now_ms = o.now_ms, wake = o.wake })
			drop_surface = surface
		end
		surface.open()
	end
	-- Whether "Hide all windows" put the windows away (window.desktop_window_positions' set_hidden): they're open as before, and the desktop doesn't show them.
	local is_hidden = false
	local quit
	local function toggle_windows()
		local now, shown = not is_hidden, finder
		if now and shown then shown.close() end
		-- As when the app is started by this: its windows come back after it, and are to be seen.
		if now and #all == 0 then return end
		o.hiding.set(now, function(ok, why) if ok then is_hidden = now else notice((now and "Can't hide windows" or "Can't show windows") .. (why and ": " .. why or "") .. ".", nil) end end)
	end
	quit = function()
		if is_ending then return end
		-- A start restores the windows where they are, so they come back first.
		if is_hidden then
			return o.hiding.set(false, function()
				is_hidden = false
				if quit then quit() end
			end)
		end
		o.windows:report_window_placements()
		done_in.settle()
		o.settings.flush()
		keep(function() hold_ending(false) end)
		end_tabs(all)
		is_ending = true
		local now = finder
		if now then now.close() end
		if drop_surface then drop_surface.close() end
		for _, one in ipairs(all) do one.close() end
		-- The others, such as a notice or a question, would keep the program running.
		o.windows:close_all()
	end
	local has_newer = false
	local function restart()
		if o.versions then o.versions.restart() end
		quit()
	end
	-- Keys that the desktop gives: followed while the person wants any. is_new: the wish that they asked for just now ("find", or the id of an action), so they're told how it's pressed, or what to do if the desktop gives none.
	local key_running, find_anywhere = nil, nil --: is(key_running, Optional(results.Operation)); is(find_anywhere, Optional(Function({}, {})))
	-- The actions that the person wants a key from anywhere for, besides search (desktop.global_shortcuts).
	local shortcuts = {} --: is(shortcuts, List(String))
	-- Does an action that needs no window. token: lets its window come to the front. Set below, where they are.
	-- asker: who gets its result, as `pdog do` ends with it and prints it (pdog.open_requests's EXIT). done(): other windows may open now.
	local act = function(id, args, token, asker, done) done() end --: is(act, Function({ String, String, Optional(String), asking.Asker, Function({}, {}) }, {}))
	-- Nobody waits for what a key starts: what went wrong is said here.
	local nobody = { input = function() return nil end, who = function() return nil end, known = function() end, gone = function() end, finish = function(_, why) if why ~= "" then notice(why, nil) end end } --: is(nobody, asking.Asker)
	local FIND = { shortcut_id = "find", description = "Search files and actions", preferred_trigger = { key_name = "space", has_shift = false, has_ctrl = false, has_alt = false, has_super = true } } --: is(FIND, global_keys.ShortcutRequest)
	local function follow_key(is_new)
		--: is(is_new, Optional(String))
		--: returns()
		local anywhere, before = o.anywhere, key_running
		key_running = nil
		if before then before.cancel() end
		if not anywhere or not has_key and #shortcuts == 0 then return end
		-- All at once: a desktop asks the person about them together.
		local wishes = {} --: is(wishes, List(global_keys.ShortcutRequest))
		if has_key then wishes[1] = FIND end
		for _, id in ipairs(shortcuts) do
			local person = o.shipped.people[id]
			if person then wishes[#wishes + 1] = { shortcut_id = id, description = person.label, preferred_trigger = o.shipped.anywhere[id] } else o.log("desktop.global_shortcuts: there is no action " .. id) end
		end
		local function hint()
			for _, wish in ipairs(wishes) do
				if wish.shortcut_id == is_new then notice(anywhere.hint(wish.description, wish.shortcut_id ~= FIND.shortcut_id and wish.shortcut_id or nil, wish.preferred_trigger), nil) end
			end
			is_new = nil
		end
		local keys = anywhere.keys
		if not keys then return hint() end
		if #wishes == 0 then return end
		key_running = keys().bind_shortcuts(wishes, { on_started = function() end, on_interrupted = function(why)
			--: is(why, String)
			o.log("No key from anywhere: " .. why)
			hint()
		end, on_event = function(heard)
			local name = heard.shortcut_request.shortcut_id
			if heard.discriminator == "pressed" then
				if name ~= FIND.shortcut_id then act(name, "", nil, nobody, nothing) elseif find_anywhere then find_anywhere() end
			-- Only the key that somebody turned on just now is told.
			elseif name ~= is_new then return
			elseif heard.trigger_description then
				notice("“" .. heard.shortcut_request.description .. "”: " .. heard.trigger_description .. " from anywhere.", nil)
				is_new = nil
			else hint() end
		end })
	end
	local function change(one)
		--: is(one, declared.Change)
		--: returns(Boolean)
		local why = o.settings.change({ one })
		if why then notice(why, nil) end
		return why == nil
	end
	key_setter = key_setting.new({ defaults = o.shipped.bindings, own = function() return o.settings.now().key_bindings.value end, bound = bound, name = function(id)
		local person = o.shipped.people[id]
		return person and person.label
	end, keep = function(id, keys) return change(o.settings.now().key_bindings.create_change(id, keys)) end })
	-- wants_key: the wish that they asked for here just now.
	local is_started, wants_key = false, nil --: is(wants_key, Optional(String))
	local function set_key(is_on)
		--: is(is_on, Boolean)
		--: returns()
		wants_key = is_on and FIND.shortcut_id or nil
		change(o.settings.now().desktop.global_search_shortcut.create_change(is_on))
		wants_key = nil
	end
	-- Whether the desktop is asked for a key for this action.
	local function set_shortcut(id, is_on)
		--: is(id, String); is(is_on, Boolean)
		--: returns()
		local ids = {} --: is(ids, List(String))
		for _, one in ipairs(shortcuts) do if one ~= id then ids[#ids + 1] = one end end
		if is_on then ids[#ids + 1] = id end
		wants_key = is_on and id or nil
		change(o.settings.now().desktop.global_shortcuts.create_change(ids))
		wants_key = nil
	end
	o.settings.follow(function(settings)
		local own = settings.desktop
		local key, dropped, wanted = own.global_search_shortcut.value, own.accept_drops_on_desktop.value, own.global_shortcuts.value
		local is_other_key, is_other_drops = key ~= has_key or table.concat(wanted, "\n") ~= table.concat(shortcuts, "\n"), dropped ~= drops
		has_key, drops, stays, shortcuts = key, dropped, own.keep_running_without_windows.value, wanted
		if is_started and is_other_key then follow_key(wants_key) end
		if is_started and is_other_drops then follow_drops() end
		return {}
	end)
	-- A picture of all screens, as a draft in a window of its own (docs/capture.md).
	local is_capturing = false
	-- So many actions that were asked for from outside haven't told yet that windows may open.
	local acting = 0
	-- The path of the folder that the last draft was saved into. Not its address: that is of the folder as it was then, and it has changed by what was saved.
	local last_place = nil --: is(last_place, Optional(String))
	-- Opens a draft, behind which the windows of the last run are restored first if they aren't yet: set below.
	local open_new = function(at, name, said) end --: is(open_new, Function({ String, String, Optional(String) }, {}))
	-- What another program asks about, and what forgets a window's unsaved changes: both set below.
	local forget_window = function(own) end --: is(forget_window, Function({ Own }, {}))
	local open_for_ask = function(path, token, types) end --: is(open_for_ask, Function({ String, Optional(String), Boolean }, {}))
	-- Set below.
	local on_external_questions_changed = function() end --: is(on_external_questions_changed, Function({}, {}))
	local asked_now = asking.new({ is_answered_with_exported_file = function(path) return draft_files.is_screenshot_draft_address(disk_addresses.entry_address_from_path(reach, path)) end, export_file = function(path, own, on_exported)
		opening = opening + 1
		local function export(file_name, bytes, why)
			--: is(file_name, String); is(bytes, Optional(String)); is(why, String)
			--: returns()
			opening = opening - 1
			if not bytes then return on_exported(nil, why) end
			local exported_path = o.file_with(file_name, bytes)
			if not exported_path then return on_exported(nil, "the PNG file can't be written") end
			on_exported({ exported_file_path = exported_path, exported_file_content = bytes }, "")
		end
		local given = own and own.tell_content_shown_in_window()
		if given then return given.write(function(bytes) export(given.name, bytes, "the screenshot can't be encoded") end) end
		o.create_png_of_screenshot_draft(path, function(bytes, why) export(draft_files.create_png_file_name_of_screenshot(disk_addresses.entry_address_from_path(reach, path)), bytes, why) end)
	end, path_of = disk_addresses.path_from_address, read_file = o.read_file, place_text = short, forget = function(own) forget_window(own) end, write_out = function(from, to)
		local bytes, why = o.read_file(from)
		local write = o.write_file
		if not bytes or not write then return why or "it can't be written here" end
		local trouble = write(to, bytes)
		if trouble then return trouble end
		o.drop_draft(from)
		return nil
	end, changed = function()
		for _, own in ipairs(all) do own.ask_changed() end
		on_external_questions_changed()
	end, now_unix_seconds = o.now_unix_seconds, now_ms = o.now_ms, wake = o.wake })
	local function window_of(ask)
		--: is(ask, asking.Ask)
		--: returns(Optional(Own))
		for _, one in ipairs(all) do if disk_addresses.path_from_address(one.resource.address) == ask.path then return one end end
		return nil
	end
	-- Brings the window of something that waits for the person; with "waits" for closing, there may be none.
	local function go_to_ask(ask)
		--: is(ask, asking.Ask)
		--: returns()
		local own = window_of(ask)
		if not own then return open_for_ask(ask.path, nil, false) end
		own.bring_to_front()
		-- Hyprland and sway only mark it as urgent then.
		own.go_to()
	end
	-- What waits for the person (docs/asking.md), the oldest first, as rows of a list: those that the words fit, by the name, by who asks or by the question.
	local function waiting_rows(typed)
		--: is(typed, String)
		--: returns(List(palettes.PaletteItem))
		local out, now = {}, o.now_unix_seconds() --: is(out, List(palettes.PaletteItem))
		for _, ask in ipairs(asked_now.list()) do
			local says, question = asked_now.says(ask), ask.how.question
			if finders.matches(ask.name, typed) or finders.matches(says, typed) or question and finders.matches(question, typed) then
				local minutes = math.floor((now - ask.since) / 60)
				local since = minutes < 1 and "just now" or minutes < 60 and minutes .. " min ago" or math.floor(minutes / 60) .. " h ago"
				local own = window_of(ask)
				-- The key of its thing, as the row of its window has it: in the search both are one row, this one.
				out[#out + 1] = { should_replace_same_key = true, key = own and own.resource.address or ask.path, label = ask.name, search_terms = says .. " " .. (question or ""), secondary_text = says .. (question and ": " .. question or "") .. " · " .. since, shortcut_text = nil,
					run = function() go_to_ask(ask) end }
			end
		end
		return out
	end
	local show_waiting = function() end --: is(show_waiting, Function({}, {}))
	local question_ids_by_ask, last_question_number = weak_map(), 0 --: is(question_ids_by_ask, Map(asking.Ask, external_question_sources.ExternalQuestionId))
	local external_question_source, signal_question_change = o.create_external_question_source({ list_open_external_questions = function()
		local open_questions = {} --: is(open_questions, List(external_question_sources.ListedExternalQuestion))
		for index, ask in ipairs(asked_now.list()) do
			local question_id = question_ids_by_ask[ask]
			if not question_id then
				last_question_number = last_question_number + 1
				local new_question_id = { external_question_number = last_question_number } --: is(new_question_id, external_question_sources.ExternalQuestionId)
				question_id, question_ids_by_ask[ask] = new_question_id, new_question_id
			end
			open_questions[index] = { external_question_id = question_id, asker_description = asked_now.says(ask), question_text = ask.how.question, questioned_thing_name = ask.name,
				was_question_window_in_front = ask.was_seen, only_shows_thing = ask.how.shows }
		end
		return open_questions
	end, bring_external_question_to_front = function(question_id) for _, ask in ipairs(asked_now.list()) do if question_ids_by_ask[ask] == question_id then go_to_ask(ask) end end end })
	on_external_questions_changed = signal_question_change
	-- hear: instead of opening it: hear(its address, its name), or hear(nil, why there is none), where "" is that the person refused.
	local function capture_screen(done, hear)
		--: is(done, Function({}, {})); is(hear, Optional(Function({ Optional(String), String }, {})))
		--: returns()
		local take = o.capture_screen
		if not take or is_capturing or is_ending then
			if hear then hear(nil, not take and "The screen can't be captured here." or is_ending and "Pandora's Glass is quitting." or "A screenshot is being taken already.") end
			return done()
		end
		is_capturing = true
		local function failed(why)
			--: is(why, String)
			--: returns()
			is_capturing = false
			if hear then hear(nil, "Can't take a screenshot: " .. why) else notice("Can't take a screenshot: " .. why, nil) end
			done()
		end
		local function go()
			take(function(content, why, said, store_screenshot_draft_at)
				if not content then
					if why then return failed(why) end
					is_capturing = false
					if hear then hear(nil, "") end
					return done()
				end
				local path, trouble = o.drafts()
				if not path then
					if store_screenshot_draft_at then store_screenshot_draft_at(nil) end
					return failed(trouble or "there is no folder for it")
				end
				local title = "Screenshot " .. o.date_text():gsub("T", " "):gsub(":", ".")
				work.create_file(title .. o.screenshot_draft_file_extension, content, disk_addresses.folder_address_from_path(reach, path), function(change, no, at)
					if store_screenshot_draft_at then store_screenshot_draft_at(change and disk_addresses.path_from_address(at) or nil) end
					if not change then return failed(no) end
					draft_files.set_screenshot_title(at, title)
					is_capturing = false
					if hear then
						if said then notice(said, nil) end
						hear(at, title)
					else open_new(at, title, said) end
					done()
				end)
			end)
		end
		-- The search window that this was chosen in must not be in the picture.
		local before = finder
		finder = nil
		if not before then return go() end
		before.close()
		o.wake(go, o.now_ms() + FADED_MS)
	end
	-- What can be done without any window, besides the source "program": id and what it does.
	local function general_actions()
		--: returns(List(General))
		local out = {} --: is(out, List(General))
		local function add(id, run)
			--: is(id, String); is(run, Function({}, {}))
			--: returns()
			out[#out + 1] = { id = id, run = run }
		end
		local function say(text)
			--: is(text, String)
			--: returns()
			notice(text, nil)
		end
		local last = reopen_last()
		if last then out[#out + 1] = { id = "reopen_closed", run = last.run, of = last.name } end
		-- Asked for with a start, it opens after the windows of the last run, in front of them.
		out[#out + 1] = { id = "shelf", run = function() show_shelf(nil) end, by = function(token) if is_starting then shows_shelf, shelf_token = true, token else show_shelf(token) end end }
		add("clipboard_history", o.copies.show)
		out[#out + 1] = { id = "hide_all_windows", run = toggle_windows, label = is_hidden and "Show all windows" or nil }
		add("waiting", function() show_waiting() end)
		if o.copy_color then add("pick_color", o.copy_color) end
		for _, one in ipairs(o.lists or {}) do out[#out + 1] = one end
		if o.capture_screen then out[#out + 1] = { id = "capture_screen", run = function() capture_screen(nothing, nil) end, first = function(done) capture_screen(done, nil) end } end
		-- `show` and `ask` (docs/asking.md): about a path, about what the asker had on its standard input, or about something new. The last two are drafts.
		local function ask_about(shows, given, token, asker, done)
			--: is(shows, Boolean); is(given, Map(String, Json)); is(token, Optional(String)); is(asker, asking.Asker); is(done, Function({}, {}))
			--: returns()
			local function refuse(why)
				--: is(why, String)
				--: returns()
				asker.finish(starts.EXIT.wrong, why)
				done()
			end
			local texts = {} --: is(texts, Map(String, String))
			for name, value in pairs(given) do
				local is_need = name == "thing" or name == "new" or name == "name" or name == "question" or not shows and (name == "returns" or name == "closing")
				if not is_need then return refuse("“" .. (shows and "show" or "ask") .. "” has no argument “" .. name .. "”.") end
				if type(value) ~= "string" then return refuse("“" .. name .. "” must be a string.") end
				texts[name] = value
			end
			local returns, closing, new, name = texts.returns or "path", texts.closing or "ends", texts.new or "text", texts.name
			if not asking.RETURNS[returns] then return refuse("“returns” is “path” or “content”.") end
			if not asking.CLOSING[closing] then return refuse("“closing” must be “ends”, “waits”, “accepts” or “gives up”.") end
			if name and (name == "" or name:find("/", 1, true)) then return refuse("“name” can't be empty or contain “/”.") end
			local how = { shows = shows, question = texts.question, returns = returns, closing = closing, is_new = false, writes_to = nil } --: is(how, asking.How)
			local function begin(path, called)
				--: is(path, String); is(called, String)
				--: returns()
				local ask, why = asked_now.begin(path, called, how, asker)
				if not ask then return refuse(why or "") end
				-- Whoever asks may have written the file anew since it was last open, as `git commit` does: where the cursor was then is nowhere now. So it opens as if for the first time,
				-- unless something typed into it is still unsaved, which belongs where it was.
				local key = key_of(disk_addresses, disk_addresses.entry_address_from_path(reach, path))
				if not shows and not window_of(ask) and not done_in.is_unsaved(key) then done_in.forget(function(one) return one == key end) end
				-- Being asked is being asked to write, so it opens for that; what is only shown opens as usual.
				open_for_ask(path, token, not shows)
				done()
			end
			local path = texts.thing
			if path and o.kind(path) then return begin(path, name_of(path)) end
			if path and (shows or o.kind(path:match("^(.+)/[^/]+$") or "/") ~= "dir") then return refuse("“" .. path .. "” doesn't exist.") end
			local function draft(called, content)
				--: is(called, String); is(content, String)
				--: returns()
				local folder, trouble = o.drafts()
				if not folder then return refuse(trouble or "Can't create the drafts folder.") end
				-- The program doesn't end meanwhile, if this came as its last window closed.
				acting = acting + 1
				work.create_file(called, content, disk_addresses.folder_address_from_path(reach, folder), function(change, no, at)
					acting = acting - 1
					local there = change and disk_addresses.path_from_address(at)
					if not there then return refuse(no) end
					begin(there, name_of(there))
				end)
			end
			-- As an editor does with a path where nothing is: an empty text, which is only written there when it's accepted.
			if path then
				how.writes_to = path
				return draft(name_of(path), "")
			end
			local input = asker.input()
			if input then return draft(name or "Untitled.txt", input) end
			how.is_new = true
			if new == "text" then return draft(name or "Untitled.txt", "") end
			if new == "picture" then
				local blank = o.blank_picture
				if not blank then return refuse("Can't create a new image here.") end
				return draft(name or "Untitled.png", blank())
			end
			if new ~= "screenshot" then return refuse("“new” is “text”, “picture” or “screenshot”.") end
			acting = acting + 1
			capture_screen(function() acting = acting - 1 end, function(at, said)
				local there = at and disk_addresses.path_from_address(at)
				-- The person refused it: that is their answer.
				if not there and said == "" then
					asker.finish(starts.EXIT.given_up, "")
					return done()
				end
				if not there then return refuse(said) end
				begin(there, said)
			end)
		end
		out[#out + 1] = { id = "ask", run = nothing, asked = function(given, token, asker, done) ask_about(false, given, token, asker, done) end }
		out[#out + 1] = { id = "show", run = nothing, asked = function(given, token, asker, done) ask_about(true, given, token, asker, done) end }
		local indexes, with, look = o.indexes, o.open_with, o.look
		if indexes then add("indexed_folders", function()
			local why = indexes.open(bound, nil)
			if why then say(why) end
		end) end
		add("edit_look", function()
			local path, why = o.settings_file()
			if path then open_at(disk_addresses.entry_address_from_path(reach, path), name_of(path), nil, function(_, trouble) if trouble ~= "" then say(trouble) end end) else say(why) end
		end)
		local licenses = o.licenses
		if licenses then add("licenses", function() open_at(disk_addresses.entry_address_from_path(reach, licenses), name_of(licenses), nil, function(_, trouble) if trouble ~= "" then say(trouble) end end) end) end
		if look.is_dark() then add("look_light", function() look.appearance_editor.change_color_scheme({ subject_type_name = nil, address_key = nil, tab_settings_store = nil }, "light") end) else add("look_dark", function() look.appearance_editor.change_color_scheme({ subject_type_name = nil, address_key = nil, tab_settings_store = nil }, "dark") end) end
		if look.appearance_editor.find_chosen_color_scheme() then add("look_desktop", function() look.appearance_editor.change_color_scheme({ subject_type_name = nil, address_key = nil, tab_settings_store = nil }, nil) end) end
		if with then
			local is_on = with.is_on()
			add(is_on and "not_open_with" or "open_with", function()
				local ok, why = with.set(not is_on)
				say(not ok and "Can't change the “Open with” menus: " .. (why or "") or is_on and "Removed from “Open with” menus" or "Added to “Open with” menus")
			end)
		end
		for _, switch in ipairs(o.action_switches) do
			local is_on = switch.is_turned_on()
			add(is_on and switch.turns_off or switch.turns_on, function() say(switch.change_to(not is_on)) end)
		end
		add("quit", quit)
		return out
	end
	act = function(id, args, token, asker, done)
		local finish = asker.finish
		for _, one in ipairs(general_actions()) do
			if one.id == id then
				local given, asked = {}, one.asked --: is(given, Map(String, Json))
				if args:find("%S") then
					local read = json.parse_surrogateescape(args)
					if type(read) ~= "table" or read.discriminator ~= "object" then
						finish(starts.EXIT.wrong, "The arguments of “" .. id .. "” must be a JSON object.")
						return done()
					end
					given = read.fields
				end
				if asked then return asked(given, token, asker, done) end
				if next(given) ~= nil then
					finish(starts.EXIT.wrong, "“" .. id .. "” takes no arguments.")
					return done()
				end
				local first, by = one.first, one.by
				if not first then
					if by then by(token) else one.run() end
					finish(starts.EXIT.accepted, "")
					return done()
				end
				acting = acting + 1
				return first(function()
					acting = acting - 1
					finish(starts.EXIT.accepted, "")
					done()
				end)
			end
		end
		finish(starts.EXIT.wrong, "There is no action “" .. id .. "” that works without a window.")
		done()
	end
	local function open_finder(from, wants, words, picked, list, selects)
		--: is(from, Optional(Own)); is(wants, String); is(words, String); is(list, Optional(finders.SearchableList)); is(selects, Optional(Boolean))
		--: is(picked, Function({ Optional(String) }, {}))
		--: returns(Optional(finders.Finder))
		local here = from and disk_addresses.path_from_address(from.resource.address)
		local base = here and (o.kind(here) == "dir" and here or here:match("^(.+)/[^/]+$")) or nil --: is(base, Optional(String))
		--: is(picked, Function({ Optional(String) }, {}))
		local before = finder
		finder = nil
		if before then before.close() end
		local mine = nil --: is(mine, Optional(finders.Finder))
		local wants_folder = wants == "folder"

		-- What this search has listed, by the keys of its items.
		local found = {} --: is(found, Map(String, stepping.Known))
		-- among: the stepping through what was listed, for what was picked there; nil: a path was typed, and that names a folder.
		local function open_found(at, name, among)
			--: is(among, Optional(stepping.Stepping))
			--: is(at, String); is(name, String)
			--: returns()
			local path = disk_addresses.path_from_address(at)
			-- A folder is a place itself.
			local steps = (not path or o.kind(path) ~= "dir") and (among or path and places.named(path)) or nil
			-- "Go to location": the window goes to the folder, or to what is shown as one. Any other file opens a window of its own.
			if selects and from and path then
				find_thing(at, name, function(one, trouble)
					if not one then return from.show_message(trouble) end
					if travel.navigate_into(one, from, false, steps) then return end
					open_at(at, name, nil, function(new, why)
						if new and steps then new.hand(steps) end
						if why ~= "" then from.show_message(why) end
					end)
				end)
				return
			end
			if wants == "tab" and from then return tab_groups.open_at(at, name, from, steps) end
			-- What the search finds opens from the window that asked as from a folder: a place goes on there, if the settings say so. One that has a window is gone to instead.
			local is_shown = false
			for _, one in ipairs(all) do is_shown = is_shown or path ~= nil and not one.requested_viewer_id and not one.against and disk_addresses.path_from_address(one.resource.address) == path end
			if from and not list and not is_shown then
				local asked = from
				find_thing(at, name, function(one, trouble)
					if not one then return asked.show_message(trouble) end
					local where = tab_groups.tabbing.opens_in(one, false)
					local goes = where == "same_tab" or tab_groups.tabbing.opens_in(one, true) == "same_tab"
					if goes and travel.navigate_into(one, asked, where == "same_tab", steps, nil, where == "new_tab") then return end
					if where == "new_tab" then return tab_groups.open_at(at, name, asked, steps) end
					open_at(at, name, nil, function(new, why)
						if new and steps then new.hand(steps) end
						if why ~= "" then asked.show_message(why) end
					end)
				end)
				return
			end
			open_at(at, name, nil, function(new, trouble)
				if new and steps then new.hand(steps) end
				if trouble ~= "" and from then from.show_message(trouble) end
			end)
		end
		local function steps_found()
			--: returns(Optional(stepping.Stepping))
			local now = mine
			if not now then return nil end
			local items, is_cut = now.listed()
			local list = {} --: is(list, List(stepping.Known))
			for _, item in ipairs(items) do list[#list + 1] = found[item.key] end
			-- Required here, as this function is at LuaJIT's limit of 60 upvalues.
			return require("pdog.neighbor_navigation").fixed(list, function(there)
				local path = disk_addresses.path_from_address(there)
				return not path or o.kind(path) ~= nil
			end, is_cut)
		end
		local function item_of(one, is_first)
			--: is(one, finders.Known); is(is_first, Boolean)
			--: returns(palettes.PaletteItem)
			-- Two sources can know the same file by different addresses.
			local key = disk_addresses.path_from_address(one.at) or one.at
			found[key] = { at = one.at, name = one.name }
			return { is_first = is_first, key = key, label = one.name, secondary_text = one.note, shortcut_text = nil, get_thumbnail = function() return small_in_finder(one.at) end, run = function()
				if wants_folder then return picked(one.at) end
				open_found(one.at, one.name, steps_found())
			end }
		end
		-- Once the user has asked for contents, all searches until the palette closes include them.
		local reads_all = false --: is(reads_all, Boolean)
		local function always(id, ask)
			--: is(id, String); is(ask, sources.SearchFunction)
			--: returns(sources.Source)
			local said = o.shipped.sources[id]
			return { id = id, label = said and said.label or id, scope = said and said.scope or {}, activation_condition = "always", is_at_once = id ~= "files", open = function(_) return { ask = ask }, nil end }
		end
		local searched = {} --: is(searched, List(sources.Source))
		if not wants_folder then
			searched[#searched + 1] = always("actions", function(typed, add, ended)
				local out, all = {}, nil --: is(out, List(sources.Entry)); is(all, Optional(List(palettes.PaletteItem)))
				if from then all = from.actions()
				else
					local general = {} --: is(general, List(palettes.PaletteItem))
					for _, one in ipairs(general_actions()) do
						local person = o.shipped.people[one.id]
						if person then general[#general + 1] = { key = "do " .. one.id, is_destructive = person.shows_danger, is_last = person.is_last, label = (one.label or person.label) .. (one.of and " “" .. one.of .. "”" or ""), alternative_palette_item_names = person.alternative_action_names, search_terms = person.words, secondary_text = person.about or "", shortcut_text = bindings.find_command_key_label(bound, one.id), run = one.run } end
					end
					all = general
				end
				for _, one in ipairs(all or {}) do if finders.matches_word_prefixes(one.label .. " " .. (one.search_terms or ""), typed) then
					-- Before anything is typed, the actions stay in their order, which is by use; what is marked as last stays last.
					if typed == "" then one.is_first = not one.is_last else one.is_last = nil end
					local person = o.shipped.people[one.key:match("^do (.*)$") or ""]
					if typed ~= "" and person and person.is_excluded_from_quick_access then one.is_creation_offer = true end
					out[#out + 1] = { item = one, fit = nil }
				end end
				add(out)
				ended()
				return nil
			end)
			searched[#searched + 1] = always("windows", function(typed, add, ended)
				local out = {} --: is(out, List(sources.Entry))
				-- `all` has the last used one at the end. The one that this was called from is where the person is already.
				if typed:find("%S") then for i = #all, 1, -1 do
					local one = all[i]
					if one and one ~= from and finders.matches(one.resource.name, typed) then
						local path = disk_addresses.path_from_address(one.resource.address)
						-- The key of its thing, as rows of files have it: an open thing is one row, this one.
						out[#out + 1] = { item = { key = one.resource.address, label = one.resource.name, secondary_text = (path and short(path:match("^(.+)/[^/]+/*$") or "/") .. " · " or "") .. "Open window" .. (one.is_unsaved() and " · Unsaved" or ""), run = function()
							one.bring_to_front()
							one.go_to()
						end }, fit = nil }
					end
				end end
				add(out)
				ended()
				return nil
			end)
		end
		if not wants_folder then
			searched[#searched + 1] = always("closed", function(typed, add, ended)
				local out = {} --: is(out, List(sources.Entry))
				for i, one in ipairs(closed.list_entries()) do if finders.matches(one.name, typed) then
					local at = kept.at(one.address)
					local path = disk_addresses.path_from_address(at)
					local place = path and short(path:match("^(.+)/[^/]+/*$") or "/") .. " · " or ""
					local is_there = not kept.is_missing(one.address) and (not path or o.kind(path) ~= nil)
					out[#out + 1] = { item = { key = "closed " .. i, label = one.name, secondary_text = place .. (is_there and "Closed " or "No longer exists · Closed ") .. recently_closed.format_elapsed_time(one, o.now_unix_seconds()), get_thumbnail = function() return is_there and small_in_finder(at) or nil end, run = function() reopen(one) end }, fit = nil }
				end end
				add(out)
				ended()
				return nil
			end)
			searched[#searched + 1] = always("waiting", function(typed, add, ended)
				local out = {} --: is(out, List(sources.Entry))
				if typed:find("%S") then for _, one in ipairs(waiting_rows(typed)) do out[#out + 1] = { item = one, fit = nil } end end
				add(out)
				ended()
				return nil
			end)
			-- What was made here and has no place yet, such as a screenshot, and isn't in a window: it stays until somebody saves or deletes it (docs/capture.md).
			searched[#searched + 1] = always("drafts", function(typed, add, ended)
				if not typed:find("%S") or o.kind(o.drafts_path) ~= "dir" then
					ended()
					return nil
				end
				local folder_at, is_open = disk_addresses.folder_address_from_path(reach, o.drafts_path), {} --: is(is_open, Map(String, Boolean))
				for _, one in ipairs(all) do is_open[one.resource.address] = true end
				o.list(folder_at, nil, function(listed)
					local out = {} --: is(out, List(sources.Entry))
					for _, name in ipairs(listed and listed.names or {}) do
						local at = thing.in_folder(reach, folder_at, name)
						local title = draft_files.find_shown_name(at, name)
						if not is_open[at] and finders.matches(title, typed) then
							out[#out + 1] = { item = { key = at, label = title, secondary_text = "Draft · Unsaved", run = function() open_at(at, title, nil, function(_, trouble) if trouble ~= "" then notice(trouble, nil) end end) end }, fit = nil }
						end
					end
					add(out)
					ended()
				end)
				return nil
			end)
			searched[#searched + 1] = always("program", function(typed, add, ended)
				local out = {} --: is(out, List(sources.Entry))
				local function offer(id, run)
					--: is(id, String); is(run, Function({}, {}))
					--: returns()
					local person = o.shipped.people[id]
					if person and (typed ~= "" or not from) and finders.matches_word_prefixes(person.label .. " " .. (person.words or ""), typed) then out[#out + 1] = { item = { is_first = typed == "" or nil, is_destructive = person.shows_danger, key = "do " .. id, label = person.label, alternative_palette_item_names = person.alternative_action_names, search_terms = person.words, secondary_text = "", run = run }, fit = nil } end
				end
				if o.anywhere then offer(has_key and "no_key_anywhere" or "key_anywhere", function() set_key(not has_key) end) end
				-- A key from anywhere for each action that proposes one. The ids of these two are the action's with "_key", and "no_" before it.
				if o.anywhere then
					local ids = {} --: is(ids, List(String))
					for _, one in ipairs(general_actions()) do if o.shipped.anywhere[one.id] then ids[#ids + 1] = one.id end end
					for _, id in ipairs(ids) do
						local is_on = false
						for _, one in ipairs(shortcuts) do is_on = is_on or one == id end
						offer(is_on and "no_" .. id .. "_key" or id .. "_key", function() set_shortcut(id, not is_on) end)
					end
				end
				if has_newer then offer("restart", restart) end
				offer(stays and "no_stay" or "stay", function()
					local is_on = not stays
					if change(o.settings.now().desktop.keep_running_without_windows.create_change(is_on)) then notice(is_on and "Pandora's Glass keeps running without windows. “Quit” stops it." or "Pandora's Glass quits when its last window closes.", nil) end
				end)
				offer(o.copies.is_on() and "clipboard_off" or "clipboard_on", function() o.copies.set_on(not o.copies.is_on()) end)
				if typed ~= "" then offer("clear_clipboard", o.copies.clear) end
				local clear_action_suggestion_history = ask_to_clear_action_suggestion_history
				if typed ~= "" and clear_action_suggestion_history then offer("clear_action_suggestion_history", clear_action_suggestion_history) end
				offer(drops and "no_drops" or "drops", function()
					local is_on = not drops
					if change(o.settings.now().desktop.accept_drops_on_desktop.create_change(is_on)) and is_on then notice("Files dropped on the desktop now open in Pandora's Glass. Clicks on the desktop don't reach the wallpaper or desktop shell.\nTo turn off: “Stop accepting drops on the desktop”.", nil) end
				end)
				-- A folder of notes is named where it is shown.
				local notebooks, front = o.notebooks, all[#all]
				local folder = front and disk_addresses.path_from_address(front.resource.address)
				if notebooks and folder and o.kind(folder) == "dir" then
					local is_one = notebooks.has(folder)
					offer(is_one and "no_notes_here" or "notes_here", function()
						local why = notebooks.set(folder, not is_one)
						notice(why or (is_one and "Notes in “" .. short(folder) .. "” are no longer searched." or "Notes in “" .. short(folder) .. "” are now searched." .. (notebooks.has_texts(folder) and "" or "\nNames only. “Index this folder” adds their text.")), nil)
					end)
				end
				add(out)
				ended()
				return nil
			end)
		end
		searched[#searched + 1] = always("recent", function(typed, add, ended)
			local out = {} --: is(out, List(sources.Entry))
			for _, one in ipairs(recent) do
				local path = recent_path(one)
				local address = path and disk_addresses.entry_address_from_path(reach, path)
				local is_draft = address ~= nil and draft_files.is_draft_address(address)
				-- Once something is typed, the sources "windows" and "drafts" list the drafts.
				if path and address and o.kind(path) and finders.matches(name_of(path), typed) and (one.is_folder or not wants_folder) and not (is_draft and typed:find("%S")) then
					out[#out + 1] = { item = item_of({ at = address, name = draft_files.find_shown_name(address, name_of(path)), is_folder = one.is_folder, note = is_draft and "Draft · Unsaved" or short(path) }, typed == ""), fit = nil }
				end
			end
			if finders.matches_word_prefixes("Home folder", typed) then out[#out + 1] = { item = item_of({ at = disk_addresses.entry_address_from_path(reach, o.home), name = "Home folder", is_folder = true, note = "" }, typed == ""), fit = nil } end
			add(out)
			ended()
			return nil
		end)
		searched[#searched + 1] = always("files", function(typed, give, ended, again)
			if not typed:find("%S") then
				ended()
				return nil
			end
			return look(typed, function(found)
				local more = {} --: is(more, List(sources.Entry))
				for _, one in ipairs(found) do
					local is_folder = one.thing.type_name == "folders.folder.Subfolder"
					if is_folder or not wants_folder then
						more[#more + 1] = { item = item_of({ at = one.thing.address, name = one.thing.name, is_folder = is_folder, note = table.concat(one.places, " / ") .. (one.line and " · " .. one.line or "") }, false), fit = one.rank >= 4 and one.rank or nil }
					end
				end
				give(more)
			end, function(is_left_out)
				local name, offers = typed:match("^%s*(.-)%s*$") or typed, {} --: is(offers, List(sources.Entry))
				if not wants_folder then
					if is_left_out then
						offers[#offers + 1] = { item = { is_creation_offer = true, should_keep_palette_open = true, key = "contents", label = "Search file contents for “" .. name .. "”", secondary_text = "", shortcut_text = nil, get_thumbnail = nil, run = function()
							reads_all = true
							again()
						end }, fit = nil }
					end
					local searches = o.searches
					if searches and not searches.has(name) then
						offers[#offers + 1] = { item = { is_creation_offer = true, key = "save search", label = "Save search “" .. name .. "”", secondary_text = "", shortcut_text = nil, get_thumbnail = nil, run = function()
							searches.save(name, function(change, why)
								if from then from.on_action_finished(change, why) elseif why ~= "" then o.log(why) end
								if change then open_found(searches.at_of(name), name, nil) end
							end)
						end }, fit = nil }
					end
					offers[#offers + 1] = { item = { is_creation_offer = true, key = "new text", label = "New text file “" .. name .. "”", secondary_text = "", shortcut_text = nil, get_thumbnail = nil, run = function() add((name:gsub("/", " ")) .. ".txt", "", nil, from, function(own) if own then own.begin_typing() end end) end }, fit = nil }
				end
				give(offers)
				ended()
			end, wants_folder and "names" or reads_all and "all" or "indexed")
		end)
		if not wants_folder then for _, one in ipairs(o.sources or {}) do searched[#searched + 1] = one end end
		local introduced_by = not list and not wants_folder and introduction or nil
		local lost = o.loses_changes() and thing_windows.LOSES or nil
		local message = lost and introduced_by and lost .. "\n" .. introduced_by or lost or introduced_by
		local function scopes()
			--: returns(List(String))
			local out, has = {}, {} --: is(out, List(String)); is(has, Set(String))
			for _, source in ipairs(searched) do for _, word in ipairs(source.scope) do if not has[word] then out[#out + 1], has[word] = word, true end end end
			return out
		end
		local conditions = not list and not wants_folder and o.conditions and o.conditions(scopes) or nil
		local new, why = finders.open({ conditions = conditions, keys = key_setter and { shown = function(id) return bindings.find_command_key_label(bound, id) end, listen = key_setter.listen } or nil, message = message, list = list, open_palette = windows.open_palette, result_filter = wants, initial_text = words, quit = quit, reopen = reopen_last, picked = picked, sources = searched, chosen = chosen, schedule = o.wake, selects = selects, complete = function(typed, told) complete(typed, told, base) end, open = function(at, name) open_found(at, name, nil) end, find_thumbnail_by_address = small_in_finder, get_theme = function() return o.look.get_theme(nil, nil) end, blank = o.shipped.blank, now_ms = o.now_ms,
			find_accepted_media_type = takes, on_drop_or_paste = function(given, is_read) take(given, nil, nil, is_read) end, on_closed = function(lost)
				if finder == mine then finder = nil end
				if lost and not is_ending then
					keep(nothing)
					is_ending = true
				end
			end })
		mine, finder = new, new
		if not new then
			o.log(why or "there is no window")
			picked(nil)
		elseif introduced_by then introduced() end
		return new
	end
	show_waiting = function()
		open_finder(nil, "all", "", function() end, { title = "Waiting for you", help = "Name, app or question", nothing = function(words) return words == "" and "No app is waiting for you" or "No results for “" .. words .. "”" end,
			ask = function(words, add)
				add(waiting_rows(words))
				return nil
			end })
	end
	local function find(from)
		--: is(from, Optional(Own))
		--: returns()
		open_finder(from, "all", "", function() end, nil)
	end
	-- Called from outside the program's windows, the same key closes it again.
	find_anywhere = function()
		local now = finder
		if now then now.close() else find(nil) end
	end

	local function switch(from, is_same)
		--: is(from, Own); is(is_same, Boolean)
		--: returns(Optional(Function({}, {})))
		local others, type_now = {}, from.way() --: is(others, List(Own))
		-- `all` has the last used one at the end.
		for i = #all, 1, -1 do
			local one = all[i]
			if one and one ~= from and (not is_same or one.way() == type_now) then others[#others + 1] = one end
		end
		if #others == 0 then return nil end
		return function()
			local out = {} --: is(out, List(open_windows.Window))
			for i, one in ipairs(others) do
				local path = disk_addresses.path_from_address(one.resource.address)
				out[i] = { id = one.id, at = one.resource.address, name = one.resource.name, folder = path and short(path:match("^(.+)/[^/]+/*$") or "/") or "", type = one.way() or "", is_unsaved = one.is_unsaved(), go_to = function()
					one.bring_to_front()
					-- Hyprland and sway only mark it as urgent then.
					one.go_to()
				end }
			end
			open_finder(from, "all", "", function() end, open_windows.create_window_list(out, is_same and "Switch to another window of this type" or "Switch window", small_in_finder))
		end
	end

	-- For a folder of the disk: its path in the search, selected, where a path is completed as it's typed and Enter goes there.
	local function go_to_location(from)
		--: is(from, Own)
		--: returns(Optional(Function({}, {})))
		local path = disk_addresses.path_from_address(from.resource.address)
		if not path or o.kind(path) ~= "dir" then return nil end
		return function() open_finder(from, "all", (short(path):gsub("/*$", "/")), function() end, nil, true) end
	end
	local function go_to_symbol(from)
		--: is(from, Own)
		--: returns(Optional(Function({}, {})))
		local field = from.text()
		local list = field and symbols.create_symbol_list(field, function(place) field:select_quoted_text(place) end)
		if not list then return nil end
		return function() open_finder(from, "all", "", function() end, list) end
	end

	local function whole(list, told)
		--: is(list, List(Thing)); is(told, Function({ List(Thing) }, {}))
		return many.whole(list, told)
	end
	--: is(whole, shelves.Whole)
	-- The actions for a copy in the clipboard history, in addition to those for any file.
	local with_copies = { actions_of = function(all_of_them, tell, mover)
		local out = work.actions_of(all_of_them, tell, mover)
		-- What is in the trash keeps its name: the trash has noted where it was under the name that it has there.
		local place, is_trashed = trash_place, #all_of_them > 0
		for _, one in ipairs(all_of_them) do is_trashed = is_trashed and place ~= nil and place.is_in(one) end
		if is_trashed then
			for i = #out, 1, -1 do if (out[i] or { id = "" }).id == "rename" then table.remove(out, i) end end
		end
		for _, one in ipairs(o.copies.actions_of(all_of_them, tell)) do out[#out + 1] = one end
		for _, one in ipairs(o.shelf.actions_of(all_of_them, tell, whole)) do out[#out + 1] = one end
		for _, one in ipairs(o.properties and o.properties.actions_of(all_of_them, tell) or {}) do out[#out + 1] = one end
		for _, one in ipairs(o.started_extensions and o.started_extensions.extension_actions(all_of_them, tell) or {}) do out[#out + 1] = one end
		return out
	end, unpack = work.unpack, pack = work.pack, move = work.move, link = work.link, copy = work.copy, remove = work.remove, create_file = work.create_file, note_files_written = work.note_files_written, add_all = work.add_all, put_in_trash = work.put_in_trash, put_back = work.put_back, again = function(data) return o.started_extensions and o.started_extensions.change_kept(data) or work.again(data) end } --: is(with_copies, doing.UndoableActions)

	local change_files = { copy = function(one, folder, told)
		local function done(change, why) told(change, why) end
		--: is(done, doing.Done)
		work.copy({ one }, disk_addresses.folder_address_from_path(reach, folder), done)
	end, remove = function(path, told)
		local function done(change, why) told(change, why) end
		--: is(done, doing.Done)
		local at = disk_addresses.entry_address_from_path(reach, path)
		reach.find_resource(at, function(found)
			if found.discriminator ~= "done" then return told(nil, results.error_message_from_result(found)) end
			local there = thing.read(o.types, found.value.type_name, found.value.value)
			if not there then return told(nil, "This type of item isn't supported.") end
			there.address, there.versioned_address = thing.strip_version(at), found.value.address
			work.remove({ there }, done)
		end)
	end } --: is(change_files, way.ChangeFiles)
	local share = o.share
	local deletes = nil --: is(deletes, Optional(deleting.Deleting))
	local function confirm(asked)
		--: is(asked, confirms.Asked)
		--: returns()
		local closed = asked.closed
		open_questions = open_questions + 1
		tell_slow()
		local why = confirms.open({ now_ms = o.now_ms, seen = function() return o.look.get_theme(nil, nil) end, bindings = bound, windows = o.windows, person = o.person, log = o.log }, { field = asked.field, typed = asked.typed, is_destructive = asked.is_destructive, is_ready = asked.is_ready, question = asked.question, description = asked.description, yes = asked.yes, no = asked.no, run = asked.run, closed = function()
			open_questions = open_questions - 1
			if closed then closed() end
			tell_slow()
		end })
		if why then o.log(why) end
	end
	ask_to_clear_action_suggestion_history = function()
		confirm({ is_destructive = true, question = "Clear the suggestion history?", description = "Which actions you used, after which action and in which folder, is deleted permanently. The suggestions that come with the app remain.", yes = "Clear", run = erase_action_suggestion_history })
	end
	local indexes = o.indexes
	local function is_below(path, outer)
		--: is(path, String); is(outer, String)
		--: returns(Boolean)
		return path == outer or path:sub(1, #outer + 1) == outer .. "/"
	end
	-- The path on this computer's disk, or the address on another machine as people see it (folders.remote_address.shown).
	local function where_of(at)
		--: is(at, String)
		--: returns(Optional(String))
		local remote = o.remote
		return disk_addresses.path_from_address(at) or remote and remote.shown(at) or nil
	end
	-- The folders on other machines that something is being deleted from, by their addresses as people see them. deleting takes them for paths.
	local far_folders = {} --: is(far_folders, Map(String, folders.Folder))
	-- The things there are gone for good: their windows close, and their unsaved changes, undo steps and place in the index go with them.
	local function gone(paths)
		--: is(paths, List(String))
		--: returns()
		local function is_gone(path)
			--: is(path, String)
			--: returns(Boolean)
			for _, one in ipairs(paths) do if is_below(path, one) then return true end end
			return false
		end
		local open = {} --: is(open, List(Own))
		for i, one in ipairs(all) do open[i] = one end
		for _, one in ipairs(open) do
			local path = where_of(one.resource.address)
			if path and is_gone(path) then
				is_deleted[one.id] = true
				one.close()
			end
		end
		done_in.forget(is_gone)
		draft_files.forget_screenshot_titles(function(key) return is_gone(disk_addresses.path_from_address(kept.at(key)) or key) end)
		closed.forget(function(key)
			local path = disk_addresses.path_from_address(kept.at(key))
			return path ~= nil and is_gone(path)
		end)
		for i = #recent, 1, -1 do
			local one = recent[i]
			local path = one and recent_path(one)
			if path and is_gone(path) then table.remove(recent, i) end
		end
		if indexes then for _, path in ipairs(paths) do indexes.folders.deleted(path) end end
		o.smalls.forget(paths)
		save()
	end
	deletes = deleting.new({ folder = function(path) return far_folders[path] or o.folder(path) end, trash = o.trash, file_system_of = o.file_system_of, confirm = confirm, shown = function(path) return short(o.shown(path)) end, count_unsaved = function(path)
		local found, count = {}, 0 --: is(found, Set(String))
		for _, key in ipairs(done_in.unsaved()) do if is_below(key, path) then found[key] = true end end
		for _, one in ipairs(all) do
			local own = disk_addresses.path_from_address(one.resource.address)
			-- Its window knows best.
			if own and is_below(own, path) then found[own] = one.is_unsaved() or nil end
		end
		for _ in pairs(found) do count = count + 1 end
		return count
	end, deleted = gone, busy = function(by) opening = opening + by end, cancel_key = function() return bindings.find_command_key_label(bound, "cancel") end, now_ms = o.now_ms, wake = o.wake })
	trash_place = require("pdog.trash_actions").new(disk_addresses, { trash = o.trash, reach = reach, kind = o.kind, make_folders = o.make_folders, find = find_thing, confirm = confirm, shown = function(path) return short(o.shown(path)) end, put_back = work.put_back, remove = work.remove,
		delete = function(items, from, as) if deletes then deletes.ask(items, from, as) end end })
	-- What somebody can do about the index of the folder at this path. say: beside the window that asks.
	local function indexing_of(path, say)
		--: is(path, String); is(say, Function({ String }, {}))
		--: returns(Optional(way.Indexing))
		if not indexes then return nil end
		local folders = indexes.folders
		local function open(pending)
			--: is(pending, Optional(String))
			--: returns()
			local why = indexes.open(bound, pending)
			if why then say(why) end
		end
		local own = { can_add = function() return folders.can_add(path) end, add = function()
			local offer = folders.offer(path)
			if not offer then return say("Can't index this folder.") end
			if offer.why then return open(path) end
			local why = folders.add(path, true)
			say(why or "Indexing this folder…")
		end, searched = function()
			if not folders.is_automatic() then return end
			local offer = folders.offer(path)
			if not offer or offer.why then return end
			say(folders.add(path, false) or "Indexing this folder…")
		end, info = function()
			local info = folders.info(path)
			return info and { said = info.said, is_done = info.is_done } or nil
		end, open = function() open(nil) end, recheck = function(done)
			local place = folders.place(path)
			if place then place.index.refresh(function(looked) if looked.discriminator == "done" then done() else return end end) end
		end } --: is(own, way.Indexing)
		return own
	end
	-- What somebody means who searches in files while a file is open: the innermost folder around it that a window shows; or else the repository that it's in, or its own folder.
	local function folder_around(path)
		--: is(path, String)
		--: returns(Optional(String))
		local best, folder = nil, path:match("^(.+)/[^/]*$") --: is(best, Optional(String))
		for _, one in ipairs(all) do
			local own = one.folder()
			local there = own and disk_addresses.path_from_address(own.address)
			if there and path:sub(1, #there + 1) == there .. "/" and #there > #(best or "") then best = there end
		end
		if best then return best end
		local at = folder
		while at do
			if o.kind(at .. "/.git") then return at end
			at = at:match("^(.+)/[^/]*$")
		end
		return folder
	end
	-- Goes on with a newly written file in place of this window: with its place, view, texts and their undo steps. What is unsaved here is in the new file, so nothing of it stays with
	-- the original. taken(is_taken): whether own.out() leaves that out. The steps of the window itself, such as a rename, are about the original and don't go along.
	local function continue_window_with_saved_file(own, saved_address, taken, finished)
		--: is(own, Own); is(saved_address, String); is(taken, Function({ Boolean }, {})); is(finished, Function({}, {}))
		--: returns()
		opening = opening + 1
		local folder_of_saved_file = thing.split_entry_address(saved_address)
		if folder_of_saved_file then last_place = disk_addresses.path_from_address(folder_of_saved_file) or last_place end
			local from, to, is_elsewhere = own.resource.address, disk_addresses.path_from_address(saved_address) and saved_address or thing.strip_version(saved_address), false
			local _, new_name = thing.split_entry_address(to)
			for _, one in ipairs(all) do is_elsewhere = is_elsewhere or one ~= own and one.is_shared() and key_of(disk_addresses, one.resource.address) == key_of(disk_addresses, from) end
			taken(true)
			done_in.settle()
			local state = {} --: is(state, Map(String, Json))
			for field, one in pairs(values.expect_fields(own.serialize_state())) do if field ~= "done" and field ~= "undone" and field ~= "session" then state[field] = one end end
			state.at = to
			if own.is_shared() then for field, text in pairs(done_in.texts(key_of(disk_addresses, from))) do done_in.adopt(key_of(disk_addresses, to), field, text) end end
			open_at(to, new_name or own.resource.name, object(state), function(new, trouble)
				if not new then
					-- The file is written, so this isn't a failure to save it.
					opening = opening - 1
					taken(false)
					own.show_message("Saved, but it can't be opened: " .. trouble)
					return finished()
				end
				opening = opening - 1
				is_deleted[own.id], is_passing[own.id] = true, true
				own.close()
				if not is_elsewhere then done_in.forget(function(one) return one == key_of(disk_addresses, from) end) end
				local draft = draft_files.is_draft_address(from) and disk_addresses.path_from_address(from)
				if draft then
					o.drop_draft(draft)
					gone({ draft })
				end
				new.show_message("Saved as “" .. new.resource.name .. "”")
				finished()
			end, nil, nil, true)
	end
	local asking_folder = nil --: is(asking_folder, Optional(Own))
	-- The folder window that takes the save prompt over from the window that it was opened from, once it has the keyboard.
	local prompt_folder_window = nil --: is(prompt_folder_window, Optional(Own))
	local save_prompt_host = nil --: is(save_prompt_host, Optional(prompts.StatusLinePromptHost))
	local prompt_host = o.create_status_line_prompt_host(function()
		for _, own in ipairs(all) do own.placing() end
		-- The folder window that was only opened for the question.
		local extra = asking_folder
		if extra and save_prompt_host and not save_prompt_host.find_open_text_prompt() then
			asking_folder, prompt_folder_window = nil, nil
			is_passing[extra.id] = true
			extra.close()
		end
	end)
	save_prompt_host = prompt_host
	local function find_default_folder_for_saving(item_address)
		--: is(item_address, String)
		--: returns(Optional(String))
		-- A draft has no folder: where the last one went, or home.
		if draft_files.is_draft_address(item_address) then return disk_addresses.entry_address_from_path(reach, last_place or o.home) end
		local folder = thing.split_entry_address(item_address)
		return folder
	end
	local function show_folder_with_save_prompt(folder_address)
		--: is(folder_address, String)
		--: returns()
		local count = opened_count
		open_at(folder_address, name_of(disk_addresses.path_from_address(folder_address) or ""), nil, function(own, trouble)
			if trouble ~= "" then notice(trouble, nil) end
			if not own then return end
			if not prompt_host.find_open_text_prompt() then
				if opened_count > count then
					is_passing[own.id] = true
					own.close()
				end
				return
			end
			prompt_folder_window = own
			if opened_count > count then asking_folder = own end
		end)
	end
	local function has_unsaved_changes_at(file_address)
		--: is(file_address, String)
		--: returns(Boolean)
		local wanted_path = disk_addresses.path_from_address(file_address) or file_address
		for _, key in ipairs(done_in.unsaved()) do if (disk_addresses.path_from_address(key) or key) == wanted_path then return true end end
		for _, own in ipairs(all) do if own.is_unsaved() and (disk_addresses.path_from_address(own.resource.address) or own.resource.address) == wanted_path then return true end end
		return false
	end
	-- Calls a method of an item that returns nothing of use; on_called(why), "" if it went well.
	local function call_item_method(item, method_name, argument, on_called)
		--: is(item, thing.Resource); is(method_name, String); is(argument, Optional(Json)); is(on_called, Function({ String }, {}))
		--: returns()
		reach.call(item.versioned_address, method_name, argument, function(result)
			on_called(result.discriminator == "done" and "" or results.error_message_from_result(result))
		end)
	end
	local saved_item_access = o.create_read_only_item_access(reach, o.types)
	local new_item_saving = o.create_new_item_saving({
		parse_typed_path = o.parse_typed_save_path,
		look_up_destination = o.create_save_destination_lookup({ find_resource_at_address = saved_item_access.find_resource_at_address, find_entry_in_folder = saved_item_access.find_entry_in_folder,
			find_child_item_address = saved_item_access.find_child_item_address, find_containing_folder_address = saved_item_access.find_containing_folder_address,
			find_local_folder_address = function(folder_path) return disk_addresses.folder_address_from_path(reach, folder_path) end, find_local_folder_path = disk_addresses.path_from_address,
			find_displayed_folder_path = function(folder_address)
				local folder_path = disk_addresses.path_from_address(o.shelf.real_at(folder_address))
				if folder_path then return o.shown(folder_path) end
				local remote = o.remote
				return remote and remote.shown(folder_address) or nil
			end, local_home_folder_path = o.home, destination_type_descriptions = o.types }),
		decide_about_existing_file = o.create_existing_file_replacement_decision({
			is_same_file_address = function(address, other_address) return (disk_addresses.path_from_address(address) or address) == (disk_addresses.path_from_address(other_address) or other_address) end,
			has_unsaved_changes = has_unsaved_changes_at, ask_to_confirm = confirm }),
		new_item_prompt_host = prompt_host, find_default_folder_address = find_default_folder_for_saving, show_folder_with_prompt = show_folder_with_save_prompt,
		written_item_access = saved_item_access,
		create_new_item_file = function(name, content, folder_address, on_created) work.create_file(name, content, folder_address, on_created) end,
		replaced_file_operations = { move_item_to_trash = function(item, on_moved) work.remove({ item }, on_moved) end,
			rename_item = function(item, new_name, on_renamed) call_item_method(item, "rename", new_name, on_renamed) end,
			remove_new_file = function(item, on_removed) call_item_method(item, "remove", nil, on_removed) end },
		adjust_unfinished_save_count = function(by) opening = opening + by end,
		report_save_failure_of_closed_window = function(message) if not is_ending then notice(message, nil) end end,
	})
	forget_window = function(own)
		local key = key_of(disk_addresses, own.resource.address)
		is_deleted[own.id] = true
		done_in.forget(function(one) return one == key end)
	end
	find_for_tab = function(own) open_finder(own, "tab", "", function() end, nil) end
	again_at = function(own, after)
		local steps, show = own.steps, travel.again
		local out = steps and steps.out
		local wrote = out and out()
		local had = wrote ~= nil and values.expect_fields(wrote) or {} --: is(had, Map(String, Json))
		local at = had["at"]
		local now = type(at) == "string" and after(at) or nil
		if now then
			local fields = {} --: is(fields, Map(String, Json))
			for name, one in pairs(had) do fields[name] = one end
			fields.at = now
			own.hand(places.read(object(fields)))
		end
		if show then show(own) end
	end
	program = { travel = travel, steps_in = places.in_folder, tabs = tab_groups.tabbing, find_external_question = asked_now.row, window_replacements = o.window_replacements, loses = o.loses_changes, on_window_closing = function(own, is_lost, go_on)
		-- A window that goes with the program or the desktop wasn't closed by the person: whoever asked hears that the program ended.
		if is_lost or is_ending then return go_on() end
		is_passing[own.id] = asked_now.row(own.resource.address) ~= nil or is_passing[own.id]
		-- The program doesn't end with its last window while an answer is being written.
		opening = opening + 1
		asked_now.closed(own, function()
			opening = opening - 1
			go_on()
		end)
	end, open_inside = open_inside, is_draft = draft_files.is_draft_address, color_dialog = o.color_dialog, palette = o.palette, pick_color = o.pick_color, kept_view = kept_view, keep_view = keep_view, confirm = confirm, find_around = function(path, text, from)
		local folder = folder_around(path)
		if not folder then return end
		open_at(disk_addresses.entry_address_from_path(reach, folder), name_of(folder), nil, function(own, trouble)
			if own then own.find_in_files(text) elseif trouble ~= "" then from.show_message(trouble) end
		end)
	end, indexing_of = indexing_of, change_files = change_files, files_at = function(at, say)
			local path = disk_addresses.path_from_address(at)
			return path and { indexing = indexing_of(path, say), path = path, texts = texts, open = function(which, place, told)
				open_at(disk_addresses.entry_address_from_path(reach, which), name_of(which), nil, function(own, trouble)
					local field = own and own.go_to_text()
					if field and own then
						field:select_quoted_text(place)
						if told then told(field) end
						-- Not that it was open already.
						own.show_message("")
					end
					local front = all[#all]
					if trouble ~= "" and front then front.show_message(trouble) end
				end)
			end } or nil
		end, create_files_with_shown_content = unsaved_changes_in_copies.create_files_for_other_programs, cut_state = pasted.cut_state, move = pasted.move, unpack = pasted.unpack, pack = o.packing and function(things, folder_address, archive_name, archive_format, from_window, on_packed)
			if not draft_files.is_drafts_folder(folder_address) then return pasted.pack(things, folder_address, archive_name, archive_format, from_window, on_packed) end
			-- A draft has no folder that the person knows, so they have to be told where its archive is.
			local folder_path = last_place or o.home
			pasted.pack(things, disk_addresses.folder_address_from_path(reach, folder_path), archive_name, archive_format, from_window, function(change, why)
				local list_brought = change and change.brought
				local archive = list_brought and list_brought(true)[1]
				on_packed(change, why == "" and archive and "“" .. archive.name .. "” is in " .. short(folder_path) .. "." or why)
			end)
		end or nil, pack_formats = o.packing and o.packing.list_writable_formats or nil, open_represented_folder = lead, mount_image = o.mount_image and function(path, say, opened)
			local mount = o.mount_image
			if mount then mount(path, function(place, why) if place then find_folder(place, say, opened) else say(why) end end) end
		end or nil, drop_preview = held, restart = function() return has_newer and restart or nil end, origin_of = function(at)
			local path = disk_addresses.path_from_address(at)
			return path and o.origin_of and o.origin_of(path) or nil
		end, open_link = o.open_link, follow_link = function(from, address, say)
			if links.is_web(address) then
				if o.open_link then o.open_link(address:sub(1, 2) == "//" and "https:" .. address or address, say) end
				return
			end
			local own = links.resource_address_from_link(address)
			if own then return open_at(own, own:match("([^/]*)$") or own, nil, function(_, trouble) if trouble ~= "" then say(trouble) end end) end
			local here = disk_addresses.path_from_address(from)
			local path = here and links.path(here, address)
			if not path then return say("Can't open link: " .. address) end
			if not o.kind(path) then return say("“" .. name_of(path) .. "” doesn't exist.") end
			open_at(disk_addresses.entry_address_from_path(reach, path), name_of(path), nil, function(_, trouble) if trouble ~= "" then say(trouble) end end)
		end, download_from = pasted.download, stop_copying = function(own)
			local is_any = deletes ~= nil and deletes.stop(own)
			return pasted.stop_copying(own) or is_any
		end, delete = function(things, own)
			local items = {} --: is(items, List(deleting.Item))
			for _, one in ipairs(things) do
				local path = disk_addresses.path_from_address(one.address)
				if path then items[#items + 1] = { path = path, entity_tag = thing.find_entity_tag(one), through = one.address == own.resource.address and own.through or nil } end
				local remote, around = o.remote, thing.split_entry_address(one.address)
				local there, address = remote and remote.shown(one.address), remote and around and remote.address_of(around)
				local folder, key = remote and address and remote.folder(address), there and there:match("^(.*)/[^/]+$")
				if not path and there and folder and key then
					far_folders[key] = folder
					items[#items + 1] = { path = there, entity_tag = thing.find_entity_tag(one), through = nil }
				end
			end
			if deletes and #items == #things then deletes.ask(items, own) end
		end, trash = trash_place and { at = trash_place.at, title = "Trash", is_in = trash_place.is_in, holds = trash_place.holds, put_back = trash_place.put_back, empty = trash_place.empty } or nil, clock = o.clock, format_property = o.written, share = share and function(path, own)
			local why = share(path, bound)
			if why then own.show_message(why) end
		end or nil, create_window_control_rows = create_rows_of_window, settings_subjects_of_windows = o.settings_subjects_of_windows, on_tab_settings_changed = function() for _, rows_of_view in pairs(window_control_rows_by_view_id) do rows_of_view.report_tab_settings_change() end end, open_with = o.open_with, switches = o.action_switches, resource_client = reach, types = o.types, viewers = o.ways, people = o.shipped.people, bindings = bound, follow = o.follow, buttons = { max_button_count = o.shipped.most_buttons, changes = o.shipped.changes, offers = o.shipped.offers, groups = o.shipped.groups }, first_slots = o.shipped.slots, layout = o.shipped.layout, appearance = o.look, open_licenses = o.licenses and function(own)
			local path = o.licenses or ""
			open_at(disk_addresses.entry_address_from_path(reach, path), name_of(path), nil, function(_, trouble) if trouble ~= "" then own.show_message(trouble) end end)
		end or nil, open_look = function(own)
			local path, why = o.settings_file()
			if not path then return own.show_message(why) end
			open_at(disk_addresses.entry_address_from_path(reach, path), name_of(path), nil, function(_, trouble) if trouble ~= "" then own.show_message(trouble) end end)
		end,
		list = function(folder_at, before, told, with_hidden) o.list(folder_at, before, told, with_hidden) end, measure = o.measure, undoable_actions = with_copies, find_thumbnail = o.smalls.find_thumbnail, refresh_thumbnails = o.smalls.refresh_thumbnails, usage = usage, slots = by_use, windows = windows, person_of = o.person_of or function() return o.person end, now_ms = o.now_ms, log = o.log, save = save,
		open = function(one, steps, view) open_at(one.address, one.name, nil, function(new, trouble)
			if new and steps then new.hand(steps) end
			local front = all[#all]
			if trouble ~= "" and front then front.show_message(trouble) end
		end, nil, nil, nil, nil, nil, view and { view = view } or nil) end, views_of = function(one, hear)
			--: is(one, Thing); is(hear, Function({ List(String), String, Map(String, way.Default) }, {}))
			local at, now = o.target_of(o.shelf.real_at(one.address)), program
			find_thing(at, one.name, function(found, why)
				if not found or not now or is_ending then return hear({}, why, {}) end
				local is_heard = false
				-- With what its window was closed with, as that is what it opens with.
				thing_windows.open(expected_content_size_json_codec, file_byte_range_codec, now, found, done_in.before(key_of(disk_addresses, at)), function(_, trouble) if not is_heard then hear({}, trouble, {}) end end, nil, nil, nil, nil, { views = function(ids, defaults)
					is_heard = true
					hear(ids, "", defaults)
				end })
			end)
		end, find_default_view_setting = function(id)
			local one = o.settings.now().default_view[id]
			if not one then return nil end
			return { value = one.value, set = function(value)
				local now = o.settings.now().default_view[id]
				if now then o.settings.change({ now.create_change(value) }) end
			end }
		end, compare = function(a, b, by)
			-- The older one is the base.
			local first, second = a.value.changed_at_unix_seconds, b.value.changed_at_unix_seconds
			if type(first) == "number" and type(second) == "number" and first > second then a, b = b, a end
			for _, one in ipairs(all) do if one.against == a.address and key_of(disk_addresses, one.resource.address) == key_of(disk_addresses, b.address) or one.against == b.address and key_of(disk_addresses, one.resource.address) == key_of(disk_addresses, a.address) then
				one.bring_to_front()
				return one.go_to()
			end end
			open_at(b.address, b.name, object({ against = object({ at = a.address, name = a.name }) }), function(new, trouble)
				if trouble ~= "" and by then by.show_message(trouble) end
				if new and by then put_next_to(by, new) end
			end, nil, nil, true)
		end, reopen_closed = reopen_last, history = o.history, open_history = o.history and function(words)
			local history = o.history
			-- A window of the list whose filter has these words, as a person would type them there.
			if history then open_at(history.at, history.title, object({ view = object({ filter = object({ text = words }) }) }), function(_, trouble) if trouble ~= "" then o.log(trouble) end end) end
		end or nil, open_again = function(one, by, steps, view)
			open_at(one.address, one.name, nil, function(new, trouble)
				if new and steps then new.hand(steps) end
				if trouble ~= "" and by then by.show_message(trouble) end
				if new and by and (new.folder() or by.resource.address == new.resource.address) then put_next_to(by, new) end
			end, nil, nil, true, nil, nil, view and { view = view } or nil)
		end, open_as = function(one, as, by)
			local count = opened_count
			open_at(one.address, one.name, nil, function(new, trouble)
				local front = all[#all]
				if trouble ~= "" and front then front.show_message(trouble) end
				if new and by and opened_count > count then put_next_to(by, new) end
			end, as)
		end, open_command_palette = find, switch = switch, go_to_symbol = go_to_symbol, revisit_text = require("pdog.text_navigation").revisit, go_to_location = go_to_location,
		place_actions = function(from)
			local remote, out = o.remote, {} --: is(out, List(thing_windows.PlaceAction))
			for i, one in ipairs(remote and remote.actions(from.resource.address, from.resource.name, from.folder() ~= nil, from.show_message) or {}) do out[i] = { id = one.id, run = one.run } end
			local searches = o.searches
			local words = searches and searches.words_at(from.resource.address)
			if searches and words and searches.has(words) then out[#out + 1] = { id = "remove_saved_search", run = function() searches.remove(words, function(change, why) from.on_action_finished(change, why) end) end } end
			local extensions = o.started_extensions
			for _, one in ipairs(extensions and extensions.extension_list_actions(from.resource.address) or {}) do
				out[#out + 1] = { id = one.id, run = one.run }
			end
			return out
		end,
		pick_folder = function(from, got) open_finder(from, "folder", "", function(at) got(at) end, nil) end,
		choose = function(from, list) open_finder(from, "all", "", function() end, list) end,
		-- The number of windows that show folders.
		folders = function()
			local out = 0
			for _, one in ipairs(all) do if one.folder() then out = out + 1 end end
			return out
		end, pending_folder_pick = nil, large_selections = many, sample = function(names, all_there, folder_at) return manys.sample(names, all_there, reach, folder_at) end, drop_actions = dropping_here, offer = function(what, verb, from_window)
			-- Archives are read-only (docs/archives.md).
			local from_archive = false
			for _, one in ipairs(what) do from_archive = from_archive or disk_addresses.inside_of(thing.strip_version(one.address)) ~= nil end
			local is_many = manys.find_large_selection(what) ~= nil
			local on_shelf, usual = nil, "" --: is(on_shelf, Optional(selections.DataSource))
			if not is_many then on_shelf, usual = o.shelf.offered(what, verb) end
			if verb == "carry" then
				local reals, can_move = {}, not from_archive --: is(reals, List(Thing)); is(can_move, Boolean)
				if on_shelf then
					can_move = false
					for i, one in ipairs(what) do
						reals[i] = o.shelf.real(one)
						can_move = can_move or disk_addresses.path_from_address(o.shelf.real_at(one.address)) ~= nil
					end
				end
				dropping_here.set_dragged_items(on_shelf and reals or what, on_shelf and usual or from_archive and "copy" or "move", can_move)
			end
			if on_shelf then return unsaved_changes_in_copies.include_unsaved_changes_in_offer(on_shelf, what, verb, from_window) end
			-- A copy in the clipboard's history that is copied or dragged from its list.
			local from_history = not is_many and o.copies.offered(what)
			if from_history then return unsaved_changes_in_copies.include_unsaved_changes_in_offer(from_history, what, verb, from_window) end
			local captured_file_contents = nil --: is(captured_file_contents, Optional(unsaved_file_contents.CapturedFileContents))
			local offered = manys.offer(what, verb, tools, from_archive, function(all)
				local with_changes, captured = unsaved_changes_in_copies.include_unsaved_changes_in_offer(handed.offer(all, verb, disk_addresses.path_from_address, o.shown, o.read_file, files_of), all, verb, from_window)
				captured_file_contents = captured
				return with_changes
			end)
			return offered, captured_file_contents
		end, find_accepted_media_type = takes, handle_drop_or_paste = function(given, folder, from, is_read, spot) take(given, folder, from, is_read, spot, nil) end, can_cut = o.shelf.can_cut, is_broken_link = function(one)
			if one.type_name ~= thing.LINK then return false end
			local at = o.shelf.real_at(one.address)
			local path, is_gone = disk_addresses.path_from_address(at), o.is_gone
			if path then return o.kind(path) == nil end
			return is_gone ~= nil and is_gone(at)
		end, empty_text_of = function(at)
			local place = o.places[at]
			return place and place.empty
		end, display_path_from_address = function(at)
			local path = disk_addresses.path_from_address(o.shelf.real_at(at))
			local remote = o.remote
			if not path then return remote and remote.shown(at) end
			return o.shown(path)
		end, says_of = function(at)
			local path, remote = disk_addresses.path_from_address(at), o.remote
			if not path then return remote and remote.says(at) end
			return o.trash.is_in_trash(path) and "In the trash" or nil
		end, file_with = function(name, content)
			local path = o.file_with(name, content)
			return path and percent.file_url_from_path(path)
		end, create_file = function(name, content, folder_at, own, said) add(name, content, folder_at, own, nil, said) end, new_item_saving = new_item_saving, save_prompt_host = prompt_host,
		create_save_prompt_view = o.create_status_line_prompt_view, continue_window_with_saved_file = continue_window_with_saved_file,
		finish_adding_saved_file = function(own, creation_change, folder_address)
			local folder_path = disk_addresses.path_from_address(folder_address)
			if folder_path then last_place = folder_path end
			local message = "Saved in " .. name_of(folder_path or "")
			if not own then return end
			if not creation_change then return own.show_message(message) end
			creation_change.offers_name = true
			own.on_action_finished(creation_change, message)
		end, on_window_focused = function(own)
			local prompt = prompt_host.find_open_text_prompt()
			if prompt and own == prompt_folder_window then prompt.hide_prompt_in_opening_view() end
			asked_now.seen(own.resource.address)
			if o.versions and not has_newer then
				o.versions.check(function()
					if has_newer then return end
					has_newer = true
					own.show_message("A new version is available.")
				end)
			end
			if is_starting or is_ending or all[#all] == own then return end
			for i, one in ipairs(all) do if one == own then
				table.remove(all, i)
				all[#all + 1] = own
				break
			end end
			save()
		end, on_workspace_restored = function(own, workspace)
			hidden_on[own.id] = workspace
			tell_hidden()
		end, save_state_immediately = function() keep(nothing) end, edited = function(own, name, how, edit, field)
			-- Only the text field of a page has no edit, and a page has another program.
			if not edit then return end
			done_in.heard(key_of(disk_addresses, own.resource.address), name, how, edit, field)
			local history = o.history
			if history then history.edited(edit, how, own.resource.address) end
		end,
		find_live_config_file = function(at)
			local path = disk_addresses.path_from_address(at)
			return path and o.applied(path) or nil
		end, texts = function(at) return done_in.texts(key_of(disk_addresses, at)) end, adopt = function(at, name, text) done_in.adopt(key_of(disk_addresses, at), name, text) end, on_window_closed = function(own, is_lost, out, is_unsaved, is_wanted)
			out = tab_groups.state(own, out)
			tab_groups.remove_tab(own)
			keep_closed(own, out, is_unsaved, is_wanted)
			-- If the connection to the compositor was lost, all windows are gone, but the user hasn't closed them.
			if is_lost and not is_ending then
				keep(nothing)
				is_ending = true
			end
			if not is_ending and not is_deleted[own.id] and not is_passing[own.id] then closed.add_closed_window({ address = kept.key(own.resource.address), name = own.resource.name, requested_viewer_id = own.requested_viewer_id, state = out }) end
			is_passing[own.id] = nil
			for i, one in ipairs(all) do if one == own then table.remove(all, i) break end end
			leaving[own.id], opening = out, opening + 1
			if not is_ending then put_away[own.id] = true end
			save()
			return not is_ending
		end, quit = quit, on_window_finished_writing = function(own)
			opening = opening - 1
			if put_away[own.id] then leaving[own.id] = nil end
			save()
			if own.id == reopening then
				reopening = nil
				show_shelf(nil)
			end
		end }

	-- Paths to open that arrive while the windows of the last run are being restored. They're opened afterwards, so that they're in front.
	local to_open, by_token = {}, nil --: is(to_open, List(String)); is(by_token, Optional(String))
	local function look_for_one() if not is_ending and not is_starting and opening == 0 and #all == 0 and #to_open == 0 and not finder and not finding then find(nil) end end
	-- What was handed over before everything was open again.
	local dropped = {} --: is(dropped, List({ given = selections.DataOffer, spot = Optional(presentations.Spot) }))
	open_new = function(at, name, said)
		local path = disk_addresses.path_from_address(at)
		if said then notice(said, nil) end
		if is_starting and path then
			to_open[#to_open + 1] = path
			return
		end
		open_at(at, name, nil, function(own, cannot) if not own and cannot ~= "" then notice(cannot, nil) end end)
	end
	-- What was asked for to be written into (docs/asking.md), until its window is there.
	local typed_at = {} --: is(typed_at, Set(String))
	local function open_asked()
		--: returns()
		local paths, token = to_open, by_token
		to_open, by_token = {}, nil
		for i, path in ipairs(paths) do
			open_at(disk_addresses.entry_address_from_path(reach, path), name_of(path), nil, function(own, trouble)
				local types = typed_at[path]
				typed_at[path] = nil
				if own and types then own.begin_typing() end
				if own and o.kind(path) ~= "dir" then own.hand(places.named(path)) end
				if own then
					-- A token can only be used once.
					if token and i == #paths then
						o.windows:set_activation_token(token)
						own.bring_to_front()
					end
					return
				end
				local front = all[#all]
				if front then front.show_message(trouble) end
				look_for_one()
			end)
		end
	end
	open_for_ask = function(path, token, types)
		by_token = token or by_token
		to_open[#to_open + 1] = path
		if types then typed_at[path] = true end
		if not is_starting then open_asked() end
	end
	local function introduce_copies()
		local text, front = introduction, all[#all]
		-- The search window has said it itself.
		if not text or is_ending then return end
		if opening > 0 or finder then return o.wake(introduce_copies, o.now_ms() + PATIENCE_MS) end
		if front then
			-- It covers what is behind it, so it goes with the first key or click.
			local stop = front.say_until(text)
			o.windows:run_at_next_use(function() stop() end)
		else notice(text, o.copies.show) end
		introduced()
	end
	-- A window of the last run, as a tab of the window that has the others of its window, if that is there by now.
	local function open_kept(state, at, name, as, done)
		--: is(state, Json); is(at, String); is(name, String); is(as, Optional(String)); is(done, Function({ Optional(Own) }, {}))
		--: returns()
		tab_groups.restoring(state, function(into)
			open_at(at, name, state, function(own)
				tab_groups.finish_tab_restoration(state, own, into ~= nil)
				done(own)
			end, as, nil, nil, into)
		end)
	end
	return { start = function()
		-- Without a session that could be read, it isn't known what Undo can still bring back.
		if saved ~= nil then
			local unreferenced_paths = o.drafts_set_aside.list_unreferenced_files(json.serialize_surrogateescape(saved))
			for _, path in ipairs(unreferenced_paths) do o.drafts_set_aside.delete_file_set_aside(path) end
			if #unreferenced_paths > 0 then gone(unreferenced_paths) end
		end
		for i, one in ipairs(left) do waiting[i] = one end
		introduction = not knows_copies and o.copies.introduction(bindings.find_command_key_label(bound, "clipboard_history")) or nil
		-- The last used window is opened last, so that it's in front again. Slow ones, such as remote files, don't delay the others.
		local function go_on(i)
			--: is(i, Number)
			--: returns()
			local one, is_on = left[i], false
			-- What isn't open yet stays in `waiting`, and so for the next start.
			if is_ending then return end
			if not one then
				is_starting = false
				is_started = true
				follow_key(nil)
				follow_drops()
				if shows_shelf then show_shelf(shelf_token) end
				open_asked()
				for _, each in ipairs(dropped) do take(each.given, nil, nil, nil, each.spot) end
				look_for_one()
				tell_hidden()
				introduce_copies()
				return
			end
			local function next_one()
				if is_on then return end
				is_on = true
				go_on(i + 1)
			end
			local at, name, as = nil, "", nil --: is(at, Optional(String)); is(as, Optional(String))
			pcall(function()
				local fields = values.expect_fields(one)
				at = at_now(values.expect_text(fields.at))
				as = type(fields.as) == "string" and fields.as or nil
			end)
			local there = at
			if there then
				local place = o.places[there]
				local remote = o.remote
				name = place and place.name or remote and remote.name(there) or name_of(disk_addresses.path_from_address(there) or there)
				open_kept(with_at(one, function() return there end), there, name, as, function(own)
					waiting[i] = nil
					if not own then not_shown[#not_shown + 1] = one end
					look_for_one()
					next_one()
				end)
				if not is_on then o.wake(next_one, o.now_ms() + PATIENCE_MS) end
			else
				waiting[i] = nil
				next_one()
			end
		end
		is_starting = true
		go_on(1)
		if is_ending then return end
		local words = finding
		finding = nil
		if words then open_finder(nil, "all", words, function() end, nil) else look_for_one() end
	end, act = function(id, args, token, asker, done) act(id, args, token, asker, done) end, capture_screen = function() capture_screen(nothing, nil) end, show_waiting = function() show_waiting() end, follow_keys = function() if is_started then follow_key(nil) end end, offered_without_window = function(ids)
		local there, out = {}, {} --: is(there, Map(String, String)); is(out, List(OfferedAction))
		local find_label = o.shipped.people.find
		if find_label then there.find = find_label.label end
		for _, one in ipairs(general_actions()) do
			local person = o.shipped.people[one.id]
			local label = one.label or person and person.label
			-- Without a window there is nothing to hide.
			if label and (one.id ~= "hide_all_windows" or is_hidden or #all > 0) then there[one.id] = label end
		end
		for _, id in ipairs(ids) do
			local label = there[id]
			if label then out[#out + 1] = { offered_id = id, offered_label = label } end
		end
		return out
	end, quit = quit, is_ending = function() return is_ending end, say = function(text)
		local own = all[#all]
		if own then own.show_message(text) else notice(text, nil) end
	end, show_changed_layer = function(layer_description)
		local own = all[#all]
		if own then own.show_changed_layer(layer_description) else notice(thing_windows.create_changed_layer_message(layer_description), function() end) end
	end, asked = function(paths, token)
		if #paths == 0 then
			if find_anywhere then find_anywhere() end
			return
		end
		by_token = token or by_token
		for _, path in ipairs(paths) do to_open[#to_open + 1] = path end
		if not is_starting then open_asked() end
	end, remote_changed = function() for _, own in ipairs(all) do own.placing() end end,
		-- A server is asked again: the previews that failed while it was away are made, and its windows look.
		look_again = function(server)
			local remote = o.remote
			if not remote then return end
			o.smalls.again_where(function(at) return remote.server_of(at) == server end)
			for _, own in ipairs(all) do if remote.server_of(own.resource.address) == server then own.check_for_changes() end end
		end,
		toggle_windows = toggle_windows, show_shelf = function(token)
		if is_starting then shows_shelf, shelf_token = true, token else show_shelf(token) end
	end, dropped = function(given, spot)
		if is_starting then dropped[#dropped + 1] = { given = given, spot = spot } else take(given, nil, nil, nil, spot) end
	end, is_opening = function() return opening > 0 or acting > 0 end, open_list = function(list) return open_finder(nil, "all", "", function() end, list) end, open = function(at, name)
		local function say(text)
			--: is(text, String)
			--: returns()
			local own = all[#all]
			if own then own.show_message(text) else notice(text, function() end) end
		end
		local function open(to, called)
			--: is(to, String); is(called, String)
			--: returns()
			open_at(to, called, nil, function(_, trouble) if trouble ~= "" then say(trouble) end end)
		end
		-- A web address has no window here: it opens where links do. This is the one way to open what is at an address, so whoever is given one needs no way of its own.
		if links.is_web(at) then
			local open_link = o.open_link
			if not open_link then return say("Can't open “" .. name .. "”: web addresses can't be opened here.") end
			-- The reason is a whole sentence ("Can't open the link: …"), as where a link in a document is pressed.
			return open_link(at, say)
		end
		-- What is on a disk is itself. Anything else can stand for a place, such as a drive, and is opened as that place.
		if disk_addresses.path_from_address(at) then return open(at, name) end
		find_thing(at, name, function(one) if not one or not lead(one, nil, say, function(place) open(place.address, place.name) end) then open(at, name) end end)
	end, key_binding_index = bound, external_question_source = external_question_source, notify = function(text, clicked) notice(text, clicked) end, front = function()
		local own = all[#all]
		return own and disk_addresses.path_from_address(own.resource.address) or nil
	end, stays = function() return stays end, small = small_in_finder, search = look, searched_folders = function()
		local out = {} --: is(out, List(String))
		for i, root in ipairs(roots()) do out[i] = root.path end
		return out
	end, confirm = confirm, rewrite_all_typed_texts = done_in.rewrite_texts_typed_since_start, finish = function()
		-- Whoever asked hears that nobody answers any more, so nothing waits for the person.
		done_in.settle()
		keep(nothing)
	end }
end

M.Notebooks, M.Anywhere = Notebooks, Anywhere
return M
