# What this is, and what is settled

Read this before anything else. Quotes are the user's own words. Everything else was concluded from them by an LLM and may be wrong; where it
contradicts a quote, the quote wins. "Our choice" marks what the user left to the LLMs working here.

This file says what holds now. When something settled changes, change the line that says it. Nothing is added as a record of what was said or
when: git has the earlier versions. What is wanted or decided but not built is in [backlog.md](backlog.md), what waits for an answer in
[questions.md](questions.md), and how one part works in the document about that part.

## What it is

- "i want an everything app". What is wrong with computers: "lack of automation. lack of direct manipulation. lack of history. lack
  of uniform logging. etc etc". And: "apps ARE the issue", "everything is all over the place".
- "everything app as in the os without apps". "the issue is the boundaries", and "'no boundaries' means 'infinite composition' means 'the api is the fundamental'".
  "Everything" is never reached: "it'll never be there...".
- Who it's for: "we are a user facing tool first and foremost".
- What it does to all the software out there, in one word: "unifies." It covers what KDE covers: "at least as broad as kde". What it is up
  against: "we *need* to compete with something that picked a direction and spent years refining it, and come out immeasurably better".
  "in general it must be strictly better than all software out there".
- "not everything is a file"; "what people do on a computer is... *doing*". What doing should be like: "i'd have an thing i want to do. and i could
  just assemble the pieces which would be right there. and then it gets done".
- A person has to be able to make and change what is on the screen and what is behind it, as easily as they understand a button. Today, "even if
  they understood, they *can't*". Dragging is one way to: "how do you make a new button": "drag and drop".
- "why can't every verb be surfaced if the entire codebase is *there*". A verb belongs with "*whatever the user thinks about when they think
  about it*".
- "one goal of this repo is virality/100% spread everywhere". Our own code is under the ISC license (`LICENSE`), which lets anybody use, change and sell it.
  What we ship from others keeps its own license (`licenses/`).
- There is one program: "nothing was supposed to be its own program". No kind of thing gets its own window class, launcher, storage or settings.
  A document viewer or a terminal is a component that can go anywhere. Mail, music or a calendar are kinds of things in it, not apps.
- The checker, the tools and the tests are in it as well: "the app *is* everything, any scripts outside of it is a clear violation". Only what starts
  it stays outside.
- No example programs, no features built around made-up content: "why have we been overfitting on demos".
- "design is meaningless if it's just substrate". Don't build infrastructure before a real feature needs it.
- Breadth first, "in the sense of usefulness": "'what is/are the most useful tasks that we still can't do'".
- Fun isn't an extra: "it's pretty important for achieving everything no? we need to try to figure out if there's a way to avoid baking in
  assumptions while designing". Computers today are "so fucking plain".
- An LLM "doesnt belong here", except as one service behind an interface.

## Everything is an API

- "everything is just api", "everything is just ocaps". On what computers lack: "lack of automation / just api", "lack of direct
  manipulation / just api", "lack of history / just dip", "lack of uniform logging / just wrapping".
- Before adding a new mechanism, check whether an ordinary function or an existing standard already covers it: "if we should already support http
  api wtf do we need to do specially".
- Windows, web pages, the command line, HTTP and MCP are all frontends to the same functions. The user has built this twice, in
  ~/git/rhizone/server-less and ~/git/rhizone/fractal. Start from those.
- One general rule instead of a list of cases. Special-casing each type drew "oh my fucking god monkeypatches".
- Another device gets a "thin client", "not fucking vnc": the UI runs in the page and responds immediately, while data and work stay on the
  computer. "reloading refetching everything is bad": keep what was loaded and fetch only changes. What a browser can draw, such as a model, it
  draws itself.
- How a device reaches the computer is configuration, not design: "everything has to work no?".
- "high quality html/js output": semantic HTML, and JavaScript that reads as if written by hand. Play "to the browsers' strengths": long lists, for
  example, are left to it.
- Use machine-readable descriptions instead of handwritten bindings: "dbus, openapi, mcp, symbols, manpages, --help, document format/protocol
  formal specs, rfcs, etc etc".

