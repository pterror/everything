-- Shows a 3D model as frames rendered from a camera (model_3d.camera). Dragging turns it, and the view can be moved and zoomed.
--
--   ways.new({ now_ms, opener, avatar_animation_dependencies }) -> a Way
--   avatar_animation_dependencies: nil where avatars don't move: in web pages
--     create_avatar_motion: model_3d.avatar_motion
--     run_computation_in_slices: for setting an avatar up and its steps, as a file decides how long they take
--   Opener: pdog.opening_models for windows, browser_client.opening_models for web pages
--     open(around, told): told(opened); told(nil, why) if the model can't be read, told(nil) if there's no way to it
--     small(side, told, of): as Way's
--   Opened: cameras: those of the file that one can stand at, with the matrix and the field of view. lacks: what isn't shown of it
--     avatar_scene: the scene, if it has an avatar that can be shown moving (model_3d.avatar_motion), and then what show
--     gives has set_avatar_pose
--     show(done): done(shown), or done(nil, why); once. close()
--     surface(is, wants) -> a document (ui.window_renderer) that shows the last frame. is(): what it is and does. wants(w, h): called when it gets this size, in device pixels
--   Shown: load: nil, or it's only an image of the model, as it's large for this device, and load() loads it anyway; the Way says so and has the button. least, most: the corners of the box around it. draw(projection, w, h, done): done(whether there's a new frame, why not, how long drawing it took in ms, or nil if that isn't known or the frame also had to wait for uploads or for images to be created). changed(hear): hear() when the same call would give another frame
--
-- A frame is asked for when the view, the size or the avatar's pose changes, never while one is on its way, so the window
-- doesn't wait for the drawer: until the new frame is there, the last one is shown at the new size.
--
-- An avatar moves as model_3d.avatar_motion says, for as long as anything of it moves. Turning the view left or right
-- turns the model, so its hair swings.
--: local avatar_motion = require("model_3d.avatar_motion")
local cameras = require("model_3d.camera")
local declared = require("data.declared")
local declared_settings = require("pdog.settings_schema")
local changes = require("object_store.change_tracking")
local choosers = require("ui.chooser")
local controls = require("ui.control")
local invoking = require("actions.action")
local json = require("web.json")
--: local scenes = require("model_3d.scene")
local shown = require("ui.window_renderer")
local texts = require("unicode.text_operations")
local things = require("ui.page_description")
local timing = require("ui.timer")
--: local results = require("results")
local values = require("web.json_validation")
local way = require("pdog.viewer")

local M = {}

--: local Json = json.Json
-- is_mark: a few words for the line beside the name, instead of a notice.
--: ModelWarning = { text = String, is_minor = Boolean, is_mark = Optional(Boolean) }
local ModelRenderer = {} --: is_interface(ModelRenderer)
ModelRenderer.bounds_min = {} --: is_interface_field(ModelRenderer.bounds_min, List(Number))
ModelRenderer.bounds_max = {} --: is_interface_field(ModelRenderer.bounds_max, List(Number))
ModelRenderer.warnings = {} --: is_interface_field(ModelRenderer.warnings, List(ModelWarning))
function ModelRenderer.draw(camera_projection, width_px, height_px, on_frame_drawn)
	--: is(camera_projection, cameras.Projection); is(width_px, Number); is(height_px, Number); is(on_frame_drawn, Function({ Boolean, Optional(String), Optional(Number) }, {}))
	--: returns()
end
function ModelRenderer.subscribe_to_changes(on_model_changed)
	--: is(on_model_changed, Function({}, {}))
	--: returns()
end
ModelRenderer.load = {} --: is_interface_field(ModelRenderer.load, Optional(Function({}, {})))
ModelRenderer.set_avatar_pose = {} --: is_interface_field(ModelRenderer.set_avatar_pose, Optional(Function({ avatar_motion.AvatarPose }, {})))

-- front: a Scene's.
local OpenedModel = {} --: is_interface(OpenedModel)
OpenedModel.cameras = {} --: is_interface_field(OpenedModel.cameras, List(cameras.FileCamera))
OpenedModel.front = {} --: is_interface_field(OpenedModel.front, Number)
OpenedModel.avatar_scene = {} --: is_interface_field(OpenedModel.avatar_scene, Optional(scenes.Scene))
OpenedModel.warnings = {} --: is_interface_field(OpenedModel.warnings, List(ModelWarning))
function OpenedModel.create_renderer(on_renderer_created)
	--: is(on_renderer_created, Function({ Optional(ModelRenderer), Optional(String) }, {}))
	--: returns()
end
function OpenedModel.surface(get_control_properties, on_surface_resized)
	--: is(get_control_properties, Function({}, { controls.ControlProperties })); is(on_surface_resized, Function({ Number, Number }, {}))
	--: returns(shown.DocumentView)
end
function OpenedModel.close()
	--: returns()
end

