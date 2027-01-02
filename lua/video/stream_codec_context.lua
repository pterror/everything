local ffmpeg = require("c.ffmpeg")

local M = {}

-- Returns a codec context that has a stream's codec parameters and isn't opened yet, and the codec to open it with. Raises an error if that
-- can't be done.
function M.create_codec_context_from_parameters(f, codec_parameters, check_ffmpeg_result)
	--: is(f, ffmpeg.Library); is(codec_parameters, ffmpeg.AVCodecParameters)
	--: is(check_ffmpeg_result, Function({ Optional(OneOf(Boolean, Number)), String, Optional(Number) }, {}))
	--: returns(ffmpeg.AVCodecContext, ffmpeg.AVCodec)
	local codec_id = f.AVCodecParameters_codec_id(codec_parameters)
	local codec = f.avcodec_find_decoder(codec_id)
	if not codec then error("the format " .. f.avcodec_get_name(codec_id) .. " isn't supported", 0) end
	local codec_context = f.avcodec_alloc_context3(codec)
	if not codec_context then error("there isn't enough memory", 0) end
	local has_succeeded, error_number = f.avcodec_parameters_to_context(codec_context, codec_parameters)
	check_ffmpeg_result(has_succeeded, "it can't be decoded", error_number)
	return codec_context, codec
end

return M
