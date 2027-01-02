# Notes, boards and flashcards

## Design

"standard notes app for now just not monolithic". Quotes are the user's own words, from December 30 and January 2. "Our choice" marks what an LLM added. None of the UI is built.

### What a note is

- **There is no notes format:** "our own format is just things". A note is a thing like any other, such as a list, a phone number, a sketch, a photo, "browser bookmarks... cli commands... software...". It works the
  same as everywhere else in pdog, so there is no mode for notes.
- **Formatted text is structured data**, for everything that has formatted text and not only for notes: "i hate string dsls". In memory it already is (`documents.document`). The store has to keep it
  that way too. Markdown and other notations are for importing and exporting, and for files that are in them.
- **A page can contain other things:** "the page is a thing", "the table is a thing". The page refers to the table, so deleting the page doesn't delete the table. The table can be edited in place and opened by itself.
- **No tags:** "they are a subset of arbitrary metadata". What is said about a note is a typed value, as for all things ([backlog.md](backlog.md), "Things, files and metadata"), so it can refer to Anna herself and not
  only to her name.

### Links

- A link is words that are connected to a thing. There is no syntax for it, and the words can be edited without changing where it leads.
- Writing the link makes the thing. Until somebody adds something to it, it isn't stored and only exists in the links to it, so correcting a typo leaves nothing behind.
- While a link is being written, existing things are suggested, and it's visible when it would make a new one.
- A thing that nobody has named goes by what the links call it. Our choice: with several links, by what most of them call it, and without links by its first line.
- Two things that turn out to be the same can be merged. All links then lead to the one that is left.
- A thing shows what links to it.

### Writing a note

- **Where it belongs** can be said before, while or after it's written, or never. Somebody in a rush isn't asked for anything, and the note is in "Unsorted notes".
- **In a view,** a new note gets what the view's conditions say, where only one value fulfills a condition: in "work", it's about work. If it still doesn't fit the view, it stays visible while it's being written and
  says that it won't be shown there later.
- **From anywhere:** a global shortcut opens a small window with the cursor in it. It makes an ordinary note: "the notes you write with the hotkey shouldnt all be sticky".
- **Saving** (our choice): a note in the store is saved while it's being written, and Undo and its history lead back. Nothing is kept of a note in which nothing was written. Files, such as
  those of Obsidian, are still only written with Ctrl+S.

### Finding notes

- **All notes are in one place,** including those that are stuck to something. That place is a saved view too. Our choice for what it shows: everything that somebody wrote or kept in pdog themselves.
- **"'view' = 'search' = 'filter'".** "Unsorted notes", "Not written yet" (what is linked to but has no content), folders, projects and what Obsidian calls a vault are saved views. "obviously unsorted notes and empty
  notes arent hardcoded": people can change or delete them and make their own, so a search can also ask for what is missing.
- **Folders** are possible and nobody has to use them.
- What has to be really separate, such as work, goes into another instance of pdog with a store of its own.
- **Every way of looking at notes:** "we need to support everything". List, folder tree, link graph, canvas, table, calendar, a page for each day.
- Tens of thousands of notes are normal. Our choice: a note records what was open while it was written, so that it can be found by that, and while somebody writes, older notes about the same are shown. Whether
  these are good enough to be useful has to be tried.

### Sticking a note to something

- A note can be stuck to any thing, and is shown when that thing is. A reminder is a note stuck to a time.
- Our choice: the note is put onto the thing and pressed on, and pulled off again.
- It sticks to the thing and not to the screen. First in pdog's own windows. In other apps it needs to be known what they have open (backlog.md, "Notes").

### The window

The usual layout, made of the pieces in [changeable_ui.md](changeable_ui.md): a list of notes at the side, the open note beside it, the search above the list and a button for a new note.

- The list shows a saved view, as all lists in pdog do. The folder tree, the graph and the calendar are other areas for the same view.
- The open note is shown by the view for its type. What is in it is shown by the same views as when it's opened by itself.
- Notes can be opened in windows of their own too.

### Undecided

- Typing Markdown, BBCode or wikitext as a shortcut for formatting: "dwim? bad idea?". Proposed: marks become formatting, one Ctrl+Z gives back the typed characters, Markdown counts where notations
  disagree, and typing the closing mark at the end of a bold or linked text steps out of it. Ctrl+B does the same, and the cursor shows whether the next letter will be bold.
- How a note is stuck to something that isn't on the screen.

### Order of work

1. Typed values about things in the store ([stored_values.md](stored_values.md)). Notes can't be built before them.
2. Formatted text as such a value, with links and embedded things as references. `notes/store_notebook.lua`, which stores Markdown and tags, is then removed. The app doesn't use it, so nothing has to be converted.
3. The notes window, after the settings cascade and the first windows made of the new UI pieces. Notebooks of other apps are shown in the same window.
4. The global shortcut.
5. Sticking notes to things in pdog's windows, then in other apps.

Not part of the first version, though other apps have it: writing together, sharing and permissions, syncing between devices, phone apps, types of one's own with their fields, links to a single line, keeping web
pages, and reading text in pictures.

## Notebooks of other apps, boards and flashcards

A note reuses existing interfaces: its text is a `documents.document`, its tags and dates are `search.property`, its to-dos are `tasks.task`.
`notes.notebook` adds what a single document can't: links between notes that stay intact when notes change. Implementations are in
`lua/notes/` (Obsidian, Logseq, Org, Joplin, Notion, our store); the interface's contract is at the top of `notes/notebook.lua`.

- Folders are the `folder` property, so the interface has no folder operations.
- The other app may be running at the same time. So only the bytes that must change are written, unknown syntax is kept (each format has a
  test), and the result is parsed and checked before saving.
- Joplin's API has no conditional write: the note is read before and its history after, and if both sides wrote, the result is "unclear".
- Notion links only to whole pages, so a link to a block loses the block, which is reported.
- In Obsidian, moving a note can change what a link elsewhere means if two files share a name, so all links are checked before and after. Which
  file Obsidian picks then is undocumented and wasn't tried.
- Opening a notebook reads and parses every note and gets slow and large with thousands of notes, so the app's search reads the files
  itself (`pdog/note_files.lua`).
- A flashcard deck (`flashcards/deck.lua`) is its own interface because a card's review schedule isn't part of a note. Anki schedules its own
  cards; cards in notes follow Obsidian's Spaced Repetition plugin.
- A board (`boards/board.lua`) is a value; see [boards.md](boards.md).

## Note and flashcard features that aren't built

- Views for notes and cards, an input field for `write_down`, and a notebook index ([finding.md](finding.md)).
- Apple Notes, Evernote, OneNote, Google Keep, Bear, Standard Notes, Roam, SiYuan, Trilium and Logseq's database graphs. Zettlr or Foam might work
  through the Obsidian implementation (untested).
- Obsidian: Excalidraw drawings embedded in Markdown, links into symlinked folders, and interpreting plugin data other than cards.
- Logseq: renaming a page doesn't rename the pages in its namespace. Org: footnotes stay plain text. Notion: files, comments, more than one data
  source; not tried against Notion itself. Our store: boards. Joplin: a change of only the tags isn't noticed.
- Flashcards: Anki media, editing Anki note types with fields other than "Front" and "Back", and FSRS or custom separators in notes.
