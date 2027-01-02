# Launcher

The user asked: "launcher? see e.g. ~/.config/quickshell/io/search/ (but also actual prior art, maybe launchy and its plugins) for prior art".
What they asked for is prior art to learn from; what follows was concluded by an LLM, except where it's quoted.

## 1. What the launcher is

The launcher is the app's search window (Ctrl+K, `lua/pdog/command_palette.lua`), which can also be called up while another program has the keyboard.
It isn't a separate program, window or mode, and it searches the same things however it was opened. Launching is searching: find a thing by what is
known about it, and act on it ([settled.md](settled.md): one kind of search; nothing gets its own launcher).

Installed applications are one search source among others, and the launcher isn't built around them. The user: "tbf that's quickshell. in our
case... applications probably an escape hatch". So an empty search field never lists applications, and what the app can do itself comes before an
application that fits equally well and was chosen as often. Where the app has its own way to show a file, that comes first, and
another program is only another way to open it.

## 2. Search sources and the order of results

`lua/pdog/palette_sources.lua` defines a search source. These are the rules a new one has to keep, and the reasons.

- **Typing never waits.** Everything runs in one Lua process, so returning at once isn't enough: work done for a keystroke may grow with the size of
  the result, not with the amount of data. Anything larger is indexed or runs in another process.
- **A source that isn't asked costs nothing.** It's opened at the first question, not at the start of the app, including finding out whether it can be
  had on this computer.
- **A source that would start a program or ask a server runs only when the user chooses its line**, never while they type.
- **A source doesn't order its results against other sources.** The search window does: first by how well the text fits the name, then by what was
  chosen before (for this text, then for any text), then by the order of the sources. Where sources report their own scores, the scores aren't
  comparable, and a slow source moves the top result.
- **A scope word at the start doesn't exclude the other sources.** In "task manager", "Tasks in notes" is asked for "manager" and every other source for the whole text, as the
  word can be the beginning of a name. Only `in:task` asks nothing else.
- **What other systems call an action** is in its `alternative_action_names` and ranks like its label. A match of its other search words ranks below everything found by name.
- **An answer,** such as the result of a calculation, comes first and the other results stay: "1 in 2" may also be a file name.
- **A late result can still go above what is shown** and take the selection. Enter pressed before there were any results runs the first one that
  arrives, but never one that creates something.
- **Sources of things** search through `search.searchable`'s `SearchableSource` ([finding.md](finding.md)). Text that is read as something else than
  words, such as a calculation, goes to `query_answers.query_answer`.
- **A page in a browser** gets its results from the computer (`lua/pdog/search.lua`). An entry can't run a function there, so it needs `opens` or
  `copies`.

Connecting a library as a source takes more than its `SearchableSource`: something to search that the person has set (an account, a folder or a
file), an address that a window can open, and a way to show one result. Most libraries lack these.

A result is meant to be a thing with an address, with Enter running the default action of its type: its other actions and its preview then come with
it, the default can be changed like any other, and it works across a connection, which functions don't cross. Today each entry brings its own `run`.

**Notes and tasks** are found as the files they are, without opening a notebook (`lua/pdog/notes_source.lua`, `lua/pdog/note_files.lua`). Limits:

- A note's text is only found in a folder that has an index, and a task's own words only find it there too. Without one, notes are found by name.
- The words have to be all in the file's name or all in the note's title, not spread over both.
- A page in a browser doesn't find the notes of a shared notebook by their titles.
- A title written into an Org file in place can take 30 s to be found, as that doesn't change the folder's modification time.

## 3. Starting installed applications

`lua/applications/` lists the `.desktop` files of the desktop's menu and starts them, not sandboxed, as the desktop would: a sandboxed browser that
can't see the user's profile isn't what they asked for. A typed command line isn't run at all, as one wrong Enter in a search field would run
anything with the user's rights.

What the Linux implementation doesn't do, and what it takes:

- `DBusActivatable=true` means calling `org.freedesktop.Application.Activate` instead of running `Exec`.
- The new window may only take the focus with an activation token (xdg-activation-v1, in `XDG_ACTIVATION_TOKEN`), and the compositor may refuse.
- `Terminal=true` entries are left out. The Desktop Entry Specification names no terminal, so launchers have a setting for it.
- Each entry in `Actions` would be an action of the application.
- Entries in subfolders aren't read.

