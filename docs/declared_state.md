# Declared state

A person declares how their computers should be: settings, installed software, services, fonts. The app keeps that in git and makes each computer match it. This generalizes `~/git/rhizone/settings`, which does it for settings. The user on undo: "just declaratively keep track of everything. that's what rhizone/settings is for /hj", and "think of it as a generalization of `settings`".

A target is something that has a state, such as a configuration file or a package manager. It can read its state, plan a change and apply exactly that plan. It doesn't know what is declared. Everything else is one engine for all targets:

- It merges each target with the declared state, against the state that both last agreed on, as `settings` does. So it never removes something only because it isn't declared.
- Undo reverts one change in the declared state and applies the difference. Later changes stay.
- It stores the versions of each computer with each change, so that an update can be undone.
- A change from another computer is applied without asking only if its preview has nothing but requested effects that can be undone. Removing software always asks.

The engine and configuration files as its first target are built. No screen uses them, so nothing creates them in `lua/pdog/startup/` yet.

| In `lua/declared_state/` | |
|---|---|
| `declared_state_target.lua` | interface: a target |
| `declared_state_engine.lua` | interface: what screens use. Plans changes, lists them, undoes them |
| `versioned_text_files.lua` | interface: text files that are saved together as versions, and exchanged with other computers |
| `merging_declared_state_engine.lua` | the engine. It knows only the interfaces |
| `target_comparison.lua`, `target_entry_decision.lua`, `target_state_by_entry.lua` | comparing a target with what is declared, and what happens to one entry |
| `declared_value_merge.lua` | merging two changes of one value, item by item in lists |
| `declaration_layers.lua`, `declaration_version_merge.lua`, `declared_entry_document.lua` | the files that say what is declared, and merging two versions of them |
| `git_versioned_text_files.lua` | the files in git |
| `configuration_file_target.lua`, `data_file_entries.lua` | configuration files: the target, and single entries of a data file. It can only reach its own file, through `lua/files/replaceable_text_file.lua` |

Hyprland's format is in `lua/data/hyprland_configuration.lua`. It isn't one of the formats in `lua/data/languages.lua`, so the composition root has to create it.

## What is declared

A git repository that all computers of the person share:

```
layers.toml                     [everywhere]
                                priority = 0
                                [laptop]
                                priority = 1
                                computers = ["laptop"]
layers/<layer>/<target>.toml    [entries]
                                theme = "dark"
                                [absent]
                                font = true
                                [json]
                                proxy = 'null'
                                [undecided]
                                size = [{ value = 2 }, { value = 3 }]
```

- **An entry is in one of four states:** it has a value, it is absent, it is undecided between several states, or nothing is declared about it. Only the first two change a target.
- **A table is declared as its single entries,** so that each can be merged and overridden by itself. Declaring a table replaces all entries in it.
- **`[json]` has the values that TOML can't say,** as JSON in a text: null, and lists and tables with null in them.
- **`[undecided]` has the entries that two computers changed differently.** Each alternative has a `value`, `json`, `absent = true` or `undeclared = true`. Whoever declares a state for the entry decides it, in the app or by hand.
- **The layer with the highest priority decides,** among those that apply to the computer. Without `computers`, a layer applies to all.
- **What can't be read blocks only what it could change.** Otherwise a typing mistake would look like everything had been withdrawn. An entry that can't be read blocks itself, and a file or a layer that can't be read blocks the entries that it could decide. Only if the whole list of layers can't be read is nothing planned.
- **The repository has no working tree.** One would be out of date after each change, and committing it by hand would revert that change. Who wants to edit by hand clones it and pushes.

A second repository belongs to one computer and is never sent anywhere. It has the state that both sides last agreed on, what the target had before an entry was first declared, and what each change did to each target. These can be values that the person never declared.

## Deciding about an entry

| Declared | Target | |
|---|---|---|
| as agreed | changed | The layer that decides gets the target's state. |
| changed | as agreed | The target gets the declared state. |
| both the same | | They agree from now on. |
| changed | changed | Lists are merged by item. Anything else is a conflict, and both stay until the person decides. |
| a value, never agreed | nothing | The target gets the value. |
| anything else, never agreed | different | Conflict. |
| withdrawn | as agreed | The target gets back what it had before the entry was declared. |
| withdrawn | changed | The target keeps it. |
| nothing | anything | It stays, and is only listed. |
| anything | unknown | Nothing happens, and the reason is listed. |

**Lists are merged like texts,** with the list that both last agreed on as the common version. Items that one side added, removed or replaced are changed on the other side too, and the order stays. If both added different items at the same place, both are kept, in an order that doesn't depend on the computer. If both replaced the same item differently, only that item is in conflict: everything else is merged at once.

An entry is also left alone if one side has a value where the other has a table. When the person requests something, they have seen the target's state, so it counts as agreed. That's how conflicts are decided.

**What can't be done holds back only itself.** If a target can't make a change, or needs to know where to put the entry, the entry stays declared and is listed with the reason, and the target gets the other changes. The next synchronization tries it again. The same goes for a state of the target that no file can say, such as a list with both null and a date: the target keeps it.

## Changes

