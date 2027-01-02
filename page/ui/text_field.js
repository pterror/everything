// The state of a text field in a page: its text, and what the page should do with its element, such as focus it. The browser handles
// typing, the caret, undo and the clipboard. In a page, this replaces lua/ui/text_field.lua, which describes the functions.
// lua/annotated_lua/javascript/stands_in.lua checks that it has everything that compiled code can use.
import { ChangeLog } from "../object_store/change_tracking.js";
import { difference } from "../differences.js";
/** @import { Difference, Region } from "../differences.js" */
/** @typedef {import("../writing/syntax_highlighter.js").HighlightedRange} HighlightedRange */
/** @typedef {import("../text/folding.js").Folding} Folding */
/** @typedef {import("../text/virtualized_layout.js").ScrollPosition} ScrollPosition */

/** @typedef {{ anchor: number, caret: number }} Selection */
/** @typedef {"enter" | "escape" | "left"} EditingEndReason */
/**
 * A snapshot of a text, as in the Lua module. Here it is always a piece tree that consists of one piece, which is the whole text.
 * @typedef {import("../text/piece_tree.js").PieceTree} Version
 */
/** @param {string} text @returns {Version} */
export const create_content_from_text = (text) => ({ byte_count: bytes_of(text).length, height: 0, piece: text, start_byte: 0 });
/** @param {Version} version */
export const get_version_text = (version) => version.piece;
/**
 * Returns the text, or undefined if it is longer than `max_bytes` bytes in UTF-8.
 * @param {Version} version
 * @param {number} max_bytes
 */
export const find_text_up_to = (version, max_bytes) => version.byte_count <= max_bytes ? version.piece : undefined;
/** @param {Version} first @param {Version} second */
export const is_same = (first, second) => first.piece === second.piece;
/** Returns the first version unchanged. The Lua module makes the two versions share memory. @param {Version} version @param {Version} _other */
export const share_content = (version, _other) => version;

/**
 * An edit of lua/text/edit.lua.
 * @typedef {{ edit_category: string, replacements: { pos: number, removed: string, inserted: string }[], selections_before: Selection[], selections_after: Selection[], edited_at_ms: number }} Edit
 */
/**
 * The saved state, in the format of lua/ui/text_field.lua. The browser handles undo, so a page writes empty undo and redo stacks and
 * ignores those of a window.
 * @typedef {object} SavedFieldState
 * @property {Version} content
 * @property {number} anchor
 * @property {number} caret
 * @property {string} affinity
 * @property {Edit[]} undo_stack
 * @property {Edit[]} redo_stack
 */

/**
 * The options of lua/ui/text_field.lua. now_ms isn't used here.
 * @typedef {object} TextFieldOptions
 * @property {() => number} [now_ms]
 * @property {string | undefined} [text]
 * @property {Version | undefined} [content] Has precedence over `text`.
 * @property {boolean | undefined} [is_multiline]
 * @property {boolean | undefined} [is_editable]
 * @property {boolean | undefined} [is_password]
 * @property {((text: () => string) => void) | undefined} [on_text_changed] Called when the text has changed, but not for the initial text.
 */

/**
 * Settings for editing code. A page only stores them.
 * @typedef {{ line_comment_marker?: string | undefined, block_comment_markers?: string[] | undefined, default_indentation?: string | undefined, block_words?: unknown }} CodeOptions
 */
/** @typedef {{ from_byte: number, to_byte: number, text: string }} QuotedTextRange */
/** @typedef {{ text_range: QuotedTextRange, line_number: number }} LocatedTextRange */
/** @typedef {(told: (highlighted_ranges: HighlightedRange[]) => void) => (() => void) | undefined} ReadOutlineFunction */
/**
 * A part of the text that is drawn as a unit, in bytes. name_end_byte: After its name.
 * @typedef {{ start_byte: number, name_end_byte: number, end_byte: number }} Token
 */
/** @typedef {{ list_tokens_in_range: (from: number, to: number) => Token[] }} Tokens */

