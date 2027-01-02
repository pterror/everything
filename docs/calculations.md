# Calculations and tables

Not built. Quotes are the user's own words, from January 2, 2027. The rest is a proposal by an LLM from that conversation.

"spreadsheets are just like really shitty programming + objects", and "arent spreadsheets made up". So pdog has no spreadsheet and no sheet to go to. It has lists, numbers and calculations that use them, and they work wherever somebody
is: in a note, on a board, beside the files of a folder. A spreadsheet is a file format that pdog can open.

## Calculating

- **Nobody has to write code.** On "typed code": "eww". On having to type `=` first: "stumbling into a tripping hazard before even starting".
- **A calculation is a function with its arguments, kept as structured data,** the same as a step of an automation ([backlog.md](backlog.md), "Automation and putting programs together"). It runs again when something it
  uses changes. An action that changes something, such as moving files, never runs again by itself.
- **It starts at the value.** Somebody points at a number, or selects it, and presses `*`. A toolbar, the menu and the input bar offer the same functions; which buttons are shown is a matter of "sensible defaults". On a touchscreen,
  a tap shows the toolbar. While there is a text cursor, `*` types a star.
- **Empty places:** a function shows a place for each argument that is missing. It's filled by typing, or by clicking a value that is already there. While a place waits to be filled, clicking a value means that value; otherwise it's an
  ordinary click. A calculation with empty places isn't an error, and what doesn't depend on them keeps working (Hazel calls them typed holes).
- **The result is a value too,** so it offers the same functions.
- **Functions are found by name** in the input bar, such as "monthly payment", "compound interest" or "quadratic formula". The labels of the places say the unit and the period, such as "interest per year, in %", because a wrong
  guess there gives a believable wrong result.
- **Exceptions and cases:** leaving "Rent" out of a list changes its total. An "if" is a list split in two, as in automation.
- **Any place can be the unknown one:** typing the wanted result while an argument is empty looks for that argument.
- None of this is specific to numbers. A function that needs a picture has a place for a picture.

## Tables

- **A table, its total and its chart are objects of their own.** "I LOVE WHEN MY FREEFORM TABLE GROWS AND EATS ITS OWN SUMMARY" can't happen then, and a chart can be below the table, beside it or in another window.
- **Snapping to a table:** "snapping to sides of table". A single result goes below its column, and one value for each row goes on the right as a new column. It then moves and grows with the table. Pulling it off changes where it is and
  not what it calculates.
- **References are to things and not to positions.** A column of the same table means the value in this row, and anything else means that one thing, so nothing is filled down and there is no `$`. What was deleted can be put back, and the
  calculation works again.
- **A running balance** is the sum of everything up to this date, and entries of one day count in the order they were added. "The row above" would change its meaning when the table is sorted.
- **Types come from the data:** "computers when they are given the superpower of look at the fucking data". A table that somebody types takes anything. What was typed is always kept, and what it was recognized as is stored beside it as a
  guess that can be corrected. The whole column counts for a guess, so that the gene `MARCH1` doesn't become a date. `555-1234` isn't calculated.
- **Using it again:** "because GOD FORBID you can actually reuse your fucking sheet". A copy knows what it was copied from, and what is changed in it becomes the parameters of a template (backlog.md, "Templates from copy-and-edit").
- **Large tables:** "mfw when doing thing on 1 billion row spreadsheet table is slow when relational, column stores, data lakes, etc are right there". Where the rows are is an implementation of the table interface. It takes a whole
  query as data (filter, join, group, aggregate, sort), and each implementation runs it in its own way. Only a calculation that calls other Lua goes through all rows in Lua. Today `tables.table` can only read and count rows, so
  `tables.group` reads every row, also of an SQLite table.

## Spreadsheet files

They need cell positions, `$` and the functions of Excel, and have to be calculated as Excel does. As in the user's project upcell, cells have identities, and a layer above maps these to positions, so the code that calculates is the same.
Today formulas aren't calculated: saving drops their results until Excel or LibreOffice recalculates them ([documents.md](documents.md)).

## What else this makes possible

From the user, "some of them /jjj": "graphing calculator (2d/3d)", "polyhedra viewer", "cas", "more games/puzzles", and "subsuming geogebra out of boredom /hj". None needs an app of its own.

- **Graphs:** a function with one empty place has a curve, and with two a surface. Showing it is an action, or every unfinished `×` would draw a line.
- **Polyhedra:** a function whose result is a 3D model. upcell has code for Schläfli symbols.
- **Geometry** is on boards: "Midpoint" has places for two points, and what depends on a point follows when it's dragged. Dragging a result looks for the arguments, and the person says which of them stays. Where a line cuts a circle twice, each
  point continues as the closest new one; a better way can replace this later ("breadth over depth for now /j"). GeoGebra's files are ZIPs with XML.
- **Sliders:** dragging any number changes it.
- **Exact algebra (CAS)** is an interface. A library gets a calculation and returns one, and pdog's own structure stays what is stored. "ALL HAIL OUR LORD AND SAVIOR *LIBRARIES*":
  - SymEngine (MIT, C++) first. Its C interface has derivatives and expanding but not solving, which the library has for polynomial, rational and trigonometric equations. Proposed: add it to their C interface and keep it as a patch until
    they take it. Not known: whether it can integrate.
  - Giac (GPL 3, or a paid license), which GeoGebra uses: "probably low prio".

## Order of work

1. Tables whose rows are in a storage of their own, with queries as data. Needs steps 1 and 2 of [stored_values.md](stored_values.md).
2. Functions with empty places, which automation and the UI need too ([changeable_ui.md](changeable_ui.md)).
3. Calculations in formatted text and on boards, then tables with results that snap to them.
4. Calculating spreadsheet files.
5. Graphs, geometry and algebra.
