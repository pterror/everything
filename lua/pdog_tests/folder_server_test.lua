-- Serving a folder as a website (web.public_http_server, web.folder_website, folders.public_folder_view), over real connections to this machine.
local concurrency_limiter = require("concurrency_limiter")
local create_public_folder_view = require("folders.public_folder_view")
local folders = require("folders.folder")
local least_recently_used_limiter = require("least_recently_used_limiter")
local neighbors = require("pdog_tests.neighbors")
local results = require("results")
local support = ...

local M = {}
local eq = support.eq

-- Serves a new folder next to a file "secret". create_files gets what support.directory returns, with the folder "site" in it.
local function with_served_folder(create_files, check)
	local world = neighbors.new(support)
	local is_success, error_message = xpcall(function()
		local directory = world.directory()
		assert(support.run(10, "mkdir", directory.path .. "/site"))
		directory.write("secret", "secret")
		create_files(directory)
		local site_path, event_loop = directory.path .. "/site", world.tools
		local limiters = { folder_operation_limiter = concurrency_limiter.create_concurrency_limiter(event_loop, 4, nil), decompression_limiter = concurrency_limiter.create_concurrency_limiter(event_loop, 1, 1000) }
		local view = create_public_folder_view(event_loop, { folder_concurrency_limiters = limiters, viewed_folder = world.folder(site_path), viewed_folder_path = site_path, is_link_target_outside = folders.is_link_target_outside })
		local website = require("web.folder_website").create_folder_website(event_loop, function(message) error(message, 0) end, { open_website_folder = function(callback) return results.deliver_later(event_loop, callback, results.success(view)) end, url_path_prefix_names = {},
			find_media_type = require("web.media_types").create_media_type_finder(assert(support.files.read_file(support.root .. "/data/net/media-types.txt"))), find_entry_name_error = folders.find_name_error, listing_time_zone = require("times.time_zones").utc,
			folder_listing_limiter = concurrency_limiter.create_concurrency_limiter(event_loop, 1, nil), large_listing_limiter = least_recently_used_limiter.create_least_recently_used_limiter(1),
			decompressed_response_limiter = least_recently_used_limiter.create_least_recently_used_limiter(1) })
		local server = assert(require("web.public_http_server").start_public_http_server(event_loop, error, { listen_for_connections = require("linux.listeners").create_listen_function(world.c, world.memory, world.sockets, error), public_listen_addresses = { "localhost" }, requested_port = 0,
			allowed_host_names = { "site.example" }, http_request_handler = website }))
		world.also_close(server.close_http_server)
		local site = { world = world, view = view, server = server }
		-- Returns { received = what has arrived so far, is_ended }.
		function site.open_connection(sent_text)
			local connection = { received = "", is_ended = false }
			world.to(server.listening_port).open(function(stream, error_message)
				if not stream then error(error_message) end
				connection.stream = stream
				stream:write(sent_text)
				stream:watch(function()
					while connection.is_receiving ~= false do
						local bytes, read_error = stream:read(65536)
						if not bytes then
							if read_error then
								connection.is_ended = true
								stream:close()
							end
							return
						end
						if bytes == "" then return end
						connection.received = connection.received .. bytes
					end
				end, "r")
			end)
			return connection
		end
		-- Returns the status, the body and the whole head.
		function site.request(path, header_lines, method, host)
			local connection = site.open_connection(("%s %s HTTP/1.1\r\nHost: %s\r\n%s\r\n"):format(method or "GET", path, host or "localhost", header_lines or ""))
			world.run(function() return connection.is_ended end, function() return path end)
			local head, body = connection.received:match("^(.-\r\n)\r\n(.*)$")
			return tonumber(head:match("^HTTP/1%.1 (%d+)")), body, head
		end
		check(site, directory)
	end, support.traceback)
	world.close()
	if not is_success then error(error_message, 0) end
end

local function create_link_in_site(directory, link_target, link_path) assert(support.run(10, "ln", "-s", link_target, directory.path .. "/site/" .. link_path)) end

function M.visitors_reach_nothing_outside()
	with_served_folder(function(directory)
		assert(support.run(10, "mkdir", directory.path .. "/site/sub"))
		directory.write("site/a.txt", "a")
		create_link_in_site(directory, "../secret", "out")
		create_link_in_site(directory, "..", "parent")
		create_link_in_site(directory, directory.path .. "/secret", "absolute_out")
		create_link_in_site(directory, "loop", "loop")
		create_link_in_site(directory, "../../secret", "sub/out")
		create_link_in_site(directory, "../a.txt", "sub/in")
		create_link_in_site(directory, directory.path .. "/site/a.txt", "sub/absolute_in")
		assert(support.run(10, "mkfifo", directory.path .. "/site/pipe"))
	end, function(site)
		for _, path in ipairs({ "/out", "/parent/secret", "/parent/", "/absolute_out", "/loop", "/sub/out", "/pipe", "/../secret", "/%2e%2e/secret", "/sub/..%2f..%2fsecret", "/sub/%2e%2e/%2e%2e/secret", "/..%5csecret", "/a.txt%00", "/a.txt/", "//etc/passwd" }) do
			local status, body = site.request(path)
			eq(status, 404, path)
			assert(not body:find("secret", 1, true), path)
		end
		for _, path in ipairs({ "/sub/in", "/sub/absolute_in" }) do
			local status, body = site.request(path)
			eq(status, 200, path)
			eq(body, "a", path)
		end
		local _, listing = site.request("/")
		assert(not listing:find("secret", 1, true) and not listing:find("pipe", 1, true), listing)
	end)