Every operation returns a plan with a preview. Applying it checks that neither the declarations, nor this computer's records, nor any target that it changes are different from what the preview was made from. Otherwise it does nothing. It then saves in this order:

1. the declarations, as one commit
2. in this computer's repository: the state that the change starts from, and that the change is unfinished
3. each target. If one fails, the others are still applied
4. in this computer's repository: the new agreed state, and what the change did

After a crash, the next plan finishes the record from what the targets have, and synchronizing proposes what is missing. Only a crash between 1 and 2 is different: nothing says then that the person saw the target's state, so where the target had changed too, they are asked again.

**Undoing** merges the version before the change into the present one, with the version after it as the common one. An entry that was changed again later stays and is listed. The target gets back what it had before the change if it still has what the change wrote. So undoing the decision of a conflict opens the conflict again. A layer stays as long as something is declared in it. Undoing is a change like any other, so it can be undone. Versions, such as those of packages, can only be restored on the computer where they changed. The merge of two computers can't be undone as a whole, only the changes in it.

**Merging with another computer** compares entry by entry, and lists item by item, with the newest common version. It always succeeds: an entry that both changed differently becomes undecided, with the states of both, and everything else is merged. Every computer keeps what it has for that entry until somebody decides it on one of them. The result doesn't depend on which computer merges. If there are several newest common versions, because both merged at the same time, these are merged first. If one computer declares a value where the other one declares a table, that path becomes undecided between the value and the whole table. An entry that only one version can't read stays in the text as it is, and the others are merged. Only if nothing in a file can be read, or the other version changed exactly the entry that can't be read, does the file get both texts with the marks that git uses, and block its entries until somebody edits it.

## Configuration files

- Only the text of the changed entry is edited. The result is read again, and the change is refused if it says anything else than what was requested.
- The new content is written to a temporary file next to the old one, and both exchange their names in one step. If the replaced content then isn't what was expected, because a program wrote at that moment, the names are exchanged back. So the file is whole at every moment.
- File systems that can't exchange names, such as NFS, get an ordinary replacement directly after a last check. What a program writes in between is lost there.
- A symbolic link stays one. Permissions and the extended attributes that programs set are kept, access control lists aren't. Read-only files and files with several hard links are refused.
- If the program is known to overwrite its file while it runs, nothing is written until it has ended. If it's unknown whether it runs, it counts as running.
- **A name that occurs several times is a list,** such as `ExecStart` in systemd and `bind` in Hyprland. One with a single item is the same as the name once, and an empty one is the same as no name. Only the lines of the items that change are edited. Sections with the same name, such as `[Peer]` in WireGuard's files, are a list of tables, so a single one of their entries can't be declared. In JSON, TOML and YAML the same name twice is a mistake, and the entry is unknown.
- Where a name stands among other names isn't declared. New ones come after the others of the same name, or last in their section.
- These are listed as unknown and never changed: anything that follows a syntax error, and lines between `# hyprlang if` and `# hyprlang endif`.
- Hyprland since 0.57 reads `hyprland.lua`. That's a program, so its entries can't be declared.
- A crash between exchanging the names and deleting the old file leaves a hidden file named `.NAME.1.pdog-new`. It isn't deleted later, as it could have the only copy of something.
- Undoing the creation of a file leaves it empty.

Documents, actions such as sending a message, and live values such as processor usage aren't declared state. Neither is the data of programs: going back to an older version doesn't convert it back.

## Checked against four targets

On paper, with the facts in [software.md](software.md), many of which are from memory. Nothing was tried.

| | Configuration file | apt | NixOS configuration | winget |
|---|---|---|---|---|
| Entry | a key | a package that somebody asked for | an option, or one element of a merged list | an installed program |
| Planning | compares the text | simulates | edits a copy and builds it, which takes minutes | can't simulate |
| Preview | the edit | all packages with versions and sizes | the edit, and the difference between both systems | only what was requested; the rest is an unknown effect |
| Applying | the program may have to restart, or to end first | needs administrator rights | needs administrator rights | the installer may ask for them |
| Undoing | the earlier value | the earlier versions, while they can be downloaded | the earlier text and `flake.lock` | the earlier version, if the installer allows it |

What this changed in the interface:

- **Entries and versions are planned together.** Otherwise undoing would rebuild a NixOS system twice, with a state in between that nobody wanted.
- **Each element of a merged list is an entry,** as each can come from another file of a NixOS configuration.
- **Planning reports progress and can be canceled,** not only applying.
- **A target can say that it doesn't know who chose an entry.** winget doesn't tell dependencies apart, so they aren't declared without asking.
- **Licenses are part of the preview.** Applying fails if one wasn't accepted.

## Open

- Whether the layers should be composed by `lua/pdog/settings_cascade.lua`, as settings are. They aren't yet: here a layer decides about a whole entry and not about single values, and one that can't be read blocks
  what it could decide.
- Which program overwrites its file, and how to find out whether it runs. The target is told both.
- This computer's records grow with each change and are never thinned out.
- How the engine orders changes in several targets that need each other, such as a theme and its font.
- Which package is the same program on another system ([software.md](software.md), "Matching packages across sources").
