-- Opens models for pdog.viewers.model in a page: the browser draws them itself with WebGL 2, from what the computer
-- sends of the file (pdog.model_views, model_3d.sent), so turning one asks the computer nothing. pdog.opening_models is the one for windows.
--
--   opening_models({ browser, models, buffers, file_of, canvas_shown, picture_at }) -> an Opener
--     models(told): told(the ModelViews), which were made with buffers.side. file_of(part) -> the File that a Thing is
--     canvas_shown(is, wants, put) -> a document that is a canvas of the page: put(canvas) when it's there, wants(w, h) when it has this size
--     picture_at(address, w, h) -> the picture at this address, as the page has pictures
--
-- What arrives: the description, then the run of vertices and the run of indices in pieces, into one buffer of the graphics
-- card each, and a part is drawn as soon as its bytes are there. Then all pictures small, then each as sharp as this
-- device shows it. The surface's color comes from model_3d.shading, as on the computer's card.
-- A picture is drawn into a frame of the module's own and copied to the canvas, as the canvas's own depth has 24 bits and no choice.
-- Depth: where the browser has EXT_clip_control, as on the computer's card (model_3d.camera): 32-bit floats, 1 at the nearest toward 0 far away, with no far end.
-- Elsewhere the usual one of WebGL, from a near and a far distance around the scene; the nearest thousandth of the far distance isn't drawn then.
local asking = require("browser_client.resource_requests")
local browsers = require("web.browser")
local cameras = require("model_3d.camera")
local controls = require("ui.control")
local files = require("files.file")
local folds = require("model_3d.scene_normalization")
local model_views = require("pdog.model_views")
local model_way = require("pdog.viewers.model")
local pixel_images = require("draw.pixel_image")
local results = require("results")
local shading = require("model_3d.shading")
local shown = require("ui.window_renderer")
local thing = require("pdog.resource")
local way = require("pdog.viewer")

local floor, max, min, sqrt = math.floor, math.max, math.min, math.sqrt

-- As pdog.drawing_models takes them for a picture.
local LARGEST, MOST_PIXELS = 8192, 2 ^ 24
-- How many pieces are on their way at once: a browser has six connections to the computer, and the page needs some.
local AT_ONCE = 2
-- What a page loads and holds of one model if the computer doesn't say (bytes).
local USUAL = { geometry_bytes = 64 * 1024 * 1024, texture_bytes = 64 * 1024 * 1024 } --: is(USUAL, model_views.Limits)
-- The side of the picture that stands for a model that isn't loaded.
local STILL = 1024
-- For so long a model isn't seen when its context is given back (ms).
local HIDDEN_MS = 5000
-- The nearest that is drawn, as a part of the farthest.
local NEAREST = 1e-3

--: Options = { browser = browsers.Window, models = Function({ Function({ model_views.ModelViews }, {}) }, {}), buffers = asking.Buffers, file_of = Function({ thing.Resource }, { files.File }),
--:     canvas_shown = Function({ Function({}, { controls.ControlProperties }), Function({ Number, Number }, {}), Function({ browsers.HTMLCanvasElement }, {}) }, { shown.DocumentView }),
--:     picture_at = Function({ String, Number, Number }, { pixel_images.PixelImage }) }
--: is_data_type(Options)
-- What the program's uniforms are called there.
--: Uniforms = Map(String, browsers.WebGLUniformLocation)
-- On the card: the two buffers, and how many bytes of each run are there from its start.
--: Card = { gl = browsers.WebGL2RenderingContext, program = browsers.WebGLProgram, uniforms = Uniforms, vertices = browsers.WebGLBuffer, indices = browsers.WebGLBuffer,
--:     textures = Map(Number, browsers.WebGLTexture), clip = Optional(browsers.WebGLExtension), frame = Optional(Frame) }
-- What is drawn into: of so many pixels, with so many samples for each.
--: Frame = { buffer = browsers.WebGLFramebuffer, color = browsers.WebGLRenderbuffer, depth = browsers.WebGLRenderbuffer, w = Number, h = Number, samples = Number }
-- w, h: of the whole picture in the file. sharp: the side that is asked for.
-- The picture of a model that isn't loaded. size: the uniform of how much of the canvas it fills.
--: Still = { program = browsers.WebGLProgram, size = Optional(browsers.WebGLUniformLocation), quad = browsers.WebGLBuffer, texture = browsers.WebGLTexture, w = Number, h = Number }
--: Pictured = { image = Number, w = Number, h = Number, sharp = Number }

