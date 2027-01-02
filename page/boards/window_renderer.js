// Draws a board (boards/board.js) in a page, each item as a <g> of an SVG. In a page, this replaces lua/boards/window_renderer.lua.
// item_renderer.js decides what an item looks like and draws it with a Pen, which this module provides. The browser draws the text.
import * as displayed_text from "./displayed_text.js";
import * as painting from "./item_renderer.js";
import { get_font_family } from "../drawings/drawing_pixels.js";
import { SvgDisplayList } from "../drawings/svg_display_list.js";
/** @import { Board, Item } from "./board.js" */
/** @typedef {import("../draw/display_list.js").DisplayList} DisplayList */

/** @typedef {painting.Box} Box */
/** @typedef {painting.ItemTranslation} ItemTranslation */
/** @typedef {{ color: number, width_em: number }} Halo width_em: relative to the font size */
/** @typedef {{ background_color: number | undefined, colors: painting.Colors, text_halo: Halo | undefined, sources: painting.Sources }} BoardRenderOptions */
/** The element of an item, and everything that it was made from. is_far: The text couldn't be read at the time (find_items_with_unreadable_text in lua/boards/item_renderer.lua), so bars are drawn instead. */
/** @typedef {{ item: Item, node: SVGGElement, is_far: boolean, colors: painting.Colors, halo: Halo | undefined, there: painting.FilePreview | undefined, image: unknown, why: string }} Kept */
/** @typedef {{ lines: string[], width: number, height: number, ascent: number, high: number }} Laid */

const SVG = "http://www.w3.org/2000/svg";
/** The font size at which text is measured (px). The result is scaled, because some browsers round the widths of small text. */
const MEASURED = 100;
/** @param {number} n */
const at = (n) => `${Math.round(n * 1000) / 1000}`;
/** @param {number} color 0xAARRGGBB */
const paint = (color) => `#${(color % 2 ** 24).toString(16).padStart(6, "0")}${Math.floor(color / 2 ** 24).toString(16).padStart(2, "0")}`;

/**
 * @param {string} tag
 * @param {Record<string, string>} all
 * @param {Element[]} [inside]
 */
function element(tag, all, inside = []) {
	const node = document.createElementNS(SVG, tag);
	for (const [name, value] of Object.entries(all)) node.setAttribute(name, value);
	node.append(...inside);
	return node;
}

/** @type {CanvasRenderingContext2D | null | undefined} */
let measuring;
const words_in = new Intl.Segmenter(undefined, { granularity: "word" }), letters_in = new Intl.Segmenter(undefined, { granularity: "grapheme" });

/**
 * Breaks a text into lines and measures it.
 * @param {painting.Words} words
 * @param {number} width The maximum width of a line. Only used if `is_wrapped`.
 * @returns {Laid}
 */
function lay_out({ text, size, is_wrapped }, width) {
	measuring ??= document.createElement("canvas").getContext("2d");
	const pen = measuring, by = size / MEASURED;
	if (!pen) return { lines: text.split("\n"), width: 0, height: size, ascent: size, high: size };
	pen.font = `${MEASURED}px ${get_font_family()}`;
	const wide = (/** @type {string} */ part) => pen.measureText(part).width * by;
	const { fontBoundingBoxAscent: up, fontBoundingBoxDescent: down } = pen.measureText("x");
	/** @type {string[]} */
	const lines = [];
	for (const line of text.split("\n")) {
		if (!is_wrapped || wide(line) <= width) {
			lines.push(line);
			continue;
		}
		let now = "";
		// Spaces at the end of a line may exceed the width.
		const add = (/** @type {string} */ part) => {
			if (now === "" || wide((now + part).trimEnd()) <= width) return void (now += part);
			lines.push(now.trimEnd());
			now = part.trimStart();
		};
		for (const { segment } of words_in.segment(line)) if (wide(segment) <= width) add(segment); else for (const { segment: letter } of letters_in.segment(segment)) add(letter);
		lines.push(now);
	}
	const high = (up + down) * by;
	return { lines, width: Math.max(...lines.map(wide)), height: high * lines.length, ascent: up * by, high };
}

/**
 * @param {Element} into
 * @param {Halo | undefined} halo
 * @returns {painting.Pen}
 */
