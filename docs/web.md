# One UI for windows and web pages

A UI is described once, by meaning rather than by boxes (`ui.page_description`, with its appearance as data in `ui.style_sheets`). `ui.window_renderer` displays it in a window. `ui.page` and `ui.markup` turn it into HTML and CSS of the kind a person would write: real buttons, tables and dialogs, readable without scripts. In a page the UI code runs in the browser (javascript.md), and the data stays with the program.

Alternatives that don't work: running our layout in the browser produces absolutely positioned boxes without meaning; attaching layout to each element produces nested `div`s; HTML and CSS as the source would require implementing CSS for windows.

Rules for the description:

- Add a kind of element only if HTML has an element, or the ARIA practices a pattern, for it.
- Actions are named functions with `shortcuts`, not handlers for raw input, so the browser knows in advance which keys are taken.
- A style sheet refers to pictures by name, never by address, so a style sheet from someone else can't cause requests.
- A new layout in `lua/ui/layouts/` needs both a window and a CSS implementation.
- Style sheets differ from CSS on purpose, to avoid common mistakes: the last matching rule wins, without specificity; there are no margins, only padding and gaps; only text properties are inherited; borders take up space; lengths are multiples of the user's text size.
- A multi-finger gesture needs an alternative, such as buttons (WCAG 2.5.1), and so does dragging (WCAG 2.5.7).

## Large tables in pages

Up to 30,000 rows, all of them are real elements, so the browser's search, printing and screen readers have the whole table. `lua/browser_client/table_rows.lua` groups them in `tbody` elements with `content-visibility: auto`. Measured with 30,000 files in Chromium:

| | memory of the tab | one step of fast scrolling |
|---|---|---|
| only rows near the visible area | 252 MB | 16 ms |
| all rows, in groups of 100 | 380 to 460 MB | 20 ms (at most 63 ms) |
| all rows in one group, `content-visibility` on each row | 1.7 GB | 115 ms |

Larger tables hold only the names, as `hidden="until-found"`, outside the area near the visible rows. For 100,000 songs this took 228 MB instead of 1.7 GB.

- When the data comes over the network, only names near the visible area are known, so the browser's search doesn't find the rest.
- Safari supports `until-found` only partly.
- An element can't be higher than about 33 million pixels, 18 million in Firefox ([source](https://meyerweb.com/eric/thoughts/2025/08/07/infinite-pixels/)): roughly 1,000,000 and 500,000 rows.

## Differences between window and page

- An open drop-down list looks like the browser's own.
- A page presses a button when Space is released, and holding Enter repeats it. A window presses once, immediately.
- A click outside a menu also activates what is under it in a page. In a window it only closes the menu.
- Without scripts, table selection, arrow keys in menus and context menus don't work.
- The Content-Security-Policy blocks inline styles, so the picture and marks of a plane only appear once the script has run.
- The browser keeps Ctrl+W, Ctrl+N and Ctrl+T, so the page needs other keys for these actions. In fullscreen or installed as an app, some browsers pass them on.
- Detecting a long press on iOS ourselves is untested on an iPhone.
- Width conditions in style sheets refer to the browser window, also for a window inside the page (that would take `@container`). No view of the app uses them yet.

## Formatted text

A `FormattedTextElement` (`ui.page_description`) shows a list of blocks from `documents.document`, for example from a Markdown file. Pages and
windows create the same HTML elements. Windows lay them out with `pages.document_view`, so both use the CSS in `ui.formatted_text_styles`.

- Formulas and comments aren't supported and appear as text, such as `[formula: x^2]`.
- Style rules for `group`, `table`, `row` and `cell` don't apply inside a formatted text. Its tables have `text_table` and `text_cell`.
- `pages.document_view` can't draw gradients, pictures or rotations of parts. Rules with these properties raise an error, also in pages, and
  for `heading`, `text`, `link` and `picture` everywhere on a page that contains a formatted text.
- A relative link such as `other.md` raises an error, because only the program knows what it's relative to.
- In a window, only links change when the pointer is over them. In a page, paragraphs and headings can, too.
- Browsers draw the disabled checkboxes of lists in gray.
- Highlighted code consists of `<span data-syntax="syntax_keyword">` elements and not of CSS custom highlights, which need a script. Windows
  and live pages show the code before the highlighting arrives, so a rule for it can only set `text_color`, which moves nothing. HTML files
  wait for the highlighting (`pdog.highlighted_code`).