## Interfaces

- "the goal here is the DIP": the caller and the implementation both depend on the interface, not on each other. It does not mean "this
  code says what it needs, and anything that fits can be handed in" ("thats not what dip is").
- An interface is a table with functions, never a bare function. Where a parameter takes one, its type is "just something satisfying the interface".
- An interface is code, and a field of it "has to be a thing": "for *our* usecases both interfaces and their fields need runtime 'things' to hang
  their metadata on". Types don't have to exist at runtime.
- One thing becomes another by a function: "square to shape is just `T => U`". A list of such functions exists anyway, "to have defaults at all".
- "function names should be verbs", and names "should ideally be fully self-descriptive".
- "we should never ever have overlap in our own interfaces, and this needs to be enforced". The same member with the same meaning in two of them is a
  "DIP smell". Something that is two interfaces with the same member is "a nonsense type [unless it typechecks as both]".
- "type names should be globally unique too", and members in plain records as well as in interfaces: "x, y fine, w, h not". A field can be in several
  types, "but it needs to be explicitly the same field (somehow)". These are our conventions and not rules of the type checker: "adding all these
  hyper strict specialcases to the checker proper idk about".
- What a container holds is an element: `rename_element`. The browser's `Element` is `dom_element` in our code: "if the name may ever clash it's
  probably not too pedantic".
- Behavior that depends on an object's source is a method on the object: "game.launch()". Its internals stay in the closure, so callers don't
  pass IDs or addresses around. Not every operation belongs on the object, though: "not necessarily?", "its just dip".
- No empty abstractions. "A number that changes over time" was "slop"; for "Action": "is it a useful abstraction".
- "obviously we'd have to be a superset of unshape, pandoc, settings, run-game, steam, ffmpeg, magick etc". Don't limit an interface to what
  the weakest implementation supports. Features only some support are Optional (interfaces.md).
- Don't derive an interface from a button ("a button just calls functions") or from a single program's features.
- Existing programs are implementations, and the user can choose which one is used. "never exposing raw programs". "swapped out" doesn't mean "delete
  imagemagick". No package manager or system is special: "we wouldnt specialcase nix".
- Any kind of field can be an image: "you mean images are fields??". A photo, an SVG and a shader are shown by one viewer, which knows none of them. The
  other views need interfaces like that too.
- A function returns its answer and can pause until it's there. Callbacks for that are "excuses for poor api". Our choice: nothing in the code
  marks a function that can pause, and the editor shows it. How something says that it failed is open (backlog.md); a reason as text is "awful
  horrible".

## Things

- "folders are containers, paths are optional properties". What is wrong with the file tree: "how do you find things". A file can be found by any of
  its metadata.
- "arbitrary metadata means arbitrary metadata", but typed, "not least for perf", and "anyone can theoretically arbitrarily make new kinds". Tags and
  bookmarks are a subset of it. It can be about a part of something: "a manga image where i tag individual characters, ocr the dialogue".
- Where a thing is "shouldn't be a property of the file/window". Extended attributes are "the wrong place" to keep metadata in.
- "raw bytes cant be identity either", and a path isn't enough, though "file paths survive a save". A thing gets its identity from outside, by being
  held, pointed at or meant ("can't immediately disagree with that at least"). "its impossible to have 1000% reliable identity for external data".
  - Our choice for what is stored: an id, which is always for something of ours and claims nothing about the outside. What it is out there is known
    *about* it: what was last seen (whatever a thing of that kind can be recognized by), when, and whether the match is certain, a guess, or what the
    person said. A guess stays marked as one, and isn't enough for overwriting or deleting.
  - A function has an identity too, and its name isn't it. As long as our code is text files, it's recognized like other outside things: by its file,
    its name, its type and its content without the name. That old versions can be gone is "not our problem".
