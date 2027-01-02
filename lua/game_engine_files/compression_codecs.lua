-- The interfaces of the compressions in files of games. Files come from strangers, and a small one can decompress to a lot, so each function has a limit for that.
-- They raise an error for the user if the data is damaged or too large, and call pause() at least every few milliseconds.
local M = {}

-- Zlib streams (RFC 1950).
-- decompress_zlib_data(zlib_data, max_byte_count, pause, ignores_input_after_stream): ignores_input_after_stream: Other data can follow the stream.
-- decompress_zlib_data_beginning(zlib_data, byte_count): Returns at least byte_count bytes, or all if there are fewer. zlib_data: can be incomplete.
local ZlibDataCodec = {} --: is_interface(ZlibDataCodec)
function ZlibDataCodec.decompress_zlib_data_beginning(zlib_data, byte_count)
	--: is(zlib_data, String); is(byte_count, Number)
	--: returns(String)
end
function ZlibDataCodec.decompress_zlib_data(zlib_data, max_byte_count, pause, ignores_input_after_stream)
	--: is(zlib_data, String); is(max_byte_count, Number); is(pause, Function({}, {})); is(ignores_input_after_stream, Optional(Boolean))
	--: returns(String)
end
function ZlibDataCodec.compress_zlib_data(uncompressed_data, pause)
	--: is(uncompressed_data, String); is(pause, Function({}, {}))
	--: returns(String)
end

-- The compression of lz-string in its Base64 form. It compresses UTF-16 code units, which here are UTF-8, in which a surrogate without its other half is encoded
-- like other code points.
-- decompress_lz_string_base64_beginning(lz_string_base64, unit_count): Returns the first UTF-16 code units, or all if there are fewer. lz_string_base64: can be incomplete.
local LzStringBase64Codec = {} --: is_interface(LzStringBase64Codec)
function LzStringBase64Codec.decompress_lz_string_base64_beginning(lz_string_base64, unit_count)
	--: is(lz_string_base64, String); is(unit_count, Number)
	--: returns(String)
end
function LzStringBase64Codec.decompress_lz_string_base64(lz_string_base64, max_unit_count, pause)
	--: is(lz_string_base64, String); is(max_unit_count, Number); is(pause, Function({}, {}))
	--: returns(String)
end
function LzStringBase64Codec.compress_lz_string_base64(uncompressed_text, pause)
	--: is(uncompressed_text, String); is(pause, Function({}, {}))
	--: returns(String)
end

M.ZlibDataCodec, M.LzStringBase64Codec = ZlibDataCodec, LzStringBase64Codec

return M
