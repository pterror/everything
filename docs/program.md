# The program

The desktop app is in `lua/pdog/`. What is settled is in [settled.md](settled.md), and it overrides this file. Each module describes itself in the
comment at its top. This file has what that leaves out.

## Running it

    bin/pdog [PATH]...            the app, or a request to the instance that runs already
    bin/pdog serve=FOLDER ...     a folder as a static website ([web.md](web.md), "Serving a folder")
    bin/pdog state=DIR            with its state in DIR instead of $XDG_STATE_HOME/pdog
    bin/pdog start=MODULE ...     another program in lua/, such as the checker

The other arguments are listed at the top of `lua/pdog/start.lua`. The app runs from a copy of its files in `$XDG_CACHE_HOME/pdog/program`
(`bin/pdog` says why), so a change to the code takes effect at the next start.

## Structure

- **Composition root:** `lua/pdog/startup/main.lua` and the other files in `lua/pdog/startup/`; in the web page, `lua/browser_client/startup/`. `lua/linux.lua` and `lua/windows.lua` belong to it as
  well: the implementations that need functions as powerful as the FFI ([c.md](c.md), "Security") are chosen there, so that those functions stay in these two files. Only the
  composition root chooses implementations, and it wraps their constructors for revoking access, replacing implementations and logging. Much of the code doesn't follow that yet
  ([backlog.md](backlog.md), "Dependency injection, interfaces and capabilities").
- **LuaJIT allows 200 local variables in a function,** and `main.lua` is mostly one function. What belongs to one subject goes into a module in
  `startup/`.
- **The computer** is an interface, `Computer` (`lua/computer/platform_interface.lua`), with an implementation for Linux and one for Windows.
- **A constructor takes what it uses of the computer as arguments:** an interface such as `EventLoop` or `FileSystem`, or a single function. A function
  that a system can lack is an `Optional` argument. `Computer` is the list of what a system offers, and only `lua/pdog/startup/main.lua` uses it.
- **A Way** (`lua/pdog/viewer.lua`) shows one kind of thing; `startup/viewers.lua` lists them. A Way defines no shortcuts, gestures, menus or
  surroundings, so that these can be replaced without changing it.
- **Windows reach things only through `lua/pdog/resource_client.lua`,** by address, as web pages do. So the same code runs in a page, and could show
  another computer's things. A window stores addresses, not objects, which is also how it finds them again after a restart. It saves them without the
  hash that `web/resource_server.lua` appends, and calls use the hash, so that an action can't reach a file that has taken the place of the one shown.
- **Actions** have the form `{ id, needs, run }`, based on ~/git/interact (`lua/actions/`). Unlike there, an action reports its end through a callback,
  pending work is an object with `cancel`, and bindings have no releases, holds, sequences or gamepads.
- **Default labels, shortcuts, menu positions and looks** are data in `lua/pdog/default_configuration.lua`. Interface texts follow
  [texts.md](texts.md).

## Opening and editing

- Everything opens for reading. In a text that is read, unbound letters, Enter, Backspace and Delete say how to edit, and Delete never deletes the file.
  A new text file, a draft, and text that another app asks to have written open ready to edit.
- Files are only written by "Save". Closing a window and "Quit" don't ask: unsaved changes are kept and restored.
- A copy contains what the person sees where they copy it: in a window, with that window's unsaved changes; in a list, what opening the file there would
  show. The original keeps its unsaved changes. Moving a file takes them along, and they stay unsaved. A link points to the original.
- Another program, or a pdog with another state folder, always gets a copy with the changes, and nothing is moved.
- Actions that can be undone don't ask for confirmation.
- A file can be in several windows. Texts then share one undo history and one saved state; tables and images keep unsaved changes per window. In a web
  page a file has one window, as a page's text fields can't share a text.
- Whether something is gone through like a folder (`is_place` of its view) is only known once a Way has opened it. No list of file endings decides it.

## Show in folder

From a file to the folder that has it, and from a folder to its parent or any folder further up. The folder opens with the entry on the way back
selected, also a hidden one.

