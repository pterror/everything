-- Describes images without rendering them: sources, colors, texts and operations on them, which media.rendering turns into pixels.
-- docs/making.md defines each operation exactly.
--
-- Lengths are in pixels of the composition itself, so everything scales with it. x increases to the right, y downward. Colors, gradients,
-- noise and texts are unbounded and have to be cropped before they can be rendered.
-- Operations with several inputs have the bounds of the first input that has any.
-- mixing_space: "linear" if nil. "sRGB" mixes the encoded values, as CSS does.
local formulas = require("media.formulas")
local pixel_buffer = require("media.pixel_buffer")
local results = require("results")
local animated_values = require("media.animated_values")

local M = {}

--: local AnimatedNumber = animated_values.AnimatedNumber
--: local ImageBounds = pixel_buffer.ImageBounds
--: MixingSpace = OneOf("linear", "sRGB")
--: ResizingKernel = OneOf("lanczos3", "triangle", "nearest")
--: ImageBlendMode = OneOf("normal", "multiply", "screen", "add")
-- duration_seconds: nil if the image doesn't change or if unknown.
-- read_image(position_seconds, callback): the bounds of the image begin at 0, 0 and have the size of the source.
local MediaImageSource = {} --: is_interface(MediaImageSource)
MediaImageSource.width_px = {} --: is_interface_field(MediaImageSource.width_px, Number)
MediaImageSource.height_px = {} --: is_interface_field(MediaImageSource.height_px, Number)
MediaImageSource.duration_seconds = {} --: is_interface_field(MediaImageSource.duration_seconds, Optional(Number))
function MediaImageSource.read_image(media_image_number, on_media_image_source_read_image_result)
	--: is(media_image_number, Number)
	--: is(on_media_image_source_read_image_result, results.ResultCallback(pixel_buffer.RgbaImage))
	--: returns(results.Operation)
end
-- content: a TrueType or OpenType file.
--: FontContent = { content = results.Content(String) }
-- offset: from 0 to 1, in ascending order.
--: ColorStop = { offset = Number, color = pixel_buffer.RgbaColor }

