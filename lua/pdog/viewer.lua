-- A Way shows one kind of thing, such as text or pictures. It doesn't know the layout around it, or the shortcuts and gestures that run actions.
--
--   Way:
--     id
--     shows: the type it supports (web.type_descriptions). For a file in a folder, the type of the file itself
--     open(around, told): told(view), or told(nil) if it can't show this thing, such as a file that isn't a picture. Then the next Way is tried
--     small(begins, read, side, told, of): a preview for lists, at most `side` device pixels large. told(small), or told(nil). After told(small) it may tell a better one of the same thing, any number of times, which then takes its place. begins: the first BEGINS bytes. of: the file, for Ways that read it in another way. nil: there are no previews
--     get_thumbnail_source_key(thing): for things that aren't files: the preview is made again when this is another text than before. nil: it never changes
--     keeps_small(begins, name): whether the pictures of its previews are kept on the disk, in the app's own cache folder (docs/questions.md, "Thumbnails on the disk"). Only for ones that show the content alone, whatever the settings are. nil: never
--     asked: for a Way that shows something about a thing instead of the thing itself, such as its metadata. It only opens when the user asks for it, with the action that has its id, in a separate window
--       fits(name, shown_by, at): whether this is offered for a thing with this name and address that the Way `shown_by` shows, or nil. title(name): the window's title
--   View:
--     page(): the content
--     find_in_files(text): only of a folder: starts to search in its files, for this if it isn't nil
--     size(w, h): the preferred size in logical pixels. w, h: the available space, nil if unknown
--     shape(): the aspect ratio (width / height) at any size; nil: any
--     out(): the state to restore after a restart, passed as around.saved
--     is_shared: other windows of the thing have the same changes, as they show the same (pdog.open_text). Otherwise each window has its own
--     unsaved(): whether there are changes that aren't in the thing yet. Only actions write them, usually `save`. Until then they're kept, even if the window is closed
--     closing(): called before the window closes, to finish writes that don't need to be requested
--     close(told): the view is no longer shown. told() is called when it has finished writing
--     actions(): the actions that are specific to this kind of thing and available now
--     ask: provides a parameter of an action directly on the thing, such as an area of a picture
--     again(data): restores a change from Change.kept, after a restart
--     tools: editing tools, the first one is the default; nil: it's read-only, or always editable, like a text
--     things: only for views that contain other things. at(paths): the one there. chosen(), choose(thing): the selection. came(names, told): the user has just added these, so they get selected once they exist; told() then, unless the user has selected something else since. over(paths or nil): something is dragged over it. held(held or nil): what is dragged over it, shown where it would be; its name can be another one than it gets. renamed(from, to). hover(paths): what is shown beside the pointer while it rests there; nil: nothing. steps(): the pdog.neighbor_navigation through them as they are shown now, which goes along with what is opened from there; nil: none
--     is_place: it shows what is in the thing as a folder is shown, so the thing is gone through like one: what is opened from it goes on in the same window (pdog.navigation)
--     history: only for views with their own undo, such as texts. can(is_forth), step(is_forth) -> whether it was done, text: what the next step back is called
--       steps() -> all its steps that are done, the oldest first, and all that are undone, the one that Redo does next last. nil: it can't list them
--     behind(): the background for transparent parts, as in pdog.appearance; nil: the thing isn't transparent
--     mode(): how it fills its window (ui.object_fit), if that can be changed now; nil: it can't
--     is_shaped(): it currently has its own shape, so its window has no rounded corners
--     takes(w, h): the area that reacts to the pointer, in a space of w by h logical pixels. The rest is passed to whatever is behind the window. nil: everywhere. {}: where something is drawn
--       Only for views that know better, or cheaper, than way.taken
--     documents(name): the content of a `document` element of the page (ui.window_renderer)
--     point(box_of, x, y): a menu is about to open at this position in the window, so actions should apply to what is there. box_of(is_it): the box of the element with a matching path
--     label(id): a more specific label for one of its actions than the usual one, or nil
--     zoom(by): multiplies the scale; nil: resets it. No zoom: the size is fixed
--     is_paper: it has a plain background, so it needs an outline to stand out from what is behind it. Pictures don't. Such a view also shows text that has to stay readable over other
--       windows, unless the settings say otherwise (`stacking.needs_readable_background`)
--     readable(w, h): where in a window of that size, in logical pixels, it shows what has to stay readable; nil: everywhere. No view says it yet
--     toolbars(): controls for what goes on in it, such as playing (ui.toolbar). Their buttons run its actions
--     choosers(): settings that have a control of their own beside it, such as how it's sorted (ui.chooser). Each is an action, too, with its id
--     places(): the places inside it that the command palette can jump to
--     looked(): the thing may have been changed by others, so check again
--     shows_as(): of a view with other views (the actions with the slot group "view" in pdog.default_configuration): the id of the one that leads to what is shown now, which isn't offered meanwhile; nil: none does
--     default_of(id): of such an action, also the one that shows_as gives: the Default of its view; nil: no setting says whether files of this kind open so
--       Default: label: the kind of file, as in "Always open JSON files as…". is_now: by the settings, files of this kind open in this view. set(): they do from now on
--     hold(id, is_down, input) -> whether it has a use for it: the key of a held binding (ui.input_bindings) went down or came up, such as one that moves while it's held. Each that it took comes up again
--       input: the key is held for this pointer input, such as "content:space+drag", which the binding with this id has: while it's down, the view asks drag_of for that name instead of the one
--       without the key. When it comes up: whether a drag used it, as what the key does otherwise is only left out then
--     key_moved(kernel_number, is_down): a key went down or came up while the window has the keyboard and nothing over the view does, such as a menu, by the kernel_number of window.window's events. It does the
--       same as without this, unless uses_key says otherwise. kernel_number nil: all came up without the view being told, as the window lost the keyboard
--     uses_key(key, tells_moved) -> whether it uses this key, before it's asked what is bound to it. tells_moved: key_moved is told of keys here; false: the system can't
--     keep_still(is_still): a pointer button is down in it or a menu about it is open (true), or neither any more (false): what moves by itself, such as the rows of a list that
--       sorts itself again, stays where it is meanwhile. Whoever shows the view calls it, and only when the value is another one. It can be closed while it's true
--     add_folder_dragged_out_of_path(given): adds a link to a folder that was dragged out of the path at a window's name and dropped on this; given.finish_reading() is its to call. Only called while the view is being edited. nil: it takes none
--     closing_would_stop_playback_or_program(): whether closing it now would stop something that goes on, such as a video that plays or a program that runs. nil: never
--     says(): a message about how the view differs from the thing, such as that the file no longer exists, or nil
--     notes(): a line shown beside the name like says(), but which alone keeps it visible only if the second result is true
--     reload(told): reads everything again and keeps unsaved changes. told(nil) when done, or told(why). nil: there is nothing to read
--     text(): the field with its text, if it's shown as one now, for changes in several texts at once; nil: it isn't
--     go_to_text(): for a view that isn't showing its text now, but could: does so and gives the field, as from text(). nil: it can't, or always shows it
--     cancel() -> whether something was open in it that Escape closes, such as a search
--     given(): what is copied or dragged to other programs instead of the thing, if the view differs from it; nil: the thing
--     begins_editing: when it's opened for the first time, editing is on, with the first tool
--   Tool:
--     id: that of its action
--     says: instructions for the user
--     begin(), finish(): finish() keeps the changes
--     give_up() -> whether an operation in progress was canceled. Earlier changes are kept
--     press(key) -> whether the tool used this key (as in ui.input_bindings), before it means anything else in the window; nil: none
--     stays: undo doesn't end the tool, because each use of it is one step
--     yields_escape: Escape only ends it if nothing in the view has a use for that key, such as a search bar
local display_lists = require("draw.display_list")
local arranging = require("pdog.list_sorting")
local choosers = require("ui.chooser")
local color_choosers = require("ui.color_chooser")
local confirms = require("pdog.confirmation_dialog")
--: local places = require("actions.new_item_location")
local controls = require("ui.control")
local fields = require("ui.text_field")
local looks = require("ui.style_sheets")
local pixel_images = require("draw.pixel_image")
local texts_at = require("pdog.file_texts")
local timers = require("ui.timer")
local described = require("web.type_descriptions")
local declared = require("data.declared")
local declared_settings = require("pdog.settings_schema")
local edits = require("text.edit")
local descriptions = require("data.description")

