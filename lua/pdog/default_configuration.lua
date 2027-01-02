-- The app's defaults, as data, and the only place that states them: the actions a person can run and their labels, their keys and pointer gestures, their slots in the marking menu, and
-- what is around a thing. A person can change all of it: their changes are stored separately and override these.
local bindings = require("ui.input_bindings")
local color_choosers = require("ui.color_chooser")
local declared = require("data.declared")
local global_keys = require("keys.global_shortcuts")
local json = require("web.json")
local list_kinds = require("pdog.list_types")
local offered = require("pdog.available_actions")
local texts = require("unicode.text_operations")
local values = require("web.json_validation")

local M = {}

-- The actions a person runs by hand, by the action's id: for a function of an interface that is its name; the others belong to the app and the Ways. An action that isn't here is only for code, and nobody sees it.
--   label: the action's label. begins_with: the field of the thing that the typed text starts as. asks: the prompt for the text to type. only_chosen: by a key it applies only to what is
--   selected in something, never to all of it. is_here: by a key or the wheel it applies to the window, whatever is selected in it. of_interface: it's a function of the interfaces, as they have it
--   slot_group: only one of those with the same word is there most of the time, such as the ways to show a thing: they take turns in one slot of the marking menu
--   is_apart: it never gets a slot in the marking menu or a button of its own, and comes after everything else in the search
--   about: what it does, for a label that doesn't tell it from another one: shown while the pointer is over its button, and beside it in the search
--   alternative_action_names: what other systems and programs call the same thing, each a whole name. The search window ranks a text that fits one as if it fitted the label. They aren't shown
--   words: more search words that find it in the search window, such as earlier labels. They aren't shown
--   shows_danger: it's drawn in the color `danger` wherever it's offered, sign and label: what a person would call deleting or losing something, whether or not it can be had back
--     ("Move to trash" as well as "Delete permanently…"). It says nothing about asking: see `question`
--   sign: one of ui.icons' that everybody knows the action by. Its button in a row of controls shows the sign alone, with the label and the key while the pointer is over it, and menus and
--     the search show the sign before the label. Only for a sign that can't be taken for anything else: an action without one is shown by its label. The setting `button_content` shows labels instead, or both
--   question: for a function of a thing: it asks before it's called (pdog.confirmation_dialog), as what it takes away can't be had back. The text before and the text after the thing's name in quotes, or how many there are.
--     An action of the app that asks does so in its own code
--     `about` is what the question says below it
--   question_counts: for such a question: a number property of the things (search.property) that tells how many more go with each. If their sum is 1, `one` comes after
--     the name, else `many`, around the sum
--: Beside = { id = String, side = String }
--: Counts = { property = String, one = String, many = List(String) }
--: Person = { alternative_action_names = Optional(List(String)), sign = Optional(String), question = Optional(List(String)), question_counts = Optional(Counts), about = Optional(String), shows_danger = Optional(Boolean), label = String, begins_with = Optional(String), asks = Optional(String), only_chosen = Optional(Boolean), is_here = Optional(Boolean), of_interface = Optional(Boolean), is_last = Optional(Boolean), is_excluded_from_quick_access = Optional(Boolean), slot_group = Optional(String), words = Optional(String) }
M.people = {
	open = { label = "Open", only_chosen = true },
	open_again = { label = "Open in new window", words = "second another same duplicate view split" },
	open_in_new_tab = { label = "Open in new tab", words = "second another same duplicate view" },
	open_as = { label = "Open as…", words = "view show way other archive folder contents text image", asks = "View", only_chosen = true },
	new_tab = { label = "New tab…", words = "open add another", is_here = true },
	next_tab = { label = "Next tab", words = "switch right", is_here = true },
	previous_tab = { label = "Previous tab", words = "switch left", is_here = true },
	go_to_tab_1 = { label = "Go to tab 1", words = "switch first", is_here = true },
	go_to_tab_2 = { label = "Go to tab 2", words = "switch second", is_here = true },
	go_to_tab_3 = { label = "Go to tab 3", words = "switch third", is_here = true },
	go_to_tab_4 = { label = "Go to tab 4", words = "switch", is_here = true },
	go_to_tab_5 = { label = "Go to tab 5", words = "switch", is_here = true },
	go_to_tab_6 = { label = "Go to tab 6", words = "switch", is_here = true },
	go_to_tab_7 = { label = "Go to tab 7", words = "switch", is_here = true },
	go_to_tab_8 = { label = "Go to tab 8", words = "switch", is_here = true },
	go_to_tab_9 = { label = "Go to tab 9", words = "switch", is_here = true },
	move_tab_to_new_window = { label = "Move tab to new window", words = "detach tear off separate split out", is_here = true },
	close_window = { label = "Close window", about = "Closes all its tabs", words = "all tabs", is_here = true },
	go_back = { label = "Back", sign = "back", words = "previous folder history go", is_here = true },
	go_forward = { label = "Forward", sign = "forward", words = "next folder history go", is_here = true },
	previous_item = { label = "Previous item", sign = "step_back", words = "step neighbor file before back", is_here = true },
	next_item = { label = "Next item", sign = "step_forward", words = "step neighbor file after forward", is_here = true },
	go_to_parent = { label = "Show in folder", sign = "up", words = "go to parent folder up out reveal open containing enclosing directory location where is this" },
	rename = { label = "Rename", begins_with = "name", asks = "New name", of_interface = true },
	move_to = { label = "Move to folder…", of_interface = true },
	add_folder = { label = "New folder", sign = "new_folder", asks = "Folder name", is_here = true, of_interface = true },
	remove = { label = "Move to trash", sign = "trash", shows_danger = true, only_chosen = true, slot_group = "trash" },
	-- Where "Move to trash" would be, for what is in the trash already.
	put_back = { label = "Put back", words = "restore undelete recover untrash original location", only_chosen = true, slot_group = "trash" },
	empty_trash = { label = "Empty trash…", words = "clear erase purge everything recycle bin", shows_danger = true, is_here = true, is_last = true },
	delete_permanently = { label = "Delete permanently…", words = "delete remove erase destroy trash", shows_danger = true, only_chosen = true, is_last = true, is_excluded_from_quick_access = true },
	copy = { label = "Copy", sign = "copy" },
	take = { label = "Cut", sign = "cut", only_chosen = true },
	put = { label = "Paste", sign = "paste", is_here = true },
	-- From the device that shows the page.
	download = { label = "Download", sign = "download", words = "save get device phone export" },
	upload = { label = "Upload files…", sign = "upload", words = "send add photos", is_here = true },
	undo = { label = "Undo", sign = "undo", is_here = true },
	redo = { label = "Redo", sign = "redo", is_here = true },
	find = { label = "Search files and actions…", sign = "search", is_here = true },
	switch_window = { label = "Switch window…", words = "open windows list tabs go to", is_here = true },
	switch_same = { label = "Switch to another window of this type…", words = "open windows list texts tabs go to", is_here = true },
	restart = { label = "Restart to update", words = "new version upgrade quit reopen", is_here = true },
	reopen_closed = { label = "Reopen closed window", about = "Repeat for more", words = "undo close recently closed restore tab back", is_here = true },
	quit = { label = "Quit", is_here = true, is_last = true },
	-- These are in the search window only, as they're about no window.
	key_anywhere = { label = "Enable global shortcut for search", words = "key from anywhere open hotkey launcher summon desktop", is_here = true },
	no_key_anywhere = { label = "Disable global shortcut for search", words = "key from anywhere stop opening hotkey launcher", is_here = true },
	shelf_key = { label = "Enable global shortcut for the shelf", words = "key from anywhere open hotkey desktop drag", is_here = true },
	capture_screen_key = { label = "Enable global shortcut for screenshots", words = "key from anywhere take hotkey print screen capture", is_here = true },
	no_capture_screen_key = { label = "Disable global shortcut for screenshots", words = "key from anywhere stop taking hotkey print screen capture", is_here = true },
	no_shelf_key = { label = "Disable global shortcut for the shelf", words = "key from anywhere stop opening hotkey", is_here = true },
	hide_all_windows = { label = "Hide all windows", about = "Repeat to show them", words = "show hide unhide toggle minimize desktop away boss", is_here = true },
	hide_all_windows_key = { label = "Enable global shortcut for hiding all windows", words = "key from anywhere hotkey show unhide toggle", is_here = true },
	no_hide_all_windows_key = { label = "Disable global shortcut for hiding all windows", words = "key from anywhere stop hotkey show unhide toggle", is_here = true },
	stay = { label = "Keep running when all windows are closed", words = "background launcher stay tray", is_here = true },
	notes_here = { label = "Search this folder as notes", words = "notebook vault obsidian markdown", is_here = true },
	no_notes_here = { label = "Stop searching this folder as notes", words = "notebook vault obsidian markdown", is_here = true },
	drops = { label = "Accept drops on the desktop", words = "drag empty space background wallpaper", is_here = true },
	no_drops = { label = "Stop accepting drops on the desktop", words = "drag empty space background wallpaper", is_here = true },
	no_stay = { label = "Quit when all windows are closed", words = "stop running background launcher stay tray", is_here = true },
	clipboard_on = { label = "Turn on clipboard history", words = "clipboard manager remember copies", is_here = true },
	clipboard_off = { label = "Turn off clipboard history", words = "clipboard manager stop disable remember copies", is_here = true },
	clear_clipboard = { label = "Clear clipboard history…", words = "clipboard manager delete remove erase all copies", shows_danger = true, is_here = true },
	clear_action_suggestion_history = { label = "Clear suggestion history…", words = "suggested actions recently used buttons learned habits delete remove erase forget privacy", shows_danger = true, is_here = true },
	maximize = { label = "Maximize or restore", words = "fullscreen full screen fill window size large", is_here = true },
	close = { label = "Close", sign = "close", is_here = true },
	copy_path = { label = "Copy path" },
	unpack = { label = "Extract here", words = "unpack unzip untar decompress archive zip tar" },
	compress = { label = "Compress…", words = "archive zip tar gzip zstd pack", asks = "Archive name" },
	open_link = { label = "Open link", words = "browser web page address url" },
	copy_link = { label = "Copy link", words = "web address url source origin where from" },
	download_link = { label = "Download linked file", words = "save fetch web address" },
	download_original = { label = "Download original", words = "save fetch web full quality source browser" },
	show_font = { label = "Show font", words = "typeface character letter glyph fallback which", is_here = true },
	sort = { label = "Sort", sign = "sort", words = "order arrange by", is_here = true },
	find_in_files = { label = "Find and replace in files…", words = "search text folder grep substitute", is_here = true },
	apply_changes = { label = "Replace matches", words = "apply", is_here = true },
	accept_ask = { label = "Accept", words = "answer send done ask return", is_here = true },
	give_up_ask = { label = "Give up", words = "answer cancel refuse decline ask", is_here = true },
	send_ask = { label = "Send", words = "answer accept done ask return", is_here = true },
	not_send_ask = { label = "Don't send", words = "answer cancel give up refuse decline ask", is_here = true },
	index_folder = { label = "Index this folder", words = "search faster find index" },
	indexed_folders = { label = "Indexed folders…", words = "search faster find index manage remove", is_here = true },
	open_match = { label = "Open match", words = "show file place go to", is_here = true },
	delete_matches = { label = "Delete matches…", words = "remove found text", is_here = true },
	close_search = { label = "Close search", is_here = true },
	save_all = { label = "Save all", words = "write unsaved files", is_here = true },
	layout = { label = "View", words = "layout tiles icons list columns details", is_here = true },
	layout_tiles = { label = "View as tiles", sign = "layout_tiles", words = "icons grid layout", is_here = true },
	layout_list = { label = "View as list", sign = "layout_list", words = "details columns table layout", is_here = true },
	layout_squares = { label = "View as squares", sign = "layout_squares", about = "Sizes are the files' own, not the space they take on the disk. A file with two names counts twice. Links aren't followed, and other file systems aren't counted.", words = "disk usage space treemap folder size layout", is_here = true },
	go_into = { label = "Go into folder", words = "squares zoom in deeper folder disk usage", is_here = true, about = "Show the folder that leads to the selected item, or to the one under the pointer" },
	go_out = { label = "Go out of folder", words = "squares zoom out up parent folder disk usage", is_here = true, about = "Show the folder that contains the one shown" },
	side_preview = { label = "Side preview", words = "show hide pane panel selected file details", is_here = true },
	layout_for_all = { label = "Use this view for all folders", words = "layout columns default", is_here = true },
	show_size = { label = "Show or hide size", words = "column file size bytes", is_here = true },
	show_date = { label = "Show or hide date modified", words = "column time changed", is_here = true },
	show_type = { label = "Show or hide type", words = "column kind", is_here = true },
	show_length = { label = "Show or hide length", words = "column duration time video audio", is_here = true },
	show_dimensions = { label = "Show or hide dimensions", words = "column width height resolution pixels image video", is_here = true },
	show_frame_rate = { label = "Show or hide frame rate", words = "column fps video", is_here = true },
	show_font_family = { label = "Show or hide font family", words = "column typeface name", is_here = true },
	show_font_style = { label = "Show or hide font style", words = "column weight bold italic", is_here = true },
	show_architecture = { label = "Show or hide architecture", words = "column weights gguf safetensors llama", is_here = true },
	show_parameters = { label = "Show or hide parameters", words = "column weights gguf safetensors count size", is_here = true },
	show_quantization = { label = "Show or hide quantization", words = "column weights gguf safetensors precision bits", is_here = true },
	show_context_length = { label = "Show or hide context length", words = "column weights gguf tokens window", is_here = true },
	show_contained = { label = "Show or hide size with contents", about = "Sizes are the files' own, not the space they take on the disk. A file with two names counts twice. Links aren't followed, and other file systems aren't counted.", words = "column folder size disk usage space", is_here = true },
	show_repository = { label = "Show or hide repository status", words = "column git version control changed new ignored conflicted modified untracked", is_here = true },
	filter = { label = "Filter", sign = "filter", words = "show only search in folder hide type", is_here = true },
	filter_rows = { label = "Filter", sign = "filter", words = "show only rows hide where", is_here = true },
	sort_by_name = { label = "Sort by name", words = "alphabetical order", is_here = true },
	sort_by_date = { label = "Sort by date modified", words = "newest oldest recent time order", is_here = true },
	sort_by_size = { label = "Sort by size", words = "largest smallest order", is_here = true },
	sort_by_type = { label = "Sort by type", words = "kind extension order", is_here = true },
	sort_by_length = { label = "Sort by length", words = "duration longest shortest order", is_here = true },
	sort_by_dimensions = { label = "Sort by dimensions", words = "resolution pixels largest smallest order", is_here = true },
	sort_by_frame_rate = { label = "Sort by frame rate", words = "fps order", is_here = true },
	sort_by_font_family = { label = "Sort by font family", words = "typeface name order", is_here = true },
	sort_by_font_style = { label = "Sort by font style", words = "weight bold italic order", is_here = true },
	sort_by_architecture = { label = "Sort by architecture", words = "weights gguf safetensors llama order", is_here = true },
	sort_by_parameters = { label = "Sort by parameters", words = "weights gguf safetensors count largest smallest order", is_here = true },
	sort_by_quantization = { label = "Sort by quantization", words = "weights gguf safetensors precision bits order", is_here = true },
	sort_by_context_length = { label = "Sort by context length", words = "weights gguf tokens window order", is_here = true },
	read_all = { label = "Read all", words = "sort length dimensions files inside whole folder", is_here = true },
	stop_reading = { label = "Stop reading", words = "sort length dimensions files cancel", is_here = true },
	sort_by_contained = { label = "Sort by size with contents", about = "Sizes are the files' own, not the space they take on the disk. A file with two names counts twice. Links aren't followed, and other file systems aren't counted.", words = "folder size disk usage space largest smallest order", is_here = true },
	sort_by_repository = { label = "Sort by repository status", words = "git version control changed new ignored conflicted modified untracked order", is_here = true },
	stop_measuring = { label = "Stop measuring", words = "disk usage space folder size cancel", is_here = true },
	sort_ascending = { label = "Ascending order", words = "sort reverse", is_here = true },
	sort_descending = { label = "Descending order", words = "sort reverse", is_here = true },
	names_natural = { label = "Sort names naturally (2, 10)", words = "sort natural numbers by value", is_here = true },
	names_plain = { label = "Sort names by character (10, 2)", words = "sort lexicographic plain ascii", is_here = true },
	folders_mixed = { label = "Folders among files", words = "sort mixed", is_here = true },
	folders_first = { label = "Folders before files", words = "sort first top", is_here = true },
	sort_for_all = { label = "Use this order for all folders", words = "sort default", is_here = true },
	filter_always = { label = "Always open this folder with this filter", words = "default remember", is_here = true },
	marking_opacity = { label = "Marking menu opacity…", words = "transparency transparent see-through context menu", asks = "Marking menu opacity (0–100%)", is_here = true },
	share = { label = "Share with a device…", words = "web browser phone link qr code network connect send devices" },
	show_path = { label = "Show path", is_here = true, asks = "Path" },
	edit = { label = "Edit", is_here = true },
	apply = { label = "Done editing", is_here = true },
	cancel = { label = "Cancel", is_here = true },
	all_actions = { label = "All actions", sign = "menu", words = "menu", is_here = true },
	hide_buttons = { label = "Hide action buttons", words = "beside window controls toolbar", is_here = true },
	show_buttons = { label = "Show action buttons", words = "beside window controls toolbar", is_here = true },
	give_up_step = { label = "Skip step", is_here = true },
	crop = { label = "Crop", sign = "crop", is_here = true },
	draw_select = { label = "Select", sign = "draw_select", words = "pointer move shape drawing", is_here = true },
	draw_erase = { label = "Eraser", sign = "draw_erase", words = "erase remove shape drawing", is_here = true },
	draw_pen = { label = "Pen", sign = "draw_pen", words = "draw line pencil freehand", is_here = true },
	draw_rectangle = { label = "Rectangle", sign = "draw_rectangle", words = "draw shape square box", is_here = true },
	draw_ellipse = { label = "Ellipse", sign = "draw_ellipse", words = "draw shape circle", is_here = true },
	draw_arrow = { label = "Arrow", sign = "draw_arrow", words = "draw shape line", is_here = true },
	draw_text = { label = "Text", sign = "draw_text", words = "draw write letters", is_here = true },
	next_tool = { label = "Next tool", words = "edit draw switch", is_here = true },
	previous_tool = { label = "Previous tool", words = "edit draw switch", is_here = true },
	thicker = { label = "Thicker lines", words = "draw size width larger stroke", is_here = true },
	thinner = { label = "Thinner lines", words = "draw size width smaller stroke", is_here = true },
	stroke_color = { label = "Color", words = "drawing stroke line", is_here = true },
	fill_color = { label = "Fill", words = "drawing background color", is_here = true },
	stroke_size = { label = "Size", sign = "stroke_size", words = "drawing width thickness line font", is_here = true },
	discard = { label = "Discard changes", shows_danger = true, is_here = true },
	save = { label = "Save", sign = "save", is_here = true },
	show_changes_since_commit = { label = "Show changes since last commit", words = "compare diff difference git version", is_here = true },
	show_changes = { label = "Show changes", words = "compare diff difference unsaved", is_here = true },
	hide_changes = { label = "Hide changes", words = "compare diff difference unsaved", is_here = true },
	copy_changes = { label = "Copy changes as JSON", is_here = true },
	save_as = { label = "Save as…", about = "New file, with the name and folder you choose. This window then shows the new file, and the original stays as it was last saved.", asks = "Save as", is_here = true },
	convert = { label = "Convert…", about = "New file in another format or size. This window keeps the original.", asks = "Format, optionally with a quality: “smaller”, “60”, “500 kB”", is_here = true },
	change_encoding = { label = "Change encoding…", words = "character set charset garbled mojibake", is_here = true },
	save_as_utf8 = { label = "Save as UTF-8", words = "convert encoding", is_here = true },
	as_text = { label = "Show as text", slot_group = "view", is_here = true },
	select_all_items = { label = "Select all", words = "everything items", is_here = true },
	duplicate_items = { label = "Duplicate", words = "copy clone items", is_here = true },
	delete_items = { label = "Delete", words = "remove erase items", is_here = true },
	copy_items = { label = "Copy items", words = "clipboard selection", is_here = true },
	cut_items = { label = "Cut items", words = "clipboard selection move", is_here = true },
	paste_items = { label = "Paste items", words = "clipboard insert image text file", is_here = true },
	open_item_link = { label = "Open link", words = "follow address web", is_here = true },
	open_item_file = { label = "Open file in new window", words = "item own separate node", is_here = true },
	as_board = { label = "Show as board", slot_group = "view", words = "canvas excalidraw tldraw drawing", is_here = true },
	board_page = { label = "Page", words = "board drawing tldraw switch", is_here = true },
	as_picture = { label = "Show as image", slot_group = "view", words = "picture drawing", is_here = true },
	as_formatted = { label = "Show formatted", slot_group = "view", is_here = true },
	web_ask_again = { label = "Stop loading images from the web", words = "permission forget block remote images pictures", is_here = true },
	as_structure = { label = "Show as tree", slot_group = "view", is_here = true },
	as_table = { label = "Show as table", slot_group = "view", is_here = true },
	as_graph = { label = "Show as graph", slot_group = "view", is_here = true },
	-- One list in a file that is seen as a tree, where Ctrl+T is for the text.
	list_as_table = { label = "Show as table", is_here = true },
	change_value = { label = "Edit value", is_here = true },
	choose_schema = { label = "Choose schema…", asks = "URL or path of the schema, or none", is_here = true },
	remove_schema = { label = "Remove chosen schema", is_here = true },
	update_schema = { label = "Update schema", is_here = true },
	more_schemas = { label = "Download related schemas…", is_here = true },
	show_unset = { label = "Show unset fields", is_here = true },
	hide_unset = { label = "Hide unset fields", is_here = true },
	change_name = { label = "Rename", is_here = true },
	add_entry = { label = "Add item", is_here = true },
	remove_entry = { label = "Delete item", is_here = true },
	entry_up = { label = "Move up", is_here = true },
	entry_down = { label = "Move down", is_here = true },
	make_text = { label = "Change to text", is_here = true },
	make_number = { label = "Change to number", is_here = true },
	copy_value = { label = "Copy value", is_here = true },
	save_without_metadata = { label = "Save a copy without metadata", is_here = true },
	show_metadata = { label = "Show metadata", sign = "info" },
	show_settings_of_item = { label = "Settings for this file or folder…" },
	compare = { label = "Compare" },
	run_script = { label = "Run…", words = "execute start script program shebang" },
	run_again = { label = "Run again", is_here = true },
	stop_program = { label = "Stop", sign = "stop", is_here = true },
	as_card = { label = "Show as card", slot_group = "view", is_here = true },
	as_chat = { label = "Show as chat", slot_group = "view", is_here = true },
	as_archive = { label = "Show as archive", slot_group = "view", is_here = true },
	as_extension = { label = "Show as extension", slot_group = "view", is_here = true },
	as_sound_pack = { label = "Show as sound pack", slot_group = "view", is_here = true },
	as_folder = { label = "Show as folder", slot_group = "view", is_here = true },
	as_spectrogram = { label = "Show as spectrogram", slot_group = "view", is_here = true },
	as_player = { label = "Show player", slot_group = "view", is_here = true },
	copy_entry_path = { label = "Copy path to item", is_here = true },
	find_entry = { label = "Find", is_here = true },
	next_mistake = { label = "Next error", is_here = true },
	sort_up = { label = "Sort ascending", is_here = true },
	sort_down = { label = "Sort descending", is_here = true },
	sort_none = { label = "Remove sorting", is_here = true },
	filter_same = { label = "Show only rows with this value", is_here = true },
	filter_by = { label = "Filter by this column…", asks = "Show only rows containing", is_here = true },
	filter_none = { label = "Remove filter", words = "clear filters show all", is_here = true },
	fit_width = { label = "Fit column width", is_here = true },
	first_row_names = { label = "Use first row as column names", is_here = true },
	column_number = { label = "Treat column as numbers", is_here = true },
	column_text = { label = "Treat column as text", is_here = true },
	add_row = { label = "Add row", is_here = true },
	remove_rows = { label = "Delete rows", is_here = true },
	edit_cell = { label = "Edit cell", is_here = true },
	copy_cells = { label = "Copy cells", is_here = true },
	paste_cells = { label = "Paste cells", is_here = true },
	next_table = { label = "Next table", is_here = true },
	previous_table = { label = "Previous table", is_here = true },
	show_tables = { label = "Show all tables", is_here = true },
	keep_mine = { label = "Keep my version", shows_danger = true },
	take_theirs = { label = "Load the version on disk", shows_danger = true },
	reload = { label = "Reload", sign = "reload", is_here = true },
	go_to_symbol = { label = "Go to symbol…", words = "functions classes methods headings outline table of contents definitions list", is_here = true },
	show_line_numbers = { label = "Show line numbers", is_here = true },
	hide_line_numbers = { label = "Hide line numbers", is_here = true },
	show_wrap = { label = "Wrap lines", words = "word wrap long break", is_here = true },
	hide_wrap = { label = "Don't wrap lines", words = "word wrap long break", is_here = true },
	show_changed_lines = { label = "Mark lines changed since last commit", words = "git diff difference gutter", is_here = true },
	hide_changed_lines = { label = "Don't mark lines changed since last commit", words = "git diff difference gutter", is_here = true },
	show_indent_guides = { label = "Show indentation guides", words = "lines indent", is_here = true },
	hide_indent_guides = { label = "Hide indentation guides", words = "lines indent", is_here = true },
	show_whitespace = { label = "Show spaces and tabs", words = "whitespace invisible characters", is_here = true },
	hide_whitespace = { label = "Hide spaces and tabs", words = "whitespace invisible characters", is_here = true },
	show_same_word = { label = "Highlight occurrences of the selection", words = "same word other places selected text matches", is_here = true },
	hide_same_word = { label = "Don't highlight occurrences of the selection", words = "same word other places selected text matches", is_here = true },
	show_position = { label = "Show line and column", words = "position caret cursor count selection", is_here = true },
	show_position_always = { label = "Always show line and column", words = "position caret cursor count selection status", is_here = true },
	hide_position_always = { label = "Show line and column on hover only", words = "position caret cursor count selection status", is_here = true },
	hide_position = { label = "Hide line and column", words = "position caret cursor count selection", is_here = true },
	more_clear = { label = "Make window more transparent", is_here = true },
	all_clear = { label = "Make window fully transparent", is_here = true },
	less_clear = { label = "Make window less transparent", is_here = true },
	look_dark = { label = "Use dark theme", is_here = true },
	look_light = { label = "Use light theme", is_here = true },
	pick_color = { label = "Pick a color from the screen", alternative_action_names = { "Color picker", "Eyedropper" }, words = "pipette hex rgb sample", is_here = true },
	capture_screen = { label = "Take a screenshot", words = "screen capture picture image print snip grab", is_here = true },
	clipboard_history = { label = "Clipboard history", alternative_action_names = { "Clipboard manager" }, words = "copies copied paste earlier", is_here = true },
	waiting = { label = "Waiting for you", words = "asks asked apps programs questions answer pending editor", is_here = true },
	shelf = { label = "Shelf", words = "drag drop collect gather hold temporary", is_here = true },
	trash = { label = "Trash", alternative_action_names = { "Recycle bin" }, words = "deleted removed wastebasket rubbish restore", is_here = true },
	connect_to_server = { label = "Connect to server…", about = "Opens a folder on another computer over SFTP.", words = "sftp ssh remote network folder address host mount scp", is_here = true },
	save_server = { label = "Add to saved servers", about = "The search window offers this folder by its name. No password is kept.", words = "sftp remote bookmark remember keep favorite", is_here = true },
	forget_server = { label = "Remove from saved servers", words = "sftp remote bookmark forget delete favorite", is_here = true },
	remove_saved_search = { label = "Remove saved search", words = "forget delete unsave smart folder", is_here = true },
	reconnect_server = { label = "Reconnect", words = "sftp ssh remote server connection retry again log in", is_here = true },
	disconnect_server = { label = "Disconnect from server", words = "sftp ssh remote connection close log out", is_here = true },
	running_programs = { label = "Running programs", alternative_action_names = { "Task manager", "System monitor", "Activity monitor" }, words = "processes cpu memory top", is_here = true },
	sound_connections = { label = "Sound connections", words = "audio routing patchbay pipewire mixer output input microphone speakers record plug", is_here = true },
	disconnect_audio = { label = "Disconnect", words = "audio sound unplug remove connection line", is_here = true },
	forget_audio_connection = { label = "Forget this connection", words = "audio sound remembered stop reconnecting automatic restore", is_here = true },
	disconnect_audio_from_outputs = { label = "Disconnect from outputs", words = "audio sound stop hearing speakers headphones", is_here = true },
	disconnect_audio_inputs = { label = "Disconnect inputs", words = "audio sound microphone remove", is_here = true },
	sounds = { label = "Audio apps and devices", words = "sound playing recording list microphone speakers headphones output input", is_here = true },
	history = { label = "History", words = "undo redo steps changes past earlier timeline actions done everything all", is_here = true },
	show_history = { label = "Show history", words = "undo redo steps changes past earlier versions timeline", is_here = false },
	go_to_step = { label = "Go to this step", words = "history undo redo jump back forward restore state", of_interface = true },
	undo_from_step = { label = "Undo this step and later ones", words = "history take back revert jump", of_interface = true },
	disconnect_all_audio = { label = "Disconnect from everything", words = "audio sound unplug remove connections all", of_interface = true },
	show_idle_audio = { label = "Show idle audio", words = "sound connections everything all devices apps monitors", is_here = true, slot_group = "idle_audio" },
	hide_idle_audio = { label = "Hide idle audio", words = "sound connections only active playing recording", is_here = true, slot_group = "idle_audio" },
	pause = { label = "Pause", slot_group = "pausing", words = "stop suspend freeze", of_interface = true },
	go_on = { label = "Continue", slot_group = "pausing", words = "resume unfreeze", of_interface = true },
	ask_to_end = { label = "End", shows_danger = true, words = "quit terminate close stop", of_interface = true },
	app_extensions = { label = "Extensions", words = "apps vscode visual studio code vscodium codium openvscode code-server gnome shell addons plugins vsix installed versions updates", is_here = true },
	installed_software = { label = "Installed software", alternative_action_names = { "Package manager" }, words = "packages apps programs nix flatpak apt dpkg pacman apk appimage versions", is_here = true },
	drives = { label = "Drives", words = "disks volumes usb stick sd card partitions devices storage mount eject removable", is_here = true },
	mount_drive = { label = "Mount", words = "attach connect open volume", slot_group = "mounting", of_interface = true },
	unmount_drive = { label = "Unmount", words = "detach disconnect close volume", slot_group = "mounting", of_interface = true },
	unlock_place = { label = "Unlock…", asks = "Passphrase", words = "encrypted password passphrase luks bitlocker decrypt mount", slot_group = "mounting", of_interface = true },
	eject_drive = { label = "Eject", words = "safely remove unplug take out power off detach", of_interface = true },
	mount_disk_image = { label = "Mount", words = "disk image iso img attach open loop" },
	services = { label = "Services", words = "systemd runit units daemons background init system manager", is_here = true },
	start_service = { label = "Start service", words = "run launch", of_interface = true },
	stop_service = { label = "Stop service…", question = { "Stop ", "?" }, about = "It ends now, and what uses it stops working until it's started again.", words = "end quit", shows_danger = true, of_interface = true },
	restart_service = { label = "Restart service…", question = { "Restart ", "?" }, about = "It ends now and starts again. What uses it is interrupted.", words = "stop start again reload", shows_danger = true, of_interface = true },
	enable_service = { label = "Enable service", words = "autostart startup boot login start with computer", of_interface = true },
	disable_service = { label = "Disable service…", question = { "Disable ", "?" }, about = "It no longer starts with the computer or the login. It keeps running now.", words = "autostart startup boot login start with computer", shows_danger = true, of_interface = true },
	end_now = { label = "End now…", question = { "End ", " now?" }, question_counts = { property = "started_count", one = " and the program it started", many = { " and the ", " programs it started" } }, about = "Unsaved work there is lost.", words = "kill force quit terminate stop", shows_danger = true, is_last = true, of_interface = true },
	-- Worded by the Way that has it (pdog.viewers.list_row).
	open_parent = { label = "Open the row above it", is_here = true },
	put_on_shelf = { label = "Put on shelf", words = "drag collect gather hold keep pin" },
	set_property = { label = "Set property…", words = "tag label mark flag star favorite bookmark comment note metadata attribute add" },
	set_property_kind = { label = "Set property type…", words = "kind declare number date list choice metadata attribute tag" },
	remove_property = { label = "Remove property…", words = "tag label mark flag star favorite bookmark comment note metadata attribute untag delete" },
	import_bookmarks_firefox = { label = "Import bookmarks from Firefox…", words = "browser favorites places mozilla read" },
	import_bookmarks_chromium = { label = "Import bookmarks from Chromium…", words = "browser favorites read" },
	import_bookmarks_chrome = { label = "Import bookmarks from Google Chrome…", words = "browser favorites read" },
	import_bookmarks_brave = { label = "Import bookmarks from Brave…", words = "browser favorites read" },
	import_bookmarks_vivaldi = { label = "Import bookmarks from Vivaldi…", words = "browser favorites read" },
	import_bookmarks_edge = { label = "Import bookmarks from Microsoft Edge…", words = "browser favorites read" },
	import_bookmarks_file = { label = "Import bookmarks from this file", words = "browser favorites exported html netscape read" },
	remove_from_shelf = { label = "Remove from shelf", words = "delete unpin", only_chosen = true },
	clear_shelf = { label = "Clear shelf", words = "remove empty all" },
	paste_as = { label = "Paste as…", words = "plain text without formatting special", is_here = true },
	delete_copy = { label = "Delete item", shows_danger = true, words = "remove clipboard copy", only_chosen = true },
	erase_copy = { label = "Delete item permanently…", words = "erase remove clipboard history copy", shows_danger = true, only_chosen = true },
	leave_out_program = { label = "Don't remember clipboard items from this app…", words = "exclude ignore block application program clipboard history copies copy", only_chosen = true },
	look_desktop = { label = "Use system theme", is_here = true },
	background_color = { label = "Background color…", words = "behind transparent transparency solid fill picture image", is_here = true },
	behind_nothing = { label = "Show image without background", is_here = true },
	behind_color = { label = "Show image on solid color", is_here = true },
	behind_checkerboard = { label = "Show image on checkerboard", is_here = true },
	click_through = { label = "Click through empty areas", words = "transparent clickthrough pass mouse pointer behind", is_here = true },
	not_click_through = { label = "Don't click through empty areas", words = "transparent clickthrough pass mouse pointer behind solid", is_here = true },
	behind_picture = { label = "Show image on another image…", words = "background wallpaper image picture", asks = "Path of the background image", is_here = true },
	mode_fit = { label = "Fit image to window", words = "contain whole scale picture", is_here = true },
	mode_cover = { label = "Fill window with image", words = "cover crop zoom scale picture", is_here = true },
	mode_stretch = { label = "Stretch image to window", words = "fill distort scale picture", is_here = true },
	mode_center = { label = "Center image at original size", words = "actual 100% scale picture", is_here = true },
	mode_tile = { label = "Tile image", words = "repeat pattern wallpaper background picture", is_here = true },
	mode_mirrored_tile = { label = "Tile image mirrored", words = "repeat pattern reflect flip wallpaper background picture", is_here = true },
	mode_nine_patch = { label = "Scale image as nine-patch", words = "9-patch 9 slice border edges corners stretch picture", is_here = true },
	mode_tiled_nine_patch = { label = "Scale image as nine-patch with tiled edges", words = "9-patch 9 slice border repeat corners picture", is_here = true },
	next_mode = { label = "Next image mode", words = "fit fill cover stretch center tile scale nine-patch picture", is_here = true },
	nine_patch_edges = { label = "Nine-patch edges…", words = "9-patch 9 slice insets border", asks = "Edges in pixels: top, right, bottom, left", is_here = true },
	look_for_type = { label = "Apply this appearance to all windows of this type", is_here = true },
	look_for_all = { label = "Apply this appearance to all windows", is_here = true },
	look_usual = { label = "Reset appearance of this window", is_here = true },
	edit_look = { label = "Settings…", is_here = true },
	licenses = { label = "Licenses" },
	open_with = { label = "Add Pandora's Glass to “Open with” menus", is_here = true },
	not_open_with = { label = "Remove Pandora's Glass from “Open with” menus", is_here = true },
	add_to_applications = { label = "Add Pandora's Glass to the applications menu", words = "desktop entry launcher install register shortcut start icon", is_here = true },
	remove_from_applications = { label = "Remove Pandora's Glass from the applications menu", words = "desktop entry launcher uninstall unregister icon", is_here = true },
	show_tray_icon = { label = "Show tray icon", words = "notification area status bar panel indicator", is_here = true },
	hide_tray_icon = { label = "Hide tray icon", words = "notification area status bar panel indicator remove", is_here = true },
	play_pause = { label = "Play", words = "pause stop resume continue", is_here = true },
	back = { label = "Skip back 5 seconds", words = "rewind seek", is_here = true },
	forward = { label = "Skip forward 5 seconds", words = "seek", is_here = true },
	back_short = { label = "Skip back 1 second", words = "rewind seek", is_here = true },
	forward_short = { label = "Skip forward 1 second", words = "seek", is_here = true },
	back_long = { label = "Skip back 10 seconds", words = "rewind seek", is_here = true },
	forward_long = { label = "Skip forward 10 seconds", words = "seek", is_here = true },
	to_start = { label = "Go to start", words = "beginning restart rewind", is_here = true },
	previous_picture = { label = "Previous frame", words = "step picture back", is_here = true },
	next_picture = { label = "Next frame", words = "step picture forward", is_here = true },
	mute = { label = "Mute", words = "sound volume silent unmute", is_here = true },
	previous_audio = { label = "Previous audio file", sign = "step_back", words = "sound song track back", is_here = true },
	next_audio = { label = "Next audio file", sign = "step_forward", words = "sound song track skip", is_here = true },
	close_player = { label = "Close player", words = "stop audio sound", is_here = true },
	next_visualization = { label = "Next visualization", words = "spectrum oscilloscope waveform analyzer bars smooth none", is_here = true },
	louder = { label = "Increase volume", words = "sound louder up", is_here = true },
	quieter = { label = "Decrease volume", words = "sound quieter down", is_here = true },
	master_louder = { label = "Increase master volume", words = "sound louder everything app", is_here = true },
	master_quieter = { label = "Decrease master volume", words = "sound quieter everything app", is_here = true },
	use_as_default_volume = { label = "Use as default volume", words = "sound start new videos", is_here = true },
	speed = { label = "Speed", sign = "speed", words = "playback rate faster slower", is_here = true },
	faster = { label = "Increase speed", words = "playback rate faster", is_here = true },
	slower = { label = "Decrease speed", words = "playback rate slower slow motion", is_here = true },
	usual_speed = { label = "Normal speed", words = "playback rate reset 1", is_here = true },
	go_to_location = { label = "Go to location…", about = "The folder opens in place of this window. “Reopen closed window” brings this one back.", words = "path address folder type paste open directory", is_here = true },
	go_to_page = { label = "Go to page…", words = "pdf number jump", is_here = true },
	reset_view = { label = "Reset view", words = "model camera home frame all fit", is_here = true },
	camera = { label = "Camera", words = "model view viewpoint", is_here = true },
	model_expression = { label = "Expression", words = "model avatar vrm face morph", is_here = true },
	model_gaze = { label = "Eyes", words = "model avatar vrm look at viewer ahead gaze", is_here = true },
	font_face = { label = "Font", words = "face collection ttc", is_here = true },
	font_style = { label = "Style", words = "font weight instance variable bold", is_here = true },
	font_features = { label = "OpenType features", words = "font ligatures figures small capitals stylistic", is_here = true },
	install_font = { label = "Install…", words = "font add system", is_here = true },
	uninstall_font = { label = "Uninstall…", shows_danger = true, words = "font remove delete system", is_here = true },
	install_extension = { label = "Install…", words = "extension vsix vscode codium add addon plugin", is_here = true },
	uninstall_extension = { label = "Uninstall…", shows_danger = true, words = "extension remove delete vscode codium addon plugin" },
	update_extension = { label = "Update…", words = "extension newer version upgrade vscode codium gnome shell addon plugin" },
	check_extension_updates = { label = "Check for updates", words = "extension newer versions upgrade marketplace vscode codium gnome shell addons plugins", is_here = true },
	font_usual = { label = "Reset axes and features", words = "font default variable opentype", is_here = true },
	turn_left = { label = "Turn left", words = "model rotate orbit", is_here = true },
	model_light_stronger = { label = "Stronger directional light", words = "model brighter lighting sun", is_here = true },
	model_light_weaker = { label = "Weaker directional light", words = "model darker dimmer lighting sun", is_here = true },
	model_around_stronger = { label = "Stronger ambient light", words = "model brighter around lighting sky", is_here = true },
	model_around_weaker = { label = "Weaker ambient light", words = "model darker around lighting sky", is_here = true },
	model_light_left = { label = "Light from further left", words = "model lighting sun direction", is_here = true },
	model_light_right = { label = "Light from further right", words = "model lighting sun direction", is_here = true },
	model_light_higher = { label = "Light from higher", words = "model lighting sun direction", is_here = true },
	model_light_lower = { label = "Light from lower", words = "model lighting sun direction", is_here = true },
	model_wider = { label = "Wider field of view", words = "model camera angle fov lens perspective", is_here = true },
	model_narrower = { label = "Narrower field of view", words = "model camera angle fov lens perspective", is_here = true },
	model_smoother = { label = "More antialiasing", words = "model smoother edges jagged quality supersampling", is_here = true },
	model_load_anyway = { label = "Load anyway", words = "model too large heavy turn 3d", is_here = true },
	model_rougher = { label = "Less antialiasing", words = "model rougher edges jagged quality faster supersampling", is_here = true },
	model_file_camera = { label = "Toggle opening at the file's camera", words = "model camera start opening viewpoint", is_here = true },
	turn_right = { label = "Turn right", words = "model rotate orbit", is_here = true },
	turn_up = { label = "Turn up", words = "model rotate orbit", is_here = true },
	turn_down = { label = "Turn down", words = "model rotate orbit", is_here = true },
	sound_track = { label = "Audio track", sign = "sound_track", words = "language sound dub", is_here = true },
	next_sound_track = { label = "Next audio track", words = "language sound dub", is_here = true },
	subtitles = { label = "Subtitles", sign = "subtitles", words = "captions language text", is_here = true },
	next_subtitles = { label = "Next subtitles", words = "captions language text off", is_here = true },
	larger = { label = "Zoom in", sign = "zoom_in", is_here = true },
	smaller = { label = "Zoom out", sign = "zoom_out", is_here = true },
	reset_zoom = { label = "Reset zoom", words = "actual original normal size 100%", is_here = true },
}
--: is(M.people, Map(String, Person))
-- Sorting by a column and showing it, for the lists that aren't folders: worded from the column's label, where nothing above words it.
for _, kind in ipairs(list_kinds.all_list_types) do
	for _, part in ipairs(kind.parts) do
		local first = texts.first_code_points(part.label, 1)
		local name = part.label:find("^%u%l") and texts.lowercase_ascii(first) .. (texts.strip_prefix(part.label, first) or "") or part.label
		M.people["sort_by_" .. part.id] = M.people["sort_by_" .. part.id] or { label = "Sort by " .. name, words = "order column", is_here = true }
		M.people["show_" .. part.id] = M.people["show_" .. part.id] or { label = "Show or hide " .. name, words = "column", is_here = true }
	end
