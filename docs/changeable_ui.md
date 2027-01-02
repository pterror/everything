# The changeable UI

How pdog's UI is put together so that people can change all of it. Quotes are the user's own words. The rest was concluded by an LLM in conversation with them on December 30 and January 2; where it contradicts a
quote, the quote wins. Most of it isn't built: see "What exists today" and "Order of work" at the end. How the layer below it draws is in [ui.md](ui.md).

## What it has to achieve

- Nothing is hardcoded: "the fact that our ui is hardcoded at all". The UI that comes with pdog can do nothing that a person's own can't.
- "monolith never acceptable": no function, list or file knows all controls of a window. Each part can be replaced alone.
- **The measure** is the user's Quickshell setup ("isnt the same true for pdog vs all of qml"). Its bar, clock, crank and panorama have to be possible to write in pdog as user code (the panorama's shader is "user code"),
  and pdog's own views are written the same way. If one of them needs something that only pdog's code can get, an interface is missing.
- What is visible by default: the few things that people do most with that type of thing. Everything else is one step away.

## The pieces

| Piece | What it does |
|---|---|
| Action | Does one thing, such as rotating a picture |
| Control | How a person uses something, such as a button, a slider or a crank. It draws itself and can move |
| Item source | Supplies the items of an area: placed by hand, recently used, the files of a folder, a function of the person's own. Or it groups, sorts, filters or joins other sources |
| Area | Arranges the items of a source: a row, a menu, a grid, a freeform surface. It doesn't know which items there are, and decides what happens to those that don't fit |

- Each piece is an interface with many implementations, and its constructor is handed everything it uses. A clock is handed the time and something to draw on, a crank also the pointer and the value it turns.
- A group such as Share is both a control and an area.
- The files of a folder and the buttons of a window work the same way. An area asks only for the items that are visible.
- Needed by views: values that update when what they depend on changes, composition, animation, input, drawing, shaders, 3D, windows at screen edges, notifications, sound, battery.
- Somebody else's view can do only what it was handed. What its labels say doesn't matter for that, as code can call an action without a button. A view that isn't fully trusted isn't handed "delete", or one that asks first.
- The same controls work in windows and in the web page, which "should 'just' be another projection". So a control is described in a form that both can show, and whatever shows it handles dragging.

## The default is initial data

- "the default is just initial data". The main row of a window is one ordered list of controls. Nothing is stored until the person changes it, so until then they get the current defaults. After that the list
  is theirs, and updates leave it alone. Resetting deletes it.
- There are no priorities between our entries and theirs inside the list, and nothing is wrapped around a default.
- New default buttons in a row that somebody has changed: "just surface it". They show up in the second row, not in the main one.

## One settings cascade

"arbitrary layers (tab, device etc), layer ordering, settings presets... of course as compositions that produce an 'all your settings'". It's for all settings, not only for the UI.

- **A layer** is an incomplete set of settings: for everything, a device, a tab, a file type, a file or a folder. **A preset** is also a layer, one that somebody turns on. A preset can turn on other presets.
- **Composing** the layers gives all settings. The built-in defaults are always last, so every setting has a value.
- **The order of the layers is a setting,** and so is which presets are on: "if it *is* a setting then it's trivial to reorder". Undo, reset and a different order per device then need nothing of their own.
  It's resolved by starting with the default order, reading the order with it, and repeating with the result until nothing changes. A cycle stops at the first repeat and is shown.
- **The default order** has the more specific layer first.
- **Turning on a preset** puts it into the order right above the layer it was turned on in, so that it takes effect. Turning it off brings the earlier values back, as nothing was deleted. Our choice ("up to u").
- **Each value keeps the name of its layer.** The person sees where it comes from and can remove it there.
- **A change** goes into the layer that the value comes from, so that it's visible at once, unless the person chooses another one. If that layer is a preset, this has to be clearly visible.
- **Each setting says how its values are combined.** For most, the first one counts. A list such as the main row is one value and isn't merged.
- **Devices:** a page gets the layers, not only the resulting values. It can write to those that its device was handed: the person's own phone to all, somebody who may only view to that of their own device.
- **Prior art:** the user's SillyTavern fork (`src/settings-cascade.js`; its design is in git, `git show 054b5c546^:docs/design/settings.md`). What went wrong there: a preset was on, but the person's own values
  counted more without saying so; nobody could see or remove the layer a value came from; the page only got resulting values and lost its style when a tab was closed; 133 unused presets filled the control for choosing a layer.

## Changing it on the screen

- "the unit of manipulation must be the decision". Changing one file's look in a folder changes all that are drawn by the same function.
- **What a change applies to** (everything, a type, an item, a place, a device) is the choice of a layer: "worst case a dialog that says 'apply to x'/'apply to y' and/or a list of changes you can review later.
  better controls we can figure out as low prio".
- **Most changes are a value in a layer,** such as the list of a row's controls or the size of a tile.
- **What is more than a value** becomes Lua, such as "group by month, each as a grid". It's the same code generation as for automations, which has to exist anyway.
  There is no second format beside the Lua ("whats the difference between the structure and the lua"). Not worked out in detail.