local elements = require("ui.elements")
local invoking = require("actions.action")
local json = require("web.json")
local listed = require("pdog.folder_snapshot")
local listing = require("search.item_list")
local stepping = require("pdog.neighbor_navigation")
local keeping = require("ui.persistent_state")
local palettes = require("ui.palette")
local planes = require("ui.zoomable_plane")
local reaching = require("pdog.resource_client")
local results = require("results")
local seens = require("pdog.theme")
local selections = require("window.data_exchange")
local shown = require("ui.window_renderer")
local thing = require("pdog.resource")
local things = require("ui.page_description")
local toolbars = require("ui.toolbar")

local tables = require("tables.table")
local controls = require("ui.control")

local M = {}

M.STOPPED = "It was stopped."

--: local Json = json.Json
-- A change that was made. text: such as "rename “sea”". back, forth: undo and redo. told(nil), or told(why) if it failed.
-- stop(): ends going back or forth early, if that takes a while; told(M.STOPPED) follows, unless it was finished anyway. The next back or forth in the same direction does the rest.
-- brought(is_forth): the items that are in folders because of the change, or because it was undone.
--: Brought = { folder_at = String, name = String }
-- offers_name: it added one new item, and nobody has chosen its name yet.
local Change = {} --: is_interface(Change)
Change.offers_name = {} --: is_interface_field(Change.offers_name, Optional(Boolean))
Change.text = {} --: is_interface_field(Change.text, String)
Change.stop = {} --: is_interface_field(Change.stop, Optional(Function({}, {})))
Change.brought = {} --: is_interface_field(Change.brought, Optional(Function({ Boolean }, { List(Brought) })))
Change.kept = {} --: is_interface_field(Change.kept, Optional(Function({}, { Json })))
function Change.back(on_undone)
	--: is(on_undone, Function({ Optional(String) }, {}))
	--: returns()
end
function Change.forth(on_redone)
	--: is(on_redone, Function({ Optional(String) }, {}))
	--: returns()
end

