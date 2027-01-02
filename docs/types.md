# Type checker

`lua/annotated_lua/` is a static type checker for this repository's Lua. It infers most types; the rest are annotations in `--:` comments, which LuaJIT ignores.

    bin/pdog start=annotated_lua.run all.lua                          # the whole repository
    git ls-files -z '*.lua' | bin/pdog start=annotated_lua.run check.lua lua/text/editor.lua  # one file and all that it requires

`check.lua` needs the list of all Lua files on standard input to resolve `require`. `lua/annotated_lua/run.lua` runs any program of that folder this way, with the words after its name as arguments.

`all.lua` checks syntax and names in all Lua files and types in those that `typed_places` in `lua/pdog/conventions.lua` lists, except those under `not_yet_typed` and `untyped` ("Files without types"). It also checks that the web page's modules and the VS Code extension compile to JavaScript, and runs the checker's written tests and, on Linux, the tests of `lua/pdog_tests/` that a change can have affected. A run takes up to 2 GB of memory and three cores; at most two run at a time on a computer, and others wait. With `CHECK_WORKERS=N` (2 or more, Linux only), N more processes check types, each taking up to 0.6 GB.

**Guarantee:** an accepted program never indexes, calls or does arithmetic on a value of the wrong type, and `nil` never appears where the type excludes it. It can still fail in other ways: `error`, a malformed pattern, a list with a gap, a wrong key given to `next`, stack overflow, an endless loop. The guarantee is tested, not proven. It only covers checked files: what an `untyped` file hands in, also as the `...` of a file, isn't checked.

There is no `any`, no cast and no comment that suppresses an error: an unchecked spot would make errors show up in other code that is correct.

A Lua block below that is followed by an error produces exactly that error, and the other blocks are accepted. `bin/pdog start=annotated_lua.run tests/document_test.lua` verifies this; run it after changing a block (`... document_test.lua fill` prints this document with the current errors).

## When to annotate

Local variables, results, and parameters that are only computed with, compared, passed on or called are inferred, including generic functions:

```lua
local function twice(f, x)
	return f(f(x))
end
local sum = twice(function(x) return x + 1 end, 5)
local text = twice(function(x) return x .. "!" end, "a")
return sum + 1, text:upper()
```

A parameter needs a type if the function accesses its fields, methods or items. Otherwise a misspelled field would only be reported at the callers, or never.

```lua
--: Song = { name = String, seconds = Number }

local function title(song)
	return song.name:upper()
end
return title
```
```
main.lua:3:22: error: parameter 'song' needs a type
  3 | local function title(song)
    |                      ^^^^
  help: write --: is(song, Song)
```

In this repository, a function that other files can get also declares all its parameters and results: "Our conventions" below.

## Annotations

```lua
--: Song = { name = String, seconds = Number }
--: Single = { name = String, seconds = Number, year = Number }
--: extends(Single, Song)

local function play(song, volume)
	--: is(song, Song); is(volume, Number)
	--: returns(Number)
	return song.seconds * volume
end

local function find(songs, name)
	--: is(songs, List(Song)); is(name, String)
	--: returns(Song, Nil)
	--: returns(Nil, String)
	for _, song in ipairs(songs) do
		if song.name == name then
			return song, nil
		end
	end
	return nil, "there is no " .. name
end

local single = { name = "One", seconds = 180, year = 1999 } --: is(single, Single)
local song, why = find({ single }, "One")
return song and play(song, 0.5) or why
```

- `Name = ...` declares a type for the whole file. It can be recursive.
- `extends(A, B)` makes `A` a subtype of `B`, and is an error if `A` lacks something `B` has. It applies in its own file and in files that require it.
- `is(x, T)` and `returns(R)` are checked, not trusted. The signature of a function stands at the top of its body, above all code: "Functions and results" below.
- `is_function(f, { A, B }, { R })` says the same of something that has no body here, such as a field, a C function or a local that gets several functions. For a function with a body it's an error, as is `is(f, Function(...))`. The error shows the lines to write, and `bin/pdog start=annotated_lua.run move_signatures.lua <file>...` does it for whole files.
- `is_whole(x, T)` is `is(x, T)` for a local with a table literal that has to name every field of `T`, also the optional ones: `year = nil` says that it's left out on purpose. When `T` gets a new optional field, the literal is an error until somebody has decided. `lua/browser_client/program.lua` uses it for what a page doesn't have.