--: SourcedImage = { discriminator = "source", source = MediaImageSource }
--: SolidColor = { discriminator = "color", color = pixel_buffer.RgbaColor }
-- "radial": around the start, up to the distance of the end. The colors of the first and last stop continue beyond them.
--: ColorGradient = { discriminator = "gradient", shape = OneOf("linear", "radial"), start_x_px = AnimatedNumber, start_y_px = AnimatedNumber, end_x_px = AnimatedNumber, end_y_px = AnimatedNumber, stops = List(ColorStop), mixing_space = Optional(MixingSpace) }
-- Opaque gray pixels, normally distributed and independent of each other, in values of sRGB, clamped to 0 to 1. The same seed gives the
-- same image with the same renderer.
--: NoiseImage = { discriminator = "noise", seed = Number, mean = Number, standard_deviation = Number }
-- A single line. left_px: where the first glyph starts. baseline_px: the vertical position of the baseline.
--: TextImage = { discriminator = "text", text = results.Content(String), font = FontContent, size_px = Number, color = pixel_buffer.RgbaColor, left_px = Number, baseline_px = Number }
-- Stretched to this size.
--: SvgImage = { discriminator = "SVG", content = results.Content(String), width_px = Number, height_px = Number }
--: CroppedImage = { discriminator = "cropped", input = ImageComposition, left_px = AnimatedNumber, top_px = AnimatedNumber, width_px = AnimatedNumber, height_px = AnimatedNumber }
-- Positive offsets move the image to the right and down.
--: TranslatedImage = { discriminator = "translated", input = ImageComposition, x_offset_px = AnimatedNumber, y_offset_px = AnimatedNumber, mixing_space = Optional(MixingSpace) }
--: FlippedImage = { discriminator = "flipped", input = ImageComposition, direction = OneOf("horizontal", "vertical") }
-- Rotated around the center of its bounds, which grow to contain all of it.
--: RotatedImage = { discriminator = "rotated", input = ImageComposition, degrees_clockwise = AnimatedNumber, mixing_space = Optional(MixingSpace) }
-- Resamples the image, which limits its resolution. kernel: "lanczos3" if nil. "nearest" copies the pixel that contains the center.
--: ResizedImage = { discriminator = "resized", input = ImageComposition, width_px = Number, height_px = Number, kernel = Optional(ResizingKernel), mixing_space = Optional(MixingSpace) }
-- A Gaussian blur. edge_mode: what is assumed beyond the bounds. "extend" or nil: the color at the edge.
--: BlurredImage = { discriminator = "blurred", input = ImageComposition, standard_deviation_px = AnimatedNumber, edge_mode = Optional(OneOf("extend", "transparent")), mixing_space = Optional(MixingSpace) }
-- Adds `amount` times the difference between the image and its blurred version.
--: SharpenedImage = { discriminator = "sharpened", input = ImageComposition, standard_deviation_px = AnimatedNumber, amount = AnimatedNumber, mixing_space = Optional(MixingSpace) }
-- Brightness, contrast and saturation are applied in this order, as in CSS's filter(). 1 changes nothing.
--: ColorAdjustedImage = { discriminator = "color adjusted", input = ImageComposition, brightness = AnimatedNumber, contrast = AnimatedNumber, saturation = AnimatedNumber, mixing_space = Optional(MixingSpace) }
-- Multiplies the opacity by opacity_factor.
--: TranslucentImage = { discriminator = "translucent", input = ImageComposition, opacity_factor = AnimatedNumber }
-- Starts at start_seconds of the input and continues at `speed` times its speed. 0 shows a still image. Negative speeds play backward.
--: RetimedImage = { discriminator = "retimed", input = ImageComposition, start_seconds = Number, speed = Number }
--: OverlaidImage = { discriminator = "overlaid", below = ImageComposition, above = ImageComposition, blend_mode = Optional(ImageBlendMode), mixing_space = Optional(MixingSpace) }
-- Interpolates from `from` (share 0) to `to` (share 1). mask: multiplies the share by the mask's luma and opacity.
--: MixedImage = { discriminator = "mixed", from = ImageComposition, to = ImageComposition, share = AnimatedNumber, mask = Optional(ImageComposition), mixing_space = Optional(MixingSpace) }
-- duration_seconds: nil if it doesn't end.
--: ImageSequencePart = { input = ImageComposition, duration_seconds = Optional(Number) }
-- Each part starts at its own time 0. Before the first and after the last part, the image is transparent.
--: ImageSequence = { discriminator = "sequence", parts = List(ImageSequencePart) }
-- Calculates each channel. Results are clamped to 0 to 1. opacity: that of the first input if nil, or 1 if there are no inputs.
--: CalculatedImage = { discriminator = "calculated", inputs = List(ImageComposition), red = formulas.Formula, green = formulas.Formula, blue = formulas.Formula, opacity = Optional(formulas.Formula), mixing_space = Optional(MixingSpace) }
--: ImageComposition = OneOf(SourcedImage, SolidColor, ColorGradient, NoiseImage, TextImage, SvgImage, CroppedImage, TranslatedImage, FlippedImage, RotatedImage, ResizedImage, BlurredImage, SharpenedImage, ColorAdjustedImage, TranslucentImage, RetimedImage, OverlaidImage, MixedImage, ImageSequence, CalculatedImage)
--: local Formula = formulas.Formula

-- Returns the bounding box of the rotated bounds.
function M.rotate_bounds(bounds, degrees)
	--: is(bounds, ImageBounds)
	--: is(degrees, Number)
	--: returns(ImageBounds)
	local quarter_turns = degrees / 90
	local cos, sin = math.abs(math.cos(math.rad(degrees))), math.abs(math.sin(math.rad(degrees)))
	-- Without the rounding errors of sine and cosine.
	if quarter_turns % 1 == 0 then cos, sin = quarter_turns % 2 == 0 and 1 or 0, quarter_turns % 2 == 0 and 0 or 1 end
	local width, height = bounds.width_px * cos + bounds.height_px * sin, bounds.width_px * sin + bounds.height_px * cos
	return { left_px = bounds.left_px + (bounds.width_px - width) / 2, top_px = bounds.top_px + (bounds.height_px - height) / 2, width_px = width, height_px = height }