end

function M.visitors_change_nothing()
	with_served_folder(function(directory) directory.write("site/a.txt", "a") end, function(site, directory)
		for _, method in ipairs({ "POST", "PUT", "DELETE", "PATCH", "MKCOL", "OPTIONS" }) do eq((site.request("/a.txt", "Content-Length: 0\r\n", method)), 405, method) end
		eq(directory.read("site/a.txt"), "a")
		local file = site.world.value(function(callback) return folders.get_entry_by_name(site.view, "a.txt", callback) end)
		for _, change in ipairs({ "add_file", "add_file_in_chunks", "add_folder", "add_link", "add_hard_link" }) do eq(site.view[change], nil, change) end
		for _, change in ipairs({ "remove", "rename", "move" }) do eq(file[change], nil, change) end
		for _, change in ipairs({ "replace", "replace_in_chunks", "set_is_program" }) do eq(file.file[change], nil, change) end
	end)
end

-- Otherwise any web page could read the folder through a host name that leads to this computer.
function M.only_known_host_names_are_answered()
	with_served_folder(function(directory) directory.write("site/a.txt", "a") end, function(site)
		for host, status in pairs({ ["localhost:80"] = 200, ["127.0.0.1"] = 200, ["[::1]:80"] = 200, ["Site.Example:80"] = 200, ["evil.example"] = 421, ["localhost.evil.example"] = 421, ["127.0.0.1.evil.example"] = 421 }) do
			eq((site.request("/a.txt", nil, nil, host)), status, host)
		end
	end)
end

function M.parts_of_files()
	local content = {}
	for index = 1, 200000 do content[index] = ("%07d\n"):format(index) end
	content = table.concat(content)
	with_served_folder(function(directory) directory.write("site/a.mp4", content) end, function(site)
		local status, body, head = site.request("/a.mp4")
		eq(status, 200)
		assert(body == content)
		assert(head:find("\r\nContent-Type: video/mp4\r\n", 1, true), head)
		local entity_tag = assert(head:match("\r\nETag: ([^\r]+)"))
		for range, expected in pairs({ ["0-7"] = content:sub(1, 8), ["1599992-"] = content:sub(-8), ["-16"] = content:sub(-16), ["800000-1500000"] = content:sub(800001, 1500001), ["1599999-9999999"] = "\n" }) do
			local range_status, range_body, range_head = site.request("/a.mp4", "Range: bytes=" .. range .. "\r\nIf-Range: " .. entity_tag .. "\r\n")
			eq(range_status, 206, range)
			assert(range_body == expected, range)
			assert(range_head:find("\r\nContent%-Range: bytes %d+%-%d+/1600000\r\n"), range_head)
		end
		eq((site.request("/a.mp4", "Range: bytes=1600000-\r\n")), 416)
		eq((site.request("/a.mp4", 'Range: bytes=0-7\r\nIf-Range: "other"\r\n')), 200)
		eq((site.request("/a.mp4", "If-None-Match: " .. entity_tag .. "\r\n")), 304)
		local head_status, head_body = site.request("/a.mp4", nil, "HEAD")
		eq(head_status, 200)
		eq(head_body, "")
	end)
end

function M.pages_of_a_folder()
	with_served_folder(function(directory)
		assert(support.run(10, "mkdir", directory.path .. "/site/a & b", directory.path .. "/site/list"))
		directory.write("site/a & b/index.html", "<p>index")
		directory.write("site/list/<i>:#?.txt", "odd")
		directory.write("site/404.html", "<p>missing")
		directory.write("site/a.js.gz", "compressed")
		directory.write("site/a.tar.gz", "compressed")
	end, function(site)
		local status, _, head = site.request("/a%20&%20b?x=1")
		eq(status, 302)
		local location = assert(head:match("\r\nLocation: ([^\r]+)"))
		assert(not location:find("//", 1, true) and location:find("?x=1", 1, true), location)
		local index_status, index_body, index_head = site.request("/a%20&%20b/")
		eq(index_status, 200)
		eq(index_body, "<p>index")
		for name, value in pairs({ ["Cross-Origin-Opener-Policy"] = "same-origin", ["Cross-Origin-Embedder-Policy"] = "require-corp", ["Cross-Origin-Resource-Policy"] = "cross-origin" }) do
			assert(index_head:find("\r\n" .. name .. ": " .. value .. "\r\n", 1, true), name)
		end
		local _, listing = site.request("/list/")
		assert(listing:find("&lt;i&gt;:#?.txt</a>", 1, true) and not listing:find("<i>", 1, true), listing)
		local _, odd = site.request("/list/" .. assert(listing:match('href="%./([^"]+)"')))
		eq(odd, "odd")
		local missing_status, missing_body = site.request("/nothing")
		eq(missing_status, 404)
		eq(missing_body, "<p>missing")
		local _, _, script_head = site.request("/a.js.gz")
		assert(script_head:find("\r\nContent-Encoding: gzip\r\n", 1, true) and script_head:find("\r\nContent-Type: text/javascript", 1, true), script_head)
		local _, _, archive_head = site.request("/a.tar.gz")
		assert(not archive_head:find("Content-Encoding", 1, true), archive_head)
	end)
