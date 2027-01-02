# Vocabulary

Which term to use in names, comments, docs and interface texts. One concept has one term everywhere, and one term has one meaning. If a term is missing,
add it here before using it; don't choose one in a single file. In files that follow the vocabulary, a word also needs an entry in
`lua/pdog/vocabulary.lua` ("The name check").

## The name check

`lua/annotated_lua/check_names.lua` holds the files that `data/conventions/paths_following_vocabulary.txt` lists (files, and folders, which end in `/`) to
`lua/pdog/vocabulary.lua`. Add a file or folder when it's rebuilt. Other files aren't held to it; to list them:

```
git ls-files -z '*.lua' | bin/pdog start=annotated_lua.run check_names.lua --list-files-not-following-vocabulary
```

An entry is one word with its meaning, other spellings of the word (`word_forms`, such as the plural) and words that names must not use for it
(`word_aliases`, each with what to write instead). A name in a listed file is refused if one of its words (split at `_` and at capital letters) is an
alias or isn't defined. The check covers the file's path, locals, parameters, functions, and the types and fields that the file declares.

A field that code writes (a table key, `value.field = …`, `function module.field`) counts as a use of a name declared elsewhere, and passes, if a type in
a file outside the list, or any file that others named or a program generated, has a field of that name. A field that only untyped code outside the list
has can't be recognized this way.

The user decided: names have to be *correct* from the words alone, whether or not they're short, common or used elsewhere; different meanings get
different names and the same meaning the same one, also for locals and parameters; a bare `type` is ambiguous (`c_type`, `lua_type`, `media_type`,
`data_type`); what tells kinds of errors apart is the field `discriminator`; conversions name the result first (`hex_from_bytes`). The terms below were
chosen by an LLM.

Interface texts have their own rules and terms in [texts.md](texts.md). Its terms also apply to names: `image`, not `picture`; `video`, not `film`; `app`;
`folder`; `URL`.

## Names that other files use

The user decided: there are never breaking changes, or else "our library isnt correct", and function names have to be "precise enough to never need
changing". That holds for each function, type, field and module that other files can use. The assistant's conclusions from it:

- If a function added later could rightly have the same name, the name is too vague: `find_entry_by_name`, not `find_entry`.
- A name says everything that the caller can rely on. If the method makes a difference to the result, it's in the name or a parameter: `resize_lanczos`, not `resize_image`.
- `new`, `fast`, `simple` and the like only mean something beside what was there before.
- The name is only one part of the promise, beside what goes in, what comes out, what can go wrong and what the function is allowed to do.

## Rules

- Names from a protocol, C library, file format or platform API stay as they are there. Names in generated files are changed in their generator.
- A type name and a member name are each declared once (`lua/pdog/conventions.lua`), so a field needs a specific name: `on_page_loaded`, not `callback`;
  `selected_row_index`, not `index`. Declare with `extends` that two types have the same field. Locals and parameters use the general term.
- A module is named for what it provides: a noun, or `<noun>_<verb>ing` if it's a process.
- Write comments and docs as in API documentation: the subject, a verb in the present tense, the exact term ("the user", "the caller", "is notified of",
  "returns", "remote", "untrusted", "sandboxed"). Rewrite a paraphrasing sentence instead of replacing words in it. No sentence that only restates the name.
- In interface texts, remove what repeats what the window shows, and what says that something is missing without consequence.

## Functions

| Term | Meaning | Replaces |
|---|---|---|
| `callback` | a function parameter that receives a result or reports an event | `told`, `tell`, `hear`, `heard`, `ended`, `done` (parameter) |
| `on_<event>` | a callback for one of several events, or a field with a callback | `changed`, `ended`, `gone`, `run` |
| `listener` | an object with several callbacks, registered for repeated events | `hear`, `Follower`, `hearer`, `On` |
| `subscribe`, `unsubscribe` | start and stop receiving events | `follow`, `hear_changes` |
| `notify_<whom>` | call the registered listeners | `tell`, `tell_all`, `say` |
| `result` | what an asynchronous operation returns: success or an error | `got`, `found`, `made`, `read` (parameter) |
| `cancel` | stop an operation at the caller's request | `give_up`, `call_off`, `stop` for operations |
| `stop` | end something that runs until it's stopped: playback, a timer, a process | |
| `continuation` | a function parameter that does the rest | `go_on`, `next_` |
| `run_next_step`, `read_next_chunk`, … | a function that continues, named after what it does (`continue` is a keyword) | `go_on`, `next_one`, `go` |
| `schedule` | call a function later from the event loop | `wake` |
| `dependencies` | the functions and objects passed to a constructor | `here`, `o`, `tools` |
| `host` | what the program that runs a script gives it: files, output, arguments, as in "host environment" of ECMAScript | `outside` in `lua/annotated_lua` |
| `options` | optional settings of a call | `how`, `o`, `opts` |
| `context` | what the surrounding component provides | `around` |

