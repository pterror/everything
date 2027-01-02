-- The types of what the program of a page (browser_client.program) gets from page/, where it's written in JavaScript. No code.
local color_dialog = require("browser_client.color_dialog")
local asking = require("browser_client.resource_requests")
local bindings = require("ui.input_bindings")
local browsers = require("web.browser")
local colorers = require("writing.syntax_highlighter")
local containing_folders = require("pdog.find_item_containing_folder")
local full_bar_value_trackers = require("pdog.full_bar_value_tracker")
local controls = require("ui.control")
local documents = require("ui.window_renderer")
local markup = require("ui.markup")
local document_way = require("pdog.viewers.document")
local dragged_items = require("pdog.dragged_items")
--: local page_settings_module = require("browser_client.browser_appearance")
--: local settings_viewers = require("pdog.viewers.settings")
local elements = require("ui.elements")
local fields = require("ui.text_field")
local files = require("files.file")
local markings = require("ui.marking_menu")
local opening_fonts = require("browser_client.opening_fonts")
local pictures = require("browser_client.remote_images")
local picture = require("pdog.viewers.image")
local pixel_images = require("draw.pixel_image")
local presentations = require("pdog.presentation")
local rendered_texts = require("pdog.rendered_texts")
local results = require("results")
local filling_css = require("ui.object_fit_css")
local seens = require("pdog.theme")
local showing = require("browser_client.dom_renderer")
local surfaces = require("browser_client.canvas_document")
local text_colors = require("pdog.text_colors")
local text_helping = require("pdog.text_helping")
local thing = require("pdog.resource")
local thing_windows = require("pdog.resource_window")
local things = require("ui.page_description")
local ways = require("pdog.viewer")
local described = require("web.type_descriptions")

