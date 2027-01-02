-- The kinds of lists that aren't folders, as data (pdog.list_sorting's Kind): what each can show, be sorted by and be filtered by. The id of a part is the name of the property
-- that it shows (processes.program_rows, schedules.service_rows, pdog.sound_rows, pdog.history_rows, packages.installed_software_rows, disks.drive_rows), and its name ends as pdog.display_text writes its values.
--
--   list_kinds.programs: what runs. list_kinds.services: the services of the init systems. list_kinds.sounds: what gives and takes sound. list_kinds.history: the steps that can be undone and redone. list_kinds.trash: what is in the trash (files.trash_rows, shown by pdog.viewers.trash). list_kinds.software: what is installed. list_kinds.extensions: the extensions of other apps (extensions.listed_extensions). list_kinds.drives: the volumes of the disks. list_kinds.places: the addresses of the lists that are places, as a folder is: the drives. list_kinds.all: all of them. list_kinds.every: those and folders (arranging.FOLDER): every kind of list that the settings have a table for
local arranging = require("pdog.list_sorting")

local M = {}

local function choice(id, label, from, to)
	--: is(id, String); is(label, String); is(from, Optional(Number)); is(to, Optional(Number))
	--: returns(arranging.Choice)
	local own = { id = id, label = label, days = nil, to_days = nil, from = from, to = to } --: is(own, arranging.Choice)
	return own
end

-- Linux says only to the owner of a process what it reads and writes (proc_pid_io(5)).
local NO_PERMISSION_TEXT = "No permission"
-- A full bar is the program that uses the most, but at least one processor or 1 MB/s, so that the bars are short while hardly anything is used.
M.programs = { id = "programs", label = "Running programs", has_folders = false, can_items_have_thumbnails = true, words_in = nil,
	parts = {
		{ id = "processor_share", name = "processor_share", label = "CPU", wide = 5, begins_down = true, column_bar_scale = { min_full_bar_value = 1 } },
		{ id = "memory_bytes", name = "memory_bytes", label = "Memory", wide = 5.5, begins_down = true, column_bar_scale = {} },
		{ id = "read_bytes_per_second", name = "read_bytes_per_second", label = "Disk read", wide = 6, begins_down = true, column_bar_scale = { min_full_bar_value = 1e6 }, unknown_value_text = NO_PERMISSION_TEXT },
		{ id = "written_bytes_per_second", name = "written_bytes_per_second", label = "Disk written", wide = 6.5, begins_down = true, column_bar_scale = { min_full_bar_value = 1e6 }, unknown_value_text = NO_PERMISSION_TEXT },
		{ id = "read_bytes", name = "read_bytes", label = "Total read", wide = 6, begins_down = true, column_bar_scale = {}, unknown_value_text = NO_PERMISSION_TEXT },
		{ id = "written_bytes", name = "written_bytes", label = "Total written", wide = 6.5, begins_down = true, column_bar_scale = {}, unknown_value_text = NO_PERMISSION_TEXT },
		{ id = "user_name", name = "user_name", label = "User", wide = 6, begins_down = false },
		{ id = "state", name = "state", label = "State", wide = 5, begins_down = false },
		{ id = "process_number", name = "process_number", label = "PID", wide = 4.5, begins_down = false },
		{ id = "started_at", name = "started_at_unix_seconds", label = "Start time", wide = 10, begins_down = true },
		{ id = "started_count", name = "started_count", label = "Programs started", wide = 7, begins_down = true, unknown_value_text = "0" },
		{ id = "command", name = "command", label = "Command", wide = 24, begins_down = false, unknown_value_text = "None" },
	},
	sort = { by = "processor_share", direction = "descending", names = "natural", folders = "mixed" },
	layout = { as = "list", tiles = "processor_share memory_bytes", list = "processor_share memory_bytes read_bytes_per_second written_bytes_per_second user_name", preview = "false", preview_wide = "320" },
	groups = {
		{ id = "state", label = "State", name = "state", discriminator = "text", choices = { choice("running", "Running", nil, nil), choice("waiting", "Waiting", nil, nil), choice("paused", "Paused", nil, nil) } },
		{ id = "memory", label = "Memory", name = "memory_bytes", discriminator = "number", choices = { choice("small", "Under 100 MB", nil, 1e8 - 1), choice("medium", "100 MB to 1 GB", 1e8, 1e9), choice("large", "Over 1 GB", 1e9 + 1, nil) } },
	} }