| Type | Meaning |
|---|---|
| `Number`, `String`, `Boolean`, `"left"` | as in Lua; a string literal is a type with one value |
| `Nil` | only `nil`, as a result that isn't there |
| `Optional(T)` | `T` or `nil` |
| `List(T)`, `Map(K, V)` | a table with keys 1, 2, 3 ..., or with any keys of type `K` |
| `Set(K)` | a table whose values are all `true`; remove an item with `set[key] = nil` |
| `{ name = String }` | a table with these fields |
| `Function({ A, B }, { R })` | parameters and results |
| `Function({ A }, { R, Nil }, { Nil, S })` | the same with several ways to return, as with several `returns` lines; also in `Method` and `is_function` |
| `Method({ A }, { R })` | a field of a declared type that is called as `x:name(a)` |
| `Rest(T)` | last in a parameter or result list: any number of further values |
| `OneOf(A, B)` | a union |

`List(T)`, `Map(Number, T)` and `Set(Number)` are distinct types. `#`, `ipairs` and the `table` functions need a list. An unannotated table literal becomes whichever it's first used as.

### Declared types are nominal

Two declared types with the same fields or signature are different types unless `extends` relates them, because equal structure rarely means equal meaning. So is a `String`, `Number` or `Boolean` that gets a name, see below. For now, a `OneOf`, `List`, `Map`, `Set` or `Optional` is the exception, and what another module's type with parameters makes, such as `Told = results.Told(Song)`: the name is only an alias for it.

```lua
--: Animal = { name = String }
--: Dog = { name = String, age = Number }

local function greet(animal)
	--: is(animal, Animal)
	return "Hello " .. animal.name
end
local dog = { name = "Rex", age = 3 } --: is(dog, Dog)
return greet(dog)
```
```
main.lua:9:14: error: 'greet' needs an Animal, but 'dog' is a Dog, which isn't declared as one
  9 | return greet(dog)
    |              ^^^
  help: Dog has everything an Animal needs. If it's meant to be one, write --: extends(Dog, Animal)
```

A literal written where a type is expected gets that type, so callbacks need no annotation. A named function type such as `Blur` only accepts function literals, functions annotated with `is(f, Blur)`, and subtypes. The reverse is allowed: a `Blur` can be used as a plain `Function(...)` with the same signature. To accept any callback, use `Function({}, {})`.

A named `String`, `Number` or `Boolean` costs nothing when the program runs:

```lua
--: SongName = String; AlbumName = String
--: extends(SongName, String)

local function play(name)
	--: is(name, SongName)
	--: returns(String)
	return "playing " .. name
end
local name = "One" --: is(name, SongName)
return play(name)
```

- A `String` isn't a `SongName`, not even one that is written there: `play("One")` is an error. `is` on a local makes one of a `String`.
- With `extends(SongName, String)`, a `SongName` can be used as a `String`. Without it, as with `AlbumName`, `..`, `<`, `#` and the methods of strings refuse it.
- A `OneOf` can't have two cases that are the same when the program runs, such as `SongName` and `AlbumName`.

`--: local Song = songs.Song` declares nothing. It's a short name in this file for the type of the other module.

### Functions and results

A signature is written before the code, so that it's decided before the code:

- `is(songs, List(Song))` for each parameter, and `is(..., Number)` for each further value of `...`. `self` needs none: it is what the method is defined on. Where parameters share a name, as with `_`, each `is(_, T)` is of the next one.
- `returns(Song, Nil)` for what it returns. `returns()`: nothing. `return stop()` is fine there if the type of `stop` states no results either, so a function can end in a call of itself without filling the stack; returning anything else is an error. Without `returns`, the results are inferred.
- A function that returns in several ways has a `returns` line for each. All have as many types, and any two have a place where no value fits both, such as `Song` and `Nil`. After `local song, why = find(songs, name)`, a test of `song` then tells what `why` is, until one of them gets another value, which any loop around that does from its start. The same goes for `return find(songs, name)` and `return song, why` in a function with the same lines.
- In a type, each way is a list of its own: `read = Function({ String }, { Content, Nil }, { Nil, ReadError })`. The same rules hold, and a call through `folder.read` tells as much. Of a parameter without a type, nothing is known when it's called, so its results tell nothing of each other.
- Where a type with several lists is asked for, each way in which the function returns has to be one of them. So a function with one list fits if that is one of them, as `{ Content, Nil }`, but not `{ Optional(Content), Optional(ReadError) }`. Where one list is asked for, a function with several fits if each of them does.
- A function that is handed over directly, as in `on_click(function(event) ... end)`, gets its type from there and needs no signature. One that has a named type gets it by `--: is(f, Blur)` below its `end`.

What follows goes for all functions:

- A function returns exactly as many values as its type says, so write `return nil` or `return x, nil` explicitly. Trailing `nil`s after the first result can be omitted if another `return` lists all values, as in `return x` next to `return nil, "why"`.
- `Function({}, {})` accepts a function with any results, but they can't be used.
- A function can have fewer parameters than its type, but not more, even if the extra ones are optional: use `|text| -> tonumber(text)` instead of `tonumber`.