-- is_shaped: it has transparent parts, and so its own shape. way: the Way that made it, once known.
-- table: the first rows, for ui.grid_view. drawn(options): draws it itself; text has the same without its look. size: of usual text, high: of all of it, logical pixels. seen(): how its Way looks.
--: Drawing = { person = elements.UserPreferences, size = Number, height_px = Number, get_theme = Function({}, { seens.Theme }) }
--: is_data_type(Drawing)
-- count: of a folder, how many items it has that aren't hidden.
--: Thumbnail = { count = Optional(Number), table = Optional(tables.Table), create_renderer = Optional(Function({ Drawing }, { shown.DocumentView })), picture = Optional(pixel_images.PixelImage), text = Optional(String), is_shaped = Optional(Boolean), way = Optional(String) }
--: is_data_type(Thumbnail)
--: ThumbnailRequest = { at = String, name = String, reach = reaching.ResourceClient, types = described.TypeDescriptions, viewed_part = thing.Resource }
-- What is dragged over a view, before it's there.
--: Held = { name = String, small = Thumbnail }
-- The item under the pointer, whose preview is known already and says more than the view shows of it.
--: Hovered = { key = String, small = Thumbnail }
-- One file for other programs. write tells its content, as it was when this was made if it's called at once.
-- unsaved_content_identifier: two of the same file with the same one have the same content; nil: unknown.
--: Given = { name = String, type = String, write = Function({ Function({ Optional(String) }, {}) }, {}), unsaved_content_identifier = Optional(String) }
--: is_data_type(Given)
-- What a View gets from its window:
--   frame: the window, for planes that resize it when zooming; nil: the view doesn't control the size
--   starts_still: it's shown in a part of another window, where nothing plays before the user has it play
--   goes_on: `saved` is of a view that was open until now, in a tab that moved to this window: what it was doing goes on, so a film that played plays
--   has_side_preview: a View with `side_preview` has it shown there
--   nest(thing, told) -> a Nest: opens the thing by its own Way in a part of this window (pdog.embedded_viewer), sharing what is unsaved and undone with its other windows. told(is_open, why not). nil: not possible here,
--     as in a page or in what is nested itself. Only after the view was shown
--     Nest: element(): what shows it, for the view to place; nil until it's open; whoever describes it is told when that changes. has_focus(): the focus is in it; read while something is described, that is described again
--       enter(): gives it the focus. close()
--   window_size() -> w, h: how large the window is now (logical pixels), 0 before it's open
--   make_room(w, h) -> give_back(): enlarges the window to at least this size (logical pixels), as far as the screen allows, also if the user has resized it. give_back() restores its size,
--     unless it was resized in the meantime
--   begins: the first BEGINS bytes of the file, to check whether the Way supports it. read: the whole content, read once for all Ways that are asked. read_again: the current content
--   version(): which version of the file was read or written last; nil: nobody knows. is_still(version, hear): whether the file is that one. Then it needn't be read again. knows(version): the file is this one by now, as another window of the program has read or written it
--   replace: writes new content, but only if the file still has the content that was last read or written
--   note(): saves the current out() immediately, even if the program ends right after
--   label(id), key(id): an action's label, and its shortcut as shown to the user, or nil. sign(id): the sign that it's known by (ui.icons), or nil. at(): the current address of the thing
--   is_draft: the thing has no place yet: it's kept with the program's state until somebody saves it somewhere (docs/capture.md)
--   is_derived: the content was made from the thing by a Way that passes it to this one. So it can't be edited, and the thing's address and name say nothing about it
--   format: of derived content, the id of its format (pdog.document_formats) where its name doesn't say it
--   render(names, text): of derived data, a text in it as a document: names lead to it (data.data_outline's names), text is its value. nil: it is shown as it is written
--     Rendered: content in the format with the id `format` (pdog.document_formats); summary: what stands for it while it is folded, such as "3,000 words"
--   follow(folder_at, name, hear): like pdog.folder_watcher, until the window closes
--   add(name, content, said): creates a file next to this one. content: as in pdog.undoable_actions. said: a message for the user about it, or nil. put_in_trash(content, told): as if the file had been deleted with this content; told(nil), or told(why)
--   small: a preview, nil until it's ready; whoever asks while drawing is notified. small_again: discards these previews
--   seen(id, thing): the look for the Way with this id
--   choose_among(title, items): lets the user pick one of these in a list that can be searched, whose `run` is then called; nil: not here
--   confirm(asked): asks the user before something that loses data (pdog.confirmation_dialog); nil: this can't be asked here
--   change_files: copy(thing, folder, told) and remove(path, told), as pdog.undoable_actions's: folder and path on the disk; remove moves it to the trash. nil: not possible here
--   did(change): registers a change for undo. edited(so): turns editing on or off, as if the user had done it
--   copy(offered): to the clipboard. copied(hear): the clipboard's content or nil, once the window has the keyboard focus
--   click(p): the content was clicked where nothing else takes it; runs what is bound to "content:click" or "content:double"
--   press(input) -> whether what is bound to this pointer input did something: "text:double" is a double click in a text that isn't being edited
--   refuse(why): the Way is for this kind of thing and can't show this one. Said in the window for as long as another Way shows it; then the Way tells nil
--   color_dialog: as in ui.color_chooser
--   kept_view(at) -> what the View of the thing there gave with `out` when it was last closed, or nil. keep_view(at, out): keeps that, as if such a View was closed now; nothing happens while a window shows it, or has left unsaved changes there. For a View that uses other things without opening them. nil: nothing is kept
--   tried_background(): a color that is only shown behind the transparent parts for now, instead of what the look has; nil: none
--   pick_color(got): lets the user pick a color from the screen (pdog.eyedropper). got(color): 0xAARRGGBB; not called if it's canceled; nil: not supported
--   drag_of(input): what a drag on the content is bound to: the id of the first binding for a pointer input such as "content:drag", "content:shift+drag", "content:middle+drag" or, with a key held (View.hold), "content:space+drag", or nil. The View does it. among: only these count, as each kind of thing has its own; nil: all
--   keep(): out() has changed. sized(): size() has changed
--   follow_link(address): somebody pressed a link in the thing. A web address opens in the browser, everything else is a file, seen from the thing. nil: nothing can be opened
--   view_setting(id): the entry of the setting `default_view` with this id, or nil if there is none; nil: settings can't be changed here
--   opens(press): whether this press opens the item it's on. link_to(thing): the address of a web page that shows it; nil: this isn't a web page
--   against: another file, whose text is the base that this one's is compared with for as long as the view is open. follow(told) -> stop(): told(bytes) once it's read and again when it changes; told(nil, why) if it can't be read
-- change_model(f): f(its settings for models) -> the Change of one. nil: nothing can be written here.
-- steps_in(folder_at, sort, filter): the pdog.neighbor_navigation through a folder that is shown so (pdog.folder_neighbors); nil: there is none here
-- arrange(kind, arranged): what the settings say of this list, whose kind has that id (pdog.list_types); what is nil in it stays. arrange_all(kind, what): what they say of that ("sort", "filter" or "layout") for this list holds for all lists of its kind from now on. nil: nothing can be written here. clock(): nil: nobody knows it
-- A file that the program itself uses, such as its settings. While a window shows it, the text in the window applies, even if it isn't saved yet.
--   description: the allowed content
--   problem(): why it can't be written, or nil
--   copied(from, to): the changed lines, for the clipboard, or nil if one of the texts can't be read; and the names of removed entries
--   open(shown) -> held: a change that wasn't written to the file yet, which the window takes over; nil: none
--     changed(): the text has changed. save(text, done): done(whether it was saved, why not)
--     close(is_handed): the window closes. is_handed: unsaved changes are to be written, now or later. -> whether that is taken care of
local Shown = {} --: is_interface(Shown)
function Shown.text()
	--: returns(String)
end
function Shown.set(new_text)
	--: is(new_text, String)
	--: returns()
end

local Applying = {} --: is_interface(Applying)
Applying.held = {} --: is_interface_field(Applying.held, Optional(String))
function Applying.changed()
	--: returns()
end
function Applying.save(new_text, on_saved)
	--: is(new_text, String); is(on_saved, Function({ Boolean, String }, {}))
	--: returns()
end
function Applying.close(hands_over_unsaved_changes)
	--: is(hands_over_unsaved_changes, Boolean)
	--: returns(Boolean)
end

--: Rendered = {
--:   content = String,
--:   format = String,
--:   summary = String,
--: }
local Applied = {} --: is_interface(Applied)
Applied.description = {} --: is_interface_field(Applied.description, descriptions.Description)
function Applied.problem()
	--: returns(Optional(String))
end
function Applied.copied(old_text, new_text)
	--: is(old_text, String); is(new_text, String)
	--: returns(Optional(selections.DataSource), List(String))
end
function Applied.open(shown_text)
	--: is(shown_text, Shown)
	--: returns(Applying)
end

-- measure(folder_at) -> a search.item_list Listing of what takes up the space below the folder there (disks.disk_usage's); nil, or no such function: it's measured through `list`
-- is_cut(thing): it was cut and hasn't been pasted yet. sample(names, listed, folder_at): a list that stands for many things (Many); nil: things are there anyway
--: Content = OneOf(String, Function({ String, String, Function({ Optional(String) }, {}) }, {}))
-- is_missing(thing): whether it's a link to something that isn't there; nil: that isn't known here
-- empty_text: what a folder shows when nothing is in it; nil: the usual
local ChangeFiles = {} --: is_interface(ChangeFiles)
function ChangeFiles.copy(thing_resource, target_folder_path, on_file_copied)
	--: is(thing_resource, thing.Resource); is(target_folder_path, String); is(on_file_copied, Function({ Optional(Change), String }, {}))
	--: returns()
end
function ChangeFiles.remove(file_path, on_file_removed)
	--: is(file_path, String); is(on_file_removed, Function({ Optional(Change), String }, {}))
	--: returns()
end

local Nest = {} --: is_interface(Nest)
function Nest.element()
	--: returns(Optional(elements.Element))
end
function Nest.has_focus()
	--: returns(Boolean)
end
function Nest.enter()
	--: returns()
end
function Nest.close()
	--: returns()
end

local Against = {} --: is_interface(Against)
Against.name = {} --: is_interface_field(Against.name, String)
function Against.follow(on_base_text_changed)
	--: is(on_base_text_changed, Function({ Optional(String), String }, {}))
	--: returns(Function({}, {}))
end

-- An entry of the setting `default_view`. value: what it has; nil: nothing was set. set(value): changes it; nil: takes the entry out of the settings, so that the usual view counts, also when that becomes another one
local ViewSetting = {} --: is_interface(ViewSetting)
ViewSetting.value = {} --: is_interface_field(ViewSetting.value, Optional(String))
function ViewSetting.set(view_id)
	--: is(view_id, Optional(String))
	--: returns()
end

--: Default = {
--:   label = String,
--:   is_now = Boolean,
--:   set = Function({}, {}),
--: }
--: is_data_type(Default)
-- create_new_item_content(file_name, on_created(content, why)): what is saved under that name, or nil and why.
--: NewItemContentRequest = {
--:   location_parameter = invoking.ActionParameter, action_arguments = invoking.ActionArguments, chosen_location = places.NewItemLocation,
--:   create_new_item_content = Function({ String, Function({ Optional(Content), String }, {}) }, {}),
--: }
--: is_data_type(NewItemContentRequest)
--: ViewerContext = {
--:   view_setting = Optional(Function({ String }, { Optional(ViewSetting) })),
--:   against = Optional(Against),
--:   knows = Optional(Function({ String }, {})),
--:   add_to = Optional(Function({ NewItemContentRequest, Function({}, {}) }, {})),
--:   save_as = Optional(Function({ NewItemContentRequest, Function({ Boolean }, {}), Function({}, {}) }, {})),
--:   is_draft = Boolean,
--:   is_missing = Optional(Function({ thing.Resource }, { Boolean })),
--:   empty_text = Optional(String),
--:   follow_link = Optional(Function({ String }, {})),
--:   color_dialog = Optional(color_choosers.ColorDialog), pick_color = Optional(color_choosers.ScreenColorPicker), tried_background = Function({}, { Optional(Number) }),
--:   ask_text = Optional(Function({ String, String, Optional(controls.Box), Function({ String }, {}) }, {})),
--:   kept_view = Optional(Function({ String }, { Optional(Json) })), keep_view = Optional(Function({ String, Json }, {})),
--:   confirm = Optional(Function({ confirms.Asked }, {})),
--:   choose_among = Optional(Function({ String, List(palettes.PaletteItem) }, {})),
--:   change_files = Optional(ChangeFiles),
--:   version = Optional(Function({}, { Optional(String) })),
--:   is_still = Optional(Function({ String, Function({ Boolean }, {}) }, {})),
--:   begin_edit = Optional(Function({}, {})),
--:   press = Optional(Function({ String }, { Boolean })),
--:   click = Function({ controls.PressEvent }, {}),
--:   drag_of = Function({ String, Optional(List(String)) }, { Optional(String) }),
--:   refuse = Function({ String }, {}),
--:   is_derived = Optional(Boolean),
--:   format = Optional(String),
--:   render = Optional(Function({ List(String), String }, { Optional(Rendered) })),
--:   timers = timers.TimerQueue,
--:   files = Optional(Files),
--:   list = Optional(Function({ String, Optional(listed.Listed), Function({ Optional(listed.Listed), String }, {}), Optional(Boolean) }, {})),
--:   measure = Optional(Function({ String }, { Optional(listing.Listing) })),
--:   is_cut = Optional(Function({ String }, { Boolean })),
--:   sample = Optional(Function({ List(String), listed.Listed, String }, { List(thing.Resource) })),
--:   arrange = Optional(Function({ String, arranging.Arranged }, {})),
--:   steps_in = Optional(Function({ String, Map(String, String), Map(String, String) }, { stepping.Stepping })),
--:   arrange_all = Optional(Function({ String, OneOf("sort", "filter", "layout") }, {})),
--:   change_model = Optional(Function({ Function({ declared_settings.Model }, { declared.Change }) }, {})),
--:   clock = Optional(Function({}, { arranging.Clock })),
--:   written = Optional(arranging.PropertyFormatter),
--:   opens = Function({ controls.PressEvent }, { Boolean }),
--:   link_to = Optional(Function({ thing.Resource }, { String })),
--:   frame = Optional(planes.ResizableWindow),
--:   has_side_preview = Optional(Boolean),
--:   nest = Optional(Function({ thing.Resource, Function({ Boolean, String }, {}) }, { Optional(Nest) })),
--:   starts_still = Optional(Boolean),
--:   goes_on = Optional(Boolean),
--:   window_size = Optional(Function({}, { Number, Number })),
--:   make_room = Optional(Function({ Number, Number }, { Function({}, {}) })),
--:   applied = Optional(Applied),
--:   resource = thing.Resource,
--:   viewed_part = thing.Resource,
--:   saved_state = Optional(Json),
--:   resource_client = reaching.ResourceClient,
--:   types = described.TypeDescriptions,
--:   person = elements.UserPreferences,
--:   kept = keeping.UiState,
--:   now_ms = Function({}, { Number }),
--:   log = Function({ String }, {}),
--:   show_message = Function({ String }, {}),
--:   begins = Function({ results.ResultCallback(String) }, {}),
--:   read = Function({ results.ResultCallback(String) }, {}),
--:   read_again = Function({ results.ResultCallback(String) }, {}),
--:   read_parts = Optional(Function({ Boolean, Function({ String, Boolean }, { Boolean }), results.ResultCallback(Boolean) }, {})),
--:   replace = Function({ String, results.ResultCallback(Boolean) }, {}),
--:   replace_parts = Optional(Function({ Function({}, { Optional(String), Optional(String) }), results.ResultCallback(Boolean) }, {})),
--:   note = Function({}, {}),
--:   label = Function({ String }, { String }),
--:   key = Function({ String }, { Optional(String) }),
--:   sign = Function({ String }, { Optional(String) }),
--:   get_address = Function({}, { String }),
--:   follow = Function({ String, Optional(String), Function({}, {}) }, {}),
--:   add = Function({ String, Content, Optional(String) }, {}),
--:   put_in_trash = Function({ String, Function({ Optional(String) }, {}) }, {}),
--:   get_theme = Function({ String, thing.Resource }, { seens.Theme }),
--:   small = Function({ thing.Resource }, { Optional(Thumbnail) }),
--:   small_again = Function({ List(thing.Resource) }, {}),
--:   did = Function({ Change }, {}),
--:   on_state_changed = Function({}, {}),
--:   copy = Function({ selections.DataSource }, {}),
--:   copied = Function({ selections.DataOfferCallback }, {}),
--:   edited = Function({ Boolean }, {}),
--:   run = Function({ String, List(thing.Resource) }, {}),
--: }
--: is_data_type(ViewerContext)
-- texts: those of several files at once (pdog.file_texts), and path: of the thing. open(path, place, told): opens this file in its own window, and shows the place if its View has a `text`; then told(the field with it). nil: it isn't on a disk that this program can reach
-- indexing: of this folder or any other; nil: not supported here. can_add(): it isn't indexed yet, and could be. add(): asks first if somebody has to agree. searched(): files were read to search in it; indexes it if somebody has set that. info(): how far the index is, in words, or nil without one. open(): the window with all
--   recheck(done): asks for all changes that the index doesn't know yet, and then calls done()
--: IndexInfo = { said = String, is_done = Boolean }
local Indexing = {} --: is_interface(Indexing)
function Indexing.can_add()
	--: returns(Boolean)
end
function Indexing.add()
	--: returns()
end
function Indexing.searched()
	--: returns()
end
function Indexing.info()
	--: returns(Optional(IndexInfo))
end
function Indexing.open()
	--: returns()
end
function Indexing.recheck(on_index_rechecked)
	--: is(on_index_rechecked, Function({}, {}))
	--: returns()
end

--: Files = { indexing = Optional(Indexing), path = String, texts = texts_at.Texts, open = Function({ String, fields.QuotedTextRange, Optional(Function({ fields.Field }, {})) }, {}) }
--: is_data_type(Files)
-- Something that a folder's window shows in place of its items (pdog.finding_in_files). set_text(text): searches for this. ask(): it gets the keyboard. again(): the files or texts have changed
local Searching = {} --: is_interface(Searching)
function Searching.set_text(search_text)
	--: is(search_text, String)
	--: returns()
end
function Searching.page(style_sheet)
	--: is(style_sheet, looks.StyleSheet)
	--: returns(things.Page)
end
function Searching.out()
	--: returns(Json)
end
function Searching.actions()
	--: returns(List(invoking.Action))
end
function Searching.ask()
	--: returns()
end
function Searching.again()
	--: returns()
end
function Searching.close()
	--: returns()
end

local Tool = {} --: is_interface(Tool)
Tool.yields_escape = {} --: is_interface_field(Tool.yields_escape, Optional(Boolean))
Tool.press = {} --: is_interface_field(Tool.press, Optional(Function({ String }, { Boolean })))
Tool.is_active_after_undo = {} --: is_interface_field(Tool.is_active_after_undo, Optional(Boolean))
Tool.id = {} --: is_interface_field(Tool.id, String)
Tool.usage_hint = {} --: is_interface_field(Tool.usage_hint, String)
function Tool.activate()
	--: returns()
end
function Tool.finish()
	--: returns()
end
function Tool.cancel_current_operation()
	--: returns(Boolean)
end

-- A selection of very many things (pdog.large_selection): a List(Thing) with a few of them stands for it. of(list): nil: the list is all there is.
-- status(i): as in pdog.folder_snapshot, "": unknown. is_folder(i)
local Many = {} --: is_interface(Many)
Many.folder_at = {} --: is_interface_field(Many.folder_at, String)
function Many.status(item_index)
	--: is(item_index, Number)
	--: returns(String)
end
function Many.is_folder(item_index)
	--: is(item_index, Number)
	--: returns(Boolean)
end
Many.count = {} --: is_interface_field(Many.count, Number)
function Many.at(item_index)
	--: is(item_index, Number)
	--: returns(String)
end
function Many.name(item_index)
	--: is(item_index, Number)
	--: returns(String)
end
function Many.thing(item_index)
	--: is(item_index, Number)
	--: returns(Optional(thing.Resource))
end

local Manys = {} --: is_interface(Manys)
function Manys.of(selected_resources)
	--: is(selected_resources, List(thing.Resource))
	--: returns(Optional(Many))
end
function Manys.whole(selected_resources, on_all_resources_found)
	--: is(selected_resources, List(thing.Resource)); is(on_all_resources_found, Function({ List(thing.Resource) }, {}))
	--: returns(Function({}, {}))
end

-- has(thing): it's one of the chosen ones.
local Things = {} --: is_interface(Things)
Things.steps = {} --: is_interface_field(Things.steps, Optional(Function({}, { Optional(stepping.Stepping) })))
function Things.has(thing_resource)
	--: is(thing_resource, thing.Resource)
	--: returns(Boolean)
end
Things.held = {} --: is_interface_field(Things.held, Optional(Function({ Optional(Held) }, {})))
function Things.at(element_path)
	--: is(element_path, List(String))
	--: returns(Optional(thing.Resource))
end
function Things.list_selected_resources()
	--: returns(List(thing.Resource))
end
function Things.choose(thing_resource)
	--: is(thing_resource, thing.Resource)
	--: returns()
end
function Things.came(element_path, on_drag_ended)
	--: is(element_path, List(String)); is(on_drag_ended, Optional(Function({}, {})))
	--: returns()
end
function Things.renamed(old_name, new_name)
	--: is(old_name, String); is(new_name, String)
	--: returns()
end
function Things.over(element_path)
	--: is(element_path, Optional(List(String)))
	--: returns()
end
Things.hover = {} --: is_interface_field(Things.hover, Optional(Function({ List(String) }, { Optional(Hovered) })))

-- A preview beside the thing, of what is chosen in it. wide(): in logical pixels; nil: it's hidden. set_wide(wide): the user has changed it.
-- several(): what the view says of the chosen things while they're more than one; nil: nothing, or the view never does. Whoever describes something with it is told when it's different.
local SidePreview = {} --: is_interface(SidePreview)
function SidePreview.get_width_px()
	--: returns(Optional(Number))
end
function SidePreview.set_wide(side_preview_width_px)
	--: is(side_preview_width_px, Number)
	--: returns()
end
SidePreview.several = {} --: is_interface_field(SidePreview.several, Optional(Function({}, { Optional(Several) })))

-- count: how many are chosen. tiles(): a table of their previews, all of them, in the order of the view; nil: such things have no previews. look: the sheet that it's written for; pictures, documents: what its
-- names stand for, as ui.window_renderer's. summed(): what they have together (arranging.summed). read(keys): reads what is inside the things with these keys, for what that has as unread
local Several = {} --: is_interface(Several)
Several.count = {} --: is_interface_field(Several.count, Number)
Several.tiles = {} --: is_interface_field(Several.tiles, Optional(Function({}, { things.PageElement })))
Several.look = {} --: is_interface_field(Several.look, looks.StyleSheet)
function Several.pictures(picture_name)
	--: is(picture_name, String)
	--: returns(Optional(pixel_images.PixelImage))
end
function Several.documents(document_name)
	--: is(document_name, String)
	--: returns(shown.DocumentView)
end
function Several.summed()
	--: returns(arranging.Summed)
end
function Several.read(thing_keys)
	--: is(thing_keys, List(String))
	--: returns()
end

-- of: what tells the step from every other one. text: what it did, as History.text names it.
--: OwnStep = {
--:   of = edits.Edit,
--:   text = String,
--: }
local History = {} --: is_interface(History)
function History.can(is_redo)
	--: is(is_redo, Boolean)
	--: returns(Boolean)
end
function History.step(is_redo)
	--: is(is_redo, Boolean)
	--: returns(Boolean)
end
History.text = {} --: is_interface_field(History.text, String)
History.steps = {} --: is_interface_field(History.steps, Optional(Function({}, { List(OwnStep), List(OwnStep) })))

-- rects(): the area that takes the pointer, in whole logical pixels.
-- says: a key that changes whenever rects would. is_part: instead, the boxes of the elements at these paths. If all are nil, the region is computed from what the window shows.
--: Takes = { is_part = Optional(Function({ String }, { Boolean })), says = Optional(String), rects = Optional(Function({}, { Optional(List(display_lists.LogicalRect)) })) }
--: is_data_type(Takes)
-- A place inside the thing to jump to. key: stable. label: only its name. words: more search terms. note: its type, such as "Sheet"
--: Place = { key = String, label = String, words = Optional(String), note = String, go = Function({}, {}) }
--: is_data_type(Place)
-- about(): a line on what it is, such as the size of an image.
local View = {} --: is_interface(View)
View.is_shared = {} --: is_interface_field(View.is_shared, Optional(Boolean))
View.begins_editing = {} --: is_interface_field(View.begins_editing, Optional(Boolean))
View.mode = {} --: is_interface_field(View.mode, Optional(Function({}, { Optional(String) })))
View.go_to_text = {} --: is_interface_field(View.go_to_text, Optional(Function({}, { fields.Field })))
View.find_in_files = {} --: is_interface_field(View.find_in_files, Optional(Function({ Optional(String) }, {})))
View.about = {} --: is_interface_field(View.about, Optional(Function({}, { Optional(String) })))
View.toolbars = {} --: is_interface_field(View.toolbars, Optional(Function({}, { List(toolbars.Toolbar) })))
View.text = {} --: is_interface_field(View.text, Optional(Function({}, { Optional(fields.Field) })))
View.cancel = {} --: is_interface_field(View.cancel, Optional(Function({}, { Boolean })))
View.choosers = {} --: is_interface_field(View.choosers, Optional(Function({}, { List(choosers.Chooser) })))
function View.page()
	--: returns(things.Page)
end
function View.size(available_width_px, available_height_px)
	--: is(available_width_px, Optional(Number)); is(available_height_px, Optional(Number))
	--: returns(Number, Number)
end
View.shape = {} --: is_interface_field(View.shape, Optional(Function({}, { Optional(Number) })))
function View.close(on_view_closed)
	--: is(on_view_closed, Function({}, {}))
	--: returns()
end
View.closing = {} --: is_interface_field(View.closing, Optional(Function({}, {})))
View.unsaved = {} --: is_interface_field(View.unsaved, Optional(Function({}, { Boolean })))
function View.serialize_state()
	--: returns(Optional(Json))
end
View.get_status_message = {} --: is_interface_field(View.get_status_message, Optional(Function({}, { Optional(String) })))
View.add_folder_dragged_out_of_path = {} --: is_interface_field(View.add_folder_dragged_out_of_path, Optional(Function({ selections.DataOffer }, {})))
View.closing_would_stop_playback_or_program = {} --: is_interface_field(View.closing_would_stop_playback_or_program, Optional(Function({}, { Boolean })))
View.hold = {} --: is_interface_field(View.hold, Optional(Function({ String, Boolean, Optional(String) }, { Boolean })))
View.set_automatic_movement_paused = {} --: is_interface_field(View.set_automatic_movement_paused, Optional(Function({ Boolean }, {})))
View.key_moved = {} --: is_interface_field(View.key_moved, Optional(Function({ Optional(Number), Boolean }, {})))
View.uses_key = {} --: is_interface_field(View.uses_key, Optional(Function({ controls.Key, Boolean }, { Boolean })))
View.notes = {} --: is_interface_field(View.notes, Optional(Function({}, { Optional(String), Boolean })))
View.given = {} --: is_interface_field(View.given, Optional(Function({}, { Optional(Given) })))
View.find_large_image = {} --: is_interface_field(View.find_large_image, Optional(Function({ String }, { Optional(shown.LargeImage) })))
View.pictures = {} --: is_interface_field(View.pictures, Optional(Function({ String }, { Optional(pixel_images.PixelImage) })))
View.documents = {} --: is_interface_field(View.documents, Optional(Function({ String }, { shown.DocumentView })))
View.point = {} --: is_interface_field(View.point, Optional(Function({ Function({ Function({ String }, { Boolean }) }, { Optional(controls.Box) }), Number, Number }, {})))
function View.actions()
	--: returns(List(invoking.Action))
end
View.places = {} --: is_interface_field(View.places, Optional(Function({}, { List(Place) })))
View.ask = {} --: is_interface_field(View.ask, Optional(invoking.ArgumentRequestHandler))
View.tools = {} --: is_interface_field(View.tools, Optional(List(Tool)))
View.again = {} --: is_interface_field(View.again, Optional(Function({ Json }, { Optional(Change) })))
View.label = {} --: is_interface_field(View.label, Optional(Function({ String }, { Optional(String) })))
View.things = {} --: is_interface_field(View.things, Optional(Things))
View.is_place = {} --: is_interface_field(View.is_place, Optional(Boolean))
View.history = {} --: is_interface_field(View.history, Optional(History))
View.zoom = {} --: is_interface_field(View.zoom, Optional(Function({ Optional(Number) }, {})))
View.behind = {} --: is_interface_field(View.behind, Optional(Function({}, { String })))
View.is_shaped = {} --: is_interface_field(View.is_shaped, Optional(Function({}, { Boolean })))
View.takes = {} --: is_interface_field(View.takes, Optional(Function({ Number, Number }, { Optional(Takes) })))
function View.check_for_changes()
	--: returns()
end
View.shows_as = {} --: is_interface_field(View.shows_as, Optional(Function({}, { Optional(String) })))
View.default_of = {} --: is_interface_field(View.default_of, Optional(Function({ String }, { Optional(Default) })))
View.reload = {} --: is_interface_field(View.reload, Optional(Function({ Function({ Optional(String) }, {}) }, {})))
View.is_paper = {} --: is_interface_field(View.is_paper, Optional(Boolean))
View.readable = {} --: is_interface_field(View.readable, Optional(Function({ Number, Number }, { List({ x = Number, y = Number, w = Number, h = Number }) })))
View.side_preview = {} --: is_interface_field(View.side_preview, Optional(SidePreview))

-- control: the id of the control beside the window that does the same (pdog.default_configuration, `beside`); nil: none.
--: AskedFor = { control = Optional(String), action = String, fits = Function({ String, Optional(String), String }, { Boolean }), title = Function({ String }, { String }) }
--: is_data_type(AskedFor)
local Viewer = {} --: is_interface(Viewer)
Viewer.keeps_small = {} --: is_interface_field(Viewer.keeps_small, Optional(Function({ String, String }, { Boolean })))
Viewer.on_demand_options = {} --: is_interface_field(Viewer.on_demand_options, Optional(AskedFor))
Viewer.id = {} --: is_interface_field(Viewer.id, String)
Viewer.supported_type_name = {} --: is_interface_field(Viewer.supported_type_name, String)
function Viewer.open(viewer_context, on_view_opened)
	--: is(viewer_context, ViewerContext); is(on_view_opened, Function({ Optional(View) }, {}))
	--: returns()
end
Viewer.get_thumbnail_source_key = {} --: is_interface_field(Viewer.get_thumbnail_source_key, Optional(Function({ thing.Resource }, { String })))
Viewer.create_thumbnail = {} --: is_interface_field(Viewer.create_thumbnail, Optional(Function({ String, Function({ results.ResultCallback(String) }, {}), Number, Function({ Optional(Thumbnail) }, {}), ThumbnailRequest }, {})))

-- How many bytes are read to detect the type of a file.
M.BEGINS = 4096

function M.do_nothing() end

-- For `close` in views that never write anything.
function M.call_immediately(told)
	--: is(told, Function({}, {}))
	--: returns()
	told()
end

function M.no_actions()
	--: returns(List(invoking.Action))
	return {}
end

-- Where a window reacts to the pointer if clicks go through what is empty in it, for every kind of thing; as View's takes.
function M.get_input_region(view, seen, w, h)
	--: is(view, View); is(seen, seens.Theme); is(w, Number); is(h, Number)
	--: returns(Optional(Takes))
	local takes = view.takes
	if takes then return takes(w, h) end
	if view.is_paper and seen.window > 0 then return nil end
	return {}
end

return M
