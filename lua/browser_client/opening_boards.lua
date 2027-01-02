-- Opens boards for pdog.viewers.board in a page: the computer reads the file (pdog.board_views), and the page draws it. pdog.opening_boards is the one for windows.
--
--   opening_boards({ palette, boards, side, file_of, image_of, let_go }) -> an Opener. boards(told): told(the BoardViews). file_of(thing) -> the File that it is, or nil
--     image_of, let_go: of browser_client.javascript_modules
local board_codec = require("boards.board_codec")
local clipboards = require("drawings.clipboard")
local board_views = require("pdog.board_views")
local board_way = require("pdog.viewers.board")
local carried = require("web.codec")
local browsers = require("web.browser")
local color_choosers = require("ui.color_chooser")
local files = require("files.file")
local ids = require("boards.random_ids")
local json = require("web.json")
local pixel_images = require("draw.pixel_image")
local results = require("results")
local selections = require("window.data_exchange")
local texts = require("unicode.text_operations")
local thing = require("pdog.resource")
local transfer = require("browser_client.data_transfer")

--: Options = { palette = List(color_choosers.NamedColor), palettes_by_board_format = Map(String, List(color_choosers.NamedColor)), boards = Function({ Function({ board_views.BoardViews }, {}) }, {}), side = carried.Endpoint, file_of = Function({ thing.Resource }, { Optional(files.File) }), image_of = Function({ String, Function({ Optional(pixel_images.PixelImage) }, {}) }, {}), let_go = Function({ pixel_images.PixelImage }, {}), browser = browsers.Window }
--: is_data_type(Options)
--: extends(Options, board_way.BoardFormatPalettes)
--: Embedded = { image = Optional(pixel_images.PixelImage), why = String }

-- Bytes: as pdog.opening_boards has it.
local MOST_EMBEDDED = 16 * 1000 * 1000

return function(o)
	--: is(o, Options)
	local kind = board_codec.Board(o.side)
	local opener = { palette = o.palette, palettes_by_board_format = o.palettes_by_board_format, new_id = function()
		-- The one for pages needs no bytes.
		return ids(function() return "" end)
	end, change = function(around, format, edits, told)
		local file = o.file_of(around.resource)
		if not file then return told(nil, {}, "it isn't a file") end
		-- The window only writes over a file that it has read.
		around.read_again(function(content)
			if content.discriminator ~= "done" then return told(nil, {}, results.error_message_from_result(content)) end
			o.boards(function(there)
				there.change({ file = file, format = format, edits = edits }, function(result)
					if result.discriminator ~= "done" then return told(nil, {}, results.error_message_from_result(result)) end
					told(result.value.content, result.value.unfit, nil)
				end)
			end)
		end)
	end, read = function(around, format, text, told)
		local steps, file = results.create_operation_sequence(), o.file_of(around.resource)
		if not file then
			told(nil, "it isn't a file")
			return function() end
		end
		o.boards(function(there)
			if steps.is_canceled() then return end
			steps.set_current_operation(there.read({ file = file, text = text, format = format }, function(result)
				if result.discriminator == "stopped" then return end
				if result.discriminator ~= "done" then return told(nil, results.error_message_from_result(result)) end
				told(kind.read(json.parse(result.value)), nil)
			end))
		end)
		return function() steps.operation.cancel() end
	end, pictures = function(told)
		local all, is_closed = {}, false --: is(all, Map(String, Embedded))
		return { picture = function(address)
			local known = all[address]
			if known then return known.image, known.why end
			local new = { image = nil, why = "" } --: is(new, Embedded)
			all[address] = new
			local function put(image)
				--: is(image, Optional(pixel_images.PixelImage))
				--: returns()
				if is_closed then
					if image then o.let_go(image) end
					return
				end
				new.image, new.why = image, image and "" or "This image can't be read."
				told()
			end
			-- Files come from anyone, and the browser would load any other address.
			if texts.starts_with(address, "data:image/") then o.image_of(address, put) else put(nil) end
			return nil, ""
		end, close = function()
			is_closed = true
			for _, one in pairs(all) do
				local image = one.image
				if image then o.let_go(image) end
			end
			all = {}
		end }
	end, read_pasted_items = function(given, _, told)
		-- Files of this device: only a picture can be on a board, as the computer doesn't have the others.
		local all, out, why = transfer.files_of(given), {}, nil --: is(out, List(clipboards.PastedItem)); is(why, Optional(String))
		local function add(name, text, picture, wide, high)
			--: is(name, String); is(text, Optional(String)); is(picture, Optional(String)); is(wide, Number); is(high, Number)
			--: returns()
			out[#out + 1] = { text = text, link = nil, image_data_url = picture, width_px = wide, height_px = high, path = nil, name = name }
		end
		local function go(i)
			--: is(i, Number)
			--: returns()
			local one = all[i]
			if not one then return told(out, why) end
			local file, name = one.file, one.name
			local kind = file and texts.starts_with(file.type, "image/") and file.type or clipboards.find_image_mime_type(name)
			local function skip(trouble)
				--: is(trouble, Optional(String))
				--: returns()
				why = why or trouble
				add(name, nil, nil, 0, 0)
				go(i + 1)
			end
			if not file or not kind then return skip(nil) end
			if file.size > MOST_EMBEDDED then return skip(("Can't paste “%s”: larger than %d MB."):format(name, MOST_EMBEDDED / 1000000)) end
			local reader = o.browser.FileReader.new()
			reader.listen.error(function() skip("Can't paste “" .. name .. "”: the browser can't read it.") end)
			reader.listen.load(function()
				local address = reader.result
				if type(address) ~= "string" then return skip(nil) end
				o.image_of(address, function(image)
					if not image then return skip("Can't paste “" .. name .. "”: unknown format.") end
					add(name, nil, address, image.width, image.height)
					o.let_go(image)
					go(i + 1)
				end)
			end)
			reader.readAsDataURL(file)
		end
		if all[1] or not selections.find_text_type(given.media_types) then return go(1) end
		selections.read_text(given, function(text)
			if text then add("", text, nil, 0, 0) end
			told(out, nil)
		end)
	end, create_thumbnail = nil } --: is(opener, board_way.Opener)
	return opener
end
