# Boards

A board (also called a canvas or whiteboard) holds items and lines on a plane. The user asked for Excalidraw and tldraw files and "our own infinite and/or finite
canvas". `.excalidraw`, `.tldr` (tldraw) and `.canvas` (JSON Canvas) files are opened and edited in place, in windows and in the page. A format of our own is
optional for now. Collaboration isn't planned, but every change is data, so it could be sent elsewhere later.

## Design

- **A canvas is finite if its plane has a size.** A picture that is drawn on is a board with a size and the picture at the bottom. A board file has no size.
- **One model (`boards/board.lua`), one renderer, one set of tools.** Only saving differs: a picture gets the drawing burned in, a board file keeps the items.
- **An edit states the new value for one item.** Changes to other items that follow from it (lines that hold on to a moved item, what is in a frame) are more edits,
  made only in `boards/dependent_edits.lua`, so whoever receives edits needs no rules.
- **A format only reads and writes.** Writing changes only the bytes of what differs, so what the app doesn't understand is kept. A format lists what it can store
  (`supported_features`); JSON Canvas has no shapes, strokes or rotation, so those tools aren't offered there. If it can only store certain colors and sizes,
  `boards/storage_limits.lua` replaces others with the nearest ones when an edit is made, so what is shown is what will be saved.
- **A board can have pages.** One is shown at a time. Undoing a change on another page shows that page.
- **Unsaved changes are edits,** applied to whatever is in the file, also after another program changed it. A board and its text can't have unsaved changes at once.
- **In the page the computer reads the file** and sends the board as JSON: the readers work with byte positions, which JavaScript strings don't have.
- **No spatial index:** going through 20,000 items to find the visible ones takes 0.07 ms.
- **A file on a board is shown like a window whose surroundings are the board** instead of the desktop.
- **Kanban** groups items by a property and has no free positions, so it would be a layout of a search, not a board.

## What drags and keys do

- **Select:** click; Shift+click for more; a drag from empty space selects what is completely inside the area; Ctrl+A. Grouped items are selected together. A shape
  without a fill is only hit at its edge, a frame at its edge or name.
- **Pan:** the wheel (Ctrl+wheel zooms), or a drag with the middle button or with Space held. A finger that drags from empty space pans. In the page the middle
  button is the browser's.
- **Space+drag** pans from anywhere, also from an item and while a drawing tool is active. It is the binding `content:space+drag` of "pan view". While a board
  holds Space, whatever else Space is bound to runs when the key is released, and not at all after a drag. Windows doesn't report key releases to the app, so there
  the hold only ends when the window loses the focus.
- **Change:** drag to move (Shift: along one axis); handles to resize (Shift: in proportion); the handle above to rotate (Shift: 15° steps). Double-click or Enter
  edits an item's text, in a separate field. Delete removes items, never the file. Ctrl+D duplicates; arrow keys move by 1, with Shift by 10.
- **Lines:** dragging an end onto an item attaches it. An arrow attaches to the smallest shape at its end, filled or not, and to neither if both ends are in the same
  shape.
- **Drawing tools** (`drawings/drawing_tools.lua`) are the same for boards and pictures. A color or width chosen while items are selected changes them; otherwise it
  applies to what is drawn next. A double-click on empty space writes a text (on a JSON Canvas: a card).
- **Saving** happens only when the person saves.

## Copy and paste

The clipboard gets the selected items as a `Board` in JSON (`boards/copying.lua`) and their texts as plain text. The board's file format isn't used for this: it
would carry nothing that the model doesn't; a page has to fill the clipboard while the key press is handled, which rules out a round trip to the computer; and a
drawing on a picture has no file format. Excalidraw's own clipboard format is neither written nor read.

Not tried: a real browser's clipboard from a real key press, pasting onto a drawing over a picture in the page, items from the clipboard history, 20,000 items.

## Performance with large boards

Measured with 20,000 items:

- Opening takes about 350 ms, in slices of about 4 ms. Saving after all of them were changed takes 2.5 s, after four were changed 0.9 s.
- After a save the board is read again and all of it is drawn anew; the heap reaches about 400 MB meanwhile.
- All unsaved edits are written out again each time the window's state is kept, about 130 ms.
- Laying out text takes about 1 KB of memory for each character. So of each text only the first 50,000 characters are shown, and if more than 200 kB of text is
  visible at once, the texts behind are drawn as bars (`boards/displayed_text.lua`). A `.tldr` file with one text of 14 MB takes 320 MB instead of 2.5 GB.
- A step with more than 2,000 edits can't be undone after a restart, though its result is kept.

## Excalidraw

**Whether Excalidraw opens the files that the app writes isn't known.** What is written was only compared with a description of Excalidraw's checks
(`data/validate.ts`, `data/restore.ts`). To test: save a drawing in Excalidraw with two boxes, an arrow between them and text in a box; open it in the app; move,
duplicate and add items of every kind, change the text, save; open it in Excalidraw again. Nothing should be reported as invalid, and arrows should follow boxes.

