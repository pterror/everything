// Shows problems, suggestions and explanations for the text areas of a page, with the same behavior as lua/ui/field_help.lua and
// lua/ui/help_popup.lua in a window. The computer finds them (lua/pdog/text_helping.lua) and receives the whole text with each request.
import * as code_colors from "./ui/code_colors.js";
import * as looks from "./ui/style_sheets.js";
import { lay_over, places_in, put_behind } from "./colored.js";
import { foreign_elements } from "./browser_client/dom_update.js";
/** @import { Choice, Part, Problem, TextHelping } from "./pdog/text_helping.js" */
/** @import { ControlColors } from "./ui/marking_menu.js" */
/** @import { Operation } from "./results.js" */

/**
 * name: The name of the file. ask: Calls a function of the computer's TextHelping. wants: Returns which kinds of help are enabled now.
 * colors: Returns the current colors.
 * @typedef {object} Helping
 * @property {string} name
 * @property {(act: (helping: TextHelping) => Operation) => Operation} ask
 * @property {() => { problems: boolean, completion: boolean, explanations: boolean }} wants
 * @property {() => ControlColors} colors
 */
/** A problem, with UTF-16 positions. @typedef {{ from: number, to: number, kind: string, message: string }} Found */
/**
 * A suggestion or fix. The changes have UTF-16 positions in the text of the request.
 * @typedef {{ label: string, about: Part[], changes: { from: number, to: number, text: string }[] }} Item
 */
/**
 * The content of the popup.
 * text, caret: The text of the field and the position of the caret when it was requested.
 * at: The UTF-16 position of the text that the popup is about. It is shown next to that.
 * active: The index of the selected item, or -1 if none is.
 * is_called: The user requested it with a key or a tap, rather than by typing or pointing.
 * by_pointer: It was opened by the pointer resting on the text, so it closes when the pointer leaves.
 * @typedef {object} Popup
 * @property {"about" | "fixes" | "completion"} kind
 * @property {string} text
 * @property {number} at
 * @property {number} caret
 * @property {Found[]} found
 * @property {Part[]} about
 * @property {Item[]} items
 * @property {number} active
 * @property {boolean} is_called
 * @property {boolean} by_pointer
 */

/** Longer texts (UTF-16 code units) get no help, because each request sends the whole text. */
const LONGEST = 2 ** 18;
/**
 * Delays (ms). RESTS_MS: between an edit and the check for problems. HOVER_MS: until the popup opens for the text under the pointer.
 * LEAVE_MS: until it closes after the pointer has left.
 */
const RESTS_MS = 300, HOVER_MS = 450, LEAVE_MS = 350;
const PAGE = 8;
/** The names are shown with the messages, so that the color isn't the only sign of the kind. */
const KINDS = new Map([["mistake", "Error"], ["doubt", "Warning"], ["hint", "Hint"]]);
const LINES = new Map([["mistake", "wavy"], ["doubt", "dashed"], ["hint", "dotted"]]);

const SHEET = new CSSStyleSheet();
SHEET.replaceSync(`
.helped_text { position: absolute; box-sizing: border-box; margin: 0; border-style: solid; border-color: transparent; overflow: hidden; white-space: pre-wrap; overflow-wrap: break-word; pointer-events: none; user-select: none; color: transparent; text-shadow: none; }
.helped_text span { text-decoration-line: underline; text-decoration-skip-ink: none; }
.help_popup { position: fixed; inset: auto; margin: 0; box-sizing: border-box; max-width: min(29rem, calc(100vw - 1rem)); max-height: 20rem; overflow: auto; overscroll-behavior: contain; padding: 0.375rem 0.5rem; border: 1px solid; font-size: 0.875rem; }
.help_popup p, .help_popup pre { margin: 0 0 0.25rem; white-space: pre-wrap; overflow-wrap: anywhere; }
.help_popup .code { font-family: monospace; }
.help_popup .link { text-decoration: underline; }
.help_popup hr { border: 0; border-top: 1px solid; opacity: 0.5; }
.help_popup [role=option] { padding: 0.25rem 0.375rem; border-radius: 0.25rem; cursor: default; overflow-wrap: anywhere; }
.help_popup [role=option] div { font-size: 0.8125rem; }
@media (pointer: coarse) { .help_popup [role=option] { padding-block: 0.625rem; } }
`);
document.adoptedStyleSheets.push(SHEET);

