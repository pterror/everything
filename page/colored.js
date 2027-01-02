// Syntax highlighting with the CSS Custom Highlight API, which colors ranges of text without changing the elements. It doesn't work inside
// text areas. So a `pre` with the same text covers the text area and is colored instead, and the text of the text area is transparent. The
// `pre` is hidden from the pointer and from screen readers, and the text area keeps its caret, selection and undo. In browsers without the
// API, the text isn't colored.
import * as code_colors from "./ui/code_colors.js";
import { foreign_elements } from "./browser_client/dom_update.js";
/** @typedef {import("./writing/syntax_highlighter.js").HighlightedRange} HighlightedRange */
/** @typedef {import("./writing/syntax_highlighter.js").HighlightingSession} HighlightingSession */

/** Longer texts (UTF-16 code units) aren't colored, because each request sends the whole text. */
const LONGEST = 2 ** 18;
/** Delay between an edit and the request for its colors (ms). */
const RESTS_MS = 200;

/** Also contains the ::highlight rules, so a shadow tree with colored text has to adopt it. */
export const SHEET = new CSSStyleSheet();
SHEET.replaceSync(`
.colored_text {
	position: absolute;
	box-sizing: border-box;
	margin: 0;
	border-style: solid;
	border-color: transparent;
	overflow: hidden;
	white-space: pre-wrap;
	overflow-wrap: break-word;
	pointer-events: none;
	user-select: none;
}
textarea[data-colored], textarea[data-colored]::selection { color: transparent; }
/* As in ui/style_sheet_css.lua, whose rule takes currentcolor, which is transparent here. */
textarea[data-colored]::selection { background: var(--chosen-text, color-mix(in srgb, var(--ink) 25%, transparent)); }
textarea[data-colored] { caret-color: var(--ink); }
/* The colors of the system are the user's choice. */
@media (forced-colors: active) {
	.colored_text { display: none; }
	textarea[data-colored], textarea[data-colored]::selection { color: revert; }
}
`);
document.adoptedStyleSheets.push(SHEET);
/** The properties that decide where lines break. */
const SAME = /** @type {const} */ (["font", "letterSpacing", "wordSpacing", "lineHeight", "tabSize", "padding", "borderWidth", "direction", "unicodeBidi", "textAlign", "wordBreak", "whiteSpace"]);

/** By color, for all texts of the page. @type {Map<number, Highlight>} */
const highlights = new Map();
/** @param {number} color 0xAARRGGBB */
function highlight_of(color) {
	const known = highlights.get(color);
	if (known) return known;
	const made = new Highlight(), hex = (color % 2 ** 24).toString(16).padStart(6, "0");
	highlights.set(color, made);
	SHEET.insertRule(`::highlight(code-${hex}) { color: #${hex}; }`);
	CSS.highlights.set(`code-${hex}`, made);
	return made;
}

/**
 * Returns the color for a name such as "function.call", which falls back to "function".
 * @param {Map<string, number>} colors
 * @param {string} name
 */
function color_of(colors, name) {
	for (let one = name; one; one = one.slice(0, Math.max(0, one.lastIndexOf(".")))) {
		const color = colors.get(one);
		if (color !== undefined) return color;
	}
	return undefined;
}

/**
 * Inserts an element after a field, if it isn't there yet. Other overlays of the field may be between them. An element that is already
 * there isn't moved, because that would reset the ranges in its text.
 * @param {HTMLTextAreaElement} node
 * @param {HTMLElement} over
 */
export function put_behind(node, over) {
	let one = node.nextElementSibling;
	while (one && one !== over && foreign_elements.get(one)) one = one.nextElementSibling;
	if (one !== over) node.after(over);
}

/**
 * Marks an element as one that doesn't come from the page's description, so that lua/browser_client/dom_update.lua ignores it.
 * @param {HTMLElement} over
 */
export function keep_as_guest(over) {
	foreign_elements.set(over, true);
}

