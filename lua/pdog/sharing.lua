-- Sharing files and folders with browsers on other devices (docs/web.md, "The app in a browser"): where it can be reached, which devices are connected, and what each of them can see.
-- Off until somebody turns it on. What it's set to is the table `sharing` of the settings (docs/settings.md).
--
--   sharing.new(options) -> Sharing; options:
--     settings: pdog.settings'. read_devices(), write_devices(text): the devices, whose keys are only there as hashes
--     prepare(told): gets ready what serve needs, which can take half a minute; told(why): why it can't, or nil
--     serve(settings, bases, devices, keep) -> web.server's Handing, or nil and why. addresses(): linux.local_ip_addresses'
--   Sharing: settings(): as they are now. change(f) -> nil, or why it doesn't work: saves and applies the Change that f(pdog.settings_schema' Sharing) gives
--     show_changed_layer(layer_description): the layer that a change went to, until the next one. get_description_of_changed_layer(): that one, or nil
--     handing(): while it's on, or nil. problem(): why it isn't on although it should be, or nil. is_preparing(): it's about to be on
--     bases(settings) -> the addresses that a link can begin with, the best one first. stop(): until the next start
--     changes: object_store.change_tracking, "sharing"
--   sharing.serialize_share_grant(path, can_change, can_change_settings) -> what a device gets with a link to that. sharing.path_of(gives) -> the path, or nil
--   sharing.may_change(settings, gives, is_private) -> whether such a device can change what it gets. is_private: as in web.device_registry. sharing.is_private(link): whether nobody on the way can read what is sent there
local changes = require("object_store.change_tracking")
local declared = require("data.declared")
local declared_settings = require("pdog.settings_schema")
local devices = require("web.device_registry")
local json = require("web.json")
local own_settings = require("pdog.settings")
local servers = require("web.server")
local values = require("web.json_validation")
--: local settings_editors = require("pdog.settings_editor")

local M = {}


M.HERE, M.NETWORK = "localhost", "0.0.0.0"

--: local Json = json.Json
--: Settings = { is_on = Boolean, listen = List(String), port = Number, addresses = List(String), changes_without_encryption = Boolean, keeps_versions = Boolean }
--: Sharing = { settings = Function({}, { Settings }), change = Function({ Function({ declared_settings.Sharing }, { declared.Change }) }, { Optional(String) }), show_changed_layer = Function({ String }, {}), get_description_of_changed_layer = Function({}, { Optional(String) }), handing = Function({}, { Optional(servers.HostedSite) }), problem = Function({}, { Optional(String) }), is_preparing = Function({}, { Boolean }), bases = Function({ Settings }, { List(String) }), stop = Function({}, {}), changes = changes.ChangeLog }
--: Options = { settings = own_settings.Settings, read_devices = Function({}, { Optional(String) }), write_devices = Function({ String }, {}), prepare = Function({ Function({ Optional(String) }, {}) }, {}), serve = Function({ Settings, List(String), List(devices.Device), Function({ List(devices.Device) }, {}) }, { Optional(servers.HostedSite), Optional(String) }), addresses = Function({}, { List(String) }), log = Function({ String }, {}) }
--: is_data_type(Options); extends(Sharing, settings_editors.ShowChangedLayerDependency)

-- An error: they can't be used.
local function read_settings(own)
	--: is(own, declared_settings.Sharing)
	--: returns(Settings)
	for _, one in ipairs(own.public_addresses.value) do
		if not servers.parse_base_url(one) then error("“" .. one .. "” isn't a URL such as https://example.org or https://example.org/files/", 0) end
	end
	local settings = { is_on = own.enabled.value, listen = own.listen_addresses.value, port = own.port.value, addresses = own.public_addresses.value, changes_without_encryption = own.allow_changes_without_encryption.value, keeps_versions = own.keep_previous_versions.value } --: is(settings, Settings)
	return settings
end

-- can_change_settings: also those of this computer that the page uses. Each device can change its own.
function M.serialize_share_grant(path, can_change, can_change_settings)
	--: is(path, String); is(can_change, Boolean); is(can_change_settings, Boolean)
	--: returns(String)
	local fields = { path = path, can_change = can_change or nil, can_change_settings = can_change_settings or nil } --: is(fields, Map(String, Json))
	return json.serialize_surrogateescape({ discriminator = "object", fields = fields })
end
function M.path_from_share_grant(gives)
	--: is(gives, String)
	--: returns(Optional(String))
	local worked, value = pcall(function()
		local value = json.parse_surrogateescape(gives)
		return values.expect_text(values.expect_fields(value).path)
	end)
	return worked and value or nil
end
local function wants_change(gives)
	--: is(gives, String)
	--: returns(Boolean)
	local worked, can_change = pcall(function() return values.expect_fields(json.parse_surrogateescape(gives)).can_change == true end)
	return worked and can_change
end
M.wants_change = wants_change
function M.may_change(settings, gives, is_private)
	--: is(settings, Settings); is(gives, String); is(is_private, Boolean)
	--: returns(Boolean)
	return wants_change(gives) and (is_private or settings.changes_without_encryption)
end
function M.may_change_settings(settings, gives, is_private)
	--: is(settings, Settings); is(gives, String); is(is_private, Boolean)
	--: returns(Boolean)
	local is_valid, can_change_settings = pcall(function() return values.expect_fields(json.parse_surrogateescape(gives)).can_change_settings == true end)
	return is_valid and can_change_settings and (is_private or settings.changes_without_encryption)