let count = 0;
const nothing = () => {};

/** @param {string} text @param {number} at UTF-16 */
const byte_of = (text, at) => new TextEncoder().encode(text.slice(0, at)).length;

/** @param {Part[]} parts */
function described(parts) {
	return parts.map((part) => {
		if (part.kind === "line") return document.createElement("hr");
		const node = document.createElement(part.kind === "code" ? "pre" : "p");
		node.style.paddingInlineStart = `${part.depth * 1.125}rem`;
		if (part.sign) {
			node.style.textIndent = "-1.125rem";
			node.append(`${part.sign}\u2002`);
		}
		for (const { text, how } of part.runs) {
			const run = document.createElement(how === "strong" || part.kind === "heading" ? "strong" : how === "emphasized" ? "em" : "span");
			if (how === "code" || part.kind === "code") run.className = "code";
			else if (how === "link") run.className = "link";
			run.textContent = text;
			node.append(run);
		}
		return node;
	});
}

class HelpedField {
	#node;
	#helping;
	/** Covers the field with the same, invisible text, to underline problems and to measure positions. */
	#over = document.createElement("pre");
	#popup_node = document.createElement("div");
	#text = "";
	/** @type {Found[]} */
	#found = [];
	/** Whether the computer can check files of this type. Until this is known, the only request is one with an empty text. */
	#is_known = false;
	/** @type {Popup | undefined} */
	#popup;
	/** Cancels the requests for the popup. */
	#stop = nothing;
	/** @type {Operation | undefined} */
	#checking;
	/** @type {ReturnType<typeof setTimeout> | undefined} */
	#rests;
	/** @type {ReturnType<typeof setTimeout> | undefined} */
	#hovers;
	/** @type {ReturnType<typeof setTimeout> | undefined} */
	#leaves;
	/** The position under the pointer for which the popup was last requested. @type {number | undefined} */
	#hovered;
	/** True while a suggestion or fix is inserted, so that its input events aren't treated as typing. */
	#is_taking = false;
	#sizes = new ResizeObserver(() => this.#place());
	#ended = new AbortController();

