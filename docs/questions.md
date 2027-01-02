# Questions for the user

Open questions that work didn't wait for; only the user can answer them. The user asked for this list: "feel free to bypass for now, and instead put the questions in a backlog or something so i can revisit later".
Each entry says what the app does now, as chosen by an LLM, so answer only where that's wrong or where there's a "?". Remove answered entries; if an answer changes what is settled, change that line
in [settled.md](settled.md). What is wanted but not built is in [backlog.md](backlog.md). [converting.md](converting.md) section 8 has 14 more questions; other documents have their own question sections.

## General

- What does undo cover? Your thoughts: "what does undo mean.", "does the user consider it as a state", "scroll should porbably count a bit as position", "scrubber position perhaps isn't
  conventionally considered a 'thing'".
- Blank lines in this repository's code style: the author's are kept. Decide by rule (38 more files change)?
- A page opened on another device: the desktop's windows and unsaved text, or a fresh start?
- Do X11 and the download for non-programmers come before screenshots and the pencil icon?
- Do all your devices share what is open (windows, agent sessions), or does each have its own?
- Should a newly opened window appear at the cursor where the desktop allows it ("why doesnt it open on the workspace the cursor is on/under the cursor")? Restored ones would go back to their places.
- Should a program that runs by itself write without Ctrl+S, setting it to run being the permission (undo as always)?
- Notifications: only the app's own, or also other programs'?
- Should docs be fetched by themselves when software is installed?
- Readme: are "Try it" and "Download" buttons on top, with programmer matter at the very end, right? What should the website's home page say?
- How far does "everything has to be semantic" go?
- Typing help (errors, completion, explanations) can be turned off for everything, a type or a file, not for one place in a text.

## Files, folders and windows

- A saved edited JPEG loses a little quality each time, unannounced; quality follows the file unless `edited_jpeg_quality` is set.
- Modifier keys while dragging onto empty desktop or a non-folder do nothing. Should Ctrl put a copy into the folder for pasted things?
- A link to something in the same folder is numbered like a copy ("a 2.txt"), not "Link to a.txt".
- "Open" or a drop opens at most 50 windows and refuses more, instead of asking (a constant, not a setting).
- A window grown for a side preview keeps its width in folders without one, and gives the room back when the preview is hidden. Should it narrow as soon as you go to such a folder? Each folder keeps
  its own preview setting.
- In list layout, a selection frame can start left or right of a row's contents; tiles are dragged from anywhere in them.
- Backspace goes to the parent folder; only Delete trashes.
- Going to a folder that another window shows doesn't bring that window forward.
- Dropping a thing onto a window that already shows it brings the window forward without focusing it.
- A thing that isn't a file (a running program), dropped on a folder, opens in a window and creates no link file. Should it say "not a file" instead?
- A window of something moved to the trash stays and says "In the trash". Close it instead?

## Tabs and opening

- "New tab…" is Ctrl+N and opens the search window; there are no empty tabs.
- Ctrl+Page Down/Up change tables in a multi-table file and tabs elsewhere; Ctrl+Tab always changes tabs.
- Ctrl+W closes the tab; "Close window" closes all tabs and has no key.
- The tab strip stays visible when there are several tabs. With several tabs, no tab resizes or reshapes the window.
- ("???? new tab should be ctrl+click no?", "possibly both yes. whatever's intuitive right?") Ctrl+double click and middle click open a new tab, Shift+double click a new window; not bound in the squares view.
- ("wtf, it was about opening folders no??? who made it about everything", "its about folders and folder-like things bc what if you wanted to open something 7 levels deep", ".kra are both images and folders no? not sure how to open as image vs poen as folder") An archive-like file (`.kra`) opens as itself; "Show as archive" makes it a place. Also:
  - `.jar` and `.apk` open as their contents, as nothing else shows them.
  - A window left showing an archive keeps doing so; "Open" then goes into it in the same tab. Should that stick?
  - Something found by searching from a folder's window goes in that window if it's a place without a window. Or a new window, since searching is jumping elsewhere?
  - If `open_folder_in` isn't `same_tab`, an archive opens where `open_file_in` says.
- With `open_file_in = "same_tab"`, an image in a folder's place keeps the folder window's size.
- A tab moved to another window keeps playing or stays paused; hidden tabs still follow file changes but don't decode, draw or run timers.
- A tab dragged out gets its window centered on the pointer (Hyprland), else where new windows go.
- ("probly") On Hyprland a file dragged to the empty desktop opens centered at the pointer: several stack there, over 50 open none, a folder gets its own window, one already shown only comes forward. Other
  desktops open nothing (Escape looks the same). A dragged-out tab becomes a window even after Escape; should Escape leave it?