| Verb | Meaning | Replaces |
|---|---|---|
| `<result>_from_<source>` | convert without side effects; nil if that isn't possible | `text_of`, `number_of`, `fields_of` |
| `find_<noun>` | search; nil if there is none | `<noun>_of`, `look_for` |
| `get_<noun>` | return something that always exists | `<noun>_of` |
| `list_<nouns>` | return all | `all_of`, `<nouns>_of` |
| `read_`, `write_`, `parse_`, `serialize_`, `encode_`, `decode_` | as in every standard library | `take in`, `put`, `say` |
| `create_`, `open_`, `close_`, `delete_`, `rename_`, `move_`, `copy_` | | `make`, `take away`, `put` |
| `add_`, `insert_`, `remove_`, `replace_`, `set_` | | `put`, `take_out`, `lose` |
| `load_`, `save_`, `restore_`, `discard_` | from and to storage | `take_back`, `keep`, `forget` |
| `update_`, `refresh_`, `invalidate_` | | `look_again`, `again` |
| `measure_`, `layout_`, `draw_` | the steps of showing a UI | `lay`, `place`, `paint` where nothing is painted |
| `is_`, `has_`, `can_` | returns a boolean | `whether`, `fits`, `holds` |
| `flush`, `commit`, `apply` | | `settle`, `put out` |

## Errors

| Term | Meaning | Replaces |
|---|---|---|
| `error_message` | text that describes an error | `why`, `trouble`, `wrong`, `problem` (String) |
| `error_result` | a result that isn't a success | `trouble`, `why` |
| `discriminator` | the field whose literal value tells the cases of a union apart, for errors and every other union | `is`, `kind`, `type`, `tag` |
| `success`, `failed`, `unavailable`, `unknown`, `canceled` | the cases of a result, after the gRPC status codes | `"done"`, `"failed"`, `"not now"`, `"unclear"`, `"stopped"` |
| `skipped`, `ignored` | left out on purpose | "left out" |
| `data_loss` | something an operation couldn't keep or read | `loss`, `lose`, `lost` |
| `unsupported` | not implemented for this input | "isn't done here", "can't be told" |
| `invalid` | doesn't conform to the format | "isn't as it should be", "wrong" |

The types in `lua/results.lua` have the new names; the `discriminator` values are still `"done"`, `"not now"`, `"unclear"` and `"stopped"`.
Messages between the app and its web pages use `discriminator` too. Files, settings and messages to daemons keep the names they were first written with.

## Vague words

For locals, parameters and functions. The rules in `lua/pdog/naming_rules.lua` apply some of this automatically. Choose by the type and role; if no
case fits, name the thing for what it holds.

