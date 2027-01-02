-- Records drawings for the graphics card, as an implementation of draw.painter. A drawing is a list of items, which are boxes with the
-- parameters from which their pixels are calculated (gpu.interface). Shapes that the card can't calculate become masks, which are
-- calculated by the same functions that the processor uses.
--
-- What is recorded is collected in an order for gpu.command_protocol, until finish_order returns it.
--
-- Recently used masks and images stay on the card. So does the content of movable groups, as records in their own coordinates (a
-- RecordedScene): while such a group moves, an order only contains its new position.
local affines = require("draw.affine")
local distortions = require("draw.distortion")
local filters = require("draw.filter")
local change_tracking = require("object_store.change_tracking")
local shape_coverages = require("draw.shape_coverage")
local harfbuzz = require("text.harfbuzz")
local gpu_interface = require("gpu.interface")
local memories = require("bind.memory")
local command_protocol = require("gpu.command_protocol")
local glyph_rasterizers = require("text.glyph_rasterizer")
local painters = require("draw.painter")
local paints = require("draw.paint")
local pixel_images = require("draw.pixel_image")
local shared_gpu_images = require("draw.shared_gpu_image")
local video_frame_planes = require("draw.video_frame_planes")
local movable_groups = require("draw.movable_group")
local raster = require("draw.raster")
local changed_pixels = require("draw.changed_pixels")
local resampled_images = require("draw.resampled_image")
local resampling = require("draw.resampling")
local shapes = require("draw.shape")
--: local pixel_row_blenders = require("draw.pixel_row_blender")

local floor, ceil, min, max, huge = math.floor, math.ceil, math.min, math.max, math.huge

--: local Affine = harfbuzz.AffineTransform
--: local Bytes = memories.Bytes
--: local Floats = memories.Floats
--: local Pixels = memories.UInt32s
--: local PixelImage = pixel_images.PixelImage
--: local CompositingOptions = painters.CompositingOptions
--: local Painter = painters.Painter
-- shelves: rows of masks or images with similar heights. bottom: where the next shelf starts.
--: AtlasPage = { id = Number, width = Number, height = Number, shelves = List(AtlasShelf), bottom = Number }
--: AtlasShelf = { y = Number, height = Number, next_x = Number }
-- Where a mask or an image is on the card.
--: AtlasPlacement = { page = AtlasPage, x = Number, y = Number, width = Number, height = Number }
-- An image that has a page of its own.
-- pixels_reference: contains only the pixels, as a weak key. While the image is only referenced here, it's garbage.
--: StandaloneImage = { pixels_reference = Map(Pixels, Boolean), last_used_order = Number }
-- Where the samples of a video frame are in the order. offset_word_index: the word where their position in bytes has to be written, once it
-- is known. first_pixel_index: where they begin in the pixels of the order.
--: VideoFrameUpload = { offset_word_index = Number, first_pixel_index = Number }
-- image: its pixels only identify the converted image, which is on the card. change_count: that of the samples (draw.changed_pixels) when
-- they were converted.
--: ConvertedVideoFrame = { image = PixelImage, change_count = Number }
-- What is needed to draw the records of a scene. id: of the records. first_item_offset: where its items begin in them. draw_words: as in
-- command_protocol.code.draw.
--: ScenePiece = { id = Number, first_item_offset = Number, draw_words = List(Number) }
-- The recorded part of a movable group.
-- x0, y0, x1, y1: the part, in the coordinates of the group.
-- layer_image_ids: images for the groups in it.
-- change_counts_by_movable, versions_by_change_tracker: of the movables, image pyramids and externally rendered images in it, when it
--   was recorded.
-- shared_images: those that its items read.
-- has_approximations: some images in it are drawn with a faster scaling than requested.
-- is_moving: the group was moving when the scene was last drawn.
-- epoch: that of the GpuPainter when it was recorded.
--: RecordedScene = {
--:   pieces = List(ScenePiece), content_identity = painters.ContentIdentity, placement = painters.ContentPlacement,
--:   x0 = Number, y0 = Number, x1 = Number, y1 = Number, layer_image_ids = List(Number),
--:   change_counts_by_movable = Map(movable_groups.MovableTransform, Number), versions_by_change_tracker = Map(change_tracking.ChangeLog, Number),
--:   has_approximations = Boolean, is_moving = Boolean, epoch = Number, last_used_order = Number, shared_images = List(shared_gpu_images.SharedGpuImage),
--: }
-- A group that stopped moving, and is being recorded for its final position, in bands of SCENE_BAND_ROWS rows. Until all of them are
-- finished, the scene from the movement is shown.
--: PendingScene = {
--:   content_identity = painters.ContentIdentity, placement = painters.ContentPlacement, x0 = Number, y0 = Number, x1 = Number,
--:   y1 = Number, top = Number, band_count = Number, finished_bands = Map(Number, RecordedScene), last_used_order = Number,
--: }
-- The images that an item needs, or 0. replaces_destination: the item already contains what is behind it.
--: DrawResources = {
--:   mask_image_id = Number, color_image_id = Number, backdrop_image_id = Number, replaces_destination = Boolean,
--:   uses_plain_shader = Boolean,
--: }

local M = {}

-- The ids of images that callers create must be below this.
M.FIRST_INTERNAL_IMAGE_ID = 4096
local ATLAS_PAGE_SIZE, MAX_ATLAS_IMAGE_SIZE = 1024, 128
-- If there are more pages of a kind, all of them are released. Large images are released after this many orders that don't use them.
local MAX_PAGES_PER_KIND, MAX_UNUSED_ORDERS = 8, 60
local MASK_BAND_ROWS = 16
local COVERAGE_KINDS, PAINT_KINDS, WORDS_PER_ITEM, PLAIN_COVERAGE_KINDS, PLAIN_PAINT_KINDS = gpu_interface.covers, gpu_interface.paints, gpu_interface.ITEM, gpu_interface.plain_covers, gpu_interface.plain_paints
-- As in command_protocol.code.draw.
local WORDS_PER_DRAW = 7
-- While a group moves, its scene is recorded again if the scale differs from the recorded one by more than MAX_SCALE_RATIO. On each side,
-- this fraction of the visible size is recorded in addition to the visible part.
local MAX_SCALE_RATIO, RECORDED_MARGIN_FRACTION = 2, 0.5
-- Recording this many rows of a page of rotated text takes a few milliseconds.
local SCENE_BAND_ROWS = 32

local BLEND_MODE_NUMBERS = {}
--: is(BLEND_MODE_NUMBERS, Map(String, Number))
for index, name in ipairs(gpu_interface.modes) do BLEND_MODE_NUMBERS[name] = index end

-- A growing array of 32-bit numbers.
local WordBuffer = {}
WordBuffer.__index = WordBuffer

local INITIAL_WORD_COUNT, INITIAL_ITEM_WORD_COUNT, MAX_REUSED_WORD_COUNT = 65536, 256 * WORDS_PER_ITEM, 2 ^ 18

local function create_word_buffer(memory, size)
	--: is(memory, memories.Memory); is(size, Number)
	--: returns(WordBuffer)
	local words = memory.UInt32s(size)
	return setmetatable({ memory = memory, words = words, floats = words:floats(), bytes = words:bytes(), count = 0 }, WordBuffer)
end

-- Returns the offset of the first of `count` new words, which are 0.
function WordBuffer:reserve(count)
	--: is(count, Number)
	--: returns(Number)
	local offset = self.count
	self.count = offset + count
	if self.count > self.words:size() then
		local larger = self.memory.UInt32s(max(2 * self.words:size(), self.count))
		larger:copy(0, self.words, 0, offset)
		self.words, self.floats, self.bytes = larger, larger:floats(), larger:bytes()
	end
	return offset
end

-- Makes it empty, with the same memory unless that is large.
function WordBuffer:reset()
	--: returns()
	if self.words:size() > MAX_REUSED_WORD_COUNT then
		local own = self.memory.UInt32s(INITIAL_WORD_COUNT)
		self.words, self.floats, self.bytes = own, own:floats(), own:bytes()
	else
		self.words:fill(0, self.count, 0)
	end
	self.count = 0
end

local function create_standalone_image(pixels, order_number)
	--: is(pixels, Pixels); is(order_number, Number)
	--: returns(StandaloneImage)
	local pixels_reference = weak_map() --: is(pixels_reference, Map(Pixels, Boolean))
	pixels_reference[pixels] = true
	return { pixels_reference = pixels_reference, last_used_order = order_number }
end

local GpuPainter = {}
GpuPainter.__index = GpuPainter

local RenderTarget = {}
RenderTarget.__index = RenderTarget

