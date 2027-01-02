# Extensions of other programs

The user: "vsix viewer + install into vscode/codium/openvscode-server/code-server, whatever's detected", and "extension managers for various apps", "updating etc etc".

Built for VS Code, VSCodium, OpenVSCode Server, code-server and GNOME Shell. A `.vsix` or `.shell-extension.zip` file opens as a page with "Install…" and "Uninstall…", and "Extensions" (`pdog do app_extensions`) lists installed extensions with "Update…" and "Uninstall…". Changes can be undone while the packages that undo needs are still kept.

Code: `lua/extensions/` (`extensible.lua` is the interface of a program, `extension_marketplace.lua` of a marketplace), `lua/pdog/changing_extensions.lua` (confirmation and undo), `lua/pdog/viewers/extension.lua`, `lua/pdog/startup/extensions.lua` (chooses the implementations).

## Reasons and limits

- "Install…" is only offered on the extension's page, so nobody installs what they haven't been shown.
- The page doesn't play down what an extension can do: VS Code's documentation says extensions have "the same permissions as VS Code itself". The publisher is only what the file claims.
- The list is labeled "Extensions", not "App extensions", because "app" in the search means applications.
- Not found: `code-insiders`, Flatpak installations, portable ones not in `PATH`.

VS Code and its relatives:

- Only the default profile is shown.
- Whether an extension is enabled isn't shown: no VS Code command tells it.
- An extension installed from a file is left out of automatic updates, also when undo installed it.
- `code` reports success when uninstalling an extension that is a link to another folder (as home-manager and developers make them) but leaves the link, so linked extensions are treated as unchangeable.

GNOME Shell:

- A change takes effect at the next login.
- Extensions installed for all users, managed by Nix, or linked to another folder can't be changed.
- `gnome-extensions install --force` removes the installed version before it moves the new one into place, so a failure can leave neither. pdog therefore unpacks the new version beside the extensions folder, checks it, compiles its settings schemas, and exchanges the two folders in one step.
- An extension whose settings schemas aren't compiled can't be installed without `glib-compile-schemas`.
- An update that the shell has downloaded for the extension, but not yet applied, is removed when pdog installs or removes that extension.

## Updates

The list's "Update" column shows the newer version that the last check found, "Up to date", "Not checked", or "Unknown:" and why that can't be told. It is empty for one that can't be changed. "Check for updates" runs a check; it is in the menu of the list itself (right-click its header) and in search (Ctrl+K). The setting `extensions.check_for_extension_updates_daily` (off by default) runs one a day. Nothing is installed by itself, and there is no notification.

A check sends which extensions are installed to their marketplace, so it only happens in those two ways. Extensions that can't be changed aren't sent. Only versions that the installed program version can run are offered: `engines.vscode` for VS Code extensions, `shell-version` for GNOME Shell's. Pre-releases are only offered for an extension that is on a pre-release.

"Update…" for a VS Code relative has the program fetch the version from its own marketplace. For GNOME Shell pdog downloads it.

- **Open VSX** has a [VS Code-compatible API](https://open-vsx.org/vscode/gallery). Its [terms](https://open-vsx.org/documents/terms-of-use.md) (February 11, 2021) don't forbid other programs; each extension has its publisher's license, and addresses can be blocked. Other galleries with the same API are asked the same way, whichever the program is set up for.
- **extensions.gnome.org:** `extension-info` returns some version also for a shell that no version supports, so pdog reads `shell_version_map`. Downloads are redirected to `cdn.extensions.gnome.org`.
- **Microsoft's marketplace** is never asked, so VS Code's extensions show "Unknown:". "Update…" stays, as VS Code itself does the asking. The [terms of use](https://aka.ms/vsmarketplace-ToU) ("Last Updated December 2026", section 3): "Except as permitted under the Security Research Exception below, if accessed through the Sites, you may not access, search, obtain or attempt to obtain any Offerings, materials, or information from the Sites through any means other than directly from Microsoft's publicly supported interfaces (for example, harvesting, reverse-engineering, 'spidering' or 'scraping' the Offerings, Sites, or In-Scope Products and Services, whether automated or not, is prohibited)."

## Other programs

Firefox and Chromium can only be listed (one program per profile): no command installs or removes extensions.

## Testing

- `bin/luajit lua/pdog_tests/run.lua extensions` covers manifest parsing and version ranges, undo, both marketplaces with made-up answers, GNOME Shell installs and failed updates in made-up folders, and the composition root with a made-up `gnome-shell`.
- Tried once against the real Open VSX and extensions.gnome.org, with made-up `codium` and `gnome-shell` programs: the check found the updates, and a GNOME Shell extension was updated.
- Tried with VS Code 1.147, sandboxed without network, with separate extension and data folders (before update checks).
- Tried on screen in a headless compositor, with made-up programs, extensions and marketplace answers: the list, "Check for updates", an update with its confirmation and undo, the daily setting, and the page of a `.shell-extension.zip` file with "Install…".
- Not tried: a real GNOME Shell, VSCodium, OpenVSCode Server or code-server.
