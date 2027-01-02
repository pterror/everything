-- Reads the windows of all programs from the answers of compositors to their IPC.
local json = require("web.json")
local values = require("web.json_validation")

local M = {}

--: local Json = json.Json
-- process_id: Of the program that the window belongs to.
-- application_id: Wayland's app_id, or the class of an X11 window.
--: WindowIdentity = { title = String, process_id = Optional(Number), application_id = Optional(String) }

-- How often whoever shows titles asks for them again (ms): nothing tells when they change.
M.WINDOW_TITLE_POLLING_INTERVAL_MS = 2000

function M.have_same_window_identities(window_identities, other_window_identities)
	--: is(window_identities, List(WindowIdentity)); is(other_window_identities, List(WindowIdentity))
	--: returns(Boolean)
	if #window_identities ~= #other_window_identities then return false end
	for i, window_identity in ipairs(window_identities) do
		local other_window_identity = other_window_identities[i]
		if not other_window_identity or window_identity.title ~= other_window_identity.title or window_identity.process_id ~= other_window_identity.process_id
			or window_identity.application_id ~= other_window_identity.application_id then return false end
	end
	return true
end

-- tree_json: The answer to GET_TREE, as in sway-ipc(7).
function M.parse_sway_tree(tree_json)
	--: is(tree_json, String)
	--: returns(List(WindowIdentity))
	local windows = {} --: is(windows, List(WindowIdentity))
	local function collect_windows(node)
		--: is(node, Optional(Json))
		--: returns()
		if type(node) ~= "table" or node.discriminator ~= "object" then return end
		local fields = node.fields
		local process_id, title, app_id, node_type = fields.pid, fields.name, fields.app_id, fields.type
		-- Only views have a pid.
		if type(process_id) == "number" and type(title) == "string" and (node_type == "con" or node_type == "floating_con") then
			local properties = fields.window_properties
			local class = type(properties) == "table" and properties.discriminator == "object" and properties.fields.class or nil
			windows[#windows + 1] = { title = title, process_id = process_id,
				application_id = type(app_id) == "string" and app_id or type(class) == "string" and class or nil }
		end
		for _, children in ipairs({ fields.nodes, fields.floating_nodes }) do
			if values.is_list(children) then
				for _, child in ipairs(values.expect_items(children)) do collect_windows(child) end
			end
		end
	end
	collect_windows(json.parse_surrogateescape(tree_json))
	return windows
end

-- clients_json: The answer to "j/clients".
function M.parse_hyprland_clients(clients_json)
	--: is(clients_json, String)
	--: returns(List(WindowIdentity))
	local windows, clients = {}, json.parse_surrogateescape(clients_json) --: is(windows, List(WindowIdentity))
	for _, client in ipairs(values.is_list(clients) and values.expect_items(clients) or {}) do
		local fields = type(client) == "table" and client.discriminator == "object" and client.fields or nil
		local title, process_id, class = fields and fields.title, fields and fields.pid, fields and fields.class
		if type(title) == "string" then
			windows[#windows + 1] = { title = title, process_id = type(process_id) == "number" and process_id > 0 and process_id or nil,
				application_id = type(class) == "string" and class ~= "" and class or nil }
		end
	end
	return windows
end

return M