end

-- Returns nil if the image is unbounded.
function M.get_bounds_at(image, position_seconds)
	--: is(image, ImageComposition)
	--: is(position_seconds, Number)
	--: returns(Optional(ImageBounds))
	if image.discriminator == "source" then return { left_px = 0, top_px = 0, width_px = image.source.width_px, height_px = image.source.height_px }
	elseif image.discriminator == "color" or image.discriminator == "gradient" or image.discriminator == "noise" or image.discriminator == "text" then return nil
	elseif image.discriminator == "SVG" then return { left_px = 0, top_px = 0, width_px = image.width_px, height_px = image.height_px }
	elseif image.discriminator == "cropped" then return { left_px = animated_values.evaluate_at(image.left_px, position_seconds), top_px = animated_values.evaluate_at(image.top_px, position_seconds), width_px = animated_values.evaluate_at(image.width_px, position_seconds), height_px = animated_values.evaluate_at(image.height_px, position_seconds) }
	elseif image.discriminator == "retimed" then return M.get_bounds_at(image.input, image.start_seconds + position_seconds * image.speed)
	elseif image.discriminator == "overlaid" then return M.get_bounds_at(image.below, position_seconds) or M.get_bounds_at(image.above, position_seconds)
	elseif image.discriminator == "mixed" then return M.get_bounds_at(image.from, position_seconds) or M.get_bounds_at(image.to, position_seconds)
	elseif image.discriminator == "sequence" then
		local start_seconds = 0
		for _, part in ipairs(image.parts) do
			local bounds = M.get_bounds_at(part.input, math.max(0, position_seconds - start_seconds))
			if bounds then return bounds end
			start_seconds = start_seconds + (part.duration_seconds or 0)
		end
		return nil
	elseif image.discriminator == "calculated" then
		for _, input in ipairs(image.inputs) do
			local bounds = M.get_bounds_at(input, position_seconds)
			if bounds then return bounds end
		end
		return nil
	end
	local bounds = M.get_bounds_at(image.input, position_seconds)
	if not bounds then return nil end
	if image.discriminator == "translated" then return { left_px = bounds.left_px + animated_values.evaluate_at(image.x_offset_px, position_seconds), top_px = bounds.top_px + animated_values.evaluate_at(image.y_offset_px, position_seconds), width_px = bounds.width_px, height_px = bounds.height_px }
	elseif image.discriminator == "resized" then return { left_px = bounds.left_px * image.width_px / bounds.width_px, top_px = bounds.top_px * image.height_px / bounds.height_px, width_px = image.width_px, height_px = image.height_px }
	elseif image.discriminator == "rotated" then return M.rotate_bounds(bounds, animated_values.evaluate_at(image.degrees_clockwise, position_seconds))
	else return bounds end
end
-- Returns the bounds at 0 seconds, or nil if the image is unbounded.
function M.get_initial_bounds(image)
	--: is(image, ImageComposition)
	--: returns(Optional(ImageBounds))
	return M.get_bounds_at(image, 0)
end

local function create_difference(minuend, subtrahend)
	--: is(minuend, Formula); is(subtrahend, Formula)
	--: returns(Formula)
	return { discriminator = "difference", minuend = minuend, subtrahend = subtrahend }
end
local function create_quotient(dividend, divisor)
	--: is(dividend, Formula); is(divisor, Formula)
	--: returns(Formula)
	return { discriminator = "quotient", dividend = dividend, divisor = divisor }
end

