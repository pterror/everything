-- A feed as Atom, RSS or JSON Feed has it.
--
--   fetched({ tools, visitor, formats, address, read_html, every_ms }) -> a feed.Feed. visitor: net.url_fetcher's. formats: net.feeds'. address: as text. read_html: a parser from pages.html's create_xml_tree_parser
--     every_ms: how often it's asked for new ones, or less often if the site says so
-- What an entry has to hear or see is what is enclosed in it. Its text is without marks.
local days = require("times.days")
local addresses = require("net.urls")
local feeds = require("feeds.feed")
local formats_of = require("net.feeds")
local html = require("pages.html")
local http = require("net.http")
local keys = require("search.item_keys")
local json = require("web.json")
local results = require("results")
local saving = require("downloads.saving")
local schema = require("net.json_schema")
local rfc3339 = require("services.rfc3339")
local visiting = require("net.url_fetcher")
local xml = require("net.xml")

--: local Json = json.Json
--: Options = { tools = results.EventLoop, visitor = visiting.UrlFetcher, formats = formats_of.FeedFormats, address = String, read_html = Function({ String }, { xml.XmlElement }), every_ms = Number }
--: Read = { about = feeds.About, entries = List(feeds.Entry) }

local MOST_BYTES = 32 * 1024 * 1024
local MONTHS = { jan = 1, feb = 2, mar = 3, apr = 4, may = 5, jun = 6, jul = 7, aug = 8, sep = 9, oct = 10, nov = 11, dec = 12 }
--: is(MONTHS, Map(String, Number))
-- RFC 822, section 5.1, in hours.
local ZONES = { EST = -5, EDT = -4, CST = -6, CDT = -5, MST = -7, MDT = -6, PST = -8, PDT = -7 }
--: is(ZONES, Map(String, Number))

local function seconds(text)
	--: is(text, String)
	--: returns(Optional(Number))
	local day, month, year, rest = text:match("(%d%d?) (%a%a%a)%a* (%d%d%d?%d?)(.*)$")
	local number = MONTHS[(month or ""):lower()]
	if not day or not year or not rest or not number then return rfc3339.unix_seconds_from_timestamp(text) or rfc3339.unix_seconds_from_timestamp(text .. "T00:00:00Z") end
	local hour, minute, second = rest:match("(%d%d?):(%d%d):?(%d*)")
	local sign, hours, minutes = rest:match("([+-])(%d%d):?(%d%d)")
	local full = tonumber(year) or 1970
	-- RFC 2822, section 4.3.
	if #year == 2 then full = full + (full < 50 and 2000 or 1900) end
	local away = sign and ((tonumber(hours) or 0) * 3600 + (tonumber(minutes) or 0) * 60) * (sign == "-" and -1 or 1) or (ZONES[rest:match("(%u%u%u)%s*$") or ""] or 0) * 3600
	return days.day_number_from_date(full, number, tonumber(day) or 1) * 86400 + (tonumber(hour) or 0) * 3600 + (tonumber(minute) or 0) * 60 + (tonumber(second) or 0) - away
end

-- "3723", "62:03" or "01:02:03".
local function length_of(text)
	--: is(text, Optional(String))
	--: returns(Optional(Number))
	if not text or not text:find("^[%d:]+$") then return nil end
	local all = 0
	for part in text:gmatch("%d+") do all = all * 60 + (tonumber(part) or 0) end
	return all
end

local function text_of(value)
	--: is(value, Optional(Json))
	--: returns(String)
	local own = value ~= nil and schema.fields_from_json(value) or nil
	return schema.text_from_json(own and own[""] or value) or ""
end
-- One, or several as a list, or none.
local function each(value)
	--: is(value, Optional(Json))
	--: returns(List(Json))
	return schema.items_from_json(value) or value ~= nil and { value } or {}
end

