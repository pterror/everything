-- A Drawer (model_3d.drawing) that draws on the GPU, with the shaders for triangles (gpu.triangle_pipeline): the scene's
-- buffers go to the GPU once, as records (model_3d.gpu_scene), and each frame is one order or several. The last one copies the frame
-- into an image that the process which draws the windows can read, or the frame's pixels are read back.
--
--   card_drawer({ memory, card, wake, now_ms, most_bytes, longest_ms }) -> a Drawer
--     card: writer() -> where the next order for the GPU process is written (model_3d.card_writer), or nil while there
--       is no such process. A new process has a new one, and knows nothing of what the old one was sent.
--       send(pixels, done): sends what was written. pixels: how many pixels the order reads back, or nil.
--       done(is_done, those pixels), in the order in which they were sent
--       create_image_pool_for_model_frames(): for the frames of one scene
--     wake(f, at): calls f at this time (ms, as now_ms), after what else is waiting. most_bytes(): of geometry on the GPU. longest_ms(): a frame that isn't done after this is given up
--
-- The bytes that go to the GPU are a copy that nobody else can change, and only what scene.check_primitive found
-- sound in that copy is drawn: the shaders read wherever indices and Views lead.
local avatar_motion = require("model_3d.avatar_motion")
local cameras = require("model_3d.camera")
local checking = require("model_3d.checking")
local drawing = require("model_3d.drawing")
local externally_rendered_images = require("draw.externally_rendered_image")
local folds = require("model_3d.scene_normalization")
local memories = require("bind.memory")
local mesh_deformation = require("model_3d.mesh_deformation")
local on_card = require("model_3d.gpu_scene")
local orders = require("gpu.command_protocol")
local pieces = require("model_3d.frame_batches")
local pixel_images = require("draw.pixel_image")
--: local results = require("results")
local scene_deformation = require("model_3d.scene_deformation")
local scenes = require("model_3d.scene")
local smaller = require("model_3d.texture_downscaling")
local shared_gpu_images = require("draw.shared_gpu_image")
local solid = require("gpu.triangle_pipeline")
local writers = require("model_3d.card_writer")

--: extends(on_card.Draw, pieces.Drawn)
local SharedGpuImagePool = {} --: is_interface(SharedGpuImagePool)
-- Returns an image of this size that nothing uses, with a reference that the caller has to remove, or nil if there is none now.
function SharedGpuImagePool.take_unused_image(width_px, height_px)
	--: is(width_px, Number); is(height_px, Number)
	--: returns(Optional(shared_gpu_images.SharedGpuImage))
end
function SharedGpuImagePool.release_images()
	--: returns()
end
local Card = {} --: is_interface(Card)
function Card.writer()
	--: returns(Optional(writers.Writer))
end
function Card.submit_commands(read_back_pixel_count, on_commands_finished)
	--: is(read_back_pixel_count, Optional(Number))
	--: is(on_commands_finished, Function({ Boolean, Optional(memories.UInt32s) }, {}))
	--: returns()
end
function Card.create_image_pool_for_model_frames()
	--: returns(SharedGpuImagePool)
end
--: Options = { memory = memories.Memory, card = Card, schedule = Function({ Function({}, {}), Optional(Number) }, {}), now_ms = Function({}, { Number }), most_bytes = Function({}, { Number }),
--:     longest_ms = Function({}, { Number }), most_textures = Function({}, { Number }), run_computation_in_slices = results.RunInSlices }
--: is_data_type(Options); extends(Options, results.SlicedComputationDependency)