end

-- The labels of the actions that name the kind of list they are about, for the lists that aren't folders: by the id of the kind (pdog.list_types), then of the action. `people` has
-- them as they are for folders.
M.list_labels = {
	programs = { layout_for_all = "Always use this view for running programs", sort_for_all = "Always use this order for running programs", filter_always = "Always open running programs with this filter" },
	software = { layout_for_all = "Always use this view for installed software", sort_for_all = "Always use this order for installed software", filter_always = "Always open installed software with this filter" },
	services = { layout_for_all = "Always use this view for services", sort_for_all = "Always use this order for services", filter_always = "Always open services with this filter" },
	extensions = { layout_for_all = "Always use this view for extensions", sort_for_all = "Always use this order for extensions", filter_always = "Always open extensions with this filter" },
	drives = { layout_for_all = "Always use this view for drives", sort_for_all = "Always use this order for drives", filter_always = "Always open drives with this filter" },
	sounds = { layout_for_all = "Always use this view for audio apps and devices", sort_for_all = "Always use this order for audio apps and devices", filter_always = "Always open audio apps and devices with this filter" },
	trash = { layout_for_all = "Always use this view for the trash", sort_for_all = "Always use this order for the trash", filter_always = "Always open the trash with this filter" },
	saved_search = { layout_for_all = "Always use this view for saved searches", sort_for_all = "Always use this order for saved searches", filter_always = "Always open saved searches with this filter" },
	history = { layout_for_all = "Always use this view for the history", sort_for_all = "Always use this order for the history", filter_always = "Always open the history with this filter" },
}
--: is(M.list_labels, Map(String, Map(String, String)))
-- What each of those lists shows when nothing is in it, by the id of the kind, which is the list's address too. A folder says "Empty folder" (pdog.list_view).
M.list_empty = {
	programs = "No running programs",
	services = "No services",
	sounds = "No audio apps or devices",
	drives = "No drives",
	history = "History is empty",
	trash = "Trash is empty",
	software = "No installed software",
	extensions = "No extensions, or no app found that has some",
}
--: is(M.list_empty, Map(String, String))