- **pdog never has to understand code that somebody wrote** (the user: it doesn't have to "understand all code"). It works with the pieces that the code returns.
- **Dragging** moves a button within its row, and out of the row to remove it. In a folder, dragging already moves the file, so changing the folder's look needs a mode that is switched on.
- **An error in somebody's own code** shows the default and says why, so that nobody can lock themselves out. pdog can also be started with the default UI.

## The controls of a window

- **Main row of a picture:** previous, next, zoom, Edit, Share, Delete, Search, Close. Share, Delete, Search and Close are in every window, at the end, in the same order. What can't be done now is grayed out and keeps
  its place: nothing in this row moves by itself.
- **Groups:** Edit and Share are groups with short names. Clicking one shows its actions in the row, with at most one more level. Each action says which groups it's in, and can be in several. Dragging a button onto
  another makes a group, and while dragging it's visible whether that or a move will happen. A group without a name shows its icons small.
- **Second row:** what is useful now ("not all actions are uniformly useful at any point in time"). It changes only after the person does something, and never under the pointer. Its ranking can be replaced.
- **"Repeat for other files: X"** after the same action on several files: shows the other files as they would become, none of them selected, and is one undo step.
- **While editing,** all controls stay visible and nothing moves. "Done editing" is only shown in Edit.
- **Selected items** get the row of the type that they share. It says what is selected ("198 pictures, 2 texts", click to narrow) and "Rotate 195 of 198" before the click.
- **Shortcuts** show on the buttons while Ctrl is held. Clicking one, anywhere, changes it.
- **Marking menu:** stops adapting, and is changed by dragging. "right click can show the context menu and seven directions": the menu takes one of the eight, and that direction's action moves into it.
- **Settings window** with search: what was changed first, then by purpose, each with the layer it comes from. Shortcuts on a drawn keyboard. Also opened from the tray.
- **Search** finds actions, groups and settings by other names ("we should have a complete set of aliases"; an action without any fails the checks) and with typing mistakes ("like 'trun' or 'rotte'").
- **Learning from wrong guesses** ("we want to approach zero"): an action that was looked for in Share and then used from Edit is added to Share, the first time already, also if the person gave up in between.
  pdog only adds, and only removes its own additions that were never used. What the person arranged always counts more.
- **Folders:** separate functions for the look of a file, the arrangement, and filter and order. They can be combined, and work without visiting every file.

## Rejected by the user

- A UI generated from interfaces: it "puts every single button in the toolbars".
- "The default controls are an ordinary function": "no".
- Adding buttons by dragging them out of a menu, with pins, by a right-click on the row, or from a window of all actions: the actions shouldn't all be in a menu, "but listing them all out is clutter".
- Asking for every change where it should go ("ridiculous", about the SillyTavern fork). So there is a default, and the choice is optional.

## Still open

- The exact interfaces that views are handed for time, input, drawing and so on. Writing the clock and the crank shows whether they are right.
- How changes that are more than a value become Lua.
- **Areas for arranging things anywhere:** "sticky areas (optionally freeform) in various places", "might need canvas (infinite, 1d infinite, finite, toroidal etc)", "and 3d transforms (or arbitrary remapping)) (but not
  monolithic)". What "sticky" means is open. Proposed: layout (where the items are), space (finite, endless, wrapping around) and projection (a function from the screen to the space, as `lens/lens.lua` has for drawing
  and clicking) are separate functions that can be combined, generalized from boards. In a wrapping space, one item can be visible several times. An endless one needs an action that brings all items into view.
- Shaders that people write: compiling them, and a shader that never ends must not freeze the desktop.
- How it looks and feels is decided with the user, using something they can try.

## What exists today

- Picture windows have the main row and the second row (`lua/controls/`, `lua/actions/action_suggester.lua`). Differences from the above: they work only in windows, not in the web page, as the controls return elements that
  only `ui.window_renderer` shows; Edit and Share aren't groups yet. Their order is an ordinary setting, `window_main_row_controls`.
- The settings cascade (`lua/pdog/settings_cascade.lua`; [settings.md](settings.md), "Layers"), in windows and in the web page, with a view that shows the layer of each value, presets and the order. What a browser can
  change is in [web.md](web.md), "Settings in the page". Differences from the above: files and folders have that view, but other windows, such as the list of running programs, don't.
- Declared state has layers of its own ([declared_state.md](declared_state.md), "Open").
- All other windows have fixed buttons, and `lua/pdog/resource_window.lua` puts them together.

## Order of work

1. One settings cascade for windows and the web page. The button row then needs no storage of its own. (Built.)
2. The button row in the web page.
3. The clock, the crank and then the dimming of other screens (backlog.md) as user code.
4. pdog's own windows one at a time, beginning with the picture window. `lua/pdog/resource_window.lua` is split up on the way.

The bar, wallpapers and widgets come after this.
