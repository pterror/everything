# Screens and input

Reasons, limits and facts about other software behind drawing, the graphics card, popups, pinned windows and desktop integration. [T]: tried. [R]: read in the source
named. [M]: from memory, not checked. Backdrop effects are in [backdrop.md](backdrop.md).

## 1. Drawing

A display list is plain data without functions, so that it can be drawn by the processor or the graphics card, drawn again without the code that made it, and sent to
another process. A program's window is an item like any other. Display lists don't cover things made of many points or triangles, such as particles, 3D models and the
page curl of a real mesh. They need a second kind of function, from a number to a place.

**Looks follow CSS where it says something.** Gradient colors are mixed premultiplied, and blending and opacity are done in sRGB as stored (CSS Images 3,
Compositing 1). A shadow is a Gaussian whose standard deviation is half the blur radius; CSS allows 5% error per pixel, and ours is the Gaussian itself, not three box
blurs. Antialiasing and resampling aren't specified: we use the exact covered area of a pixel.

- **The tolerance is how far browsers differ from each other.** `lua/pdog_tests/by_hand/looks_test.lua` compares us with Chromium and Firefox. A fixed threshold would
  be wrong: along a round corner, Chromium's CPU and GPU drawing differ by up to 58 of 255.
- At scale 1.5 a clip differs from `clip-path` by up to half a pixel, because we round every box to whole pixels, including one that clips, so that it fits the box it
  clips.
- A solid shape has to extend under what is drawn over its edge (the hole of a shadow, the fill under a border). Otherwise a quarter of the background shows through
  along a shared antialiased edge.
- A part of a picture drawn on its own has to be identical to that part of the whole, because only changed parts are redrawn. Rounding a coordinate relative to where
  the part begins breaks this.
- While a `movable` group is moving, nothing in it is snapped to whole pixels, or lines and letters would jitter.

### Resampling

From the user: "interpolation should be relatively cheap right? what about changing default/current interpolation mode"

- The levels of an image pyramid are already means, which is right for area averaging. Bicubic is chosen for fine detail, which the mean has weakened (the finest
  visible detail by up to 36% in the next larger level, 3 to 10% in the one above that), so it shrinks from one level larger (`source_oversampling_log2`). If reading 256
  pixels per output pixel is too much for a small graphics card, it has to be done in two passes, as on the processor.
- Resampling is done on the stored sRGB values, as the pyramid levels are made. That makes fine light and dark lines come out too dark when shrunk. Linear light
  would need the levels made that way too. (mpv shrinks in linear light by default and advises against it for enlarging.)

## 2. The graphics card process

A Vulkan driver is built for the machine's glibc, and our program is linked against musl. So the driver runs in a separate, sandboxed glibc process. This also keeps
its crashes and bugs away from the program: that process never gets keys, clipboard, files or network. A bug in it can still reach everything drawn on that card,
and the kernel through the GPU driver. Decoding of untrusted files stays out of it.

The alternatives, and why not:

| | |
|---|---|
| The machine's driver in our process, imitating glibc ([SoLo](https://github.com/pg83/solo)) | worked [T], but every glibc function a future driver uses has to be imitated, and a bug reaches everything. The next thing to try if the separate process fails somewhere |
| Our own Mesa for musl | worked [T]; no NVIDIA proprietary driver, 19 to 29 MB per vendor plus LLVM, needs updates for each new card |
| Talking to the kernel without a library | a driver per GPU family; AMD's alone is hundreds of thousands of lines in Mesa |
| The whole program on glibc | a driver bug reaches everything |

- **Which loader:** on NixOS, `/lib64/ld-linux-x86-64.so.2` is a stub that starts nothing. So the driver is found first, and our binary is started with the loader of
  the glibc that the driver uses. The LuaJIT for glibc may not require a glibc newer than 2.17.
- No Vulkan loader library is needed (NixOS has none next to its drivers): the process opens the driver through the loader's driver interface.
- The sandbox needs `/sys` [T].
- A picture drawn on one card can be shown by a compositor on another, in a layout both support [T].
- **Graphics memory is freed by counted bytes.** Lua's garbage collector doesn't see the size of buffers and images, so the process counts what it drops and starts a collection itself: at 64 MiB,
  or 2 s after something was dropped. The app releases the images whose pixels were garbage at its own last collection.
