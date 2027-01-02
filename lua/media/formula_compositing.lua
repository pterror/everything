-- Describes mixing and overlaying images as a calculation, for renderers that can calculate pixels but have no operation of their own with
-- the same result.
local formulas = require("media.formulas")
local pixel_buffer = require("media.pixel_buffer")
local rendering = require("media.rendering")
local images = require("media.images")

local M = {}

--: local Formula = formulas.Formula
--: local RgbaImage = pixel_buffer.RgbaImage
--: FormulaCompositingOptions = { bounds = pixel_buffer.ImageBounds, mixing_space = images.MixingSpace }

local function create_complement(formula)
	--: is(formula, Formula)
	--: returns(Formula)
	return { discriminator = "difference", minuend = 1, subtrahend = formula }
end
local function limit_to_1(formula)
	--: is(formula, Formula)
	--: returns(Formula)
	return { discriminator = "minimum", operands = { formula, 1 } }
end

-- calculate_premultiplied: creates the formula for a premultiplied channel, or for the opacity.
local function create_calculation(step, input_images, calculate_premultiplied)
	--: is(step, FormulaCompositingOptions)
	--: is(input_images, List(RgbaImage))
	--: is(calculate_premultiplied, Function({ Optional(formulas.ColorChannel) }, { Formula }))
	--: returns(rendering.CalculationStep)
	local opacity = limit_to_1(calculate_premultiplied(nil))
	local function calculate_channel(channel)
		--: is(channel, formulas.ColorChannel)
		--: returns(Formula)
		return { discriminator = "quotient", dividend = limit_to_1(calculate_premultiplied(channel)), divisor = opacity }
	end
	return { discriminator = "calculated", bounds = step.bounds, images = input_images, scale = 1, red = calculate_channel("red"), green = calculate_channel("green"), blue = calculate_channel("blue"), opacity = opacity, mixing_space = step.mixing_space }
end

function M.calculation_from_mix(step)
	--: is(step, rendering.ImageMixStep)
	--: returns(rendering.CalculationStep)
	local mask, input_images, share = step.mask, { step.from, step.to }, step.share
	--: is(input_images, List(RgbaImage))
	--: is(share, Formula)
	if mask then
		input_images[3] = mask
		local function get_srgb_value(channel)
			--: is(channel, formulas.ColorChannel)
			--: returns(Formula)
			local value = formulas.create_channel_value_formula(3, channel)
			if step.mixing_space == "sRGB" then return value end
			-- The mask is defined in sRGB, whatever the mixing space of the images is.
			return { discriminator = "if less", left = value, right = 0.0031308, value_if_less = formulas.create_product_formula({ value, 12.92 }), value_otherwise = formulas.create_sum_formula({ formulas.create_product_formula({ 1.055, { discriminator = "power", base = value, exponent = 1 / 2.4 } }), -0.055 }) }
		end
		share = formulas.create_product_formula({ share, formulas.create_channel_value_formula(3, "opacity"), formulas.create_sum_formula({ formulas.create_product_formula({ 0.2126, get_srgb_value("red") }), formulas.create_product_formula({ 0.7152, get_srgb_value("green") }), formulas.create_product_formula({ 0.0722, get_srgb_value("blue") }) }) })
	end
	return create_calculation({ bounds = step.bounds, mixing_space = step.mixing_space }, input_images, function(channel)
		local from, to = formulas.create_channel_value_formula(1, "opacity"), formulas.create_channel_value_formula(2, "opacity")
		if channel then from, to = formulas.create_product_formula({ from, formulas.create_channel_value_formula(1, channel) }), formulas.create_product_formula({ to, formulas.create_channel_value_formula(2, channel) }) end
		return formulas.create_sum_formula({ formulas.create_product_formula({ from, create_complement(share) }), formulas.create_product_formula({ to, share }) })
	end)
end

function M.calculation_from_overlay(step)
	--: is(step, rendering.OverlayStep)
	--: returns(rendering.CalculationStep)
	local blend_mode = step.blend_mode
	return create_calculation({ bounds = step.bounds, mixing_space = step.mixing_space }, { step.below, step.above }, function(channel)
		local opacity_below, opacity_above = formulas.create_channel_value_formula(1, "opacity"), formulas.create_channel_value_formula(2, "opacity")
		local below, above = opacity_below, opacity_above
		if channel then below, above = formulas.create_product_formula({ below, formulas.create_channel_value_formula(1, channel) }), formulas.create_product_formula({ above, formulas.create_channel_value_formula(2, channel) }) end
		if blend_mode == "normal" then return formulas.create_sum_formula({ above, formulas.create_product_formula({ below, create_complement(opacity_above) }) })
		elseif blend_mode == "add" then return formulas.create_sum_formula({ above, below })
		elseif blend_mode == "screen" or not channel then return { discriminator = "difference", minuend = formulas.create_sum_formula({ above, below }), subtrahend = formulas.create_product_formula({ above, below }) }
		else return formulas.create_sum_formula({ formulas.create_product_formula({ above, below }), formulas.create_product_formula({ above, create_complement(opacity_below) }), formulas.create_product_formula({ below, create_complement(opacity_above) }) }) end
	end)
end

return M
