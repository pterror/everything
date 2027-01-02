-- Stores which devices are connected to a site (docs/web.md, "Authorization"). An invitation token, which works once and for a few minutes,
-- gives a device a path and a key. Both are secret: browsers send the key to every port of the host, but only in requests for this path.
-- Only hashes are stored, so reading the saved data doesn't give access.
local changes = require("object_store.change_tracking")
local hash = require("web.hash")
local json = require("web.json")

local M = {}

local INVITATION_LIFETIME_MS = 5 * 60 * 1000
-- Longer names are discarded. The User-Agent header only helps users to recognize a device.
local MAX_USER_AGENT_BYTES = 400

-- user_agent: "" if it was too long or invalid.
-- credentials_hash: The hash of the path and the key.
-- granted_access: The access_to_grant of the invitation.
-- is_connection_private: Whether nobody between the device and the computer can read what is sent.
--: Device = { id = String, registered_at_unix_seconds = Number, user_agent = String, credentials_hash = String, granted_access = Optional(String), is_connection_private = Optional(Boolean) }
--: DeviceInvitation = { valid_until_ms = Number, access_to_grant = Optional(String) }
--: SavedDevices = List(Device)
-- random(count): Returns random bytes that can't be predicted.
-- now_unix_seconds(): Returns seconds since 1970.
-- initial_devices: What on_devices_changed received last.
-- on_devices_changed(devices): Called immediately with all devices when one was added or removed. Invitations aren't included.
--: DeviceRegistryOptions = { random_bytes = Function({ Number }, { String }), now_ms = Function({}, { Number }), now_unix_seconds = Function({}, { Number }), initial_devices = Optional(SavedDevices), on_devices_changed = Optional(Function({ SavedDevices }, {})) }
--: is_data_type(DeviceRegistryOptions)

local DeviceRegistry = {}
DeviceRegistry.__index = DeviceRegistry

local function hash_secret(secret)
	--: is(secret, String)
	--: returns(String)
	return hash.hex_from_bytes(hash.sha256(secret))
end

function M.new(options)
	--: is(options, DeviceRegistryOptions)
	--: returns(DeviceRegistry)
	local devices, invitations_by_token_hash = {}, {}
	--: is(devices, List(Device))
	--: is(invitations_by_token_hash, Map(String, DeviceInvitation))
	for index, device in ipairs(options.initial_devices or {}) do devices[index] = { id = device.id, registered_at_unix_seconds = device.registered_at_unix_seconds, user_agent = device.user_agent, credentials_hash = device.credentials_hash, granted_access = device.granted_access, is_connection_private = device.is_connection_private } end
	return setmetatable({ devices = devices, invitations_by_token_hash = invitations_by_token_hash, on_devices_changed = options.on_devices_changed, random = options.random_bytes, now_ms = options.now_ms, unix_time = options.now_unix_seconds, changes = changes.create_change_log() }, DeviceRegistry)
end

local function notify_devices_changed(self)
	--: is(self, DeviceRegistry)
	--: returns()
	local devices = {}
	--: is(devices, SavedDevices)
	for index, device in ipairs(self.devices) do devices[index] = { id = device.id, registered_at_unix_seconds = device.registered_at_unix_seconds, user_agent = device.user_agent, credentials_hash = device.credentials_hash, granted_access = device.granted_access, is_connection_private = device.is_connection_private } end
	if self.on_devices_changed then self.on_devices_changed(devices) end
	self.changes:record_change("list")
end

-- Returns a token that connects one device. access_to_grant: Describes what the device will have access to. It is stored with the device;
-- its meaning is up to the caller.
function DeviceRegistry:create_invitation_token(access_to_grant)
	--: is(access_to_grant, Optional(String))
	--: returns(String)
	local token, now_ms = hash.hex_from_bytes(self.random(16)), self.now_ms()
	for token_hash, invitation in pairs(self.invitations_by_token_hash) do
		if invitation.valid_until_ms <= now_ms then self.invitations_by_token_hash[token_hash] = nil end
	end
	local new_invitation = { valid_until_ms = now_ms + INVITATION_LIFETIME_MS, access_to_grant = access_to_grant } --: is(new_invitation, DeviceInvitation)
	self.invitations_by_token_hash[hash_secret(token)] = new_invitation
	return token
