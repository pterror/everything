-- The metadata.json of an extension for GNOME Shell. It's from a stranger.
--
--   gnome_metadata.parse_gnome_extension_metadata(text) -> a GnomeExtensionMetadata, or nil and why not
--   GnomeExtensionMetadata: extension_uuid: by which GNOME Shell knows it, and the name of its folder. gnome_extension_name, gnome_extension_about
--     gnome_extension_version: the number that extensions.gnome.org gives each upload; else its "version-name"; nil: neither
--     supported_shell_versions: its "shell-version"
--   gnome_metadata.is_extension_uuid(text): only these can name a folder
--   gnome_metadata.gnome_shell_release_name(program_version) -> what GNOME Shell of this version looks for in "shell-version": "47" for 47.2, "3.38" for 3.38.4; nil if it isn't a version
--   gnome_metadata.can_shell_load_extension(supported_shell_versions, program_version): as ExtensionManager._isOutOfDate (gnome-shell, js/ui/extensionSystem.js)
--
-- Source: gjs.guide/extensions/overview/anatomy.html
local json = require("web.json")

local M = {}

--: local Json = json.Json
--: GnomeExtensionMetadata = {
--:   extension_uuid = String,
--:   gnome_extension_name = String,
--:   gnome_extension_about = Optional(String),
--:   gnome_extension_version = Optional(String),
--:   supported_shell_versions = List(String),
--:   gnome_extension_homepage = Optional(String),
--: }

function M.is_extension_uuid(text)
	--: is(text, String)
	--: returns(Boolean)
	return text:find("^[%w._@-]+$") ~= nil and text ~= "." and text ~= ".."
end

function M.gnome_shell_release_name(program_version)
	--: is(program_version, String)
	--: returns(Optional(String))
	local major, minor = program_version:match("^(%d+)%.?(%d*)")
	if not major then return nil end
	if (tonumber(major) or 0) >= 40 then return major end
	return minor ~= "" and major .. "." .. (minor or "") or nil
end

function M.can_shell_load_extension(supported_shell_versions, program_version)
	--: is(supported_shell_versions, List(String)); is(program_version, String)
	--: returns(Boolean)
	local release = M.gnome_shell_release_name(program_version)
	if not release then return false end
	for _, one in ipairs(supported_shell_versions) do
		if one == release or one:sub(1, #release + 1) == release .. "." then return true end
	end
	return false
end

function M.parse_gnome_extension_metadata(text)
	--: is(text, String)
	--: returns(Optional(GnomeExtensionMetadata), Optional(String))
	local whole = json.is_utf8(text) and json.parse(text) or nil
	if type(whole) ~= "table" or whole.discriminator ~= "object" then return nil, "its metadata.json isn't a JSON object" end
	local fields = whole.fields
	local function line(value)
		--: is(value, Optional(Json))
		--: returns(Optional(String))
		if type(value) ~= "string" then return nil end
		local one = value:gsub("%c+", " "):match("^%s*(.-)%s*$") or ""
		return one ~= "" and one or nil
	end
	local uuid, name, versions = fields.uuid, line(fields.name), fields["shell-version"]
	if type(uuid) ~= "string" or not M.is_extension_uuid(uuid) then return nil, "its metadata.json has no usable uuid" end
	if not name then return nil, "its metadata.json has no name" end
	local supported = {} --: is(supported, List(String))
	if type(versions) == "table" and versions.discriminator == "list" then
		for _, one in ipairs(versions.items) do if type(one) == "string" then supported[#supported + 1] = one end end
	else end
	local number = fields.version
	local version = type(number) == "number" and ("%d"):format(number) or line(fields["version-name"])
	return { extension_uuid = uuid, gnome_extension_name = name, gnome_extension_about = line(fields.description), gnome_extension_version = version, supported_shell_versions = supported,
		gnome_extension_homepage = line(fields.url) }, nil
end

return M