| Word | Write |
|---|---|
| `told`, `tell`, `hear` | parameter that returns nothing: `callback`; local function that calls listeners: `notify_<whom>`; boolean or state: what is known, `is_reported` |
| `why`, `trouble` | string: `error_message`; error cases of a result: `error_result`; not an error: `reason`; another record: the name of its type |
| `one` | loop variable: singular of the list's name; one of two compared values: `entry`, with `other_entry`; the number: `ONE` or the literal |
| `other` | `other_<type>` |
| `own` | record that is built and returned: name of its type; this object's: `this_<noun>`; the app's: `app_<noun>`; not a library's: `built_in_<noun>`; implemented in Lua: `lua_<noun>` |
| `at` | index into a list: `index`; in a string, from 1: `position`; into a buffer or image, from 0: `offset`; an address of the app's interfaces: `address`; on a disk: `path`; coordinates: `x`, `y`, `position_px`; time: `<event>_at_unix_seconds`, `<event>_at_ms` |
| `from`, `to` | range: `start_<unit>`, `end_<unit>`; otherwise `source`, `destination` |
| `out` | strings for `table.concat`: `parts`; another returned list: plural of its items; buffer written to: `destination`; stream: `output` |
| `said` | standard error of a process: `stderr_text`, `stderr_parts`; text for the user: `message`, `label`; content of a file or message: name of the field or value |
| `given` | `arguments`; a value the caller chose: `requested_<noun>` |
| `found`, `got`, `made`, `read` | a Result: `result`; a value: noun of its type |
| `known`, `kept` | cache: `<noun>_cache`, or `<nouns>_by_<key>` for a map; one entry: `cached_<noun>`; saved to disk: `saved_<noun>` |
| `keep`, `hold` (modules and objects) | `storage`, `cache`, `<noun>_store`; a process that owns something: `<noun>_daemon` |
| `seen` | set of visited keys: `seen` is correct; current state of something observed: `current_<noun>` |
| `wanted` | what a caller asks for: `requested_<noun>`; what a test expects: `expected` |
| `now` | time: `now_ms`, `now_unix_seconds`; value: `current_<noun>` |
| `there`, `here` | existence: `exists`, `is_present`; side of a connection: `remote_<noun>`, `local_<noun>` |
| `reach`, `serving`, `telling` | `<noun>_client`, `<noun>_server`, `<noun>_protocol` or `event_stream` |
| `most`, `least` | `max_<noun>`, `min_<noun>`; constants `MAX_…` |
| `left`, `rest` | what remains: `remaining_<noun>`, `remaining_text`; the left side: `left` is correct |
| `whole` | `content`, `full_<noun>`; integer: `integer`, `is_integer`, `parse_integer` |
| `wide`, `high` | size: `width`, `height`; upper bound, with `low`: `high` is correct |
| `by` | `factor`; `delta`; a user or program: `author`, `caller` |
| `on` | active: `is_enabled`; what something lies on: the name of that thing |
| `what`, `which`, `how`, `who`, `where` | the noun that answers: `format`, `options`, `user`, `folder_path` |
| `look`, `look_at`, `look_again` | noun: `style`; verb: `read_…`, `check_…`, `inspect_…`; again: `refresh`, `reload` |
| `thing` | something with an address in `web.codec`: `resource`; part of a page or window: `element` |
| `about` | text: `description`; subject: its name |
| `big`, `small`, `long` | number with its unit, or `is_large`; small preview image: `thumbnail` |
| `beside`, `around`, `inside`, `outside`, `over`, `under` | `adjacent_…`, `surrounding_…`, `inner_…`, `outer_…`, `overlay`, `background` |
| `type` | `c_type`, `lua_type`, `media_type`, `data_type`, … |
| `kind` | tells the cases of a union apart: `discriminator`; category: `<noun>_category`, or the format's term |
| `name` | add the noun where the owner isn't obvious: `file_name`, `user_name` |
| `begins`, `ends` | first bytes of a file: `first_bytes`; start or end: `start_<unit>`, `end_<unit>` |
| `hold`, `held` (input, data) | key or button: `press_and_hold`, `is_pressed`; dragged content: `dragged_<noun>`; in memory: `cached_<noun>` |
| `taken` | `is_occupied`, `used_<nouns>` |
| `gone` | `is_deleted`, `is_disconnected`, `is_closed` |
| `again` | `retry_…`, `reload_…`, `restored_<noun>` |
| `let_go` | `release` |

Type names that many modules declare, such as `Options`, `Found`, `Known`, `Place`, `Shown`, `Kept`, `Held` or `Wanted`, are vague in each. Add the
module's noun or name the content: `<Constructor>Options`, `SearchResult`, `Position`, `Rectangle`, `RenderedElement`, `<Noun>Request`.

## Terms by subject

Take terms from the standard or documentation of the subject:

- Disks: UDisks2 and the Linux manual pages. Linux in general: the manual pages. Command lines: POSIX Utility Conventions. Trash: the freedesktop.org trash specification.
- Services: OpenAPI, JSON Schema, HTTP (RFC 9110), ABNF (RFC 5234). Calendars and contacts: RFC 5545 and RFC 6350.
- Text and fonts: Unicode and its annexes, OpenType, HarfBuzz. Keyboards: xkbcommon, Wayland, XDG portals.
- Pages and documents: HTML and DOM standards, CSS, MathML Core, SVG 2, CommonMark, microdata.
- Code: tree-sitter, Language Server Protocol. Windows, and drag and drop: Win32 and HTML.
- Sound: PipeWire, PulseAudio, JACK. JPEG: ITU-T T.81.