### Generics

```lua
--: function Listener(T) return Function({ T }, {}) end
--: function Signal(T)
--:     return { get = Function({}, { T }), changed = Function({ Listener(T) }, {}) }
--: end

local function follow(signal, listener)
	--: is(signal, Signal(T)); is(listener, Listener(T))
	--: returns()
	listener(signal.get())
	signal.changed(listener)
end

local volume = {
	get = function() return 0.5 end,
	changed = function(listener) listener(1) end,
}
--: is(volume, Signal(Number))
follow(volume, function(value) return value * 100 end)
```

- In a function's signature, an undeclared single capital letter, optionally with a digit (`T`, `T2`), is a type variable. It's also in scope in the function's body.
- A value of type `T` can be `nil`, and testing `type(value)` doesn't narrow it. `T` can't be a case of `OneOf`, only `Optional(T)`.
- Variance is inferred. `T` is covariant in results, contravariant in parameters, and invariant in fields, `List`, `Map` and `Set`, because those can be assigned.
- `extends(Setting(T), Signal(T))` holds for every `T`.
- A type can't contain itself with growing arguments, as in `function Nested(T) return { inner = Optional(Nested(List(T))) } end`. Comparing such types might not terminate.

### nil

Every read with a computed key can give `nil`, even `names[i]` in `for i = 1, #names`. `ipairs` and `pairs` never give `nil`. Any condition narrows: `if`, `and`, `or`, `not`, `while`, `assert`, or a comparison with `nil`. After `?.`, the rest of the expression is a branch in which the object isn't `nil`: in `song?.play(song.name)` the arguments aren't evaluated without a `song`. A `local x` without a value is `nil`, just as `local x = nil`, also for the functions that use it before it is assigned.

Narrowing a field lasts until something might change it: any function call, an assignment to a field of the same name or with a computed key, or a loop boundary. Copy the field to a local to keep it:

```lua
--: Player = { song = Optional(String) }

local function stop(player)
	--: is(player, Player)
	player.song = nil
end
local function show(player)
	--: is(player, Player)
	if player.song then
		stop(player)
		return player.song:upper()
	end
	return ""
end
return show
```
```
main.lua:11:10: error: 'player.song' is possibly nil again after 'stop(player)'
 10 |         stop(player)
    |         ^^^^^^^^^^^^ this may set it to nil
 11 |         return player.song:upper()
    |                ^^^^^^^^^^^
  help: test a local instead, which nothing else can change: local song = player.song
```

Results are correlated only in a `for`, which ends when the first one is `nil`: there the others are what they are beside a first one that isn't. That holds for `pairs`, `ipairs`, `next`, `gmatch` with a known pattern, and any function of yours that returns `nil` first on some paths, unless its results are annotated. Elsewhere they are where the function has a `returns` line for each way ("Functions and results"). Otherwise, after `local value, why = open(name)`, testing `value` says nothing about `why`, and after `local a, b = text:match("(a)(b)")`, testing `a` says nothing about `b`.

### Unions

The cases of a `OneOf` must be distinguishable with `type(x)` or by a field that has a different string literal in each. An `if` without `else` must cover every case, unless all its branches leave the block. What follows a branch that is always taken is not reached, and that is no error.

A field with a string literal only tells what a table is where nobody can assign another text. Once a file has tested such a field of its own table, assigning another text to it is an error; if it hasn't, a file that requires it can assign any text and learns nothing from testing the field.

```lua
--: Key = { discriminator = "key", key = String }
--: Scroll = { discriminator = "scroll", distance = Number }
--: Event = OneOf(Key, Scroll)

local function describe(event)
	--: is(event, Event)
	local text = "?"
	if event.discriminator == "key" then
		text = event.key
	end
	return text
end
return describe
```
```
main.lua:8:2: error: this 'if' has no branch for Scroll, which 'event' can also be
  8 |     if event.discriminator == "key" then
    |     ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
  help: add a branch for Scroll, or 'else'
```

### Classes

```lua
--: Shape = { area = Method({}, { Number }) }

local Square = {}
Square.__index = Square

function Square.new(side)
	return setmetatable({ side = side, name = nil }, Square)
end
function Square:area()
	return self.side * self.side
end
function Square:rename(name)
	--: is(name, String)
	self.name = name
end
--: extends(Square, Shape)

local shapes = { Square.new(2) } --: is(shapes, List(Shape))
return shapes
```

