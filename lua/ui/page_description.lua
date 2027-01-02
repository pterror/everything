-- Describes the content of a UI as data, for windows (ui.window_renderer) and for pages (ui.page): what there is and what the user can do
-- with it, but not its position or appearance. style_rule names a rule of the style sheet for that. Every element kind has an equivalent in
-- HTML.
local controls = require("ui.control")
local documents = require("documents.document")
local elements = require("ui.elements")
local text_fields = require("ui.text_field")
local list_boxes = require("ui.list")
local style_sheets = require("ui.style_sheets")
local zoomable_planes = require("ui.zoomable_plane")
local toolbar = require("ui.toolbar")
--: local syntax_highlighter = require("writing.syntax_highlighter")

local M = {}

-- Fields of all element kinds:
-- key: identifies the element among its siblings. The focus and scroll positions are stored under it and the keys of the enclosing groups.
-- A group with the key "" doesn't count: its children are identified as siblings of the elements around it. It can't have a menu.
-- style_rule: takes precedence over the rule of the kind. state_names: names defined by the program, for conditions in style rules.
-- picture_name: the program provides the picture for this name to ui.window_renderer and ui.page.
--: StyledPageElement = { key = String, style_rule = Optional(style_sheets.StyleRule), state_names = Optional(List(String)) }
-- page_heading_level: from 1, the default, to 6.
--: HeadingElement = {
--:   discriminator = "heading", key = String, style_rule = Optional(style_sheets.StyleRule), state_names = Optional(List(String)), text = String,
--:   page_heading_level = Optional(Number),
--: }
-- live_region_politeness: screen readers announce changes, for "status" when convenient, and for "alert" immediately, which is for errors.
-- For "status", the element must already exist with the text "" before there is a message.
-- live_highlighting: colors the text. Only pages use it, for the text of a field that can't be changed.
-- progress: from 0 to 1. The text is then a progress bar with accessible_name as its name and `text` as its value. font_family: as in
-- FieldElement.
--: TextElement = {
--:   discriminator = "text", key = String, style_rule = Optional(style_sheets.StyleRule), state_names = Optional(List(String)), text = String,
--:   font_family = Optional(String), live_region_politeness = Optional(String), accessible_name = Optional(String), progress = Optional(Number),
--:   live_highlighting = Optional(syntax_highlighter.HighlightingSession),
--: }
-- alternative_text: "" if the picture adds nothing to the text around it.
--: PictureElement = {
--:   discriminator = "picture", key = String, style_rule = Optional(style_sheets.StyleRule), state_names = Optional(List(String)), picture_name = String,
--:   alternative_text = String,
--: }
-- target_url: must start with http:, https:, mailto:, /, # or ?. picture_name: comes before the text. The layout of the rule can place them
-- as "picture" and "text".
--: LinkElement = {
--:   discriminator = "link", key = String, style_rule = Optional(style_sheets.StyleRule), state_names = Optional(List(String)), text = String,
--:   accessible_name = Optional(String), picture_name = Optional(String), target_url = String,
--: }
-- checked_state: "true" or "false" for items that can be checked. opened_dialog_key, shortcuts: as in ButtonElement. Shortcuts only work in
-- the menu of a page.
--: MenuItem = {
--:   state_names = Optional(List(String)), shortcuts = Optional(List(String)), key = String, text = String, press = Optional(Function({}, {})),
--:   is_disabled = Optional(Boolean), checked_state = Optional(controls.CheckedState), has_separator_above = Optional(Boolean),
--:   list_submenu_items = Optional(Function({}, { List(MenuItem) })), opened_dialog_key = Optional(String),
--: }
--: is_data_type(MenuItem)
-- accessible_name: nil if it's the same as the text. shortcuts: such as "ctrl+shift+z". They work regardless of the focus, unless a text
-- field uses them.
-- list_menu_items: the button opens a menu instead of calling `press`.
-- opened_dialog_key, closed_dialog_key: the dialog that `press` opens or closes, so that pages can do this without the program. The dialog
-- belongs to the first button that opens it, which gets the focus when it's closed.
--: ButtonElement = {
--:   discriminator = "button", key = String, style_rule = Optional(style_sheets.StyleRule), state_names = Optional(List(String)), text = String,
--:   accessible_name = Optional(String), picture_name = Optional(String), press = Optional(Function({}, {})), is_disabled = Optional(Boolean),
--:   shortcuts = Optional(List(String)), list_menu_items = Optional(Function({}, { List(MenuItem) })), opened_dialog_key = Optional(String), closed_dialog_key = Optional(String),
--: }
--: is_data_type(ButtonElement)
-- on_editing_ended(how): "enter" (only for a single-line field), "escape", or "left" when the focus moves elsewhere.
-- font_family: "fixed", or the name of a font family. nil: the font of the other elements. tab_width: the maximum width of a tab in spaces,
-- 8 by default. should_indent_wrapped_lines: indent them like the start of the line. highlight_colors: for the syntax highlighting, those
-- of ui.code_colors by default.
--: FieldElement = {
--:   discriminator = "field", key = String, style_rule = Optional(style_sheets.StyleRule), state_names = Optional(List(String)), accessible_name = String,
--:   text_field = text_fields.Field, font_family = Optional(String), tab_width = Optional(Number), should_indent_wrapped_lines = Optional(Boolean),
--:   has_line_numbers = Optional(Boolean), display_options = Optional(elements.TextFieldDisplayOptions), highlight_colors = Optional(Map(String, Number)),
--:   is_search_field = Optional(Boolean), on_editing_ended = Optional(Function({ text_fields.EditingEndReason }, {})),
--: }
--: is_data_type(FieldElement)
-- checked_state: "true", "false", or "mixed" if it stands for several values that differ. set_checked(is_checked): receives the new state.
-- accessible_name: nil if it's the same as the text.
--: CheckboxElement = {
--:   discriminator = "check", key = String, style_rule = Optional(style_sheets.StyleRule), state_names = Optional(List(String)), text = String,
--:   accessible_name = Optional(String), checked_state = controls.CheckedState, set_checked = Function({ Boolean }, {}), is_disabled = Optional(Boolean),
--: }
--: is_data_type(CheckboxElement)
-- Selects one of several items. It's a dropdown list, or with should_show_all_options in its style rule, a group of radio buttons, which
-- are styled as checkboxes with the state "one".
--: SingleChoiceElement = {
--:   discriminator = "one_of", key = String, style_rule = Optional(style_sheets.StyleRule), state_names = Optional(List(String)), accessible_name = String,
--:   item_source = controls.ItemSource, selected_key = Optional(String), set_selected_key = Function({ String }, {}), is_disabled = Optional(Boolean),
--: }
--: is_data_type(SingleChoiceElement)
-- A slider for a value from 0 to 1. value_text: the value in words, such as "1:02 of 3:40". set_value(value, is_dragging): called during a
-- drag with true, and at its end with false.
-- waveform: displayed in a window if the slider is long enough. get_live_value: as in toolbar.ToolbarSlider. Windows show it instead of
-- `value`.
--: SliderElement = {
--:   discriminator = "range", key = String, style_rule = Optional(style_sheets.StyleRule), state_names = Optional(List(String)), accessible_name = String,
--:   value = Number, value_text = String, set_value = Function({ Number, Boolean }, {}), is_disabled = Optional(Boolean), waveform = Optional(toolbar.Waveform),
--:   get_live_value = Optional(Function({}, { Number })),
--: }
--: is_data_type(SliderElement)
-- Shows a value from 0 to 1 as a bar, such as how full a disk is (`meter` in ARIA). value_text: the value in words, such as "62%".
-- is_track_hidden: only the part up to the value is drawn, for values that are compared with each other and not with a whole.
--: MeterElement = {
--:   discriminator = "meter", key = String, style_rule = Optional(style_sheets.StyleRule), state_names = Optional(List(String)), accessible_name = String,
--:   value = Number, value_text = String, is_track_hidden = Optional(Boolean),
--: }
-- A collapsible section. The content only exists while it's open.
--: DisclosureElement = {
--:   discriminator = "unfold", key = String, style_rule = Optional(style_sheets.StyleRule), state_names = Optional(List(String)), text = String,
--:   is_open = Boolean, set_open = Function({ Boolean }, {}), content = PageElement,
--: }
--: is_data_type(DisclosureElement)
-- is_navigation: contains links to other places, which screen readers list as a landmark. list_menu_items: a context menu. It makes the
-- group focusable, so that the menu can be opened with the keyboard.
--: GroupElement = {
--:   discriminator = "group", is_navigation = Optional(Boolean), key = String, style_rule = Optional(style_sheets.StyleRule),
--:   state_names = Optional(List(String)), accessible_name = Optional(String), children = List(PageElement),
--:   list_menu_items = Optional(Function({}, { List(MenuItem) })),
--: }
--: is_data_type(GroupElement)