- Files can contain files: "tar, tar.gz, zip, rar, 7z, asar, zstd, jar, exe". An archive is a way of viewing a file, not a separate type.
- "web email is still email, web messaging is still messaging", and "the web isn't just [web thing 1] [web thing 2]".
- There is one kind of search. Of "by text or by properties", the user said "wtf do you mean two". Text is a property too, and a query can leave out
  which property it applies to.
- Conditions are the same everywhere, in search, filters, rules and automation: "the same language as everything else". What needs "arbitrary precision or
  logic" becomes code.
- "history is just a graph of values", and "trivial if mutations are tracked forward", as in video: what changed is stored, not the call that did it,
  with a full copy now and then beside it ("periodic keyframe, exponential discard or whatever"), which is only a shortcut. Undo goes to an earlier
  value, so no function has to know its own way back. How history is stored isn't the history's business.
- Undo "depends on ***INTENT***". History "should be free just not mandatory", and nothing else may depend on it: "what if history is corrupted".
- "for full automation we need support for *every function* as data": which function, and what it's called with. There is no list of the kinds of
  steps, as that would have to contain every function.
- "saving in general should be composable": where to, how often, what is kept.
- Pasting works without a target, "nowhere in general", and doesn't need an app for it.

## UI

- "there is no correct ui", "direct manip applies to the ui itself too", "why would anything have one form". "every possible interpretation should be
  possible". Conventional UI has to stay possible too.
- "'direct manip' does not mean 'drag and drop and call it a day'".
- "we should support EVERY natural way" of doing something: what somebody would try first should work, and a new way is added to the others instead of
  replacing them.
- Look and feel is decided with the user, using something they can try: "not ur place to design". Where an established pattern exists (ARIA, platform
  guidelines), use it.
- Nothing about it is hardcoded, which today's UI doesn't meet yet ([changeable_ui.md](changeable_ui.md)): actions, key bindings and menus follow ~/git/interact. Whatever can be replaced (a view, a sort order, a file
  association, a font) is a function, and its default can be changed in general, per type, per item or per place. "ideally everything eventually fully
  configurable but no hacky ad hoc config". Where a question sounds like one or the other: "the question is seldom a or b no?".
- Where two readings of a gesture are possible, "it should depend on what users are actually doing".
- "ms office toolbars SUCK no?". Marking menus are "convenient but not necessarily as the only option", as they're hard to discover: what they have
  also has a visible button. Signs for what everyone knows, with the name on hover, and words for the rest. The menu with all actions is "100% not ideal
  at all".
- Searching the current view (Ctrl+F) is part of the UI framework and has to work everywhere.
- Undo: "ideally should be obvious what is being undone".
- What a person wouldn't get back easily is drawn as dangerous, "Move to trash" included: "for normal people its basically delete right?". Asking first
  is separate from that.

### Texts

- Standard, short wording, as in the GNOME and Apple guidelines: [texts.md](texts.md). A label says what the action does, and to what. Roundabout
  explanations drew "this ui prose idk about", "unnecessarily wordy" and "wtf is this slop".
- One tone, the same everywhere: "if we have a tone we'd need to be consistant. and neutral is safe".
- Names of settings: "our two priorities are avoiding ambiguity, and consistency".

### Opening and windows

- There can be many windows, and each can show anything. Things can open in windows of their own or inside one: "should both be supported". The same goes for
  tabs, the app's and the compositor's: "both should be supported no?". The same file can be open in several.
- Going into a folder, or something gone through like one, stays in the same tab. A file gets a window of its own. A new tab by mouse is
  "whatever's intuitive": Ctrl+click where it doesn't already select, or a middle click.
- A tab is "1 tab = 1 mental context/multiple 'windows' in one 'window'".
- "Next" and "previous" belong to the place that a thing was opened from, whatever kind of place that is, and not to the thing or its folder. The window takes
  the size that the next item would have if it was opened by itself, and doesn't move. After a click on "next", an extra button stands under the
  pointer until the pointer leaves it.
- "i want to quit the app and have it bring back all the windows next time", half-typed text included.
- "we shouldnt really have a desktop at all i think": what is pasted or dropped where no window is becomes a window.
- The launcher finds things and actions. Installed applications are "probably an escape hatch".