Only this form is supported: `C.__index = C`, and `setmetatable` with a table literal, which can't be passed on as a value. A class gets no other metamethod, however it is written, since operators would then do something else than their types say: such a name is refused as a field of any table, and a class has no computed keys. The class is also a type. A field that is missing or `nil` in the literal can be `nil` in every method. Instances only have named fields, so put a list in one of them. Write `extends` below the methods.

### Interfaces

An interface is a local table with its functions, each with a signature and no code. The checker takes the type of the same name from it:

```lua
-- clock.lua
local Clock = {} --: is_interface(Clock)
function Clock.get_time(time_zone)
	--: is(time_zone, String)
	--: returns(Number, Nil)
	--: returns(Nil, String)
end
Clock.clock_name = {} --: is_interface_field(Clock.clock_name, String)
Clock.set_time = {} --: is_interface_field(Clock.set_time, Optional(Function({ Number }, {})))

local AlarmClock = {} --: is_interface(AlarmClock); extends(AlarmClock, Clock)
AlarmClock.get_time = Clock.get_time
AlarmClock.clock_name = Clock.clock_name
AlarmClock.set_time = Clock.set_time
function AlarmClock.set_alarm(unix_seconds)
	--: is(unix_seconds, Number)
	--: returns()
end

local is_read_only = { [Clock.get_time] = true } --: is(is_read_only, Map(InterfaceMember, Boolean))
return { Clock = Clock, AlarmClock = AlarmClock, is_read_only = is_read_only }
```

```lua
local clocks = require("clock")
local clock = { clock_name = "Stopped", get_time = function() return 0, nil end } --: is(clock, clocks.Clock)
return clock
```

- `is_interface_field(Clock.clock_name, T)` declares a field that isn't a function, or a function that can be missing.
- `AlarmClock.get_time = Clock.get_time` says that it is the same member. `extends` has the same meaning as for other types, and needs each member of the other interface.
- A member has the type `InterfaceMember`. It can be a key, such as in a table with metadata, and can't be called.
- Members are declared at the top level of the file, once.

An interface can have type parameters, written as capital letters: `is_interface(Repository(T))`. It is then a type with parameters, as in "Generics": `Repository(String)` is one type, and `Repository(T)` in a function's signature is one for any `T`.

```lua
-- repository.lua
local Repository = {} --: is_interface(Repository(T))
function Repository.add(value)
	--: is(value, T)
	--: returns()
end
function Repository.find(position)
	--: is(position, Number)
	--: returns(Optional(T))
end
return { Repository = Repository }
```

```lua
-- memory_repository.lua
--: local repository = require("repository")
local memory_repository = {}
function memory_repository.create()
	--: returns(repository.Repository(T))
	local values = {} --: is(values, List(T))
	return {
		add = function(value) values[#values + 1] = value end,
		find = function(position) return values[position] end,
	}
end
return memory_repository
```

The composition root loads the implementation and hands the object on:

```lua
local memory_repository = require("memory_repository")
--: local repository = require("repository")
--: Song = { title = String }

local function add_each_value(target_repository, values)
	--: is(target_repository, repository.Repository(T)); is(values, List(T))
	--: returns()
	for _, value in ipairs(values) do
		target_repository.add(value)
	end
end

local songs = memory_repository.create() --: is(songs, repository.Repository(Song))
local first_song = { title = "One" } --: is(first_song, Song)
add_each_value(songs, { first_song })
local found_song = songs.find(1)
return found_song and found_song.title:upper()
```

- Members are fields, which can be assigned, so a parameter that a member uses is invariant: a `Repository(Single)` isn't a `Repository(Song)`.
- `extends` gives the parameters of the other interface: `extends(SongRepository, Repository(Song))`, or `extends(SortedRepository(T), Repository(T))`.
- A member that is shared with an interface that has parameters, `SongRepository.add = Repository.add`, has the types that `extends` says, so it needs that `extends`.
- A signature in an interface can only use the interface's parameters: a member can't have type parameters of its own.

### Files

```lua
-- shapes.lua
--: Point = { x = Number, y = Number }
local shapes = {}
function shapes.length(point)
	--: is(point, Point)
	return math.sqrt(point.x * point.x + point.y * point.y)
end
return shapes
```

Refer to another file's types through the local that holds the module:

```lua
local shapes = require("shapes")

local function longer(a, b)
	--: is(a, shapes.Point)
	--: is(b, shapes.Point)
	return shapes.length(a) > shapes.length(b)
end
return longer({ x = 1, y = 2 }, { x = 0, y = 1 })
```

A file's errors depend only on the file and what it requires, never on its users. Its types are therefore fixed once it has been checked: a user can't determine the item type of an unannotated list, or add a field to the module. What others can assign gets the type of its literal, `Boolean` for `on = false` and `String` for `mode = "idle"`, unless the file itself needs less than that. A constant that has to stay one text, as a pattern or the `kind` of a table, says so in a declared type. Files can't require each other in a cycle.