- The default colors for code have a contrast of at least 4.5 on backgrounds from white to `#f4f4f4` and from black to `#303640`. A style
  sheet with a background between these needs its own colors.

## Connecting other devices

`lua/web/server.lua` and `device_registry.lua` serve the UI to other devices. Nothing is reachable until the user turns sharing on. A connected device can do everything that the objects it was given allow, so give it only what it needs.

The live connection is a WebSocket, because browsers allow only six HTTP/1.1 connections per host across all tabs: with server-sent events, the seventh tab would hang. For the same reason, more than five downloads at once keep the page waiting until one is complete.

### Authorization

The program shows a link and a QR code with a token that works once, for five minutes. It is in the fragment (after `#`), so it isn't sent or logged with the address. The device exchanges it for a secret cookie (`HttpOnly`) and a secret path. The program stores only a hash of the two.
A browser that is already connected and opens a new link sends it under its old path, so that its cookie comes along, and the new access replaces the
old. This works per origin: through another URL, the browser has separate storage and counts as another device.

**The path is a secret too.** Browsers send cookies to every port of a host ([RFC 6265, 8.5](https://www.rfc-editor.org/rfc/rfc6265#section-8.5)), so another program on the same host could receive ours. The cookie is therefore limited to the private path, which other programs don't know. So:

- All addresses in a page must be relative.
- The page keeps its path in `localStorage`, which is separate for each port, never in a cookie. Never put it in logs or error messages.
- An unknown path and a wrong cookie get the same answer.
- A program at the same origin under a different path can read our `localStorage` and so learn the path. It can't read the cookie, but its pages can send requests with it. So only put trusted programs on the same origin.

The server answers only requests with its own `Host` and `Origin`, which prevents DNS rebinding and cross-site requests.

Not protected against: programs of the same user on the computer; another program on the same host that deletes our cookie by setting many, or that imitates our page on its own port.

### HTTPS

The server listens only on localhost unless told otherwise, and doesn't do TLS. Put a reverse proxy in front, such as `tailscale serve`, Caddy, nginx or SSH. It must pass `Host` on unchanged, may remove or keep the path prefix, and its public address goes in the `sharing` section of the [settings](settings.md). `tailscale serve` publishes the computer's name in the certificate transparency log. This setup was tested with a similar proxy (`data/tests/front.js`), not with Tailscale.

Without HTTPS, browsers disable the clipboard, installing the page and service workers, and others in the network can read along. So devices can only view over an unencrypted connection from another computer, unless the user allows changes.

## The app in a browser

"this is about webui not phone. partly the webui should 'just' be another projection", and "we're supposed to be a compositor ish". So the page runs the same program as the desktop: the same windows, views, actions and looks. Files, thumbnails, image decoding and search stay on the computer.

```sh
bin/pdog web=~/Pictures       # shares it until the program ends, and prints a link that connects one browser on this computer
bin/pdog change=~/Pictures    # the same, and the browser can change it
```

- `lua/pdog/web_page.lua` serves the page and says what a device can reach. `lua/browser_client/program.lua` is the page's program. Its composition root is `lua/browser_client/startup/main.lua`, started by `page/pdog/start.js`.
- The app builds the page's program when sharing is turned on, in a process of the repository's own LuaJIT (`lua/annotated_lua/page_companion.lua`), which needs no shell and nothing from `PATH`.
- Where the desktop uses image types or bytes, the page has its own file in `page/` (javascript.md) or its own module in `lua/browser_client/`, which it passes to the views. The views are the same.

### What a device can reach

What is shared is one thing, such as a file or a folder. The page gets it and whatever can be reached from it (`web.resource_server`); there is no separate list of allowed folders. Each link is "View", "View and change" or "View and change files and settings".

- **View:** the server offers only functions that read, so this doesn't depend on hidden buttons.
- **View and change:** only within what is shared (`lua/pdog/shared_folder.lua`). Never: deleting permanently, creating links, making files executable. For a single file, only saving.
- **Settings:** see "Settings in the page" below.
- A page doesn't get the computer's trash, only what was removed from that device, so that it can undo.
- Links that lead out of the shared folder can't be followed, and the page isn't told where they lead.
- Whoever can change scripts or settings files can run programs on the computer.
- A schema named in a text from a device decides neither what is read on the computer nor what is downloaded (`lua/pdog/device_helpers.lua`).
- A file that the browser loads itself is sent with its own type only if it is a picture, sound, video or PDF. Everything else, HTML included, is a download, because it would run with the rights of the page. An SVG opened by its address gets a sandboxing Content-Security-Policy.
- A saved file's previous version goes to the trash. That is temporary: it belongs in the store's history (store.md), and `keep` in `shared_folder.lua` is the only place that has to change.

### Windows inside a page

The boundary between the two implementations is `windows:open(options)` of `lua/ui/window.lua`, which takes a page description. It isn't `lua/window`, which passes drawings and raw input: a page made of drawings would lose text input and spelling, selection, find in page, zoom and screen readers. `pdog/resource_window.lua` (what a window shows and what can be done with it) is shared; how that is drawn and reached is a `pdog.presentation`. In a page each window has a bar with visible buttons, because a finger can't point at something without pressing it.

`lua/window/window_stack.lua` has no DOM and no drawing, because a compositor needs the same logic. Windows in a page aren't `iframe`s: menus would be cut off at the window's edge, and every window would load the program again.

A window in a page knows the states `unfocused` and `over_window` ([settings.md](settings.md), "Windows in a state") from `window_stack.lua`. Where only one window is shown at a time, such as on a phone, it's in neither.

### Settings in the page

The page gets the layers ([settings.md](settings.md), "Layers") and composes them with the same code as the windows: the settings for everything with the presets, those of its own device, and those of the tab, which it keeps itself.

- **Each browser has its own layer,** which the computer keeps (`lua/pdog/startup/device_settings.lua`). It can always change that one, also with a "View" link. It's deleted when the device is removed, and carried over when a new link replaces the browser's earlier access.
- **The settings for everything** can only be changed with a link "View and change files and settings". Like changes to files, this needs an encrypted connection unless the sharing settings allow others.
- **Only settings that the page uses are sent or changed** (`IS_USED_BY_PAGE` in `lua/pdog/serving_settings_documents.lua`). None of them lets the computer run a program, connect to another one or give out more files. Adding one to that list has to keep this true.
- **Other settings can't be changed indirectly either.** The computer refuses to turn a preset with other settings on or off for a browser, to put it into another preset, or to remove it. It also refuses an order of the layers that would change which value of another setting counts. The page gets the names of such presets, but not the other settings in them.
- **Paths** are the addresses that the page has for shared files. Settings for files that aren't shared aren't sent, and changes never touch what wasn't sent.
- **A background image** is a name in the page. A browser can choose one that the computer's settings already have, but no other, because it could otherwise get any image of the computer.
- **Changes** are shown immediately and sent in order. Changes from the computer or from other devices appear in open pages.
- **What earlier versions kept in the browser** (`localStorage`) is copied to the device's layer once, and not deleted.

### HTML

"one thing i wanted was high quality html/js output". For everything the page shows:

- Use the element that exists for something, not a `div` with a role: a window is an `article` with a heading; the names in a folder are links, so "Open in new tab" and "Copy link" work; an image is an `img` with alt text. Other elements only where the layout needs them.
- Every thing has an address of its own, which those links use.
- Heading levels follow the nesting. A heading without a `page_heading_level` is an `h1`.
- Without CSS and in reader mode the page is readable and in a sensible order.
- The browser's find, zoom, selection and printing keep working.

### Reasons and limits of page features

- **Dragging a file to another program** only works in Chromium-based browsers (`DownloadURL`), one file at a time. Elsewhere "Download" saves it. Nothing else can be shown or dragged outside the page.
- **Syntax highlighting** uses the CSS Custom Highlight API, so the text stays one text without a `span` per word. It doesn't reach into a `textarea`, so there a colored `pre` lies over it, and the caret, selection and undo remain the browser's. Underlines for errors are drawn in such a copy because Firefox can't underline with that API. A suggestion is accepted with `execCommand("insertText")`, so the browser can undo it.
- **Drawing on and cropping a picture:** the page sends shapes or an area, and the computer makes the picture, which keeps its bit depth, color profile and format. Text is drawn with the computer's font, so its width can differ slightly from the browser.
- **Text encodings** are the same as on the desktop. The page gets the tables from the browser's `TextDecoder` and reverses them for saving.
- **Films and sound** are played by the browser. What it can't decode isn't converted.
- **Large files** are sent in pieces and support `Range`, so their size doesn't matter for memory and other requests aren't kept waiting.
- **Compression:** only JSON is compressed. `lua/deflate.lua` makes model geometry 27 to 52 % of its size at 7 to 14 MB/s, up to 0.5 s per 4 MiB during which the app on the computer would stand still. It would only be faster below about 40 to 75 Mbit/s, so it would have to be done in parts, and only for slow connections.
- **The page without a connection** will come later, with a service worker. Until then nothing may prevent it: no addresses that work only once, and no data that exists only in the first HTML.

### Limits

- On Windows the server can only listen on `localhost`.
- A text longer than 262,144 characters gets no highlighting and no errors or suggestions, because each request sends the whole text.

## Serving a folder

`bin/pdog serve=FOLDER` serves a folder as a static website, to anyone who can connect. FOLDER can be anything that opens as a folder, such as
`site.zip`, `site.zip/docs` or `sftp://server/folder`. `lua/pdog/startup/folder_server.lua` is a process of its own.

    port=NUMBER       8080 if not given
    listen=ADDRESS    can be repeated; localhost if not given. 0.0.0.0 makes it reachable from the network
    host=NAME         can be repeated; a name in the URL besides localhost and IP addresses
    prefix=PATH       the path in the URL at which the folder appears

What visitors can do with the folder is decided by the folder object that the website gets (`folders.public_folder_view`), not by the website: that object
has no functions that change anything, and the targets of links that lead out are empty. Another protocol implements what `web.public_http_server` does,
and another kind of access is another view.

**Origin:** Scripts in served pages have the origin of their port. Browsers keep `localStorage` for an origin, and the app's page keeps its secret path
there ("Authorization"). So a port that has served a folder is never used for the app's page afterwards, and the other way around
(`pdog.browser_origin_ports`).

**Pages:** A folder shows its `index.html`, or else a list of its entries. `404.html` in the outermost folder is the page for everything that isn't found. The
media type is the file's `Content-Type` or `mime_type` property, or follows from the name. Files such as `script.js.gz` and `script.js.br` are sent
with `Content-Encoding`, `.tar.gz` and `.tar.br` aren't. Pages are cross-origin isolated, and other sites can embed the files.

**Strangers:** The number of connections, requests being worked on, decompressions and large listings is limited. When all connections are taken, a new one
replaces the one whose client has done nothing for the longest time. Many requests for the same list read the folder once.
Measured with 1000 connections that reconnect at once: other visitors were answered within 1.3 s, and the process stayed below 300 MB, also with a folder of
200,000 files. If all of them request a large file and read nothing, about 8% of the other visitors' connections are closed.

Limits:

- Everything in the folder is served, also names that begin with a dot.
- There is no limit for each address, so one visitor with many connections can slow others down.
- A list with more than 10,000 entries isn't sorted.
- Seeking in a compressed file in an archive decompresses it from the beginning: 10 s for 3 GB. Files that are stored without compression don't have this.
- Listing a folder on a server takes up to 3 KB of memory for each entry.
- After the connection to a server was lost, visitors get status 503 or 500 until the next login, at most 30 s later. ssh has to log in without a question then.
- HTTP/1.0 isn't supported.

## Tests

`lua/pdog_tests/by_hand/page_test.lua` shows the same descriptions in a window and in Chromium and Firefox and compares every box (within 0.35 px, text vertically within 1.5 px), pixels, and what a screen reader is told. `plane_test.lua` does so for planes. They take minutes:

```sh
nix develop --command bin/luajit lua/pdog_tests/all.lua "page in_" plane
```