local Opener = {} --: is_interface(Opener)
function Opener.open(viewer_context, on_model_opened)
	--: is(viewer_context, way.ViewerContext); is(on_model_opened, Function({ Optional(OpenedModel), Optional(String) }, {}))
	--: returns()
end
function Opener.create_thumbnail(max_size_px, on_thumbnail_created, thumbnail_request)
	--: is(max_size_px, Number); is(on_thumbnail_created, Function({ Optional(way.Thumbnail) }, {})); is(thumbnail_request, way.ThumbnailRequest)
	--: returns()
end

--: AvatarAnimationDependencies = { create_avatar_motion = Function({ scenes.Scene, Function({}, { Number }), Function({}, {}) }, { Optional(avatar_motion.AvatarMotion) }),
--:     run_computation_in_slices = results.RunInSlices }
--: is_data_type(AvatarAnimationDependencies); extends(AvatarAnimationDependencies, results.SlicedComputationDependency)
--: Options = { now_ms = Function({}, { Number }), opener = Opener, avatar_animation_dependencies = Optional(AvatarAnimationDependencies) }
--: is_data_type(Options)

local floor, max, min, pi = math.floor, math.max, math.min, math.pi

-- Logical pixels: the window at opening, if there's room.
local WIDE, HIGH = 800, 600
-- A drag across the whole height turns by this much (radians), and a turn action by this. A key turns at TURN_RADIANS_PER_SECOND (radians a second)
-- while it's held, and by at least STEP: a tap turns as far as the action.
local TURN, STEP, TURN_RADIANS_PER_SECOND = pi, pi / 12, pi / 2
-- By the id of a held binding that turns the view: the directions of its yaw and of its pitch (camera.orbit_view).
local TURN_DIRECTIONS = { turn_left = { -1, 0 }, turn_right = { 1, 0 }, turn_up = { 0, 1 }, turn_down = { 0, -1 } }
--: is(TURN_DIRECTIONS, Map(String, List(Number)))
-- While the view moves, frames aren't antialiased if an antialiased one takes longer than this (ms). They always have all pixels of the view.
local MAX_ANTIALIASED_MOVING_FRAME_MS = 40
-- After this time without a move (ms), the view is antialiased again.
local RESTS_MS = 150
-- What the held bindings with these ids move the view by: to the right, up and forward (camera.fly).
local FLIES = { ["fly forward"] = { 0, 0, 1 }, ["fly back"] = { 0, 0, -1 }, ["fly left"] = { -1, 0, 0 }, ["fly right"] = { 1, 0, 0 }, ["fly up"] = { 0, 1, 0 }, ["fly down"] = { 0, -1, 0 } }
--: is(FLIES, Map(String, List(Number)))
-- A second of flying moves by this much of the distance to the point that the view circles, so that a room and a ring both move sensibly, and zooming in slows it. FASTER: times this
-- with "fly faster" held. HELD_MOVE_INTERVAL_MS: between two moves while a key is held. LONGEST_MS: a move counts as no longer than this, if the program was busy.
local FLY, FASTER, HELD_MOVE_INTERVAL_MS, LONGEST_MS = 0.4, 3, 16, 100
-- Between two steps of an avatar's animation (ms).
local AVATAR_STEP_INTERVAL_MS = 16
-- Expressions with these presets turn the eyes, as the gaze says, and aren't chosen by hand.
local GAZE_PRESETS = { lookUp = true, lookDown = true, lookLeft = true, lookRight = true }
--: is(GAZE_PRESETS, Set(String))
-- Said above a picture that stands for the model (Shown.load), with the button that loads it.
local STILL = "Large model: shown as an image."

local function is_model(name)
	--: is(name, String)
	--: returns(Boolean)
	local folded = texts.lowercase_ascii(name)
	return folded:find("%.glb$") ~= nil or folded:find("%.gltf$") ~= nil or folded:find("%.vrm$") ~= nil
end

local function view_json(view)
	--: is(view, cameras.View)
	--: returns(Json)
	return { discriminator = "object", fields = { x = view.target[1] or 0, y = view.target[2] or 0, z = view.target[3] or 0, yaw = view.yaw, pitch = view.pitch, distance = view.distance,
		field = view.field, half = view.orthographic_half_height or 0 } }
end

-- How near and how far a view can be, in diagonals of the box around the scene. Zooming in stops at the nearest.
local NEAREST, FARTHEST = 1e-6, 1e6
-- Zooming out stops where the picture is this many diagonals high, so that the scene is still a point of a few pixels.
local WIDEST = 200

-- What the settings say of the light, as a Projection has it.
local LIGHT, ABOVE, BELOW = 0.8, 0.35, 0.15
local function light_of(set)
	--: is(set, declared_settings.Model)
	--: returns(List(Number))
	local side, height = set.directional_light_azimuth_degrees.value * pi / 180, set.directional_light_elevation_degrees.value * pi / 180
	local around = set.ambient_light_intensity.value
	return { math.sin(side) * math.cos(height), math.sin(height), math.cos(side) * math.cos(height), LIGHT * set.directional_light_intensity.value, ABOVE * around, BELOW * around }
