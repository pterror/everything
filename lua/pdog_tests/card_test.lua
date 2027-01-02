-- linux.gpu_process with a pretended process that has the graphics card.
local cards = require("linux.gpu_process")
local values = require("library_process.protocol")
local support = ...

local eq = support.eq

local T = {}

-- A popup can be gone before its buffer is there, and its number is used again at once.
function T.each_buffer_gets_to_whoever_asked_for_it()
	local nothing = function() end
	local answers = {}
	local card = cards.create_gpu_process({ c = support.libc, memory = support.memory, architecture = "x86_64", root = support.root, now_ms = support.now_ms, log = nothing, files = support.files, pixel_row_blender = support.pixel_row_blender,
		getenv = nothing, get_shader_cache_path = nothing, on_unusable = nothing, socket_event_loop = { watch_descriptor = nothing, schedule = nothing } })
	card.painter, card.connection = {}, { send = nothing, close = nothing, receive = function() return table.remove(answers, 1) end }
	local got, id = {}, card:allocate_image_id()
	card:export_image(id, 308, 92, {}, function(export) got.small = export end)
	card:release_image(id)
	card:release_image_id(id)
	eq(card:allocate_image_id(), id)
	card:export_image(id, 3836, 2133, {}, function(export) got.large = export end)
	for index, pitch in ipairs({ 1536, 15360 }) do
		answers[index] = { received_descriptors = { 100 + index }, data = values.write({ word = "exported", id = id, name = "", values = { { discriminator = "fields", fields = { offset = 0, pitch = pitch, high = 0, low = 0, most_w = 1, most_h = 1 } } } }) }
	end
	card:receive()
	card:receive()
	eq(got.small.pitch, 1536)
	eq(got.small.fd, 101)
	eq(got.large.pitch, 15360)
	eq(got.large.fd, 102)
end

return T
