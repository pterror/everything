-- Writes a feed in the Atom format (RFC 4287), so that feed readers can subscribe to something with dated entries. net.feeds reads feeds.
local timestamps = require("documents.timestamps")
local xml = require("net.xml")

local M = {}

local ATOM_NAMESPACE = "http://www.w3.org/2005/Atom"

-- atom_entry_id: An absolute URL or a URN such as "urn:uuid:…". Has to stay the same for as long as the entry exists, because feed readers recognize
--   entries by it.
-- entry_page_url: Where the entry can be read. Like the URLs of the feed, it can be relative to the URL of the feed.
-- entry_summary: Plain text.
--: AtomFeedEntry = { atom_entry_id = String, entry_title = String, entry_page_url = String, entry_published_at_unix_seconds = Number, entry_updated_at_unix_seconds = Number, entry_summary = Optional(String) }
--: is_data_type(AtomFeedEntry)
-- atom_feed_id: As atom_entry_id.
-- feed_page_url: The page that shows the same entries.
-- feed_author_names: The authors of all entries, at least one.
--: AtomFeed = { atom_feed_id = String, feed_title = String, feed_url = String, feed_page_url = String, feed_author_names = List(String), feed_updated_at_unix_seconds = Number, feed_entries = List(AtomFeedEntry) }
--: is_data_type(AtomFeed)

local function append_text_element(parent_element, name, text)
	--: is(parent_element, xml.XmlElement); is(name, String); is(text, String)
	--: returns()
	local element = xml.create_element(name, ATOM_NAMESPACE)
	xml.append_text(element, text)
	xml.append_element(parent_element, element)
end

local function append_link(parent_element, link_relation, url)
	--: is(parent_element, xml.XmlElement); is(link_relation, String); is(url, String)
	--: returns()
	local link_element = xml.create_element("link", ATOM_NAMESPACE)
	link_element.attributes.rel, link_element.attributes.href = link_relation, url
	xml.append_element(parent_element, link_element)
end

function M.serialize_atom_feed(atom_feed)
	--: is(atom_feed, AtomFeed)
	--: returns(String)
	local feed_element = xml.create_element("feed", ATOM_NAMESPACE)
	append_text_element(feed_element, "id", atom_feed.atom_feed_id)
	append_text_element(feed_element, "title", atom_feed.feed_title)
	append_text_element(feed_element, "updated", timestamps.serialize(atom_feed.feed_updated_at_unix_seconds))
	for _, author_name in ipairs(atom_feed.feed_author_names) do
		local author_element = xml.create_element("author", ATOM_NAMESPACE)
		append_text_element(author_element, "name", author_name)
		xml.append_element(feed_element, author_element)
	end
	append_link(feed_element, "self", atom_feed.feed_url)
	append_link(feed_element, "alternate", atom_feed.feed_page_url)
	for _, feed_entry in ipairs(atom_feed.feed_entries) do
		local entry_element, summary = xml.create_element("entry", ATOM_NAMESPACE), feed_entry.entry_summary
		append_text_element(entry_element, "id", feed_entry.atom_entry_id)
		append_text_element(entry_element, "title", feed_entry.entry_title)
		append_link(entry_element, "alternate", feed_entry.entry_page_url)
		append_text_element(entry_element, "published", timestamps.serialize(feed_entry.entry_published_at_unix_seconds))
		append_text_element(entry_element, "updated", timestamps.serialize(feed_entry.entry_updated_at_unix_seconds))
		if summary then append_text_element(entry_element, "summary", summary) end
		xml.append_element(feed_element, entry_element)
	end
	return xml.serialize(feed_element)
end

return M
