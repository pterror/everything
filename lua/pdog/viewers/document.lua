-- Shows a document formatted (Markdown, HTML, Org, reStructuredText, AsciiDoc, DOCX, ODT, RTF and EPUB), and those that are written as text also as that. The text, its undo steps and saving are those of the Way for texts, whose View this one wraps.
--
--   document({ text, drawing, view_of, web }) -> a Way. drawing: { draw, glance, reads }
--     web: what may be loaded from the web (pdog.web_access), by the thing at an address; nil: nothing is. has_file(at): whether something can be remembered for it alone. is_general: whether also for all files.
--       allow(at, scope, address, done), forget(at, done): done(why). has_own(at) text: pdog.viewers.text's Way. view_of("markdown"), or another format: "formatted" or "text", as set by the user; nil: formatted, unless the file is large. What was selected for a
--     file is stored with its window
--     draw(around, offer, place, expected_document_width_px) -> a Drawn: pdog.drawn_document in windows, page/pdog/drawing_documents.js in a page. offer(address): somebody pressed what stands instead of a picture on the web. place: for one that is a part of a window, as a cell: the name under which it keeps where it is scrolled to, and it has no space around it; nil: it is the window's
--     reads: it reads files that aren't text itself, and gets "" as their content
--     glance(content, format, told, of): of: whose content it is. told(a preview of a document of which this is the beginning, or all for those that aren't text), or told(nil) if there's nothing to see; nil: previews show the text
--   Drawn:
--     shown: the content of the `document` element. show(content, format, ready): this is the document now, in the format with this id. What is read and what is selected stay where they are. ready(nil) runs later, once it can be seen, or ready(why) if it can't be read, unless another one is shown first
--     wear(document, scale): how it looks (pdog.theme). ask(): it wants the keyboard
--     high(wide): about how high the document is, at most `most`, in logical pixels; nil: not known
--     headings(), go(id). place(told): told(the part of the text that is read now), or never
--     load(is_once): what may be loaded has changed. is_once: all pictures may, as long as this is open
--     close()
local seens = require("pdog.theme")
local shown = require("ui.window_renderer")
local texts = require("unicode.text_operations")

local fields = require("ui.text_field")
local formatted = require("pdog.formatted_document_types")
local invoking = require("actions.action")
local json = require("web.json")
local pieces = require("text.piece_tree")
local results = require("results")
local things = require("ui.page_description")

local typing = require("ui.text_field_renderer")
local changes = require("object_store.change_tracking")
local way = require("pdog.viewer")
local looks = require("ui.style_sheets")
local scopes = require("pdog.web_scopes")

local M = {}

--: Ready = Function({ Optional(String) }, {})
--: extends(scopes.Done, Ready)
--: Heading = { level = Number, name = String, id = String }
local Drawn = {} --: is_interface(Drawn)
Drawn.shown = {} --: is_interface_field(Drawn.shown, shown.DocumentView)
-- on_document_shown: Gets the reason if the document can't be shown. Isn't called if another one is shown before this one is ready.
function Drawn.show(document_text, format_id, on_document_shown)
	--: is(document_text, String); is(format_id, String); is(on_document_shown, Ready)
	--: returns()
end
function Drawn.wear(document_theme, display_scale)
	--: is(document_theme, seens.Document); is(display_scale, Number)
	--: returns()
end
function Drawn.ask()
	--: returns()
end
function Drawn.high(document_width_px, max_height_px)
	--: is(document_width_px, Number); is(max_height_px, Number)
	--: returns(Optional(Number))
end
function Drawn.headings()
	--: returns(List(Heading))
end
function Drawn.go(element_id)
	--: is(element_id, String)
	--: returns()
end
function Drawn.place(on_visible_text_found)
	--: is(on_visible_text_found, Function({ fields.QuotedTextRange }, {}))
	--: returns()
end
function Drawn.load(allows_all_pictures_once)
	--: is(allows_all_pictures_once, Boolean)
	--: returns()
end
function Drawn.close()
	--: returns()
end

local Web = {} --: is_interface(Web)
function Web.has_file(file_path)
	--: is(file_path, String)
	--: returns(Boolean)
end
Web.can_remember_for_all_files = {} --: is_interface_field(Web.can_remember_for_all_files, Boolean)
function Web.allow(file_path, permission_scope, web_host, on_permission_saved)
	--: is(file_path, String); is(permission_scope, scopes.Scope); is(web_host, String); is(on_permission_saved, scopes.Done)
	--: returns()
end
function Web.has_own_permissions(file_path)
	--: is(file_path, String)
	--: returns(Boolean)
end
function Web.forget(file_path, on_permissions_forgotten)
	--: is(file_path, String); is(on_permissions_forgotten, scopes.Done)
	--: returns()
end

-- version(): another number once another content was read.
--: Packed = { view = way.View, content = Function({}, { String }), version = Function({}, { Number }) }
--: Glance = Function({ String, String, Function({ Optional(way.Thumbnail) }, {}), way.ThumbnailRequest }, {})
local Drawing = {} --: is_interface(Drawing)
-- expected_document_width_px: in which the document will probably be shown. Without it, or if it's wrong, all of a document is laid out once more.
function Drawing.draw(viewer_context, on_web_picture_blocked, scroll_position_key, expected_document_width_px)
	--: is(expected_document_width_px, Optional(Number)); is(viewer_context, way.ViewerContext); is(on_web_picture_blocked, Function({ String }, {})); is(scroll_position_key, Optional(String))
	--: returns(Drawn)
end
Drawing.glance = {} --: is_interface_field(Drawing.glance, Optional(Glance))
Drawing.reads = {} --: is_interface_field(Drawing.reads, Optional(Boolean))

--: Options = { text = way.Viewer, drawing = Drawing, find_default_view = Function({ String }, { Optional(String) }), web = Optional(Web), format = Optional(String) }
--: is_data_type(Options)


-- In bytes. Up to here it's shown within about half a second, which grows with the length.
local LARGE = 2 ^ 20
-- What the formats with an entry in the setting `default_view` are called in "Always open … files as…".
local LABELS = { markdown = "Markdown", html = "HTML", org = "Org", rst = "reStructuredText", asciidoc = "AsciiDoc" } --: is(LABELS, Map(String, String))
-- Logical pixels.
local WIDE, LEAST_HIGH, MOST_HIGH = 720, 160, 800
-- They show something in the text.
local IN_TEXT = { show_changes = true, show_changes_since_commit = true } --: is(IN_TEXT, Set(String))

-- A file that isn't text, as the View that the formatted one wraps. content(): what was read last. nil: it isn't read here.
local function packed(around, content)
	--: is(around, way.ViewerContext); is(content, Optional(String))
	--: returns(Packed)
	local now, noted, version = content, changes.create_change_log(), 1
	local name = around.resource.name
	local view = { page = function()
		return { title = name, style_sheet = around.get_theme("text", around.resource).document.sheet, header_elements = {}, main_element = { discriminator = "group", key = "nothing", children = {} } }
	end, size = function() return WIDE, MOST_HIGH end, close = function(tell) tell() end, serialize_state = function() return { discriminator = "object", fields = {} } end, actions = function() return {} end, check_for_changes = way.do_nothing, reload = function(tell)
		if not now then
			version = version + 1
			noted:record_change("content")
			return tell(nil)
		end
		around.read_again(function(result)
			if result.discriminator ~= "done" then return tell(results.error_message_from_result(result)) end
			if result.value ~= now then
				now, version = result.value, version + 1
				noted:record_change("content")
			end
			tell(nil)
		end)
	end, is_paper = true } --: is(view, way.View)
	return { view = view, content = function() return now or "" end, version = function()
		noted:record_read("content")
		return version
	end }
end

function M.new(o)
	--: is(o, Options)
	--: returns(way.Viewer)
	local function open(around, told)
		--: is(around, way.ViewerContext); is(told, Function({ Optional(way.View) }, {}))
		--: returns()
		local format = o.format or around.format or formatted.format_from_file_name(around.resource.name)
		if not format then return told(nil) end
		local function wrap(view, bytes)
			--: is(view, Optional(way.View)); is(bytes, Optional(Packed))
			--: returns()
			local get_text = view and view.text
			local field = get_text and get_text() or nil
			if not view or not field and not bytes then return told(view) end
			local text, noted, saved, scale = view, changes.create_change_log(), around.saved_state, 1
			local before = type(saved) == "table" and saved.discriminator == "object" and saved.fields or {} --: is(before, Map(String, json.Json))
			local chosen, kept_scale = nil, before.scale --: is(chosen, Optional(String))
			if before.as == "formatted" or before.as == "text" then chosen = before.as == "text" and "text" or "formatted" end
			if type(kept_scale) == "number" then scale = kept_scale end
			local wanted = chosen or o.find_default_view(format)
			local is_large = wanted == nil and field ~= nil and field:get_byte_count() > LARGE
			local is_text = field ~= nil and (wanted == "text" or is_large)
			-- version: what is drawn; worn: how. is_due: it's drawn anew as soon as the page has been described.
			local drawn, version, worn, worn_scale, is_due = nil, nil, nil, 1, false
			local drawn_bytes = 0
			local function is_drawn()
				--: returns(Boolean)
				if field then return version ~= nil and field:has_content(version) end
				return bytes ~= nil and drawn_bytes == bytes.version()
			end
			--: is(drawn, Optional(Drawn)); is(version, Optional(pieces.PieceTree)); is(worn, Optional(seens.Document)); is(worn_scale, Number); is(is_due, Boolean)
			-- The address of the picture that is asked about.
			local asked, web = nil, o.web --: is(asked, Optional(String))
			local function ask_about(address)
				--: is(address, Optional(String))
				--: returns()
				asked = address
				noted:record_change("as")
			end
			local function said(why)
				if why then around.show_message(why) end
			end
			--: is(said, scopes.Done)
			local function asking(sheet)
				--: is(sheet, looks.StyleSheet)
				--: returns(List(things.PageElement))
				local address, out, choices = asked, {}, {} --: is(out, List(things.PageElement)); is(choices, List(things.PageElement))
				if not address or not web then return out end
				local host = address:match("^[^/]*//([^/?#]*)") or address
				local function add(key, text_, scope)
					--: is(key, String); is(text_, String); is(scope, Optional(scopes.Scope))
					--: returns()
					choices[#choices + 1] = { discriminator = "button", key = key, style_rule = sheet.choice, text = text_, press = function()
						ask_about(nil)
						local one = drawn
						if not scope then
							if one then one.load(true) end
							return
						end
						web.allow(around.get_address(), scope, address, function(why)
							said(why)
							if not why and one then one.load(false) end
						end)
					end }
				end
				add("web_once", "Load once", nil)
				if web.has_file(around.get_address()) then
					add("web_file", "Always in this file", "file")
					if web.can_remember_for_all_files then add("web_folder", "Always in this folder", "folder") end
				end
				if web.can_remember_for_all_files then
					add("web_host", "Always from " .. host, "host")
					add("web_everything", "Always from anywhere", "everything")
				end
				choices[#choices + 1] = { discriminator = "button", key = "web_not", style_rule = sheet.choice, text = "Cancel", press = function() ask_about(nil) end }
				out[#out + 1] = { discriminator = "text", key = "web", style_rule = sheet.path, text = "Load images from the web? Their servers see your IP address and when you open this file." }
				out[#out + 1] = { discriminator = "group", key = "web ways", style_rule = sheet.both, children = choices }
				return out
			end
			local function is_current(document)
				--: is(document, seens.Document)
				--: returns(Boolean)
				return is_drawn() and worn == document and worn_scale == scale
			end
			local function draw(document, ready)
				--: is(document, seens.Document); is(ready, Optional(Ready))
				--: returns(Drawn)
				local one = drawn or o.drawing.draw(around, ask_about, nil, WIDE)
				drawn = one
				if worn ~= document or worn_scale ~= scale then
					worn, worn_scale = document, scale
					one.wear(document, scale)
				end
				if not is_drawn() then
					local content = ""
					if field then
						version = field:get_content()
						content = field:get_text()
					elseif bytes then
						drawn_bytes = bytes.version()
						content = bytes.content()
					else end
					one.show(content, format, ready or said)
				end
				return one
			end
			local function look()
				--: returns(seens.Document)
				return around.get_theme("text", around.resource).document
			end
			-- Edit was begun in the formatted document, so that is shown again afterwards.
			local comes_back = before.comes_back == true
			local function show(as)
				--: is(as, String)
				--: returns()
				local place, is_edit = drawn, as == "text" and not is_text
				chosen, is_text, is_large = as, as == "text", false
				if is_text and field then field:request_focus() else draw(look()).ask() end
				noted:record_change("as")
				around.on_state_changed()
				if place and is_edit then place.place(function(found) if is_text and field then field:select_quoted_text(found) end end) end
			end
			-- Editing is done in the text.
			local text_tool, tools = text.tools and text.tools[1], nil --: is(tools, Optional(List(way.Tool)))
			if text_tool then
				local tool = { id = text_tool.id, usage_hint = text_tool.usage_hint, is_active_after_undo = text_tool.is_active_after_undo, yields_escape = text_tool.yields_escape, activate = function()
					if not is_text then
						show("text")
						comes_back = true
					end
					text_tool.activate()
				end, finish = function()
					text_tool.finish()
					local goes_back = comes_back
					comes_back = false
					if goes_back then show("formatted") end
				end, cancel_current_operation = text_tool.cancel_current_operation } --: is(tool, way.Tool)
				tools = { tool }
			end
			-- As a person asks for it: that ends editing, and it stays so.
			local function choose(as)
				--: is(as, String)
				--: returns()
				comes_back = false
				around.edited(false)
				show(as)
			end
			local zoom = text.zoom
			local made = { page = function()
				noted:record_read("as")
				-- Also what is said about the file, such as that another program has changed it.
				local page = text.page()
				local document = look()
				if is_text then
					if is_large then
						local top = {} --: is(top, List(things.PageElement))
						for i, one in ipairs(page.header_elements) do top[i] = one end
						top[#top + 1] = { discriminator = "text", key = "large", style_rule = page.style_sheet.trouble, text = "Large file: opened as text." }
						top[#top + 1] = { discriminator = "group", key = "large ways", style_rule = page.style_sheet.both, children = { { discriminator = "button", key = "as_formatted", style_rule = page.style_sheet.choice, text = around.label("as_formatted"), press = function() choose("formatted") end } } }
						return { title = page.title, style_sheet = page.style_sheet, header_elements = top, main_element = page.main_element }
					end
					return page
				end
				if not is_current(document) and not is_due then
					is_due = true
					around.timers:schedule_after(0, function()
						is_due = false
						if not is_text then draw(look()) end
					end)
				end
				local top = {} --: is(top, List(things.PageElement))
				for i, one in ipairs(page.header_elements) do top[i] = one end
				for _, one in ipairs(asking(page.style_sheet)) do top[#top + 1] = one end
				return { title = page.title, style_sheet = document.sheet, header_elements = top, main_element = { discriminator = "document", key = "document", document_name = "document", accessible_name = around.resource.name } }
			end, documents = function() return draw(look()).shown end, size = function()
				if is_text then return text.size() end
				local high = draw(look()).high(WIDE, MOST_HIGH)
				return WIDE, high and math.floor(math.max(LEAST_HIGH, math.min(MOST_HIGH, high))) or MOST_HIGH
			end, close = function(tell)
				local one = drawn
				if one then one.close() end
				text.close(tell)
			end, closing = text.closing, is_shared = text.is_shared, unsaved = text.unsaved, given = text.given, notes = function()
				noted:record_read("as")
				local notes = text.notes
				if not is_text or not notes then return nil, false end
				return notes()
			end, tools = tools, begins_editing = text.begins_editing, text = function()
				noted:record_read("as")
				return is_text and field or nil
			end, go_to_text = field and function()
				if not is_text then show("text") end
				return field
			end or nil, serialize_state = function()
				local out = text.serialize_state()
				if type(out) ~= "table" or out.discriminator ~= "object" then return out end
				local all = {} --: is(all, Map(String, json.Json))
				for name, one in pairs(out.fields) do all[name] = one end
				all.as = chosen
				if comes_back then all.comes_back = true end
				return { discriminator = "object", fields = all }
			end, actions = function()
				noted:record_read("as")
				local out, of_text = {}, {} --: is(out, List(invoking.Action)); is(of_text, Set(String))
				local function add(id, as)
					--: is(id, String); is(as, String)
					--: returns()
					out[#out + 1] = { id = id, required_parameters = {}, run = function(_, context)
						choose(as)
						context.finish()
					end }
				end
				if not is_text and web and web.has_own_permissions(around.get_address()) then
					out[#out + 1] = { id = "web_ask_again", required_parameters = {}, run = function(_, context)
						web.forget(around.get_address(), function(why)
							said(why)
							local one = drawn
							if one then one.load(false) end
						end)
						context.finish()
					end }
				end
				if is_text then add("as_formatted", "formatted") elseif field then
					add("as_text", "text")
					for _, one in ipairs(typing.list_available_commands(field)) do of_text[one.id] = true end
				end
				for _, one in ipairs(text.actions()) do
					local run = one.run
					if of_text[one.id] then continue end
					out[#out + 1] = not is_text and IN_TEXT[one.id] and { id = one.id, required_parameters = one.required_parameters, run = function(given, context)
						show("text")
						return run(given, context)
					end } or one
				end
				return out
			end, places = function()
				local out, one = {}, not is_text and drawn --: is(out, List(way.Place))
				if one then for i, heading in ipairs(one.headings()) do out[i] = { key = "heading " .. heading.id, label = heading.name, note = "Heading", go = function() one.go(heading.id) end } end end
				return out
			end, history = text.history, zoom = function(by)
				scale = by and math.max(0.5, math.min(4, scale * by)) or 1
				noted:record_change("as")
				if zoom then zoom(by) end
			end, is_paper = true, check_for_changes = text.check_for_changes, reload = text.reload, shows_as = function() return is_text and "as_text" or "as_formatted" end, default_of = function(id)
				local value, setting_of = id == "as_formatted" and "formatted" or id == "as_text" and "text" or nil, around.view_setting
				local setting = setting_of and setting_of(format)
				if not value or not setting or not field then return nil end
				local usual = setting.value or field:get_byte_count() > LARGE and "text" or "formatted"
				local out = { label = LABELS[format] or format, is_now = usual == value, set = function() setting.set(value) end } --: is(out, way.Default)
				return out
			end } --: is(made, way.View)
			if is_text then return told(made) end
			draw(look(), function(why)
				if why and field then around.show_message(why) end
				if not why or field then return told(made) end
				if drawn then drawn.close() end
				around.refuse(why)
				told(nil)
			end).ask()
		end
		if not formatted.PACKED[format] then return o.text.open(around, function(view) wrap(view, nil) end) end
		if o.drawing.reads then
			local own = packed(around, nil)
			return wrap(own.view, own)
		end
		around.read(function(content)
			if content.discriminator ~= "done" then return told(nil) end
			local own = packed(around, content.value)
			wrap(own.view, own)
		end)
	end
	local function small(begins, read, side, told, of)
		--: is(begins, String); is(read, Function({ results.ResultCallback(String) }, {})); is(side, Number); is(told, Function({ Optional(way.Thumbnail) }, {})); is(of, way.ThumbnailRequest)
		--: returns()
		local format, glance, of_text = formatted.format_from_file_name(of.name), o.drawing.glance, o.text.create_thumbnail
		if not format or not of_text then return told(nil) end
		local function look(content, otherwise)
			--: is(content, String); is(otherwise, Function({}, {}))
			--: returns()
			if not glance then return otherwise() end
			glance(content, format, function(found) if found then told(found) else otherwise() end end, of)
		end
		local function look_at_all(otherwise)
			--: is(otherwise, Function({}, {}))
			--: returns()
			read(function(content) if content.discriminator == "done" then look(content.value, otherwise) else otherwise() end end)
		end
		if formatted.PACKED[format] then
			if o.drawing.reads then return look("", function() told(nil) end) end
			return look_at_all(function() told(nil) end)
		end
		of_text(begins, read, side, function(found)
			if not found or not found.text or o.find_default_view(format) == "text" then return told(found) end
			look(begins, function()
				-- Such as a page with a long head.
				if o.drawing.reads or texts.utf8_byte_count(begins) < way.BEGINS then return told(found) end
				look_at_all(function() told(found) end)
			end)
		end, of)
	end
	local own = { id = "document", supported_type_name = "files.file.File", open = open, create_thumbnail = small } --: is(own, way.Viewer)
	return own
end

return M
