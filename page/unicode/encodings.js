// Decodes and encodes texts in other encodings than UTF-8. In a page, this replaces lua/unicode/encodings.lua, which describes how invalid
// bytes are represented. The tables are made with the browser's TextDecoder. Bytes are Uint8Arrays here.
import { create_encoding_guesser } from "./encoding_detection.js";
import * as lists from "./encoding_lists.js";

/**
 * code_by_character: For characters that have several codes, the one that this text uses. invalid_code_unit_count: The number of invalid
 * bytes, or code units in UTF-16.
 * @typedef {{ encoding_id: string, code_by_character: Map<string, number>, invalid_code_unit_count: number }} EncodingInfo
 */
/**
 * The characters of an encoding. A code is a number: one byte, or the first byte * 256 + the second. written_code_by_character: The code
 * that is written if the text doesn't use another one. characters_with_other_codes: Characters that have more than one code, or one that is
 * only read.
 * @typedef {{ character_by_code: Map<number, string>, written_code_by_character: Map<string, number>, characters_with_other_codes: Set<string> }} CharacterCodes
 */

export const encoding_list = lists.encoding_list;
/** @param {string} encoding_id */
export const get_encoding_label = (encoding_id) => encoding_list.find((encoding) => encoding.id === encoding_id)?.label ?? encoding_id;
/** @param {string} encoding_id @returns {EncodingInfo} */
export const create_encoding_info = (encoding_id) => ({ encoding_id, code_by_character: new Map(), invalid_code_unit_count: 0 });

const INVALID_BYTE_BASE = 0xf700, LONE_SURROGATE_BASE = 0x100000, SINGLE_BYTE_BASE = 0x10e000, REPLACEMENT_CHARACTER = "\ufffd";
/** @param {number} byte */
const character_from_invalid_byte = (byte) => String.fromCharCode(INVALID_BYTE_BASE + byte);
/** @param {string} character */
const represents_invalid_byte = (character) => character >= "\uf780" && character <= "\uf7ff" && character.length === 1;

/** @param {string} encoding_id */
const is_utf16 = (encoding_id) => encoding_id === "utf-16le" || encoding_id === "utf-16be";
const MULTIBYTE_ENCODING_IDS = new Set(["shift_jis", "euc-jp", "gb18030", "big5", "euc-kr"]);

/** @type {Map<string, CharacterCodes>} */
const codes_by_encoding_id = new Map();
/** @param {string} encoding_id */
function get_character_codes(encoding_id) {
	const loaded_codes = codes_by_encoding_id.get(encoding_id);
	if (loaded_codes) return loaded_codes;
	/** @type {CharacterCodes} */
	const codes = { character_by_code: new Map(), written_code_by_character: new Map(), characters_with_other_codes: new Set() };
	const { character_by_code, written_code_by_character, characters_with_other_codes } = codes;
	codes_by_encoding_id.set(encoding_id, codes);
	const decoder = new TextDecoder(encoding_id);
	/** @param {number} code @param {string} character @param {{ is_only_read: boolean, replaces_written_code: boolean }} options */
	const add = (code, character, { is_only_read, replaces_written_code }) => {
		if (character === REPLACEMENT_CHARACTER || represents_invalid_byte(character) || [...character].length !== 1) return;
		character_by_code.set(code, character);
		if (is_only_read || written_code_by_character.has(character)) characters_with_other_codes.add(character);
		if (!is_only_read && (!written_code_by_character.has(character) || replaces_written_code)) written_code_by_character.set(character, code);
	};
	/** @param {number} byte */
	const add_byte = (byte) => add(byte, decoder.decode(Uint8Array.of(byte)), { is_only_read: false, replaces_written_code: false });
	if (!MULTIBYTE_ENCODING_IDS.has(encoding_id)) {
		for (let byte = 128; byte < 256; byte++) add_byte(byte);
		return codes;
	}
	if (encoding_id === "shift_jis") for (let byte = 0xa1; byte <= 0xdf; byte++) add_byte(byte);
	/** @type {number[]} */
	const two_byte_codes = [];
	/** @type {number[]} */
	const bytes = [];
	for (let lead = 0x81; lead <= 0xfe; lead++) for (let trail = 0x40; trail <= 0xfe; trail++) {
		two_byte_codes.push(lead * 256 + trail);
		// A line feed is never the second byte of a code, so each result is on its own line.
		bytes.push(lead, trail, 10);
	}
	decoder.decode(Uint8Array.from(bytes)).split("\n").forEach((character, index) => {
		const code = two_byte_codes[index], lead = (code ?? 0) >> 8;
		if (code === undefined || encoding_id === "shift_jis" && lead >= 0xa1 && lead <= 0xdf) return;
		// The standard specifies which of several codes is written: https://encoding.spec.whatwg.org/#index-big5-pointer and
		// #index-shift_jis-pointer
		add(code, character, {
			is_only_read: encoding_id === "big5" && lead < 0xa1 || encoding_id === "shift_jis" && (lead === 0xed || lead === 0xee),
			replaces_written_code: encoding_id === "big5" && "═╞╡╪十卅".includes(character),
		});
	});
	return codes;
}

