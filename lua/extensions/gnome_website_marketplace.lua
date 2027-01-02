-- extensions.gnome.org, as extensions.extension_marketplace has it.
--
--   create_gnome_website_marketplace({ website_url, website_url_fetcher }) -> an ExtensionMarketplace. website_url: "https://extensions.gnome.org", parsed. website_url_fetcher: of
--     net.url_fetcher, which may only connect to that server
--
-- One request for each extension, GET extension-info/?uuid=…&shell_version=…, as GNOME Shell's extensionDownloader.js asks before it installs. Where no upload is for that shell version, the
-- server still answers with another one, so the version and its number ("pk") are taken from "shell_version_map". The update-info address that the shell asks about updates says only that there is
-- one, not which.
local results = require("results")
local values = require("web.json_validation")
local json = require("web.json")
local urls = require("net.urls")
--: local fetching = require("net.url_fetcher")
local marketplaces = require("extensions.extension_marketplace")
local extensible = require("extensions.extensible")
local metadata = require("extensions.gnome_extension_metadata")

local M = {}

--: local Installed = extensible.InstalledExtension
--: local Update = extensible.AvailableExtensionUpdate
--: GnomeWebsiteMarketplaceParts = { website_url = urls.Url, website_url_fetcher = fetching.UrlFetcher }
--: is_data_type(GnomeWebsiteMarketplaceParts)
--: UploadedVersion = { uploaded_version_number = Number, uploaded_version_key = Number }

local GNOME_WEBSITE_NAME = "extensions.gnome.org"
local MOST_INFO_BYTES, MOST_PACKAGE_BYTES = 4 * 2 ^ 20, 64 * 2 ^ 20

-- The upload for this release of the shell, if there is one. nil and true: the answer can't be read.
local function upload_for(body, release)
	--: is(body, String); is(release, String)
	--: returns(Optional(UploadedVersion), Boolean)
	local whole = json.parse(body)
	if whole == nil then return nil, true end
	local worked, found = pcall(function()
		local map = values.expect_fields(values.expect_fields(whole).shell_version_map)
		local entry = map[release]
		if not entry then return nil end
		local fields = values.expect_fields(entry)
		local upload = { uploaded_version_number = values.expect_number(fields.version), uploaded_version_key = values.expect_number(fields.pk) } --: is(upload, UploadedVersion)
		return upload
	end)
	if not worked then return nil, true end
	return found or nil, false
end

function M.create_gnome_website_marketplace(parts)
	--: is(parts, GnomeWebsiteMarketplaceParts)
	--: returns(marketplaces.ExtensionMarketplace)
	local site, fetcher = parts.website_url, parts.website_url_fetcher

	local function website_url_for(path, query)
		--: is(path, String); is(query, String)
		--: returns(urls.Url)
		return { scheme = site.scheme, userinfo = site.userinfo, host = site.host, port = site.port, path = path, query = query, fragment = nil }
	end
	local function get(url, most, told)
		--: is(url, urls.Url); is(most, Number); is(told, results.ResultCallback(marketplaces.MarketplaceResponse))
		--: returns(results.Operation)
		return marketplaces.request_marketplace_response(fetcher, GNOME_WEBSITE_NAME, { method = "GET", url = url, headers = {}, body = "" }, most, told)
	end
	local function encoded(text)
		--: is(text, String)
		--: returns(String)
		return (text:gsub("[^%w._~-]", function(one) return ("%%%02X"):format(one:byte() or 0) end))
	end

	local function find_on_website(installed, program_version, told)
		--: is(installed, List(Installed)); is(program_version, String); is(told, results.ResultCallback(results.WithDataLosses(List(Update))))
		--: returns(results.Operation)
		local steps = results.create_operation_sequence()
		local updates, losses = {}, {} --: is(updates, List(Update)); is(losses, List(results.DataLoss))
		local release = metadata.gnome_shell_release_name(program_version)
		local function next_one(i)
			--: is(i, Number)
			--: returns()
			local one = installed[i]
			if not one or not release then return told(results.success_with_data_losses(updates, losses)) end
			local function lose(reason)
				--: is(reason, String)
				--: returns()
				losses[#losses + 1] = { lost_item_description = one.extension_id, reason = reason }
			end
			local number = tonumber((one.extension_version or ""):match("^%d+$") or "")
			if not number or not metadata.is_extension_uuid(one.extension_id) then
				lose("it has no version number of " .. GNOME_WEBSITE_NAME)
				return next_one(i + 1)
			end
			steps.set_current_operation(get(website_url_for("/extension-info/", "uuid=" .. encoded(one.extension_id) .. "&shell_version=" .. encoded(release)), MOST_INFO_BYTES, function(answer)
				if answer.discriminator ~= "done" then return told(answer) end
				local status = answer.value.marketplace_status
				if status == 404 then lose("not on " .. GNOME_WEBSITE_NAME)
				elseif status ~= 200 then return told(results.failed(GNOME_WEBSITE_NAME .. " answered with status " .. status))
				else
					local upload, is_unreadable = upload_for(answer.value.marketplace_body, release)
					if is_unreadable then return told(results.failed(GNOME_WEBSITE_NAME .. " sent something that can't be read")) end
					if upload and upload.uploaded_version_number > number then
						local package_url = website_url_for("/download-extension/" .. one.extension_id .. ".shell-extension.zip", "version_tag=" .. ("%d"):format(upload.uploaded_version_key))
						updates[#updates + 1] = { updatable_extension_id = one.extension_id, available_version = ("%d"):format(upload.uploaded_version_number), is_from_prerelease_channel = false,
							extension_package_url = urls.serialize_url(package_url) }
					end
				end
				next_one(i + 1)
			end))
		end
		next_one(1)
		return steps.operation
	end

	local function download(update, told)
		--: is(update, Update); is(told, results.ResultCallback(String))
		--: returns(results.Operation)
		local url = urls.parse_url(update.extension_package_url or "") or website_url_for("/", "")
		return get(url, MOST_PACKAGE_BYTES, function(answer)
			if answer.discriminator ~= "done" then return told(answer) end
			local status = answer.value.marketplace_status
			if status ~= 200 then return told(results.failed(GNOME_WEBSITE_NAME .. " answered with status " .. status)) end
			told(results.success(answer.value.marketplace_body))
		end)
	end

	local own = { marketplace_name = GNOME_WEBSITE_NAME, find_newer_fitting_versions = find_on_website, download_extension_package = download } --: is(own, marketplaces.ExtensionMarketplace)
	return own
end

return M