/**
 * Gives an element the size, position and text properties of a field, so that the same text is in the same place. Excludes the scroll bar.
 * The element must be a sibling of the field.
 * @param {HTMLTextAreaElement} node
 * @param {HTMLElement} over
 */
export function lay_over(node, over) {
	const style = getComputedStyle(node);
	for (const name of SAME) if (over.style[name] !== style[name]) over.style[name] = style[name];
	const wide = parseFloat(style.borderLeftWidth) + parseFloat(style.borderRightWidth), high = parseFloat(style.borderTopWidth) + parseFloat(style.borderBottomWidth);
	Object.assign(over.style, { left: `${node.offsetLeft}px`, top: `${node.offsetTop}px`, width: `${node.clientWidth + wide}px`, height: `${node.clientHeight + high}px` });
}

/**
 * Returns a function that converts a UTF-8 byte offset to a UTF-16 position. The offsets of successive calls must not decrease.
 * @param {string} text
 */
export function places_in(text) {
	let at = 0, bytes = 0;
	return (/** @type {number} */ byte) => {
		while (bytes < byte && at < text.length) {
			const code = text.codePointAt(at) ?? 0;
			bytes += code < 0x80 ? 1 : code < 0x800 ? 2 : code < 0x10000 ? 3 : 4;
			at += code < 0x10000 ? 1 : 2;
		}
		return at;
	};
}

/** Requests and draws the colors of one text. */
class Coloring {
	#session;
	#text = document.createTextNode("");
	#ink = "";
	#is_closed = false;
	/** @type {HighlightedRange[] | undefined} */
	#highlighted;
	/** @type {{ highlight: Highlight, range: Range }[]} */
	#ranges = [];
	/** @type {ReturnType<typeof setTimeout> | undefined} */
	#timer;

	/** @param {HighlightingSession} session */
	constructor(session) {
		this.#session = session;
	}

	/** @param {HighlightingSession} session */
	is_of(session) {
		return this.#session === session;
	}

