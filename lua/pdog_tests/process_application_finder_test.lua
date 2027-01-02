-- Which application a process belongs to (applications.process_application_finder), from made-up desktop entries.
local process_application_finder = require("applications.process_application_finder")
local support = ...
local eq = support.eq
local T = {}

local USER_APPS = "0::/user.slice/user-1000.slice/user@1000.service/app.slice/"

-- exec_by_desktop_file_id: the Exec key of each desktop entry
local function create_finder(exec_by_desktop_file_id)
	return process_application_finder.create_process_application_finder({ application_desktop_entry_directory_paths = { "/applications" }, list_desktop_entry_directory = function()
		local names = { "mimeinfo.cache" }
		for id in pairs(exec_by_desktop_file_id) do names[#names + 1] = id .. ".desktop" end
		return names
	end, read_desktop_entry_file = function(path)
		return "[Desktop Entry]\nType=Application\nName=A\nExec=" .. exec_by_desktop_file_id[path:match("([^/]+)%.desktop$")] .. "\n"
	end })
end

local function describe_process(kernel_name, arguments, control_group_path)
	return { process_display_name = kernel_name, process_kernel_name = kernel_name, first_process_arguments = arguments, process_control_groups = (control_group_path or "0::/") .. "\n" }
end

function T.a_program_is_found_by_the_name_of_an_entry_or_by_what_an_entry_starts()
	local find = create_finder({ ["firefox"] = "firefox --name firefox %U", ["org.gnome.Nautilus"] = "nautilus --new-window %U", ["org.telegram.desktop"] = "env A=b /opt/Telegram -- %u" })
	eq(find(describe_process("firefox", { "/usr/lib/firefox/firefox" })), "firefox")
	eq(find(describe_process("nautilus", { "/usr/bin/nautilus", "--gapplication-service" })), "org.gnome.Nautilus")
	eq(find(describe_process("Telegram", { "/opt/Telegram" })), "org.telegram.desktop")
	eq(find(describe_process("sleep", { "sleep", "9" })), nil)
end

function T.a_script_and_a_wrapped_program_are_found_by_their_own_names()
	local find = create_finder({ gajim = "gajim", ["org.kde.dolphin"] = "dolphin %u" })
	eq(find(describe_process("gajim", { "/usr/bin/python3", "/usr/bin/gajim" })), "gajim")
	eq(find(describe_process(".dolphin-wrappe", { "/nix/store/x/bin/.dolphin-wrapped" })), "org.kde.dolphin")
end

function T.the_systemd_unit_says_which_application_its_first_process_is()
	local find = create_finder({ ["jetbrains-idea"] = "idea", ["org.foo.Editor"] = "editor", ["google-chrome"] = "google-chrome-stable" })
	local java = { "/opt/jbr/bin/java", "-jar", "x.jar" }
	eq(find(describe_process("java", java, USER_APPS .. "app-gnome-jetbrains\\x2didea-1234.scope")), "jetbrains-idea")
	eq(find(describe_process("java", java, USER_APPS .. "app-org.foo.Editor@5b1c.service")), "org.foo.Editor")
	-- As applications.on_linux names them.
	eq(find(describe_process("java", java, USER_APPS .. "app-pdog-google_chrome-1231.service")), "google-chrome")
	eq(find(describe_process("java", java, USER_APPS .. "session-2.scope")), nil)
end

function T.what_is_started_in_a_terminal_is_not_the_terminal()
	local find, unit = create_finder({ foot = "foot" }), USER_APPS .. "app-foot-1234.scope"
	local terminal = describe_process("foot", { "foot" }, unit)
	eq(find(terminal), "foot")
	eq(find(describe_process("bash", { "bash" }, unit), { parent_process_identity = terminal, parent_desktop_file_id = "foot" }), nil)
end

function T.in_a_flatpak_unit_every_process_belongs_to_the_application()
	local find, unit = create_finder({ ["org.foo.Editor"] = "flatpak run org.foo.Editor", ["org.foo.Player"] = "flatpak run org.foo.Player" }), USER_APPS .. "app-flatpak-org.foo.Editor-77.scope"
	local sandbox = describe_process("bwrap", { "bwrap" }, unit)
	eq(find(describe_process("editor-bin", { "/app/bin/editor-bin" }, unit), { parent_process_identity = sandbox, parent_desktop_file_id = "org.foo.Editor" }), "org.foo.Editor")
	eq(find(describe_process("flatpak", { "flatpak", "list" })), nil)
end

function T.helper_processes_of_the_same_program_have_the_application_of_their_parent()
	local find = create_finder({ ["foo-notes"] = "foo-notes" })
	local parent = { parent_process_identity = describe_process("electron", { "/opt/foo/electron", "app" }), parent_desktop_file_id = "foo-notes" }
	eq(find(describe_process("electron", { "/opt/foo/electron --type=renderer --lang=en/US" }), parent), "foo-notes")
	eq(find(describe_process("exe", { "/proc/self/exe", "--type=utility" }), parent), "foo-notes")
	eq(find(describe_process("git", { "git", "status" }), parent), nil)
end

function T.the_entry_with_the_fewest_options_is_the_application()
	local find = create_finder({ ["a-private-window"] = "browser-bin --private-window", ["web-browser"] = "browser-bin %U", ["z-web-app"] = "browser-bin --app-id=abc" })
	eq(find(describe_process("browser-bin", { "browser-bin" })), "web-browser")
end

function T.threads_of_the_kernel_have_no_application()
	eq(create_finder({ kthreadd = "kthreadd" })(describe_process("kthreadd", {})), nil)
end

return T
