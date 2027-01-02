-- The SoundGraph of a PipeWire server, in PipeWire's native protocol (audio_io.pipewire_protocol).
--
-- It connects when it is first used and then keeps everything that the server reports, so read_graph() sends no request. After the connection is lost, it reconnects every RETRY_MS while there are subscribers, and otherwise with the next
-- call.
--
-- A connection between two endpoints consists of all links between the ports of the two nodes. Session managers (WirePlumber, pipewire-media-session) only manage links that they created: a connection that is made here stays when they relink
-- streams, but a link of theirs that is removed here can come back.
local libc = require("c.libc")
local memories = require("bind.memory")
local pipewire_protocol = require("audio_io.pipewire_protocol")
local pulse_peak_meters = require("audio_io.pulse_peak_meters")
local results = require("results")
local socket_event_loops = require("linux.socket_event_loop")
local sound_graph = require("audio_io.sound_graph")
local spa_pod = require("audio_io.spa_pod")

--: local EndpointType = sound_graph.EndpointType
-- connect(): returns a socket that is connected to the server, or nil and an error message.
-- watch, close_descriptor: as in audio_io.pipewire_protocol.
-- app_name: what the server shows to other programs.
-- subscribe_to_peak_levels: from audio_io.pulse_peak_meters. If it is nil, the graph has no create_level_meter.
--: Options = {
--:   connect = Function({}, { Optional(socket_event_loops.Socket), Optional(String) }),
--:   watch = Function({ libc.Descriptor, Optional(Function({}, {})), Optional(String) }, {}),
--:   memory = memories.Memory,
--:   close_descriptor = Function({ libc.Descriptor }, {}),
--:   event_loop = results.EventLoop,
--:   app_name = String,
--:   subscribe_to_peak_levels = Optional(Function({ List(pulse_peak_meters.MeterTarget), results.EventListener(List(sound_graph.PeakLevel)) }, { results.Operation })),
--: }
--: is_data_type(Options)
-- state: enum pw_node_state.
--: Node = {
--:   id = Number,
--:   serial = String,
--:   properties = Map(String, String),
--:   state = Number,
--: }
--: Port = {
--:   node_id = Number,
--:   is_output = Boolean,
--:   is_monitor = Boolean,
--:   channel_position = String,
--:   order = Number,
--: }
--: Link = {
--:   output_node_id = Number,
--:   output_port_id = Number,
--:   input_node_id = Number,
--:   input_port_id = Number,
--:   client_id = Optional(Number),
--: }
--: Client = {
--:   name = String,
--:   process_id = Optional(Number),
--: }
-- The server's objects by their global IDs, which are reused.
--: GraphObjects = {
--:   nodes = Map(Number, Node),
--:   ports = Map(Number, Port),
--:   links = Map(Number, Link),
--:   clients = Map(Number, Client),
--: }
--: PortPair = { output_port_id = Number, input_port_id = Number }
-- Which ports of a node an endpoint has.
--: NodeSide = OneOf("output", "input", "monitor")

local RETRY_MS, COALESCING_MS = 2000, 50
-- PW_NODE_STATE_RUNNING
local NODE_STATE_RUNNING = 3
-- Opcodes
local REGISTRY_METHODS = { bind = 1, destroy = 2 }
local REGISTRY_EVENTS = { global = 0, global_remove = 1 }
local NODE_INFO_EVENT = 0
-- PW_NODE_CHANGE_MASK_PROPS
local NODE_CHANGE_MASK_PROPERTIES = 8
local SESSION_MANAGERS = { WirePlumber = true, ["pipewire-media-session"] = true }
--: is(SESSION_MANAGERS, Set(String))

-- Returns nil for ports that aren't shown. Monitor ports belong to an output device. Those of a virtual microphone (a null sink with the class of a source) are what it provides. Those of a program's stream repeat its input and aren't shown.
local function find_side_of_port(node, port)
	--: is(node, Node); is(port, Port)
	--: returns(Optional(NodeSide))
	if not port.is_output then return "input" end
	if not port.is_monitor then return "output" end
	local media_class = node.properties["media.class"] or ""
	if media_class == "Audio/Sink" then return "monitor" end
	return media_class:find("^Audio/Source") and "output" or nil
end