local WORDS = {
	add_folder = "add create directory mkdir",
	remove = "delete remove",
	take = "take",
	put = "put",
	undo = "take back",
	redo = "do again",
	find = "find or do command palette",
	quit = "exit and open these windows again next time",
	copy_path = "address location",
	show_path = "where it is location",
	apply = "apply finish",
	give_up_step = "leave as it is and forget the step",
	discard = "go back to what is in the file revert",
	save_as = "save a copy to another folder place name new file duplicate export",
	convert = "save a copy as format export png jpeg jpg webp smaller picture image",
	as_formatted = "preview rendered markdown document read",
	as_structure = "structure",
	as_table = "grid rows columns",
	as_graph = "nodes links workflow comfyui",
	list_as_table = "grid rows columns records",
	change_value = "change the value",
	change_name = "change the name",
	add_entry = "new insert entry key",
	remove_entry = "remove entry key",
	entry_up = "entry up",
	entry_down = "entry down",
	make_text = "make the value a text",
	make_number = "make the value a number",
	copy_value = "copy text without quotes",
	save_without_metadata = "remove strip clean exif location camera prompt privacy",
	compare = "diff difference two files side",
	show_metadata = "exif xmp iptc properties information camera location prompt generation parameters workflow character card",
	show_settings_of_item = "appearance preferences options layers presets order device tab override where does this come from default reset",
	as_card = "character card description scenario greeting first message sillytavern tavern chub",
	as_chat = "chat log conversation messages swipes sillytavern tavern jsonl",
	as_extension = "vsix vscode addon plugin page readme",
	as_sound_pack = "mechvibes keyboard key typing sounds clicks page",
	as_folder = "contents inside files open directory",
	as_archive = "contents inside zip layers files open folder krita kra openraster ora",
	as_spectrogram = "frequency spectrum fft sonogram audio clipping cutoff lossy bitrate quality",
	as_player = "audio cover visualization back",
	copy_entry_path = "copy where the entry is key",
	choose_schema = "json schema description validate",
	show_unset = "possible optional properties defaults schema",
	hide_unset = "possible optional properties defaults schema",
	find_entry = "search in this",
	next_mistake = "mistake problem",
	keep_mine = "overwrite write mine into the file",
	take_theirs = "show what the file has",
	reload = "read again refresh",
	more_clear = "see-through opacity transparency",
	all_clear = "see-through opacity transparency",
	less_clear = "see-through opacity transparency opaque",
	look_dark = "colors mode",
	look_light = "colors mode",
	look_desktop = "dark or light as the desktop is follow colors mode",
	behind_nothing = "see what is behind transparent picture",
	behind_color = "a color behind picture",
	behind_checkerboard = "a checkerboard behind picture",
	look_for_type = "let all of this kind look like one",
	look_for_all = "let everything look like one",
	look_usual = "let look like the others",
	licenses = "about legal copyright open source third-party notices",
	edit_look = "appearance preferences options configuration colors theme opacity transparency keys shortcuts settings.toml",
	open_with = "open with register default program file types explorer",
	not_open_with = "open with unregister default program file types explorer",
}
for id, words in pairs(WORDS) do
	local person = M.people[id]
	if person then person.words = words end