`require` of a file that returns nothing or `nil` gives `true`, as in Lua.

## Filled first

A table is filled, then put somewhere, and after that not changed through the name that it was filled by:

```lua
--: Page = { title = String, lines = List(String) }

local function page_of(text)
	--: is(text, String)
	local lines = {}
	local page = { title = "", lines = lines } --: is(page, Page)
	for line in text:gmatch("[^\n]+") do
		lines[#lines + 1] = line
	end
	return page
end
return page_of
```
```
main.lua:8:3: error: 'lines' is changed after it was put into a table
  6 |     local page = { title = "", lines = lines } --: is(page, Page)
    |                                ^^^^^^^^^^^^^ put there here
  8 |         lines[#lines + 1] = line
    |         ^^^^^^^^^^^^^^^^^
  help: change it before that
```

So what is in a page is changed through the page, and nobody has to look for other names of the same table. Either fill `lines` first and make `page` below the loop, or, if something has to find the page before it's complete, change it through what it's in: `page.lines[#page.lines + 1] = line` is allowed.

- **Put somewhere** is what is assigned to a field or an item, is an item of a table that is written out, or is added with `table.insert`. It doesn't matter whether that can be changed itself. Returning a table isn't that, and neither is putting it into itself.
- **Changed** is a table by an assignment to a field or item of it, or of anything in it, by a function defined in it, and by `table.insert`, `remove`, `sort` and `move`.
- One table can be in several places (`by_id[id], all[#all + 1] = one, one`), and be changed through each of them.
- All names of the table count, in all branches and rounds of loops: `local last = lines` is another name for it. A name that is read from where the table is put isn't: `local lines = page.lines`.
- Within one assignment there is no first and last, so `lines[1], page.lines = "a", lines` is allowed.

The rule holds for the locals of one function, and for tables that this function makes: a table that is written out, also in `setmetatable` or behind `or`. There is nothing to write for it, and no way to make an exception. It isn't about:

- **A table that is handed to a function,** which may put it somewhere, or change it after it was put: `add(lines)` counts as neither.
- **A function inside** that changes or puts a table of the function around it: it can run at any time, or never. Such a table is mostly one that goes on changing, as what a window shows. A local that a function inside assigns isn't looked at.
- **A table from elsewhere:** from a parameter, the result of a call, or read from a field or an item. It may have been somewhere before, which the code there doesn't show.
- **A part with a name of its own.** After `local first = lines[1]`, `first.text = "a"` is a change of what is in `lines`, which isn't noticed even if `lines` was put somewhere.

It judges by names, not by what a condition says. So a way that can't be taken counts as well: after `if is_new then all[1] = one end`, `if not is_new then one.count = 1 end` is refused.

## Readonly

Switched off (`mode` in `lua/annotated_lua/readonly.lua` is nil), as our code doesn't pass with it. Until it is on, `Mutable(T)` is allowed in annotations and means `T`.

When it is on, what an annotation names can't be changed through that place, however deep, unless it says `Mutable(...)`:

```lua
--: Line = { text = String, at = Number }
--: Song = { name = String, lines = Mutable(List(Mutable(Line))), first = Line }

local function rename(song, name)
	--: is(song, Mutable(Song)); is(name, String)
	--: returns()
	song.name = name
end
```

- Whoever has a `Song` can change nothing in it. Whoever has a `Mutable(Song)` can set its fields and change `lines`, but not what is in `first`.
- What a function in a table gives or changes when it's called is up to its own signature.
- A `List(Dog)` can be used as a `List(Animal)` where it's readonly, as nobody can put another animal into it there.
- Some places need no word, as the checker works out whether they are changed, and holds whoever they come from to it:
  - `self` in a function without a `returns`; with one, not mentioning `self` says that the method doesn't change it, and `is(self, Mutable(Song))` that it does
  - what `is` says of a local
  - what `is` says of a parameter whose function has its type from elsewhere, such as `is(f, Blur)` or where it's handed over, which says it already
- A local that gets another value starts again: what was in it before has no say in whether the new one can be changed.
- What a function without a signature gives out of its file can be changed there if nothing in its own file speaks against it. What is in such a list or map can't, without a word.

To list all places where `Mutable` is missing, without changing anything (with `--check`, to print the errors as if readonly were on):

    git ls-files -z '*.lua' | bin/pdog start=annotated_lua.run find_mutable.lua

## Files without types

In a file without types, such as the entry point of a process or a test, only the names are checked that it uses of types that checked files declare, so that a renaming leaves no old name there.