- While dragging over the empty desktop on Hyprland, the source window still shows what a drop would do there.
- Dragging a window by its handle can't join windows; drag the name below one onto the other's controls.
- A dragged tab shows a picture of the window's content.
- Where should the strip stand, with `strip_position = "above_controls"`, while controls are hidden? (Not looked at.)

## Next item, previous item

- Keys: Alt+Page Down/Up everywhere, Right/Left where the view has no use for them.
- The folder's order and filter are fixed when the item is opened. Opening the file again elsewhere steps through that place.
- Folders themselves get no "Next item"; stepping from a file can arrive at a neighboring folder.
- A typed or command-line file path steps through its folder (a link: the link's folder).
- After restart the steps are rebuilt from the folder; search results aren't kept.
- The slider opens on release and shows only the name while dragged.
- A result count that was "at least" stays so once the search window closes.
- The audio player's next/previous stay in the folder's window and skip non-audio.
- From a list row, "Next item" follows the list as currently sorted and ends when that window closes, unlike folders. Make both the same?

## Search and launcher

Design: [launcher.md](launcher.md).

- It's the Ctrl+K search window, not a smaller program launcher.
- On at first: files, actions, recent things, windows, games, calculator and units, then applications. Packages only on "pkg".
- No source that asks a server is built (planned: off at first, states what it sends, only on Enter).
- No staying without a window and no start at login unless turned on.
- Enter starts installed applications unsandboxed; terminal entries are left out; typed command lines aren't built.
- An empty field shows actions and recent things, never a list of programs.
- File names are listed only once you type (file search "feels a little expensive"). Need a setting to turn it off or a key to start it?
- Proposed global key: Super+Space.
- Source prefixes: `pkg`, `game`, `steam` from your launcher, `in:games` in full.
- No fuzzy letters ("frfx"); word parts in any order, frequent choices first.
- Clicking beside the window closes it where the desktop reports lost focus.
- No passwords source. A result's other actions aren't built (planned: right-click menu).
- Typed and chosen entries are remembered for ranking.
- Only "Add Pandora's Glass to the applications menu" writes `pdog.desktop`.
- Notebooks are named by you (only Obsidian folders for now); their kind is detected and written to `notebooks`. Naming one doesn't index it.
- Only unfinished tasks are listed.
- With no window open, app actions are listed first and notices get a small window.
- A row is found by any property text, including a program's command line (so a folder name finds every program started from it; too much?). 20 per list.

## Shortcuts, menus and controls

- Shortcuts are set only in the search window, which lists only actions that apply now; elsewhere a press runs the action.
- A new shortcut replaces all the action's shortcuts; several are possible in `settings.toml`. A taken shortcut doesn't return to its old action by itself.
- Row buttons say "Close · Ctrl+W", toolbar buttons "Next item (Alt+Page Down)". Which everywhere?
- Hover text names only Alt+Page Up/Down, not Left/Right; gesture controls (path, metadata, handle) name no key. Should they?
- What to call the media keys, shown as "MEDIA_NEXT" etc.?
- Edit, New tab, Maximize, Reset zoom, Side preview and "Delete permanently" stay words (which have signs: program.md, "Signs").
- Close is an X next to the trash sign: can it read as "delete"? "Squares" is one large and two small rectangles: can it read as a side panel?
- "Copy path" looks like Copy. The player's bar always shows signs (`button_content` otherwise).
- Panels of choices are at most 720 wide and half a window's maximum height (constants); group headings scroll; typing doesn't narrow the all-actions menu.
- ("also idk why 'move to trash' isnt marked as destructive", "clearly for normal people its basically delete right?") "Move to trash", "Delete item" (clipboard history), "Uninstall…" (font) and "End" (program) are drawn as dangerous; Cut, deletions inside documents, shelf removal, sound disconnects, Stop, Close
  and Quit aren't. "Remove saved search" and "Remove from saved servers" aren't either.
- ("should e.g. drag on a list of checkbox controls toggle them all to whatever value the first one was? too ad-hoc?") A checkbox drag paints the value the press gives (or the value it had before?), across the same position in sibling rows or the group; "mixed" checkboxes are skipped; lists don't auto-scroll;
  exclusive filters end with the last crossed; column and filter choices have no undo.
- ("can be popups on compositors that arent wrong right") On Sway, floating windows with their own frame get controls, tips and notices as a subsurface; others get popups. Should tiled windows have them inside? Setting:
  `desktop.controls_beside_windows`. They're fitted to the workspace.

## Opening with "Open as…"

- ("how can i open a kra as folder without opening preview", "it should depend on what users are actually doing in those cases") A chosen view holds for that open only. "Always open … files as…" opens a second list. Should a key on a view's line set it at once?
- Each default kind is named for its view (`layered_image`, `svg`, `audio`, …); a card in JSON follows `character_card`.
- The default view has "✓"; views are listed default first. Keep a fixed order instead?
- "Close" isn't in a list item's menu. The action is offered even for single-view files.
- For an open file, "Open as…" switches that window's view. Ctrl/Shift+click on a list line act like a click.

## Hiding all windows

- It hides and restores every window; nothing closes. Ctrl+Alt+H, also the proposed global key (off until enabled).
- Sound keeps playing (`sound.while_windows_hidden = "play"`). Right default, and should video differ from audio?
- KDE: hidden windows stay in the task bar and switcher; remove them too?
- A window opened meanwhile is shown. So is the window of something that is opened again while its window is hidden; the other windows
  stay hidden. Quit shows the windows first.
- labwc and COSMIC hide by minimizing: windows that were minimized before stay so, and notifications stay on screen. On labwc, showing can
  switch to the workspace of a window that it brings back (from labwc's source, not tried).

## Tray, appearance and fonts

- ("shouldn't it have a tray item": it's on from the start.) Tray menu: search, Shelf, screenshot, hide/show all windows, then "Hide tray icon" and Quit. A press toggles the search window.
- `appearance` has `default`, `light`, `dark`, `by_type`, `by_path` (names in [settings.md](settings.md)).
- ("cascade? hierarchy? general settings should maybe still exist") `default` in a settings layer that counts more beats a specific line in one that counts less. Is that the order you expect, and is the name `default` right?
- The order of the layers, by default: this tab, this device, this file or folder, this type of file, everywhere. So a device's general text size counts more than one that `settings.toml` sets for a single file. Is that
  the order you expect?
- "Make window more transparent" changes `window`, `search_window` and `menu`, not `default`.
- Clipboard rules aren't written to the file until you add `rules`, which replace all built-in ones.
- A setting changed in the app is saved after 3 s; the settings file edited as text is saved with Ctrl+S.
- System fonts come from fontconfig only, not GNOME's font setting.
- The web page blurs only if `backdrop_effects` says so.

## Windows over others

- A text-like window over another is halfway more opaque (0.75 to 0.875) and the app window below half as strong. Is that the right "mild"? Images, video and models on top change nothing;
  unfocused windows don't change.
- Any overlap counts. With a tiled window behind, floating app windows always count as "over".

## Text, documents and images

- HTML in Markdown is rendered where possible; sizes, alignment, audio, video and comments are dropped silently.
- A Markdown link starting with `/` starts at the file system root (in the page: the shared folder).
- Markdown over 1 MB opens as text with a button to format.
- Letters in read-only text show "View only. Press Ctrl+E to edit." (no type-to-find); Delete does the same, unlike in images.
- Double click in read-only text starts editing, as asked. Select the word instead, leaving editing to Ctrl+E?
- Copying an SVG uses the shown size.
- Line widths drawn over images are in file pixels.
- Should the web page's text fields move from JavaScript to Lua? It needs a UTF-16 helper module and more code for the same behavior.
- "Compare" takes the older file as base with no swap, compares saved content only, needs both selected in one list, and not images.

## Pictures as backgrounds, scaling and colors

- Settings `picture.scaling_mode`, `picture.nine_patch_edges_pixels`, `transparent_picture_background = "picture"` with `background_picture`.
- Modes: `fit`, `cover`, `stretch`, `center`, `tile`, `mirrored_tile`, `nine_patch`, `tiled_nine_patch` (`fill` avoided as ambiguous). Default background mode: `cover`.
- S and the menu set the mode for this picture; another action applies it to all of that type. S cycles all eight, or only the common ones?
- Tiles start at the top left. `.9.png` shows its marks except in nine-patch, tile and stretch modes.
- Background pictures apply only behind transparent pictures, not folders or texts.
- Picking a color takes the mixed on-screen color, not a single window's own. Where only opaque colors are allowed, alpha is dropped.

## Audio and video

- You said "we still cant play mp3s in file browser itself"; now: a file's own window and a folder's player can play at once. Should starting anything pause everything else?
- Folder keys: Space/K, M, media keys; arrows and Home move through the folder, so seek and volume are on the bar.
- No cover art in list layout; the play control is a character (▶, ⏸). A renamed or moved playing file stops.
- ("audio waveform in the folder item preview kinda really small", "thumbnail; it might be very quiet but still tiny line not super useful") A tile's waveform is scaled to the file's own loudness, so tiles can't be compared (or true levels, or logarithmic). Single clicks are allowed to clip (beyond twice the level of 99% of stretches);
  at most 60 dB of gain.
- Stereo is shown as the channel mix, which clips near full scale; mean of channels instead?
- The tile waveform is as tall as it is wide; the player's timeline keeps true levels.
- Kept waveforms grew to 25 kB a file (about 5,000 in 128 MiB). Raise the limit?
- ("we might want to make sure we can preview even for 1gb audio file") Files over 34 minutes are sampled, so spectrogram clipping marks miss more short clipping.
- The graphics card doesn't decode films. May it?
- A 4K film at 120 fps on a weak card drops frames; the graphics setting decides, with no automatic CPU drawing or lower resolution.

## 3D models

Details: [models.md](models.md).

- One light from behind the viewer's left shoulder plus soft light from above; it doesn't turn with the model.
- Opens from front right, slightly above, with a margin; the file's cameras are choices, but a model with a camera opens at it if no view is stored.
- Nothing is behind the model, and clicks pass through there ("clickthrough?"), so dragging starts on the model.
- The drawing card is the windows' card. A picture is given up after 10 s ("takes too long"); is 10 s right? Pieces take up to 50 ms, so a hostile file can slow the desktop to about 20 fps.
  Textures over 8192 px are left out. A scene too small or large for the card shows a message ("we can optionally pre-scale on cpu iff we think it makes sense": nodes are pre-scaled).
- Ctrl+wheel and zoom keys zoom toward the pointer, Home resets, arrows turn.
- A held arrow key turns 90 degrees per second; a tap turns 15 degrees smoothly.
- VRM: a control beside the model picks one expression, and nothing blinks by itself. Turning the view left or right, by key or drag (not up or
  down), turns the model, so hair swings. The eyes look at the viewer unless "Look ahead" is chosen.
- Setting names under `model` (`directional_light_intensity`, `ambient_light_intensity`, `directional_light_azimuth_degrees`, `..._elevation_degrees`,
  `camera_vertical_field_of_view_degrees`, `open_at_first_file_camera`, `supersampling_per_axis`); old names are reported, not applied. (You asked for standard names: "idk standard".)
- Lighting and camera actions step by 0.25 and 15 or 5 degrees, write for this model only, and have no keys.
- Free (trackball) turning isn't built. Want it (per-model `upright`)?
- WASD flying ("should wasd on model browser work"): Q down, E up, Shift three times as fast, speed 0.4 of the distance to the orbit center per second, orbit center moves along, the scene's up.
- Downscaled textures are shown beside the name. An info window listing them?
- A model in an archive is read whole (up to 256 MiB; previews 64 MB).
- VRM: toon materials shown flat without shade color; tiles use the avatar's thumbnail.
- In a web page ("bandwidth AND latency????????", "consider downscaling textures + progressive streaming idk"): parts arrive largest first, textures small then sharp, no coarse placeholder; too-heavy models (geometry over 64 MiB) show a still with "Load anyway"; textures capped at 64 MiB;
  browser multisampling; no animation. Anything wrong?
- `supersampling_per_axis` is 2 by default, dropped while turning a slow model, and lowered silently for very large pictures.

## Model weights and programs

- `.gguf`, `.safetensors`, `.exe` and ELF open as a metadata tree; a program that's also an archive opens as the archive.
- Long texts aren't folded. Tensors open as a table from the "Tensors" row.
- A 150,000-token vocabulary is one folded row, costing 0.28 s and 110 MB in the app's process.
- `quantization` of safetensors is the dominant data type.
- A Windows program's icon shows only in folders. "Signed by" shows the claimed signer without saying it isn't verified.
- Linux programs get no "Show metadata" in folders.

## Character cards and chats

- "Show as card" and "Show as chat" are views on Ctrl+T, offered only for files that hold them; `default_view.character_card = "card"` opens cards that way.
- A card shows name, creator, version, tags, long texts, greetings and examples, no picture, lorebook or extensions.
- `{{user}}` shows as "You", `{{char}}` as the name; other placeholders and escaped `\r\n` stay as written.
- In the metadata window, long texts (over 80 bytes or one line) unfold to at most 320 px with their own scrolling. Full height instead?
- A JSON version 1 card with a description over 4 KB isn't recognized.
- A chat opens at its first messages, not its latest, and recognized chats open as JSON Lines by default. Change either?
- Messages show name, date, text and folded swipes, nothing from `extra`.
- The web page shows no cards.

## Shelf and clipboard

- The shelf is the clipboard history's pinned part, opened by Ctrl+Alt+S only (no screen edge).
- A file dragged in from another program is moved when dragged out to a folder, if that program allowed moving. Copying keeps things on the shelf; only moving removes them.
- In every drag Ctrl copies and Shift moves.

## Screenshots

Design: [capture.md](capture.md), section 5.

- Unsaved screenshots are drafts in the state folder; closing keeps them and the search lists them. Should old unopened drafts be removed?
- After Copy or Save the window should close only for screenshots started by the global key.
- The editor is an ordinary window, not an overlay on frozen screens.
- All screens are captured without the pointer, at the densest scale.
- May the app write `portals.conf`?
- Which portal interfaces, in what order?
- May another program's request start the app?
- The app uses its own save dialog, not the system's. The system's as a choice isn't built.
- Command line: `pdog do <action id> [JSON arguments]`. Print is proposed and nothing is bound until you enable it.
- In Edit the wheel changes size while a drawing tool is active, Ctrl+wheel zooms, `]` and `[` change tools, wrapping around. Which keys?
- The text tool's font will come from the app's font chooser.
- "Save as…" never replaces; it numbers the file. Ask about replacing?
- An unknown extension gets `.png` added.

## Web page

- Browser Back/Forward do the window's where both lead to the same folder. Or leave browser history alone?
- Ctrl+click on a name opens a browser tab (it's a link). Make a tab of the window instead?
- Ctrl+N, Ctrl+Tab, Ctrl+Page Down belong to the browser; no replacements (☰, search, Alt+1-9). Want other keys?
- The tab strip is where `strip_position` says. The same folder in two tabs of a page is kept once after reload.
- Text drawn on pictures uses the browser's font while editing, so widths can differ. Send the font (100 kB to MB)?
- Image tool settings sit beside the tools and may wrap to two lines.

## Folders on servers

- Servers are reached through the installed `ssh` program; without it there are none.
- Passwords are asked at each login. Keep them in the keyring, behind a checkbox?
- Delete says there's no trash and points to "Delete permanently…". Should Delete ask to delete permanently right away?
- A lost server waits for "Reconnect". Reconnect by itself when no question is needed?
- A long folder appears only once fully read. Should showing it as it arrives be built?
- Only "Connect to server…", saved servers and "Reconnect" start a login; server files aren't reopened at start.
- A copy to a server can't be undone. Undo by deleting if unchanged?
- Dragging between a server and this computer moves. Copy instead?
- Saved servers are in the settings. Or in app state?
- "host:path" and bare hosts are addresses only in "Connect to server…".
- A relative folder has no parents above the login folder. Ask the server for the full path?

## Sharing, loading from the web, PDF

- Other devices change files only over encrypted connections unless you allow otherwise.
- A file a device overwrites goes to the trash once per series of saves.
- Folders are indexed only after a click.
- Agents' private compositors render on the built-in graphics during trials.
- Web content loads only if a rule allows it ([web_access.md](web_access.md); "a global whitelist + per file, folder etc although folder maybe cant be 100% reliable").
- PDFium ("acceptable cost for now perhaps") is downloaded on first PDF (asking first) from bblanchon/pdfium-binaries, a third party. Build it ourselves?

## Archives

- Archives can't be changed in the app (there's no undo for it yet). Dragging out copies.
- Any recognized format without an earlier view opens as a folder (docx, epub, jar); "Extract Here" is offered by name.
- 7z, RAR, xz, zstd and bzip2 need the system's libarchive, so not on NixOS by default. Add a setting for its path, use an installed `7z`, or ship libarchive (about 1 MB per platform)?
- A failed or stopped unpack removes what it wrote. Keep it if you stopped it?
- ZIPs with only DOS times get the time of unpacking. The only bomb limit is free disk space.
- Files unpacked for other programs go after a week (Flatpaks can't read them). Soon enough?

## Several selected, and "Compress…"

- 2-4 previews form a fitting grid; "Read all" reads only selected files; column texts show only if all share one, numbers as ranges.
- Squares layout and search results show only the selected count. Grid and sums there too?
- Formats: ZIP, tar.gz, tar.zst (needs libarchive); no 7z, tar.xz or tar.bz2.
- The name is the item's without extension ("clip.zip") or the folder's. Keep the extension ("clip.mp4.zip")?
- Two questions, format then name. One instead?
- Everything is deflated; owners and modes are dropped (executable bit kept), special files left out and counted.
- A selection from several folders is archived beside the first.

## Krita and OpenRaster files

- `mergedimage.png` is shown; `preview.png` only for small thumbnails. A `.krz` shows its 256 px preview with "Preview only"; open it as an archive instead?
- A layer is one line ("Paint layer · visible · 100% · normal"). Separate entries?
- Blend modes are shown as the file names them. Full images over 256 MB or undecodable aren't replaced by the preview (undecodable opens as archive).
- "Show as archive" is a view in the same window.
- Hover previews after 0.5 s in lists (not tiles or beside a side preview), opaque, `hover_previews` turns off. Colors and links in texts? Larger ones on tiles?

## Boards

Design: [boards.md](boards.md).

- A board opens read-only; double click or Ctrl+E edits. Should boards be editable at once, as in Excalidraw?
- Space+drag pans anything movable (not videos or, outside boards, the page). A Space-held click counts as a drag; should only real movement? A key bound to Space runs on release.
- Click selects a file, double click or Enter goes into it. Dragging empty space selects (a finger pans). Wheel, middle button and Space+drag pan.
- In the page Ctrl+plus/minus/0 zoom the whole page.
- A drawing tool stays active after drawing.
- Unknown item kinds aren't duplicated.
- The clipboard gets the app's own format plus text. Also offer and read Excalidraw's?
- Paste lands mid-view, each further one offset. Ctrl+C/X with nothing selected mean the file; Ctrl+V means the board.
- Labels "Copy items", "Cut items", "Paste items": better names?
- A pasted image on a JSON Canvas is refused (no embedded images). Write an image file beside the board anyway?
- Between board kinds, unsupported items are dropped with a count and colors aren't carried.
- A pasted file becomes an embedded image (up to 16 MB), a linked rectangle, or a canvas file node. Over an image, only items and text paste.
- Excalidraw's drawings are shown with clean lines. The stored background color is shown (inverted in dark mode) at the window's opacity.
- At most 12 files are live (2 films, 2 models). Web addresses are cards, loaded on click.
- A Markdown file on a board shows formatted (or as text at once?); Escape ends editing, then leaves; controls show only with focus, so unsaved changes have no sign otherwise; small zoom shows the
  preview; double click goes into it instead of opening a window; closing keeps unsaved text without asking.
- A crash within a second of a huge edit (over 500 items) loses that step; the alternative is a stutter.
- After saving, the board is reread (about 400 MB briefly for 20,000 items).
- A filled line is selected only on its outline. Should its inside count?
- A text field open when editing ends stays editable. Apply or discard it then?

## Lists of things that aren't files

From your "task manager, disk usage, io usage?".

- Squares: the folder you scrolled toward stays the target until the pointer moves 8 px; with the selection above the shown folder, the square under the pointer is used.
- Only "Kill" asks; "End" and stopping a service don't.
- A list holds its order while a button is down or its menu open. Should it change only on a key or click?
- Everyone's processes are listed, measured every 2 s while shown.
- Disk usage shows file sizes, not space on disk. Only systemd services and timers. Processes aren't shared with devices.
- Actions on rows (Pause, End, Mount, stopping services) aren't undo steps. Should Undo do the opposite action, given "Undo depends on ***INTENT***"?
- ("not everything is a file. probably very little") "Open as…" is offered for every single row.
- The empty side preview says "Select an item to preview it".

## Things kept by their address

- A kept thing that is gone stays, dimmed and "Missing", under its old name, with nothing else copied. Keep its properties, remove it after a while? (A restarted program is a different row; a
  replugged drive is found again.)
- A saved search doesn't ask lists, so running programs appear only if they have a matching property. Search their names too, at the cost of listing everything again?
- `pdog:` URLs link things on boards and in links. Is the scheme name right, should other programs open it, and should documents' `pdog:` links be followed (they aren't)?
- On the shelf a non-file is a link to it. "Missing" updates only when the shelf or search is refreshed. Web addresses are never marked missing. "/" in a name shows as "∕".

## Drives

- No dividing or formatting. Should the app have them, and guarded how ("Erase…" with the name typed)?
- Unmount and Eject ask nothing; should Eject ask when files are open instead of failing?
- "Eject", not "Safely remove"; then "“DRIVE” can be removed.".
- Images attach read-only. Should `.img` be writable?
- Unmounted built-in volumes are listed; mounting asks for the administrator password.
- Recovery, system, swap and others' loop devices are hidden.
- A connected removable drive shows a notice ("“NAME” connected. Click to open.") instead of opening.
- Sizes have a slider-like bar. No Undo. With no drive it says "Empty folder". Without UDisks "Drives" explains why. Phones (MTP) aren't listed.

## The trash as a place

- Names: "Trash", "Put back", "Empty trash…", "Original location", "Date trashed".
- Put back onto a taken name asks "Keep both", "Replace" (trashes the existing one first) or "Cancel" (default), once for several items.
- "Put back" and "Empty trash…" are beside the window; is "Empty trash…" too close?
- Putting back and trashing can be undone, deleting can't. Trashed items open like files. Same-named items from one place are numbered without asking.

## Deleting and moving

- Deleting a file opened through a link deletes the original and says so; in a folder, only the link.
- Folders containing another file system aren't deleted.
- Permanent deletion removes the app's unsaved changes, undo steps and index entries, not other programs' thumbnails.
- Moving to another file system goes ahead if owners, times or attributes can't be kept, and says what was lost. Ask first?
- If part of an item can't be moved, none of that item moves. Undo copies back without progress or stop.

## History

- ("btw no undo history view yet?") One "History" list of all open windows' steps; "Show history" filters by name. Should a thing's history be exact (by address), and stay with the thing after its window closes?
- One selected item filters by name, so finds steps naming it.
- Build branching history (a new step now discards undone ones), and for which things first?
- The list is sorted by time but Undo goes by window, typing first. Should Undo go by time?
- Rows offer "Go to this step" and "Undo this step and later ones"; Enter shows properties. Should Enter or double click go to the step?
- Jumps aren't steps and stop at a failure. No content preview.
- Not listed: table cell edits, board typing (can't be listed yet), and things that can't be undone. Show those as rows?

## Properties, saved searches and bookmarks

See [properties.md](properties.md).

- Any name can be set without a declared kind, as text ("ideally we'd want to not just allow arbitrary untyped metadata, not least for perf. but anyone can theoretically arbitrarily make new kinds"). Values not fitting a later kind stay text; offer conversion or refuse the
  declaration?
- Columns: names with a kind, 40 recent names, and `tag`. Should names only other programs wrote show up?
- A date is a day without time zone. `>`/`<` exclude their bound (`length:>90s`), ranges count half a second around a typed length.
- Indexes reread every file once after this change.
- Store properties follow moves made in the app, not copies or other programs' moves. Should copies get them, and a vanish-plus-same-content count as a move?
- Commands with arguments are written `set_property name=rating value=5`; the settings window can't set them.
- The app never writes into other programs' data (bookmarks, GTK and KDE places).
- Properties go to the app's store when a file can't take them (silently; say so?) and for folders.
- `comment` is `user.xdg.comment`; valueless properties are `user.xdg.tags`, where commas fail.
- `name:value` with a colon is a property search (not for `https://`).
- Setting takes two questions. Want one line, an editor of all properties, or a column in "Show metadata"?
- A saved search searches the currently searched folders. Keep the folders it was made over, or search every index? It shows at most 300 results silently; say so or remove the limit? Its words are its
  name (no rename). Removing it leaves the window open for Undo.
- Undo of "set" on several things is one step.
- Conditions as pills ("are we gonna get airtable/discord style pills? tbf sounds a bit difficult to get the ux right", then "up to u"): Backspace deletes one character (or select and delete the whole pill?), arrows move by character; suggestions use the field's own list; Enter first accepts the suggestion;
  dates come from a list of days; only recent values are offered; `for:"the harbor project"` is one condition in filters too.
- Bookmark import: one action per browser; listing profiles reads `profiles.ini` before you choose (is that allowed?); properties `bookmark`, `title`, `folder`, `tag`, `added_at`, `note`; deletions in
  the browser don't delete here; removed here stays removed (want an import that brings everything back?); local edits win; duplicates merge; bookmarks open in the desktop browser; Flatpak, Snap and
  other browsers are skipped; each import's data is kept and grows the store.

## Things moved by other programs

See [kept.md](kept.md).

- ("but we don't know about EVERY program that touches it", "well if we didnt see it disappear for longer than [duration]...") How long must a path be empty before something new there is another thing? Now 5 s; if unobserved, it's the same thing.
- A file replaced by a save is the same thing (also a delete-and-recreate while the app is off).
- Copies don't share kept data, though `user.*` attributes travel with attribute-preserving copies.
- Moves to another folder are found only once that folder is listed (finding them otherwise means a bigger index, or btrfs only); moves to another file system count as "Missing".
- Folder look settings follow learned moves; board links stay as paths.
- Should a shelf item trashed by another program leave the shelf, as with ours?
- Copied state folders aren't detected.

## Running and checking scripts

- A missing interpreter is a warning; a non-executable file a hint.
- Checkers run on open, also in previews, sandboxed with bubblewrap (without it they don't run, silently). They see your checker settings, not tools below home.
- Code servers are on, sandboxed, and start on Edit or a question. F12/Shift+F12 for definition and uses; another file opens in its own window.
- ShellCheck follows sourced files only if its settings say so. The first line is checked; want a switch of its own?
- "Run…" runs with your full access after asking once per file version. Want a setting to sandbox runs?
- Unsaved files offer "Save and run". A run ends with its window and the app; should it continue after closing the window?
- Restored windows say "Not running.". Offered for executables and `#!` files, without arguments. While running the window has the keyboard. No "Run…" in the page; trash and rename stay offered.

## Repository status in folders

- The mark sits before the name: `!` conflicted, `●` changed, `+` new, `–` ignored, with words "Conflicted", "Changed", "New", "Ignored". Right characters and words, and should ignored things only be
  paler?
- A folder with something new counts as changed; staged and unstaged are the same.
- Git only runs sandboxed, no setting. Want one, or trusted repositories run unsandboxed?
- Search doesn't know status. Column "Repository status": shorter name?
- Status refreshes when the folder is relisted. Only git (jj next); no signs in the page.

## Other programs asking you

See [asking.md](asking.md).

- ("accept/cancel buttons possibly") Buttons "Accept"/"Give up" (edits) and "Send"/"Don't send" (new). Ctrl+Enter accepts; no key gives up.
- Accept or Give up closes the window; closing it returns status 2 and the file on disk, keeping unsaved typing (`"accepts"` writes it).
- One ask per path. A missing path starts as empty text, written on Accept.
- The asked file opens in Edit and stays so next time. Restore the old mode instead?
- Unsaved typing returns into a rewritten file (git commit). Should Give up or closing discard it?
- Asked files open with the cursor at the start and a fresh view.
- A wrong `do ask` still starts the app with search. `git` prints the answered path.
- The asker is named by process (shells skipped, wrappers not). A picture that can't save without a place asks you to save or discard first.
- "Waiting for you" is a search list without a key. A notification only if the window isn't in front after 1 s. The window doesn't request focus without a token.

## Sound connections

See [sound_connections.md](sound_connections.md).

- The app speaks PipeWire's protocol itself; on plain PulseAudio nothing can be connected.
- Connecting a game to a voice chat just adds a connection beside the microphone (no virtual mic; noise cancelling may eat the game). The game stays on the speakers. Should the drag ask, or offer to
  disconnect?
- Connections stay after the app quits; ones the system made and you removed stay removed while both ends live. Anything not made by the session manager counts as yours.
- Level meters record (and may show in the desktop's indicator), only while visible.
- Columns "Audio from" and "Audio to", programs first, rows stable. Without "Show idle audio": what sound goes through, your connections and their ends. Is that "what does the user care about"?
- A disconnected silent recorder stays until the view closes. Window titles only on sway and Hyprland. Icons only from hicolor and pixmaps.
- A thing that gives and takes is one tile in a middle column; a program with several inlets is one box (identical inlets one tile); programs are grouped by process.
- Undo covers connect, disconnect, forget and moves, not across audio restarts or app restarts.
- Lines show moving stripes, wider and faster when louder (or pulses?).
- Keys: Right/Left follow the sound, Up/Down within a column; Enter, arrows, Enter connects. Should Right go to the next tile instead of onto the line?
- Every connection made is remembered, without a switch (or per connection?), only while the app runs. Disconnect keeps it remembered (dashed); "Forget this connection" ends it. Remembered by
  application id for all its streams; dots mark live remembered lines (does that read as "this stays"?). You can't connect to something absent.
- Discord and Vesktop capture inlets are treated as ordinary devices.
- The list "Audio apps and devices" (your words on lists of sound: "too hard to read", "ditto") has a row per tile, columns App, Direction, Connected to, Active, hidden Type; opening a row opens the view;
  its only action is "Disconnect from everything", without undo (should it be there?).
- Neither view is in the page, since a share covers only a folder.

## Installed software

See [software.md](software.md).

- ("install kde plasma. how? pray", "we wouldnt specialcase nix") The list opens with what was requested.
- Configurations elsewhere (a flake, standalone home-manager) aren't found. Add a setting?
- Rows are named by desktop entry; the same program from two sources is two rows; Nix outputs one row; a wrapper's process is guessed.
- Settings folders found by name are shown as "(guessed from its name)". Should guesses appear?
- `PDOG_SYSTEM_ROOT` is for trials. Should another system's root be a place to open?
- May the app run each source's tool to find updates, and fetch?
- May we ask Repology's maintainer for the data's terms (code GPL, data unlicensed)?

## Declared state

See [declared_state.md](declared_state.md). The engine is built, but no screen uses it yet.

- When you stop declaring an entry, each computer gets back what it had before the entry was first declared there, unless it was changed there since. Should it keep the declared value instead? For a
  package, giving back means uninstalling it if it wasn't there before, which is shown in the preview and not done without asking.
- Entries of a file that aren't declared stay as they are and are only listed. Should they be offered for declaring, or should everything in a file be declared once one entry of it is?
- Where does a new declaration go if you have several computers: for all of them, or only for the one you are at? The engine has no default, so a screen would have to ask each time.
- The declarations are in a git repository without a folder of files to edit: you clone it and push to edit by hand. Should there be a folder whose files you can edit directly?
- Which server or computer should the repositories be exchanged through, and when: by itself, or only when you say so? Nothing is exchanged now.

## Thumbnails on the disk

- In the app's own cache, not `~/.cache/thumbnails`. Share with other file managers (permanent deletion would then remove theirs too)?
- Up to 500 MB; none for encrypted or removable disks unless the cache is there too.

## Repository and CI

See `.github/workflows/`. You said "not on push eww" and "i mean see fucking crescent master ci".

- All workflows run only by hand. Should the quick "CI" run on pushes to master?
- Some bundled binaries have no recorded build. Rebuild all through the workflow (about 50 MB more in every clone)?
- The build workflow commits to its branch binaries that have run nowhere. A pull request instead?
- No docs site workflow, unlike crescent.
