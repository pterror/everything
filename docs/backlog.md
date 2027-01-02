# Backlog

What is wanted or decided but not built, by topic. Quotes are the user's own words. Everything else was written by an LLM, including designs and priorities that aren't marked as the user's.
What is settled is in [settled.md](settled.md), what only the user can answer in [questions.md](questions.md). Remove an item when it's done. "Report ID" names the transcript of an
agent, in the `subagents/` folder of the session, whose last message has the design or findings.

## Order

1. The UI as Lua that can be changed on the screen, and automation, designed together. The first trial is the controls of the picture window. New screens, such as installing software
   and comparing branches, wait for it, as they would be built twice.
2. The cleanup of names, comments, docs and interface texts.
3. Holes in the type checking.
4. Screenshots that open immediately.
5. An icon for Edit: a pencil. (A pencil is the pen tool's sign today.)
6. The rest of the type checking, "also pretty critical": the refactoring tool, types for unchecked files, subtyping, newtypes, errors as types, `Mutable`, linear types, name checking.
7. Things and their properties.

Vector instructions can be done at any time after 2: "wouldn't be super low priority". The conventions and refactoring work ("pretty important") goes beside this list, not after it.

## Cleanup of names, comments, docs and texts

All folders. Most folders of `lua/` are done; `lua/pdog`, `lua/annotated_lua` and the docs aren't finished. Renaming of `type` fields waits for the vocabulary (`c_type`, `lua_type`,
`media_type`, `data_type`: "sounds about right"; otherwise the name of what it is, such as the file system of a mounted disk; a format's own `type` stays where it's read).

## Holes in the type checking

- **A function that other files get has declared types;** an inferred one is "not a type". Checked; `data/conventions/undeclared_functions.txt` lists what is left. A function written where
  it's handed over is "fully contextually typed" and needs nothing.
- Names in files without types aren't compared yet in the tests that `unchecked_names` in `lua/pdog/conventions.lua` lists as not gone through, nor in the checker's own files.
- The methods of a resource are found by their names as text (`remote_methods` in `lua/web/resource_server.lua`), so an old name isn't noticed.
- The checker reports no wrong arguments for a generic function that is a field of a record: `{ wrap = Function({ T }, { T }) }`.
- A generic function declared with `local function` can't be used from another file if the module returns it, by itself or in a table that is written out: it is refused as needing
  a type. Declared as `function M.name` it can.
- **Edge cases for Lua's own functions:** "shouldnt we manually make edge cases for stdlib functions". `library_test.lua` compares `lua_library.lua` with LuaJIT on random arguments only.
  Add arguments chosen from the manual and LuaJIT's source; expected results come from running LuaJIT.

- A method call on a value of one of two types, `(element or other).method()`, was accepted in the web page's code for `Element` and `HTMLElement`, but the compiler to JavaScript refused it.

## The type checker and the language

- **Subtyping instead of `OneOf` in our code.** `OneOf`, enums, DUs and literal types "can be a thing, HOWEVER we want to avoid using them ourselves imo", "ideally sooner rather than later".
  `extends(Circle, Shape)`, with "exhaustiveness for subtyping"; the error comes first, then our code changes ("context poisoning"). Enums are subtypes without data, each a declared value,
  never strings ("eww strings"); text only where something leaves the program. Code asks the value instead of listing cases: "closed sets ever being right should be rare". A lint of ours
  refuses code that lists cases, unless the type is in "a comprehensive list", with the reason it can never grow. In the way: any `{}` passes as an enum value until newtypes exist.
  Not a one-to-one replacement. Another candidate, "worth evaluating as one potential solution with tradeoffs": the interpreter pattern (`BoardEdit = { add = , remove = }`), which only
  helps where code doesn't need to know the case ("possibly...").
- **Newtypes** ("newtypes my beloved"), "we should use newtypes liberally", with lints for "avoiding bare string/number". No cost at runtime.
  - A named type is a type of its own, also of a `String`, `OneOf`, `List` or another module's type ("why do we have aliases at all"). `--: local Foo = module.Foo` is only a short name
    ("oh. yeah."), `Foo` or `ModuleFoo`. Done for `String`, `Number` and `Boolean`; missing for the rest.
  - `SongName = Name` is distinct; `extends(SongName, Name)` makes it count as a `Name` ("`SongName: Name`"). `FileName` doesn't promise that a folder takes it ("depends on fs").
  - "faux refinement types forbidding casts that dont go through the single blessed constructor": only `share_of` makes a `Share`. Lists need immutability first.
  - Operators have signatures (`is_operator(Moment, "-", Moment, Duration)`); without one it's an error. `==` between two types that are the same at runtime is an error.
- **Errors as types, and several ways to return.** No `error` (about 700 calls left outside the checker and tests). A function returns the result or why there is none, and the caller checks
  ("i dont like DUs... alas...", "idk i guess we do need a DU after all. OneOf it is..."). The shared `Result` with five endings goes ("im gonna cry bruh. why is this in result",
  "result still seems very sus"); the user's idea is "subclassing...": each error is its own type, and a function says `returns(Content, Nil)` and `returns(Nil, ReadError)`, "as long as
  they're compatible with each other" ("probably"). `Nil` is "clearly a type". "idk about having DUs but i guess this specifically is a decently standard pattern in lua". Try it on
  reading files first and show the user the names before building on them.
  - A function type with several returns is `Function(args, ret, ret, ret)`. Parameter names are "pretty important, maybe make them mandatory"; `{ from = Position }` "doesnt work" for fields,
    as it has no order. Functions without a body here are declared as empty functions with a signature.
  - An error is never a string ("why would errors ever be strings"), nor is what tells errors apart: a plain field (by metatable is "so hacky") with a declared value. Our code calls it
    `is`, `kind`, `type` or `tag`; it becomes `discriminator` ("i dont have any better ideas").
  - A reason as text is "awful horrible"; today's reasons are English text. A problem could be an interface; "either the way we handle it is consistent or it's not one thing". Being stopped
    isn't a problem. What types can refuse isn't a failure. What carries values in a `OneOf` is "just DUs but idk about unions".
  - Reading doesn't end with "unclear" (outside `lua/object_store`, `lua/repositories`, `lua/browser_client` and `lua/game_engine_files`, not looked at), but the shared type still allows it.
    Once each function declares its own errors, those that read don't declare it. What was done but failed afterwards (renamed, but can't be found; written, but can't be read back; deleted,
    but its tags stay) still ends with "unclear", and its text says that it was done. It becomes an error type of its own.
- **Answers returned, not passed to callbacks** (settled.md). Trial on branch `pausing` (report abfa7f9ee1223d961): works. Needs first: how failure is reported; forgetting a cleanup that
  waits must not pass silently; a whole-program check that nothing pauses where it can't (drawing); the JavaScript; the `error` in `lua/pausing.lua`. Before the trial the user said
  "weird control flow just seems... bad in general" and "coroutines as objects in general are questionable". Idea: stopping never resumes the function and closes what it opened;
  open: two waiters on one answer, closing that takes time.
- **Readonly, immutable and linear types.** To be designed with the user; "how do we stop the type system from runaway complexity". Comes before the callback conversion.
  - `immutable(var, T)` as a fact about a value, "temporary immutable when you know you're the only owner"; inferred and written in. "readonly vs immutable": readonly is "I won't change it",
    immutable is "nobody changes it". Both hold all the way down. Readonly is the default, "mut and immute both explicit", in every place of an annotation.
  - Settled December 30: one can tell from any signature, without reading the code, whether what is passed can be changed, also for file-local functions. "if external functions need to
    change it it kinda needs to be mutable": then its source says so too. What only its maker changes needs no word; filling is making ("about eventually immutable").
  - "writeback into annotations to prevent it from changing". A table is filled, then put somewhere, and "only changed before": "that's linearity" (put somewhere at most once; an open file
    used up exactly once). A signature says whether it borrows or keeps. "constructing all at once is more consistent": immutable records are written in one go.
  - Built, switched off (types.md, "Readonly"): `find_mutable.lua` finds what is missing. Not built: writing `Mutable` in, error messages, the generators. `Mutable` is a provisional name.
  - The signature at the top comes first: "the first list is supposed to be the signature", `is(out, List(String)); is(one, Condition)`, with results, checked "for validation" against the
    body (inferring them was "does it matter").
  - Order, each step finished for all code ("ideally no half finished step"): filled before put somewhere; the few causes of most `Mutable`; readonly; immutable with lists; what must be
    closed. "soontm".
  - Then also check that a function named with a verb changes something and others don't.
- **Names that can't be wrong** ("our names should be forbidden to be wrong", "dies. needs to be enforced"): see "Working with code". Includes locals and parameters ("all names need to be
  clear"); a duplicate "is not the real issue"; what does something else is "a different action". What names are for: "the names have to be *correct*, forcing ambiguity due to a reader not knowing makes no sense". Start from the grammar in ~/git/rhizone/step-experiments, without its word definitions ("llm slop").
- **"everything has to be semantic"** and "fully structured" ("just saying things is bullshit"): `{ Number, Number, Number }` for a color is wrong. "maybe a tiny fraction of stuff cant be
  checked". How far this goes isn't settled.