local function create_gradient_calculation(image)
	--: is(image, ColorGradient)
	--: returns(ImageComposition)
	local x, y = { discriminator = "x px" }, { discriminator = "y px" } --: is(x, Formula)
	--: is(y, Formula)
	local x_distance, y_distance = create_difference(image.end_x_px, image.start_x_px), create_difference(image.end_y_px, image.start_y_px)
	local squared_length = formulas.create_sum_formula({ formulas.create_product_formula({ x_distance, x_distance }), formulas.create_product_formula({ y_distance, y_distance }) })
	local x_from_start, y_from_start = create_difference(x, image.start_x_px), create_difference(y, image.start_y_px)
	local offset = 0
	--: is(offset, Formula)
	if image.shape == "linear" then offset = create_quotient(formulas.create_sum_formula({ formulas.create_product_formula({ x_from_start, x_distance }), formulas.create_product_formula({ y_from_start, y_distance }) }), squared_length)
	else offset = { discriminator = "power", base = create_quotient(formulas.create_sum_formula({ formulas.create_product_formula({ x_from_start, x_from_start }), formulas.create_product_formula({ y_from_start, y_from_start }) }), squared_length), exponent = 0.5 } end
	local mixing_space = image.mixing_space
	-- Between two stops, premultiplied colors are interpolated, as everywhere.
	local function create_channel(get_value)
		--: is(get_value, Function({ pixel_buffer.RgbaColor }, { Number }))
		--: returns(Formula)
		local first = image.stops[1]
		local value = first and get_value(first.color) or 0 --: is(value, Formula)
		for i = 2, #image.stops do
			local stop, next_stop = image.stops[i - 1], image.stops[i]
			if stop and next_stop then
				local share = create_quotient(create_difference(offset, stop.offset), next_stop.offset - stop.offset)
				value = { discriminator = "if less", left = offset, right = stop.offset, value_if_less = value, value_otherwise = { discriminator = "if less", left = offset, right = next_stop.offset, value_if_less = formulas.create_sum_formula({ get_value(stop.color), formulas.create_product_formula({ share, get_value(next_stop.color) - get_value(stop.color) }) }), value_otherwise = get_value(next_stop.color) } }
			end
		end
		return value
	end
	local function create_unmultiplied_channel(get_value)
		--: is(get_value, Function({ pixel_buffer.RgbaColor }, { Number }))
		--: returns(Formula)
		return create_quotient(create_channel(function(color) return (mixing_space == "sRGB" and get_value(color) or pixel_buffer.linear_from_srgb(get_value(color))) * color.opacity end), create_channel(function(color) return color.opacity end))
	end
	local no_inputs = {} --: is(no_inputs, List(ImageComposition))
	return { discriminator = "calculated", inputs = no_inputs, red = create_unmultiplied_channel(function(color) return color.red end), green = create_unmultiplied_channel(function(color) return color.green end), blue = create_unmultiplied_channel(function(color) return color.blue end), opacity = create_channel(function(color) return color.opacity end), mixing_space = mixing_space }
end

local function create_color_calculation(image)
	--: is(image, ColorAdjustedImage)
	--: returns(ImageComposition)
	local saturation = image.saturation
	local function adjust_channel(channel)
		--: is(channel, formulas.ColorChannel)
		--: returns(Formula)
		return formulas.create_sum_formula({ formulas.create_product_formula({ create_difference(formulas.create_product_formula({ formulas.create_channel_value_formula(1, channel), image.brightness }), 0.5), image.contrast }), 0.5 })
	end
	-- saturate() of Filter Effects Level 1: the luminance with these weights, plus s times the difference from it.
	local gray = formulas.create_sum_formula({ formulas.create_product_formula({ 0.213, adjust_channel("red") }), formulas.create_product_formula({ 0.715, adjust_channel("green") }), formulas.create_product_formula({ 0.072, adjust_channel("blue") }) })
	local function saturate_channel(channel)
		--: is(channel, formulas.ColorChannel)
		--: returns(Formula)
		return formulas.create_sum_formula({ gray, formulas.create_product_formula({ saturation, create_difference(adjust_channel(channel), gray) }) })
	end
	return { discriminator = "calculated", inputs = { image.input }, red = saturate_channel("red"), green = saturate_channel("green"), blue = saturate_channel("blue"), opacity = nil, mixing_space = image.mixing_space }
