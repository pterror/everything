-- The window in which something is shared with another device: who can connect, a link to it, and the devices that are connected.
--
--   sharing_window.open(options, path) -> nil, or why there's no window. options:
--     sharing: pdog.sharing's. shown(path): as displayed. is_folder(path). has_home(path): whether the user's home folder is that, or in it. open_settings(): the file with the settings, for all that isn't in this window
local bindings = require("ui.input_bindings")
local connecting = require("web.device_connection_view")
local controls = require("ui.control")
local declared = require("data.declared")
local declared_settings = require("pdog.settings_schema")
local elements = require("ui.elements")
local window_borders = require("ui.window_border")
local keeping = require("ui.persistent_state")
local memories = require("bind.memory")
local seens = require("pdog.theme")
local sharings = require("pdog.sharing")
local shown = require("ui.window_renderer")
local things = require("ui.page_description")
local ui_windows = require("ui.window")

local M = {}

--: Options = { sharing = sharings.Sharing, shown = Function({ String }, { String }), is_folder = Function({ String }, { Boolean }), has_home = Function({ String }, { Boolean }), open_settings = Function({}, {}), memory = memories.Memory, seen = Function({}, { seens.Theme }), bindings = bindings.BindingIndex, windows = ui_windows.Windows, person = elements.UserPreferences, log = Function({ String }, {}) }
--: is_data_type(Options)

local WIDE, HIGH = 520, 680
local OTHER = "other"
local VIEW, CHANGE, CHANGE_WITH_SETTINGS = "view", "change", "change with settings"

--: Names = Map(String, String)
local function source(keys, names)
	--: is(keys, List(String)); is(names, Names)
	--: returns(controls.ItemSource)
	return { count_items = function() return #keys end, find_key_at = function(i) return keys[i] end, find_index_of = function(key)
		for i, one in ipairs(keys) do if one == key then return i, true end end
		return nil, false
	end, get_name = function(key) return names[key] or key end }
end

local function place_of(settings)
	--: is(settings, sharings.Settings)
	--: returns(String)
	local only = #settings.listen == 1 and settings.listen[1] or nil
	return (only == sharings.HERE or only == sharings.NETWORK) and only or OTHER
end