end

-- How a model opens and is drawn with these settings.
local function opens(set)
	--: is(set, declared_settings.Model)
	--: returns(cameras.InitialViewOptions)
	return { light = light_of(set), field = set.camera_vertical_field_of_view_degrees.value * pi / 180, file_camera = set.open_at_first_file_camera.value, smooth = set.supersampling_per_axis.value }
end
M.camera_options_from_settings = opens

-- The view that was stored, if it is one for a box with this diagonal.
local function view_of(saved, size)
	--: is(saved, Optional(Json)); is(size, Number)
	--: returns(Optional(cameras.View))
	local worked, stored = pcall(function()
		local f = values.expect_fields(saved)
		local target = { values.expect_number(f.x), values.expect_number(f.y), values.expect_number(f.z) }
		local yaw, pitch, distance, field = values.expect_number(f.yaw), values.expect_number(f.pitch), values.expect_number(f.distance), values.expect_number(f.field)
		-- NaN isn't as large as itself.
		for _, one in ipairs({ target[1] or 0, target[2] or 0, target[3] or 0, yaw }) do if one ~= one or math.abs(one) == math.huge then return nil end end
		if not (distance > size * NEAREST and distance < size * FARTHEST and field > 0.01 and field < pi - 0.01 and math.abs(pitch) < pi / 2) then return nil end
		-- A view stored before there were orthographic ones has none.
		local half = f.half and values.expect_number(f.half) or 0
		if not (half >= 0 and half < size * FARTHEST) or half > 0 and not (half > size * NEAREST) then return nil end
		local view = { target = target, yaw = yaw, pitch = pitch, distance = distance, field = field, pose = nil, orthographic_half_height = half > 0 and half or nil }
		--: is(view, cameras.View)
		return view
	end)
	return worked and stored or nil
end

