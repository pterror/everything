-- Reads and sets the positions of the program's windows in sway over its IPC socket (sway-ipc(7)), because Wayland can't do that. This only
-- requests the tree, which contains the outputs, workspaces and windows of all programs, and only sends commands for the windows of this
-- program.
--
-- To hide the program's windows, this moves them into sway's scratchpad. Until they are shown again, read_state returns their state from
-- before. A floating window is restored as it was. A tiled window is restored to its workspace beside the container that it was beside,
-- with its share of a horizontal or vertical split. A container that only held windows of this program is gone by then, so it's created
-- again with its layout. Windows that the user has put into the scratchpad stay there.
local display_lists = require("draw.display_list")
local json = require("web.json")
local saved_positions = require("window.saved_position")
local values = require("web.json_validation")
local window_positions = require("wayland.window_positions")

local M = {}

--: local DesktopState = window_positions.DesktopState
--: local DesktopWindowState = window_positions.DesktopWindowState
--: local Json = json.Json
--: local LogicalRect = display_lists.LogicalRect
-- Receives a message type, a payload, and a callback that is called once, with nil if there was no answer.
--: SwayRequestFunction = Function({ Number, String, Function({ Optional(String) }, {}) }, {})
-- process_id: This program's.
--: SwayOptions = { send_request = SwayRequestFunction, process_id = Number, log = Function({ String }, {}) }
--: is_data_type(SwayOptions)
-- The position of a container in its parent.
-- outer_rect: With sway's border, as sway's commands use it.
-- previous_id, next_id: The containers beside it. nil if it's floating.
-- parent_layout: As in sway-ipc(7), or "" if it's floating.
--: ContainerPosition = {
--:   outer_rect = LogicalRect, previous_id = Optional(String), next_id = Optional(String), parent_layout = String,
--: }
--: TiledContainer = {
--:   id = String, outer_rect = LogicalRect, previous_id = Optional(String), next_id = Optional(String), parent_layout = String,
--: }
--: extends(TiledContainer, ContainerPosition)
-- ancestors: The containers that the window is in, without the workspace, from the inside out.
-- is_from_scratchpad: Whether it's shown from the scratchpad, which it still belongs to.
--: SwayWindowPosition = {
--:   outer_rect = LogicalRect, previous_id = Optional(String), next_id = Optional(String), parent_layout = String,
--:   ancestors = List(TiledContainer), is_from_scratchpad = Boolean,
--: }
--: extends(SwayWindowPosition, ContainerPosition)
-- The state of a window before it was hidden.
--: HiddenSwayWindow = { window = DesktopWindowState, position_in_tree = SwayWindowPosition }
-- position_by_window_id, container_ids: Without what is in the scratchpad.
-- recent_window_ids: The one that was used last is first.
--: SwayTreeLayout = {
--:   position_by_window_id = Map(String, SwayWindowPosition), container_ids = Set(String), recent_window_ids = List(String),
--: }

local RUN_COMMAND, GET_TREE = 0, 4
-- The workspace of windows in the scratchpad (sway/tree/root.c).
local SCRATCHPAD_WORKSPACE = "__i3_scratch"
-- This is only set within a message. "move container to mark" is sway's only command that puts a container beside another.
local TARGET_MARK = "pdog_back"
-- The commands that put a container into a new one with this layout.
local SPLIT_COMMANDS = { splith = "splith", splitv = "splitv", tabbed = "splith, layout tabbed", stacked = "splith, layout stacking" }
--: is(SPLIT_COMMANDS, Map(String, String))

local function parse_id(node)
	--: is(node, Optional(Json))
	--: returns(String)
	return ("%d"):format(values.expect_number(values.expect_fields(node).id))
end

local function parse_rect(value)
	--: is(value, Optional(Json))
	--: returns(LogicalRect)
	local fields = values.expect_fields(value)
	return { x = values.expect_number(fields.x), y = values.expect_number(fields.y), width = values.expect_number(fields.width),
		height = values.expect_number(fields.height) }
end

