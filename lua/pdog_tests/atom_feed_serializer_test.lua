-- feeds.atom_feed_serializer, read back with net.feeds and the schema of Atom, and web.name_based_uuid.
local atom_feed_serializer = require("feeds.atom_feed_serializer")
local create_name_based_uuid = require("web.name_based_uuid").create_name_based_uuid
local feeds = require("net.feeds")
local schema = require("net.json_schema")
local support = ...
local eq = support.eq
local T = {}

local function read_feed(atom_feed)
	local formats = feeds.formats_from_schemas({ support.read(support.root .. "/data/net/atom.rnc") })
	local format_name, value, deviations = feeds.parse_feed(formats, atom_feed_serializer.serialize_atom_feed(atom_feed))
	eq(format_name, "Atom feed")
	eq(table.concat(deviations, "\n"), "")
	return schema.fields_from_json(value)
end
local function create_entry(title, summary) return { atom_entry_id = "urn:x:" .. title, entry_title = title, entry_page_url = "a%20b.html", entry_published_at_unix_seconds = 1772438400, entry_updated_at_unix_seconds = 1772438401.9, entry_summary = summary } end
local function create_feed(entries)
	return { atom_feed_id = "urn:x:feed", feed_title = "Feed", feed_url = "feed.xml", feed_page_url = "index.html", feed_author_names = { "Ann", "Bob" }, feed_updated_at_unix_seconds = 1772438400, feed_entries = entries }
end

function T.a_feed_follows_the_schema_and_keeps_its_texts()
	local text = atom_feed_serializer.serialize_atom_feed(create_feed({ create_entry("Q & <A>", "one < two"), create_entry("without summary", nil) }))
	for _, part in ipairs({ "<title>Q &amp; &lt;A&gt;</title>", "<summary>one &lt; two</summary>", "<published>2026-03-02T08:00:00Z</published>", "<updated>2026-03-02T08:00:01Z</updated>", "<author><name>Bob</name></author>" }) do
		eq(text:find(part, 1, true) ~= nil, true, part)
	end
	eq(select(2, text:gsub("<summary>", "")), 1)
	local fields = read_feed(create_feed({ create_entry("Q & <A>", "one < two"), create_entry("without summary", nil) }))
	eq(#schema.items_from_json(fields.entry), 2)
	read_feed(create_feed({}))
end

function T.a_uuid_depends_only_on_the_namespace_and_the_name()
	-- RFC 9562, appendix A.4.
	eq(create_name_based_uuid("6ba7b810-9dad-11d1-80b4-00c04fd430c8", "www.example.com"), "2ed6657d-e927-568b-95e1-2665a8aea6a2")
	eq(create_name_based_uuid("6BA7B810-9DAD-11D1-80B4-00C04FD430C8", "www.example.com"), "2ed6657d-e927-568b-95e1-2665a8aea6a2")
	eq(create_name_based_uuid("6ba7b810", "www.example.com"), nil)
end

return T
