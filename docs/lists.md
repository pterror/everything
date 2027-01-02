# Lists of things that aren't files

Running programs, services, drives and other lists are shown by the same view as a folder (`pdog/list_view.lua`). A list is a `search.item_list` Listing, or a kind's own with
the same members. What each kind shows is data in `pdog/list_types.lua`, and `pdog/startup/lists.lua` wires them up. Their sort, filter and layout are settings
([settings.md](settings.md), "Lists").

What the user said about lists: "task manager, disk usage, io usage?", "adapters? systemd/other init systems?", "no complaints about more general". All else here is an
LLM's, unless quoted. Open questions are in [questions.md](questions.md).

## Design

- **A row carries its properties,** instead of the window calling `properties_of` on the thing: a web page only has values, measured values (processor use) aren't fields
  of the thing, and columns, sorting, filtering and the search all read the same format. A number's unit is the end of its name (`memory_bytes`), which
  `pdog.display_text` formats by.
- **A list only works while somebody follows it.** No window, no sampling.
- **Each kind declares its own `Row`, `Changes` and `Listing`,** with the row's functions on the row. The checker doesn't accept them as `search.item_list.Listing`,
  because another kind's row could be put into such a list, so the view reads them as carried values.
- **Actions go by key,** never by position, and apply to the row as it is now.
- **A number can have a bar** (`column_bar_scale` in `pdog/list_types.lua`, `pdog/full_bar_value_tracker.lua`). The user asked for "bars and/or lightness/colors denoting
  fill level". A share of a whole, such as a drive's used space, has a track behind its bar. Other numbers are compared with the highest one in the list and have no track,
  which would look like a capacity. Comparing with the highest is our choice: measured against all of the memory or all processors, even a demanding program would have a
  bar of a few percent, and the highest possible disk rate isn't known. In "Running programs" a full bar is at least one processor or 1 MB/s, so that an idle computer
  doesn't look busy. Tiles have no bars.
- **Only lists of files and "Running programs" have a place for thumbnails** (`can_items_have_thumbnails`). An item without one leaves it empty; an empty box there drew
  "what's the blank square on the leftmost column". A folder has a folder symbol.
- **A value that can't be known is said in words** (`unknown_value_text`), such as "No permission" for the disk use of other users' programs. Only the columns of "Running
  programs" have such a text so far.

## Cost

