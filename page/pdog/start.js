// Starts the page: passes `window` and the parts that are written in JavaScript to its composition root, lua/browser_client/startup/main.lua.
import start from "../browser_client/startup/main.js";
import { native } from "../native.js";
import { bytes_from_text, text_from_bytes } from "../web/bytes.js";
import { is_cached_only_requested } from "../web/stale_while_revalidate.js";
import drawing_documents from "./drawing_documents.js";
import { create_formatted_text_converter } from "./startup/formatted_text_nodes.js";
/** @typedef {import("../browser_client/javascript_modules.js").Parts} Parts */

const picture_of = (/** @type {string} */ svg, /** @type {number} */ w, /** @type {number} */ h) => ({ url: URL.createObjectURL(new Blob([svg], { type: "image/svg+xml" })), width: w, height: h });

/** The Bridge of lua/browser_client/javascript_modules.lua, for lua/browser_client/presentation.lua. */
const bridge = {
	native, picture_of, formatted_text_converter: create_formatted_text_converter(() => undefined),
	addressed: (/** @type {unknown} */ pictures) => pictures,
	document_in: (/** @type {import("../pdog/viewer.js").View} */ view, /** @type {string} */ name) => view.documents?.(name),
	difference: (/** @type {import("../ui/text_field.js").Field} */ field) => field.difference(),
	read_only: (/** @type {import("../ui/page_description.js").FieldElement} */ { key, style_rule, font_family, text_field }) => ({ discriminator: "text", key, style_rule, font_family, text: text_field.get_text(), live_highlighting: text_field.live_highlighting }),
	is_text: (/** @type {EventTarget | undefined} */ node) => node instanceof HTMLInputElement || node instanceof HTMLTextAreaElement,
	is_read_only: (/** @type {EventTarget | undefined} */ node) => (node instanceof HTMLInputElement || node instanceof HTMLTextAreaElement) && node.readOnly,
	show_line(/** @type {HTMLTextAreaElement} */ node, /** @type {number} */ line) {
		const lines = node.value.split("\n"), from = lines.slice(0, line - 1).reduce((sum, one) => sum + one.length + 1, 0);
		node.focus();
		node.setSelectionRange(from, from + (lines[line - 1]?.length ?? 0));
		// Browsers differ in whether setting a selection scrolls, so scroll there. If long lines are wrapped, the position is only
		// approximate.
		node.scrollTop = (line - 0.5) / lines.length * node.scrollHeight - node.clientHeight / 2;
	},
};

/**
 * The Parts of lua/browser_client/javascript_modules.lua. Images have a URL instead of pixels, and a text field has its text as a
 * string, so the types differ from those in Lua.
 * @type {any}
 */
const parts = {
	bytes: { bytes_of: bytes_from_text, text_of: text_from_bytes }, is_old_wanted: is_cached_only_requested, bridge, picture_of,
	// Only the font size of the settings is applied here.
	person_of: (/** @type {() => import("./theme.js").Theme} */ seen) => ({ is_right_to_left: false, has_font_weights: true, get_text_style: (/** @type {number} */ size) => ({ size: size * (seen().font?.size_scale ?? 1) }) }),
	help_with: (/** @type {import("../ui/text_field.js").Field} */ field, /** @type {import("../browser_client/javascript_modules.js").Helping} */ helping) => field.set_help(helping),
	canvas_shown: (/** @type {() => unknown} */ is, /** @type {(w: number, h: number) => void} */ wants, /** @type {(node: HTMLCanvasElement) => void} */ put) => ({ is, put, wants }),
	put_there: (/** @type {(node: HTMLElement) => void} */ put) => ({ is: () => ({ role: "document" }), put, wants() {} }),
	picture_at: (/** @type {string} */ address, /** @type {number} */ w, /** @type {number} */ h) => ({ url: address, width: w, height: h }),
	image_of(/** @type {string} */ address, /** @type {(image: { url: string, width: number, height: number } | undefined) => void} */ told) {
		// The Content-Security-Policy of the page (lua/web/server.lua) allows blob: but not data: URLs for images.
		const [, type, content] = /^data:(image\/[^,;]+)[^,]*;base64,(.*)$/s.exec(address) ?? [];
		if (type === undefined || content === undefined) return told(undefined);
		/** @type {string} */
		let own;
		try {
			own = URL.createObjectURL(new Blob([Uint8Array.from(atob(content), (one) => one.charCodeAt(0))], { type }));
		} catch {
			return told(undefined);
		}
		const image = new Image();
		image.src = own;
		image.decode().then(() => told({ url: own, width: image.naturalWidth || 300, height: image.naturalHeight || 150 }), () => {
			URL.revokeObjectURL(own);
			told(undefined);
		}).catch(reportError);
	},
	let_go: (/** @type {{ url: string }} */ { url }) => URL.revokeObjectURL(url),
	drawing_documents,
};
start(window, /** @type {Parts} */ (parts));