-- A cell with a text or any element except another table. The name of style_rule is that of the cell's area in the layout of the row.
--: TableCell = { style_rule = style_sheets.StyleRule, state_names = Optional(List(String)), text = Optional(String), page_element = Optional(PageElement) }
--: TableColumn = { name = String }
-- A table with any number of rows, which are identified by keys. As the main element of the page, it uses the available height of a window.
-- Otherwise, it's as high as its rows, up to max_height_rem of its rule or 20 times the text height.
-- create_row_cells(key, is_unseen): is_unseen: the row isn't visible yet, so slow content can be left out. It's called again later.
-- sample_cells: cells with every style that a cell can have. Pages need them if the rows aren't known when the CSS is created
-- (browser_client.sheets). nil: the cells have no styles.
-- is_row_draggable: in a page, the user can drag a row anywhere, and not only a link or picture inside.
-- content_key: identifies the current content if that can change. Each content has its own scroll position.
-- list_box: handles the selection and keys. nil: nothing can be selected. shortcuts: those that the table supports in addition to those of
-- every list. list_menu_items: actions for the selection.
--: TableElement = {
--:   sample_cells = Optional(List(TableCell)), discriminator = "table", key = String, style_rule = Optional(style_sheets.StyleRule),
--:   state_names = Optional(List(String)), row_style_rule = Optional(style_sheets.StyleRule), accessible_name = String, columns = List(TableColumn), item_source = controls.ItemSource,
--:   content_key = Optional(String), create_row_cells = Function({ String, Boolean }, { List(TableCell) }), is_row_draggable = Optional(Boolean),
--:   get_row_state_names = Optional(Function({ String }, { List(String) })), list_box = Optional(list_boxes.ListBox), shortcuts = Optional(List(String)),
--:   list_menu_items = Optional(Function({}, { List(MenuItem) })),
--: }
--: is_data_type(TableElement)
-- A surface that can be zoomed and scrolls in both directions (ui.zoomable_plane). Its style rule can't have padding.
-- content_width, content_height: its size in whole units. At 100 %, a unit is a logical pixel. picture_name: stretched over the whole
-- plane. plane_view: from ui.persistent_state.
-- background_images: pictures that fill the visible part, regardless of the scroll position. It must be a new list whenever anything about
-- them changes, including what a name stands for.
-- overlay: in a page, a script has to draw it.
-- marks: later ones are above earlier ones. The area that the user is selecting is above all of them.
-- list_box: defines which marks are selected. It must be that of a table with a row for each mark, because the marks themselves are only
-- accessible with a pointer. Selecting a row scrolls its mark into view, and the other way around.
-- placed_elements: pages don't show them.
--: PlaneElement = {
--:   discriminator = "plane", key = String, style_rule = Optional(style_sheets.StyleRule), state_names = Optional(List(String)), accessible_name = String, content_width = Number,
--:   content_height = Number, picture_name = Optional(String), background_images = Optional(List(style_sheets.PictureLayer)), plane_view = zoomable_planes.PlaneView,
--:   overlay = Optional(zoomable_planes.PlaneOverlay), placed_elements = Optional(List(zoomable_planes.PlacedElement)),
--:   marks = Optional(List(zoomable_planes.PlaneMark)), list_box = Optional(list_boxes.ListBox), on_press = Optional(Function({ controls.PressEvent }, {})),
--: }
--: is_data_type(PlaneElement)
--: extends(PlaneElement, zoomable_planes.PlaneContent)
-- A document with its own styles and scrolling, such as an HTML file. As the main element, it fills the page. Otherwise, it's as high as
-- its content, up to 20 times the text height.
-- document_name: the program provides the document for this name to ui.window_renderer (pages.document_element) and ui.page (as the address
-- of a frame, pages.sandboxed_iframe).
--: DocumentElement = {
--:   discriminator = "document", key = String, style_rule = Optional(style_sheets.StyleRule), state_names = Optional(List(String)), document_name = String,
--:   accessible_name = String,
--: }
-- A text with paragraphs, headings, lists and so on, in the style of the page and as high as its content.
-- style_rule applies to the element as a whole. Its parts have the rules of the kinds heading, text (for paragraphs), link and picture, and
-- of ui.formatted_text_styles.PART_KINDS.
-- The destination of an image is a name, as in PictureElement. A link leads to an address that LinkElement supports, or to "#" and the name
-- of a heading in the same text. Content that isn't supported, such as formulas, is shown as its source.
--: FormattedTextElement = {
--:   discriminator = "formatted_text", key = String, style_rule = Optional(style_sheets.StyleRule), state_names = Optional(List(String)),
--:   content_blocks = List(documents.DocumentBlock),
--: }
--: extends(HeadingElement, StyledPageElement)
--: extends(TextElement, StyledPageElement)
--: extends(PictureElement, StyledPageElement)
--: extends(LinkElement, StyledPageElement)
--: extends(ButtonElement, StyledPageElement)
--: extends(FieldElement, StyledPageElement)
--: extends(CheckboxElement, StyledPageElement)
--: extends(SingleChoiceElement, StyledPageElement)
--: extends(SliderElement, StyledPageElement)
--: extends(MeterElement, StyledPageElement)
--: extends(DisclosureElement, StyledPageElement)
--: extends(GroupElement, StyledPageElement)
--: extends(TableElement, StyledPageElement)
--: extends(PlaneElement, StyledPageElement)
--: extends(DocumentElement, StyledPageElement)
--: extends(FormattedTextElement, StyledPageElement)
--: PageElement = OneOf(HeadingElement, TextElement, PictureElement, LinkElement, ButtonElement, FieldElement, CheckboxElement, SingleChoiceElement, SliderElement, MeterElement, DisclosureElement, GroupElement, TableElement, PlaneElement, DocumentElement, FormattedTextElement)