function M.new(memory, pixel_row_blender)
	--: is(memory, memories.Memory); is(pixel_row_blender, pixel_row_blenders.PixelRowBlender)
	--: returns(GpuPainter)
	local mask_placements, image_placements, standalone_images, color_table_offsets, weight_offsets = weak_map(), weak_map(), {}, weak_map(), weak_map()
	--: is(weight_offsets, Map(resampling.Taps, Number))
	--: is(mask_placements, Map(Bytes, AtlasPlacement))
	--: is(image_placements, Map(Pixels, AtlasPlacement))
	--: is(standalone_images, Map(Number, StandaloneImage))
	--: is(color_table_offsets, Map(paints.GradientColorTable, Number))
	local pages_by_kind = { mask = {}, color = {} }
	--: is(pages_by_kind, Map(String, List(AtlasPage)))
	local scenes_by_movable, words = weak_map(), create_word_buffer(memory, INITIAL_WORD_COUNT)
	--: is(scenes_by_movable, Map(movable_groups.MovableTransform, List(RecordedScene)))
	local pending_scene_by_movable = weak_map() --: is(pending_scene_by_movable, Map(movable_groups.MovableTransform, PendingScene))
	local uploaded_change_counts = weak_map() --: is(uploaded_change_counts, Map(Pixels, Number))
	local pixel_uploads = {} --: is(pixel_uploads, List(Pixels))
	local upload_offset_indexes = {} --: is(upload_offset_indexes, List(Number))
	local video_frame_uploads = {} --: is(video_frame_uploads, List(VideoFrameUpload))
	local converted_video_frames = weak_map() --: is(converted_video_frames, Map(Pixels, Map(Number, ConvertedVideoFrame)))
	local identity_image_by_shared_image = weak_map() --: is(identity_image_by_shared_image, Map(shared_gpu_images.SharedGpuImage, PixelImage))
	-- identity_image_by_shared_image: images whose pixels only identify the shared image, as in ConvertedVideoFrame.
	-- records, items: where they are currently written, which can be a scene. words: what is sent with this order.
	-- pixel_uploads: sent after the words. uploaded_pixel_count: how many they are in total.
	-- upload_offset_indexes: the indexes in setup_steps of positions that are relative to the end of the words.
	-- reusable_buffers: from the order before the last one. The last one may not be sent yet.
	-- next_video_frame: likely drawn next, with next_frame_width and next_frame_height pixels.
	-- height_by_image_id, is_completely_drawn_by_image_id: only for images that callers created.
	-- epoch: incremented when something is released that scenes can refer to.
	-- scene_image_ids: of all pieces and layers on the card. A scene can't refer strongly to its movable, which would then never be garbage.
	return setmetatable({ memory = memory, pixel_row_blender = pixel_row_blender, scenes_by_movable = scenes_by_movable, scene_image_ids = {}, pending_scene_by_movable = pending_scene_by_movable, epoch = 0, float_words = memory.Floats(#gpu_interface.reals), bit_words = memory.UInt32s(#gpu_interface.reals), paint_renderer = paints.new(memory), mask_placements = mask_placements, image_placements = image_placements, pages_by_kind = pages_by_kind, standalone_images = standalone_images, color_table_offsets = color_table_offsets, weight_offsets = weight_offsets,
		words = words, records = words, items = create_word_buffer(memory, INITIAL_ITEM_WORD_COUNT), reusable_buffers = { words = create_word_buffer(memory, INITIAL_WORD_COUNT), items = create_word_buffer(memory, INITIAL_ITEM_WORD_COUNT) }, setup_steps = {}, drawing_steps = {}, uploaded_change_counts = uploaded_change_counts, pixel_uploads = pixel_uploads, uploaded_pixel_count = 0, upload_offset_indexes = upload_offset_indexes, video_frame_uploads = video_frame_uploads, converted_video_frames = converted_video_frames, next_id = M.FIRST_INTERNAL_IMAGE_ID, order_number = 1, coverage_factory = nil,
		unfinished_targets = {}, released_image_ids = {}, coverage_factory_width = 0, height_by_image_id = {}, is_completely_drawn_by_image_id = {}, next_video_frame = nil, next_frame_width = 0, next_frame_height = 0,
		identity_image_by_shared_image = identity_image_by_shared_image, read_shared_images = {} }, GpuPainter)
end

-- Lets the painter paint frames that are in this image. image_id: what commands call it. It was created by the caller, and has an id below
-- FIRST_INTERNAL_IMAGE_ID.
function GpuPainter:add_shared_image(shared_gpu_image, image_id)
	--: is(shared_gpu_image, shared_gpu_images.SharedGpuImage); is(image_id, Number)
	--: returns()
	local width, height, identity_pixels = shared_gpu_image.width, shared_gpu_image.height, self.memory.UInt32s(1)
	local page = { id = image_id, width = width, height = height, shelves = {}, bottom = height } --: is(page, AtlasPage)
	self.image_placements[identity_pixels], self.uploaded_change_counts[identity_pixels] = { page = page, x = 0, y = 0, width = width, height = height }, 0
	local identity_image = { pixels = identity_pixels, width = width, height = height } --: is(identity_image, PixelImage)
	self.identity_image_by_shared_image[shared_gpu_image] = identity_image
end

-- Call this before the image is released. A cached scene that still contains it has to be outdated by then.
function GpuPainter:remove_shared_image(shared_gpu_image)
	--: is(shared_gpu_image, shared_gpu_images.SharedGpuImage)
	--: returns()
	self.identity_image_by_shared_image[shared_gpu_image] = nil
end

-- The commands that are being recorded read the image. Keeps a reference to it until whoever called take_read_shared_images removes it.
function GpuPainter:mark_shared_image_read(shared_gpu_image)
	--: is(shared_gpu_image, shared_gpu_images.SharedGpuImage)
	--: returns()
	for _, read_image in ipairs(self.read_shared_images) do
		if read_image == shared_gpu_image then return end
	end
	shared_gpu_image:add_reference()
	self.read_shared_images[#self.read_shared_images + 1] = shared_gpu_image
end

-- Returns the shared images that the commands read which finish_order returned last, or that would have been returned next.
function GpuPainter:take_read_shared_images()
	--: returns(List(shared_gpu_images.SharedGpuImage))
	local read_shared_images = self.read_shared_images
	self.read_shared_images = {}
	return read_shared_images
end

function GpuPainter:create_image_id()
	--: returns(Number)
	local id = self.next_id
	self.next_id = id + 1
	return id
end

-- Masks and images --------------------------------------------------------------------------------------------------

function GpuPainter:create_page(kind, width, height)
	--: is(kind, String)
	--: is(width, Number); is(height, Number)
	--: returns(AtlasPage)
	local page = { id = self:create_image_id(), width = width, height = height, shelves = {}, bottom = 0 }
	--: is(page, AtlasPage)
	command_protocol.code.picture(self.setup_steps, page.id, kind, width, height)
	return page
end

-- Returns x and y, or nil if there isn't enough space.
local function reserve_in_page(page, width, height)
	--: is(page, AtlasPage)
	--: is(width, Number); is(height, Number)
	--: returns(Optional(Number), Number)
	for _, shelf in ipairs(page.shelves) do
		if height <= shelf.height and shelf.height <= 1.5 * height + 4 and shelf.next_x + width <= page.width then
			shelf.next_x = shelf.next_x + width
			return shelf.next_x - width, shelf.y
		end
	end
	if width > page.width or page.bottom + height > page.height then return nil, 0 end
	page.shelves[#page.shelves + 1] = { y = page.bottom, height = height, next_x = width }
	page.bottom = page.bottom + height
	return 0, page.bottom - height
end

function GpuPainter:reserve_placement(kind, width, height)
	--: is(kind, String)
	--: is(width, Number); is(height, Number)
	--: returns(AtlasPlacement)
	local pages_of_kind = self.pages_by_kind[kind] or {}
	if width <= ATLAS_PAGE_SIZE and height <= ATLAS_PAGE_SIZE then
		for _, page in ipairs(pages_of_kind) do
			local x, y = reserve_in_page(page, width, height)
			if x then return { page = page, x = x, y = y, width = width, height = height } end
		end
	end
	local needs_own_page = width > ATLAS_PAGE_SIZE or height > ATLAS_PAGE_SIZE
	local page = self:create_page(kind, needs_own_page and width or ATLAS_PAGE_SIZE, needs_own_page and height or ATLAS_PAGE_SIZE)
	if not needs_own_page then
		-- A page has to be written completely before anything is read from it.
		if kind == "mask" then
			command_protocol.code.upload(self.setup_steps, page.id, self.words:reserve(ATLAS_PAGE_SIZE * ATLAS_PAGE_SIZE / 4), 0, 0, ATLAS_PAGE_SIZE, ATLAS_PAGE_SIZE)
		else
			command_protocol.code.draw(self.setup_steps, page.id, 0, 0, ATLAS_PAGE_SIZE, ATLAS_PAGE_SIZE, true, 0, 0, {}, {})
		end
	end
	pages_of_kind[#pages_of_kind + 1] = page
	local x, y = reserve_in_page(page, width, height)
	return { page = page, x = x or 0, y = y, width = width, height = height }
end

-- coverage: one byte per pixel. is_immutable: it never changes, so that the mask can be used again.
function GpuPainter:put_mask(coverage, width, height, is_immutable)
	--: is(coverage, Bytes)
	--: is(width, Number); is(height, Number); is(is_immutable, Boolean)
	--: returns(AtlasPlacement)
	local known_placement = is_immutable and self.mask_placements[coverage]
	if known_placement then return known_placement end
	local placement = self:reserve_placement("mask", width, height)
	local word_offset = self.words:reserve(ceil(width * height / 4))
	self.words.bytes:copy(4 * word_offset, coverage, 0, width * height)
	command_protocol.code.upload(self.setup_steps, placement.page.id, word_offset, placement.x, placement.y, width, height)
	if is_immutable then self.mask_placements[coverage] = placement end
	return placement
end

function GpuPainter:upload_pixels(placement, pixels)
	--: is(placement, AtlasPlacement); is(pixels, Pixels)
	--: returns()
	local pixel_count = placement.width * placement.height
	self.uploaded_change_counts[pixels] = changed_pixels.get_change_count(pixels)
	self.upload_offset_indexes[#self.upload_offset_indexes + 1] = #self.setup_steps + 3
	self.pixel_uploads[#self.pixel_uploads + 1] = pixels:subarray(0, pixel_count)
	command_protocol.code.upload(self.setup_steps, placement.page.id, self.uploaded_pixel_count, placement.x, placement.y, placement.width, placement.height)
	self.uploaded_pixel_count = self.uploaded_pixel_count + pixel_count
end

function GpuPainter:upload_image(pixels, width, height)
	--: is(pixels, Pixels)
	--: is(width, Number); is(height, Number)
	--: returns(AtlasPlacement)
	local known_placement = self.image_placements[pixels]
	if known_placement then
		local standalone_image = self.standalone_images[known_placement.page.id]
		if standalone_image then standalone_image.last_used_order = self.order_number end
		if self.uploaded_change_counts[pixels] ~= changed_pixels.get_change_count(pixels) then self:upload_pixels(known_placement, pixels) end
		return known_placement
	end
	local placement = nil
	--: is(placement, Optional(AtlasPlacement))
	if width <= MAX_ATLAS_IMAGE_SIZE and height <= MAX_ATLAS_IMAGE_SIZE then
		placement = self:reserve_placement("color", width, height)
	else
		local page = self:create_page("color", width, height)
		self.standalone_images[page.id] = create_standalone_image(pixels, self.order_number)
		placement = { page = page, x = 0, y = 0, width = width, height = height }
	end
	local new_placement = placement
	self:upload_pixels(new_placement, pixels)
	self.image_placements[pixels] = new_placement
	return new_placement
end

-- Records the conversion of a frame to an image on the card with this size, if that isn't there yet.
function GpuPainter:convert_video_frame(frame, width, height)
	--: is(frame, video_frame_planes.VideoFramePlanes); is(width, Number); is(height, Number)
	--: returns(PixelImage)
	local frames_by_size, change_count = self.converted_video_frames[frame.sample_data] or {}, changed_pixels.get_change_count(frame.sample_data)
	--: is(frames_by_size, Map(Number, ConvertedVideoFrame))
	local size_key = width * 65536 + height
	local known_frame = frames_by_size[size_key]
	local placement = known_frame and self.image_placements[known_frame.image.pixels]
	local is_new = not placement
	if not known_frame or not placement then
			-- Releases sizes that aren't used anymore, because resizing a window needs a new one for each order.
		for other_size_key, other_frame in pairs(frames_by_size) do
			local other_placement = self.image_placements[other_frame.image.pixels]
			local other_standalone_image = other_placement and self.standalone_images[other_placement.page.id]
			if other_placement and other_standalone_image and other_standalone_image.last_used_order < self.order_number - 1 then
				command_protocol.code.gone(self.setup_steps, other_placement.page.id)
				self.standalone_images[other_placement.page.id], self.image_placements[other_frame.image.pixels], self.epoch = nil, nil, self.epoch + 1
			end
			if not other_placement or not self.image_placements[other_frame.image.pixels] then frames_by_size[other_size_key] = nil end
		end
		local page, identity_pixels = self:create_page("color", width, height), self.memory.UInt32s(1)
		local new_placement, image = { page = page, x = 0, y = 0, width = width, height = height }, { pixels = identity_pixels, width = width, height = height }
		--: is(new_placement, AtlasPlacement); is(image, PixelImage)
		local new_frame = { image = image, change_count = change_count } --: is(new_frame, ConvertedVideoFrame)
		self.standalone_images[page.id], self.image_placements[identity_pixels], self.uploaded_change_counts[identity_pixels] = create_standalone_image(identity_pixels, self.order_number), new_placement, 0
		frames_by_size[size_key] = new_frame
		placement, known_frame = new_placement, frames_by_size[size_key]
		self.converted_video_frames[frame.sample_data] = frames_by_size
	end
	local image_id = placement.page.id
	local standalone_image = self.standalone_images[image_id]
	if standalone_image then standalone_image.last_used_order = self.order_number end
	if not is_new and known_frame.change_count == change_count then return known_frame.image end
	known_frame.change_count = change_count
	local layout, words, rgb_coefficients = video_frame_planes.calculate_layout(frame), self.words, video_frame_planes.calculate_rgb_coefficients(frame)
	-- As in gpu.interface.planes. The first one is written when the order is finished.
	local parameters = { 0, layout.luma_bytes_per_row, layout.cb_offset, layout.cr_offset, layout.chroma_bytes_per_row, layout.bytes_per_sample, frame.chroma_sample_stride, frame.width, frame.height, layout.chroma_width, layout.chroma_height, frame.chroma_shift_x, frame.chroma_shift_y,
		frame.chroma_siting_x, frame.chroma_siting_y, frame.clockwise_quarter_turns % 2 == 1 and height or width, frame.clockwise_quarter_turns % 2 == 1 and width or height, frame.clockwise_quarter_turns }
	--: is(parameters, List(Number))
	local offset, item_offset = words:reserve(#parameters + #rgb_coefficients), words:reserve(WORDS_PER_ITEM)
	for index, value in ipairs(parameters) do words.words:set(offset + index - 1, value) end
	for index, value in ipairs(rgb_coefficients) do words.floats:set(offset + #parameters + index - 1, value) end
	for index = 0, WORDS_PER_ITEM - 1 do words.words:set(item_offset + index, 0) end
	words.floats:set(item_offset + 2, width) words.floats:set(item_offset + 3, height)
	words.words:set(item_offset + 10, offset)
	local video_frame_upload = { offset_word_index = offset, first_pixel_index = self.uploaded_pixel_count } --: is(video_frame_upload, VideoFrameUpload)
	self.video_frame_uploads[#self.video_frame_uploads + 1] = video_frame_upload
	local word_count = ceil(layout.size_bytes / 4)
	self.pixel_uploads[#self.pixel_uploads + 1] = frame.sample_data:subarray(0, word_count)
	self.uploaded_pixel_count = self.uploaded_pixel_count + word_count
	local transform_words = { 0, item_offset, 0, 0, width, height }
	--: is(transform_words, List(Number))
	-- An identity transform. The product is the bits of a float that is 1.
	for index, value in ipairs({ 1, 0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 0 }) do transform_words[6 + index] = value * 0x3f800000 end
	command_protocol.code.draw(self.setup_steps, image_id, 0, 0, width, height, is_new, 0, 0, { 0, 1, 0, 0, 0, command_protocol.planes, 1 }, transform_words)
	return known_frame.image
end

-- Records the conversion of the video frame that is likely drawn next, so that drawing it later only copies an image. Returns whether
-- there is anything to do. Call it after finish_order returned the order that draws the current frame.
function GpuPainter:prepare_next_video_frame()
	--: returns(Boolean)
	local frame, length_before = self.next_video_frame, #self.setup_steps
	if not frame then return false end
	self.next_video_frame = nil
	self:convert_video_frame(frame, self.next_frame_width, self.next_frame_height)
	return #self.setup_steps > length_before
end

-- Orders --------------------------------------------------------------------------------------------------------------

-- left, top: the device pixel at the top left of what is drawn. origin_x, origin_y: the device pixel at the top left of the image.
local function create_render_target(gpu_painter, id, left, top, width, height, origin_x, origin_y, target_width, coverage_factory)
	--: is(gpu_painter, GpuPainter)
	--: is(id, Number); is(left, Number); is(top, Number); is(width, Number); is(height, Number); is(origin_x, Number); is(origin_y, Number)
	--: is(target_width, Number)
	--: is(coverage_factory, shape_coverages.CoverageFactory)
	--: returns(RenderTarget)
	local draw_words = {}
	--: is(draw_words, List(Number))
	local self = setmetatable({ gpu_painter = gpu_painter, image_id = id, left = left, top = top, origin_x = origin_x, origin_y = origin_y, scene = nil, transform_words = {}, identity_transform_number = nil, region_width = width, region_height = height, x0 = left, y0 = top, x1 = left + width, y1 = top + height, width = target_width,
		coverage_factory = coverage_factory, draw_words = draw_words, is_cleared_first = true, draw_resources = nil, first_item_index = 0, item_count = 0, is_slow_at_distortion = false, is_content_moving = false, is_content_resizing_or_rotating = false, deferred_render_tasks = nil,
		visible_x0 = left, visible_y0 = top, visible_x1 = left + width, visible_y1 = top + height }, RenderTarget)
	--: is(self.transform_words, List(Number)); is(self.scene, Optional(RecordedScene)); is(self.deferred_render_tasks, Optional(List(resampled_images.DeferredRenderTask))); is(self.identity_transform_number, Optional(Number))
	return self
end

function GpuPainter:get_coverage_factory(width)
	--: is(width, Number)
	--: returns(shape_coverages.CoverageFactory)
	local coverage_factory = self.coverage_factory
	if not coverage_factory or width > self.coverage_factory_width then
		coverage_factory = shape_coverages.new(self.memory, width)
		self.coverage_factory, self.coverage_factory_width = coverage_factory, width
	end
	return coverage_factory
end

-- Creates an image with an id below FIRST_INTERNAL_IMAGE_ID. All of it has to be drawn before it's used for anything else.
function GpuPainter:create_image(id, width, height)
	--: is(id, Number); is(width, Number); is(height, Number)
	--: returns()
	self.height_by_image_id[id] = height
	command_protocol.code.picture(self.setup_steps, id, "color", width, height)
end

function GpuPainter:release_image(id)
	--: is(id, Number)
	--: returns()
	self.height_by_image_id[id], self.is_completely_drawn_by_image_id[id] = nil, nil
	command_protocol.code.gone(self.setup_steps, id)
end

-- Returns a painter for the box x0, y0, x1, y1 of an image, which is cleared first. w: the width of the image.
-- deferred_tasks: where slow work is added. Until it is done and the box is drawn again, approximations are shown. nil: everything is
-- calculated immediately.
function GpuPainter:begin_drawing(image_id, width, x0, y0, x1, y1, deferred_tasks)
	--: is(image_id, Number); is(width, Number); is(x0, Number); is(y0, Number); is(x1, Number); is(y1, Number)
	--: is(deferred_tasks, Optional(List(resampled_images.DeferredRenderTask)))
	--: returns(RenderTarget)
	local target = create_render_target(self, image_id, x0, y0, x1 - x0, y1 - y0, 0, 0, width, self:get_coverage_factory(width))
	target.deferred_render_tasks = deferred_tasks
	target.visible_x0, target.visible_y0, target.visible_x1, target.visible_y1 = 0, 0, width, self.height_by_image_id[image_id] or y1
	self.unfinished_targets[#self.unfinished_targets + 1] = target
	return target
end

-- buffer_offset: as in command_protocol.code.read.
function GpuPainter:read_pixels(image_id, x, y, width, height, buffer_offset)
	--: is(image_id, Number); is(x, Number); is(y, Number); is(width, Number); is(height, Number); is(buffer_offset, Number)
	--: returns()
	for _, target in ipairs(self.unfinished_targets) do target:end_step() end
	self.unfinished_targets = {}
	command_protocol.code.read(self.drawing_steps, image_id, x, y, width, height, buffer_offset)
end

-- Copies pixels to the same position in another image.
function GpuPainter:copy_pixels(image_id, destination_image_id, x, y, width, height)
	--: is(image_id, Number); is(destination_image_id, Number); is(x, Number); is(y, Number); is(width, Number); is(height, Number)
	--: returns()
	for _, target in ipairs(self.unfinished_targets) do target:end_step() end
	self.unfinished_targets = {}
	command_protocol.code.copy(self.drawing_steps, image_id, destination_image_id, x, y, width, height, x, y)
end

function GpuPainter:release_standalone_image(id, standalone_image)
	--: is(id, Number); is(standalone_image, StandaloneImage)
	--: returns()
	command_protocol.code.gone(self.setup_steps, id)
	for pixels in pairs(standalone_image.pixels_reference) do self.image_placements[pixels] = nil end
	self.standalone_images[id], self.epoch = nil, self.epoch + 1
end

-- Releases the images and scenes of what was garbage at the last collection. Returns whether an order has to be finished for that.
function GpuPainter:release_unreachable_images()
	--: returns(Boolean)
	local has_released = false
	for id, standalone_image in pairs(self.standalone_images) do
		if next(standalone_image.pixels_reference) == nil then
			self:release_standalone_image(id, standalone_image)
			has_released = true
		end
	end
	local is_page_used = {} --: is(is_page_used, Set(Number))
	for _, placement in pairs(self.mask_placements) do is_page_used[placement.page.id] = true end
	for _, placement in pairs(self.image_placements) do is_page_used[placement.page.id] = true end
	for _, pages in pairs(self.pages_by_kind) do
		for index = #pages, 1, -1 do
			local page = pages[index]
			if page and not is_page_used[page.id] then
				command_protocol.code.gone(self.setup_steps, page.id)
				table.remove(pages, index)
				-- Scenes refer to pages by their ids.
				self.epoch, has_released = self.epoch + 1, true
			end
		end
	end
	local reachable_image_ids = {} --: is(reachable_image_ids, Set(Number))
	local function add_scene(scene)
		--: is(scene, RecordedScene)
		--: returns()
		for _, piece in ipairs(scene.pieces) do reachable_image_ids[piece.id] = true end
		for _, id in ipairs(scene.layer_image_ids) do reachable_image_ids[id] = true end
	end
	for _, recorded_scenes in pairs(self.scenes_by_movable) do for _, scene in ipairs(recorded_scenes) do add_scene(scene) end end
	for _, pending_scene in pairs(self.pending_scene_by_movable) do for _, scene in pairs(pending_scene.finished_bands) do add_scene(scene) end end
	for id in pairs(self.scene_image_ids) do
		if not reachable_image_ids[id] then
			self.scene_image_ids[id] = nil
			self.released_image_ids[#self.released_image_ids + 1] = id
			has_released = true
		end
	end
	return has_released
end

-- Returns the order for gpu.command_protocol. It's only valid until the next call, which uses its memory again.
function GpuPainter:finish_order()
	--: returns(List(Bytes))
	for _, target in ipairs(self.unfinished_targets) do target:end_step() end
	local words, items, steps = self.words, self.items, {}
	--: is(steps, List(Number))
	local items_offset = words:reserve(items.count)
	words.words:copy(items_offset, items.words, 0, items.count)
	-- A buffer on the card has at least one word, even if the order only releases images.
	if words.count == 0 then words:reserve(1) end
	-- The offsets of the items and pixels are known now.
	for _, index in ipairs(self.upload_offset_indexes) do self.setup_steps[index] = (self.setup_steps[index] or 0) + words.count end
	for _, sample in ipairs(self.video_frame_uploads) do words.words:set(sample.offset_word_index, 4 * (words.count + sample.first_pixel_index)) end
	for _, value in ipairs(self.setup_steps) do steps[#steps + 1] = value end
	for _, value in ipairs(self.drawing_steps) do steps[#steps + 1] = value == huge and items_offset or value end
	for _, id in ipairs(self.released_image_ids) do command_protocol.code.gone(steps, id) end
	local order = command_protocol.pack(self.memory, words.words, words.count, steps, self.pixel_uploads)
	self.upload_offset_indexes, self.video_frame_uploads, self.pixel_uploads, self.uploaded_pixel_count = {}, {}, {}, 0
	local reusable_buffers = self.reusable_buffers
	reusable_buffers.words:reset()
	reusable_buffers.items:reset()
	self.words, self.records, self.items, self.reusable_buffers = reusable_buffers.words, reusable_buffers.words, reusable_buffers.items, { words = words, items = items }
	self.setup_steps, self.drawing_steps, self.unfinished_targets, self.released_image_ids = {}, {}, {}, {}
	self.color_table_offsets, self.weight_offsets = weak_map(), weak_map()
	self.order_number = self.order_number + 1
	for kind, pages in pairs(self.pages_by_kind) do
		if #pages > MAX_PAGES_PER_KIND then
			self.epoch = self.epoch + 1
			for _, page in ipairs(pages) do
				command_protocol.code.gone(self.setup_steps, page.id)
				for key, placement in pairs(self.mask_placements) do
					if placement.page == page then self.mask_placements[key] = nil end
				end
				for key, placement in pairs(self.image_placements) do
					if placement.page == page then self.image_placements[key] = nil end
				end
			end
			self.pages_by_kind[kind] = {}
		end
	end
	for id, standalone_image in pairs(self.standalone_images) do
		if self.order_number - standalone_image.last_used_order > MAX_UNUSED_ORDERS then self:release_standalone_image(id, standalone_image) end
	end
	for movable, recorded_scenes in pairs(self.scenes_by_movable) do
		for index = #recorded_scenes, 1, -1 do
			local scene = recorded_scenes[index]
			if scene and self.order_number - scene.last_used_order > MAX_UNUSED_ORDERS then
				self:drop_scene(scene)
				table.remove(recorded_scenes, index)
			end
		end
		if #recorded_scenes == 0 then self.scenes_by_movable[movable] = nil end
	end
	for movable, pending_scene in pairs(self.pending_scene_by_movable) do
		if self.order_number - pending_scene.last_used_order > MAX_UNUSED_ORDERS then self:drop_pending(movable) end
	end
	return order
end

-- Recording -----------------------------------------------------------------------------------------------------------

function RenderTarget:clip(x0, y0, x1, y1)
	--: is(x0, Number); is(y0, Number); is(x1, Number); is(y1, Number)
	--: returns()
	self.x0, self.y0 = max(self.left, x0), max(self.top, y0)
	self.x1, self.y1 = min(self.left + self.region_width, x1), min(self.top + self.region_height, y1)
end

-- Adds everything that was recorded so far to the order.
function RenderTarget:end_step()
	--: returns()
	if self.item_count > 0 then self:end_draw() end
	self.identity_transform_number = nil
	if #self.draw_words == 0 and not self.is_cleared_first then return end
	command_protocol.code.draw(self.gpu_painter.drawing_steps, self.image_id, self.left - self.origin_x, self.top - self.origin_y, self.region_width, self.region_height, self.is_cleared_first, self.origin_x, self.origin_y,
		self.draw_words, self.transform_words)
	-- height_by_image_id only contains images of callers.
	if self.is_cleared_first and self.left == 0 and self.top == 0 and self.region_width == self.width and self.region_height == self.gpu_painter.height_by_image_id[self.image_id] then self.gpu_painter.is_completely_drawn_by_image_id[self.image_id] = true end
	self.draw_words, self.transform_words, self.is_cleared_first, self.draw_resources = {}, {}, false, nil
end

-- Copies an opaque image whose top left corner is at x, y, limited to the clip and the box. That's much faster than drawing it.
function RenderTarget:copy_image(id, x, y, x0, y0, x1, y1)
	--: is(id, Number); is(x, Number); is(y, Number); is(x0, Number); is(y0, Number); is(x1, Number); is(y1, Number)
	--: returns()
	x0, y0, x1, y1 = max(x0, self.x0), max(y0, self.y0), min(x1, self.x1), min(y1, self.y1)
	if x0 >= x1 or y0 >= y1 then return end
	local step_words, right, bottom = self.gpu_painter.drawing_steps, self.left + self.region_width, self.top + self.region_height
	if self.is_cleared_first and #self.draw_words == 0 and self.item_count == 0 and self.gpu_painter.is_completely_drawn_by_image_id[self.image_id] then
		-- Only clears what isn't overwritten.
		for _, box in ipairs({ { self.left, self.top, right, y0 }, { self.left, y0, x0, y1 }, { x1, y0, right, y1 }, { self.left, y1, right, bottom } }) do
			local part_x0, part_y0, part_x1, part_y1 = box[1] or 0, box[2] or 0, box[3] or 0, box[4] or 0
			if part_x0 < part_x1 and part_y0 < part_y1 then command_protocol.code.draw(step_words, self.image_id, part_x0 - self.origin_x, part_y0 - self.origin_y, part_x1 - part_x0, part_y1 - part_y0, true, self.origin_x, self.origin_y, {}, {}) end
		end
		self.is_cleared_first = false
	else
		self:end_step()
	end
	command_protocol.code.copy(step_words, id, self.image_id, x0 - x, y0 - y, x1 - x0, y1 - y0, x0 - self.origin_x, y0 - self.origin_y)
end

-- Adds a transform for draws, and returns its number. Draws that use it are limited to the current clip.
-- records_id: of a scene, or 0 for the records of the order.
function RenderTarget:add_transform(records_id, items_offset, scene_to_target, target_to_scene, scene_pixels_per_target_pixel)
	--: is(records_id, Number); is(items_offset, Number); is(scene_pixels_per_target_pixel, Number)
	--: is(scene_to_target, Affine); is(target_to_scene, Affine)
	--: returns(Number)
	local transform_words, bit_words, float_words = self.transform_words, self.gpu_painter.bit_words, self.gpu_painter.float_words
	local count = #transform_words
	transform_words[count + 1], transform_words[count + 2] = records_id, items_offset
	transform_words[count + 3], transform_words[count + 4], transform_words[count + 5], transform_words[count + 6] = self.x0 - self.origin_x, self.y0 - self.origin_y, self.x1 - self.origin_x, self.y1 - self.origin_y
	for index, value in ipairs({ scene_to_target.a, scene_to_target.b, scene_to_target.c, scene_to_target.d, scene_to_target.e, scene_to_target.f, target_to_scene.a, target_to_scene.b, target_to_scene.c, target_to_scene.d, target_to_scene.e, target_to_scene.f, scene_pixels_per_target_pixel }) do float_words:set(index - 1, value) end
	-- Copies the bytes instead of using the same memory for both types, because LuaJIT may reorder a write of a float and a read of an
	-- integer at the same address.
	bit_words:bytes():copy(0, float_words:bytes(), 0, 4 * float_words:size())
	for index = 1, float_words:size() do transform_words[count + 6 + index] = bit_words:get(index - 1) end
	return (count + command_protocol.MAP) / command_protocol.MAP
end

local IDENTITY = { a = 1, b = 0, c = 0, d = 1, e = 0, f = 0 }
--: is(IDENTITY, Affine)

-- Adds a draw for the items since the last one. They all need the same images.
function RenderTarget:end_draw()
	--: returns()
	local draw_resources, draw_words = self.draw_resources, self.draw_words
	if draw_resources then
		local count, transform_number, scene = #draw_words, self.identity_transform_number, self.scene
		if not transform_number then
			-- Items are already limited to the clip.
			local x0, y0, x1, y1 = self.x0, self.y0, self.x1, self.y1
			self:clip(self.left, self.top, self.left + self.region_width, self.top + self.region_height)
			local scene_piece = scene and scene.pieces[1]
			transform_number = self:add_transform(scene_piece and scene_piece.id or 0, scene_piece and -scene_piece.id - 0.5 or huge, IDENTITY, IDENTITY, 0)
			self.identity_transform_number = transform_number
			self:clip(x0, y0, x1, y1)
		end
		draw_words[count + 1], draw_words[count + 2], draw_words[count + 3], draw_words[count + 4], draw_words[count + 5], draw_words[count + 6], draw_words[count + 7] = self.first_item_index, self.item_count, draw_resources.mask_image_id, draw_resources.color_image_id,
			draw_resources.backdrop_image_id, draw_resources.replaces_destination and command_protocol.replaces or draw_resources.uses_plain_shader and command_protocol.plain or command_protocol.source_over, transform_number
	end
	self.item_count, self.draw_resources = 0, nil
end

-- Adds an item, limited to the clip. mask_image_id, color_image_id, backdrop_image_id: the images it needs, or 0.
--: ShaderRecord = { kind = Number, offset = Number }
local NO_COVERAGE = { kind = COVERAGE_KINDS.none, offset = 0 }
--: is(NO_COVERAGE, ShaderRecord)
function RenderTarget:add_item(x0, y0, x1, y1, coverage, hole, is_hole_inside_source, paint, color, opacity, mask_image_id, color_image_id, backdrop_image_id)
	--: is(x0, Number); is(y0, Number); is(x1, Number); is(y1, Number); is(coverage, ShaderRecord); is(hole, ShaderRecord)
	--: is(is_hole_inside_source, Boolean); is(paint, ShaderRecord); is(color, Number); is(opacity, Number); is(mask_image_id, Number)
	--: is(color_image_id, Number); is(backdrop_image_id, Number)
	--: returns()
	x0, y0, x1, y1 = max(x0, self.x0), max(y0, self.y0), min(x1, self.x1), min(y1, self.y1)
	if x0 >= x1 or y0 >= y1 then return end
	local items, replaces_destination = self.gpu_painter.items, backdrop_image_id ~= 0
	local uses_plain_shader = not replaces_destination and PLAIN_COVERAGE_KINDS[coverage.kind] == true and PLAIN_COVERAGE_KINDS[hole.kind] == true and PLAIN_PAINT_KINDS[paint.kind] == true
	local offset = items:reserve(WORDS_PER_ITEM)
	local item_index, draw_resources = offset / WORDS_PER_ITEM, self.draw_resources
		-- Items that need no image can be drawn together with any others.
	if draw_resources and self.first_item_index + self.item_count == item_index and draw_resources.replaces_destination == replaces_destination and draw_resources.uses_plain_shader == uses_plain_shader and (mask_image_id == 0 or draw_resources.mask_image_id == 0 or mask_image_id == draw_resources.mask_image_id)
		and (color_image_id == 0 or draw_resources.color_image_id == 0 or color_image_id == draw_resources.color_image_id) and backdrop_image_id == draw_resources.backdrop_image_id then
		if mask_image_id ~= 0 then draw_resources.mask_image_id = mask_image_id end
		if color_image_id ~= 0 then draw_resources.color_image_id = color_image_id end
		self.item_count = self.item_count + 1
	else
		self:end_draw()
		self.draw_resources, self.first_item_index, self.item_count = { mask_image_id = mask_image_id, color_image_id = color_image_id, backdrop_image_id = backdrop_image_id, replaces_destination = replaces_destination, uses_plain_shader = uses_plain_shader }, item_index, 1
	end
	local words, floats = items.words, items.floats
	floats:set(offset, x0) floats:set(offset + 1, y0) floats:set(offset + 2, x1) floats:set(offset + 3, y1)
	words:set(offset + 4, coverage.kind) words:set(offset + 5, coverage.offset) words:set(offset + 6, hole.kind) words:set(offset + 7, hole.offset) words:set(offset + 8, is_hole_inside_source and 1 or 0)
	words:set(offset + 9, paint.kind) words:set(offset + 10, paint.offset) words:set(offset + 11, color % 2 ^ 32)
	floats:set(offset + 12, opacity)
end

-- Returns the offset of the first one in the records.
function GpuPainter:write_floats(values)
	--: is(values, List(Number))
	--: returns(Number)
	local offset = self.records:reserve(#values)
	local floats = self.records.floats
	for index, value in ipairs(values) do floats:set(offset + index - 1, value) end
	return offset
end

-- Writes numbers to the records and returns their offset. is_integer_by_index: true for integers. The others are written as floats.
function GpuPainter:write_record(values, is_integer_by_index)
	--: is(values, List(Number))
	--: is(is_integer_by_index, Map(Number, Boolean))
	--: returns(Number)
	local offset = self.records:reserve(#values)
	local words, floats = self.records.words, self.records.floats
	for index, value in ipairs(values) do
		if is_integer_by_index[index] then words:set(offset + index - 1, value % 2 ^ 32) else floats:set(offset + index - 1, value) end
	end
	return offset
end

-- x, y: where the top left corner of the mask is drawn.
function GpuPainter:write_mask_record(placement, x, y)
	--: is(placement, AtlasPlacement)
	--: is(x, Number); is(y, Number)
	--: returns(ShaderRecord)
	local offset = self.records:reserve(6)
	local words = self.records.words
	words:set(offset, x % 2 ^ 32) words:set(offset + 1, y % 2 ^ 32) words:set(offset + 2, placement.x) words:set(offset + 3, placement.y) words:set(offset + 4, placement.width) words:set(offset + 5, placement.height)
	return { kind = COVERAGE_KINDS.mask, offset = offset }
end

-- Returns nil if the card can't calculate the coverage.
function GpuPainter:write_coverage_record(source)
	--: is(source, shape_coverages.Coverage)
	--: returns(Optional(ShaderRecord))
	local shape_parameters = source.shape_parameters
	if shape_parameters.discriminator == "box" then
		local bounds, corner_radii = shape_parameters.bounds, shape_parameters.corner_radii
		return { kind = COVERAGE_KINDS.box, offset = self:write_floats({ bounds.x0, bounds.y0, bounds.x1, bounds.y1, corner_radii.top_left_x, corner_radii.top_left_y, corner_radii.top_right_x, corner_radii.top_right_y, corner_radii.bottom_right_x, corner_radii.bottom_right_y, corner_radii.bottom_left_x, corner_radii.bottom_left_y }) }
	elseif shape_parameters.discriminator == "blurred_box" and #shape_parameters.slices <= gpu_interface.MOST_SLICES then
		local values = { #shape_parameters.slices, shape_parameters.blur_standard_deviation }
		--: is(values, List(Number))
		for _, slice in ipairs(shape_parameters.slices) do
			local count = #values
			values[count + 1], values[count + 2], values[count + 3], values[count + 4] = slice.top, slice.bottom, slice.x0, slice.x1
		end
		return { kind = COVERAGE_KINDS.soft, offset = self:write_record(values, { true }) }
	end
	return nil
end

local function calculate_pixel_bounds(source)
	--: is(source, shape_coverages.Coverage)
	--: returns(Number, Number, Number, Number)
	local shape_parameters = source.shape_parameters
	if shape_parameters.discriminator == "hole" then return calculate_pixel_bounds(shape_parameters.source) end
	return floor(shape_parameters.bounds.x0), floor(shape_parameters.bounds.y0), ceil(shape_parameters.bounds.x1), ceil(shape_parameters.bounds.y1)
end

-- Paints the coverage with masks. Large shapes only get masks for their edges, because the rest is covered evenly.
function RenderTarget:paint_with_masks(source, x0, y0, x1, y1, paint, color, opacity, color_image_id, backdrop_image_id)
	--: is(source, shape_coverages.Coverage); is(x0, Number); is(y0, Number); is(x1, Number); is(y1, Number); is(paint, ShaderRecord)
	--: is(color, Number); is(opacity, Number); is(color_image_id, Number); is(backdrop_image_id, Number)
	--: returns()
	local gpu_painter = self.gpu_painter
	local coverage_row, width = gpu_painter.memory.Doubles(self.width), x1 - x0
	local band_coverage = gpu_painter.memory.Bytes(MASK_BAND_ROWS * width)
	local row_starts, row_ends = {}, {}
	--: is(row_starts, List(Number)); is(row_ends, List(Number))
	-- Paints some columns of the band.
	local function paint_columns(top, rows, from_x, to_x)
		--: is(top, Number); is(rows, Number); is(from_x, Number); is(to_x, Number)
		--: returns()
		if from_x >= to_x then return end
		local mask_coverage = gpu_painter.memory.Bytes(rows * (to_x - from_x))
		for row = 0, rows - 1 do
			local covered_from, covered_to = max(from_x, row_starts[row + 1] or to_x), min(to_x, row_ends[row + 1] or from_x)
			if covered_from < covered_to then mask_coverage:copy(row * (to_x - from_x) + covered_from - from_x, band_coverage, row * width + covered_from - x0, covered_to - covered_from) end
		end
		local placement = gpu_painter:put_mask(mask_coverage, to_x - from_x, rows, false)
		self:add_item(from_x, top, to_x, top + rows, gpu_painter:write_mask_record(placement, from_x, top), NO_COVERAGE, false, paint, color, opacity, placement.page.id, color_image_id, backdrop_image_id)
	end
	for top = y0, y1 - 1, MASK_BAND_ROWS do
		local rows = min(MASK_BAND_ROWS, y1 - top)
		-- Nothing is covered outside of first_x to end_x. From even_from_x to even_to_x, all rows have the same coverage.
		local first_x, end_x, even_from_x, even_to_x, even_coverage = x1, x0, x0, x1, nil
		--: is(even_coverage, Optional(Number))
		for row = 0, rows - 1 do
			local row_from, row_to, row_even_from, row_even_to, row_value = source:write_row(top + row, coverage_row, x0, x1)
			row_from, row_to = max(row_from, x0), min(row_to, x1)
			row_starts[row + 1], row_ends[row + 1] = row_from, row_to
			first_x, end_x = min(first_x, row_from), max(end_x, row_to)
			if row_from >= row_to then row_even_from, row_even_to, row_value = x0, x1, 0 end
			even_from_x, even_to_x = max(even_from_x, row_even_from), min(even_to_x, row_even_to)
			if even_coverage and even_coverage ~= row_value then even_to_x = even_from_x end
			even_coverage = row_value
			local offset = row * width - x0
			for x = row_from, min(row_to, row_even_from) - 1 do band_coverage:set(offset + x, floor(coverage_row:get(x) * 255 + 0.5)) end
			for x = max(row_from, row_even_to), row_to - 1 do band_coverage:set(offset + x, floor(coverage_row:get(x) * 255 + 0.5)) end
			local even_from, even_to = max(row_from, row_even_from), min(row_to, row_even_to)
			if even_from < even_to then band_coverage:fill(offset + even_from, even_to - even_from, floor(row_value * 255 + 0.5)) end
		end
		if first_x < end_x then
			even_from_x, even_to_x = max(first_x, even_from_x), min(end_x, even_to_x)
			if even_coverage and even_to_x - even_from_x >= MASK_BAND_ROWS then
				paint_columns(top, rows, first_x, even_from_x)
				if even_coverage > 0 then self:add_item(even_from_x, top, even_to_x, top + rows, NO_COVERAGE, NO_COVERAGE, false, paint, color, opacity * even_coverage, 0, color_image_id, backdrop_image_id) end
				paint_columns(top, rows, even_to_x, end_x)
			else
				paint_columns(top, rows, first_x, end_x)
			end
		end
	end
end

-- Adds an item with a hole, without the box that the hole leaves out completely. Otherwise, the card would calculate a shadow or an edge
-- around a window for each pixel of the window. In a scene, that isn't possible, because it can be rotated so that the parts would meet
-- within pixels.
function RenderTarget:paint_around_hole(hole_source, x0, y0, x1, y1, coverage, hole, is_hole_inside_source, paint, color, opacity, color_image_id, backdrop_image_id)
	--: is(hole_source, shape_coverages.Coverage); is(x0, Number); is(y0, Number); is(x1, Number); is(y1, Number)
	--: is(coverage, ShaderRecord); is(hole, ShaderRecord); is(is_hole_inside_source, Boolean); is(paint, ShaderRecord)
	--: is(color, Number); is(opacity, Number); is(color_image_id, Number); is(backdrop_image_id, Number)
	--: returns()
	local shape_parameters, inner_x0, inner_y0, inner_x1, inner_y1 = hole_source.shape_parameters, 0, 0, 0, 0
	if shape_parameters.discriminator == "box" and not self.scene then
		-- Between the round corners, the hole is as wide as its box.
		local bounds, corner_radii = shape_parameters.bounds, shape_parameters.corner_radii
		inner_x0, inner_y0, inner_x1, inner_y1 = max(x0, ceil(bounds.x0)), max(y0, ceil(bounds.y0 + max(corner_radii.top_left_y, corner_radii.top_right_y))), min(x1, floor(bounds.x1)), min(y1, floor(bounds.y1 - max(corner_radii.bottom_right_y, corner_radii.bottom_left_y)))
	else
		-- The shader leaves out the hole.
	end
	if inner_x0 >= inner_x1 or inner_y0 >= inner_y1 then inner_x0, inner_y0, inner_x1, inner_y1 = x0, y1, x1, y1 end
	for _, box in ipairs({ { x0, y0, x1, inner_y0 }, { x0, inner_y0, inner_x0, inner_y1 }, { inner_x1, inner_y0, x1, inner_y1 }, { x0, inner_y1, x1, y1 } }) do
		self:add_item(box[1] or 0, box[2] or 0, box[3] or 0, box[4] or 0, coverage, hole, is_hole_inside_source, paint, color, opacity, 0, color_image_id, backdrop_image_id)
	end
end

function RenderTarget:paint_coverage(source, paint, color, opacity, color_image_id, backdrop_image_id)
	--: is(source, shape_coverages.Coverage)
	--: is(paint, ShaderRecord)
	--: is(color, Number); is(opacity, Number); is(color_image_id, Number); is(backdrop_image_id, Number)
	--: returns()
	local source_x0, source_y0, source_x1, source_y1 = calculate_pixel_bounds(source)
	local x0, y0, x1, y1 = max(source_x0, self.x0), max(source_y0, self.y0), min(source_x1, self.x1), min(source_y1, self.y1)
	if x0 >= x1 or y0 >= y1 then return end
	local shape_parameters, gpu_painter = source.shape_parameters, self.gpu_painter
	if shape_parameters.discriminator == "hole" then
		local coverage = gpu_painter:write_coverage_record(shape_parameters.source)
		local hole = coverage and gpu_painter:write_coverage_record(shape_parameters.hole)
		if coverage and hole then return self:paint_around_hole(shape_parameters.hole, x0, y0, x1, y1, coverage, hole, shape_parameters.is_hole_inside_source, paint, color, opacity, color_image_id, backdrop_image_id) end
	else
		local coverage = gpu_painter:write_coverage_record(source)
		if coverage then return self:add_item(x0, y0, x1, y1, coverage, NO_COVERAGE, false, paint, color, opacity, 0, color_image_id, backdrop_image_id) end
	end
	self:paint_with_masks(source, x0, y0, x1, y1, paint, color, opacity, color_image_id, backdrop_image_id)
end

local PLAIN_COLOR = { kind = PAINT_KINDS.color, offset = 0 }
--: is(PLAIN_COLOR, ShaderRecord)

function RenderTarget:fill_coverage_with_color(source, color)
	--: is(source, shape_coverages.Coverage)
	--: is(color, Number)
	--: returns()
	self:paint_coverage(source, PLAIN_COLOR, color, 1, 0, 0)
end

function RenderTarget:fill(x, y, width, height, color)
	--: is(x, Number); is(y, Number); is(width, Number); is(height, Number); is(color, Number)
	--: returns()
	self:add_item(floor(x + 0.5), floor(y + 0.5), floor(x + width + 0.5), floor(y + height + 0.5), NO_COVERAGE, NO_COVERAGE, false, PLAIN_COLOR, color, 1, 0, 0, 0)
end

local FRAME_INTEGERS = { [7] = true, [8] = true }
--: is(FRAME_INTEGERS, Map(Number, Boolean))

function RenderTarget:round_rect(x, y, width, height, corner_radius, fill_color, border_width, border_color)
	--: is(x, Number); is(y, Number); is(width, Number); is(height, Number); is(corner_radius, Number); is(fill_color, Optional(Number)); is(border_width, Optional(Number))
	--: is(border_color, Optional(Number))
	--: returns()
	local offset = self.gpu_painter:write_record({ x, y, width, height, max(0, min(corner_radius, width / 2, height / 2)), border_color and border_width or 0, fill_color or 0, border_color or 0 }, FRAME_INTEGERS)
	self:add_item(floor(x), floor(y), ceil(x + width), ceil(y + height), NO_COVERAGE, NO_COVERAGE, false, { kind = PAINT_KINDS.frame, offset = offset }, 0, 1, 0, 0, 0)
end

function RenderTarget:stroke(points, line_width, color)
	--: is(points, List(Number)); is(line_width, Number); is(color, Number)
	--: returns()
	local x0, y0, x1, y1, margin = huge, huge, -huge, -huge, line_width / 2 + 0.5
	for index, value in ipairs(points) do
		if index % 2 == 1 then x0, x1 = min(x0, value), max(x1, value) else y0, y1 = min(y0, value), max(y1, value) end
	end
	if x0 > x1 or y0 > y1 then return end
	x0, y0, x1, y1 = max(self.x0, floor(x0 - margin)), max(self.y0, floor(y0 - margin)), min(self.x1, ceil(x1 + margin)), min(self.y1, ceil(y1 + margin))
	if x0 >= x1 or y0 >= y1 then return end
	local count, gpu_painter = floor(#points / 2), self.gpu_painter
	if count <= gpu_interface.MOST_POINTS then
		local values = { count, line_width }
		--: is(values, List(Number))
		for index = 1, 2 * count do values[index + 2] = points[index] or 0 end
		local coverage = { kind = COVERAGE_KINDS.stroke, offset = gpu_painter:write_record(values, { true }) }
		--: is(coverage, ShaderRecord)
		self:add_item(x0, y0, x1, y1, coverage, NO_COVERAGE, false, PLAIN_COLOR, color, 1, 0, 0, 0)
		return
	end
	-- Drawn in white on a transparent surface, so that each channel is the coverage.
	local width, height, moved_points = x1 - x0, y1 - y0, {}
	--: is(moved_points, List(Number))
	for index, value in ipairs(points) do moved_points[index] = value - (index % 2 == 1 and x0 or y0) end
	local surface, coverage = raster.create_surface(gpu_painter.memory, width, height, gpu_painter.pixel_row_blender), gpu_painter.memory.Bytes(width * height)
	raster.draw_polyline(surface, moved_points, line_width, 0xffffffff)
	for index = 0, width * height - 1 do coverage:set(index, surface.pixels:get(index) % 256) end
	local placement = gpu_painter:put_mask(coverage, width, height, false)
	self:add_item(x0, y0, x1, y1, gpu_painter:write_mask_record(placement, x0, y0), NO_COVERAGE, false, PLAIN_COLOR, color, 1, placement.page.id, 0, 0)
end

function RenderTarget:mask(image, x, y, color)
	--: is(image, glyph_rasterizers.GlyphBitmap)
	--: is(x, Number); is(y, Number); is(color, Number)
	--: returns()
	local coverage, width, height = image.alpha, image.width, image.height
	if not coverage or width == 0 or height == 0 then return end
	local placement = self.gpu_painter:put_mask(coverage, width, height, true)
	self:add_item(x, y, x + width, y + height, self.gpu_painter:write_mask_record(placement, x, y), NO_COVERAGE, false, PLAIN_COLOR, color, 1, placement.page.id, 0, 0)
end

local IMAGE_INTEGERS = { [7] = true, [8] = true, [9] = true, [10] = true, [11] = true, [27] = true }
--: is(IMAGE_INTEGERS, Map(Number, Boolean))

-- Returns the record and the id of the image that it needs.
function GpuPainter:write_image_record(image_plan)
	--: is(image_plan, paints.ImagePlan)
	--: returns(ShaderRecord, Number)
	local from_device, image = image_plan.from_device, image_plan.image
	local placement = self:upload_image(image.pixels, image.width, image.height)
	local values = { from_device.a, from_device.b, from_device.c, from_device.d, from_device.e, from_device.f, image_plan.is_tiled and 1 or 0, placement.x, placement.y, image.width }
	--: is(values, List(Number))
	for _, sections in ipairs({ image_plan.horizontal_sections, image_plan.vertical_sections }) do
		values[#values + 1] = #sections
		for index = 1, gpu_interface.PIECES do
			local section, count = sections[index], #values
			if section then
				values[count + 1], values[count + 2], values[count + 3], values[count + 4], values[count + 5] = section.box_from, section.box_to, section.image_from, section.image_to, section.repeat_count
			else
				values[count + 1], values[count + 2], values[count + 3], values[count + 4], values[count + 5] = 0, 1, 0, 1, 1
			end
		end
	end
	return { kind = PAINT_KINDS.picture, offset = self:write_record(values, IMAGE_INTEGERS) }, placement.page.id
end

function RenderTarget:image(pixels, width, height, x, y)
	--: is(pixels, Pixels)
	--: is(width, Number); is(height, Number); is(x, Number); is(y, Number)
	--: returns()
	if width <= 0 or height <= 0 or max(x, self.x0) >= min(x + width, self.x1) or max(y, self.y0) >= min(y + height, self.y1) then return end
	local image_plan = { discriminator = "image", from_device = { a = 1, b = 0, c = 0, d = 1, e = -x, f = -y }, image = { pixels = pixels, width = width, height = height },
		horizontal_sections = { { box_from = 0, box_to = width, image_from = 0, image_to = width, repeat_count = 1 } }, vertical_sections = { { box_from = 0, box_to = height, image_from = 0, image_to = height, repeat_count = 1 } }, is_tiled = false }
	--: is(image_plan, paints.ImagePlan)
	local paint, page_image_id = self.gpu_painter:write_image_record(image_plan)
	self:add_item(x, y, x + width, y + height, NO_COVERAGE, NO_COVERAGE, false, paint, 0, 1, 0, page_image_id, 0)
end

-- Returns the offset of the colors in the records.
function GpuPainter:write_gradient_colors(color_table)
	--: is(color_table, paints.GradientColorTable)
	--: returns(Number)
	local known_offset = self.color_table_offsets[color_table]
	if known_offset then return known_offset end
	local offset = self.records:reserve(color_table.color_count)
	self.records.words:copy(offset, color_table.colors, 0, color_table.color_count)
	self.color_table_offsets[color_table] = offset
	return offset
end

local LINEAR_GRADIENT_INTEGERS, RADIAL_GRADIENT_INTEGERS = { true, true, [10] = true }, { true, true, [13] = true }
--: is(LINEAR_GRADIENT_INTEGERS, Map(Number, Boolean)); is(RADIAL_GRADIENT_INTEGERS, Map(Number, Boolean))

-- Returns the offset of the weights in the records.
function GpuPainter:write_kernel_weights(taps)
	--: is(taps, resampling.Taps)
	--: returns(Number)
	local known_offset = self.weight_offsets[taps]
	if known_offset then return known_offset end
	local size = taps.weights:size()
	local offset = self.records:reserve(size)
	self.records.floats:copy(offset, taps.weights, 0, size)
	self.weight_offsets[taps] = offset
	return offset
end

local SCALED_IMAGE_INTEGERS = { [14] = true, [15] = true, [16] = true, [17] = true, [18] = true, [19] = true, [20] = true, [21] = true, [22] = true, [23] = true }
--: is(SCALED_IMAGE_INTEGERS, Map(Number, Boolean))
-- Larger than any image. Infinity isn't used, because Vulkan doesn't define what the card does with it.
local UNBOUNDED_COORDINATE = 1e30

-- Paints the coverage once for each part of the image. Each pixel belongs to exactly one of them, determined by its center.
function RenderTarget:paint_scaled_image(source, plan)
	--: is(source, shape_coverages.Coverage)
	--: is(plan, resampled_images.ScaledImagePlan)
	--: returns()
	local gpu_painter, device_to_source, scene = self.gpu_painter, plan.device_to_source, self.scene
	if scene and plan.is_approximation then scene.has_approximations = true end
	local x0, y0, x1, y1 = self.x0, self.y0, self.x1, self.y1
	-- Relative to a nearby origin, because floats only have 24 bits of precision.
	local left, top = floor(device_to_source.a * x0 + device_to_source.c * y0 + device_to_source.e), floor(device_to_source.b * x0 + device_to_source.d * y0 + device_to_source.f)
	for _, image_part in ipairs(plan.image_parts) do
		self:clip(max(x0, image_part.device_x0), max(y0, image_part.device_y0), min(x1, image_part.device_x1), min(y1, image_part.device_y1))
		if self.x0 < self.x1 and self.y0 < self.y1 then
			local image, horizontal_taps, vertical_taps = image_part.image, image_part.horizontal_taps, image_part.vertical_taps
			local placement = gpu_painter:upload_image(image.pixels, image.width, image.height)
			local values = { device_to_source.a, device_to_source.b, device_to_source.c, device_to_source.d, device_to_source.e - left, device_to_source.f - top, max(-UNBOUNDED_COORDINATE, image_part.x0 - left), max(-UNBOUNDED_COORDINATE, image_part.y0 - top), min(UNBOUNDED_COORDINATE, image_part.x1 - left), min(UNBOUNDED_COORDINATE, image_part.y1 - top),
				image_part.x - left, image_part.y - top, image_part.source_pixels_per_pixel, placement.x, placement.y, image.width, image.height, gpu_painter:write_kernel_weights(horizontal_taps), horizontal_taps.tap_count, horizontal_taps.first_tap_offset, gpu_painter:write_kernel_weights(vertical_taps), vertical_taps.tap_count, vertical_taps.first_tap_offset }
			--: is(values, List(Number))
			self:paint_coverage(source, { kind = PAINT_KINDS.scaled, offset = gpu_painter:write_record(values, SCALED_IMAGE_INTEGERS) }, 0, 1, placement.page.id, 0)
		end
	end
	self:clip(x0, y0, x1, y1)
end

local ALL_INTEGERS = { true, true, true, true, true }
--: is(ALL_INTEGERS, Map(Number, Boolean))

local function has_square_corners(corner_radii)
	--: is(corner_radii, shape_coverages.CornerRadii)
	--: returns(Boolean)
	return corner_radii.top_left_x == 0 and corner_radii.top_left_y == 0 and corner_radii.top_right_x == 0 and corner_radii.top_right_y == 0 and corner_radii.bottom_right_x == 0 and corner_radii.bottom_right_y == 0 and corner_radii.bottom_left_x == 0 and corner_radii.bottom_left_y == 0
end

function RenderTarget:fill_coverage_with_paint(source, paint, from_device)
	--: is(source, shape_coverages.Coverage)
	--: is(paint, paints.Paint)
	--: is(from_device, Affine)
	--: returns()
	local gpu_painter = self.gpu_painter
	local scene = self.scene
	if scene and paint.discriminator == "image_pyramid" then
		local change_tracker = paint.image_pyramid.changes
		scene.versions_by_change_tracker[change_tracker] = change_tracker.version
	elseif scene and paint.discriminator == "externally_rendered_image" then
		local change_log = paint.externally_rendered_image.change_log
		scene.versions_by_change_tracker[change_log] = change_log.version
	else
		-- Others don't change.
	end
	local region = { x0 = self.x0, y0 = self.y0, x1 = self.x1, y1 = self.y1, left = self.visible_x0, top = self.visible_y0, right = self.visible_x1, bottom = self.visible_y1,
		is_content_moving = self.is_content_moving, is_content_resizing_or_rotating = self.is_content_resizing_or_rotating, deferred_render_tasks = nil }
	--: is(region, resampled_images.PaintRegion)
	if paint.discriminator == "video_frame" then
		local frame = paint.planes
		local frame_plan = gpu_painter.paint_renderer:plan_video_frame(paint, from_device, region, function(width, height) return gpu_painter:convert_video_frame(frame, width, height) end)
		if not frame_plan then return end
		if frame_plan.discriminator == "scaled" then return self:paint_scaled_image(source, frame_plan) end
		local placement, shape_parameters = gpu_painter:upload_image(frame_plan.image.pixels, frame_plan.image.width, frame_plan.image.height), source.shape_parameters
		gpu_painter.next_video_frame, gpu_painter.next_frame_width, gpu_painter.next_frame_height = paint.next_planes, frame_plan.image.width, frame_plan.image.height
		if shape_parameters.discriminator == "box" and not scene and has_square_corners(shape_parameters.corner_radii) then
			local bounds = shape_parameters.bounds
			if bounds.x0 % 1 == 0 and bounds.y0 % 1 == 0 and bounds.x1 % 1 == 0 and bounds.y1 % 1 == 0 then
				return self:copy_image(placement.page.id, frame_plan.x, frame_plan.y, max(bounds.x0, frame_plan.x), max(bounds.y0, frame_plan.y), min(bounds.x1, frame_plan.x + frame_plan.image.width), min(bounds.y1, frame_plan.y + frame_plan.image.height))
			end
		else
			-- The edges have to be blended with what is behind them.
		end
		return self:paint_coverage(source, { kind = PAINT_KINDS.layer, offset = gpu_painter:write_record({ frame_plan.x, frame_plan.y }, ALL_INTEGERS) }, 0, 1, placement.page.id, 0)
	end
	if paint.discriminator == "externally_rendered_image" then
		local latest_frame = paint.externally_rendered_image.latest_frame
		local shared_gpu_image = latest_frame and latest_frame.shared_gpu_image
		local identity_image = shared_gpu_image and gpu_painter.identity_image_by_shared_image[shared_gpu_image]
		if shared_gpu_image and identity_image then
			gpu_painter:mark_shared_image_read(shared_gpu_image)
			if scene then scene.shared_images[#scene.shared_images + 1] = shared_gpu_image end
			local image_plan = gpu_painter.paint_renderer:plan_gpu_image(paint, identity_image, from_device, region)
			if not image_plan then return end
			if image_plan.discriminator == "scaled" then return self:paint_scaled_image(source, image_plan) end
			local placement = gpu_painter:upload_image(identity_image.pixels, identity_image.width, identity_image.height)
			return self:paint_coverage(source, { kind = PAINT_KINDS.layer, offset = gpu_painter:write_record({ image_plan.x, image_plan.y }, ALL_INTEGERS) }, 0, 1, placement.page.id, 0)
		end
	else
		-- Plans of the others are created in the same way.
	end
	local plan = gpu_painter.paint_renderer:create_plan(paint, from_device, region)
	if not plan then return end
	if plan.discriminator == "scaled" then return self:paint_scaled_image(source, plan) end
	if plan.discriminator == "image" then
		local image_record, page_image_id = gpu_painter:write_image_record(plan)
		self:paint_coverage(source, image_record, 0, 1, page_image_id, 0)
		return
	end
	local color_table = plan.color_table
	local values = { gpu_painter:write_gradient_colors(color_table), color_table.color_count, color_table.colors_per_unit, color_table.start, color_table.first_position, color_table.last_position }
	--: is(values, List(Number))
	local kind = PAINT_KINDS.linear
	if plan.discriminator == "linear" then
		values[7], values[8], values[9], values[10] = plan.position_at_origin, plan.position_per_pixel_x, plan.position_per_pixel_y, plan.is_repeating and 1 or 0
	else
		local device_to_gradient = plan.from_device
		values[7], values[8], values[9], values[10], values[11], values[12] = device_to_gradient.a, device_to_gradient.b, device_to_gradient.c, device_to_gradient.d, device_to_gradient.e, device_to_gradient.f
		if plan.discriminator == "radial" then
			kind, values[13] = PAINT_KINDS.radial, plan.is_repeating and 1 or 0
		else
			kind, values[13] = PAINT_KINDS.conic, plan.angle
		end
	end
	self:paint_coverage(source, { kind = kind, offset = gpu_painter:write_record(values, plan.discriminator == "linear" and LINEAR_GRADIENT_INTEGERS or plan.discriminator == "radial" and RADIAL_GRADIENT_INTEGERS or { true, true }) }, 0, 1, 0, 0)
end

-- Groups ----------------------------------------------------------------------------------------------------------------

function RenderTarget:draw_composited_group(options, draw_contents)
	--: is(options, CompositingOptions)
	--: is(draw_contents, Function({ Painter }, {}))
	--: returns()
	local source, gpu_painter = options.clip_coverage, self.gpu_painter
	local x0, y0, x1, y1 = self.x0, self.y0, self.x1, self.y1
	if source then
		local source_x0, source_y0, source_x1, source_y1 = calculate_pixel_bounds(source)
		x0, y0, x1, y1 = max(x0, source_x0), max(y0, source_y0), min(x1, source_x1), min(y1, source_y1)
		if x0 >= x1 or y0 >= y1 then return end
	end
	local clip_x0, clip_y0, clip_x1, clip_y1 = self.x0, self.y0, self.x1, self.y1
	self:clip(x0, y0, x1, y1)
	local width, height = x1 - x0, y1 - y0
	local layer_image_id = gpu_painter:create_image_id()
	local layer, scene = create_render_target(gpu_painter, layer_image_id, x0, y0, width, height, x0, y0, self.width, self.coverage_factory), self.scene
	layer.scene, layer.is_content_moving, layer.is_content_resizing_or_rotating = scene, self.is_content_moving, self.is_content_resizing_or_rotating
	layer.visible_x0, layer.visible_y0, layer.visible_x1, layer.visible_y1 = self.visible_x0, self.visible_y0, self.visible_x1, self.visible_y1
	-- Copies what is behind the group to another image.
	local function copy_backdrop(destination_image_id)
		--: is(destination_image_id, Number)
		--: returns()
		command_protocol.code.copy(gpu_painter.drawing_steps, self.image_id, destination_image_id, x0 - self.origin_x, y0 - self.origin_y, width, height, 0, 0)
	end
	if options.blends_with_backdrop then
		self:end_step()
		command_protocol.code.picture(gpu_painter.setup_steps, layer_image_id, "color", width, height)
		copy_backdrop(layer_image_id)
		layer.is_cleared_first = false
	end
	draw_contents(layer)
	local content_replaces_backdrop = options.content_replaces_backdrop
	-- A layer without content is still needed where it takes the place of what is behind it.
	if #layer.draw_words > 0 or layer.item_count > 0 or not layer.is_cleared_first or content_replaces_backdrop then
		if not options.blends_with_backdrop then command_protocol.code.picture(gpu_painter.setup_steps, layer_image_id, "color", width, height) end
		if scene then scene.layer_image_ids[#scene.layer_image_ids + 1] = layer_image_id else gpu_painter.released_image_ids[#gpu_painter.released_image_ids + 1] = layer_image_id end
		layer:end_step()
		local values, backdrop_image_id, kind = { x0, y0 }, 0, PAINT_KINDS.layer
		--: is(values, List(Number))
		if options.blends_with_backdrop or options.blend_mode ~= "normal" or content_replaces_backdrop then
			self:end_step()
			backdrop_image_id = gpu_painter:create_image_id()
			command_protocol.code.picture(gpu_painter.setup_steps, backdrop_image_id, "color", width, height)
			gpu_painter.released_image_ids[#gpu_painter.released_image_ids + 1] = backdrop_image_id
			copy_backdrop(backdrop_image_id)
			values[3], values[4], values[5], kind = x0, y0, BLEND_MODE_NUMBERS[(options.blends_with_backdrop or content_replaces_backdrop) and "mixed" or options.blend_mode] or 0, PAINT_KINDS.blended
		end
		local paint = { kind = kind, offset = gpu_painter:write_record(values, ALL_INTEGERS) }
		--: is(paint, ShaderRecord)
		if source then
			self:paint_coverage(source, paint, 0, options.opacity, layer_image_id, backdrop_image_id)
		else
			self:add_item(x0, y0, x1, y1, NO_COVERAGE, NO_COVERAGE, false, paint, 0, options.opacity, 0, layer_image_id, backdrop_image_id)
		end
	end
	self:clip(clip_x0, clip_y0, clip_x1, clip_y1)
end

local DISTORTION_INTEGERS = { true, true, true, true, true, true, [7] = false, [8] = true, [9] = true, [10] = true, [11] = true }
--: is(DISTORTION_INTEGERS, Map(Number, Boolean))

function RenderTarget:draw_distorted_group(distortion_plan, is_coarse, draw_contents)
	--: is(distortion_plan, distortions.Distortion); is(is_coarse, Boolean)
	--: is(draw_contents, Function({ Painter, distortions.DistortionLevel }, {}))
	--: returns()
	local gpu_painter, scene, points = self.gpu_painter, self.scene, {}
	--: is(points, List(Number))
	for index, u in ipairs(distortion_plan.corner_us) do points[2 * index - 1], points[2 * index] = u, distortion_plan.corner_vs[index] or 0 end
	local corners_offset, level_indexes_offset = gpu_painter:write_floats(points), gpu_painter.records:reserve(#distortion_plan.level_index_by_cell)
	for index, value in ipairs(distortion_plan.level_index_by_cell) do gpu_painter.records.words:set(level_indexes_offset + index - 1, value) end
	for index, level in ipairs(distortion_plan.levels) do
		local layer_image_id, width, height = gpu_painter:create_image_id(), level.width, level.height
		local layer = create_render_target(gpu_painter, layer_image_id, 0, 0, width, height, 0, 0, width, gpu_painter:get_coverage_factory(width))
		layer.scene, layer.is_content_moving, layer.is_content_resizing_or_rotating = scene, self.is_content_moving, self.is_content_resizing_or_rotating
		draw_contents(layer, level)
		if #layer.draw_words > 0 or layer.item_count > 0 or not layer.is_cleared_first then
			command_protocol.code.picture(gpu_painter.setup_steps, layer_image_id, "color", width, height)
			if scene then scene.layer_image_ids[#scene.layer_image_ids + 1] = layer_image_id else gpu_painter.released_image_ids[#gpu_painter.released_image_ids + 1] = layer_image_id end
			layer:end_step()
			local offset = gpu_painter:write_record({ distortion_plan.x, distortion_plan.y, distortion_plan.cell_size, distortion_plan.column_count, distortion_plan.row_count, index, level.scale, level.x, level.y, corners_offset, level_indexes_offset }, DISTORTION_INTEGERS)
			self:add_item(level.left, level.top, level.right, level.bottom, NO_COVERAGE, NO_COVERAGE, false, { kind = PAINT_KINDS.bent, offset = offset }, 0, 1, 0, layer_image_id, 0)
		end
	end
end

local FILTER_INTEGERS, NOISE_FILTER_INTEGERS = { true, true, [8] = true, [9] = true, [10] = true }, { true, true, [8] = true, [9] = true, [10] = true, [12] = true, [13] = true }
--: is(FILTER_INTEGERS, Map(Number, Boolean)); is(NOISE_FILTER_INTEGERS, Map(Number, Boolean))

function RenderTarget:draw_filtered_group(plan, x0, y0, x1, y1, draw_contents)
	--: is(plan, filters.FilterPlan); is(x0, Number); is(y0, Number); is(x1, Number); is(y1, Number)
	--: is(draw_contents, Function({ Painter }, {}))
	--: returns()
	local gpu_painter, scene, source_area = self.gpu_painter, self.scene, plan.content_area
	-- Creates the image of a target for a pass or for the content.
	local function create_target_image(width, height, target)
		--: is(width, Number); is(height, Number); is(target, RenderTarget)
		--: returns()
		target.scene, target.is_content_moving, target.is_content_resizing_or_rotating = scene, self.is_content_moving, self.is_content_resizing_or_rotating
		command_protocol.code.picture(gpu_painter.setup_steps, target.image_id, "color", width, height)
		if scene then scene.layer_image_ids[#scene.layer_image_ids + 1] = target.image_id else gpu_painter.released_image_ids[#gpu_painter.released_image_ids + 1] = target.image_id end
	end
	local source_target = create_render_target(gpu_painter, gpu_painter:create_image_id(), 0, 0, source_area.width, source_area.height, 0, 0, source_area.width, gpu_painter:get_coverage_factory(source_area.width))
	create_target_image(source_area.width, source_area.height, source_target)
	draw_contents(source_target)
	source_target:end_step()
	for index, pass in ipairs(plan.passes) do
		local output_area, sampling_bounds, is_last = pass.output_area, pass.sampling_bounds, index == #plan.passes
		local left, top = max(0, floor(sampling_bounds.x0) - source_area.x), max(0, floor(sampling_bounds.y0) - source_area.y)
		local color, noise = is_last and plan.color, is_last and plan.noise
		local values = { source_area.x, source_area.y, pass.source_pixels_per_pixel, left, top, max(left, min(source_area.width, ceil(sampling_bounds.x1) - source_area.x) - 1), max(top, min(source_area.height, ceil(sampling_bounds.y1) - source_area.y) - 1), #pass.samples / 3, gpu_painter:write_floats(pass.samples),
			color and 1 or noise and 2 or 0, color and color.brightness or noise and noise.peak_to_peak_amplitude or 0, color and color.contrast or noise and plan.noise_origin_x or 0, color and color.saturation or noise and plan.noise_origin_y or 0 }
		--: is(values, List(Number))
		local paint = { kind = PAINT_KINDS.filtered, offset = gpu_painter:write_record(values, noise and NOISE_FILTER_INTEGERS or FILTER_INTEGERS) } --: is(paint, ShaderRecord)
		if is_last then return self:add_item(x0, y0, x1, y1, NO_COVERAGE, NO_COVERAGE, false, paint, 0, 1, 0, source_target.image_id, 0) end
		local target = create_render_target(gpu_painter, gpu_painter:create_image_id(), output_area.x, output_area.y, output_area.width, output_area.height, output_area.x, output_area.y, output_area.width, self.coverage_factory)
		create_target_image(output_area.width, output_area.height, target)
		target:add_item(output_area.x, output_area.y, output_area.x + output_area.width, output_area.y + output_area.height, NO_COVERAGE, NO_COVERAGE, false, paint, 0, 1, 0, source_target.image_id, 0)
		target:end_step()
		source_target, source_area = target, output_area
	end
end

-- Movable groups --------------------------------------------------------------------------------------------------------

local function calculate_scale(affine)
	--: is(affine, Affine)
	--: returns(Number)
	return math.sqrt(math.abs(affine.a * affine.d - affine.b * affine.c))
end

-- Returns the translation between two placements, or nil if it isn't in whole pixels or isn't the only difference.
local function find_whole_pixel_translation(from, to)
	--: is(from, painters.ContentPlacement); is(to, painters.ContentPlacement)
	--: returns(Optional(Number), Number)
	local from_affine, to_affine, tolerance = from.to_device, to.to_device, 1e-6
	if (from.pixel_alignment == nil) ~= (to.pixel_alignment == nil) or from_affine.a ~= to_affine.a or from_affine.b ~= to_affine.b or from_affine.c ~= to_affine.c or from_affine.d ~= to_affine.d then return nil, 0 end
	local x, y = floor(to_affine.e - from_affine.e + 0.5), floor(to_affine.f - from_affine.f + 0.5)
	if math.abs(to_affine.e - from_affine.e - x) > tolerance or math.abs(to_affine.f - from_affine.f - y) > tolerance then return nil, 0 end
	return x, y
end

function GpuPainter:drop_scene(scene)
	--: is(scene, RecordedScene)
	--: returns()
	local function release_image(id)
		--: is(id, Number)
		--: returns()
		self.released_image_ids[#self.released_image_ids + 1], self.scene_image_ids[id] = id, nil
	end
	for _, id in ipairs(scene.layer_image_ids) do release_image(id) end
	for _, piece in ipairs(scene.pieces) do release_image(piece.id) end
end

function GpuPainter:drop_pending(movable)
	--: is(movable, movable_groups.MovableTransform)
	--: returns()
	local pending_scene = self.pending_scene_by_movable[movable]
	if not pending_scene then return end
	self.pending_scene_by_movable[movable] = nil
	for _, scene in pairs(pending_scene.finished_bands) do self:drop_scene(scene) end
end

-- Returns whether nothing that the scene refers to has changed.
function GpuPainter:is_scene_current(scene)
	--: is(scene, RecordedScene)
	--: returns(Boolean)
	if scene.epoch ~= self.epoch then return false end
	for nested_movable, count in pairs(scene.change_counts_by_movable) do
		if nested_movable.change_count ~= count then return false end
	end
	for change_tracker, version in pairs(scene.versions_by_change_tracker) do
		if change_tracker.version ~= version then return false end
	end
	return true
end

-- Returns one scene that contains all bands, or nil if one is missing or outdated.
function GpuPainter:combine_finished_bands(pending_scene)
	--: is(pending_scene, PendingScene)
	--: returns(Optional(RecordedScene))
	local pieces, layer_image_ids, change_counts_by_movable, versions_by_change_tracker, has_approximations = {}, {}, weak_map(), weak_map(), false
	--: is(pieces, List(ScenePiece)); is(layer_image_ids, List(Number))
	local shared_images = {} --: is(shared_images, List(shared_gpu_images.SharedGpuImage))
	--: is(change_counts_by_movable, Map(movable_groups.MovableTransform, Number)); is(versions_by_change_tracker, Map(change_tracking.ChangeLog, Number))
	for index = 1, pending_scene.band_count do
		local scene = pending_scene.finished_bands[index]
		if not scene or not self:is_scene_current(scene) then return nil end
		for _, piece in ipairs(scene.pieces) do pieces[#pieces + 1] = piece end
		for _, id in ipairs(scene.layer_image_ids) do layer_image_ids[#layer_image_ids + 1] = id end
		for key, count in pairs(scene.change_counts_by_movable) do change_counts_by_movable[key] = count end
		for key, version in pairs(scene.versions_by_change_tracker) do versions_by_change_tracker[key] = version end
		for _, shared_gpu_image in ipairs(scene.shared_images) do shared_images[#shared_images + 1] = shared_gpu_image end
		has_approximations = has_approximations or scene.has_approximations
	end
	local scene = { shared_images = shared_images, pieces = pieces, content_identity = pending_scene.content_identity, placement = pending_scene.placement, x0 = pending_scene.x0, y0 = pending_scene.y0, x1 = pending_scene.x1, y1 = pending_scene.y1, layer_image_ids = layer_image_ids, change_counts_by_movable = change_counts_by_movable, versions_by_change_tracker = versions_by_change_tracker,
		has_approximations = has_approximations, is_moving = false, epoch = self.epoch, last_used_order = self.order_number }
	--: is(scene, RecordedScene)
	return scene
end

-- x0, y0, x1, y1: the part to record, in the coordinates of the group. top, bottom: records only these rows of device pixels. nil: all.
function GpuPainter:record_scene(content_identity, placement, x0, y0, x1, y1, top, bottom, draw_contents)
	--: is(content_identity, painters.ContentIdentity); is(placement, painters.ContentPlacement)
	--: is(x0, Number); is(y0, Number); is(x1, Number); is(y1, Number)
	--: is(top, Optional(Number)); is(bottom, Optional(Number))
	--: is(draw_contents, painters.DrawContent)
	--: returns(RecordedScene)
	local new_piece = { id = self:create_image_id(), first_item_offset = 0, draw_words = {} }
	--: is(new_piece, ScenePiece)
	local scene = { shared_images = {}, pieces = {}, content_identity = content_identity, placement = placement, x0 = x0, y0 = y0, x1 = x1, y1 = y1, layer_image_ids = {}, change_counts_by_movable = weak_map(), versions_by_change_tracker = weak_map(), has_approximations = false, is_moving = false, epoch = self.epoch,
		last_used_order = self.order_number }
	--: is(scene, RecordedScene)
	-- end_draw looks up the piece in the scene while the contents are drawn.
	local pieces = scene.pieces
	pieces[1] = new_piece
	local piece = pieces[1]
	local left, top_row, right, bottom_row = affines.transform_bounds(placement.to_device, x0, y0, x1, y1)
	left, top_row, right, bottom_row = floor(left) - 1, floor(top_row) - 1, ceil(right) + 1, ceil(bottom_row) + 1
	if top and bottom then top_row, bottom_row = max(top_row, top), max(min(bottom_row, bottom), max(top_row, top)) end
	local words, records, items, tables, taps = self.words, self.records, self.items, self.color_table_offsets, self.weight_offsets
	self.records, self.items, self.color_table_offsets, self.weight_offsets = create_word_buffer(self.memory, 4096), create_word_buffer(self.memory, 256 * WORDS_PER_ITEM), weak_map(), weak_map()
	local own_records, own_items = self.records, self.items
	local target = create_render_target(self, 0, left, top_row, right - left, bottom_row - top_row, left, top_row, right - left, self:get_coverage_factory(right - left))
	target.scene = scene
	draw_contents(target, placement)
	target:end_draw()
	self.records, self.items, self.color_table_offsets, self.weight_offsets = records, items, tables, taps
	piece.draw_words, piece.first_item_offset = target.draw_words, own_records.count
	local count = own_records.count + own_items.count
	if count == 0 then count = 1 end
	local word_offset = words:reserve(count)
	words.words:copy(word_offset, own_records.words, 0, own_records.count)
	words.words:copy(word_offset + own_records.count, own_items.words, 0, own_items.count)
	command_protocol.code.records(self.setup_steps, piece.id, word_offset, count)
	-- Groups in the scene were drawn before the offset of its items was known.
	for index, value in ipairs(self.drawing_steps) do
		if value == -piece.id - 0.5 then self.drawing_steps[index] = piece.first_item_offset end
	end
	self.scene_image_ids[piece.id] = true
	for _, id in ipairs(scene.layer_image_ids) do self.scene_image_ids[id] = true end
	return scene
end

-- For a group that stopped moving: requests what is missing of its scene at rest. Returns whether the scene from the movement has to be
-- shown until that is finished.
function RenderTarget:request_missing_bands(movable, content_identity, moving_scene, placement_at_rest, x0, y0, x1, y1, draw_contents)
	--: is(movable, movable_groups.MovableTransform); is(content_identity, painters.ContentIdentity); is(moving_scene, RecordedScene)
	--: is(placement_at_rest, painters.ContentPlacement)
	--: is(x0, Number); is(y0, Number); is(x1, Number); is(y1, Number)
	--: is(draw_contents, painters.DrawContent)
	--: returns(Boolean)
	local gpu_painter, deferred_render_tasks, from_device = self.gpu_painter, self.deferred_render_tasks, affines.invert(placement_at_rest.to_device)
	if not deferred_render_tasks or not moving_scene.is_moving or not from_device or not gpu_painter:is_scene_current(moving_scene) then return false end
	local pending_scene = gpu_painter.pending_scene_by_movable[movable]
	if not pending_scene or pending_scene.content_identity ~= content_identity then
		gpu_painter:drop_pending(movable)
		-- The whole visible part, not only the one that is drawn now.
		local visible_x0, visible_y0, visible_x1, visible_y1 = affines.transform_bounds(from_device, self.visible_x0 - 1, self.visible_y0 - 1, self.visible_x1 + 1, self.visible_y1 + 1)
		visible_x0, visible_y0, visible_x1, visible_y1 = max(visible_x0, x0), max(visible_y0, y0), min(visible_x1, x1), min(visible_y1, y1)
		if visible_x0 >= visible_x1 or visible_y0 >= visible_y1 or visible_x0 < moving_scene.x0 or visible_y0 < moving_scene.y0 or visible_x1 > moving_scene.x1 or visible_y1 > moving_scene.y1 then return false end
		local _, top, _, bottom = affines.transform_bounds(placement_at_rest.to_device, visible_x0, visible_y0, visible_x1, visible_y1)
		top, bottom = floor(top) - 1, ceil(bottom) + 1
		local new_pending_scene = { content_identity = content_identity, placement = placement_at_rest, x0 = visible_x0, y0 = visible_y0, x1 = visible_x1, y1 = visible_y1, top = top, band_count = ceil((bottom - top) / SCENE_BAND_ROWS), finished_bands = {}, last_used_order = gpu_painter.order_number }
		--: is(new_pending_scene, PendingScene)
		local pending_scene_by_movable = gpu_painter.pending_scene_by_movable
		pending_scene_by_movable[movable] = new_pending_scene
		pending_scene = pending_scene_by_movable[movable]
	end
	pending_scene.last_used_order = gpu_painter.order_number
	local requested_scene = pending_scene
	for index = 1, pending_scene.band_count do
		local finished_band = pending_scene.finished_bands[index]
		if finished_band and not gpu_painter:is_scene_current(finished_band) then
			gpu_painter:drop_scene(finished_band)
			pending_scene.finished_bands[index] = nil
		end
		if not pending_scene.finished_bands[index] then
			local band_top = pending_scene.top + (index - 1) * SCENE_BAND_ROWS
			local deferred_render_task = { x0 = self.visible_x0, y0 = band_top, x1 = self.visible_x1, y1 = band_top + SCENE_BAND_ROWS, run = function()
				if gpu_painter.pending_scene_by_movable[movable] ~= requested_scene or requested_scene.finished_bands[index] or movable.is_moving then return end
				requested_scene.finished_bands[index] = gpu_painter:record_scene(content_identity, requested_scene.placement, requested_scene.x0, requested_scene.y0, requested_scene.x1, requested_scene.y1, band_top, band_top + SCENE_BAND_ROWS, draw_contents)
			end }
			--: is(deferred_render_task, resampled_images.DeferredRenderTask)
			deferred_render_tasks[#deferred_render_tasks + 1] = deferred_render_task
		end
	end
	return true
end

function RenderTarget:draw_movable_group(movable, content_identity, to_device, placement_at_rest, x0, y0, x1, y1, draw_contents)
	--: is(movable, movable_groups.MovableTransform)
	--: is(content_identity, painters.ContentIdentity)
	--: is(to_device, Affine)
	--: is(placement_at_rest, Optional(painters.ContentPlacement))
	--: is(x0, Number); is(y0, Number); is(x1, Number); is(y1, Number)
	--: is(draw_contents, painters.DrawContent)
	--: returns()
	local gpu_painter, outer_scene = self.gpu_painter, self.scene
	if outer_scene then
		-- Only the outermost movable group has a scene of its own.
		outer_scene.change_counts_by_movable[movable] = movable.change_count
		local placement = placement_at_rest or { to_device = to_device, pixel_alignment = nil }
		--: is(placement, painters.ContentPlacement)
		return draw_contents(self, placement)
	end
	local from_device = affines.invert(to_device)
	if not from_device or self.x0 >= self.x1 or self.y0 >= self.y1 then return end
	local visible_x0, visible_y0, visible_x1, visible_y1 = affines.transform_bounds(from_device, self.x0 - 1, self.y0 - 1, self.x1 + 1, self.y1 + 1)
	local record_x0, record_y0, record_x1, record_y1 = max(visible_x0, x0), max(visible_y0, y0), min(visible_x1, x1), min(visible_y1, y1)
	if record_x0 >= record_x1 or record_y0 >= record_y1 then return end
	local recorded_scenes, scene, scene_index = gpu_painter.scenes_by_movable[movable] or {}, nil, 0
	--: is(recorded_scenes, List(RecordedScene)); is(scene, Optional(RecordedScene))
	for index, candidate in ipairs(recorded_scenes) do
		if candidate.content_identity == content_identity then scene, scene_index = candidate, index end
	end
	-- Once all bands of the pending scene are finished, it replaces the current one.
	local pending_scene = gpu_painter.pending_scene_by_movable[movable]
	if pending_scene and pending_scene.content_identity == content_identity then
		local combined_scene = placement_at_rest and find_whole_pixel_translation(pending_scene.placement, placement_at_rest) and gpu_painter:combine_finished_bands(pending_scene)
		if combined_scene and scene then
			gpu_painter:drop_scene(scene)
			recorded_scenes[scene_index], scene, gpu_painter.pending_scene_by_movable[movable] = combined_scene, combined_scene, nil
		elseif not placement_at_rest or not find_whole_pixel_translation(pending_scene.placement, placement_at_rest) then
			gpu_painter:drop_pending(movable)
		end
	end
	local scale, previous_scene = calculate_scale(to_device), scene
	local is_reusable, translation_x, translation_y = false, nil, 0
	--: is(translation_x, Optional(Number))
	if previous_scene then
		is_reusable = gpu_painter:is_scene_current(previous_scene)
		if not movable.is_resizing_or_rotating then is_reusable = is_reusable and not previous_scene.has_approximations end
		if placement_at_rest then
			translation_x, translation_y = find_whole_pixel_translation(previous_scene.placement, placement_at_rest)
			is_reusable = is_reusable and translation_x ~= nil
		else
			local scale_ratio = scale / calculate_scale(previous_scene.placement.to_device)
			is_reusable = is_reusable and scale_ratio <= MAX_SCALE_RATIO and scale_ratio >= 1 / MAX_SCALE_RATIO
		end
	end
	if placement_at_rest and previous_scene and not is_reusable and self:request_missing_bands(movable, content_identity, previous_scene, placement_at_rest, x0, y0, x1, y1, draw_contents) then
		placement_at_rest = nil
	elseif not previous_scene or not is_reusable or record_x0 < previous_scene.x0 or record_y0 < previous_scene.y0 or record_x1 > previous_scene.x1 or record_y1 > previous_scene.y1 then
		local placement = placement_at_rest
		--: is(placement, Optional(painters.ContentPlacement))
		if placement_at_rest then
			-- The same group can be drawn several times for a frame, for different parts of the window.
			if previous_scene and is_reusable then
				record_x0, record_y0, record_x1, record_y1, placement = min(record_x0, previous_scene.x0), min(record_y0, previous_scene.y0), max(record_x1, previous_scene.x1), max(record_y1, previous_scene.y1), previous_scene.placement
			end
		else
			local margin_x, margin_y = RECORDED_MARGIN_FRACTION * (visible_x1 - visible_x0), RECORDED_MARGIN_FRACTION * (visible_y1 - visible_y0)
			record_x0, record_y0, record_x1, record_y1 = max(record_x0 - margin_x, x0), max(record_y0 - margin_y, y0), min(record_x1 + margin_x, x1), min(record_y1 + margin_y, y1)
			-- Not rotated, so that cached glyphs can be used, and near the origin. If the scale stays the same, so does the subpixel
			-- position.
			local pixel_alignment = previous_scene and is_reusable and previous_scene.placement.pixel_alignment
			local subpixel_x, subpixel_y = 0, 0
			if pixel_alignment then scale, subpixel_x, subpixel_y = pixel_alignment.scale, pixel_alignment.origin_x * pixel_alignment.scale % 1, pixel_alignment.origin_y * pixel_alignment.scale % 1 end
			placement = shapes.create_aligned_placement((subpixel_x - floor(scale * record_x0)) / scale, (subpixel_y - floor(scale * record_y0)) / scale, scale)
		end
		if not placement then return end
		local new_scene = gpu_painter:record_scene(content_identity, placement, record_x0, record_y0, record_x1, record_y1, nil, nil, draw_contents)
		gpu_painter:drop_pending(movable)
		if previous_scene then gpu_painter:drop_scene(previous_scene) else scene_index = #recorded_scenes + 1 end
		recorded_scenes[scene_index], scene = new_scene, new_scene
		if placement_at_rest then translation_x, translation_y = find_whole_pixel_translation(placement, placement_at_rest) end
	end
	gpu_painter.scenes_by_movable[movable] = recorded_scenes
	if not scene then return end
	scene.last_used_order, scene.is_moving = gpu_painter.order_number, not placement_at_rest
	for _, shared_gpu_image in ipairs(scene.shared_images) do gpu_painter:mark_shared_image_read(shared_gpu_image) end
	self:end_draw()
	local scene_to_target, scene_pixels_per_target_pixel = IDENTITY, 0
	if placement_at_rest then
		local translation = { a = 1, b = 0, c = 0, d = 1, e = translation_x or 0, f = translation_y }
		--: is(translation, Affine)
		scene_to_target = translation
	else
		local device_to_scene = affines.invert(scene.placement.to_device)
		if not device_to_scene then return end
		scene_to_target, scene_pixels_per_target_pixel = affines.multiply(to_device, device_to_scene), calculate_scale(scene.placement.to_device) / calculate_scale(to_device)
	end
	local target_to_scene = affines.invert(scene_to_target)
	if not target_to_scene then return end
	local draw_words = self.draw_words
	for _, piece in ipairs(scene.pieces) do
		local transform_number = #piece.draw_words > 0 and self:add_transform(piece.id, piece.first_item_offset, scene_to_target, target_to_scene, scene_pixels_per_target_pixel) or 0
		for index, value in ipairs(piece.draw_words) do
			local field = index % WORDS_PER_DRAW
			if field == 4 then
				local standalone_image = gpu_painter.standalone_images[value]
				if standalone_image then standalone_image.last_used_order = gpu_painter.order_number end
			end
			draw_words[#draw_words + 1] = field == 0 and transform_number or value
		end
	end
end

--: extends(RenderTarget, Painter)

return M
