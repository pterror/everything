-- People whom one knows, and how to reach them.
--
--   AddressBookAccount: list_address_books(told), add_address_book(name, told)
--   AddressBook:
--     list_people(told): by name. Lost is what can't be understood
--     find_one(key, told): nil if there is nobody with this key now
--     add_person(person, told): the Person as they are then. nil where one can only read
--     subscribe_to_changes(follower): from now on, wherever it was done
--   Person: as they were when they were told
--     key: the same after a change
--     label: what one's address or number is for, such as "work" or "home", or ""
--     birthday: year: nil if nobody knows
--     read_picture(told): nil if there is none
--     change(changes, told), remove(told): fail if somebody else has changed them since
--   PersonChanges: nil: stays as it is. A text is taken away with "", and a list is all that there is then. is_without_birthday, is_without_picture: takes that away
--   A book that can't keep something of a NewPerson fails, and adds nothing.
--
--   people.source(tools, book) -> a search.index_source Source of the same, for search.indexed_source
--   people.properties_of(person), people.findable(book) -> for finding: "title": the name. "nickname", "organization", "position", "mail_address", "phone_number": also with
--     nothing but its digits, "postal_address", "link", "note". "tag": the labels
local finding = require("search.searchable")
local property = require("search.property")
local results = require("results")
local sources = require("search.index_source")

local M
 = {}

--: local Running = results.Operation
--: local Nothing = results.NoValue
--: MailAddress = { address = String, label = String }
--: PhoneNumber = { number = String, label = String }
--: PostalAddress = { street = String, city = String, region = String, postal_code = String, country = String, label = String }
--: Birthday = { year = Optional(Number), month = Number, day = Number }
--: Picture = { content_type = String, content = results.Content(String) }
local Person = {} --: is_interface(Person)
Person.key = {} --: is_interface_field(Person.key, results.Key(String))
Person.name = {} --: is_interface_field(Person.name, String)
Person.nicknames = {} --: is_interface_field(Person.nicknames, List(String))
Person.organization = {} --: is_interface_field(Person.organization, String)
Person.position = {} --: is_interface_field(Person.position, String)
Person.mail_addresses = {} --: is_interface_field(Person.mail_addresses, List(MailAddress))
Person.phone_numbers = {} --: is_interface_field(Person.phone_numbers, List(PhoneNumber))
Person.postal_addresses = {} --: is_interface_field(Person.postal_addresses, List(PostalAddress))
Person.links = {} --: is_interface_field(Person.links, List(String))
Person.birthday = {} --: is_interface_field(Person.birthday, Optional(Birthday))
Person.notes = {} --: is_interface_field(Person.notes, results.Content(String))
Person.labels = {} --: is_interface_field(Person.labels, List(String))
Person.read_picture = {} --: is_interface_field(Person.read_picture, Optional(Function({ results.ResultCallback(Picture) }, { Running })))
Person.change = {} --: is_interface_field(Person.change, Optional(Function({ PersonChanges, results.ResultCallback(Person) }, { Running })))
Person.remove = {} --: is_interface_field(Person.remove, Optional(Function({ results.ResultCallback(Nothing) }, { Running })))
--: PersonChanges = { name = Optional(String), nicknames = Optional(List(String)), organization = Optional(String), position = Optional(String), mail_addresses = Optional(List(MailAddress)), phone_numbers = Optional(List(PhoneNumber)), postal_addresses = Optional(List(PostalAddress)), links = Optional(List(String)), birthday = Optional(Birthday), is_without_birthday = Optional(Boolean), notes = Optional(results.Content(String)), labels = Optional(List(String)), picture = Optional(Picture), is_without_picture = Optional(Boolean) }
--: NewPerson = { name = String, nicknames = List(String), organization = String, position = String, mail_addresses = List(MailAddress), phone_numbers = List(PhoneNumber), postal_addresses = List(PostalAddress), links = List(String), birthday = Optional(Birthday), notes = results.Content(String), labels = List(String), picture = Optional(Picture) }
--: PersonAdded = { discriminator = "added", person = Person }
--: PersonChanged = { discriminator = "changed", person = Person }
--: PersonRemoved = { discriminator = "removed", person = Person }
--: PersonHappening = OneOf(PersonAdded, PersonChanged, PersonRemoved)
local AddressBook = {} --: is_interface(AddressBook)
AddressBook.name = {} --: is_interface_field(AddressBook.name, String)
function AddressBook.list_people(on_address_book_list_people_result)
	--: is(on_address_book_list_people_result, results.ResultCallback(results.ListPage(Person)))
	--: returns(Running)
end
function AddressBook.find_one(address_book_person_key, on_address_book_find_one_result)
	--: is(address_book_person_key, results.Key(String))
	--: is(on_address_book_find_one_result, results.ResultCallback(Optional(Person)))
	--: returns(Running)
