# Screenshots, save dialogs and the portal backend

What the user said, and all of it: the app's "Edit" begins the way the screenshot editor of their own shell does ("see qti's screenshot tool for reference"); "ooh maybe if we get
parity enough we can replace the existing qti screenshot editor"; told that the app would then have to take the screenshot itself: "on every os !! umm also ctrl+c and ctrl+s
which requires save dialogs."; and "possibly we wanna provide xdp also". Everything else here was concluded by an LLM and may be wrong. The choices taken so far are in
[questions.md](questions.md), "Screenshots".

Built: a screenshot of all screens on compositors with wlr-screencopy, drafts, "Save as…", a copy that survives its window, `pdog do`, and global shortcuts through the portal.
Not built: every other way of capturing, an "Open" dialog and the portal backend.

Facts about other software were looked up on December 27, 2026 (sources at the end). "(unverified)" marks what is from memory or inferred.

## Design

There is no separate screenshot tool, window, store or settings. A capture is an image that isn't saved yet; a save dialog is how a window asks for one argument of an action;
a portal backend offers the same functions over D-Bus, which is one more frontend.

## Parity with qti's screenshot editor

The reference is `~/git/qti/app/screenshot-editor/screenshot-editor.qml`. It captures all screens before showing a window, starts with the crop tool, and has select, eraser,
shape, arrow and text tools, stroke and fill color, size and font family. The wheel changes the size and Ctrl+wheel the tool. The first Escape after an edit warns and the
second discards. Ctrl+C copies the result and Ctrl+S saves it through a file dialog; both close the window. After a copy its process stays alive until the clipboard changes.

Still missing in the app:

