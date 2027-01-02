# The store

`lua/object_store/store.lua` keeps the app's data on disk in SQLite; `sys.open_object_store` opens it. The interface is described in that file. This document has the reasons, guarantees and limits.

Times were measured on a Ryzen 9 9900X with btrfs under heavy load, so treat them as upper bounds. Phones and other file systems weren't tested.

## Model

- A thing is an id and the statements about it. A statement has an address (thing, field, source, item) and a value. The source is empty for the user, otherwise a program's name. A program's statements are stored beside the user's and never replace them.
- The current state never depends on history or sync, so both can be thinned out or lost.
- A change's description refers to values instead of copying them, so erased data can't survive in it.
- Overwritten values are kept; of long texts and long structured data only the replaced part. A year of saving a long text every 5 seconds for 8 hours a day, plus 2,000 other changes a day, takes 164 MB.
- All text is UTF-8.

## Structured data

A field can hold lists, records, texts, numbers, booleans, and references to objects and contents, such as formatted text. It's one value: a change replaces all of it, and two authors' data isn't merged.

- A reference is the `structured_data_reference` of a thing or content that the store handed out, and reads as a function that returns the thing or content. Knowing an id gives no access. It's a function because every list and record is a plain table, so nothing else can be taken for a reference.
- Queries by links find references in the same field. Erasing and unused contents treat them like links and content fields.
- Search finds the texts, joined per field. It leaves out field names, numbers, and the values of fields named `discriminator`, which say what kind of record it is. Other fixed words, such as a text style, are found until types say what is text.
- The fields with a fixed meaning (`of`, `where`, `on`, `quote`, `gone`, `kind`, `title`) hold none.

### Encoding

`lua/object_store/record_encoding.lua` defines the bytes. Data that has been written with it has to stay readable. The choices:

- **An edit changes bytes only where it is.** History keeps an old value as what lies between the common beginning and the common end of it and the next version. So nothing states the length or position of something else: no length prefixes, no tables of keys or references in front. Texts end with the byte 255, which UTF-8 never has.
- **Equal data has equal bytes** (fields are ordered by name), so saving what hasn't changed writes nothing.
- **References are found without decoding:** each begins with the byte 254, which occurs nowhere else.
- **Older versions can use the store.** The difference has the format that texts already used, and a version without structured data applies it to any bytes. Because of that, there is only one replaced part per version: two edits far apart between two saves keep nearly everything between them, up to a whole copy. Typing changes one place.

A record repeats its field names, about 100 bytes for a paragraph with one mark.

### Older versions

The format number is still 6. A version without structured data reads nothing from such a field, and keeps the value through changes, undo, restoring and copying of the history. It overwrites it with a whole copy in the history, and erases it with everything else. It doesn't know the two tables for structured data (`objects_with_structured_data`, `structured_data_references`), so:

- what it indexes lacks the texts, and references in what it overwrote or restored are outdated;
- what it erases leaves the numbers of the referenced objects in `structured_data_references`.

The next time this version opens the store, or sees that another process wrote, it makes both up in the background. A version that runs at the same time can index an object again without its texts, and that lasts until the object is written again.

## Access and undo

A program gets `create_program_store(author, object)`: everything, or one thing and its parts. Work that nobody waits for can take `create_program_store_that_never_waits_to_write(author)` instead. With a limited store it:

- reads, searches and changes only what is in it. Of things linked from it, it sees only the id, title and earlier titles;
- sees the history of its things, but not the descriptions of other authors' changes;
- writes under its own name and undoes only its own changes;
- can't move things in or out, or link to a thing just because it knows the id;
- searches without the index, so that neither results nor timing reveal anything about the rest.

Programs are told apart by name, so the caller must ensure that no program gets another's name.

Undo reverts the last change made in one undo history, also after a restart, and only what that change wrote, even where others wrote the same value: if two windows delete a song, it returns once both have undone that.

## Erasing

Deleting keeps the history, so it can be undone. `erase_objects` removes things for good: values, history (by all authors), parts, links, list and index entries, and contents that nothing else has ever referred to. Only the store manager has it, so a program that is handed a store can't erase anything. The caller asks the person first, or follows a rule they set.

- SQLite overwrites deleted data (`secure_delete`), then the content files are deleted and the write-ahead log is emptied. This finishes a moment after the change, later under heavy writing, and after a crash at the next start.
- The id, the fact and time of erasure, and links and references from other things remain. Change descriptions show "…" for its values.
- Undo skips what was erased and reports it.
- Not covered: SSDs and file systems such as btrfs write to new places, so old bytes can remain until reused. Backups and snapshots keep what they have. Stores converted from format 5 can have old copies in unused parts of the file (`VACUUM INTO` leaves them behind), and their older contents are never deleted.
- When sync exists, erasing has to reach the other devices.

Tested by searching the files' bytes for 3,477 erased words: with the program running, after closing it, and after `kill -9` directly after erasing and restarting.

## Search

- Text matches anywhere, also inside words. `lua/unicode/search_folding.lua` defines what counts as equal: case, accents, width, styled forms, Hiragana and Katakana. か/が, っ/つ and й/и stay distinct. Lists sort by the same rules.
- Queries that the index can't narrow down, such as only negations or empty text, check every object of the kind.

## Parts and large contents

A part of something is a thing of its own, so it can be tagged, linked, corrected and undone.

| Field | Meaning |
|---|---|
| `of` | the thing it's part of; parts can have parts |
| `where` | the field and position, such as `image#xywh=pixel:120,340,60,80`, `text#char=120,180&before=…&after=…` or `film#t=10,20` (W3C Media Fragments, RFC 5147). Not searched. `lua/object_store/fragment_selectors.lua` |
| `on` | for pictures and films: the content that was marked, to tell when it has been replaced since |
| `quote` | for text: the marked words, used with their context to find the part again after edits |

