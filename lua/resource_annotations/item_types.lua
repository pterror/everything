-- How one comes back to pages, games, mails, messages in chats and files, for shelves of them (resource_annotations.mark). Each by its container and its key, so nothing is searched.
--
--   kinds.pages(web): resource_annotations.combined_shelf' Pages, by their address
--   kinds.games(tools, libraries): Games, by the library's name and the key
--   kinds.mails(tools, mailboxes): Mails, by what other mails call them when they answer them, so also once it's in another one of these mailboxes. One without that isn't taken
--   kinds.messages(tools, chats): Messages, by the chat's name and the key. chats: by their names. One without a key isn't taken
--   kinds.files(folder): Files, by the names that lead to them from this folder. One that was renamed isn't found again; what is said about a file can also be on
--     the File itself, as its properties, which stay with it wherever it is
--   kinds.things(tools, some): resource_annotations.combined_shelf' Things, for one shelf of all these. some: those above; without one, such things aren't taken
local chat_messages = require("chats.chat")
local folders = require("folders.folder")
local games = require("games.game")
local http = require("net.http")
local mails = require("mail.mail")
local marks = require("resource_annotations.mark")
local pages = require("pages.page")
local results = require("results")
local things = require("resource_annotations.combined_shelf")
local percent_encoding = require("web.percent_encoding")

local M = {}

--: local Running = results.Operation
--: local Thing = things.Thing
--: Some = { pages = Optional(marks.Kind(things.Page)), games = Optional(marks.Kind(things.Game)), mails = Optional(marks.Kind(things.Mail)), messages = Optional(marks.Kind(things.Message)), files = Optional(marks.Kind(things.File)) }

local function gone(what)
	--: is(what, String)
	--: returns(results.Failed)
	return results.failed(what .. " no longer exists")
end

-- A note of several parts, of which only the last can have a blank in it as it is.
local function joined(name, key)
	--: is(name, String); is(key, String)
	--: returns(String)
	return http.percent_encode(name, " ") .. "\t" .. key
end
local function split(note)
	--: is(note, String)
	--: returns(String, String)
	local name, key = note:match("^([^\t]*)\t(.*)$")
	return percent_encoding.decode(name or ""), key or ""
end

-- told: what was found, or that it's gone.
local function found_as(what, make, told)
	--: is(what, String); is(make, Function({ T }, { U })); is(told, results.ResultCallback(U))
	--: returns(results.ResultCallback(Optional(T)))
	return function(found)
		--: is(found, results.Result(Optional(T)))
		if found.discriminator ~= "done" then return told(found) end
		local own = found.value
		if own == nil then return told(gone(what)) end
		told(results.success(make(own)))
	end
end

function M.pages(web)
	--: is(web, pages.PageLoader)
	--: returns(marks.Kind(things.Page))
	return { name = "page", note = function(one) return one.page.url, nil end, find = function(note, told)
		return web.load_page(note, function(opened)
			if opened.discriminator ~= "done" then return told(opened) end
			local own = { discriminator = "page", page = opened.value } --: is(own, things.Page)
			told(results.success(own))
		end)
	end }
end

function M.games(tools, libraries)
	--: is(tools, results.EventLoop)
	--: is(libraries, List(games.Library))
	--: returns(marks.Kind(things.Game))
	local by_name = {}
	--: is(by_name, Map(String, games.Library))
	for _, one in ipairs(libraries) do by_name[one.name] = one end
	return { name = "game", note = function(one)
		if not by_name[one.library_name] then return nil, "no library has this game" end
		return joined(one.library_name, one.game.key), nil
	end, find = function(note, told)
		local name, key = split(note)
		local library = by_name[name]
		if not library then return results.deliver_later(tools, told, gone("the library")) end
		return library.find_game(key, found_as("the game", function(entry)
			--: is(entry, games.LibraryEntry)
			local own = { discriminator = "game", library_name = name, game = entry } --: is(own, things.Game)
			return own
		end, told))
	end }
end

