-- The view "Sound connections" (pdog.viewers.sound_connections): its address, the line in `begins` that hands out what gives and takes sound, the action that opens it, and
-- what its Way gets of this computer.
--
--   sound_connections.places({ open, saving, state, log }, event_loop, sound_graph, sound_connection_view_options) -> { begins, tools, listed }, as pdog.startup.lists has them. open(at, title): shows what is at an address.
--     saving: files.save_queue's, and state: the folder of the app's state, where the remembered connections are kept (KEPT)
--     listed: nil without a sound server. Else listing(): the same things as a list (pdog.sound_stream_list), which pdog.startup.lists gives an address
--   sound_connections.AT: the address of the view
--   sound_connections.create_viewer_options(desktop_icon_files, read_image, list_desktop_windows) -> the options of the Way: the icons of programs, what their desktop entries call them, and the windows of all programs
--
-- The graph is linux.system's sound_graph: the user's PipeWire server, with what its session manager lets this user connect. A system without one has the view too, which
-- then says that it can't show anything.
-- The connections that a person made in the view are remembered from the start on, with or without a window (audio_io.reconnecting_connection_store): its keeper follows the graph
-- only while something is remembered, so the server isn't looked for before that.
-- Windows are what sway or Hyprland tell every program of the session: titles, process numbers and application ids.
local image_readers = require("image.image_reader")
local media_sources = require("video.media_source")
local other_windows = require("wayland.other_windows")
local sound_graphs = require("audio_io.sound_graph")
local connection_store = require("audio_io.connection_store")
local icon_files = require("applications.icon_files")
local programs = require("pdog.program")
local savings = require("files.save_queue")
local json = require("web.json")
local results = require("results")
local sound_rows = require("pdog.sound_rows")
local view = require("pdog.viewers.sound_connections")
local values = require("web.json_validation")

local M = {}

--: local Json = json.Json
--: local Identity = connection_store.EndpointIdentity
--: local Remembered = connection_store.SavedConnection

local AT = "sound_connections"
M.AT = AT
-- Pixels: as large as a tile shows an icon on a screen of twice the density.
local ICON = 64
-- The file in the state folder: { "remembered": [ { "from": Identity, "to": Identity } ] }, an Identity as audio_io.reconnecting_connection_store has it.
local KEPT = "sound_connections.json"
-- What the app itself is called there (its app_id, pdog.startup.main), and was before its name changed.
local OWN, EARLIER_OWN = "pdog", "^everything$"


local function identity_out(one)
	--: is(one, Identity)
	--: returns(Json)
	local fields = { gives = one.is_source, kind = one.endpoint_type, application = one.identifier } --: is(fields, Map(String, Json))
	if one.required_stream_description then fields.about = one.required_stream_description end
	if one.executable_name then fields.program_file = one.executable_name end
	if one.icon_name then fields.icon_name = one.icon_name end
	if one.last_stream_description then fields.said = one.last_stream_description end
	return { discriminator = "object", fields = fields }
end
local function identity_in(value)
	--: is(value, Optional(Json))
	--: returns(Identity)
	local f = values.expect_fields(value)
	local function text(given)
		--: is(given, Optional(Json))
		--: returns(Optional(String))
		return type(given) == "string" and given or nil
	end
	return { is_source = values.expect_boolean(f.gives), endpoint_type = values.expect_text(f.kind), identifier = values.expect_text(f.application):gsub(EARLIER_OWN, OWN), required_stream_description = text(f.about), executable_name = text(f.program_file), icon_name = text(f.icon_name), last_stream_description = text(f.said) }