	/** @param {HTMLTextAreaElement} node @param {Helping} helping */
	constructor(node, helping) {
		this.#node = node;
		this.#helping = helping;
		this.#over.className = "helped_text";
		this.#over.ariaHidden = "true";
		this.#over.inert = true;
		foreign_elements.set(this.#over, true);
		const popup = this.#popup_node, { signal } = this.#ended;
		popup.className = "help_popup";
		popup.id = `help_popup_${++count}`;
		popup.popover = "manual";
		foreign_elements.set(popup, true);
		// Keep the focus in the field.
		popup.addEventListener("pointerdown", (e) => { if (e.pointerType === "mouse") e.preventDefault(); });
		popup.addEventListener("mousedown", (e) => e.preventDefault());
		popup.addEventListener("click", ({ target }) => {
			const option = target instanceof Element && target.closest("[role=option]");
			if (option) this.#choose([...popup.querySelectorAll("[role=option]")].indexOf(option));
		});
		popup.addEventListener("pointerenter", () => clearTimeout(this.#leaves));
		popup.addEventListener("pointerleave", () => this.#leave());
		node.addEventListener("scroll", () => this.#follow(), { passive: true, signal });
		node.addEventListener("input", (e) => this.#typed(e instanceof InputEvent ? e : undefined), { signal });
		node.addEventListener("pointermove", (e) => this.#hover(e), { passive: true, signal });
		node.addEventListener("pointerleave", () => this.#leave(), { signal });
		node.addEventListener("click", (e) => { if (e instanceof PointerEvent && e.pointerType !== "mouse") this.#tapped(); }, { signal });
		node.addEventListener("blur", () => this.#close_popup(), { signal });
		document.addEventListener("selectionchange", () => this.#moved(), { signal });
		addEventListener("resize", () => this.#put(), { signal });
		addEventListener("scroll", () => this.#put(), { capture: true, passive: true, signal });
		this.#sizes.observe(node);
		this.#running(helping.ask(({ list_problems }) => list_problems({ name: helping.name, text: "" }, (result) => {
			if (result.discriminator !== "done") return;
			this.#is_known = true;
			this.#check();
		})));
	}

	/** @param {Operation} running */
	#running(running) {
		this.#ended.signal.addEventListener("abort", () => running.cancel());
	}

	/** @param {Helping} helping */
	is_of(helping) {
		return this.#helping === helping;
	}

	/** Must be called after the page was updated. */
	update() {
		const node = this.#node;
		put_behind(node, this.#over);
		if (this.#popup_node.parentElement !== node.parentElement) this.#over.after(this.#popup_node);
		if (node.value !== this.#text) this.#changed();
		else this.#place();
	}

	close() {
		this.#ended.abort();
		this.#stop();
		this.#checking?.cancel();
		for (const timer of [this.#rests, this.#hovers, this.#leaves]) clearTimeout(timer);
		this.#sizes.disconnect();
		this.#over.remove();
		this.#popup_node.remove();
		for (const name of ["aria-describedby", "aria-controls", "aria-activedescendant"]) this.#node.removeAttribute(name);
	}

	// Problems -----------------------------------------------------------------------------------

	/** Moves the underlines with the text and requests a new check after a delay. */
	#changed() {
		const { value } = this.#node, before = this.#text, most = Math.min(value.length, before.length);
		let from = 0, same = 0;
		while (from < most && value[from] === before[from]) from++;
		while (same < most - from && value[value.length - 1 - same] === before[before.length - 1 - same]) same++;
		const to = before.length - same, by = value.length - before.length;
		this.#found = this.#found.flatMap((one) => {
			if (one.to <= from) return [one];
			if (one.from >= to) return [{ ...one, from: one.from + by, to: one.to + by }];
			return one.from <= from && one.to >= to && one.to + by > one.from ? [{ ...one, to: one.to + by }] : [];
		});
		this.#text = value;
		this.#draw();
		this.#check_soon(RESTS_MS);
	}

	/** @param {number} ms */
	#check_soon(ms) {
		clearTimeout(this.#rests);
		this.#rests = setTimeout(() => this.#check(), ms);
	}

	#check() {
		this.#checking?.cancel();
		const text = this.#text, { name, ask, wants } = this.#helping;
		if (!this.#is_known || text.length > LONGEST || !wants().problems) {
			this.#found = [];
			return this.#draw();
		}
		this.#checking = ask(({ list_problems }) => list_problems({ name, text }, (result) => {
			if (text !== this.#text) return;
			if (result.discriminator === "not now") return this.#check_soon(result.retry_after_ms ?? 1000);
			if (result.discriminator !== "done") return;
			this.#found = this.#found_of(text, result.value.problems);
			this.#draw();
		}));
	}

	/** @param {string} text @param {Problem[]} problems in the order of the text @returns {Found[]} */
	#found_of(text, problems) {
		const begins = places_in(text);
		return problems.map(({ from_byte, to_byte, kind, message }) => {
			const from = begins(from_byte);
			// `begins` can't go back, and a problem can end after the start of the next one. So calculate the end separately.
			return { from, to: from + new TextDecoder().decode(new TextEncoder().encode(text.slice(from, from + to_byte - from_byte)).slice(0, to_byte - from_byte)).length, kind, message };
		});
	}

	/**
	 * Returns the range to underline: the part of the problem in its first line. If that is empty, the character before it in the line.
	 * @param {Found} one
	 */
	#marked({ from, to }) {
		const text = this.#text, line = text.indexOf("\n", from), end = Math.min(to, line < 0 ? text.length : line);
		if (end > from) return [from, end];
		return from > 0 && text[from - 1] !== "\n" ? [from - 1, from] : [from, from];
	}

	#draw() {
		const text = this.#text, over = this.#over, by_kind = code_colors.get_problem_colors(this.#helping.colors().text_color);
		/** @type {(string | Node)[]} */
		const pieces = [];
		let at = 0;
		for (const one of this.#found) {
			const [from = 0, to = 0] = this.#marked(one);
			if (from < at || to <= from) continue;
			const mark = document.createElement("span");
			mark.textContent = text.slice(from, to);
			mark.style.textDecorationStyle = LINES.get(one.kind) ?? "wavy";
			mark.style.textDecorationColor = looks.format_hex_color(by_kind.get(one.kind) ?? 0xffff0000);
			pieces.push(text.slice(at, from), mark);
			at = to;
		}
		// A `pre-wrap` element doesn't show an empty line after a line break at the end, but a field does. The zero-width space adds it.
		over.replaceChildren(...pieces, `${text.slice(at)}\u200b`);
		this.#place();
	}

	#place() {
		if (!this.#node.isConnected) return;
		lay_over(this.#node, this.#over);
		this.#follow();
	}

	#follow() {
		this.#over.scrollTop = this.#node.scrollTop;
		this.#over.scrollLeft = this.#node.scrollLeft;
		this.#put();
	}

	/** Returns the problems whose range or underline contains or touches a position. @param {number} at */
	#found_at(at) {
		return this.#found.filter((one) => {
			const [from = 0, to = 0] = this.#marked(one);
			return at >= Math.min(from, one.from) && at <= Math.max(to, one.to);
		});
	}

	// The popup ----------------------------------------------------------------------------------

	/** Returns the rectangle of the character at a position, in the viewport. @param {number} at */
	#rect(at) {
		const texts = document.createTreeWalker(this.#over, NodeFilter.SHOW_TEXT), range = document.createRange();
		for (let node = texts.nextNode(), before = 0; node instanceof Text; before += node.length, node = texts.nextNode()) {
			if (at >= before + node.length) continue;
			range.setStart(node, at - before);
			range.setEnd(node, at - before + 1);
			// A character where a line is wrapped can have two rectangles.
			return [...range.getClientRects()].at(-1) ?? range.getBoundingClientRect();
		}
		return this.#over.getBoundingClientRect();
	}

	/** @param {Popup} popup */
	#show(popup) {
		this.#popup = popup;
		const el = this.#popup_node, node = this.#node, colors = this.#helping.colors(), by_kind = code_colors.get_problem_colors(colors.text_color), { text_halo: halo } = colors;
		el.style.background = looks.format_hex_color(colors.background_color);
		el.style.borderColor = looks.format_hex_color(colors.border_color);
		el.style.color = looks.format_hex_color(colors.text_color);
		el.style.borderRadius = `${colors.corner_radius_px}px`;
		const glow = halo && halo.width_em > 0 ? `0 0 ${halo.width_em * 1.5}em ${looks.format_hex_color(halo.color)}` : "";
		el.style.textShadow = glow && [glow, glow, glow, glow].join(", ");
		el.dir = "auto";
		const said = popup.found.map(({ kind, message }) => {
			const line = document.createElement("p");
			line.textContent = `${KINDS.get(kind) ?? "Error"}: ${message}`;
			line.style.color = looks.format_hex_color(by_kind.get(kind) ?? colors.text_color);
			return line;
		});
		const list = document.createElement("div");
		list.role = "listbox";
		list.id = `${el.id}_list`;
		list.ariaLabel = popup.kind === "completion" ? "Suggestions" : "Fixes";
		popup.items.forEach(({ label, about }, i) => {
			const option = document.createElement("div"), is_active = i === popup.active;
			option.role = "option";
			option.id = `${el.id}_${i}`;
			option.ariaSelected = String(is_active);
			option.textContent = label;
			if (is_active) {
				option.style.background = looks.format_hex_color(colors.active_background_color);
				if (about.length > 0) {
					const more = document.createElement("div");
					more.append(...described(about));
					option.append(more);
				}
			}
			list.append(option);
		});
		// Fixes come before the explanation, which can be long.
		el.replaceChildren(...said, ...popup.items.length > 0 ? [list] : [], ...described(popup.about));
		if (!el.matches(":popover-open")) el.showPopover();
		this.#put();
		const active = el.querySelector("[aria-selected=true]");
		active?.scrollIntoView({ block: "nearest" });
		const said_by = [["aria-describedby", said.length + popup.about.length > 0 ? el.id : ""], ["aria-controls", popup.items.length > 0 ? list.id : ""], ["aria-activedescendant", active?.id ?? ""]];
		for (const [name = "", id = ""] of said_by) if (id) node.setAttribute(name, id); else node.removeAttribute(name);
	}

	/**
	 * Positions the popup below the line of its text, or above it if it doesn't fit below and there is more space above. Keeps it inside
	 * the visible part of the page. Closes it if its text was scrolled out of the field.
	 */
	#put() {
		const popup = this.#popup, el = this.#popup_node;
		if (!popup) return;
		const rect = this.#rect(popup.at), field = this.#node.getBoundingClientRect(), seen = visualViewport;
		if (rect.bottom < field.top || rect.top > field.bottom) return this.#close_popup();
		const left = seen?.offsetLeft ?? 0, top = seen?.offsetTop ?? 0, right = left + (seen?.width ?? innerWidth), bottom = top + (seen?.height ?? innerHeight);
		const below = bottom - rect.bottom - 8, above = rect.top - top - 8;
		el.style.maxHeight = "20rem";
		const high = el.offsetHeight, is_below = high <= below || below >= above;
		el.style.maxHeight = `min(20rem, ${Math.max(48, is_below ? below : above)}px)`;
		el.style.left = `${Math.max(left + 8, Math.min(rect.left, right - el.offsetWidth - 8))}px`;
		el.style.top = `${is_below ? rect.bottom + 2 : rect.top - 2 - el.offsetHeight}px`;
	}