- **An error** is a field or method that is read, called or set and that none of the types it can be has; and a field that a table has too many. A table that is written where the type is asked for may have no other fields. One that is made elsewhere may, as it can serve several types, unless it lacks a field that has to be there: then the other one can be the old name of that.
- **Nothing else is an error:** a wrong type, a value that can be `nil`, a parameter without a type.
- **What is known** is what the checker infers. It knows nothing of a parameter, so a file that gets its objects as parameters needs `is` for them, as `lua/pdog_tests/looks/cases.lua` has. There, `is` is only used for the names.
- **Not noticed:** an old name in a table that another file made, a value that is loaded by a computed name, the name of an entry of a `Map`, and an old name that another type has that it can be.
- `dofile(root .. "/lua/linux.lua")` gives what that file returns, as `require` does, if the path is written out from "/lua/" on. So does `modules.require("web.hash")` in a file outside the sandbox, whatever the local before the dot is called.

`unchecked_names` in `lua/pdog/conventions.lua` lists the files where not even names are checked, each with the reason.

A module that runs in a sandboxed process says what it is handed with `is(platform, child.ModulePlatform(...))` (`lua/sandboxed_process/child.lua`). It is loaded by a computed name, so nothing notices if that is missing.

## Lua's library

What Lua and `lua/sandbox.lua` provide is declared in `lua/annotated_lua/lua_library.lua` as functions with empty bodies, which only the checker reads. What isn't declared there is refused.

```
function string.rep(text, count, separator)
	--: is(text, String); is(count, Number); is(separator, Optional(String))
	--: returns(String)
end
```

A function with several signatures is declared several times, each with another number of parameters. What no signature can say, such as that `error` never returns or that the pattern in a call decides what `string.match` gives, is in `lua/annotated_lua/library.lua`. `lua/annotated_lua/tests/library_test.lua` calls LuaJIT's own functions and compares what they take and give with the declarations.

`pcall(f)` takes a function without parameters and gives its first result. Its two ways to return are linked as those of any function:

```lua
local worked, number_or_why = pcall(function() return 5 end)
if not worked then error(number_or_why, 0) end
return number_or_why + 1
```

Its declaration says `returns(True, T); returns(False, LuaErrorMessage)`. `True` and `False` are the types of `true` and `false`. A `LuaErrorMessage` can be used as a `String`. So that it is always a text, `error` only takes a `String`, and the message of `assert` has to be a `String` or a `Number`, neither of them `nil`.

## Unsupported Lua

| | Instead |
|---|---|
| `goto` | `break`, `continue`, a function with `return` |
| metamethods, except `__index = C` in a class | a named function |
| `xpcall` | `pcall(f)` |
| `rawget`, `rawset`, `rawequal` | `t[k]`, `t[k] = v`, `==` |
| `select` | a list |
| coroutines | `create_step_function(f)` |
| `1LL`, `2i` | `Number` |
| weak tables through `__mode` | `weak_map()`, with weak keys. An entry whose value refers to its key, also indirectly or in a closure, is never garbage: LuaJIT has no ephemerons |
| generic classes | a function that returns a table of functions, annotated with a generic type |
| `ffi` | not available in checked files |

`create_step_function` and `weak_map` are defined in `lua/sandbox.lua`. It also replaces `table.sort` with a stable merge sort that raises an error if the list has a gap and tolerates an inconsistent comparison function.

## Known limitations

- List types don't express gaps. `table.concat` and `table.sort` raise an error at a gap.
- A parameter that is only passed on needs no type, so a mistake in its fields is reported at the caller of the outer function, or never if nothing calls it.
- Malformed patterns such as `("abc"):find("[")` aren't reported. A pattern is read where its type is one text: written in the call, in a local that isn't assigned again, or in a field whose type is that text. Captures of any other are `String` or `Number`, because `()` captures a position. A format has to be known in the same way.
- A table literal meant to be a `OneOf` needs an annotation if nothing before it determines its type, as in `self.state = { type = "idle" }` above the method that reads `self.state` as a `State`. The order also matters for a table literal without a type that is used both as a list and as a map: it is what it is first used as.

## Checking only what changed

`check.lua` keeps results in `~/.cache/pdog-check` (or below `$XDG_CACHE_HOME`), shared between checkouts and simultaneous runs, and only walks files whose result can differ. It can be deleted at any time. A result is kept under a hash of everything it depends on: the file's path and source, the checker, LuaJIT, which files its `require`s find, and the parts of those files that it used. So it is never out of date. Files with errors, and files in or above a `require` cycle, are walked in every run. `cache.lua` says what is deleted when.

The rest matters when changing the checker. A file depends on parts of the files it requires, not on all of them, so that adding a type to a widely required file doesn't walk all files that require it. `interface.lua` packs what others can reach of a checked file and divides it into units, such as one per type or returned field. The walk of a file learns about a required file in only three ways, each recorded by `hand_out` in `checker.lua`:

1. the value of `require` (`uses.lua` finds which fields are read; any other use of the value means all of the file)
2. types by name, `module.Name`
3. what the required file knows of the types of others (`known_files`)

**A new way to learn about another file has to be recorded in `hand_out`, or make the file depend on all of it (`*`).** Otherwise results go out of date, which shows as a wrong "0 errors".

Why depending on units is sound:

- The walk is deterministic and reads only the source and objects of other files, reached in those three ways.
- From one object it reaches others only through references in the packed list. Every reference is in its unit's stream, and the unit it leads to is an edge of that unit. So all that the walk can reach is in the units reachable by edges.
- A stream names each object that it refers to, by unit and number, so equal streams also mean the same identity of objects, which matters as types are compared by identity.
- A field read only looks at that field and at the rest of the table (unit `=`), never at other fields.
- A reference to the returned table from inside its file, such as a method's `self`, leads to the unit of all field names (`=*`).
- A variable below a field of a table must not lead back to the table, or it would reach all fields; what is packed instead is a `shown`, which only has what error messages say.

So checking a file must not change the types of another one. `closing.lua` closes all that others can reach. Two things do add to foreign types, `extends` and the relations between type parameters (`goes` in `generics.lua`): they are taken back when a file is packed and added again when it is unpacked.

`lua/annotated_lua/tests/kept_test.lua` is the test for all of this.

## In an editor

`lua/annotated_lua/helper.lua` is the checker for open texts, as a `LanguageAssistant` (`lua/writing/language_assistant.lua`): problems, types, definitions and uses, with unsaved texts counting over the files on disk.

- **Language server:** an editor starts `bin/luajit lua/pdog/start.lua start=annotated_lua.serving_editor`, which speaks the Language Server Protocol over standard input and output. Linux only.
- Problems are only told for open files, as a `LanguageAssistant` has no way to tell others.

### VS Code

`lua/vscode_extension/extension.lua` is an extension for VS Code 1.100 or later. For each opened folder that has `lua/annotated_lua/serving_editor.lua`, it starts that folder's own server, so each checkout is checked by its own rules. As this runs a program of the folder, it does nothing until the folder is trusted.

1. `bin/pdog start=annotated_lua.run extension.lua pdog-lua.vsix`
2. `code --install-extension pdog-lua.vsix`
3. Open the folder of the repository itself, not one above or below it, and trust it.

After a change of the extension, do 1 and 2 again, with `--force` on 2. After a change of the checker, run "Developer: Reload Window". Errors are under "Output", "Pandora's Glass Lua". To remove it: `code --uninstall-extension rhizone.pdog-lua`.

## Writing types in

    git ls-files -z '*.lua' | bin/pdog start=annotated_lua.run write_types.lua lua/ui/interaction_state.lua                     # writes these files
    git ls-files -z '*.lua' | bin/pdog start=annotated_lua.run write_types.lua --check --say all lua/ui/interaction_state.lua   # only says what it would write and leave out

It adds the inferred types of parameters and results to named functions that don't state them. It only names types that the file or one it requires declares, and writes nothing where several fit or none does; `--say all` says why. Results of which more than one can be `nil` need several `returns` lines, written by hand. With `--results` it only writes `returns`.

## Formatting

    bin/pdog start=annotated_lua.run format.lua lua/text/editor.lua           # writes these files
    bin/pdog start=annotated_lua.run format.lua --check lua/text/editor.lua   # only says which would change, and fails if one would

`all.lua` formats all files (with `--check`, only checks them) once `formatting.is_on` in `lua/pdog/conventions.lua` is true. It stays false until all files are formatted in a commit of their own. After that commit, run `lua/web/codecs_from_annotations/write_codecs.lua`, `lua/gpu/from_khronos/write_bindings.lua` and `lua/bind/from_headers/write_bindings.lua`, as what they write has hashes of sources.

A file is only written if its tree, annotations, comments and LuaJIT bytecode stay the same, formatting it again changes nothing, and nobody changed it meanwhile (on Windows, a change in the last instant can be lost). The style is `lua/formatting/repository.lua`. After a change of the syntax, `bin/pdog start=annotated_lua.run places.lua` (about three minutes) says which places of the grammar the style doesn't answer.

## Our conventions