--: is(M.programs, arranging.Kind)

M.services = { id = "services", label = "Services", has_folders = false, can_items_have_thumbnails = false, words_in = nil,
	parts = {
		{ id = "state", name = "state", label = "State", wide = 5.5, begins_down = false },
		{ id = "starts_with_computer", name = "starts_with_computer", label = "Enabled", wide = 4.5, begins_down = true },
		{ id = "scope", name = "scope", label = "Scope", wide = 4.5, begins_down = false },
		{ id = "running_since", name = "running_since_unix_seconds", label = "Running since", wide = 10, begins_down = true },
		{ id = "note", name = "note", label = "Description", wide = 24, begins_down = false },
	},
	sort = { by = "name", direction = "ascending", names = "natural", folders = "mixed" },
	layout = { as = "list", tiles = "state scope", list = "state starts_with_computer scope running_since note", preview = "false", preview_wide = "320" },
	groups = {
		{ id = "state", label = "State", name = "state", discriminator = "text", choices = { choice("running", "Running", nil, nil), choice("stopped", "Stopped", nil, nil), choice("failed", "Failed", nil, nil), choice("starting", "Starting", nil, nil), choice("stopping", "Stopping", nil, nil), choice("restarting", "Restarting", nil, nil) } },
		{ id = "scope", label = "Scope", name = "scope", discriminator = "text", choices = { choice("system", "System", nil, nil), choice("user", "User", nil, nil) } },
	} }
--: is(M.services, arranging.Kind)

M.sounds = { id = "sounds", label = "Audio apps and devices", has_folders = false, can_items_have_thumbnails = false, words_in = nil,
	parts = {
		{ id = "app", name = "app", label = "App", wide = 9, begins_down = false },
		{ id = "direction", name = "direction", label = "Direction", wide = 5, begins_down = false },
		{ id = "connected_to", name = "connected_to", label = "Connected to", wide = 22, begins_down = false },
		{ id = "is_active", name = "is_active", label = "Active", wide = 4, begins_down = true },
		{ id = "kind", name = "kind", label = "Type", wide = 5, begins_down = false },
	},
	sort = { by = "name", direction = "ascending", names = "natural", folders = "mixed" },
	layout = { as = "list", tiles = "direction connected_to", list = "app direction connected_to is_active", preview = "false", preview_wide = "320" },
	groups = {
		{ id = "direction", label = "Direction", name = "direction", discriminator = "text", choices = { choice("plays", "Plays", nil, nil), choice("records", "Records", nil, nil), choice("both", "Plays and records", nil, nil) } },
		{ id = "kind", label = "Type", name = "kind", discriminator = "text", choices = { choice("app", "App", nil, nil), choice("device", "Device", nil, nil), choice("monitor", "Monitor", nil, nil) } },
	} }
--: is(M.sounds, arranging.Kind)

-- The items are files and folders, so it has a folder's size, date and type, and its filter groups for type and size.
M.trash = { id = "trash", label = "Trash", has_folders = true, can_items_have_thumbnails = true, words_in = "title",
	parts = {
		{ id = "origin", name = "original_path", label = "Original location", wide = 18, begins_down = false },
		{ id = "trashed", name = "trashed_at_unix_seconds", label = "Date trashed", wide = 10, begins_down = true },
		{ id = "size", name = "size_bytes", label = "Size", wide = 5.5, begins_down = true },
		{ id = "date", name = "changed_at_unix_seconds", label = "Date modified", wide = 10, begins_down = true },
		{ id = "type", name = "kind", label = "Type", wide = 8.5, begins_down = false },
	},
	sort = { by = "trashed", direction = "descending", names = "natural", folders = "mixed" },
	layout = { as = "list", tiles = "trashed", list = "origin trashed size", preview = "false", preview_wide = "320" },
	groups = {
		{ id = "kinds", label = "Type", name = "kind", discriminator = "text", choices = (arranging.FOLDER.groups[1] or { choices = {} }).choices },
		{ id = "trashed", label = "Date trashed", name = "trashed_at", discriminator = "time", choices = arranging.TIMES },
		{ id = "size", label = "Size", name = "size_bytes", discriminator = "number", choices = arranging.SIZES },
	} }
--: is(M.trash, arranging.Kind)