Large contents are files in `<store>-contents/`, named by their SHA-256; the database has only name and size. In SQLite each byte would be written twice and copies would be slow, and FFmpeg can read files directly. Other tools can verify SHA-256.

- A file is written once: under a temporary name, synced, renamed, and the directory synced. Only then can a change refer to it, so a power failure never leaves a change naming a missing file.
- A file that no change has referred to is deleted after a day. The others stay, even after their thing is deleted, until erased.
- Back up the database first, then the directory.
- Programs read a content through a record, not a path, and knowing a hash gives no access.

## Work that takes long

No store operation should block a window.

- Structured data is encoded, and written whole, at once. With formatted text of 270 KB a save after typing takes 3.6 ms (median; longest of 200: 19 ms). With 1.4 MB it takes 27 ms (median), 99 of 100 saves take under 60 ms, and single saves of 1,100 took 100 to 430 ms, with the disk shared with other work. Indexing takes 50 ms and 0.3 s in the background, during which changes wait. A save adds about 8 bytes to the history, and one in 1,000 a whole copy.
- Large lists fill over time until `is_done`; after large changes the old list stays until the new one is ready. Poll every 20 ms. While a list is sorted by a field for the first time, it is ordered by title.
- While another process writes, a change is tried for 50 ms and then queued. `close` waits until 5 seconds pass without progress; what is still queued then is lost and reported. Killing the program loses the queue.
- Very large changes run in slices of about 30 ms and remain one change. Readers see the earlier state until it's done, other changes wait, and a failure leaves nothing changed.
- A helper process per store (`lua/object_store/store_worker_tasks.lua`) syncs, sorts and indexes. If it dies, the program does the work itself. It isn't sandboxed, because it only handles data we wrote.
- Not split into slices, as they are fast at expected sizes: `ids()` of a list (70 ms for 100,000), `log`, `list_child_objects`, one thing's links, `restore_objects` of a whole limited store, and lists requested during a change.

Further limits:

- With a million things of six fields (measured before format 5): first sort by another field takes 73 s in the background; importing at 1,000 per change takes 243 s, blocking for up to 3.5 s.
- Indexing 100,000 things takes 17 s in the background. Indexing a 0.6 MB text takes 0.2 s, during which changes wait.
- Deleting 100,000 things takes 3.6 s and undoing it 4.7 s, with windows responsive.
- With 50,000 pages of eight parts each, finding pages by a word on them takes 0.04 to 2 s, and by "e", which is on all, 16 s. The list is empty until complete.

## What can't be changed later

Anything else can be converted by exporting and rewriting a store. These affect data and references that already exist:

1. An id is opaque text: 32 hexadecimal digits, 16 random bytes, or for a named thing the first 16 bytes of the SHA-256 of its name (in a limited store, of `in <root id>`, a zero byte and the name).
2. A statement's address: thing, field, source, item.
3. A change has a number and a place, and no number is reused. A copy restored from a backup is a new place.
4. "Seen" means everything from a place up to a number.
5. Value types: text, number, boolean, link, content, structured data, nothing. More can be added.
6. A field never changes its meaning or type. A new meaning needs a new name.
7. A version keeps and passes on what it doesn't understand.
8. A content is named by the SHA-256 of its bytes.
9. The meaning of `of`, `where`, `on`, `quote`, `gone`, `kind` and `title`, and the notation in `where`. More notations can be added.

SQLite, its tables, the encoding of values, the location of contents and the functions may change. Joining two copies of a store (sync) isn't built.

## Durability

| Event | Result |
|---|---|
| The program ends at any moment | every finished change is kept |
| Power failure | no partial change and no damaged file. The newest changes may be missing, never one from the middle |
| Disks that lie about writes or are damaged | no guarantee |

SQLite runs in WAL mode with `synchronous = NORMAL`, which is consistent but can lose the last commits ([sqlite.org](https://www.sqlite.org/pragma.html#pragma_synchronous)). A small change takes 0.011 ms (median) instead of 9.5 ms with `FULL`. Call `sync` some time after changes, and always before sending anything elsewhere.

`lua/pdog_tests/by_hand/power_cuts_test.lua` simulates power failures (`bin/luajit lua/pdog_tests/all.lua power_cuts` in the development shell): it records all writes and syncs, cuts at random moments and keeps any subset of the unsynced 512-byte blocks. It also checks that it detects missing syncs. Real disks aren't covered.

## SQLite

SQLite was chosen for its reliability through power failures, commits without a sync, its full-text index, and because any tool can open the file. LMDB needs a sync for each safe change (6.6 ms) and took 482 MB instead of 227 MB for a million things.

It is stock SQLite, built by `lua/built_from_source/native.lua <out> <target> sqlite` and bound through the C layer ([c.md](c.md)). To change version: edit `data/built_from_source/sources.txt`, copy its `sqlite3.h` to `data/c/sqlite/`, recheck each claim in `data/c/claims/sqlite/` (most were read in the source), build, and run `lua/bind/from_headers/write_bindings.lua`.

- It's built without thread safety: only one thread may use it.
- A store must be on a local disk. Several processes can open it.
- Copy with `VACUUM INTO`. Copying the open file can give a damaged copy, and opening and closing it through other functions drops SQLite's locks on Linux ([How to corrupt a database](https://www.sqlite.org/howtocorrupt.html)).
- An unfinished query keeps the write-ahead log from being emptied.
- Other programs' databases (`lua/tables/sqlite_apart.lua`) are opened in a sandboxed process; to only read, with `SQLITE_OPEN_READONLY`. `query_only` would still write the log back into the file.
