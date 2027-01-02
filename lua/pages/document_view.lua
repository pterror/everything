-- What a person sees of a document: its layout, selection and search matches. pages.document_element shows it in a window. Whoever reads
-- its state is told of changes through `changes`.
local box_tree = require("pages.box_tree")
local change_tracking = require("object_store.change_tracking")
local syntax_highlighter = require("writing.syntax_highlighter")
local document_page_converters = require("pages.document_page_converter")
local documents = require("documents.document")
local page_fonts = require("pages.fonts")
local formulas = require("pages.formulas")
local hash = require("web.hash")
local html = require("pages.html")
local inline_formatting = require("pages.inline_formatting")
local page_layout = require("pages.page_layout")
local formula_layout = require("pages.formulas.formula_layout")
local display_lists = require("draw.display_list")
local media = require("pages.media")
local unsupported_features = require("pages.unsupported_features")
local page_painter = require("pages.page_painter")
local pixel_images = require("draw.pixel_image")
local box_fragments = require("pages.box_fragments")
local properties = require("pages.properties")
local results = require("results")
local segmentation = require("unicode.segmentation")
local styles = require("pages.styles")
local syntax = require("documents.syntax")
local dom_tree = require("pages.dom_tree")
local utf8 = require("unicode.utf8")
local percent_encoding = require("web.percent_encoding")

local M = {}

local floor, max, min, huge = math.floor, math.max, math.min, math.huge

--: local Element = dom_tree.Element
--: local BoxFragment = box_fragments.BoxFragment
--: PageSource = { discriminator = "page", html = results.Content(String) }
--: DocumentSource = {
--:   discriminator = "document", document = documents.Document, document_page_converter = document_page_converters.DocumentPageConverter,
--:   document_page_options = document_page_converters.DocumentPageOptions, get_document_style = Function({}, { document_page_converters.DocumentStyle }),
--: }
-- Elements that the program has created. create_dom_page: returns a new tree for each call.
--: DomPageSource = { discriminator = "tree", create_dom_page = Function({}, { dom_tree.Page }), dom_page_css = String }
--: is_data_type(DocumentSource); is_data_type(DomPageSource); extends(DocumentSource, document_page_converters.DocumentPageConverterDependency)
--: Source = OneOf(PageSource, DocumentSource, DomPageSource)
--: LoadResource = Function({ unsupported_features.RequestedResource, results.ResultCallback(results.Content(String)) }, { results.Operation })
--: LoadImage = Function({ String, results.ResultCallback(pixel_images.PixelImage) }, { results.Operation })
-- request_highlighting: called when a code block is drawn for the first time. Calls its callback once or never.
-- get_color: returns the color of a range with this name, or nil for the color of the text.
local SyntaxHighlighting = {} --: is_interface(SyntaxHighlighting)
function SyntaxHighlighting.request_highlighting(code_block, on_highlighted)
	--: is(code_block, documents.CodeBlock); is(on_highlighted, Function({ List(syntax_highlighter.HighlightedRange) }, {}))
	--: returns()
end
function SyntaxHighlighting.get_color(range_name)
	--: is(range_name, String)
	--: returns(Optional(Number))
end
--: Heading = { level = Number, text = String, id = String }
-- load_resource: loads what a page asks for. Without it, nothing is loaded. It's never asked for scripts, frames, audio or video.
-- decode_image: decodes the bytes of an image. Without it, no image is drawn.
-- load_image: loads the image at a URL instead of load_resource and decode_image. Those still load what is in the document itself.
-- get_loaded_image: returns the image at a URL, or nil if there is none. It replaces the functions that load images.
-- get_text_halo: returns the halo around all text.
-- has_transparent_canvas: a page without a background gets a transparent canvas instead of a white one.
-- run_document_preparation_in_slices: for set_document_source_in_slices, and for laying out a large document again. Without it, both are
--   done at once.
-- open_link: opens a link that leads out of the document. Its URL has no scheme or one of http, https and mailto.
--: Options = { fonts = page_fonts.Fonts, math_font_families = List(String), is_dark = Function({}, { Boolean }), load_resource = Optional(LoadResource), decode_image = Optional(LoadImage), load_image = Optional(LoadImage), get_loaded_image = Optional(Function({ String }, { Optional(pixel_images.PixelImage) })), syntax_highlighting = Optional(SyntaxHighlighting), get_text_halo = Optional(Function({}, { Optional(display_lists.Halo) })), has_transparent_canvas = Optional(Boolean), run_document_preparation_in_slices = Optional(results.RunInSlices), open_link = Function({ String }, {}) }
--: is_data_type(Options)
-- text_block_index: index in BoxTree.text_blocks.
--: TextBlockPosition = { text_block_index = Number, byte_offset = Number }
-- A link, or the <summary> of a <details>, which has is_expanded instead of url. rectangles: relative to the leaf.
--: Activatable = { element = Element, url = Optional(String), accessible_name = String, rectangles = List(inline_formatting.Rectangle), is_expanded = Optional(Boolean) }
-- role: an ARIA role.
--: Accessibility = { role = String, name = String }
-- A leaf of the page's flow (pages.page_layout), laid out for the viewport. y is relative to the end of the leaf before.
-- height: includes space_above. scrollable_width: can be larger than the viewport.
--: LeafLayout = { height = Number, scrollable_width = Number, space_above = Number, fragment = BoxFragment, container_fragments = List(BoxFragment), leaf_index = Number, activatables = List(Activatable), accessibility = Accessibility, first_text_block_index = Number, last_text_block_index = Number }
-- Sizes in logical pixels.
--: Viewport = { width = Number, height = Number, screen_width = Number, screen_height = Number, device_pixel_ratio = Number }
--: SearchMatch = { text_block_index = Number, start_byte = Number, end_byte = Number }
-- image, bytes: nil while they load and if loading fails.
-- has_load_failed: The image can't be loaded or decoded.
--: LoadedImage = { image = Optional(pixel_images.PixelImage), bytes = Optional(String), has_load_failed = Boolean }

-- How many calls of pause there are for each look at the clock.
local CALLS_PER_PAUSE = 16
-- Laying out the flow of more leaves takes over 10 ms.
local MAX_LEAVES_FOR_IMMEDIATE_REFLOW = 5000
local SELECTION_COLOR, SEARCH_MATCH_COLOR = 0x663584E4, 0x66F5C211

local ViewedDocument = {}
ViewedDocument.__index = ViewedDocument

-- The result of measure_content_height for a layout.
--: ContentHeightMeasurement = { measured_page_layout = page_layout.PageLayout, measured_content_width = Number, max_measured_content_height = Number, measured_content_height = Number }
-- is_layout_outdated: layout and flow have to be created again, but not the boxes.
--: LayoutState = { styling = styles.Styling, page_boxes = box_tree.BoxTree, layout = page_layout.PageLayout, flow = page_layout.Flow, leaf_keys = List(String), leaf_index_by_key = Map(String, Number), get_cached_formula_layout = Function({ Element, properties.Style }, { formula_layout.FormulaLayout }), canvas_color = Number, canvas_background_element = Optional(Element), is_layout_outdated = Boolean, last_content_height_measurement = Optional(ContentHeightMeasurement), width_breakpoints = List(Number), width = Number }

function M.create(options)
	--: is(options, Options)
	--: returns(ViewedDocument)
	local page = { root = dom_tree.create_element("html", {}, -1), quirks_mode = "no" }
	--: is(page, dom_tree.Page)
	local text_by_block_index, leaf_layouts, loaded_images, previous_images, loaded_style_sheets, is_expanded_by_details, pending_operations, previous_leaf_keys, search_matches, matches_by_text_block = {}, {}, {}, {}, {}, {}, {}, {}, {}, {}
	--: is(text_by_block_index, Map(Number, String)); is(leaf_layouts, Map(String, LeafLayout)); is(loaded_images, Map(String, LoadedImage)); is(previous_images, Map(String, LoadedImage)); is(loaded_style_sheets, Map(String, String)); is(is_expanded_by_details, Map(Element, Boolean)); is(pending_operations, List(results.Operation)); is(previous_leaf_keys, List(String)); is(search_matches, List(SearchMatch)); is(matches_by_text_block, Map(Number, List(SearchMatch)))
	local details_elements = {} --: is(details_elements, List(Element))
	local viewport = { width = 600, height = 400, screen_width = 600, screen_height = 400, device_pixel_ratio = 1 }
	--: is(viewport, Viewport)
	local blocks_by_element, text_colors_by_code = {}, {} --: is(blocks_by_element, Map(Element, documents.DocumentBlock)); is(text_colors_by_code, Map(documents.CodeBlock, List(page_painter.TextColorRange)))
	local self = setmetatable({ blocks_by_element = blocks_by_element, text_colors_by_code = text_colors_by_code, options = options, page = page, style_sheets = styles.load(page, {}), document_style_sheet = "", changes = change_tracking.create_change_log(), text_by_block_index = text_by_block_index, leaf_layouts = leaf_layouts, loaded_images = loaded_images, previous_images = previous_images, loaded_style_sheets = loaded_style_sheets, is_expanded_by_details = is_expanded_by_details, pending_operations = pending_operations, previous_leaf_keys = previous_leaf_keys, search_matches = search_matches, matches_by_text_block = matches_by_text_block, searched_text_block_count = 0,
		viewport = viewport, layout_state = nil, source_preparation = nil, running_reflow = nil, details_elements = details_elements, source = nil, selection_anchor = nil, selection_focus = nil, version = 0, report = nil, search_text = "", ignores_case = true }, ViewedDocument)
	--: is(self.source_preparation, Optional(SourcePreparation)); is(self.running_reflow, Optional(RunningReflow)); is(self.layout_state, Optional(LayoutState)); is(self.source, Optional(Source)); is(self.selection_anchor, Optional(TextBlockPosition)); is(self.selection_focus, Optional(TextBlockPosition)); is(self.report, Optional(unsupported_features.Report))
	return self
end

local function record_new_version(self)
	--: is(self, ViewedDocument)
	--: returns()
	self.version = self.version + 1
	self.changes:record_change("")