	#close_popup() {
		this.#stop();
		this.#stop = nothing;
		if (!this.#popup) return;
		this.#popup = undefined;
		if (this.#popup_node.matches(":popover-open")) this.#popup_node.hidePopover();
		for (const name of ["aria-describedby", "aria-controls", "aria-activedescendant"]) this.#node.removeAttribute(name);
	}

	/** @param {string} text @param {Choice[]} choices @returns {Item[]} */
	#items_of(text, choices) {
		return choices.map(({ label, about, changes }) => {
			const place = places_in(text);
			return { label, about, changes: changes.map((one) => ({ from: place(one.from_byte), to: place(one.to_byte), text: one.text })) };
		});
	}

	/** @param {number} at @param {boolean} by_pointer @param {boolean} with_explanation */
	#show_about(at, by_pointer, with_explanation) {
		this.#close_popup();
		const text = this.#text, { name, ask } = this.#helping, found = this.#helping.wants().problems ? this.#found_at(at) : [], place = { name, text, at_byte: byte_of(text, at) };
		const word = (text.slice(Math.max(0, at - 200), at).match(/[\p{L}\p{N}_]*$/u)?.[0] ?? "").length;
		/** @type {Popup} */
		const popup = { kind: "about", text, at: found[0] ? this.#marked(found[0])[0] ?? at : at - word, caret: this.#node.selectionStart, found, about: [], items: [], active: -1, is_called: !by_pointer, by_pointer };
		let is_over = false, was_shown = false;
		const show = () => {
			if (is_over || text !== this.#text || (was_shown && this.#popup !== popup)) return;
			if (found.length + popup.about.length === 0) return;
			was_shown = true;
			this.#show(popup);
		};
		show();
		/** @type {Operation[]} */
		const running = [];
		this.#stop = () => {
			is_over = true;
			for (const one of running) one.cancel();
		};
		if (found.length > 0) running.push(ask(({ list_fixes }) => list_fixes(place, (result) => {
			if (result.discriminator !== "done") return;
			popup.items = this.#items_of(text, result.value.choices);
			show();
		})));
		if (with_explanation) running.push(ask(({ explain }) => explain(place, (result) => {
			if (result.discriminator !== "done") return;
			popup.about = result.value.about;
			show();
		})));
	}

