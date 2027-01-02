-- Decodes the bytes of texts in RTF files, whose encoding is that of the font or of the whole document (RTF 1.9.1, "Character Set" and
-- "Font Table").
local encodings = require("unicode.encodings")

local M = {}

M.SYMBOL_CODE_PAGE = 42

-- By the code page identifiers of Windows. Korean Johab (1361) and EBCDIC aren't supported.
local ENCODING_ID_BY_CODE_PAGE = {
	[866] = "ibm866", [874] = "windows-874", [932] = "shift_jis", [936] = "gb18030", [949] = "euc-kr", [950] = "big5", [1250] = "windows-1250", [1251] = "windows-1251", [1252] = "windows-1252", [1253] = "windows-1253",
	[1254] = "windows-1254", [1255] = "windows-1255", [1256] = "windows-1256", [1257] = "windows-1257", [1258] = "windows-1258", [10000] = "macintosh", [10001] = "shift_jis", [10002] = "big5", [10003] = "euc-kr",
	[10007] = "x-mac-cyrillic", [10008] = "gb18030", [20866] = "koi8-r", [21866] = "koi8-u", [28591] = "windows-1252", [28592] = "iso-8859-2", [28595] = "iso-8859-5", [28597] = "iso-8859-7", [28605] = "iso-8859-15",
	[51932] = "euc-jp", [51949] = "euc-kr", [54936] = "gb18030", [65001] = "utf-8",
} --: is(ENCODING_ID_BY_CODE_PAGE, Map(Number, String))

local CODE_PAGE_BY_FONT_CHARSET = {
	[0] = 1252, [2] = M.SYMBOL_CODE_PAGE, [77] = 10000, [78] = 10001, [79] = 10003, [80] = 10008, [81] = 10002, [89] = 10007, [128] = 932, [129] = 949, [130] = 1361, [134] = 936, [136] = 950, [161] = 1253, [162] = 1254,
	[163] = 1258, [177] = 1255, [178] = 1256, [186] = 1257, [204] = 1251, [222] = 874, [238] = 1250, [254] = 437, [255] = 850,
} --: is(CODE_PAGE_BY_FONT_CHARSET, Map(Number, Number))

-- The characters from 0x80 to 0xFF, which the encodings for the web don't include.
local DOS_CHARACTERS = {
	[437] = "ÇüéâäàåçêëèïîìÄÅÉæÆôöòûùÿÖÜ¢£¥₧ƒáíóúñÑªº¿⌐¬½¼¡«»░▒▓│┤╡╢╖╕╣║╗╝╜╛┐└┴┬├─┼╞╟╚╔╩╦╠═╬╧╨╤╥╙╘╒╓╫╪┘┌█▄▌▐▀αßΓπΣσµτΦΘΩδ∞φε∩≡±≥≤⌠⌡÷≈°∙·√ⁿ²■\u{A0}",
	[850] = "ÇüéâäàåçêëèïîìÄÅÉæÆôöòûùÿÖÜø£Ø×ƒáíóúñÑªº¿®¬½¼¡«»░▒▓│┤ÁÂÀ©╣║╗╝¢¥┐└┴┬├─┼ãÃ╚╔╩╦╠═╬¤ðÐÊËÈıÍÎÏ┘┌█▄¦Ì▀ÓßÔÒõÕµþÞÚÛÙýÝ¯´\u{AD}±‗¾¶§÷¸°¨·¹³²■\u{A0}",
} --: is(DOS_CHARACTERS, Map(Number, String))

-- The Symbol font, by https://www.unicode.org/Public/MAPPINGS/VENDORS/ADOBE/symbol.txt. "\u{FFFD}" is a code without a character in Unicode.
local SYMBOL_CHARACTERS_FROM_0X20 = " !∀#∃%&∋()∗+,−./0123456789:;<=>?≅ΑΒΧΔΕΦΓΗΙϑΚΛΜΝΟΠΘΡΣΤΥςΩΞΨΖ[∴]⊥_\u{FFFD}αβχδεφγηιϕκλμνοπθρστυϖωξψζ{|}∼"
local SYMBOL_CHARACTERS_FROM_0XA0 = "€ϒ′≤⁄∞ƒ♣♦♥♠↔←↑→↓°±″≥×∝∂•÷≠≡≈…⏐⎯↵ℵℑℜ℘⊗⊕∅∩∪⊃⊇⊄⊂⊆∈∉∠∇®©™∏√⋅¬∧∨⇔⇐⇑⇒⇓◊〈®©™∑⎛⎜⎝⎡⎢⎣⎧⎨⎩⎪\u{FFFD}〉∫⌠⎮⌡⎞⎟⎠⎤⎥⎦⎫⎬⎭"

local function add_characters(character_by_byte, first_byte, characters)
	--: is(character_by_byte, Map(String, String)); is(first_byte, Number); is(characters, String)
	--: returns()
	local byte_value = first_byte
	for character in characters:gmatch("[^\128-\191][\128-\191]*") do
		character_by_byte[string.char(byte_value)] = character
		byte_value = byte_value + 1
	end
end
local character_by_byte_by_code_page = {} --: is(character_by_byte_by_code_page, Map(Number, Map(String, String)))
for code_page, characters in pairs(DOS_CHARACTERS) do
	local character_by_byte = {} --: is(character_by_byte, Map(String, String))
	add_characters(character_by_byte, 0x80, characters)
	character_by_byte_by_code_page[code_page] = character_by_byte
end
local symbol_character_by_byte = {} --: is(symbol_character_by_byte, Map(String, String))
add_characters(symbol_character_by_byte, 0x20, SYMBOL_CHARACTERS_FROM_0X20)
add_characters(symbol_character_by_byte, 0xA0, SYMBOL_CHARACTERS_FROM_0XA0)
character_by_byte_by_code_page[M.SYMBOL_CODE_PAGE] = symbol_character_by_byte

-- Returns nil for the default charset and for unknown ones.
function M.find_code_page_by_font_charset(font_charset)
	--: is(font_charset, Number)
	--: returns(Optional(Number))
	return CODE_PAGE_BY_FONT_CHARSET[font_charset]
end

function M.is_code_page_supported(code_page)
	--: is(code_page, Number)
	--: returns(Boolean)
	return ENCODING_ID_BY_CODE_PAGE[code_page] ~= nil or character_by_byte_by_code_page[code_page] ~= nil
end

-- Returns the text in UTF-8, and whether all bytes were valid. Invalid bytes become U+FFFD. An unsupported code page is read as
-- Windows-1252.
function M.decode_rtf_bytes(bytes, code_page)
	--: is(bytes, String); is(code_page, Number)
	--: returns(String, Boolean)
	local character_by_byte = character_by_byte_by_code_page[code_page]
	if character_by_byte then
		if code_page == M.SYMBOL_CODE_PAGE then return (bytes:gsub("[\32-\255]", character_by_byte)), true end
		return (bytes:gsub("[\128-\255]", character_by_byte)), true
	end
	if not bytes:find("[\128-\255]") then return bytes, true end
	local text, encoding_info = encodings.decode_reversibly(bytes, ENCODING_ID_BY_CODE_PAGE[code_page] or "windows-1252")
	if encoding_info.invalid_code_unit_count == 0 then return text, true end
	-- unicode.encodings represents invalid bytes by U+F780 to U+F7FF.
	return (text:gsub("\239[\158\159][\128-\191]", "\u{FFFD}")), false
end

return M