function M.new(o)
	--: is(o, Options)
	--: returns(way.Viewer)
	local function open(around, told)
		--: is(around, way.ViewerContext)
		--: is(told, Function({ Optional(way.View) }, {}))
		--: returns()
		if not is_model(around.resource.name) then return told(nil) end
		o.opener.open(around, function(opened, why)
			if not opened then
				if why then around.refuse(why) end
				return told(nil)
			end
			local noted, timers = changes.create_change_log(), around.kept:get_timer_queue()
			local showing, trouble, is_closed = nil, nil, false
			--: is(showing, Optional(ModelRenderer)); is(trouble, Optional(String))
			-- avatar_animation_trouble: why the avatar stopped moving. It stays, whatever frames are drawn afterwards.
			local avatar_animation_trouble = nil --: is(avatar_animation_trouble, Optional(String))
			-- standing: which of the file's cameras the view is from, 0 for none.
			local view, opening, standing = nil, nil, 0
			--: is(view, Optional(cameras.View)); is(opening, Optional(cameras.View))
			-- wanted: the size in device pixels that the element has. antialiased_frame_ms: how long an antialiased frame takes, as last measured or estimated.
			local wanted_w, wanted_h, is_drawing, is_stale, is_moving, antialiased_frame_ms = 0, 0, false, false, false, 0

			-- The light of the last picture that was asked for.
			local lit, smoothed = {}, 2 --: is(lit, List(Number))
			local function request()
				local now, seen = showing, view
				if not now or not seen or is_closed or wanted_w < 1 or wanted_h < 1 then return end
				if is_drawing then
					is_stale = true
					return
				end
				local w, h = wanted_w, wanted_h
				is_drawing, is_stale = true, false
				local projection = cameras.project(seen, w, h, now.bounds_min, now.bounds_max)
				local set = around.get_theme("model", around.resource).model
				local how = opens(set)
				lit, smoothed = how.light, how.smooth or 2
				local full_samples_per_axis = smoothed
				local samples_per_axis = is_moving and antialiased_frame_ms > MAX_ANTIALIASED_MOVING_FRAME_MS and 1 or full_samples_per_axis
				projection.light, projection.smooth = lit, samples_per_axis
				now.draw(projection, w, h, function(is_new, stops, frame_draw_duration_ms)
					is_drawing = false
					if is_closed then return end
					if is_new then
						if frame_draw_duration_ms and samples_per_axis == full_samples_per_axis then antialiased_frame_ms = frame_draw_duration_ms
						elseif frame_draw_duration_ms then
							-- The time grows at most with the number of samples. So antialiasing isn't left out for long after a single slow frame.
							antialiased_frame_ms = min(antialiased_frame_ms, full_samples_per_axis ^ 2 * frame_draw_duration_ms)
						end
						if trouble then
							trouble = nil
							noted:record_change("says")
						end
					elseif stops ~= trouble then
						trouble = stops and "Can't show this model: " .. stops .. "."
						noted:record_change("says")
					end
					if is_stale or is_new and samples_per_axis ~= full_samples_per_axis and not is_moving then request() end
				end)
			end

			local rests = nil --: is(rests, Optional(timing.Timer))
			local function moved()
				local waiting = rests
				if waiting then timers:cancel_timer(waiting) end
				is_moving = true
				rests = timers:schedule_after(RESTS_MS, function()
					rests, is_moving = nil, false
					request()
				end)
			end

			-- avatar_animation: how the model's avatar moves, nil without one. avatar_computation: setting it up, or its
			-- step, while that's computed.
			local avatar_animation, avatar_animation_timer, last_avatar_animation_ms, avatar_computation = nil, nil, 0, nil
			--: is(avatar_animation, Optional(avatar_motion.AvatarMotion)); is(avatar_animation_timer, Optional(timing.Timer))
			--: is(avatar_computation, Optional(results.Operation))
			-- A file decides how long an avatar takes, so it's computed in slices. done(): once calculate has run or failed,
			-- unless the viewer is closed.
			local function run_avatar_computation(run_computation_in_slices, calculate, done)
				--: is(run_computation_in_slices, results.RunInSlices); is(calculate, Function({ Function({}, {}) }, {})); is(done, Function({}, {}))
				--: returns()
				avatar_computation = run_computation_in_slices(calculate, function(result)
					avatar_computation = nil
					if is_closed or result.discriminator == "stopped" then return end
					if result.discriminator == "failed" then
						avatar_animation, avatar_animation_trouble = nil, "Can't animate this model: " .. result.error_message .. "."
						noted:record_change("says")
						return done()
					end
					done()
				end)
			end
			-- Goes on by so much time, and shows the pose if it's another one. done(is_other): whether it is.
			local function advance_avatar_animation(elapsed_ms, done)
				--: is(elapsed_ms, Number); is(done, Function({ Boolean }, {}))
				--: returns()
				local avatar, now, dependencies = avatar_animation, showing, o.avatar_animation_dependencies
				local set_avatar_pose = now and now.set_avatar_pose
				if not avatar or not set_avatar_pose or not dependencies then return end
				local is_other = false
				run_avatar_computation(dependencies.run_computation_in_slices, function(pause) is_other = avatar.advance_motion_by_elapsed_ms(elapsed_ms, pause) end, function()
					if is_other then set_avatar_pose(avatar.get_avatar_pose()) end
					done(is_other)
				end)
			end
			local function wait_for_avatar_step()
				--: returns()
				local avatar = avatar_animation
				if not avatar or avatar.is_avatar_at_rest() then return end
				avatar_animation_timer = timers:schedule_after(AVATAR_STEP_INTERVAL_MS, function()
					avatar_animation_timer = nil
					if is_closed then return end
					local now_ms = o.now_ms()
					local elapsed_ms = now_ms - last_avatar_animation_ms
					last_avatar_animation_ms = now_ms
					advance_avatar_animation(elapsed_ms, function(is_other)
						if is_other then
							moved()
							request()
						end
						wait_for_avatar_step()
					end)
				end)
			end
			local function schedule_avatar_animation()
				--: returns()
				if is_closed or avatar_animation_timer or avatar_computation then return end
				last_avatar_animation_ms = o.now_ms()
				wait_for_avatar_step()
			end
			-- Where the avatar's eyes can look at.
			local function tell_viewer_position()
				local avatar, seen, now = avatar_animation, view, showing
				if avatar and seen and now then avatar.set_viewer_position(cameras.project(seen, 1, 1, now.bounds_min, now.bounds_max).eye_position) end
			end
			-- The view went around the model by this much, which turns the model in front of the viewer the other way.
			local function turn_avatar(view_yaw)
				--: is(view_yaw, Number)
				--: returns()
				local avatar = avatar_animation
				if avatar then avatar.turn_model_by_radians(-view_yaw) end
			end

			local function look(new)
				--: is(new, cameras.View)
				--: returns()
				view = new
				tell_viewer_position()
				schedule_avatar_animation()
				request()
				around.on_state_changed()
			end
			-- held: what the drag that is going on does, and where the pointer was last.
			local held, held_x, held_y, asks = nil, 0, 0, true
			--: is(held, Optional(String))
			local wheel = function(_, _, _) end
			--: is(wheel, Function({ Number, Number, Number }, {}))
			local function point(p)
				--: is(p, controls.PointerInput)
				--: returns(Boolean)
				local seen = view
				if p.discriminator == "wheel" and seen then
					-- With Ctrl it never comes here: the control's zoom has it (ui.input).
					if p.scroll_dy == 0 or around.drag_of("content:" .. (p.is_shift_pressed and "shift+" or "") .. "wheel") ~= "zoom view" then return false end
					wheel(p.scroll_dy, p.x, p.y)
					return true
				elseif p.discriminator == "press" and seen then
					if p.button == "right" then return false end
					local does = around.drag_of("content:" .. (p.button == "middle" and "middle+" or p.is_shift_pressed and "shift+" or p.is_ctrl_pressed and "ctrl+" or "") .. "drag")
					if does ~= "turn view" and does ~= "pan view" then return false end
					held, held_x, held_y = does, p.x, p.y
					return true
				elseif p.discriminator == "move" and held and seen then
					local dx, dy = (p.x - held_x) / max(1, p.element_height), (p.y - held_y) / max(1, p.element_height)
					held_x, held_y = p.x, p.y
					if dx ~= 0 or dy ~= 0 then
						moved()
						if held == "turn view" and standing ~= 0 then
							standing = 0
							noted:record_change("camera")
						end
						if held == "turn view" then turn_avatar(-dx * TURN) end
						look(held == "turn view" and cameras.orbit_view(seen, -dx * TURN, dy * TURN) or cameras.move(seen, -dx, dy))
					end
					return true
				elseif p.discriminator == "release" and held then
					held = nil
					return true
				end
				return false
			end
			local size_w, size_h = 1, 1
			local function zoom_at(by, x, y)
				--: is(by, Number); is(x, Number); is(y, Number)
				--: returns()
				local seen, now = view, showing
				if not seen or not now then return end
				local new = cameras.zoom(seen, by, (2 * x - size_w) / size_h, (2 * y - size_h) / size_h)
				local away, size = new.orthographic_half_height or new.distance, cameras.measure(now.bounds_min, now.bounds_max)
				local shown = 2 * (new.orthographic_half_height or new.distance * math.tan(new.field / 2))
				if not (away > size * NEAREST) or by < 1 and not (shown < size * WIDEST) then return end
				moved()
				look(new)
			end
			wheel = function(dy, x, y) zoom_at(1.01 ^ -max(-20, min(20, dy)), x, y) end
			local is = { role = "img", name = around.resource.name, is_focusable = true, is_focus_requested = true, on_pointer_input = function(p)
				size_w, size_h = p.element_width, p.element_height
				return point(p)
			end, pan_by = function(dx, dy)
				local seen = view
				if not seen then return end
				moved()
				look(cameras.move(seen, -dx / max(1, size_h), dy / max(1, size_h)))
			end, can_pan = function() return view ~= nil end, zoom_at = function(dy, x, y) wheel(dy, x, y) end, on_focus_change = function() asks = false end }
			--: is(is, controls.ControlProperties)
			local document = opened.surface(function()
				is.is_focus_requested = asks
				return is
			end, function(w, h)
				wanted_w, wanted_h = w, h
				request()
			end)

			-- flying: the held ids of FLIES. Several at once add up, and a diagonal is as fast as a straight line.
			-- held_turns: by id of TURN_DIRECTIONS, whether its key is still down, and how far it has to turn even if it isn't (radians).
			local flying, held_turns, is_faster, held_move_timer, last_held_move_ms = {}, {}, false, nil, 0
			--: is(flying, Set(String)); is(held_turns, Map(String, { is_turn_key_down = Boolean, owed_radians = Number })); is(held_move_timer, Optional(timing.Timer))
			local function move_view_by_held_keys()
				held_move_timer = nil
				local seen = view
				if is_closed or not seen or next(flying) == nil and next(held_turns) == nil then return end
				local now = o.now_ms()
				local seconds = min(LONGEST_MS, now - last_held_move_ms) / 1000
				last_held_move_ms = now
				local yaw, pitch, finished = 0, 0, {} --: is(finished, List(String))
				for id, held_turn in pairs(held_turns) do
					local direction = TURN_DIRECTIONS[id] or {}
					local angle = TURN_RADIANS_PER_SECOND * seconds
					if not held_turn.is_turn_key_down then angle = min(angle, held_turn.owed_radians) end
					held_turn.owed_radians = max(0, held_turn.owed_radians - angle)
					yaw, pitch = yaw + (direction[1] or 0) * angle, pitch + (direction[2] or 0) * angle
					if not held_turn.is_turn_key_down and held_turn.owed_radians <= 0 then finished[#finished + 1] = id end
				end
				for _, id in ipairs(finished) do held_turns[id] = nil end
				local right, up, forward = 0, 0, 0
				for id in pairs(flying) do
					local by = FLIES[id] or {}
					right, up, forward = right + (by[1] or 0), up + (by[2] or 0), forward + (by[3] or 0)
				end
				local new = seen
				if yaw ~= 0 or pitch ~= 0 then
					if standing ~= 0 then
						standing = 0
						noted:record_change("camera")
					end
					new = cameras.orbit_view(new, yaw, pitch)
					turn_avatar(yaw)
				end
				local long = math.sqrt(right * right + up * up + forward * forward)
				if long > 0 then
					local by = (new.orthographic_half_height and 2 * new.orthographic_half_height or new.distance) * FLY * (is_faster and FASTER or 1) * seconds / long
					new = cameras.fly(new, right * by, up * by, forward * by)
				end
				if new ~= seen then
					moved()
					look(new)
				end
				if next(flying) ~= nil or next(held_turns) ~= nil then held_move_timer = timers:schedule_after(HELD_MOVE_INTERVAL_MS, move_view_by_held_keys) end
			end
			local function schedule_held_key_moves()
				if held_move_timer then return end
				last_held_move_ms = o.now_ms()
				held_move_timer = timers:schedule_after(HELD_MOVE_INTERVAL_MS, move_view_by_held_keys)
			end
			local function hold(id, is_down)
				--: is(id, String); is(is_down, Boolean)
				--: returns(Boolean)
				if id == "fly faster" then
					is_faster = is_down
					return view ~= nil
				end
				if not view then return false end
				if TURN_DIRECTIONS[id] then
					local held_turn = held_turns[id]
					if is_down then
						held_turns[id] = { is_turn_key_down = true, owed_radians = (held_turn and held_turn.owed_radians or 0) + STEP }
						schedule_held_key_moves()
					elseif held_turn then
						held_turn.is_turn_key_down = false
						if held_turn.owed_radians <= 0 then held_turns[id] = nil end
					end
					return true
				end
				if not FLIES[id] then return false end
				if is_down then
					flying[id] = true
					schedule_held_key_moves()
				else
					flying[id] = nil
				end
				return true
			end

			local function stand(index)
				--: is(index, Number)
				--: returns()
				local now, camera = showing, opened.cameras[index]
				if not now or not camera then return end
				standing = index
				noted:record_change("camera")
				look(cameras.view_from_camera(camera.pose, camera.field, now.bounds_min, now.bounds_max, camera.orthographic_half_height > 0 and camera.orthographic_half_height or nil))
			end
			local function reset()
				local first = opening
				if not first then return end
				standing = 0
				noted:record_change("camera")
				look(first)
			end
			local function turn(by_yaw, by_pitch)
				--: is(by_yaw, Number); is(by_pitch, Number)
				--: returns()
				local seen = view
				if not seen then return end
				if standing ~= 0 then
					standing = 0
					noted:record_change("camera")
				end
				turn_avatar(by_yaw)
				look(cameras.orbit_view(seen, by_yaw, by_pitch))
			end

			local chooser = { id = "camera", label = around.label("camera") or "Camera", get_value_text = function()
				noted:record_read("camera")
				local camera = opened.cameras[standing]
				return camera and camera.name or nil
			end, is_always_visible = function() return false end, clear_value = nil, text_field = nil, list_groups = function()
				noted:record_read("camera")
				local choices = { { id = "0", label = "Orbit", is_checked = standing == 0 } }
				--: is(choices, List(choosers.ChooserChoice))
				for index, camera in ipairs(opened.cameras) do choices[#choices + 1] = { id = ("%d"):format(index), label = camera.name, is_checked = standing == index } end
				return { { label = "", discriminator = "one", choices = choices } }
			end, select_choice = function(id)
				if id == "0" then return reset() end
				for index in ipairs(opened.cameras) do if id == ("%d"):format(index) then return stand(index) end end
			end }
			--: is(chooser, choosers.Chooser)
			local has_cameras = #opened.cameras > 0

			local avatar_scene = opened.avatar_scene
			local behavior = avatar_scene and avatar_scene.avatar
			local chosen_expression_index, is_gaze_following = 0, true
			local selectable_expression_indices = {} --: is(selectable_expression_indices, List(Number))
			for index, expression in ipairs(behavior and behavior.avatar_expressions or {}) do
				if not GAZE_PRESETS[expression.preset] then selectable_expression_indices[#selectable_expression_indices + 1] = index end
			end
			local function choose_expression(index)
				--: is(index, Number)
				--: returns()
				chosen_expression_index = index
				noted:record_change("expression")
				local avatar = avatar_animation
				if avatar then avatar.set_chosen_expression(index) end
				schedule_avatar_animation()
			end
			local function choose_gaze(is_following)
				--: is(is_following, Boolean)
				--: returns()
				is_gaze_following = is_following
				noted:record_change("gaze")
				local avatar = avatar_animation
				if avatar then avatar.set_gaze_follows_viewer(is_following) end
				schedule_avatar_animation()
			end
			local expression_chooser = { id = "model_expression", label = around.label("model_expression") or "Expression", get_value_text = function()
				noted:record_read("expression")
				local expression = behavior and behavior.avatar_expressions[chosen_expression_index]
				return expression and expression.expression_name or nil
			end, is_always_visible = function() return false end, clear_value = nil, text_field = nil, list_groups = function()
				noted:record_read("expression")
				local choices = { { id = "0", label = "None", is_checked = chosen_expression_index == 0 } }
				--: is(choices, List(choosers.ChooserChoice))
				for _, index in ipairs(selectable_expression_indices) do
					local expression = behavior and behavior.avatar_expressions[index]
					if expression then choices[#choices + 1] = { id = ("%d"):format(index), label = expression.expression_name, is_checked = chosen_expression_index == index } end
				end
				return { { label = "", discriminator = "one", choices = choices } }
			end, select_choice = function(id)
				if id == "0" then return choose_expression(0) end
				for _, index in ipairs(selectable_expression_indices) do if id == ("%d"):format(index) then return choose_expression(index) end end
			end }
			--: is(expression_chooser, choosers.Chooser)
			local gaze_chooser = { id = "model_gaze", label = around.label("model_gaze") or "Eyes", get_value_text = function()
				noted:record_read("gaze")
				return not is_gaze_following and "Look ahead" or nil
			end, is_always_visible = function() return false end, clear_value = nil, text_field = nil, list_groups = function()
				noted:record_read("gaze")
				return { { label = "", discriminator = "one", choices = { { id = "viewer", label = "Look at viewer", is_checked = is_gaze_following }, { id = "ahead", label = "Look ahead", is_checked = not is_gaze_following } } } }
			end, select_choice = function(id) choose_gaze(id == "viewer") end }
			--: is(gaze_chooser, choosers.Chooser)

			local function behind()
				--: returns(String)
				return around.tried_background() and "color" or around.get_theme("model", around.resource).behind
			end
			local function action(id, run)
				--: is(id, String); is(run, Function({}, {}))
				--: returns(invoking.Action)
				return { id = id, required_parameters = {}, run = function(_, context)
					run()
					context.finish()
				end }
			end

			opened.create_renderer(function(now, stops)
				if is_closed then return end
				if not now then
					trouble = "Can't show this model: " .. (stops or "it can't be drawn") .. "."
					return noted:record_change("says")
				end
				showing = now
				local set = around.get_theme("model", around.resource).model
				local how = opens(set)
				local first, camera = cameras.frame(now.bounds_min, now.bounds_max, how.field, opened.front), opened.cameras[1]
				local stored = view_of(around.saved_state, cameras.measure(now.bounds_min, now.bounds_max))
				opening, view = first, stored or first
				if camera and not stored and how.file_camera then
					standing, view = 1, cameras.view_from_camera(camera.pose, camera.field, now.bounds_min, now.bounds_max, camera.orthographic_half_height > 0 and camera.orthographic_half_height or nil)
				end
				now.subscribe_to_changes(function()
					noted:record_change("says")
					request()
				end)
				noted:record_change("says")
				local dependencies = o.avatar_animation_dependencies
				if not avatar_scene or not now.set_avatar_pose or not dependencies then return request() end
				local created = nil --: is(created, Optional(avatar_motion.AvatarMotion))
				run_avatar_computation(dependencies.run_computation_in_slices, function(pause) created = dependencies.create_avatar_motion(avatar_scene, o.now_ms, pause) end, function()
					local avatar = created
					if not avatar then return request() end
					avatar_animation = avatar
					-- What was chosen while it was set up.
					avatar.set_chosen_expression(chosen_expression_index)
					avatar.set_gaze_follows_viewer(is_gaze_following)
					tell_viewer_position()
					advance_avatar_animation(0, function()
						request()
						schedule_avatar_animation()
					end)
				end)
			end)

			told({ page = function()
				local name = around.resource.name
				-- The settings may have changed the light.
				local set = around.get_theme("model", around.resource).model
				local how = opens(set)
				local light, is_other = how.light, (how.smooth or 2) ~= smoothed
				for i = 1, 6 do is_other = is_other or light[i] ~= lit[i] end
				if is_other and #lit > 0 then request() end
				noted:record_read("says")
				local sheet, top = around.get_theme("model", around.resource).picture(behind(), around.tried_background()), {} --: is(top, List(things.PageElement))
				local now = showing
				local load = now and now.load
				if load then
					top[#top + 1] = { discriminator = "text", key = "still", style_rule = sheet.trouble, text = STILL }
					top[#top + 1] = { discriminator = "group", key = "still ways", style_rule = sheet.both, children = { { discriminator = "button", key = "model_load_anyway", style_rule = sheet.choice, text = around.label("model_load_anyway"), press = load } } }
				end
				return { title = name, style_sheet = sheet, header_elements = top, main_element = { discriminator = "document", key = "model", document_name = "model", accessible_name = name } }
			end, documents = function() return document end, size = function(w, h)
				return min(WIDE, w or WIDE), min(HIGH, h or HIGH)
			end, zoom = function(by)
				if by then zoom_at(by, size_w / 2, size_h / 2) else reset() end
			end, about = function()
				noted:record_read("says")
				-- What isn't worth a notice, but is to be seen: fewer pixels in its textures than the file has.
				local now, out = showing, nil --: is(out, Optional(String))
				for _, lack in ipairs(now and now.warnings or opened.warnings) do
					if lack.is_mark then out = out and out .. " · " .. lack.text or lack.text end
				end
				return out
			end, hold = hold, behind = behind, takes = function()
				-- As a picture with clear parts: where nothing of the model is drawn, the pointer goes to what is behind the window.
				if behind() ~= "nothing" then return nil end
				return {}
			end, get_status_message = function()
				noted:record_read("says")
				if trouble or avatar_animation_trouble then return trouble or avatar_animation_trouble end
				local now = showing
				for _, lack in ipairs(now and now.warnings or opened.warnings) do
					if not lack.is_minor and not lack.is_mark then return lack.text end
				end
				return nil
			end, serialize_state = function()
				local seen = view
				return seen and view_json(seen) or around.saved_state or { discriminator = "null" }
			end, choosers = function()
				noted:record_read("says")
				local all = {} --: is(all, List(choosers.Chooser))
				if has_cameras then all[#all + 1] = chooser end
				if avatar_animation and #selectable_expression_indices > 0 then all[#all + 1] = expression_chooser end
				if avatar_animation and behavior and behavior.gaze then all[#all + 1] = gaze_chooser end
				return all
			end, actions = function()
				if not view then return {} end
				local all = { action("reset_view", reset), action("turn_left", function() turn(-STEP, 0) end), action("turn_right", function() turn(STEP, 0) end),
					action("turn_up", function() turn(0, STEP) end), action("turn_down", function() turn(0, -STEP) end) }
				local now = showing
				local load = now and now.load
				if load then all[#all + 1] = action("model_load_anyway", load) end
				local change = around.change_model
				if not change then return all end
				-- Each changes what the settings say of this model, from what counts for it now. of: that setting. is_field: it's the field of view.
				local function step(id, of, by, least, most, turns, is_field)
					--: is(id, String); is(of, Function({ declared_settings.Model }, { declared.Setting(Number) })); is(by, Number); is(least, Number); is(most, Number); is(turns, Boolean); is(is_field, Boolean)
					--: returns()
					all[#all + 1] = action(id, function()
						local new = of(around.get_theme("model", around.resource).model).value + by
						if turns then new = (new - least) % (most - least) + least else new = max(least, min(most, new)) end
						-- The file says 19.377, not 19.377467707849391.
						new = floor(new * 1000 + 0.5) / 1000
						change(function(own) return of(own).create_change(new) end)
						local seen = view
						if is_field and seen and not seen.pose and not seen.orthographic_half_height then
							look(cameras.zoom({ target = seen.target, yaw = seen.yaw, pitch = seen.pitch, distance = seen.distance, field = new * pi / 180, pose = nil, orthographic_half_height = nil }, 1, 0, 0))
						end
					end)
				end
				local function light(own)
					--: is(own, declared_settings.Model)
					--: returns(declared.Setting(Number))
					return own.directional_light_intensity
				end
				local function ambient(own)
					--: is(own, declared_settings.Model)
					--: returns(declared.Setting(Number))
					return own.ambient_light_intensity
				end
				local function side(own)
					--: is(own, declared_settings.Model)
					--: returns(declared.Setting(Number))
					return own.directional_light_azimuth_degrees
				end
				local function height(own)
					--: is(own, declared_settings.Model)
					--: returns(declared.Setting(Number))
					return own.directional_light_elevation_degrees
				end
				local function field(own)
					--: is(own, declared_settings.Model)
					--: returns(declared.Setting(Number))
					return own.camera_vertical_field_of_view_degrees
				end
				local function samples(own)
					--: is(own, declared_settings.Model)
					--: returns(declared.Setting(Number))
					return own.supersampling_per_axis
				end
				step("model_light_stronger", light, 0.25, 0, 10, false, false)
				step("model_light_weaker", light, -0.25, 0, 10, false, false)
				step("model_around_stronger", ambient, 0.25, 0, 10, false, false)
				step("model_around_weaker", ambient, -0.25, 0, 10, false, false)
				step("model_light_left", side, -15, -180, 180, true, false)
				step("model_light_right", side, 15, -180, 180, true, false)
				step("model_light_higher", height, 15, -90, 90, false, false)
				step("model_light_lower", height, -15, -90, 90, false, false)
				step("model_wider", field, 5, 1, 170, false, true)
				step("model_narrower", field, -5, 1, 170, false, true)
				step("model_smoother", samples, 1, 1, 3, false, false)
				step("model_rougher", samples, -1, 1, 3, false, false)
				all[#all + 1] = action("model_file_camera", function() change(function(own) return own.open_at_first_file_camera.create_change(not around.get_theme("model", around.resource).model.open_at_first_file_camera.value) end) end)
				return all
			end, check_for_changes = function() end, close = function(done)
				is_closed = true
				local waiting, computing = avatar_animation_timer, avatar_computation
				if waiting then timers:cancel_timer(waiting) end
				if computing then computing.cancel() end
				opened.close()
				done()
			end })
		end)
	end
	local function small(_, _, side, told, of)
		--: is(side, Number); is(told, Function({ Optional(way.Thumbnail) }, {})); is(of, way.ThumbnailRequest)
		--: returns()
		if not is_model(of.name) then return told(nil) end
		o.opener.create_thumbnail(side, told, of)
	end
	local own = { id = "model", supported_type_name = "files.file.File", open = open, create_thumbnail = small } --: is(own, way.Viewer)
	return own
end

return M