local VERTEX = [[#version 300 es
layout(location = 0) in vec3 a_position;
layout(location = 1) in vec3 a_normal;
layout(location = 2) in vec2 a_uv;
layout(location = 3) in vec4 a_color;
uniform mat4 to_screen;
uniform mat4 matrix;
out vec3 place;
out vec3 normal;
out vec2 uv;
out vec4 color;
void main() {
	vec4 in_scene = matrix * vec4(a_position, 1.0);
	place = in_scene.xyz;
	// The cofactors turn a normal as the matrix turns the surface, also where it stretches unevenly.
	mat3 linear = mat3(matrix);
	normal = a_normal == vec3(0.0) ? a_normal : mat3(cross(linear[1], linear[2]), cross(linear[2], linear[0]), cross(linear[0], linear[1])) * a_normal;
	uv = a_uv;
	color = a_color;
	gl_Position = to_screen * in_scene;
}
]]
local FRAGMENT = "#version 300 es\nprecision highp float;\n" .. shading.glsl .. [[
in vec3 place;
in vec3 normal;
in vec2 uv;
in vec4 color;
uniform vec4 base;
uniform sampler2D picture;
uniform float textured;
uniform vec3 uv_across;
uniform vec3 uv_down;
// 0: opaque, 1: mask, 2: blend
uniform float alpha_mode;
uniform float cutoff;
uniform float sides;
uniform float unlit;
uniform float turned;
uniform vec3 eye;
uniform vec3 light;
// How strong the light is, and the light from everywhere above and below.
uniform vec3 lights;
out vec4 result;
void main() {
	// A matrix that mirrors turns each triangle around.
	bool is_front = gl_FrontFacing != (turned != 0.0);
	if (!is_front && sides != 2.0) discard;
	vec4 own = base * color;
	// The picture is stored as sRGB, so what is read is linear.
	if (textured != 0.0) own *= texture(picture, vec2(dot(uv_across, vec3(uv, 1.0)), dot(uv_down, vec3(uv, 1.0))));
	result = surface(own, alpha_mode == 1.0, cutoff, alpha_mode == 2.0, unlit != 0.0, is_front, place, normal, eye, light, lights.x, lights.y, lights.z);
}
]]
local STILL_VERTEX = [[#version 300 es
layout(location = 0) in vec2 corner;
uniform vec2 size;
out vec2 at;
void main() {
	at = corner * vec2(0.5, -0.5) + 0.5;
	gl_Position = vec4(corner * size, 0.0, 1.0);
}
]]
local STILL_FRAGMENT = [[#version 300 es
precision mediump float;
in vec2 at;
uniform sampler2D picture;
out vec4 result;
void main() {
	result = texture(picture, at);
}
]]
local UNIFORMS = { "to_screen", "matrix", "base", "picture", "textured", "uv_across", "uv_down", "alpha_mode", "cutoff", "sides", "unlit", "turned", "eye", "light", "lights" }
--: is(UNIFORMS, List(String))
local ALPHAS = { opaque = 0, mask = 1, blend = 2 }
--: is(ALPHAS, Map(String, Number))

-- to_screen for WebGL's clip space (y up, depth from -1 at `near` to 1 at `far`), from one for the card (model_3d.camera).
local function for_gl(to_screen, eye, least, most)
	--: is(to_screen, List(Number)); is(eye, List(Number)); is(least, List(Number)); is(most, List(Number))
	--: returns(List(Number))
	local function at(i)
		--: is(i, Number)
		--: returns(Number)
		return to_screen[i] or 0
	end
	local a, b, c, d = at(4), at(8), at(12), at(16)
	if a == 0 and b == 0 and c == 0 then
		-- Without perspective the card's depth is a line from 1 to 0.
		return { at(1), -at(2), -2 * at(3), a, at(5), -at(6), -2 * at(7), b, at(9), -at(10), -2 * at(11), c, at(13), -at(14), 1 - 2 * at(15), d }
	end
	local away, radius = 0, 0
	for axis = 1, 3 do
		local low, high = least[axis] or 0, most[axis] or 0
		local from_middle, half = (eye[axis] or 0) - (low + high) / 2, (high - low) / 2
		away, radius = away + from_middle * from_middle, radius + half * half
	end
	away, radius = sqrt(away), sqrt(radius)
	local far = (away + radius) * 1.01
	local near = max((away - radius) * 0.99, far * NEAREST)
	local by, plus = (far + near) / (far - near), -2 * far * near / (far - near)
	return { at(1), -at(2), by * a, a, at(5), -at(6), by * b, b, at(9), -at(10), by * c, c, at(13), -at(14), by * d + plus, d }
end

-- to_screen for WebGL's clip space with the depth as the card has it, which EXT_clip_control makes possible: only y is the other way up.
local function for_reversed(to_screen)
	--: is(to_screen, List(Number))
	--: returns(List(Number))
	local function at(i)
		--: is(i, Number)
		--: returns(Number)
		return to_screen[i] or 0
	end
	return { at(1), -at(2), at(3), at(4), at(5), -at(6), at(7), at(8), at(9), -at(10), at(11), at(12), at(13), -at(14), at(15), at(16) }