	/**
	 * Sets the text node to color, and the color of its ordinary text. Requests the colors if the node is a new one.
	 * @param {Text} text
	 * @param {string} ink
	 */
	show(text, ink) {
		if (text !== this.#text) {
			this.#text = text;
			this.#highlighted = undefined;
			this.#clear();
			this.#ask();
		}
		if (ink === this.#ink) return;
		this.#ink = ink;
		this.#draw();
	}

	/** Must be called after an edit. Requests the colors again after a delay. Until they arrive, the ranges keep their colors. */
	changed() {
		this.#highlighted = undefined;
		clearTimeout(this.#timer);
		this.#timer = setTimeout(() => this.#ask(), RESTS_MS);
	}

	close() {
		// The session belongs to its field, which can be shown again, so it isn't closed here.
		this.#is_closed = true;
		clearTimeout(this.#timer);
		this.#clear();
	}

	#ask() {
		const text = this.#text.data;
		this.#session.request_highlights(0, Number.MAX_SAFE_INTEGER, (ranges) => {
			if (this.#is_closed || text !== this.#text.data) return;
			this.#highlighted = ranges;
			this.#draw();
		});
	}

	#clear() {
		for (const { highlight, range } of this.#ranges) highlight.delete(range);
		this.#ranges = [];
	}

	#draw() {
		const highlighted = this.#highlighted;
		if (!highlighted || !this.#ink) return;
		this.#clear();
		const [red = 0, green = 0, blue = 0] = (this.#ink.match(/\d+/g) ?? []).map(Number);
		const by_name = code_colors.get_syntax_colors(0xff000000 + red * 65536 + green * 256 + blue), place = places_in(this.#text.data);
		for (const { start_byte, end_byte, highlight_name } of highlighted) {
			const from = place(start_byte), to = place(end_byte), color = color_of(by_name, highlight_name);
			if (color === undefined) continue;
			const range = document.createRange(), highlight = highlight_of(color);
			range.setStart(this.#text, from);
			range.setEnd(this.#text, to);
			highlight.add(range);
			this.#ranges.push({ highlight, range });
		}
	}
}

class ColoredField {
	#node;
	#coloring;
	#over = document.createElement("pre");
	#text = document.createTextNode("");
	#sizes = new ResizeObserver(() => this.#place());
	#scrolled = () => this.#follow();

	/** @param {HTMLTextAreaElement} node @param {HighlightingSession} colored */
	constructor(node, colored) {
		this.#node = node;
		this.#coloring = new Coloring(colored);
		this.#over.className = "colored_text";
		this.#over.ariaHidden = "true";
		this.#over.inert = true;
		// A `pre` doesn't show an empty line after a line break at the end, but a field does. The zero-width space adds it.
		this.#over.append(this.#text, "\u200b");
		keep_as_guest(this.#over);
		node.addEventListener("scroll", this.#scrolled, { passive: true });
		this.#sizes.observe(node);
		this.#text.data = node.value;
	}

	/** @param {HighlightingSession} colored */
	is_of(colored) {
		return this.#coloring.is_of(colored);
	}

	update() {
		const node = this.#node, { value } = node, before = this.#text.data;
		put_behind(node, this.#over);
		if (value !== before) {
			let from = 0, same = 0;
			const most = Math.min(value.length, before.length);
			while (from < most && value[from] === before[from]) from++;
			while (same < most - from && value[value.length - 1 - same] === before[before.length - 1 - same]) same++;
			// Only replace the part that differs, so that the browser moves the colored ranges along.
			this.#text.replaceData(from, before.length - from - same, value.slice(from, value.length - same));
			this.#coloring.changed();
		}
		this.#place();
	}

	close() {
		this.#coloring.close();
		this.#sizes.disconnect();
		this.#over.remove();
		this.#node.removeEventListener("scroll", this.#scrolled);
		delete this.#node.dataset["colored"];
	}

	#place() {
		const node = this.#node, over = this.#over;
		if (!node.isConnected) return;
		delete node.dataset["colored"];
		const ink = getComputedStyle(node).color;
		lay_over(node, over);
		over.style.color = ink;
		node.style.setProperty("--ink", ink);
		node.dataset["colored"] = "";
		this.#follow();
		this.#coloring.show(this.#text, ink);
	}

	#follow() {
		this.#over.scrollTop = this.#node.scrollTop;
		this.#over.scrollLeft = this.#node.scrollLeft;
	}
}

/** A colored text outside of a text area. */
class ColoredText {
	#node;
	#coloring;

	/** @param {HTMLElement} node @param {HighlightingSession} colored */
	constructor(node, colored) {
		this.#node = node;
		this.#coloring = new Coloring(colored);
	}

	/** @param {HighlightingSession} colored */
	is_of(colored) {
		return this.#coloring.is_of(colored);
	}

	update() {
		// lua/browser_client/dom_update.lua sets textContent, so another text has another node.
		const text = this.#node.firstChild;
		if (text instanceof Text) this.#coloring.show(text, getComputedStyle(this.#node).color);
	}

	close() {
		this.#coloring.close();
	}
}

/** All colored texts of a page. */
export class ColoredTexts {
	/** @type {Map<HTMLElement, ColoredField | ColoredText>} */
	#all = new Map();

	/** @param {{ node: HTMLElement, coloring: HighlightingSession }[]} texts All current ones, in fields or not. The others are closed. */
	update(texts) {
		if (!("highlights" in CSS)) return;
		const wanted = new Map(texts.flatMap(({ node, coloring }) => (node instanceof HTMLTextAreaElement ? node.value : node.textContent).length <= LONGEST ? [[node, coloring]] : []));
		for (const [node, one] of this.#all) {
			const colored = wanted.get(node);
			if (colored && one.is_of(colored)) continue;
			one.close();
			this.#all.delete(node);
		}
		for (const [node, colored] of wanted) {
			const one = this.#all.get(node) ?? (node instanceof HTMLTextAreaElement ? new ColoredField(node, colored) : new ColoredText(node, colored));
			this.#all.set(node, one);
			one.update();
		}
	}

	close() {
		for (const one of this.#all.values()) one.close();
		this.#all.clear();
	}
}
