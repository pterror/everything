# Interfaces

The design rules for interfaces, and the reasons behind them. Each function's contract is above it in its file, such as
`lua/folders/folder.lua`, and that is authoritative. The syntax for declaring an interface is in types.md, "Interfaces". System interfaces such
as settings, screens and sound are in computer.md.

## Rules

- **An interface describes a task** that people do on a computer. Features of one program, such as git's staging area, don't belong in it.
- **Operations that depend on the object's source are functions on the object:** `mail.remove_for_good(callback)`. Server ids and the like stay
  in the closure, so callers never pass them around. Operations that work the same for every implementation, such as reading all parts of a
  list, are functions of the module that take the object.
- **Objects are snapshots.** A change returns the new object.
- **Implementations get only the access they need:** a connection to one server, one program, one folder.
- **Separate permissions are separate interfaces.** Sending mail doesn't need access to a mailbox.

## Results

The types are in `lua/results.lua`. This is how the code works now; returning answers instead of taking callbacks is decided and not built
(backlog.md).

- No function blocks. An asynchronous function returns an `Operation`, which can be canceled, and calls its `ResultCallback` exactly once, later.
- A result is `done`, `failed` (retrying won't help), `not now`, `unclear` or `stopped`. Never report `failed` if the operation may have
  happened: that is `unclear`, and so is a cancellation that comes too late to know the outcome. A function that only reads never ends with
  `unclear`: a lost answer is `not now` or `failed`.
- A function that can succeed and still lose something returns the losses with the value, and a list returns items it can't read as losses.
  Otherwise "can't be read" would look like "doesn't exist". Text a user wrote goes only into a loss's `identifying_content`, so that logs can
  leave it out.
- A question is a value with a function to continue, such as a merge that returns `conflicted` with `finish`. The type then shows that it can
  happen, and nothing hangs if nobody answers.

## Optional features

- A function that some implementations lack is `Optional` on the individual object: `file_entry.rename` is nil in S3, which can't rename. The
  checker requires a nil check, and a UI uses the same check to hide the button. Functions that only exist together form one table.
- Differing values, such as a printer's paper sizes, are listed as choices. Differing behavior is a field, such as `is_seen_by_others`.
- An emulation has its own name: `move_file_by_copying` can stop halfway, so it isn't `move_to`.
- Code that needs an optional function takes that function as a parameter instead of the whole object.

## Adding an interface

1. Declare it as code, with each function's contract above it (`lua/notifications/notifier.lua` is an example).
2. State the effects of its functions in a table of `results.InterfaceFunctionEffects`. An unmarked function counts as unknown: pages call it
   with POST, and it is never cached or repeated automatically. Never infer effects from a function's name. Functions that make a plan stay
   unmarked, because a repeated call could return a plan the user didn't agree to.
3. If web pages need it, run `bin/luajit lua/web/codecs_from_annotations/write_codecs.lua folders.folder` (with your module), which writes
   `folder_codec.lua` and `folder_types.lua`. Nothing detects outdated ones, so run it after every change to the interface. Without arguments it
   updates all of them.

A function of an interface can't take callbacks other than `ResultCallback` and `EventListener`, or the generator rejects it. `results.Key`
on a method's parameter makes it the method that finds an item by key; an interface has at most one.

## Files

A `File` is content with metadata. It has no name or location, because a file can have several or none, so code that only reads content depends
only on `File`. A `Collection` finds files by their properties, and a file can be in several. In a `Folder` every item has one name.

An operation on a folder entry applies to exactly the item that was listed. Every implementation must check this as far as its storage allows,
with no option to skip the check. Checking and acting are usually separate steps, so each implementation documents the races that remain.

**Archives are untrusted, and C code never parses them in our process.** ZIP, tar, gzip, asar and Windows and Linux programs are read by our own
Lua code. Other formats go through libarchive in a sandboxed process for each archive, without access to files, network or other programs, so a
malicious archive can only cause a failed read. Nothing inside an archive is opened automatically, so an archive that contains itself is
harmless.

## Choices behind individual interfaces

- **Mail:** reading and sending are separate permissions, often on separate servers. Once a draft is sent the result is `done`, even if keeping
  the copy or removing the draft failed: a retry would send it twice.
- **Accounts** are read-only. **No program may pay.** If that is ever built, the function must return the price with a function that confirms
  it, and fail unless exactly that amount is confirmed.
- **Weather** services get positions rounded to two decimals, about 1 km.
- **A web service** is implemented as the interface that fits it, such as `Mailbox` or `Store`. `Page` is the fallback.
- **Files of games** (`lua/game_engine_files/`; concluded by an LLM): a change replaces only the bytes of the changed values in a save, script or
  JSON file, because writing the whole file again would change number formats, shared objects or what we don't understand. GameMaker's `data.win`
  doesn't say reliably which version wrote it, so its reader takes a layout only if it explains every byte of a chunk, and otherwise fails. A changed
  `data.win` is written again as a whole, as a value of another size moves everything after it. Before that, its unchanged values have to give exactly
  the bytes that it has.

## From elsewhere

Web pages call interfaces over HTTP through generated code, so an interface needs no HTTP code of its own. The idea comes from
[server-less](https://github.com/rhi-zone/server-less) and [fractal](https://docs.rhi.zone/fractal/), which do this for functions in Rust and
TypeScript; we add addresses for returned objects. Data is copied, and an object with functions becomes an address. `lua/web/codec.lua`,
`resource_server.lua`, `call_registry.lua` and `server.lua` do it.

We use HTTP and no protocol of our own, which would save under 0.2 KB per call and would need its own caching and resumption.

### Addresses

An address is the path of method calls that leads to an object, such as `home/list/Pictures/list/sea.jpg/file`.

- The computer can drop cached objects at any time, because it can follow the path again. So addresses survive a restart, and pages never release
  objects.
- Method names are part of addresses, and boards store addresses. So **a method that leads to an object keeps its name forever.**
- **An address grants no access.** It starts at what the device was given and works only with the device's own path and key (web.md,
  "Authorization"). To share one folder, give the device that folder as its starting point.

### When the connection breaks

- Each change carries an `Idempotency-Key`, so that the page can ask how it ended instead of repeating it. A key that was reported as unknown is
  refused if the request arrives afterwards.
- A call that takes over 5 s is answered with status 202, so that long calls don't use up the browser's six connections. A WebSocket reports the
  end.

### Caching

The browser's HTTP cache is used. Tested in Chromium and Firefox, not in Safari. Pages show the cached answer first, marked as old. Changes are
found by comparing whole answers, so interfaces need no modification times or sync tokens. Answers with a password are never cached; all others
may be stored on the device unencrypted.

### Limits

- Opening a page without a connection would need a service worker, which isn't built and needs HTTPS or `localhost`.
- In a page every `Operation` has `subscribe_to_progress`, also if the computer never reports progress.