### Viewing and editing

- "nothing editable by default". Editing is one toggle, begun on purpose.
- "preserved history doesnt mean write everything all the time". Files are only written when the user saves.
- Every view zooms, pans and selects the way its established counterpart does; what is selected and what isn't has to be visible.
- Data files (JSON, YAML, TOML) open as a tree, formatted text such as Markdown as it's meant to look. The default view is a function of the file,
  including its size.

### Look

- "my standard setup is fully transparent": opacity goes down to 0, with no minimum. Clicks go through what is transparent, and this can be turned off
  for any format. Images have no background of their own.
- Effects are lists of parts with settings, not switches: "its not like theres a single blur algorithm (nor setting) right?".
- Fonts start as the system's, with its fallback order.

## Safety and privacy

- "taking away ambient authority, my beloved". Code only gets the capabilities it's given, already restricted. The person's choosing of something is
  what grants it, with "presets" so that not each one is handed over by hand.
- "only one file ever is allowed io/os/ffi". An ability is handed in, never granted by a list of files: "??????? ocaps".
- The architecture is "DI + DIP + ocaps". Constructors are ordinary functions, and the composition root wraps them from outside: "this DOES NOT mean
  wrapping every *constructor definition*".
- Nobody gets "raw require". It stays, as it's "the standard way", but only finds interfaces and helper modules. Only the composition root can load
  implementations. "no ocaps smuggling": files can't exchange anything through a module that they both load.
- "make wrong stuff impossible to the fullest extent possible": no way around the type checker, and no `any`.
- The log stores values, not text ("is logging text..."). Reading it grants the capabilities in it: "that's just ocaps". Private content is left out
  unless requested.
- "if the user is allowed to see it/can see it it's not very private anymore right": a device may keep anything it's allowed to display. If it
  shouldn't have something, don't send it. Passwords are the exception; they're never displayed or cached.
- Nothing is loaded from the web by itself unless a rule allows it: "a global whitelist + per file, folder etc", with "arbitrary conditions" and
  "blocklists for e.g. tracking pixels too" ([web_access.md](web_access.md)). An image address that is dropped on the app follows the same rules.
- What other programs keep about the person, such as a browser's bookmarks, is only taken in when they ask: "explicit import", or sync that they set
  up. Becoming the default program for a file type "needs asking the user".

## Performance and hardware

- "what i think is subpar perf at all feels kinda unacceptable... like if we are basically intentionally slower than we could be then why".
- "asymptotics. 'just' go through a list", "sounds like bad asymptotics :/". "if your asymptotics are bad someone WILL run into the
  pathological case, full stop". Never assume how many items there will be: for "a few dozen" rules the user
  said "you mean a few hundred thousand". The cost of a frequent operation may depend on the size of its result, not on the total amount of data. This is
  about complexity, which is visible in the code, and doesn't ask for made-up datasets. Known problems are in finding.md.
- "ideally we work on any hardware someone could grab a hold of this thing". Don't rely on a GPU, a recent CPU or a lot of memory. Drawing by
  hardware and by software are both supported.

## Platforms

- "ideally we must run seamlessly on gnome too", "this all has to work on windows too", "keep in mind every linux + windows + macos method". No platform is
  the default with the others as exceptions: what only one has is in implementations, and no interface assumes it. macOS and native UI come
  later: "priority to have stuff working first".
- "we should support this for all versions of hyprland, + the new wayland version right". What current Debian stable and Ubuntu LTS have is the minimum that
  has to work, not a cutoff. Workarounds stay when a newer protocol replaces them.
- "the shell script shouldn't assume anything is installed".
- X11 has to work as well: having none is "very worrying". So does Arcan, natively: running there through its Wayland bridge is "such a copout".
- A web browser is a system like the others, made of web APIs ("it's DIP", "web apis").
- "it makes no sense for Computer to be monolithic" (`lua/computer/platform_interface.lua`).
- **Graceful degradation** (agreed): if something is missing, such as a library, a program, a graphics card or a system feature, only what needs it stops working, and the app says what is missing
  and why. If something only gets slower, it just keeps working. Safety and people's data never degrade: without a sandbox, a file from a stranger isn't read unprotected, and nothing is saved with
  parts missing without saying so.