-- What a saved search finds (pdog.search_rows, shown by pdog.viewers.trash): files and folders, each where it is.
M.saved_search = { id = "saved_search", label = "Saved searches", has_folders = true, can_items_have_thumbnails = true, words_in = "title",
	parts = {
		{ id = "folder", name = "folder", label = "Path", wide = 18, begins_down = false },
		{ id = "size", name = "size_bytes", label = "Size", wide = 5.5, begins_down = true },
		{ id = "date", name = "changed_at_unix_seconds", label = "Date modified", wide = 10, begins_down = true },
		{ id = "type", name = "kind", label = "Type", wide = 8.5, begins_down = false },
	},
	sort = { by = "name", direction = "ascending", names = "natural", folders = "mixed" },
	layout = { as = "list", tiles = "folder", list = "folder size date", preview = "false", preview_wide = "320" },
	groups = {
		{ id = "kinds", label = "Type", name = "kind", discriminator = "text", choices = (arranging.FOLDER.groups[1] or { choices = {} }).choices },
		{ id = "size", label = "Size", name = "size_bytes", discriminator = "number", choices = arranging.SIZES },
	} }
--: is(M.saved_search, arranging.Kind)

-- Sorted by `order` (pdog.history_rows): the newest step first, and a window's steps as Undo takes them.
M.history = { id = "history", label = "History", has_folders = false, can_items_have_thumbnails = false, words_in = nil,
	parts = {
		{ id = "thing", name = "thing", label = "In", wide = 12, begins_down = false },
		{ id = "state", name = "state", label = "State", wide = 5, begins_down = false },
		{ id = "done_at", name = "done_at_unix_seconds", label = "When", wide = 10, begins_down = true },
		{ id = "note", name = "note", label = "Note", wide = 20, begins_down = false },
		{ id = "order", name = "order", label = "Order", wide = 8, begins_down = true },
	},
	sort = { by = "order", direction = "descending", names = "natural", folders = "mixed" },
	layout = { as = "list", tiles = "thing state", list = "thing state done_at note", preview = "false", preview_wide = "320" },
	groups = {
		{ id = "state", label = "State", name = "state", discriminator = "text", choices = { choice("done", "Done", nil, nil), choice("undone", "Undone", nil, nil), choice("failed", "Can't undo or redo", nil, nil) } },
	} }
--: is(M.history, arranging.Kind)

-- A choice of a text group is found by its id, which is the value itself: here a package manager's name as pdog.startup.installed_software_worker gives it, one word.
-- The id of a group is letters only: the view reads a choice as the group's id, a space and the choice's.
M.software = { id = "software", label = "Installed software", has_folders = false, can_items_have_thumbnails = false, words_in = nil,
	parts = {
		{ id = "version", name = "version", label = "Installed version", wide = 8, begins_down = false },
		{ id = "source", name = "source", label = "Package manager", wide = 11.5, begins_down = false },
		{ id = "size_bytes", name = "size_bytes", label = "Installed size", wide = 6.5, begins_down = true },
		{ id = "installed", name = "installed_unix_seconds", label = "Installation date", wide = 10, begins_down = true },
		{ id = "installed_as", name = "installed_as", label = "Reason for installation", wide = 11.5, begins_down = false },
		{ id = "package", name = "package", label = "Package name", wide = 12, begins_down = false },
		{ id = "note", name = "note", label = "Description", wide = 24, begins_down = false },
		{ id = "origin", name = "origin", label = "Obtained from", wide = 14, begins_down = false },
	},
	sort = { by = "name", direction = "ascending", names = "natural", folders = "mixed" },
	layout = { as = "list", tiles = "version source", list = "version source size_bytes installed installed_as", preview = "false", preview_wide = "320" },
	groups = {
		{ id = "source", label = "Package manager", name = "source", discriminator = "text", choices = { choice("NixOS", "NixOS system", nil, nil), choice("NixOS-user", "NixOS user packages", nil, nil), choice("Nix-profile", "Nix profile", nil, nil),
			choice("Flatpak-system", "Flatpak (system)", nil, nil), choice("Flatpak-user", "Flatpak (user)", nil, nil), choice("dpkg", "dpkg", nil, nil), choice("pacman", "pacman", nil, nil), choice("apk", "apk", nil, nil),
			choice("Files", "No package manager", nil, nil) } },
		{ id = "reason", label = "Reason for installation", name = "installed_as", discriminator = "text", choices = { choice("requested", "Requested", nil, nil), choice("probably_requested", "Probably requested", nil, nil), choice("dependency", "Needed by other software", nil, nil), choice("unknown", "Not recorded", nil, nil) } },
	},
	-- Software of which nobody knows whether it was asked for is shown too, as it may have been.
	default_filter = { reason = "requested probably_requested unknown" } }
