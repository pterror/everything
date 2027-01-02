# Typed values about things

Steps 1 and 2 of "Order of work" are built ([store.md](store.md), "Structured data", and "Declared types" below). Quotes are the user's words; the rest is a proposal by an LLM, based on [settled.md](settled.md), "Things", and on how the store works today ([store.md](store.md)).

It's for everything that somebody or a program says about a thing: a rating, a due date, who is in a picture, the text of a note. It replaces `search.property` with its fixed kinds of values, extended attributes, tags,
and the Markdown in `notes/store_notebook.lua`.

## Design

This is the relational model, in the store that exists.

- **A type is an ordinary Lua type**, such as a picture rating with the rated picture and a number of stars. "'property' makes no sense in general": the type system has no special case for it. Anyone can declare one.
- **A value of it is an object in the store**, as a row is in a table. Its fields are the object's fields, and a thing it's about is a link. History, undo, sorting, links in both directions, and a program's statements beside the
  user's already work for these. A value can be about several things or none.
- **What belongs together is one field.** A size is one field with a width and a height, so it can't be made of a width by a program and a height by the user.
- **The store has one more kind of value: structured data**, made of lists, records, text, numbers, booleans, and references to objects and contents. Formatted text is such a value, and so is an action with its arguments.
  - The store finds the references in it, so links to a note, erasing and unused contents work as for other fields.
  - A reference is written from an object that the store handed out and read as one. Knowing an id still gives no access.
- **Each type has a repository**: save, delete, find those about a thing, find by conditions. It's one generic interface, `StoredValueRepository(T)`. Code gets the repository of the type that it needs and not the store.
- **A table is one object, and its rows aren't objects.** They are in a storage that suits it, such as a database file of its own, as a table can have a billion of them ([calculations.md](calculations.md)). Each row has a key that stays
  the same, so that something can refer to it.
- **Fields exist at runtime**, as settled for interfaces. A condition or an order is made from a field, so its type is checked and the store can use its index.
- **Reading checks the data.** The code for this is generated from the type, as for the web page (`web/codecs_from_annotations`). Data that doesn't fit is an error that the caller gets, and is never changed or removed.
  This is for types that code declares. A table that a person types takes anything, and its types are guesses stored beside what was typed (calculations.md).

### Files

A file gets an object in the store when something is first said about it. How the file is recognized again is in [kept.md](kept.md). What can be read from a file, such as its dimensions, isn't stored but computed, and may be cached.
For whoever uses them both are the same: functions from a thing to a value.

### Columns, sorting and filters

A folder column is an interface that compares two files and displays one. The type of its values stays inside the implementation, so a list of different columns needs no type for "some `T`". A column gets all files of a folder
at once, so that it doesn't search the store once for each.

### Changing a type

- Each type and field has a name in the store that is written in its declaration and never changes. Renaming it in the code changes nothing that is stored.
- A new optional field needs nothing else.
- For any other change, the new version is another type in the store, with a function from the old type to the new one. Old values stay as they are and are converted when they're read. Writing one stores the new type.
- Indexes contain the converted values, otherwise sorting and searching would miss the old ones. They're rebuilt in the background when the function changes.

## Declared types

A declaration gives each type and field its name in the store. `lua/pdog_tests/stored_types/picture_rating.lua` is an example:

```lua
--: PictureRating = { rated_picture = stored_value_repository.StoredUnderName("picture_rating.rated_picture", stores.StoredObject),
--:     star_count = stored_value_repository.StoredUnderName("picture_rating.star_count", Number) }
--: PictureRatingStoredName = stored_value_repository.TypeStoredUnderName("picture_rating", PictureRating)
```

- `bin/luajit lua/stored_values/types_from_annotations/write_stored_types.lua <module>` writes `<module>_stored_types.lua` beside it: the reading and writing of the type, and its fields, such as `picture_rating_stored_fields.star_count.number_field_is_at_least(3)`. Without a module it rewrites all of them; `all.lua` fails if one is outdated.
- The composition root makes both with `stored_values.object_store_repository`: one converted-value indexer for each type, which gets a store of the program "stored type conversion", the store manager and a function that logs, and repositories, which each get the store to read and write, the `change` of it or of an undo history, and the type's indexer.
- A program can't change what the user wrote. If a value would still say something else afterwards, `replace_stored_value` and `delete_stored_value` write nothing and return the problem "field written by the user". A program can delete a value that the user made, unless the user has said that it isn't deleted.
- The checker refuses a condition or an order on a field that the type doesn't have, with a value of another type, or made from the fields of another type.
- A new version of a type keeps the stored name of a field that keeps its value, but its declaration needs another name in the code, as a member name is declared once (`scored_picture` for `picture_rating.rated_picture`).
- All conditions of a query have to hold, and there's at most one order. `match_any_stored_value_condition` and `negate_stored_value_condition` combine conditions, but the index can't narrow those down, so on their own they check every value of the type.
- Yes-or-no fields can't be sorted by, and fields with file contents have no conditions.

