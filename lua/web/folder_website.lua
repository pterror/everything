-- Answers HTTP requests with the files of a folder, as a website: for a folder its index.html, or else a list of what is in it. Visitors can
-- only read. What they can reach is decided by the folder that this is given.
--: local compressed_streams = require("files.decompressed_random_access")
--: local concurrency_limiters = require("concurrency_limiter")
local days = require("times.days")
--: local folders = require("folders.folder")
local hash = require("web.hash")
local http = require("web.http")
local http_client = require("net.http")
--: local http_request_handlers = require("web.http_request_handler")
local json = require("web.json")
--: local least_recently_used_limiters = require("least_recently_used_limiter")
local path_lookup = require("folders.path_lookup")
local percent_encoding = require("web.percent_encoding")
local results = require("results")
local time_zones = require("times.time_zones")

--: local ChunkStream = compressed_streams.ChunkStream
--: local HttpHeader = http.HttpHeader
--: local StreamedHttpResponse = http_request_handlers.StreamedHttpResponse

local M = {}

-- How much of a file is read at once. This is what each connection keeps in memory.
local FILE_CHUNK_BYTES = 2 ^ 18
-- How much of a text is looked at to find out whether it's UTF-8.
local MAX_INSPECTED_TEXT_BYTES = 2 ^ 16
-- Larger folders are listed in the order in which the storage returns the entries, because sorting them would take too long at once.
local MAX_SORTED_ENTRIES = 10000
-- Longer listings count for large_listing_limiter.
local MAX_SMALL_LISTING_BYTES = 2 ^ 18
-- Further requests for listings fail at once, so that not all connections of the server wait for folders that take long to read.
local MAX_REQUESTS_WAITING_FOR_LISTINGS = 128