function pen_on(into, halo) {
	/** @param {string} kind @param {Box} box @param {number} round @param {Record<string, string>} look */
	const shaped = (kind, { x, y, w, h }, round, look) => into.append(kind === "ellipse"
		? element("ellipse", { cx: at(x + w / 2), cy: at(y + h / 2), rx: at(Math.max(0, w / 2)), ry: at(Math.max(0, h / 2)), ...look })
		: element("rect", { x: at(x), y: at(y), width: at(Math.max(0, w)), height: at(Math.max(0, h)), rx: at(Math.max(0, round)), ...look }));
	return /** @type {any} */ ({
		shape: (/** @type {string} */ kind, /** @type {Box} */ box, /** @type {number} */ round, /** @type {number} */ color) => shaped(kind, box, round, { fill: paint(color) }),
		// The border is inside the box.
		border: (/** @type {string} */ kind, /** @type {Box} */ { x, y, w, h }, /** @type {number} */ round, /** @type {number} */ wide, /** @type {number} */ color) =>
			shaped(kind, { x: x + wide / 2, y: y + wide / 2, w: w - wide, h: h - wide }, round - wide / 2, { fill: "none", stroke: paint(color), "stroke-width": at(wide) }),
		polygon: (/** @type {number[]} */ points, /** @type {number} */ color) => into.append(element("polygon", { points: points.map(at).join(" "), fill: paint(color) })),
		stroke: (/** @type {number[]} */ points, /** @type {number} */ wide, /** @type {number} */ color) =>
			into.append(element("polyline", { points: points.map(at).join(" "), fill: "none", stroke: paint(color), "stroke-width": at(wide), "stroke-linecap": "round", "stroke-linejoin": "round" })),
		/** @returns {[number, number]} */
		measure(/** @type {painting.Words} */ words, /** @type {number} */ width) {
			const laid = lay_out(words, width);
			return [laid.width, laid.height];
		},
		words(/** @type {painting.Words} */ words, /** @type {Box} */ box, /** @type {number} */ color) {
			const { lines, width, height, ascent, high } = lay_out(words, box.w), { size, align } = words;
			const x = align === "center" ? box.x + box.w / 2 : align === "right" ? box.x + box.w : box.x, y = words.is_middle ? box.y + (box.h - height) / 2 : box.y;
			const is_cut = words.is_cut && (height > box.h || width > box.w), top = is_cut ? Math.max(y, box.y) : y;
			const node = element("text", { fill: paint(color), "font-size": at(size), "font-family": get_font_family(), "text-anchor": align === "center" ? "middle" : align === "right" ? "end" : "start",
				...words.is_bare && halo && halo.width_em > 0 ? { stroke: paint(halo.color), "stroke-width": at(2 * halo.width_em * size), "stroke-linejoin": "round", "paint-order": "stroke" } : {} });
			lines.forEach((line, i) => {
				const part = element("tspan", { x: at(x), y: at(top + ascent + i * high) });
				part.textContent = line;
				node.append(part);
			});
			into.append(is_cut ? element("svg", { x: at(box.x), y: at(box.y), width: at(box.w), height: at(box.h), viewBox: [box.x, box.y, box.w, box.h].map(at).join(" ") }, [node]) : node);
		},
		picture(/** @type {{ url: string, width: number, height: number }} */ { url, width: w, height: h }, /** @type {Box} */ box, /** @type {painting.Part} */ part, /** @type {boolean} */ is_across, /** @type {boolean} */ is_down) {
			const own = element("svg", { x: at(box.x), y: at(box.y), width: at(box.w), height: at(box.h), viewBox: [part.x * w, part.y * h, part.w * w, part.h * h].map(at).join(" "), preserveAspectRatio: "none" },
				[element("image", { width: at(w), height: at(h), preserveAspectRatio: "none", href: url })]);
			if (!is_across && !is_down) return into.append(own);
			into.append(element("g", { transform: `matrix(${is_across ? -1 : 1} 0 0 ${is_down ? -1 : 1} ${at(is_across ? 2 * box.x + box.w : 0)} ${at(is_down ? 2 * box.y + box.h : 0)})` }, [own]));
		},
	});
}

/** How long one call may create new items (ms), as in lua/boards/window_renderer.lua. */
const MOST_MS = 6;

/**
 * Creates a renderer. lua/boards/window_renderer.lua describes its functions. It uses the font of the page.
 * @param {(size: number) => import("../text/layout.js").TextStyle} _ Not used: the browser draws the text.
 * @param {() => number} now_ms
 */