-- Returns the name in quotes, or nil if it can't be written in a command.
local function quote_name(name)
	--: is(name, Optional(String))
	--: returns(Optional(String))
	return name and not name:find('["\\%c]') and '"' .. name .. '"' or nil
end

-- Returns "" if all commands of a message succeeded, or else the first error message. Raises an error if the answer is invalid.
local function find_command_error(answer)
	--: is(answer, Json)
	--: returns(String)
	for _, command_result in ipairs(values.expect_items(answer)) do
		local fields = values.expect_fields(command_result)
		if fields.success ~= true then return tostring(fields.error or "it failed") end
	end
	return ""
end

-- Parses the parts of the tree that DesktopState doesn't contain, and that are needed to hide windows and to restore them.
local function parse_tree_layout(tree)
	--: is(tree, Json)
	--: returns(SwayTreeLayout)
	local layout = { position_by_window_id = {}, container_ids = {}, recent_window_ids = {} } --: is(layout, SwayTreeLayout)
	-- ancestors: The containers that the children of the node are in, from the inside out.
	local function add_children(node, is_outside_scratchpad, ancestors)
		--: is(node, Json); is(is_outside_scratchpad, Boolean); is(ancestors, List(TiledContainer))
		--: returns()
		local node_fields = values.expect_fields(node)
		local tiled_children = values.expect_items(node_fields.nodes)
		if is_outside_scratchpad then layout.container_ids[parse_id(node)] = true end
		local child_by_id, ancestors_by_child_id = {}, {}
		--: is(child_by_id, Map(String, Json)); is(ancestors_by_child_id, Map(String, List(TiledContainer)))
		for i, child in ipairs(tiled_children) do
			local id, child_fields = parse_id(child), values.expect_fields(child)
			local previous, next_child = tiled_children[i - 1], tiled_children[i + 1]
			-- "resize set" includes the title bar of a tiled container, but `rect` doesn't.
			local outer_rect, title_bar = parse_rect(child_fields.rect), parse_rect(child_fields.deco_rect)
			outer_rect.height = outer_rect.height + title_bar.height
			local container = { id = id, outer_rect = outer_rect, previous_id = previous and parse_id(previous) or nil,
				next_id = next_child and parse_id(next_child) or nil, parent_layout = values.expect_text(node_fields.layout) }
			--: is(container, TiledContainer)
			child_by_id[id] = child
			if type(child_fields.pid) == "number" then
				if is_outside_scratchpad then
					layout.position_by_window_id[id] = { outer_rect = outer_rect, previous_id = container.previous_id, next_id = container.next_id,
						parent_layout = container.parent_layout, ancestors = ancestors, is_from_scratchpad = false }
				end
			elseif child_fields.type == "con" then
				local child_ancestors = { container } --: is(child_ancestors, List(TiledContainer))
				for _, ancestor in ipairs(ancestors) do child_ancestors[#child_ancestors + 1] = ancestor end
				ancestors_by_child_id[id] = child_ancestors
			end
		end
		for _, child in ipairs(values.expect_items(node_fields.floating_nodes)) do
			local id, child_fields = parse_id(child), values.expect_fields(child)
			child_by_id[id] = child
			if is_outside_scratchpad and type(child_fields.pid) == "number" then
				local scratchpad_state = child_fields.scratchpad_state
				layout.position_by_window_id[id] = { outer_rect = parse_rect(child_fields.rect), previous_id = nil, next_id = nil, parent_layout = "",
					ancestors = {}, is_from_scratchpad = type(scratchpad_state) == "string" and scratchpad_state ~= "none" }
			end
		end
		-- `focus` contains the ids of the children. The one that was used last is first.
		for _, focused_id in ipairs(values.expect_items(node_fields.focus)) do
			local id = ("%d"):format(values.expect_number(focused_id))
			local child = child_by_id[id]
			if child then
				local child_fields = values.expect_fields(child)
				if type(child_fields.pid) == "number" then layout.recent_window_ids[#layout.recent_window_ids + 1] = id end
				add_children(child, is_outside_scratchpad and child_fields.name ~= SCRATCHPAD_WORKSPACE, ancestors_by_child_id[id] or {})
			end
		end
	end
	add_children(tree, true, {})
	return layout
end

function M.create_desktop_adapter(options)
	--: is(options, SwayOptions)
	--: returns(window_positions.DesktopAdapter)
	local logged_messages = {} --: is(logged_messages, Set(String))
	local function log_once(message)
		--: is(message, String)
		--: returns()
		if logged_messages[message] then return end
		logged_messages[message] = true
		options.log("sway: " .. message)
	end

	-- callback receives nil if there is no valid answer.
	local function send_request(message_type, payload, callback)
		--: is(message_type, Number); is(payload, String); is(callback, Function({ Optional(Json) }, {}))
		--: returns()
		options.send_request(message_type, payload, function(answer)
			--: is(answer, Optional(String))
			callback(answer and json.is_utf8(answer) and json.parse(answer) or nil)
		end)
	end

	-- These are from the last tree.
	local focused_container_id, focused_workspace, visible_workspace_by_screen = nil, nil, {}
	--: is(focused_container_id, Optional(Number)); is(focused_workspace, Optional(String))
	--: is(visible_workspace_by_screen, Map(String, String))
	-- The windows that are hidden now, in the order in which they are restored: tiled ones in the order of the tree, then floating ones from
	-- back to front. nil: They aren't hidden.
	local hidden_windows, last_used_window_id = nil, nil
	--: is(hidden_windows, Optional(List(HiddenSwayWindow))); is(last_used_window_id, Optional(String))

	-- Adds the windows of a node and its descendants from back to front, and fullscreen ones to fullscreen_windows.
	-- screen_name: nil: The node is in the scratchpad.
	local function add_windows(node, screen_name, workspace, windows, fullscreen_windows)
		--: is(node, Json); is(screen_name, Optional(String)); is(workspace, String); is(windows, List(DesktopWindowState))
		--: is(fullscreen_windows, List(DesktopWindowState))
		--: returns()
		local fields = values.expect_fields(node)
		if fields.focused == true then focused_container_id, focused_workspace = values.expect_number(fields.id), workspace end
		local node_type = values.expect_text(fields.type)
		-- Only views have a pid.
		if type(fields.pid) == "number" and (node_type == "con" or node_type == "floating_con") then
			-- `rect` includes the border, and `window_rect` is relative to it.
			local outer_rect, inner_rect, is_fullscreen, tag = parse_rect(fields.rect), parse_rect(fields.window_rect), fields.fullscreen_mode ~= 0,
				fields.tag
			local window = { id = ("%d"):format(values.expect_number(fields.id)), title = type(fields.name) == "string" and fields.name or "",
				tag = type(tag) == "string" and tag or nil, is_own = fields.pid == options.process_id, is_visible = fields.visible == true,
				x = outer_rect.x + inner_rect.x, y = outer_rect.y + inner_rect.y, width = inner_rect.width, height = inner_rect.height,
				screen_name = screen_name, workspace = workspace, is_floating = node_type == "floating_con", is_sticky = fields.sticky == true,
				is_maximized_or_fullscreen = is_fullscreen }
			--: is(window, DesktopWindowState)
			local destination = is_fullscreen and fullscreen_windows or windows
			destination[#destination + 1] = window
		end
		for _, children in ipairs({ fields.nodes, fields.floating_nodes }) do
			for _, child in ipairs(values.expect_items(children)) do add_windows(child, screen_name, workspace, windows, fullscreen_windows) end
		end
	end

	local function parse_desktop_state(tree)
		--: is(tree, Json)
		--: returns(DesktopState)
		focused_container_id, focused_workspace, visible_workspace_by_screen = nil, nil, {}
		local screen_name_by_workspace = {} --: is(screen_name_by_workspace, Map(String, String))
		-- The scratchpad counts as visible, because the user has put the window there deliberately and knows where it is.
		local state = { screens = {}, screen_name_by_workspace = nil, visible_workspaces = { [SCRATCHPAD_WORKSPACE] = true }, windows = {} }
		--: is(state, DesktopState)
		for _, output in ipairs(values.expect_items(values.expect_fields(tree).nodes)) do
			local fields = values.expect_fields(output)
			local name, rect = values.expect_text(fields.name), parse_rect(fields.rect)
			local visible_workspace = type(fields.current_workspace) == "string" and fields.current_workspace or ""
			-- "__i3" contains the scratchpad and isn't a screen.
			local is_screen, work_area, previous_focused_workspace = fields.active == true, rect, focused_workspace
			for _, workspace_node in ipairs(values.expect_items(fields.nodes)) do
				local workspace_fields, fullscreen_windows = values.expect_fields(workspace_node), {}
				--: is(fullscreen_windows, List(DesktopWindowState))
				local workspace = values.expect_text(workspace_fields.name)
				if is_screen then
					screen_name_by_workspace[workspace] = name
					if workspace == visible_workspace then
						state.visible_workspaces[workspace], visible_workspace_by_screen[name] = true, workspace
						work_area = parse_rect(workspace_fields.rect)
					end
				end
				add_windows(workspace_node, is_screen and name or nil, workspace, state.windows, fullscreen_windows)
				for _, window in ipairs(fullscreen_windows) do state.windows[#state.windows + 1] = window end
			end
			if is_screen then
				local monitor_description = values.expect_text(fields.make) .. " " .. values.expect_text(fields.model) .. " "
					.. values.expect_text(fields.serial)
				state.screens[#state.screens + 1] = { name = name,
					monitor_description = monitor_description:find("^Unknown") and "" or monitor_description, x = rect.x, y = rect.y, width = rect.width,
					height = rect.height, work_area = work_area, is_active = focused_workspace ~= previous_focused_workspace }
			end
		end
		state.screen_name_by_workspace = screen_name_by_workspace
		-- Hidden windows have the position that they return to.
		for _, hidden_window in ipairs(hidden_windows or {}) do
			local old = hidden_window.window
			for i, window in ipairs(state.windows) do
				if window.id == old.id and window.workspace == SCRATCHPAD_WORKSPACE then
					state.windows[i] = { id = old.id, title = window.title, tag = window.tag, is_own = true, is_visible = false, x = old.x, y = old.y,
						width = old.width, height = old.height, screen_name = old.screen_name, workspace = old.workspace, is_floating = old.is_floating,
						is_sticky = old.is_sticky, is_maximized_or_fullscreen = old.is_maximized_or_fullscreen }
				end
			end
		end
		return state
	end

	local function read_state(callback)
		--: is(callback, Function({ Optional(DesktopState) }, {}))
		--: returns()
		send_request(GET_TREE, "", function(tree)
			--: is(tree, Optional(Json))
			local is_valid, state = pcall(function() return tree ~= nil and parse_desktop_state(tree) or nil end)
			state = is_valid and state or nil
			if not state then log_once("its windows can't be read") end
			callback(state)
		end)
	end

	local function change_window(window, change, on_done)
		--: is(window, DesktopWindowState); is(change, window_positions.WindowChange); is(on_done, Function({}, {}))
		--: returns()
		-- following_commands: Those that aren't for this window.
		local window_commands, following_commands, workspace, box, screen = {}, {}, change.workspace, change.box, change.screen
		--: is(window_commands, List(String)); is(following_commands, List(String))
		local function add(command)
			--: is(command, String)
			--: returns()
			window_commands[#window_commands + 1] = command
		end
		if change.is_floating ~= nil and change.is_floating ~= window.is_floating then
			add("floating " .. (change.is_floating and "enable" or "disable"))
		end
		-- This comes before the workspace, because moving a floating window also moves it to the workspace that is visible at the new position.
		if box then
			add(("resize set width %d px height %d px, move absolute position %d px %d px"):format(box.width, box.height, box.x, box.y))
		end
		local quoted_workspace = quote_name(workspace)
		if workspace == SCRATCHPAD_WORKSPACE then
			add("move scratchpad")
		elseif quoted_workspace then
			add("move --no-auto-back-and-forth container to workspace " .. quoted_workspace)
			-- sway has created the new workspace on the focused output, and only this window is on it. Moving the workspace to another output makes
			-- it visible and focuses it, so this is reverted afterwards.
			if change.is_new_workspace and screen and not screen.is_active then
				add('move workspace to output "' .. screen.name .. '"')
				-- sway deletes an empty workspace once it isn't visible. This command creates it again on the focused output, which is the same one.
				for _, name in ipairs({ visible_workspace_by_screen[screen.name] or false, focused_workspace or false }) do
					local quoted_name = name and quote_name(name)
					if quoted_name then following_commands[#following_commands + 1] = "workspace --no-auto-back-and-forth " .. quoted_name end
				end
				local focused_id = focused_container_id and ("%d"):format(focused_container_id) or window.id
				if focused_id ~= window.id then following_commands[#following_commands + 1] = "[con_id=" .. focused_id .. "] focus" end
			end
		end
		if change.is_sticky and not window.is_sticky then add("sticky enable") end
		if #window_commands == 0 then return on_done() end
		local message = "[con_id=" .. window.id .. "] " .. table.concat(window_commands, ", ")
			.. (#following_commands > 0 and "; " .. table.concat(following_commands, "; ") or "")
		send_request(RUN_COMMAND, message, function(answer)
			--: is(answer, Optional(Json))
			if answer == nil then
				log_once("a window can't be moved: no answer")
				return on_done()
			end
			local is_valid, error_message = pcall(function() return find_command_error(answer) end)
			if not is_valid then error_message = "no answer" end
			if error_message ~= "" then log_once("a window can't be moved: " .. error_message) end
			on_done()
		end)
	end

	-- Adds the commands that make each output show the workspace that it showed in the last tree, and focus the same output. An output
	-- switches to another workspace when a window is moved into the scratchpad, is moved from there to another workspace, or becomes
	-- fullscreen. If these commands are in the same message, the user doesn't see that. sway deletes an empty workspace that isn't visible,
	-- and "workspace" creates it again on the focused output.
	local function add_commands_to_restore_workspaces(commands, state)
		--: is(commands, List(String)); is(state, DesktopState)
		--: returns()
		local active_output = nil --: is(active_output, Optional(String))
		for _, screen in ipairs(state.screens) do
			local output, workspace = quote_name(screen.name), quote_name(visible_workspace_by_screen[screen.name])
			if output and workspace then
				commands[#commands + 1] = "focus output " .. output .. "; workspace --no-auto-back-and-forth " .. workspace
			end
			if screen.is_active then active_output = quote_name(screen.name) end
		end
		if active_output then commands[#commands + 1] = "focus output " .. active_output end
	end

	-- state, layout: From the same tree.
	local function create_restore_message(windows_to_restore, state, layout)
		--: is(windows_to_restore, List(HiddenSwayWindow)); is(state, DesktopState); is(layout, SwayTreeLayout)
		--: returns(String)
		local commands, resize_commands, created_workspaces, restored_window_ids = {}, {}, {}, {}
		--: is(commands, List(String)); is(resize_commands, List(String)); is(created_workspaces, Set(String))
		--: is(restored_window_ids, Set(String))
		-- These are former containers that don't exist any more.
		local recreated_container_ids, resized_container_ids = {}, {}
		--: is(recreated_container_ids, Set(String)); is(resized_container_ids, Set(String))
		local function exists(id)
			--: is(id, Optional(String))
			--: returns(Boolean)
			return id ~= nil and (restored_window_ids[id] or layout.container_ids[id]) == true
		end
		-- sway moves a container into the marked one if that has children, and after it if that is a window. Swapping the two puts it before.
		local function add_move_beside(window_criterion, target_id, is_before)
			--: is(window_criterion, String); is(target_id, String); is(is_before, Boolean)
			--: returns()
			commands[#commands + 1] = ("[con_id=%s] mark --add %s; %smove container to mark %s%s; [con_id=%s] unmark %s"):format(target_id,
				TARGET_MARK, window_criterion, TARGET_MARK, is_before and ", swap container with con_id " .. target_id or "", target_id, TARGET_MARK)
		end
		local function add_resize(window_criterion, parent_layout, outer_rect)
			--: is(window_criterion, String); is(parent_layout, String); is(outer_rect, LogicalRect)
			--: returns()
			if parent_layout == "splith" then
				resize_commands[#resize_commands + 1] = ("%sresize set width %d px"):format(window_criterion, outer_rect.width)
			elseif parent_layout == "splitv" then
				resize_commands[#resize_commands + 1] = ("%sresize set height %d px"):format(window_criterion, outer_rect.height)
			end
		end
		local active_screen_name = nil --: is(active_screen_name, Optional(String))
		for _, screen in ipairs(state.screens) do
			if screen.is_active then active_screen_name = screen.name end
		end
		local screen_name_by_workspace = state.screen_name_by_workspace or {}
		for _, hidden_window in ipairs(windows_to_restore) do
			local window, position_in_tree = hidden_window.window, hidden_window.position_in_tree
			local outer_rect, ancestors = position_in_tree.outer_rect, position_in_tree.ancestors
			local window_criterion = "[con_id=" .. window.id .. "] "
			local workspace, screen_name = window.workspace, window.screen_name
			-- If the name of the workspace can't be written in a command, the window comes back on the current one.
			local move_to_workspace = "move --no-auto-back-and-forth container to workspace " .. (quote_name(workspace) or "current")
			local window_commands = { move_to_workspace } --: is(window_commands, List(String))
			local output = quote_name(screen_name)
			-- sway has deleted the workspace if it was empty and not visible. It creates it again on the focused output.
			if workspace and screen_name and output and quote_name(workspace) and not screen_name_by_workspace[workspace]
				and not created_workspaces[workspace] and screen_name ~= active_screen_name then
				created_workspaces[workspace] = true
				for _, screen in ipairs(state.screens) do
					if screen.name == screen_name then window_commands[#window_commands + 1] = "move workspace to output " .. output end
				end
			end
			if not window.is_floating then
				window_commands[#window_commands + 1] = "floating disable"
				commands[#commands + 1] = window_criterion .. table.concat(window_commands, ", ")
				local previous_id, next_id, parent = position_in_tree.previous_id, position_in_tree.next_id, ancestors[1]
				if previous_id and exists(previous_id) then
					local split_command = parent and SPLIT_COMMANDS[position_in_tree.parent_layout]
					-- If the container of both windows is gone, the one that is already restored gets a new container.
					if parent and split_command and restored_window_ids[previous_id] and not layout.container_ids[parent.id]
						and not recreated_container_ids[parent.id] then
						recreated_container_ids[parent.id] = true
						commands[#commands + 1] = "[con_id=" .. previous_id .. "] " .. split_command
					end
					add_move_beside(window_criterion, previous_id, false)
				elseif next_id and exists(next_id) then
					add_move_beside(window_criterion, next_id, true)
				else
					-- Both neighbors are gone. The window goes into the innermost container that still exists, or beside a neighbor of a container that
					-- is gone.
					for _, ancestor in ipairs(ancestors) do
						local ancestor_previous_id, ancestor_next_id = ancestor.previous_id, ancestor.next_id
						if layout.container_ids[ancestor.id] then
							add_move_beside(window_criterion, ancestor.id, false)
							break
						elseif ancestor_previous_id and exists(ancestor_previous_id) then
							add_move_beside(window_criterion, ancestor_previous_id, false)
							break
						elseif ancestor_next_id and exists(ancestor_next_id) then
							add_move_beside(window_criterion, ancestor_next_id, true)
							break
						end
					end
				end
				-- Restore the share of the split for the window and for each container that is created again. In a tabbed or stacked container, the
				-- same command would resize that container.
				for _, ancestor in ipairs(ancestors) do
					if not layout.container_ids[ancestor.id] and not resized_container_ids[ancestor.id] then
						resized_container_ids[ancestor.id] = true
						add_resize(window_criterion, ancestor.parent_layout, ancestor.outer_rect)
					end
				end
				if not window.is_maximized_or_fullscreen then add_resize(window_criterion, position_in_tree.parent_layout, outer_rect) end
			else
				-- Only tiling a window removes it from the scratchpad. Otherwise, the user's next "scratchpad show" would hide it again.
				if not position_in_tree.is_from_scratchpad then window_commands[#window_commands + 1] = "floating disable, floating enable" end
				-- Moving the window also moves it to the workspace that is visible at the new position, so this moves it to its workspace again.
				if not window.is_maximized_or_fullscreen then
					window_commands[#window_commands + 1] = ("resize set width %d px height %d px, move absolute position %d px %d px, %s"):format(
						outer_rect.width, outer_rect.height, outer_rect.x, outer_rect.y, move_to_workspace)
				end
				if window.is_sticky then window_commands[#window_commands + 1] = "sticky enable" end
				commands[#commands + 1] = window_criterion .. table.concat(window_commands, ", ")
			end
			if window.is_maximized_or_fullscreen then commands[#commands + 1] = window_criterion .. "fullscreen enable" end
			restored_window_ids[window.id] = true
		end
		for _, command in ipairs(resize_commands) do commands[#commands + 1] = command end
		add_commands_to_restore_workspaces(commands, state)
		-- Focus the window that was used last, unless sway would switch workspaces for that. Otherwise, keep the focus where it was.
		local has_focused = false
		for _, hidden_window in ipairs(windows_to_restore) do
			local workspace = hidden_window.window.workspace
			if hidden_window.window.id == last_used_window_id and workspace and state.visible_workspaces[workspace] then
				commands[#commands + 1] = "[con_id=" .. hidden_window.window.id .. "] focus"
				has_focused = true
			end
		end
		local focused_id = focused_container_id and ("%d"):format(focused_container_id)
		if not has_focused and focused_id and layout.position_by_window_id[focused_id] then
			commands[#commands + 1] = "[con_id=" .. focused_id .. "] focus"
		end
		return table.concat(commands, "; ")
	end

	-- Returns the error message of the first command of a message that failed, or nil if all succeeded.
	local function get_error_message(answer)
		--: is(answer, Optional(Json))
		--: returns(Optional(String))
		if answer == nil then return "no answer" end
		local is_valid, error_message = pcall(function() return find_command_error(answer) end)
		error_message = is_valid and error_message or "unreadable answer"
		return error_message ~= "" and error_message or nil
	end

	local function restore_windows(windows_to_restore, state, layout, callback)
		--: is(windows_to_restore, List(HiddenSwayWindow)); is(state, DesktopState); is(layout, SwayTreeLayout)
		--: is(callback, Function({ Boolean }, {}))
		--: returns()
		-- Leave out the windows that were closed meanwhile, or that the user has taken out of the scratchpad.
		local remaining_windows = {} --: is(remaining_windows, List(HiddenSwayWindow))
		for _, hidden_window in ipairs(windows_to_restore) do
			for _, window in ipairs(state.windows) do
				if window.id == hidden_window.window.id and not layout.position_by_window_id[window.id] then
					remaining_windows[#remaining_windows + 1] = hidden_window
				end
			end
		end
		if #remaining_windows == 0 then
			return callback(true)
		end
		send_request(RUN_COMMAND, create_restore_message(remaining_windows, state, layout), function(answer)
			--: is(answer, Optional(Json))
			if answer == nil then return callback(false) end
			-- The windows are visible again even if a later command failed, such as one for the size.
			local error_message = get_error_message(answer)
			if error_message then log_once("a window didn't come back as it was: " .. error_message) end
			callback(true)
		end)
	end

	local function hide_windows(state, layout, callback)
		--: is(state, DesktopState); is(layout, SwayTreeLayout); is(callback, Function({ Boolean }, {}))
		--: returns()
		local windows_to_hide, floating_windows, commands = {}, {}, {}
		--: is(windows_to_hide, List(HiddenSwayWindow)); is(floating_windows, List(HiddenSwayWindow)); is(commands, List(String))
		for _, window in ipairs(state.windows) do
			local position_in_tree = window.is_own and layout.position_by_window_id[window.id] or nil
			if position_in_tree then
				local destination = window.is_floating and floating_windows or windows_to_hide
				destination[#destination + 1] = { window = window, position_in_tree = position_in_tree }
				commands[#commands + 1] = "[con_id=" .. window.id .. "] move scratchpad"
			end
		end
		for _, floating_window in ipairs(floating_windows) do windows_to_hide[#windows_to_hide + 1] = floating_window end
		if #windows_to_hide == 0 then
			hidden_windows, last_used_window_id = windows_to_hide, nil
			return callback(true)
		end
		local most_recent_id = nil --: is(most_recent_id, Optional(String))
		for _, id in ipairs(layout.recent_window_ids) do
			for _, hidden_window in ipairs(windows_to_hide) do
				if not most_recent_id and hidden_window.window.id == id then most_recent_id = id end
			end
		end
		add_commands_to_restore_workspaces(commands, state)
		send_request(RUN_COMMAND, table.concat(commands, "; "), function(answer)
			--: is(answer, Optional(Json))
			local error_message = get_error_message(answer)
			if error_message then log_once("windows can't be hidden: " .. error_message) end
			-- If only some of them were hidden, those have to be restored later, too.
			if answer ~= nil then hidden_windows, last_used_window_id = windows_to_hide, most_recent_id end
			callback(error_message == nil)
		end)
	end

	-- callback(nil, nil): The tree can't be read.
	local function read_desktop_state_and_layout(callback)
		--: is(callback, Function({ Optional(DesktopState), Optional(SwayTreeLayout) }, {}))
		--: returns()
		send_request(GET_TREE, "", function(tree)
			--: is(tree, Optional(Json))
			if tree ~= nil then
				local is_state_valid, state = pcall(function() return parse_desktop_state(tree) end)
				local is_layout_valid, layout = pcall(function() return parse_tree_layout(tree) end)
				if is_state_valid and is_layout_valid then return callback(state, layout) end
			end
			log_once("its windows can't be read")
			callback(nil, nil)
		end)
	end

	local function set_windows_hidden(is_hidden, callback)
		--: is(is_hidden, Boolean); is(callback, Function({ Boolean }, {}))
		--: returns()
		if is_hidden == (hidden_windows ~= nil) then return callback(true) end
		read_desktop_state_and_layout(function(state, layout)
			--: is(state, Optional(DesktopState)); is(layout, Optional(SwayTreeLayout))
			if not state or not layout then return callback(false) end
			local windows_to_restore = hidden_windows
			if not windows_to_restore then return hide_windows(state, layout, callback) end
			restore_windows(windows_to_restore, state, layout, function(has_succeeded)
				if has_succeeded then hidden_windows = nil end
				callback(has_succeeded)
			end)
		end)
	end

	-- A window that is hidden comes back to where it was first, and the other hidden ones stay hidden. sway's "focus" alone would show it
	-- floating on the current workspace.
	local function focus_window(window_id)
		--: is(window_id, String)
		--: returns()
		local function give_keyboard_to_window()
			--: returns()
			send_request(RUN_COMMAND, "[con_id=" .. window_id .. "] focus", function() end)
		end
		local windows_still_hidden = hidden_windows
		for index, hidden_window in ipairs(windows_still_hidden or {}) do
			if windows_still_hidden and hidden_window.window.id == window_id then
				table.remove(windows_still_hidden, index)
				return read_desktop_state_and_layout(function(state, layout)
					--: is(state, Optional(DesktopState)); is(layout, Optional(SwayTreeLayout))
					local function put_window_back_into_hidden_windows()
						--: returns()
						windows_still_hidden[#windows_still_hidden + 1] = hidden_window
					end
					if not state or not layout then return put_window_back_into_hidden_windows() end
					restore_windows({ hidden_window }, state, layout, function(has_succeeded)
						if has_succeeded then give_keyboard_to_window() else put_window_back_into_hidden_windows() end
					end)
				end)
			end
		end
		give_keyboard_to_window()
	end

	return { name = "sway", has_press_relative_pointer_positions = true, has_popups_above_pinned_windows = true,
		has_popups_above_all_windows = true, set_windows_hidden = set_windows_hidden, read_state = read_state, change_window = change_window,
		focus_window = focus_window }
end

return M
