-- Shows an image. Edits are kept as steps over the original, so they can still be changed later. They are cropping, and what is drawn over it. The file isn't changed until the user saves. Copying or dragging the image to another app
-- provides the edited version.
--
--   picture({ checkers, opener, draw }) -> a Way. draw: what the tools for drawing over it need (drawings.image_drawing): the colors that are offered, and boards.random_ids; nil: it can't be drawn on. checkers(one, other) -> an image of 2 by 2 squares in these colors
--   Opener: first(around, told): the image in the file, or nil if it isn't one. of_content(content, told): the image for this file content, or nil. small, keeps_small: as in Way. fill_behind: of pdog.zoomable_viewer
--   Opened: content: of the file. is_png: whether it's a PNG without animation. can_save(): whether an edited version can be saved in the format of the file. close(): the image is no longer shown
--     grid: where the edges of an area can be so that the file isn't encoded again when it's saved; nil: that makes no difference
--     show(part or nil, timers, told) -> Showing: that part, or the whole image. told(): `solid` is available now
--     fill(part or nil, shapes, mode, is_named_nine, timers) -> image.background_pixels's Filled: that part, or the whole image, with these shapes over it, for something that it fills
--     again(around, is_anew, hear): checks the file again. is_anew: reopens it even if it's unchanged
--     crop(part, as, shapes, give): give(new), or give(nil, why): the part as a file, with these items (drawings.drawing) over it. as: the format that it has to have, and its quality (pdog.image_formats); nil: a JPEG stays one, and anything else becomes a PNG. new: content: of the file, or what writes it, if it's on another computer; read(told): then the content itself, or nil; is_png; lost: a message about what the file has and this one doesn't, or nil
--     without(part or nil, shapes, give): that part, or the whole image, without metadata. give(content, is_png, said), content: as in New: as in image.metadata.remove_metadata; nil: not supported
--       replace: nil: the content is here. Otherwise it's on the computer of the file: puts it there, and what was there before into the trash. told(before, said): that back in its place, as another Replace, and what the user should know, or ""; told(nil, why)
--   Again: opened: the new image. gone: why the file can't be read. why: why it can be read but not shown. All nil: the image is unchanged
--   Showing: solid: image.opaque_region, for an animated image with transparency
local display_lists = require("draw.display_list")
--: local image_orientation = require("image.orientation")
local changes = require("object_store.change_tracking")
local invoking = require("actions.action")
local picture_formats = require("pdog.image_formats")
--: local picture_formats = require("pdog.image_formats")
local pixel_images = require("draw.pixel_image")
local places = require("actions.new_item_location")
local boards = require("boards.board")
local drawings = require("drawings.drawing")
local color_choosers = require("ui.color_chooser")
local drawn = require("boards.window_renderer")
local fillings = require("image.background_pixels")
local filling = require("ui.object_fit")
local json = require("web.json")
local layouts = require("text.layout")
local texts = require("unicode.text_operations")
local nine_patch = require("image.nine_patch")
local paints = require("draw.paint")
local pictures = require("image.image_reader")
local on_picture = require("drawings.image_drawing")
local on_plane = require("pdog.zoomable_viewer")
local planes = require("ui.zoomable_plane")
local results = require("results")
local seens = require("pdog.theme")
local shown = require("ui.window_renderer")
local steps = require("image.mipmap_tiles")
local timers = require("ui.timer")
local values = require("web.json_validation")
local way = require("pdog.viewer")

--: local Json = json.Json
--: local Part = image_orientation.ImageRectangle
local Solid = {} --: is_interface(Solid)
function Solid.is_known()
	--: returns(Boolean)
end
function Solid.rects(image_left_px, image_top_px, image_display_scale, hit_margin_px, area_width_px, area_height_px)
	--: is(image_left_px, Number); is(image_top_px, Number); is(image_display_scale, Number); is(hit_margin_px, Number); is(area_width_px, Number); is(area_height_px, Number)
	--: returns(Optional(List(display_lists.LogicalRect)))
end
function Solid.rects_of(image_x_from_display_x, image_y_from_display_y, area_width_px, area_height_px, always_opaque_image_rectangles)
	--: is(image_x_from_display_x, Function({ Number }, { Number })); is(image_y_from_display_y, Function({ Number }, { Number })); is(area_width_px, Number); is(area_height_px, Number); is(always_opaque_image_rectangles, List(display_lists.LogicalRect))
	--: returns(Optional(List(display_lists.LogicalRect)))
end

-- why(): why it can't be shown, or nil
local Showing = {} --: is_interface(Showing)
Showing.large_image = {} --: is_interface_field(Showing.large_image, shown.LargeImage)
Showing.solid = {} --: is_interface_field(Showing.solid, Optional(Solid))
Showing.get_error_message = {} --: is_interface_field(Showing.get_error_message, Optional(Function({}, { Optional(String) })))
function Showing.stop()
	--: returns()
end