- Crashes happen: AMD's driver segfaulted when asked for a 0x0 picture [T].
- NVIDIA's proprietary driver has never been tried. It exists only for glibc, has to match its kernel module exactly, and doesn't attach implicit fences to buffers
  ([an NVIDIA developer](https://gitlab.freedesktop.org/xorg/xserver/-/merge_requests/967)) [R]. [NVK](https://phoronix.com/news/NVK-Mesa-26.2-Performance) is still slower.

## 3. Latency

On a Ryzen 9 9900X and a Radeon RX 7900 XTX, Mesa 26.3 [T]:

- A round trip to a separate process costs 0.005 ms, and drawing through one about 0.05 ms more than in the same process.
- Drawing as late as possible before the refresh gained far more than faster drawing: from pointer movement to screen 16.5 ms when drawn at once, 5.9 ms when started
  6 ms before the deadline.
- Large GPU work has to be split up, because a GPU doesn't reliably preempt: another program's work in pieces of 8 ms did no harm, pieces of 38 ms delayed frames by
  up to 90 ms.
- An ordinary program was refused high priority on the GPU and real-time priority on the CPU.

### From the input to the picture

Measured on the 9900X's integrated graphics in a headless sway at 60 Hz: 7 ms from a wheel step to the screen for scrolling or zooming (median), of which the card
draws for 3.5 to 4.6 ms. The processor alone takes 10 ms for scrolling and 20 ms for zooming. A headless compositor doesn't wait for a real refresh.

- **LuaJIT's trace limits are raised.** With the defaults they fill up after about eleven wheel steps in a long text, everything is flushed and compiled again, and that
  takes a third of the time. It costs 15 to 22 MB.
- A slow frame in scrolling is mostly font selection for line numbers and Lua's garbage collector.

## 4. What is under a point

Hit testing is done with geometry: walk the display list, apply each group's inverse transform (or a lens's function), test clips and shapes. It takes about 0.1 ms
for 10,000 turned boxes [T]. The alternative, drawing object ids and reading the pixel back, was rejected:

- One pixel holds one id, but several nested elements may want the same press.
- Another program's window needs to know *where* it was clicked, which an id doesn't say.
- Reading back waits for the GPU, there may be no GPU, and antialiased edges mix ids.

([Hickson](https://software.hixie.ch/ui-frameworks), footnote 257, gives the same reasons.) The limit: geometry can't see that an effect painted something over, so it
can still be clicked.

## 5. Windows

### Fingers, and popups

Checked against `wl_touch`, `xdg_popup` and `xdg_positioner`, and the source of GTK, Qt, wlroots, sway, Mutter and KWin. Popups were tried in sway; no finger was
tried on any compositor, and neither were Mutter or KWin.

- **Touch:** events are delivered per `wl_touch.frame`, so that fingers moving together arrive together. Weston 7 sent no `frame` after the last finger went up.
  `cancel` means that nothing was meant; a finger that came and was cancelled in one frame is never reported. Events carry a time, because several frames can arrive at
  once.
- A window asks for touch explicitly. Sway emulates a pointer for programs that don't take touch (`handle_touch_down` in `seatop_default.c`), so taking it always
  would break fingers for programs that only know the pointer.
- The finger's size and angle aren't passed on; GTK and Qt drop them too.
- **Placement** is the compositor's job, as only it knows the screen. Nothing can be drawn before its answer, and we don't block waiting for it.
- The anchor rectangle has to lie inside the parent and not be empty, or the connection ends, so it is clamped (as GTK does).
- **Grabs:** with one, a press on another program closes the popup; presses on our own window still arrive. Mutter only grants it for the latest button or finger
  press or key event. A refused grab closes the popup at once.
- Nested popups have to be closed innermost first, or Mutter and wlroots end the connection.
- On a grab, Mutter moves the keyboard focus to the popup and wlroots doesn't. So the window and its popups count as one for focus; otherwise opening a menu would look
  like losing focus.
- Input methods position their list relative to the surface with keyboard focus, so the caret rectangle has to be converted to it.
- Moving an open popup needs `xdg_wm_base` version 3. Reopening instead (as GTK does) could have the second grab refused.
- When a popup opens or closes under a still pointer, sway sends no motion until it moves.

### Part of the window

Where a compositor draws all popups above all windows, controls beside a floating window are made part of it (`wl_subsurface`), so that they stay behind whatever the
window is behind.

- Sway (1.12) has all popups of toplevels in one layer above every window, and hovering a floating window gives it the keyboard without raising it. Hyprland (0.57.2)
  draws a floating window together with its popups, and gives the pointer outside a window only to popups, so it keeps popups. KWin and GNOME keep popups (untried).
  Each desktop adapter says which it is (`has_popups_above_all_windows`).
- Only for a floating window that draws its own frame: sway clips subsurfaces of a tiled window, or of one it frames, at the window's edge.
- Never with a grab or a margin: menus stay popups, as only a popup can grab.
- No compositor fits subsurfaces to the screen, so we do.
- The window has to set its window geometry, or sway counts the subsurfaces as the window and resizes it to them.
- `desktop.controls_beside_windows` overrides the adapter; `part_of_window` is untried outside sway.

### Across several monitors

A window's bars cross a monitor border as the window does.

- xdg-shell leaves fitting to the compositor, and each fits a popup to one monitor (Hyprland: the one with the window's top left corner; sway: the workspace's; KWin:
  the window's; Mutter: the anchor rectangle's). But without `constraint_adjustment` a popup goes exactly where the positioner says. So when the window spans
  monitors, we fit its popups ourselves. On one monitor the compositor does it for what can't span, as it knows best where the window is right now.
- Bars and the marking menu may span monitors: bars belong along the window, and marking menu entries are in directions from the pointer. Tips, menus, panels and
  previews stay on their anchor's monitor, as they are read as a whole.
- Sway, KWin and Mutter tell a surface every monitor it is on, so we only ask for window positions if there are several. Hyprland reports one, and doesn't reposition
  popups when a window moves or its animation ends, so there we always ask.
- Not possible where the desktop doesn't report window positions (GNOME without our extension, unsupported compositors), or on Windows yet.
- Tried in sway, including a stand-in for Hyprland's socket [T]. For Hyprland, KWin and Mutter it is only read from their source.

### Pinned to the screen

Being pinned is a property of the window (`window.window_role`), not a kind of window, so what is drawn doesn't know. A bar is attached at `left`, `top` and `right`
and keeps space free; a launcher at no edge, above all, with all of the keyboard; a wallpaper at all four, behind all.

- There are no free coordinates: a Wayland program isn't told where it is, and coordinates break when screens change. An edge and a gap always hold.
- On Wayland a surface can't change its role, so changing it makes a new surface: popups close, and the keyboard returns when the compositor gives it.

| | Wayland layer-shell | GNOME with our extension | Windows | macOS (not built) [M] |
|---|---|---|---|---|
| above, behind | four layers | the same four | topmost and bottom only | a level per window |
| keeps space free | exclusive zone | yes | AppBar: one edge, full length; has to ask again when others change | not possible |
| on all workspaces | yes | yes | no documented way for a window in the taskbar | collection behavior |
| keyboard never | yes | yes | a window that doesn't activate | a non-activating panel |
| keyboard when clicked | since version 4 | yes | yes | yes |
| all of the keyboard | yes | yes, taken back after a click elsewhere | focus once, lost by a click elsewhere | the same |

A lock screen (ext-session-lock) needs a surface per screen that is neither ordinary nor pinned.

### On GNOME

GNOME has no layer-shell. A panel over X11 (XWayland) was tried and rejected: blurred at 125%, and it needs a whole X11 client. Instead we have an extension,
`data/gnome/pinning@pdog`, which reads the window's `xdg_toplevel_tag_v1` (GNOME 49 on) and places the window. It also restores window positions after a restart,
which GNOME doesn't otherwise allow.

- To install: copy the folder to `~/.local/share/gnome-shell/extensions/`, log out and in (GNOME only finds new extensions at start), and run
  `gnome-extensions enable pinning@pdog`. It isn't on extensions.gnome.org.
- A new GNOME version disables it until the number is added to `metadata.json`.
- It uses one thing not meant for extensions, `Main.layoutManager._trackedActors`, to see what else keeps space free.
- GNOME turns extensions off while the screen is locked [M]; untried.

### On X11

`lua/x11/` speaks the protocol directly. It's used if `DISPLAY` is set and no Wayland compositor answers. Tried with Xvfb 21.1.25, without a window manager and with a small one written for the trials, and with
Mutter 51.1 through Xwayland, on the integrated graphics card [T]. Other window managers, an Xorg server with real screens and input devices, and touch weren't tried.

- **Each window has a connection of its own,** as on Wayland, because each is a loop that waits for its own events. An X server accepts 256 clients by default.
- **Frames** are pixmaps shown with the Present extension: images of the graphics card through DRI3 if the server accepts a test image from that card, otherwise shared memory (MIT-SHM 1.2).
- **Popups** are windows that the window manager ignores (override-redirect). The program positions them, keeps them directly above their window and hides them with it. They can't be part of the window.
- **Transparency** needs a compositing manager. Without one, the parts that are fully transparent are cut out with the Shape extension, and translucent parts look darker, because what is behind them isn't
  visible. This is updated while the program runs.
- **Pinned windows** are windows of the type dock or desktop. "Above all" is a window that the window manager ignores, so it can't reserve space. Without a window manager, nothing can reserve space, and the program
  keeps its own windows in the order of their levels.
- **Positions** are restored by requesting them, and minimizing, workspaces and moving go through the window manager (EWMH). Without a window manager the program moves and resizes its windows itself.
- **When the server ends, the program saves its state and ends.** On Wayland it reconnects, because compositors restart within a session. The end of an X server is the end of the session.

Not possible or not built: global shortcuts without the desktop portal; displays on other computers, such as with `ssh -X`, as both ways of showing frames need memory shared with the server; servers without MIT-SHM 1.2,
Present, XFixes, XKB, XInput 2 or 24-bit colors. pdog says so when it starts. Window icons (`_NET_WM_ICON`) aren't set.

### Presses outside of a window

The search window closes on a press outside of it. Losing the keyboard isn't the same where the focus follows the mouse, so each platform finds the press in its
own way. Moving the pointer away doesn't close it, and neither does a drag that starts inside it and ends outside.

| Where | How the press arrives | Also reaches what was pressed |
| --- | --- | --- |
| Hyprland | It is an ordinary window with a focus grab (`hyprland_focus_grab_v1`), which Hyprland ends on a press outside of it. So it keeps Hyprland's border, shadow, blur, rounded corners and placement. | no |
| Other Wayland compositors with layer shell: sway, KWin, niri, COSMIC, labwc | Wayland reports a press only to the program whose surface is under the pointer. The search window is a layer surface, with transparent surfaces under it that cover every screen. | no |
| X11 | It holds the pointer while it is shown, as menus do. | no |
| Windows | It loses the focus. | yes |
| GNOME | It loses the keyboard, and the settings portal says that only a press moves the focus (`focus-mode` is `click`, GNOME's default). | yes |

[T]: sway 1.12, Hyprland 0.57 and labwc 0.20 (headless), X11 (Xvfb, without a window manager), Windows' version in Wine 11. KWin, niri, COSMIC, GNOME,
Windows and touch weren't tried; GNOME's way is tested against an imitation of the compositor and of the portal, and so is a popup with a grab on top of
Hyprland's focus grab, as the search window opens none. On Hyprland with blur, border, shadow and rounded corners on, screenshots of the search window are
the same, pixel for pixel, as of the ordinary window without the focus grab, at scales 1 and 1.5 and with two screens [T].

What isn't possible:
- **GNOME, a press on the empty desktop.** GNOME has no layer shell, and such a press moves no focus [R: Mutter, `src/core/events.c`], so nothing tells the program.
- **GNOME, focus following the mouse** (`sloppy` or `mouse`). Losing the keyboard may be the pointer leaving, so it is ignored.
- **A Wayland compositor with neither layer shell nor that setting.** The same: nothing tells the program.

A transparent maximized window under the search window would receive both kinds of GNOME press. It would be a window to GNOME, such as in the overview.

On Windows with "Activate a window by hovering", resting the pointer on another window takes the focus, which closes the search window too. Telling a press from
that needs raw input in `win.dll`.

Where it is a layer surface, the search window isn't a window to the compositor: it isn't listed, it gets no border or shadow from the compositor, the
compositor's rules for windows don't apply to it, and the user can't move or resize it there. Where the press doesn't reach what was pressed, nothing can be
dragged onto it from another window.

## 6. Desktop integration

**Keys from anywhere.** GNOME, KDE and Hyprland: the GlobalShortcuts portal. GNOME asks once with our proposed key filled in [T]; in Hyprland the person writes the key
into its configuration [M]. Sway and other desktops without the portal: a line in their configuration that runs `bin/pdog` again. Windows (`RegisterHotKey`) and macOS
(`RegisterEventHotKey` [M]) aren't built.

### The entry in the applications menu

Without `pdog.desktop` among the applications, a desktop has neither name nor icon for our windows, and the portal refuses to give keys.

- The Nix package has it. From a checkout the person adds and removes it with an action; the app never writes it unasked and never touches one it didn't write.
- `TryExec` makes desktops leave out the entry of a checkout that was moved. Starting the app from the new place rewrites it. An entry that still works isn't changed by
  another checkout.
- `nix run` doesn't offer the action, as what is in the Nix store goes away some day.

### The tray icon

Everything in its menu is in the search window too, as GNOME shows no tray without an extension. It doesn't keep the app running. The Windows implementation isn't
connected yet ([windows.md](windows.md)).

It is the app's clear glass icon, with darker edges only here, the same on every bar. The user chose it: "nah the transparent stuff for the tray plz", and of the
variants with darker edges, "third it is".

## 7. Drawing on the graphics card

Wanted by the user: "what about zoom and pan", "what about rotating the entire window", "also what about momentum :0", "i prefer transparent background". In those,
everything changes in every frame, which the processor can't do at 4K (up to 1.7 s a frame).

Without a GPU, things have to look "the same" (the user), only slower: both painters draw the same display lists. LuaJIT on one thread is about as fast per thread as
Mesa's CPU driver, lavapipe, which also needs LLVM (189 MB) [T].

- The card only draws rectangles. Boxes, borders, shadows and gradients are computed per pixel; letters and outlines are masks computed by the same Lua as on the
  processor, so text at rest is identical.
- While zooming or turning, the existing masks are scaled, so letters are soft while they move and sharp at rest. New masks take 3 to 26 ms per 100 glyphs, about 140 ms for a page of Japanese, too long for a frame.
- Alternatives: Vello's strip renderer is close to this design. Multisampling (Skia Graphite) gives coarser edges that differ from the processor's.
  [Slug](https://github.com/EricLengyel/Slug) (curves per pixel, public domain) would keep letters sharp while zooming and can be added later; it has no hinting, so
  masks are needed at rest anyway. Distance fields round corners [M]. One compute shader for everything would make the program re-sort all content into tiles in every
  moving frame.
- What is typed lives in the program, never in the card's process. While that process isn't ready, or after it dies or hangs, the processor draws. No other card than
  the chosen one is ever used instead.
- Cards are listed from `/sys/class/drm`, because drivers open every card they know when asked to list them.
- The process starts late (`first_start_delay_ms`) so that startup doesn't wait for it: a driver takes tens of ms.
- A picture is handed to the compositor only once the card has finished it, because not every compositor waits for the card by itself
  ([backlog.md](backlog.md), "Windows and desktop").
- Films go to the card in the decoder's format (4:2:0), which saves up to 1 s of processor time per second. At 3840x2160 and 60 fps each frame has to stay under the
  16.7 ms between refreshes on integrated graphics, hence converting the next one ahead.
- The card needs Vulkan 1.1 with a few extensions for sharing pictures (no compute shaders, no 1.3); current Mesa drivers have them.
- Windows always uses the processor. Neither Windows' nor macOS's card path is built.
- Only tried on the 9900X's integrated graphics (RADV) and software drivers.
- Any program that uses the card can freeze the whole desktop through a driver bug. So no shader loop is without a fixed end, and large work is split up.

### Calling Vulkan

The bindings are generated from Khronos' `vk.xml`, not from the header and handwritten claims as for other libraries, because it already says for all of Vulkan the
length of each array, what is optional and what ends an object. `lua/gpu/from_khronos/allowed_calls.lua` limits which calls and values exist.

Vulkan checks nothing itself. `data/vulkan/held` records for each validity rule of the used calls what guarantees it, and generation stops if one is missing. Only
`lua/gpu/vulkan_device.lua` calls Vulkan, so nothing above it can break synchronization or image layout rules. A mistake in `vulkan_loader.lua` still could, and only
Khronos' validation layers (with synchronization checks, run during development) would show it.

## Lenses

A lens uses one function both for drawing and for hit testing. `lens.desktop_lens` puts it over all our windows as a layer surface; elsewhere
`lens.window_lens` keeps it in one window.

- A program isn't told where its windows are, so the desktop is asked again and again; none reports every move.
- Most of our windows aren't opaque, so each leaves a hole under the lens. Those are separate surfaces, so the hole can be a frame off while dragging; its edge is
  under the ring, which hides most of that.
- While the lens's surface moves, pointer positions are relative to it: sway counts from where it was at the press, KWin from where it is when the event is sent, and
  Hyprland animates it to its new place. So for Hyprland the surface covers the whole screen and doesn't move. Without that, a quick drag left the lens 30 to 40 pixels
  off the pointer (0.57.2) [T].
- Other programs' windows can't be read, so the lens is clear there. A drag out of a window or a window move can't start through it, as both need a press on that
  window.
- A distorting lens evaluates its function every 4 device pixels and interpolates, and draws the content at sizes a factor of two apart, so that magnified text stays
  sharp.
- Lenses only move when dragged, so reduced motion changes nothing.

## Not built


- Of the desktop's appearance, light or dark and reduced motion are read; contrast, accent color and text size aren't.