end

-- Resources ----------------------------------------------------------------------------------------------------------------------

-- Returns the content of a data: URL (RFC 2397), or nil for any other URL.
local function decode_data_url(url)
	--: is(url, String)
	--: returns(Optional(String))
	local metadata, data = url:match("^%s*[dD][aA][tT][aA]:([^,]*),(.*)$")
	if not metadata or not data then return nil end
	data = percent_encoding.decode(data)
	if metadata:lower():find(";%s*base64%s*$") then return hash.bytes_from_base64((data:gsub("%s+", ""))) end
	return data
end

-- Calls on_loaded at most once, and on_missing instead if the resource can't be loaded.
local function request_resource(self, url, resource_type, on_loaded, on_missing)
	--: is(self, ViewedDocument); is(url, String); is(resource_type, OneOf("image", "style")); is(on_loaded, Function({ String }, {})); is(on_missing, Function({}, {}))
	--: returns()
	local load_resource, source = self.options.load_resource, self.source
	local data_url_content = decode_data_url(url)
	if data_url_content then return on_loaded(data_url_content) end
	local function callback(result)
		--: is(result, results.Result(results.Content(String)))
		-- The resource belongs to the source that asked for it.
		if self.source ~= source then return end
		if result.discriminator == "done" then on_loaded(result.value) elseif result.discriminator ~= "stopped" then on_missing() else end
	end
	--: is(callback, results.ResultCallback(results.Content(String)))
	local request = { url = url, resource_type = resource_type }
	--: is(request, unsupported_features.RequestedResource)
	if source and resource_type == "image" then
		local read_embedded_image = nil
		--: is(read_embedded_image, Optional(Function({ documents.ImageMark, results.ResultCallback(results.Content(String)) }, { results.Operation })))
		if source.discriminator == "document" then read_embedded_image = source.document.read_embedded_image else end
		if read_embedded_image then
			local image_mark = { discriminator = "image", start_byte = 0, end_byte = 0, destination = url, title = nil }
			--: is(image_mark, documents.ImageMark)
			self.pending_operations[#self.pending_operations + 1] = read_embedded_image(image_mark, function(result)
				--: is(result, results.Result(results.Content(String)))
				if result.discriminator == "done" then callback(result) else
					if load_resource and self.source == source then self.pending_operations[#self.pending_operations + 1] = load_resource(request, callback) else callback(result) end
				end
			end)
			return
		end
	end
	if load_resource then self.pending_operations[#self.pending_operations + 1] = load_resource(request, callback) else on_missing() end
end

-- The boxes and their styles stay, as they don't depend on the images.
local function forget_image_sizes(self)
	--: is(self, ViewedDocument)
	--: returns()
	local layout_state = self.layout_state
	if layout_state then layout_state.is_layout_outdated = true end
	self.leaf_layouts = {}
end

local function get_image(self, element)
	--: is(self, ViewedDocument); is(element, Element)
	--: returns(Optional(pixel_images.PixelImage))
	local url, decode_image, get_loaded_image = element.attributes.src or "", self.options.decode_image, self.options.get_loaded_image
	if get_loaded_image then return get_loaded_image(url) end
	local known_image = self.loaded_images[url]
	if known_image then return known_image.image end
	-- The image of the previous version stays until the new one is loaded, so that the layout doesn't jump.
	local previous_image = self.previous_images[url]
	local loaded_image = { image = previous_image and previous_image.image, bytes = previous_image and previous_image.bytes, has_load_failed = url == "" }
	--: is(loaded_image, LoadedImage)
	self.loaded_images[url] = loaded_image
	-- Until get_image returns, the layout that calls it isn't stored yet, and takes the new state into account itself.
	local is_starting = true
	local function set_missing()
		--: returns()
		if self.loaded_images[url] ~= loaded_image then return end
		loaded_image.has_load_failed = true
		if is_starting then return end
		forget_image_sizes(self)
		record_new_version(self)
	end
	local function show_image(image)
		--: is(image, pixel_images.PixelImage)
		--: returns()
		if self.loaded_images[url] ~= loaded_image then return end
		loaded_image.image = image
		forget_image_sizes(self)
		record_new_version(self)
	end
	local load_image = self.options.load_image
	if load_image and url ~= "" and not url:find("^%s*[dD][aA][tT][aA]:") then
		self.pending_operations[#self.pending_operations + 1] = load_image(url, function(result)
			--: is(result, results.Result(pixel_images.PixelImage))
			if result.discriminator == "done" then show_image(result.value) elseif result.discriminator ~= "stopped" then set_missing() else end
		end)
	elseif url ~= "" then
		request_resource(self, url, "image", function(bytes)
			if self.loaded_images[url] ~= loaded_image then return end
			loaded_image.bytes = bytes
			if not decode_image then return record_new_version(self) end
			self.pending_operations[#self.pending_operations + 1] = decode_image(bytes, function(result)
				--: is(result, results.Result(pixel_images.PixelImage))
				if result.discriminator == "done" then show_image(result.value) elseif result.discriminator ~= "stopped" then set_missing() else end
			end)
		end, set_missing)
	end
	is_starting = false
	return loaded_image.image
end

-- Layout -------------------------------------------------------------------------------------------------------------------------

local function get_media_environment(self)
	--: is(self, ViewedDocument)
	--: returns(media.MediaEnvironment)
	local viewport, fonts_of_page = self.viewport, self.options.fonts
	local function get_zero_width_ratio(families)
		--: is(families, List(String))
		--: returns(Number)
		return fonts_of_page.find_font(families, 400, false).get_metrics(1000).zero_width / 1000
	end
	local environment = { viewport_width = viewport.width, viewport_height = viewport.height, screen_width = viewport.screen_width, screen_height = viewport.screen_height, device_pixel_ratio = viewport.device_pixel_ratio, prefers_dark = self.options.is_dark(), default_font_size = 16, get_zero_width_ratio = get_zero_width_ratio }
	--: is(environment, media.MediaEnvironment)
	return environment
end

local function load_style_sheets(page, document_style_sheet, loaded_style_sheets, pause)
	--: is(pause, Optional(Function({}, {}))); is(page, dom_tree.Page); is(document_style_sheet, String); is(loaded_style_sheets, Map(String, String))
	--: returns(styles.StyleSheets)
	local additional_sheets = { document_style_sheet }
	--: is(additional_sheets, List(String))
	return styles.load(page, { pause_style_loading = pause, additional_sheets = document_style_sheet ~= "" and additional_sheets or nil, find_style_sheet = function(url)
		return loaded_style_sheets[url]
	end })
end

local function reload_style_sheets(self)
	--: is(self, ViewedDocument)
	--: returns()
	self.style_sheets = load_style_sheets(self.page, self.document_style_sheet, self.loaded_style_sheets, nil)
	self.layout_state, self.leaf_layouts, self.report = nil, {}, nil
end

-- Returns a short key for a leaf's text.
local function hash_text(text)
	--: is(text, String)
	--: returns(String)
	local first_hash, second_hash = 5381, 52711
	for i = 1, #text do
		local byte = text:byte(i) or 0
		first_hash, second_hash = (first_hash * 33 + byte) % 4294967296, (second_hash * 31 + byte) % 4294967291
	end
	return ("%x%x"):format(first_hash, second_hash)
end

local function get_text(self, text_block_index)
	--: is(self, ViewedDocument); is(text_block_index, Number)
	--: returns(String)
	local known_text, layout_state = self.text_by_block_index[text_block_index], self.layout_state
	if known_text then return known_text end
	local text = layout_state and text_block_index <= #layout_state.page_boxes.text_blocks and layout_state.layout.get_formatting_context(text_block_index).text or ""
	self.text_by_block_index[text_block_index] = text
	return text
end

local function create_page_layout(self, page, page_boxes, get_formula_layout, is_document)
	--: is(self, ViewedDocument); is(page, dom_tree.Page); is(page_boxes, box_tree.BoxTree); is(get_formula_layout, Function({ Element, properties.Style }, { formula_layout.FormulaLayout })); is(is_document, Boolean)
	--: returns(page_layout.PageLayout)
	return page_layout.create(page_boxes, { fonts = self.options.fonts, has_quirky_line_height = page.quirks_mode ~= "no", is_quirks_mode = page.quirks_mode == "quirks", scales_limited_images = is_document, get_formula_layout = get_formula_layout, get_natural_size = function(element)
		--: is(element, Element)
		local image = get_image(self, element)
		if not image then return nil end
		local size = { image.width, image.height }
		--: is(size, page_layout.NaturalSize)
		return size
	end, is_image_missing = function(element)
		--: is(element, Element)
		local loaded_image = self.loaded_images[element.attributes.src or ""]
		return loaded_image ~= nil and loaded_image.has_load_failed
	end })
end

-- What is calculated from a source before it's shown. layout_state: nil if it isn't calculated yet.
--: PreparedSource = { source_page = dom_tree.Page, source_blocks_by_element = Map(Element, documents.DocumentBlock), source_style_sheet = String, source_style_sheets = styles.StyleSheets, source_details_elements = List(Element), source_layout_state = Optional(LayoutState) }

-- Lays out a page for the present viewport. is_details_open: gets a <details>.
local function create_layout_state(self, page, style_sheets, is_document, is_details_open, pause)
	--: is(self, ViewedDocument); is(page, dom_tree.Page); is(style_sheets, styles.StyleSheets); is(is_document, Boolean); is(is_details_open, Function({ Element }, { Boolean })); is(pause, Optional(Function({}, {})))
	--: returns(LayoutState)
	local viewport, environment = self.viewport, get_media_environment(self)
	local styling = styles.create_styling(style_sheets, environment)
	local page_boxes = box_tree.create(page, styling, { is_details_open = is_details_open, pause_box_creation = pause })
	local formula_layouts = weak_map()
	--: is(formula_layouts, Map(Element, formula_layout.FormulaLayout))
	local function get_formula_layout(element, style)
		--: is(element, Element); is(style, properties.Style)
		--: returns(formula_layout.FormulaLayout)
		local layout = formula_layouts[element]
		if not layout then
			layout = formulas.layout_formula(element, { font_size_px = style.font_size, get_fonts = function(weight, is_italic)
				--: is(weight, Number); is(is_italic, Boolean)
				return self.options.fonts.find_font(self.options.math_font_families, weight, is_italic).font_list
			end })
			formula_layouts[element] = layout
		end
		return layout
	end
	local layout = create_page_layout(self, page, page_boxes, get_formula_layout, is_document)
	local flow = layout.layout_flow(viewport.width, viewport.height, pause)
	local canvas_color, canvas_background_element = page_painter.find_canvas_background(page, styling)
	local layout_state = { styling = styling, page_boxes = page_boxes, layout = layout, flow = flow, leaf_keys = {}, leaf_index_by_key = {}, get_cached_formula_layout = get_formula_layout, canvas_color = canvas_color, canvas_background_element = canvas_background_element, is_layout_outdated = false, last_content_height_measurement = nil, width_breakpoints = styles.list_width_breakpoints(style_sheets, environment), width = viewport.width }
	--: is(layout_state, LayoutState)
	local counts = {}
	--: is(counts, Map(String, Number))
	for i, leaf in ipairs(flow.leaves) do
		if pause then pause() end
		local key_parts = { leaf.element and leaf.element.name or "" }
		--: is(key_parts, List(String))
		-- The text before white space processing, as getting the processed text would create the inline formatting context of each leaf.
		for text_block_index = leaf.first_text_block_index, leaf.last_text_block_index do
			local text_block = page_boxes.text_blocks[text_block_index]
			for _, item in ipairs(text_block and text_block.content.items or {}) do if item.discriminator == "text" then key_parts[#key_parts + 1] = item.text else end end
			key_parts[#key_parts + 1] = "\n"
		end
		local key = hash_text(table.concat(key_parts))
		local count = (counts[key] or 0) + 1
		counts[key] = count
		-- Leaves with the same text get their number in the key.
		if count > 1 then key = key .. "." .. count end
		layout_state.leaf_keys[i], layout_state.leaf_index_by_key[key] = key, i
	end
	return layout_state
end

local function create_infrequent_pause(yield)
	--: is(yield, Function({}, {}))
	--: returns(Function({}, {}))
	local calls_until_pause = CALLS_PER_PAUSE
	return function()
		calls_until_pause = calls_until_pause - 1
		if calls_until_pause > 0 then return end
		calls_until_pause = CALLS_PER_PAUSE
		yield()
	end
end

-- One that is running, so that its end can be told from that of a canceled one.
--: RunningReflow = { reflow_operation = results.Operation }

-- Lays out the same boxes for the present viewport and images, without blocking the event loop. The previous layout stays until then. What
-- changes meanwhile is laid out by the next update_layout.
local function start_reflow_in_slices(self, layout_state, run_in_slices)
	--: is(self, ViewedDocument); is(layout_state, LayoutState); is(run_in_slices, results.RunInSlices)
	--: returns()
	if self.running_reflow then return end
	local viewport, layout, flow, running_reflow = self.viewport, layout_state.layout, nil, nil --: is(flow, Optional(page_layout.Flow)); is(running_reflow, Optional(RunningReflow))
	if layout_state.is_layout_outdated then layout = create_page_layout(self, self.page, layout_state.page_boxes, layout_state.get_cached_formula_layout, true) end
	layout_state.is_layout_outdated = false
	local operation = run_in_slices(function(yield) flow = layout.layout_flow(viewport.width, viewport.height, create_infrequent_pause(yield)) end, function(result)
		--: is(result, results.Result(results.NoValue))
		if not running_reflow or self.running_reflow ~= running_reflow then return end
		self.running_reflow = nil
		if self.layout_state == layout_state then
			if result.discriminator == "done" and flow then layout_state.layout, layout_state.flow, layout_state.width, self.leaf_layouts = layout, flow, viewport.width, {}
			else self.layout_state = nil end
		end
		-- A leaf whose size stays the same is drawn again only if its version changes.
		record_new_version(self)
	end)
	running_reflow = { reflow_operation = operation }
	self.running_reflow = running_reflow
end

local function update_layout(self)
	--: is(self, ViewedDocument)
	--: returns(LayoutState)
	local viewport, known_state, source = self.viewport, self.layout_state, self.source
	local is_document = source ~= nil and source.discriminator == "document"
	if known_state then
		local run_in_slices = self.options.run_document_preparation_in_slices
		if is_document and run_in_slices and #known_state.leaf_keys > MAX_LEAVES_FOR_IMMEDIATE_REFLOW then
			if known_state.is_layout_outdated or known_state.width ~= viewport.width then start_reflow_in_slices(self, known_state, run_in_slices) end
			return known_state
		end
		if known_state.is_layout_outdated then known_state.layout = create_page_layout(self, self.page, known_state.page_boxes, known_state.get_cached_formula_layout, is_document)
		elseif known_state.width == viewport.width then return known_state end
		-- If no media query changes its result, the boxes stay the same at another width.
		local crosses_breakpoint = false
		for _, breakpoint in ipairs(known_state.width_breakpoints) do crosses_breakpoint = crosses_breakpoint or (known_state.width < breakpoint) ~= (viewport.width < breakpoint) end
		if not crosses_breakpoint then
			known_state.flow, known_state.width = known_state.layout.layout_flow(viewport.width, viewport.height), viewport.width
			known_state.is_layout_outdated, self.leaf_layouts = false, {}
			return known_state
		end
	end
	local layout_state = create_layout_state(self, self.page, self.style_sheets, is_document, function(element)
		local is_expanded = self.is_expanded_by_details[element]
		if is_expanded == nil then return element.attributes.open ~= nil end
		return is_expanded
	end, nil)
	self.layout_state, self.text_by_block_index, self.leaf_layouts = layout_state, {}, {}
	return layout_state
end

-- Set the viewport before you read anything that depends on the layout.
function ViewedDocument:set_viewport(viewport)
	--: is(viewport, Viewport)
	--: returns()
	local old_viewport = self.viewport
	if viewport.width == old_viewport.width and viewport.height == old_viewport.height and viewport.device_pixel_ratio == old_viewport.device_pixel_ratio and viewport.screen_width == old_viewport.screen_width and viewport.screen_height == old_viewport.screen_height then return end
	self.viewport = viewport
	-- Border widths depend on the device pixel ratio. Media queries, viewport units and percentages can depend on the height, but the style
	-- sheets of document page converters have none that do.
	local source = self.source
	local depends_on_height = not source or source.discriminator ~= "document"
	if viewport.device_pixel_ratio ~= old_viewport.device_pixel_ratio or depends_on_height and viewport.height ~= old_viewport.height then self.layout_state = nil end
	self.leaf_layouts = {}
	self.changes:record_change("")
end

-- loaded_style_sheets: by URL.
local function prepare_source(source, loaded_style_sheets, pause)
	--: is(source, Source); is(loaded_style_sheets, Map(String, String)); is(pause, Optional(Function({}, {})))
	--: returns(PreparedSource)
	local page, blocks_by_element, style_sheet = nil, {}, "" --: is(page, Optional(dom_tree.Page)); is(blocks_by_element, Map(Element, documents.DocumentBlock)); is(style_sheet, String)
	if source.discriminator == "page" then page = html.parse_page(source.html)
	elseif source.discriminator == "tree" then page, style_sheet = source.create_dom_page(), source.dom_page_css
	else
		local page_options = source.document_page_options
		page, blocks_by_element = source.document_page_converter.convert_document_to_page(source.document, { get_syntax_tree = page_options.get_syntax_tree, get_image_replacement = page_options.get_image_replacement, pause_page_conversion = pause })
		style_sheet = source.document_page_converter.create_document_css(source.get_document_style())
	end
	return { source_page = page, source_blocks_by_element = blocks_by_element, source_style_sheet = style_sheet, source_style_sheets = load_style_sheets(page, style_sheet, loaded_style_sheets, pause), source_details_elements = dom_tree.list_descendant_elements_by_name(page.root, "details", pause), source_layout_state = nil }
end

local function show_prepared_source(self, source, is_new_version, prepared_source)
	--: is(self, ViewedDocument); is(source, Source); is(is_new_version, Boolean); is(prepared_source, PreparedSource)
	--: returns()
	local old_layout_state, old_anchor, old_focus = self.layout_state, self.selection_anchor, self.selection_focus
	--: SavedPosition = { leaf_key = String, text_block_offset = Number, byte_offset = Number, text = String }
	local function save_position(position)
		--: is(position, Optional(TextBlockPosition))
		--: returns(Optional(SavedPosition))
		if not position or not old_layout_state then return nil end
		for i, leaf in ipairs(old_layout_state.flow.leaves) do
			if position.text_block_index >= leaf.first_text_block_index and position.text_block_index <= leaf.last_text_block_index then return { leaf_key = old_layout_state.leaf_keys[i] or "", text_block_offset = position.text_block_index - leaf.first_text_block_index, byte_offset = position.byte_offset, text = get_text(self, position.text_block_index) } end
		end
		return nil
	end
	local saved_anchor, saved_focus = save_position(old_anchor), save_position(old_focus)
	for _, operation in ipairs(self.pending_operations) do operation.cancel() end
	self.pending_operations, self.previous_leaf_keys = {}, old_layout_state and old_layout_state.leaf_keys or {}
	local is_same_source, loaded_style_sheets = self.source == source, self.loaded_style_sheets
	self.source, self.selection_anchor, self.selection_focus = source, nil, nil
	if not is_same_source then self.previous_images, self.loaded_images, self.loaded_style_sheets = is_new_version and self.loaded_images or {}, {}, {} else
		-- The operations that loaded the others were canceled above, so they're requested again.
		for url, loaded_image in pairs(self.loaded_images) do if not loaded_image.image and not loaded_image.bytes then self.loaded_images[url] = nil end end
	end
	-- By their number in the page, as the new tree has other elements.
	local is_expanded_by_index = {}
	--: is(is_expanded_by_index, Map(Number, Boolean))
	if is_same_source or is_new_version then for i, details in ipairs(self.details_elements) do is_expanded_by_index[i] = self.is_expanded_by_details[details] end end
	self.is_expanded_by_details, self.details_elements = {}, prepared_source.source_details_elements
	self.page, self.document_style_sheet, self.style_sheets = prepared_source.source_page, prepared_source.source_style_sheet, prepared_source.source_style_sheets
	self.blocks_by_element, self.text_colors_by_code = prepared_source.source_blocks_by_element, {}
	self.layout_state, self.text_by_block_index, self.leaf_layouts, self.report = prepared_source.source_layout_state, {}, {}, nil
	for i, details in ipairs(self.details_elements) do
		local is_expanded = is_expanded_by_index[i]
		-- The layout was prepared with the attributes of the document.
		if is_expanded ~= nil and is_expanded ~= (details.attributes.open ~= nil) then self.layout_state = nil end
		self.is_expanded_by_details[details] = is_expanded
		if is_expanded ~= nil then details.attributes.open = is_expanded and "" or nil end
	end
	for _, url in ipairs(self.style_sheets.missing_urls) do
		request_resource(self, url, "style", function(bytes)
			self.loaded_style_sheets[url] = bytes
			self.previous_leaf_keys = self.layout_state and self.layout_state.leaf_keys or self.previous_leaf_keys
			reload_style_sheets(self)
			record_new_version(self)
		end, function() end)
	end
	if saved_anchor and saved_focus then
		local new_layout_state = update_layout(self)
		local function restore_position(saved_position)
			--: is(saved_position, SavedPosition)
			--: returns(Optional(TextBlockPosition))
			local leaf = new_layout_state.flow.leaves[new_layout_state.leaf_index_by_key[saved_position.leaf_key] or 0]
			local text_block_index = leaf and leaf.first_text_block_index + saved_position.text_block_offset or 0
			if not leaf or text_block_index > leaf.last_text_block_index or get_text(self, text_block_index) ~= saved_position.text then return nil end
			return { text_block_index = text_block_index, byte_offset = saved_position.byte_offset }
		end
		local new_anchor, new_focus = restore_position(saved_anchor), restore_position(saved_focus)
		if new_anchor and new_focus then self.selection_anchor, self.selection_focus = new_anchor, new_focus end
	end
	if self.search_text ~= "" then self:set_search_text(self.search_text, self.ignores_case) end
	record_new_version(self)
end

-- Shows another source. The scroll position and the selection stay at the same leaves as long as these exist.
-- is_new_version: the source is a new version of the one shown now. Then expanded <details> stay expanded, and each image stays until its
-- new version is loaded.
function ViewedDocument:set_source(source, is_new_version)
	--: is(source, Source); is(is_new_version, Boolean)
	--: returns()
	self:cancel_source_preparation()
	show_prepared_source(self, source, is_new_version, prepare_source(source, self.source == source and self.loaded_style_sheets or {}, nil))
end

-- The source that will be shown once it's prepared. on_source_shown: gets the reason if it can't be.
--: SourcePreparation = { prepared_document_source = DocumentSource, is_new_document_version = Boolean, on_source_shown = Function({ Optional(String) }, {}), preparation_operation = results.Operation }

-- The same for a document, which is prepared in slices, so a long one doesn't block the event loop. The present source stays until then. If
-- another source is set meanwhile, or this is canceled, on_source_shown isn't called.
function ViewedDocument:set_document_source_in_slices(source, is_new_version, on_source_shown)
	--: is(source, DocumentSource); is(is_new_version, Boolean); is(on_source_shown, Function({ Optional(String) }, {}))
	--: returns()
	self:cancel_source_preparation()
	local run_in_slices = self.options.run_document_preparation_in_slices
	if not run_in_slices then
		self:set_source(source, is_new_version)
		return on_source_shown(nil)
	end
	local prepared_source, preparation = nil, nil --: is(prepared_source, Optional(PreparedSource)); is(preparation, Optional(SourcePreparation))
	local operation = run_in_slices(function(yield)
		local pause = create_infrequent_pause(yield)
		local prepared = prepare_source(source, {}, pause)
		prepared.source_layout_state = create_layout_state(self, prepared.source_page, prepared.source_style_sheets, true, function(element) return element.attributes.open ~= nil end, pause)
		prepared_source = prepared
	end, function(result)
		--: is(result, results.Result(results.NoValue))
		if not preparation or self.source_preparation ~= preparation then return end
		self.source_preparation = nil
		if result.discriminator ~= "done" then return on_source_shown(results.error_message_from_result(result)) end
		if not prepared_source then return end
		show_prepared_source(self, source, is_new_version, prepared_source)
		on_source_shown(nil)
	end)
	preparation = { prepared_document_source = source, is_new_document_version = is_new_version, on_source_shown = on_source_shown, preparation_operation = operation }
	self.source_preparation = preparation
end

function ViewedDocument:cancel_source_preparation()
	--: returns()
	local preparation = self.source_preparation
	self.source_preparation = nil
	if preparation then preparation.preparation_operation.cancel() end
end

-- Stops all calculations that run in slices.
function ViewedDocument:close()
	--: returns()
	self:cancel_source_preparation()
	local running_reflow = self.running_reflow
	self.running_reflow = nil
	if running_reflow then running_reflow.reflow_operation.cancel() end
end

-- Asks for the document style again and applies it.
function ViewedDocument:reload_styles()
	--: returns()
	local source, preparation = self.source, self.source_preparation
	if preparation then self:set_document_source_in_slices(preparation.prepared_document_source, preparation.is_new_document_version, preparation.on_source_shown)
	elseif not source then return
	elseif source.discriminator == "document" then self:set_document_source_in_slices(source, false, function() end)
	else self:set_source(source, false) end
end

function ViewedDocument:get_source()
	--: returns(Optional(Source))
	self.changes:record_read("")
	return self.source
end

-- Leaves -------------------------------------------------------------------------------------------------------------------------

-- Returns the keys of the leaves in the order of the page. A leaf keeps its key as long as its text stays the same.
function ViewedDocument:list_leaf_keys()
	--: returns(List(String))
	self.changes:record_read("")
	return update_layout(self).leaf_keys
end

-- Returns the index of the leaf and true. If the leaf no longer exists, returns the index where it was and false.
function ViewedDocument:find_leaf_index(key)
	--: is(key, String)
	--: returns(Number, Boolean)
	local layout_state = update_layout(self)
	local index = layout_state.leaf_index_by_key[key]
	if index then return index, true end
	-- The leaf was there before the last change. Start at the nearest leaf before it that still exists.
	local previous_index = 0
	for i, previous_key in ipairs(self.previous_leaf_keys) do if previous_key == key then previous_index = i end end
	for i = previous_index - 1, 0, -1 do
		local present_index = layout_state.leaf_index_by_key[self.previous_leaf_keys[i] or ""]
		if present_index or i == 0 then
			-- Keep the distance to that leaf, but don't go past the next leaf that still exists.
			local max_index = #layout_state.leaf_keys
			for later_index = previous_index + 1, #self.previous_leaf_keys do
				local next_present_index = layout_state.leaf_index_by_key[self.previous_leaf_keys[later_index] or ""]
				if next_present_index then
					max_index = next_present_index
					break
				end
			end
			return max(1, min((present_index or 0) + previous_index - i, max_index)), false
		end
	end
	return 1, false
end

-- The inline layout of a text block, with its position in the leaf.
--: PlacedText = { text_block_index = Number, inline_layout = inline_formatting.InlineLayout, x = Number, y = Number, width = Number, height = Number }
local function collect_placed_texts(fragment, x, y, placed_texts, includes_markers)
	--: is(fragment, BoxFragment); is(x, Number); is(y, Number); is(placed_texts, List(PlacedText)); is(includes_markers, Boolean)
	--: returns()
	x, y = x + fragment.x, y + fragment.y
	local content = fragment.content
	if content and content.discriminator == "inline" then
		local content_x, content_y = x + fragment.content_x, y + fragment.content_y
		if content.text_block_index > 0 or includes_markers then placed_texts[#placed_texts + 1] = { text_block_index = content.text_block_index, inline_layout = content.inline_layout, x = content_x, y = content_y, width = max(fragment.content_width, content.inline_layout.content_width), height = content.inline_layout.height } end
		for atomic_fragment, inner_fragment in pairs(content.fragments_by_atomic_inline) do collect_placed_texts(inner_fragment, content_x + atomic_fragment.x, content_y + atomic_fragment.y, placed_texts, includes_markers) end
	else end
	for _, child in ipairs(fragment.children) do collect_placed_texts(child, x, y, placed_texts, includes_markers) end
end

-- Returns the right edge of the fragment's scrollable overflow. Widens fragments that would get a scroll bar of their own to their content,
-- as the whole leaf is scrolled sideways instead.
local function get_scrollable_right(fragment, x)
	--: is(fragment, BoxFragment); is(x, Number)
	--: returns(Number)
	x = x + fragment.x
	local right, content, style = x + fragment.width, fragment.content, fragment.style
	local is_scrollable = fragment.clips_overflow and style ~= nil and style.overflow_x == "auto"
	if fragment.clips_overflow and not is_scrollable then return right end
	local content_right = 0
	if content and content.discriminator == "inline" then content_right = x + fragment.content_x + content.inline_layout.content_width else end
	for _, child in ipairs(fragment.children) do content_right = max(content_right, get_scrollable_right(child, x)) end
	if not is_scrollable or not style then return max(right, content_right) end
	local right_edge_width = box_fragments.resolve_length(style.padding_right, fragment.width) + box_fragments.get_used_border_width(style.border_right)
	if content_right + right_edge_width > right + 0.5 then
		right = content_right + right_edge_width
		fragment.width = right - x
	end
	return right
end

local ROLES_BY_ELEMENT = { h1 = "heading", h2 = "heading", h3 = "heading", h4 = "heading", h5 = "heading", h6 = "heading", table = "table", blockquote = "blockquote", pre = "code", hr = "separator", img = "img", math = "math" }
--: is(ROLES_BY_ELEMENT, Map(String, String))

-- Returns the element or its nearest ancestor that is a link or the <summary> of a <details>.
local function find_activatable_element(element)
	--: is(element, Optional(Element))
	--: returns(Optional(Element))
	local ancestor = element
	while ancestor do
		if ancestor.name == "a" and ancestor.attributes.href or ancestor.name == "summary" and ancestor.parent and ancestor.parent.name == "details" then return ancestor end
		ancestor = ancestor.parent
	end
	return nil
end

local OBJECT_REPLACEMENT_CHARACTER = "\239\191\188"
-- Returns a part of a text block with the text alternatives of formulas in it, and of images if includes_images.
local function get_readable_text(self, text_block_index, start_byte, end_byte, includes_images)
	--: is(self, ViewedDocument); is(text_block_index, Number); is(start_byte, Number); is(end_byte, Number); is(includes_images, Boolean)
	--: returns(String)
	local text, text_block = get_text(self, text_block_index), update_layout(self).page_boxes.text_blocks[text_block_index]
	local labels, label_index = {}, 0
	--: is(labels, List(String))
	if text_block and text:find(OBJECT_REPLACEMENT_CHARACTER, 1, true) then
		for _, item in ipairs(text_block.content.items) do
			if item.discriminator == "atomic_inline" then
				local content, label = item.box.content, ""
				local element = item.element
				local placeholder = element and element.attributes["data-written"]
				-- See create_mark_element in pages.from_document.
				if placeholder then label = placeholder elseif content.discriminator == "replaced" then if content.replaced_kind == "formula" or includes_images and content.replaced_kind == "image" then label = content.label end else end
				labels[#labels + 1] = label
			else end
		end
		local _, preceding_count = text:sub(1, start_byte):gsub(OBJECT_REPLACEMENT_CHARACTER, "")
		label_index = preceding_count
	end
	return (inline_formatting.remove_control_characters(text:sub(start_byte + 1, end_byte)):gsub(OBJECT_REPLACEMENT_CHARACTER, function()
		label_index = label_index + 1
		return labels[label_index] or ""
	end))
end

-- In whole pixels, so that a leaf looks the same at every scroll position. Includes space_above.
local function get_leaf_height(flow, leaf_index, leaf)
	--: is(flow, page_layout.Flow); is(leaf_index, Number); is(leaf, page_layout.Leaf)
	--: returns(Number)
	local fragment = leaf.layout()
	return max(0, floor(leaf.space_above + fragment.y + fragment.height + (leaf_index == #flow.leaves and flow.space_below or 0) + 0.5))
end

-- Returns the height of the content at this width, or max_height if it's higher than that. The viewport and the layout stay as they are.
function ViewedDocument:measure_content_height(width, max_height)
	--: is(width, Number); is(max_height, Number)
	--: returns(Number)
	self.changes:record_read("")
	local layout_state = update_layout(self)
	-- So many leaves are higher than any window.
	if #layout_state.leaf_keys > MAX_LEAVES_FOR_IMMEDIATE_REFLOW then return max_height end
	local layout, last_measurement = layout_state.layout, layout_state.last_content_height_measurement
	if last_measurement and last_measurement.measured_page_layout == layout and last_measurement.measured_content_width == width and last_measurement.max_measured_content_height == max_height then return last_measurement.measured_content_height end
	local flow = layout_state.width == width and layout_state.flow or layout.layout_flow(width, self.viewport.height)
	local height = 0
	for leaf_index, leaf in ipairs(flow.leaves) do
		height = height + get_leaf_height(flow, leaf_index, leaf)
		if height >= max_height then break end
	end
	height = math.min(height, max_height)
	local measurement = { measured_page_layout = layout, measured_content_width = width, max_measured_content_height = max_height, measured_content_height = height } --: is(measurement, ContentHeightMeasurement)
	layout_state.last_content_height_measurement = measurement
	return height
end

function ViewedDocument:get_leaf_layout(key)
	--: is(key, String)
	--: returns(Optional(LeafLayout))
	self.changes:record_read("")
	local layout_state = update_layout(self)
	local known_layout = self.leaf_layouts[key]
	if known_layout then return known_layout end
	local leaf_index = layout_state.leaf_index_by_key[key] or 0
	local leaf = layout_state.flow.leaves[leaf_index]
	if not leaf then return nil end
	local fragment = leaf.layout()
	local placed_texts, activatables, activatables_by_element = {}, {}, {}
	--: is(placed_texts, List(PlacedText)); is(activatables, List(Activatable)); is(activatables_by_element, Map(Element, Activatable))
	collect_placed_texts(fragment, 0, leaf.space_above, placed_texts, false)
	table.sort(placed_texts, function(a, b)
		--: is(a, PlacedText); is(b, PlacedText)
		return a.text_block_index < b.text_block_index
	end)
	local function add_rectangle(element, rectangle)
		--: is(element, Optional(Element)); is(rectangle, inline_formatting.Rectangle)
		--: returns()
		local activatable_element = find_activatable_element(element)
		if not activatable_element then return end
		local known_activatable = activatables_by_element[activatable_element]
		local activatable = known_activatable
		if not activatable then
			local is_link, details = activatable_element.name == "a", activatable_element.parent
			local is_expanded = nil
			--: is(is_expanded, Optional(Boolean))
			if not is_link and details then
				is_expanded = self.is_expanded_by_details[details]
				if is_expanded == nil then is_expanded = details.attributes.open ~= nil end
			end
			activatable = { element = activatable_element, url = is_link and activatable_element.attributes.href or nil, accessible_name = activatable_element.attributes["aria-label"] or inline_formatting.remove_control_characters(dom_tree.get_text_content(activatable_element)):gsub("%s+", " "):match("^%s*(.-)%s*$") or "", rectangles = {}, is_expanded = is_expanded }
			--: is(activatable, Activatable)
		end
		activatable.rectangles[#activatable.rectangles + 1] = rectangle
		if not known_activatable then activatables_by_element[activatable_element], activatables[#activatables + 1] = activatable, activatable end
	end
	for _, placed_text in ipairs(placed_texts) do
		for _, line_box in ipairs(placed_text.inline_layout.lines) do
			for _, text_fragment in ipairs(line_box.text_fragments) do
				local metrics = text_fragment.font.get_metrics(text_fragment.font_size)
				add_rectangle(text_fragment.element, { x = placed_text.x + text_fragment.x, y = placed_text.y + text_fragment.baseline - metrics.ascent, width = text_fragment.width, height = metrics.ascent + metrics.descent })
			end
			for _, atomic_fragment in ipairs(line_box.atomic_fragments) do add_rectangle(atomic_fragment.element, { x = placed_text.x + atomic_fragment.x, y = placed_text.y + atomic_fragment.y, width = atomic_fragment.width, height = atomic_fragment.height }) end
		end
	end
	local first_text_block = layout_state.page_boxes.text_blocks[leaf.first_text_block_index]
	local role, ancestor = "paragraph", leaf.element or first_text_block and leaf.last_text_block_index >= leaf.first_text_block_index and first_text_block.box.element or nil
	while ancestor do
		local found_role = ROLES_BY_ELEMENT[ancestor.name]
		if found_role then
			role = found_role
			break
		end
		if ancestor.name == "li" then
			role = "listitem"
			break
		end
		ancestor = ancestor.parent
	end
	local readable_texts = {}
	--: is(readable_texts, List(String))
	for text_block_index = leaf.first_text_block_index, leaf.last_text_block_index do readable_texts[#readable_texts + 1] = get_readable_text(self, text_block_index, 0, #get_text(self, text_block_index), true) end
	if #readable_texts == 0 then
		local content = fragment.content
		if content and content.discriminator == "replaced" then readable_texts[1] = content.label else end
	end
	local accessibility = { role = role, name = table.concat(readable_texts, "\n") }
	--: is(accessibility, Accessibility)
	local leaf_layout = { height = get_leaf_height(layout_state.flow, leaf_index, leaf), scrollable_width = get_scrollable_right(fragment, 0), space_above = leaf.space_above, fragment = fragment, container_fragments = page_layout.layout_container_backgrounds(layout_state.flow, leaf_index, fragment.y + fragment.height), leaf_index = leaf_index, activatables = activatables, accessibility = accessibility, first_text_block_index = leaf.first_text_block_index, last_text_block_index = leaf.last_text_block_index }
	--: is(leaf_layout, LeafLayout)
	self.leaf_layouts[key] = leaf_layout
	return leaf_layout
end

-- Returns the two positions in the order of the page.
local function order_positions(a, b)
	--: is(a, TextBlockPosition); is(b, TextBlockPosition)
	--: returns(TextBlockPosition, TextBlockPosition)
	if b.text_block_index < a.text_block_index or b.text_block_index == a.text_block_index and b.byte_offset < a.byte_offset then return b, a end
	return a, b
end

local function list_highlights(self, text_block_index)
	--: is(self, ViewedDocument); is(text_block_index, Number)
	--: returns(List(page_painter.Highlight))
	local highlights, selection_start, selection_end = {}, self.selection_anchor, self.selection_focus
	--: is(highlights, List(page_painter.Highlight))
	if self.search_text ~= "" then
		for _, match in ipairs(self.matches_by_text_block[text_block_index] or {}) do highlights[#highlights + 1] = { start_byte = match.start_byte, end_byte = match.end_byte, background_color = SEARCH_MATCH_COLOR, text_color = nil } end
	end
	if selection_start and selection_end then
		selection_start, selection_end = order_positions(selection_start, selection_end)
		if text_block_index >= selection_start.text_block_index and text_block_index <= selection_end.text_block_index then
			local start_byte, end_byte = text_block_index == selection_start.text_block_index and selection_start.byte_offset or 0, text_block_index == selection_end.text_block_index and selection_end.byte_offset or #get_text(self, text_block_index)
			if end_byte > start_byte then highlights[#highlights + 1] = { start_byte = start_byte, end_byte = end_byte, background_color = SELECTION_COLOR, text_color = nil } end
		end
	end
	return highlights
end

-- Returns nil if the text block isn't code or its highlighting isn't there yet. Requests the highlighting the first time.
local function get_text_colors(self, text_block_index)
	--: is(self, ViewedDocument); is(text_block_index, Number)
	--: returns(Optional(List(page_painter.TextColorRange)))
	local syntax_highlighting, text_block = self.options.syntax_highlighting, update_layout(self).page_boxes.text_blocks[text_block_index]
	if not syntax_highlighting or not text_block then return nil end
	local ancestor = text_block.box.element
	while ancestor and ancestor.name ~= "pre" do ancestor = ancestor.parent end
	local block = ancestor and self.blocks_by_element[ancestor]
	if not block then return nil end
	if block.discriminator ~= "code" then return nil else end
	local code, known_colors = block, self.text_colors_by_code[block]
	if known_colors then return known_colors end
	self.text_colors_by_code[code] = {}
	syntax_highlighting.request_highlighting(code, function(highlighted_ranges)
		--: is(highlighted_ranges, List(syntax_highlighter.HighlightedRange))
		if not self.text_colors_by_code[code] then return end
		local text_colors = {} --: is(text_colors, List(page_painter.TextColorRange))
		for _, highlighted_range in ipairs(highlighted_ranges) do
			local color = syntax_highlighting.get_color(highlighted_range.highlight_name)
			if color then text_colors[#text_colors + 1] = { start_byte = highlighted_range.start_byte, end_byte = highlighted_range.end_byte, color = color } end
		end
		self.text_colors_by_code[code] = text_colors
		record_new_version(self)
	end)
	return nil
end

--: LeafPart = OneOf("all", "container backgrounds", "content")
function ViewedDocument:draw_leaf(key, display_list, leaf_part)
	--: is(key, String); is(display_list, display_lists.DisplayList); is(leaf_part, LeafPart)
	--: returns()
	local leaf_layout, layout_state = self:get_leaf_layout(key), update_layout(self)
	if not leaf_layout then return end
	local options = { get_image = function(element) return get_image(self, element) end, get_formula_layout = layout_state.get_cached_formula_layout, get_highlights = function(text_block_index) return list_highlights(self, text_block_index) end, get_text_colors = function(text_block_index) return get_text_colors(self, text_block_index) end, text_halo = self.options.get_text_halo and self.options.get_text_halo() or nil, element_without_background = layout_state.canvas_background_element }
	--: is(options, page_painter.Options)
	if leaf_part ~= "content" then for _, container_fragment in ipairs(leaf_layout.container_fragments) do page_painter.paint(display_list, container_fragment, 0, leaf_layout.space_above, options) end end
	if leaf_part ~= "container backgrounds" then page_painter.paint(display_list, leaf_layout.fragment, 0, leaf_layout.space_above, options) end
end

function ViewedDocument:get_canvas_color()
	--: returns(Number)
	self.changes:record_read("")
	local color = update_layout(self).canvas_color
	return color >= 0x1000000 and color or self.options.has_transparent_canvas and 0 or 0xFFFFFFFF
end

-- Returns numbers that change whenever the leaf looks different.
function ViewedDocument:get_leaf_version(key)
	--: is(key, String)
	--: returns(List(Number))
	self.changes:record_read("")
	self.changes:record_read("selection")
	local leaf_layout, selection_start, selection_end = self:get_leaf_layout(key), self.selection_anchor, self.selection_focus
	if not leaf_layout then return { 0 } end
	local version_numbers = { self.version }
	--: is(version_numbers, List(Number))
	if selection_start and selection_end then
		selection_start, selection_end = order_positions(selection_start, selection_end)
		if selection_start.text_block_index <= leaf_layout.last_text_block_index and selection_end.text_block_index >= leaf_layout.first_text_block_index then
			version_numbers[2], version_numbers[3] = selection_start.text_block_index >= leaf_layout.first_text_block_index and selection_start.text_block_index or 0, selection_start.text_block_index >= leaf_layout.first_text_block_index and selection_start.byte_offset or 0
			version_numbers[4], version_numbers[5] = selection_end.text_block_index <= leaf_layout.last_text_block_index and selection_end.text_block_index or huge, selection_end.text_block_index <= leaf_layout.last_text_block_index and selection_end.byte_offset or 0
		end
	end
	return version_numbers
end

-- Selection ----------------------------------------------------------------------------------------------------------------------

-- Returns the text position nearest to a point in the leaf, or nil if the leaf has no text.
function ViewedDocument:find_position_at_point(key, x, y)
	--: is(key, String); is(x, Number); is(y, Number)
	--: returns(Optional(TextBlockPosition))
	local leaf_layout = self:get_leaf_layout(key)
	if not leaf_layout then return nil end
	local placed_texts, best, nearest = {}, nil, huge
	--: is(placed_texts, List(PlacedText)); is(best, Optional(PlacedText))
	collect_placed_texts(leaf_layout.fragment, 0, leaf_layout.space_above, placed_texts, false)
	for _, placed_text in ipairs(placed_texts) do
		local dy, dx = max(placed_text.y - y, y - placed_text.y - placed_text.height, 0), max(placed_text.x - x, x - placed_text.x - placed_text.width, 0)
		local distance = dy * 1000 + dx
		if distance < nearest then best, nearest = placed_text, distance end
	end
	if not best then return nil end
	return { text_block_index = best.text_block_index, byte_offset = inline_formatting.find_byte_at_point(best.inline_layout, x - best.x, y - best.y) }
end

function ViewedDocument:find_activatable_at_point(key, x, y)
	--: is(key, String); is(x, Number); is(y, Number)
	--: returns(Optional(Activatable))
	local leaf_layout = self:get_leaf_layout(key)
	for _, activatable in ipairs(leaf_layout and leaf_layout.activatables or {}) do
		for _, rectangle in ipairs(activatable.rectangles) do if x >= rectangle.x and x < rectangle.x + rectangle.width and y >= rectangle.y and y < rectangle.y + rectangle.height then return activatable end end
	end
	return nil
end

function ViewedDocument:set_selection(anchor, focus)
	--: is(anchor, TextBlockPosition); is(focus, TextBlockPosition)
	--: returns()
	self.selection_anchor, self.selection_focus = anchor, focus
	self.changes:record_change("selection")
end

function ViewedDocument:clear_selection()
	--: returns()
	if not self.selection_anchor then return end
	self.selection_anchor, self.selection_focus = nil, nil
	self.changes:record_change("selection")
end

function ViewedDocument:select_word(position)
	--: is(position, TextBlockPosition)
	--: returns()
	local text = get_text(self, position.text_block_index)
	local code_points, offsets = utf8.decode_lossy(text)
	local word_boundaries, word_start = segmentation.find_word_boundaries(code_points), 0
	for i in ipairs(code_points) do
		local next_byte = offsets[i + 1] or #text
		if word_boundaries[i] then
			if position.byte_offset < next_byte or next_byte == #text then return self:set_selection({ text_block_index = position.text_block_index, byte_offset = word_start }, { text_block_index = position.text_block_index, byte_offset = next_byte }) end
			word_start = next_byte
		end
	end
end

function ViewedDocument:select_text_block(position)
	--: is(position, TextBlockPosition)
	--: returns()
	self:set_selection({ text_block_index = position.text_block_index, byte_offset = 0 }, { text_block_index = position.text_block_index, byte_offset = #get_text(self, position.text_block_index) })
end

function ViewedDocument:select_all()
	--: returns()
	local text_block_count = #update_layout(self).page_boxes.text_blocks
	if text_block_count > 0 then self:set_selection({ text_block_index = 1, byte_offset = 0 }, { text_block_index = text_block_count, byte_offset = #get_text(self, text_block_count) }) end
end

local IS_TABLE_CELL = { td = true, th = true }
--: is(IS_TABLE_CELL, Set(String))
-- Returns the table cell that a text block is in and the row of this cell.
local function find_table_cell(self, text_block_index)
	--: is(self, ViewedDocument); is(text_block_index, Number)
	--: returns(Optional(Element), Optional(Element))
	local text_block = update_layout(self).page_boxes.text_blocks[text_block_index]
	local ancestor = text_block and text_block.box.element
	while ancestor do
		if IS_TABLE_CELL[ancestor.name] then return ancestor, ancestor.parent end
		ancestor = ancestor.parent
	end
	return nil, nil
end

-- Returns "" if nothing is selected.
function ViewedDocument:get_selected_text()
	--: returns(String)
	self.changes:record_read("selection")
	local selection_start, selection_end = self.selection_anchor, self.selection_focus
	if not selection_start or not selection_end then return "" end
	selection_start, selection_end = order_positions(selection_start, selection_end)
	local parts = {}
	--: is(parts, List(String))
	for text_block_index = selection_start.text_block_index, selection_end.text_block_index do
		local part = get_readable_text(self, text_block_index, text_block_index == selection_start.text_block_index and selection_start.byte_offset or 0, text_block_index == selection_end.text_block_index and selection_end.byte_offset or #get_text(self, text_block_index), false)
		if text_block_index > selection_start.text_block_index then
			-- Like browsers, separate the cells of a row with tabs.
			local cell, row = find_table_cell(self, text_block_index)
			local previous_cell, previous_row = find_table_cell(self, text_block_index - 1)
			parts[#parts + 1] = cell and previous_cell and cell ~= previous_cell and row == previous_row and "\t" or "\n"
		end
		parts[#parts + 1] = part
	end
	return table.concat(parts)
end

-- Search and navigation ----------------------------------------------------------------------------------------------------------

-- Searching this many text blocks takes a few milliseconds even if they have many matches.
local TEXT_BLOCKS_PER_STEP = 64

-- Starts a new search. "" ends the search. After the document changes, the search starts again by itself.
function ViewedDocument:set_search_text(search_text, ignores_case)
	--: is(search_text, String); is(ignores_case, Boolean)
	--: returns()
	local matches_by_text_block = {}
	--: is(matches_by_text_block, Map(Number, List(SearchMatch)))
	self.search_text, self.ignores_case, self.search_matches, self.matches_by_text_block, self.searched_text_block_count = search_text, ignores_case, {}, matches_by_text_block, 0
	record_new_version(self)
end

-- Searches the next TEXT_BLOCKS_PER_STEP text blocks, as searching a whole book can take longer than a frame. Returns whether the search is
-- complete.
function ViewedDocument:continue_search()
	--: returns(Boolean)
	local text_blocks, blocks, text_block_index_by_block = update_layout(self).page_boxes.text_blocks, {}, {}
	--: is(blocks, List(documents.DocumentBlock)); is(text_block_index_by_block, Map(documents.TextBlock, Number))
	if self.search_text == "" or self.searched_text_block_count >= #text_blocks then return true end
	local last_index, previous_match_count = min(self.searched_text_block_count + TEXT_BLOCKS_PER_STEP, #text_blocks), #self.search_matches
	for text_block_index = self.searched_text_block_count + 1, last_index do
		local block = { discriminator = "paragraph", text = get_text(self, text_block_index), marks = {} }
		--: is(block, documents.ParagraphBlock)
		blocks[#blocks + 1], text_block_index_by_block[block] = block, text_block_index
	end
	for _, text_range in ipairs(documents.list_matching_passages(blocks, self.search_text, self.ignores_case)) do
		local text_block_index = text_block_index_by_block[text_range.block] or 0
		local match, text_block_matches = { text_block_index = text_block_index, start_byte = text_range.start_byte, end_byte = text_range.end_byte }, self.matches_by_text_block[text_block_index] or {}
		--: is(match, SearchMatch)
		self.search_matches[#self.search_matches + 1], text_block_matches[#text_block_matches + 1], self.matches_by_text_block[text_block_index] = match, match, text_block_matches
	end
	self.searched_text_block_count = last_index
	if #self.search_matches > previous_match_count or last_index == #text_blocks then record_new_version(self) end
	return last_index == #text_blocks
end

-- On each side of the match.
local MATCH_CONTEXT_BYTES = 40

-- Returns the match with the words around it.
function ViewedDocument:get_match_context(match_index)
	--: is(match_index, Number)
	--: returns(String)
	local match = self.search_matches[match_index]
	if not match then return "" end
	local text = get_text(self, match.text_block_index)
	local start_byte, end_byte = match.start_byte, match.end_byte
	if start_byte <= MATCH_CONTEXT_BYTES then start_byte = 0 else start_byte = (text:find("%s", start_byte - MATCH_CONTEXT_BYTES + 1) or start_byte + 1) - 1 end
	start_byte = min(start_byte, match.start_byte)
	if #text - end_byte <= MATCH_CONTEXT_BYTES then end_byte = #text else while end_byte > match.end_byte - 1 and end_byte < #text and end_byte < match.end_byte + MATCH_CONTEXT_BYTES and text:find("%s", end_byte + 1) do
		local space_position = text:find("%s", end_byte + 1) or #text
		if space_position - 1 > match.end_byte + MATCH_CONTEXT_BYTES then break end
		end_byte = space_position
	end end
	return (get_readable_text(self, match.text_block_index, start_byte, end_byte, true):gsub("%s+", " "):gsub("^ ", ""):gsub(" $", ""))
end

-- Returns whether the search has already found a match that starts at the position or after it.
function ViewedDocument:has_match_from(position)
	--: is(position, TextBlockPosition)
	--: returns(Boolean)
	local last_match = self.search_matches[#self.search_matches]
	return last_match ~= nil and (last_match.text_block_index > position.text_block_index or last_match.text_block_index == position.text_block_index and last_match.start_byte >= position.byte_offset)
end

-- Returns the index of the first match that starts at the position or after it, or #search_matches + 1.
local function find_match_index_from(self, position)
	--: is(self, ViewedDocument); is(position, TextBlockPosition)
	--: returns(Number)
	local low, high = 1, #self.search_matches + 1
	while low < high do
		local middle = floor((low + high) / 2)
		local match = self.search_matches[middle]
		if match and (match.text_block_index < position.text_block_index or match.text_block_index == position.text_block_index and match.start_byte < position.byte_offset) then low = middle + 1 else high = middle end
	end
	return low
end

function ViewedDocument:get_selection_start()
	--: returns(Optional(TextBlockPosition))
	local anchor, focus = self.selection_anchor, self.selection_focus
	if not anchor or not focus then return nil end
	return (order_positions(anchor, focus))
end

local function get_selected_match_index(self)
	--: is(self, ViewedDocument)
	--: returns(Optional(Number))
	local selection_start, selection_end = self.selection_anchor, self.selection_focus
	if not selection_start or not selection_end then return nil end
	selection_start, selection_end = order_positions(selection_start, selection_end)
	local match_index = find_match_index_from(self, selection_start)
	local match = self.search_matches[match_index]
	return match and match.text_block_index == selection_start.text_block_index and match.start_byte == selection_start.byte_offset and selection_end.text_block_index == match.text_block_index and selection_end.byte_offset == match.end_byte and match_index or nil
end

-- Returns the number of matches found so far, the index of the selected match, and whether the search is complete.
function ViewedDocument:get_search_state()
	--: returns(Number, Optional(Number), Boolean)
	self.changes:record_read("")
	self.changes:record_read("selection")
	return #self.search_matches, get_selected_match_index(self), self.search_text == "" or self.searched_text_block_count >= #update_layout(self).page_boxes.text_blocks
end

function ViewedDocument:find_leaf_key_of_text_block(text_block_index)
	--: is(text_block_index, Number)
	--: returns(Optional(String))
	local layout_state = update_layout(self)
	for i, leaf in ipairs(layout_state.flow.leaves) do if text_block_index >= leaf.first_text_block_index and text_block_index <= leaf.last_text_block_index then return layout_state.leaf_keys[i] end end
	return nil
end

function ViewedDocument:has_text(key)
	--: is(key, String)
	--: returns(Boolean)
	local layout_state = update_layout(self)
	local leaf = layout_state.flow.leaves[layout_state.leaf_index_by_key[key] or 0]
	return leaf ~= nil and leaf.last_text_block_index >= leaf.first_text_block_index
end

local function find_placed_text(self, text_block_index)
	--: is(self, ViewedDocument); is(text_block_index, Number)
	--: returns(Optional(PlacedText))
	local key = self:find_leaf_key_of_text_block(text_block_index)
	local leaf_layout = key and self:get_leaf_layout(key)
	if not leaf_layout then return nil end
	local placed_texts = {}
	--: is(placed_texts, List(PlacedText))
	collect_placed_texts(leaf_layout.fragment, 0, leaf_layout.space_above, placed_texts, false)
	for _, placed_text in ipairs(placed_texts) do if placed_text.text_block_index == text_block_index then return placed_text end end
	return nil
end

-- "before", "after": by one grapheme cluster. "above", "below": by one line. "first", "last": the start or end of the line.
--: Direction = OneOf("before", "after", "above", "below", "first", "last")
-- Returns nil at the end of the document.
function ViewedDocument:find_adjacent_position(position, direction)
	--: is(position, TextBlockPosition); is(direction, Direction)
	--: returns(Optional(TextBlockPosition))
	local text_block_count = #update_layout(self).page_boxes.text_blocks
	local text = get_text(self, position.text_block_index)
	if direction == "before" or direction == "after" then
		local code_points, offsets = utf8.decode_lossy(text)
		local cluster_boundaries, previous_byte = segmentation.find_grapheme_cluster_boundaries(code_points), 0
		for i in ipairs(code_points) do
			local next_byte = offsets[i + 1] or #text
			if cluster_boundaries[i] then
				if direction == "after" and next_byte > position.byte_offset then return { text_block_index = position.text_block_index, byte_offset = next_byte } end
				if direction == "before" and next_byte >= position.byte_offset and previous_byte < position.byte_offset then return { text_block_index = position.text_block_index, byte_offset = previous_byte } end
				previous_byte = next_byte
			end
		end
		local adjacent_index = position.text_block_index + (direction == "after" and 1 or -1)
		if adjacent_index < 1 or adjacent_index > text_block_count then return nil end
		return { text_block_index = adjacent_index, byte_offset = direction == "after" and 0 or #get_text(self, adjacent_index) }
	end
	local placed_text = find_placed_text(self, position.text_block_index)
	local lines = placed_text and placed_text.inline_layout.lines
	if not placed_text or not lines then return nil end
	local line_index = 1
	for i, line in ipairs(lines) do if line.start_byte <= position.byte_offset then line_index = i end end
	local line = lines[line_index]
	if not line then return nil end
	if direction == "first" then return { text_block_index = position.text_block_index, byte_offset = line.start_byte } elseif direction == "last" then return { text_block_index = position.text_block_index, byte_offset = line.end_byte } end
	local rectangles = inline_formatting.get_range_rectangles(placed_text.inline_layout, max(line.start_byte, min(position.byte_offset, line.end_byte - 1)), max(line.start_byte, min(position.byte_offset, line.end_byte - 1)) + 1)
	local rectangle = rectangles[1]
	local x = rectangle and placed_text.x + (position.byte_offset >= line.end_byte and rectangle.x + rectangle.width or rectangle.x) or placed_text.x
	local next_line = lines[line_index + (direction == "below" and 1 or -1)]
	if next_line then return { text_block_index = position.text_block_index, byte_offset = inline_formatting.find_byte_at_point(placed_text.inline_layout, x - placed_text.x, next_line.top + next_line.height / 2) } end
	local adjacent_index = position.text_block_index + (direction == "below" and 1 or -1)
	local adjacent_text = adjacent_index >= 1 and adjacent_index <= text_block_count and find_placed_text(self, adjacent_index) or nil
	if not adjacent_text then return nil end
	local adjacent_line = adjacent_text.inline_layout.lines[direction == "below" and 1 or #adjacent_text.inline_layout.lines]
	return { text_block_index = adjacent_index, byte_offset = adjacent_line and inline_formatting.find_byte_at_point(adjacent_text.inline_layout, x - adjacent_text.x, adjacent_line.top + adjacent_line.height / 2) or 0 }
end

-- Selects a match and returns the key of its leaf, or nil if there are no matches. Continues at the other end of the document.
-- offset: 1 selects the next match, -1 the previous one, and 0 the first match from start_position on.
-- start_position: where the search starts if nothing is selected. Without it, the start of the document.
function ViewedDocument:select_match(offset, start_position)
	--: is(offset, Number); is(start_position, Optional(TextBlockPosition))
	--: returns(Optional(String))
	local match_count, anchor, focus = #self.search_matches, self.selection_anchor, self.selection_focus
	if match_count == 0 then return nil end
	if anchor and focus and (offset ~= 0 or not start_position) then start_position = (order_positions(anchor, focus)) end
	local match_index = get_selected_match_index(self)
	if match_index and offset ~= 0 then match_index = match_index + offset
	else
		match_index = find_match_index_from(self, start_position or { text_block_index = 1, byte_offset = 0 })
		if offset > 0 then match_index = match_index + offset - 1 else match_index = match_index + offset end
	end
	local match = self.search_matches[(match_index - 1) % match_count + 1]
	if not match then return nil end
	self:set_selection({ text_block_index = match.text_block_index, byte_offset = match.start_byte }, { text_block_index = match.text_block_index, byte_offset = match.end_byte })
	return self:find_leaf_key_of_text_block(match.text_block_index)
end

-- Returns the key of the leaf that the element with this id is in, or of the next leaf if the element has no content.
function ViewedDocument:find_leaf_key_of_element_id(element_id)
	--: is(element_id, String)
	--: returns(Optional(String))
	local target = nil
	--: is(target, Optional(Element))
	for _, element in ipairs(dom_tree.list_descendant_elements(self.page.root)) do if not target and (element.attributes.id == element_id or element.name == "a" and element.attributes.name == element_id) then target = element end end
	if not target then return nil end
	local layout_state = update_layout(self)
	local document_order, last_leaf_index = {}, 0
	--: is(document_order, Map(Element, Number))
	for i, element in ipairs(dom_tree.list_descendant_elements(self.page.root)) do document_order[element] = i end
	local target_order = document_order[target] or 0
	for i, leaf in ipairs(layout_state.flow.leaves) do
		local last_order = leaf.element and document_order[leaf.element] or 0
		for text_block_index = leaf.first_text_block_index, leaf.last_text_block_index do
			local text_block = layout_state.page_boxes.text_blocks[text_block_index]
			for _, item in ipairs(text_block and text_block.content.items or {}) do
				local element = nil
				--: is(element, Optional(Element))
				if item.discriminator == "text" then element = item.element elseif item.discriminator == "box_start" then element = item.element elseif item.discriminator == "atomic_inline" then element = item.element else end
				last_order = max(last_order, element and document_order[element] or 0)
			end
		end
		if last_order >= target_order then return layout_state.leaf_keys[i] end
		last_leaf_index = i
	end
	return layout_state.leaf_keys[last_leaf_index]
end

-- Returns the headings that have an id, in the order of the page.
function ViewedDocument:list_headings()
	--: returns(List(Heading))
	local headings = {} --: is(headings, List(Heading))
	for _, element in ipairs(dom_tree.list_descendant_elements(self.page.root)) do
		local level, id = element.name:match("^h([1-6])$"), element.attributes.id
		if level and id then headings[#headings + 1] = { level = tonumber(level) or 1, text = inline_formatting.remove_control_characters(dom_tree.get_text_content(element)), id = id } end
	end
	return headings
end

-- Returns the document's block that this leaf shows, or the next one after it that has text. Returns nil for a PageSource.
function ViewedDocument:find_document_block(key)
	--: is(key, String)
	--: returns(Optional(documents.TextBlock))
	local layout_state = update_layout(self)
	for i = layout_state.leaf_index_by_key[key] or 1, #layout_state.flow.leaves do
		local leaf = layout_state.flow.leaves[i]
		local first_text_block = leaf and layout_state.page_boxes.text_blocks[leaf.first_text_block_index]
		local ancestor = leaf and (leaf.element or first_text_block and leaf.last_text_block_index >= leaf.first_text_block_index and first_text_block.box.element) or nil
		while ancestor do
			local block = self.blocks_by_element[ancestor]
			if block and (block.discriminator == "paragraph" or block.discriminator == "heading" or block.discriminator == "code") then return block else end
			ancestor = ancestor.parent
		end
	end
	return nil
end

-- Follows a link, or expands or collapses a <details>. If the link leads to a place in the document, returns the key of the leaf to scroll
-- to.
function ViewedDocument:activate(activatable)
	--: is(activatable, Activatable)
	--: returns(Optional(String))
	local url = activatable.url
	if not url then
		local details = activatable.element.parent
		if details then
			self.is_expanded_by_details[details] = not activatable.is_expanded
			-- For selectors such as details[open], and the list marker of the summary.
			details.attributes.open = not activatable.is_expanded and "" or nil
			self.previous_leaf_keys, self.layout_state, self.leaf_layouts = update_layout(self).leaf_keys, nil, {}
			-- The text blocks have other indexes now.
			self:set_search_text(self.search_text, self.ignores_case)
		end
		return nil
	end
	url = url:match("^%s*(.-)%s*$") or ""
	if url:sub(1, 1) == "#" then
		-- The HTML standard looks for the fragment as it's written, and then for the decoded one ("find a potential indicated element").
		local leaf_key = self:find_leaf_key_of_element_id(url:sub(2)) or self:find_leaf_key_of_element_id((percent_encoding.decode(url:sub(2))))
		-- The elements can be part of a larger page, which contains the target.
		if not leaf_key and self.source and self.source.discriminator == "tree" then self.options.open_link(url) end
		return leaf_key
	end
	-- Browsers ignore tabs and line breaks in a scheme, so a URL that contains one isn't what it seems to be.
	local scheme = url:gsub("%c", ""):match("^([%a][%w+.-]*):")
	scheme = scheme and scheme:lower()
	if url ~= "" and not url:find("%c") and (not scheme or scheme == "http" or scheme == "https" or scheme == "mailto") then self.options.open_link(url) end
	return nil
end

-- Unsupported features and export ------------------------------------------------------------------------------------------------

function ViewedDocument:find_unsupported_features()
	--: returns(unsupported_features.Report)
	self.changes:record_read("")
	local known_report = self.report
	if not known_report then
		known_report = unsupported_features.find(self.page, self.style_sheets, { environment = get_media_environment(self), checks_all_widths = true, checks_both_color_schemes = true })
		self.report = known_report
	end
	return known_report
end

-- Returns a line for people about what looks different from what the page's author intended, or nil if nothing does.
function ViewedDocument:describe_unsupported_features()
	--: returns(Optional(String))
	return unsupported_features.summarize(self:find_unsupported_features())
end

-- Returns the resources that the page asks for and that aren't loaded.
function ViewedDocument:list_unloaded_resources()
	--: returns(List(unsupported_features.RequestedResource))
	local unloaded_resources = {}
	--: is(unloaded_resources, List(unsupported_features.RequestedResource))
	for _, resource in ipairs(self:find_unsupported_features().requested_resources) do
		local loaded_image = self.loaded_images[resource.url]
		local is_loaded = resource.resource_type == "image" and loaded_image ~= nil and loaded_image.image ~= nil or resource.resource_type == "style" and self.loaded_style_sheets[resource.url] ~= nil
		if not is_loaded then unloaded_resources[#unloaded_resources + 1] = resource end
	end
	return unloaded_resources
end

local IMAGE_TYPES_BY_SIGNATURE = { ["\137PNG"] = "png", ["\255\216\255"] = "jpeg", ["GIF8"] = "gif", ["RIFF"] = "webp", ["BM"] = "bmp" }
--: is(IMAGE_TYPES_BY_SIGNATURE, Map(String, String))
-- Returns a data: URL, or nil if the bytes are none of these image types. In particular, SVG isn't passed to a browser, as it could load
-- more resources.
local function create_image_data_url(bytes)
	--: is(bytes, String)
	--: returns(Optional(String))
	for signature, image_type in pairs(IMAGE_TYPES_BY_SIGNATURE) do if bytes:sub(1, #signature) == signature then return "data:image/" .. image_type .. ";base64," .. hash.base64_from_bytes(bytes) end end
	if bytes:sub(5, 12) == "ftypavif" then return "data:image/avif;base64," .. hash.base64_from_bytes(bytes) end
	return nil
end

-- Returns a new tree of the whole document with its style sheets and images in it, for pages.sandboxed_iframe or a web engine.
function ViewedDocument:create_page()
	--: returns(dom_tree.Page)
	self.changes:record_read("")
	local page, source = { root = dom_tree.create_element("html", {}, -1), quirks_mode = "no" }, self.source
	--: is(page, dom_tree.Page)
	if source then
		if source.discriminator == "page" then page = html.parse_page(source.html) elseif source.discriminator == "tree" then page = source.create_dom_page() else page = source.document_page_converter.convert_document_to_page(source.document, source.document_page_options) end
	end
	local head = nil
	--: is(head, Optional(Element))
	for _, element in ipairs(dom_tree.list_descendant_elements(page.root)) do
		local attributes = element.attributes
		if element.name == "head" then head = head or element
		elseif element.name == "img" then
			get_image(self, element)
			local loaded_image = self.loaded_images[attributes.src or ""]
			local bytes = loaded_image and loaded_image.bytes
			local data_url = bytes and create_image_data_url(bytes)
			if data_url then attributes.src = data_url end
		elseif element.name == "link" then
			local text = self.loaded_style_sheets[attributes.href or ""]
			local parent = element.parent
			if text and parent then
				local style = dom_tree.create_element("style", { media = attributes.media or "all" }, -1)
				-- Without a "<", the text can't end the <style> element.
				dom_tree.append_child(style, dom_tree.create_text((text:gsub("<", "\\3c "))))
				dom_tree.insert_before(parent, style, element)
				dom_tree.remove_node(element)
			end
		end
	end
	if self.document_style_sheet ~= "" and head then
		local style = dom_tree.create_element("style", {}, -1)
		dom_tree.append_child(style, dom_tree.create_text(self.document_style_sheet))
		dom_tree.append_child(head, style)
	end
	return page
end

M.ViewedDocument = ViewedDocument

M.SyntaxHighlighting = SyntaxHighlighting
return M
