-- Opens boards for pdog.viewers.board in a window. browser_client.opening_boards is the one for web pages, for which the computer does it (pdog.board_views).
--
--   opening_boards.new({ tools, readers, read_picture, picture_of, font }) -> an Opener. readers: boards.reader's, by format. read_picture(bytes, side, done): done(image, why), at most so many pixels wide and high
--     picture_of(list, w, h) -> a picture of what is in the list. font: as boards.window_renderer has it
--     random(count) -> bytes. palette: the colors that the tools offer
--     kind(path) -> "file", "dir" or nil if nothing is there. read_file(path) -> its content, or nil: for what is pasted
--     things: pdog.address_resolution's. With it, a thing of this program that is pasted and is no file, such as a row of a list or a web address, comes as a link to its
--       address (pdog.link_targets' to) under the name that it has; nil: such things are left out
--   opening_boards.changed(tools, reader, content, edits, told) -> a function that stops it: told(the content with these edits, those that don't fit it), or told(nil, {}, why)
--   opening_boards.sliced(tools, work, told) -> a function that stops it: does work(pause), for at most SLICE_MS at a time, and then told()
--     Tools: collect_for(ms): computer.platform_interface', or nil. With it, garbage is collected for COLLECT_MS after each slice. Reading or writing a board of 10 MB leaves 150 to 300 MB of it,
--       and LuaJIT only begins to collect when the heap has doubled, and gives little of what it took back to the system
local clipboards = require("drawings.clipboard")
local board_way = require("pdog.viewers.board")
local boards = require("boards.board")
local display = require("draw.display_list")
local color_choosers = require("ui.color_chooser")
local drawn = require("boards.window_renderer")
local hash = require("web.hash")
local ids = require("boards.random_ids")
local layouts = require("text.layout")
local painting = require("boards.item_renderer")
local pixel_images = require("draw.pixel_image")
local readers = require("boards.reader")
local results = require("results")
local taking = require("data_transfer.received_data")
local handed = require("pdog.item_transfer")
local links = require("pdog.link_targets")
local thing = require("pdog.resource")
local things_at = require("pdog.address_resolution")
local way = require("pdog.viewer")
--: local disk = require("pdog.disk")

local M = {}

-- So that a frame is still drawn in time.
local SLICE_MS = 4
local COLLECT_MS = 1
-- Device pixels: a picture in a board is decoded at most this large.
local MOST = 2048
-- Around the board in a preview, as a part of its side.
local BESIDE = 0.03
-- Bytes: a larger picture isn't embedded in a board, where it's a third larger and is kept with every step.
local MOST_EMBEDDED = 16 * 1000 * 1000
-- As pdog.program waits for a program that offers something and then doesn't give it.
local ANSWER_MS = 1000

--: Tools = {
--:   now_ms = Function({}, { Number }),
--:   schedule = Function({ Function({}, {}), Optional(Number) }, {}),
--:   collect_for = Optional(Function({ Number }, { Boolean })),
--: }
--: is_data_type(Tools)
--: extends(Tools, results.EventLoop)
--: Embedded = { image = Optional(pixel_images.PixelImage), why = String }
--: Options = {
--:   palette = List(color_choosers.NamedColor),
--:   palettes_by_board_format = Map(String, List(color_choosers.NamedColor)),
--:   random_bytes = Function({ Number }, { String }),
--:   tools = Tools,
--:   readers = Map(String, readers.BoardCodec),
--:   read_picture = Function({ String, Number, Function({ Optional(pixel_images.PixelImage), Optional(String) }, {}) }, {}),
--:   picture_of = Function({ display.DisplayList, Number, Number }, { pixel_images.PixelImage }),
--:   font = Function({ Number }, { layouts.TextStyle }),
--:   kind = Function({ String }, { Optional(String) }),
--:   read_file = Function({ String }, { Optional(String) }),
--:   things = Optional(things_at.ThingsAt),
--: }
--: is_data_type(Options)
--: extends(Options, board_way.BoardFormatPalettes)

function M.sliced(tools, work, told)
	--: is(tools, Tools); is(work, Function({ Function({}, {}) }, {})); is(told, Function({}, {}))
	--: returns(Function({}, {}))
	local ends_ms, is_stopped, collect_for = 0, false, tools.collect_for
	local go_on = create_step_function(function(pause) work(function() if tools.now_ms() >= ends_ms then pause() end end) end)
	local function go()
		--: returns()
		if is_stopped then return end
		ends_ms = tools.now_ms() + SLICE_MS
		if go_on() then return told() end
		if collect_for then collect_for(COLLECT_MS) end
		tools.schedule(go, tools.now_ms())
	end
	tools.schedule(go, tools.now_ms())
	return function() is_stopped = true end
end

function M.apply_edits(tools, reader, content, edits, told)
	--: is(tools, Tools); is(reader, readers.BoardCodec); is(content, String); is(edits, List(boards.Edit)); is(told, Function({ Optional(String), List(boards.Edit), Optional(String) }, {}))
	--: returns(Function({}, {}))
	local written, unfit, why = nil, {}, nil --: is(written, Optional(String)); is(unfit, List(boards.Edit)); is(why, Optional(String))
	return M.sliced(tools, function(pause)
		local out, left, problem = reader.change(content, edits, pause)
		written, unfit, why = out and out.content, left, problem
	end, function() told(written, unfit, why) end)
end

-- The bytes in a data: URL, or nil. Everything else would be loaded from somewhere.
local function bytes_in(address)
	--: is(address, String)
	--: returns(Optional(String))
	local from = address:match("^data:image/[^,;]*[^,]*;base64,()")
	return from and hash.bytes_from_base64(address:sub(from)) or nil
end

function M.new(disk_addresses, o)
	--: is(disk_addresses, disk.DiskAddresses); is(o, Options)
	--: returns(board_way.Opener)
	local function read(format, content, told)
		--: is(format, String); is(content, String); is(told, Function({ Optional(boards.Board), Optional(String) }, {}))
		--: returns(Function({}, {}))
		local reader = o.readers[format]
		if not reader then return function() end end
		local file, why = nil, nil --: is(file, Optional(boards.File)); is(why, Optional(String))
		return M.sliced(o.tools, function(pause) file, why = reader.read(content, pause) end, function() told(file and file.board, why) end)
	end
	local opener = { palette = o.palette, palettes_by_board_format = o.palettes_by_board_format, new_id = function() return ids(o.random_bytes) end, change = function(around, format, edits, told)
		local reader = o.readers[format]
		if not reader then return told(nil, {}, nil) end
		around.read_again(function(content)
			--: is(content, results.Result(String))
			if content.discriminator ~= "done" then return told(nil, {}, results.error_message_from_result(content)) end
			M.apply_edits(o.tools, reader, content.value, edits, told)
		end)
	end, read = function(around, format, text, told)
		if text then return read(format, text, told) end
		local stop, is_stopped = function() end, false --: is(stop, Function({}, {}))
		around.read_again(function(content)
			--: is(content, results.Result(String))
			if is_stopped then return end
			if content.discriminator ~= "done" then return told(nil, results.error_message_from_result(content)) end
			stop = read(format, content.value, told)
		end)
		return function()
			is_stopped = true
			stop()
		end
	end, pictures = function(told)
		--: is(told, Function({}, {}))
		local all, is_closed = {}, false --: is(all, Map(String, Embedded))
		return { picture = function(address)
			local known = all[address]
			if known then return known.image, known.why end
			local new = { image = nil, why = "" } --: is(new, Embedded)
			all[address] = new
			o.tools.schedule(function()
				if is_closed then return end
				local function put(image, why)
					--: is(image, Optional(pixel_images.PixelImage)); is(why, Optional(String))
					--: returns()
					if is_closed then return end
					new.image, new.why = image, image and "" or why or "This image can't be read."
					told()
				end
				local bytes = bytes_in(address)
				if bytes then o.read_picture(bytes, MOST, put) else put(nil, nil) end
			end, o.tools.now_ms())
			return nil, ""
		end, close = function() is_closed, all = true, {} end }
	end, read_pasted_items = function(given, embeds, told)
		-- first: what came already.
		local function take_rest(first)
			--: is(first, List(clipboards.PastedItem))
			--: returns()
			taking.read_items(given, { path_exists = function(path) return o.kind(path) ~= nil end, schedule_timeout = function(fn) o.tools.schedule(fn, o.tools.now_ms() + ANSWER_MS) end }, function(came, why)
				local out = first
				local function go(i)
					--: is(i, Number)
					--: returns()
					local one = came[i]
					if not one then return told(out, why) end
					local path, bytes, kind = one.path, one.bytes, one.media_type
					local name = path and path:match("[^/]+$") or one.name or ""
					local function add(text, link, picture, wide, high)
						--: is(text, Optional(String)); is(link, Optional(String)); is(picture, Optional(String)); is(wide, Number); is(high, Number)
						--: returns()
						out[#out + 1] = { text = text, link = link, image_data_url = picture, width_px = wide, height_px = high, path = path, name = name }
						go(i + 1)
					end
					if path and embeds and o.kind(path) == "file" then
						kind = clipboards.find_image_mime_type(name)
						bytes = kind and o.read_file(path) or nil
					end
					if not bytes or not kind or not kind:find("^image/") then return add(one.text, one.link, nil, 0, 0) end
					if #bytes > MOST_EMBEDDED then
						why = why or ("Can't paste “%s”: larger than %d MB."):format(name ~= "" and name or "image", MOST_EMBEDDED / 1000000)
						return add(nil, nil, nil, 0, 0)
					end
					local content, mime = bytes, kind:match("^[^;]+") or kind
					o.read_picture(content, MOST, function(image, trouble)
						if not image then
							why = why or "Can't paste the image: " .. (trouble or "unknown format") .. "."
							return add(nil, nil, nil, 0, 0)
						end
						add(nil, nil, "data:" .. mime .. ";base64," .. hash.base64_from_bytes(content), image.width, image.height)
					end)
				end
				go(1)
			end)
		end
		local things = o.things
		if not things or not given.media_types[handed.OWN] then return take_rest({}) end
		given.read(handed.OWN, function(text)
			local _, addresses = handed.read(text or "")
			local loose, has_files, out = {}, false, {} --: is(loose, List(String)); is(out, List(clipboards.PastedItem))
			for _, one in ipairs(addresses) do
				local at = thing.strip_version(one)
				if disk_addresses.path_from_address(at) then has_files = true else loose[#loose + 1] = at end
			end
			local function name(i)
				--: is(i, Number)
				--: returns()
				local at = loose[i]
				-- With nothing but such things, the other types say nothing more.
				if not at then
					if has_files or #loose == 0 then return take_rest(out) end
					return told(out, nil)
				end
				things.find(at, function(found)
					local called = found.name ~= "" and found.name or at
					out[#out + 1] = { text = called, link = links.link_from_resource_address(at), image_data_url = nil, width_px = 0, height_px = 0, path = nil, name = called }
					name(i + 1)
				end)
			end
			name(1)
		end)
	end, create_thumbnail = function(format, content, side, told)
		--: is(side, Number); is(told, Function({ Optional(way.Thumbnail) }, {}))
		read(format, content, function(whole_board)
			local first_page = whole_board and whole_board.board_pages and whole_board.board_pages[1]
			local board = whole_board and boards.get_page_board(whole_board, first_page and first_page.board_page_id)
			local box = board and painting.find_bounding_box(board)
			if not board or not box then return told(nil) end
			local beside = math.max(box.w, box.h, 1) * BESIDE
			local x, y, w, h = box.x - beside, box.y - beside, box.w + 2 * beside, box.h + 2 * beside
			local scale = math.min(1, side / math.max(w, h))
			local wide, high, list = math.max(1, math.floor(w * scale + 0.5)), math.max(1, math.floor(h * scale + 0.5)), display.new()
			local colors = { ink = 0xff1d2127, muted_color = 0xff454c59, line = 0xffc3c9d4, raised = 0xfff1f3f6, is_dark = false } --: is(colors, painting.Colors)
			-- Without a background of its own on white, as nobody knows where it's shown. Files and pictures on it are only named.
			local look = { background_color = painting.color(board.background, colors), colors = colors, text_halo = nil, sources = { picture = function() return nil, "" end, file = function(path)
				--: is(path, String)
				return { name = path:match("[^/]+$") or path, image = nil, text = nil, error_message = nil }
			end } } --: is(look, drawn.BoardRenderOptions)
			local painter = drawn.new(o.font, o.tools.now_ms)
			M.sliced(o.tools, function(pause)
				local function draw()
					--: returns(Boolean)
					list = display.new()
					list:shape({ x = 0, y = 0, width = wide, height = high }, 0xffffffff)
					return painter.draw(list, board, x, y, scale, { x = x, y = y, w = w, h = h }, look)
				end
				if draw() then return end
				repeat pause() until painter.prepare_next_items()
				draw()
			end, function() told({ picture = o.picture_of(list, wide, high) }) end)
		end)
	end } --: is(opener, board_way.Opener)
	return opener
end

return M
