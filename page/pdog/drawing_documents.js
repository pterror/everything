// Shows formatted documents, such as Markdown files, in a page, for lua/pdog/viewers/document.lua. The computer converts them to HTML
// (lua/pdog/rendered_texts.lua). The browser handles layout, scrolling, search and copying. In windows, lua/pdog/drawn_document.lua is
// used.
import { ColoredTexts, places_in, SHEET } from "../colored.js";
import { PACKED } from "./formatted_document_types.js";
import * as links from "./link_targets.js";
import * as looks from "../ui/style_sheets.js";
/** @import { DocumentOptions } from "../browser_client/javascript_modules.js" */
/** @import { Drawn } from "./viewers/document.js" */
/** @import { Drawing, Thumbnail, ThumbnailRequest, ViewerContext } from "./viewer.js" */
/** @import { Document } from "./theme.js" */
/** @import { Surface } from "../browser_client/canvas_document.js" */
/** @import { Operation } from "../results.js" */
/** @typedef {import("../files/file.js").File} File */

/** Rules in addition to those of lua/pages/from_document.lua, which are for a whole page. */
const OWN = new CSSStyleSheet();
OWN.replaceSync(`
:host { display: block; }
.body { overflow-wrap: break-word; }
.body > * { content-visibility: auto; contain-intrinsic-block-size: auto 3em; }
/* What sticks out of them is cut off otherwise: the numbers of a list, for one. */
.body > :is(ul, ol) { margin-inline-start: 0; }

code, pre { font-weight: var(--code-weight, 400); font-feature-settings: var(--code-features, normal); font-variation-settings: var(--code-axes, normal); }
`);
/** How far outside of the visible area images, colors and the next part of a text are requested. */
const AHEAD = "600px";

/** @param {number} color 0xAARRGGBB */
const css = (color) => `${looks.format_hex_color(0xff000000 + color % 2 ** 24)}${Math.floor(color / 2 ** 24).toString(16).padStart(2, "0")}`;

/** Sets the colors that the rules of lua/pages/from_document.lua use as variables. @param {HTMLElement} host @param {Document} document */
function put_colors(host, document) {
	for (const name of /** @type {const} */ (["pale", "line", "accent", "raised"])) host.style.setProperty(`--${name}`, css(document[name]));
}

/** Whether an attribute for a size is in pixels, as opposed to missing, in percent, or invalid. @param {HTMLImageElement} image @param {"width" | "height"} name */
const has_pixels = (image, name) => /^\s*\+?\d+(\.\d*)?(?![\d.%])/.test(image.getAttribute(name) ?? "");

/** Rules for previews, which have a given size and don't react to the pointer. They override those for documents. */
const STILL = new CSSStyleSheet();
STILL.replaceSync(`
:host { overflow: clip !important; pointer-events: none !important; }
.body { padding: 0.8em; }
.body > * { content-visibility: visible; }
.body > :first-child { margin-block-start: 0; }
`);
/** Style sheets by their text. All previews with the same rules share one. @type {Map<string, CSSStyleSheet>} */
const sheets = new Map();
/** @param {string} rules */
function sheet_of(rules) {
	const known = sheets.get(rules);
	if (known) return known;
	const made = new CSSStyleSheet();
	made.replaceSync(rules);
	sheets.set(rules, made);
	return made;
}

/** Creates the Thumbnail of a document (lua/pdog/viewer.lua). @param {string} html @param {string} rules @returns {Thumbnail} */
function small_of(html, rules) {
	const template = document.createElement("template");
	template.innerHTML = html;
	const body = template.content.firstElementChild;
	/** @param {Drawing} o */
	const drawn = (o) => {
		const host = document.createElement("div"), size = new CSSStyleSheet();
		host.inert = true;
		host.style.fontSize = `${o.size}px`;
		host.append(template.content.cloneNode(true));
		size.replaceSync(`:host { height: ${o.height_px}px !important; }`);
		/** @type {Document | undefined} */
		let worn;
		/** @type {Surface} */
		const surface = {
			is() {
				// This is called after each update of the page, so apply new colors here.
				const { document } = o.get_theme();
				if (document !== worn) {
					worn = document;
					put_colors(host, document);
					host.style.color = css(document.ink);
				}
				return { role: "document" };
			},
			put(node) {
				const root = node.shadowRoot ?? node.attachShadow({ mode: "open" });
				root.adoptedStyleSheets = [sheet_of(rules), OWN, STILL, size];
				root.replaceChildren(host);
			},
			wants() {},
		};
		return /** @type {any} In a page, a document is a Surface. */ (surface);
	};
	return { text: [...body?.children ?? []].map((one) => one.textContent).join("\n"), create_renderer: drawn };
}