end
-- A text that fits an alternative name has to match, and matching only looks at the label and `words`.
for _, person in pairs(M.people) do
	local alternative_names = person.alternative_action_names
	if alternative_names then person.words = (person.words or "") .. " " .. table.concat(alternative_names, " ") end
end

-- The endings of files that it's offered for by the system, with those of the languages.
M.supported_file_extensions = "mp4 m4v mkv webm mov avi wmv flv mpg mpeg ts mts m2ts ogv 3gp mp3 m4a m4b flac ogg oga opus wav png jpg jpeg gif webp avif bmp svg tif tiff ico heic txt log md csv tsv xlsx xlsm sqlite db json jsonl yaml yml toml ini cfg env"

-- What a drop into a folder does with these keys held, as in Windows' Explorer (pdog.drop_actions).
M.drop_action_by_modifiers = { ctrl = "copy", shift = "move", alt = "link", ["ctrl+shift"] = "link" }
--: is(M.drop_action_by_modifiers, Map(String, String))

-- The tooltip of each control beside a thing that only a window offers: what the control does.
M.control_tooltips = { carry = "Drag to copy or move the file", menu = "Click to open the menu", rename = "Click to rename", ["move window"] = "Drag to move the window", copy_path = "Click to copy the path", show_metadata = "Click to show the metadata" }
--: is(M.control_tooltips, Map(String, String))