-- Returns the types of the endpoints that the node has for its output, input and monitor side, nil for none.
local function find_endpoint_types(node, has_side)
	--: is(node, Node); is(has_side, Map(String, Boolean))
	--: returns(Optional(EndpointType), Optional(EndpointType), Optional(EndpointType))
	local media_class = node.properties["media.class"] or ""
	local output_type, input_type, monitor_type = nil, nil, nil --: is(output_type, Optional(EndpointType)); is(input_type, Optional(EndpointType)); is(monitor_type, Optional(EndpointType))
	if node.properties[pulse_peak_meters.PEAK_METER_PROPERTY] then
		if has_side.output then output_type = "internal" end
		if has_side.input then input_type = "internal" end
		return output_type, input_type, monitor_type
	end
	if media_class:find("^Video") or media_class:find("^Midi") then return output_type, input_type, monitor_type end
	local is_sink = media_class == "Audio/Sink"
	-- Everything else is a program's stream, or a JACK program, which has no class. A virtual microphone has an input, too, for the programs that play into it.
	local endpoint_type = media_class:find("^Audio/") and "device" or "program" --: is(endpoint_type, EndpointType)
	if has_side.output and not is_sink then output_type = endpoint_type end
	if has_side.input then input_type = endpoint_type end
	if has_side.monitor and is_sink then monitor_type = "monitor" end
	return output_type, input_type, monitor_type
end

local function format_endpoint_key(node, side)
	--: is(node, Node); is(side, NodeSide)
	--: returns(String)
	return node.serial .. " " .. side
end

