-- What lua/pdog_tests/run.lua hands each test: lua/pdog_tests/support.lua says what is in it.
--
--   local support = ... --: is(support, handed.Support)
--: local wayland_connection = require("wayland.connection")
--: local premultiplied_source_over_blending = require("draw.premultiplied_source_over_blending")
--: local platform_interface = require("computer.platform_interface")
local c_harfbuzz = require("c.harfbuzz")
local c_sqlite = require("c.sqlite")
local controls = require("ui.control")
local fonts = require("text.fonts")
local glyphs = require("text.glyphs")
local harfbuzz = require("text.harfbuzz")
local inflate = require("inflate")
local keeping = require("ui.persistent_state")
local layouts = require("text.layout")
local keyboards = require("input.keyboard")
local libc = require("c.libc")
local memories = require("bind.memory")
local linux_files = require("linux.files")
local png = require("draw.png_decoder")
local idle_garbage_collection = require("computer.idle_garbage_collection")
local socket_event_loops = require("linux.socket_event_loop")
local descriptors = require("linux.descriptors")
local windows = require("window.window")
--: local pixel_row_blenders = require("draw.pixel_row_blender")

--: Request = { payload = String }
--: Size = { width = Number, height = Number, read_keymap = Optional(Function({ String }, { Optional(keyboards.Keyboard), Optional(String) })) }
--: is_data_type(Size)
--: Compositor = { waiting = Optional(Function({ Number }, { Boolean })), now = Number, surface = Number, open = Method({ Size }, { windows.Window }), event = Method({ Number, Number, String, Optional(List(String)) }, {}), id = Method({ String }, { Number }), find = Method({ String, Number }, { Optional(Request) }), frame = Method({}, {}), release = Method({}, {}), click_left_pointer_button = Method({}, {}), connect_without_window = Method({}, { wayland_connection.Connection }), add_server_object = Method({ Number, String }, {}), has_unreceived_events = Method({}, { Boolean }), is_connection_closed = Method({}, { Boolean }) }
--: is_data_type(Globals)
--: Globals = { globals = Map(String, Number), on_request = Optional(Function({ String, Number, Number, String }, {})) }
-- A new directory, which the test takes away itself.
--: Directory = { path = String, write = Function({ String, String }, {}), read = Function({ String }, { String }), remove = Function({}, {}) }
--: ComparedValue = OneOf(String, Number, Boolean)
--: Support = { root = String, BUNDLED = String, WEIGHTS = String, HARFBUZZ = String, SQLITE = String,
--:     test_font = Function({ String }, { String }), read = Function({ String }, { Optional(String) }),
--:     directory = Function({}, { Directory }), run = Function({ Number, Rest(String) }, { Boolean, String }),
--:     program = Function({ String, Rest(String) }, { String }),
--:     find_bun_and_browser_programs = Function({ String }, { String, String }), setting = Function({ String, Number }, { Number }),
--:     eq = Function({ Optional(ComparedValue), Optional(ComparedValue), Optional(String) }, {}), traceback = Function({ String }, { String }),
--:     memory = memories.Memory, libc = libc.Library, zlib = inflate.inflate, png = png.PngDecoder, glyphs = Function({ Optional(Number) }, { glyphs.GlyphImages }),
--:     style = Function({ Optional(Number) }, { layouts.TextStyle }),
--:     weighing = Function({ Number }, { layouts.LayoutFonts }), through_text = Function({ keeping.SavedUiState }, { keeping.SavedUiState }),
--:     connections = Function({ Function({ String }, {}) }, { socket_event_loops.SocketEventLoop, descriptors.DescriptorFunctions, Function({}, { socket_event_loops.Socket, socket_event_loops.Socket }) }),
--:     socket_pair = Function({}, { socket_event_loops.Socket, socket_event_loops.Socket }), compositor = { new = Function({ Globals }, { Compositor }) }, is_close_on_exec = Function({ Number }, { Boolean }),
--:     architecture = String, platform = String, clock = Function({}, { Number }), now_ms = Function({}, { Number }), files = linux_files.M,
--:     remove = Function({ Rest(String) }, {}), sqlite = c_sqlite.Library, harfbuzz = c_harfbuzz.Library, hb = harfbuzz.HarfBuzz,
--:     fonts = Function({ Optional(String), Optional(fonts.SystemFonts) }, { fonts.Fonts }),
--:     pixel_row_blender = pixel_row_blenders.PixelRowBlender, never_collecting_garbage_collection_scheduler = idle_garbage_collection.GarbageCollectionScheduler,
--:     create_text_list_item_source = Function({ List(String), Optional(Function({ String }, { String })) }, { controls.ItemSource }) }
--: extends(Support, pixel_row_blenders.PixelRowBlenderHolder)

return {}
