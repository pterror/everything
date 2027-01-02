-- Shows a board: a drawing of Excalidraw or tldraw, or a JSON Canvas (docs/boards.md), and lets people change it (drawings.drawing_tools). Its text can be shown and edited instead.
--
--   ways.new({ text, opener, view_of, above }) -> a Way. above: as pdog.board_files has it. text: that of pdog.viewers.text. view_of("board"): "board" or "text", as set by the user; nil: as a board
--   Opener: pdog.opening_boards in windows, browser_client.opening_boards in pages
--     read(around, format, text, told) -> a function that stops it. told(board), or told(nil, why). text: what to read, or nil for the file. It never takes the window's turn for long
--     pictures(told) -> { picture, close }: the pictures that are in a board, as boards.item_renderer's Sources have them. told(): there's a new one
--     change(around, format, edits, told): told(the content of the file with these edits, those that don't fit), or told(nil, {}, why). It isn't written yet
--     new_id: boards.random_ids. palette: the colors that the tools offer. palettes_by_board_format: others for boards of these formats
--     small: as Way's, with the format; nil: there are no previews
--     take: as drawings.clipboard has it
--
-- What isn't saved yet is kept as edits. They are applied to whatever is in the file, also if another program has changed it, and only what is in the file by then is written over.
-- A step of more than WRITTEN_AT_ONCE edits is written down a moment later, in slices: until then, what is kept (out()) is without it, unless the window closes.
--
-- The plane has no edge that anybody would reach: around what is on the board is as much space as that takes itself, and at least SPACE. What the plane fits into the window is only what is on it.
local boards = require("boards.board")
local board_codec = require("boards.board_codec")
local clipboards = require("drawings.clipboard")
local board_files = require("pdog.board_files")
local carried = require("web.codec")
local changes = require("object_store.change_tracking")
local display = require("draw.display_list")
local drawings = require("drawings.drawing")
local drawing_tools = require("drawings.drawing_tools")
local color_choosers = require("ui.color_chooser")
--: local choosers = require("ui.chooser")
local drawn = require("boards.window_renderer")
local invoking = require("actions.action")
local json = require("web.json")
local painting = require("boards.item_renderer")
local pixel_images = require("draw.pixel_image")
local planes = require("ui.zoomable_plane")
local results = require("results")
local saved_board = require("boards.saved_board")
local declared_settings = require("pdog.settings_schema")
local seens = require("pdog.theme")
local storage_limits = require("boards.storage_limits")
local texts = require("unicode.text_operations")
local values = require("web.json_validation")
local way = require("pdog.viewer")
local weak = require("web.weak_map")

local M = {}

--: local Item = boards.Item
--: local Edit = boards.Edit
--: extends(drawings.DrawingTool, way.Tool)
local Pictures = {} --: is_interface(Pictures)
function Pictures.picture(picture_file_name)
	--: is(picture_file_name, String)
	--: returns(Optional(pixel_images.PixelImage), String)
end
function Pictures.close()
	--: returns()
end

-- The colors that tools offer for the formats that can only store certain ones.
local BoardFormatPalettes = {} --: is_interface(BoardFormatPalettes)
BoardFormatPalettes.palettes_by_board_format = {} --: is_interface_field(BoardFormatPalettes.palettes_by_board_format, Map(String, List(color_choosers.NamedColor)))
local Opener = {} --: is_interface(Opener); extends(Opener, BoardFormatPalettes)
function Opener.read(viewer_context, board_format, board_text, on_board_read)
	--: is(viewer_context, way.ViewerContext); is(board_format, String); is(board_text, Optional(String)); is(on_board_read, Function({ Optional(boards.Board), Optional(String) }, {}))
	--: returns(Function({}, {}))
end
function Opener.pictures(on_picture_loaded)
	--: is(on_picture_loaded, Function({}, {}))
	--: returns(Pictures)
end
function Opener.change(viewer_context, board_format, board_edits, on_board_changed)
	--: is(viewer_context, way.ViewerContext); is(board_format, String); is(board_edits, List(Edit)); is(on_board_changed, Function({ Optional(String), List(Edit), Optional(String) }, {}))
	--: returns()
end
function Opener.new_id()
	--: returns(String)
end
Opener.palette = {} --: is_interface_field(Opener.palette, List(color_choosers.NamedColor))
Opener.palettes_by_board_format = BoardFormatPalettes.palettes_by_board_format
Opener.create_thumbnail = {} --: is_interface_field(Opener.create_thumbnail, Optional(Function({ String, String, Number, Function({ Optional(way.Thumbnail) }, {}) }, {})))
Opener.read_pasted_items = {} --: is_interface_field(Opener.read_pasted_items, Optional(clipboards.ReadPastedItems))

--: Options = { text = way.Viewer, opener = Opener, find_default_view = Function({ String }, { Optional(String) }), find_parent_folder_address = Function({ String }, { Optional(String) }) }
--: is_data_type(Options)
-- The plane: x, y: the point of the board at its left upper corner. w, h: its size. inner: where on it everything is.
--: Frame = { x = Number, y = Number, w = Number, h = Number, inner = planes.PlaneArea }

local DRAGS = { "select area", "pan view" } --: is(DRAGS, List(String))
-- What is larger can't be undone after a restart, as it's written down at each step.
local MOST_KEPT = 2000
-- A step with more edits is written down in slices of SLICE_MS.
local WRITTEN_AT_ONCE, SLICE_MS = 500, 4
-- A JSON Canvas has neither shapes nor strokes. nil: all tools.
local TOOLS = { canvas = { "draw_select", "draw_arrow", "draw_text", "draw_erase" } } --: is(TOOLS, Map(String, List(String)))
-- Of Excalidraw: its black, its usual width of a line, and letters of 20 for that.
local INK, LINE, LETTERS = 0xff1e1e1e, 2, 10
local FORMATS = { excalidraw = "excalidraw", canvas = "canvas", tldr = "tldraw" } --: is(FORMATS, Map(String, String))
-- In units of the board: around everything, and beyond that.
local EDGE, SPACE = 40, 4000
-- While a large board is drawn for the first time.
local SHOWN_EACH_MS = 250
-- Logical pixels.
local LEAST_WIDE, LEAST_HIGH, WIDE, HIGH = 320, 240, 1200, 800

local ceil, floor, max, min = math.ceil, math.floor, math.max, math.min

local function format_of(name)
	--: is(name, String)
	--: returns(Optional(String))
	return FORMATS[texts.lowercase_ascii(name:match("%.([^.]+)$") or "")]
end

local kind = board_codec.Edit(carried.DATA_ONLY_ENDPOINT)
-- Each edit as JSON, once: a step stays the same, and making 20,000 of them takes 180 ms.
local written = weak.create() --: is(written, weak.WeakTable(Edit, json.Json))
local function json_of_one(edit)
	--: is(edit, Edit)
	--: returns(json.Json)
	local known = written.get(edit)
	if known == nil then
		known = saved_board.to_saved(kind.write(edit, ""))
		written.set(edit, known)
	end
	return known
end
local function json_of(edits)
	--: is(edits, List(Edit))
	--: returns(json.Json)
	local out = {} --: is(out, List(json.Json))
	for i, one in ipairs(edits) do out[i] = json_of_one(one) end
	return { discriminator = "list", items = out }
end
local function edits_of(value)
	--: is(value, Optional(json.Json))
	--: returns(List(Edit))
	local out = {} --: is(out, List(Edit))
	for i, one in ipairs(values.expect_items(value)) do out[i] = kind.read(saved_board.from_saved(one)) end
	return out
end

local function frame_of(board)
	--: is(board, boards.Board)
	--: returns(Frame)
	local box = painting.find_bounding_box(board) or { x = 0, y = 0, w = WIDE, h = HIGH } --: is(box, painting.Box)
	local left, top = floor(box.x) - EDGE, floor(box.y) - EDGE
	local w, h = ceil(box.x + box.w) + EDGE - left, ceil(box.y + box.h) + EDGE - top
	local space = max(SPACE, w, h)
	return { x = left - space, y = top - space, w = w + 2 * space, h = h + 2 * space, inner = { x = space, y = space, width = w, height = h } }
end

local function is_dark(document)
	--: is(document, seens.Document)
	--: returns(Boolean)
	local ink = document.ink
	-- Letters that are lighter than the middle are on something dark.
	return 0.299 * (floor(ink / 2 ^ 16) % 256) + 0.587 * (floor(ink / 2 ^ 8) % 256) + 0.114 * (ink % 256) > 128
end

function M.new(o)
	--: is(o, Options)
	--: returns(way.Viewer)
	local function open(around, told)
		--: is(around, way.ViewerContext); is(told, Function({ Optional(way.View) }, {}))
		--: returns()
		local found = format_of(around.resource.name)
		if not found then return told(nil) end
		local format = found
		local saved = around.saved_state
		local before = type(saved) == "table" and saved.discriminator == "object" and saved.fields or {} --: is(before, Map(String, json.Json))
		local as, noted = before.as, changes.create_change_log()
		if as ~= "text" and as ~= "board" then as = o.find_default_view("board") end

		-- text: the view of its text, once somebody wanted it. gone: why what is shown isn't what is in the file.
		local is_text, text, gone, is_closed, stop = false, nil, nil, false, way.do_nothing --: is(is_text, Boolean); is(text, Optional(way.View)); is(gone, Optional(String)); is(stop, Function({}, {}))
		-- file_board: all pages. board: only the page that is shown.
		local file_board, board, frame = nil, nil, nil --: is(file_board, Optional(boards.Board)); is(board, Optional(boards.Board)); is(frame, Optional(Frame))
		local shown_page_id = type(before.page) == "string" and before.page or nil
		-- pending: what isn't in the file yet, one list for each step. base: what is in the file. kept: them as JSON, nil if they have changed since.
		local pending, base, is_saving, kept = {}, nil, false, nil --: is(pending, List(List(Edit))); is(base, Optional(boards.Board)); is(is_saving, Boolean); is(kept, Optional(json.Json))
		-- late: the edits that are being written down in slices, from late_at on; nil: none. kept_before: what out() gives meanwhile. is_closing: nothing may be late any more.
		local late, late_at, kept_before, is_closing = nil, 1, nil, false --: is(late, Optional(List(Edit))); is(kept_before, Optional(json.Json)); is(is_closing, Boolean)
		local worked, edits_before = pcall(function() return edits_of(before.edits) end)
		local from_before = worked and edits_before or nil
		if before.edits and from_before then pending[#pending + 1] = from_before end
		local function unsaved()
			--: returns(List(Edit))
			local out = {} --: is(out, List(Edit))
			for _, step in ipairs(pending) do for _, one in ipairs(step) do out[#out + 1] = one end end
			return boards.merged(out)
		end
		local version = 0
		local function changed()
			version = version + 1
			noted:record_change("")
		end
		-- What undoes each step.
		local undoes = weak.create() --: is(undoes, weak.WeakTable(List(Edit), List(Edit)))
		local plane, painter = around.kept:get_plane_view("board"), drawn.new(function(size) return around.person.get_text_style(size) end, around.now_ms)
		local pictures, there = o.opener.pictures(changed), board_files.new(around, o.find_parent_folder_address, changed)
		-- worn, on: what `look` was made for: the look of the window, and the background of the board.
		local look, worn, on = nil, nil, nil --: is(look, Optional(drawn.BoardRenderOptions)); is(worn, Optional(seens.Document)); is(on, Optional(String))
		local function look_now()
			--: returns(drawn.BoardRenderOptions)
			local document, known = around.get_theme("board", around.resource).document, look
			local halo = document.halo and { color = document.halo.color, width_em = document.halo.wide } or nil --: is(halo, Optional(display.Halo))
			local background = board and board.background
			if known and worn == document and on == background then return known end
			local colors = { ink = document.ink, muted_color = document.pale, line = document.line, raised = document.raised, is_dark = is_dark(document) } --: is(colors, painting.Colors)
			local back = painting.color(background, colors)
			if back then
				local alpha = floor(floor(back / 2 ^ 24) * document.own_paper + 0.5)
				back = alpha * 2 ^ 24 + back % 2 ^ 24
				-- Nothing behind it shines through that letters would have to stand out from.
				if alpha >= declared_settings.READABLE * 255 then halo = nil end
			end
			local new = { background_color = back, colors = colors, text_halo = halo, sources = { picture = pictures.picture, file = there.file } } --: is(new, drawn.BoardRenderOptions)
			look, worn, on, version = new, document, background, version + 1
			return new
		end
		local function find_shown_page(whole_board)
			--: is(whole_board, boards.Board)
			--: returns(Optional(boards.BoardPage))
			local pages = whole_board.board_pages or {}
			for _, page in ipairs(pages) do if page.board_page_id == shown_page_id then return page end end
			return pages[1]
		end
		local function put(new)
			--: is(new, boards.Board)
			--: returns()
			local page = find_shown_page(new)
			local page_board = boards.get_page_board(new, page and page.board_page_id)
			local last, wanted = frame, frame_of(page_board)
			file_board, board = new, page_board
			if last then
				-- What is seen stays where it is.
				local scale = plane:get_scale()
				if wanted.x ~= last.x or wanted.y ~= last.y then plane:scroll_by((last.x - wanted.x) * scale, (last.y - wanted.y) * scale) end
			end
			frame = wanted
			changed()
		end
		local function show_page(page_id)
			--: is(page_id, String)
			--: returns()
			local now = file_board
			local page = now and find_shown_page(now)
			if not now or not page or page.board_page_id == page_id then return end
			shown_page_id, frame = page_id, nil
			plane:set_fit_mode("whole")
			put(now)
			noted:record_change("page")
			around.on_state_changed()
		end
		-- What is in the file, with what isn't saved yet.
		local function put_base(new)
			--: is(new, boards.Board)
			--: returns()
			base = new
			if #pending == 0 then return put(new) end
			local out = boards.change(new, unsaved())
			if #out.unfit > 0 then
				local gone_now, left = {}, {} --: is(gone_now, Set(Edit)); is(left, List(Edit))
				for _, one in ipairs(out.unfit) do gone_now[one] = true end
				for _, one in ipairs(unsaved()) do if not gone_now[one] then left[#left + 1] = one end end
				pending, kept = #left > 0 and { left } or {}, nil
				around.show_message(("The file changed on disk. Unsaved changes that no longer apply: %d."):format(#out.unfit))
			end
			put(out.board)
		end
		-- Makes these edits, and gives those that undo them; nil: none of them fits.
		local function write_late()
			--: returns()
			local all, until_ms = late, around.now_ms() + SLICE_MS
			if not all or is_closed then return end
			while late_at <= #all and around.now_ms() < until_ms do
				local one = all[late_at]
				if one then json_of_one(one) end
				late_at = late_at + 1
			end
			if late_at <= #all then
				around.timers:schedule_after(0, write_late)
				return
			end
			late, kept_before = nil, nil
			around.on_state_changed()
		end
		local function apply(edits)
			--: is(edits, List(Edit))
			--: returns(Optional(List(Edit)))
			local now = file_board
			if not now then return nil end
			local out, last = boards.change(now, edits), pending[#pending]
			if #out.unfit == #edits then return nil end
			-- Undoing the last step leaves nothing to save of it.
			if last and undoes.get(last) == edits and not is_saving then
				pending[#pending] = nil
			else
				if #edits > WRITTEN_AT_ONCE and not late then
					kept_before = #pending > 0 and (kept or json_of(unsaved())) or nil
					late, late_at = edits, 1
					around.timers:schedule_after(0, write_late)
				end
				pending[#pending + 1] = edits
			end
			undoes.set(edits, out.inverse_edits)
			kept = nil
			put(out.board)
			noted:record_change("as")
			return out.inverse_edits
		end
		-- Returns the page with an item that one of these edits is about, or nil if there are no pages or none of the items is on the board.
		local function find_page_of_edits(whole_board, edits)
			--: is(whole_board, boards.Board); is(edits, List(Edit))
			--: returns(Optional(String))
			local numbers = boards.numbers(whole_board)
			for _, one in ipairs(edits) do
				local item_id = ""
				if one.discriminator == "add" then item_id = one.item.id else item_id = one.id or "" end
				local item = whole_board.items[numbers[item_id] or 0]
				if item then return item.metadata.containing_board_page_id end
			end
			return nil
		end
		-- New items, which the tools create without a page, go to the one that is shown.
		local function put_new_items_on_shown_page(whole_board, edits)
			--: is(whole_board, boards.Board); is(edits, List(Edit))
			--: returns(List(Edit))
			local page, out = find_shown_page(whole_board), {} --: is(out, List(Edit))
			if not page then return edits end
			for _, one in ipairs(edits) do
				if one.discriminator ~= "add" then
					out[#out + 1] = one
					continue
				end
				local item, metadata = one.item, boards.copy_item_metadata(one.item.metadata)
				metadata.containing_board_page_id = page.board_page_id
				out[#out + 1] = { discriminator = "add", above_item_id = one.above_item_id, item = { id = item.id, rectangle = item.rectangle, style = item.style, content = item.content, metadata = metadata } }
			end
			return out
		end
		local function change_of(text_of, forth, back)
			--: is(text_of, String); is(forth, List(Edit)); is(back, List(Edit))
			--: returns(way.Change)
			local function run(edits, done)
				--: is(edits, List(Edit)); is(done, Function({ Optional(String) }, {}))
				--: returns(Optional(List(Edit)))
				local other, whole_board = apply(edits), file_board
				if not other then done("The items are no longer on the board.") end
				-- What is undone or redone has to be seen.
				if other and whole_board then
					local page_id = find_page_of_edits(whole_board, edits) or find_page_of_edits(whole_board, other)
					if page_id then show_page(page_id) end
				end
				return other
			end
			return { text = text_of, kept = #forth <= MOST_KEPT and function() return { discriminator = "object", fields = { text = text_of, forth = json_of(forth), back = json_of(back) } } end or nil, back = function(done)
				local other = run(back, done)
				if not other then return end
				forth = other
				done(nil)
			end, forth = function(done)
				local other = run(forth, done)
				if not other then return end
				back = other
				done(nil)
			end }
		end
		local function edit(edits, says)
			--: is(edits, List(Edit)); is(says, String)
			--: returns()
			local own = text
			local is_unsaved = own and own.unsaved
			if is_unsaved and is_unsaved() then return around.show_message("Save or discard the changes in the text first.") end
			local whole_board = file_board
			if not whole_board then return end
			local read_only_reason = whole_board.read_only_reason
			if read_only_reason then return around.show_message(read_only_reason) end
			-- It isn't fitted into the window again while somebody works on it.
			if plane.fit_mode then plane:zoom_by(1) end
			local storable_edits = storage_limits.fit_edits_to_storage_limits(whole_board, put_new_items_on_shown_page(whole_board, edits))
			local back = apply(storable_edits)
			if back then around.did(change_of(says, storable_edits, back)) end
			around.on_state_changed()
		end

		local function open_address(item)
			--: is(item, Item)
			--: returns()
			local address, is_path = painting.address(item)
			local follow = around.follow_link
			if not address then return end
			-- Into a file that is live on the board; one that isn't opens in a window of its own.
			if is_path then
				-- The press that led here asked for the focus, which the board has already.
				plane:cancel_focus_request()
				if there.enter(item.id) then return end
			end
			if is_path then there.open(address) elseif follow then follow(address) end
		end
		-- As everything that opens, a board is only viewed until it's edited.
		local function refused()
			--: returns()
			local key = around.key("edit")
			around.show_message("View only. " .. (key and "Press " .. key .. " to edit." or "Choose “" .. around.label("edit") .. "” to edit."))
		end
		local viewing = { on_edit_refused = refused, handle_open = function(item)
			--: is(item, Optional(Item))
			if item and painting.address(item) then
				open_address(item)
				return true
			end
			local press = around.press
			if not press or not press("text:double") then refused() end
			return false
		end } --: is(viewing, drawing_tools.ReadOnlyModeCallbacks)
		local all = drawing_tools.new({ read_only_mode_callbacks = viewing, plane = plane, create_id = o.opener.new_id, get_board = function() return board end, get_origin = function()
			local now = frame
			if not now then return 0, 0 end
			return now.x, now.y
		end, apply_edits = edit, on_displayed_board_changed = changed, -- Shift+drag pans other things but selects on a board, so "pan view" doesn't count for it here.
			find_drag_binding_id = function(input) return around.drag_of(input, input == "content:shift+drag" and { "select area" } or DRAGS) end, open_item = open_address, enabled_tool_ids = TOOLS[format], is_selection_tool_default = true,
			measure_text = function(words, size) return painter.measure(words, size) end, initial_color = INK, initial_line_width = LINE, text_size_per_line_width = LETTERS, has_freehand_strokes = true, palette = o.opener.palettes_by_board_format[format] or o.opener.palette, show_message = around.show_message, color_dialog = around.color_dialog, pick_color = around.pick_color, saved_state = before.drawing, ask_for_text = function(label, words, area, got)
				local ask, scale = around.ask_text, plane:get_scale()
				if ask then ask(label, words, area and { x = plane.left + area.x * scale, y = plane.top + area.y * scale, width = max(120, area.width * scale), height = max(24, area.height * scale) } or nil, got) end
			end })
		local hands, tools = all.selection_tool, {} --: is(tools, List(way.Tool))
		-- The part of the board that was drawn last.
		local seen_last = nil --: is(seen_last, Optional(painting.Box))
		local clipboard = clipboards.new({ get_board = function() return board end, get_visible_box = function() return seen_last end, copy_selected_items = hands.lift, remove_selection = hands.remove, paste_board = all.paste, create_text_item = all.create_text_item,
			measure_text = function(words, size) return painter.measure(words, size) end, write_clipboard = around.copy, read_clipboard = around.copied, show_message = around.show_message, read_pasted_items = o.opener.read_pasted_items, find_board_address = there.path_on })
		for _, one in ipairs(all.tools) do
			local press = one.press
			-- A key that a file on the board has no use for isn't the tool's either: it would delete, move or unselect the file's item. Escape leaves the file, as it does while no tool is in use (cancel).
			tools[#tools + 1] = { id = one.id, is_active_after_undo = one.is_active_after_undo, yields_escape = one.yields_escape, usage_hint = one.usage_hint, activate = one.activate, finish = one.finish, cancel_current_operation = function()
				if not there.is_entered() then return one.cancel_current_operation() end
				plane:request_focus()
				return true
			end, press = press and function(name) return not there.is_entered() and press(name) end or nil }
		end

		-- content: of its text, if that is what counts; nil: the file.
		local function read(content, done)
			--: is(content, Optional(String)); is(done, Function({ Optional(String) }, {}))
			--: returns()
			stop()
			stop = o.opener.read(around, format, content, function(new, why)
				if is_closed then return end
				if new then put_base(new) end
				gone = not new and (why or "it can't be read") or nil
				noted:record_change("says")
				done(gone)
			end)
		end
		local is_going_on, goes_on_since_ms = false, 0
		-- Makes the rest between frames: drawing all that is there already each time would take longer than making it.
		local function go_on()
			--: returns()
			if is_closed then return end
			local is_whole = painter.prepare_next_items()
			if not is_whole and around.now_ms() - goes_on_since_ms < SHOWN_EACH_MS then
				around.timers:schedule_after(0, go_on)
				return
			end
			is_going_on = false
			changed()
		end
		local over = { version = 0, needs_visible_box = true, draw = function(list, w, _, _, status)
			local now, moved = all.get_displayed_board()
			local shown_at, seen = frame, status.visible_box
			if not now or not shown_at or not seen then return end
			local scale = w / shown_at.w
			local part = { x = shown_at.x + seen.x / scale, y = shown_at.y + seen.y / scale, w = seen.width / scale, h = seen.height / scale } --: is(part, painting.Box)
			seen_last = part
			local is_whole = painter.draw(list, now, shown_at.x, shown_at.y, scale, part, look_now(), moved)
			local document = around.get_theme("board", around.resource).document
			all.draw(list, scale, document.accent, is_dark(document) and 0xff121212 or 0xffffffff)
			if is_whole or is_going_on then return end
			is_going_on, goes_on_since_ms = true, around.now_ms()
			around.timers:schedule_after(0, go_on)
		end } --: is(over, planes.PlaneOverlay)

		-- The items with files that can be live: turned ones can't, as nothing nested is drawn turned.
		local function files_on(shown_at)
			--: is(shown_at, Frame)
			--: returns(List(board_files.Wanted))
			local out, now, moved = {}, all.get_displayed_board() --: is(out, List(board_files.Wanted))
			local seen = seen_last
			if not now or not around.nest then return out end
			for _, item in ipairs(now.items) do
				local what, place = item.content, item.rectangle
				if what.discriminator ~= "file" or place.turned_radians ~= 0 then else
					local is_moved = moved ~= nil and moved.ids[item.id] == true
					local x, y = place.x + (is_moved and moved and moved.dx or 0), place.y + (is_moved and moved and moved.dy or 0)
					out[#out + 1] = { id = item.id, path = what.address, x = x - shown_at.x, y = y - shown_at.y, w = place.width, h = place.height,
						is_seen = seen ~= nil and x < seen.x + seen.w and y < seen.y + seen.h and x + place.width > seen.x and y + place.height > seen.y }
				end
			end
			return out
		end

		local function save()
			--: returns()
			if is_saving then return end
			local count, all = #pending, unsaved()
			is_saving = true
			around.show_message("Saving…")
			local function failed(why)
				--: is(why, Optional(String))
				--: returns()
				is_saving = false
				local reason = (why or "this board can't be written"):gsub("%.$", "")
				around.show_message("Not saved: " .. reason .. ".")
			end
			o.opener.change(around, format, all, function(content, unfit, why)
				if not content then return failed(why) end
				around.replace(content, function(result)
					is_saving = false
					if result.discriminator ~= "done" then return failed(results.error_message_from_result(result)) end
					if is_closed then return end
					-- What was changed since then isn't in it.
					local left, from = {}, base --: is(left, List(List(Edit)))
					for i, step in ipairs(pending) do if i > count then left[#left + 1] = step end end
					pending, kept = left, nil
					if from then base = boards.change(from, all).board end
					around.note()
					noted:record_change("as")
					around.show_message(#unfit == 0 and "Saved." or ("Saved. Changes dropped because their items are no longer in the file: %d."):format(#unfit))
					local own = text
					if own then own.check_for_changes() end
					read(nil, way.do_nothing)
				end)
			end)
		end

		local page_chooser = { id = "board_page", label = around.label("board_page") or "Page", get_value_text = function()
			noted:record_read("page")
			local page = file_board and find_shown_page(file_board)
			return page and page.board_page_name or nil
		-- Nothing else says that there is more than what is seen.
		end, is_always_visible = function() return true end, clear_value = nil, text_field = nil, list_groups = function()
			noted:record_read("page")
			local choices, page = {}, file_board and find_shown_page(file_board) --: is(choices, List(choosers.ChooserChoice))
			for i, one in ipairs(file_board and file_board.board_pages or {}) do choices[i] = { id = one.board_page_id, label = one.board_page_name, is_checked = one == page } end
			return { { label = "", discriminator = "one", choices = choices } }
		end, select_choice = show_page } --: is(page_chooser, choosers.Chooser)
		local function has_several_pages()
			--: returns(Boolean)
			local pages = file_board and file_board.board_pages
			return pages ~= nil and pages[2] ~= nil
		end

		local show
		local shown_view = nil --: is(shown_view, Optional(way.View))
		local function tools_now()
			--: returns(Optional(List(way.Tool)))
			if is_text then return text and text.tools end
			return tools
		end
		local function switch(to_text)
			--: is(to_text, Boolean)
			--: returns()
			around.edited(false)
			is_text = to_text
			if shown_view then shown_view.tools = tools_now() end
		end
		local function made()
			--: returns(way.View)
			local function other()
				--: returns(Optional(way.View))
				noted:record_read("as")
				return is_text and text or nil
			end
			local function action(id, run)
				--: is(id, String); is(run, Function({}, {}))
				--: returns(invoking.Action)
				return { id = id, required_parameters = {}, run = function(_, context)
					run()
					context.finish()
				end }
			end
			local view = { page = function()
				local own = other()
				if own then return own.page() end
				noted:record_read("")
				local document, now = around.get_theme("board", around.resource).document, frame
				local held = now and there.held(files_on(now), plane:get_scale()) or nil
				if there.look() then version = version + 1 end
				look_now()
				over.version = version
				if now then plane:set_fitted_area(now.inner) end
				return { title = around.resource.name, style_sheet = document.sheet, header_elements = {}, main_element = { discriminator = "plane", key = "board", accessible_name = around.resource.name, content_width = now and now.w or 1, content_height = now and now.h or 1, plane_view = plane, overlay = over, placed_elements = held } }
			end, size = function(w, h)
				local own, now = other(), frame
				if own then return own.size(w, h) end
				local inner = now and now.inner or { x = 0, y = 0, width = WIDE, height = HIGH } --: is(inner, planes.PlaneArea)
				return max(LEAST_WIDE, min(w or WIDE, WIDE, inner.width)), max(LEAST_HIGH, min(h or HIGH, HIGH, inner.height))
			end, zoom = function(by)
				local own = other()
				local zoom = own and own.zoom
				if own then
					if zoom then zoom(by) end
				elseif by then plane:zoom_by(by) else plane:reset_zoom() end
			end, text = function()
				local own = other()
				local of = own and own.text
				return of and of() or nil
			end, get_status_message = function()
				noted:record_read("says")
				local own = other()
				local says = own and own.get_status_message
				if own then return says and says() or nil end
				return gone and "Can't show this file as a board: " .. gone or nil
			end, notes = function()
				noted:record_read("")
				local own = other()
				local own_notes = own and own.notes
				if own then
					if own_notes then return own_notes() end
					return nil, false
				end
				local function list_descriptions(losses)
					--: is(losses, List(results.DataLoss))
					--: returns(Optional(String))
					local descriptions = {} --: is(descriptions, List(String))
					for i, loss in ipairs(losses) do descriptions[i] = loss.lost_item_description end
					return descriptions[1] and table.concat(descriptions, ", ") or nil
				end
				local missing, different = list_descriptions(board and board.display_losses or {}), list_descriptions(board and board.display_differences or {})
				-- What is missing stays in sight. That something looks different is only said where the name is shown.
				if missing then return "Not shown: " .. missing, true end
				return different and "Shown differently: " .. different or nil, false
			end, unsaved = function()
				noted:record_read("as")
				local own = text
				local is_unsaved = own and own.unsaved
				return #pending > 0 or is_unsaved ~= nil and is_unsaved()
			end, given = function()
				local own = text
				local tell_text = own and own.given
				if is_text or #pending == 0 then return tell_text and tell_text() or nil end
				local all_edits = unsaved()
				return { name = around.resource.name, type = "application/json", unsaved_content_identifier = "board " .. json.serialize_surrogateescape(json_of(all_edits)), write = function(give)
					o.opener.change(around, format, all_edits, function(content, unfit, why)
						if not content then around.show_message("Can't read this board with its unsaved changes: " .. (why or "it can't be written") .. ".") end
						if #unfit > 0 then around.show_message(("Not in the copy: changes of %d items that are no longer in the file."):format(#unfit)) end
						give(content)
					end)
				end }
			end, closing = function()
				local own = text
				local closing = own and own.closing
				is_closing = true
				if closing then closing() end
			end, close = function(done)
				local own = text
				is_closed = true
				stop()
				pictures.close()
				there.close()
				if own then own.close(done) else done() end
			end, add_folder_dragged_out_of_path = function(given)
				-- As text, nothing takes a folder.
				if other() then return given.finish_reading() end
				clipboard.paste_offered_board_data(given, given.finish_reading)
			end, serialize_state = function()
				local own, fields = text, {} --: is(fields, Map(String, json.Json))
				local out = own and own.serialize_state() or around.saved_state
				if type(out) == "table" and out.discriminator == "object" then for name, one in pairs(out.fields) do fields[name] = one end else end
				fields.as = is_text and "text" or "board"
				local is_late = late ~= nil and not is_closing and #pending > 0
				if #pending == 0 then kept = nil elseif not is_late then kept = kept or json_of(unsaved()) end
				fields.edits = is_late and kept_before or kept
				fields.drawing, fields.page = all.serialize_state(), shown_page_id
				return { discriminator = "object", fields = fields }
			end, tools = tools_now(), begins_editing = around.is_draft, choosers = function()
				noted:record_read("as")
				local own = other()
				local of = own and own.choosers
				if own then return of and of() or {} end
				noted:record_read("")
				local shown_choosers = {} --: is(shown_choosers, List(choosers.Chooser))
				if has_several_pages() then shown_choosers[1] = page_chooser end
				for _, one in ipairs(all.list_choosers()) do shown_choosers[#shown_choosers + 1] = one end
				return shown_choosers
			end, history = { can = function(is_back)
				local own = text
				local history = own and own.history
				return is_text and history ~= nil and history.can(is_back)
			end, step = function(is_back)
				local own = text
				local history = own and own.history
				return history ~= nil and history.step(is_back)
			end, text = "edit text" }, actions = function()
				noted:record_read("as")
				local out, own = {}, text --: is(out, List(invoking.Action))
				if is_text then out[1] = action("as_board", function() show("board") end) else out[1] = action("as_text", function() show("text") end) end
				local is_unsaved = own and own.unsaved
				if own and (is_text or is_unsaved and is_unsaved()) then for _, one in ipairs(own.actions()) do out[#out + 1] = one end end
				if is_text then return out end
				if #pending > 0 then
					out[#out + 1] = action("save", save)
					out[#out + 1] = action("discard", function()
						local now, from = unsaved(), base
						if not from then return end
						local back = boards.change(from, now).inverse_edits
						if apply(back) then around.did(change_of("discard changes", back, now)) end
						-- That is what is in the file.
						pending, kept = {}, nil
						put(from)
						noted:record_change("as")
						around.on_state_changed()
					end)
				end
				-- Not from within a file on the board: a key that it has no use for doesn't change the board around it.
				local function outside(run)
					--: is(run, Function({}, {}))
					--: returns(Function({}, {}))
					return function() if not there.is_entered() then run() end end
				end
				local only, is_edited = hands.get_selected_ids(), all.get_active_tool_id() ~= nil
				local function changing(id, run)
					--: is(id, String); is(run, Function({}, {}))
					--: returns()
					-- While it's edited, also with nothing selected, so that their keys don't mean the file then.
					if is_edited or only[1] then out[#out + 1] = action(id, outside(function() if all.get_active_tool_id() then run() else refused() end end)) end
				end
				changing("delete_items", function() hands.remove(nil) end)
				changing("duplicate_items", hands.duplicate)
				out[#out + 1] = action("select_all_items", outside(hands.choose_all))
				-- With nothing selected, their keys mean the file, as in any window.
				if only[1] then
					out[#out + 1] = action("copy_items", outside(function() clipboard.copy_selection() end))
				end
				if only[1] then changing("cut_items", function() clipboard.cut_selection() end) end
				changing("paste_items", clipboard.paste)
				local now, id = board, only[1]
				local item = now and id and not only[2] and now.items[boards.numbers(now)[id] or 0] or nil
				-- Whatever a double click on it opens (painting.address): a link that the item has, or the address that the item is.
				local address, is_path = nil, false --: is(address, Optional(String)); is(is_path, Boolean)
				if item then address, is_path = painting.address(item) end
				if item and address and not is_path then out[#out + 1] = action("open_item_link", function() open_address(item) end) end
				local path = item and item.content.discriminator == "file" and item.content.address or nil
				if path then out[#out + 1] = action("open_item_file", function() there.open(path) end) end
				return out
			end, cancel = function()
				if is_text then return false end
				-- Out of a file on the board: the keys and the wheel are the board's again.
				if there.is_entered() then
					plane:request_focus()
					return true
				end
				return hands.key("escape")
			end, hold = function(id, is_down, input) return not (is_down and is_text) and hands.handle_drag_key(id, is_down, input) end, again = function(data)
				local f = values.expect_fields(data)
				return change_of(values.expect_text(f.text), edits_of(f.forth), edits_of(f.back))
			end, places = function()
				local out, now, shown_at = {}, board, frame --: is(out, List(way.Place))
				if is_text or not now or not shown_at then return out end
				local page = find_shown_page(now)
				for _, one in ipairs(has_several_pages() and now.board_pages or {}) do
					if one ~= page then out[#out + 1] = { key = "page " .. one.board_page_id, label = one.board_page_name, note = "Page", go = function() show_page(one.board_page_id) end } end
				end
				for _, one in ipairs(now.items) do
					local name = one.content.discriminator == "group" and one.content.text or ""
					if name ~= "" then
						local place = one.rectangle
						out[#out + 1] = { key = "group " .. one.id, label = name, note = "Group", go = function()
							plane:scroll_into_view({ x = place.x - shown_at.x, y = place.y - shown_at.y, width = place.width, height = place.height })
						end }
					end
				end
				return out
			end, about = function()
				noted:record_read("")
				local now = board
				if not now or is_text then return nil end
				return ("%d item%s"):format(#now.items, #now.items == 1 and "" or "s")
			end, is_paper = true, check_for_changes = function()
				local own = text
				if own then own.check_for_changes() end
				-- What is written in the text counts, until it's saved or discarded.
				if not own or not is_text then read(nil, way.do_nothing) end
			end, reload = function(done)
				local own = text
				local reload = own and own.reload
				if own and is_text then
					if reload then reload(done) else done(nil) end
				else read(nil, done) end
			end, shows_as = function() return is_text and "as_text" or "as_board" end, default_of = function(id)
				local value, setting_of = id == "as_board" and "board" or id == "as_text" and "text" or nil, around.view_setting
				local setting = setting_of and setting_of("board")
				if not value or not setting then return nil end
				local out = { label = "board", is_now = (setting.value or "board") == value, set = function() setting.set(value ~= "board" and value or nil) end } --: is(out, way.Default)
				return out
			end } --: is(view, way.View)
			shown_view = view
			return view
		end

		local function open_text(done)
			--: is(done, Function({ Boolean }, {}))
			--: returns()
			if text then return done(true) end
			o.text.open(around, function(view)
				if is_closed then
					if view then view.close(way.do_nothing) end
					return
				end
				text = view
				done(view ~= nil)
			end)
		end
		show = function(wanted)
			--: is(wanted, String)
			--: returns()
			if wanted == "text" and #pending > 0 then return around.show_message("Save or discard the changes first to show the file as text.") end
			if wanted == "text" then
				return open_text(function(is_there)
					local own = text
					local field = own and own.text
					local shown = field and field()
					if not is_there then return around.show_message("This file can't be shown as text.") end
					switch(true)
					if shown then shown:request_focus() end
					noted:record_change("as")
					around.on_state_changed()
				end)
			end
			local own = text
			local field = own and own.text
			local shown = field and field()
			read(shown and shown:get_text() or nil, function(why)
				if why then return around.show_message("Can't show this text as a board: " .. why .. ".") end
				switch(false)
				plane:request_focus()
				noted:record_change("as")
				around.on_state_changed()
			end)
		end
		if as == "text" then
			return open_text(function(is_there)
				if not is_there then return told(nil) end
				is_text = true
				told(made())
			end)
		end
		read(nil, function(why)
			if not why then
				plane:request_focus()
				return told(made())
			end
			is_closed = true
			pictures.close()
			there.close()
			around.refuse("Can't show this file as a board: " .. why .. ".")
			told(nil)
		end)
	end
	local opener_small = o.opener.create_thumbnail
	local small = opener_small and function(_, read, side, told, of)
		--: is(read, Function({ results.ResultCallback(String) }, {})); is(side, Number); is(told, Function({ Optional(way.Thumbnail) }, {})); is(of, way.ThumbnailRequest)
		local format = format_of(of.name)
		if not format then return told(nil) end
		read(function(content)
			if content.discriminator ~= "done" then return told(nil) end
			opener_small(format, content.value, side, told)
		end)
	end or nil
	local own = { id = "board", supported_type_name = "files.file.File", open = open, create_thumbnail = small } --: is(own, way.Viewer)
	return own
end

return M