--: is(M.software, arranging.Kind)

-- An app is chosen by its program_id (extensions.extensible).
M.extensions = { id = "extensions", label = "Extensions", has_folders = false, can_items_have_thumbnails = false, words_in = nil,
	parts = {
		{ id = "app", name = "app", label = "App", wide = 12, begins_down = false },
		{ id = "version", name = "version", label = "Version", wide = 7, begins_down = false },
		{ id = "available_update", name = "available_update", label = "Update", wide = 20, begins_down = false },
		{ id = "note", name = "note", label = "Description", wide = 22, begins_down = false },
		{ id = "identifier", name = "identifier", label = "ID", wide = 17, begins_down = false },
		{ id = "fixed", name = "fixed", label = "Can't be changed", wide = 13, begins_down = false },
		{ id = "folder", name = "folder", label = "Folder", wide = 20, begins_down = false },
	},
	sort = { by = "name", direction = "ascending", names = "natural", folders = "mixed" },
	layout = { as = "list", tiles = "app version", list = "app version available_update note identifier fixed", preview = "false", preview_wide = "320" },
	groups = {
		{ id = "app", label = "App", name = "program", discriminator = "text", choices = { choice("code", "VS Code", nil, nil), choice("codium", "VSCodium", nil, nil), choice("openvscode-server", "OpenVSCode Server", nil, nil), choice("code-server", "code-server", nil, nil), choice("gnome-shell", "GNOME Shell", nil, nil) } },
	} }
--: is(M.extensions, arranging.Kind)

M.drives = { id = "drives", label = "Drives", has_folders = false, can_items_have_thumbnails = false, words_in = nil,
	parts = {
		{ id = "free_bytes", name = "free_bytes", label = "Free", wide = 5.5, begins_down = true },
		{ id = "used_share", name = "used_share", label = "Used", wide = 6, begins_down = true, column_bar_scale = { fixed_full_bar_value = 1 } },
		{ id = "size_bytes", name = "size_bytes", label = "Size", wide = 5.5, begins_down = true },
		{ id = "mounted_at", name = "mounted_at", label = "Mounted at", wide = 13, begins_down = false },
		{ id = "kind", name = "kind", label = "Type", wide = 6, begins_down = false },
		{ id = "file_system", name = "file_system", label = "File system", wide = 6, begins_down = false },
		{ id = "drive", name = "drive", label = "Drive", wide = 14, begins_down = false },
		{ id = "state", name = "state", label = "State", wide = 7, begins_down = false },
		{ id = "is_encrypted", name = "is_encrypted", label = "Encrypted", wide = 5, begins_down = true },
	},
	sort = { by = "name", direction = "ascending", names = "natural", folders = "mixed" },
	layout = { as = "list", tiles = "free_bytes size_bytes", list = "free_bytes used_share size_bytes mounted_at state kind", preview = "false", preview_wide = "320" },
	groups = {
		{ id = "kind", label = "Type", name = "kind", discriminator = "text", choices = { choice("internal", "Internal", nil, nil), choice("removable", "Removable", nil, nil), choice("optical", "Optical", nil, nil), choice("disk image", "Disk image", nil, nil) } },
		{ id = "state", label = "State", name = "state", discriminator = "text", choices = { choice("mounted", "Mounted", nil, nil), choice("not mounted", "Not mounted", nil, nil), choice("locked", "Locked", nil, nil) } },
	} }
--: is(M.drives, arranging.Kind)

-- The addresses of the lists that are places (way.View's is_place): what is opened from a row there goes on in the same window, as from a folder.
M.navigation_container_addresses = { drives = true } --: is(M.navigation_container_addresses, Set(String))

M.all_list_types = { M.programs, M.services, M.sounds, M.drives, M.history, M.trash, M.saved_search, M.software, M.extensions } --: is(M.all_list_types, List(arranging.Kind))
M.every = { arranging.FOLDER, M.programs, M.services, M.sounds, M.drives, M.history, M.trash, M.saved_search, M.software, M.extensions } --: is(M.every, List(arranging.Kind))

return M
