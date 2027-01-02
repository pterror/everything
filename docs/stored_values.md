# Typed values about things

Only step 1 of "Order of work" is built ([store.md](store.md), "Structured data"). Quotes are the user's words; the rest is a proposal by an LLM, based on [settled.md](settled.md), "Things", and on how the store works today ([store.md](store.md)).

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
- **Each type has a repository**: save, delete, find those about a thing, find by conditions. It's one generic interface, `Repository(T)`. Code gets the repository of the type that it needs and not the store.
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

### Copies

What is shown for a copy but was said about the original says so. Editing it there makes a value of the copy's own and leaves the original alone. A type can decide otherwise, as it "depends on semantics".

## Limits

- A document is one value. If two devices change it at the same time, the whole text conflicts. Writing together needs more than this.
- A value takes an object of its own. store.md has the times for a million objects.

## Order of work

1. Structured data with references in the store.
2. Types with fields at runtime, the generated reading and writing, and `Repository(T)`.
3. Notes, with formatted text as the first large value.
4. What people say about files, with columns and filters. `search.property` and writing extended attributes end here. What is stored today stays readable.
5. Actions in the history ([backlog.md](backlog.md), "Automation and putting programs together").