function M.open(o, path)
	--: is(o, Options); is(path, String)
	--: returns(Optional(String))
	local sharing, kept, name = o.sharing, keeping.new(nil), path:match("([^/]+)/*$") or path
	-- What a link was made for, so that it's replaced by another when that changes.
	local base, view, made_for, trouble, opened, is_over, can_change, can_change_settings = nil, nil, nil, nil, nil, false, false, false
	--: is(base, Optional(String)); is(view, Optional(connecting.DeviceConnectionView)); is(made_for, Optional(String)); is(trouble, Optional(String)); is(opened, Optional(ui_windows.WindowContentHandle))
	local noted = sharing.changes
	local function change(with)
		--: is(with, Function({ declared_settings.Sharing }, { declared.Change }))
		--: returns()
		trouble = sharing.change(with)
		noted:record_change("sharing")
	end
	local function view_now(bases)
		--: is(bases, List(String))
		--: returns(Optional(connecting.DeviceConnectionView))
		local handing = sharing.handing()
		if not handing then return nil end
		local at = bases[1] or ""
		for _, one in ipairs(bases) do if one == base then at = one end end
		base = at
		local settings, whole = sharing.settings(), name .. (o.is_folder(path) and "” and everything in it" or "”")
		local changes = sharings.may_change(settings, sharings.serialize_share_grant(path, can_change, can_change_settings), sharings.is_private(at))
		local own = handing.cookie_name .. tostring(handing) .. " " .. at .. (can_change and " change" or "") .. (can_change_settings and " settings" or "")
		if made_for ~= own then
			made_for = own
			view = connecting.new({ hosted_site = handing, create_custom_invitation_link = function() return handing:create_invitation_link(sharings.serialize_share_grant(path, can_change, can_change_settings), at) end, describe_access = function(device)
				local gives = device.granted_access or ""
				local its = sharings.path_from_share_grant(gives)
				if not its then return "Nothing" end
				local now = sharing.settings()
				return o.shown(its) .. (sharings.may_change(now, gives, device.is_connection_private) and (sharings.may_change_settings(now, gives, device.is_connection_private) and ", can view and change it and this computer's settings" or ", can view and change it") or sharings.wants_change(gives) and ", can only view it (connection not encrypted)" or ", can only view it")
			end, access_description = changes and ("The device can view and change “%s: save, add, rename, move and trash files."):format(whole) .. (can_change_settings and " What it changes in the appearance and the other settings of the page can apply on this computer too." or " Settings that it changes only apply to the device itself.") or ("The device can view “%s. It can't change anything but its own settings."):format(whole), copy_to_clipboard = function(text) o.windows:copy_text(text) end, timers = kept:get_timer_queue(), memory = o.memory })
		end
		return view
	end
	local function page()
		--: returns(things.Page)
		local look, settings = o.seen().sharing, sharing.settings()
		local place, bases = place_of(settings), sharing.bases(settings)
		local places, names = { sharings.HERE, sharings.NETWORK }, { [sharings.HERE] = "Only this computer", [sharings.NETWORK] = "Devices in the same network", [OTHER] = "As in the settings file: " .. table.concat(settings.listen, ", ") }
		--: is(places, List(String)); is(names, Names)
		if place == OTHER then places[3] = OTHER end
		local children = {
			{ discriminator = "heading", key = "title", style_rule = look.heading, text = "Share “" .. name .. "”" },
			{ discriminator = "text", key = "who", text = "Who can connect:" },
			{ discriminator = "one_of", key = "place", accessible_name = "Who can connect", style_rule = look.choice, item_source = source(places, names), selected_key = place, set_selected_key = function(to)
				if to ~= OTHER then change(function(own) return own.listen_addresses.create_change({ to }) end) end
			end },
		} --: is(children, List(things.PageElement))
		local function say(key, text)
			--: is(key, String); is(text, String)
			--: returns()
			children[#children + 1] = { discriminator = "text", key = key, style_rule = look.about, text = text }
		end
		if place == sharings.HERE then
			say("about place", #settings.addresses > 0 and "A proxy on this computer can let in others: " .. table.concat(settings.addresses, ", ")
				or "Other devices can connect through a proxy on this computer, such as “tailscale serve”, Caddy or SSH. Enter its URL in the settings file.")
		elseif place == sharings.NETWORK then
			say("about place", "Only devices with a link can connect. The connection isn't encrypted: others on the network can read along. The firewall must allow port " .. ("%d"):format(settings.port) .. ".")
		end
		local problem = trouble or sharing.problem()
		if problem then children[#children + 1] = { discriminator = "text", key = "problem", text = problem, live_region_politeness = "alert" } end
		local changed_layer_description = sharing.get_description_of_changed_layer()
		if changed_layer_description then children[#children + 1] = { discriminator = "text", key = "changed layer", text = "Changed in: " .. changed_layer_description, live_region_politeness = "status" } end
		local handing = sharing.handing()
		for i, one in ipairs(handing and handing.error_messages or {}) do children[#children + 1] = { discriminator = "text", key = "trouble " .. i, text = one } end
		children[#children + 1] = { discriminator = "group", key = "switch", style_rule = look.actions, children = {
			{ discriminator = "button", key = "on", style_rule = look.button, text = settings.is_on and "Turn off sharing" or "Turn on sharing", press = function() change(function(own) return own.enabled.create_change(not own.enabled.value) end) end },
			{ discriminator = "button", key = "settings", style_rule = look.button, text = "Settings file", press = o.open_settings },
		} }
		say("about on", settings.is_on and "Sharing stays on until you turn it off, also without windows and after a restart." or "Sharing is off: nobody can connect.")
		if sharing.is_preparing() then children[#children + 1] = { discriminator = "text", key = "preparing", text = "Preparing the web page… Up to a minute after an update.", live_region_politeness = "status" } end
		local own = view_now(bases)
		if own then
			children[#children + 1] = { discriminator = "text", key = "can", text = "What the next device can do:" }
			children[#children + 1] = { discriminator = "one_of", key = "change", accessible_name = "What the next device can do", style_rule = look.choice, item_source = source({ VIEW, CHANGE, CHANGE_WITH_SETTINGS }, { [VIEW] = "View", [CHANGE] = "View and change", [CHANGE_WITH_SETTINGS] = "View and change files and settings" }), selected_key = can_change_settings and CHANGE_WITH_SETTINGS or can_change and CHANGE or VIEW, set_selected_key = function(to)
				can_change, can_change_settings = to ~= VIEW, to == CHANGE_WITH_SETTINGS
				noted:record_change("sharing")
			end }
			if #bases > 1 or can_change then
				local kinds = {} --: is(kinds, Names)
				for _, one in ipairs(bases) do kinds[one] = one .. (one:sub(1, 6) == "https:" and " (encrypted)" or sharings.is_private(one) and " (this computer only)" or " (not encrypted)") end
				children[#children + 1] = { discriminator = "text", key = "which", text = "URL in the link:" }
				children[#children + 1] = { discriminator = "one_of", key = "base", accessible_name = "URL in the link", style_rule = look.choice, item_source = source(bases, kinds), selected_key = base, set_selected_key = function(to)
					base = to
					noted:record_change("sharing")
				end }
			end
			if can_change then
				local function warn(key, text)
					--: is(key, String); is(text, String)
					--: returns()
					children[#children + 1] = { discriminator = "text", key = key, text = text, live_region_politeness = "alert" }
				end
				if o.has_home(path) then warn("home", "Warning: this contains your whole home folder. The device can change your scripts and settings files, so it can run anything on this computer and read everything in your account.")
				elseif o.is_folder(path) then warn("scripts", "If it contains scripts or settings files, the device can change what this computer runs.") end
				if not sharings.is_private(base or "") then
					if settings.changes_without_encryption then warn("open", "This URL isn't encrypted: others on the network can read along, take over the device's access and change these files. You have allowed changes.")
					else warn("open", "This URL isn't encrypted: others on the network can read along. A device that uses this link can only view the files.") end
				end
				if not sharings.is_private(base or "") or settings.changes_without_encryption then
					children[#children + 1] = { discriminator = "group", key = "open or not", style_rule = look.actions, children = { { discriminator = "button", key = "allow", style_rule = look.button, text = settings.changes_without_encryption and "Don't allow changes without encryption" or "Allow changes without encryption", press = function()
						change(function(own) return own.allow_changes_without_encryption.create_change(not own.allow_changes_without_encryption.value) end)
					end } } }
				end
				local has_https = false
				for _, one in ipairs(bases) do has_https = has_https or one:sub(1, 6) == "https:" end
				if not has_https then say("about https", "For an encrypted URL, run an HTTPS proxy on this computer, such as “tailscale serve” or Caddy, and enter its URL in the settings file.") end
				say("about versions", settings.keeps_versions and "When a device saves over a file, the previous version goes to the trash." or "When a device saves over a file, the previous version is lost.")
				children[#children + 1] = { discriminator = "group", key = "versions", style_rule = look.actions, children = { { discriminator = "button", key = "keep", style_rule = look.button, text = settings.keeps_versions and "Don't keep previous versions" or "Keep previous versions", press = function()
					change(function(own) return own.keep_previous_versions.create_change(not own.keep_previous_versions.value) end)
				end } } }
			end
			children[#children + 1] = { discriminator = "group", key = "connecting", style_rule = look.everything, children = own:create_elements(look) }
		end
		return { title = "Share “" .. name .. "”", style_sheet = look, header_elements = {}, main_element = { discriminator = "group", key = "all", style_rule = look.everything, children = children } }
	end
	local function finish()
		--: returns()
		if opened and not is_over then opened.close() end
		is_over = true
	end
	local window, why = o.windows:open_window({ title = "Share “" .. name .. "”", user_preferences = o.person, ui_state = kept, is_undecorated = true, prefers_floating = true, compute_size = function() return WIDE, HIGH end, min_width = 320, min_height = 240,
		wrap_in_border = window_borders.create_border_wrapper(function()
			local seen = o.seen()
			return seen.line, seen.corner_radii_px.window
		end), wrap_in_frame = function(root) return root end, on_focus_lost = function() end, log = o.log, create_root_element = shown.new({ user_preferences = o.person, ui_state = kept, get_page = page, find_picture = function(which) return view and view:find_image(which) end }),
		create_extension = function()
			return { handle_event = function(e)
				if e.discriminator ~= "key" then return false end
				local pressed = bindings.input_from_key_event({ key_name = e.key_name, text = e.text, is_shift_pressed = e.is_shift_pressed, is_ctrl_pressed = e.is_ctrl_pressed, is_alt_pressed = e.is_alt_pressed, is_super_pressed = e.is_super_pressed, is_repeat = e.is_repeat or false, time_ms = e.time_ms })
				return pressed ~= nil and bindings.run_bound_command(o.bindings, { ["palette close"] = bindings.command_from_function(finish) }, "palette", pressed, true, { pointer_x = nil, pointer_y = nil, is_button_pressed = false, control_id = nil })
			end, on_unhandled_event = function() end, draw_if_changed = function() end, is_drawn = function() return true end, get_ms_until_next_event = function() return nil end, close = function() end, get_focused_text_field = function() return nil, 0, 0, nil end }
		end, on_closed = function() is_over = true end })
	if not window then return why or "there is no window" end
	opened = window
	return nil
end

return M