end

-- Returns how long a token remains valid, or nil if it was used, has expired or is unknown.
function DeviceRegistry:find_remaining_token_ms(token)
	--: is(token, String)
	--: returns(Optional(Number))
	self.changes:record_read("words")
	local invitation, now_ms = self.invitations_by_token_hash[hash_secret(token)], self.now_ms()
	return invitation and invitation.valid_until_ms > now_ms and invitation.valid_until_ms - now_ms or nil
end

-- Adds a device and returns its path (32 hexadecimal digits) and its key (64), or nil if the token isn't valid. The token can't be used
-- again.
function DeviceRegistry:register_device(token, user_agent, is_connection_private)
	--: is(token, String)
	--: is(user_agent, String)
	--: is(is_connection_private, Optional(Boolean))
	--: returns(Optional(String), Optional(String))
	local token_hash = hash_secret(token)
	local invitation = self.invitations_by_token_hash[token_hash]
	self.invitations_by_token_hash[token_hash] = nil
	if invitation then self.changes:record_change("words") end
	if not invitation or invitation.valid_until_ms <= self.now_ms() then return nil end
	local path, secret_key = hash.hex_from_bytes(self.random(16)), hash.hex_from_bytes(self.random(32))
	if #user_agent > MAX_USER_AGENT_BYTES or not json.is_utf8(user_agent) then user_agent = "" end
	local device = { id = hash.hex_from_bytes(self.random(8)), registered_at_unix_seconds = self.unix_time(), user_agent = user_agent, credentials_hash = hash_secret(path .. "/" .. secret_key), granted_access = invitation.access_to_grant, is_connection_private = is_connection_private == true }
	--: is(device, Device)
	self.devices[#self.devices + 1] = device
	notify_devices_changed(self)
	return path, secret_key
end

function DeviceRegistry:find_device_id(path, secret_key)
	--: is(path, String)
	--: is(secret_key, String)
	--: returns(Optional(String))
	-- Compares hashes, so the time this takes reveals nothing about the path and the key.
	local credentials_hash = hash_secret(path .. "/" .. secret_key)
	for _, device in ipairs(self.devices) do
		if device.credentials_hash == credentials_hash then return device.id end
	end
	return nil
end

function DeviceRegistry:find_granted_access(device_id)
	--: is(device_id, String)
	--: returns(Optional(String))
	for _, device in ipairs(self.devices) do if device.id == device_id then return device.granted_access end end
	return nil
end

function DeviceRegistry:is_connection_private(device_id)
	--: is(device_id, String)
	--: returns(Boolean)
	for _, device in ipairs(self.devices) do if device.id == device_id then return device.is_connection_private == true end end
	return false
end

--: DeviceInfo = { id = String, registered_since_unix_seconds = Number, reported_user_agent = String, granted_access = Optional(String), is_connection_private = Boolean }
-- Returns the devices, the one that was connected first at the start. Readers of `changes` are notified when the list changes.
function DeviceRegistry:list_devices()
	--: returns(List(DeviceInfo))
	self.changes:record_read("list")
	local devices = {}
	--: is(devices, List(DeviceInfo))
	for index, device in ipairs(self.devices) do devices[index] = { id = device.id, registered_since_unix_seconds = device.registered_at_unix_seconds, reported_user_agent = device.user_agent, granted_access = device.granted_access, is_connection_private = device.is_connection_private == true } end
	return devices
end

function DeviceRegistry:list_device_ids()
	--: returns(List(String))
	local device_ids = {} --: is(device_ids, List(String))
	for index, device in ipairs(self.devices) do device_ids[index] = device.id end
	return device_ids
end

-- Removes a device. Its path and key are no longer accepted.
function DeviceRegistry:remove_device(device_id)
	--: is(device_id, String)
	--: returns()
	for index, device in ipairs(self.devices) do
		if device.id == device_id then
			table.remove(self.devices, index)
			return notify_devices_changed(self)
		end
	end
end

-- Invalidates all tokens that weren't used.
function DeviceRegistry:revoke_invitations()
	--: returns()
	if next(self.invitations_by_token_hash) == nil then return end
	self.invitations_by_token_hash = {}
	self.changes:record_change("words")
end

M.DeviceRegistry = DeviceRegistry

return M