end

-- Returns gradients, sharpening, color adjustments and translucency as the operations that they consist of. Returns other images unchanged.
function M.expand_operation(image)
	--: is(image, ImageComposition)
	--: returns(ImageComposition)
	if image.discriminator == "gradient" then return create_gradient_calculation(image)
	elseif image.discriminator == "color adjusted" then return create_color_calculation(image)
	elseif image.discriminator == "sharpened" then
		local amount = image.amount
		local function sharpen_channel(channel)
			--: is(channel, formulas.ColorChannel)
			--: returns(Formula)
			return formulas.create_sum_formula({ formulas.create_channel_value_formula(1, channel), formulas.create_product_formula({ amount, create_difference(formulas.create_channel_value_formula(1, channel), formulas.create_channel_value_formula(2, channel)) }) })
		end
		local blurred = { discriminator = "blurred", input = image.input, standard_deviation_px = image.standard_deviation_px, edge_mode = nil, mixing_space = image.mixing_space } --: is(blurred, ImageComposition)
		return { discriminator = "calculated", inputs = { image.input, blurred }, red = sharpen_channel("red"), green = sharpen_channel("green"), blue = sharpen_channel("blue"), opacity = nil, mixing_space = image.mixing_space }
	elseif image.discriminator == "translucent" then
		return { discriminator = "calculated", inputs = { image.input }, red = formulas.create_channel_value_formula(1, "red"), green = formulas.create_channel_value_formula(1, "green"), blue = formulas.create_channel_value_formula(1, "blue"), opacity = formulas.create_product_formula({ formulas.create_channel_value_formula(1, "opacity"), image.opacity_factor }), mixing_space = "sRGB" }
	else return image end
end

-- Shows the first image for first_duration_seconds. During the last fade_seconds of these, the second one fades in, starting at its time 0.
function M.create_crossfade(first_image, first_duration_seconds, second_image, fade_seconds)
	--: is(first_image, ImageComposition)
	--: is(first_duration_seconds, Number)
	--: is(second_image, ImageComposition)
	--: is(fade_seconds, Number)
	--: returns(ImageComposition)
	local fade_start_seconds = first_duration_seconds - fade_seconds
	local fading_image = { discriminator = "retimed", input = first_image, start_seconds = fade_start_seconds, speed = 1 } --: is(fading_image, ImageComposition)
	return { discriminator = "sequence", parts = {
		{ input = first_image, duration_seconds = fade_start_seconds },
		{ duration_seconds = nil, input = { discriminator = "mixed", from = fading_image, to = second_image, mask = nil, mixing_space = nil,
			share = { discriminator = "keyframes", keyframes = { { at_seconds = 0, value = 0, interpolation = "linear" }, { at_seconds = fade_seconds, value = 1, interpolation = "linear" } } } } } } }
end

-- Shows the replacement only from start_seconds until end_seconds. mask: limits it to where the mask is bright, everywhere if nil.
function M.replace_between(image, replacement, mask, start_seconds, end_seconds)
	--: is(image, ImageComposition)
	--: is(replacement, ImageComposition)
	--: is(mask, Optional(ImageComposition))
	--: is(start_seconds, Number); is(end_seconds, Number)
	--: returns(ImageComposition)
	return { discriminator = "mixed", from = image, to = replacement, share = animated_values.create_rectangular_pulse(start_seconds, end_seconds), mask = mask, mixing_space = nil }
end

local function find_first_error(animated_numbers)
	--: is(animated_numbers, List(AnimatedNumber))
	--: returns(Optional(String))
	for _, animated_number in ipairs(animated_numbers) do
		local error_message = animated_values.find_animation_error(animated_number)
		if error_message then return error_message end
	end
	return nil
