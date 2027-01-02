-- Where a program's extensions come from: asked which of them have a newer version that the program can run.
--
-- Asking sends which extensions somebody has to a server, so a marketplace is only asked when the person asks for it, or has turned automatic checking on.
--
--   ExtensionMarketplace:
--     marketplace_name: for people
--     find_newer_fitting_versions(installed_extensions, program_version, told): of each, the newest version that a program of this version can run, if that is newer than the installed one. Only versions
--       that fit are returned. An extension that can't be told about, such as one that the marketplace doesn't have, is a loss
--     download_extension_package(update, told): the bytes of the package of an update. nil: the program fetches its packages itself
--   An update is extensions.extensible's AvailableExtensionUpdate
--
--   marketplace.request_marketplace_response(url_fetcher, marketplace_name, request, most_bytes, told): one request. told gets the status and the body; it fails if the server can't be asked or the
--     body is longer than most_bytes
local results = require("results")
--: local fetching = require("net.url_fetcher")
local extensible = require("extensions.extensible")

--: local Installed = extensible.InstalledExtension
--: MarketplaceResponse = { marketplace_status = Number, marketplace_body = String }

local ExtensionMarketplace = {} --: is_interface(ExtensionMarketplace)
ExtensionMarketplace.marketplace_name = {} --: is_interface_field(ExtensionMarketplace.marketplace_name, String)
function ExtensionMarketplace.find_newer_fitting_versions(installed_extensions, program_version, on_updates_found)
	--: is(installed_extensions, List(Installed)); is(program_version, String); is(on_updates_found, results.ResultCallback(results.WithDataLosses(List(extensible.AvailableExtensionUpdate))))
	--: returns(results.Operation)
end
ExtensionMarketplace.download_extension_package = {} --: is_interface_field(ExtensionMarketplace.download_extension_package, Optional(Function({ extensible.AvailableExtensionUpdate, results.ResultCallback(String) }, { results.Operation })))

local function request_marketplace_response(url_fetcher, marketplace_name, request, most_bytes, told)
	--: is(url_fetcher, fetching.UrlFetcher); is(marketplace_name, String); is(request, fetching.UrlRequest); is(most_bytes, Number); is(told, results.ResultCallback(MarketplaceResponse))
	--: returns(results.Operation)
	local pieces, byte_count, status, is_too_large = {}, 0, 0, false --: is(pieces, List(String))
	local running = nil --: is(running, Optional(results.Operation))
	running = url_fetcher.request_url(request, { on_response_head = function(_, head) status = head.status end, on_response_bytes = function(bytes)
		byte_count = byte_count + #bytes
		if byte_count <= most_bytes then pieces[#pieces + 1] = bytes
		elseif not is_too_large then
			is_too_large = true
			if running then running.cancel() end
		end
	end, on_ended = function(failure)
		if is_too_large then return told(results.failed(marketplace_name .. " sent more than expected")) end
		-- A marketplace is only read from, also where that takes a POST, which net.url_fetcher can't tell from a change.
		if failure and failure.discriminator == "unclear" then return told({ discriminator = "not now", error_message = failure.error_message, retry_after_ms = nil }) end
		if failure then return told(failure) end
		local response = { marketplace_status = status, marketplace_body = table.concat(pieces) } --: is(response, MarketplaceResponse)
		told(results.success(response))
	end })
	return running
end

return { ExtensionMarketplace = ExtensionMarketplace, request_marketplace_response = request_marketplace_response }
