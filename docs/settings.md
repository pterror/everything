# Settings

The settings are in `$XDG_CONFIG_HOME/pdog/settings.toml`, except those of single devices and tabs ("Layers"). Each is declared once, in `lua/pdog/settings_schema.lua`, with its name, kind,
default and description. Types, reading, writing, the settings window and the JSON Schema come from there, so adding a setting is adding its line and
using it. "Settings…" in the search window shows them all. Code that has to act on a change uses `follow` of `lua/pdog/settings.lua`.

```toml
[appearance]
color_scheme = "dark"

[appearance.default]
opacity = { default = 0.9, menu = 1 }

[appearance.by_type.picture]
transparent_picture_background = "checkerboard"

[key_bindings]
undo = ["ctrl+z"]
```

## Rules

- **A setting** is a choice that someone could want on another computer or in git. Everything else that the program keeps is state, in
  `$XDG_STATE_HOME/pdog`.
- **Names** are each understood alone, with the standard term where there is one, and the unit at the end.
- **Only `lua/pdog/settings.lua` reads and writes the file.** Other code gets typed values.
- **The program writes only what was changed,** and keeps comments, order and everything else.
- **A file that is read-only,** such as one that Home Manager links, isn't replaced. The change still applies and is kept with the state.
- **TOML rather than JSON:** one setting per line gives small diffs, it has comments, and adding a line doesn't change the one before. The price is long
  table names for deep settings (`[appearance.by_type.text.text_editor]`).

## Layers

A setting can be set in several layers, and the one that counts most decides. A setting that is in no layer has its default.

| Layer | Where it is stored | Name in `layer_order` |
|---|---|---|
| Everything | `settings.toml` | `everything` |
| A type of file, or a single file or folder | `by_type.<type>` and `by_path."<path>"` in the document of any other layer; for the settings in `appearance`, `appearance.by_type` and `appearance.by_path` | `type`, `path` |
| A device | `$XDG_STATE_HOME/pdog/device_settings/`: `this_device.toml`, and one file for each browser that something is shared with | `device` |
| A tab | with the window's state | `tab` |
| A preset | `presets.<name>` in `settings.toml` | `preset:<name>` |

```toml
layer_order = ["tab", "device", "path", "type", "everything"]
enabled_presets = ["Presentation"]

[presets.Presentation.appearance.default]
text_scale = 1.5

[by_type.picture]
enabled_presets = ["Presentation"]
```

- **Comparing two layers:** what counts is the first name in `layer_order` that only one of them has. So with the default order above, what the device says about a path counts more than what it says in general, and both count more than what
  `settings.toml` says about the path. Names that `layer_order` leaves out follow in the default order.
- **`enabled_presets`** can be in every layer, also in a preset. A preset is right above the layer that turns it on, unless `layer_order` names it. `disabled_presets` turns off what layers that count less turn on.
- **The order and the presets are settings themselves,** so they're resolved by starting with the default order, reading them with it, and repeating that with the result until it stays the same. If a result comes up again instead, they contradict each other. The settings
  view says so, and the order reached by then is used.
- **A change** goes to the layer that the value comes from, so that it has an effect. Without a value, it goes to the usual layer of that setting. Sorting and filtering a list is for that list only. A browser that can't change the layer changes its own instead. If the layer is a preset, the window says so ("Changed in: Preset “Presentation”").
- **"Settings for this file or folder…"** in the menu of its window lists all values that are set for it, with the layer of each. They can be removed there or moved to another layer. It also turns presets on and off, and changes the order.
- **Presets are only in `settings.toml`.** Turning one on for a device or a tab is stored there.

Everything reads the layers through `lua/pdog/settings_cascade.lua`, and changes them through `lua/pdog/settings_editor.lua`. What a browser gets and can change is in [web.md](web.md), "Settings in the page".

### In `appearance`

Each document has `default`, `light` or `dark`, `by_type` and `by_path`. `light` and `dark` belong to the same layer as `default`, and count more than it.

`default` as a line counts for every line of its table that isn't there, in tables whose lines are all the same kind of value: `opacity`,
`backdrop_effects`, `minimum_text_contrast`, `window_controls` and `typing_help` (also `json_schemas.enabled_by_format`). Colors, scales and fonts have
no `default`, as one value for all of them would mean nothing.

1. **Within one layer,** a line that isn't there is taken from the line that it follows, if it has one (`marking_menu` follows `menu`, `panel` follows
   `marking_menu`, `opacity.folder_item` follows `window`), and else from `default`.
2. **Then the layers are put over each other,** as above. So `by_type.picture.opacity.default` counts more than `default.opacity.window`: what is said of pictures
   is more specific than what is said of windows.

The marking menu and panels are at least 0.9 opaque unless a line of their own says otherwise, as they have to be readable over anything.

## Windows in a state

Each layer has a table for each state of a window, with the same settings as the layer: `unfocused`, and `over_window` (some of it lies over another
window, of any program).

```toml
[appearance.default.unfocused.opacity]
window = 0.5
```

3. **The state tables are put over all ordinary layers,** in the same order among themselves: all `unfocused` tables, then all `over_window` tables.

A window is only in `over_window` where the desktop tells where windows are. To add a state, name it in `STATES` in the schema and make
`lua/pdog/window_states.lua` report it.

## Lists

Each kind of list has a table in every layer, `lists.<kind>`, with its sort order, filter and view. The kind's data declares what is valid
(`lua/pdog/list_sorting.lua` for folders, `lua/pdog/list_types.lua` for the others), and a kind in `list_kinds.every` gets its table without further
declaration. Lines mix across layers like everywhere else, so `filter_words = ""` or an empty filter group turns off a filter that a lower layer sets.

```toml
[appearance.default.lists.folder]
sort_by = "date"
direction = "descending"
```

## Other editors and tools

The program writes a JSON Schema for the file, with this computer's actions and graphics cards, to `$XDG_CACHE_HOME/pdog/settings.schema.json`. VS Code
with Even Better TOML (Taplo) uses it if the file begins with `#:schema file:///home/NAME/.cache/pdog/settings.schema.json`. The app reads the same
comment in any TOML file.

The file is meant to fit a manifest of `~/git/rhizone/settings`, which isn't written: a TOML store in the config folder that is watched, with a stable
path for each key, a known default, and no value for what the user hasn't set. So a collection is a table keyed by identity
(`appearance.by_type.text`, `search_index.folders."/path"`), not a list. The exceptions are `clipboard_history.rules`, where order counts, and the
conditions in `web_access`, which have no name.