## Code

- Everything is Lua, type-checked, also the checker itself: "wtf do u think is the point of the checker otherwise". JavaScript is generated from it.
- `error` is forbidden. What a function needs and how it can fail are its "parameters, return type". No circular requires: "i despise circular imports".
- **One way to do things:** "forbidding inconsistency in general", from names to `local function` or another way. Which way is a setting: "hard coding
  is forbidden", "we should enforce consistency by default :) we just shouldn't care whose consistency". With no majority to go by, a person is
  asked, and what can't be rewritten safely is reported, not rewritten.
- "our checks cant be ad-hoc manually written nor can they slow down the checker/linter".
- **Names** are built from "defined vocab only and checked against signature". A name is "just an ast", and "our names should be forbidden to be wrong".
- **Annotations:** "maximal intent with minimal marginal annotations, but mandatory annotations (etc) where intent would otherwise be missing". What the
  checker infers is written into the source: "write it in".
- **Formatting** is "configurable/composable". Style is conditions put together, not a base with exceptions. It and writing annotations are "enabled by default".
- Metadata about our code is ordinary code, typed, and "should be an implementation detail". People can define their own.
- **Whose conventions they are:** ours are "very clearly demarcated as ours even in the codebase" and in no "weird sidecar folder". "other people's lua is
  other people's lua": the app only says that ours exist and where they are.
- **The checker's goal:** "unilaterally better than blood someday" (https://blood-lang.org/), "not just better in terms of speed"; for speed, "ideally we should
  approach at least 100kloc/s for full typechecking".
  "cost shouldnt escape individual functions", annotated or not. "inference needs to be correct too".
- **LuaJIT** is changed in our "own fork". Our choice: as patches in this repository, and the source still runs on the stock one.
- **Tests:** "no useless tests, we can bring back tests that don't assert that the feature is the feature". What guards the checker against becoming unsound
  is kept and run.
- **Migrations aren't kept permanently:** "old migrations = poisoning". One goes as soon as no data from before it can be left. Our choice: data that is
  too old is then refused with a clear message and isn't changed.

## Working on it

- Ask when something is unclear. "authority laundering": never present a conclusion as something the user said.
- "it's safe to assume a llm is probably wrong so the goal here is to figure out how to build things in a way that doesn't fix any decision".
- Look at the user's own projects under ~/git/rhizone before inventing something. They get no special support in the app: "it has 0 users". But don't take one
  of them for the tool to use either: "why do you always assume external".
- Don't delete, overwrite or move anything without the user's approval.
- "super careful about repo size": git keeps every version of a binary forever, so only commit one when there's a reason. "it's kinda fair that we can't fit
  EVERYTHING in a git repo. just almost everything".
- The repository is public, and only the main session pushes, from `together` to `master`.
- What was agreed for trials on the user's computer: agents draw on the built-in graphics only, which also stand for a weak computer. The app itself may draw on
  any card. Agents may use the network. No trial makes more than 100,000 files: millions of them once filled the root file system's metadata until renames
  failed. Trials of Windows run in a virtual machine.
- **Write normally**, in docs, comments, reports and messages to other agents: standard technical terms, common words, ordinary sentences. Some older docs and
  comments avoid technical terms by paraphrasing them ("where the window takes the pointer" for input region, "whoever", "what is there", "can be had"). An
  LLM's instructions caused that, and agents copied it from each other; the user calls it "poisoned context". Don't imitate it. It's being
  fixed everywhere, in names too, before anything new is built: "standard program/programmer naming".

## Where it stands

The user runs `bin/pdog` on their own files, from the branch `everything-program`, which is behind `together`. [program.md](program.md) says what it
shows and does, and [backlog.md](backlog.md) what is in progress and what is missing.