-- How long a picture waits for the card's process to start (ms), and how often it looks.
local STARTS_MS, LOOKS_MS = 15000, 30
-- A picture is drawn in several orders, each of which has as many triangles as can cost as much as
-- the costs' `longest` on this card at worst.
-- The most pixels of a picture that is drawn, and of a texture. Emptying, reading back and filling one aren't counted
-- into what an order may cost (gpu.triangle_pipeline), so their size has a limit here: 8192 x 8192.
local MOST_PIXELS = 2 ^ 26
-- The most pixels of a picture that is drawn larger for smooth edges. A pixel takes 8 bytes with its depth: 256 MiB.
local MOST_ENLARGED = 2 ^ 25
-- Where the costs' `longest` is above gpu.triangle_pipeline.ON_CARD, nothing has to be strict, and what triangles cost at worst is
-- far above what they cost: there an order is filled up to a count that follows how long the last one took, toward
-- PIECE_MS (ms), at most GROWS times as much as before.
local PIECE_MS, GROWS = 50, 4
-- How many numbers of moved vertices, and how many bytes of records, are copied between two calls of pause.
local NUMBERS_BETWEEN_PAUSES, BYTES_BETWEEN_PAUSES = 4096, 2 ^ 20
-- How many boxes of triangles are looked at before others get their turn.
local BOXES = 8192
-- How many orders of a frame are sent before the first of them is done, where the costs are strict, so that the GPU doesn't wait for the app between two
-- orders. The GPU process still gives the GPU only one of them at a time, so none can take longer than before.
local MAX_ORDERS_IN_FLIGHT = 2
-- Toward the light, and how strong it and the light from everywhere are (gpu.triangle_pipeline's reals).
local LIGHT, LIGHT_MUCH, ABOVE, BELOW = { -0.371, 0.743, 0.557 }, 0.8, 0.35, 0.15

local ceil, floor, max, min = math.ceil, math.floor, math.max, math.min

-- As the limits in the settings count: 2^20 bytes.
local function mebibytes(bytes)
	--: is(bytes, Number)
	--: returns(String)
	return ("%.0f MiB"):format(bytes / 2 ^ 20)
end

return function(o)
	--: is(o, Options)
	local function show(scene, source, told)
		--: is(scene, scenes.Scene); is(source, drawing.Source)
		--: is(told, Function({ Optional(drawing.Shown), Optional(String) }, {}))
		--: returns()
		-- The primitives of an avatar whose vertices a pose moves, each with room for them after those before it.
		local deformed_primitives, deformed_vertex_count = scene_deformation.list_deformed_primitives(scene), 0
		local first_vertex_of = {} --: is(first_vertex_of, List(Number))
		for at, deformed in ipairs(deformed_primitives) do
			first_vertex_of[at] = deformed_vertex_count
			deformed_vertex_count = deformed_vertex_count + deformed.primitive_vertex_count
		end
		local layout, why = on_card.calculate_layout(scene, deformed_vertex_count)
		if not layout then return told(nil, why) end
		local most_bytes = o.most_bytes()
		if layout.words * 4 > most_bytes then
			return told(nil, "its geometry is " .. mebibytes(layout.words * 4) .. ", and the limit is " .. mebibytes(most_bytes))
		end
		local words = o.memory.UInt32s(layout.words)
		local bytes, views = words:bytes(), {}
		--: is(views, Map(Number, memories.View))
		local lacks, is_closed, shared_gpu_image_pool = {}, false, o.card.create_image_pool_for_model_frames()
		--: is(lacks, List(scenes.SceneWarning))
		for _, lack in ipairs(scene.lacks) do lacks[#lacks + 1] = lack end
		local function lack(kind, text, details)
			--: is(kind, String); is(text, String); is(details, List(String))
			--: returns()
			if #details > 0 then lacks[#lacks + 1] = { warning_category = kind, text = text, count = #details, is_minor = false, details = details } end
		end
		-- Until they're checked, none is sound.
		local has = function() return false end
		--: is(has, checking.Has)

		-- What the card's process has: its writer, and the numbers there of the records, the picture that is drawn into
		-- and the textures (pictures[...].id), 0 for none. is_sent: it has the records. is_pictured: and every texture that
		-- is here.
		local process, is_sent, is_pictured, records, picture, picture_w, picture_h = nil, false, false, 0, 0, 0, 0
		-- small: the picture that is read where `picture` is drawn larger for smooth edges, 0 for none.
		local small, small_w, small_h = 0, 0, 0
		--: is(process, Optional(writers.Writer))
		local pictures, textures, draws, hears = {}, {}, {}, {}
		--: is(pictures, Map(Number, on_card.Pictured)); is(textures, Map(Number, pixel_images.PixelImage)); is(draws, List(on_card.Draw)); is(hears, List(Function({}, {})))
		local fold = { scale = 1, center = { 0, 0, 0 } } --: is(fold, folds.Fold)

		-- avatar_pose: what the next frame shows, nil for the scene as the file has it; is_pose_written: the records have it,
		-- or are getting it.
		local avatar_pose, is_pose_written = nil, true --: is(avatar_pose, Optional(avatar_motion.AvatarPose))
		-- pose_write_computation: writes a pose into the records, in slices. Until it ends, the records aren't whole and aren't
		-- sent. changed_records_to_upload: a copy of what it changed, which the card's process doesn't have yet.
		local pose_write_computation, changed_records_to_upload = nil, nil
		--: is(pose_write_computation, Optional(results.Operation)); is(changed_records_to_upload, Optional(memories.UInt32s))
		--: DeformedVertexState = { deformer = mesh_deformation.MeshDeformer, vertex_placement = on_card.DeformedPlacement, deformed_positions = List(Number), deformed_normals = List(Number), has_normals = Boolean }
		local deformed_states = {} --: is(deformed_states, Map(Number, DeformedVertexState))

		-- Where the box pieces of the moved vertices are, as scene.check_primitive finds them for the file's own.
		local function bound_deformed_vertices(primitive, placement, vertex_count, pause)
			--: is(primitive, scenes.Primitive); is(placement, on_card.DeformedPlacement); is(vertex_count, Number); is(pause, Function({}, {}))
			--: returns()
			local buffers = { [0] = bytes:view(0, layout.words * 4) } --: is(buffers, Map(Number, memories.View))
			for index, view in pairs(views) do buffers[index] = view end
			local moved = { mode = primitive.mode, count = primitive.count, indices = primitive.indices, targets = {}, material = primitive.material,
				attributes = { position = { buffer = 0, at = placement.position_place, stride = 12, count = vertex_count, parts = 3, kind = "float32", is_normalized = false } } }
			--: is(moved, scenes.Primitive)
			local checked = scenes.check_primitive(moved, buffers)
			local result = checked.check_more(NUMBERS_BETWEEN_PAUSES)
			while result.discriminator == "more" do
				pause()
				result = checked.check_more(NUMBERS_BETWEEN_PAUSES)
			end
			if result.discriminator == "sound" then placement.moved_bounds = result else placement.moved_bounds = nil end
		end

		-- Moves the vertices that the pose moves otherwise than before, and returns what gpu_scene writes of the pose.
		local function write_deformed_vertices(pose, pause)
			--: is(pose, avatar_motion.AvatarPose); is(pause, Function({}, {}))
			--: returns(on_card.PosedScene)
			local floats = words:floats()
			local by_node = {} --: is(by_node, Map(Number, Map(Number, on_card.DeformedPlacement)))
			-- Writes 3 numbers for each of so many vertices, from the word `first` on.
			local function write_vertex_numbers(first, numbers, vertex_count)
				--: is(first, Number); is(numbers, List(Number)); is(vertex_count, Number)
				--: returns()
				for start = 1, 3 * vertex_count, NUMBERS_BETWEEN_PAUSES do
					for number = start, min(3 * vertex_count, start + NUMBERS_BETWEEN_PAUSES - 1) do floats:set(first + number - 1, numbers[number] or 0) end
					pause()
				end
			end
			for at, deformed in ipairs(deformed_primitives) do
				local node = scene.nodes[deformed.node_index]
				if node and has(node.mesh or 0, deformed.primitive_number) then
					local state = deformed_states[at]
					if not state then
						local vertices = scene_deformation.read_vertices(scene, views, deformed, pause)
						local first_word = layout.deformed_vertices + 6 * (first_vertex_of[at] or 0)
						local placed = { position_place = 4 * first_word, normal_place = vertices.normals and 4 * (first_word + 3 * deformed.primitive_vertex_count) or nil,
							is_in_scene_coordinates = deformed.is_skinned }
						--: is(placed, on_card.DeformedPlacement)
						state = { deformer = mesh_deformation.create_deformer(vertices, pause), deformed_positions = {}, deformed_normals = {}, has_normals = vertices.normals ~= nil, vertex_placement = placed }
						--: is(state, DeformedVertexState)
						deformed_states[at] = state
					end
					local placement = state.vertex_placement
					local weights = scene_deformation.find_morph_weights(scene, pose, deformed.node_index)
					if state.deformer.deform_vertices(pose.node_matrices, weights, state.deformed_positions, state.deformed_normals, pause) then
						local first = placement.position_place / 4
						write_vertex_numbers(first, state.deformed_positions, deformed.primitive_vertex_count)
						if state.has_normals then write_vertex_numbers(first + 3 * deformed.primitive_vertex_count, state.deformed_normals, deformed.primitive_vertex_count) end
						bound_deformed_vertices(deformed.primitive, placement, deformed.primitive_vertex_count, pause)
					end
					local of_node = by_node[deformed.node_index] or {}
					--: is(of_node, Map(Number, on_card.DeformedPlacement))
					of_node[deformed.primitive_number], by_node[deformed.node_index] = placement, of_node
				end
			end
			return { avatar_pose = pose, deformed_by_node = by_node }
		end

		-- Writes avatar_pose into the records. A file decides how long that takes, so it's a sliced computation. done(why):
		-- once, why: nil, or why it couldn't; not called once the model is closed.
		local function write_pose_into_records(pose, done)
			--: is(pose, avatar_motion.AvatarPose); is(done, Function({ Optional(String) }, {}))
			--: returns()
			local written_draws, copied_changed_records = nil, nil
			--: is(written_draws, Optional(List(on_card.Draw))); is(copied_changed_records, Optional(memories.UInt32s))
			is_pose_written = true
			pose_write_computation = o.run_computation_in_slices(function(pause)
				written_draws = on_card.write(scene, layout, words, has, fold, write_deformed_vertices(pose, pause), pause)
				-- What a pose changes: everything from the draws' tables on.
				local count = layout.words - layout.tables
				local copy = o.memory.UInt32s(count)
				for at = 0, 4 * count - 1, BYTES_BETWEEN_PAUSES do
					copy:bytes():copy(at, words:bytes(), 4 * layout.tables + at, min(BYTES_BETWEEN_PAUSES, 4 * count - at))
					pause()
				end
				copied_changed_records = copy
			end, function(result)
				pose_write_computation = nil
				if is_closed or result.discriminator == "stopped" then return end
				if result.discriminator == "failed" then
					-- The deformers may take vertices for written that aren't.
					deformed_states = {}
					return done(result.error_message)
				end
				draws, changed_records_to_upload = written_draws or draws, copied_changed_records
				done(nil)
			end)
		end

		local function set_avatar_pose(pose)
			--: is(pose, avatar_motion.AvatarPose)
			--: returns()
			if not scene.avatar then return end
			avatar_pose, is_pose_written = pose, false
		end

		local function send_pose(own, changed)
			--: is(own, writers.Writer); is(changed, memories.UInt32s)
			--: returns()
			orders.code.update_records(own.steps, records, own:give(changed), layout.tables, layout.words - layout.tables)
			o.card.submit_commands(nil, function() end)
		end

		-- Each is an order of its own, as an order has one memory with it.
		local function send_all(own)
			--: is(own, writers.Writer)
			--: returns()
			if records ~= 0 then orders.code.gone(own.steps, records) end
			records = own:new_id()
			orders.code.records(own.steps, records, own:give(words), layout.words)
			o.card.submit_commands(nil, function() end)
		end
		local function send_pictures(own)
			--: is(own, writers.Writer)
			--: returns()
			for image, pixels in pairs(textures) do
				local known = pictures[image]
				if known and known.id == 0 then
					known.id = own:new_id()
					orders.code.picture(own.steps, known.id, "color", pixels.width, pixels.height)
					orders.code.upload(own.steps, known.id, own:give(pixels.pixels), 0, 0, pixels.width, pixels.height)
					o.card.submit_commands(nil, function() end)
				end
			end
		end

		-- following: what an order may count now where nothing is strict.
		local following = solid.ON_CARD
		-- has_frame_written_pose: this frame has had the newest pose written, and shows that one, whatever comes meanwhile.
		local function draw_since(projection, w, h, frame_outputs, done, since, has_frame_written_pose)
			--: is(projection, cameras.Projection); is(w, Number); is(h, Number); is(frame_outputs, drawing.FrameOutputs)
			--: is(done, drawing.FrameCallback); is(since, Number); is(has_frame_written_pose, Boolean)
			--: returns()
			local own = o.card.writer()
			if is_closed then return done(nil, nil) end
			if not own then
				if o.now_ms() - since > STARTS_MS then return done(nil, "no GPU can draw it") end
				return o.schedule(function() draw_since(projection, w, h, frame_outputs, done, since, has_frame_written_pose) end, o.now_ms() + LOOKS_MS)
			end
			-- Another frame's pose is being written.
			if pose_write_computation then
				return o.schedule(function() draw_since(projection, w, h, frame_outputs, done, since, has_frame_written_pose) end, o.now_ms() + LOOKS_MS)
			end
			local pose = avatar_pose
			if pose and not is_pose_written and not has_frame_written_pose then
				return write_pose_into_records(pose, function(why)
					if why then return done(nil, why) end
					draw_since(projection, w, h, frame_outputs, done, o.now_ms(), true)
				end)
			end
			-- Whether only drawing counts for how long this frame takes, and not uploading data or creating images.
			local is_draw_duration_representative = own == process and is_sent and is_pictured
			if own ~= process then
				for _, known in pairs(pictures) do known.id = 0 end
				process, is_sent, is_pictured, records, picture, small = own, false, false, 0, 0, 0
			end
			local changed = changed_records_to_upload
			changed_records_to_upload = nil
			if not is_sent then
				send_all(own)
				is_sent = true
			elseif changed then
				send_pose(own, changed)
			end
			if not is_pictured then
				send_pictures(own)
				is_pictured = true
			end
			-- Edges are smooth as it's drawn `by` times as large and each pixel is the mean of by x by.
			local by = min(3, max(1, floor((projection.smooth or 2) + 0.5)))
			while by > 1 and by * by * w * h > MOST_ENLARGED do by = by - 1 end
			local wide, high = by * w, by * h
			if picture == 0 or wide ~= picture_w or high ~= picture_h then
				if picture ~= 0 then orders.code.gone(own.steps, picture) end
				picture, picture_w, picture_h = own:new_id(), wide, high
				orders.code.picture(own.steps, picture, "solid", wide, high)
				is_draw_duration_representative = false
			end
			if small ~= 0 and (by == 1 or w ~= small_w or h ~= small_h) then
				orders.code.gone(own.steps, small)
				small = 0
			end
			if by > 1 and small == 0 then
				small, small_w, small_h = own:new_id(), w, h
				orders.code.picture(own.steps, small, "color", w, h)
				is_draw_duration_representative = false
			end
			local constants = o.memory.UInt32s(solid.CONSTANTS)
			local reals = constants:floats()
			local start = #solid.constants - 1
			local to_screen, eye = on_card.folded(fold, projection.to_screen, projection.eye_position)
			for i = 1, 16 do reals:set(start + i, to_screen[i] or 0) end
			local light = projection.light or { LIGHT[1] or 0, LIGHT[2] or 0, LIGHT[3] or 0, LIGHT_MUCH, ABOVE, BELOW }
			for i = 1, 3 do reals:set(start + 16 + i, eye[i] or 0) end
			for i = 1, 6 do reals:set(start + 19 + i, light[i] or 0) end
			local walk, is_first, began = pieces.new(function(index) return draws[index] end, to_screen, wide, high), true, o.now_ms()
			local function cost(count, pixels) return solid.cost(own.costs, count, pixels) end
			--: is(cost, pieces.Cost)
			-- The draws of the next order, and how many numbers they are.
			local list, at, counted = {}, 0, 0
			--: is(list, List(Number))
			local function add(draw, first, count, x, y, wide, high, pixels)
				local one = draws[draw]
				if not one then return end
				counted = counted + cost(count, pixels)
				local known = one.image and pictures[one.image]
				list[at + 1], list[at + 2], list[at + 3], list[at + 4] = records, known and known.id or 0, one.blends and 1 or 0, count
				list[at + 5], list[at + 6], list[at + 7], list[at + 8] = x, y, wide, high
				-- 32 bits. So many never fit into an order with a limit.
				list[at + 9] = min(2 ^ 32 - 1, ceil(pixels))
				list[at + 10], list[at + 11] = one.index_at, one.index_size
				list[at + 12], list[at + 13], list[at + 14], list[at + 15], list[at + 16] = one.at, 0, first, 0, 0
				for i = #solid.constants, solid.CONSTANTS - 1 do list[at + 12 + i] = constants:get(i) end
				at = at + 11 + solid.CONSTANTS
			end
			--: is(add, pieces.Add)
			-- is_frame_finished: whether `done` was called, after which the answers to the other orders don't matter. write_waiting_order: writes the next order, while that waits for
			-- one to be done.
			local is_frame_finished, orders_in_flight, write_waiting_order = false, 0, nil --: is(write_waiting_order, Optional(Function({}, {})))
			local function finish_frame(frame, why, frame_draw_duration_ms)
				--: is(frame, Optional(externally_rendered_images.ExternallyRenderedFrame)); is(why, Optional(String)); is(frame_draw_duration_ms, Optional(Number))
				--: returns()
				is_frame_finished = true
				done(frame, why, frame_draw_duration_ms)
			end
			-- Sends the commands that were written. is_last: They complete the frame, which is in `from`. Otherwise write_next_order is called, at once or when an order is done.
			-- on_finished: Called when the commands have succeeded.
			local function submit(now, is_last, from, write_next_order, on_finished)
				--: is(now, writers.Writer); is(is_last, Boolean); is(from, Number); is(write_next_order, Function({}, {})); is(on_finished, Function({}, {}))
				--: returns()
				orders_in_flight = orders_in_flight + 1
				local shared_gpu_image = is_last and frame_outputs.can_use_shared_gpu_image and shared_gpu_image_pool.take_unused_image(w, h) or nil
				local needs_pixels = is_last and (frame_outputs.needs_pixel_image or not shared_gpu_image)
				if shared_gpu_image then orders.code.copy(now.steps, from, shared_gpu_image.writing_process_image_id, 0, 0, w, h, 0, 0) end
				if needs_pixels then orders.code.read(now.steps, from, 0, 0, w, h, 0) end
				o.card.submit_commands(needs_pixels and w * h or nil, function(is_done, pixels)
					orders_in_flight = orders_in_flight - 1
					if is_frame_finished or not is_done or needs_pixels and not pixels then
						if shared_gpu_image then shared_gpu_image:remove_reference() end
						if is_frame_finished then return end
						return finish_frame(nil, "the GPU returned no frame")
					end
					on_finished()
					if not is_last then
						local write_next = write_waiting_order
						write_waiting_order = nil
						if write_next then write_next() end
						return
					end
					local pixel_image = nil --: is(pixel_image, Optional(pixel_images.PixelImage))
					if pixels then pixel_image = { pixels = pixels, width = w, height = h } end
					finish_frame({ pixel_image = pixel_image, shared_gpu_image = shared_gpu_image }, nil,
						is_draw_duration_representative and o.now_ms() - began or nil)
				end)
				if is_last then return end
				if orders_in_flight < (own.costs.longest > solid.ON_CARD and 1 or MAX_ORDERS_IN_FLIGHT) then o.schedule(write_next_order, 0) else write_waiting_order = write_next_order end
			end
			-- The writer for the next order of this frame, or nil once the frame is over, which this also finds out.
			local function get_command_writer_unless_frame_ended()
				local now = o.card.writer()
				if is_frame_finished then return nil end
				if is_closed then finish_frame(nil, nil) return nil end
				if not now or now ~= process then finish_frame(nil, "the GPU returned no frame") return nil end
				if o.now_ms() - began > o.longest_ms() then finish_frame(nil, "rendering timed out") return nil end
				return now
			end
			-- The rows of the small picture from `y` on, as many in an order as its time allows.
			local function lessen(y)
				--: is(y, Number)
				--: returns()
				local now = get_command_writer_unless_frame_ended()
				if not now then return end
				local longest = own.costs.longest
				local rows = min(h - y, floor(longest / max(1e-9, solid.shrink_cost(own.costs, by, w, 1))))
				while rows >= 1 and solid.shrink_cost(own.costs, by, w, rows) > longest do rows = rows - 1 end
				if rows < 1 then return finish_frame(nil, "the GPU is too slow") end
				-- What is written in parts is emptied as a whole first (gpu.vulkan_device).
				if y == 0 then orders.code.draw(now.steps, small, 0, 0, w, h, true, 0, 0, {}, {}) end
				orders.code.shrink(now.steps, picture, small, by, 0, y, w, rows)
				submit(now, y + rows >= h, small, function() lessen(y + rows) end, function() end)
			end
			local function piece()
				--: returns()
				local now = get_command_writer_unless_frame_ended()
				if not now then return end
				local longest = own.costs.longest
				local most = longest > solid.ON_CARD and min(longest, following) or longest
				local how = walk.fill(cost, most, BOXES, add)
				if how == "more" then return o.schedule(piece, 0) end
				if how == "stuck" then return finish_frame(nil, "the GPU is too slow") end
				local is_last = how == "done"
				orders.code.solid(now.steps, picture, is_first, list)
				local filled, sent = counted, o.now_ms()
				list, at, counted = {}, 0, 0
				-- completes_frame: this order ends the picture. Otherwise the small one has orders of its own.
				local completes_frame = is_last
				if is_last and by > 1 then
					completes_frame = filled + solid.shrink_cost(own.costs, by, w, h) <= longest
					if completes_frame then orders.code.shrink(now.steps, picture, small, by, 0, 0, w, h) end
				end
				is_first = false
				submit(now, completes_frame, by > 1 and small or picture, function()
					if is_last then lessen(0) else piece() end
				end, function()
					local took = max(1, o.now_ms() - sent)
					-- An order that wasn't filled says nothing about a larger one, unless it was slow already.
					if filled >= most / 2 or took > PIECE_MS then following = max(solid.ON_CARD, most * max(1 / GROWS, min(GROWS, PIECE_MS / took))) end
				end)
			end
			piece()
		end
		local function draw(projection, w, h, frame_outputs, done)
			--: is(projection, cameras.Projection); is(w, Number); is(h, Number); is(frame_outputs, drawing.FrameOutputs)
			--: is(done, drawing.FrameCallback)
			--: returns()
			if not (w >= 1 and h >= 1 and w * h <= MOST_PIXELS) then return done(nil, "unsupported view size") end
			local how = pieces.check_float32_range(function(index) return draws[index] end, (on_card.folded(fold, projection.to_screen, projection.eye_position)), fold.scale)
			if how == "large" then return done(nil, "its coordinates are too large for the GPU") end
			if how == "small" then return done(nil, "its coordinates are too small for the GPU") end
			if how == "far" then return done(nil, "the camera is too far away") end
			draw_since(projection, w, h, frame_outputs, done, o.now_ms(), false)
		end

		local function close()
			is_closed = true
			local pose_write_to_cancel = pose_write_computation
			if pose_write_to_cancel then pose_write_to_cancel.cancel() end
			shared_gpu_image_pool.release_images()
			local own = o.card.writer()
			if own and own == process then
				if records ~= 0 then orders.code.gone(own.steps, records) end
				if picture ~= 0 then orders.code.gone(own.steps, picture) end
				if small ~= 0 then orders.code.gone(own.steps, small) end
				for _, known in pairs(pictures) do
					if known.id ~= 0 then orders.code.gone(own.steps, known.id) end
				end
				o.card.submit_commands(nil, function() end)
			end
		end

		local awaited = 0
		-- One after the other, so that those that are held and the one that arrives are all the memory they take.
		local function ask_pictures()
			local wanted, is_wanted = {}, {}
			--: is(wanted, List(Number)); is(is_wanted, Set(Number))
			for at, mesh in ipairs(scene.meshes) do
				for number, primitive in ipairs(mesh.primitives) do
					local material = has(at, number) and primitive.material and scene.materials[primitive.material]
					local texture = material and material.base_color_texture
					if texture and not is_wanted[texture.image] then wanted[#wanted + 1], is_wanted[texture.image] = texture.image, true end
				end
			end
			table.sort(wanted)
			-- whole: how wide and high each picture is in the file.
			local missing, whole, held, most = {}, {}, 0, o.most_textures()
			--: is(missing, List(String)); is(whole, Map(Number, List(Number)))
			local function name_of(image)
				--: is(image, Number)
				--: returns(String)
				local of = scene.images[image]
				return of and of.name ~= "" and of.name or "picture " .. image
			end
			awaited = #wanted
			local function ask()
				--: returns()
				local image = wanted[#wanted - awaited + 1]
				if not image then return end
				source.picture(image, function(pixels, wide, high)
					awaited = awaited - 1
					if is_closed then return end
					if pixels and pixels.width * pixels.height <= MOST_PIXELS then
						whole[image] = { wide or pixels.width, high or pixels.height }
						textures[image], pictures[image], is_pictured, held = pixels, { id = 0, w = pixels.width, h = pixels.height }, false, held + 4 * pixels.width * pixels.height
						while held > most do
							local largest, size = 0, 1
							for at, one in pairs(textures) do
								local pixels = one.width * one.height
								if pixels > size or pixels == size and largest ~= 0 and at < largest then largest, size = at, pixels end
							end
							local before = textures[largest]
							if not before then break end
							local half = smaller.halve(o.memory, before)
							textures[largest], held = half, held - 4 * size + 4 * half.width * half.height
							local known, own = pictures[largest], o.card.writer()
							if known and known.id ~= 0 and own and own == process then orders.code.gone(own.steps, known.id) end
							pictures[largest], is_pictured = { id = 0, w = half.width, h = half.height }, false
						end
					else
						missing[#missing + 1] = name_of(image)
					end
					if awaited > 0 then return ask() end
					lack("texture", #missing == 1 and "1 texture can't be loaded." or #missing .. " textures can't be loaded.", missing)
					-- Those that are shown smaller than the file has them: the reader fits each to the longest side that is allowed, and the largest are halved here until all fit the memory.
					-- least, largest: the longer side that they have now.
					local smaller, least, largest = {}, math.huge, 0
					--: is(smaller, List(String))
					for _, at in ipairs(wanted) do
						local was, now = whole[at], textures[at]
						local wide, high = was and was[1] or 0, was and was[2] or 0
						if now and (now.width < wide or now.height < high) then
							smaller[#smaller + 1] = ("%s: %d × %d → %d × %d"):format(name_of(at), wide, high, now.width, now.height)
							least, largest = math.min(least, math.max(now.width, now.height)), math.max(largest, math.max(now.width, now.height))
						end
					end
					if #smaller > 0 then
						-- Minor: the Way says it beside the name, not at every opening.
						lacks[#lacks + 1] = { warning_category = "texture size", text = (#smaller == 1 and "1 texture" or #smaller .. " textures") .. " downscaled to " .. (least == largest and ("%d px"):format(largest) or ("%d–%d px"):format(least, largest)),
							count = #smaller, is_minor = true, details = smaller }
					end
					for _, hear in ipairs(hears) do hear() end
				end)
			end
			ask()
		end

		local function finish()
			if is_closed then return end
			local least, most = on_card.bound(scene, has)
			if least and most then fold = on_card.fold(least, most) end
			draws = on_card.write(scene, layout, words, has, fold)
			if not least or not most or #draws == 0 then return told(nil, "it has no triangles") end
			ask_pictures()
			told({ bounds_min = least, bounds_max = most, warnings = lacks, draw = draw, subscribe_to_changes = function(hear) hears[#hears + 1] = hear end, set_shown_avatar_pose = set_avatar_pose, is_whole = function() return awaited == 0 end, close = close }, nil)
		end

		local function check()
			checking.run({ wake = o.schedule, now_ms = o.now_ms }, scene, views, function() return is_closed end, function(found, damaged)
				has = found
				lack("damaged", #damaged == 1 and "1 primitive skipped: invalid data." or #damaged .. " primitives skipped: invalid data.", damaged)
				finish()
			end)
		end

		local unread = {}
		--: is(unread, List(String))
		local function fill(index)
			--: is(index, Number)
			local buffer = scene.buffers[index]
			if is_closed then return end
			if not buffer then
				lack("outside", #unread == 1 and "1 buffer file can't be read: part of the model is missing." or #unread .. " buffer files can't be read: parts of the model are missing.", unread)
				return check()
			end
			local place = layout.places[index] or 0
			if buffer.size == 0 then return fill(index + 1) end
			source.fill(index, bytes:subarray(place, buffer.size), function(trouble)
				if trouble then
					unread[#unread + 1] = (buffer.name and table.concat(buffer.name, "/") or "buffer " .. index) .. ": " .. trouble
				else
					views[index] = bytes:view(place, buffer.size)
				end
				-- Not from inside the answer, so that many buffers that answer at once don't nest.
				o.schedule(function() fill(index + 1) end, 0)
			end)
		end
		fill(1)
	end

	local drawer = { show = show }
	--: is(drawer, drawing.Drawer)
	return drawer
end