-- As the pages can then use SharedArrayBuffer and precise timers (https://web.dev/articles/coop-coep), and other sites can embed the files.
local CROSS_ORIGIN_HEADERS = { { "Cross-Origin-Opener-Policy", "same-origin" }, { "Cross-Origin-Embedder-Policy", "require-corp" }, { "Cross-Origin-Resource-Policy", "cross-origin" } }
--: is(CROSS_ORIGIN_HEADERS, List(HttpHeader))

-- Files with these extensions are sent as the content that is compressed in them.
local CONTENT_ENCODINGS_BY_EXTENSION = { gz = "gzip", svgz = "gzip", br = "br" } --: is(CONTENT_ENCODINGS_BY_EXTENSION, Map(String, String))

-- The properties of a file that name its media type: extended attributes "user.NAME" on Linux. The first one counts.
local MEDIA_TYPE_PROPERTY_NAMES = { "Content-Type", "mime_type" }

-- open_website_folder(callback): Called for each request. The folder has to show links as they are, and may only contain what visitors can
--   read.
-- url_path_prefix_names: The folder is at "/a/b/" if these are "a" and "b", and there is nothing outside of that.
-- find_media_type(file_name): nil if the name doesn't tell it.
-- find_entry_name_error: find_name_error of folders.folder.
-- folder_listing_limiter: Limits how many folders are read at the same time.
-- large_listing_limiter, decompressed_response_limiter: Limit how many large listings are in memory, and how many files are sent that have to
--   be decompressed, because each keeps the state of its decompression. A response that has to give up ends, so that visitors who
--   receive slowly can't keep others waiting.
--: FolderWebsiteOptions = { open_website_folder = Function({ results.ResultCallback(folders.Folder) }, { results.Operation }), url_path_prefix_names = List(String),
--:   find_media_type = Function({ String }, { Optional(String) }), find_entry_name_error = Function({ String }, { Optional(String) }), listing_time_zone = time_zones.TimeZone,
--:   folder_listing_limiter = concurrency_limiters.ConcurrencyLimiter,
--:   large_listing_limiter = least_recently_used_limiters.LeastRecentlyUsedLimiter, decompressed_response_limiter = least_recently_used_limiters.LeastRecentlyUsedLimiter }
--: is_data_type(FolderWebsiteOptions)
--: SortableListingRow = { is_folder_row = Boolean, lowercase_entry_name = String, row_html = String }
-- The HTML of a folder, which all responses share that were waiting for it.
-- html_parts: nil once large_listing_limiter has made it give up.
-- limited_holder: nil if it isn't large.
--: RenderedListing = { html_parts = Optional(List(String)), limited_holder = Optional(least_recently_used_limiters.LimitedHolder), response_count = Number }
--: RenderedListingCallback = Function({ Optional(RenderedListing), Optional(results.ErrorResult) }, {})
-- Requests that came while the folder was being read for earlier ones. They get the next result.
-- listed_folder: As the last of them has opened it.
--: ListingBatch = { listing_request_callbacks = List(RenderedListingCallback), listed_folder = folders.Folder }

local function create_stream_from_text(event_loop, text)
	--: is(event_loop, results.EventLoop); is(text, String)
	--: returns(ChunkStream)
	local remaining_text = text
	return { read_next_chunk = function(callback)
		local chunk = remaining_text
		remaining_text = ""
		return results.deliver_later(event_loop, callback, results.success(chunk))
	end, close_chunk_stream = function() remaining_text = "" end }
end

local function escape_html(text)
	--: is(text, String)
	--: returns(String)
	return (text:gsub("[&<>\"']", { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;", ['"'] = "&quot;", ["'"] = "&#39;" }))
end

local WEEKDAY_NAMES, MONTH_NAMES = { "Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun" }, { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }
-- IMF-fixdate of RFC 9110, section 5.6.7.
local function http_date_from_unix_seconds(unix_seconds)
	--: is(unix_seconds, Number)
	--: returns(String)
	local day, hour, minute, second = days.date_and_time_from_clock(math.floor(unix_seconds))
	return ("%s, %02d %s %04d %02d:%02d:%02d GMT"):format(WEEKDAY_NAMES[days.weekday_from_day_number(days.day_number_from_day(day))] or "", day.day, MONTH_NAMES[day.month] or "", day.year, hour, minute, second)
end

-- Without the end of a character that the text may contain only in part.
local function is_utf8_start(text)
	--: is(text, String)
	--: returns(Boolean)
	return json.is_utf8((text:gsub("[\192-\255][\128-\191]?[\128-\191]?$", "", 1)))
end

-- Returns whether the browser's copy is still current (RFC 9110, section 13.2.2).
local function is_not_modified(request, entity_tag, changed_at_unix_seconds)
	--: is(request, http.HttpRequest); is(entity_tag, Optional(String)); is(changed_at_unix_seconds, Optional(Number))
	--: returns(Boolean)
	local if_none_match, if_modified_since = request.headers["if-none-match"], request.headers["if-modified-since"]
	if if_none_match then
		for quoted_tag in if_none_match:gmatch('"[^"]*"') do if quoted_tag == entity_tag then return true end end
		return if_none_match == "*"
	end
	local known_change = if_modified_since and http_client.unix_seconds_from_http_date(if_modified_since)
	return known_change ~= nil and changed_at_unix_seconds ~= nil and math.floor(changed_at_unix_seconds) <= known_change
end

function M.create_folder_website(event_loop, log, options)
	--: is(event_loop, results.EventLoop); is(log, Function({ String }, {})); is(options, FolderWebsiteOptions)
	--: returns(http_request_handlers.HttpRequestHandler)
	local url_path_prefix_names = options.url_path_prefix_names

	local function create_text_response(request, status, media_type, text, additional_headers)
		--: is(request, http.HttpRequest); is(status, Number); is(media_type, String); is(text, String); is(additional_headers, List(HttpHeader))
		--: returns(StreamedHttpResponse)
		local headers = { { "Content-Type", media_type .. "; charset=utf-8" }, { "Cache-Control", "no-cache" } } --: is(headers, List(HttpHeader))
		for _, header_list in ipairs({ CROSS_ORIGIN_HEADERS, additional_headers }) do for _, header in ipairs(header_list) do headers[#headers + 1] = header end end
		return { response_status = status, response_headers = headers, response_content_length = #text, response_body_stream = request.method ~= "HEAD" and create_stream_from_text(event_loop, text) or nil }
	end
	local function create_error_response(request, status, message)
		--: is(request, http.HttpRequest); is(status, Number); is(message, String)
		--: returns(StreamedHttpResponse)
		return create_text_response(request, status, "text/plain", message .. "\n", {})
	end
	-- Visitors aren't told the reason, because it can contain paths of this computer.
	local function create_failure_response(request, error_result)
		--: is(request, http.HttpRequest); is(error_result, results.ErrorResult)
		--: returns(StreamedHttpResponse)
		if error_result.discriminator == "stopped" then return create_error_response(request, 503, "Too much is being requested at the moment.") end
		log("can't answer a request: " .. results.error_message_from_result(error_result))
		return create_error_response(request, error_result.discriminator == "not now" and 503 or 500, "This can't be read at the moment.")
	end

	-- Calls back with the media type that the properties of the file name, or else its name.
	local function find_media_type_of_file(steps, file_entry, file_name, callback)
		--: is(steps, results.OperationSequence); is(file_entry, folders.FileEntry); is(file_name, String); is(callback, Function({ Optional(String) }, {}))
		--: returns()
		local list_properties = file_entry.file.list_properties
		if not list_properties then return callback(options.find_media_type(file_name)) end
		steps.set_current_operation(list_properties(function(list_result)
			-- A file without readable properties still has its name.
			local properties = list_result.discriminator == "done" and list_result.value or {}
			for _, property_name in ipairs(MEDIA_TYPE_PROPERTY_NAMES) do
				for _, property in ipairs(properties) do
					if property.discriminator == "text" and property.name == property_name and #property.text <= 200 and property.text:find("^[%w!#$&^_.+-]+/[%w!#$&^_.+-]+[ -~]*$") then return callback(property.text) end
				end
			end
			callback(options.find_media_type(file_name))
		end))
	end

	-- first_chunk: Of the range. Reads the others only when they are asked for.
	local function create_file_stream(first_file_entry, first_chunk, start_offset, end_offset)
		--: is(first_file_entry, folders.FileEntry); is(first_chunk, String); is(start_offset, Number); is(end_offset, Optional(Number))
		--: returns(ChunkStream)
		-- file_entry: nil once it isn't needed any more, because the file can keep the state of a decompression.
		local file_entry, limited_holder, has_given_up = first_file_entry, nil, false --: is(file_entry, Optional(folders.FileEntry)); is(limited_holder, Optional(least_recently_used_limiters.LimitedHolder))
		local reading_operation = nil --: is(reading_operation, Optional(results.Operation))
		local unsent_first_chunk, next_offset, is_at_end = first_chunk, start_offset + #first_chunk, false --: is(unsent_first_chunk, Optional(String))
		local function release_file()
			--: returns()
			is_at_end, file_entry = true, nil
			if limited_holder then limited_holder.remove_holder() end
		end
		local function release_file_at_end(read_byte_count, requested_byte_count)
			--: is(read_byte_count, Number); is(requested_byte_count, Number)
			--: returns()
			if end_offset and next_offset >= end_offset or not end_offset and read_byte_count < requested_byte_count then release_file() end
		end
		release_file_at_end(#first_chunk, FILE_CHUNK_BYTES)
		if not is_at_end and first_file_entry.file.unpacked_bytes_before_start then
			limited_holder = options.decompressed_response_limiter.add_holder(function()
				has_given_up = true
				if reading_operation then reading_operation.cancel() end
				release_file()
			end)
		end
		return { read_next_chunk = function(callback)
			local chunk = unsent_first_chunk
			unsent_first_chunk = nil
			if chunk and chunk ~= "" then return results.deliver_later(event_loop, callback, results.success(chunk)) end
			if has_given_up then return results.deliver_later(event_loop, callback, { discriminator = "stopped" }) end
			local read_file_entry = file_entry
			if is_at_end or not read_file_entry then return results.deliver_later(event_loop, callback, results.success("")) end
			if limited_holder then limited_holder.mark_holder_used() end
			local byte_count = end_offset and math.min(FILE_CHUNK_BYTES, end_offset - next_offset) or FILE_CHUNK_BYTES
			local operation = read_file_entry.file.read_part({ from_byte = next_offset, byte_count = byte_count }, function(part_result)
				reading_operation = nil
				if part_result.discriminator ~= "done" then return callback(part_result) end
				if end_offset and #part_result.value < byte_count then return callback(results.failed("“" .. read_file_entry.name .. "” is shorter than expected")) end
				next_offset = next_offset + #part_result.value
				release_file_at_end(#part_result.value, byte_count)
				callback(part_result)
			end)
			reading_operation = operation
			return operation
		end, close_chunk_stream = function()
			unsent_first_chunk = nil
			release_file()
		end }
	end

	-- status: 200, or that of a page for errors, which is always sent completely.
	local function respond_with_file(steps, request, file_entry, status, callback)
		--: is(steps, results.OperationSequence); is(request, http.HttpRequest); is(file_entry, folders.FileEntry); is(status, Number); is(callback, Function({ StreamedHttpResponse }, {}))
		--: returns()
		local file, size_bytes, changed_at_unix_seconds = file_entry.file, file_entry.file.size_bytes, file_entry.file.changed_at_unix_seconds
		local headers = { { "Cache-Control", "no-cache" } } --: is(headers, List(HttpHeader))
		for _, header in ipairs(CROSS_ORIGIN_HEADERS) do headers[#headers + 1] = header end
		local is_identified = file.version ~= nil or file_entry.entity_tag ~= "" or changed_at_unix_seconds ~= nil
		local entity_tag = is_identified and size_bytes and '"' .. hash.hex_from_bytes(hash.sha256(("%s\0%s\0%.0f\0%s"):format(file.version or "", file_entry.entity_tag, size_bytes, tostring(changed_at_unix_seconds)))):sub(1, 32) .. '"' or nil
		if entity_tag then headers[#headers + 1] = { "ETag", entity_tag } end
		if changed_at_unix_seconds then headers[#headers + 1] = { "Last-Modified", http_date_from_unix_seconds(changed_at_unix_seconds) } end
		if status == 200 and is_not_modified(request, entity_tag, changed_at_unix_seconds) then
			return callback({ response_status = 304, response_headers = headers, response_content_length = nil, response_body_stream = nil })
		end
		local start_offset, end_offset = 0, size_bytes
		if size_bytes then
			headers[#headers + 1] = { "Accept-Ranges", "bytes" }
			if status == 200 and request.method == "GET" then
				local range_start, range_end = http.parse_range(request, size_bytes, entity_tag)
				if range_end == true then
					local response = create_error_response(request, 416, "The file has no such part.")
					response.response_headers[#response.response_headers + 1] = { "Content-Range", ("bytes */%.0f"):format(size_bytes) }
					return callback(response)
				end
				if range_start and type(range_end) == "number" then
					status, start_offset, end_offset = 206, range_start, range_end
					headers[#headers + 1] = { "Content-Range", ("bytes %.0f-%.0f/%.0f"):format(range_start, range_end - 1, size_bytes) }
				end
			end
		end
		local name_without_extension, extension = file_entry.name:match("^(.+)%.([^.]+)$")
		local content_encoding, decoded_name = extension and CONTENT_ENCODINGS_BY_EXTENSION[extension:lower()], file_entry.name
		-- An archive is downloaded as it is.
		if name_without_extension and name_without_extension:lower():find("%.tar$") then content_encoding = nil end
		if content_encoding and extension and name_without_extension then
			headers[#headers + 1] = { "Content-Encoding", content_encoding }
			if extension:lower() ~= "svgz" then decoded_name = name_without_extension end
		end
		find_media_type_of_file(steps, file_entry, decoded_name, function(media_type)
			local first_chunk_bytes = end_offset and math.min(FILE_CHUNK_BYTES, end_offset - start_offset) or FILE_CHUNK_BYTES
			local function respond_with_first_chunk(first_chunk)
				--: is(first_chunk, String)
				--: returns()
				local inspected_text = first_chunk:sub(1, MAX_INSPECTED_TEXT_BYTES)
				-- A page or style sheet that is ASCII up to here can still say by itself which encoding the rest has.
				local is_charset_known = media_type ~= "text/html" and media_type ~= "text/css" or inspected_text:find("[\128-\255]") ~= nil
				local is_text = media_type ~= nil and media_type:find("^text/[^;]+$") ~= nil and not content_encoding and start_offset == 0
				-- Without the header, the browser finds out the type itself.
				if media_type then headers[#headers + 1] = { "Content-Type", media_type .. (is_text and is_charset_known and is_utf8_start(inspected_text) and "; charset=utf-8" or "") } end
				callback({ response_status = status, response_headers = headers, response_content_length = end_offset and end_offset - start_offset or nil,
					response_body_stream = request.method ~= "HEAD" and create_file_stream(file_entry, first_chunk, start_offset, end_offset) or nil })
			end
			if first_chunk_bytes == 0 then return respond_with_first_chunk("") end
			-- Before the head of the response is sent, so that a file that can't be read gets the status of an error.
			steps.set_current_operation(file.read_part({ from_byte = start_offset, byte_count = first_chunk_bytes }, function(part_result)
				if part_result.discriminator ~= "done" then return callback(create_failure_response(request, part_result)) end
				if end_offset and #part_result.value < first_chunk_bytes then return callback(create_failure_response(request, results.failed("“" .. file_entry.name .. "” is shorter than expected"))) end
				respond_with_first_chunk(part_result.value)
			end))
		end)
	end

	local function respond_with_not_found(steps, request, website_folder, callback)
		--: is(steps, results.OperationSequence); is(request, http.HttpRequest); is(website_folder, folders.Folder); is(callback, Function({ StreamedHttpResponse }, {}))
		--: returns()
		steps.set_current_operation(path_lookup.find_entry_at_path({ website_folder }, { "404.html" }, function(find_result)
			local found_entry = find_result.discriminator == "done" and find_result.value or nil
			local page_entry = found_entry and found_entry.file_entry_at_path
			if page_entry then return respond_with_file(steps, request, page_entry, 404, callback) end
			callback(create_error_response(request, 404, "Not found."))
		end))
	end

	local function list_row_from_entry(entry)
		--: is(entry, folders.Entry)
		--: returns(String)
		local is_folder, size_text, time_html = entry.discriminator == "folder", "", ""
		local changed_at_unix_seconds = nil --: is(changed_at_unix_seconds, Optional(Number))
		if entry.discriminator == "file" then
			changed_at_unix_seconds = entry.file.changed_at_unix_seconds
			if entry.file.size_bytes then size_text = ("%.0f"):format(entry.file.size_bytes) end
		elseif entry.discriminator == "folder" then changed_at_unix_seconds = entry.changed_at_unix_seconds
		else size_text = "" end
		if changed_at_unix_seconds then
			local day, hour, minute, second = days.date_and_time_from_clock(math.floor(time_zones.clock_from_unix_seconds(options.listing_time_zone, changed_at_unix_seconds)))
			time_html = ("%04d-%02d-%02d %02d:%02d:%02d"):format(day.year, day.month, day.day, hour, minute, second)
		end
		local suffix = is_folder and "/" or ""
		-- "./", because a name can look like the scheme of a URL, such as "a:b".
		return '<tr><td><a href="./' .. http_client.percent_encode(entry.name) .. suffix .. '">' .. escape_html(entry.name) .. suffix .. "</a></td><td>" .. size_text .. "</td><td>" .. time_html .. "</td></tr>\n"
	end
	-- Whether visitors can open the entry. What a link inside of the folder leads to isn't looked up.
	local function is_listed_entry(entry)
		--: is(entry, folders.Entry)
		--: returns(Boolean)
		return entry.discriminator == "file" or entry.discriminator == "folder" or entry.discriminator == "link" and entry.link_target ~= ""
	end

	local function create_listing_stream(rendered_listing)
		--: is(rendered_listing, RenderedListing)
		--: returns(ChunkStream)
		local next_part_index, is_closed = 1, false
		rendered_listing.response_count = rendered_listing.response_count + 1
		return { read_next_chunk = function(callback)
			local html_parts, limited_holder = rendered_listing.html_parts, rendered_listing.limited_holder
			if is_closed or not html_parts then return results.deliver_later(event_loop, callback, { discriminator = "stopped" }) end
			if limited_holder then limited_holder.mark_holder_used() end
			next_part_index = next_part_index + 1
			return results.deliver_later(event_loop, callback, results.success(html_parts[next_part_index - 1] or ""))
		end, close_chunk_stream = function()
			if is_closed then return end
			is_closed, rendered_listing.response_count = true, rendered_listing.response_count - 1
			if rendered_listing.response_count == 0 and rendered_listing.limited_holder then rendered_listing.limited_holder.remove_holder() end
		end }
	end

	-- names_in_folder_path: Of the whole path in the URL.
	local function render_listing(folder, names_in_folder_path, callback)
		--: is(folder, folders.Folder); is(names_in_folder_path, List(String)); is(callback, RenderedListingCallback)
		--: returns()
		local title = escape_html("/" .. table.concat(names_in_folder_path, "/") .. (#names_in_folder_path > 0 and "/" or ""))
		local html_parts = { '<!DOCTYPE html>\n<html lang="en">\n<head>\n<meta charset="utf-8">\n<meta name="viewport" content="width=device-width">\n<meta name="color-scheme" content="light dark">\n<title>' .. title
			.. "</title>\n<style>body { font-family: sans-serif } th, td { text-align: start; padding-inline-end: 1.5em } td:nth-child(2) { text-align: end; font-variant-numeric: tabular-nums }</style>\n</head>\n<body>\n<h1>" .. title .. "</h1>\n"
			.. (#names_in_folder_path > #url_path_prefix_names and '<p><a href="../">Parent folder</a></p>\n' or "") .. "<table>\n<thead><tr><th>Name</th><th>Size in bytes</th><th>Last modified</th></tr></thead>\n<tbody>\n" }
		--: is(html_parts, List(String))
		-- sortable_rows: Not in html_parts yet.
		local sortable_rows, listing_byte_count, row_count = {}, 0, 0 --: is(sortable_rows, List(SortableListingRow))
		local function add_rows_to_html()
			--: returns()
			local rows_html = {} --: is(rows_html, List(String))
			for index, sortable_row in ipairs(sortable_rows) do rows_html[index] = sortable_row.row_html end
			sortable_rows = {}
			html_parts[#html_parts + 1] = #rows_html > 0 and table.concat(rows_html) or nil
			listing_byte_count = listing_byte_count + #(html_parts[#html_parts] or "")
		end
		local release_slot = nil --: is(release_slot, Optional(Function({}, {})))
		local function on_list_page(list_result)
			--: is(list_result, results.Result(results.ListPage(folders.Entry)))
			if list_result.discriminator ~= "done" then
				if release_slot then release_slot() end
				return callback(nil, list_result)
			end
			-- Only the rows are kept, because entries need much more memory.
			for _, entry in ipairs(list_result.value.items) do
				if is_listed_entry(entry) then
					row_count = row_count + 1
					local sortable_row = { is_folder_row = entry.discriminator == "folder", lowercase_entry_name = entry.name:lower(), row_html = list_row_from_entry(entry) } --: is(sortable_row, SortableListingRow)
					sortable_rows[#sortable_rows + 1] = sortable_row
				end
			end
			if row_count > MAX_SORTED_ENTRIES then add_rows_to_html() end
			local list_more = list_result.value.list_more
			if list_more then
				list_more(on_list_page)
				return
			end
			table.sort(sortable_rows, function(first_row, second_row)
				--: is(first_row, SortableListingRow); is(second_row, SortableListingRow)
				if first_row.is_folder_row ~= second_row.is_folder_row then return first_row.is_folder_row end
				if first_row.lowercase_entry_name ~= second_row.lowercase_entry_name then return first_row.lowercase_entry_name < second_row.lowercase_entry_name end
				return first_row.row_html < second_row.row_html
			end)
			add_rows_to_html()
			html_parts[#html_parts + 1] = "</tbody>\n</table>\n</body>\n</html>\n"
			if release_slot then release_slot() end
			local rendered_listing = { html_parts = html_parts, limited_holder = nil, response_count = 0 } --: is(rendered_listing, RenderedListing)
			if listing_byte_count > MAX_SMALL_LISTING_BYTES then rendered_listing.limited_holder = options.large_listing_limiter.add_holder(function() rendered_listing.html_parts = nil end) end
			callback(rendered_listing, nil)
			-- If no response has used it.
			if rendered_listing.response_count == 0 and rendered_listing.limited_holder then rendered_listing.limited_holder.remove_holder() end
		end
		--: is(on_list_page, results.ResultCallback(results.ListPage(folders.Entry)))
		release_slot = options.folder_listing_limiter.request_slot(function() folder.list(on_list_page) end, function() end)
	end

	local requests_waiting_for_listings = 0
	-- By the path in the URL. A folder that is being read has an entry here.
	local listing_batches = {} --: is(listing_batches, Map(String, ListingBatch))
	local function render_for_requests(url_path, names_in_folder_path, listing_batch)
		--: is(url_path, String); is(names_in_folder_path, List(String)); is(listing_batch, ListingBatch)
		--: returns()
		listing_batches[url_path] = { listing_request_callbacks = {}, listed_folder = listing_batch.listed_folder }
		render_listing(listing_batch.listed_folder, names_in_folder_path, function(rendered_listing, error_result)
			for _, listing_request_callback in ipairs(listing_batch.listing_request_callbacks) do listing_request_callback(rendered_listing, error_result) end
			local next_batch = listing_batches[url_path]
			listing_batches[url_path] = nil
			if next_batch and #next_batch.listing_request_callbacks > 0 then render_for_requests(url_path, names_in_folder_path, next_batch) end
		end)
	end
	-- However many visitors request the same folder at the same time, it's read once, and then once more for those that came meanwhile.
	local function request_listing(folder, names_in_folder_path, callback)
		--: is(folder, folders.Folder); is(names_in_folder_path, List(String)); is(callback, RenderedListingCallback)
		--: returns(results.Operation)
		local url_path, is_waiting = table.concat(names_in_folder_path, "/"), true
		local function stop_waiting()
			--: returns()
			if is_waiting then is_waiting, requests_waiting_for_listings = false, requests_waiting_for_listings - 1 end
		end
		local function on_listing_rendered(rendered_listing, error_result)
			if not is_waiting then return end
			stop_waiting()
			callback(rendered_listing, error_result)
		end
		--: is(on_listing_rendered, RenderedListingCallback)
		requests_waiting_for_listings = requests_waiting_for_listings + 1
		if requests_waiting_for_listings > MAX_REQUESTS_WAITING_FOR_LISTINGS then
			return results.deliver_later(event_loop, function(stopped) on_listing_rendered(nil, stopped.discriminator ~= "done" and stopped or nil) end, { discriminator = "stopped" })
		end
		local next_batch = listing_batches[url_path]
		if next_batch then
			next_batch.listed_folder = folder
			table.insert(next_batch.listing_request_callbacks, on_listing_rendered)
		else render_for_requests(url_path, names_in_folder_path, { listing_request_callbacks = { on_listing_rendered }, listed_folder = folder }) end
		return { cancel = stop_waiting }
	end

	local function respond_with_listing(steps, request, folder, names_in_folder_path, callback)
		--: is(steps, results.OperationSequence); is(request, http.HttpRequest); is(folder, folders.Folder); is(names_in_folder_path, List(String)); is(callback, Function({ StreamedHttpResponse }, {}))
		--: returns()
		steps.set_current_operation(request_listing(folder, names_in_folder_path, function(rendered_listing, error_result)
			if not rendered_listing then return callback(create_failure_response(request, error_result or results.failed("unknown error"))) end
			local headers = { { "Content-Type", "text/html; charset=utf-8" }, { "Cache-Control", "no-cache" } } --: is(headers, List(HttpHeader))
			for _, header in ipairs(CROSS_ORIGIN_HEADERS) do headers[#headers + 1] = header end
			callback({ response_status = 200, response_headers = headers, response_content_length = nil, response_body_stream = request.method ~= "HEAD" and create_listing_stream(rendered_listing) or nil })
		end))
	end

	-- names_in_path: Of the path in the URL, decoded and without "..".
	local function respond_with_path(steps, request, website_folder, names_in_path, is_folder_path, callback)
		--: is(steps, results.OperationSequence); is(request, http.HttpRequest); is(website_folder, folders.Folder); is(names_in_path, List(String)); is(is_folder_path, Boolean); is(callback, Function({ StreamedHttpResponse }, {}))
		--: returns()
		local names_in_website = {} --: is(names_in_website, List(String))
		for index = #url_path_prefix_names + 1, #names_in_path do names_in_website[#names_in_website + 1] = names_in_path[index] end
		steps.set_current_operation(path_lookup.find_entry_at_path({ website_folder }, names_in_website, function(find_result)
			if find_result.discriminator ~= "done" then return callback(create_failure_response(request, find_result)) end
			local found_entry = find_result.value
			local file_entry, folder_chain = found_entry and found_entry.file_entry_at_path, found_entry and found_entry.folder_chain_at_path
			if file_entry and not is_folder_path then return respond_with_file(steps, request, file_entry, 200, callback) end
			if not folder_chain then return respond_with_not_found(steps, request, website_folder, callback) end
			-- Otherwise the relative links in the page would lead to the parent folder.
			if not is_folder_path then
				local last_name = names_in_path[#names_in_path] or ""
				return callback(create_text_response(request, 302, "text/plain", "This is a folder.\n", { { "Location", "./" .. http_client.percent_encode(last_name) .. "/" .. (request.query ~= "" and "?" .. request.query or "") } }))
			end
			steps.set_current_operation(path_lookup.find_entry_at_path(folder_chain, { "index.html" }, function(index_result)
				if index_result.discriminator ~= "done" then return callback(create_failure_response(request, index_result)) end
				local index_entry, folder = index_result.value and index_result.value.file_entry_at_path, folder_chain[#folder_chain]
				if index_entry then return respond_with_file(steps, request, index_entry, 200, callback) end
				if folder then respond_with_listing(steps, request, folder, names_in_path, callback) end
			end))
		end))
	end

	return { handle_http_request = function(request, callback)
		local steps = results.create_operation_sequence()
		local function respond_later(response)
			--: is(response, StreamedHttpResponse)
			--: returns(results.Operation)
			return results.deliver_later(event_loop, function(_) callback(response) end, results.success(""))
		end
		if request.method ~= "GET" and request.method ~= "HEAD" then return respond_later(create_text_response(request, 405, "text/plain", "Only GET and HEAD are allowed.\n", { { "Allow", "GET, HEAD" } })) end
		local names_in_path, is_folder_path = {}, true --: is(names_in_path, List(String))
		-- Browsers resolve "." and ".." before they send a request, also if they are encoded.
		for encoded_name in request.path:gmatch("[^/]+") do
			local name = percent_encoding.decode(encoded_name)
			if name == ".." then names_in_path[#names_in_path] = nil
			elseif name ~= "." then
				if options.find_entry_name_error(name) then return respond_later(create_error_response(request, 404, "Not found.")) end
				names_in_path[#names_in_path + 1] = name
			end
			is_folder_path = name == "." or name == ".."
		end
		if request.path:sub(-1) == "/" then is_folder_path = true end
		for index, prefix_name in ipairs(url_path_prefix_names) do if names_in_path[index] ~= prefix_name then return respond_later(create_error_response(request, 404, "Not found.")) end end
		steps.set_current_operation(options.open_website_folder(function(open_result)
			if open_result.discriminator ~= "done" then return callback(create_failure_response(request, open_result)) end
			respond_with_path(steps, request, open_result.value, names_in_path, is_folder_path, callback)
		end))
		return steps.operation
	end }
end

return M