- **Annotation imports:** requiring a file only for its types is a defect; "valid only for annotations", never circular ("i despise circular imports").
- **Writing inferred annotations in** (report ab25e3cc5f6427ef5): every parameter and return type, not locals. Types of the file and of directly required modules; if a type and its parent
  both fit, ask. Check what it writes for generics before applying it, and list every annotation written. A written one that no longer fits is an ordinary error; note in
  `lua/annotated_lua/walk.lua` that rewriting is built only once needed.
- **What is there from the start is declared like anything else** ("built into checker is very worrying"; the checker's own can be "can be intrinsics/builtins"). Done for Lua's library. Missing:
  `String`, `List`, `is` and the like, and `io`, `os`, `ffi` in a file only the one permitted file sees. In the way: `OneOf` takes no `T`, and nothing can say an argument is a type.
  "pcall is fine no? error not fine" is done; `LuaErrorMessage` as a newtype ("neat") waits for newtypes.
- **Lints:** `extends` lower than needed; types that LuaJIT or JavaScript run badly.
- **`inline_for_typechecking()`** was agreed for any function and left out of the checker without a decision. Unfolding needn't end (a function passed to itself).
- **Array accesses proven in range,** as in Wuffs. Number types with ranges, facts from conditions and loops, sizes in types; no proof search. Runtime checks stay at first, as a checker
  bug would corrupt memory. Consider non-integers, NaN, changing values, shared memory. Measure what the checks cost.
- **Still refused though correct:** `pairs` stored under an annotated function type; using `b` after testing only `a` in `local a, b = s:match(...)`.
- **Speed and quality** (target in settled.md): "cost shouldnt escape individual functions", and "inference needs to be correct too". Ideas, none built: unpack kept types only when read
  (about 150 MB less per full check); walk only files that read a changed type; hash in the kernel (AF_ALG fails here) or keep the checker running. Positions of other files' nodes
  (`places` in `interface.lua`) are in no unit, so an added comment leaves messages stale. A default worker count is unset (`CHECK_WORKERS`).
- The user on the checker's tests: "regression tests as in what if our checker becomes unsound again".
- **Tests too slow for every run** (`places.lua`, `moments_test.lua`, `deep_test.lua`, `kept.lua`) have no home; `tests/all.lua` runs them with the random ones.

## Working with code

A part of the app for any project and language ("pdog is meant to be everything", "why do you always assume external"), the same in the editor, command line and for an agent. Lua first;
`normalize` is "prior art". It comes before more rebuilding on interfaces: "why the hell are refactors expensive". "this is a fucking ux design task":

- **Look around:** a project shows its few parts, what each is for and how they connect, recursively. An agent gets the top without asking.
- **Find** by purpose, name, type or pointing on screen; aliases from the start ("aliases when..."). "Nothing found" says what was searched.
- **See one piece:** what it's for, uses and is used by (of 500 uses, the count and a few).
- **Make something new** starting from inputs and outputs, not a file; similar things are shown; it runs from the start and can stay a sketch.
- **Change** it where shown; only what the change breaks is shown, apart from what was broken before.
- **Remove:** what still needs it, and what nothing needs afterwards.
- One general, composable query for rare questions (what something reaches, who implements an interface, who reads or writes a field, duplicates). Answers say where they may be incomplete.
- **Change every place at once,** "ideally eventually this would be THE control surface for semantic refactors". Built for Lua (`change.lua`, [changing_code.md](changing_code.md)), with
  renaming locals and moving files and declarations, also out of a function. Missing: `Mutable` on the same base; moving constructors of a split file through code that has no caller in the composition root (the browser client);
  several kinds of change in one request; keeping the request so
  it can be undone, varied and compared. Nothing about a single change is built in ("hard coding is forbidden").
- **Functions over code** for viewing and editing: "arbitrary functions that we can do to code". Views such as graphs don't know it's code.
- **Vocabulary:** a word is defined before a name uses it ("dont names have to be defined first"), one entry with meaning and aliases, used by search, the name check and the docs page. An
  undefined word or an alias (`delete_file` when "delete" is an alias of "remove") is an error, per piece as it's rebuilt, with no exception list. Names from C, protocols and formats are
  known by their declaration. The name check has it ([vocabulary.md](vocabulary.md), "The name check"). Missing: search (`code_lookup/name_synonym_groups.lua`) and the docs page don't
  use it yet, and nearly all existing files still have to be added to the list of those that follow it.
- **Agents must know the commands:** "they have to FUCKING KNOW ABOUT THE TOOL" (in the text they read before each step, outside this repository).
- **Searching functions by type** like Hoogle ("pdog hoogle when"), for our Lua "*for now*"; "name still helps tho", "aliases/fuzzy search esp. based on declared aliases/synonyms of the
  words in the name". Synonyms are declared per word; synonym matches rank lower.
- Tests are slow after a small change: 73 of 133 test files, 73 s, because many start the whole app.

## Conventions and consistency

"forbidding inconsistency in general".

- **Each type and member name is declared once** (checked; exceptions in `data/conventions/`). Open design: how `OneOf` cases share the discriminator, and how types share a field that is
  optional or narrower in one.
- **Types declared more than once** (`repeated_types.txt`; report ad2d62fd697a65ca7): merge what is one thing (rectangles, menu types) before `File` is designed; `Options` is the worst.
  First a list saying for each duplicate (`Item`, `File`, `Entry`) whether it's badly named or the same thing.
- **No two of our interfaces share a member name.** Cut them by what things are, not by what callers need. Idea: compare words ignoring case and underscores, also with outside names.
- **Rules of form as data:** refused form and replacement, none built into the program: module table name and presence, `local function`, multiple assignment, name case and construction. No
  rule is in force. A rewrite that can't be shown to change nothing is reported.
- **Find rare forms** by comparing trees, and propose them to a person. Duplicated code is found by `look_up_code.lua find-duplicated-code`, which compares trees, so also copies
  with other local names or constants. It doesn't find copies in which a statement was added, removed or changed in another way, and it only lists: nothing proposes them in
  the app, or writes the merge as a change for `change.lua`.
- **Put our style, rules and `conventions.lua` together** in a place named as ours; the tools that apply them know nothing about them. Other people's Lua is left alone.
- **Formatter:** switched off (`formatting` in `conventions.lua`) until the repository is formatted in one commit of its own, listed in `.git-blame-ignore-revs`, after rules of form and
  removing `error`, which change layout. Not called by the app's editor, not run on Windows or by the generators that need downloads. Table items that don't fit go one per line when named
  ("up to u"). Working out a style from code, with conditions "depending on whether 'exceptions' can be grouped", isn't built.

## Dependency injection, interfaces and capabilities

Decided in settled.md, "Safety and privacy". Notifications are the first part built this way (`lua/pdog/startup/notifications.lua`).

1. **`require` only finds interfaces and helper modules;** only the composition root gets the loading function (not built). The checker reports violations
   (`data/conventions/loaded_implementations.txt`), but not for interfaces in `undeclared_interfaces.txt` (interfaces as code can't have methods with `self`).
   `serving_editor.lua` and `workers_apart.lua` must be handed the socket event loop; `pdog/start.lua` adds it for every `start=` program; helper start files load implementations too.
2. **No exchange through a shared module:** needs `Mutable` checked, and a rule that helper modules have no state that changes after loading (up to 155 files break it).
3. The checker reports a function behind a revocable proxy whose results don't allow `nil` and the revoked-access failure.
4. **Logging** where the composition root wraps constructors: function, object, parameters, result; interfaces say which functions aren't logged (audio samples) and which files a call is
   about (`folders/file_call_filter.lua` gets none yet).
5. **Rebuild one area at a time:** interfaces designed for what the best programs there can do, clear names, answers returned, constructors as ordinary functions. `Thing` and `Reach`
   become real interfaces (steps 3-8 of report a51a1252d56233cb4, compared with its 2-4 first).
6. **Which interfaces a program has** is stated in one place per protocol (HTTP, MCP, D-Bus, command line). An interface is named by a URL "like xmlns", only compared; optional additions keep
   it.
7. **Split up `Computer`** (about 80 fields): each part names the interfaces it needs, each system offers what it has, and what needs a missing one isn't offered. Needs a design, and
   something replacing the check that no system forgets a field.

## Tools, tests and the one file with io, os and ffi

- **Tools and tests are handed what they may read, write and start,** and are started through `lua/pdog/start.lua start=MODULE` like the checker, page, language server and ssh prompt.
- **Types for the unchecked files** of the checker, tests and tools (those not in `typed_places`); refactoring gets stuck in them. In the way: `node[field]` with computed names (unsound to
  allow, as `extends` adds fields); the undeclared type objects of `types.lua`; the undeclared `outside` of `annotated_lua` programs (other tools take `arg`, `io`, `os`, `dofile`);
  `neighbors.lua`'s `world` (56 tests); files that use `pcall`, `xpcall`, `select`, `coroutine` or metamethods the checker refuses. Inferred annotations don't help: the types don't exist.
- **"only one file ever is allowed io/os/ffi".** Needs a design. Today: `linux.lua`, `windows.lua`, `platform.lua`; `bind/raw*.lua` and the library process files are handed all of `ffi`;
  `vulkan_loader.lua` and `gpu/gpu_process_start.lua` use the machine's C library; the sandboxed and library process starts need a fixed load-then-lock order; helper starts that take
  `dofile` (`index_start`, `disk_worker_start`, `save_worker_start`, `index_process_start`, `daemon_start`, `store_worker_start`, `grammar_unpacking_process_start`); `sandbox.lua`;
  `script_host.lua`. Then the tools and tests (`outside` in `conventions.lua`).
- `lua/writing/language_server_start.lua` goes once the user has reinstalled the VS Code extension.
- **The other C:** Windows is left (tried in the VM, which has no graphics card or sound). `tls.c`, `colors.c` and `comb.c` stay, because Lua was slower in January 2027:
  - `tls.c`: Mbed TLS reads and writes through callbacks. With these in Lua through `lua/bind`, downloads took 20% more processor time, a small request and its answer 0.06 ms
    instead of 0.015 ms, and 0.9 ms with 300 other open connections, because a call that can lead to a callback visits every object connected to its arguments, and all
    connections share the trusted certificates. Without any of the checks of `lua/bind`, downloads and handshakes still took about 5% more.
  - `colors.c`: one call of tree-sitter per match and two per capture, in a process without LuaJIT's compiler, take longer than all of `colors.c` for most languages: 0.73 ms instead of
    0.39 ms for each scrolled screen of Lua code, before any predicate, injection or sorting.
  - `comb.c`: the same calculation in Lua takes 8.1 ms instead of 0.62 ms for a picture at 1080p, and 526 ms in the decoder process, which runs without the compiler. Using FFmpeg's
    filter functions instead needs them exported ([media.md](media.md), "Interlaced video") and all FFmpeg libraries built again.
- **Split the files that are one huge function,** once annotations are written by the tool.
- **Generating code:** "in general we should codegen whenever possible?" Generators concatenate text today and most output isn't compared with them. A generator only knows a syntax
  interface ("doesnt DIP make tree vs streaming a non-choice": tree, direct text or comparison behind it). Variables only come from declarations, not names (leaving it to the checker is a
  "copout"); refusing out-of-scope use while generating ("yeah"). Start with PDF from the Arlington PDF Model (Apache 2.0, <https://github.com/pdf-association/arlington-pdf-model>) and one
  existing generator; the user's `rescribe` has Office and OpenDocument schemas.
- **JavaScript written by hand** ([javascript.md](javascript.md)): checked only by what compiled code uses of `text.edit`; giving a field `field:caret()`, `field:set_text()` would end that.
  Classes that JavaScript stands in for aren't named (`svg_display_list.js` lacks `filtered_group`; whether `close`, `popup`, `window` are reached on a page is untested). The modules of
  `page/` could become Lua against `web/browser.lua`, so the checker compares types.
- **Casts that hide type errors in the page:** four `any` casts, in `page/pdog/start.js` (the `parts` object), `page/boards/window_renderer.js` (the pen) and
  `page/pdog/drawing_documents.js` (two documents). TypeScript finds no errors in the generated page with them and 14 without. The page's images are `{url, width, height}` where the
  Lua types say `PixelImage`, and its documents are `Surface` where they say `DocumentView`. A truthful fix gives `View`, `Viewer` and `Thumbnail` of `pdog.viewer` type parameters for
  the picture and document types, as viewers that both the desktop and the page run pass them on. The three types are written about 230 times in about 65 files, mostly desktop ones.
  Two smaller differences need their declarations in `lua/browser_client/` to say what the page gives: `person_of` returns a text style with only a size, and `bytes.text_of` takes a
  `Uint8Array` where Lua says `TypedArray`.
- **Compiler tests** (`javascript/tests/all.lua`, run by hand in `nix develop`): the seed 25 random module differs
  between runs. The user on these tests: "yeah although it should be as a regression test not necessary for sound standard builds or no?", "we can always check/fuzz against ts right?". `to_js.lua` can't yet generate types for `handed.js` under `lua/annotated_lua/`.
- The shell of `flake.nix` can't rebuild the bundled libraries (they need Alpine and MinGW-w64).
- The workflows in `.github/workflows/` have never run; Windows and aarch64 steps are untried.

## Things, files and metadata

- **Code gets the thing, not a path or typed name** ("needs to be designed & fixed probably", "this is just basic ocaps"; `files.trash` takes paths). First the trash hands out the trashed item and Undo keeps it, so
  Undo no longer acts on another file moved to that name (report a51a1252d56233cb4, steps 1-2).
- **`File` designed anew:** one reference that survives saves; its content at a moment is a separate read-only value. The four property functions leave it; metadata is kept in one place for
  everything, never in extended attributes (find where the app writes them; others' attributes can be read). The user hasn't ruled on this. Branch `file-views` (reports a51a1252d56233cb4,
  ab3cd017a151fe59f) waits for it, unmerged.
- **No separate system for properties or metadata:** "'property' makes no sense in general no?". What is said about a thing is a value of an ordinary type that refers to the thing, in "the
  same" type system as all code and things; "files should not be specialcased". Anyone can define such types. What belongs together is one value (a size, not a width and a height). This
  replaces `search.property`, its fixed kinds of values, `set_property` and extended attributes. Also for our own code (typed, a weak table keyed by the function, "should be an
  implementation detail"; `shows_danger` moves there first).
  - The design and the order of work are in [stored_values.md](stored_values.md). Parts of a picture as in W3C Web Annotation.
  - "who the fuck says fs is authoritative": a picture is an object of pdog's, and a file is a place where its content is stored. Whether a copy is the same thing "depends on semantics":
    the types say it (an invoice has a number), and so do different actions (a backup, a new invoice from an old one), each recording what it did.
- **Templates from copy-and-edit** ("we should be able to extract templates from copy-and-edit"): what differs between the examples becomes the parameters of a function (anti-unification).
  Proposed: when an invoice is copied again, mark what was changed the previous times and not yet this time. Related to repeating what was done to one file for others.
- **Views, searches and filters are one thing:** "'view' = 'search' = 'filter'". One way to say what is shown, and anything typed can be kept, with name, color, arrangement, settings; it
  exists when empty. Search can ask for what is missing. What is written in a view gets the properties its conditions imply uniquely, else says it won't stay there.
- All of the above needs a design that starts from how the code does each today.
- **Functions from one type to another, with defaults:** a list by input and output; the app finds the path (file to image).
- **Converting is an interface,** from the user's `ConvertFrom(T, U)` and `ConvertInto(T, U)`, "whatever works": only `ConvertFrom(Result, Source)`. Conversions declare it, so the app finds
  what a thing can become.
- **A token an action gives out to find it again after a restart** is to settle later; what people say about actions waits for it.
- **Tagging parts of an image,** and reading its text.
- **A past state** can be dragged into a folder (a copy) or onto the shelf.
- **Saving made of composable parts, and optional history** that nothing depends on ("what if history is corrupted").
- **Large structured data in the store** ([store.md](store.md), "Structured data"): two edits far apart between two saves, such as replacing a word everywhere or typing at several cursors, keep up to a whole copy in the
  history each time. Another kind of difference with several replaced parts can be added without converting anything, but older versions couldn't read it. Each save indexes the whole text again, and holds the write lock for
  0.3 s at 1.36 MB. Encoding isn't split into slices: 27 ms per save at that size, rarely up to 430 ms for an unknown reason.
- The store can't merge two changed versions (kept as `stores/pdog.apart`, shown only as tables; store.md).
- **History that belongs to things** instead of windows; undoing an older step also undoes later ones of its window ([history.md](history.md)).
- Undo defects seen in the app: undoing a copy to an SFTP server leaves the copied file there; after pdog restarts, undoing something done before the restart fails.
- Undo goes to an earlier value everywhere, as settled.md says. Some code still has each change know its own way back (`take_back`). The log is planned in [program.md](program.md), "Planned: the log". An ending program or a mounted drive has no Undo.

## The UI is Lua that can be changed on the screen

The design, what exists of it and the order of work are in [changeable_ui.md](changeable_ui.md). Almost all of it is still to be built. Same work as automation. Smaller things that belong to it:

- **Suggested actions in the second row.** Missing: the other windows; an action that changed nothing still counts as used; "Clear suggestion history…" keeps the marking menu's usage habits and the
  remembered search choices; dragging a suggestion into the main row hasn't been tried in the app.
- **"Show in folder" in the right-click menu** waits for the menu that can hold more than eight entries: every window's eight places are taken, Close and Copy path included.
- Building the UI in the app: "wysiwyg css + html editor".
- The check `folders: a_disk_whose_process_ends` failed once in a full check and passed in the next, with the same code: it found no disk process to kill. Cause unknown.

## Other UI

- **Replaceable interface text:** "arbitrary replacement of ui text a la ~/.config/quickshell/", where `Config.speak` changes each label when it's shown. Speech styles, the person's own wording and
  translations are all functions that can be replaced and combined. An element says by its type whether its text is interface text or content, so the checker reports each place that doesn't.
  Interface text keeps the values in it apart from its template, so that the name in "Move “notes.txt” to trash" stays as it is. Search still finds an action by its original label.
- **Emoji shortcodes outside open text files** (built for those: documents.md): most other fields, such as search and rename, neither replace nor suggest them, and neither do fields in the web page.
- **Suggestions for shortcodes show the emoji first,** `😄 :smile:` ("shouldn't emojis be before shortcodes"). Today the shown text has to start with what was typed, as it's filtered by that.
- Proposed, not decided: symbols with short names (HTML's, in `data/net/html-entities.txt`) in the same suggestions, after the emoji, and a search for all Unicode characters by name.
- **Input method for all apps** ("we'd need that as part of the 'everything' support eventually"): shortcodes, compose sequences and text replacement in every app. One interface, with an
  implementation for each system: `zwp_input_method_v2` (Hyprland, Sway, niri), `zwp_input_method_v1` (KDE), IBus (GNOME), IBus or XIM (X11), and those of Windows and macOS. With v2 only one can run
  at a time. So that people keep Fcitx or IBus with their languages and dictionaries, pdog passes keys on to those ("fcitx/ibus proxy /j") and shows what they answer. Fcitx's D-Bus interface has that:
  `ProcessKeyEvent`, `CommitString`, and the list of candidates in `UpdateClientSideUI`. IBus: keys and text yes, the list not confirmed. To solve: Fcitx must leave the v2 place to pdog, and apps that
  talk to Fcitx or IBus directly bypass pdog. An input method sees what is typed in other apps, so what it may do with that has to be limited.
- Hints of buttons in the main row cover the editing tools above it in small windows. They should appear where there are no controls.
- **UI description that holds everything** (report a5c556aa5dafe744b): data, reads and tells only; one program on the computer, real HTML pages without hand-written JavaScript. Types in
  `lua/ui/page_description.lua` replace its proposed checker rule. Unsolved: a read that answers differently for the same question goes unnoticed.
- **Controls from a signature,** "design automation", "should internally be just another projection of the api": "buttons to do arbitrary things", "drop areas to do arbitrary things",
  "multiple drop areas for multiple inputs; and multi select for list inputs". "ok example of real world usecases":
  <https://www.xda-developers.com/used-coding-agent-build-tiny-windows-utilities-kept-installing-entire-apps/> (PDF tool, disk usage, converting many pictures). On a hand-made batch converter,
  since removed: "oh god no", "WHY THE HELL DO WE HAVE CUSTOM UI AT ALL", "what if they want to convert images to webp and audio to ogg"; "it has to beat every single app out there in terms
  of intuitiveness".
- **A folder's items:** looks from properties and states (also shown wherever a thing is), items glide on sort and resize, optionally move out from under a window on top ("especially if
  transparency-aware").
- **The menu with all actions** must become something else ("what would games do"); groups in the row would replace it.
- **Choosing a color** ("why no picker alongside the preset list (and isn't it more standard to have a grid than a list)", "up to u"): one small window for color, fill and picture
  background: named preset grid, recent colors, lightness/strength field, hue and transparency sliders, code to type or copy, eyedropper instead of "Pick from screen", no "Other…"; the
  selection changes while dragging. The user tries it before it's final. Also: the first stroke after choosing a color by keyboard draws nothing, and clicking elsewhere discards typed text.
- **Notices with actions** (button after the text; notice stays while hovered or focused): would shorten messages about drops on the desktop, clipboard history, note indexing, downloads,
  "Load anyway", formula save, Retry, schema choice, missing FFmpeg (Build), shortcut commands (Copy), limits (open the setting). Not asked for.
- **A preview while a key is held,** and actions and information on hover, "kinda like a marking menu".
- **Several things in one window:** "layout? grid, rows, cols, canvas/freeform etc etc? timeline?", "possibly calendar too"; side preview inside or in its own window, "global toggle for
  default".
- **Interactive images:** linked areas, layers, "paperdoll dress up or scratch off one image to see another below"; areas, masks, scratch depth are fields.
- **An image viewer on an interface,** trial on branch `image-fields` (report a2c8b18b500683443), unmerged: `ImageField` draws an area into a target, made from file content, SVG or shader;
  it held for all three. Before the real one: turned pictures take 53-341 ms a frame (edges computed on the CPU); loading, empty and failed look the same; no GLSL compiler; `w`/`h` names;
  what "actual size" means without pixels; a shader that never ends can freeze the desktop. Then the text editor the same way, then the views in `lua/pdog/ways/`.
- Fun: looks, movement and sound that aren't plain, and no design that rules them out.
- "bonus points" for page and app: long lists with logarithmic size bars ("maybe size could have logarithmic bars on their columns?").

## Automation and putting programs together

- **When this happens, do that:** notifications and sounds for anything; custom actions (the user's script for file pages: random item, next numbered file, copy path, open an address made
  from the name); automation over many files such as renaming, and "i'm not a fan of string formatting" as its general form. A small interpreted language is expected but can't be designed
  properly yet.
- **Repeating what was done, without having recorded it.** Proposed: a history entry also says which action made the change and with which arguments. Today it has the time, the author and a description as
  text. Undo still goes to the earlier value and doesn't need the action. Arguments refer to things and values in the history instead of copying them, and passwords are never among them. To repeat an action,
  arguments such as the file become parameters, and the files it's used on next have to be permitted as for any other program. Edits by hand have no such function: renaming a file says only the new name. There
  the function is worked out from the names before and after ("Many ways to make a function", below).
- **Putting programs together by hand.** "*direct manip* is the right idea", not typing ("almost a century of ux design"); it "IS" programming, for anything that takes files. Nothing built;
  the user said "sure" to how it runs.
  - Work on files in groups; sorting a group and dragging a divider splits it ("webp if over 5mb else png"); yes/no or kind splits without a line; first fit counts; several dividers, named
    splits; "recursive splits": go into a side like a folder; a grabbed folder includes everything in it.
  - Holding files shows drop targets found by type (interfaces such as converting first, opening on hover); unfitting files stay in hand. Drawing is bounded by the screen (counts per size,
    only files near the divider).
  - A group is a function of a file, a split an `if`, a drop a call; dropping a later group on an earlier is a loop. The program is Lua and the screen edits it. Single files picked aren't
    part of it.
  - To run: "check once + permissions dialog (iff necessary) + loadstring"; grabbing files permits them; results are written on Ctrl+S; calls pause, so loops can be stopped.
  - Also wanted: "cron, `watch -n 1`, text find and replace, selecting files matching a certain pattern, naming batch converted files using e.g.
    %counter%_%originalfilename%_%MM%_%DD%_%YYYY%_%HH%:%mm%:%ss% etc etc". (A counter depends on group order; a date must say which date; programs can also start by time or file arrival.)
  - Order: after cleanup and on-screen Lua (first picture controls), separate image, sound and format types and `ConvertFrom`, then drag onto a conversion and split by size with preview before
    Ctrl+S; the user tries it before loops, batch names and schedules ("not sure/doubt it'll be 100% correct but feels somewhat correct").
- **Many ways to make a function,** with renaming many files as the first example: every way of input gives the same kind of value, a function from the selected files to their names, and they can be
  mixed. From the user: "find and replace can be a function, select and toolbar, etc etc etc", "replace with", "optionally dragging fields from a palette, among other input options". Also editing one
  name directly, typing a field's name, and Lua. Nothing is specific to names: find and replace takes a text and returns one, so it also works on a title or a document.
  - Direct edits and selections are ambiguous: "minimal friction, sensible defaults, dwim". Proposed: the likeliest meaning is applied to all names at once without asking; correcting another name
    picks a meaning that fits both edits; the other meanings, with "only this file", are in a small menu. The default depends on all selected files: it fits as many as possible, never gives two the
    same name, and removes nothing from other names that wasn't removed in the edited one. To test on many sets of names before a screen is built.
  - Each input adds a step that works on the previous result; steps stay visible and can be changed. All new names are shown while editing, and files are renamed on Ctrl+S.
- **Calculations and tables** wherever somebody is, without a spreadsheet: the design and the order of work are in [calculations.md](calculations.md). Also graphs, geometry and algebra. Functions with empty places that are filled by clicking things
  are needed for automation in general.
- **Conversion is only reachable for one open picture.** Many at once is built below the UI ([converting.md](converting.md)) and nothing calls it.
- **Making pictures, GIFs and videos smaller or different,** "sota/best in class ux. like direct manip and the like. better than ezgif", and "everything they support" (ezgif.com, seen 2027-01-02; its video, audio
  and PDF menus weren't read completely). Waits for the image encoders and the UI design. Proposed: no separate tool. File size, dimensions and duration are changed where the window shows them, and the
  picture there is the result. Savings without loss are always made and never asked about. Only visible losses are a choice: fewer colors, fewer frames, smaller dimensions, more artifacts.
  - Picture: resize, crop, rotate, flip, color adjustments, filters, text, overlays, borders, censoring, removing a background or an object.
  - Time: trim, split, reorder, remove and repeat frames, duration of each frame, speed, reverse, loop count, crossfades.
  - Files: also JPEG XL, APNG, MNG, HEIC, camera raw, ICO and cursors, Lottie, Aseprite, sprite sheets, tracing to SVG, PDF pages, subtitles, stickers, QR codes, repairing GIFs, removing metadata.
- **Comparing pictures:** "various ways to compare before/after, slider, toggle, pixel deltas etc". Proposed: each way is a view of two or more pictures and doesn't know where they come from, so it also works for
  unsaved changes, two files and earlier versions. Today "Compare" doesn't take images.
- **Every major image format in a fresh download:** WebP and AVIF writing need libraries that each person builds.
- **The whole API on the command line:** "ideally we should expose our entire api via cli no?", "ideally we could autogenerate help, hopefully our cli isnt manual commands",
  "intuitive for llms". Today `pdog/startup/single_instance.lua` matches options by hand. Generate commands, help and errors from the descriptions in `web/resource_server.lua`; say what
  happened and which command does the other likely thing (`--new-window`). Missing: what an action applies to is decided in window code, and actions have no results.
- **Who calls:** "we cant travel up parent processes? obviously still can be manipulated but still". Show the process chain on first use; the person chooses how far the answer reaches; a
  broken chain is unknown.

## Notes

The design and the order of work are in [notes.md](notes.md); no UI is built. General things that came up with it:

- **Permissions belong to the place** ("if it's in x it has x permissions in x"), never combined; the owner sees where else a thing is and who can change it there, and the effect of putting it
  somewhere. In several places it's the same thing, or forked (separate, or following until changed). Drag keys ("ok possibly"): none moves, Alt shares, Ctrl copies, Ctrl+Alt copies and
  follows. The store must give access to a group without linked titles outside it.
- **Serving folders** ("static http server when btw"; the least it has to do: the user's ~/git/lua/cli/http_static.lua, and "copyparty as other floor", https://github.com/9001/copyparty). One feature: a
  folder from any storage, what each visitor may do with it, and the protocols it's served over. What a visitor may do is the object that the server is handed (read, only known addresses, only upload,
  change), not a check in the server. Built: everyone may read, over HTTP, from the command line (web.md, "Serving a folder").
  Later, from copyparty: accounts, links that expire, uploads that resume, folders as ZIP, WebDAV, SFTP and FTP, finding it in the local network, HTTPS of its own. Screens wait for the UI design.
- **Keeping something** ("save this webpage") means having the thing; each type implements what of it is kept (a recipe, a receipt); else a picture of the screen plus text.
- What other apps have open comes from one interface (browser extension, accessibility, open files, media players, window titles); none tried.

## Screenshots and capture

- **Screenshots "on every os":** only Wayland compositors with wlr-screencopy work today.
- **Replacing the user's own screenshot tool (qti), Flameshot and Lightshot:** "ideally our image editor should be at least as convenient/powerful as them". Compared in January 2027, by reading the code of pdog and
  qti and the other two's own pages. The same tools exist as in qti. Missing:
  - Convenience: a screenshot taken with the global shortcut opens as an ordinary window. In the others it covers the screens, each picture exactly where it was taken, so one drags over the thing itself.
    qti covers them only through rules in the user's Hyprland configuration, with fixed positions and sizes for their screens. pdog has to do it without any: pinned windows (`window.window_role`), one per screen,
    which also works when screens change. To try: dragging from one screen to another.
    Copy or Save then closes it. Lightshot also copies as soon as the pointer is released, if Ctrl was held before.
  - Tools: a marker, pixelating or covering up (pixelated text can sometimes be recovered, so the safe way comes first), a straight line without a tip, a font for text.
  - Before taking it: a delay, and only one screen or window.
  - On compositors other than those with wlr-screencopy, screenshots don't work at all.
- **A portal backend:** "possibly we wanna provide xdp also". Other programs would then get our file dialogs, for example.
- **Open immediately** ("the take a screenshot action is way too slow"): the window shows the screenshot before it's encoded ([capture.md](capture.md)). The rest of the time goes
  into creating the draft file, opening the window and starting the image decoder.
- **Copies with unsaved changes** ([program.md](program.md)): left: a file picked again in the clipboard history's own window is copied without them, and so is a file that is copied
  in a web page.
- Capture and portal work still open is in [capture.md](capture.md).

## Windows and desktop

- **Renaming a file turns its other views into plain ones:** with the metadata or the settings of a picture open, renaming the picture makes that window show the picture. Windows should keep their view.
- **Every browser that something is shared with gets the names of all presets,** also with a "View" link, and also of presets that it can't use. It should only get those that it can use.
- **A browser that can change the settings for everything can make a preset ineffective in advance:** it can put a preset that is turned off last in `layer_order`, so that other settings count more once somebody turns
  the preset on. The computer only refuses orders that change another setting's value now. From the code, not tried.
- **Settings for windows that aren't files or folders,** such as the list of running programs, have no view that shows the layers.
- **Blending in:** "by default we should blend in invisibly when possible, same applies with light vs dark mode". Order: app settings, portal, GTK settings, `kdeglobals`. Missing: GTK and KDE
  for light/dark and animations, a `reduced_animations` setting (`"system"`), fewer animations on Windows, desktop double-click time (fixed 400 ms), icon theme, accent color; fonts, cursor,
  scroll speed not looked at.
- **Windows in a state** (unfocused, over another window; built in part, [settings.md](settings.md)): "is it possible to make stacked windows non transparent", "not opaque just more opaque
  (configurable)", "also potentially configurable transparency or other effect(s) for unfocused windows", "also considering clipping windows below", "only if image counts as ui that would make
  things unreadable!", "every possible interpretation should be possible, and a lot of what we're implementing would be stepping stones to full generality". Not built: fading only under a view's
  text (`readable` of a View), window shapes, states for hover, hidden, other workspace, fullscreen, tiled or floating; transitions, tint, desaturation; states for search, menus and
  nested parts; KDE and GNOME never report "over"; another app's window moved on Hyprland or any move on sway is noticed late.
- **Waiting before what can't be taken back,** such as "undo send" (the user's idea, "maybe for e.g. destructive actions"): "Sending in 10 seconds", "with send now button in case laptop super
  out of battery". It doesn't replace the question before permanent deletion.
- A window resized by hand, then "Next item": whether the size was meant for the item or the window is unsolved; not supported for now (settled.md).
- **Every path part clickable** (from "From a file to its folder": "we should support EVERY natural way"; the user agreed to "clicking any path part
  anywhere"): the path at the window's name is clickable ([program.md](program.md), "Show in folder"). Paths shown elsewhere aren't: the "Copy path"
  tooltip, the metadata view, the second line of search results, dialogs. pdog in a web browser has no path at the name.
- **Where a command-opened window appears:** "why doesnt it open on the workspace the cursor is on/under the cursor". (See questions.md.)
- **A group of windows** that can be hidden and shown (today all or none). **Window arrangements:** saved, loaded, several, with metadata; snapping with "a way to specify what to snap to";
  one folder in several synchronized windows ("a thought experiment for now").
- **One process from login to logout,** started by the system in one of several ways; the Nix package exists, login start and a NixOS module don't.
- **Notifications of other programs** in the app: undecided (questions.md).
- **Default handler** for supported file kinds, after asking. **Presets** of the abilities an app is handed. **Shortcuts for the whole desktop** shouldn't be proposed with Ctrl ("ctrl for
  global binds is weird").
- **Comparing with a branch** in the file browser, not only the last commit: differing files with line counts, sortable and filterable, typed naturally; opening shows the changes.
- **OSD and widgets** as in the user's Quickshell setup: "no direct manip" was what's wrong there, and one can't make a clock by changing its fields.
- **Wallpapers** ("3d, arbitrary interactive shader (e.g. draggable panorama), image, video, flat wallpapers etc. zoom, rotate etc etc"), as in the user's Quickshell setup. Proposed: no wallpaper type, but
  any view in a window with the level "behind all" (`window.window_role`), with its own view state for each screen. Missing: an action for it; turning pictures and videos by any angle; an option that keeps
  the whole screen covered while moving, turning and zooming; interactive shaders; pausing what nobody can see.
- **Interactive shaders are "user code"**: the shader and what dragging, the wheel and time do to its inputs. A draggable panorama is an example that people can write themselves, as in the user's Quickshell
  setup (`widget/PanoramaViewer.qml`, `shader/hdri.frag`), not a viewer built into pdog. Needs a shader compiler, and a shader that never ends must not freeze the desktop (trial on `image-fields`).
- **3D models:** "light sources & stuff for 3d models and background colors". Today one directional and one ambient light. The file's own lights aren't drawn ([models.md](models.md)).
- **Dimming the other screens** around the one that is being looked at, as the user's Cinema does (`~/git/config-nixos/config/cinema`): in software, in steps, each screen also by itself, and turned on and off again
  with the same percentage. Clicks go through. Pinned windows on a chosen screen, transparency and click-through exist (`window.window_role`); the dimming and its commands don't. Desktops without a
  shortcut for a modifier with the wheel in their portal call the command from their configuration. A check for the UI design, after the clock and the crank: it should be possible as user code.
- **A key display for streaming,** "bonus points for password field detection across multiple ui frameworks incl. browsers and terminal"; show letters only where the field is known not to be
  a password.
- **Key sounds** as in Mechvibes, "we should recognize just like vsixs"; the page plays packs, and on Linux two services play them in all apps ([key_sounds.md](key_sounds.md)). Per-key
  sounds let listeners work out passwords; random sounds and a lock are options. Missing: Windows, ZIP packs for all apps, trying real devices, and a screen for it (the key display can use
  `input.key_and_button_press_source`). Shipping a pack or two (CC BY 4.0): "maybe yeah".
- **Multiple people at once** (others' pointers drawn as windows, multi-seat); a small menu carried by the pointer as a "temp clipboard".
- Other ideas: turned and scaled windows, momentum, "telemetry (esp. for things the app thinks are friction)", MIDI controllers and rigging (low priority).
- Bugs: "sometimes closing image window takes a while idk why" (may be fixed by freeing closed pictures). Not reproduced. From the request to close until the window is gone, in headless sway and Hyprland,
  the compositor’s close request mostly took under 60 ms and at most 135 ms: pictures up to 16000×12000 and 250 MB, animations, a folder of 40,000 files, 80 closes in a row, while loading and as the only
  window. Ctrl+W was slower: up to 80 ms in sway, and in Hyprland mostly 35–170 ms and at most 280 ms. A close that waited behind other work took up to 335 ms right after stepping through pictures,
  zooming or copying, and up to 210 ms with six animations open. Not measured: pictures with unsaved edits, slow or network drives, X11, Windows, the web page, and the time that a desktop’s closing
  animation adds. Whether freeing closed pictures fixed it isn’t known, because no older version was measured.

## Kinds of things and features

Ideas, mostly not orders; the user put what comes next from this "on hold, there's no rush so i might as well think carefully about it". All are kinds of things in one app.

- Mail, calendar, chat, contacts, photo library, music, anime, manga and other libraries, passwords, system settings, printing, games, todo lists, alarms, stopwatch, kanban boards.
- **Documentation and help** offline, for many languages and apps, and for our code with sorting, filtering and search. "help page(s) for ur entire os", "it's already enough just to unify help
  pages": man pages, `--help`, programs' help, linked to their thing ("x is a thing"; "one is unified 'well the docs for x is here' the other is in theory for e.g. converting into a graph of
  things, following links etc"). "ideally we'd have a way to acquire them ahead of time lest our beloathed flaky internet stem the ability to gain knowledge" (knowing installed versions;
  copies dated; sources such as Zeal, Kiwix, cht.sh's `--standalone-install`, the user's pointer, to `~/.cheat.sh/upstream`). After things and properties.
- **Getting what isn't here,** "automatic lsp acquisition? or does that belong as part of a broader thing", not only programs ("'get me this... *program*' specifically?"): fonts, dictionaries,
  models, schemas, extensions, from "dafont, google fonts", "github, huggingface, maybe gitlab, codeberg, sourcehut, s3/b2/r2 etc", SMB. Installing is separate ("if it has reason to be
  separate then it just is separate"). Callers say what, not where from; origin and license stay with it; ask before downloading unless a setting allows; projects can pin versions.
- **Settings of every program:** ~/git/rhizone/settings becomes part of the app, "folding their entire domain in": find, read, write, merge, version, sync, with a generated UI (ours too:
  "Settings…" opens our file as a tree). One interface for data and Lua descriptions; GSettings, JSON Schema, NixOS options first. Installing, updating, removing software is "yes, big gap".
- **The user's other projects in ~/git/rhizone** ("how much of rhizone could/should we fold in"; "obviously DIP not straight port"). Their code was read, not run (reports a1f1a7518b1b67a87, a21c97cfdfeeb8d9f,
  aabaa3543f992e4ed). Nothing is taken over whole: pdog's own interfaces come first. Worth rebuilding behind them:
  - settings: the merge with the last agreed state, layers, "unknown", reloading programs, generating descriptions. run-game: recognizing engines, runtimes, save formats, translation, in pdog itself and not by
    starting run-game. reincarnate: reading GameMaker files, later the translator ("why would reincarnate be external").
  - rescribe: PowerPoint, then RTF, LaTeX and others, with its sample files. unshape: color adjustments, removing objects, simplifying lines. normalize: finding duplicated code, syntax queries. tiltshift: a view
    for unknown files. interface: one id for a thing known to several services, picture operations whose loops always end. scribble: editing code as a structure. crescent (`master`): editing together, formulas.
    step-experiments: the grammar of names, stopping jobs. composer: ways to check the type checker. fractal and server-less: command line and MCP server from function descriptions.
- **Declared state** ([declared_state.md](declared_state.md)): the engine and configuration files are built, but nothing uses them yet. Missing: screens, creating the engine at startup, package
  managers and NixOS as targets, finding out which programs overwrite their file and whether they are running. Not tried with running programs. On file systems that can't exchange two names in one
  step, such as NFS, what another program writes right before the file is replaced is lost: the preview has to say so, as settled.md requires.
- **System tools** ("df -h, lsusb, du -sh, gparted, etc etc etc: any equivalent? otherwise we're strictly worse"). "Drives" shows free, used and total space, but only of drives, not of
  other file systems such as tmpfs or network folders. Folder sizes add up the files' own sizes, not the space taken on the drive, which differs with compression, shared data and hard links.
  Missing: both of these, and a list of connected devices (lsusb, lspci). Partitioning can be planned in code (`lua/disks/partitioning.lua`) but has no screen; it waits for the UI design and has
  to show what will happen before anything is written. Similar tools to compare with: lsblk, sensors, ss, smartctl.
  Compared on January 2, 2027 with the usual Linux command-line tools, by reading the code; nothing was run. Also missing:
  - **Built below the UI, nothing offers it:** Wi-Fi and other network connections (`lua/networks/`); shut down, restart, sleep (`lua/power/`); the system's logs, kernel messages included
    (`lua/logs/`); kernel parameters (`lua/settings/sysctl.lua`); Bluetooth devices (`lua/nearby_devices/`); screen brightness and arrangement (`lua/screens/`).
  - **Acting as administrator** (`sudo`): editing a system file, changing what another user owns or ending their program. Only drives and system services ask for a password, through polkit.
  - **Running a command:** no action opens a terminal with a shell, or runs a typed command. The terminal itself is built ([terminals.md](terminals.md)), with a daemon that keeps programs running
    when the app restarts, and tmux panes. The app uses it only for "Run…" on a script or program file, without the daemon.
  - **Users and groups:** adding and removing accounts, passwords, group membership, account locking and expiry, who is logged in, past logins.
  - **Permissions and ownership:** seeing or changing them, making a file executable, ACLs, file attributes such as "immutable", searching by owner or permissions.
  - **Files:** setting a file's modification time; making a hard link; checksums, and verifying a download against one; finding duplicate files; seeing the bytes of a file (a file of unknown
    type shows only its name) or the strings in it; splitting and joining; erasing so that it can't be recovered; recovering deleted files.
  - **Comparing and text:** two folders; two files that aren't text; applying a patch; removing duplicate lines, counting words and lines; following a file as it grows (`tail -f`).
  - **Drives:** checking and repairing a file system (`fsck`); formatting or renaming a volume; resizing or moving a partition (`lua/disks/partitioning.lua` keeps or deletes, so this isn't in the
    code either; it can format what it creates); writing an installer image to a USB stick; saving a drive to an image; changing an encrypted drive's passphrase, or encrypting one; swap;
    mounting at startup or with options; bad blocks; TRIM; LVM, RAID and Btrfs subvolumes. Swap and unformatted partitions aren't listed at all.
  - **The computer as a whole:** total processor and memory use, swap, load and uptime; processor, memory, mainboard and kernel version; which program has a file or drive open
    (`lsof`); a program's priority and processor cores; kernel modules and device drivers; computer name, clock and time zone.
- **A whole desktop:** "DE when? idk. i guess less 'DE' and more 'everything' (settings, desktop, start menu, etc", "possible should wait for the non-monolithic ui re design".
- **Managing a whole computer:** "why cant we edit and manage every os' settings/packages"; "if we dont do it who will". ~/git/rhizone/run-game is "super niche so fine to not move up".
- **Other people's computers:** "it stuff like managing installs on other people's computers (and recovery/robustness against bad upgrades)", family and companies. A bad upgrade rolls back by
  itself unless the new version proves itself in time. Open: data already converted.
- **A small boot system,** "huge impact", "pretty big", "but not necessarily high prio": "being able to, for any distro, add a boot entry with a minimal immutable ish version where
  `everything` can run to undo an update from inside the mini version". Uses nothing of the installed system; needs something to roll back to; in the way: encryption, Secure Boot, small boot
  partitions, no desktop for windows. Also helps with full disks, forgotten passwords, rescue.
- **`bin/pdog` deletes the program copies of other versions** from the cache when it starts. A start of another version at the same moment probably failed from that ("there's no file dirent.h to
  include"); the cause isn't confirmed.
- **Rolling back the app:** `bin/pdog` deletes older copies, so only git is left after a broken update.
- **Who gets which version:** "phased rollouts should just be compositions", "same with perhaps a/b testing, feature flags etc"; the parts are functions ("we can run arbitrary code so").
- **Separate instances that can be locked down:** "if you need private stuff for work just. make another instance", bonus "fully lock down work stuff like enterprise grade", "we want the
  groundwork to be there", every layer "composable + dip + optional". Store, settings, cache and abilities are set from outside (company, parent: "parental control"); inside they can only be
  reduced. Separate OS user or sandbox, own encryption key (one write path for store, blobs, caches, clipboard, temp files), ability list, egress log, always visible to the user.
- **Extension APIs,** "every extension api in the world", "unifying": one interface for tabs of Firefox, Chromium, VS Code and our windows, with "Firefox tabs sync, chromium, vscode etc state
  sync"; running their extensions is "TEMPTING".
- **Extensions of other programs:** "extension managers for various apps", "updating etc etc". Built for VS Code and GNOME Shell, with update checks ([extensions.md](extensions.md)); missing: trying it against a real GNOME Shell.
- **Clouds,** "just part of everything": Wrangler, AWS and Google Cloud APIs, workerd, LocalStack, `act`, Kitesurf; Deno's celld is merging into workerd.
- **Folders on SMB.** **Btrfs on Windows:** "filesystem 'drivers'", "we'd need to be able to install winbtrfs too". **Sync, S3, backup;** nearby sending (AirDrop-like).
- **Sync from anywhere to anywhere:** "any source/target, any direction, any method of reconciliation (for example)". Bookmarks are one kind of end ("explicit import", "or explicit sync i guess"; import is
  built, [bookmarks.md](bookmarks.md); `bookmark_source.lua` can't write or watch). For a browser end:
  - Firefox: `places.sqlite` (`moz_bookmarks` joined to `moz_places`; GUID roots; tags are folders). Read a private copy of the file and its WAL, as now: reading in place blocks checkpoints or
    misses the log. Chromium: one JSON file `Bookmarks` (`roots`, `guid`, `date_added` from 1601, checksums).
  - Writing and watching a running browser needs a WebExtension with the `bookmarks` permission (`create`, `update`, `move`, `remove`, events); no tags; extension `id` versus file `guid` differ
    in Chromium. Much of this is from memory, not checked. Neither BiDi nor CDP ("worst case cdp or something") has bookmarks; they could only install the extension, into a browser started with remote debugging on.
- **Data from services:** browser, YouTube and Spotify history as more than a "big list"; the goals of ~/git/pad.
- **Wanted in the network tools:** `dig`, `netcat`, IRC, HTTP requests, OpenAPI and GraphQL services: partly there below, nothing offers them; missing DNS record types (~/git/lua `lib/dns`) and
  UDP.
- **Models that run here** (llama.cpp, whisper.cpp, vision.cpp, Hugging Face downloads): the same code, own processes, an interface per task, none for "AI".
- **An LLM app** not bound to one program: "VERY difficult to design"; of SillyTavern only reading its files.
- **"profiler traces for various formats"**, "browsers, qml, gdb, tools people actually use, etc" (gdb meaning C: perf, Callgrind, heaptrack; Chrome traces, `.cpuprofile`, Firefox Profiler,
  `qmlprofiler`, pprof).
- **Systems:** package managers, nested VMs, a distribution of our own.
- **An editor of our own** with language support "eventually", Vim or Emacs keys "maybe", a color shown as transparent. **Terminal programs managed and wrapped** ("would/could we be managing
  and wrapping tuis").
- **Files of proprietary programs,** converted by those programs where present.
- **Better than VS Code:** "low prio". Same tasks in both; what's worse is a defect.
- Token counts with several tokenizers ("low prio"), "card's fields for now mostly".
- Not understood yet: "auth both clientside and serverside", "xyz usage, management etc".
- **tldraw files** ([boards.md](boards.md)): creating, renaming and deleting pages; saying before saving that a file of tldraw 1 gets the current format, which tldraw 1 can't open; frames that cut off their contents;
  previews in the page's folder list, which show the JSON of all board files. Not tried: Firefox, editing text in the page, copying between boards, files saved by other people.
- **Files of game engines** (`lua/game_engine_files/`, built): view and edit saves, translate texts (none of this is in the app; `.rpa` archives open as folders). Only GameMaker's was tried with real games: their files are
  read and written again, but no game was run with a changed file, and none of them had Flash or vector sprites. Least certain is RPG Maker MZ, whose format was written from memory. Not built:
  Ren'Py archives from before 2009 (RPA 1.0).

## Coding agent sessions

"i want my own remote control", "it shouldnt be terminal on phone". `lua/agent_sessions/` runs them in a process that stays ([agent-sessions.md](agent-sessions.md); "ideally i'd want the session
to survive everything restarts", "its more about api stability"). Missing: a view, starting the process from the app, trying ACP agents, showing background tasks. A message can't reach a
subagent over JSON (Claude Code 2.1.355). Phone: "same thing as pc ideally", "full restore of last state", "the list by default", may be allowed everything. "wasnt it supposed to be a thin
client?": what is open is kept on the computer and can be listed and brought back ("'sessions'/'tabs' that i can manage/bring back"); the phone caches what it saw.

## Web page and other devices

- **Without a connection** ("not high prio", "bonus points if a bunch of stuff works/can work clientside"): service worker (needs HTTPS) and IndexedDB; unsent input marked; ask for persistent
  storage.
- **The app in a browser without a computer** ("i like the concept but how"), not a demo: run `web/resource_server.lua` in the page, OPFS or picked folders, Web Audio, media capture, WebGPU,
  libraries as WebAssembly. In the way: much code blocks. After `Computer` is split.
- **On a phone alone** with the computer off: Termux ("no and termux").
- **Missing in the page** compared with windows: setting shortcuts, Compare, "Run…", script checks and language help (needs a decision on running this computer's checkers on a device's text),
  back navigation (folders open new windows), "Open as…", conditions as pills, sound views and process and service lists (sharing only covers one folder), history view, trash view, repository
  signs, painting checkboxes, model-file and program info, data and image metadata, audio levels and visualizations, cards from PNG, extracting and packing archives, several window states.
- Text fields in the page are still JavaScript, about 2,000 lines.
- **Text behind a dialog shows through it,** so the dialog's own text is hard to read where nothing blurs what is behind: seen with the confirmations of installing and updating extensions, on headless Sway.
- **Searching for "extension updates" doesn't find the setting** `extensions.check_for_extension_updates_daily`. "Settings…" opens at the appearance section, and the setting has to be found in the file.

## Platforms

- **An Arcan** window implementation beside Wayland, X11 and Windows (only read about).
- **X11:** not tried with window managers other than Mutter, an Xorg server with real screens, or touch. Missing: window icons, global shortcuts without the portal (`XGrabKey`).
- **Resizing a window very fast on Sway** sometimes leaves it at the wrong size: 11 of 40 rounds with virtual input, drawing on the CPU. The cause isn't known.
- **macOS and native UI** (GTK, Qt) later.
- **Never run or tried:** much of Windows since the Lua build scripts and interface work; ffmpeg, `write`, grammar, aarch64 and glibc builds; SQLite aarch64; anything needing D-Bus since the
  platform types; KDE and GNOME behavior (hiding windows, window stacking); Drives against real disks; a real encrypted volume.
- **Bindings** can't pass memory that C allocated back to C (to a function that takes it over or reallocates it, such as `getline`), or take a pointer that C sets to NULL at the end
  (`strsep`) or that writes where it moves (`iconv`'s output). No library's claims use `moves_pointer_forward` yet, or free a returned text.
- Windows: `event_loop.lua` scans every watch and timer on each wait (use `scheduled_calls.lua`); nothing replaces folders that can't be written; no `disks.disk` implementation.
- **"Hide all windows" doesn't work on niri and river**, which say "not supported on this desktop": niri has no way to minimize or hide a window
  (it ignores the request), and river leaves hiding to its window manager (river-classic has no request for it at all).
- **"Hide all windows" on Windows** is written (`windows/window_hiding.lua`) but not connected: `win.dll` has to be rebuilt first
  ([windows.md](windows.md)). Tried in Wine with a DLL built for the test, never on Windows.
- **"Hide all windows" on COSMIC** was never tried on COSMIC, only against the tests' own compositor.
- **"Show all windows" when no window is hidden anymore:** after every hidden window was shown one at a time, by opening what it shows, the action still
  reads "Show all windows", and the next Ctrl+Alt+H does nothing visible. It should hide the windows. Seen on Hyprland.
- **"Show all windows" on KDE and GNOME** also brings back a window that was shown by opening what it shows and that the user then minimized. From
  the code, not tried.
- **Windows: a `.txt` file and "History" don't open**: opening a `.txt` file given on the command line, and choosing "History" in search, both
  say "unsupported file type". Seen in Wine, not tried on Windows.

## Download, readme and website

- **A download for non-programmers:** none; the Windows zip (`lua/windows/packaged/package.lua`) isn't published. A repository ZIP starts on Windows 11 (unsigned warning) and on Linux only with
  executable bits kept; without them, it has to be started with `sh bin/pdog` the first time, which sets them.
- **The readme** for `mythomania/pandoras-glass`; draft on branch `readme` ("not shit as a starting point but not what i want", "wrong register", "its empty and not full of the right content").
  "this readme is targeted towards users. we can show some neat features/trivia for programmers but they're not the primary audience". On top: icon, "pandora's glass" in lowercase, "- unlock
  your computer -"; "i dont want it to sound like aislop". A list of features "misrepresents it", "no number of examples can depict that accurately". Limitations are "poisoning": "for linux and
  windows", "needs wayland for now". Shortcuts and settings path are "worrying", `git clone` "too difficult", license a "nothingburger", the made-up garden screenshot "ew?". "readme is ux
  design".
- **A website,** "which we do want": "full product website", "our static site for the public"; "doesnt need to be up" yet. Own repository. "idk if our docs are what we wanna release on our site. any user facing docs should be in the desktop app anyway": `docs` is not for the site, and the site gets no docs of its own. Reference "(mostly)" from doc comments,
  "only in the app for now. if we need online docs then weve failed". "we should ideally get the architecture right. afterwards, the content is easy": a guide to a page is like PNG to WebP ("yes"); "a monolithic function is
  objectively wrong", "hardcoding is fundamentally wrong", "anything we come up with should ideally be fully general". Documents to HTML is done: `documents.html` and
  `ui.formatted_text_markup`, with the converters chosen in `lua/pdog/startup/`. Next:
  links to things, joined doc comments. A website is a program that combines functions of the library ([converting.md](converting.md), "Converting many files into a folder"); that of the public website is in the repository `pandoras-glass-website`, without documents or a design yet.
  - The home page, nothing designed: people "should understand the entire app or something. what makes this different than any other software (if it even is different)". "pdog the app and pdog the
    mindset aren't the same thing"; the mindset: "zero friction. computer as will". "'saying' is a terrible way to achieve this", and showing one chosen task is "overfitting".
  - "pdog web, if/when it exists... it's not the homepage": it "*can* be the root page but that doesnt make it the homepage".
- **What the website talk said the app is** (December 31): "unlock your computer", "pdog is just a library", "the entire thing is library", "the goal of this is *everything*". People can't:
  "how do you convert an image", "how do you make a quick note that's less... neolithic than a sticky note and doesnt get lost", "how do i restore my windows/group and hide/unhide them", "how do
  i browse my folder history", "how do i undo/manage deleted files and other actions without losing track of all of them in trash", "how do i undo a saved edited image".
- The first screen is a search field with actions; nothing shows that parts can be combined.

## Performance

- **LuaJIT** ("minor perf improvements"), patches on the pinned version in `built_from_source/luajit.lua`, one each, source still runs on stock; after updates compare with unchanged LuaJIT on
  random programs. Unboxed 64-bit integers in tables and out of traces.
- **Vectors:** "vector assembler + dsl probably in lua so we don't have to fork luajit" (later than the December 29 plan of compiler vectors), "for all vector ops obviously we'd need vanilla as
  fallback": describe each operation once, generate plain Lua and vector versions with equal results, choose at startup. For image encoding, resizing, checksums, and drawing on the CPU (soft
  picture at 1080p: 4.9 ms in Lua without vectors, gcc 0.97 SSE2, 0.32 AVX2). Mike Pall's plan: <http://lua-users.org/lists/lua-l/2012-02/msg00207.html>.
  `lua/vector_operations/` has the first part: operations on rows of 32-bit pixels, with SSE2 on x86-64, used for drawing pictures with transparent parts on the processor. Not built:
  other drawing on the processor (groups with opacity, coverage of one color, filters, distortion), operations with several inputs per pixel or other element types, AVX2, NEON, and a
  compiler in worker and sandboxed processes.
- **pdog doesn't run where the system refuses executable memory to the whole process** (Linux: `PR_SET_MDWE`), seen in January 2027, also before vector operations existed. With
  the compiler of LuaJIT on, LuaJIT ends the process ("runtime code generation failed, restricted kernel?"). Started with `-joff`, which the processes that pdog starts don't get,
  the process for disk access ends, and pdog crashes with a core dump before it shows the picture that it was started with. Vector operations themselves use plain Lua when
  they're refused memory.
- **Keys, clicks and redraws wait while previews are made, for over a minute if the processor is busy** (January 2027, scrolling through a folder of 1,500 pictures with a key press every 50–100 ms,
  pdog on four cores). With twelve other busy programs on these cores, `Window:poll` (`lua/wayland/window.lua`), called to wait 0 ms, returned after 71 s with 1,228 events, and before the
  memory changes after 63 s with 1,155. With nothing else running it took at most 0.19 s (0.23 s before). Probable cause, from reading the code and not tried: `Window:process_pending_events`
  repeats while events arrive, and each repetition also runs scheduled work, such as making previews. If that takes longer than the time until the next event, the loop doesn't end. Proposed: end it
  once scheduled work has run.
- **Memory that pdog can't return to the system:** LuaJIT's allocator only returns a region when nothing in it is in use, so a few small objects that stay keep a large region. After scrolling through
  1,500 previews three times and closing the folder, pdog and its processes use 322 MB. LuaJIT's allocator in the main process has 265 MB of it, with 51 MB in use. After previews, 50 large pictures and
  a film it's 478 MB, with 109 of 396 MB in use. It's used again and doesn't grow with each round: 247–255 MB after opening and closing 21 kinds of files 2 to 10 times. Collecting garbage more often
  lowers it, but costs processor time. Options: store pixels outside of LuaJIT's heap, where freeing them returns them, or change LuaJIT's allocator. `lua/pdog_tests/memory_usage/measure.lua` measures it.
- Automatic vectorization isn't planned ("Umm, err ... that's really tough", Pall).
- Candidate, not asked for: compile `FNEW` for closures whose upvalues don't change (80 ns each today).

## Smaller items and known gaps

- Limits of stored values of an earlier type ([stored_values.md](stored_values.md)), accepted for now:
  - A value that can't be converted stays unindexed, and the list reports itself complete. A filtered list doesn't say that such values are missing from it:
    they meet no condition on the new type's new fields. In a sorted list they're where values without these fields are.
  - While a million values are converted, single calls in the window's process take up to 147 ms, waiting for the disk that the worker process writes to.
- Defects found on January 2, 2027, by reading the code:
  - A board that is being edited takes a folder dragged out of a path, but no dropped files: one from a folder's list opens in its own window, and one dragged by its window's name does nothing.
  - A press beside the search window leaves it open on GNOME if it is on the empty desktop, or if the focus follows the mouse there. On Windows with "Activate a window by
    hovering", resting the pointer on another window closes it. Why, and what each would take: docs/screens.md, "Presses outside of a window". Not tried: KWin, niri, COSMIC,
    GNOME, Windows itself, X11 with a window manager, touch, and on a real Hyprland a popup with a grab over the search window, which opens none.
- Dropping where there's no folder should make an unsaved, open file in a folder the app picks; a dropped image address shows the image if the web rules allow, else offers to load.
- Trials are driven by screenshots; the UI work may give them text to read.
- `bin/luajit` and `bin/pdog` as shell generated from Lua: obstacles open.
- "Who uses this" and "what else changed" lookups worked; asking for a place with everything linked to it didn't (45%).
- `data/x11-locale/` differs in bytes, not content, when regenerated. Six generated page files differed from their generator; nothing checks that.
- Tests out: Unicode's test files, keymaps against libxkbcommon, programs the shell lacks. Page layout differs from Chromium in 47 of 150 random pages.
- `pdog_tests/by_hand/running_test.lua` can leave busy loops running; they must end with the test. `terminals: interrupts_here` fails about 1 in 8 under load.
- The disk-division warning names empty volumes whose format isn't recognized.
- **Explicit synchronization** (`linux-drm-syncobj`) to hand over pictures 3-5 ms earlier: undecided, untried; the earlier sync-file version showed stale pictures on sway with OpenGL.
- Archives: PDFs and database tables inside show only their name (readers take a path).
- Archives: “Find and replace in files…” doesn’t search inside them. At an archive’s top folder it shows “No matches · skipped: 1 not readable” (seen with `.tar` and
  `.rpa`); in a folder inside one nothing happens (seen with `.tar`).
- `.vroid` files aren't shown (undocumented format; a real file would settle the proposed preview entry in `image/flattened.lua`).
- VRM avatars don't move in web pages (nor in previews and tiles). For web pages: the page compiler rejects `model_3d.avatar_motion`,
  `model_3d.mesh_deformation` and `model_3d.scene` (table writes it can't prove are inside a list, `math.deg`, `math.rad`, `math.ldexp`,
  `%.6f`), and the scene, the behavior and the moved vertices have to be sent to the page.
- Large VRM avatars move at a low frame rate, because their vertices are moved on the CPU: about 5 frames a second with 300,000 vertices, and the
  view follows a drag that much later ([models.md](models.md)). Moving them on the graphics card should fix this. Turning an avatar by dragging
  is untried; by key it works.
- Trash: notes without items, `directorysizes`, searching the trash, and Windows aren't handled.
- Conditions for loading from the web: "eventually arbitrary conditions right? host, host+path, https only, all (i personally would be fine with enabling all) etc. optionally blocklists for e.g. tracking pixels too :0", "eventually the same language as everything else". Blocklists aren't read yet; folder trust for language servers such as rust-analyzer isn't built (documents.md).
- The desktop gets cover art over MPRIS only from inside the media file. A picture beside it, such as a folder's `cover.jpg` or `folder.jpg`, isn't looked for anywhere in pdog (media.md).
- Lists: no search source for services, and no notice for a new row that a filter hides (lists.md).
- **Documents don't say what of them isn't shown.** The readers report it for every format, docx included, but no view shows it, which settled.md requires ("Graceful degradation"). Needs the place for a
  window's notices from the UI design. Also: lists numbered with letters or Roman numerals show ordinary numbers in RTF, reStructuredText and AsciiDoc, and a file of several megabytes in one line blocks
  the window for up to 0.7 s.
- Not asked for: a place in the info panel for a window's notices and their details (which textures, which items); a help page or expandable part for the sharing window's five paragraphs; a
  progress bar and Cancel button for uploads in the page; a countdown on the one-time browser link.
- History has no times for typing from before the last start.
- Sound connections with chat programs, from public reports, never tried with a real client. The official Discord client records shared audio with one PulseAudio-protocol stream per playing program
  (`application.name` "discord_capture", `media.name` "game capture"; voice input is "WEBRTC VoiceEngine" / "recStream"), so it misses programs that use PipeWire directly; unknown whether it
  recreates captures and drops a connection, or noise-suppresses them. Vesktop (venmic) creates "vencord-sink" (muted until Vesktop unmutes it) and a virtual microphone
  "vencord-screen-share", which it records from, and leaves others' connections alone.
