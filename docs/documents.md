# Documents, tables, data files and text editing

The rules in [interfaces.md](interfaces.md) apply. The interfaces are `documents.document`, `documents.document_converter`, `documents.syntax`,
`writing.language_assistant`, `writing.syntax_highlighter` and `tables.table`. Their files and implementations describe themselves; this page
has the reasons and limits that the code doesn't show.

## Documents

- **A Document is a value.** Changing one creates another and writes no file, so what a change loses is known before anything is written, and
  undo is keeping the old one.
- **A text with marks over it, not a tree of inline nodes** as in pandoc or unified. In such a tree "\*wor\*ld" is two nodes, and a search for
  "world" misses it. Marks can also overlap.
- **Nothing falls back from changing a file to writing a new one.** A new file lacks whatever wasn't read into blocks. odt, RTF,
  reStructuredText, AsciiDoc, and what pandoc, pdftotext and Tesseract read, can't be changed in place.
- **Conversion losses are found by reading the result again,** as converters report little: pandoc turns a citation into plain text in docx
  without a warning.
- Our Markdown reader differs from CommonMark 0.31 on, among others: tabs right after a list or quote marker, rare HTML entity names, link
  titles over several lines, and HTML interrupted by blank lines. Groups such as `<details>` and block quotes get the blocks between their tags, but
  cells of an HTML table don't. An end tag only counts in an HTML block, not at the end of a paragraph. Without one, the group only has what is in
  the HTML block with its start tag, as the rest of the document would otherwise be hidden in a `<details>`.
- **Every output that is a tree of elements comes from the same conversion,** `documents.document_conversion`: pages, windows, formatted texts
  and the explanations in help popups. It nests overlapping marks and numbers the footnotes, and is handed one converter per kind of block and mark
  (`documents.document_block_converters`). HTML files are text with indentation, so `documents.html` has its own conversion of blocks with the
  same kinds of converters. `lua/pdog/startup/` chooses the converters. The type checker reports a missing one.
- **Nested marks are events, not a tree.** `documents.nested_text_marks` reports each start of a mark, text and end of a mark to a
  `MarkedTextHandler`, as SAX does to its ContentHandler. Pages and formatted texts create their nodes from that, and the writers of HTML,
  Markdown, Org and pandoc's format write strings (`documents.nested_markup_writer`). With a tree in between, converting a paragraph with
  formatting takes about twice as long.
- **Code that reads or writes Markdown or Org gets a finished parser or serializer** (`documents.markdown_interfaces`,
  `documents.org_interfaces`). A module for notes with their own syntax, such as `notes.obsidian`, exports a `MarkdownSyntax`.
  `pdog.startup.markup_parsers_and_serializers` creates the parser and the serializer for it. The type checker can't notice if they are for
  the syntax of another app.
- **Other code can add kinds of blocks and marks.** The types have parameters for the blocks and marks inside, so a `OneOf` can combine the
  built-in kinds with others:

  ```lua
  --: function ChartBlock(D) return { discriminator = "chart", bar_heights = List(Number), caption_blocks = List(BlockWithCharts(D)) } end
  --: function BlockWithCharts(D) return OneOf(documents.BuiltInDocumentBlock(BlockWithCharts(D), documents.InlineMarkWithDestination(D)), ChartBlock(D)) end
  ```

  The converter for `BlockWithCharts` converts a chart itself and passes other blocks to `convert_document_block`. A
  `documents.document_content_kinds` tells the conversion where a chart contains blocks. If it doesn't visit them, the type checker can't
  notice, and the first footnote in a chart raises an error. Writers such as Markdown's only take the built-in kinds, so
  `documents.document_block_mapping` replaces the others first.
- LibreOffice and language servers only run sandboxed, because documents come from strangers. pandoc always runs with `--sandbox`.

## Tables

- A database isn't a value (it's large, and other programs write to it), so a Table is read in parts and changed all at once, with the
  previous values checked.
- Rows are addressed by row, not by number: in SQLite, `OFFSET` takes time proportional to the offset.
- A SQLite file can come from anyone, so SQLite runs in a sandboxed process. SQLite can't be interrupted, so canceling ends the process.
- Databases don't open on Windows, where that process can't be locked down yet. FTS3, FTS4 and R*Tree tables don't open, and encrypted
  databases aren't supported.
- CSV values stay text. Reading a column as numbers or dates only affects sorting, filtering and alignment.
- A window draws the visible cells as one drawing instead of one element per cell, which gets too slow while scrolling (as in Glide Data Grid).

## Help while writing

- A server runs once per project folder, sandboxed, with that folder read-only and no network.
- What the current servers can't do: clangd needs `compile_commands.json` to find uses in files that aren't open, and misses headers that only
  another compiler knows; `typescript` needs `tsc` 7 or later installed for the user (the project's own isn't used); nixd isn't given nixpkgs,
  so it doesn't know packages or options.
