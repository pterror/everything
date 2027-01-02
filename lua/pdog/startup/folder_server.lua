-- The program that serves a folder as a static website: bin/pdog serve=FOLDER. It's a process of its own that needs no desktop, so that
-- visitors can't slow down the app, and it ends at Ctrl+C.
--
-- docs/web.md, "Serving a folder", describes what visitors get, and the limits that hold up against strangers.
local abilities = require("computer.platform_interface")
local browser_origin_ports = require("pdog.browser_origin_ports")
local concurrency_limiter = require("concurrency_limiter")
local create_public_folder_view = require("folders.public_folder_view")
local folder_website = require("web.folder_website")
local folders = require("folders.folder")
local installed_programs = require("commands.installed_programs")
local least_recently_used_limiter = require("least_recently_used_limiter")
local media_types = require("web.media_types")
local path_functions = require("path")
local public_http_server = require("web.public_http_server")
local remote_folders = require("folders.remote_folders")
local results = require("results")
local served_folder = require("pdog.served_folder")
local settings_schema = require("pdog.settings_schema")
local sftp = require("net.sftp")
local time_zones = require("times.time_zones")
--: local start_options = require("pdog.startup.main")

local DEFAULT_PORT = 8080
-- How much is done for visitors at the same time; the rest waits. Listing a large folder takes seconds, and up to 3 KB for each entry on a server.
local MAX_FOLDER_OPERATIONS, MAX_FOLDER_LISTINGS, MAX_DECOMPRESSIONS = 16, 2, 4
-- A decompression that takes longer ends if others wait for it.
local MAX_DECOMPRESSION_MS_WHILE_OTHERS_WAIT = 60000
-- How many responses can be open of the kinds that need much memory. Decompressing needs up to about 2 MB for each.
local MAX_LARGE_LISTINGS, MAX_DECOMPRESSED_RESPONSES = 4, 64
-- Visitors can cause messages, so there is a limit for each minute.
local MAX_LOG_MESSAGES_PER_MINUTE = 20

-- What `guarded` returns after Ctrl+C.
local INTERRUPTED = "interrupted!"

local USAGE = [[
Usage: pdog serve=FOLDER [port=NUMBER] [listen=ADDRESS]... [host=NAME]... [prefix=PATH]
Serves a folder as a static website until Ctrl+C. Visitors can only read.
  FOLDER          a folder, an archive such as site.zip, a folder in an archive such as site.zip/docs, or an address such as sftp://server/folder
  port=NUMBER     8080 if not given
  listen=ADDRESS  localhost if not given, so that only this computer can connect. 0.0.0.0 for everyone in the network, or an IP address of this computer
  host=NAME       a host name under which the website can be reached, such as example.org. Others than localhost and IP addresses are refused
  prefix=PATH     where the folder is in the website, such as docs for http://localhost:8080/docs/
]]

--: FolderServerArguments = { folder_location = String, website_port = Number, website_listen_addresses = List(String), host_names = List(String), website_path_names = List(String) }