There is no Windows implementation. The places to read are the Start menu folders of the user and of all users, `App Paths` in the registry, and
`shell:AppsFolder` for packaged apps, which start through `IApplicationActivationManager::ActivateApplication`.

## 4. Calling the search window from anywhere

- **Starting `bin/pdog` again** reaches the running app, which opens the search window, or closes it if it's open. The user binds a key to that
  command in their desktop's settings. This works wherever a key can run a command, so it stays even where the next way exists. A second start loads
  only the C library before it notifies the app (`lua/linux/notify_running_instance.lua`), to be quick enough for a key.
- **A global shortcut from the desktop** (`lua/keys/global_shortcuts.lua`). The preferred key is Super+Space. The app never writes into a desktop's
  or compositor's configuration; it says what to add.
  - The GlobalShortcuts portal exists on KDE from Plasma 5.27, GNOME from 48, and Hyprland from 0.24.1 with xdg-desktop-portal-hyprland. Not on Sway,
    COSMIC or the GTK portal.
  - The portal refuses an app without a `pdog.desktop` file ("An app id is required"; [screens.md](screens.md), "The entry in the applications menu").
  - Hyprland assigns no key: the user binds one, either to the command (works whether or not the app runs) or to the shortcut `pdog:find` with
    `hl.dsp.global` (only while it runs).
  - Windows would use `RegisterHotKey`, which fails if another program has the key. Combinations with the Windows key are reserved for the system.
- **The tray icon** opens it too.

The app has to be running, or a key press starts all of it and restores its windows first. "Keep running when all windows are closed" (off by
default) avoids that.

The search window closes on a press outside of it ([screens.md](screens.md), "Presses outside of a window"). On Hyprland and GNOME, on X11 and on
Windows it is an ordinary floating window. On other Wayland compositors with layer-shell it is pinned above all windows with the keyboard
([screens.md](screens.md), "Pinned to the screen"): the `overlay` layer with `exclusive` keyboard focus, which every version of the protocol has, over
transparent surfaces that cover every screen and receive the presses beside it. GNOME has no layer-shell, and an ordinary window there only gets the
focus with an activation token. On Windows, PowerToys Run notes that its window "might not get focus when triggered from an elevated window".

## 5. Reasons for the choices in the open questions

These belong to "Launcher" in [questions.md](questions.md). Where a choice is about something that isn't built, it's the plan.

- **Sources that ask a server are off at first,** each says what it sends and to whom, and nothing is sent until Enter: what is typed would leave the
  computer. Where a table can be fetched instead, such as the day's exchange rates, fetch it and compute here. The same goes for package searches
  that may go online (`nix search`, `snap find`).
- **Sources that need an account or a chosen folder are off** until it's set.
- **Windows would propose Alt+Space,** as Launchy and PowerToys Run do, since it can't have Win+Space.
- **Scope words** are the ones from the user's own launcher (`pkg`, `game`, `steam`), which they already type.
- **No matching of letters out of order:** the app's search matches words and parts of words, the same in every source, and ordering by what was
  chosen before covers most of what fuzzy matching is for.
- **No passwords as a source:** they're never displayed or cached ([settled.md](settled.md)).
- **Other actions of a result** would be the menu that a right-click opens, opened for the selected result with the menu key. Its look is decided
  with the user on something they can try.
- **Learning from what was chosen** should come with an action that forgets it. It's a record of what the user typed.

## Sources

[Desktop Entry Specification](http://specifications.freedesktop.org/desktop-entry/latest/),
[xdg-activation-v1](https://wayland.app/protocols/xdg-activation-v1),
[portal GlobalShortcuts](https://flatpak.github.io/xdg-desktop-portal/docs/doc-org.freedesktop.portal.GlobalShortcuts.html),
[wlr-layer-shell](https://wayland.app/protocols/wlr-layer-shell-unstable-v1),
[RegisterHotKey](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-registerhotkey),
[Windows application registration](https://learn.microsoft.com/en-us/windows/win32/shell/app-registration),
[PowerToys Run](https://learn.microsoft.com/en-us/windows/powertoys/run)