- Servers that have no entry, and why (from their documentation and source, not tried):
  - rust-analyzer runs the project's build scripts and macros and [assumes all code is trusted](https://rust-analyzer.github.io/book/security.html).
    It needs the toolchain, downloaded crates and a writable build folder.
  - gopls runs `go list` and needs the toolchain, downloaded modules and a writable cache.
  - pyright [runs the Python interpreter](https://github.com/microsoft/pyright/blob/main/docs/import-resolution.md) to find packages, often in
    an environment outside the project.
  - lua-language-server writes beside its own installation by default and can load [plugins written in Lua](https://luals.github.io/wiki/plugins/).
- Allowing more for a trusted folder isn't built. It would be a user setting per folder (extra readable folders, a writable one, network),
  never a file in the folder, which comes from the same stranger.

## Emoji shortcodes and replacing text while typing

Typing the closing colon of an emoji shortcode such as `:smile:` replaces it with the emoji, and undo brings back what was typed. Shortcodes are suggested after ":" and two characters. The names are
JoyPixels' as emojibase-data has them, which are close to Discord's (`writing/from_emojibase.lua`, `licenses/emojibase.txt`). Suggestions leave out skin tones until "_t" is typed.

- `writing.typed_text_replacer` is the interface for replacing text while typing. It's given the end of the caret's line after each typed text, so an implementation can act on any last character, such as the
  space after an abbreviation or the ">" of "->". `writing.typed_text_suggester` is the same for suggestions. Shortcodes are `writing.emoji_shortcode_replacer` and
  `writing.emoji_shortcode_suggester`. Only `pdog/startup/text_assistance.lua` chooses them, so they can be removed or replaced there.
- Nothing is replaced or suggested in code: files in a programming or data language, and in prose the text between fences or "`" (`text/markdown_code_detection.lua`).
- Opening a file costs nothing for either, and typing no more in a longer file: both are given only the end of the caret's line. Fences are the exception, as all of the text before has to be read once. That is done
  in slices of a few milliseconds from when editing starts, if replacing or suggestions are on. Until it's done, which takes seconds for tens of megabytes, a shortcode in prose stays as typed and isn't suggested.
- The opening colon mustn't follow a letter, a digit or ":", so that `key:value:` and IPv6 addresses stay as typed.
- The setting `typing_help.replace_text_while_typing` turns replacing off, and `typing_help.completion_suggestions` the suggestions.

## Data files and settings

- **The text is the only truth.** The tree and the table are read from it and every change is a text edit, so undo, saving and conflicts are
  those of the text, and unchanged bytes stay. The result of an edit is parsed again, and the edit fails if anything else changed.
- YAML is read as 1.2, but many programs use 1.1 (where `no` is false and `22:22` is 1342), and a file doesn't say which.
- `web/json.lua` stays separate from `data/json.lua`: it reads untrusted input and is deliberately strict.
- Schema selection follows VS Code and its YAML extension, except that only the highest-priority source applies to JSON too, so that a wrong
  catalog entry can be overridden.
- A file can name any schema URL, so fetching tells its author that the file was opened. That's why nothing is fetched without asking, and why
  local and private addresses are only reached if the user typed them.
- The idea that settings are data with a schema, and so need no editor of their own, is an LLM's conclusion that the user hasn't confirmed.
- Not built: bulk editing of all similar entries (with a preview), columns for fields of nested records, completion from what other entries
  have, schemas written in YAML, a view for other programs' settings (`lua/settings/`; their changes would wait for Ctrl+S), and data files in
  the web page.

## Editing and highlighting text

- A character's width is always measured, never assumed, even in a monospace font.
- Text isn't memory-mapped: if another program truncates a mapped file, reading it kills the app with SIGBUS, and if it writes into it, the
  text changes under the edits that refer to it.
- LuaJIT returns the memory of strings over 128 KB to the system, but keeps pages of small ones while anything on them is alive. So long texts
  are handled in large parts.
- A crash in the few seconds after the first keystroke in a very long file can lose what was typed since; the journal writes the whole text
  first.
- Accessibility, the input method and restored windows only know the main selection.
- Syntax highlighting runs in a separate process because tree-sitter's cost still grows with the text after a small edit.
  `ts_tree_get_changed_ranges` can cost as much as parsing, so the visible range is just asked again.
- A grammar's library runs code when loaded, before the process can lock itself down. So grammars that weren't built by us are only loaded
  behind a first sandbox, and not at all where the kernel lacks one.
- Highlighting never changes the width of text (bold and italic only where the text means them, as in Markdown), so that lines don't jump when
  it arrives.
- Grammars come from [arborium](https://github.com/bearcove/arborium), except Rust (arborium's is twice as large and its source states no
  license), Markdown (arborium's has no inline grammar) and Jinja2 (from normalize, with our queries). Licenses are in `data/languages/`;
  Uiua's is MPL-2.0. Left out: SCSS, KDL and batch (often misparsed), COBOL (its scanner can loop forever), zsh (no scanner), nginx (GPL),
  Prolog (AGPL at its source), Visual Basic and Styx (no license found). agda, d, fsharp, hlsl, lean, tlaplus and verilog are too large for the
  repository, and none are shipped for aarch64.
- The web page sends the whole text to be highlighted, so long texts stay plain there. An incremental protocol and an editor based on
  `contenteditable` are designed but not built.
- Not built: horizontal layout of very long unwrapped lines, and turning help off for one place in a text.

- **RTF, reStructuredText and AsciiDoc are only read.** Other files that they include aren't: these become links, and a loss
  is reported. A field of an RTF file shows the result that is stored in the file, or a placeholder if there is none. Images are loaded under the
  same rules as in other documents. AsciiDoc follows Asciidoctor where the language isn't specified.
- **Documents from strangers have limits** in these three readers (`documents.document_parsing_session`): 200,000 blocks, marks, cells and line
  breaks, and for the two markup languages 16 MiB and 524,288 lines. The rest is left out, and the document says so at its end. A text or table that would take
  longer than about 0.1 s to lay out is divided into several (`documents.long_block_division`), as a view lays out a block in one go.
- **Long documents are read, prepared and laid out in slices of 4 ms.** A window keeps the previous document or layout until the next one is done.
  An 8 MB RTF file with 60,000 paragraphs takes about 4 s and 0.9 GB to open, and blocks the window for at most 60 ms at a time.
  Not solved: a single very long block in the formats whose long blocks aren't divided. A Markdown table with 5,000 rows blocks the window for about 2 s.

## Comparing versions and proposing edits

Comparing two versions and proposing edits (replace in files, renaming) share one model, a base text and a list of entries that change it
(`text.edit_set`), and so one view, list, apply and undo. Comparing other things (images, tables, folders) isn't built; it should be the same
`compare` action.

Git repositories are read by our own code, without running `git`. Not read, so such files have no change marks: borrowed objects
(`objects/info/alternates`), reftables, version 1 pack indexes and Git LFS files. Submodules weren't tried.

## Text encodings

Texts open in any [WHATWG encoding](https://encoding.spec.whatwg.org/) except ISO-2022-JP. Unknown bytes are kept and written back unchanged.
The conversion tables ship with the app (65 KB in Git) because the system converters don't do: musl's `iconv` only knows JIS X 0208 in
Shift-JIS and can't write GB18030, Big5 or EUC-KR; glibc's tables are separate files that a distribution can leave out; and Windows'
`MultiByteToWideChar` gives different results.

## Document and table features that aren't built

- Editing PDF, odt, ods, pptx, RTF, reStructuredText or AsciiDoc in place. From a PDF only lines and positions are read, not headings or tables.
- Translation; more languages and handwriting for text recognition.
- A search index for documents; replacing in many table files at once; joining tables; changing a table's columns or removing a table.
- Updating an epub's table of contents when headings change.
- Showing what a document lost when it was read: readers report it, but no view shows it.
- Showing a document's full appearance (fonts, sizes, pages), or comparing anything but text.
- Several people editing at once; formatting code; language server actions other than fixes.
- Tables: in the web page (browsers limit element height to about 33 million pixels, so very long tables need our own scroll bar); each table
  of a workbook or database as a thing of its own (findable, in its own window); cells beyond the last column while editing; drag-filling a
  series; adding, moving or removing columns; sums by group; conditional colors, charts, pictures, notes, links, drop-down lists and borders
  from spreadsheets (the window says which the file has, and they stay in it).

## Open questions about documents, tables and data files

Each is built as stated first.

1. Database changes wait for Ctrl+S. Or is each row written when you leave it?
2. A workbook opens at its sheet and a database at its table list. Or both at the list?
3. While editing, Enter types into the cell. Or does it move down, as in Excel?
4. Saving a spreadsheet drops formula results until Excel or LibreOffice recalculates. Or should an installed LibreOffice recalculate a copy at
   each save?
5. A CSV column that looks numeric sorts as numbers, and a first row that looks like names becomes the column names. Or all text until told?
6. After `.env`, INI and `.desktop`, which other data formats, such as XML?
7. Whose settings come after the app's own: Git, the desktop's, another program's?
8. Comparison is side by side if two 80-character texts fit, else inline, and counts whitespace changes. Renaming stays unsaved until "Save all",
    a language server starts on "Edit" or on a request, the completion list opens by itself, brackets aren't auto-closed, and code uses the
    monospace font. An assistant chose these; the user hasn't.