Kept in the file, but shown or handled differently from Excalidraw:

| In the file | In the app |
|---|---|
| hand-drawn look (`roughness`, `seed`), hatching, dashes | clean lines, plain fills; the same look would mean porting rough.js |
| fonts | our font at the same size, so a text can be wider than its box in Excalidraw |
| arrow bindings | new ones are written the old way (`focus`, `gap`), which Excalidraw converts when loading (`restore.ts`) |
| elbow arrows | the end and the corner next to it move; no new route is found |
| pen pressure | not drawn |
| sticky notes | read as rectangles |

- Pictures are embedded as `data:` URLs, which adds a third to their size. Other files can't be embedded; a pasted one becomes a rectangle with a link.
- Excalidraw drops element types it doesn't know, so the app never writes one of its own.
- Not read: libraries (`.excalidrawlib`), drawings in Markdown (Obsidian's plugin), PNG and SVG exports.

## tldraw

tldraw's license doesn't allow taking over its code. It was only read for facts about the format, and `boards/tldraw/` was written independently. The npm package
`tldraw` 5.7.0 was used for tests: it accepted all files that the app wrote in tests with random edits of files of seven versions.

- **A `.tldr` file** is JSON with `tldrawFileFormatVersion` (1), a `schema` and a list of `records`: pages, shapes, bindings and assets. Shapes are positioned
  relative to their parent, rotated around their top left corner, and ordered by strings that are compared byte by byte (`order_keys.lua`).
- **Each type of record has its own version.** `schema` lists them (`recordVersions` in old files, `sequences` in new ones). tldraw refuses the whole file if a
  record has an unknown field or lacks one, so a new item gets exactly the fields that the file's versions have (`record_formats.lua`). A file with a newer
  version than `KNOWN_VERSIONS` is shown, but can't be changed. For a new version of tldraw, its changes go into that file.
- **What differs between versions:** text is plain, later nested JSON (`rich_text.lua`); the points of strokes are JSON, later base64 (`encoded_points.lua`);
  attached arrow ends are in the arrow, later in binding records.
- **Files of tldraw 1** (`document.pages`) are converted in memory. They keep their bytes until a change is saved; then the file has the current format.
- An arrow that is attached to a shape ends at its outline. tldraw doesn't store that point, so the app computes it (`arrow_geometry.lua`).

Kept in the file, but shown or handled differently from tldraw:

| In the file | In the app |
|---|---|
| videos, images that are only on the web | a placeholder; nothing is loaded from the web |
| hand-drawn look, hatching, pen pressure | clean lines, even fills in the average color of the hatching |
| fonts, and bold, lists or links in parts of a text | plain text in our font at the same size |
| frames that cut off their contents | all of each item is shown |
| arrowheads other than the usual arrow, arrow text beside the middle | a simple arrowhead, the text in the middle |
| highlighter | one layer with opacity 0.5; tldraw draws one behind and one in front of everything |
| images cut out as circles | rectangles |

- The app reports these as `display_losses` (not shown at all) and `display_differences`.
- Pages can't be created, renamed or deleted. Changing a text keeps the formatting of its unchanged paragraphs.
- Not read: tldraw's clipboard format, and the drawings in its PNG and SVG exports.

## Files and addresses on a board

**Built:** a text or code file on a JSON Canvas, in windows, is shown live by its usual viewer, if it isn't rotated, is visible and is at least 96 by 64 logical
pixels (`pdog/board_files.lua`). Everything else shows a preview. Excalidraw has no file items.

- It is opened by the same code as a window (`thing_window.open`, through `pdog/presentation.lua`), so actions, editing, undo and unsaved changes need no second
  implementation. A file that is also open in a window is the same text with the same history.
- Its text is laid out at the 100 % size and scaled with the board, so zooming doesn't rewrap it.
- A click selects the node and the wheel still moves the board, so nothing traps the pointer. A double-click or Enter gives the file the focus; Ctrl+E edits;
  Escape ends editing, and pressed again leaves the file.
- Only the focused file's controls are shown, so unsaved changes of another one aren't visible. Keys that the text doesn't use still reach the window's bindings.

**Not built:**

- Live files in the page (`pdog/embedded_viewer.lua` uses the window renderer, so the page needs its own nesting).
- Live models and films. A limit on live files (starting values to measure: 12, of these 2 films and 2 models, the closest to the middle), and closing files that
  have been out of view for 30 seconds, unless they are edited, unsaved or playing sound. Each film is an FFmpeg process and each model is geometry in memory.
- A sign on the card for unsaved changes.

A web address is a card, and a double-click opens the browser. Nothing is loaded by itself, as that would tell the site. A board on a board shows only its
preview. Relative paths in a JSON Canvas start at the vault (the closest folder above with `.obsidian`), otherwise at the board's folder.

## Also not built

- Controls for stacking order, dashes and rounded corners, and typing an item's text in place.
- "Save as Excalidraw drawing" for a picture with what is drawn on it (the picture embedded), and "Save as picture" for a board, which flattens it.