- a font choice for the text tool (the app's font chooser, [fonts.md](fonts.md));
- closing the window after Copy or Save, for a screenshot started by the global shortcut.

The window shows a new screenshot before it's encoded. Another process gets the pixels before the window opens and stores the draft as QOI; it goes on to do so if the app is
killed meanwhile (`lua/image/screenshot_draft_storage.lua`). Until then the draft file holds a placeholder, and the app shows and hands out the pixels that it has.

The draft's file name ends in `.qoi`. The title that people see is kept separately (`lua/pdog/draft_files.lua`), and renaming a draft changes only the title. Wherever a screenshot
leaves the app, including into the system trash, it's a PNG named after the title. The app encodes that PNG in steps of 4 ms, so that it doesn't block.
That PNG compresses rows as differences from the row above and repetitions of the previous pixel only, which is faster than for other PNG files.

## Unsaved screenshots and other drafts

A draft is a thing that hasn't been saved anywhere yet, such as a screenshot. It is a real file in `drafts/` in the state folder, so that opening, restoring after a restart and
unsaved changes work as for any file. It isn't among the user's files until they save it. It never expires, since unsaved changes are never forgotten.

A draft has no original, so putting one into a folder, or into the trash, makes a file there and removes the draft, once the file is complete (`lua/pdog/undoable_actions_for_drafts.lua`).
Undo brings the draft back: until the next start that can't undo it any more, its file is in `drafts_set_aside/`. The draft stays if it was changed since it was copied, if another program
is waiting for an answer about it ([asking.md](asking.md)), or if it was given to another program. Compressing a draft leaves it too. The archive goes to the folder where the last
draft was saved, or to the home folder, and the window says so.

Ctrl+S on a draft is meant to ask for a place, as in every program whose document has no file yet. Only picture drafts do that so far.

## Save and Open dialogs

A save dialog asks for an action's "place" argument. A caller that already has the value (a key binding with arguments, the command line, HTTP) passes it and isn't asked.

The dialog is an ordinary folder window with a name field. That way there is no second file manager, and whatever folder windows get (bookmarks, recent places), the dialog has
too. It isn't modal: other windows keep working.
The field takes a name or a path: absolute, from the home folder with `~/`, or relative to the folder that the window shows. A line below it says where the file will be
saved, with the extension that the action adds, or why it can't be saved there; Enter then leaves the prompt open. What is typed before the field has appeared goes into it.

- A file that is already there is replaced only after a question. The new file is first written completely under another name; then the old one goes to the trash and the new one gets
  its name, and if renaming fails the old one comes back. A program that stops between those two steps leaves the old file in the trash and the new one under the other name. Quitting waits until this is done.
  The file that is open in the asking window, and a file with unsaved changes, aren't replaced.
- A missing folder isn't created.
- If writing fails, such as on a full disk, the prompt shows what was typed and why it failed, and saves when it is confirmed again. If the asking window has been closed, a notice says why instead.
- In a web page there are no folder windows: the window that asks shows the field itself, takes only paths below the folder of its file, and doesn't replace files.

The parts are separate modules in `lua/pdog/`: `typed_save_path_parsing.lua` (parses the typed text; no access), `save_destination_lookup.lua` (finds what is there; read access only,
`read_only_item_access.lua`), `status_line_text_prompt.lua` (a text field with a line below it; knows nothing about files), `existing_file_replacement_decision.lua`, and
`new_item_saving.lua`, which uses them.

Not built:

- The search window answering too: "folders are wrong", so a place should be findable, not only navigable.
- Asking for existing things ("Open"): the same folder window without the name field, where the selection is the answer.
- The system's dialogs as other implementations: the portal FileChooser (as a caller), `IFileSaveDialog`/`IFileOpenDialog`, `NSSavePanel`/`NSOpenPanel`. In a sandboxed build
  (Flatpak, Mac App Store) only the system's dialog grants access to a file.

## Capturing the screen

The interface is `lua/screens/screen_capture.lua`. It returns pixels, and the caller decides what to do with them. It has no region argument, as a region is a crop, the
editor's first tool. Selecting an area with the system's own tool (the portal's `interactive`) would be another `capture_source`.

There is one implementation, wlr-screencopy. With more, the composition root chooses by a setting, and the default prefers one that never asks the user for permission over one
that asks once, then one that asks each time. Existing programs can be implementations too (`grim`, `spectacle -b -n -o`, `gnome-screenshot -f`, `maim`, `screencapture -x`).

| System | Way to capture | Asks the user | Limits |
|---|---|---|---|
| wlroots compositors, Hyprland, niri | `zwlr_screencopy_manager_v1` (deprecated, but the only one in Debian 13's and Ubuntu 24.04's Sway) | No. Hyprland ≥ 0.49 can ask or deny per program if `ecosystem:enforce_permissions` is on; a denied program gets a black picture that says so | No windows |
| Sway ≥ 1.11, Hyprland ≥ 0.54, COSMIC, river, labwc, Mir | `ext-image-copy-capture-v1`: screens, and windows with `ext-foreign-toplevel-list-v1` (Sway ≥ 1.12); pointer painted in or separate | No (Hyprland as above) | Not in niri 26.04 or Mutter; KWin refused it (bug 513785). Says nothing about color or HDR |
| Older Hyprland | `hyprland-toplevel-export-v1` for a window | As above | No decorations or rounding, popups clipped |
| GNOME | Only the portals. `org.gnome.Shell.Screenshot` is closed to other programs; `org.gnome.Mutter.ScreenCast` is open, but private and may be closed | See the portal rows | |
| KDE | `org.kde.KWin.ScreenShot2`: screen, all screens, area or window, with pointer and native resolution as options | No, if the program's `.desktop` file lists the interface in `X-KDE-DBUS-Restricted-Interfaces` (secondary sources) | No HDR (bug 495111) |
| Portal Screenshot | Writes a PNG and returns its URI: the whole screen, or with `interactive` the desktop's own tool. A `target` argument (1.21.2) isn't in Debian 13 or Ubuntu 26.04 | Non-interactive: once per program (programs without an app id share one answer). Interactive: no | No pointer, no choice of screen, window or rectangle without the user |
| Portal ScreenCast | One frame of a PipeWire stream: screens or windows | A dialog each time, unless a `restore_token` with `persist_mode` 2 is kept | Needs a PipeWire video client, which the app lacks |
| X11 | `GetImage` or MIT-SHM on the root window (built: `lua/x11/screen_pictures.lua`), Composite for a window, XFixes for the pointer | No | Covered parts of a window need a compositing manager |
| Windows 10 1903+ | `Windows.Graphics.Capture`, one item per monitor or window; HDR | Draws a yellow border; removing it (Windows 11) needs consent and a manifest capability. Behavior for programs without a package is unknown | |
| Windows 8+ | DXGI Desktop Duplication: per output, not rotated, pointer separate; `DuplicateOutput1` for HDR | No | Not the secure desktop; at most four duplications at once |
| Any Windows | GDI `BitBlt` | No | HDR probably washed out (unverified) |
| macOS 14+ | ScreenCaptureKit `SCScreenshotManager`; HDR from macOS 15. The older CoreGraphics calls are gone from the macOS 15 SDK (secondary source) | Screen Recording permission, and from macOS 15 a recurring alert (secondary source). The system picker may avoid it (reports differ) | |

No system gives one picture of screens with different scales at their own resolution, so the app combines them at the highest scale. The design would rather keep the screens'
images separate, so that a crop within one screen keeps its exact pixels.

Only Windows and macOS 15+ hand out HDR pixels with their color meaning. The app's images are 8-bit sRGB, so HDR from there has to be tone-mapped, and the user told.

Where the pointer comes separately (ext-image-copy-capture, Desktop Duplication, XFixes), it could become a movable, deletable shape of the drawing.

## Clipboard

A Wayland clipboard is lost when the program that owns it ends, which is why the app encodes a copied image before closing its window and keeps running while it owns the
clipboard. Data control (wlroots, Hyprland, KWin, niri, COSMIC) would allow owning it without a window; Mutter keeps one format itself. This doesn't rely on the clipboard
history, which can be off.

On Windows, offering only `image/png` gives the registered "PNG" format, and many programs only read `CF_DIB` (unverified).

## Starting a screenshot from anywhere

| System | Global shortcut |
|---|---|
| KDE, GNOME ≥ 48, Hyprland | The portal GlobalShortcuts: the program proposes a key, the desktop or the user decides. The program needs an installed `.desktop` file. On Hyprland the user binds the key in their configuration |
| Sway, niri, COSMIC, labwc, river, GNOME < 48 | No portal: the user binds a key to `pdog do capture_screen` |
| X11 (not built) | The portal if the desktop has one; `XGrabKey` on the root window; fails if the key is taken |
| Windows (not built) | `RegisterHotKey`; fails if another program has the key. Print Screen opens the Snipping Tool on Windows 11 unless turned off in Settings, Accessibility, Keyboard |
| macOS (not built) | Carbon `RegisterEventHotKey` (no permission, unverified); an event tap needs a permission |

The app proposes Print and never writes into a compositor's or shell's configuration.

## Portal backend (not built)

xdg-desktop-portal (the frontend) is what programs call (`org.freedesktop.portal.*`). It passes requests to a backend: a program that owns a bus name and answers
`org.freedesktop.impl.portal.*` at `/org/freedesktop/portal/desktop`. As the FileChooser backend, the app's folder window appears when another program asks for a file. Windows
and macOS have nothing like this.

### Interfaces

| Interface | Use in the app |
|---|---|
| FileChooser (`OpenFile`, `SaveFile`, `SaveFiles`) | The Save and Open dialogs above. `choices` (the caller's extra options) need room in the dialog. Only `file://` URIs can be returned, so a file in an archive or on another computer, or a draft, has to be refused or copied out |
| Access (`AccessDialog`) | Needed: the frontend asks its permission questions through it, including before a non-interactive screenshot. It is a confirmation dialog |
| Request | Required: each call has an object at `handle` whose `Close()` cancels it. Newer frontends also expect a `Created` signal |
| Screenshot (`Screenshot`, `PickColor`) | Where the app captures by itself; not on GNOME, where it would call itself through the portal. `PickColor` is the eyedropper, without alpha |
| AppChooser | Later, with default applications: the app's "Open with" list |
| Settings | Not now: it reports the desktop's appearance. It fits if the app becomes the shell or compositor ("tbf we're supposed to be a compositor ish") |
| Clipboard | No: it only exists within a remote desktop or input capture session |
| GlobalShortcuts, ScreenCast, RemoteDesktop, InputCapture | The compositor's job |
| Others (Notification, Wallpaper, Secret, Print and more) | Not looked at |

### Installing and choosing a backend

- A `.portal` file has `DBusName=org.freedesktop.impl.portal.desktop.pdog` and `Interfaces=`. Per-user ones are read from frontend 1.20.1 on; before that (Ubuntu 24.04 has
  1.18.4) it has to be in the system directory, which needs root or a package.
- `portals.conf` chooses the backend per interface (`[preferred]`). `<desktop>-portals.conf` wins over `portals.conf`; the user's directory is searched before the system's.
  1.18.4 reads only the first file found.
- The frontend reads both only at startup: a change needs a restart of `xdg-desktop-portal` or a new login (unverified).
- The backend must be D-Bus activatable, with a `.service` file. That this works from `~/.local/share/dbus-1/services` is unverified.
- There is no fallback: if the chosen backend fails or can't start, the calling program gets no file.

Since one user may use several desktops, Screenshot goes into a second `.portal` file with the same bus name, which `portals.conf` names only where it works.

The `.portal` and `.service` files change nothing by existing, so a package can install them. Making the app the backend is a separate action that asks first: it says what
changes, for which programs, what happens when the app isn't running and how to undo it. It never edits a file that is read-only or generated (as on NixOS), and undoing it
restores the previous line.

### When a request starts the app

The app starts without restoring the last session, shows the dialog, and stays for a while (a setting) before it ends. D-Bus gives up if the name isn't taken in time (25 s by
default, unverified). Before a running instance restarts, it has to cancel open requests.

### What it still needs

- The serving side of D-Bus interfaces generated from their XML, as the calling side is. `lua/dbus/served_object.lua` already answers Introspectable, Properties and Peer.
- To place the dialog over the caller's window: xdg-foreign, as `parent_window` is `wayland:<handle>` or `x11:<xid>`; for `modal`, `xdg-dialog-v1`. Both are optional.
- A place for screenshots taken for other programs: `$XDG_RUNTIME_DIR/pdog/`, not among the user's pictures.

### Open questions

The numbers are those of [questions.md](questions.md). Each has what the LLM that wrote the design would choose.

6. **May the app write `portals.conf` after asking, or only show the line?** Write it if the file in effect is an ordinary one in `$XDG_CONFIG_HOME` or none exists; otherwise
   show it. If "never writes into configuration" covers this file too, always show it.
7. **Which interfaces, in what order?** FileChooser with Request and Access first, then Screenshot, then AppChooser; not Settings or Clipboard.
8. **May another program's request start the app?** Yes, as dialogs would otherwise fail while it's closed. The question that turns the backend on says so.

## Sources

- Wayland protocols at [wayland.app](https://wayland.app/protocols/); [Hyprland permissions](https://wiki.hypr.land/0.50.0/Configuring/Permissions/);
  [KWin bug 513785](https://bugs.kde.org/show_bug.cgi?id=513785), [495111](https://bugs.kde.org/show_bug.cgi?id=495111).
- [Portal documentation](https://flatpak.github.io/xdg-desktop-portal/docs/) and [source](https://github.com/flatpak/xdg-desktop-portal) (`NEWS.md`,
  `desktop-portal/xdp-portal-config.c`).
- [KWin ScreenShot2 XML](https://invent.kde.org/plasma/kwin/-/raw/master/src/plugins/screenshot/org.kde.KWin.ScreenShot2.xml);
  [Mutter ScreenCast security](https://discourse.gnome.org/t/security-for-mutter-screencast/35009).
- learn.microsoft.com ("Screen capture", "Desktop Duplication API", `RegisterHotKey`); developer.apple.com (ScreenCaptureKit,
  [thread 765103](https://developer.apple.com/forums/thread/765103)).
