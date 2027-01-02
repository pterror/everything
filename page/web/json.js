// Replaces lua/web/json.lua in a page, with the browser's JSON parser and serializer. Unlike the Lua module, it accepts duplicate field
// names, of which the last one counts, and lone surrogates in every text.
/** @typedef {{ discriminator: "null" }} JsonNull */
/** @typedef {{ discriminator: "list", items: Json[] }} JsonArray */
/** @typedef {{ discriminator: "object", fields: Map<string, Json>, field_order?: string[] | undefined }} JsonObject */
/** @typedef {JsonNull | JsonArray | JsonObject} JsonTableValue */
/** @typedef {string | number | boolean | JsonTableValue} Json */

/** How many levels of lists and objects `parse` accepts by default, as in the Lua module. */
const MAX_DEPTH = 32;

/**
 * Converts a value from JSON.parse or Response.json(). Returns undefined if it is nested deeper than `max_depth`.
 * @param {unknown} value
 * @param {number} [max_depth]
 * @param {() => void} [on_nested_value] Called before each value.
 * @returns {Json | undefined}
 */
function convert_js_value(value, max_depth = MAX_DEPTH, on_nested_value = undefined) {
	on_nested_value?.();
	if (typeof value === "string" || typeof value === "number" || typeof value === "boolean") return value;
	if (typeof value !== "object" || value === null) return { discriminator: "null" };
	if (max_depth <= 0) return undefined;
	if (Array.isArray(value)) {
		/** @type {Json[]} */
		const items = [];
		for (const one of value) {
			const item = convert_js_value(one, max_depth - 1, on_nested_value);
			if (item === undefined) return undefined;
			items.push(item);
		}
		return { discriminator: "list", items };
	}
	/** @type {Map<string, Json>} */
	const fields = new Map();
	for (const [name, one] of Object.entries(value)) {
		const field = convert_js_value(one, max_depth - 1, on_nested_value);
		if (field === undefined) return undefined;
		fields.set(name, field);
	}
	return { discriminator: "object", fields };
}

/**
 * Converts a value from JSON.parse or Response.json(), without a limit for its depth.
 * @param {unknown} value
 * @returns {Json}
 */
export function json_value_from_js_value(value) {
	return convert_js_value(value, Infinity) ?? { discriminator: "null" };
}

/**
 * Parses a JSON text. Returns undefined and an error message on failure.
 * @param {string} text
 * @param {number} [max_depth] Replaces MAX_DEPTH.
 * @param {() => void} [on_nested_value] Called before each value.
 * @returns {[Json | undefined, string | undefined]}
 */
export function parse(text, max_depth, on_nested_value) {
	try {
		const value = convert_js_value(JSON.parse(text), max_depth ?? MAX_DEPTH, on_nested_value);
		return value === undefined ? [undefined, "too deep"] : [value, undefined];
	} catch (error) {
		return [undefined, String(error)];
	}
}
/** Same as parse, which already accepts lone surrogates. @param {string} text */
export const parse_surrogateescape = (text) => parse(text, undefined, undefined);

/**
 * Returns the text as a JSON string. Lone surrogates, which represent bytes that aren't valid UTF-8, are written as \u escapes.
 * @param {string} text
 */
export function serialize_surrogateescape_text(text) {
	return JSON.stringify(text);
}
export const serialize_text = serialize_surrogateescape_text;

/** @param {number} number */
export function serialize_number(number) {
	if (!Number.isFinite(number)) throw new Error("a number that JSON doesn't have");
	return JSON.stringify(number);
}

/**
 * @param {Json} value
 * @returns {string}
 */
export function serialize(value) {
	if (typeof value === "number") return serialize_number(value);
	if (typeof value !== "object") return JSON.stringify(value);
	if (value.discriminator === "null") return "null";
	if (value.discriminator === "list") return `[${value.items.map(serialize).join(",")}]`;
	const names = [...value.fields.keys()].sort();
	return `{${names.map((name) => `${serialize_surrogateescape_text(name)}:${serialize(value.fields.get(name) ?? { discriminator: "null" })}`).join(",")}}`;
}
export const serialize_surrogateescape = serialize;

/** @param {string} text */
export function is_utf8(text) {
	return text.isWellFormed();
}