return function(options)
	--: is(options, Options)
	local tools, visitor = options.tools, options.visitor
	local function without_marks(text)
		--: is(text, String)
		--: returns(String)
		if not text:find("[<&]") then return text end
		return html.get_visible_text(options.read_html(text))
	end

	local function medium(base, from, kind, bytes, duration, label)
		--: is(base, addresses.Url)
		--: is(from, String)
		--: is(kind, String)
		--: is(bytes, Optional(Number))
		--: is(duration, Optional(Number))
		--: is(label, String)
		--: returns(Optional(feeds.Medium))
		local address = addresses.resolve_reference(base, from)
		if from == "" or not address then return nil end
		return { discriminator = kind:find("^audio/") and "sound" or kind:find("^video/") and "film" or "other", label = label ~= "" and label or address.path:match("[^/]*$") or "", content_type = kind, size_bytes = bytes ~= 0 and bytes or nil, seconds = duration, height_pixels = nil,
			save = function(place, told) return saving(tools, visitor, address, place, told) end }
	end

	local function read(is, value, base)
		--: is(is, String)
		--: is(value, Json)
		--: is(base, addresses.Url)
		--: returns(Read)
		local all = schema.fields_from_json(value) or {}
		--: is(all, schema.Fields)
		local made = { about = { title = "", text = "", page_address = "" }, entries = {} } --: is(made, Read)
		local distinct = keys.create_deduplicator()
		local function whole(text)
			--: is(text, String)
			--: returns(String)
			local address = text ~= "" and addresses.resolve_reference(base, text)
			return address and addresses.serialize_url(address) or ""
		end
		local function add(id, title, text, page, authors, tags, published, media)
			--: is(id, String)
			--: is(title, String)
			--: is(text, String)
			--: is(page, String)
			--: is(authors, List(String))
			--: is(tags, List(String))
			--: is(published, String)
			--: is(media, List(feeds.Medium))
			--: returns()
			local entry = { key = distinct(id ~= "" and id or page ~= "" and page or keys.key_from_content({ title, published })), title = title, text = text, page_address = whole(page), authors = authors, tags = tags, published_at_unix_seconds = seconds(published), list_media = function(told) return results.deliver_later(tools, told, results.success(media)) end } --: is(entry, feeds.Entry)
			made.entries[#made.entries + 1] = entry
		end
		local function texts(list, name)
			--: is(list, Optional(Json))
			--: is(name, Optional(String))
			--: returns(List(String))
			local own = {}
			--: is(own, List(String))
			for _, one in ipairs(each(list)) do
				local fields = schema.fields_from_json(one)
				local text = name and fields and text_of(fields[name]) or not name and text_of(one) or ""
				if text ~= "" then own[#own + 1] = text end
			end
			return own
		end
		if is:find("^Atom") then
			local function marked(part)
				--: is(part, Optional(Json))
				--: returns(String)
				local fields = schema.fields_from_json(part)
				local kind = fields and schema.text_from_json(fields.type) or "text"
				return kind == "text" and text_of(part) or without_marks(text_of(part))
			end
			local function page_of(links)
				--: is(links, Optional(Json))
				--: returns(String)
				for _, one in ipairs(each(links)) do
					local link = schema.fields_from_json(one)
					if link and (link.rel == nil or link.rel == "alternate") then return schema.text_from_json(link.href) or "" end
				end
				return ""
			end
			made.about = { title = marked(all.title), text = marked(all.subtitle), page_address = whole(page_of(all.link)) }
			for _, one in ipairs(is == "Atom entry" and { value } or each(all.entry)) do
				local own = schema.fields_from_json(one)
				if not own then continue end
				local media = {}
				--: is(media, List(feeds.Medium))
				for _, each_link in ipairs(each(own.link)) do
					local link = schema.fields_from_json(each_link)
					if link and link.rel == "enclosure" then media[#media + 1] = medium(base, schema.text_from_json(link.href) or "", schema.text_from_json(link.type) or "", tonumber(schema.text_from_json(link.length) or ""), nil, schema.text_from_json(link.title) or "") end
				end
				add(text_of(own.id), marked(own.title), marked(own.content or own.summary), page_of(own.link), texts(own.author, "name"), texts(own.category, "term"), text_of(own.published or own.updated), media)
			end
		elseif is == "JSON feed" then
			made.about = { title = text_of(all.title), text = text_of(all.description), page_address = whole(text_of(all.home_page_url)) }
			for _, one in ipairs(each(all.items)) do
				local own = schema.fields_from_json(one)
				if not own then continue end
				local media = {}
				--: is(media, List(feeds.Medium))
				for _, enclosed in ipairs(each(own.attachments)) do
					local link = schema.fields_from_json(enclosed)
					if link then media[#media + 1] = medium(base, text_of(link.url), text_of(link.mime_type), schema.number_from_json(link.size_in_bytes), schema.number_from_json(link.duration_in_seconds), text_of(link.title)) end
				end
				local plain = text_of(own.content_text)
				add(text_of(own.id), text_of(own.title), plain ~= "" and plain or without_marks(text_of(own.content_html or own.summary)), text_of(own.url), texts(own.authors, "name"), texts(own.tags, nil), text_of(own.date_published), media)
			end
		else
			local channel = schema.fields_from_json(all.channel) or {}
			--: is(channel, schema.Fields)
			made.about = { title = without_marks(text_of(channel.title)), text = without_marks(text_of(channel.description)), page_address = whole(text_of(channel.link)) }
			-- In RSS 1.0 they are beside the channel.
			for _, one in ipairs(each(channel.item or all.item)) do
				local own = schema.fields_from_json(one)
				if not own then continue end
				local media, authors, guid = {}, texts(own.creator, nil), schema.fields_from_json(own.guid)
				--: is(media, List(feeds.Medium))
				if #authors == 0 then authors = texts(own.author, nil) end
				for _, enclosed in ipairs(each(own.enclosure)) do
					local link = schema.fields_from_json(enclosed)
					if link then media[#media + 1] = medium(base, text_of(link.url), text_of(link.type), tonumber(text_of(link.length)), length_of(schema.text_from_json(own.duration)), "") end
				end
				local id, page = text_of(own.guid), text_of(own.link)
				if page == "" and id:find("^https?://") and not (guid and guid.isPermaLink == "false") then page = id end
				add(id, without_marks(text_of(own.title)), without_marks(text_of(own.encoded or own.description)), page, authors, texts(own.category or own.subject, nil), text_of(own.pubDate or own.date), media)
			end
		end
		return made
	end

	-- What it was last, for a site that says that nothing has changed.
	local last, tag, modified = nil, nil, nil
	--: is(last, Optional(Read)); is(tag, Optional(String)); is(modified, Optional(String))
	local function ask(told)
		--: is(told, results.ResultCallback(Read))
		--: returns(results.Operation)
		local address = addresses.parse_url(options.address)
		if not address then return results.deliver_later(tools, told, results.failed("it isn't an address")) end
		local parts, status, reason, from, count, headers, after_ms = {}, 0, "", address, 0, {}, nil
		--: is(parts, List(String)); is(headers, List(http.HeaderField)); is(after_ms, Optional(Number))
		local etag, date = tag, modified
		if last and etag then headers[1] = { "If-None-Match", etag } end
		if last and date then headers[#headers + 1] = { "If-Modified-Since", date } end
		return visitor.request_url({ method = "GET", url = address, headers = headers, body = "" }, { on_response_head = function(at, head)
			status, reason, from, after_ms = head.status, head.reason, at, http.retry_after_ms_from_headers(head.headers, 0)
			if status == 200 then tag, modified = head.headers.etag, head.headers["last-modified"] end
		end, on_response_bytes = function(bytes)
			count = count + #bytes
			if count <= MOST_BYTES then parts[#parts + 1] = bytes end
		end, on_ended = function(trouble)
			if trouble then return told(trouble) end
			local before = last
			if status == 304 and before then return told(results.success(before)) end
			if status == 429 or status == 503 then return told({ discriminator = "not now", error_message = reason, retry_after_ms = after_ms }) end
			if status < 200 or status > 299 then return told(results.failed(("%d %s"):format(status, reason))) end
			if count > MOST_BYTES then return told(results.failed("it's too much for a feed")) end
			local is, value, notes = formats_of.parse_feed(options.formats, table.concat(parts))
			if not is or value == nil then return told(results.failed("it isn't a feed: " .. table.concat(notes, "; "))) end
			local made = read(is, value, from)
			last = made
			told(results.success(made))
		end })
	end
	local function entries(told)
		--: is(told, results.ResultCallback(List(feeds.Entry)))
		--: returns(results.Operation)
		return ask(function(result) if result.discriminator == "done" then told(results.success(result.value.entries)) else told(result) end end)
	end
	return { read_about = function(told)
		return ask(function(result) if result.discriminator == "done" then told(results.success(result.value.about)) else told(result) end end)
	end, list_entries = function(told)
		return ask(function(result) if result.discriminator == "done" then told(results.success_with_list_page(result.value.entries, nil)) else told(result) end end)
	end, find_one = function(key, told) return feeds.find_one(entries, key, told) end, follow_new_entries = function(follower) return feeds.following(tools, entries, options.every_ms, follower) end }
end