- Ways there: Alt+Up; Backspace outside texts; "Show in folder" in search; the path that appears at the window's name while
  the pointer is on it, where each folder can be clicked; Ctrl+click on the name (the parent folder); right-click on the name (the file's menu).
- A click on the last part of that path renames, as a click on the name does.
- The same window shows the folder, so that Alt+Left goes back. A new window opens instead if replacing what the window shows would hide unsaved
  changes, stop playback or a program, or drop a comparison, a metadata view or another program's question (`lua/pdog/navigation.lua`).
- Ctrl or the middle button on a folder in the path: a new tab. Shift: a new window. In search, Ctrl+Enter and Shift+Enter do the same.
- Alt+Up in a text that is being edited moves lines up, and in a running program's window it goes to the program.
- A folder dragged out of the path is to be seen or handed to something, not moved. Another pdog window's tabs or controls: a tab there. A shelf, or a board
  that is being edited: added there. A board that is only viewed: as any other dropped file, so nothing is added. Another program: gets the folder, and isn't offered a move. A folder's file list: nothing, unless Ctrl (copy) or Shift (move) is
  held. The window it came from: nothing. Empty desktop: the folder opens there, where the desktop tells where a drag was let go (Sway 1.12 doesn't).

## Folders into themselves

- A folder isn't a place to drop itself or a selection that contains it, and neither is a folder inside it, also through a link (`lua/pdog/dragged_items.lua`).
  What another program drags is read for this when the pointer comes over the window.
- Pasting a cut folder there changes nothing and says why. Every storage refuses such a move too, since a link on a server can't always be seen from here.
- Copying a folder into itself copies what was in it, without the copy itself.

## State

- State is in `$XDG_STATE_HOME/pdog`: open windows in `open.json` (no passwords), and one file for each text with unsaved changes.
- The program doesn't wait for the disk when it writes typed text. After a crash the last word can be missing; after a power failure, more.
- Where an app folder can't be written to, a folder in memory stands in for it and is merged back later (`lua/files/app_folders.lua`,
  `lua/files/fallback_folders.lua`). It is made of real files, as SQLite and sockets need paths. Not built for Windows.
- If writing the state fails while the program runs, quitting writes the typed text and the session once more, into the folder in memory
  if the state folder can't be written to by then.

## Undo

Each window has its own undo. Undoing a file operation acts only on the item that the step put there, with one limit: in an ordinary folder, a file that
has the step's name counts as that file, since many programs save by replacing the file. So it can act on another file that was moved to that name.

## Controls next to the thing

The rules for their placement are at the top of `lua/ui/adjacent_controls.lua`. Where a window reaches off the screen, the handle at its right can lie
on the row of controls above it.

Sway draws popups above all windows, so there the controls are part of a floating window instead (`controls_beside_windows` under `desktop`;
[screens.md](screens.md), "Part of the window"). A tiled window keeps popups.

### Signs

An action that everybody knows by a sign shows only the sign in a row of controls, with name and shortcut on hover. Everything else is a word: a sign
that needs its name to be understood doesn't count. With sign and word, because the control shows what is set: Sort, Filter, Speed, Stroke width, Sound
track, Subtitles. Words on purpose: Edit (a pencil is the pen tool; backlog.md wants an icon), Rename, New tab (a bare plus means "add"), Maximize (a
square is Stop), Reset zoom and Fit, Side preview, Delete permanently (the trash can is "Move to trash"), and Find in a list (a second magnifier beside
Search).

## Facts about other software

### Compositors and Wayland

- Hyprland is tested with 0.57.2 and 0.49. It starts moving a window only from a press inside it, ignores input regions of floating windows, reports
  every window as maximized, and draws decorations and rounded corners itself.
- Wayland has no widely supported window identifier, so on Sway and KDE a window is found by invisible characters at the end of its title.
- During a drag, Hyprland reports modifier keys and Sway doesn't, so on Sway the keys held at the start count.
- A drag can't change what it offers, and file managers move whenever they may, so other programs are offered moving only if Shift is held when the drag
  starts. Wayland has no drag action for links. We never delete anything because another program said it moved it.
- Hyprland sends no "leave" when a drag goes where there is no surface, and reports the drop to the last surface (`lua/wayland/window.lua`).

### Browsers

- Firefox 160 gives a dropped image re-encoded (PNG or JPEG, so a GIF becomes a still), whatever types it offers. Chromium gives the original bytes.
- Browsers keep Ctrl+N, Ctrl+T, Ctrl+Shift+T, Ctrl+W, Ctrl+Tab, Ctrl+Shift+Tab, Ctrl+Page Down and Ctrl+Page Up for themselves.
- After a click into the browser's PDF viewer (Firefox, Chrome), the app's shortcuts don't work until a click outside it. Chrome on Android has no
  viewer.

### PDF

PDFium isn't in the repository: the app offers to download it, from a third party's builds (github.com/bblanchon/pdfium-binaries). It runs in a locked
process that gets the open file and a few fonts, so that a malicious file can't reach anything else. Of a variable font PDFium takes the default, which
in some is the thinnest weight. PDFium's own fallback fonts have no Arabic, Hebrew or Thai. The Windows code hasn't been tried there; a locked process
there can only read fonts that Windows lets every such container read, not fonts installed for one user.

### Other programs that the app runs

- **Checkers** such as ShellCheck are the person's own programs, but the text can be anybody's, and some run code from settings files beside it
  (ESLint, luacheck). So by default they run in bubblewrap (`lua/writing/external_checker.lua`). A checker installed in the home folder isn't available
  there.
- **Git** runs in bubblewrap too, because a repository's own settings can name programs that `git status` starts.

## Folders in a repository

Nothing is committed, staged or fetched, and the index isn't written, so "ahead" and "behind" are as of the last fetch. The folder's list is shown
before anything is asked of git. Git is behind an interface (`repositories.folder_state`), and the view knows nothing of it. Without bubblewrap there
are no signs.

## Folders on servers

The connection is the installed `ssh` program, so keys, the agent, `~/.ssh/config` and `known_hosts` are ssh's own. Nothing that is typed in answer to
its questions is kept. Only "Connect to server…", a saved server and "Reconnect" log in, so that a window that reloads doesn't ask for a password by
itself. Servers have no trash.

## Handing over a drop from a shell

A shell that draws the desktop can pass on what was dropped on it: `bin/pdog drop=-` reads `{ "screen": name, "x": , "y": , "data": { type: base64 } }`
(`lua/pdog/external_drop.lua`). With Quickshell (`QtQuick`, `Quickshell`, `Quickshell.Io`, `Quickshell.Wayland`):

```qml
PanelWindow { // one per screen, such as an existing background window
	id: background
	WlrLayershell.layer: WlrLayer.Background
	DropArea {
		anchors.fill: parent
		onDropped: drop => {
			const data = {}
			for (const type of drop.formats)
				if (/^(image|text)\/|^application\/(octet-stream|x-moz-file-promise-)/.test(type))
					data[type] = String(Qt.btoa(drop.getDataAsArrayBuffer(type)))
			handOver.drop = JSON.stringify({ screen: background.screen.name, x: drop.x, y: drop.y, data: data })
			handOver.running = true
			drop.accept(Qt.CopyAction)
		}
	}
	Process {
		id: handOver
		property string drop
		command: ["/path/to/bin/pdog", "drop=-"]
		stdinEnabled: true
		onStarted: { write(drop); stdinEnabled = false }
		onExited: stdinEnabled = true
	}
}
```

## Planned: the log

Not built. The log is a thing with `list_entries` and `follow_entries`. The logging that the composition root wraps around constructors reports each
call to it: the function, its object, its parameters and the result. Things in an entry can be opened, and finished calls that only read are removed.
What it may contain is in settled.md, "Safety and privacy". Open for the user: how long it's kept. Proposed: calls inside the program
until it ends. An action that somebody ran is kept with its arguments as long as the history entry of what it changed, so that it can be repeated later (backlog.md, "Automation and putting programs together").

## Known limits of the interfaces

1. Marks identify a thing by a `Kind` (`lua/resource_annotations/mark.lua`), but the program uses addresses.
2. A `File` has no name, and each of its properties takes a separate call.
3. A `Folder` can only be listed. Searching goes through all its subfolders or an index (`lua/folders/folder_search.lua`), so whole disks aren't
   searched.

## Open questions for the user

The current behavior comes first.

1. **First start:** no window but the search window. Or show the home folder?
2. **Pasted or dropped files:** copied. Or link to the original, so that edits change it? That needs permanent access to it.
3. **"Move to trash" with an open window:** the window stays, so that it can be undone there.
4. **Ctrl+Z:** the last action in this window. Or anywhere? The user said "depends on intent, ideally should be obvious what is being undone".

Whether to keep server passwords in the keyring is in [questions.md](questions.md).