--: local Own = thing_windows.ResourceWindow
--: local Thing = thing.Resource
--: Above = { name = String, to = String }
-- For what is shown in a part of the window `owner`: `inside` has its place there. close(): closes that window.
--: Docked = { owner = String, inside = browsers.HTMLElement, close = Function({}, {}) }
--: is_data_type(Docked)
-- Shown: name(named): what the next window that is opened is called, also one that takes another's place in its window (its id stays the window's then). owner_of(node): the id of the window that this element is in, or nil
--: Named = { docked = Optional(Docked), id = String, above = Function({}, { List(Above) }), takes_files = Boolean }
--: is_data_type(Named)
-- tabs_above(): whether the tab strip is above the rest of the bar, and not between it and what the window shows.
--: Shared = { tabs_above = Function({}, { Boolean }), activated = Function({ Optional(String) }, {}), log = Function({ String }, {}), bindings = bindings.BindingIndex }
--: is_data_type(Shared)
--: Shown = { colors = color_dialog.Dialogs, own = presentations.Presentation, activate = Function({ String }, {}), active = Function({}, { Optional(String) }), is_single = Function({}, { Boolean }), name = Function({ Named }, {}), owner_of = Function({ browsers.Element }, { Optional(String) }) }
--: is_data_type(Shown)
-- One of the two ranges can be empty. Lines are counted from 0, and `to` isn't included.
--: Region = { from_before = Number, to_before = Number, from_after = Number, to_after = Number }
--: Difference = { before = List(String), after = List(String), regions = List(Region) }
-- What browser_client.presentation needs. formatted_text_converter: creates the nodes for the formatted texts of pages. native: for browser_client.dom_renderer. document_in: what a view has under that name, as browser_client.dom_renderer takes it. addressed: the same pictures; those of a page have an address. difference: what was changed in a text, if that is to be shown. read_only: the text of a field that can't be changed. is_text: whether that is a field for text.
-- show_line: selects that line of a textarea, counted from 1.
--: Bridge = { formatted_text_converter = markup.CreateFormattedTextNodes, picture_of = Function({ String, Number, Number }, { pixel_images.PixelImage }), native = showing.Native, addressed = Function({ Function({ String }, { Optional(pixel_images.PixelImage) }) }, { filling_css.GetPictureResource }), document_in = Function({ ways.View, String }, { Optional(surfaces.Surface) }),
--:   difference = Function({ fields.Field }, { Optional(Difference) }), read_only = Function({ things.FieldElement }, { things.TextElement }), is_read_only = Function({ Optional(browsers.EventTarget) }, { Boolean }), is_text = Function({ Optional(browsers.EventTarget) }, { Boolean }), show_line = Function({ browsers.HTMLElement, Number }, {}) }
-- language_of(name): what `color` calls the language that the text of a document calls so. picture_at(from, address, told): the file that a picture in the thing at `from` has as its address, or nil. file_at(at, told): the file of the thing there, or nil. file_of(part): of a thing that is one
--: FileAt = Function({ String, Function({ Optional(files.File) }, {}) }, {})
--: DocumentOptions = { documents = Function({ Function({ rendered_texts.RenderedTexts }, {}) }, {}), syntax_highlighter = colorers.SyntaxHighlighter, language_of = Function({ String }, { Optional(String) }), pictures = pictures.Pictures, picture_at = Function({ String, String, Function({ Optional(files.File) }, {}) }, {}), file_at = FileAt, file_of = Function({ Thing }, { files.File }) }
--: is_data_type(DocumentOptions)
--: Helping = { name = String, wants = Function({}, { seens.TextAssistanceSettings }), colors = Function({}, { markings.ControlColors }), ask = Function({ Function({ text_helping.TextHelping }, { results.Operation }) }, { results.Operation }) }
--: is_data_type(Helping)
-- canvas_shown(is, wants, put): a document that is a canvas, which browser_client.canvas_document puts there: put(canvas) then, and wants(w, h) when it has this size in device pixels. put_there(put): a document that is a <div>, for elements: put(node) then. picture_at(address, w, h): a picture as the page has them. image_of(address, told): told(that of a data: URL, later), or told(nil) if the browser can't show it. let_go(picture): nobody shows it any more.
-- bytes, is_old_wanted: for browser_client.resource_requests.
--: Color = Function({ text_colors.TextAnalysisRequest, results.ResultCallback(text_colors.Colors) }, { results.Operation })
--: local PictureAt = Function({ String, Number, Number }, { pixel_images.PixelImage })
-- The page's only conversion of what browser_client.canvas_document shows into what ui.window_renderer.View has as a document: put(element) once it is there.
--: MakeElementDocumentView = Function({ Function({ browsers.HTMLElement }, {}) }, { documents.DocumentView })
-- The file at address() in a frame with the browser's PDF viewer. pdf_document_view: the content of its `document` element. reload_pdf_file(): after the file has changed
--: PdfFrame = { pdf_document_view = documents.DocumentView, reload_pdf_file = Function({}, {}) }
--: is_data_type(PdfFrame)
--: NewPdfFrame = Function({ Function({}, { String }) }, { PdfFrame })
--: extends(Parts, thing_windows.WindowReplacementsDependency); extends(Parts, containing_folders.FindItemContainingFolderDependency); extends(Parts, full_bar_value_trackers.FullBarValueTrackerConstructorDependency); extends(Parts, dragged_items.DraggedItemsDependency)
--: Parts = { create_settings_viewers = Function({ settings_viewers.SettingsViewerDependencies }, { List(ways.Viewer) }), create_page_settings = Function({ page_settings_module.PageSettingsDependencies }, { page_settings_module.PageSettings }), create_archive_viewer = Function({ String, ways.Viewer }, { ways.Viewer }), person_of = Function({ Function({}, { seens.Theme }) }, { elements.UserPreferences }), colorer = Function({ Color }, { colorers.SyntaxHighlighter }), picture_of = Function({ String, Number, Number }, { pixel_images.PixelImage }), bytes = asking.Bytes, is_old_wanted = Function({}, { Boolean }), bridge = Bridge,
--:   put_there = MakeElementDocumentView, canvas_shown = Function({ Function({}, { controls.ControlProperties }), Function({ Number, Number }, {}), Function({ browsers.HTMLCanvasElement }, {}) }, { documents.DocumentView }), picture_at = PictureAt, image_of = Function({ String, Function({ Optional(pixel_images.PixelImage) }, {}) }, {}), let_go = Function({ pixel_images.PixelImage }, {}), drawing_documents = Function({ DocumentOptions }, { document_way.Drawing }), new_pdf_viewer = Function({ described.TypeDescriptions }, { ways.Viewer }), window_replacements = thing_windows.WindowReplacements, find_item_containing_folder = containing_folders.FindItemContainingFolder, create_full_bar_value_tracker = Function({ Function({}, { List(String) }), Function({ String, String }, { Optional(OneOf(String, Number)) }) }, { full_bar_value_trackers.FullBarValueTracker }), dragged_items = dragged_items.DraggedItems, font_specimen = opening_fonts.NewSpecimen, help_with = Function({ fields.Field, Helping }, {}) }

return {}