-- Returns nil and an error message if an argument isn't valid.
local function parse_arguments(arguments)
	--: is(arguments, List(String))
	--: returns(Optional(FolderServerArguments), Optional(String))
	local folder_location, port, listen_addresses, host_names, url_path_prefix_names = nil, DEFAULT_PORT, {}, {}, {}
	--: is(folder_location, Optional(String)); is(listen_addresses, List(String)); is(host_names, List(String)); is(url_path_prefix_names, List(String))
	for _, argument in ipairs(arguments) do
		local name, value = argument:match("^(%l+)=(.+)$")
		if name == "serve" and value and not folder_location then folder_location = value
		elseif name == "port" and value then
			local given_port = value:find("^%d+$") and tonumber(value)
			if not given_port or given_port < 1 or given_port > 65535 then return nil, "A port is a number from 1 to 65535: " .. argument end
			port = given_port
		elseif name == "listen" and value then listen_addresses[#listen_addresses + 1] = value
		elseif name == "host" and value then
			if not value:find("^[%w._-]+$") then return nil, "A host name has no port and no path: " .. argument end
			host_names[#host_names + 1] = value:lower()
		elseif name == "prefix" and value and #url_path_prefix_names == 0 then
			for prefix_name in value:gmatch("[^/]+") do
				if folders.find_name_error(prefix_name) then return nil, "Not a valid path: " .. argument end
				url_path_prefix_names[#url_path_prefix_names + 1] = prefix_name
			end
		else return nil, "Unknown argument: " .. argument end
	end
	if not folder_location then return nil, "No folder is given." end
	if #listen_addresses == 0 then listen_addresses[1] = "localhost" end
	return { folder_location = folder_location, website_port = port, website_listen_addresses = listen_addresses, host_names = host_names, website_path_names = url_path_prefix_names }, nil
end

local function create_limited_log(write_message, now_ms)
	--: is(write_message, Function({ String }, {})); is(now_ms, Function({}, { Number }))
	--: returns(Function({ String }, {}))
	local minute_start_ms, message_count = now_ms(), 0
	return function(message)
		if now_ms() - minute_start_ms >= 60000 then minute_start_ms, message_count = now_ms(), 0 end
		message_count = message_count + 1
		if message_count < MAX_LOG_MESSAGES_PER_MINUTE then write_message(message)
		elseif message_count == MAX_LOG_MESSAGES_PER_MINUTE then write_message(message .. "\nFurther messages of this minute are left out.") end
	end
end

-- Uses the keys and the configuration of `ssh`. If it needs a password, it asks for it on the terminal.
local function create_remote_folders(sys, event_loop, root)
	--: is(sys, abilities.Computer); is(event_loop, results.EventLoop); is(root, String)
	--: returns(Optional(remote_folders.RemoteFolders))
	local programs, list_environment = sys.installed_programs, sys.list_environment
	local ssh_path = programs and installed_programs.find_program_path(programs, "ssh")
	if not ssh_path or not list_environment then return nil end
	local dependencies = { now_ms = event_loop.now_ms, now_unix_seconds = sys.now_unix_seconds, schedule = event_loop.schedule, random_bytes = sys.random_bytes } --: is(dependencies, remote_folders.RemoteFoldersDependencies)
	return remote_folders.create_remote_folders({ dependencies = dependencies, protocol_description = sftp.parse_description(assert((sys.files.read_file(root .. "/data/net/sftp.packets")))), on_server_state_changed = function() end,
		create_ssh_connector = function(arguments) return sys.network.create_program_connector(ssh_path, arguments, list_environment()) end })
end

local function list_website_urls(arguments, local_ip_addresses)
	--: is(arguments, FolderServerArguments); is(local_ip_addresses, List(String))
	--: returns(List(String))
	local url_hosts, urls = {}, {} --: is(url_hosts, List(String)); is(urls, List(String))
	for _, host_name in ipairs(arguments.host_names) do url_hosts[#url_hosts + 1] = host_name end
	for _, listen_address in ipairs(arguments.website_listen_addresses) do
		if listen_address == "0.0.0.0" or listen_address == "::" then
			url_hosts[#url_hosts + 1] = "localhost"
			for _, ip_address in ipairs(local_ip_addresses) do url_hosts[#url_hosts + 1] = ip_address end
		elseif listen_address:sub(1, 1) ~= "/" then url_hosts[#url_hosts + 1] = listen_address end
	end
	local url_path = table.concat(arguments.website_path_names, "/") .. (#arguments.website_path_names > 0 and "/" or "")
	for index, url_host in ipairs(url_hosts) do urls[index] = ("http://%s:%d/%s"):format(url_host:find(":", 1, true) and "[" .. url_host .. "]" or url_host, arguments.website_port, url_path) end
	return urls
end

-- outside: As for pdog.startup.main. write_error: To the standard error. Returns whether the folder was served.
return function(outside, command_line_arguments, write_error)
	--: is(outside, start_options.Outside); is(command_line_arguments, List(String)); is(write_error, Function({ String }, {}))
	--: returns(Boolean)
	local function write_message(message)
		--: is(message, String)
		--: returns()
		write_error(message .. "\n")
	end
	local arguments, argument_error = parse_arguments(command_line_arguments)
	if not arguments then
		write_message((argument_error or "") .. "\n" .. USAGE)
		return false
	end
	local limited_log_if_created = nil --: is(limited_log_if_created, Optional(Function({ String }, {})))
	-- Gets the errors that the event loop catches. LuaJIT raises Ctrl+C as an error, which can happen in any handler.
	local function log_caught_error(message)
		--: is(message, String)
		--: returns()
		if message:sub(-#INTERRUPTED) == INTERRUPTED then error(INTERRUPTED, 0) end
		local write_log_message = limited_log_if_created or write_message
		write_log_message(message)
	end
	local root = outside.root
	local sys = outside.computer({ root = root, app_id = "pdog", mixer_name = "Pandora's Glass", name = "pdog", log = log_caught_error, libraries = {}, index_keeping = "pdog/index_start.lua", process_name = require("pdog.startup.process_names").name("pdog/startup/folder_server"),
		create_dbus_bus = require("pdog.startup.dbus").create_dbus_bus, create_polled_dbus_connector = require("pdog.startup.dbus").create_polled_dbus_connector,
		create_socket_event_loop = require("pdog.startup.socket_event_loop_implementation").create_socket_event_loop, create_image_encoder = require("pdog.startup.image_encoders").create_image_encoder })
	local event_loop, limited_log = { now_ms = sys.now_ms, schedule = sys.schedule }, create_limited_log(write_message, sys.now_ms) --: is(event_loop, results.EventLoop)
	limited_log_if_created = limited_log
	local disk, remote = sys.create_disk_folders(nil, nil), create_remote_folders(sys, event_loop, root)
	local resource_opener = require("pdog.local_opener")({ at = disk.get_folder, kind = sys.files.find_file_type, home = sys.home_folder_path, tools = event_loop, place = function(_, callback)
		--: is(callback, results.ResultCallback(folders.Folder))
		return results.deliver_later(event_loop, callback, results.failed("Only the served folder can be opened."))
	end, formats = require("pdog.startup.archive_readers")(event_loop, sys.now_unix_seconds, sys.memory, sys.libarchive) })

	local failure, website_server = nil, nil --: is(failure, Optional(String)); is(website_server, Optional(public_http_server.PublicHttpServer))
	local function serve(open_served_folder)
		--: is(open_served_folder, served_folder.OpenServedFolder)
		--: returns()
		local listens_on_port = false
		for _, listen_address in ipairs(arguments.website_listen_addresses) do if listen_address:sub(1, 1) ~= "/" then listens_on_port = true end end
		if listens_on_port and arguments.website_port == settings_schema.NONE.sharing.port.value then
			failure = ("Port %d is reserved for the page of Pandora's Glass. Choose another port."):format(arguments.website_port)
			return
		end
		local time_zone_file = sys.read_time_zone_file()
		local website = folder_website.create_folder_website(event_loop, limited_log, { open_website_folder = open_served_folder, url_path_prefix_names = arguments.website_path_names, find_media_type = media_types.create_media_type_finder(assert((sys.files.read_file(root .. "/data/net/media-types.txt")))), find_entry_name_error = folders.find_name_error,
			listing_time_zone = time_zone_file and time_zones.parse_tzif("here", time_zone_file) or time_zones.utc,
			folder_listing_limiter = concurrency_limiter.create_concurrency_limiter(event_loop, MAX_FOLDER_LISTINGS, nil),
			large_listing_limiter = least_recently_used_limiter.create_least_recently_used_limiter(MAX_LARGE_LISTINGS),
			decompressed_response_limiter = least_recently_used_limiter.create_least_recently_used_limiter(MAX_DECOMPRESSED_RESPONSES) })
		website_server, failure = public_http_server.start_public_http_server(event_loop, limited_log, { listen_for_connections = sys.listen_for_incoming_connections, public_listen_addresses = arguments.website_listen_addresses, requested_port = arguments.website_port,
			allowed_host_names = arguments.host_names, http_request_handler = website })
		if not website_server then
			failure = ("Can't listen on port %d: %s"):format(arguments.website_port, failure or "unknown error")
			return
		end
		if listens_on_port then failure = browser_origin_ports.create_browser_origin_ports(sys.files, path_functions.join(assert((sys.find_app_folder_path("state"))), "browser_origin_ports"), limited_log).claim_port(arguments.website_port, "folder") end
		if failure then return end
		local urls = list_website_urls(arguments, sys.list_local_ip_addresses())
		outside.write(("Serving “%s”%s\nPress Ctrl+C to stop.\n"):format(arguments.folder_location, #urls > 0 and " at\n  " .. table.concat(urls, "\n  ") or ""))
	end

	local limiters = { folder_operation_limiter = concurrency_limiter.create_concurrency_limiter(event_loop, MAX_FOLDER_OPERATIONS, nil),
		decompression_limiter = concurrency_limiter.create_concurrency_limiter(event_loop, MAX_DECOMPRESSIONS, MAX_DECOMPRESSION_MS_WHILE_OTHERS_WAIT) } --: is(limiters, create_public_folder_view.FolderConcurrencyLimiters)
	local is_interrupted = false
	sys.schedule(function()
		served_folder.find_served_folder(event_loop, { disk_file_system = sys.files, get_disk_folder = disk.get_folder, resource_opener = resource_opener, ssh_folder_opener = remote, create_public_view = function(folder, folder_path)
			return create_public_folder_view(event_loop, { folder_concurrency_limiters = limiters, viewed_folder = folder, viewed_folder_path = folder_path, is_link_target_outside = folders.is_link_target_outside })
		end }, arguments.folder_location, function(find_result)
			if find_result.discriminator ~= "done" then failure = results.error_message_from_result(find_result) else serve(find_result.value) end
		end)
	end, sys.now_ms())
	repeat
		local trouble = outside.guarded(function() while not failure do sys.wait_for_events(-1) end end)
		is_interrupted = trouble ~= nil and trouble:sub(1, #INTERRUPTED) == INTERRUPTED
		-- An error in one place doesn't end the server.
		if trouble and not is_interrupted then limited_log(trouble) end
	until is_interrupted or failure
	if website_server then website_server.close_http_server() end
	if remote then remote.close() end
	disk.close()
	if failure then write_message(failure) end
	return failure == nil
end