function M.mails(tools, mailboxes)
	--: is(tools, results.EventLoop)
	--: is(mailboxes, List(mails.Mailbox))
	--: returns(marks.Kind(things.Mail))
	return { name = "mail", note = function(one)
		local id = one.mail.reference and one.mail.reference.message_id
		return id, not id and "the mail has no identifier" or nil
	end, find = function(note, told)
		local steps, at = results.create_operation_sequence(), 0
		local function next_mailbox()
			--: returns()
			at = at + 1
			local mailbox = mailboxes[at]
			if not mailbox then return told(gone("the mail")) end
			steps.set_current_operation(mailbox.find_one_by_message_id(note, function(found)
				if found.discriminator ~= "done" then return told(found) end
				local mail = found.value
				if not mail then return next_mailbox() end
				local own = { discriminator = "mail", mail = mail } --: is(own, things.Mail)
				told(results.success(own))
			end))
		end
		if #mailboxes == 0 then return results.deliver_later(tools, told, gone("the mail")) end
		next_mailbox()
		return steps.operation
	end }
end

function M.messages(tools, chats)
	--: is(tools, results.EventLoop)
	--: is(chats, Map(String, chat_messages.Chat))
	--: returns(marks.Kind(things.Message))
	return { name = "message", note = function(one)
		local chat, key = chats[one.chat_name], one.message.key
		if not chat then return nil, "none of these chats has this message" end
		if not chat.find_one or not key then return nil, "messages there aren't stored" end
		return joined(one.chat_name, key), nil
	end, find = function(note, told)
		local name, key = split(note)
		local chat = chats[name]
		local find_one = chat and chat.find_one
		if not find_one then return results.deliver_later(tools, told, gone("the chat")) end
		return find_one(key, found_as("the message", function(message)
			--: is(message, chat_messages.Message)
			local own = { discriminator = "message", chat_name = name, message = message } --: is(own, things.Message)
			return own
		end, told))
	end }
end

function M.files(folder)
	--: is(folder, folders.Folder)
	--: returns(marks.Kind(things.File))
	return { name = "file", note = function(one)
		local names = {}
		--: is(names, List(String))
		for i, name in ipairs(one.folder_names) do names[i] = name end
		names[#names + 1] = one.file.name
		return table.concat(names, "/"), nil
	end, find = function(note, told)
		local steps, names = results.create_operation_sequence(), {}
		--: is(names, List(String))
		local function go(inside, rest)
			--: is(inside, folders.Folder); is(rest, String)
			--: returns()
			local name, more = rest:match("^([^/]*)/?(.*)$")
			steps.set_current_operation(inside.find_entry_by_name(name or "", function(found)
				if found.discriminator ~= "done" then return told(found) end
				local entry = found.value
				if not entry then return told(gone("the file")) end
				if entry.discriminator == "folder" and more and more ~= "" then
					names[#names + 1] = entry.name
					return go(entry, more)
				end
				if entry.discriminator ~= "file" or more ~= "" then return told(gone("the file")) end
				local own = { discriminator = "file", folder_names = names, file = entry } --: is(own, things.File)
				told(results.success(own))
			end))
		end
		go(folder, note)
		return steps.operation
	end }
end

function M.things(tools, some)
	--: is(tools, results.EventLoop)
	--: is(some, Some)
	--: returns(marks.Kind(Thing))
	local all, of_pages, of_games, of_mails, of_messages, of_files = {}, some.pages, some.games, some.mails, some.messages, some.files
	--: is(all, List(marks.Kind(Thing)))
	if of_pages then all[#all + 1] = marks.part_of(of_pages, function(one)
		--: is(one, Thing)
		return one.discriminator == "page" and one or nil
	end, function(own) return own end) end
	if of_games then all[#all + 1] = marks.part_of(of_games, function(one)
		--: is(one, Thing)
		return one.discriminator == "game" and one or nil
	end, function(own) return own end) end
	if of_mails then all[#all + 1] = marks.part_of(of_mails, function(one)
		--: is(one, Thing)
		return one.discriminator == "mail" and one or nil
	end, function(own) return own end) end
	if of_messages then all[#all + 1] = marks.part_of(of_messages, function(one)
		--: is(one, Thing)
		return one.discriminator == "message" and one or nil
	end, function(own) return own end) end
	if of_files then all[#all + 1] = marks.part_of(of_files, function(one)
		--: is(one, Thing)
		return one.discriminator == "file" and one or nil
	end, function(own) return own end) end
	return marks.one_of(tools, all)
end

return M