end
function M.is_private(link)
	--: is(link, String)
	--: returns(Boolean)
	return link:sub(1, 6) == "https:" or servers.is_loopback_link(link)
end

local function read_devices(text)
	--: is(text, String)
	--: returns(List(devices.Device))
	local all = {} --: is(all, List(devices.Device))
	for i, one in ipairs(values.expect_items(json.parse_surrogateescape(text))) do
		local f = values.expect_fields(one)
		all[i] = { id = values.expect_text(f.id), registered_at_unix_seconds = values.expect_number(f.since), user_agent = values.expect_text(f.says), credentials_hash = values.expect_text(f.hash), granted_access = values.expect_text(f.gives), is_connection_private = f.is_private == true }
	end
	return all
end
local function devices_text(all)
	--: is(all, List(devices.Device))
	--: returns(String)
	local items = {} --: is(items, List(Json))
	for i, one in ipairs(all) do
		local fields = { id = one.id, since = one.registered_at_unix_seconds, says = one.user_agent, hash = one.credentials_hash, gives = one.granted_access or "", is_private = one.is_connection_private == true } --: is(fields, Map(String, Json))
		items[i] = { discriminator = "object", fields = fields }
	end
	return json.serialize_surrogateescape({ discriminator = "list", items = items })
end

local function same(one, other)
	--: is(one, Settings); is(other, Settings)
	--: returns(Boolean)
	return one.is_on == other.is_on and one.port == other.port and one.changes_without_encryption == other.changes_without_encryption and one.keeps_versions == other.keeps_versions
		and table.concat(one.listen, "\n") == table.concat(other.listen, "\n") and table.concat(one.addresses, "\n") == table.concat(other.addresses, "\n")
end

function M.new(o)
	--: is(o, Options)
	--: returns(Sharing)
	local noted, settings, handing, problem = changes.create_change_log(), read_settings(declared_settings.NONE.sharing), nil, nil
	--: is(handing, Optional(servers.HostedSite)); is(problem, Optional(String))
	-- Those that are there stay connected when it's turned off and on, or changed.
	local known = {} --: is(known, List(devices.Device))
	local text = o.read_devices()
	if text then
		local worked, all = pcall(function() return read_devices(text) end)
		if worked then known = all else o.log("Can't read which devices are connected: " .. all) end
	end
	-- Which start is the last one, as others may have been given up while they were prepared.
	local starts, is_preparing = 0, false
	local function stop()
		starts, is_preparing = starts + 1, false
		local now = handing
		handing = nil
		if now then now:stop() end
	end
	local function bases(now)
		--: is(now, Settings)
		--: returns(List(String))
		local all, seen = {}, {} --: is(all, List(String)); is(seen, Set(String))
		local function add(address)
			--: is(address, String)
			--: returns()
			if not seen[address] then all[#all + 1] = address end
			seen[address] = true
		end
		local function add_host(host)
			--: is(host, String)
			--: returns()
			add(("http://%s:%d"):format(host, now.port))
		end
		for _, one in ipairs(now.addresses) do add(one) end
		local is_here = false
		for _, place in ipairs(now.listen) do
			if place == M.NETWORK or place == "::" then
				for _, one in ipairs(o.addresses()) do add_host(one) end
				is_here = true
			elseif place == M.HERE then is_here = true
			elseif place:sub(1, 1) ~= "/" then add_host(place:find(":", 1, true) and "[" .. place .. "]" or place) end
		end
		if is_here then add_host("localhost") end
		return all
	end
	local function apply()
		stop()
		problem = nil
		local mine = starts
		local function start(why)
			--: is(why, Optional(String))
			--: returns()
			if starts ~= mine then return end
			is_preparing = false
			if why then
				problem = why
				o.log("Can't share: " .. why)
				return noted:record_change("sharing")
			end
			handing, problem = o.serve(settings, bases(settings), known, function(all)
				known = all
				o.write_devices(devices_text(all))
			end)
			if problem then o.log("Can't share: " .. problem) end
			for _, why in ipairs(handing and handing.error_messages or {}) do o.log("Sharing: " .. why) end
			noted:record_change("sharing")
		end
		if settings.is_on then
			is_preparing = true
			o.prepare(start)
		end
		noted:record_change("sharing")
	end
	local is_wrong, changed_layer_description = false, nil --: is(changed_layer_description, Optional(String))
	o.settings.follow(function(all)
		local worked, now_or_why = pcall(function() return read_settings(all.sharing) end)
		local was_wrong = is_wrong
		is_wrong = not worked
		if not worked then
			problem = "Invalid sharing settings: " .. now_or_why
			noted:record_change("sharing")
			return { "sharing: " .. now_or_why }
		end
		local now = now_or_why
		if same(now, settings) and not was_wrong then return {} end
		settings = now
		apply()
		return {}
	end)
	return { changes = noted, stop = stop, settings = function()
		noted:record_read("sharing")
		return settings
	end, handing = function()
		noted:record_read("sharing")
		return handing
	end, problem = function()
		noted:record_read("sharing")
		return problem
	end, is_preparing = function()
		noted:record_read("sharing")
		return is_preparing
	end, change = function(f)
		changed_layer_description = nil
		return o.settings.change({ f(o.settings.now().sharing) }) or problem
	end, show_changed_layer = function(layer_description)
		changed_layer_description = layer_description
		noted:record_change("sharing")
	end, get_description_of_changed_layer = function()
		noted:record_read("sharing")
		return changed_layer_description
	end, bases = bases }
end

return M
