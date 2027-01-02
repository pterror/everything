// The functions that lua/browser_client/dom_renderer.lua needs in JavaScript: they use UTF-16 positions, functions that not all browsers
// have, or the modules for text fields.
import { ColoredTexts } from "./colored.js";
import { EditedTexts } from "./edited.js";
import { HelpedTexts } from "./helped.js";
import { TokenedTexts } from "./tokened.js";
import { SvgDisplayList } from "./drawings/svg_display_list.js";
/** @import { Field } from "./ui/text_field.js" */
/** @import { PageElement } from "./ui/page_description.js" */

/** @typedef {HTMLInputElement | HTMLTextAreaElement} Text */

/**
 * Sets the text of a field. If it is a focused, editable text area, only replaces the part that differs, so that the browser can undo
 * it and the selection and scroll position are kept. Page handlers don't receive input events for that.
 * @param {Text} node
 * @param {string} text
 */
function write(node, text) {
	if (node instanceof HTMLTextAreaElement && node.ownerDocument.activeElement === node && !node.disabled && !node.readOnly) {
		const before = node.value, most = Math.min(before.length, text.length);
		let from = 0, same = 0;
		while (from < most && before[from] === text[from]) from++;
		// Don't split a surrogate pair.
		if (/[\uD800-\uDBFF]/.test(before[from - 1] ?? "")) from--;
		while (same < most - from && before[before.length - 1 - same] === text[text.length - 1 - same]) same++;
		if (/[\uDC00-\uDFFF]/.test(before[before.length - same] ?? "")) same--;
		const to = before.length - same, inserted = text.slice(from, text.length - same), top = node.scrollTop;
		const { selectionStart, selectionEnd, selectionDirection } = node;
		/** Converts a position in the old text to the new text. @param {number} at */
		const moved = (at) => at <= from ? at : at >= to ? at + text.length - before.length : from + inserted.length;
		/** Hides the input events, because the user hasn't typed this. @param {Event} e */
		const hush = (e) => e.stopImmediatePropagation();
		addEventListener("input", hush, { capture: true });
		addEventListener("beforeinput", hush, { capture: true });
		node.setSelectionRange(from, to);
		document.execCommand(inserted === "" ? "delete" : "insertText", false, inserted);
		removeEventListener("input", hush, { capture: true });
		removeEventListener("beforeinput", hush, { capture: true });
		node.setSelectionRange(moved(selectionStart), moved(selectionEnd), selectionDirection);
		node.scrollTop = top;
	}
	if (node.value !== text) node.value = text;
}

export const native = {
	write,
	put(/** @type {Element} */ parent, /** @type {Element} */ node, /** @type {Element | undefined} */ before) {
		// moveBefore keeps the state of the element, such as the focus and loaded content.
		if (parent.isConnected && node.isConnected && "moveBefore" in parent) parent.moveBefore(node, before ?? null);
		else parent.insertBefore(node, before ?? null);
	},
	when_idle: typeof requestIdleCallback === "function" ? (/** @type {() => void} */ work) => void requestIdleCallback(work) : (/** @type {() => void} */ work) => void setTimeout(work, 50),
	coalesced: (/** @type {PointerEvent} */ e) => e.getCoalescedEvents?.().slice(0, -1) ?? [],
	draw_over(/** @type {Element} */ svg, /** @type {{ draw: any }} */ over, /** @type {number} */ w, /** @type {number} */ h, /** @type {unknown} */ seen) {
		const list = new SvgDisplayList();
		over.draw(list, w, h, undefined, { visible_box: seen, scale: devicePixelRatio });
		list.update_svg(svg);
	},
	texts(/** @type {AbortSignal} */ signal) {
		const edited = new EditedTexts(), colored = new ColoredTexts(), helped = new HelpedTexts(signal), tokened = new TokenedTexts();
		signal.addEventListener("abort", () => {
			edited.close();
			colored.close();
			tokened.close();
		});
		return (/** @type {{ node: HTMLElement, thing: PageElement }[]} */ all) => {
			edited.update(all.flatMap(({ node, thing }) => node instanceof HTMLTextAreaElement && thing.discriminator === "field" && thing.display_options ? [{ node, field: thing.text_field, shows: thing.display_options, numbers: thing.has_line_numbers === true }] : []));
			colored.update(all.flatMap(({ node, thing }) => {
				const coloring = node instanceof HTMLInputElement ? undefined : thing.discriminator === "field" ? thing.text_field.live_highlighting : thing.discriminator === "text" ? thing.live_highlighting : undefined;
				return coloring ? [{ node, coloring }] : [];
			}));
			tokened.update(all.flatMap(({ node, thing }) => {
				const tokens = thing.discriminator === "field" ? thing.text_field.token_provider : undefined;
				return tokens && (node instanceof HTMLInputElement || node instanceof HTMLTextAreaElement) ? [{ node, tokens }] : [];
			}));
			helped.update(all.flatMap(({ node, thing }) => {
				const helping = node instanceof HTMLTextAreaElement && thing.discriminator === "field" ? thing.text_field.help : undefined;
				return helping ? [{ node: /** @type {HTMLTextAreaElement} */ (node), helping }] : [];
			}));
		};
	},
	/**
	 * Runs `change`, which can replace the elements in `node`. What is selected in it stays selected if its text is still the same.
	 * @param {Element} node
	 * @param {() => void} change
	 */
	keep_selection(node, change) {
		const selection = getSelection(), text = node.textContent;
		if (!selection || !node.contains(selection.anchorNode) && !node.contains(selection.focusNode)) return change();
		const end_of = (/** @type {Node | null} */ inside, /** @type {number} */ offset) => {
			if (!inside || !node.contains(inside)) return { inside, offset };
			const range = document.createRange();
			range.setStart(node, 0);
			range.setEnd(inside, offset);
			return { inside: undefined, offset: range.toString().length };
		};
		const anchor = end_of(selection.anchorNode, selection.anchorOffset), focus = end_of(selection.focusNode, selection.focusOffset);
		change();
		if (node.textContent !== text) return;
		const place_of = (/** @type {{ inside: Node | null | undefined, offset: number }} */ end) => {
			if (end.inside !== undefined) return end;
			const walker = document.createTreeWalker(node, NodeFilter.SHOW_TEXT);
			let left = end.offset, inside = /** @type {Node} */ (node), length = 0;
			while (walker.nextNode()) {
				inside = walker.currentNode;
				length = inside.textContent?.length ?? 0;
				if (left <= length) return { inside, offset: left };
				left -= length;
			}
			return { inside, offset: length };
		};
		const from = place_of(anchor), to = place_of(focus);
		if (from.inside && to.inside) selection.setBaseAndExtent(from.inside, from.offset, to.inside, to.offset);
	},
	select_again: (/** @type {Text} */ node, /** @type {Field} */ field) => field.select_again(node),
	note: (/** @type {Text} */ node, /** @type {Field} */ field) => field.note(node),
	take_focus(/** @type {Text} */ node, /** @type {Field} */ field) {
		node.focus();
		if (field.edited_text.is_selected) node.select();
		field.edited_text.is_selected = false;
	},
	typed(/** @type {Text} */ node, /** @type {Field} */ field) {
		field.edited_text.text = node.value;
		field.record_change();
	},
};