function create(_, now_ms) {
	/** @type {WeakMap<Item, Kept>} */
	let known = new WeakMap();
	/** @type {WeakMap<object, Kept>} */
	let by_what = new WeakMap();
	let kept_text_bytes = 0;
	const all = document.createElementNS(SVG, "g");
	const back = document.createElementNS(SVG, "rect");
	/** Functions that create the items for which there was no time. @type {(() => void)[]} */
	let left = [];
	/**
	 * Returns the existing element of an item, if any, and a function that creates a new one if it is missing or outdated.
	 * @param {Item} item
	 * @param {number | undefined} shape_text_padding
	 * @param {BoardRenderOptions} look
	 * @param {boolean} is_far
	 * @returns {[Kept | undefined, (() => Kept) | undefined]}
	 */
	function made(item, shape_text_padding, { colors, text_halo: halo, sources }, is_far) {
		const [there, image, why] = painting.get_item_resources(item, sources);
		let one = known.get(item);
		if (!one) {
			// An item that was only moved or turned is a new object with the same content. Its element can be reused.
			const other = by_what.get(item.content), was = other?.item.rectangle;
			if (other && was && other.item.id === item.id && other.item.style === item.style && Math.abs(was.width - item.rectangle.width) < 0.001 && Math.abs(was.height - item.rectangle.height) < 0.001) known.set(item, one = other);
		}
		if (one && one.is_far === is_far && one.colors === colors && one.halo === halo && one.there === there && one.image === image && one.why === why) return [one, undefined];
		return [one, () => {
			const { style: { opacity } } = item, node = document.createElementNS(SVG, "g"), kept = { item, node, is_far, colors, halo, there, image, why };
			if (opacity !== undefined) node.setAttribute("opacity", at(opacity));
			painting.item(pen_on(node, halo), item, shape_text_padding, colors, sources, is_far);
			known.set(item, kept);
			by_what.set(item.content, kept);
			if (!is_far) kept_text_bytes += displayed_text.count_displayed_text_bytes(item);
			return kept;
		}];
	}
	/**
	 * Moves and turns the element of an item to its current place. moved: See `visible` in lua/boards/item_renderer.lua.
	 * @param {Kept} kept
	 * @param {Item} item
	 * @param {ItemTranslation | undefined} moved
	 */
	function placed({ item: { rectangle: was }, node }, { id, rectangle: place }, moved) {
		const by = moved?.ids.has(id) ? moved : undefined;
		const turned = place.turned_radians * 180 / Math.PI;
		/** @type {string[]} */
		const all = [];
		if (by) all.push(`translate(${at(by.dx)} ${at(by.dy)})`);
		if (turned !== 0) all.push(`rotate(${at(turned)} ${at(place.x + place.width / 2)} ${at(place.y + place.height / 2)})`);
		if (place.x !== was.x || place.y !== was.y) all.push(`translate(${at(place.x - was.x)} ${at(place.y - was.y)})`);
		if ((node.getAttribute("transform") ?? "") !== all.join(" ")) node.setAttribute("transform", all.join(" "));
		return node;
	}
	return {
		/** @param {string} text @param {number} size @returns {[number, number]} */
		measure(text, size) {
			const { width, height } = lay_out({ text, size, align: "left", is_wrapped: false, is_middle: false, is_cut: false, is_bare: true }, 0);
			return [width, height];
		},
		prepare_next_items() {
			const until = now_ms() + MOST_MS;
			let done = 0;
			while (done < left.length && now_ms() < until) left[done++]?.();
			left = left.slice(done);
			return left.length === 0;
		},
		/**
		 * @param {DisplayList} list In a page, an SvgDisplayList: a board is added to it as an element.
		 * @param {Board} board
		 * @param {number} x @param {number} y @param {number} scale
		 * @param {Box} area
		 * @param {BoardRenderOptions} look
		 * @param {ItemTranslation} [moved]
		 * @returns {boolean}
		 */
		draw(list, board, x, y, scale, area, look, moved) {
			if (!(list instanceof SvgDisplayList)) throw new Error("a board in a page can only be drawn into an SVG");
			const until = now_ms() + MOST_MS;
			left = [];
			if (kept_text_bytes > displayed_text.MAX_KEPT_TEXT_BYTES) [known, by_what, kept_text_bytes] = [new WeakMap(), new WeakMap(), 0];
			const visible_items = painting.visible(board, area, scale, moved);
			const item_ids_with_unreadable_text = painting.find_items_with_unreadable_text(visible_items, scale);
			const nodes = visible_items.flatMap((item) => {
				const [one, make] = made(item, board.shape_text_padding, look, item_ids_with_unreadable_text.has(item.id));
				if (make && now_ms() > until) left.push(make); else if (make) return [placed(make(), item, moved)];
				return one ? [placed(one, item, moved)] : [];
			});
			const { background_color: under } = look;
			if (under !== undefined) {
				for (const [name, value] of Object.entries({ x: at(area.x), y: at(area.y), width: at(area.w), height: at(area.h), fill: paint(under) })) back.setAttribute(name, value);
				nodes.unshift(back);
			}
			const wanted = new Set(/** @type {Element[]} */ (nodes));
			for (const node of [...all.children]) if (!wanted.has(node)) node.remove();
			nodes.forEach((node, i) => { if (all.children[i] !== node) all.insertBefore(node, all.children[i] ?? null); });
			all.setAttribute("transform", `matrix(${scale} 0 0 ${scale} ${at(-x * scale)} ${at(-y * scale)})`);
			list.add_element(all);
			return left.length === 0;
		},
	};
}
export { create as new };
