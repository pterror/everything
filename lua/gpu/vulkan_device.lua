-- The only file that calls Vulkan. Above it, one says what is drawn from what
-- into what. What waits for what, how a picture has to lie in memory
-- meanwhile (its "layout"), and when memory is free again follow from that
-- here, and nobody can say it wrongly.
--
--   gpu(vk, memory, shaders, close_descriptor) -> { list, open }, or raises an error if the
--     shaders and gpu.interface disagree. vk: a Library of c/vulkan.lua;
--     shaders: { vertex, fragment, plain_fragment, planes_fragment }, Strings: plain_fragment: for
--     plain items (gpu.interface); planes_fragment: converts pictures of films; solid_vertex, solid_fragment, solid_shrink: those for
--     triangles (gpu.triangle_pipeline), or nil
--   list() -> the cards; open(number) -> a Card, or nil and why not
--   card:buffer(bytes) -> a copy of them for the card, which never changes
--   card:filled(size, fill) -> the same, without a copy: fill(into) writes the first `size` bytes. `into` is slow to read
--   card:overwrite_buffer_bytes(buffer, at, size, fill) -> nil, or why not: fill(into) replaces `size` bytes of it from byte `at`
--   card:room(size) -> memory that a picture is read into
--   card:picture(kind, w, h): "mask", 8 bits for each pixel, which can't be
--     drawn into, or "color", 0xAARRGGBB, or "solid": a "color" that has a depth for
--     each pixel besides, which only "solid" steps see
--   card.shares: whether it can make pictures that other programs show, which then are on the same card (exported)
--   card:exported(w, h, modifiers) -> a picture, 0xAARRGGBB, that another process shows as a dma-buf, and an Export: where
--     it is, or nil, nil and why not. modifiers: how it may lie in memory, https://docs.kernel.org/gpu/drm-uapi.html, "Open-Source
--     User Waiver"; the driver takes one of them. It can only be filled, by "upload" and "copy". After each order that does,
--     the others may read it once that order is done, and before the next one nobody may any more: who calls sees to that.
--     The descriptor in the Export is the caller's to close
--   card:list_importable_format_modifiers() -> the modifiers of the pictures that this card can draw from when another process exported them
--   card:import_picture(w, h, source) -> a picture that another process exported on the same card, which can only be drawn from, or nil and why not.
--     source: an ImportedDmaBuf, from that process's Export. Its descriptor is closed in any case. After each order that uses the picture,
--     the other process may write into it once that order is done, and before the next one it has to be finished: who calls sees to that
--   card:let_go(picture): it isn't needed any more
--   card:give_back(one): nor is this buffer or room, and it can't be used
--     again. Its memory is taken for the next once the card is done with it
--   card:release_unused_spare_memory(): frees memory that was given back and that nothing has taken since the last call
--   card:has_unused_spare_memory() -> whether later calls of that will free something
--   card.uncollected_bytes: how much memory let_go, give_back and release_unused_spare_memory have freed that can exist until Lua's collector has run, which
--     doesn't know these sizes. After running it, call card:end_collected_objects()
--   card:run(steps) -> a Ticket, or nil and why not. What they need stays
--     there until they're finished, whether somebody still mentions it or not.
--     Steps, one after the other:
--     { discriminator = "upload", from = a buffer, into = a picture, parts = { { at, x, y, w, h }, ... } }
--       at: in bytes, a multiple of 4. Rows lie next to each other
--     { discriminator = "copy", from, into, x, y, w, h, to_x, to_y }: pictures of one kind
--     { discriminator = "draw", into, x, y, w, h, clear, left, top, draws }
--       only within the rectangle; clear: it's transparent before; left, top:
--       which pixel of the target its first one is; draws: { { first, count,
--       masks, picture, behind, replaces, is_plain, is_planes, by }, ... }: which items. replaces:
--       they aren't put over what is there, but take its place; is_plain: all
--       of them are plain (gpu.interface), so the small shader is enough; is_planes: for
--       planes_fragment, replaces what is there
--       by: { records, items, x0, y0, x1, y1, reals }: items: the word at which they
--       begin in the records; only within x0 to y1, pixels of the picture;
--       reals: as gpu.interface has them
--     { discriminator = "read", from, x, y, w, h, into = a room }: 0xAARRGGBB or bytes
--     { discriminator = "solid", into, clear, draws }: triangles into all of a "solid" picture, of which the nearer cover the
--       farther. clear: nothing is there before, and nothing is near; draws: { { records, count, picture, blends,
--       x, y, w, h, pixels, constants }, ... }: only within x, y, w, h; pixels: whoever gives the triangles knows that no more fragments are calculated for them
--       (gpu.solid.pixels_of), which counts if it's less than the rectangle allows; count: how many vertices, three for each triangle, which the shader finds in the records
--       as gpu.triangle_pipeline says; picture: what it reads as the draw's texture; blends: it's put over what is there
--       and covers nothing that is drawn later; constants: as gpu.triangle_pipeline has them. index_size: 0, or 2 or 4 if the card itself reads the
--       index of each vertex, so that it can use the result for a vertex again: whole numbers of so many bytes, one after the other
--       from byte index_at of the records, a multiple of index_size, and each below 2^24 (Vulkan's least maxDrawIndexedIndexValue),
--       which whoever draws has to see to
--     { discriminator = "shrink", from, into, by, x, y, w, h }: x, y, w, h of a "color" picture, each pixel the mean of `by` x `by` stored
--       pixels of a "solid" one that is exactly `by` times as large, for smooth edges. by: 2 to gpu.triangle_pipeline.MOST_SHRINK
--   card.no_solid: why it draws no "solid" and "shrink" steps, or nil
--   card.costs: what "solid" and "shrink" steps cost here (gpu.triangle_pipeline's Costs). An order that could take longer than their `longest` is an error. nil until
--     gpu.triangle_cost_benchmark measures them; without them, these steps are an error
--   ticket:wait(ms) -> "done", "waiting" or "lost"
--   room:bytes() -> what was read, once that is done
--
-- A picture that nothing was put into yet has to be cleared or filled as a
-- whole first, as it could still have what another program left there.
local bit = require("bit")
local interface = require("gpu.interface")
local solid = require("gpu.triangle_pipeline")
local memories = require("bind.memory")
local spirv = require("gpu.spirv")
local vulkan = require("c.vulkan")

local band, bor = bit.band, bit.bor
local floor, min, max = math.floor, math.min, math.max

--: local Vk = vulkan.Library
--: local Bytes = memories.Bytes
--: Shaders = { vertex = String, fragment = String, plain_fragment = String, planes_fragment = String, solid_vertex = Optional(String), solid_fragment = Optional(String), solid_shrink = Optional(String) }
-- nodes: { major, minor } of its files in /dev/dri, as far as they're known
--: Listed = { name = String, kind = Number, vendor = Number, device = Number, nodes = List(List(Number)) }
--: local Modifier = vulkan.Modifier
-- fd: a number. offset, pitch: in bytes. most_w, most_h: how large one like it can be
--: Export = { fd = Number, offset = Number, pitch = Number, modifier = Modifier, most_w = Number, most_h = Number }

--: ImportedDmaBuf = { dma_buf_descriptor = Number, plane_offset_bytes = Number, row_pitch_bytes = Number, format_modifier = Modifier }

-- How a step uses a picture: its layout, and which stage of the card reads or writes it how.
--: Use = { layout = Number, stage = Number, access = Number, writes = Boolean }
--: Picture = { kind = String, w = Number, h = Number, image = vulkan.VkImage, view = Optional(vulkan.VkImageView), memory = vulkan.VkDeviceMemory,
--:     frames = Map(Boolean, vulkan.VkFramebuffer), use = Optional(Use), is_whole = Boolean, is_shared_with_process = Boolean, is_imported = Boolean, depth = Optional(Picture),
--:     solid_frames = Map(Boolean, vulkan.VkFramebuffer) }
--: Buffer = { discriminator = "buffer", size = Number, buffer = vulkan.VkBuffer, memory = vulkan.VkDeviceMemory }
-- Memory that both see. ticket: of the last order that uses it. was_spare_at_last_release: nothing has taken it since release_unused_spare_memory was called
--: Shared = { buffer = vulkan.VkBuffer, memory = vulkan.VkDeviceMemory, mapped = Bytes, size = Number, usage = Number, ticket = Optional(Ticket), was_spare_at_last_release = Boolean }
--: Room = { discriminator = "room", size = Number, buffer = vulkan.VkBuffer, ticket = Optional(Ticket), bytes = Method({}, { Bytes }) }
--: Ticket = { state = String, wait = Method({ Number }, { String }) }
--: Part = { at = Number, x = Number, y = Number, w = Number, h = Number }
--: By = { records = Buffer, items = Number, x0 = Number, y0 = Number, x1 = Number, y1 = Number, reals = List(Number) }
--: Draw = { first = Number, count = Number, masks = Optional(Picture), picture = Optional(Picture), behind = Optional(Picture), replaces = Boolean, is_plain = Boolean, is_planes = Boolean, by = By }
--: Upload = { discriminator = "upload", from = Buffer, into = Picture, parts = List(Part) }
--: Copy = { discriminator = "copy", from = Picture, into = Picture, x = Number, y = Number, w = Number, h = Number, to_x = Number, to_y = Number }
--: Drawing = { discriminator = "draw", into = Picture, x = Number, y = Number, w = Number, h = Number, clear = Boolean, left = Number, top = Number, draws = List(Draw) }
--: Reading = { discriminator = "read", from = Picture, x = Number, y = Number, w = Number, h = Number, into = Room }
-- constants: gpu.triangle_pipeline.CONSTANTS numbers, the whole ones first; each is 32 bits as the shader reads them, so a float is given by its bits
--: SolidDraw = { records = Buffer, count = Number, picture = Optional(Picture), blends = Boolean, x = Number, y = Number, w = Number, h = Number, pixels = Number, index_at = Number, index_size = Number, constants = List(Number) }
--: Solid = { discriminator = "solid", into = Picture, clear = Boolean, draws = List(SolidDraw) }
--: Shrinking = { discriminator = "shrink", from = Picture, into = Picture, by = Number, x = Number, y = Number, w = Number, h = Number }
--: Step = OneOf(Upload, Copy, Drawing, Reading, Solid, Shrinking)
-- What an order makes of the pictures while it's written down. It only becomes true once the card has got it.
--: Order = { commands = vulkan.VkCommandBuffer, family = Number, uses = Map(Picture, Use), whole = Map(Picture, Boolean), rooms = List(Room), shared = List(Shared) }

-- Whatever a newer driver's own limit is, it isn't below this.
local MOST_BYTES = 2 ^ 30
-- How many buffers that were given back wait for the next that need some, how many bytes these have at most, and the least that is asked for at once.
local SPARE, MAX_SPARE_BYTES, LEAST = 8, 2 ^ 26, 65536

-- Item 0 of these records covers everything and is transparent: what clears.
local CLEARING = { 0, 0, 1e6, 1e6 }
-- What it takes to make pictures for other programs.
local SHARING = { "VK_KHR_image_format_list", "VK_EXT_image_drm_format_modifier", "VK_KHR_external_memory_fd", "VK_EXT_external_memory_dma_buf",
	"VK_EXT_queue_family_foreign" }
local AS_IT_IS = { 1, 0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 0 }

return function(vk, memory, shaders, close_descriptor)
	--: is(vk, Vk)
	--: is(memory, memories.Memory)
	--: is(shaders, Shaders)
	--: is(close_descriptor, Function({ Number }, {}))
	for name, code in pairs({ vertex = shaders.vertex, fragment = shaders.fragment, plain_fragment = shaders.plain_fragment, planes_fragment = shaders.planes_fragment }) do
		local stage = name == "vertex" and "vertex" or "fragment"
		local wrong = spirv.wrong(code, stage)
		if wrong then error("the " .. stage .. " shader: " .. wrong, 0) end
	end
	for name, code in pairs({ vertex = shaders.solid_vertex, fragment = shaders.solid_fragment, shrink = shaders.solid_shrink }) do
		local stage = name == "vertex" and "vertex" or "fragment"
		local wrong = spirv.wrong(code, stage, { bindings = solid.bindings, constants = solid.constants, reals = solid.reals, between = solid.vertex_output_component_counts,
			built_ins = solid.built_ins })
		if wrong then error("the " .. stage .. " shader for triangles: " .. wrong, 0) end
	end

	local CONSTANTS = #interface.constants + #interface.reals
	local FORMATS = { mask = vk.VK_FORMAT_R8_UNORM, color = vk.VK_FORMAT_B8G8R8A8_UNORM, depth = vk.VK_FORMAT_D32_SFLOAT }
	--: is(FORMATS, Map(String, Number))
	local USES = {}
	--: is(USES, Map(String, Number))
	for kind in pairs(FORMATS) do
		USES[kind] = kind == "depth" and vk.VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT or bor(vk.VK_IMAGE_USAGE_SAMPLED_BIT, vk.VK_IMAGE_USAGE_TRANSFER_DST_BIT,
			vk.VK_IMAGE_USAGE_TRANSFER_SRC_BIT, kind == "color" and vk.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT or 0)
	end
	local PIXEL = { mask = 1, color = 4 }
	--: is(PIXEL, Map(String, Number))
	local function use(layout, stage, access, writes)
		--: is(layout, Number); is(stage, Number); is(access, Number); is(writes, Boolean)
		--: returns(Use)
		local one = { layout = layout, stage = stage, access = access, writes = writes }
		--: is(one, Use)
		return one
	end
	local SAMPLED = use(vk.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL, vk.VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT, vk.VK_ACCESS_SHADER_READ_BIT, false)
	-- What is there is read for blending, too.
	local DRAWN = use(vk.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL, vk.VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT,
		bor(vk.VK_ACCESS_COLOR_ATTACHMENT_READ_BIT, vk.VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT), true)
	-- Near is 1 and the farthest is 0: a 32-bit float is finest around 0, which makes up for how depth crowds together far away.
	-- The depth of a picture is compared and written while triangles are drawn into it, and nothing else ever reads it.
	local DEEP = use(vk.VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL, bor(vk.VK_PIPELINE_STAGE_EARLY_FRAGMENT_TESTS_BIT, vk.VK_PIPELINE_STAGE_LATE_FRAGMENT_TESTS_BIT),
		bor(vk.VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_READ_BIT, vk.VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT), true)
	local COPIED = use(vk.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, vk.VK_PIPELINE_STAGE_TRANSFER_BIT, vk.VK_ACCESS_TRANSFER_READ_BIT, false)
	local FILLED = use(vk.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, vk.VK_PIPELINE_STAGE_TRANSFER_BIT, vk.VK_ACCESS_TRANSFER_WRITE_BIT, true)

	-- Where a picture that another process uses, too, is between two orders: with that process. Which stage doesn't matter then.
	local ABROAD = use(vk.VK_IMAGE_LAYOUT_GENERAL, vk.VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT, 0, false)

	local instance, trouble = vk.vkCreateInstance({ pApplicationInfo = {} })
	local devices = instance and vk.vkEnumeratePhysicalDevices(instance) or {}

	local M = {}

	local function extensions_of(physical)
		--: is(physical, vulkan.VkPhysicalDevice)
		--: returns(Set(String))
		local has = {}
		--: is(has, Set(String))
		for _, one in ipairs(vk.vkEnumerateDeviceExtensionProperties(physical) or {}) do has[one.extensionName] = true end
		return has
	end

	function M.list()
		if not instance then return nil, "Vulkan can't be started: " .. (trouble or 0) end
		local list = {}
		--: is(list, List(Listed))
		for index, device in ipairs(devices) do
			local about = vk.vkGetPhysicalDeviceProperties(device)
			local nodes = {}
			--: is(nodes, List(List(Number)))
			if about.apiVersion >= 0x401000 and extensions_of(device).VK_EXT_physical_device_drm then
				local own = vk.vkGetPhysicalDeviceProperties2(device).VkPhysicalDeviceDrmPropertiesEXT
				if own.hasPrimary then nodes[#nodes + 1] = { own.primaryMajor, own.primaryMinor } end
				if own.hasRender then nodes[#nodes + 1] = { own.renderMajor, own.renderMinor } end
			end
			list[index] = { name = about.deviceName, kind = about.deviceType, vendor = about.vendorID, device = about.deviceID, nodes = nodes }
		end
		return list
	end

	-- What buffers and rooms are made of, until they're given back. Nobody gets what a room has before it's there.
	local inside = weak_map()
	--: is(inside, Map(OneOf(Buffer, Room), Shared))
	local Room_ = {}
	Room_.__index = Room_
	function Room_:bytes()
		local own = inside[self]
		local ticket = self.ticket
		if not ticket or not own or ticket.state ~= "done" then error("this isn't read yet", 2) end
		return own.mapped
	end

	--: extends(Room_, Room)

	local Ticket_ = {}
	Ticket_.__index = Ticket_
	function Ticket_:wait(ms)
		--: is(ms, Number)
		--: returns(String)
		if self.state == "waiting" then
			local code = vk.vkWaitForFences(self.device, { self.fence }, max(0, floor(ms * 1e6)))
			if code == 0 then
				self.state = "done"
				self.finish()
			elseif code < 0 then
				self.state = "lost"
			end
		end
		return self.state
	end
	--: extends(Ticket_, Ticket)
	-- Of an order without steps, such as one that only lets go of pictures: the card doesn't get it.
	local Nothing_ = {}
	Nothing_.__index = Nothing_
	function Nothing_:wait() return self.state end
	--: extends(Nothing_, Ticket)
	local NOTHING = setmetatable({ state = "done" }, Nothing_)

	local Card = {}
	Card.__index = Card

	function M.open(number)
		--: is(number, Number)
		local physical = devices[number]
		if not physical then return nil, "there is no card " .. number end
		local about, limits = vk.vkGetPhysicalDeviceProperties(physical), vk.vkGetPhysicalDeviceProperties(physical).limits
		-- 1.1 or later, without its last twelve bits.
		if about.apiVersion < 0x401000 then return nil, "its driver is older than Vulkan 1.1" end
		local family = nil
		--: is(family, Optional(Number))
		for index, one in ipairs(vk.vkGetPhysicalDeviceQueueFamilyProperties(physical)) do
			if not family and one.queueCount > 0 and band(one.queueFlags, vk.VK_QUEUE_GRAPHICS_BIT) ~= 0 then family = index - 1 end
		end
		if not family then return nil, "it can't draw" end
		local most = {}
		--: is(most, Map(String, Number))
		for kind, format in pairs(FORMATS) do
			local needed = kind == "depth" and vk.VK_FORMAT_FEATURE_DEPTH_STENCIL_ATTACHMENT_BIT or bor(vk.VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT,
				vk.VK_FORMAT_FEATURE_TRANSFER_SRC_BIT, vk.VK_FORMAT_FEATURE_TRANSFER_DST_BIT,
				kind == "color" and bor(vk.VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BIT, vk.VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BLEND_BIT) or 0)
			local can = vk.vkGetPhysicalDeviceFormatProperties(physical, format).optimalTilingFeatures
			local largest = band(can, needed) == needed and vk.vkGetPhysicalDeviceImageFormatProperties(physical, format, USES[kind] or 0)
			-- Without a depth it draws all but triangles.
			if not largest and kind ~= "depth" then return nil, "it can't draw with pictures of the kind " .. kind end
			most[kind] = largest and min(largest.maxExtent.width, largest.maxExtent.height, limits.maxFramebufferWidth, limits.maxFramebufferHeight) or nil
		end
		local names, has = {}, extensions_of(physical)
		--: is(names, List(String))
		for _, name in ipairs(SHARING) do
			if has[name] then names[#names + 1] = name end
		end
		if #names < #SHARING then names = {} end
		local device, code = vk.vkCreateDevice(physical, { pQueueCreateInfos = { { queueFamilyIndex = family, pQueuePriorities = { 1 } } },
			pEnabledFeatures = {}, ppEnabledExtensionNames = names })
		if not device then return nil, "it can't be opened: " .. (code or 0) end
		local card = setmetatable({ physical = physical, shares = #names > 0, device = device, queue = vk.vkGetDeviceQueue(device, family), family = family, limits = limits, most = most,
			memories = vk.vkGetPhysicalDeviceMemoryProperties(physical), passes = {}, pipelines = {}, nothing = {}, clearing = nil, spare = {}, spare_bytes = 0, uncollected_bytes = 0,
			solid_passes = {}, solid_clears = nil, solid_covers = nil, solid_blends = nil, solid_shrinks = nil, solid_layout = nil, costs = nil }, Card)
		local why = card:prepare()
		if why then return nil, why end
		card.no_solid = card:prepare_solid()
		return card
	end

	-- Memory ------------------------------------------------------------------------------------------------------------

	-- Memory with all of `needed` and as much of `wished` as there is. exported: the picture that it's for, if another process gets it.
	-- imported: the picture that it's for, and the descriptor of its memory, if another process exported it. Vulkan closes that if this succeeds.
	function Card:allocate(needs, needed, wished, exported, imported)
		--: is(needs, vulkan.VkMemoryRequirements)
		--: is(needed, Number)
		--: is(wished, List(Number))
		--: is(exported, Optional(vulkan.VkImage))
		--: is(imported, Optional({ dedicated_image = vulkan.VkImage, memory_descriptor = Number }))
		local dedicated_image = exported or imported and imported.dedicated_image
		local usual = bor(vk.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT, vk.VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT, vk.VK_MEMORY_PROPERTY_HOST_COHERENT_BIT,
			vk.VK_MEMORY_PROPERTY_HOST_CACHED_BIT)
		wished[#wished + 1] = 0
		for _, wish in ipairs(wished) do
			for index, type in ipairs(self.memories.memoryTypes) do
				local flags, heap = type.propertyFlags, self.memories.memoryHeaps[type.heapIndex + 1]
				-- Some kinds may only be used after asking for them, such as what is protected from copying.
				if band(needs.memoryTypeBits, bit.lshift(1, index - 1)) ~= 0 and band(flags, bit.bnot(usual)) == 0
					and band(flags, bor(needed, wish)) == bor(needed, wish) and heap and needs.size <= heap.size then
					local own, code = vk.vkAllocateMemory(self.device, { allocationSize = needs.size, memoryTypeIndex = index - 1,
						VkMemoryDedicatedAllocateInfo = dedicated_image and { image = dedicated_image } or nil, VkExportMemoryAllocateInfo = exported and {} or nil,
						VkImportMemoryFdInfoKHR = imported and { fd = imported.memory_descriptor } or nil })
					if own then return own end
					return nil, "no memory for " .. needs.size .. " bytes: " .. (code or 0)
				end
			end
		end
		return nil, "it has no memory of the kind that is needed"
	end

	-- A buffer of whole words in memory that we see, too.
	function Card:shared(size, usage, wished)
		--: is(size, Number)
		--: is(usage, Number)
		--: is(wished, List(Number))
		--: returns(Optional(Shared), Optional(String))
		if size < 4 or size > min(MOST_BYTES, self.limits.maxStorageBufferRange) - 4 then return nil, "a buffer can't have " .. size .. " bytes" end
		for index, one in ipairs(self.spare) do
			local ticket = one.ticket
			if one.usage == usage and one.size >= size and one.size <= 4 * max(size, LEAST) and (not ticket or ticket:wait(0) == "done") then
				table.remove(self.spare, index)
				self.spare_bytes = self.spare_bytes - one.size
				one.ticket, one.was_spare_at_last_release = nil, false
				return one
			end
		end
		-- With some to spare, as the next one is rarely as large.
		size = min(max(LEAST, 4 * math.ceil(size * 1.25 / 4)), min(MOST_BYTES, self.limits.maxStorageBufferRange) - 4)
		size = size - size % 4
		local buffer, code = vk.vkCreateBuffer(self.device, { size = size, usage = usage })
		if not buffer then return nil, "no buffer: " .. (code or 0) end
		local needs = vk.vkGetBufferMemoryRequirements(self.device, buffer)
		local own, why = self:allocate(needs, bor(vk.VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT, vk.VK_MEMORY_PROPERTY_HOST_COHERENT_BIT), wished)
		if not own then return nil, why end
		code = vk.vkBindBufferMemory(self.device, buffer, own)
		if code ~= 0 then return nil, "no buffer: " .. code end
		local mapped, other = vk.vkMapMemory(self.device, own, needs.size)
		if not mapped then return nil, "no buffer: " .. (other or 0) end
		return { buffer = buffer, memory = own, mapped = mapped, size = size, usage = usage, ticket = nil, was_spare_at_last_release = false }
	end

	function Card:give_back(one)
		--: is(one, OneOf(Buffer, Room))
		--: returns()
		local own = inside[one]
		if not own then return end
		inside[one] = nil
		self.spare[#self.spare + 1], self.spare_bytes = own, self.spare_bytes + own.size
		while #self.spare > SPARE or self.spare_bytes > MAX_SPARE_BYTES do self:free_spare(1) end
	end

	-- The card may still use it: it ends after that.
	function Card:free_spare(index)
		--: is(index, Number)
		--: returns()
		local one = table.remove(self.spare, index)
		if not one then return end
		self.spare_bytes, self.uncollected_bytes = self.spare_bytes - one.size, self.uncollected_bytes + one.size
		vk.vkDestroyBuffer(one.buffer)
		vk.vkFreeMemory(one.memory)
	end

	function Card:release_unused_spare_memory()
		--: returns()
		for index = #self.spare, 1, -1 do
			local one = self.spare[index]
			if one and one.size > LEAST then
				if one.was_spare_at_last_release then self:free_spare(index) else one.was_spare_at_last_release = true end
			end
		end
	end

	function Card:has_unused_spare_memory()
		--: returns(Boolean)
		for _, one in ipairs(self.spare) do if one.size > LEAST then return true end end
		return false
	end

	function Card:end_collected_objects()
		--: returns()
		-- Each call of Vulkan first ends what the collector has found.
		vk.vkGetPhysicalDeviceMemoryProperties(self.physical)
		self.uncollected_bytes = 0
	end

	function Card:filled(size, fill)
		--: is(size, Number); is(fill, Function({ Bytes }, {}))
		local one, why = self:shared(size, bor(vk.VK_BUFFER_USAGE_STORAGE_BUFFER_BIT, vk.VK_BUFFER_USAGE_TRANSFER_SRC_BIT, vk.VK_BUFFER_USAGE_INDEX_BUFFER_BIT),
			{ vk.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT })
		if not one then return nil, why end
		-- Written before any order that reads it, and not again before it's given back: nobody else sees `mapped`.
		fill(one.mapped)
		local buffer = { discriminator = "buffer", size = size, buffer = one.buffer, memory = one.memory }
		--: is(buffer, Buffer)
		inside[buffer] = one
		return buffer
	end

	-- Replaces `size` bytes of a buffer from byte `at`: fill(into) writes them. Orders that are submitted afterwards see them,
	-- as the memory is coherent. Never waits: returns why not if an order that reads the buffer isn't done. The card's process
	-- waits for each order before it reads the next, so there none is left.
	function Card:overwrite_buffer_bytes(one, at, size, fill)
		--: is(one, Buffer); is(at, Number); is(size, Number); is(fill, Function({ Bytes }, {}))
		--: returns(Optional(String))
		local own = inside[one]
		if not own then error("this was given back", 2) end
		if at < 0 or size < 0 or at + size > one.size then error("beyond the end of the buffer", 2) end
		local ticket = own.ticket
		if ticket and ticket:wait(0) ~= "done" then return "the card is still drawing with it" end
		fill(own.mapped:subarray(at, size))
		return nil
	end

	function Card:buffer(bytes)
		--: is(bytes, Bytes)
		return self:filled(bytes:size(), function(into) into:copy(0, bytes, 0, bytes:size()) end)
	end

	function Card:room(size)
		--: is(size, Number)
		local one, why = self:shared(size, vk.VK_BUFFER_USAGE_TRANSFER_DST_BIT, { vk.VK_MEMORY_PROPERTY_HOST_CACHED_BIT })
		if not one then return nil, why end
		local room = setmetatable({ discriminator = "room", size = size, buffer = one.buffer, ticket = nil }, Room_)
		inside[room] = one
		return room
	end

	function Card:picture(kind, w, h)
		--: is(kind, String)
		--: is(w, Number)
		--: is(h, Number)
		if kind == "solid" then
			if not self.most.depth then return nil, "it can't draw triangles that cover each other" end
			local picture, why = self:picture("color", w, h)
			local depth, why_not = self:picture("depth", w, h)
			if not picture or not depth then
				if picture then self:let_go(picture) end
				if depth then self:let_go(depth) end
				return nil, why or why_not
			end
			picture.depth = depth
			return picture
		end
		local format, usage, most = FORMATS[kind], USES[kind], self.most[kind]
		if not format or not usage or not most then error("there is no kind of picture " .. kind, 2) end
		if w > most or h > most then
			return nil, "a picture of " .. w .. " x " .. h .. " is too large for it"
		end
		local image, code = vk.vkCreateImage(self.device, { format = format, extent = { width = w, height = h }, usage = usage,
			tiling = vk.VK_IMAGE_TILING_OPTIMAL })
		if not image then return nil, "no picture: " .. (code or 0) end
		local own, why = self:allocate(vk.vkGetImageMemoryRequirements(self.device, image), 0, { vk.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT })
		if not own then return nil, why end
		code = vk.vkBindImageMemory(self.device, image, own)
		if code ~= 0 then return nil, "no picture: " .. code end
		local view, other = vk.vkCreateImageView(self.device, { image = image, format = format, subresourceRange = { aspectMask = kind == "depth" and vk.VK_IMAGE_ASPECT_DEPTH_BIT
			or vk.VK_IMAGE_ASPECT_COLOR_BIT } })
		if not view then return nil, "no picture: " .. (other or 0) end
		local picture = { kind = kind, w = w, h = h, image = image, view = view, memory = own, frames = {}, use = nil, is_whole = false, is_shared_with_process = false, is_imported = false, depth = nil,
			solid_frames = {} }
		--: is(picture, Picture)
		return picture
	end

	-- Those of `wanted` (nil: of all) that this card can use for a picture of w x h pixels that another process uses, too, and how large one can be with all of
	-- them. One that needs memory beside the pixels, such as for compression, isn't among them. image_usage, required_format_feature: what this process does with the
	-- picture. external_memory_feature: whether it exports or imports it
	function Card:modifiers(w, h, wanted, image_usage, required_format_feature, external_memory_feature)
		--: is(w, Number)
		--: is(h, Number)
		--: is(wanted, Optional(List(Modifier)))
		--: is(image_usage, Number); is(required_format_feature, Number); is(external_memory_feature, Number)
		--: returns(List(Modifier), Number, Number)
		local format, can = FORMATS.color or 0, {}
		--: is(can, List(Modifier))
		local most_w, most_h = math.huge, math.huge
		for _, one in ipairs(vk.vkGetPhysicalDeviceFormatProperties2(self.physical, format).VkDrmFormatModifierPropertiesListEXT.pDrmFormatModifierProperties) do
			local modifier, is_wanted = one.drmFormatModifier, not wanted
			for _, other in ipairs(wanted or {}) do is_wanted = is_wanted or other.high == modifier.high and other.low == modifier.low end
			local largest = is_wanted and one.drmFormatModifierPlaneCount == 1 and band(one.drmFormatModifierTilingFeatures, required_format_feature) ~= 0
				and vk.vkGetPhysicalDeviceImageFormatProperties2(self.physical, { format = format, usage = image_usage, VkPhysicalDeviceExternalImageFormatInfo = {},
					VkPhysicalDeviceImageDrmFormatModifierInfoEXT = { drmFormatModifier = modifier } }) or nil
			local extent = largest and largest.imageFormatProperties.maxExtent
			if largest and extent and extent.width >= w and extent.height >= h and band(largest.VkExternalImageFormatProperties.externalMemoryProperties.externalMemoryFeatures, external_memory_feature) ~= 0 then
				can[#can + 1], most_w, most_h = modifier, min(most_w, extent.width), min(most_h, extent.height)
			end
		end
		return can, most_w, most_h
	end

	function Card:exported(w, h, wanted)
		--: is(w, Number)
		--: is(h, Number)
		--: is(wanted, List(Modifier))
		--: returns(Optional(Picture), Optional(Export), Optional(String))
		if not self.shares then return nil, nil, "it can't give pictures to other programs" end
		local can, most_w, most_h = self:modifiers(w, h, wanted, vk.VK_IMAGE_USAGE_TRANSFER_DST_BIT, vk.VK_FORMAT_FEATURE_TRANSFER_DST_BIT,
			vk.VK_EXTERNAL_MEMORY_FEATURE_EXPORTABLE_BIT)
		if #can == 0 then return nil, nil, "it knows none of the ways in which others read a picture of " .. w .. " x " .. h end
		local device = self.device
		local image, code = vk.vkCreateImage(device, { format = FORMATS.color or 0, extent = { width = w, height = h }, usage = vk.VK_IMAGE_USAGE_TRANSFER_DST_BIT,
			tiling = vk.VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT, VkExternalMemoryImageCreateInfo = {}, VkImageDrmFormatModifierListCreateInfoEXT = { pDrmFormatModifiers = can } })
		if not image then return nil, nil, "no picture for others: " .. (code or 0) end
		local own, why = self:allocate(vk.vkGetImageMemoryRequirements(device, image), 0, { vk.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT }, image)
		if not own then return nil, nil, why end
		code = vk.vkBindImageMemory(device, image, own)
		if code ~= 0 then return nil, nil, "no picture for others: " .. code end
		local about = vk.vkGetImageDrmFormatModifierPropertiesEXT(device, image)
		local lies = vk.vkGetImageSubresourceLayout(device, image, {})
		local fd, other = vk.vkGetMemoryFdKHR(device, { memory = own })
		if not about or not fd then return nil, nil, "others can't have a picture: " .. (other or 0) end
		local picture = { kind = "color", w = w, h = h, image = image, view = nil, memory = own, frames = {}, use = nil, is_whole = false, is_shared_with_process = true, is_imported = false, depth = nil, solid_frames = {} }
		--: is(picture, Picture)
		local export = { fd = fd, offset = lies.offset, pitch = lies.rowPitch, modifier = about.drmFormatModifier, most_w = most_w, most_h = most_h }
		--: is(export, Export)
		return picture, export
	end

	function Card:list_importable_format_modifiers()
		--: returns(List(Modifier))
		if not self.shares then return {} end
		return (self:modifiers(1, 1, nil, vk.VK_IMAGE_USAGE_SAMPLED_BIT, vk.VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT, vk.VK_EXTERNAL_MEMORY_FEATURE_IMPORTABLE_BIT))
	end

	function Card:import_picture(w, h, source)
		--: is(w, Number)
		--: is(h, Number)
		--: is(source, ImportedDmaBuf)
		--: returns(Optional(Picture), Optional(String))
		local function refuse(reason)
			--: is(reason, String)
			--: returns(Nil, String)
			close_descriptor(source.dma_buf_descriptor)
			return nil, reason
		end
		if not self.shares then return refuse("it can't use pictures of other processes") end
		local usable_modifiers = self:modifiers(w, h, { source.format_modifier }, vk.VK_IMAGE_USAGE_SAMPLED_BIT, vk.VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT, vk.VK_EXTERNAL_MEMORY_FEATURE_IMPORTABLE_BIT)
		if #usable_modifiers == 0 then return refuse("it can't draw from a picture of " .. w .. " x " .. h .. " with this modifier") end
		local device, format = self.device, FORMATS.color or 0
		local image, create_image_error = vk.vkCreateImage(device, { format = format, extent = { width = w, height = h }, usage = vk.VK_IMAGE_USAGE_SAMPLED_BIT,
			tiling = vk.VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT, VkExternalMemoryImageCreateInfo = {},
			VkImageDrmFormatModifierExplicitCreateInfoEXT = { drmFormatModifier = source.format_modifier, pPlaneLayouts = { { offset = source.plane_offset_bytes, rowPitch = source.row_pitch_bytes } } } })
		if not image then return refuse("no picture of another process: " .. (create_image_error or 0)) end
		local memory_fd_properties, memory_fd_error = vk.vkGetMemoryFdPropertiesKHR(device, source.dma_buf_descriptor)
		if not memory_fd_properties then return refuse("no memory of another process: " .. (memory_fd_error or 0)) end
		local memory_requirements = vk.vkGetImageMemoryRequirements(device, image)
		local imported_memory, allocate_error = self:allocate({ size = memory_requirements.size, alignment = memory_requirements.alignment,
			memoryTypeBits = band(memory_requirements.memoryTypeBits, memory_fd_properties.memoryTypeBits) }, 0,
			{ vk.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT }, nil, { dedicated_image = image, memory_descriptor = source.dma_buf_descriptor })
		if not imported_memory then return refuse(allocate_error or "no memory of another process") end
		local bind_result = vk.vkBindImageMemory(device, image, imported_memory)
		if bind_result ~= 0 then return nil, "no picture of another process: " .. bind_result end
		local image_view, create_view_error = vk.vkCreateImageView(device, { image = image, format = format, subresourceRange = { aspectMask = vk.VK_IMAGE_ASPECT_COLOR_BIT } })
		if not image_view then return nil, "no picture of another process: " .. (create_view_error or 0) end
		-- The other process has filled all of it, and released it as orders here do.
		local picture = { kind = "color", w = w, h = h, image = image, view = image_view, memory = imported_memory, frames = {}, use = ABROAD, is_whole = true, is_shared_with_process = true, is_imported = true,
			depth = nil, solid_frames = {} }
		--: is(picture, Picture)
		return picture
	end

	-- What is there from the start ----------------------------------------------------------------------------------------

	-- Returns why it can't be done, or nil.
	function Card:prepare()
		--: returns(Optional(String))
		local device, stages = self.device, bor(vk.VK_SHADER_STAGE_VERTEX_BIT, vk.VK_SHADER_STAGE_FRAGMENT_BIT)
		local bindings = {}
		--: is(bindings, List(vulkan.VkDescriptorSetLayoutBinding))
		for index = 1, #interface.bindings do
			bindings[index] = { binding = index - 1, stageFlags = index == 1 and stages or vk.VK_SHADER_STAGE_FRAGMENT_BIT,
				descriptorType = index == 1 and vk.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER or vk.VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE }
		end
		local set_layout = vk.vkCreateDescriptorSetLayout(device, { pBindings = bindings })
		local layout = set_layout and vk.vkCreatePipelineLayout(device, { pSetLayouts = { set_layout }, pPushConstantRanges = { { size = 4 * CONSTANTS } } })
		if not set_layout or not layout then return "no layout" end
		self.set_layout, self.layout = set_layout, layout
		for _, keeps in ipairs({ true, false }) do
			local pass = vk.vkCreateRenderPass(device, { pAttachments = { { format = FORMATS.color or 0,
				loadOp = keeps and vk.VK_ATTACHMENT_LOAD_OP_LOAD or vk.VK_ATTACHMENT_LOAD_OP_DONT_CARE, initialLayout = DRAWN.layout, finalLayout = DRAWN.layout } },
				pSubpasses = { { pColorAttachments = { { attachment = 0, layout = DRAWN.layout } } } } })
			if not pass then return "no way to draw" end
			self.passes[keeps] = pass
		end
		local pass = self.passes[true]
		local vertex = vk.vkCreateShaderModule(device, { pCode = memory.view(shaders.vertex) })
		local fragment = vk.vkCreateShaderModule(device, { pCode = memory.view(shaders.fragment) })
		if not pass or not vertex or not fragment then return "the driver takes no shaders" end
		local plain = vk.vkCreateShaderModule(device, { pCode = memory.view(shaders.plain_fragment) })
		local planes = vk.vkCreateShaderModule(device, { pCode = memory.view(shaders.planes_fragment) })
		if not plain or not planes then return "the driver takes no shaders" end
		for _, name in ipairs({ "replaces", "over", "plain", "planes" }) do
			local pipeline, code = vk.vkCreateGraphicsPipelines(device, { { pStages = { { stage = vk.VK_SHADER_STAGE_VERTEX_BIT, module = vertex },
				{ stage = vk.VK_SHADER_STAGE_FRAGMENT_BIT, module = name == "plain" and plain or name == "planes" and planes or fragment } }, pVertexInputState = {},
				pInputAssemblyState = { topology = vk.VK_PRIMITIVE_TOPOLOGY_TRIANGLE_STRIP }, pViewportState = {},
				pRasterizationState = {}, pMultisampleState = {}, pColorBlendState = { pAttachments = { { blendEnable = name == "over" or name == "plain" } } },
				pDynamicState = { pDynamicStates = { vk.VK_DYNAMIC_STATE_VIEWPORT, vk.VK_DYNAMIC_STATE_SCISSOR } }, layout = layout,
				renderPass = pass } })
			if not pipeline then return "the driver can't compile the shaders: " .. (code or 0) end
			self.pipelines[name] = pipeline
		end
		-- Every binding needs something, also if nothing is taken from it.
		for _, kind in ipairs({ "mask", "color" }) do
			local picture, why = self:picture(kind, 1, 1)
			if not picture then return why end
			self.nothing[kind] = picture
		end
		local words = memory.UInt32s(interface.ITEM)
		local quad = memory.Floats(4)
		for index, value in ipairs(CLEARING) do quad:set(index - 1, value) end
		words:bytes():copy(0, quad:bytes(), 0, 16)
		local clearing, why = self:buffer(words:bytes())
		if not clearing then return why end
		self.clearing = clearing
		local mask, color = self.nothing.mask, self.nothing.color
		if not mask or not color then return "no pictures" end
		local part = { at = 0, x = 0, y = 0, w = 1, h = 1 }
		--: is(part, Part)
		local ticket, why_not = self:run({ { discriminator = "upload", from = clearing, into = mask, parts = { part } }, { discriminator = "upload", from = clearing, into = color,
			parts = { part } } })
		if not ticket then return why_not end
		return nil
	end

	-- That an order uses this, which nobody else gets meanwhile.
	local function uses(order, one)
		--: is(order, Order)
		--: is(one, OneOf(Buffer, Room))
		--: returns()
		local own = inside[one]
		if not own then error("this was given back", 4) end
		order.shared[#order.shared + 1] = own
	end

	-- Steps -----------------------------------------------------------------------------------------------------------------

	-- That a picture may be used like this from here on. What was done with it before is finished by then.
	local function become(order, picture, wanted)
		--: is(order, Order)
		--: is(picture, Picture)
		--: is(wanted, Use)
		--: returns()
		local before = order.uses[picture] or picture.use
		if before == wanted and not wanted.writes then return end
		-- Both that an exported picture is given away and that it's taken back.
		local own, foreign, none = order.family, vk.VK_QUEUE_FAMILY_FOREIGN_EXT, vk.VK_QUEUE_FAMILY_IGNORED
		vk.vkCmdPipelineBarrier(order.commands, before and before.stage or vk.VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, wanted.stage, {}, { {
			srcAccessMask = before and before.writes and before.access or 0, dstAccessMask = wanted.access,
			-- What is in it stays, unless nothing was.
			oldLayout = before and before.layout or vk.VK_IMAGE_LAYOUT_UNDEFINED, newLayout = wanted.layout, image = picture.image,
			subresourceRange = { aspectMask = picture.kind == "depth" and vk.VK_IMAGE_ASPECT_DEPTH_BIT or vk.VK_IMAGE_ASPECT_COLOR_BIT },
			srcQueueFamilyIndex = before == ABROAD and foreign or wanted == ABROAD and own or none,
			dstQueueFamilyIndex = before == ABROAD and own or wanted == ABROAD and foreign or none } })
		order.uses[picture] = wanted
	end

	local function within(picture, x, y, w, h)
		--: is(picture, Picture)
		--: is(x, Number); is(y, Number); is(w, Number); is(h, Number)
		--: returns(Boolean)
		if not (w > 0 and h > 0 and x >= 0 and y >= 0 and x + w <= picture.w and y + h <= picture.h) then
			error(("a rectangle of %g x %g at %g, %g in a picture of %g x %g"):format(w, h, x, y, picture.w, picture.h), 4)
		end
		return x == 0 and y == 0 and w == picture.w and h == picture.h
	end
	local function readable(order, picture)
		--: is(order, Order)
		--: is(picture, Picture)
		--: returns()
		-- Its image can only be an attachment, and is one while triangles are drawn.
		if picture.kind == "depth" then error("a picture of depths can only be drawn into by triangles", 4) end
		if picture.is_shared_with_process and not picture.is_imported then error("a picture for others can only be filled", 4) end
		if not picture.is_whole and not order.whole[picture] then error("nothing is in this picture yet", 4) end
	end
	-- Something is put into a part of it.
	local function filled(order, picture, is_all)
		--: is(order, Order)
		--: is(picture, Picture)
		--: is(is_all, Boolean)
		--: returns()
		if picture.is_imported then error("a picture of another process can only be drawn from", 4) end
		if not is_all and not picture.is_whole and not order.whole[picture] then error("a picture has to be filled or cleared as a whole first", 4) end
		order.whole[picture] = true
	end

	function Card:frame(picture, keeps)
		--: is(picture, Picture)
		--: is(keeps, Boolean)
		--: returns(Optional(vulkan.VkFramebuffer))
		local pass = self.passes[keeps]
		local known, view = picture.frames[keeps], picture.view
		if known or not pass or not view then return known end
		local frame = vk.vkCreateFramebuffer(self.device, { renderPass = pass, pAttachments = { view }, width = picture.w, height = picture.h })
		picture.frames[keeps] = frame
		return frame
	end

	-- What the shaders take their records and pictures from, to draw into `into`. Only here are pictures given to them, so
	-- that none is that can't be read yet. Before the pass begins, as nothing can wait within it.
	function Card:bind(order, into, records, masks, picture, behind)
		--: is(order, Order)
		--: is(into, Picture)
		--: is(records, Buffer)
		--: is(masks, Picture)
		--: is(picture, Picture)
		--: is(behind, Picture)
		--: returns(Optional(vulkan.VkDescriptorSet))
		local layout = self.set_layout
		if not layout then return nil end
		for _, one in ipairs({ masks, picture, behind }) do
			if one == into then error("a picture can't be drawn from itself", 4) end
			readable(order, one)
			become(order, one, SAMPLED)
		end
		local pool = vk.vkCreateDescriptorPool(self.device, { pPoolSizes = { { type = vk.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, descriptorCount = 1 },
			{ type = vk.VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE, descriptorCount = 3 } } })
		local set = pool and vk.vkAllocateDescriptorSets(self.device, { descriptorPool = pool, pSetLayouts = { layout } })
		if not set then return nil end
		local writes = { { dstSet = set, dstBinding = 0, descriptorType = vk.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
			pBufferInfo = { { buffer = records.buffer, range = 4 * math.ceil(records.size / 4) } } } }
		--: is(writes, List(vulkan.VkWriteDescriptorSet))
		for index, one in ipairs({ masks, picture, behind }) do
			local view = one.view
			if not view then error("a picture for others can only be filled", 4) end
			writes[index + 1] = { dstSet = set, dstBinding = index, descriptorType = vk.VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE, pImageInfo = { { imageView = view } } }
		end
		vk.vkUpdateDescriptorSets(self.device, writes)
		return set
	end

	-- Draws within a pass that has begun.
	local function draw(card, commands, set, step, by, first, count, how)
		--: is(card, Card)
		--: is(commands, vulkan.VkCommandBuffer)
		--: is(set, vulkan.VkDescriptorSet)
		--: is(step, Drawing)
		--: is(by, By)
		--: is(first, Number); is(count, Number); is(how, String)
		--: returns()
		local layout, pipeline = card.layout, card.pipelines[how]
		if not layout or not pipeline then return end
		local constants = memory.UInt32s(CONSTANTS)
		for index, value in ipairs({ step.into.w, step.into.h, step.left, step.top, by.items }) do constants:set(index - 1, value % 2 ^ 32) end
		local floats = constants:floats()
		for index, value in ipairs(by.reals) do floats:set(#interface.constants + index - 1, value) end
		local clip = { offset = { x = by.x0, y = by.y0 }, extent = { width = by.x1 - by.x0, height = by.y1 - by.y0 } }
		--: is(clip, vulkan.VkRect2D)
		vk.vkCmdSetScissor(commands, { clip })
		vk.vkCmdBindPipeline(commands, pipeline)
		vk.vkCmdBindDescriptorSets(commands, layout, 0, { set })
		vk.vkCmdPushConstants(commands, layout, constants:bytes():view(0, 4 * CONSTANTS))
		vk.vkCmdDraw(commands, 4, count, first)
	end

	local run = {}

	function run.upload(_, order, step)
		--: is(order, Order)
		--: is(step, Upload)
		local into, regions, all = step.into, {}, false
		--: is(regions, List(vulkan.VkBufferImageCopy))
		if into.kind == "depth" then error("a picture of depths can only be drawn into by triangles", 3) end
		if #step.parts == 0 then return nil end
		for index, part in ipairs(step.parts) do
			all = within(into, part.x, part.y, part.w, part.h) or all
			if part.at < 0 or part.at % 4 ~= 0 or part.at + part.w * part.h * (PIXEL[into.kind] or 4) > step.from.size then error("this part isn't in the buffer", 3) end
			for before = 1, index - 1 do
				local other = step.parts[before]
				if other and part.x < other.x + other.w and other.x < part.x + part.w and part.y < other.y + other.h and other.y < part.y + part.h then
					error("two parts of an upload overlap", 3)
				end
			end
			regions[index] = { bufferOffset = part.at, imageOffset = { x = part.x, y = part.y }, imageExtent = { width = part.w, height = part.h } }
		end
		filled(order, into, all)
		uses(order, step.from)
		become(order, into, FILLED)
		vk.vkCmdCopyBufferToImage(order.commands, step.from.buffer, into.image, regions)
		return nil
	end

	function run.copy(_, order, step)
		--: is(order, Order)
		--: is(step, Copy)
		local from, into = step.from, step.into
		if from == into then error("a picture can't be copied into itself", 3) end
		if from.kind ~= into.kind then error("these pictures are of different kinds", 3) end
		if from.is_imported then error("a picture of another process can only be drawn from", 3) end
		readable(order, from)
		within(from, step.x, step.y, step.w, step.h)
		filled(order, into, within(into, step.to_x, step.to_y, step.w, step.h))
		become(order, from, COPIED)
		become(order, into, FILLED)
		vk.vkCmdCopyImage(order.commands, from.image, into.image, { { srcOffset = { x = step.x, y = step.y }, dstOffset = { x = step.to_x, y = step.to_y },
			extent = { width = step.w, height = step.h } } })
		return nil
	end

	function run.read(_, order, step)
		--: is(order, Order)
		--: is(step, Reading)
		local from, into = step.from, step.into
		if from.is_imported then error("a picture of another process can only be drawn from", 3) end
		readable(order, from)
		within(from, step.x, step.y, step.w, step.h)
		if step.w * step.h * (PIXEL[from.kind] or 4) > into.size then error("there is too little room for this", 3) end
		for _, room in ipairs(order.rooms) do
			if room == into then error("something was read into this before", 3) end
		end
		if into.ticket then error("something was read into this before", 3) end
		order.rooms[#order.rooms + 1] = into
		uses(order, into)
		become(order, from, COPIED)
		vk.vkCmdCopyImageToBuffer(order.commands, from.image, into.buffer, { { bufferOffset = 0, imageOffset = { x = step.x, y = step.y },
			imageExtent = { width = step.w, height = step.h } } })
		vk.vkCmdPipelineBarrier(order.commands, vk.VK_PIPELINE_STAGE_TRANSFER_BIT, vk.VK_PIPELINE_STAGE_HOST_BIT,
			{ { srcAccessMask = vk.VK_ACCESS_TRANSFER_WRITE_BIT, dstAccessMask = vk.VK_ACCESS_HOST_READ_BIT, buffer = into.buffer } }, {})
		return nil
	end

	function run.draw(card, order, step)
		--: is(card, Card)
		--: is(order, Order)
		--: is(step, Drawing)
		local into, mask, color, clearing = step.into, card.nothing.mask, card.nothing.color, card.clearing
		if not mask or not color or not clearing then return "this card isn't ready" end
		if into.kind ~= "color" or into.is_shared_with_process then error("this kind of picture can't be drawn into", 3) end
		local is_all = within(into, step.x, step.y, step.w, step.h)
		local sets = {}
		--: is(sets, List(vulkan.VkDescriptorSet))
		for index, one in ipairs(step.draws) do
			local by = one.by
			if by.items < 0 or by.items % 1 ~= 0 or one.count < 1 or one.first < 0
				or by.items + (one.first + one.count) * interface.ITEM > floor(by.records.size / 4) then
				error("these items aren't in the records", 3)
			end
			if by.x0 < step.x or by.y0 < step.y or by.x1 > step.x + step.w or by.y1 > step.y + step.h or by.x0 >= by.x1 or by.y0 >= by.y1 then
				error("this lies outside of what is drawn", 3)
			end
			if #by.reals ~= #interface.reals then error("this is no map", 3) end
			uses(order, by.records)
			local set = card:bind(order, into, by.records, one.masks or mask, one.picture or color, one.behind or color)
			if not set then return "no memory for what is drawn" end
			sets[index] = set
		end
		local empty = step.clear and card:bind(order, into, clearing, mask, color, color)
		filled(order, into, step.clear and is_all)
		become(order, into, DRAWN)
		local pass, frame = card.passes[not step.clear], card:frame(into, not step.clear)
		if not pass or not frame or step.clear and not empty then return "no memory for what is drawn" end
		local area = { offset = { x = step.x, y = step.y }, extent = { width = step.w, height = step.h } }
		--: is(area, vulkan.VkRect2D)
		vk.vkCmdBeginRenderPass(order.commands, { renderPass = pass, framebuffer = frame, renderArea = area })
		vk.vkCmdSetViewport(order.commands, { { width = into.w, height = into.h } })
		if empty then
			local whole = { discriminator = "draw", into = into, x = step.x, y = step.y, w = step.w, h = step.h, clear = true, left = 0, top = 0, draws = {} }
			--: is(whole, Drawing)
			local by = { records = clearing, items = 0, x0 = step.x, y0 = step.y, x1 = step.x + step.w, y1 = step.y + step.h, reals = AS_IT_IS }
			--: is(by, By)
			draw(card, order.commands, empty, whole, by, 0, 1, "replaces")
		end
		for index, one in ipairs(step.draws) do
			local set = sets[index]
			if set then draw(card, order.commands, set, step, one.by, one.first, one.count, one.replaces and "replaces" or one.is_planes and "planes" or one.is_plain and "plain" or "over") end
		end
		vk.vkCmdEndRenderPass(order.commands)
		return nil
	end

	-- Triangles that cover each other ------------------------------------------------------------------------------------------

	-- Returns why triangles can't be drawn, or nil. Everything else works without them.
	function Card:prepare_solid()
		--: returns(Optional(String))
		local device, set_layout = self.device, self.set_layout
		local vertex_code, fragment_code, shrink_code = shaders.solid_vertex, shaders.solid_fragment, shaders.solid_shrink
		if not self.most.depth or not set_layout or not vertex_code or not fragment_code or not shrink_code then return "there's no depth, or no shaders for it" end
		local layout = vk.vkCreatePipelineLayout(device, { pSetLayouts = { set_layout }, pPushConstantRanges = { { size = 4 * solid.CONSTANTS } } })
		if not layout then return "no layout" end
		for _, keeps in ipairs({ true, false }) do
			local pass = vk.vkCreateRenderPass(device, { pAttachments = {
				{ format = FORMATS.color or 0, loadOp = keeps and vk.VK_ATTACHMENT_LOAD_OP_LOAD or vk.VK_ATTACHMENT_LOAD_OP_DONT_CARE, initialLayout = DRAWN.layout,
					finalLayout = DRAWN.layout },
				{ format = FORMATS.depth or 0, loadOp = keeps and vk.VK_ATTACHMENT_LOAD_OP_LOAD or vk.VK_ATTACHMENT_LOAD_OP_DONT_CARE, initialLayout = DEEP.layout,
					finalLayout = DEEP.layout } },
				pSubpasses = { { pColorAttachments = { { attachment = 0, layout = DRAWN.layout } }, pDepthStencilAttachment = { attachment = 1, layout = DEEP.layout } } } })
			if not pass then return "no way to draw" end
			self.solid_passes[keeps] = pass
		end
		local pass = self.solid_passes[true]
		local vertex = vk.vkCreateShaderModule(device, { pCode = memory.view(vertex_code) })
		local fragment = vk.vkCreateShaderModule(device, { pCode = memory.view(fragment_code) })
		if not pass or not vertex or not fragment then return "the driver takes no shaders" end
		-- clears: what is there is replaced, however near it is. blends: it's put over what is there, and hides nothing that comes later.
		for _, name in ipairs({ "clears", "covers", "blends" }) do
			local how = { compare = name == "clears" and vk.VK_COMPARE_OP_ALWAYS or vk.VK_COMPARE_OP_GREATER, writes = name ~= "blends", blends = name == "blends" }
			local pipeline, code = vk.vkCreateGraphicsPipelines(device, { { pStages = { { stage = vk.VK_SHADER_STAGE_VERTEX_BIT, module = vertex },
				{ stage = vk.VK_SHADER_STAGE_FRAGMENT_BIT, module = fragment } }, pVertexInputState = {},
				pInputAssemblyState = { topology = vk.VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST }, pViewportState = {}, pRasterizationState = {}, pMultisampleState = {},
				pDepthStencilState = { depthWriteEnable = how.writes, depthCompareOp = how.compare }, pColorBlendState = { pAttachments = { { blendEnable = how.blends } } },
				pDynamicState = { pDynamicStates = { vk.VK_DYNAMIC_STATE_VIEWPORT, vk.VK_DYNAMIC_STATE_SCISSOR } }, layout = layout, renderPass = pass } })
			if not pipeline then return "the driver can't compile the shaders: " .. (code or 0) end
			if name == "clears" then self.solid_clears = pipeline elseif name == "covers" then self.solid_covers = pipeline else self.solid_blends = pipeline end
		end
		local flat, shrink = self.passes[true], vk.vkCreateShaderModule(device, { pCode = memory.view(shrink_code) })
		if not flat or not shrink then return "the driver takes no shaders" end
		local pipeline, code = vk.vkCreateGraphicsPipelines(device, { { pStages = { { stage = vk.VK_SHADER_STAGE_VERTEX_BIT, module = vertex },
			{ stage = vk.VK_SHADER_STAGE_FRAGMENT_BIT, module = shrink } }, pVertexInputState = {},
			pInputAssemblyState = { topology = vk.VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST }, pViewportState = {}, pRasterizationState = {}, pMultisampleState = {},
			pColorBlendState = { pAttachments = { { blendEnable = false } } },
			pDynamicState = { pDynamicStates = { vk.VK_DYNAMIC_STATE_VIEWPORT, vk.VK_DYNAMIC_STATE_SCISSOR } }, layout = layout, renderPass = flat } })
		if not pipeline then return "the driver can't compile the shaders: " .. (code or 0) end
		self.solid_shrinks, self.solid_layout = pipeline, layout
		return nil
	end

	function Card:solid_frame(picture, depth, keeps)
		--: is(picture, Picture)
		--: is(depth, Picture)
		--: is(keeps, Boolean)
		--: returns(Optional(vulkan.VkFramebuffer))
		local pass = self.solid_passes[keeps]
		local known, view, deep = picture.solid_frames[keeps], picture.view, depth.view
		if known or not pass or not view or not deep then return known end
		local frame = vk.vkCreateFramebuffer(self.device, { renderPass = pass, pAttachments = { view, deep }, width = picture.w, height = picture.h })
		picture.solid_frames[keeps] = frame
		return frame
	end

	function run.solid(card, order, step)
		--: is(card, Card)
		--: is(order, Order)
		--: is(step, Solid)
		local into, depth, layout, mask, color, clearing = step.into, step.into.depth, card.solid_layout, card.nothing.mask, card.nothing.color, card.clearing
		if not layout or not mask or not color or not clearing then return "this card draws no triangles" end
		if not depth then error("this picture has no depth", 3) end
		local sets = {}
		--: is(sets, List(vulkan.VkDescriptorSet))
		for index, one in ipairs(step.draws) do
			if not (one.w >= 1 and one.h >= 1 and one.x + one.w <= into.w and one.y + one.h <= into.h) then error("a draw lies outside of the picture", 3) end
			if one.count < 3 or one.count % 3 ~= 0 then error("triangles have three corners each", 3) end
			if #one.constants ~= solid.CONSTANTS then error("these aren't the constants of a draw", 3) end
			-- The third constant is `first`.
			if (one.constants[3] or 0) % 3 ~= 0 then error("a draw begins at a triangle", 3) end
			local size, at = one.index_size, one.index_at
			if size ~= 0 then
				if size ~= 2 and size ~= 4 then error("indices have 2 or 4 bytes", 3) end
				if at < 0 or at % size ~= 0 then error("indices lie at a multiple of their size", 3) end
				if at + ((one.constants[3] or 0) + one.count) * size > one.records.size then error("there are fewer indices", 3) end
			end
			-- Most draws are parts of the same triangles.
			local before, set = step.draws[index - 1], sets[index - 1]
			if not before or not set or before.records ~= one.records or before.picture ~= one.picture then
				uses(order, one.records)
				set = card:bind(order, into, one.records, mask, one.picture or color, color)
			end
			if not set then return "no memory for what is drawn" end
			sets[index] = set
		end
		local empty = step.clear and card:bind(order, into, clearing, mask, color, color)
		-- Both are whole after a pass that began by emptying them.
		filled(order, into, step.clear)
		filled(order, depth, step.clear)
		become(order, into, DRAWN)
		become(order, depth, DEEP)
		local pass, frame = card.solid_passes[not step.clear], card:solid_frame(into, depth, not step.clear)
		if not pass or not frame or step.clear and not empty then return "no memory for what is drawn" end
		local all = { offset = { x = 0, y = 0 }, extent = { width = into.w, height = into.h } }
		--: is(all, vulkan.VkRect2D)
		local commands = order.commands
		vk.vkCmdBeginRenderPass(commands, { renderPass = pass, framebuffer = frame, renderArea = all })
		vk.vkCmdSetViewport(commands, { { width = into.w, height = into.h } })
		vk.vkCmdSetScissor(commands, { all })
		local constants = memory.UInt32s(solid.CONSTANTS)
		local bound, bound_set = nil, nil --: is(bound, Optional(vulkan.VkPipeline)); is(bound_set, Optional(vulkan.VkDescriptorSet))
		local indices, indices_at, indices_size = nil, 0, 0 --: is(indices, Optional(Buffer))
		-- one: what is drawn; nil: a triangle over all of the picture
		local function draw(pipeline, set, one)
			--: is(pipeline, Optional(vulkan.VkPipeline)); is(set, vulkan.VkDescriptorSet); is(one, Optional(SolidDraw))
			--: returns()
			if not pipeline then return end
			if bound ~= pipeline then vk.vkCmdBindPipeline(commands, pipeline) end
			if bound_set ~= set then vk.vkCmdBindDescriptorSets(commands, layout, 0, { set }) end
			bound, bound_set = pipeline, set
			vk.vkCmdPushConstants(commands, layout, constants:bytes():view(0, 4 * solid.CONSTANTS))
			if not one or one.index_size == 0 then return vk.vkCmdDraw(commands, one and one.count or 3, 1, 0) end
			if indices ~= one.records or indices_at ~= one.index_at or indices_size ~= one.index_size then
				indices, indices_at, indices_size = one.records, one.index_at, one.index_size
				vk.vkCmdBindIndexBuffer(commands, one.records.buffer, one.index_at, one.index_size == 2 and vk.VK_INDEX_TYPE_UINT16 or vk.VK_INDEX_TYPE_UINT32)
			end
			vk.vkCmdDrawIndexed(commands, one.count, 1, one.constants[3] or 0)
		end
		if empty then
			-- at, clears, first, textured, indexed.
			constants:set(1, 1)
			constants:set(2, 0)
			constants:set(3, 0)
			constants:set(4, 0)
			draw(card.solid_clears, empty, nil)
		end
		for index, one in ipairs(step.draws) do
			for place, value in ipairs(one.constants) do constants:set(place - 1, value % 2 ^ 32) end
			-- Whoever gives the constants can't make a draw empty the picture, or read a picture or indices that it hasn't.
			constants:set(1, 0)
			constants:set(3, one.picture and 1 or 0)
			constants:set(4, one.index_size ~= 0 and 1 or 0)
			local set = sets[index]
			vk.vkCmdSetScissor(commands, { { offset = { x = one.x, y = one.y }, extent = { width = one.w, height = one.h } } })
			if set then draw(one.blends and card.solid_blends or card.solid_covers, set, one) end
		end
		vk.vkCmdEndRenderPass(commands)
		return nil
	end

	function run.shrink(card, order, step)
		--: is(card, Card)
		--: is(order, Order)
		--: is(step, Shrinking)
		local from, into, by, mask, color, clearing = step.from, step.into, step.by, card.nothing.mask, card.nothing.color, card.clearing
		local pipeline, layout = card.solid_shrinks, card.solid_layout
		if not pipeline or not layout or not mask or not color or not clearing then return "this card draws no triangles" end
		if not from.depth or into.kind ~= "color" or into.is_shared_with_process then error("only a picture of triangles becomes smaller, in one of colors", 3) end
		if by < 2 or by > solid.MOST_SHRINK or by % 1 ~= 0 or from.w ~= by * into.w or from.h ~= by * into.h then error("these sizes don't fit", 3) end
		local is_all = within(into, step.x, step.y, step.w, step.h)
		local set = card:bind(order, into, clearing, mask, from, color)
		if not set then return "no memory for what is drawn" end
		filled(order, into, is_all)
		become(order, into, DRAWN)
		local pass, frame = card.passes[not is_all], card:frame(into, not is_all)
		if not pass or not frame then return "no memory for what is drawn" end
		local area = { offset = { x = step.x, y = step.y }, extent = { width = step.w, height = step.h } }
		--: is(area, vulkan.VkRect2D)
		-- `clears` is `by`; nothing else counts.
		local commands, constants = order.commands, memory.UInt32s(solid.CONSTANTS)
		constants:set(1, by)
		vk.vkCmdBeginRenderPass(commands, { renderPass = pass, framebuffer = frame, renderArea = area })
		vk.vkCmdSetViewport(commands, { { width = into.w, height = into.h } })
		vk.vkCmdSetScissor(commands, { area })
		vk.vkCmdBindPipeline(commands, pipeline)
		vk.vkCmdBindDescriptorSets(commands, layout, 0, { set })
		vk.vkCmdPushConstants(commands, layout, constants:bytes():view(0, 4 * solid.CONSTANTS))
		vk.vkCmdDraw(commands, 3, 1, 0)
		vk.vkCmdEndRenderPass(commands)
		return nil
	end

	-- What "solid" and "shrink" steps cost here from now on, or nil: nobody knows.
	function Card:measured(costs)
		--: is(costs, Optional(solid.Costs))
		--: returns()
		self.costs = costs
	end

	function Card:run(steps)
		--: is(steps, List(Step))
		local costs, most = self.costs, 0
		for _, step in ipairs(steps) do
			if step.discriminator == "solid" then
				if not costs then error("nobody has measured what triangles cost here", 3) end
				for _, one in ipairs(step.draws) do most = most + solid.cost(costs, one.count, math.min(one.pixels, solid.most_pixels(one.count, one.w, one.h))) end
			elseif step.discriminator == "shrink" then
				if not costs then error("nobody has measured what triangles cost here", 3) end
				most = most + solid.shrink_cost(costs, step.by, step.w, step.h)
			else
				-- What other steps cost depends on the size of a picture alone, which is limited.
			end
		end
		-- The program calculates the same, but its numbers may have been rounded on the way.
		if costs and most > costs.longest * 1.01 then error("these triangles could take too long", 3) end
		if #steps == 0 then return NOTHING end
		local fence, code = vk.vkCreateFence(self.device, {})
		local pool = fence and vk.vkCreateCommandPool(self.device, { queueFamilyIndex = self.family })
		local commands = pool and vk.vkAllocateCommandBuffers(self.device, { commandPool = pool })
		if not fence or not pool or not commands then return nil, "no memory for an order: " .. (code or 0) end
		if vk.vkBeginCommandBuffer(commands, {}) ~= 0 then return nil, "no memory for an order" end
		local order = { commands = commands, family = self.family, uses = {}, whole = {}, rooms = {}, shared = {} }
		--: is(order, Order)
		for _, step in ipairs(steps) do
			local why = nil
			--: is(why, Optional(String))
			if step.discriminator == "solid" then
				why = run.solid(self, order, step)
			elseif step.discriminator == "shrink" then
				why = run.shrink(self, order, step)
			elseif step.discriminator == "upload" then
				why = run.upload(self, order, step)
			elseif step.discriminator == "copy" then
				why = run.copy(self, order, step)
			elseif step.discriminator == "read" then
				why = run.read(self, order, step)
			else
				why = run.draw(self, order, step)
			end
			if why then return nil, why end
		end
		local shared_with_process = {}
		--: is(shared_with_process, List(Picture))
		for picture in pairs(order.uses) do
			if picture.is_shared_with_process then shared_with_process[#shared_with_process + 1] = picture end
		end
		for _, picture in ipairs(shared_with_process) do become(order, picture, ABROAD) end
		if vk.vkEndCommandBuffer(commands) ~= 0 then return nil, "no memory for an order" end
		code = vk.vkQueueSubmit(self.queue, { { pCommandBuffers = { commands } } }, fence)
		if code ~= 0 then return nil, "the card takes no order: " .. code end
		-- Otherwise they'd exist until Lua's collector finds them, and one later order would have to wait until those of about 80 orders are destroyed.
		local function finish()
			vk.vkFreeCommandBuffers(commands)
			vk.vkDestroyCommandPool(pool)
			vk.vkDestroyFence(fence)
		end
		local ticket = setmetatable({ device = self.device, fence = fence, state = "waiting", finish = finish }, Ticket_)
		for picture, one in pairs(order.uses) do picture.use = one end
		for picture in pairs(order.whole) do picture.is_whole = true end
		for _, room in ipairs(order.rooms) do room.ticket = ticket end
		for _, one in ipairs(order.shared) do one.ticket = ticket end
		return ticket
	end

	-- Says that something isn't needed any more, before Lua finds that out: it's gone once the card is done with it.
	function Card:let_go(picture)
		--: is(picture, Picture)
		--: returns()
		for _, frame in pairs(picture.frames) do vk.vkDestroyFramebuffer(frame) end
		for _, frame in pairs(picture.solid_frames) do vk.vkDestroyFramebuffer(frame) end
		local depth = picture.depth
		if depth then self:let_go(depth) end
		local view = picture.view
		if view then vk.vkDestroyImageView(view) end
		vk.vkDestroyImage(picture.image)
		vk.vkFreeMemory(picture.memory)
		-- Each descriptor set that it's in needs it until it's collected.
		self.uncollected_bytes = self.uncollected_bytes + picture.w * picture.h * 4
	end

	return M
end
