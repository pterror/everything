# Windows

The operating system. No system is the normal case (settled.md, "Platforms"): code works with interfaces, and Linux and Windows each implement them. The Windows code is in `lua/windows/`, its C in
`data/c/win/` and `data/c/shut/`.

## Design

**C.** Windows is reached through a library of ours (`win.dll`), bound from its header like SQLite and TLS. Binding Windows' own headers works for reading them, but what is needed most can't be stated
as claims (c.md): Windows writes into memory after a call has returned (overlapped I/O), calls a program back at any time (window messages) and uses COM objects. In Lua, each of these would be
trusted code. The library contains no rules that another system's implementation would need too.

**Building.** `bin/luajit lua/built_from_source/native.lua native/windows-x86_64 windows-x86_64 win` rebuilds `win.dll` on any system with a MinGW-w64 cross compiler. A change to the C has no effect
until the DLL is rebuilt.

**Paths.** Inside the program, `/C:/Users/me` is `\\?\C:\Users\me`, `/UNC/server/share` is `\\?\UNC\server\share`, and `/` contains the drives.

**Sandbox for reading untrusted files** (pictures, films, PDFs, fonts, code coloring): LuaJIT in a less privileged AppContainer (`data/c/win/source/locked.c`).

- It checks its own restrictions before it reads the first byte. If one is missing, the file isn't opened and the reason is shown.
- The containers reach the program's own files through one capability, which is added to the access list of the program's folder at the first start and stays there. In `C:\Program Files` containers
  can read anyway. Where neither applies, such as a folder on `C:\` that an administrator made, nothing is opened.
- Windows starts no container without a profile (ERROR_FILE_NOT_FOUND), but only the start needs it. The profile is deleted right after, so none is left if the program is killed.
- Data that isn't a file, such as a picture in a web page, is put in a temporary file that is deleted on close, also if the program is killed. After a power cut it stays.
- Grammars that we don't ship aren't loaded: Linux restricts the process further before loading one, and that isn't built here.

**Sandbox for other programs** (`lua/windows/commands.lua`, `data/c/win/source/programs.c`): AppContainer plus job object. Nothing uses it yet: `create_command_runner` is nil in
`lua/windows/system.lua`.

- A container alone doesn't keep a program away from other programs' windows and the clipboard. The job object does.
- Access to a folder is an entry in its access list, which changes the user's folder (Linux doesn't need that). It's removed afterwards. Each change is recorded first, so the next start can undo what
  a killed run left.
- Such a program can still read what Windows lets every container read: Windows' own files and `HKCU\Software` in the registry.

**Microsoft Defender** scans every file that is new to it. The first start after installing took 10 to 25 s, the first code coloring half a minute, the first picture after that or after a reboot up
to 30 s (later 0.1 s), and a new `pdog.exe` was once held for 18 s before it ran at all, when it can't show anything. That's why a sandboxed process gets 5 minutes to start but only 30 s of
inactivity afterwards.

**Windows facts that limit windows**

- Behind a window with transparency (a layered window), the pointer goes through exactly where alpha is 0. Where the window should get it, 0 is replaced by 1 of 255.
- Nothing is blurred behind a window (`can_blur` is false). Windows only blurs behind windows that aren't layered (`DWMWA_SYSTEMBACKDROP_TYPE`), mixes in a color of its own, and without a graphics
  card paints gray. A second window right below, just for the blur, would work; it needs a computer with a graphics card to try.
- A window can be moved to its virtual desktop only once it is registered, so it's hidden (cloaked) until then. No documented call switches desktops; activating a window does.
- Windows tells where all windows are (`lua/windows/standing.lua`). The program uses that only if all screens have the same scale, as otherwise they share no logical coordinates.
- A window that another program starts unprompted doesn't get the keyboard; it only blinks in the taskbar.
- Input methods go through IMM32: the position of the candidate list is set, but the text around the caret isn't reported.
- A press on the shadow of a popup is swallowed if another program's window is below it.
- The clipboard's content survives the program: when the last window closes, it's handed over to Windows.
- Files dragged from a mail program or browser that don't exist on disk (`CFSTR_FILECONTENTS`) aren't read.

## The download

`lua/windows/packaged/package.lua` makes a ZIP. It takes only the files that git tracks, and the grammars, which aren't in the repository (151 MB, 12.7 MB packed):
`bin/luajit lua/built_from_source/native.lua native/windows-x86_64 windows-x86_64 languages` builds them. Without them text isn't colored.

Nothing has been published. It isn't signed (a certificate costs money every year), so Windows shows "Unknown publisher" the first time. There is no installer and no Start menu entry. Whoever
publishes it has to put the sources of FFmpeg and dav1d beside it (`data/built_from_source/sources.txt`), as the LGPL requires.

The user chose the notification area icon: darker edges than the program's icon (`lua/windows/packaged/icon.lua`).

## What was tried

Windows 11 26H2 in a virtual machine without a graphics card, speaker or network, with the download unpacked by Explorer and started by an account without settings. Wine is 11.0, and isn't Windows.

| | On Windows 11 | Only in Wine | Nowhere |
|---|---|---|---|
| The program | start, folders, texts, data files, saving, looks, settings, magnifier over several windows, colors from packed grammars, icon, dark and light while running, quitting and restoring all windows (also after being killed), files on the command line, "Open with" and its removal | | |
| Files | reading, writing, renaming, new folders, trash and restoring, holding | links, hard links, alternate data streams, change notifications, drives | that links need developer mode; names over 260 characters; what is on disk after a power cut; network shares |
| Sandboxes | both kinds; cleanup after a crash; 200 MB at once refused where 100 are allowed | refusal where there's no AppContainer | |
| Pictures, films | pictures, small ones in folders (also of films), a film's pictures and sound through `video/video_reader.lua` | | the video viewer |
| Sound | time advances without a speaker | a tone without gaps | a real speaker, latency, changing the speaker |
| Network | | names, connections, listening, TLS with Windows' certificates | |
| Windows | partial and full transparency, moving, resizing with a fixed aspect ratio, click-through on empty areas, restoring positions and virtual desktops | pinned to an edge, nested popups, scale 1.5 | a graphics card, changing scale while running, a screen going away, restoring to a second screen |
| Input | pointer, wheel, keys, shortcuts | characters without a key | touch, input methods, dead keys, AltGr, touchpads |
| Clipboard, dragging | a file dragged to the desktop, and one from Explorer into a folder | text, HTML, PNG, files and a type of our own between two processes | text and pictures with other programs |

A program in a sandbox was refused on Windows 11: reading or writing the user's files, creating files in their folders or in `Public`, writing where it was given read access, reading or ending the
program that started it, the clipboard, seeing any window, 127.0.0.1 (also with network access), and changing what starts with Windows.

## Testing the sandbox

Run this in the program's folder, without administrator rights, on the computer where it's installed, and again after a large Windows update:

    bin\luajit.exe lua\windows\packaged\test_sandbox.lua C:/Users/NAME/AppData/Local/Programs/pdog

The last line has to be "It holds." Otherwise we need the whole output and the Windows version (`winver`). "Windows can't shut it in" means that no picture is opened there, so nothing is at risk.

## What is still to come

`lua/windows/system.lua` shows what's missing: the fields set to nil and those marked TODO. The approaches known so far:

| | Would use | |
|---|---|---|
| The lens over screens of different scales | a lens window for each | how logical pixels continue from one screen to the next has to be decided |
| Hiding all windows | `ShowWindow(SW_HIDE)`, written in `windows/window_hiding.lua` | `set_windows_hidden` is connected once `win.dll` is rebuilt. Without the tray icon, the way back is starting the program again and choosing "Show all windows" |
| Recording sound | WASAPI | Windows doesn't ask the user before such a program records, so it needs `audio_io/app_recordings.lua` |
| Blur | a second window below, or DirectComposition | above |
| Terminals | ConPTY (`CreatePseudoConsole`) | fits `terminals/starting.lua` |
| Settings | the registry; `RegNotifyChangeKeyValue` reports changes | |
| Services, tasks | the service manager, Task Scheduler (COM) | |
| Notifications, secrets | toasts (WinRT), the credential store (`CredRead`) | |
| Screens | `SetDisplayConfig`, DDC/CI for brightness | |
| Screen readers | UI Automation: a COM provider for each window, from what `ui/atspi.lua` reports | |
| Global shortcuts | `RegisterHotKey` | |
| Drawing with the GPU | a DXGI swap chain with DirectComposition, in C as it's COM | `lua/gpu` needs only a Vulkan loader, `vulkan-1.dll` |
| Tray icon | `Shell_NotifyIcon`, written (`tray.c`, `lua/windows/notification_icon.lua`) but not connected | rebuild `win.dll`, then set `create_desktop_tray` as the comment in `system.lua` says. Tried in Wine with a made-up taskbar; its looks and coming back after Explorer restarts weren't seen |

These still depend on Linux above the interfaces: `lua/linux/socket_event_loop.lua` and `lua/linux/proc_and_sys.lua` declare types that portable modules use (`dbus/`, `processes/processes.lua`);
`lua/gpu/drivers.lua` assumes ELF, glibc and `/usr/share`; `lua/input/` assumes xkb, `/usr/share/X11` and IBus; `media/ffmpeg_live_media.lua`, `pages/chromium.lua` and `pages/webkit.lua` contain Linux
paths.

## macOS

Not started. It needs the list above with other APIs (AppKit, `CVDisplayLink`, `NSPasteboard`, kqueue, FSEvents), and differs in more:

- Windows have to be handled on the process's first thread, in its run loop. Here Lua has that thread. Either Lua moves to a second one or `wait` runs their loop; the second fits
  `lua/windows/event_loop.lua`'s design.
- No space can be reserved at a screen edge, and the menu bar isn't part of a window: the program needs a menu there, and there's no interface for that.
- Sandboxing: the sandbox of a signed app, or `sandbox_init`, which is deprecated. There are no job objects, so child processes have to be found and ended one by one.
- A program has to be a signed and notarized bundle, or people can't open it. The user is asked before it reads some folders, records the screen or gets global keys, and may refuse.
- File names that differ only in case or Unicode normalization (the two ways to write "é") are the same file. On Windows only case is ignored.
- Mach-O instead of ELF, and `long` has 8 bytes: another platform in `lua/bind`. On Apple silicon, variadic arguments are passed on the stack.