return function(options)
	--: is(options, Options)
	--: returns(sound_graph.SoundGraph)
	local event_loop = options.event_loop
	local registry = { nodes = {}, ports = {}, links = {}, clients = {} } --: is(registry, GraphObjects)
	local connection, registry_object_id = nil, 0 --: is(connection, Optional(pipewire_protocol.Connection))
	local is_ready, connection_error_message, last_connect_ms = false, nil, nil --: is(connection_error_message, Optional(String)); is(last_connect_ms, Optional(Number))
	local ready_callbacks = {} --: is(ready_callbacks, List(Function({}, {})))
	local listeners = {} --: is(listeners, Set(results.EventListener(sound_graph.GraphChanged)))
	-- connection_generation: increases with each connection, so that callbacks of an earlier one are recognized.
	local was_ready_before, connection_generation = false, 0

	local function report_change()
		for listener in pairs(listeners) do listener.on_event({}) end
	end
	local function schedule_report()
		if is_ready then event_loop.schedule(report_change, event_loop.now_ms() + COALESCING_MS) end
	end

	local function create_node_event_callback(node)
		--: is(node, Node)
		--: returns(pipewire_protocol.EventCallback)
		return function(opcode, arguments)
			--: is(opcode, Number); is(arguments, spa_pod.Reader)
			if opcode ~= NODE_INFO_EVENT then return end
			arguments:skip_value() -- ID
			arguments:skip_value() -- maximum input ports
			arguments:skip_value() -- maximum output ports
			local change_mask = arguments:read_long()
			arguments:skip_value() -- input ports
			arguments:skip_value() -- output ports
			node.state = arguments:read_int()
			arguments:skip_value() -- error message
			if math.floor(change_mask / NODE_CHANGE_MASK_PROPERTIES) % 2 == 1 then
				for key, value in pairs(arguments:read_dictionary()) do node.properties[key] = value end
			end
			schedule_report()
		end
	end

	local function create_registry_event_callback(open_connection)
		--: is(open_connection, pipewire_protocol.Connection)
		--: returns(pipewire_protocol.EventCallback)
		return function(opcode, arguments)
			--: is(opcode, Number); is(arguments, spa_pod.Reader)
			if opcode == REGISTRY_EVENTS.global_remove then
				local id = arguments:read_int()
				registry.nodes[id], registry.ports[id], registry.links[id], registry.clients[id] = nil, nil, nil, nil
				return schedule_report()
			end
			if opcode ~= REGISTRY_EVENTS.global then return end
			local id = arguments:read_int()
			arguments:skip_value() -- permissions
			local interface_type = arguments:read_text() or ""
			arguments:skip_value() -- version
			local properties = arguments:read_dictionary()
			if interface_type == "PipeWire:Interface:Node" then
				local node = { id = id, serial = properties["object.serial"] or tostring(id), properties = properties, state = 0 } --: is(node, Node)
				registry.nodes[id] = node
				-- Only the node's own events have the media name, the process ID and the state.
				open_connection:call_method(registry_object_id, REGISTRY_METHODS.bind, { spa_pod.encode_int(id), spa_pod.encode_text(interface_type), spa_pod.encode_int(pipewire_protocol.INTERFACE_VERSION), spa_pod.encode_int(open_connection:allocate_object_id(create_node_event_callback(node), nil)) })
			elseif interface_type == "PipeWire:Interface:Port" then
				local node_id, format = tonumber(properties["node.id"]), properties["format.dsp"] or ""
				if node_id and format:find("audio", 1, true) then
					registry.ports[id] = { node_id = node_id, is_output = properties["port.direction"] == "out", is_monitor = properties["port.monitor"] == "true", channel_position = properties["audio.channel"] or "",
						order = tonumber(properties["port.id"]) or id }
				end
			elseif interface_type == "PipeWire:Interface:Link" then
				local output_node_id, output_port_id = tonumber(properties["link.output.node"]), tonumber(properties["link.output.port"])
				local input_node_id, input_port_id = tonumber(properties["link.input.node"]), tonumber(properties["link.input.port"])
				if output_node_id and output_port_id and input_node_id and input_port_id then
					registry.links[id] = { output_node_id = output_node_id, output_port_id = output_port_id, input_node_id = input_node_id, input_port_id = input_port_id, client_id = tonumber(properties["client.id"]) }
				end
			elseif interface_type == "PipeWire:Interface:Client" then
				registry.clients[id] = { name = properties["application.name"] or "", process_id = tonumber(properties["pipewire.sec.pid"]) }
			end
			schedule_report()
		end
	end

	local reconnect = function() end
	local function run_ready_callbacks()
		local callbacks = ready_callbacks
		ready_callbacks = {}
		for _, callback in ipairs(callbacks) do callback() end
	end
	local function on_disconnected(reason)
		--: is(reason, String)
		--: returns()
		connection, is_ready, connection_error_message, connection_generation = nil, false, reason, connection_generation + 1
		registry = { nodes = {}, ports = {}, links = {}, clients = {} }
		event_loop.schedule(report_change, nil)
		run_ready_callbacks()
		for listener in pairs(listeners) do listener.on_interrupted(reason) end
		if next(listeners) then event_loop.schedule(reconnect, event_loop.now_ms() + RETRY_MS) end
	end
	local function connect()
		if connection then return end
		last_connect_ms = event_loop.now_ms()
		local socket, error_message = options.connect()
		if not socket then return on_disconnected(error_message or "no PipeWire server found") end
		connection_generation = connection_generation + 1
		local own_generation = connection_generation
		local new_connection = pipewire_protocol.connect({ socket = socket, watch = options.watch, memory = options.memory, close_descriptor = options.close_descriptor, client_properties = { ["application.name"] = options.app_name }, on_disconnected = function(reason)
			if own_generation == connection_generation then on_disconnected(reason) end
		end })
		if new_connection.server_socket.is_sound_server_connection_ended() then return end
		connection, connection_error_message = new_connection, nil
		registry_object_id = new_connection:allocate_object_id(create_registry_event_callback(new_connection), nil)
		new_connection:call_method(pipewire_protocol.CORE_ID, pipewire_protocol.CORE_METHODS.get_registry, { spa_pod.encode_int(pipewire_protocol.INTERFACE_VERSION), spa_pod.encode_int(registry_object_id) })
		-- The first sync waits for all objects, and the second one for the nodes' own events, which were requested meanwhile.
		new_connection:sync(function() new_connection:sync(function()
			if own_generation ~= connection_generation then return end
			is_ready = true
			run_ready_callbacks()
			for listener in pairs(listeners) do listener.on_started({ can_have_missed_events = was_ready_before }) end
			was_ready_before = true
		end) end)
	end
	reconnect = function() if next(listeners) then connect() end end

	-- Calls on_ready with the connection once the server's objects are known, or on_error if there is no server.
	local function run_when_ready(on_error, on_ready)
		--: is(on_error, Function({ results.ErrorResult }, {})); is(on_ready, Function({ pipewire_protocol.Connection }, {}))
		--: returns(results.Operation)
		local is_canceled = false
		local function continue_when_ready()
			local open_connection = connection
			if is_canceled then return end
			if not open_connection or not is_ready then return on_error({ discriminator = "not now", error_message = connection_error_message or "no PipeWire server found", retry_after_ms = RETRY_MS }) end
			on_ready(open_connection)
		end
		if is_ready then event_loop.schedule(continue_when_ready, event_loop.now_ms()) else
			ready_callbacks[#ready_callbacks + 1] = continue_when_ready
			if not connection and (event_loop.now_ms() - (last_connect_ms or -RETRY_MS) >= RETRY_MS or not next(listeners)) then connect() elseif not connection then event_loop.schedule(run_ready_callbacks, event_loop.now_ms()) end
		end
		return { cancel = function() is_canceled = true end, subscribe_to_progress = nil }
	end

	-- In the order of the channels.
	local function list_port_ids(node, side)
		--: is(node, Node); is(side, NodeSide)
		--: returns(List(Number))
		local port_ids = {} --: is(port_ids, List(Number))
		for port_id, port in pairs(registry.ports) do
			if port.node_id == node.id and find_side_of_port(node, port) == side then port_ids[#port_ids + 1] = port_id end
		end
		table.sort(port_ids, function(id, other_id)
			local port, other_port = registry.ports[id], registry.ports[other_id]
			return (port and port.order or id) < (other_port and other_port.order or other_id)
		end)
		return port_ids
	end

	local function find_node_and_side(endpoint_key)
		--: is(endpoint_key, String)
		--: returns(Optional(Node), Optional(NodeSide))
		for _, node in pairs(registry.nodes) do
			if endpoint_key == format_endpoint_key(node, "output") then return node, "output" end
			if endpoint_key == format_endpoint_key(node, "input") then return node, "input" end
			if endpoint_key == format_endpoint_key(node, "monitor") then return node, "monitor" end
		end
		return nil, nil
	end

	local function list_endpoints()
		--: returns(List(sound_graph.SoundEndpoint))
		local endpoints = {} --: is(endpoints, List(sound_graph.SoundEndpoint))
		local sides_by_node_id = {} --: is(sides_by_node_id, Map(Number, Map(String, Boolean)))
		for _, port in pairs(registry.ports) do
			local sides, node = sides_by_node_id[port.node_id] or {}, registry.nodes[port.node_id]
			local side = node and find_side_of_port(node, port)
			if side then sides[side] = true end
			sides_by_node_id[port.node_id] = sides
		end
		for node_id, node in pairs(registry.nodes) do
			local properties = node.properties
			local output_type, input_type, monitor_type = find_endpoint_types(node, sides_by_node_id[node_id] or {})
			local client = registry.clients[tonumber(properties["client.id"]) or -1]
			-- PipeWire's PulseAudio server connects once per program, so the client's process is that server and not the program.
			local is_pulseaudio_client = properties["client.api"] == "pipewire-pulse"
			local function add(side, endpoint_type, opposite_endpoint_key)
				--: is(side, NodeSide); is(endpoint_type, Optional(EndpointType)); is(opposite_endpoint_key, Optional(String))
				--: returns()
				if not endpoint_type then return end
				local is_program = endpoint_type == "program"
				local name = is_program and properties["application.name"] or properties["node.description"] or properties["node.nick"] or properties["application.name"] or properties["node.name"] or ""
				local media_name = properties["media.name"]
				endpoints[#endpoints + 1] = { key = format_endpoint_key(node, side), is_source = side ~= "input", endpoint_type = endpoint_type, name = name, stream_description = media_name ~= name and media_name ~= "" and media_name or nil,
					icon_name = properties["application.icon-name"] or properties["application.icon_name"],
					process_id = tonumber(properties["application.process.id"]) or is_program and not is_pulseaudio_client and client and client.process_id or nil,
					app_id = is_program and (properties["pipewire.access.portal.app_id"] or properties["application.id"]) or nil, executable_name = is_program and properties["application.process.binary"] or nil, opposite_endpoint_key = opposite_endpoint_key, is_active = node.state == NODE_STATE_RUNNING }
			end
			add("output", output_type, input_type and format_endpoint_key(node, "input") or nil)
			add("input", input_type, output_type and format_endpoint_key(node, "output") or nil)
			add("monitor", monitor_type, nil)
		end
		table.sort(endpoints, function(endpoint, other_endpoint) return endpoint.key < other_endpoint.key end)
		return endpoints
	end

	local function list_connections(endpoints)
		--: is(endpoints, List(sound_graph.SoundEndpoint))
		--: returns(List(sound_graph.Connection))
		local connections, connection_by_keys = {}, {} --: is(connections, List(sound_graph.Connection)); is(connection_by_keys, Map(String, sound_graph.Connection))
		local endpoint_keys = {} --: is(endpoint_keys, Set(String))
		for _, endpoint in ipairs(endpoints) do endpoint_keys[endpoint.key] = true end
		for _, link in pairs(registry.links) do
			local source_node, destination_node, output_port = registry.nodes[link.output_node_id], registry.nodes[link.input_node_id], registry.ports[link.output_port_id]
			if not source_node or not destination_node or not output_port then continue end
			local source_side = find_side_of_port(source_node, output_port)
			if not source_side then continue end
			local source_key, destination_key = format_endpoint_key(source_node, source_side), format_endpoint_key(destination_node, "input")
			if not endpoint_keys[source_key] or not endpoint_keys[destination_key] then continue end
			-- A link has its creator's client ID only while that client is connected, which session managers always are. Any other link was created by a user, with a program such as pw-link or with this app.
			local creator = registry.clients[link.client_id or -1]
			local is_created_by_session_manager = creator ~= nil and SESSION_MANAGERS[creator.name] == true
			local keys = source_key .. ">" .. destination_key
			local existing_connection = connection_by_keys[keys]
			local sound_connection = existing_connection or { source_key = source_key, destination_key = destination_key, is_active = source_node.state == NODE_STATE_RUNNING and destination_node.state == NODE_STATE_RUNNING, created_by = "system" } --: is(sound_connection, sound_graph.Connection)
			if not is_created_by_session_manager then sound_connection.created_by = "user" end
			if not existing_connection then connection_by_keys[keys], connections[#connections + 1] = sound_connection, sound_connection end
		end
		return connections
	end

	local function read_graph(callback)
		--: is(callback, results.ResultCallback(sound_graph.Graph))
		--: returns(results.Operation)
		return run_when_ready(callback, function()
			local endpoints = list_endpoints()
			local graph = { endpoints = endpoints, connections = list_connections(endpoints) } --: is(graph, sound_graph.Graph)
			callback(results.success(graph))
		end)
	end

	-- If one side has a single port, it is paired with all others. Otherwise, ports with the same channel position are paired, or if there are none, ports in their order.
	local function pair_ports(output_port_ids, input_port_ids)
		--: is(output_port_ids, List(Number)); is(input_port_ids, List(Number))
		--: returns(List(PortPair))
		local port_pairs = {} --: is(port_pairs, List(PortPair))
		local has_single_port = #output_port_ids == 1 or #input_port_ids == 1
		for _, output_port_id in ipairs(output_port_ids) do
			for _, input_port_id in ipairs(input_port_ids) do
				local output_port, input_port = registry.ports[output_port_id], registry.ports[input_port_id]
				local has_same_position = output_port ~= nil and input_port ~= nil and output_port.channel_position ~= "" and output_port.channel_position == input_port.channel_position
				if has_single_port or has_same_position then port_pairs[#port_pairs + 1] = { output_port_id = output_port_id, input_port_id = input_port_id } end
			end
		end
		if #port_pairs > 0 then return port_pairs end
		for index = 1, math.min(#output_port_ids, #input_port_ids) do port_pairs[index] = { output_port_id = output_port_ids[index] ?? 0, input_port_id = input_port_ids[index] ?? 0 } end
		return port_pairs
	end

	-- Calls change_links(connection, source_node, destination_node, port_pairs, link_id_by_ports) and then waits until the server has processed the changes. change_links returns an error message if nothing can be changed, and a function that
	-- returns the server's error message, if any.
	--: LinkChange = Function({ pipewire_protocol.Connection, Node, Node, List(PortPair), Map(String, Number) }, { Optional(String), Optional(Function({}, { Optional(String) })) })
	local function change_links_between(connection_keys, change_links, callback)
		--: is(connection_keys, sound_graph.ConnectionKeys); is(change_links, LinkChange); is(callback, results.ResultCallback(results.NoValue))
		--: returns(results.Operation)
		return run_when_ready(callback, function(open_connection)
			local source_node, source_side = find_node_and_side(connection_keys.source_key)
			local destination_node, destination_side = find_node_and_side(connection_keys.destination_key)
			if not source_node or not source_side or not destination_node then return callback(results.failed("one of them no longer exists")) end
			if source_side == "input" or destination_side ~= "input" then return callback(results.failed("audio goes from an app or device that plays to one that records or outputs")) end
			local link_id_by_ports = {} --: is(link_id_by_ports, Map(String, Number))
			for link_id, link in pairs(registry.links) do link_id_by_ports[link.output_port_id .. ">" .. link.input_port_id] = link_id end
			local port_pairs = pair_ports(list_port_ids(source_node, source_side), list_port_ids(destination_node, "input"))
			local error_message, get_server_error_message = change_links(open_connection, source_node, destination_node, port_pairs, link_id_by_ports)
			if error_message then return callback(results.failed(error_message)) end
			open_connection:sync(function()
				local server_error_message = get_server_error_message and get_server_error_message()
				if server_error_message then return callback(results.failed(server_error_message)) end
				callback(results.success_without_value)
			end)
		end)
	end
	local function create_links(open_connection, source_node, destination_node, port_pairs, link_id_by_ports)
		--: is(create_links, LinkChange)
		if #port_pairs == 0 then return "one of them has no audio channels", nil end
		local server_error_message = nil --: is(server_error_message, Optional(String))
		for _, port_pair in ipairs(port_pairs) do
			if link_id_by_ports[port_pair.output_port_id .. ">" .. port_pair.input_port_id] then continue end
			-- "object.linger" keeps the link after this app exits, because the user wants it and not the app.
			local link_properties = { ["link.output.node"] = tostring(source_node.id), ["link.output.port"] = tostring(port_pair.output_port_id), ["link.input.node"] = tostring(destination_node.id), ["link.input.port"] = tostring(port_pair.input_port_id), ["object.linger"] = "true" }
			local link_object_id = open_connection:allocate_object_id(function() end, function(error_message)
				-- Another program can have created the same link meanwhile.
				if not error_message:find("exist", 1, true) then server_error_message = error_message end
			end)
			open_connection:call_method(pipewire_protocol.CORE_ID, pipewire_protocol.CORE_METHODS.create_object, { spa_pod.encode_text("link-factory"), spa_pod.encode_text("PipeWire:Interface:Link"), spa_pod.encode_int(pipewire_protocol.INTERFACE_VERSION), spa_pod.encode_dictionary(link_properties), spa_pod.encode_int(link_object_id) })
		end
		return nil, function() return server_error_message end
	end
	local function destroy_links(open_connection, _, _, port_pairs, link_id_by_ports)
		--: is(destroy_links, LinkChange)
		for _, port_pair in ipairs(port_pairs) do
			local link_id = link_id_by_ports[port_pair.output_port_id .. ">" .. port_pair.input_port_id]
			if link_id then open_connection:call_method(registry_object_id, REGISTRY_METHODS.destroy, { spa_pod.encode_int(link_id) }) end
		end
		return nil, nil
	end

	local subscribe_to_peak_levels = options.subscribe_to_peak_levels
	local create_level_meter = nil --: is(create_level_meter, Optional(Function({ sound_graph.EndpointKeys, results.ResultCallback(sound_graph.LevelMeter) }, { results.Operation })))
	if subscribe_to_peak_levels then
		create_level_meter = function(metered_endpoints, callback)
			--: is(metered_endpoints, sound_graph.EndpointKeys); is(callback, results.ResultCallback(sound_graph.LevelMeter))
			--: returns(results.Operation)
			local level_meter = { subscribe_to_levels = function(listener)
				--: is(listener, results.EventListener(sound_graph.LevelsMeasured))
				--: returns(results.Operation)
				local targets = {} --: is(targets, List(pulse_peak_meters.MeterTarget))
				for _, endpoint_key in ipairs(metered_endpoints.endpoint_keys) do
					local node, side = find_node_and_side(endpoint_key)
					local serial = node and tonumber(node.serial)
					if node and serial and side ~= "input" then
						targets[#targets + 1] = { endpoint_key = endpoint_key, serial = serial, node_name = node.properties["node.name"] or "", source_type = side == "monitor" and "monitor" or (node.properties["media.class"] or ""):find("^Stream") and "program" or "device" }
					end
				end
				return subscribe_to_peak_levels(targets, { on_started = listener.on_started, on_interrupted = listener.on_interrupted, on_event = function(levels) listener.on_event({ levels = levels }) end })
			end } --: is(level_meter, sound_graph.LevelMeter)
			return results.deliver_later(event_loop, callback, results.success(level_meter))
		end
	end

	local function subscribe_to_changes(listener)
		--: is(listener, results.EventListener(sound_graph.GraphChanged))
		--: returns(results.Operation)
		listeners[listener] = true
		if is_ready then event_loop.schedule(function() if listeners[listener] then listener.on_started({ can_have_missed_events = false }) end end, event_loop.now_ms()) else connect() end
		return { cancel = function() listeners[listener] = nil end, subscribe_to_progress = nil }
	end
	return { read_graph = read_graph, subscribe_to_changes = subscribe_to_changes, connect = function(connection_keys, callback) return change_links_between(connection_keys, create_links, callback) end,
		disconnect = function(connection_keys, callback) return change_links_between(connection_keys, destroy_links, callback) end, create_level_meter = create_level_meter }
end
