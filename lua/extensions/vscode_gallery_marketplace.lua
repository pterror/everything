-- A marketplace with the gallery API of VS Code, such as Open VSX, as extensions.extension_marketplace has it. Not Microsoft's, whose terms rule that out (docs/extensions.md).
--
--   create_vscode_gallery_marketplace({ gallery_display_name, queried_gallery_url, gallery_url_fetcher, program_target_platform }) -> an ExtensionMarketplace
--     queried_gallery_url: the extensionsGallery.serviceUrl of the program's product.json, parsed, such as that of "https://open-vsx.org/vscode/gallery". gallery_url_fetcher: of net.url_fetcher, which may only connect to that server
--     program_target_platform: as VS Code calls the system that the program runs on, such as "linux-x64"
--
-- The API is POST <service URL>/extensionquery, as VS Code's extensionGalleryService.ts asks it. First the latest versions of all extensions are asked for at once. All versions of one are only
-- asked for where the latest isn't the answer: it's a pre-release, or the program can't run it.
local results = require("results")
local json = require("web.json")
local values = require("web.json_validation")
local urls = require("net.urls")
--: local fetching = require("net.url_fetcher")
local marketplaces = require("extensions.extension_marketplace")
local extensible = require("extensions.extensible")
local versions = require("extensions.vscode_extension_versions")

local M = {}

--: local Json = json.Json
--: local Installed = extensible.InstalledExtension
--: local Update = extensible.AvailableExtensionUpdate
--: VscodeGalleryMarketplaceParts = { gallery_display_name = String, queried_gallery_url = urls.Url, gallery_url_fetcher = fetching.UrlFetcher, program_target_platform = String }
--: is_data_type(VscodeGalleryMarketplaceParts)
--: GalleryVersion = { gallery_version = String, target_platform = String, engine_range = Optional(String), is_prerelease_version = Boolean }

-- IncludeVersions, IncludeVersionProperties and IncludeLatestVersionOnly of VS Code's ExtensionQueryFlags.
local LATEST_VERSIONS, ALL_VERSIONS = 529, 17
-- The filter type ExtensionName, which takes "publisher.name".
local BY_NAME = 7
local IDS_PER_REQUEST = 50
local MOST_RESPONSE_BYTES = 32 * 2 ^ 20

local function versions_by_id(body)
	--: is(body, String)
	--: returns(Optional(Map(String, List(GalleryVersion))))
	local whole = json.parse(body)
	if whole == nil then return nil end
	local worked, found = pcall(function()
		local out = {} --: is(out, Map(String, List(GalleryVersion)))
		for _, result in ipairs(values.expect_items(values.expect_fields(whole).results)) do
			for _, extension in ipairs(values.expect_items(values.expect_fields(result).extensions)) do
				local fields = values.expect_fields(extension)
				local id = values.expect_text(values.expect_fields(fields.publisher).publisherName) .. "." .. values.expect_text(fields.extensionName)
				local all = {} --: is(all, List(GalleryVersion))
				for i, one in ipairs(values.expect_items(fields.versions)) do
					local of = values.expect_fields(one)
					local platform = of.targetPlatform
					local version = { gallery_version = values.expect_text(of.version), target_platform = type(platform) == "string" and platform or "universal", engine_range = nil, is_prerelease_version = false } --: is(version, GalleryVersion)
					local properties = of.properties
					for _, property in ipairs(properties and values.expect_items(properties) or {}) do
						local pair = values.expect_fields(property)
						if pair.key == "Microsoft.VisualStudio.Code.Engine" then version.engine_range = values.expect_text(pair.value)
						elseif pair.key == "Microsoft.VisualStudio.Code.PreRelease" then version.is_prerelease_version = pair.value == "true" else end
					end
					all[i] = version
				end
				out[id:lower()] = all
			end
		end
		return out
	end)
	return worked and found or nil
end