end
local function is_length(number)
	--: is(number, Number)
	--: returns(Boolean)
	return number > 0 and number < 2 ^ 20
end

-- Checks only the operation itself, not its inputs.
local function find_operation_error(image)
	--: is(image, ImageComposition)
	--: returns(Optional(String))
	if image.discriminator == "gradient" then
		local last_offset = -1
		for _, stop in ipairs(image.stops) do
			if stop.offset <= last_offset or stop.offset > 1 then return "the stops of a gradient have to go up, from 0 to 1" end
			last_offset = stop.offset
		end
		if #image.stops == 0 then return "a gradient needs a stop" end
		return find_first_error({ image.start_x_px, image.start_y_px, image.end_x_px, image.end_y_px })
	elseif image.discriminator == "noise" then return image.standard_deviation < 0 and "a standard deviation can't be below 0" or nil
	elseif image.discriminator == "text" then
		if image.text:find("[%z\1-\31]") then return "a text can only be one line" end
		return not is_length(image.size_px) and "letters need a size" or nil
	elseif image.discriminator == "SVG" or image.discriminator == "resized" then return not (is_length(image.width_px) and is_length(image.height_px)) and "this needs a width and a height above 0" or nil
	elseif image.discriminator == "cropped" then return find_first_error({ image.left_px, image.top_px, image.width_px, image.height_px })
	elseif image.discriminator == "translated" then return find_first_error({ image.x_offset_px, image.y_offset_px })
	elseif image.discriminator == "rotated" then return find_first_error({ image.degrees_clockwise })
	elseif image.discriminator == "blurred" then return find_first_error({ image.standard_deviation_px })
	elseif image.discriminator == "sharpened" then return find_first_error({ image.standard_deviation_px, image.amount })
	elseif image.discriminator == "color adjusted" then return find_first_error({ image.brightness, image.contrast, image.saturation })
	elseif image.discriminator == "translucent" then return find_first_error({ image.opacity_factor })
	elseif image.discriminator == "mixed" then return find_first_error({ image.share })
	elseif image.discriminator == "sequence" then
		for _, part in ipairs(image.parts) do if not ((part.duration_seconds or 0) >= 0) then return "a part can't take less than no time" end end
		return #image.parts == 0 and "a sequence needs a part" or nil
	elseif image.discriminator == "calculated" then
		for _, formula in ipairs({ image.red, image.green, image.blue, image.opacity or 0 }) do
			local error_message = formulas.find_formula_error(formula, #image.inputs)
			if error_message then return error_message end
		end
		return nil
	else return nil end
end

local function list_inputs(image)
	--: is(image, ImageComposition)
	--: returns(List(ImageComposition))
	local inputs = {} --: is(inputs, List(ImageComposition))
	if image.discriminator == "source" or image.discriminator == "color" or image.discriminator == "gradient" or image.discriminator == "noise" or image.discriminator == "text" or image.discriminator == "SVG" then return inputs
	elseif image.discriminator == "overlaid" then return { image.below, image.above }
	elseif image.discriminator == "mixed" then
		inputs = { image.from, image.to }
		local mask = image.mask
		if mask then inputs[3] = mask end
	elseif image.discriminator == "sequence" then for i, part in ipairs(image.parts) do inputs[i] = part.input end
	elseif image.discriminator == "calculated" then return image.inputs
	else return { image.input } end
	return inputs
end

-- Returns the error message if the image can't be rendered, otherwise nil.
function M.find_image_error(image)
	--: is(image, ImageComposition)
	--: returns(Optional(String))
	local error_message = find_operation_error(image)
	if error_message then return error_message end
	for _, input in ipairs(list_inputs(image)) do
		error_message = M.find_image_error(input)
		if error_message then return error_message end
	end
	return nil
end

M.MediaImageSource = MediaImageSource
M.images_interface_function_effects = {
	[MediaImageSource.read_image] = { changes_nothing_observable = true },
}
--: is(M.images_interface_function_effects, Map(InterfaceMember, results.InterfaceFunctionEffects))

return M