// ignoreBOM: Keep a byte order mark at the start, because positions count it.
const encoder = new TextEncoder(), decoder = new TextDecoder("utf-8", { ignoreBOM: true });
/** The text that was last encoded, and its UTF-8. @type {{ text: string, bytes: Uint8Array }} */
let encoded = { text: "", bytes: new Uint8Array() };
/** @param {string} text */
function bytes_of(text) {
	if (encoded.text !== text) encoded = { text, bytes: encoder.encode(text) };
	return encoded.bytes;
}

/**
 * The text of a field, `edited_text`. Replaces Text of lua/text/edit.lua and has the members that compiled code uses. Positions are
 * offsets in UTF-8 bytes, as there. The undo and redo stacks are always empty, because the browser handles undo.
 */
class Text {
	/** Shared by all fields that show the same text. @type {{ text: string }} */
	#shared;

	/**
	 * @param {string} text
	 * @param {boolean} multiline
	 * @param {Text | undefined} beside Another text to share the content with, instead of `text`.
	 */
	constructor(text, multiline, beside) {
		this.#shared = beside ? beside.#shared : { text };
		this.multiline = multiline;
		/** Whether the text is a password. It's hidden, and can't be copied or saved. */
		this.password = beside?.password ?? false;
		/** Select the whole text when the element receives the focus. */
		this.is_selected = false;
		/** Called after each change of the text. @type {((how: string, edit: undefined) => void) | undefined} */
		this.on_edit_history_changed = undefined;
		/**
		 * In a window, called when an edit can't be undone or redone. Never called here.
		 * @type {((is_redo: boolean) => void) | undefined}
		 */
		this.on_history_step_failed = undefined;
		/** @type {Edit[]} */
		this.undo_stack = [];
		/** @type {Edit[]} */
		this.redo_stack = [];
		/** The selection, as of the last call of Field.note or a change by the program. */
		this.anchor = 0;
		this.caret = 0;
	}

	get text() {
		return this.#shared.text;
	}
	set text(text) {
		this.#shared.text = text;
	}

	select_all() {
		this.is_selected = true;
	}

	/** @param {number} from @param {number} to */
	get_text_range(from, to) {
		return decoder.decode(bytes_of(this.text).slice(from, to));
	}

	/** @returns {[number, number]} */
	selection() {
		return [this.anchor, this.caret];
	}

	/** In a window, groups edits into one undo step. Has no effect here. @param {boolean} _is_grouping @param {boolean} _should_undo_group */
	set_edit_grouping(_is_grouping, _should_undo_group) {}

	/** @param {string} text */
	set_text(text) {
		this.text = text;
	}

	/** @param {string} text */
	reset_text(text) {
		this.text = text;
	}

	/** Stops sharing the text with other fields. */
	detach() {
		this.#shared = { text: this.#shared.text };
	}
}

export class Field {
	/** @type {boolean} */
	#is_multiline;
	/** All fields that show this text. If no other one does, empty or only this one. @type {Field[]} */
	linked_fields = [];
	/** Only used in windows. A page shows the result of `difference` beside the text. @type {undefined} */
	comparison = undefined;
	/** Only used in windows, which compare in steps. @type {undefined} */
	cancel_change_marking = undefined;
	/** @type {undefined} */
	stop_following_edits = undefined;
	/** Only used in windows: the layout of the text. @type {undefined} */
	styled_editor = undefined;
	/** Only used in windows: which lines are folded. @type {Folding | undefined} */
	folding = undefined;
	/** Only used in windows: what replaces and suggests text while a person types. @type {undefined} */
	typed_text_assistance = undefined;
	/** Only used in windows. */
	is_preparing_source_code_detection = false;
	/** Where a window scrolls to when it first shows the field. Not used here. @type {ScrollPosition | undefined} */
	initial_scroll_position = undefined;
	#is_editable;
	/** @type {string | undefined} */
	#base;
	/**
	 * The last result of `difference`, and what it was calculated from.
	 * @type {{ base: string, text: string, is: Difference } | undefined}
	 */
	#difference;