-- scope: "thing": a window with a thing; "menu" and "palette": while that is open. pointer: "right:down": that button goes down; "handle", "name": those controls beside a thing, with ":click"
-- or ":drag"; "thing:drag": what is under the pointer is pulled away. "text:double": a double click in a text that is only read. "mouse", "pen", "touch", "reader": with that, on something in the thing, with ":click" or ":double". A Way's page and its lists have the keys of their own kind (ARIA) besides.
M.bindings = {
	{ id = "quit", scope = "thing", key_inputs = { "ctrl+q" }, applies_in_text = true },
	{ id = "quit", scope = "palette", key_inputs = { "ctrl+q" }, applies_in_text = true },
	{ id = "reopen_closed", scope = "thing", key_inputs = { "ctrl+shift+t" }, applies_in_text = true },
	{ id = "reopen_closed", scope = "palette", key_inputs = { "ctrl+shift+t" }, applies_in_text = true },
	{ id = "cancel", scope = "thing", key_inputs = { "escape" }, applies_in_text = true },
	{ id = "cancel", scope = "thing", key_inputs = { "escape" }, applies_in_text = true, is_fallback = true },
	-- The key that begins it is the first, as it also ends it where Enter has a use of its own.
	{ id = "apply", scope = "thing", key_inputs = { "ctrl+e" }, applies_in_text = true },
	{ id = "apply", scope = "thing", key_inputs = { "enter" } },
	{ id = "edit", scope = "thing", key_inputs = { "ctrl+e" }, pointer_inputs = { "text:double" }, applies_in_text = true },
	-- In a text that is only read, where nothing else is bound to the key.
	{ id = "say how to edit", scope = "thing", key_inputs = { "character", "backspace", "delete", "enter" }, applies_in_text = true, is_fallback = true },
	-- Whichever of the actions with the slot_group "view" comes next.
	{ id = "next view", scope = "thing", key_inputs = { "ctrl+t" }, applies_in_text = true },
	{ id = "layout_list", scope = "thing", key_inputs = { "ctrl+1" } },
	{ id = "layout_tiles", scope = "thing", key_inputs = { "ctrl+2" } },
	{ id = "layout_squares", scope = "thing", key_inputs = { "ctrl+3" } },
	-- In the squares view of a folder. The wheel goes one folder toward the target per step (pdog.treemap).
	{ id = "go_into", scope = "thing", key_inputs = { "alt+down" }, pointer_inputs = { "wheel:up" } },
	{ id = "go_out", scope = "thing", key_inputs = { "alt+up" }, pointer_inputs = { "wheel:down" } },
	{ id = "go_back", scope = "thing", key_inputs = { "alt+left" }, pointer_inputs = { "button:back" } },
	{ id = "go_forward", scope = "thing", key_inputs = { "alt+right" }, pointer_inputs = { "button:forward" } },
	-- Through the place that the thing was opened from (pdog.neighbor_navigation). Left and Right only where what is shown has no use for them, as an image has none, and never in a text, where they are the caret's once it's edited.
	{ id = "previous_item", scope = "thing", key_inputs = { "alt+page_up" }, applies_in_text = true },
	{ id = "next_item", scope = "thing", key_inputs = { "alt+page_down" }, applies_in_text = true },
	{ id = "previous item by arrow", scope = "thing", key_inputs = { "left" }, is_fallback = true },
	{ id = "next item by arrow", scope = "thing", key_inputs = { "right" }, is_fallback = true },
	-- A fallback, so that Alt+Up still moves lines in a text that is edited and works in one that is only read. Backspace in a text says how to edit.
	{ id = "go_to_parent", scope = "thing", key_inputs = { "alt+up" }, applies_in_text = true, is_fallback = true },
	{ id = "go_to_parent", scope = "thing", key_inputs = { "backspace" }, pointer_inputs = { "name:ctrl+click" } },
	{ id = "side_preview", scope = "thing", key_inputs = { "alt+p" }, applies_in_text = true },
	{ id = "filter", scope = "thing", key_inputs = { "ctrl+f" }, applies_in_text = true },
	-- In a table, Ctrl+F searches. These keys are those of Excel.
	{ id = "filter_rows", scope = "thing", key_inputs = { "ctrl+shift+l" }, applies_in_text = true },
	{ id = "find_in_files", scope = "thing", key_inputs = { "ctrl+shift+f" }, applies_in_text = true },
	{ id = "apply_changes", scope = "thing", key_inputs = { "ctrl+enter" }, applies_in_text = true },
	-- What another app asks (docs/asking.md): the key that sends in most apps. After "apply_changes", which is only there while matches are shown.
	{ id = "accept_ask", scope = "thing", key_inputs = { "ctrl+enter" }, applies_in_text = true },
	{ id = "send_ask", scope = "thing", key_inputs = { "ctrl+enter" }, applies_in_text = true },
	-- Only in a folder, where there is nothing else to save.
	{ id = "save_all", scope = "thing", key_inputs = { "ctrl+s" }, applies_in_text = true },
	{ id = "find_entry", scope = "thing", key_inputs = { "ctrl+f" }, applies_in_text = true },
	{ id = "next_mistake", scope = "thing", key_inputs = { "f8" }, applies_in_text = true },
	{ id = "save", scope = "thing", key_inputs = { "ctrl+s" }, applies_in_text = true },
	{ id = "say nothing to save", scope = "thing", key_inputs = { "ctrl+s" }, applies_in_text = true },
	{ id = "show_changes", scope = "thing", key_inputs = { "ctrl+shift+d" }, applies_in_text = true },
	{ id = "hide_changes", scope = "thing", key_inputs = { "ctrl+shift+d" }, applies_in_text = true },
	{ id = "save_as", scope = "thing", key_inputs = { "ctrl+shift+s" }, applies_in_text = true },
	{ id = "convert", scope = "thing" },
	-- Before "next_tab" and "previous_tab", which have the same keys: the first binding whose action is there gets a key, so in a file with several tables these are the
	-- tables' (as in spreadsheet programs), and the tabs' everywhere else (as in browsers). Ctrl+Tab is the tabs' alone.
	{ id = "next_table", scope = "thing", key_inputs = { "ctrl+page_down" }, applies_in_text = true },
	{ id = "previous_table", scope = "thing", key_inputs = { "ctrl+page_up" }, applies_in_text = true },
	-- While the window of a thing with a shape of its own is resized: it doesn't stay in shape.
	{ id = "any shape", scope = "resize", key_inputs = { "shift" } },
	{ id = "menu", scope = "thing", key_inputs = { "menu", "shift+f10" }, pointer_inputs = { "right:down", "handle:click" }, applies_in_text = true },
	{ id = "carry", scope = "thing", pointer_inputs = { "name:drag", "thing:drag" } },
	{ id = "move window", scope = "thing", pointer_inputs = { "handle:drag" } },
	{ id = "unpack", scope = "thing" },
	{ id = "compress", scope = "thing" },
	{ id = "copy_path", scope = "thing", key_inputs = { "ctrl+shift+c" }, pointer_inputs = { "copy:click" }, applies_in_text = true },
	{ id = "show_metadata", scope = "thing", key_inputs = { "alt+enter", "ctrl+i" }, pointer_inputs = { "info:click" } },
	{ id = "find", scope = "thing", key_inputs = { "ctrl+k", "ctrl+space" }, applies_in_text = true },
	-- As browsers search tabs. Ctrl+Tab leaves what uses Tab itself (ui.control).
	{ id = "show_wrap", scope = "thing", key_inputs = { "alt+z" }, applies_in_text = true },
	{ id = "hide_wrap", scope = "thing", key_inputs = { "alt+z" }, applies_in_text = true },
	{ id = "go_to_symbol", scope = "thing", key_inputs = { "ctrl+shift+o" }, applies_in_text = true },
	{ id = "switch_window", scope = "thing", key_inputs = { "ctrl+shift+a" }, applies_in_text = true },
	-- On something in a folder: a finger and a screen reader open it at once, as they have no double click.
	{ id = "open_again", scope = "thing", key_inputs = { "shift+enter" }, pointer_inputs = { "mouse:shift+double", "pen:shift+double" } },
	{ id = "open_in_new_tab", scope = "thing", key_inputs = { "ctrl+enter" }, pointer_inputs = { "item:middle", "mouse:ctrl+double", "pen:ctrl+double" } },
	{ id = "open_as", scope = "thing", key_inputs = { "ctrl+shift+enter" } },
	-- Ctrl+T is "next view" here, so a new tab has the key that opens something new elsewhere.
	{ id = "new_tab", scope = "thing", key_inputs = { "ctrl+n" }, applies_in_text = true },
	{ id = "next_tab", scope = "thing", key_inputs = { "ctrl+tab", "ctrl+page_down" }, applies_in_text = true },
	{ id = "previous_tab", scope = "thing", key_inputs = { "ctrl+shift+tab", "ctrl+page_up" }, applies_in_text = true },
	{ id = "go_to_tab_1", scope = "thing", key_inputs = { "alt+1" }, applies_in_text = true },
	{ id = "go_to_tab_2", scope = "thing", key_inputs = { "alt+2" }, applies_in_text = true },
	{ id = "go_to_tab_3", scope = "thing", key_inputs = { "alt+3" }, applies_in_text = true },
	{ id = "go_to_tab_4", scope = "thing", key_inputs = { "alt+4" }, applies_in_text = true },
	{ id = "go_to_tab_5", scope = "thing", key_inputs = { "alt+5" }, applies_in_text = true },
	{ id = "go_to_tab_6", scope = "thing", key_inputs = { "alt+6" }, applies_in_text = true },
	{ id = "go_to_tab_7", scope = "thing", key_inputs = { "alt+7" }, applies_in_text = true },
	{ id = "go_to_tab_8", scope = "thing", key_inputs = { "alt+8" }, applies_in_text = true },
	{ id = "go_to_tab_9", scope = "thing", key_inputs = { "alt+9" }, applies_in_text = true },
	{ id = "open", scope = "thing", key_inputs = { "enter" }, pointer_inputs = { "mouse:double", "pen:double", "touch:click", "reader:click" } },
	{ id = "rename", scope = "thing", key_inputs = { "f2" }, pointer_inputs = { "name:click" }, applies_in_text = true },
	-- While the name of what was just added is offered to be changed, typing changes it. Any other key does what it always does.
	{ id = "begin rename", scope = "thing", key_inputs = { "character" }, pointer_inputs = { "typed:click" } },
	{ id = "begin rename", scope = "thing", key_inputs = { "left", "right", "home", "end" }, is_fallback = true },
	-- On a board they never mean the file.
	{ id = "delete_items", scope = "thing", key_inputs = { "delete", "backspace" } },
	{ id = "disconnect_audio", scope = "thing", key_inputs = { "delete", "backspace" } },
	{ id = "select_all_items", scope = "thing", key_inputs = { "ctrl+a" } },
	{ id = "duplicate_items", scope = "thing", key_inputs = { "ctrl+d" } },
	{ id = "cut_items", scope = "thing", key_inputs = { "ctrl+x" } },
	{ id = "copy_items", scope = "thing", key_inputs = { "ctrl+c" } },
	{ id = "paste_items", scope = "thing", key_inputs = { "ctrl+v" } },
	{ id = "remove", scope = "thing", key_inputs = { "delete" } },
	{ id = "delete_copy", scope = "thing", key_inputs = { "delete" } },
	{ id = "remove_from_shelf", scope = "thing", key_inputs = { "delete" } },
	{ id = "delete_permanently", scope = "thing", key_inputs = { "shift+delete" } },
	{ id = "erase_copy", scope = "thing", key_inputs = { "shift+delete" } },
	{ id = "clipboard_history", scope = "thing", key_inputs = { "ctrl+alt+v" }, applies_in_text = true },
	{ id = "hide_all_windows", scope = "thing", key_inputs = { "ctrl+alt+h" }, applies_in_text = true },
	{ id = "shelf", scope = "thing", key_inputs = { "ctrl+alt+s" }, applies_in_text = true },
	{ id = "paste_as", scope = "thing", key_inputs = { "ctrl+shift+v" }, applies_in_text = true },
	{ id = "add_folder", scope = "thing", key_inputs = { "ctrl+shift+n" } },
	{ id = "take", scope = "thing", key_inputs = { "ctrl+x" } },
	{ id = "copy", scope = "thing", key_inputs = { "ctrl+c" } },
	{ id = "put", scope = "thing", key_inputs = { "ctrl+v" } },
	{ id = "put beside", scope = "thing", key_inputs = { "ctrl+v" }, applies_in_text = true },
	{ id = "undo", scope = "thing", key_inputs = { "ctrl+z" } },
	{ id = "redo", scope = "thing", key_inputs = { "ctrl+shift+z", "ctrl+y" } },
	{ id = "maximize", scope = "thing", key_inputs = { "alt+f10" }, applies_in_text = true },
	{ id = "close", scope = "thing", key_inputs = { "ctrl+w" }, applies_in_text = true },
	{ id = "reload", scope = "thing", key_inputs = { "f5", "ctrl+r" }, applies_in_text = true },
	{ id = "larger", scope = "thing", key_inputs = { "ctrl++", "ctrl+=" }, pointer_inputs = { "ctrl+wheel:up" }, applies_in_text = true },
	{ id = "smaller", scope = "thing", key_inputs = { "ctrl+-" }, pointer_inputs = { "ctrl+wheel:down" }, applies_in_text = true },
	-- On French keyboards, à is on the key that types 0 with Shift.
	{ id = "next_mode", scope = "thing", key_inputs = { "s" } },
	-- While a drawing tool is in use, as in qti's screenshot editor. With Ctrl the wheel still zooms ("larger", "smaller").
	{ id = "thicker", scope = "thing", pointer_inputs = { "wheel:up" } },
	{ id = "thinner", scope = "thing", pointer_inputs = { "wheel:down" } },
	{ id = "next_tool", scope = "thing", key_inputs = { "]" } },
	{ id = "previous_tool", scope = "thing", key_inputs = { "[" } },
	{ id = "reset_zoom", scope = "thing", key_inputs = { "ctrl+0", "ctrl+à" }, applies_in_text = true },
	-- As in mpv, VLC and browsers, as far as they agree. A click on the video plays or pauses and the wheel over it moves through it, as the user said. Not bound to anything yet: "content:double".
	{ id = "play_pause", scope = "thing", key_inputs = { "space", "k", "media_play" }, pointer_inputs = { "content:click" } },
	{ id = "back", scope = "thing", key_inputs = { "left" }, pointer_inputs = { "timeline:wheel:down", "wheel:down" } },
	{ id = "forward", scope = "thing", key_inputs = { "right" }, pointer_inputs = { "timeline:wheel:up", "wheel:up" } },
	{ id = "back_short", scope = "thing", key_inputs = { "shift+left" } },
	{ id = "forward_short", scope = "thing", key_inputs = { "shift+right" } },
	{ id = "back_long", scope = "thing", key_inputs = { "j" } },
	{ id = "forward_long", scope = "thing", key_inputs = { "l" } },
	{ id = "to_start", scope = "thing", key_inputs = { "home" } },
	{ id = "previous_picture", scope = "thing", key_inputs = { "," } },
	{ id = "next_picture", scope = "thing", key_inputs = { "." } },
	{ id = "mute", scope = "thing", key_inputs = { "m" } },
	{ id = "previous_audio", scope = "thing", key_inputs = { "media_previous" } },
	{ id = "next_audio", scope = "thing", key_inputs = { "media_next" } },
	{ id = "close_player", scope = "thing" },
	{ id = "next_visualization", scope = "thing" },
	{ id = "louder", scope = "thing", key_inputs = { "up" }, pointer_inputs = { "volume:wheel:up" } },
	{ id = "quieter", scope = "thing", key_inputs = { "down" }, pointer_inputs = { "volume:wheel:down" } },
	{ id = "master_louder", scope = "thing", key_inputs = { "ctrl+up" } },
	{ id = "master_quieter", scope = "thing", key_inputs = { "ctrl+down" } },
	{ id = "use_as_default_volume", scope = "thing" },
	{ id = "faster", scope = "thing", key_inputs = { "]", ">" } },
	{ id = "slower", scope = "thing", key_inputs = { "[", "<" } },
	{ id = "usual_speed", scope = "thing", key_inputs = { "backspace" } },
	{ id = "next_sound_track", scope = "thing", key_inputs = { "b" } },
	{ id = "next_subtitles", scope = "thing", key_inputs = { "v" } },
	{ id = "turn_left", scope = "thing", key_inputs = { "left" }, is_active_while_pressed = true },
	{ id = "turn_right", scope = "thing", key_inputs = { "right" }, is_active_while_pressed = true },
	{ id = "turn_up", scope = "thing", key_inputs = { "up" }, is_active_while_pressed = true },
	{ id = "turn_down", scope = "thing", key_inputs = { "down" }, is_active_while_pressed = true },
	-- Without keys, so that the user's own keys find them.
	{ id = "model_light_stronger", scope = "thing" },
	{ id = "model_light_weaker", scope = "thing" },
	{ id = "model_around_stronger", scope = "thing" },
	{ id = "model_around_weaker", scope = "thing" },
	{ id = "model_light_left", scope = "thing" },
	{ id = "model_light_right", scope = "thing" },
	{ id = "model_light_higher", scope = "thing" },
	{ id = "model_light_lower", scope = "thing" },
	{ id = "model_wider", scope = "thing" },
	{ id = "model_narrower", scope = "thing" },
	{ id = "model_file_camera", scope = "thing" },
	{ id = "model_smoother", scope = "thing" },
	{ id = "model_rougher", scope = "thing" },
	{ id = "model_load_anyway", scope = "thing" },
	{ id = "reset_view", scope = "thing", key_inputs = { "home" } },
	{ id = "go_to_page", scope = "thing", key_inputs = { "ctrl+l" } },
	{ id = "go_to_location", scope = "thing", key_inputs = { "ctrl+l" } },
	-- What a drag on a model does (pdog.viewers.model). The window is still moved by its handle.
	{ id = "turn view", scope = "thing", pointer_inputs = { "content:drag" } },
	-- A key in the name of a drag is held for it (ui.input_bindings): Space and a drag pan a board from anywhere on it, and Space alone does what it's bound to when it's let go.
	{ id = "pan view", scope = "thing", pointer_inputs = { "content:shift+drag", "content:middle+drag", "content:space+drag" } },
	-- Flying through a model while these are held, as in games and model viewers (pdog.viewers.model). Each also applies with Shift held.
	{ id = "fly forward", scope = "thing", key_inputs = { "w" }, is_active_while_pressed = true },
	{ id = "fly back", scope = "thing", key_inputs = { "s" }, is_active_while_pressed = true },
	{ id = "fly left", scope = "thing", key_inputs = { "a" }, is_active_while_pressed = true },
	{ id = "fly right", scope = "thing", key_inputs = { "d" }, is_active_while_pressed = true },
	{ id = "fly down", scope = "thing", key_inputs = { "q" }, is_active_while_pressed = true },
	{ id = "fly up", scope = "thing", key_inputs = { "e" }, is_active_while_pressed = true },
	{ id = "fly faster", scope = "thing", key_inputs = { "shift" }, is_active_while_pressed = true },
	-- What a drag from empty space does on a board (boards.selection_tool). Dragging an item moves it.
	{ id = "select area", scope = "thing", pointer_inputs = { "content:drag", "content:shift+drag", "content:ctrl+drag" } },
	-- With Ctrl the wheel zooms every thing ("larger", "smaller"), a model too.
	{ id = "zoom view", scope = "thing", pointer_inputs = { "content:wheel" } },
	{ id = "menu 1", scope = "menu", key_inputs = { "up" } },
	{ id = "menu 3", scope = "menu", key_inputs = { "right" } },
	{ id = "menu 5", scope = "menu", key_inputs = { "down" } },
	{ id = "menu 7", scope = "menu", key_inputs = { "left" } },
	{ id = "menu next", scope = "menu", key_inputs = { "tab" } },
	{ id = "menu before", scope = "menu", key_inputs = { "shift+tab" } },
	{ id = "menu run", scope = "menu", key_inputs = { "enter", "space" } },
	{ id = "menu close", scope = "menu", key_inputs = { "escape", "menu" } },
	{ id = "palette next", scope = "palette", key_inputs = { "down" }, applies_in_text = true },
	{ id = "palette before", scope = "palette", key_inputs = { "up" }, applies_in_text = true },
	{ id = "palette run", scope = "palette", key_inputs = { "enter" }, applies_in_text = true },
	-- On an item that opens something: as the keys that open a file in a folder.
	{ id = "palette run in tab", scope = "palette", key_inputs = { "ctrl+enter" }, applies_in_text = true },
	{ id = "palette run in window", scope = "palette", key_inputs = { "shift+enter" }, applies_in_text = true },
	{ id = "palette close", scope = "palette", key_inputs = { "escape", "ctrl+w", "ctrl+k" }, applies_in_text = true },
	{ id = "palette set key", scope = "palette", key_inputs = { "ctrl+shift+k" }, applies_in_text = true },
	{ id = "put beside", scope = "palette", key_inputs = { "ctrl+v" }, applies_in_text = true },
}
--: is(M.bindings, List(bindings.Binding))