-- A modal dialog. close(): called for Escape.
--: DialogElement = {
--:   discriminator = "dialog", key = String, style_rule = Optional(style_sheets.StyleRule), state_names = Optional(List(String)), accessible_name = String,
--:   is_open = Boolean, close = Function({}, {}), children = List(PageElement),
--: }
--: is_data_type(DialogElement)
--: extends(DialogElement, StyledPageElement)

-- header_elements: always visible. main_element: scrolls if it's higher than the page. A multiline field, a plane or a document fills the
-- page.
-- sidebar: beside such a main element, or below it if the page is narrower than 48 times the text height. It scrolls separately. If it only
-- contains a table, the table fills it and scrolls by itself.
-- list_menu_items: actions for the whole page. Their shortcuts always work. The program that shows the page decides how the menu opens.
--: Page = {
--:   list_menu_items = Optional(Function({}, { List(MenuItem) })), title = String, style_sheet = style_sheets.StyleSheet, header_elements = List(PageElement), main_element = PageElement,
--:   sidebar = Optional(GroupElement), dialogs = Optional(List(DialogElement)),
--: }
--: is_data_type(Page)


-- Returns page.sidebar. Raises an error if the main element doesn't support one.
function M.get_sidebar(page)
	--: is(page, Page)
	--: returns(Optional(GroupElement))
	local main, sidebar = page.main_element, page.sidebar
	if sidebar and not (main.discriminator == "plane" or main.discriminator == "document" or main.discriminator == "field" and main.text_field:is_multiline()) then
		error("only what fills the page can have something beside it: a plane, a document, or a field of several lines", 0)
	end
	return sidebar
end

-- Returns whether a link can have this address. Others, such as javascript:, could run code in the page.
function M.is_allowed_link_url(url)
	--: is(url, String)
	--: returns(Boolean)
	return url:find("^[Hh][Tt][Tt][Pp][Ss]?://") ~= nil or url:find("^[Mm][Aa][Ii][Ll][Tt][Oo]:") ~= nil or url:find("^[/?#]") ~= nil
end

-- Returns whether all options are visible at once.
function M.shows_all_options(element, style_sheet)
	--: is(element, SingleChoiceElement)
	--: is(style_sheet, style_sheets.StyleSheet)
	--: returns(Boolean)
	local rule, kind_rule = element.style_rule, style_sheet.one_of
	return rule ~= nil and rule.should_show_all_options == true or kind_rule ~= nil and kind_rule.should_show_all_options == true
end

return M