	/**
	 * @param {TextFieldOptions} options
	 * @param {SavedFieldState | undefined} saved
	 * @param {Field} [beside] Another field that shows the same text.
	 */
	constructor(options, saved, beside) {
		this.#is_multiline = beside ? beside.is_multiline() : options.is_multiline ?? false;
		this.#is_editable = options.is_editable ?? true;
		this.changes = new ChangeLog();
		this.on_text_changed = options.on_text_changed;
		this.edited_text = new Text(saved?.content.piece ?? options.content?.piece ?? options.text ?? "", this.#is_multiline, beside?.edited_text);
		if (options.is_password) this.edited_text.password = true;
		if (beside) this.linked_fields = beside.linked_fields;
		if (beside && this.linked_fields.length === 0) this.linked_fields.push(beside);
		if (beside) this.linked_fields.push(this);
		/** @type {import("../writing/syntax_highlighter.js").HighlightingSession | undefined} */
		this.live_highlighting = undefined;
		/** @type {ReadOutlineFunction | undefined} */
		this.read_outline = undefined;
		/** Whether page/edited.js has to scroll to the selection. */
		this.is_caret_reveal_requested = false;
		/** Set by set_code_options; undefined if the text isn't code. @type {CodeOptions | undefined} */
		this.code_options = undefined;
		/** Provides problems, suggestions and explanations. @type {import("../helped.js").Helping | undefined} */
		this.help = undefined;
		/** Starts editing a read-only field after a double click. Returns whether it did. @type {(() => boolean) | undefined} */
		this.try_begin_editing = undefined;
		/** Opens the search bar for this field, with "find", "replace" or "line". @type {((what: string) => void) | undefined} */
		this.open_search = undefined;
		/** True from a request for the focus until the element has received it. */
		this.is_focus_requested = false;
		/** Set by set_token_reader. @type {Tokens | undefined} */
		this.token_provider = undefined;
		/** Set by mark_changes_since. Line numbers are those of page/differences.js. @type {{ readonly regions: Region[] } | undefined} */
		this.change_marks = undefined;
		/** `edit_revision` changes with the text or whether it can be edited, `highlight_revision` with coloring, change marks and tokens. */
		this.edit_revision = 0;
		this.highlight_revision = 0;
		this.last_recorded_content = this.edited_text.text;
		if (saved) [this.edited_text.anchor, this.edited_text.caret] = [saved.anchor, saved.caret];
		/** Whether the element has the saved selection. */
		this.is_back = !saved;
	}

	/** Separates this field from the others that show the text. Call this when it isn't shown anymore. */
	detach() {
		this.edited_text.detach();
		const at = this.linked_fields.indexOf(this);
		if (at >= 0) this.linked_fields.splice(at, 1);
		this.linked_fields = [];
	}

	/** Returns undefined for a password, which must never be saved. @returns {SavedFieldState | undefined} */
	create_saved_state() {
		if (this.edited_text.password) return undefined;
		const [anchor, caret] = this.edited_text.selection();
		return { content: create_content_from_text(this.edited_text.text), anchor, caret, affinity: "down", undo_stack: [], redo_stack: [] };
	}

	/**
	 * Stores the selection of the element for create_saved_state().
	 * @param {HTMLInputElement | HTMLTextAreaElement} node
	 */
	note({ value, selectionStart, selectionEnd, selectionDirection }) {
		/** Converts a UTF-16 position to a byte offset. @param {number | null} at */
		const bytes = (at) => new TextEncoder().encode(value.slice(0, at ?? 0)).length;
		const from = bytes(selectionStart), to = bytes(selectionEnd);
		[this.edited_text.anchor, this.edited_text.caret] = selectionDirection === "backward" ? [to, from] : [from, to];
	}

	/**
	 * Sets the element's selection to the stored one, if it was changed since the element last received it.
	 * @param {HTMLInputElement | HTMLTextAreaElement} node
	 */
	select_again(node) {
		if (this.is_back) return;
		this.is_back = true;
		const bytes = new TextEncoder().encode(node.value);
		const [anchor, caret] = this.edited_text.selection().map((at) => decoder.decode(bytes.slice(0, at)).length);
		if (anchor === undefined || caret === undefined) return;
		node.setSelectionRange(Math.min(anchor, caret), Math.max(anchor, caret), caret < anchor ? "backward" : "forward");
	}

	/**
	 * Sets the selection, in bytes. Returns false and changes nothing if a position is outside of the text or inside a character.
	 * @param {number} anchor
	 * @param {number} caret
	 */
	select(anchor, caret) {
		const bytes = new TextEncoder().encode(this.edited_text.text);
		if (![anchor, caret].every((at) => Number.isInteger(at) && at >= 0 && at <= bytes.length && ((bytes[at] ?? 0) & 0xc0) !== 0x80)) return false;
		[this.edited_text.anchor, this.edited_text.caret] = [anchor, caret];
		this.is_back = false;
		return true;
	}

	/** Scrolls the caret into view as soon as the field is shown, without focusing the field. */
	reveal_caret() {
		this.is_caret_reveal_requested = true;
		this.record_change();
	}

	/** @returns {[number, number]} */
	get_selection() {
		return this.edited_text.selection();
	}

	/**
	 * Returns the selected text for the clipboard, or undefined if nothing is selected or the text is a password.
	 * should_cut: Remove it, if the text can be edited.
	 * @param {boolean} should_cut
	 */
	copy_selection(should_cut) {
		const [anchor, caret] = this.get_selection(), from = Math.min(anchor, caret), to = Math.max(anchor, caret);
		if (from === to || this.edited_text.password) return undefined;
		const bytes = new TextEncoder().encode(this.edited_text.text), text = decoder.decode(bytes.slice(from, to));
		if (should_cut && this.#is_editable) {
			this.update_text(decoder.decode(bytes.slice(0, from)) + decoder.decode(bytes.slice(to)));
			this.select(from, from);
			// The browser can only undo changes to a focused field (`write` in page/native.js).
			this.request_focus();
		}
		return text;
	}

	/** @param {string} text */
	update_text(text) {
		if (text === this.edited_text.text) return;
		this.edited_text.set_text(text);
		this.record_change();
	}

	/** @param {Version} version */
	update_content(version) {
		this.update_text(version.piece);
	}

	/** Always undefined, because the element keeps its scroll position itself. @returns {ScrollPosition | undefined} */
	find_scroll_position() {
		return undefined;
	}

	/** Always false, because the browser handles undo. @param {boolean} _is_forth */
	can_undo_or_redo(_is_forth) {
		return false;
	}

	/** @param {boolean} _is_forth */
	undo_or_redo(_is_forth) {
		return false;
	}

	get_text() {
		this.changes.record_read("");
		return this.edited_text.text;
	}

	/** Returns the length in bytes. */
	get_byte_count() {
		return new TextEncoder().encode(this.edited_text.text).length;
	}

	is_multiline() {
		return this.#is_multiline;
	}

	/** @param {TextFieldOptions} options */
	update_options(options) {
		this.on_text_changed = options.on_text_changed;
		if (options.is_editable !== undefined) this.set_editable(options.is_editable);
	}

	/** Returns whether the user can edit the text. */
	is_editable() {
		this.changes.record_read("");
		return this.#is_editable;
	}

	/** @param {boolean} is_editable */
	set_editable(is_editable) {
		if (this.#is_editable === is_editable) return;
		this.#is_editable = is_editable;
		this.record_change();
	}

	/** Sets the syntax highlighting, which page/colored.js draws. @param {import("../writing/syntax_highlighter.js").HighlightingSession | undefined} colored */
	set_highlighting_session(colored) {
		this.live_highlighting = colored;
		this.record_highlight_change();
	}

	/** Returns a number that changes when only colors, change marks or tokens have changed. */
	get_highlight_revision() {
		this.changes.record_read("");
		return this.highlight_revision;
	}

	/** Notifies the readers of this field that colors, change marks or tokens have changed. */
	record_highlight_change() {
		this.highlight_revision++;
		this.changes.record_change("");
	}

	/** Returns a number that changes with each edit. */
	get_edit_revision() {
		this.changes.record_read("");
		return this.edit_revision;
	}

	/** @param {import("../helped.js").Helping | undefined} help */
	set_help(help) {
		this.help = help;
		this.changes.record_change("");
	}

	/**
	 * Sets the text that `difference` compares the current text with. undefined: none.
	 * @param {Version | undefined} base
	 * @param {unknown} [_how] Not used: a page compares exactly.
	 * @param {unknown} [_colored] Not used: a page doesn't show the colors of the base.
	 */
	compare_with(base, _how, _colored) {
		this.#base = base?.piece;
		this.changes.record_change("");
	}

	/**
	 * Sets `change_marks` to the lines that differ from another text, also after later edits. undefined: none.
	 * @param {Version | undefined} base
	 * @param {(run: () => void) => void} _later Not used: `change_marks.regions` is calculated when it is read.
	 */
	mark_changes_since(base, _later) {
		/** @type {{ text: string, regions: Region[] } | undefined} */
		let last;
		const on = this.edited_text;
		if (base === undefined) this.change_marks = undefined;
		else {
			this.change_marks = {
				get regions() {
					if (last?.text !== on.text) last = { text: on.text, regions: difference(base.piece, on.text).regions };
					return last.regions;
				},
			};
		}
		this.record_highlight_change();
	}

	/**
	 * Replaces a range of bytes and puts the caret after the new text. Returns false if the range is invalid or the text can't be edited.
	 * @param {number} from
	 * @param {number} to
	 * @param {string} text
	 */
	replace_range(from, to, text) {
		const bytes = bytes_of(this.edited_text.text);
		if (!this.#is_editable || from < 0 || to < from || to > bytes.length) return false;
		this.edited_text.set_text(decoder.decode(bytes.slice(0, from)) + text + decoder.decode(bytes.slice(to)));
		const after = from + encoder.encode(text).length;
		[this.edited_text.anchor, this.edited_text.caret] = [after, after];
		this.is_back = false;
		this.record_change();
		return true;
	}

	/** Only used in windows: a page doesn't replace or suggest text while a person types. @param {unknown} _typed_text_assistance */
	set_typed_text_assistance(_typed_text_assistance) {}
	/** Only used in windows. @returns {boolean} */
	apply_typed_text_replacers() {
		return false;
	}
	/** Only used in windows. @param {number} _caret @returns {never[]} */
	list_typed_text_suggestions(_caret) {
		return [];
	}
	/** Only used in windows. @param {number} _byte_offset @returns {boolean} */
	is_byte_offset_in_source_code(_byte_offset) {
		return this.code_options !== undefined;
	}

	/**
	 * Sets a function that finds the parts of the text to draw as units, such as the conditions of a search. It is called again when the
	 * text has changed. undefined: none.
	 * @param {((text: string) => Token[]) | undefined} read
	 */
	set_token_reader(read) {
		/** @type {{ text: string, tokens: Token[] } | undefined} */
		let last;
		const on = this.edited_text;
		if (!read) this.token_provider = undefined;
		else {
			this.token_provider = {
				list_tokens_in_range(from, to) {
					if (last?.text !== on.text) last = { text: on.text, tokens: read(on.text) };
					return last.tokens.filter((one) => one.start_byte <= to && one.end_byte >= from);
				},
			};
		}
		this.record_highlight_change();
	}
	/** @returns {Difference | undefined} */
	difference() {
		const text = this.get_text(), base = this.#base;
		if (base === undefined) return this.#difference = undefined;
		if (this.#difference?.base !== base || this.#difference.text !== text) this.#difference = { base, text, is: difference(base, text) };
		return this.#difference.is;
	}
	/**
	 * In a window, moves the caret to the first difference. Has no effect here: lua/browser_client/bar.lua shows the differences beside the
	 * text.
	 */
	select_first_change() {}
	/** Sets the settings for editing code. Only windows indent automatically so far. @param {CodeOptions} code_options */
	set_code_options(code_options) {
		this.code_options = code_options;
	}

	/** Sets the function that lists what the text defines. @param {ReadOutlineFunction} read_outline */
	set_outline_reader(read_outline) {
		this.read_outline = read_outline;
	}

	/**
	 * Returns the line (from 1) and the text of each range, without whitespace at the end.
	 * @param {HighlightedRange[]} highlighted_ranges In the order of the text.
	 * @param {number} max_bytes Maximum number of bytes of each text.
	 */
	list_mark_locations(highlighted_ranges, max_bytes) {
		const bytes = new TextEncoder().encode(this.edited_text.text);
		let at = 0, line = 1;
		return highlighted_ranges.map(({ start_byte, end_byte }) => {
			for (; at < start_byte; at++) if (bytes[at] === 10) line++;
			const text = decoder.decode(bytes.slice(start_byte, Math.min(end_byte, start_byte + max_bytes))).trimEnd();
			return { line_number: line, text_range: { from_byte: start_byte, to_byte: start_byte + new TextEncoder().encode(text).length, text } };
		});
	}

	/**
	 * Selects a range, scrolls to it and requests the focus. If the range contains another text by now, selects the nearest occurrence of
	 * `text`, or only puts the caret there if there is none.
	 * @param {QuotedTextRange} place
	 */
	select_quoted_text({ from_byte, to_byte, text }) {
		const whole = this.edited_text.text, bytes = bytes_of(whole);
		if (to_byte > bytes.length || this.edited_text.get_text_range(from_byte, to_byte) !== text) {
			/** Returns whether a byte offset is inside a character. @param {number} at */
			const is_inside = (at) => ((bytes[at] ?? 0) & 0xc0) === 0x80;
			let start = Math.min(from_byte, bytes.length);
			while (is_inside(start)) start++;
			const index = decoder.decode(bytes.subarray(0, start)).length;
			const after = whole.indexOf(text, index), before = index > 0 ? whole.lastIndexOf(text, index - 1) : -1;
			/** Converts a UTF-16 position to a byte offset. @param {number} at */
			const byte_offset = (at) => encoder.encode(whole.slice(0, at)).length;
			const is_before = before >= 0 && (after < 0 || from_byte - byte_offset(before) <= byte_offset(after) - from_byte);
			const nearest = is_before ? before : after;
			from_byte = nearest >= 0 ? byte_offset(nearest) : Math.min(from_byte, bytes.length);
			while (is_inside(from_byte)) from_byte--;
			to_byte = nearest >= 0 ? from_byte + encoder.encode(text).length : from_byte;
		}
		if (!this.select(from_byte, to_byte)) return;
		this.is_caret_reveal_requested = true;
		this.request_focus();
	}

	get_content() {
		return create_content_from_text(this.edited_text.text);
	}
	/** @param {Version} version */
	has_content(version) {
		return this.edited_text.text === version.piece;
	}
	/** @param {Version} _version */
	share_content_with(_version) {}
	/** @param {Version} _version */
	retain_content(_version) {}

	#record_own_change() {
		this.edit_revision++;
		this.changes.record_change("");
		const { text } = this.edited_text;
		if (text === this.last_recorded_content) return;
		this.last_recorded_content = text;
		this.edited_text.on_edit_history_changed?.("typed", undefined);
		this.on_text_changed?.(() => text);
	}

	/** Must be called after a change of `edited_text`. Notifies the readers of this field and of the others that show the text. */
	record_change() {
		this.#record_own_change();
		for (const one of this.linked_fields.filter((one) => one !== this && one.edited_text.text !== one.last_recorded_content)) one.#record_own_change();
	}

	request_focus() {
		this.is_focus_requested = true;
		this.record_change();
	}
}