- The view keeps 150 to 240 bytes per shown item (measured with 30,000 files; a folder's listing is about 100 bytes per file besides). Sorting 30,000 took 40 ms, and a
  new listing in which nothing changed 0.7 ms. A changed row costs O(log n); only another sort order or filter costs O(n log n).
- Carrying a row to a follower (JSON and its hash) costs about 0.3 ms, far more than reading it. So rows are listed and told in parts of 32.
- The search window has a source per list (`pdog/listing_source.lua`, which has its costs). Trash and services have none: a source lists once per typed text, which for
  services is two calls and one more per running service, and for the trash reads every item's info file. Both would need the list kept between texts. Extensions of
  other apps have none, as listing them starts those programs.

## Running programs

Linux reports process starts and exits only to processes with `CAP_NET_ADMIN`, so each update is a pass over all of `/proc` (`processes/process_rows.lua`).
`processes.processes`' `measure` can't be used per row: it walks all processes to find one's children, O(n²) for the list.

- Measured with 3,000 idle and 4 busy processes on one core: listing `/proc` 3 to 5 ms; a pass 30 to 35 ms (3,770 files read, about 8 µs each, mostly the kernel
  making `stat`), in parts under 1 ms each; 4 or 5 rows told. With `linux.files.read_file` (five calls and a 64 KB buffer each) it was 90 to 130 ms, so `/proc` is read
  with one buffer in three calls.
- That is 1.5% of a core at 3,000 processes every 2 s, and 0.5% at 1,000, so the sampler stays in the app's process.
- The first two passes, when every row is new or gets other rates, take 0.3 s per 1,000 processes in all to carry. The second is 0.5 s after the first: until then, shares and
  rates are averages since each program started.
- With 1,017 processes, the first typed search text read 4,040 files, the next 3,100, and three more within the interval 1,380 together.
- I/O is from `/proc/PID/io` (needs `CONFIG_TASK_IO_ACCOUNTING`). It includes a process's ended threads but not its children. `rchar` and `wchar` aren't shown, as they
  count every read and write, pipes too. Rejected: taskstats over netlink (needs `CAP_NET_ADMIN`), and `smaps_rollup` for exact memory (milliseconds per large process).

The icon is that of the application that a process belongs to (`applications/process_application_finder.lua`): by its systemd unit, by the name of its program, which a
desktop entry has or starts, or by its parent if that runs the same program. So what is started in a terminal doesn't have the terminal's icon.

- It isn't found for a program that has another name than in its desktop entry and wasn't started in a unit of its own, such as a Java program started in a terminal. The windows that
  sway and Hyprland list would say it, as they do for "Sound connections"; other desktops don't list them.
- Reading 300 desktop entries with 60 translated lines each takes 20 ms, once, when the list is first used. A process then takes about 3 µs, and `/proc/PID/cgroup` is read once for each.
- Desktop entries are read once, so an application that is installed while the app runs has no icon until the app is restarted.
- Tried in the app with made-up desktop entries only. The names of systemd units are only covered by tests.

## Services

- systemd: one D-Bus match rule for `PropertiesChanged` of all units, as a bus allows a connection only a few hundred rules. `UnitFileState` sends no signal, so after
  `UnitFilesChanged` or a reload the window lists again. Its `MemoryCurrent`, `CPUUsageNSec` and `IO*Bytes` send none either; use would have to be read from the cgroup.
- runit tells nobody when a service is added or removed; that shows after "Reload".
- Calls that change a system service allow polkit to ask for a password. Nothing can become root.
- **Tried with runit only** (busybox's). The systemd code has never run: it was written from the D-Bus documentation.

## Audio apps and devices

The rows are the tiles of "Sound connections" ([sound_connections.md](sound_connections.md)) with idle audio shown. It's for finding a thing and seeing what it's
connected to; connecting stays in that view (the user on a list with a target per stream: "too hard to read"). There is no level column: carrying a row costs about
0.3 ms and levels come 25 times a second. Not tried: a computer without PipeWire, a sound server that restarts while the list is open, many rows.

## Drives

`Disks` (`disks/disk.lua`) is the interface and `disks/udisks.lua` its implementation over UDisks2; nothing above knows of UDisks. The list is a place, as a folder is:
what is opened from it goes on in the same window. Any row of any list that has `open_place` or `unlock_place` is opened that way. Web pages have neither the list nor
"Mount" for a disk image.

**Never tried against real disks in the app,** only against a stand-in for the disk service on a private bus (questions.md, "Drives").

## History, installed software, extensions

See [history.md](history.md), [software.md](software.md) and [extensions.md](extensions.md). The software list came from the user's "why cant we edit and manage every
os' settings/packages".

## Trash

A row's thing is the file or folder in the trash's own folder, so it opens, previews and drags as any file, under the name it had before. The list and "Put back" are on
Linux only (the freedesktop.org trash specification): `windows.trash` can't list. Web pages don't have it, as the rows' things are files of this computer.

## Columns read from inside files

Length, dimensions, frame rate, fonts and model weights are parts of folders whose data says which kinds of file have them (`of`, in `pdog/list_sorting.lua`). The
reader is the index's and the search's (`pdog/file_properties.lua`), so a value is the same everywhere; `files/file_property_cache.lua` takes it from an index when it
can.

- The resolution filter uses megapixels, not the longer side: it's what the column sorts by, and is the same for portrait and landscape.
- Sorting or filtering by such a value reads the whole folder, up to `most_files_read_to_sort` files without asking. Unknown values sort last. A filter hides files
  not read yet, "No length" too, as nobody knows yet whether they have one. Counts beside the choices appear only once every file is read, as partial counts would look
  like the folder's.
- WOFF2 fonts aren't read: their tables are compressed as one, so a name takes unpacking the whole file, and Brotli's dictionary would have to be in both processes.

## Disk usage

Not a list of its own: a folder gets the column "Size with contents" and the layout "Squares" (`disks/disk_usage.lua`, `pdog/treemap.lua`). On a local disk the pass runs
in the disk's process; anything else is walked through its lists.

- Sizes are the files' own, not disk blocks (holes, compression and shared extents aren't seen). A file with two names counts twice. Links aren't followed. A local pass
  stays on one file system. Unreadable folders make totals "At least".
- 455,750 files gave 874 kept entries. On 450,191 files (btrfs on NVMe, all cached) the pass took 0.43 s, `du -s --apparent-size` and `ncdu` 0.31 s; with one
  `list_directory` and one `status` per name it took 4.5 s. A cold cache wasn't measured.
- The pass goes on between the program's requests rather than waiting for them: 864,320 files in 121,553 folders take 2.0 s in a window, 4.8 s when it waited.
- Changes by other programs or by this window aren't subtracted; "Reload" measures again.
- In the squares, with nothing selected, the target of "Go into" and "Go out" stays the thing first aimed at until the pointer moves: each step lays out anew, so
  "whatever is under the pointer now" would walk a path nobody chose. The position is only known once the pointer has moved over the squares.

## What rows lack compared with files

- **No Undo** of Pause, End, Mount, Eject, starting or stopping a service, or "Disconnect from everything" (questions.md).
- **A folder of the disk keeps files only:** a row dropped there opens in a window.
- **"Next item" from a row** goes through the list as its window shows it then. It ends with that window and isn't restored after a restart, as listing again at each
  step would start measuring again.
- **Every new row that a filter hides** gets the "hidden by the filter" notice, which in "Running programs" is every program that starts.
- The search finds a row by the text of any of its properties, not only its name: there is one kind of search ("wtf do you mean two"). Comparing what rows and files get
  started from the user's "not everything is a file. probably very little".
- A calendar's events would fit a list, but the user asked for a view "that isn't a big list".

## Things kept by their address

The shelf, a board, a saved search and the search window keep or list anything with an address: a file, a web address, a row of a list. Don't turn the address into a
disk path first; a path is only one thing an address can turn out to be. `pdog/address_resolution.lua` says what is at an address now.

- What is kept is the address and the name the thing had. No properties are copied.
- **"Missing" is as old as the last look:** the shelf looks when it's listed, a saved search when it searches. Following the lists instead would keep them measuring. A
  web address is never "Missing", as nothing is fetched to find out.
- A gone thing found by a saved search is called by the end of its address, as the store has its properties but not its name.
- **A board** keeps a link item: a web address as it is, an address of the app as `pdog:` and the address. A JSON Canvas link holds only a URL, so it shows the address,
  and a board doesn't mark links as missing.
- **In a Markdown document a `pdog:` link isn't followed,** as the viewer lets only `http:`, `https:`, `mailto:` and addresses without a scheme through, and a document
  can come from anywhere.
- Dragged to another program, a kept web address is given as a URL; a row of a list gives nothing it can take.
- Not tried: a double click on a pasted link on a board, pasting onto an Excalidraw board, mixed drops of files and rows on the shelf, dragging a kept row from the
  shelf elsewhere.
- A found thing's note says where it is (`where_is` in `pdog/startup/main.lua`), but file rows of the search still use the search's own text, and a trashed path doesn't
  say which folder it was in.