	#fix() {
		const at = this.#node.selectionStart, found = this.#found_at(at), text = this.#text, { name, ask } = this.#helping;
		this.#close_popup();
		if (found.length === 0) return;
		const running = ask(({ list_fixes }) => list_fixes({ name, text, at_byte: byte_of(text, at) }, (result) => {
			if (result.discriminator !== "done" || text !== this.#text) return;
			const items = this.#items_of(text, result.value.choices);
			this.#show({ kind: "fixes", text, at: found[0]?.from ?? at, caret: at, found, about: [], items, active: items.length > 0 ? 0 : -1, is_called: true, by_pointer: false });
		}));
		this.#stop = () => running.cancel();
	}

	/** @param {number} by */
	#next_problem(by) {
		const node = this.#node, at = node.selectionStart, all = this.#found;
		const next = by > 0 ? all.find((one) => one.from > at) ?? all[0] : all.findLast((one) => one.from < at) ?? all.at(-1);
		if (!next) return;
		node.setSelectionRange(next.from, next.from);
		this.#show_in_view(next.from);
		this.#show_about(next.from, false, false);
	}

	/** Scrolls to a position, because browsers don't scroll to a selection that was set by a script. @param {number} at */
	#show_in_view(at) {
		const node = this.#node, rect = this.#rect(at), field = node.getBoundingClientRect();
		if (rect.top < field.top || rect.bottom > field.bottom) node.scrollTop += rect.top - field.top - field.height / 2;
		this.#follow();
	}

	/** @param {boolean} is_called */
	#suggest(is_called) {
		this.#stop();
		const node = this.#node, text = node.value, at = node.selectionStart, { name, ask } = this.#helping;
		const running = ask(({ complete }) => complete({ name, text, at_byte: byte_of(text, at) }, (result) => {
			if (text !== node.value || node.selectionStart !== at || document.activeElement !== node) return;
			const items = result.discriminator === "done" ? this.#items_of(text, result.value.choices) : [], only = items.length === 1 ? items[0]?.changes[0] : undefined;
			// Don't suggest only what is already there, unless the user requested suggestions.
			if (items.length === 0 || (only && !is_called && text.slice(only.from, only.to) === only.text)) return this.#close_popup();
			let begins = at;
			for (const { changes } of items) for (const { from, to } of changes) if (from <= at && at <= to) begins = Math.min(begins, from);
			this.#show({ kind: "completion", text, at: begins, caret: at, found: [], about: [], items, active: is_called ? 0 : -1, is_called, by_pointer: false });
		}));
		this.#stop = () => running.cancel();
	}

	/** @param {InputEvent | undefined} e */
	#typed(e) {
		const node = this.#node, popup = this.#popup;
		if (node.value !== this.#text) this.#changed();
		if (this.#is_taking || !this.#is_known || node.value.length > LONGEST) return;
		if (popup && popup.kind !== "completion") this.#close_popup();
		if (e?.isComposing || node.selectionStart !== node.selectionEnd) return this.#close_popup();
		if (popup?.kind === "completion") {
			if (node.selectionStart < popup.at || (node.selectionStart === popup.at && !popup.is_called)) return this.#close_popup();
			// The current suggestions are outdated, but stay visible until the new ones arrive.
			this.#suggest(popup.is_called);
		} else if (e?.inputType === "insertText" && /^[\w$"'\u0080-\uffff]/.test(e.data ?? "") && this.#helping.wants().completion) this.#suggest(false);
	}

	/** Closes the popup if the caret was moved. */
	#moved() {
		const popup = this.#popup, node = this.#node;
		if (!popup || popup.by_pointer || node.value !== popup.text) return;
		if (node.selectionStart !== popup.caret || node.selectionEnd !== popup.caret) this.#close_popup();
	}

	/** @param {number} index */
	#choose(index) {
		const popup = this.#popup, item = popup?.items[index], node = this.#node;
		if (!popup || !item || popup.text !== node.value || node.readOnly) return;
		const caret = popup.caret, last = item.changes.at(-1);
		this.#close_popup();
		node.focus();
		this.#is_taking = true;
		let after = caret;
		// Apply the last change first, so that the positions of the others stay valid.
		for (const { from, to, text } of item.changes.toReversed()) {
			node.setSelectionRange(from, to);
			// Unlike setRangeText, execCommand can be undone by the user and sends input events.
			if (from !== to || text !== "") document.execCommand(text === "" ? "delete" : "insertText", false, text);
			if (from <= caret && caret <= to) after = from + text.length;
			else if (to < caret) after += text.length - (to - from);
		}
		if (last) node.setSelectionRange(after, after);
		this.#is_taking = false;
	}

	// The pointer --------------------------------------------------------------------------------

	/** Returns the position of the character or underline under the pointer, or undefined if there is none. @param {PointerEvent} e */
	#place_at({ clientX: x, clientY: y }) {
		const is_on = (/** @type {number} */ at) => {
			const rect = this.#rect(at);
			return x >= rect.left && x <= rect.right && y >= rect.top && y <= rect.bottom;
		};
		const place = document.caretPositionFromPoint?.(x, y);
		if (place?.offsetNode === this.#node) return [place.offset, place.offset - 1].find((at) => at >= 0 && is_on(at));
		for (const mark of this.#over.children) {
			if ([...mark.getClientRects()].some((rect) => x >= rect.left && x <= rect.right && y >= rect.top && y <= rect.bottom + 2)) {
				const range = document.createRange();
				range.setStart(this.#over, 0);
				range.setEndBefore(mark);
				return range.toString().length;
			}
		}
		return undefined;
	}

	/** @param {PointerEvent} e */
	#hover(e) {
		if (e.pointerType !== "mouse" || e.buttons !== 0 || !this.#is_known || (this.#popup && !this.#popup.by_pointer)) return;
		clearTimeout(this.#hovers);
		this.#hovers = setTimeout(() => {
			const at = this.#place_at(e), wants = this.#helping.wants();
			if (at === undefined) return this.#leave();
			clearTimeout(this.#leaves);
			if (at === this.#hovered && this.#popup) return;
			this.#hovered = at;
			this.#show_about(at, true, wants.explanations);
		}, HOVER_MS);
	}

	#leave() {
		clearTimeout(this.#hovers);
		clearTimeout(this.#leaves);
		if (!this.#popup?.by_pointer) return;
		this.#leaves = setTimeout(() => { if (this.#popup?.by_pointer) this.#close_popup(); }, LEAVE_MS);
	}

	/** Shows the problems at the caret after a tap, because #hover only handles a mouse. */
	#tapped() {
		const at = this.#node.selectionStart;
		if (this.#found_at(at).length > 0) this.#show_about(at, false, false);
	}

	// Keys ---------------------------------------------------------------------------------------

	/** Handles a key. Returns false if it isn't for the help. @param {KeyboardEvent} e @returns {boolean} */
	key(e) {
		if (!this.#is_known || e.isComposing || e.metaKey) return false;
		const popup = this.#popup, named = `${e.ctrlKey ? "ctrl+" : ""}${e.altKey ? "alt+" : ""}${e.shiftKey ? "shift+" : ""}${e.code === "Space" ? "space" : e.key.toLowerCase()}`;
		if (popup && named === "escape") {
			this.#close_popup();
			return true;
		}
		if (popup && popup.kind !== "about" && popup.items.length > 0) {
			const last = popup.items.length - 1, { active } = popup;
			const to = named === "arrowdown" ? (active >= last ? 0 : active + 1) : named === "arrowup" ? (active <= 0 ? last : active - 1)
				: named === "pagedown" ? Math.min(last, active + PAGE) : named === "pageup" ? Math.max(0, active - PAGE) : undefined;
			if (to !== undefined) {
				this.#show({ ...popup, active: to });
				return true;
			}
			// While new suggestions are being loaded, the visible ones are for another text and can't be inserted.
			if ((named === "enter" || named === "tab") && active >= 0 && popup.text === this.#node.value) {
				this.#choose(active);
				return true;
			}
		}
		if (named === "ctrl+space") this.#suggest(true);
		else if (named === "ctrl+shift+space") this.#show_about(this.#node.selectionStart, false, true);
		else if (named === "ctrl+.") this.#fix();
		else if (named === "f8") this.#next_problem(1);
		else if (named === "shift+f8") this.#next_problem(-1);
		else return false;
		return true;
	}
}

/** The help of all text areas of a page. */
export class HelpedTexts {
	/** @type {Map<HTMLTextAreaElement, HelpedField>} */
	#all = new Map();

	/** @param {AbortSignal | undefined} signal */
	constructor(signal) {
		// Capture the keys before the page handles them, because it uses some of them too, such as Ctrl+Space.
		addEventListener("keydown", (e) => {
			if (!(e.target instanceof HTMLTextAreaElement) || !this.#all.get(e.target)?.key(e)) return;
			e.preventDefault();
			e.stopImmediatePropagation();
		}, signal ? { capture: true, signal } : { capture: true });
		signal?.addEventListener("abort", () => this.update([]));
	}

	/** @param {{ node: HTMLTextAreaElement, helping: Helping }[]} fields All current ones. The others are closed. */
	update(fields) {
		const wanted = new Map(fields.map(({ node, helping }) => [node, helping]));
		for (const [node, one] of this.#all) {
			const helping = wanted.get(node);
			if (helping && one.is_of(helping)) continue;
			one.close();
			this.#all.delete(node);
		}
		for (const [node, helping] of wanted) {
			const one = this.#all.get(node) ?? new HelpedField(node, helping);
			this.#all.set(node, one);
			one.update();
		}
	}
}