end

function M.many_connections_keep_nobody_out()
	with_served_folder(function(directory)
		directory.write("site/a.txt", "a")
		directory.write("site/large", ("x"):rep(20000000))
	end, function(site)
		local function open_connections(text)
			local connections = {}
			for index = 1, 600 do
				connections[index] = site.open_connection(text)
				connections[index].is_receiving = false
			end
			site.world.run(function()
				for _, connection in ipairs(connections) do if not connection.stream then return false end end
				return true
			end)
			for _ = 1, 5 do eq((site.request("/a.txt")), 200) end
			for _, connection in ipairs(connections) do connection.stream:close() end
		end
		open_connections("")
		open_connections("GET / HTTP/1.1\r\nHost: localhost\r\n")
		open_connections("GET /large HTTP/1.1\r\nHost: localhost\r\n\r\n")
	end)
end

function M.a_folder_is_read_once_for_many_visitors()
	with_served_folder(function(directory) directory.write("site/a.txt", "a") end, function(site)
		local list, list_count = site.view.list, 0
		site.view.list = function(callback)
			list_count = list_count + 1
			return list(callback)
		end
		local connections = {}
		for index = 1, 50 do connections[index] = site.open_connection("GET / HTTP/1.1\r\nHost: localhost\r\n\r\n") end
		site.world.run(function()
			for _, connection in ipairs(connections) do if not connection.is_ended then return false end end
			return true
		end)
		for _, connection in ipairs(connections) do assert(connection.received:find("a.txt", 1, true)) end
		assert(list_count < 25, list_count)
	end)
end

function M.the_least_recently_used_holder_gives_up()
	local limiter, given_up = least_recently_used_limiter.create_least_recently_used_limiter(2), {}
	local function add(name) return limiter.add_holder(function() given_up[#given_up + 1] = name end) end
	local first = add("first")
	local second = add("second")
	first.mark_holder_used()
	add("third")
	eq(table.concat(given_up, " "), "second")
	second.mark_holder_used()
	first.remove_holder()
	add("fourth")
	eq(table.concat(given_up, " "), "second")
	add("fifth")
	eq(table.concat(given_up, " "), "second third")
end

function M.slots_are_revoked_only_while_others_wait()
	local now_ms, scheduled_functions, events = 0, {}, {}
	local function run_until(time_ms)
		now_ms = time_ms
		local due_functions = {}
		repeat
			due_functions = {}
			for index = #scheduled_functions, 1, -1 do if scheduled_functions[index].time_ms <= now_ms then table.insert(due_functions, 1, table.remove(scheduled_functions, index)) end end
			for _, due_function in ipairs(due_functions) do due_function.run() end
		until #due_functions == 0
	end
	local limiter = concurrency_limiter.create_concurrency_limiter({ now_ms = function() return now_ms end, schedule = function(run, time_ms) scheduled_functions[#scheduled_functions + 1] = { run = run, time_ms = time_ms } end }, 1, 100)
	local function request_named_slot(slot_name) return limiter.request_slot(function() events[#events + 1] = slot_name .. " granted" end, function() events[#events + 1] = slot_name .. " revoked" end) end
	local release_first_slot = request_named_slot("first")
	run_until(0)
	run_until(1000)
	eq(table.concat(events, ", "), "first granted")
	request_named_slot("second")
	run_until(1001)
	eq(table.concat(events, ", "), "first granted, first revoked")
	release_first_slot()
	run_until(1002)
	eq(table.concat(events, ", "), "first granted, first revoked, second granted")
end

-- Pages that a browser has stored for an origin, and its permissions, would otherwise pass from one to the other.
function M.a_port_serves_either_the_app_or_folders()
	local directory = support.directory()
	local function create_ports() return require("pdog.browser_origin_ports").create_browser_origin_ports(support.files, directory.path .. "/ports", error) end
	eq(create_ports().claim_port(8000, "folder"), nil)
	eq(create_ports().claim_port(8000, "folder"), nil)
	assert(create_ports().claim_port(8000, "app page"))
	eq(create_ports().claim_port(8001, "app page"), nil)
	assert(create_ports().claim_port(8001, "folder"))
	directory.remove()
end

return M