end
AddressBook.add_person = {} --: is_interface_field(AddressBook.add_person, Optional(Function({ NewPerson, results.ResultCallback(Person) }, { Running })))
AddressBook.subscribe_to_changes = {} --: is_interface_field(AddressBook.subscribe_to_changes, Optional(Function({ results.EventListener(PersonHappening) }, { Running })))
AddressBook.remove_with_all_people = {} --: is_interface_field(AddressBook.remove_with_all_people, Optional(Function({ results.ResultCallback(Nothing) }, { Running })))
local AddressBookAccount = {} --: is_interface(AddressBookAccount)
function AddressBookAccount.list_address_books(on_address_book_account_list_address_books_result)
	--: is(on_address_book_account_list_address_books_result, results.ResultCallback(List(AddressBook)))
	--: returns(Running)
end
AddressBookAccount.add_address_book = {} --: is_interface_field(AddressBookAccount.add_address_book, Optional(Function({ String, results.ResultCallback(AddressBook) }, { Running })))

-- Who only has a name.
function M.new(name)
	--: is(name, String)
	--: returns(NewPerson)
	return { name = name, nicknames = {}, organization = "", position = "", mail_addresses = {}, phone_numbers = {}, postal_addresses = {}, links = {}, birthday = nil, notes = "", labels = {}, picture = nil }
end

function M.properties_of(person)
	--: is(person, Person)
	--: returns(List(property.Property))
	local all = { property.create_title_property(person.name) }
	--: is(all, List(property.Property))
	property.append_text_property_unless_empty(all, "organization", person.organization)
	property.append_text_property_unless_empty(all, "position", person.position)
	property.append_text_property_unless_empty(all, property.names.note, person.notes)
	for _, one in ipairs(person.nicknames) do property.append_text_property_unless_empty(all, "nickname", one) end
	for _, one in ipairs(person.labels) do property.append_text_property_unless_empty(all, property.names.tag, one) end
	for _, one in ipairs(person.links) do property.append_text_property_unless_empty(all, "link", one) end
	for _, one in ipairs(person.mail_addresses) do property.append_text_property_unless_empty(all, "mail_address", one.address) end
	for _, one in ipairs(person.phone_numbers) do
		local digits = one.number:gsub("[^%d+]", "")
		property.append_text_property_unless_empty(all, "phone_number", one.number)
		if digits ~= one.number then property.append_text_property_unless_empty(all, "phone_number", digits) end
	end
	for _, one in ipairs(person.postal_addresses) do property.append_text_property_unless_empty(all, "postal_address", table.concat({ one.street, one.postal_code, one.city, one.region, one.country }, " ")) end
	return all
end

function M.findable(book)
	--: is(book, AddressBook)
	--: returns(finding.SearchableSource(Person))
	return finding.create_searchable_from_list(book.list_people, M.properties_of)
end

-- For impls that can tell what has changed without listing all: their Source goes in here.
M.sources = weak_map() --: is(M.sources, Map(AddressBook, sources.IndexSource(Person)))

function M.source(tools, book)
	--: is(tools, results.EventLoop); is(book, AddressBook)
	--: returns(sources.IndexSource(Person))
	local known, subscribe_to_changes, follow, is_heard = M.sources[book], book.subscribe_to_changes, nil, nil
	--: is(follow, Optional(sources.SubscribeToChanges)); is(is_heard, Optional(Function({}, { Boolean })))
	if known then return known end
	if subscribe_to_changes then follow, is_heard = sources.create_change_subscription(subscribe_to_changes, function(happening) return happening.person.key end) end
	return sources.create_index_source_from_list({ event_loop = tools, list_all_items = book.list_people, get_key = function(person) return person.key end, find_item_by_key = book.find_one, properties_from_item = M.properties_of,
		subscribe_to_item_changes = follow, is_notified_immediately = is_heard, check_interval_ms = sources.DEFAULT_CHECK_INTERVAL_MS })
end

M.Person, M.AddressBook, M.AddressBookAccount = Person, AddressBook, AddressBookAccount
M.people_interface_function_effects = {
	[Person.read_picture] = { changes_nothing_observable = true },
	[Person.change] = { is_safe_to_repeat = true },
	[Person.remove] = { is_safe_to_repeat = true, destroys_irrecoverably = true },
	[AddressBook.list_people] = { changes_nothing_observable = true },
	[AddressBook.find_one] = { changes_nothing_observable = true },
	[AddressBook.subscribe_to_changes] = { changes_nothing_observable = true },
	[AddressBook.remove_with_all_people] = { is_safe_to_repeat = true, destroys_irrecoverably = true },
	[AddressBookAccount.list_address_books] = { changes_nothing_observable = true },
}
--: is(M.people_interface_function_effects, Map(InterfaceMember, results.InterfaceFunctionEffects))

return M