-- Where actions are in the marking menu until use or the person says otherwise: 1 is up, then clockwise. By what shows the thing; "" for all others.
M.slots = {
	[""] = { "copy_path", "rename", "redo", "close", "put", "remove", "undo", "find" },
	thing = { "copy_path", "rename", "show_metadata", "open", "open_as", "remove", "undo", "find" },
	folder = { "copy_path", "rename", "add_folder", "close", "put", "remove", "undo", "find" },
	text = { "copy_path", "rename", "save", "close", "edit", "remove", "undo", "find" },
	document = { "copy_path", "rename", "as_formatted", "close", "edit", "remove", "undo", "find" },
	board = { "copy_path", "rename", "as_text", "close", "edit", "remove", "undo", "find" },
	card = { "copy_path", "rename", "as_formatted", "close", "as_text", "remove", "undo", "find" },
	link = { "copy_link", "rename", "download_link", "close", "open_link", "remove", "undo", "find" },
	run = { "copy_path", "rename", "run_again", "close", "stop_program", "remove", "undo", "find" },
	data = { "copy_path", "change_name", "add_entry", "as_text", "edit", "remove_entry", "undo", "find" },
	metadata = { "copy_path", "copy_value", "reload", "close", "find_entry", "copy_entry_path", "as_text", "find" },
	table = { "copy_path", "filter_by", "filter_none", "copy_cells", "edit", "filter_same", "as_text", "find" },
	film = { "copy_path", "rename", "mute", "close", "play_pause", "remove", "undo", "find" },
	picture = { "copy_path", "rename", "save", "close", "edit", "remove", "show_metadata", "find" },
	pdf = { "copy_path", "rename", "redo", "close", "go_to_page", "remove", "undo", "find" },
	font = { "copy_path", "rename", "redo", "close", "font_usual", "remove", "undo", "find" },
	model = { "copy_path", "rename", "turn_right", "close", "reset_view", "remove", "turn_left", "find" },
	-- A row of a list that isn't a folder, by the type of its rows.
	["processes.program_rows.Row"] = { "copy_path", "rename", "pause", "close", "open", "end_now", "ask_to_end", "find" },
	program = { "copy_path", "copy_value", "pause", "close", "open_parent", "end_now", "ask_to_end", "find" },
	["schedules.service_rows.Row"] = { "start_service", "enable_service", "restart_service", "close", "open", "disable_service", "stop_service", "find" },
	["search.item_list.Row"] = { "copy_path", "rename", "update_extension", "close", "open", "remove", "uninstall_extension", "find" },
	["disks.drive_rows.Row"] = { "copy_path", "rename", "mount_drive", "close", "open", "remove", "eject_drive", "find" },
	["pdog.sound_rows.Row"] = { "copy_path", "rename", "disconnect_all_audio", "close", "open", "remove", "undo", "find" },
	-- The trash itself, with nothing chosen in it.
	trash = { "copy_path", "reload", "redo", "close", "filter", "sort", "undo", "find" },
	-- A saved search itself, with nothing chosen in it.
	saved_search = { "remove_saved_search", "reload", "redo", "close", "filter", "sort", "undo", "find" },
	-- The list of extensions itself, with nothing chosen in it.
	extensions = { "check_extension_updates", "reload", "redo", "close", "filter", "sort", "undo", "find" },
	["pdog.history_rows.Row"] = { "copy_path", "rename", "go_to_step", "close", "open", "undo_from_step", "undo", "find" },
}
--: is(M.slots, Map(String, List(String)))