function M.create_vscode_gallery_marketplace(parts)
	--: is(parts, VscodeGalleryMarketplaceParts)
	--: returns(marketplaces.ExtensionMarketplace)
	local name, fetcher, platform = parts.gallery_display_name, parts.gallery_url_fetcher, parts.program_target_platform
	local service = parts.queried_gallery_url
	local query_url = { scheme = service.scheme, userinfo = service.userinfo, host = service.host, port = service.port, path = (service.path:gsub("/+$", "")) .. "/extensionquery", query = nil, fragment = nil } --: is(query_url, urls.Url)

	local function query_gallery(ids, flags, told)
		--: is(ids, List(String)); is(flags, Number); is(told, results.ResultCallback(Map(String, List(GalleryVersion))))
		--: returns(results.Operation)
		local criteria = {} --: is(criteria, List(Json))
		for i, id in ipairs(ids) do criteria[i] = { discriminator = "object", fields = { filterType = BY_NAME, value = id } } end
		local filter = { discriminator = "object", fields = { criteria = { discriminator = "list", items = criteria }, pageNumber = 1, pageSize = #ids } } --: is(filter, Json)
		local body = json.serialize({ discriminator = "object", fields = { filters = { discriminator = "list", items = { filter } }, flags = flags } })
		return marketplaces.request_marketplace_response(fetcher, name, { method = "POST", url = query_url, body = body,
			headers = { { "Content-Type", "application/json" }, { "Accept", "application/json;api-version=3.0-preview.1" } } }, MOST_RESPONSE_BYTES, function(answer)
			if answer.discriminator ~= "done" then return told(answer) end
			local status = answer.value.marketplace_status
			if status ~= 200 then return told(results.failed(name .. " answered with status " .. status)) end
			local found = versions_by_id(answer.value.marketplace_body)
			if not found then return told(results.failed(name .. " sent something that can't be read")) end
			told(results.success(found))
		end)
	end

	-- The newest of these that is newer than `installed` and that `is_wanted` accepts.
	local function find_newest_wanted_version(all, installed, is_wanted)
		--: is(all, List(GalleryVersion)); is(installed, String); is(is_wanted, Function({ GalleryVersion }, { Boolean }))
		--: returns(Optional(GalleryVersion))
		local best, best_version = nil, installed --: is(best, Optional(GalleryVersion))
		for _, one in ipairs(all) do
			local order = versions.compare_extension_versions(one.gallery_version, best_version)
			if order and order > 0 and (one.target_platform == "universal" or one.target_platform == platform) and is_wanted(one) then best, best_version = one, one.gallery_version end
		end
		return best
	end

	local function find_in_gallery(installed, program_version, told)
		--: is(installed, List(Installed)); is(program_version, String); is(told, results.ResultCallback(results.WithDataLosses(List(Update))))
		--: returns(results.Operation)
		local steps = results.create_operation_sequence()
		local updates, losses, in_doubt = {}, {}, {} --: is(updates, List(Update)); is(losses, List(results.DataLoss)); is(in_doubt, List(Installed))

		local function can_run(one)
			--: is(one, GalleryVersion)
			--: returns(Boolean)
			local range = one.engine_range
			return range ~= nil and versions.can_program_run_engine_range(range, program_version)
		end
		local function offer(one, version, is_prerelease_channel)
			--: is(one, Installed); is(version, GalleryVersion); is(is_prerelease_channel, Boolean)
			--: returns()
			updates[#updates + 1] = { updatable_extension_id = one.extension_id, available_version = version.gallery_version, is_from_prerelease_channel = is_prerelease_channel, extension_package_url = nil }
		end
		local function lose(one, reason)
			--: is(one, Installed); is(reason, String)
			--: returns()
			losses[#losses + 1] = { lost_item_description = one.extension_id, reason = reason }
		end

		local function look_closer(i)
			--: is(i, Number)
			--: returns()
			local one = in_doubt[i]
			if not one then return told(results.success_with_data_losses(updates, losses)) end
			steps.set_current_operation(query_gallery({ one.extension_id }, ALL_VERSIONS, function(answer)
				if answer.discriminator ~= "done" then return told(answer) end
				local all, installed_version = answer.value[one.extension_id:lower()] or {}, one.extension_version or ""
				local is_on_prerelease = false
				for _, version in ipairs(all) do
					if version.gallery_version == installed_version and version.is_prerelease_version then is_on_prerelease = true end
				end
				local best = find_newest_wanted_version(all, installed_version, function(version) return (is_on_prerelease or not version.is_prerelease_version) and can_run(version) end)
				if best then offer(one, best, is_on_prerelease) end
				look_closer(i + 1)
			end))
		end

		local function ask_from(first)
			--: is(first, Number)
			--: returns()
			local ids, asked = {}, {} --: is(ids, List(String)); is(asked, List(Installed))
			for i = first, math.min(first + IDS_PER_REQUEST - 1, #installed) do
				local one = installed[i]
				if one then ids[#ids + 1], asked[#asked + 1] = one.extension_id, one end
			end
			if #ids == 0 then return look_closer(1) end
			steps.set_current_operation(query_gallery(ids, LATEST_VERSIONS, function(answer)
				if answer.discriminator ~= "done" then return told(answer) end
				for _, one in ipairs(asked) do
					local latest, installed_version = answer.value[one.extension_id:lower()], one.extension_version or ""
					if not latest then lose(one, "not on " .. name)
					elseif not versions.compare_extension_versions(installed_version, installed_version) then lose(one, "its version can't be compared")
					else
						local any = find_newest_wanted_version(latest, installed_version, function() return true end)
						if any then
							if not any.is_prerelease_version and can_run(any) then offer(one, any, false) else in_doubt[#in_doubt + 1] = one end
						end
					end
				end
				ask_from(first + IDS_PER_REQUEST)
			end))
		end
		ask_from(1)
		return steps.operation
	end

	local own = { marketplace_name = name, find_newer_fitting_versions = find_in_gallery, download_extension_package = nil } --: is(own, marketplaces.ExtensionMarketplace)
	return own
end

return M
