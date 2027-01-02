-- What an installation of VS Code or one of its relatives says about itself: where its version is, and which marketplace it's set up for.
--
--   vscode_installation.read_vscode_installation(command_path, command_name, disk_files, get_environment_variable) -> a VscodeInstallation. command_path: of its command, with links followed
--   VscodeInstallation: installation_package_json_path: of the installed program, which has the version of VS Code that it is. nil: the installation wasn't found
--     installation_gallery_url: of the gallery that it gets extensions from, if updates can be asked for there
--     update_check_obstacle: why they can't, as a sentence without a period; nil where installation_gallery_url isn't
--
-- The gallery is extensionsGallery.serviceUrl of product.json. VSCodium also takes VSCODE_GALLERY_SERVICE_URL and, over that, a product.json in its user data folder (VSCodium's patches
-- 00-settings-gallery and 00-settings-user-product). code-server takes the JSON in EXTENSIONS_GALLERY, and without any gallery uses Open VSX (coder/code-server, patches/marketplace.diff).
--
-- Microsoft's terms rule out asking its marketplace (docs/extensions.md), so that address is never returned.
--: local on_disk = require("files.file_system")
local json = require("web.json")
local urls = require("net.urls")

local M = {}

--: local Json = json.Json
--: VscodeInstallation = { installation_package_json_path = Optional(String), installation_gallery_url = Optional(urls.Url), update_check_obstacle = Optional(String) }

-- Where the folder with product.json is, from the folder above the command's "bin": the packages of Microsoft and VSCodium, those of Nix, and the servers.
local APPLICATION_FOLDER_PATHS = { "/resources/app", "/lib/vscode/resources/app", "/lib/vscodium/resources/app", "/lib/code/resources/app", "/lib/vscode", "/libexec/code-server/lib/vscode", "" }
-- The names that product.json gives the program of each command, so that another program's folder beside it isn't taken for it.
local APPLICATION_NAMES = { code = { "code", "code-oss" }, codium = { "codium" }, ["openvscode-server"] = { "openvscode-server" }, ["code-server"] = { "code-server" } } --: is(APPLICATION_NAMES, Map(String, List(String)))
-- Microsoft's marketplace and the hosts that serve its files.
local MICROSOFT_HOSTS = { "visualstudio.com", "vsassets.io", "vscode-unpkg.net", "vscode-cdn.net" } --: is(MICROSOFT_HOSTS, List(String))
local OPEN_VSX = "https://open-vsx.org/vscode/gallery"

local function fields_of(value)
	--: is(value, Optional(Json))
	--: returns(Map(String, Json))
	if type(value) == "table" and value.discriminator == "object" then return value.fields end
	return {}
end

local function is_of_microsoft(host)
	--: is(host, String)
	--: returns(Boolean)
	local name = host:gsub("%.+$", "")
	for _, one in ipairs(MICROSOFT_HOSTS) do
		if name == one or name:sub(-#one - 1) == "." .. one then return true end
	end
	return false
end

function M.read_vscode_installation(command_path, command_name, disk, environment)
	--: is(command_path, String); is(command_name, String); is(disk, on_disk.FileSystem); is(environment, Function({ String }, { Optional(String) }))
	--: returns(VscodeInstallation)

	local function object_in(path)
		--: is(path, String)
		--: returns(Optional(Map(String, Json)))
		local text = disk.read_file(path)
		local whole = text and json.parse(text)
		if type(whole) ~= "table" or whole.discriminator ~= "object" then return nil end
		return whole.fields
	end

	local root = command_path:match("^(.*)/[^/]+/[^/]+$") or ""
	local folder, product = nil, nil --: is(folder, Optional(String)); is(product, Optional(Map(String, Json)))
	for _, one in ipairs(APPLICATION_FOLDER_PATHS) do
		local there = root .. one
		local read = object_in(there .. "/product.json")
		local application = read and read.applicationName
		for _, name in ipairs(APPLICATION_NAMES[command_name] or {}) do
			if read and application == name then folder, product = there, read end
		end
		if folder then break end
	end
	if not folder or not product then return { installation_package_json_path = nil, installation_gallery_url = nil, update_check_obstacle = "pdog can't tell which marketplace it uses, as its product.json wasn't found" } end

	local package_json_path = folder .. "/package.json"
	local function unavailable(reason)
		--: is(reason, String)
		--: returns(VscodeInstallation)
		return { installation_package_json_path = package_json_path, installation_gallery_url = nil, update_check_obstacle = reason }
	end

	local address = fields_of(product.extensionsGallery).serviceUrl
	if command_name == "codium" then
		local set = environment("VSCODE_GALLERY_SERVICE_URL")
		if set and set ~= "" then address = set end
		local portable, appdata, config, home = environment("VSCODE_PORTABLE"), environment("VSCODE_APPDATA"), environment("XDG_CONFIG_HOME"), environment("HOME")
		local user_data = portable and portable .. "/user-data" or (appdata or config or (home or "") .. "/.config") .. "/VSCodium"
		local user_product = object_in(user_data .. "/product.json")
		local own = fields_of(user_product and user_product.extensionsGallery).serviceUrl
		if own ~= nil then address = own end
	elseif command_name == "code-server" then
		local set = environment("EXTENSIONS_GALLERY")
		if set and set ~= "" then
			local whole = json.parse(set)
			address = fields_of(whole).serviceUrl
			if type(address) ~= "string" then return unavailable("pdog can't read EXTENSIONS_GALLERY, which says which marketplace it uses") end
		elseif product.extensionsGallery == nil then address = OPEN_VSX end
	end
	if type(address) ~= "string" or address == "" then return unavailable("it isn't set up with a marketplace") end
	local url = urls.parse_url(address)
	if not url or url.scheme ~= "https" or url.userinfo then return unavailable("its marketplace has no https address") end
	if is_of_microsoft(url.host) then return unavailable("Microsoft's terms forbid asking its marketplace") end
	return { installation_package_json_path = package_json_path, installation_gallery_url = url, update_check_obstacle = nil }
end

return M