### What is stored

These are permanent once people have data:

- A value is an object whose `kind` is the stored name of its type, and each field is a field of the object under its stored name. So history, undo, links, erasing, search and the index work as for any object, and a program without this code can still read it.
- A field's name is written whole, and nothing is put in front of it. The store indexes and sorts by name, so one name means the same everywhere: it begins with the name of the type that introduced it, and a new version of the type keeps it for a field that keeps its value.
- `of`, `where`, `on`, `quote`, `gone` and `kind` can't be used, and `title` only for text, as it's the name that everything shows.
- Text, numbers, yes-or-no, links and file contents are the store's own kinds of values. A choice between texts is the text, so choices can be added but not renamed or reused.
- A record or list is structured data, and the keys of a record are the stored names of its fields. As one value it's replaced as a whole, and two authors' lists aren't merged.
- An optional field without a value isn't stored.

A value that doesn't fit its type can't be read: `read_stored_value` says which field and why, and the data stays. A new field at the top of a type is ignored by versions that don't declare it, and they keep it when they write. A new field inside a record or list, or a new choice, makes the value unreadable for them, as writing it again would lose the field or the choice.

Not yet possible: types that are one of several records, which formatted text needs (step 3), maps, and records that contain each other. Several writes can't be one change.

### Values of an earlier type

`stored_values.earlier_stored_types.with_earlier_stored_type(new_type, old_type, convert_old_value)` is "Changing a type". `lua/pdog_tests/stored_types/picture_score.lua` is an example.

- A field whose name both types have has to keep its value, as queries see what is stored. A value for which it doesn't is a problem when read.
- To index the old values, the converted fields that the old type doesn't have are written to the same object, as statements of the program "stored type conversion". The user's statements don't change. This adds to the history.
- Writing a converted value stores all its fields as the new type and clears those that only the old one has.
- The indexer's `index_converted_stored_values` does that in steps of 10 values. It returns after how many milliseconds to call it again, or nil. The composition root has to call it at the start, after every change, also by other processes, and again after the returned time. Reading converts in any case.
- If writing fails, for example because the disk is full, the indexer logs that once, returns 1000 ms and later does the same step again, until it works.
- So that a step doesn't block the window, the indexer's store is made with `create_program_store_that_never_waits_to_write`: while the worker process writes, the change is queued at once instead of being tried for 50 ms. The step size is small because the process of the window commits it: with a million values, commits of 100 values blocked it for up to 0.7 s.
- Until then, old values can be missing from a list or be in the wrong place, and the list's `is_complete` returns false. A value that can't be converted stays unindexed: it sorts like one without the new fields and meets no condition on them, in a complete list.
- The indexer finds what to convert by reading through what all changes have written, a part at a time (`read_object_ids_written_by_changes`), and saves how far it has come. So no step reads all values at once, however many a change wrote.
- Everything is converted again when the source of the declaring modules changes, which is where the conversion function has to be. So versions of the app with different declarations that take turns repeat that work each time, and an earlier version doesn't see what was stored as the new type.

### Copies

What is shown for a copy but was said about the original says so. Editing it there makes a value of the copy's own and leaves the original alone. A type can decide otherwise, as it "depends on semantics".

## Limits

- A document is one value. If two devices change it at the same time, the whole text conflicts. Writing together needs more than this.
- A value takes an object of its own. store.md has the times for a million objects.
- Descending order is ascending order backwards, so values without the field come first.
- Text conditions ignore case and accents, as search does.
- With a million picture ratings, indexing takes 156 s in the background after they're added. Then finding 5 to 100,000 of them by a field or a link, sorted, takes under 20 ms, adding or replacing one under 1 ms, and the first sort by a field 16 s, during which the list is ordered by title.
- Indexing a million values of an earlier type takes 20 minutes, with a sorted list of them open. Of 2.4 million calls, about 120 took over 50 ms and the longest 147 ms, waiting for the disk, which the worker process was writing to at the same time. The user's changes were stored within 0.4 s. Without a worker process this process also indexes and waits for the disk itself, and calls blocked for up to 0.25 s (measured in steps of 100).

## Order of work

1. Structured data with references in the store.
2. Types with fields at runtime, the generated reading and writing, and `StoredValueRepository(T)`.
3. Notes, with formatted text as the first large value.
4. What people say about files, with columns and filters. `search.property` and writing extended attributes end here. What is stored today stays readable.
5. Actions in the history ([backlog.md](backlog.md), "Automation and putting programs together").