/**
 * Pointers of the four-byte codes of GB 18030 (https://encoding.spec.whatwg.org/#gb18030-index). Those below GB18030_BMP_POINTER_COUNT are
 * looked up in a table. GB18030_SUPPLEMENTARY_POINTER is the pointer of U+10000. From there on, pointers and code points are consecutive.
 */
const GB18030_BMP_POINTER_COUNT = 39420, GB18030_SUPPLEMENTARY_POINTER = 189000;
/** @param {number} pointer */
const four_byte_code_from_pointer = (pointer) => [0x81 + Math.floor(pointer / 12600), 0x30 + Math.floor(pointer / 1260) % 10, 0x81 + Math.floor(pointer / 10) % 126, 0x30 + pointer % 10];
/** @type {{ character_by_pointer: string[], pointer_by_character: Map<string, number> } | undefined} */
let loaded_four_byte_codes;
function get_four_byte_codes() {
	if (loaded_four_byte_codes) return loaded_four_byte_codes;
	const bytes = new Uint8Array(GB18030_BMP_POINTER_COUNT * 5).fill(10), pointer_by_character = new Map();
	for (let pointer = 0; pointer < GB18030_BMP_POINTER_COUNT; pointer++) bytes.set(four_byte_code_from_pointer(pointer), pointer * 5);
	const character_by_pointer = new TextDecoder("gb18030").decode(bytes).split("\n"), two_byte_codes = get_character_codes("gb18030").written_code_by_character;
	character_by_pointer.forEach((character, pointer) => {
		if (character === REPLACEMENT_CHARACTER || represents_invalid_byte(character) || two_byte_codes.has(character) || [...character].length !== 1) character_by_pointer[pointer] = "";
		else if (!pointer_by_character.has(character)) pointer_by_character.set(character, pointer);
	});
	return loaded_four_byte_codes = { character_by_pointer, pointer_by_character };
}

/** @param {Uint8Array} bytes @param {EncodingInfo} encoding_info */
function decode_character_codes(bytes, encoding_info) {
	const { encoding_id, code_by_character } = encoding_info, { character_by_code, characters_with_other_codes } = get_character_codes(encoding_id);
	const is_multibyte = MULTIBYTE_ENCODING_IDS.has(encoding_id), ascii_decoder = new TextDecoder();
	/** @type {string[]} */
	const parts = [];
	let index = 0;
	while (index < bytes.length) {
		const first_byte = bytes[index] ?? 0;
		if (first_byte < 128) {
			let end_index = index + 1;
			while (end_index < bytes.length && (bytes[end_index] ?? 0) < 128) end_index++;
			parts.push(ascii_decoder.decode(bytes.subarray(index, end_index)));
			index = end_index;
			continue;
		}
		const [, second_byte = 0, third_byte = 0, fourth_byte = 0] = bytes.subarray(index, index + 4);
		const is_digit = (/** @type {number} */ byte) => byte >= 0x30 && byte <= 0x39;
		/** @type {string | undefined} */
		let character, code_length = 2;
		if (!is_multibyte || encoding_id === "shift_jis" && first_byte >= 0xa1 && first_byte <= 0xdf) [code_length, character] = [1, character_by_code.get(first_byte)];
		else if (encoding_id === "gb18030" && is_digit(second_byte) && third_byte >= 0x81 && third_byte <= 0xfe && is_digit(fourth_byte)) {
			code_length = 4;
			const pointer = (((first_byte - 0x81) * 10 + second_byte - 0x30) * 126 + third_byte - 0x81) * 10 + fourth_byte - 0x30;
			const code_point = 0x10000 + pointer - GB18030_SUPPLEMENTARY_POINTER;
			character = pointer < GB18030_SUPPLEMENTARY_POINTER ? get_four_byte_codes().character_by_pointer[pointer] : code_point <= 0x10ffff ? String.fromCodePoint(code_point) : undefined;
		} else {
			const code = first_byte * 256 + second_byte;
			character = character_by_code.get(code);
			if (character && characters_with_other_codes.has(character)) {
				const used_code = code_by_character.get(character);
				if (used_code === undefined) code_by_character.set(character, code);
				// The text has already used another code for this character, and only one can be written. Treat it as invalid.
				else if (used_code !== code) character = undefined;
			}
		}
		if (!character) {
			encoding_info.invalid_code_unit_count++;
			[code_length, character] = [1, character_from_invalid_byte(first_byte)];
		}
		parts.push(character);
		index += code_length;
	}
	return parts.join("");
}