end
-- What the keeper reads and writes. A file that can't be read is nothing remembered, and it's replaced by the next write.
local function kept(saving, path, log)
	--: is(saving, savings.SaveQueue); is(path, String); is(log, Function({ String }, {}))
	--: returns(Function({}, { List(Remembered) }), Function({ List(Remembered) }, {}))
	return function()
		local all = {} --: is(all, List(Remembered))
		local text = saving.read(path)
		local read = text and json.parse_surrogateescape(text)
		pcall(function()
			for _, one in ipairs(values.expect_items(values.expect_fields(read).remembered)) do
				pcall(function()
					local f = values.expect_fields(one)
					all[#all + 1] = { source = identity_in(f.from), destination = identity_in(f.to) }
				end)
			end
		end)
		return all
	end, function(all)
		--: is(all, List(Remembered))
		local items = {} --: is(items, List(Json))
		for i, one in ipairs(all) do items[i] = { discriminator = "object", fields = { from = identity_out(one.source), to = identity_out(one.destination) } } end
		saving.replace(path, json.serialize_surrogateescape({ discriminator = "object", fields = { remembered = { discriminator = "list", items = items } } }), function(ok, why)
			if not ok then log("Can't save the remembered sound connections: " .. (why or "unknown")) end
		end)
	end
end

--: Sounds = { listing = Function({}, { sound_rows.Listing }) }
--: Options = { open = Function({ String, String }, {}), saving = savings.SaveQueue, state = String, log = Function({ String }, {}) }
--: is_data_type(Options)

local function create_sound_connection_roots(o, event_loop, sound_graph, sound_connection_view_options)
	--: is(o, Options); is(event_loop, results.EventLoop); is(sound_graph, Optional(sound_graphs.SoundGraph)); is(sound_connection_view_options, view.Options)
	local tools = event_loop
	local graph = sound_graph
	local read, write = kept(o.saving, o.state .. "/" .. KEPT, o.log)
	local keeper = graph and require("audio_io.reconnecting_connection_store").create_connection_store({ graph = graph, event_loop = tools, read_saved_connections = read, save_connections = write })
	if not keeper then
		-- Without a sound server: a keeper of a graph that can't be looked at, so that the view opens and says so.
		local function refuse(told) return results.deliver_later(tools, told, results.failed("PipeWire is required")) end
		local function refuse_change(_, told) return refuse(told) end
		local function follow()
			--: returns(results.Operation)
			return { cancel = function() end }
		end
		keeper = { graph = { read_graph = refuse, subscribe_to_changes = follow, connect = refuse_change, disconnect = refuse_change, create_level_meter = nil }, read_connections = refuse, subscribe_to_changes = follow, remember_connection = refuse_change, add_connection = refuse_change, forget_connection = refuse_change } --: is(keeper, connection_store.ConnectionStore)
	end
	local listing = nil --: is(listing, Optional(sound_rows.Listing))
	local listed = graph and { listing = function()
		local told = sound_connection_view_options
		local all = listing or require("pdog.sound_stream_list").listing({ tools = tools, graph = graph, windows = told.windows, called = told.called })
		listing = all
		return all
	end } or nil --: is(listed, Optional(Sounds))
	local kept_by = keeper
	local tool = { id = "sound_connections", run = function() o.open(AT, "Sound connections") end } --: is(tool, programs.General)
	return { listed = listed, begins = { [AT] = function(side) return require("audio_io.connection_store_codec").ConnectionStore(side).write(kept_by, AT) end },
		tools = { tool } }
end

function M.create_viewer_options(desktop_icon_files, read_image, list_desktop_windows)
	--: is(desktop_icon_files, icon_files.Icons)
	--: is(read_image, Function({ media_sources.MediaSource, image_readers.ImageReadOptions, image_readers.ImageReadCallback }, { image_readers.Request }))
	--: is(list_desktop_windows, Optional(Function({ Function({ Optional(List(other_windows.WindowIdentity)) }, {}) }, {})))
	--: returns(view.Options)
	local codec = require("web.codec")
	local sound_graph_codec, connection_store_codec = require("audio_io.sound_graph_codec"), require("audio_io.connection_store_codec")
	local endpoint = codec.DATA_ONLY_ENDPOINT
	local sound_connection_json_codecs = { sound_graph_json_codec = sound_graph_codec.Graph(endpoint), measured_peak_levels_json_codec = sound_graph_codec.LevelsMeasured(endpoint), endpoint_keys_json_codec = sound_graph_codec.EndpointKeys(endpoint),
		connection_keys_json_codec = sound_graph_codec.ConnectionKeys(endpoint), stored_connections_json_codec = connection_store_codec.StoredConnections(endpoint), saved_connection_json_codec = connection_store_codec.SavedConnection(endpoint), remembered_connection_json_codec = connection_store_codec.RememberedConnection(endpoint),
		sound_endpoint_json_codec = sound_graph_codec.SoundEndpoint(endpoint), sound_connection_json_codec = sound_graph_codec.Connection(endpoint), peak_level_json_codec = sound_graph_codec.PeakLevel(endpoint), matched_connection_json_codec = connection_store_codec.MatchedConnection(endpoint) }
	--: is(sound_connection_json_codecs, view.SoundConnectionJsonCodecs)
	local options = { sound_connection_json_codecs = sound_connection_json_codecs, icon = function(names, told)
		local path = desktop_icon_files.find_icon_path(names)
		if not path then return told(nil) end
		read_image({ path = path }, { max_output_size = { width = ICON, height = ICON } }, function(image) told(image) end)
	end, windows = list_desktop_windows or function(told) told(nil) end, called = function(names) return desktop_icon_files.entry_name(names.ids) end } --: is(options, view.Options)
	return options
end

M.places = create_sound_connection_roots
return M