Where a reader could easily pick the wrong word:

| Term | Meaning |
|---|---|
| `Link`, `hard link` | `Link` alone is a symbolic link. A hard link is another directory entry of the same file |
| `has_same_path`, `is_same_as` | two entries have the same path in their storage; two entries are the same item |
| `create_…_entry`, `add_…` | make the object for an existing item; make the item in the storage |
| `entity_tag`, `version_tag`, `stamp` | identifies the version of an entry, as HTTP's ETag; the serialized status of a disk entry, from which the entry can be made again; any opaque text that changes whenever an item does, "" if unknown |
| `removed_keys` | keys no longer in a shown list. Not `deleted_keys`: the program may only have ended, or the drive been unplugged |
| `Operation` | `results.Operation` is running; a service's operation is something it can be asked to do (OpenAPI) |
| `item`, `row`, `mark` | of a list, a table, a plane |
| `unix_seconds`, `clock` | a point in time; seconds from 1970-01-01 00:00 to what a wall clock shows, without a time zone |
| `monitor`, `native_window` | a screen; on Windows a Win32 window, while a `window` of the program can get another `native_window` |
| `logical pixel`, `device pixel` | the unit of the UI (`_px`) and of the screen. `scale` is device pixels per logical pixel. `_rem` is multiples of the user's text size |
| `straight` alpha | color values aren't premultiplied. Without this word, they are |
| `stored_…`, `displayed_…` | image orientation as the file has the pixels; after the EXIF orientation is applied |
| `thumbnail`, `preview` | a small version the program makes; one that a file already contains (a stored `thumbnail` too) |
| embedded image, extracted image | an image inside a vector image; one taken from a file of another format |
| `byte_offset`, `start_byte`, `end_byte` | from 0, in UTF-8; `end_byte` is outside the range |
| `footnote`, `note` | a document's footnote or endnote; in `lua/notes`, something the user writes |
| `problem`, `diagnostic` | what a language assistant reports; the same as the protocol sends it |
| `reference` | a place where a name is used. The user reads "Uses" |
| `language_id` | the Language Server Protocol's name of a language, as opposed to the name in `writing.languages` |
| `layout`, `layout_index`, `layout_number` | one layout of a keymap, which keymaps and Wayland call a group; counted from 0; from 1 |
| `sample`, `frame` | the values of all channels at one time (PipeWire, PulseAudio and ALSA call this a frame); an image of a video |
| `gain`, `volume` | amplification factor; that factor as a user setting. A disk `volume` is something else |
| `keyframe`, `key_frame` | point of an animated value; video image that can be decoded without others |
| `track` | a sound or subtitle track of a video; in a music player, an entry of its queue |
| `duration_seconds` | how long something is. The search property `length_seconds` keeps its name, as users write it |

## Renaming

Fields, types and modules are renamed in the whole repository in one step, before anyone works folder by folder. Then `--rules` renames locals and
parameters, and a list handles what is left. Comments, docs and texts are rewritten by hand, after the names they mention.

`lua/annotated_lua/rename.lua` renames symbols and `lua/annotated_lua/move_files.lua` moves files; the comment at the top of each describes its options
and list format. The list of all files is their input:

```
git ls-files -z '*.lua' > files
bin/pdog start=annotated_lua.run rename.lua --rules --to-read lua/key_sounds < files
git ls-files -z > files
bin/pdog start=annotated_lua.run move_files.lua --list moves.txt < files
```

Neither writes anything without `--write`. Afterwards, run the generators and `bin/pdog start=annotated_lua.run all.lua --check`. Check by hand:

- JavaScript in `page/`, which reads fields of Lua values by name. A file in `page/` that stands for a Lua module has the same path and needs its own line for `move_files.lua`.
- String literals, and names of fields and types in comments and docs, which `rename.lua` doesn't change.
- Names that code puts together from parts, such as the endings `_codec` and `_types` in the generators.