`conventions` in `lua/pdog/conventions.lua` is what this repository demands of its declarations. These aren't rules of the type checker and hold for no other code. Each convention has a list of exceptions in `data/conventions/`: what broke it when it began. An entry that no longer applies is an error, so the lists only get shorter unless somebody adds to one, which shows in the diff. `--shorten` prints a list without what no longer applies:

    git ls-files -z '*.lua' ':!bin/lua' | bin/pdog start=annotated_lua.run check_names.lua --shorten data/conventions/repeated_members.txt > shorter.txt   # types and members
    git ls-files -z '*.lua' ':!bin/lua' | bin/pdog start=annotated_lua.run check.lua --shorten data/conventions/undeclared_functions.txt --all > shorter.txt   # the other three

The conventions about names, functions and interfaces don't hold for files that a program of ours made. Those about names and interfaces don't hold for the files in `named_by_others` either, as their names aren't ours.

**A type name and a member name are each declared once.**

- A type is the same as another where the code names it: `--: local Rect = shapes.Rect`.
- A member is the same as that of another type where `extends` says that its type is one of those, directly or over others.
- `extends` can't express these: the text that tells the cases of a `OneOf` apart (`is = "key"`), a field that is optional in only one of the two types, a field with a narrower type, and one that is a `Method` in one type and a `Function` in the other. A field can't be named as a type either (`x = Point.x`). New code that needs this adds to the list; so does a file that gets types for the first time, for names that it already uses, and a rename that gives fields with the same meaning the same name. A type or field that is made up then needs a name of its own.

**A function that other files get has declared types** for each parameter and for its results. Otherwise, a mistake in its body becomes what the others are checked against:

    lua/a.lua:2:10: error: other files get 'P.take', but its results have no declared type: add --: returns(...)

- Other files get what the type of the returned value leads to: the returned function, a function in the returned table or in a table in that, and the methods and fields of each class of which they get an instance, also as a result, in a declared type or as the argument of a callback.
- A signature at the top of the function declares its types, and so does the type that its place has: `is(name, Finder)`, or a declared type of the table or field that it is put into. `returns()` says that it returns nothing. A function that is written as an argument needs nothing.
- `extends(Queue, Sized)` doesn't declare the methods of `Queue`: they are compared with those of `Sized`, but others see what was inferred.
- What is in results that aren't declared isn't reported by itself, except for classes: once the results are declared, it is compared with their type.
- An entry of the list (`file: name name`, `return` for a returned function without a name) covers all that a function lacks, and all functions of that name in the file.

**A type with functions is declared as an interface or as data,** if another file creates an object of it. The types alone don't tell the two apart: a menu item with a callback is data.

- An interface is declared as code ("Interfaces"). `--: is_data_type(MenuItem)` says that a type is data, such as options, or what a constructor gets.
- Functions count that are in the fields of the type, also in lists and in records without a name. Those in a type with a name of its own count for that type.

**Only the composition root loads implementations,** which is `lua/pdog/startup/`, in the web page `lua/browser_client/startup/`, `lua/linux.lua` and `lua/windows.lua` ([program.md](program.md), "Structure"), and for a test the test itself (`lua/pdog_tests/`). An implementation is a file that creates an object of an interface that another file declares:

    lua/a.lua:1:15: error: 'lua/system_clock.lua' implements Clock, so only the composition root can load it: take the object as an argument

- A file creates an object where a new table or an instance of a class gets the type: from an annotation, a parameter, a result, or a type that `extends` the interface. Passing an object on isn't creating one.
- `require` in an annotation only names types and doesn't count.
- It doesn't find an implementation in the file that declares the interface, in a file without types, or of an interface that isn't declared as one yet.

## Implementation and tests

Inference is Simple-sub (Parreaux, "The Simple Essence of Algebraic Subtyping", ICFP 2020), extended with mutable fields, nominal types and flow-sensitive narrowing. Comments in the source cite the sources of the individual rules. No proof covers the combination. "Filled first" is checked by itself, after the types (`filled.lua`).

The tests are in `lua/annotated_lua/tests/`, each run with `bin/pdog start=annotated_lua.run tests/NAME_test.lua`:

- `all.lua` of the checker runs the written cases every time. They have to stay within seconds.
- Tests on random programs, and those that take too long, run every night on GitHub (`tests/all.lua`, `.github/workflows/random-tests.yml`), with a new seed each time. A failure prints the seed and the program, to be made a written case. `SEED=<seed> bin/pdog start=annotated_lua.run tests/all.lua` repeats a run; it needs `git` and uses at most a quarter of the cores.
- `attack_test.lua` guards against the checker becoming unsound again: programs written to get something unsound past it (`attacks.lua`), each with the outcome it must have. It takes a few seconds.
- `kept_test.lua` guards "Checking only what changed": after each step of edits to a made-up repository, runs with and without cache and other processes have to print the same. `cache_test.lua` guards `cache.lua`.
- `planted_test.lua` plants a mistake in one file of each folder and fails if `check.lua` doesn't find it, as the other tests give the checker programs of their own.