-- What stands beside a window, and where: "top_left", "top_right", "bottom_left", "bottom_end" (the right end of the bottom) or "bottom" (directly below the window and as wide; what is at the other two is then below that). Those with the same side stand next to each other, in this order. "name" is also where something is said or typed.
-- What isn't here isn't shown. Where there is no room beside the window, such as at the edge of the screen, they are over its edge.
-- The controls for editing come after the main row ("actions" and "more"), so that opening them moves none of its buttons. "changes" comes first on its
-- side: the others there come and go, and would move another button under the pointer. "ask" (what another app asks, docs/asking.md) is
-- before it: it's there from the beginning, and its buttons are to be in reach where the window is narrow.
M.side_controls = { { id = "player", side = "bottom" }, { id = "items", side = "bottom" }, { id = "handle", side = "top_right" }, { id = "speed", side = "top_left" }, { id = "sound_track", side = "top_left" }, { id = "subtitles", side = "top_left" }, { id = "filter", side = "top_left" }, { id = "filter_rows", side = "top_left" }, { id = "sort", side = "top_left" }, { id = "camera", side = "top_left" }, { id = "model_expression", side = "top_left" }, { id = "model_gaze", side = "top_left" }, { id = "board_page", side = "top_left" }, { id = "font_face", side = "top_left" }, { id = "font_style", side = "top_left" }, { id = "font_features", side = "top_left" }, { id = "layout", side = "top_left" }, { id = "actions", side = "top_left" }, { id = "more", side = "top_left" }, { id = "tools", side = "top_left" }, { id = "stroke_color", side = "top_left" }, { id = "fill_color", side = "top_left" }, { id = "stroke_size", side = "top_left" }, { id = "ask", side = "bottom_left" }, { id = "changes", side = "bottom_left" }, { id = "loses", side = "bottom_left" }, { id = "copy_path", side = "bottom_left" }, { id = "info", side = "bottom_left" }, { id = "name", side = "bottom_left" } }
--: is(M.side_controls, List(Beside))

-- What the main row of controls beside a window has while nobody has changed it, by the view that shows the file. Views without a line still have "actions" as described below.
M.main_row_control_ids_by_view_id = { picture = { "previous_item", "next_item", "smaller", "larger", "edit", "share", "remove", "find", "close" } }
--: is(M.main_row_control_ids_by_view_id, Map(String, List(String)))

-- Our own selection for the row of suggested actions, by view. Those that a person has not used come first. All can be done with one file at any time and none deletes anything.
M.default_suggested_action_ids_by_view_id = { picture = {
	"copy", -- to paste it into a message or a document
	"go_to_parent", -- a picture is often opened from elsewhere, and what is wanted next is beside it
	"rename", -- names from cameras and downloads say nothing
	"convert", -- a smaller file or another format, to send it on
	"save_without_metadata", -- before giving a picture away: where and when it was taken stays with whoever took it
	"move_to", -- to sort pictures into folders
	"open_in_new_window", -- to look at two pictures side by side
	"compress", -- to send several files as one
} }
--: is(M.default_suggested_action_ids_by_view_id, Map(String, List(String)))