--: FilledWith = { picture = OpenedImage, part = Part, shapes = List(boards.Item), is_mirrored = Boolean }
--: Again = { opened = Optional(OpenedImage), read_error_message = Optional(String), display_error_message = Optional(String) }
--: Replace = Function({ Function({ Optional(Replace), String }, {}) }, {})
--: New = { content = way.Content, read = Optional(Function({ Function({ Optional(String) }, {}) }, {})), is_png = Boolean, format = Optional(String), data_loss_message = Optional(String), replace = Optional(Replace) }
--: is_data_type(New)
-- problem: what of the file isn't shown as it is meant, a sentence, or nil. shows_preview: it's only a small preview of the image, so `problem` stays in sight
local OpenedImage = {} --: is_interface(OpenedImage)
OpenedImage.shows_preview = {} --: is_interface_field(OpenedImage.shows_preview, Optional(Boolean))
OpenedImage.problem = {} --: is_interface_field(OpenedImage.problem, Optional(String))
OpenedImage.width = {} --: is_interface_field(OpenedImage.width, Number)
OpenedImage.height = {} --: is_interface_field(OpenedImage.height, Number)
OpenedImage.count = {} --: is_interface_field(OpenedImage.count, Number)
OpenedImage.has_alpha = {} --: is_interface_field(OpenedImage.has_alpha, Boolean)
OpenedImage.finest = {} --: is_interface_field(OpenedImage.finest, Number)
OpenedImage.content = {} --: is_interface_field(OpenedImage.content, String)
OpenedImage.is_png = {} --: is_interface_field(OpenedImage.is_png, Boolean)
OpenedImage.grid = {} --: is_interface_field(OpenedImage.grid, Optional(planes.PlaneGrid))
function OpenedImage.can_save()
	--: returns(Boolean)
end
function OpenedImage.formats()
	--: returns(List(String))
end
function OpenedImage.start_display(picture_part, timer_queue, on_picture_changed)
	--: is(picture_part, Optional(Part)); is(timer_queue, timers.TimerQueue); is(on_picture_changed, Function({}, {}))
	--: returns(Showing)
end
function OpenedImage.fill(picture_part, board_items, fill_mode, is_nine_patch_by_name, timer_queue)
	--: is(picture_part, Optional(Part)); is(board_items, List(boards.Item)); is(fill_mode, String); is(is_nine_patch_by_name, Boolean); is(timer_queue, timers.TimerQueue)
	--: returns(fillings.BackgroundImage)
end
function OpenedImage.reload(viewer_context, reloads_unchanged_file, on_picture_reloaded)
	--: is(viewer_context, way.ViewerContext); is(reloads_unchanged_file, Boolean); is(on_picture_reloaded, Function({ Again }, {}))
	--: returns()
end
function OpenedImage.crop(picture_part, image_format_options, board_items, enlargement_factor, on_cropped)
	--: is(picture_part, Part); is(image_format_options, Optional(picture_formats.ImageFormatOptions)); is(board_items, List(boards.Item)); is(enlargement_factor, Number); is(on_cropped, Function({ Optional(New), Optional(String) }, {}))
	--: returns()
end
OpenedImage.create_copy_without_metadata = {} --: is_interface_field(OpenedImage.create_copy_without_metadata, Optional(Function({ Optional(Part), List(boards.Item), Function({ Optional(way.Content), Boolean, String }, {}) }, {})))
function OpenedImage.close()
	--: returns()
end

local Opener = {} --: is_interface(Opener)
Opener.keeps_small = {} --: is_interface_field(Opener.keeps_small, Optional(Function({ String, String }, { Boolean })))
Opener.fill_behind = {} --: is_interface_field(Opener.fill_behind, on_plane.FillBehind)
function Opener.open_viewed_image(viewer_context, on_picture_opened)
	--: is(viewer_context, way.ViewerContext); is(on_picture_opened, Function({ Optional(OpenedImage) }, {}))
	--: returns()
end
function Opener.of_content(picture_content, on_picture_opened)
	--: is(picture_content, String); is(on_picture_opened, Function({ Optional(OpenedImage) }, {}))
	--: returns()
end
Opener.create_thumbnail = {} --: is_interface_field(Opener.create_thumbnail, Optional(Function({ String, Function({ results.ResultCallback(String) }, {}), Number, Function({ Optional(way.Thumbnail) }, {}), way.ThumbnailRequest }, {})))

--: extends(drawings.DrawingTool, way.Tool)
--: Draw = { palette = List(color_choosers.NamedColor), new_id = Function({}, { String }) }
--: is_data_type(Draw)
--: Options = { checkers = Function({ Number, Number }, { pixel_images.PixelImage }), opener = Opener, draw = Optional(Draw) }
--: is_data_type(Options)

local DRAGS = { "select area", "pan view" } --: is(DRAGS, List(String))
-- How far from an edge a press still grabs it (logical pixels).
local NEAR = 4

-- A file extension begins with a letter here: the title of an unsaved screenshot has none, and ends with a time such as "18.45.05".
local function split_file_extension(file_name)
	--: is(file_name, String)
	--: returns(String, Optional(String))
	local name_without_extension, file_extension = file_name:match("^(.+)%.(%a[^.]*)$")
	return name_without_extension or file_name, file_extension
end

-- Converts the visible part of a picture to JSON and back.
local function part_json(part)
	--: is(part, image_orientation.ImageRectangle)
	--: returns(Json)
	return { discriminator = "object", fields = { x = part.x, y = part.y, width = part.width, height = part.height } }
end