/**
 * Returns the Drawing of lua/pdog/viewers/document.lua. lua/browser_client/javascript_modules.lua describes the options.
 * @param {DocumentOptions} o
 */
export default function drawing_documents({ documents, syntax_highlighter, language_of, pictures, picture_at, file_at, file_of }) {
	/** @param {ViewerContext} around @param {(address: string) => void} offer @returns {Drawn} */
	const draw = (around, offer) => {
		const host = document.createElement("div"), inside = document.createElement("div"), looked = new CSSStyleSheet();
		/** Functions that cancel loading images and release them, called before another text is shown. @type {(() => void)[]} */
		let stops = [];
		/** @type {Operation | undefined} */
		let running;
		/** @type {HTMLElement | undefined} */
		let node;
		let asks = false, is_closed = false, css_now = "", down = 0, text_now = "", format_now = "", is_once = false;
		let shown_count = 0;
		/**
		 * The file of the current text, passed with each request, because a file can have its own rules for images.
		 * @type {File | undefined}
		 */
		let own_file;
		const colored = new ColoredTexts();
		/** @type {Parameters<ColoredTexts["update"]>[0]} */
		let codes = [];

		/** Functions to call once when their element is near the visible area. @type {Map<Element, () => void>} */
		const waits = new Map();
		/** @type {IntersectionObserver | undefined} */
		let near;
		/** @param {Element} one @param {() => void} run */
		function once_near(one, run) {
			waits.set(one, run);
			near?.observe(one);
		}
		/**
		 * Observes the elements in `waits`. rootMargin only applies to the root of the observer, so that has to be `node`, which scrolls.
		 */
		function watch() {
			near?.disconnect();
			near = new IntersectionObserver((entries) => { for (const { target, isIntersecting } of entries) if (isIntersecting) {
				const run = waits.get(target);
				waits.delete(target);
				near?.unobserve(target);
				run?.();
			} }, { root: node ?? null, rootMargin: AHEAD });
			for (const one of waits.keys()) near.observe(one);
		}
		function let_go() {
			for (const stop of stops) stop();
			stops = [];
			waits.clear();
			near?.disconnect();
			codes = [];
			colored.update(codes);
		}
		/** @param {string} id */
		function go(id) {
			const to = [...inside.querySelectorAll("[id]")].find((one) => one.id === id);
			to?.scrollIntoView({ block: "start" });
			return to !== undefined;
		}
		/**
		 * Replaces an image from the web that couldn't be loaded with a link that says why. Clicking it tries again.
		 * @param {HTMLImageElement} image
		 * @param {string} address
		 * @param {string} why
		 */
		function failed(image, address, why) {
			const link = document.createElement("a"), { label } = links.failure(address, why);
			Object.assign(link, { href: "#", title: address, textContent: image.alt ? `${image.alt} · ${label}` : label });
			link.addEventListener("click", (e) => {
				e.preventDefault();
				e.stopPropagation();
				link.replaceWith(image);
				load(image);
			});
			image.replaceWith(link);
		}
		/**
		 * Lets the height shrink along if the window limits the width. Without this, max-width would distort an image that has both sizes.
		 * @param {HTMLImageElement} image
		 */
		function keep_shape(image) {
			if (!has_pixels(image, "width") || !has_pixels(image, "height")) return;
			const [width, height] = [image.getAttribute("width"), image.getAttribute("height")].map((size) => parseFloat(size ?? ""));
			Object.assign(image.style, { height: "auto", aspectRatio: `${width} / ${height}` });
		}
		/** @param {HTMLImageElement} image */
		function load(image) {
			let is_over = false, stop = () => {}, revoke = () => {};
			stops.push(() => {
				is_over = true;
				stop();
				revoke();
			});
			const address = image.dataset["src"] ?? "";
			/** @param {(file: File | undefined) => void} told */
			const find = (told) => {
				if (!/^(https?:)?\/\//i.test(address) && !PACKED.has(format_now)) return picture_at(around.get_address(), address, told);
				documents((there) => {
					if (is_over) return;
					const loading = there.load_picture({ format: format_now, file: own_file, address, is_once }, (result) => {
						if (result.discriminator === "failed" && !is_over) failed(image, address, result.error_message);
						told(result.discriminator === "done" ? result.value : undefined);
					});
					stop = () => loading.cancel();
				});
			};
			find((file) => {
				if (!file || is_over) return;
				stop = pictures.fitting(file, (inside.clientWidth || 720) * devicePixelRatio, (found) => {
					if (!found) return;
					revoke = () => URL.revokeObjectURL(found.address);
					if (is_over) return revoke();
					// A size in the document has precedence over that of the file. With only a height in pixels, the browser derives the width.
					if (!image.hasAttribute("width") && !has_pixels(image, "height")) image.width = found.width;
					image.src = found.address;
				});
			});
		}
		/** @param {HTMLElement} code */
		function color_code(code) {
			const name = [...code.classList].find((one) => one.startsWith("language-"))?.slice("language-".length).match(/^[^\s,{]+/)?.[0], language = name && language_of(name);
			if (!language) return;
			const coloring = syntax_highlighter.open_session(language, () => code.textContent, undefined);
			if (!coloring) return;
			codes.push({ node: code, coloring });
			colored.update(codes);
		}
		/**
		 * Replaces the content.
		 * @param {string} html
		 * @param {string | undefined} after Where the next part starts, or undefined if this is the last one.
		 */
		function put(html, after) {
			let_go();
			inside.replaceChildren();
			add(html, after);
			if (node) node.scrollTop = down;
		}
		/** Appends a part. @param {string} html @param {string | undefined} after See `put`. */
		function add(html, after) {
			// The content of a template doesn't load or run anything.
			const template = document.createElement("template");
			template.innerHTML = html;
			for (const link of template.content.querySelectorAll("a[href]")) if (link instanceof HTMLAnchorElement) {
				const to = link.getAttribute("href") ?? "";
				link.dataset["to"] = to;
				if (/^(https?:|mailto:|\/\/)/i.test(to)) Object.assign(link, { target: "_blank", rel: "noopener noreferrer" });
				// Other links are paths in the app, which the browser can't open. The click handler below follows them.
				else if (!to.startsWith("#")) link.href = "#";
			}
			for (const one of template.content.querySelectorAll("img[data-src], pre > code")) {
				if (one instanceof HTMLImageElement) {
					keep_shape(one);
					once_near(one, () => load(one));
				} else if (one instanceof HTMLElement) once_near(one, () => color_code(one));
			}
			inside.append(template.content);
			if (after === undefined) return;
			const end = inside.appendChild(document.createElement("p"));
			once_near(end, () => read_on(end, after));
		}
		/** Loads the next part. @param {Element} end The element to replace with it. @param {string} from */
		function read_on(end, from) {
			end.textContent = "Loading…";
			documents((there) => {
				if (is_closed || !end.isConnected) return;
				running = there.read({ format: format_now, text: text_now, file: own_file, is_once, from }, (result) => {
					if (is_closed || result.discriminator === "stopped" || !end.isConnected) return;
					if (result.discriminator === "done") {
						end.remove();
						return add(result.value.html, result.value.next);
					}
					const again = document.createElement("button");
					again.textContent = "Try again";
					again.addEventListener("click", () => read_on(end, from), { once: true });
					end.replaceChildren(`Can't load the rest: ${result.error_message} `, again);
				});
			});
		}
		/** @param {(why?: string) => void} ready */
		function read(ready) {
			running?.cancel();
			documents((there) => {
				if (is_closed) return;
				running = there.read({ format: format_now, text: text_now, file: own_file, is_once, from: undefined }, (result) => {
					if (is_closed || result.discriminator === "stopped") return;
					if (result.discriminator === "done") {
						if (result.value.css !== css_now) looked.replaceSync(css_now = result.value.css);
						put(result.value.html, result.value.next);
					}
					ready(result.discriminator === "done" ? undefined : result.error_message);
				});
			});
		}
		inside.addEventListener("click", (e) => {
			const link = e.target instanceof Element ? e.target.closest("a[data-to]") : undefined, to = link instanceof HTMLElement ? link.dataset["to"] ?? "" : undefined;
			if (to === undefined) return;
			if (to.startsWith("#")) {
				e.preventDefault();
				try {
					go(decodeURIComponent(to.slice(1)));
				} catch {
					go(to.slice(1));
				}
			} else if (link?.getAttribute("href") === "#") {
				e.preventDefault();
				if (to.startsWith("?load=")) offer(to.slice("?load=".length));
				// Links to other parts of a packed document, such as a book, start with "#". This one has no target.
				else if (PACKED.has(format_now)) around.show_message("The link's target isn't in the document.");
				else around.follow_link?.(to);
			}
			// The browser handles all other links, so page handlers must not receive the click.
			e.stopPropagation();
		});
		/** @type {Surface} */
		const surface = {
			is: () => ({ role: "document", is_focus_requested: asks, on_focus_change: () => void (asks = false) }),
			put(one) {
				node = one;
				const root = one.shadowRoot ?? one.attachShadow({ mode: "open" });
				root.adoptedStyleSheets = [looked, OWN, SHEET];
				root.replaceChildren(host);
				watch();
				one.scrollTop = down;
				one.addEventListener("scroll", () => { if (one === node && one.isConnected) down = one.scrollTop; }, { passive: true });
			},
			wants() {},
		};
		host.append(inside);
		return {
			/** @type {any} In a page, a document is a Surface. */
			shown: surface,
			show(text, format, ready) {
				text_now = text;
				format_now = format;
				const number = ++shown_count;
				file_at(around.get_address(), (file) => {
					if (is_closed || number !== shown_count) return;
					own_file = file;
					read(ready);
				});
			},
			wear(document, scale) {
				put_colors(host, document);
				host.style.fontSize = `${scale}em`;
			},
			ask: () => void (asks = true),
			high: () => undefined,
			headings: () => [...inside.querySelectorAll("h1, h2, h3, h4, h5, h6")].flatMap((one) => one.id ? [{ level: Number(one.localName[1]), name: one.textContent, id: one.id }] : []),
			go: (id) => void go(id),
			place(told) {
				const body = inside.firstElementChild, top = node?.getBoundingClientRect().top ?? 0, all_blocks = [...body?.children ?? []];
				const number = all_blocks.findIndex((one) => one.getBoundingClientRect().bottom > top) + 1, text = text_now;
				if (number === 0) return;
				documents((there) => void there.find_block({ format: format_now, text, number }, (result) => {
					if (result.discriminator !== "done" || result.value === undefined) return;
					const at = places_in(text)(result.value);
					told({ from_byte: at, to_byte: at, text: "" });
				}));
			},
			load(once) {
				is_once ||= once;
				down = node?.scrollTop ?? down;
				read((why) => { if (why) around.show_message(why); });
			},
			close() {
				is_closed = true;
				running?.cancel();
				let_go();
				colored.close();
			},
		};
	};
	/** @param {string} _ @param {string} format @param {(small: Thumbnail | undefined) => void} told @param {ThumbnailRequest} of */
	const glance = (_, format, told, of) => documents((there) => void there.read_beginning({ format, file: file_of(of.viewed_part) }, (result) => {
		told(result.discriminator === "done" ? small_of(result.value.html, result.value.css) : undefined);
	}));
	return { draw, glance, reads: true };
}