end

return function(o)
	--: is(o, Options)
	local browser = o.browser
	local function drop_frame(now)
		--: is(now, Card)
		--: returns()
		local frame = now.frame
		now.frame = nil
		if not frame then return end
		now.gl.deleteFramebuffer(frame.buffer)
		now.gl.deleteRenderbuffer(frame.color)
		now.gl.deleteRenderbuffer(frame.depth)
	end
	-- The frame of this size that is drawn into, bound; nil if the browser makes none.
	local function frame_of(now, w, h, smooth)
		--: is(now, Card); is(w, Number); is(h, Number); is(smooth, Number)
		--: returns(Optional(Frame))
		local gl, frame = now.gl, now.frame
		local samples = smooth > 1 and min(4, gl.getParameter(gl.MAX_SAMPLES)) or 0
		if frame and frame.w == w and frame.h == h and frame.samples == samples then
			gl.bindFramebuffer(gl.FRAMEBUFFER, frame.buffer)
			return frame
		end
		drop_frame(now)
		local buffer, color, depth = gl.createFramebuffer(), gl.createRenderbuffer(), gl.createRenderbuffer()
		if not buffer or not color or not depth then return nil end
		gl.bindRenderbuffer(gl.RENDERBUFFER, color)
		gl.renderbufferStorageMultisample(gl.RENDERBUFFER, samples, gl.RGBA8, w, h)
		gl.bindRenderbuffer(gl.RENDERBUFFER, depth)
		gl.renderbufferStorageMultisample(gl.RENDERBUFFER, samples, now.clip and gl.DEPTH_COMPONENT32F or gl.DEPTH_COMPONENT24, w, h)
		gl.bindFramebuffer(gl.FRAMEBUFFER, buffer)
		gl.framebufferRenderbuffer(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.RENDERBUFFER, color)
		gl.framebufferRenderbuffer(gl.FRAMEBUFFER, gl.DEPTH_ATTACHMENT, gl.RENDERBUFFER, depth)
		local made = { buffer = buffer, color = color, depth = depth, w = w, h = h, samples = samples } --: is(made, Frame)
		now.frame = made
		if gl.checkFramebufferStatus(gl.FRAMEBUFFER) ~= gl.FRAMEBUFFER_COMPLETE then
			drop_frame(now)
			return nil
		end
		return made
	end
	-- What was drawn into the frame, onto the canvas.
	local function present(now, frame)
		--: is(now, Card); is(frame, Frame)
		--: returns()
		local gl = now.gl
		gl.bindFramebuffer(gl.READ_FRAMEBUFFER, frame.buffer)
		gl.bindFramebuffer(gl.DRAW_FRAMEBUFFER, nil)
		gl.blitFramebuffer(0, 0, frame.w, frame.h, 0, 0, frame.w, frame.h, gl.COLOR_BUFFER_BIT, gl.NEAREST)
	end
	local function type_of(gl, kind)
		--: is(gl, browsers.WebGL2RenderingContext); is(kind, String)
		--: returns(Number)
		if kind == "int8" then return gl.BYTE elseif kind == "uint8" then return gl.UNSIGNED_BYTE elseif kind == "int16" then return gl.SHORT
		elseif kind == "uint16" then return gl.UNSIGNED_SHORT elseif kind == "uint32" then return gl.UNSIGNED_INT end
		return gl.FLOAT
	end
	local function program_of(gl, vertex_text, fragment_text)
		--: is(gl, browsers.WebGL2RenderingContext); is(vertex_text, String); is(fragment_text, String)
		--: returns(Optional(browsers.WebGLProgram), String)
		local program, vertex, fragment = gl.createProgram(), gl.createShader(gl.VERTEX_SHADER), gl.createShader(gl.FRAGMENT_SHADER)
		if not program or not vertex or not fragment then return nil, "WebGL couldn't create the shader program" end
		gl.shaderSource(vertex, vertex_text)
		gl.compileShader(vertex)
		gl.shaderSource(fragment, fragment_text)
		gl.compileShader(fragment)
		gl.attachShader(program, vertex)
		gl.attachShader(program, fragment)
		gl.linkProgram(program)
		if not gl.getProgramParameter(program, gl.LINK_STATUS) then
			return nil, "the shaders didn't compile: " .. (gl.getProgramInfoLog(program) or "") .. (gl.getShaderInfoLog(vertex) or "") .. (gl.getShaderInfoLog(fragment) or "")
		end
		return program, ""
	end
	-- The program and the two buffers, or nil and why not.
	local function begin(gl, vertex_bytes, index_bytes)
		--: is(gl, browsers.WebGL2RenderingContext); is(vertex_bytes, Number); is(index_bytes, Number)
		--: returns(Optional(Card), String)
		local program, why = program_of(gl, VERTEX, FRAGMENT)
		local vertices, indices = gl.createBuffer(), gl.createBuffer()
		if not program then return nil, why end
		if not vertices or not indices then return nil, "WebGL couldn't create the buffers" end
		local uniforms = {} --: is(uniforms, Uniforms)
		for _, name in ipairs(UNIFORMS) do
			local at = gl.getUniformLocation(program, name)
			if at then uniforms[name] = at end
		end
		gl.bindBuffer(gl.ARRAY_BUFFER, vertices)
		gl.bufferData(gl.ARRAY_BUFFER, max(4, vertex_bytes), gl.STATIC_DRAW)
		gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, indices)
		gl.bufferData(gl.ELEMENT_ARRAY_BUFFER, max(4, index_bytes), gl.STATIC_DRAW)
		local card = { gl = gl, program = program, uniforms = uniforms, vertices = vertices, indices = indices, textures = {}, clip = gl.getExtension("EXT_clip_control"), frame = nil } --: is(card, Card)
		return card, ""
	end

	local function open(around, told)
		--: is(around, way.ViewerContext); is(told, Function({ Optional(model_way.OpenedModel), Optional(String) }, {}))
		--: returns()
		local file = o.file_of(around.viewed_part)
		o.models(function(own)
			own.limits(function(limited)
				local limits = limited.discriminator == "done" and limited.value or USUAL
				own.describe(file, function(read)
					if read.discriminator ~= "done" then return told(nil, results.error_message_from_result(read)) end
					local d = read.value
					local fold = { scale = d.scale, center = d.center } --: is(fold, folds.Fold)
					local lacks = {} --: is(lacks, List(model_way.ModelWarning))
					for i, lack in ipairs(d.warnings) do lacks[i] = { text = lack.text, is_minor = lack.is_minor } end
					local canvas, card, trouble = nil, nil, nil
					--: is(canvas, Optional(browsers.HTMLCanvasElement)); is(card, Optional(Card)); is(trouble, Optional(String))
					local is_closed, is_lost, round, is_started = false, false, 0, false
					local unwatch = function() end
					--: is(unwatch, Function({}, {}))
					-- Too much for this device to load by itself: a picture from the computer stands for it until the user wants it loaded.
					local is_heavy, still = d.vertex_bytes + d.index_bytes > limits.geometry_bytes, nil
					--: is(still, Optional(Still))
					-- How many bytes of each run are on the card from its start, which were asked for, and which pieces came.
					local have, asked, came = { [1] = 0, [2] = 0 }, { [1] = 0, [2] = 0 }, { [1] = {}, [2] = {} }
					--: is(have, Map(Number, Number)); is(asked, Map(Number, Number)); is(came, Map(Number, Set(Number)))
					local sizes = { d.vertex_bytes, d.index_bytes } --: is(sizes, List(Number))
					local hears = {} --: is(hears, List(Function({}, {})))
					local function tell()
						--: returns()
						for _, hear in ipairs(hears) do hear() end
					end
	
					local function put_picture(now, image, bitmap)
						--: is(now, Card); is(image, Number); is(bitmap, browsers.ImageBitmap)
						--: returns()
						local gl = now.gl
						local texture = now.textures[image] or gl.createTexture()
						if not texture then return end
						now.textures[image] = texture
						gl.bindTexture(gl.TEXTURE_2D, texture)
						gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, 0)
						gl.pixelStorei(gl.UNPACK_COLORSPACE_CONVERSION_WEBGL, gl.NONE)
						gl.texImage2D(gl.TEXTURE_2D, 0, gl.SRGB8_ALPHA8, gl.RGBA, gl.UNSIGNED_BYTE, bitmap)
						gl.generateMipmap(gl.TEXTURE_2D)
					end
					-- The bytes of a picture file onto the card. then_(whether it's there).
					local function decode(mine, image, bytes, then_)
						--: is(mine, Number); is(image, Number); is(bytes, browsers.TypedArray); is(then_, Function({ Boolean }, {}))
						--: returns()
						local kind = bytes.at(0) == 0x89 and "image/png" or "image/jpeg"
						browser.createImageBitmap(browser.Blob.new({ bytes }, { type = kind }), { premultiplyAlpha = "none", colorSpaceConversion = "none" })["then"](function(bitmap)
							local now = card
							if now and mine == round and not is_closed and not is_lost then put_picture(now, image, bitmap) end
							bitmap.close()
							then_(true)
						end, function() then_(false) end)
					end
					local function sharpen(mine, all)
						--: is(mine, Number); is(all, List(Pictured))
						--: returns()
						local now, shows = card, canvas
						if not now or not shows then return end
						local most = min(now.gl.getParameter(now.gl.MAX_TEXTURE_SIZE), max(256, 2 * max(shows.width, shows.height)))
						local function bytes_of(one)
							--: is(one, Pictured)
							--: returns(Number)
							local by = min(1, one.sharp / max(1, one.w, one.h))
							return one.w * by * one.h * by * 4 * 4 / 3
						end
						for _, one in ipairs(all) do one.sharp = min(most, max(one.w, one.h)) end
						while true do
							local total, largest = 0, nil --: is(largest, Optional(Pictured))
							for _, one in ipairs(all) do
								total = total + bytes_of(one)
								if not largest or bytes_of(one) > bytes_of(largest) then largest = one end
							end
							if total <= limits.texture_bytes or not largest or largest.sharp <= model_views.SMALL then break end
							largest.sharp = largest.sharp / 2
						end
						local function next_one(from)
							--: is(from, Number)
							--: returns()
							local found = from
							while (all[found] and all[found].sharp or model_views.SMALL + 1) <= model_views.SMALL do found = found + 1 end
							local at, one = found, all[found]
							if not one or mine ~= round or is_closed then return end
							own.texture({ file = file, image = one.image, size = floor(one.sharp) }, function(there)
								local buffer = there.discriminator == "done" and o.buffers.take(there.value) or nil
								if not buffer then return next_one(at + 1) end
								decode(mine, one.image, browser.Uint8Array.new(buffer), function(is_there)
									if is_there then tell() end
									next_one(at + 1)
								end)
							end)
						end
						next_one(1)
					end
					local function ask_pictures(mine)
						--: is(mine, Number)
						--: returns()
						if #d.images == 0 then return end
						own.small_textures(file, function(there)
							local buffer = there.discriminator == "done" and o.buffers.take(there.value) or nil
							if not buffer or mine ~= round or is_closed then return end
							local count = browser.Uint32Array.new(buffer.slice(0, 4)).at(0) or 0
							if 4 + 16 * count > buffer.byteLength then return end
							local head, at, all, missing, waits = browser.Uint32Array.new(buffer.slice(4, 4 + 16 * count)), 4 + 16 * count, {}, 0, 0
							--: is(all, List(Pictured))
							local function finish()
								--: returns()
								if waits > 0 then return end
								if missing > 0 then
									lacks[#lacks + 1] = { text = missing == 1 and "1 texture can't be loaded." or missing .. " textures can't be loaded.", is_minor = false }
								end
								tell()
								sharpen(mine, all)
							end
							waits = 1
							for i = 0, count - 1 do
								local image, w, h, size = head.at(4 * i) or 0, head.at(4 * i + 1) or 0, head.at(4 * i + 2) or 0, head.at(4 * i + 3) or 0
								if size > 0 and at + size <= buffer.byteLength then
									all[#all + 1] = { image = image, w = w, h = h, sharp = 0 }
									waits = waits + 1
									decode(mine, image, browser.Uint8Array.new(buffer.slice(at, at + size)), function(is_there)
										if not is_there then missing = missing + 1 end
										waits = waits - 1
										finish()
									end)
								else
									missing = missing + 1
								end
								at = at + size
							end
							waits = waits - 1
							finish()
						end)
					end
	
					-- Asks for the next piece of the run that is less far, until both are there.
					local function ask_more(mine)
						--: is(mine, Number)
						--: returns()
						if mine ~= round or is_closed then return end
						local run = 0
						for which = 1, 2 do
							local size, at = sizes[which] or 0, asked[which] or 0
							if at < size and (run == 0 or at / size < (asked[run] or 0) / max(1, sizes[run] or 0)) then run = which end
						end
						if run == 0 then return end
						local at = asked[run] or 0
						asked[run] = at + model_views.PIECE
						own.geometry({ file = file, is_indices = run == 2, start_byte = at }, function(there)
							local now = card
							if mine ~= round or is_closed or not now then return end
							local buffer = there.discriminator == "done" and o.buffers.take(there.value) or nil
							if not buffer then
								trouble = there.discriminator == "stopped" and "loading was canceled" or "its geometry couldn't be downloaded"
								return tell()
							end
							local gl = now.gl
							local target = run == 2 and gl.ELEMENT_ARRAY_BUFFER or gl.ARRAY_BUFFER
							gl.bindBuffer(target, run == 2 and now.indices or now.vertices)
							if at + buffer.byteLength <= max(4, sizes[run] or 0) then gl.bufferSubData(target, at, browser.Uint8Array.new(buffer)) end
							local set = came[run]
							if set then
								set[at] = true
								local there_to = have[run] or 0
								while set[there_to] do there_to = there_to + model_views.PIECE end
								have[run] = there_to
							end
							tell()
							if (have[1] or 0) >= d.vertex_bytes and (have[2] or 0) >= d.index_bytes then return ask_pictures(mine) end
							ask_more(mine)
						end)
					end
					local function ask_still(mine)
						--: is(mine, Number)
						--: returns()
						own.render_thumbnail({ file = file, max_size_px = STILL }, function(there)
							local buffer = there.discriminator == "done" and o.buffers.take(there.value) or nil
							if not buffer or mine ~= round or is_closed then return end
							browser.createImageBitmap(browser.Blob.new({ browser.Uint8Array.new(buffer) }, { type = "image/png" }))["then"](function(bitmap)
								local now = card
								if now and mine == round and is_heavy and not is_closed and not is_lost then
									local gl = now.gl
									local program, quad, texture = program_of(gl, STILL_VERTEX, STILL_FRAGMENT), gl.createBuffer(), gl.createTexture()
									if program and quad and texture then
										gl.bindBuffer(gl.ARRAY_BUFFER, quad)
										gl.bufferData(gl.ARRAY_BUFFER, 32, gl.STATIC_DRAW)
										gl.bufferSubData(gl.ARRAY_BUFFER, 0, browser.Float32Array.from({ -1, -1, 1, -1, -1, 1, 1, 1 }))
										gl.bindTexture(gl.TEXTURE_2D, texture)
										-- The browser has multiplied its colors with alpha, as the canvas wants them.
										gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, 0)
										gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, gl.RGBA, gl.UNSIGNED_BYTE, bitmap)
										gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR)
										gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE)
										gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE)
										still = { program = program, size = gl.getUniformLocation(program, "size"), quad = quad, texture = texture, w = bitmap.width, h = bitmap.height }
									end
								end
								bitmap.close()
								tell()
							end, function() end)
						end)
					end
					-- A new context has nothing: all is asked for again, and the browser has kept the answers.
					local function load(gl)
						--: is(gl, browsers.WebGL2RenderingContext)
						--: returns()
						round = round + 1
						have, asked, came = { [1] = 0, [2] = 0 }, { [1] = 0, [2] = 0 }, { [1] = {}, [2] = {} }
						local now, why = begin(gl, d.vertex_bytes, d.index_bytes)
						card = now
						if not now then
							trouble = why
							return
						end
						still = nil
						if is_heavy then return ask_still(round) end
						for _ = 1, AT_ONCE do ask_more(round) end
					end
					local function start()
						--: returns()
						local on = canvas
						if not on or is_started or trouble then return end
						is_started = true
						local gl = on.getContext("webgl2", { alpha = true, antialias = false, depth = false, premultipliedAlpha = true })
						if not gl then
							trouble = "this browser doesn't support WebGL 2"
							return
						end
						-- A browser has few contexts for all its pages. One that isn't seen for a while is given back, and what it had is asked for again
						-- when it's seen, from what the browser kept of the answers.
						local loser, waits, is_let_go = gl.getExtension("WEBGL_lose_context"), nil, false
						--: is(waits, Optional(browsers.Timer))
						local watching = browser.IntersectionObserver.new(function(entries)
							local last = entries[#entries]
							local is_seen = last ~= nil and last.isIntersecting
							browser.clearTimeout(waits)
							waits = nil
							if not loser or is_closed then return end
							if is_seen then
								if is_let_go then
									is_let_go = false
									loser.restoreContext()
								end
								return
							end
							waits = browser.setTimeout(function()
								if is_closed or is_lost or is_let_go then return end
								is_let_go = true
								loser.loseContext()
							end, HIDDEN_MS)
						end)
						local seen = browser.Element.of(on)
						if seen then watching.observe(seen) end
						unwatch = function()
							browser.clearTimeout(waits)
							watching.disconnect()
						end
						on.listen.webglcontextlost(function(event)
							event.preventDefault()
							is_lost, card = true, nil
							round = round + 1
						end)
						on.listen.webglcontextrestored(function()
							is_lost = false
							load(gl)
							tell()
						end)
						load(gl)
					end
	
					local function attribute(gl, at, run, parts)
						--: is(gl, browsers.WebGL2RenderingContext); is(at, Number); is(run, Optional(model_views.BufferAccessor)); is(parts, Number)
						--: returns()
						if not run then
							gl.disableVertexAttribArray(at)
							-- Without a color every corner is white, and without a normal the face is lit flat.
							local value = at == 3 and 1 or 0
							return gl.vertexAttrib4f(at, value, value, value, 1)
						end
						gl.enableVertexAttribArray(at)
						gl.vertexAttribPointer(at, min(parts, run.component_count), type_of(gl, run.component_type), run.is_normalized, run.stride, run.byte_offset)
					end
					local function wrap_of(gl, how)
						--: is(gl, browsers.WebGL2RenderingContext); is(how, String)
						--: returns(Number)
						return how == "clamp" and gl.CLAMP_TO_EDGE or how == "mirror" and gl.MIRRORED_REPEAT or gl.REPEAT
					end
					local function set_part(now, part)
						--: is(now, Card); is(part, model_views.MeshPrimitive)
						--: returns()
						local gl, uniforms = now.gl, now.uniforms
						attribute(gl, 0, part.position, 3)
						attribute(gl, 1, part.normal, 3)
						attribute(gl, 2, part.uv, 2)
						attribute(gl, 3, part.color, 4)
						local base, uv = part.base_color, part.uv_transform
						gl.uniform4f(uniforms.base, base[1] or 1, base[2] or 1, base[3] or 1, base[4] or 1)
						gl.uniform1f(uniforms.alpha_mode, ALPHAS[part.alpha_mode] or 0)
						gl.uniform1f(uniforms.cutoff, part.alpha_cutoff)
						gl.uniform1f(uniforms.sides, part.is_double_sided and 2 or 1)
						gl.uniform1f(uniforms.unlit, part.is_unlit and 1 or 0)
						local image = part.image
						local texture = part.uv and image and now.textures[image]
						gl.uniform1f(uniforms.textured, texture and 1 or 0)
						if texture then
							gl.bindTexture(gl.TEXTURE_2D, texture)
							gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, wrap_of(gl, part.wrap_u))
							gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, wrap_of(gl, part.wrap_v))
							local magnify, minify, between = part.magnify, part.minify, part.between_levels
							gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, magnify == "nearest" and gl.NEAREST or gl.LINEAR)
							local small = gl.LINEAR_MIPMAP_LINEAR
							if minify == "nearest" then small = between == "nearest" and gl.NEAREST_MIPMAP_NEAREST or between == "linear" and gl.NEAREST_MIPMAP_LINEAR or gl.NEAREST
							elseif minify == "linear" then small = between == "nearest" and gl.LINEAR_MIPMAP_NEAREST or between == "linear" and gl.LINEAR_MIPMAP_LINEAR or gl.LINEAR end
							gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, small)
							gl.uniform3f(uniforms.uv_across, uv[1] or 1, uv[3] or 0, uv[5] or 0)
							gl.uniform3f(uniforms.uv_down, uv[2] or 0, uv[4] or 1, uv[6] or 0)
						end
					end
	
					local function draw(projection, w, h, done)
						--: is(projection, cameras.Projection); is(w, Number); is(h, Number); is(done, Function({ Boolean, Optional(String), Optional(Number) }, {}))
						--: returns()
						start()
						local now, on = card, canvas
						if trouble then return done(false, trouble) end
						if not now or not on or is_lost or is_closed then return done(false, nil) end
						local gl, uniforms, clip = now.gl, now.uniforms, now.clip
						if on.width ~= w then on.width = w end
						if on.height ~= h then on.height = h end
						local frame = frame_of(now, w, h, projection.smooth or 2)
						if not frame then return done(false, "WebGL couldn't create the framebuffer") end
						if clip then clip.clipControlEXT(clip.LOWER_LEFT_EXT, clip.ZERO_TO_ONE_EXT) end
						gl.viewport(0, 0, w, h)
						gl.clearColor(0, 0, 0, 0)
						gl.clearDepth(clip and 0 or 1)
						gl.depthMask(true)
						gl.clear(gl.COLOR_BUFFER_BIT + gl.DEPTH_BUFFER_BIT)
						local picture = still
						if is_heavy then
							if picture then
								gl.disable(gl.DEPTH_TEST)
								gl.disable(gl.BLEND)
								gl.useProgram(picture.program)
								local by = min(w / picture.w, h / picture.h)
								gl.uniform2f(picture.size, picture.w * by / w, picture.h * by / h)
								gl.activeTexture(gl.TEXTURE0)
								gl.bindTexture(gl.TEXTURE_2D, picture.texture)
								gl.bindBuffer(gl.ARRAY_BUFFER, picture.quad)
								gl.enableVertexAttribArray(0)
								gl.vertexAttribPointer(0, 2, gl.FLOAT, false, 0, 0)
								for at = 1, 3 do gl.disableVertexAttribArray(at) end
								gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4)
							end
							present(now, frame)
							return done(true, nil)
						end
						gl.enable(gl.DEPTH_TEST)
						gl.depthFunc(clip and gl.GREATER or gl.LESS)
						gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA)
						gl.useProgram(now.program)
						local to_screen, eye = folds.folded(fold, projection.to_screen, projection.eye_position)
						gl.uniformMatrix4fv(uniforms.to_screen, false, clip and for_reversed(to_screen) or for_gl(to_screen, projection.eye_position, d.bounds_min, d.bounds_max))
						gl.uniform3f(uniforms.eye, eye[1] or 0, eye[2] or 0, eye[3] or 0)
						local light = projection.light or shading.LIGHT
						gl.uniform3f(uniforms.light, light[1] or 0, light[2] or 0, light[3] or 0)
						gl.uniform3f(uniforms.lights, light[4] or 0, light[5] or 0, light[6] or 0)
						gl.uniform1i(uniforms.picture, 0)
						gl.activeTexture(gl.TEXTURE0)
						gl.bindBuffer(gl.ARRAY_BUFFER, now.vertices)
						gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, now.indices)
						local last = 0
						for _, one in ipairs(d.draw_calls) do
							local part = d.mesh_primitives[one.primitive_index]
							if part and part.vertex_end <= (have[1] or 0) and part.index_end <= (have[2] or 0) then
								if one.primitive_index ~= last then
									set_part(now, part)
									last = one.primitive_index
									if part.alpha_mode == "blend" then
										gl.enable(gl.BLEND)
										gl.depthMask(false)
									else
										gl.disable(gl.BLEND)
										gl.depthMask(true)
									end
								end
								gl.uniformMatrix4fv(uniforms.matrix, false, one.matrix)
								gl.uniform1f(uniforms.turned, one.is_mirrored and 1 or 0)
								local mode = part.mode == "triangle_strip" and gl.TRIANGLE_STRIP or part.mode == "triangle_fan" and gl.TRIANGLE_FAN or gl.TRIANGLES
								local indices = part.indices
								if indices then gl.drawElements(mode, part.count, type_of(gl, indices.component_type), indices.byte_offset) else gl.drawArrays(mode, 0, part.count) end
							end
						end
						present(now, frame)
						done(true, nil)
					end
	
					local all = {} --: is(all, List(cameras.FileCamera))
					for i, camera in ipairs(d.cameras) do all[i] = { name = camera.name, field = camera.field, pose = camera.pose, orthographic_half_height = camera.orthographic_half_height } end
					local opened = { cameras = all, front = d.front, warnings = lacks, create_renderer = function(done)
						local out = { bounds_min = d.bounds_min, bounds_max = d.bounds_max, warnings = lacks, draw = draw, subscribe_to_changes = function(hear) hears[#hears + 1] = hear end, load = nil } --: is(out, model_way.ModelRenderer)
						if is_heavy then
							out.load = function()
								if not is_heavy then return end
								is_heavy, out.load = false, nil
								if card and not is_lost then
									for _ = 1, AT_ONCE do ask_more(round) end
								end
								tell()
							end
						end
						done(out, nil)
					end, surface = function(is, wants)
						return o.canvas_shown(is, function(w, h)
							local by = min(1, LARGEST / w, LARGEST / h, sqrt(MOST_PIXELS / (w * h)))
							wants(max(1, floor(w * by)), max(1, floor(h * by)))
						end, function(one)
							canvas = one
							tell()
						end)
					end, close = function()
						is_closed = true
						unwatch()
						round = round + 1
						local now = card
						card = nil
						if not now then return end
						drop_frame(now)
						now.gl.deleteBuffer(now.vertices)
						now.gl.deleteBuffer(now.indices)
						for _, texture in pairs(now.textures) do now.gl.deleteTexture(texture) end
					end } --: is(opened, model_way.OpenedModel)
					told(opened, nil)
				end)
			end)
		end)
	end

	local function small(side, told, of)
		--: is(side, Number); is(told, Function({ Optional(way.Thumbnail) }, {})); is(of, way.ThumbnailRequest)
		--: returns()
		o.models(function(own)
			own.render_thumbnail({ file = o.file_of(of.viewed_part), max_size_px = max(1, floor(side)) }, function(there)
				local buffer = there.discriminator == "done" and o.buffers.take(there.value) or nil
				if not buffer then return told(nil) end
				local blob = browser.Blob.new({ browser.Uint8Array.new(buffer) }, { type = "image/png" })
				browser.createImageBitmap(blob)["then"](function(bitmap)
					local w, h = bitmap.width, bitmap.height
					bitmap.close()
					told({ picture = o.picture_at(browser.URL.createObjectURL(blob), w, h), is_shaped = true })
				end, function() told(nil) end)
			end)
		end)
	end
	local opener = { open = open, create_thumbnail = small } --: is(opener, model_way.Opener)
	return opener
end