return function(o)
	--: is(o, Options)
	local function open(around, told)
		--: is(around, way.ViewerContext)
		--: is(told, Function({ Optional(way.View) }, {}))
		--: returns()
		o.opener.open_viewed_image(around, function(opened)
				if not opened then return told(nil) end
				local picture, kept, noted = opened, around.kept, changes.create_change_log()
				--: is(picture, OpenedImage)
				local whole, gone, token = { x = 0, y = 0, width = picture.width, height = picture.height }, nil, 0
				--: is(whole, image_orientation.ImageRectangle); is(gone, Optional(String)); is(token, Number)
				local function part_of(value)
					--: is(value, Optional(Json))
					--: returns(image_orientation.ImageRectangle)
					local worked, part = pcall(function()
						local f = values.expect_fields(value)
						local x, y, w, h = math.floor(values.expect_number(f.x)), math.floor(values.expect_number(f.y)), math.floor(values.expect_number(f.width)), math.floor(values.expect_number(f.height))
						if x < 0 or y < 0 or w < 1 or h < 1 or x + w > whole.width or y + h > whole.height then return whole end
						local out = { x = x, y = y, width = w, height = h } --: is(out, image_orientation.ImageRectangle)
						return out
					end)
					return worked and part or whole
				end
				local function step_of(value)
					--: is(value, Optional(Json))
					--: returns(Optional(Json))
					local worked, step = pcall(function()
						local f = values.expect_fields(value)
						-- The file has a different picture now.
						if values.expect_number(f.of_width) ~= whole.width or values.expect_number(f.of_height) ~= whole.height then return nil end
						return values.expect_items(f.steps)[1]
					end)
					if not worked then step = nil end
					-- Earlier versions of the program stored the part directly.
					return step == nil and value or step
				end
				local part, showing, is_cropping = part_of(step_of(around.saved_state)), nil, false
				-- Without the size of the interface: a picture has its own.
				local function style(size)
					--: is(size, Number)
					--: returns(layouts.TextStyle)
					return { fonts = around.person.get_text_style(16).fonts, size = size }
				end
				local painter = drawn.new(style, around.now_ms)
				local function measure(text, size) return painter.measure(text, size) end
				--: is(measure, drawings.TextMeasurer)
				-- What is drawn over it (drawings.drawing).
				local is_read, saved_shapes = pcall(function()
					local f = values.expect_fields(around.saved_state)
					return f.items and drawings.parse_items(f.items) or drawings.parse_legacy_shapes(f.shapes, measure)
				end)
				local shapes = is_read and saved_shapes or {} --: is(shapes, List(boards.Item))
				local crop_to = nil --: is(crop_to, Optional(Function({ planes.PlaneArea }, {})))
				--: is(part, image_orientation.ImageRectangle); is(showing, Optional(Showing)); is(is_cropping, Boolean)
				local solid_number, is_closed = 0, false
				local placed = on_plane.new(around, "picture", o.opener.fill_behind)
				local plane = placed.plane
				local function is_cropped()
					--: returns(Boolean)
					return part.width ~= whole.width or part.height ~= whole.height
				end
				local function is_changed()
					--: returns(Boolean)
					return is_cropped() or #shapes > 0
				end
				-- While cropping, the whole picture is visible, and `part` is what will be left.
				local function visible()
					--: returns(image_orientation.ImageRectangle)
					return is_cropping and whole or part
				end
				local function ask_area()
					plane:select_area(function() end, { x = part.x, y = part.y, width = part.width, height = part.height }, picture.grid, function(area) if crop_to then crop_to(area) end end)
				end
				local function look_at(new)
					--: is(new, image_orientation.ImageRectangle)
					--: returns()
					local before = showing
					part, solid_number = new, solid_number + 1
					showing = picture.start_display(not is_cropping and is_cropped() and part or nil, kept:get_timer_queue(), function() noted:record_change("") end)
					if before then before.stop() end
					if is_cropping then ask_area() end
					noted:record_change("")
				end
				local function show(one)
					--: is(one, image_orientation.ImageRectangle)
					--: returns()
					if is_cropping then
						part = part_of(part_json(one))
						plane:set_selected_area({ x = part.x, y = part.y, width = part.width, height = part.height })
						noted:record_change("")
					else
						look_at(part_of(part_json(one)))
						plane:set_fit_mode("all")
					end
					around.note()
				end
				-- Gives the edits that undo these.
				local function put(edits)
					--: is(edits, List(boards.Edit))
					--: returns(List(boards.Edit))
					local out = boards.change(drawings.create_board(shapes), edits)
					shapes = out.board.items
					noted:record_change("")
					around.note()
					return out.inverse_edits
				end
				-- A change that isn't saved to the file: of the visible part, of the drawing, or of both.
				local function change_of(text, before, new, edit)
					--: is(text, String); is(before, image_orientation.ImageRectangle); is(new, image_orientation.ImageRectangle); is(edit, Optional(drawings.ReversibleEdits))
					--: returns(way.Change)
					local function go(to, change, done)
						--: is(to, image_orientation.ImageRectangle); is(change, Optional(List(boards.Edit))); is(done, Function({ Optional(String) }, {}))
						--: returns()
						if change then put(change) end
						if to.x ~= part.x or to.y ~= part.y or to.width ~= part.width or to.height ~= part.height then show(to) end
						done(nil)
					end
					return { text = text, kept = function()
						local fields = { text = text, before = part_json(before), after = part_json(new) } --: is(fields, Map(String, Json))
						if edit then fields.edits = { discriminator = "object", fields = { forth = drawings.serialize_edits(edit.redo_edits), back = drawings.serialize_edits(edit.undo_edits) } } end
						return { discriminator = "object", fields = fields }
					end, back = function(done) go(before, edit and edit.undo_edits, done) end, forth = function(done) go(new, edit and edit.redo_edits, done) end }
				end
				local function crop(new)
					--: is(new, image_orientation.ImageRectangle)
					--: returns()
					local before = part
					if new.x == before.x and new.y == before.y and new.width == before.width and new.height == before.height then return end
					show(new)
					around.did(change_of(is_cropped() and "crop" or "remove crop", before, new, nil))
				end
				-- The file as it is.
				-- The window goes on with another file, which has all that was drawn and cropped here.
				local is_taken = false
				local function discard()
					local before, gone = part, {} --: is(gone, List(boards.Edit))
					for _, one in ipairs(shapes) do gone[#gone + 1] = { discriminator = "remove", id = one.id } end
					local edit = nil --: is(edit, Optional(drawings.ReversibleEdits))
					if #gone > 0 then edit = { redo_edits = gone, undo_edits = put(gone) } end
					if is_cropped() then show(whole) end
					around.did(change_of(#gone == 0 and "remove crop" or "discard changes", before, whole, edit))
				end
				crop_to = function(area) crop({ x = area.x, y = area.y, width = area.width, height = area.height }) end
				local function again(data)
					--: is(data, Json)
					--: returns(way.Change)
					local f = values.expect_fields(data)
					local edit, own = f.edit, nil --: is(own, Optional(drawings.ReversibleEdits))
					if f.edits then
						local both = values.expect_fields(f.edits)
						own = { redo_edits = drawings.parse_edits(both.forth), undo_edits = drawings.parse_edits(both.back) }
					elseif edit then own = drawings.parse_legacy_change(edit, measure) end
					return change_of(values.expect_text(f.text), part_of(f.before), part_of(f.after), own)
				end
				-- The part that is to be left of the file's next content.
				local next_part = nil --: is(next_part, Optional(image_orientation.ImageRectangle))
				local function look_again(is_anew, done)
					--: is(is_anew, Boolean); is(done, Function({ Optional(String) }, {}))
					--: returns()
					token = token + 1
					local mine = token
					picture.reload(around, is_anew, function(now)
						local new = now.opened
						-- The window was closed, or a newer check has started.
						if mine ~= token then
							if new then new.close() end
							return done(nil)
						end
						if now.read_error_message ~= gone then
							gone = now.read_error_message
							noted:record_change("says")
						end
						if not new then return done(now.read_error_message or now.display_error_message) end
						local before, was_cropped = picture, is_cropped()
						picture = new
						local is_as_large = new.width == whole.width and new.height == whole.height
						whole = { x = 0, y = 0, width = new.width, height = new.height }
						local wanted = next_part
						next_part = nil
						look_at(wanted and part_of(part_json(wanted)) or was_cropped and is_as_large and part or whole)
						before.close()
						done(nil)
					end)
				end
				-- A copy of a picture without pixels, such as an SVG, is as large as it's shown.
				local function enlargement()
					--: returns(Number)
					return steps.get_enlargement_factor(picture.finest, plane:get_scale(), part, whole.width, whole.height)
				end
				local function copy_size()
					--: returns(Optional(String))
					if picture.finest >= 0 then return nil end
					local by = enlargement()
					return ("%d × %d"):format(math.floor(part.width * by + 0.5), math.floor(part.height * by + 0.5))
				end
				-- The name of a copy: that of the file, what was done to it, and the ending of what it became. If it's taken, the folder adds a number.
				local function new_name(new_ending)
					--: is(new_ending, Optional(String))
					--: returns(String)
					local stem, ending = split_file_extension(around.resource.name)
					local done = #shapes > 0 and " edited" or is_cropped() and " cropped" or ""
					new_ending = new_ending or ending
					return stem .. done .. (new_ending and "." .. new_ending or "")
				end
				-- Writes new content to the file, and updates the visible part and the undo steps.
				local function write(to, new_part, new_shapes, done)
					--: is(to, String); is(new_part, image_orientation.ImageRectangle); is(new_shapes, List(boards.Item))
					--: is(done, Function({ Optional(String) }, {}))
					--: returns()
					around.replace(to, function(result)
						if result.discriminator ~= "done" then return done(results.error_message_from_result(result)) end
						o.opener.of_content(to, function(new)
							if not new then return done("Can't read the image.") end
							local before = picture
							picture, whole = new, { x = 0, y = 0, width = new.width, height = new.height }
							shapes = new_shapes
							look_at(new_part)
							before.close()
							around.note()
							done(nil)
						end)
					end)
				end
				local function replace(old, new, old_part, old_shapes)
					--: is(old, String); is(new, String); is(old_part, image_orientation.ImageRectangle); is(old_shapes, List(boards.Item))
					--: returns()
					local new_part = { x = 0, y = 0, width = old_part.width, height = old_part.height } --: is(new_part, image_orientation.ImageRectangle)
					-- Move the original to the trash first, so that it can always be restored.
					around.put_in_trash(old, function(why)
						if why then return around.show_message("Not saved. Can't move the original to the trash: " .. why) end
						write(new, new_part, {}, function(trouble)
							if trouble then return around.show_message("Not saved: " .. trouble) end
							around.show_message("Saved. The original is in the trash.")
							around.did({ text = "save", back = function(done) write(old, old_part, old_shapes, done) end, forth = function(done) write(new, new_part, {}, done) end })
						end)
					end)
				end
				-- The same if the new content is on the computer of the file.
				local function replace_there(put, old_part, old_shapes)
					--: is(put, Replace); is(old_part, image_orientation.ImageRectangle); is(old_shapes, List(boards.Item))
					--: returns()
					local new_part = { x = 0, y = 0, width = old_part.width, height = old_part.height } --: is(new_part, image_orientation.ImageRectangle)
					local before, after, said = nil, nil, "" --: is(before, Optional(Replace)); is(after, Optional(Replace))
					local function run(one, new, new_shapes, done)
						--: is(one, Optional(Replace)); is(new, image_orientation.ImageRectangle); is(new_shapes, List(boards.Item)); is(done, Function({ Optional(Replace), Optional(String) }, {}))
						--: returns()
						if not one then return done(nil, "The other version no longer exists.") end
						next_part = new
						one(function(other, why)
							if not other then
								next_part = nil
								return done(nil, why)
							end
							shapes = new_shapes
							look_again(true, function(trouble)
								around.note()
								said = why
								done(other, trouble)
							end)
						end)
					end
					run(put, new_part, {}, function(other, why)
						if not other then return around.show_message("Not saved: " .. (why or "")) end
						before = other
						around.show_message(why or said ~= "" and "Saved. " .. said or "Saved.")
						around.did({ text = "save", back = function(done) run(before, old_part, old_shapes, function(again_, trouble)
							after = again_
							done(trouble)
						end) end, forth = function(done) run(after, new_part, {}, function(again_, trouble)
							before = again_
							done(trouble)
						end) end })
					end)
				end
				local function save()
					local old, old_part, old_shapes, its = picture.content, part, shapes, picture
					around.show_message("Saving…")
					picture.crop(part, nil, shapes, enlargement(), function(new)
						if not new then return around.show_message("Can't read the image.") end
						local lost, confirm, content, there = new.data_loss_message, around.confirm, new.content, new.replace
						-- It may have been closed or changed meanwhile, or while the question was open.
						local function has_changed()
							--: returns(Boolean)
							if not is_closed and picture == its and part == old_part and shapes == old_shapes then return false end
							around.show_message("Not saved: the image changed. Try again.")
							return true
						end
						local function go()
							if has_changed() then return end
							if there then replace_there(there, old_part, old_shapes) elseif type(content) == "string" then replace(old, content, old_part, old_shapes) end
						end
						if not lost then return go() end
						if not confirm then return around.show_message("Not saved: some data would be lost. " .. lost) end
						confirm({ question = "Replace “" .. around.resource.name .. "”?", description = lost:gsub(",\n", ", ") .. "\nThe original will be moved to the trash.", yes = "Replace", run = function()
							go()
						end })
					end)
				end
				-- What is left out, as marks over the picture.
				local function left_out()
					--: returns(List(planes.PlaneMark))
					local area, out = plane:get_visible_selected_area(), {} --: is(out, List(planes.PlaneMark))
					if not is_cropping or not area then return out end
					local function add(key, x, y, w, h)
						--: is(key, String); is(x, Number); is(y, Number); is(w, Number); is(h, Number)
						--: returns()
						if w > 0 and h > 0 then out[#out + 1] = { key = key, x = x, y = y, width = w, height = h } end
					end
					local right, bottom = area.x + area.width, area.y + area.height
					add("above", 0, 0, whole.width, area.y)
					add("left", 0, area.y, area.x, area.height)
					add("right", right, area.y, whole.width - right, area.height)
					add("below", 0, bottom, whole.width, whole.height - bottom)
					return out
				end
				local function behind()
					--: returns(String)
					return around.tried_background() and "color" or around.get_theme("picture", around.resource).behind
				end
				local crops = { id = "crop", is_active_after_undo = true, usage_hint = "", activate = function() end, finish = function()
					is_cropping = false
					plane:cancel_area_selection()
					look_at(part)
					plane:set_fit_mode("all")
				end, cancel_current_operation = function() return false end } --: is(crops, way.Tool)
				crops.activate = function()
					-- On another computer, the grid is only known some time after the picture was opened.
					crops.usage_hint = "Drag to select the area to keep" .. (picture.grid and ". Hold Ctrl to crop without re-encoding" or "")
					is_cropping = true
					look_at(part)
					plane:set_fit_mode("all")
				end
				local tools, ask, draw = { crops }, around.ask_text, o.draw --: is(tools, List(way.Tool))
				local worked, saved_drawing = pcall(function() return values.expect_fields(around.saved_state).drawing end)
				local drawn = worked and saved_drawing or nil
				local drawing = draw and on_picture.new({ palette = draw.palette, create_id = draw.new_id, get_text_style = style, plane = plane, get_origin = function()
					local now = visible()
					return now.x, now.y
				end, get_items = function() return shapes end, apply_edits = function(edits, text)
					around.did(change_of(text, part, part, { redo_edits = edits, undo_edits = put(edits) }))
				end, find_drag_binding_id = function(input) return around.drag_of(input, DRAGS) end, now_ms = around.now_ms, initial_line_width = drawings.choose_line_width(whole.width, whole.height), show_message = around.show_message, ask_for_text = function(label, text, area, got)
					local scale = plane:get_scale()
					if ask then ask(label, text, area and { x = plane.left + area.x * scale, y = plane.top + area.y * scale, width = area.width * scale, height = area.height * scale } or nil, got) end
				end, color_dialog = around.color_dialog, pick_color = around.pick_color, write_clipboard = around.copy, read_clipboard = around.copied, saved_state = drawn }) or nil --: is(drawing, Optional(drawings.ImageDrawing))
				for _, one in ipairs(drawing and drawing.tools or {}) do tools[#tools + 1] = one end
				local function is_drawing()
					--: returns(Boolean)
					return drawing ~= nil and drawing.is_tool_active()
				end
				look_at(part)
				-- How it fills its window. While it's edited, all of it is seen as it is.
				local function mode()
					--: returns(String)
					noted:record_read("")
					return (is_cropping or is_drawing()) and "fit" or around.get_theme("picture", around.resource).picture_mode
				end
				local last_mode, is_settled = "fit", false
				local function settle(now)
					--: is(now, String)
					--: returns()
					if now == last_mode then return end
					last_mode = now
					local rest = now == "cover" and "cover" or now == "center" and "original" or "whole"
					plane:set_resizable_window(now == "fit" and around.frame or nil)
					plane:set_default_fit_mode(rest)
					-- The scale is kept that it had when the window was open last.
					if now == "fit" then
						plane:set_fit_mode("all")
						local seen_now = visible()
						-- While it's edited, that's only for now.
						if not is_cropping and not is_drawing() then placed.hug(seen_now.width, seen_now.height) end
					elseif is_settled or plane.fit_mode and plane.fit_mode ~= rest then plane:set_fit_mode(rest) end
				end
				-- filled: what is seen. coming: what takes its place once it's there.
				local filled, coming, filled_with = nil, nil, nil --: is(filled, Optional(fillings.BackgroundImage)); is(coming, Optional(fillings.BackgroundImage)); is(filled_with, Optional(FilledWith))
				local function empty()
					local last, next_one = filled, coming
					if last then last.release() end
					if next_one then next_one.release() end
					filled, coming, filled_with = nil, nil, nil
				end
				local function fill(now)
					--: is(now, String)
					--: returns(Optional(fillings.BackgroundImage))
					local is_mirrored, last = now == "mirrored_tile", filled_with
					-- The file of the one before is closed, so its animation can't go on. It's seen until the new one is there.
					if last and last.picture ~= picture and filled then filled.release() end
					if not last or last.picture ~= picture or last.part ~= part or last.shapes ~= shapes or last.is_mirrored ~= is_mirrored then
						filled_with = { picture = picture, part = part, shapes = shapes, is_mirrored = is_mirrored }
						local new = picture.fill(is_cropped() and part or nil, shapes, now, not is_changed() and nine_patch.is_nine_patch_file_name(around.resource.name), kept:get_timer_queue())
						if coming then coming.release() end
						coming = new
					end
					local new = coming
					if new and (new.get_image() or not filled) then
						if filled then filled.release() end
						filled, coming = new, nil
					end
					return filled
				end
				told({ about = function()
						noted:record_read("")
						return ("%d × %d"):format(part.width, part.height)
					end, page = function()
						noted:record_read("")
						local now, how = visible(), mode()
						settle(how)
						is_settled = true
						if how ~= "fit" and how ~= "cover" and how ~= "center" then
							local of = fill(how)
							if of then return placed.page(now.width, now.height, behind(), nil, nil, { of = of, mode = how, insets = around.get_theme("picture", around.resource).insets }) end
						else empty() end
						return placed.page(now.width, now.height, behind(), left_out(), drawing and (#shapes > 0 or is_drawing()) and drawing.create_overlay(now.width) or nil)
					end, size = function(w, h)
						noted:record_read("")
						local now = visible()
						return placed.size(now.width, now.height, whole.width, whole.height, w, h)
					end, zoom = placed.zoom, close = function(done)
						token, is_closed = token + 1, true
						local last = showing
						if last then last.stop() end
						empty()
						placed.close()
						picture.close()
						done()
					end, get_status_message = function()
						noted:record_read("")
						noted:record_read("says")
						local large = showing and showing.large_image
						if large then large.changes:record_read("") end
						local why = showing and showing.get_error_message and showing.get_error_message() or nil
						return gone or why and "Can't show the image: " .. why .. "." or nil
					end, notes = function()
						noted:record_read("")
						return picture.problem, picture.shows_preview == true
					end, unsaved = function()
						noted:record_read("")
						return is_changed() or around.is_draft
					end, choosers = drawing and drawing.list_choosers or nil, hold = drawing and drawing.handle_held_key or nil, shape = function()
						noted:record_read("")
						local now = visible()
						if mode() ~= "fit" then return nil end
						return placed.shape(now.width, now.height)
					end, begins_editing = around.is_draft, given = function()
						-- A draft isn't a file that another program could be pointed to.
						if not is_changed() and not around.is_draft then return nil end
						-- Few programs can paste anything but PNG.
						local unsaved_content = { discriminator = "list", items = { part_json(part), drawings.serialize_items(shapes) } } --: is(unsaved_content, Json)
						return { name = new_name("png"), type = "image/png", unsaved_content_identifier = "picture " .. json.serialize_surrogateescape(unsaved_content), write = function(give)
							picture.crop(part, { format = "png", prefers_fast_png_compression = around.is_draft and texts.starts_with(picture.content, "qoif") }, shapes, enlargement(), function(new)
								if new and new.read then return new.read(give) end
								local content = new and new.content
								give(type(content) == "string" and content or nil)
							end)
						end }
					end, serialize_state = function()
						local kept_part, steps = part, {}
						--: is(steps, List(Json))
						if not is_taken and (kept_part.width ~= whole.width or kept_part.height ~= whole.height) then steps[1] = part_json(kept_part) end
						local fields = { steps = { discriminator = "list", items = steps }, of_width = whole.width, of_height = whole.height } --: is(fields, Map(String, Json))
						if #shapes > 0 and not is_taken then fields.items = drawings.serialize_items(shapes) end
						if drawing then fields.drawing = drawing.serialize_state() end
						return { discriminator = "object", fields = fields }
					end, find_large_image = function()
						noted:record_read("")
						return showing and showing.large_image
					end, pictures = function(name)
						local colors = around.get_theme("picture", around.resource).checkers
						if name == seens.CHECKERS then return o.checkers(colors.one, colors.other) end
						return placed.pictures(name)
					end, behind = behind, mode = function()
						if is_cropping or is_drawing() then return nil end
						return mode()
					end, is_shaped = function()
						noted:record_read("")
						-- While cropping, the whole picture has to be visible, including the corners.
						if is_cropping or is_drawing() then return true end
						if not picture.has_alpha or behind() ~= "nothing" then return false end
						-- Many files declare alpha but are completely opaque.
						local small = around.small(around.resource)
						return not small or small.is_shaped ~= false
					end, takes = function(w, h)
						noted:record_read("")
						local all = showing and showing.solid
						if is_cropping or is_drawing() or not picture.has_alpha or behind() ~= "nothing" then return nil end
						-- Animated pictures use the union of all frames.
						if not all then return {} end
						local x, y, scale = plane.left, plane.top, plane:get_scale()
						local boxes, says = {}, tostring(solid_number) --: is(boxes, List(display_lists.LogicalRect))
						for i, one in ipairs(drawing and drawing.list_item_bounds() or {}) do boxes[i] = { x = one.x, y = one.y, width = one.width, height = one.height } end
						for _, one in ipairs(boxes) do says = says .. " " .. one.x .. " " .. one.y .. " " .. one.width .. " " .. one.height end
						local how, of = mode(), filled
						if how == "stretch" or filling.is_tiled(how) or filling.is_nine_patch(how) then
							if not of then return nil end
							local edges = filling.is_nine_patch(how) and filling.normalize_slice_insets(around.get_theme("picture", around.resource).insets or of.nine_patch_insets, of.width, of.height) or { 0, 0, 0, 0 }
							local top, right, bottom, left = edges[1] or 0, edges[2] or 0, edges[3] or 0, edges[4] or 0
							says = ("%s%s %s %s %d %d %d %d %d %d"):format(says, all.is_known() and " known" or "", how, tostring(scale), w, h, top, right, bottom, left)
							return { says = says, rects = function()
								return all.rects_of(filling.create_axis_mapping(how, of.width, w, scale, left, right, top + bottom > 0 and scale or 1), filling.create_axis_mapping(how, of.height, h, scale, top, bottom, left + right > 0 and scale or 1), w, h, boxes)
							end }
						end
						return { says = says .. (all.is_known() and " known " or " ") .. x .. " " .. y .. " " .. scale .. " " .. w .. " " .. h, rects = function()
							local out = all.rects(x, y, scale, NEAR, w, h)
							if not out or #boxes == 0 then return out end
							local with = {} --: is(with, List(display_lists.LogicalRect))
							for i, one in ipairs(out) do with[i] = one end
							for _, one in ipairs(boxes) do with[#with + 1] = { x = x + one.x * scale - NEAR, y = y + one.y * scale - NEAR, width = one.width * scale + 2 * NEAR, height = one.height * scale + 2 * NEAR } end
							return with
						end }
					end,
					actions = function()
						-- Into a place that somebody chose: the name says the format, unless one was asked for before. moves: it's a draft that is this file from now on.
						-- While something is drawn, how wide its lines are: for the wheel, as in other programs that draw.
						local function with_sizes(list)
							--: is(list, List(invoking.Action))
							--: returns(List(invoking.Action))
							local now = drawing
							if not now or not now.is_tool_active() then return list end
							list[#list + 1] = { id = "thicker", required_parameters = {}, run = function(_, context)
								now.change_line_width_by_steps(1)
								context.finish()
							end }
							list[#list + 1] = { id = "thinner", required_parameters = {}, run = function(_, context)
								now.change_line_width_by_steps(-1)
								context.finish()
							end }
							if now.is_selection_tool_active() then
								list[#list + 1] = { id = "duplicate_items", required_parameters = {}, run = function(_, context)
									now.duplicate_selection()
									context.finish()
								end }
								list[#list + 1] = { id = "select_all_items", required_parameters = {}, run = function(_, context)
									now.select_all()
									context.finish()
								end }
								-- With nothing selected, their keys mean the picture.
								if now.has_selection() then
									list[#list + 1] = { id = "copy_items", required_parameters = {}, run = function(_, context)
										now.clipboard.copy_selection()
										context.finish()
									end }
									list[#list + 1] = { id = "cut_items", required_parameters = {}, run = function(_, context)
										now.clipboard.cut_selection()
										context.finish()
									end }
								end
								list[#list + 1] = { id = "paste_items", required_parameters = {}, run = function(_, context)
									now.clipboard.paste()
									context.finish()
								end }
							end
							return list
						end
						local add_to, save_as = around.add_to, around.save_as
						local place = places.create_parameter(function(given)
							local how, name = picture_formats.read(given.format), around.resource.name
							local ending = how and picture_formats.find_file_extension(false, how.format)
							local name_without_extension, file_extension = split_file_extension(name)
							return name_without_extension .. "." .. (ending or file_extension or "png")
						end, function(name, given)
							if picture_formats.read(given.format) or picture_formats.by_name(name, picture.formats()) then return name end
							return name .. ".png"
						end)
						local function save_to(given, context, moves)
							--: is(given, invoking.ActionArguments); is(context, invoking.ActionContext); is(moves, Boolean)
							--: returns()
							local location, invalid_location_reason = places.location_from_json(given.to)
							if not location then
								around.show_message("Not saved: " .. (invalid_location_reason or ""))
								return context.finish()
							end
							-- Also for a name that is typed after a failed attempt, which can be of another format.
							local new_item_content_request = { location_parameter = place, action_arguments = given, chosen_location = location, create_new_item_content = function(file_name, on_created)
								local how = picture_formats.read(given.format) or picture_formats.by_name(file_name, picture.formats()) or picture_formats.read("png")
								if not how then return on_created(nil, "the format isn't supported.") end
								-- Encoding a large picture takes a few seconds.
								around.show_message("Saving…")
								local encoding_options = { format = how.format, quality_preset = how.quality_preset, most_bytes = how.most_bytes, number = how.number, wanted_dimensions = how.wanted_dimensions, prefers_fast_png_compression = around.is_draft and texts.starts_with(picture.content, "qoif") }
								--: is(encoding_options, picture_formats.ImageFormatOptions)
								picture.crop(part, encoding_options, shapes, enlargement(), function(new, why)
									if not new then return on_created(nil, (why or "the image can't be read") .. ".") end
									on_created(new.content, "")
								end)
							end }
							--: is(new_item_content_request, way.NewItemContentRequest)
							if moves and save_as then return save_as(new_item_content_request, function(now) is_taken = now end, context.finish) end
							if add_to then return add_to(new_item_content_request, context.finish) end
							around.show_message("Not saved: this window can't add files to a folder.")
							context.finish()
						end
						-- A draft has no folder that a copy could go beside, and no file to save into: saving it asks for a place.
						if around.is_draft then
							local only = {} --: is(only, List(invoking.Action))
							if is_changed() then only[1] = { id = "discard", required_parameters = {}, run = function(_, context)
								discard()
								context.finish()
							end } end
							if add_to and save_as then
								only[#only + 1] = { id = "save", required_parameters = { place }, run = function(given, context) save_to(given, context, true) end }
								only[#only + 1] = { id = "convert", required_parameters = { picture_formats.need(picture.is_png, picture.has_alpha, picture.formats(), copy_size()), place }, run = function(given, context) save_to(given, context, false) end }
							end
							return with_sizes(only)
						end
						local without, rest = picture.create_copy_without_metadata, {} --: is(rest, List(invoking.Action))
						rest[1] = { id = "convert", required_parameters = { picture_formats.need(picture.is_png, picture.has_alpha, picture.formats(), copy_size()) }, run = function(given, context)
							local how = picture_formats.read(given.format)
							if not how then
								around.show_message("Not saved: unknown format.")
								return context.finish()
							end
							-- Encoding a large picture takes a few seconds, and more of them for a size.
							around.show_message("Saving a copy…")
							picture.crop(part, how, shapes, enlargement(), function(new, why)
								if new then around.add(new_name(picture_formats.find_file_extension(new.is_png, new.format or "jpeg")), new.content, new.data_loss_message) else around.show_message("Not saved: " .. (why or "the image can't be read") .. ".") end
								context.finish()
							end)
						end }
						if without then rest[#rest + 1] = { id = "save_without_metadata", required_parameters = {}, run = function(_, context)
							without(is_cropped() and part or nil, shapes, function(new, is_png, said)
								local stem, ending = split_file_extension(around.resource.name)
								if new then around.add(stem .. " without metadata" .. (is_png and ".png" or ending and "." .. ending or ""), new, said) else around.show_message(said) end
								context.finish()
							end)
						end } end
						if save_as then rest[#rest + 1] = { id = "save_as", required_parameters = { place }, run = function(given, context) save_to(given, context, true) end } end
						if not is_changed() then return with_sizes(rest) end
						local out = { { id = "discard", required_parameters = {}, run = function(_, context)
							discard()
							context.finish()
						end } } --: is(out, List(invoking.Action))
						for _, one in ipairs(rest) do out[#out + 1] = one end
						if picture.can_save() then out[#out + 1] = { id = "save", required_parameters = {}, run = function(_, context)
							save()
							context.finish()
						end } end
						return with_sizes(out)
					end, tools = tools, again = again, check_for_changes = function() look_again(false, way.do_nothing) end, reload = function(done) look_again(true, done) end })
		end)
	end
	local own = { id = "picture", supported_type_name = "files.file.File", open = open, create_thumbnail = o.opener.create_thumbnail, keeps_small = o.opener.keeps_small } --: is(own, way.Viewer)
	return own
end