-- The buttons beside a window (pdog.available_actions). "actions": the most used ones, as in the marking menu, at most this many. "changes": what can be done with unsaved changes.
M.most_buttons = 5
M.changes = { "save", "save_as", "discard", "undo", "redo" }
--: is(M.changes, List(String))
-- Offered before the most used ones, whenever they can be done. "edit" is always at the same place, as whether something can be edited has to be visible. The others: they're about this thing only, or come rarely, or show it in another way in the same window. Of those, each way offers all others,
-- so what goes back is where the one was that led there. "next view" goes through those that show it otherwise in this order.
M.offers = { "edit", "restart", "go_back", "go_forward", "put_back", "empty_trash", "download_original", "as_formatted", "as_structure", "as_table", "as_board", "as_picture", "as_graph", "as_text", "as_card", "as_chat", "as_extension", "as_sound_pack", "as_archive", "as_folder", "as_spectrogram", "as_player" }
--: is(M.offers, List(String))
-- The colors that the drawing tools offer. The first is the one they begin with.
M.palette = { { label = "Red", color = 0xffe5484d }, { label = "Orange", color = 0xfff76b15 }, { label = "Yellow", color = 0xffffc53d }, { label = "Green", color = 0xff30a46c }, { label = "Blue", color = 0xff0090ff }, { label = "Purple", color = 0xff8e4ec6 }, { label = "White", color = 0xffffffff }, { label = "Black", color = 0xff000000 } }
--: is(M.palette, List(color_choosers.NamedColor))
-- The key that is proposed to the desktop for an action that somebody wants a shortcut from anywhere for (desktop.global_shortcuts). The person or the desktop decides.
-- Each has two actions that turn it on and off: its id with "_key", and with "no_" before that.
M.default_global_shortcuts = { capture_screen = { key_name = "print", has_shift = false, has_ctrl = false, has_alt = false, has_super = false }, shelf = { key_name = "s", has_shift = false, has_ctrl = true, has_alt = true, has_super = false },
	hide_all_windows = { key_name = "h", has_shift = false, has_ctrl = true, has_alt = true, has_super = false } }
--: is(M.default_global_shortcuts, Map(String, global_keys.ShortcutTrigger))
-- The menu of the tray icon, in groups: actions that need no window, and "find".
M.tray = { { "find", "shelf", "capture_screen", "hide_all_windows" }, { "hide_tray_icon", "quit" } }
--: is(M.tray, List(List(String)))
-- The menu with all actions. Those that aren't here are in the first group.
M.groups = {
	{ label = "Edit", ids = [[
		undo
		redo
		give_up_step
		edit
		apply
		crop
		draw_select
		draw_pen
		draw_rectangle
		draw_ellipse
		draw_arrow
		draw_text
		draw_erase
		next_tool
		previous_tool
		thicker
		thinner
		stroke_color
		fill_color
		stroke_size
		select_all_items
		duplicate_items
		delete_items
		disconnect_audio
		forget_audio_connection
		disconnect_audio_from_outputs
		disconnect_audio_inputs
		cut_items
		copy_items
		paste_items
		open_item_link
		open_item_file
		copy
		take
		put
		paste_as
		change_value
		change_name
		add_entry
		remove_entry
		entry_up
		entry_down
		copy_value
		copy_entry_path
	]] },
	{ label = "File", ids = [[
		open
		open_again
		open_in_new_tab
		open_as
		compare
		rename
		move_to
		add_folder
		upload
		download
		open_link
		download_link
		download_original
		copy_link
		copy_path
		show_path
		show_metadata
		run_script
		run_again
		stop_program
		as_card
		as_chat
		as_extension
		as_sound_pack
		as_archive
		as_folder
		unpack
		compress
		share
		save
		save_all
		save_as
		convert
		save_without_metadata
		discard
		keep_mine
		take_theirs
		copy_changes
		save_as_utf8
		change_encoding
		reload
		put_on_shelf
		remove_from_shelf
		set_property
		remove_property
		set_property_kind
		import_bookmarks_file
		remove
		put_back
		delete_permanently
		empty_trash
	]] },
	{ label = "Playback", ids = [[
		play_pause
		to_start
		back
		forward
		back_short
		forward_short
		back_long
		forward_long
		previous_picture
		next_picture
		mute
		louder
		quieter
		master_louder
		master_quieter
		use_as_default_volume
		speed
		usual_speed
		faster
		slower
		sound_track
		next_sound_track
		subtitles
		next_subtitles
	]] },
	{ label = "View", ids = [[
		go_to_page
		go_to_location
		as_formatted
		as_text
		as_board
		as_picture
		as_structure
		as_table
		as_graph
		as_spectrogram
		as_player
		show_font
		list_as_table
		find_entry
		find_in_files
		show_changes
		show_changes_since_commit
		hide_changes
		larger
		smaller
		reset_zoom
		next_mode
		mode_fit
		mode_cover
		mode_stretch
		mode_center
		mode_tile
		mode_mirrored_tile
		mode_nine_patch
		mode_tiled_nine_patch
		nine_patch_edges
		model_load_anyway
		reset_view
		camera
		model_expression
		model_gaze
		board_page
		font_face
		font_style
		font_features
		font_usual
		install_font
		uninstall_font
		install_extension
		check_extension_updates
		update_extension
		uninstall_extension
		turn_left
		turn_right
		turn_up
		turn_down
		model_light_stronger
		model_light_weaker
		model_around_stronger
		model_around_weaker
		model_light_left
		model_light_right
		model_light_higher
		model_light_lower
		model_wider
		model_narrower
		model_file_camera
		model_smoother
		model_rougher
		layout
		layout_tiles
		layout_list
		layout_squares
		go_into
		go_out
		go_back
		go_forward
		previous_item
		next_item
		go_to_parent
		side_preview
		maximize
		layout_for_all
		show_size
		show_date
		show_type
		show_length
		show_dimensions
		show_frame_rate
		show_font_family
		show_font_style
		show_architecture
		show_parameters
		show_quantization
		show_context_length
		show_contained
		show_repository
		filter
		filter_rows
		filter_none
		filter_always
		sort
		sort_by_name
		sort_by_date
		sort_by_size
		sort_by_type
		sort_by_length
		sort_by_dimensions
		sort_by_frame_rate
		sort_by_font_family
		sort_by_font_style
		sort_by_architecture
		sort_by_parameters
		sort_by_quantization
		sort_by_context_length
		read_all
		stop_reading
		sort_by_contained
		sort_by_repository
		stop_measuring
		show_idle_audio
		hide_idle_audio
		sort_ascending
		sort_descending
		names_natural
		names_plain
		folders_mixed
		folders_first
		sort_for_all
		sort_up
		sort_down
		sort_none
		next_table
		previous_table
		show_tables
		show_unset
		hide_unset
		show_line_numbers
		hide_line_numbers
		show_wrap
		hide_wrap
		show_changed_lines
		hide_changed_lines
		show_indent_guides
		hide_indent_guides
		show_whitespace
		hide_whitespace
		show_same_word
		hide_same_word
		show_position
		hide_position
		show_position_always
		hide_position_always
		go_to_symbol
		magnifier
		fisheye
		glass
		gravity
	]] },
	{ label = "Appearance", ids = [[
		more_clear
		less_clear
		all_clear
		marking_opacity
		hide_buttons
		show_buttons
		look_dark
		look_light
		look_desktop
		behind_nothing
		behind_color
		behind_checkerboard
		background_color
		behind_picture
		click_through
		not_click_through
		show_settings_of_item
		look_for_type
		look_for_all
		look_usual
		edit_look
	]] },
	{ label = "App", ids = [[
		find
		clipboard_history
		hide_all_windows
		waiting
		shelf
		clear_shelf
		pick_color
		capture_screen
		switch_window
		switch_same
		index_folder
		indexed_folders
		import_bookmarks_firefox
		import_bookmarks_chromium
		import_bookmarks_chrome
		import_bookmarks_brave
		import_bookmarks_vivaldi
		import_bookmarks_edge
		open_with
		not_open_with
		add_to_applications
		remove_from_applications
		show_tray_icon
		hide_tray_icon
		licenses
		new_tab
		next_tab
		previous_tab
		go_to_tab_1
		go_to_tab_2
		go_to_tab_3
		go_to_tab_4
		go_to_tab_5
		go_to_tab_6
		go_to_tab_7
		go_to_tab_8
		go_to_tab_9
		move_tab_to_new_window
		close
		close_window
		restart
		quit
	]] },
}
--: is(M.groups, List(offered.Group))

-- The appearance that is usual for a color scheme or a type of file, as in the table `appearance` of settings.toml. What is usual otherwise is in pdog.settings_schema. In a folder, a click on empty space ends the selection, and things are dropped there.
M.default_appearance = values.expect_fields(json.parse_surrogateescape([[
{
	"dark": { "colors": { "background": "#15171c", "text": "#e6e9ef", "secondary_text": "#b4bcc9", "border": "#3a404b", "accent": "#5b93f5", "danger": "#ff8a85" } },
	"by_type": {
		"picture": { "transparent_picture_background": "nothing", "click_through_empty_space": true },
		"film": { "transparent_picture_background": "nothing", "click_through_empty_space": true },
		"model": { "transparent_picture_background": "nothing", "click_through_empty_space": true }
	}
}
]]))
--: is(M.default_appearance, declared.Fields)

-- What the search window searches, by the source's id (pdog.palette_sources). label: its name in the interface. scope: the prefixes that send a query to it, as in "calc 2^10"; in lower case
--: Source = { label = String, scope = List(String) }
M.sources = {
	actions = { label = "Actions", scope = { "action", "actions" } },
	properties = { label = "Properties", scope = { "property", "properties" } },
	searches = { label = "Saved searches", scope = { "saved", "searches" } },
	recent = { label = "Recently opened", scope = { "recent" } },
	files = { label = "Files", scope = { "file", "files" } },
	program = { label = "App", scope = { "program", "setting", "settings" } },
	calculator = { label = "Calculator", scope = { "calc", "=" } },
	units = { label = "Unit conversion", scope = { "unit", "units", "convert" } },
	closed = { label = "Recently closed", scope = { "closed" } },
	windows = { label = "Open windows", scope = { "window", "windows", "win" } },
	drafts = { label = "Drafts", scope = { "draft", "drafts" } },
	waiting = { label = "Waiting for you", scope = { "asks", "asked" } },
	notes = { label = "Notes", scope = { "note", "notes" } },
	tasks = { label = "Tasks in notes", scope = { "task", "tasks", "todo" } },
	servers = { label = "Servers", scope = { "server", "servers", "sftp" } },
	programs = { label = "Running programs", scope = { "process", "processes" } },
	sounds = { label = "Audio apps and devices", scope = { "audio", "sound" } },
	drives = { label = "Drives", scope = { "drive", "drives", "disk", "disks" } },
	history = { label = "History", scope = { "history", "undone", "steps" } },
	software = { label = "Installed software", scope = { "software", "package", "packages" } },
	applications = { label = "Applications", scope = { "app", "apps", "application", "applications" } },
} --: is(M.sources, Map(String, Source))

-- What is around a thing, by the name of one of pdog.window_layout: nothing.
M.window_layout_name = "nothing"

return M
