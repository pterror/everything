-- Copies, moves and links things through the clipboard or drag and drop: as things between windows of this program, and as files for other programs.
--
--   handed.offer(things, verb, path_of, shown, read, files_of) -> window.data_exchange' Offered. verb: what happens when they're pasted or dropped: "copy", "take" (they're moved), or "carry" (moved by dragging)
--     shown(path): the path as displayed to users and other programs. Programs that only accept text get the paths
--     files_of(things, told): for those that have no path, such as what is in an archive: told(the paths of files with what they are), or told(nil). It's only called when a program asks for files,
--       as it has to make them; nil: such things are only given to this program
--   handed.instead(offered, given, address) -> Offered: gives other programs a different content than the thing's own. address(name, content) -> the address of a file with it, or nil
--   handed.OWN: the type used within this program. handed.read(text) -> verb and the addresses, or nil. The addresses include the version hashes
local json = require("web.json")
local percent = require("web.percent_encoding")
local selections = require("window.data_exchange")
local texts = require("unicode.text_operations")
local thing = require("pdog.resource")
local values = require("web.json_validation")
local way = require("pdog.viewer")

local M = {}

--: local Json = json.Json

M.OWN = "application/x-pdog-things"
-- Offered beside OWN: a folder that was dragged out of the path at a window's name. What takes it doesn't move it by itself.
M.DRAGGED_OUT_OF_FOLDER_PATH = "application/x-pdog-dragged-out-of-folder-path"

-- For programs that accept a picture but not a file, such as text editors that support pictures.
local PICTURES = { png = "image/png", jpg = "image/jpeg", jpeg = "image/jpeg", gif = "image/gif", webp = "image/webp", avif = "image/avif", bmp = "image/bmp", svg = "image/svg+xml" }
--: is(PICTURES, Map(String, String))

function M.offer(all, verb, path_of, shown, read, files_of)
	--: is(files_of, Optional(Function({ List(thing.Resource), Function({ Optional(List(String)) }, {}) }, {})))
	--: is(all, List(thing.Resource))
	--: is(verb, String)
	--: is(path_of, Function({ String }, { Optional(String) }))
	--: is(shown, Function({ String }, { String }))
	--: is(read, Function({ String }, { Optional(String), Optional(String) }))
	--: returns(selections.DataSource)
	local at, addresses, paths, loose = {}, {}, {}, {}
	--: is(at, List(Json)); is(addresses, List(String)); is(paths, List(String)); is(loose, List(thing.Resource))
	for i, one in ipairs(all) do
		at[i] = one.versioned_address
		local path = path_of(one.address)
		if path then addresses[#addresses + 1], paths[#paths + 1] = percent.file_url_from_path(path), shown(path) elseif files_of then loose[#loose + 1] = one end
	end
	-- The addresses of all of them as files, of which some may have to be made first.
	local function as_files(give)
		--: is(give, Function({ Optional(List(String)) }, {}))
		--: returns()
		if #loose == 0 or not files_of then return give(addresses) end
		files_of(loose, function(made)
			if not made then return give(nil) end
			local out = {} --: is(out, List(String))
			for i, one in ipairs(addresses) do out[i] = one end
			for _, path in ipairs(made) do out[#out + 1] = percent.file_url_from_path(path) end
			give(out)
		end)
	end
	local own = json.serialize_surrogateescape({ discriminator = "object", fields = { verb = verb, at = { discriminator = "list", items = at } } })
	local first = all[1]
	local picture, picture_path = first and #all == 1 and PICTURES[texts.lowercase_ascii(first.name:match("%.([^.]+)$") or "")] or nil, first and path_of(first.address)
	local types = { M.OWN } --: is(types, List(String))
	if #addresses > 0 or #loose > 0 then types = { M.OWN, "text/uri-list", "x-special/gnome-copied-files" } end
	if picture and picture_path then types[#types + 1] = picture end
	local text = #paths > 0 and selections.create_text_source(table.concat(paths, "\n")) or nil
	for _, mime in ipairs(text and text.media_types or {}) do types[#types + 1] = mime end
	local keeps, plain = { M.OWN }, text and text.media_types[1] --: is(keeps, List(String))
	if plain then keeps[#keeps + 1] = plain end
	return { allows_move = verb == "carry" and #addresses > 0, media_types = types, media_types_to_store = keeps, provide_data = function(mime, give)
		if mime == M.OWN then give(own)
		elseif mime == "text/uri-list" then as_files(function(files) give(files and table.concat(files, "\r\n") .. "\r\n") end)
		elseif mime == "x-special/gnome-copied-files" then as_files(function(files) give(files and (verb == "take" and "cut" or "copy") .. "\n" .. table.concat(files, "\n")) end)
		elseif mime == picture and picture_path then give((read(picture_path)))
		elseif text then text.provide_data(mime, give)
		else give(nil) end
	end }
end

function M.instead(offered, given, address)
	--: is(offered, selections.DataSource)
	--: is(given, way.Given)
	--: is(address, Function({ String, String }, { Optional(String) }))
	--: returns(selections.DataSource)
	return { media_types = { M.OWN, "text/uri-list", given.type }, media_types_to_store = { M.OWN, given.type }, provide_data = function(mime, give)
		if mime == M.OWN then return offered.provide_data(mime, give) end
		given.write(function(content)
			if not content or mime == given.type then return give(content) end
			local at = address(given.name, content)
			give(at and at .. "\r\n" or nil)
		end)
	end }
end

function M.read(text)
	--: is(text, String)
	--: returns(Optional(String), List(String))
	local at = {} --: is(at, List(String))
	local worked, verb = pcall(function()
		local f = values.expect_fields(json.parse_surrogateescape(text))
		for _, one in ipairs(values.expect_items(f.at)) do at[#at + 1] = values.expect_text(one) end
		return values.expect_text(f.verb)
	end)
	return worked and verb or nil, at
end

return M
