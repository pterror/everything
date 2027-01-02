// Lua functions and operators that JavaScript lacks, for the output of lua/annotated_lua/javascript.

/**
 * Calls a function. Returns true and its result, or false and the error message.
 * @template T
 * @param {() => T} f
 * @returns {[true, T] | [false, string]}
 */
export function pcall(f) {
	try {
		return [true, f()];
	} catch (error) {
		return [false, error instanceof Error ? error.message : String(error)];
	}
}

/**
 * Throws an error. `throw` itself can't be used in an expression.
 * @param {string} why
 * @returns {never}
 */
export function fail(why) {
	throw new Error(why);
}

/**
 * Returns the value if it is an instance of the class.
 * @template T
 * @param {unknown} value
 * @param {new (...args: any) => T} Class
 * @returns {T | undefined}
 */
export const instance = (value, Class) => value instanceof Class ? value : undefined;

/**
 * Sets an element of a typed array.
 * @param {{ [index: number]: number }} array
 * @param {number} index Starts at 0.
 * @param {number} value
 */
export function put(array, index, value) {
	array[index] = value;
}

/**
 * Converts a value to text like `..` and tostring in LuaJIT: numbers have 14 significant digits, and halves are rounded to the even digit.
 * @param {string | number | boolean | undefined} value
 */
export function text(value) {
	if (value === undefined) return "nil";
	if (typeof value !== "number") return String(value);
	if (value !== value) return "nan";
	if (value === 0) return Object.is(value, 0) ? "0" : "-0";
	if (Math.abs(value) === Infinity) return value > 0 ? "inf" : "-inf";
	if (Number.isInteger(value) && Math.abs(value) < 1e14) return String(value);
	// toExponential rounds halves up. 100 digits are enough to tell a half from other numbers.
	const half = /^(-?\d\.\d{12}[02468])50*(e.*)$/.exec(value.toExponential(99));
	const rounded = half ? `${half[1]}${half[2]}` : value.toExponential(13);
	const at = rounded.indexOf("e"), power = Number(rounded.slice(at + 1));
	if (power >= -4 && power < 14) return without_zeros(Number(rounded).toFixed(13 - power));
	return `${without_zeros(rounded.slice(0, at))}e${power < 0 ? "-" : "+"}${String(Math.abs(power)).padStart(2, "0")}`;
}
/** @param {string} digits */
function without_zeros(digits) {
	return digits.includes(".") ? digits.replace(/\.?0+$/, "") : digits;
}

/**
 * Returns the remainder with the sign of b; `%` has the sign of a. Uses LuaJIT's formula, for the same rounding errors.
 * @param {number} a
 * @param {number} b
 */
export function mod(a, b) {
	return a - Math.floor(a / b) * b;
}

/**
 * Returns a comparison function for Array.sort.
 * @template T
 * @param {(a: T, b: T) => boolean} before Returns whether a comes before b.
 * @returns {(a: T, b: T) => number}
 */
export function by(before) {
	return (a, b) => (before(a, b) ? -1 : before(b, a) ? 1 : 0);
}

/**
 * Compares by code point, which is also the order of the UTF-8 bytes. `<` compares UTF-16 code units, which puts U+1F600 before U+FF01.
 * @param {string} a
 * @param {string} b
 */
export function compare(a, b) {
	const length = Math.min(a.length, b.length);
	for (let i = 0; i < length; i++) {
		const x = a.charCodeAt(i), y = b.charCodeAt(i);
		if (x !== y) {
			const is_half = x >= 0xd800 && x < 0xe000;
			return is_half === (y >= 0xd800 && y < 0xe000) ? x - y : is_half ? 1 : -1;
		}
	}
	return a.length - b.length;
}

/**
 * Removes an item from the list and returns it. Returns undefined if the index is negative or past the end.
 * @template T
 * @param {T[]} list
 * @param {number} index
 */
export function take_out(list, index) {
	return index < 0 ? undefined : list.splice(index, 1)[0];
}

/**
 * Whether Lua takes the value for true: it is neither nil nor false.
 * @template T
 * @param {T} value
 * @returns {value is Exclude<T, undefined | null | false>}
 */
export function is_truthy_in_lua(value) {
	return value !== undefined && value !== null && value !== false;
}