/** @param {Uint8Array} bytes @param {EncodingInfo} encoding_info */
function decode_utf16(bytes, encoding_info) {
	const code_unit_count = bytes.length >> 1, view = new DataView(bytes.buffer, bytes.byteOffset), is_little_endian = encoding_info.encoding_id === "utf-16le", parts = [];
	for (let start_index = 0; start_index < code_unit_count; start_index += 8192) {
		const code_units = Array.from({ length: Math.min(8192, code_unit_count - start_index) }, (_, index) => view.getUint16(2 * (start_index + index), is_little_endian));
		parts.push(String.fromCharCode(...code_units));
	}
	const text = parts.join("").replace(/[\ud800-\udfff]|[\u{10d800}-\u{10e0ff}]/gu, (invalid_text) => {
		encoding_info.invalid_code_unit_count += invalid_text.length;
		return invalid_text.split("").map((surrogate) => String.fromCodePoint(LONE_SURROGATE_BASE + surrogate.charCodeAt(0))).join("");
	});
	if (bytes.length % 2 === 0) return text;
	encoding_info.invalid_code_unit_count++;
	return text + String.fromCodePoint(SINGLE_BYTE_BASE + (bytes.at(-1) ?? 0));
}

/**
 * Decodes bytes in any encoding except UTF-8, see decode_utf8_reversibly. Returns the text, and what encode_text needs to restore the same
 * bytes.
 * @param {Uint8Array} bytes
 * @param {string} encoding_id
 * @returns {[string, EncodingInfo]}
 */
export function decode_reversibly(bytes, encoding_id) {
	const encoding_info = create_encoding_info(encoding_id);
	return [is_utf16(encoding_id) ? decode_utf16(bytes, encoding_info) : decode_character_codes(bytes, encoding_info), encoding_info];
}

/**
 * Encodes a text in any encoding except UTF-8, see encode_utf8. Returns the bytes, or undefined and the first character that the encoding
 * doesn't have.
 * @param {string} text
 * @param {EncodingInfo} encoding_info
 * @returns {[Uint8Array | undefined, string | undefined]}
 */
export function encode_text(text, encoding_info) {
	const { encoding_id, code_by_character } = encoding_info;
	if (is_utf16(encoding_id)) {
		// The character for a single byte can only be encoded at the end.
		const single_byte_character = /[\u{10e000}-\u{10e0ff}]$/u.exec(text)?.[0], text_before = single_byte_character ? text.slice(0, -2) : text;
		const unencodable_character = /[\u{10e000}-\u{10e0ff}]/u.exec(text_before)?.[0];
		if (unencodable_character) return [undefined, unencodable_character];
		const code_units = text_before.replace(/[\u{10d800}-\u{10dfff}]/gu, (character) => String.fromCharCode((character.codePointAt(0) ?? 0) - LONE_SURROGATE_BASE));
		const bytes = new Uint8Array(2 * code_units.length + (single_byte_character ? 1 : 0)), view = new DataView(bytes.buffer);
		for (let index = 0; index < code_units.length; index++) view.setUint16(2 * index, code_units.charCodeAt(index), encoding_id === "utf-16le");
		if (single_byte_character) bytes[bytes.length - 1] = (single_byte_character.codePointAt(0) ?? 0) - SINGLE_BYTE_BASE;
		return [bytes, undefined];
	}
	/** @type {number[]} */
	const bytes = [];
	const { written_code_by_character } = get_character_codes(encoding_id);
	for (const character of text) {
		const code_point = character.codePointAt(0) ?? 0;
		const code = code_point < 128 ? code_point : code_by_character.get(character) ?? written_code_by_character.get(character) ?? (represents_invalid_byte(character) ? code_point - INVALID_BYTE_BASE : undefined);
		if (code === undefined) {
			const pointer = encoding_id !== "gb18030" ? undefined : code_point >= 0x10000 ? GB18030_SUPPLEMENTARY_POINTER + code_point - 0x10000 : get_four_byte_codes().pointer_by_character.get(character);
			if (pointer === undefined) return [undefined, character];
			bytes.push(...four_byte_code_from_pointer(pointer));
		} else if (code > 255) bytes.push(code >> 8, code & 255);
		else bytes.push(code);
	}
	return [Uint8Array.from(bytes), undefined];
}

/**
 * Replaces the lone surrogates that represent invalid bytes in UTF-8 (page/web/bytes.js) with U+F780 to U+F7FF, as in other encodings.
 * @param {string} bytes
 * @returns {[string, EncodingInfo]}
 */
export function decode_utf8_reversibly(bytes) {
	const encoding_info = create_encoding_info("utf-8"), encoder = new TextEncoder();
	const text = bytes.replace(/[\udc80-\udcff]|[\uf780-\uf7ff]/gu, (character) => {
		const code_unit = character.charCodeAt(0), invalid_bytes = code_unit < 0xe000 ? [code_unit - 0xdc00] : [...encoder.encode(character)];
		encoding_info.invalid_code_unit_count += invalid_bytes.length;
		return invalid_bytes.map(character_from_invalid_byte).join("");
	});
	return [text, encoding_info];
}
/** Inverse of decode_utf8_reversibly. @param {string} text */
export const encode_utf8 = (text) => text.replace(/[\uf780-\uf7ff]/g, (character) => String.fromCharCode(character.charCodeAt(0) - INVALID_BYTE_BASE + 0xdc00));

export const guess_encoding = create_encoding_guesser((bytes, encoding_id) => decode_reversibly(bytes, encoding_id)[0], (encoding_id, code) => get_character_codes(encoding_id).character_by_code.has(code));
