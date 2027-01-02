-- Terminals, in which programs run that need one, and go on when nobody looks.
--
--   Terminals: of one place, such as this computer or a session of tmux
--     list(told): those that are there, also those whose program has ended, until they are removed
--     start(new, told): done once the program runs. That it's a program that ends at once shows later
--     follow_list(follower): hears all of them, again after each change of which there are and what they are called
--   Terminal:
--     name: for people. Several can have the same one
--     follow(follower): hears first what is seen now, then each change of it, and what happens besides. Several can follow at once. After an interruption
--       it's again all of what is seen. Not everything that was seen in between is told, only what is seen in the end
--     read_screen(told): what is seen now
--     type_text(typed, told): as keys would, one after the other, without anything around it. Done once it's on its way to the program, which doesn't say that it has
--       read it. It fails if there are characters in it that no key types, such as an escape
--     press(press, told): one key
--     paste(paste, told): text that is there already, which programs can tell from typing. Its control characters are left out. It fails if the program can't tell, so
--       that each line would do what Enter does, unless may_run_lines
--     point(point, told): with the pointer. Nothing happens if the program doesn't care, which Screen.takes_pointer and takes_wheel say before. nil where that can't be handed on
--     tell_focus(focus, told): whether somebody has it in front of them, for programs that care. nil where that can't be handed on
--     resize(size, told): for everybody who looks: a program has one size. nil where somebody else decides
--     rename(name, told), remove(told): not now, while its program runs. ask_to_end(told): as when a window is closed; done once that is said, not once it has
--       ended, as some go on. end_now(told)
--     history: what has scrolled away, nil if nobody keeps it. list_lines(told): the newest first. forget(told): all of it, for good. nil if that can't be
--     is_same_as(other)
--   Happening.discriminator:
--     "seen": screen
--     "rang": it wants to be noticed. "notified": it says why, with a title or ""
--     "command ended": in a shell that marks its commands. exit_code: nil if it doesn't say
--     "wants to copy": the program would have the text in the clipboard. Nobody else has done that yet: whoever hears it decides. What it can't do is read it

--   Ending.discriminator: "returned": exit_code. "was ended": by a signal, with its number. "unclear": the way to it was lost, so it may still run, or nobody has said
--   Screen: columns, rows: a list as long as the terminal is high. A row that is the same table as in the one before is unchanged
--     cursor: nil if it isn't shown. title, directory: what the program says of itself, "" if nothing. Anybody can write anything there
--     takes_pointer, takes_wheel: whether the program wants to know. Without the first, the pointer is there to select text, and without the second, the wheel to look at
--       the history. knows_pasting: whether it can tell what was pasted
--     is_whole_page: a program such as an editor has all of it, and nothing scrolls away
--     colors: that the program has changed
--     waits_for: "a command": a shell that marks its prompts says so. "a password": what is typed isn't shown. nil: it's busy, waits for something else, or nobody knows
--     progress: how far it is, for programs that say so. percent: nil if it doesn't know
--     ending: nil while it runs. What was seen last stays
--   Row: goes_on: the next one is still the same line. shown_columns: up to where there's anything to see
--   Line: as it was written, however wide the terminal was
--   Stretch, Mark, Look: as terminals.cell_rows and terminals.looks have them. link: only http, https and mailto. The text over it can say anything, so whoever
--     opens it has to show where it leads
--   Color: "numbered": from the terminal's 256; the first 16 are a matter of taste. "exact": 0 to 255 each. Those of a Screen are 0xRRGGBB
--   Press: a character is what the key types without Ctrl, Alt and Super, so "A" for Shift+A
--   Point: column, row: from 1; x, y: how far into that cell, from 0 to 1. button: that is held or let go, nil for a move without one
--   Picture: with its upper left corner in this row. data: the same table for the same one. "png": bytes is the file; "rgb", "rgba": 8 bits each. part: of it, in its own pixels
--   NewTerminal: words: the program and what it's given. directory: absolute, there, where it runs. environment: besides what programs get there anyway. unclear_codes: what
--     it returns if it isn't the program that has ended, and why: terminals.places
local results = require("results")

--: local Running = results.Operation
--: local Nothing = results.NoValue
--: Numbered = { discriminator = "numbered", number = Number }
--: Exact = { discriminator = "exact", red = Number, green = Number, blue = Number }
--: Color = OneOf(Numbered, Exact)
--: Underline = OneOf("none", "single", "double", "curly", "dotted", "dashed")
--: Look = { is_bold = Boolean, is_faint = Boolean, is_italic = Boolean, underline = Underline, is_blinking = Boolean, is_inverse = Boolean, is_hidden = Boolean, is_struck = Boolean, is_overlined = Boolean, text_color = Optional(Color), back_color = Optional(Color), underline_color = Optional(Color), link = Optional(results.Content(String)) }
--: MarkKind = OneOf("prompt", "typed", "output", "ended")
--: Mark = { discriminator = MarkKind, column = Number, exit_code = Optional(Number) }
--: Part = { x = Number, y = Number, width = Number, height = Number }
--: Stretch = { text = results.Content(String), column = Number, cells_per_character = Number, is_one_character = Boolean, look = Look }
--: KeyName = OneOf("enter", "tab", "escape", "backspace", "delete", "insert", "left", "right", "up", "down", "page_up", "page_down", "home", "end", "menu", "f1", "f2", "f3", "f4", "f5", "f6", "f7", "f8", "f9", "f10", "f11", "f12")
--: Character = { discriminator = "character", text = results.Confidential(String) }
--: Named = { discriminator = "named", name = KeyName }
--: Key = OneOf(Character, Named)
--: Press = { key = Key, has_shift = Boolean, has_ctrl = Boolean, has_alt = Boolean, has_super = Boolean }
--: Button = OneOf("left", "middle", "right")
--: PointKind = OneOf("press", "release", "move", "wheel_up", "wheel_down", "wheel_left", "wheel_right")
--: Point = { discriminator = PointKind, button = Optional(Button), column = Number, row = Number, x = Number, y = Number, has_shift = Boolean, has_ctrl = Boolean, has_alt = Boolean }
--: Size = { columns = Number, rows = Number, cell_width_pixels = Optional(Number), cell_height_pixels = Optional(Number) }
--: PictureKind = OneOf("png", "rgb", "rgba")
--: PictureData = { kind = PictureKind, width = Number, height = Number, bytes = results.Content(String) }
--: Picture = { column = Number, columns = Number, rows = Number, part = Part, shift_x_pixels = Number, shift_y_pixels = Number, is_below_text = Boolean, data = PictureData }
--: Row = { stretches = List(Stretch), shown_columns = Number, goes_on = Boolean, marks = List(Mark), pictures = List(Picture) }
--: Line = { stretches = List(Stretch), columns = Number, marks = List(Mark) }
--: CursorShape = OneOf("block", "underline", "bar")
--: Cursor = { column = Number, row = Number, shape = CursorShape, blinks = Boolean }
--: Returned = { discriminator = "returned", exit_code = Number }
--: WasEnded = { discriminator = "was ended", signal = Number }
--: EndUnclear = { discriminator = "unclear", error_message = String }
--: ExitStatus = OneOf(Returned, WasEnded, EndUnclear)
--: PaletteColor = { number = Number, red_green_blue = Number }
--: ChangedColors = { text = Optional(Number), back = Optional(Number), cursor = Optional(Number), palette = List(PaletteColor) }
--: Awaited = OneOf("a command", "a password")
--: WayState = OneOf("going", "failed", "paused")
--: Progress = { state = WayState, percent = Optional(Number) }
--: Screen = { columns = Number, rows = List(Row), cursor = Optional(Cursor), title = results.Content(String), directory = results.Content(String), is_whole_page = Boolean, takes_pointer = Boolean, takes_wheel = Boolean, knows_pasting = Boolean, colors = ChangedColors, waits_for = Optional(Awaited), progress = Optional(Progress), ending = Optional(ExitStatus) }
--: Seen = { discriminator = "seen", screen = Screen }
--: Rang = { discriminator = "rang" }
--: Notified = { discriminator = "notified", title = results.Content(String), text = results.Content(String) }
--: CommandEnded = { discriminator = "command ended", exit_code = Optional(Number) }
--: WantsToCopy = { discriminator = "wants to copy", text = results.Content(String) }
--: Focus = { is_in_front = Boolean }
--: Happening = OneOf(Seen, Rang, Notified, CommandEnded, WantsToCopy)
--: Typed = { text = results.Confidential(String) }
--: Paste = { text = results.Content(String), may_run_lines = Boolean }
local History = {} --: is_interface(History)
function History.list_lines(on_history_list_lines_result)
	--: is(on_history_list_lines_result, results.ResultCallback(results.ListPage(Line)))
	--: returns(Running)
end
History.forget = {} --: is_interface_field(History.forget, Optional(Function({ results.ResultCallback(Nothing) }, { Running })))
local Terminal = {} --: is_interface(Terminal)
Terminal.name = {} --: is_interface_field(Terminal.name, String)
function Terminal.is_same_as(other_terminal)
	--: is(other_terminal, Terminal)
	--: returns(Boolean)
end
function Terminal.follow(terminal_follow_event_listener)
	--: is(terminal_follow_event_listener, results.EventListener(Happening))
	--: returns(Running)
end
function Terminal.read_screen(on_terminal_read_screen_result)
	--: is(on_terminal_read_screen_result, results.ResultCallback(Screen))
	--: returns(Running)
end
function Terminal.type_text(typed_terminal_input, on_terminal_type_text_result)
	--: is(typed_terminal_input, Typed)
	--: is(on_terminal_type_text_result, results.ResultCallback(Nothing))
	--: returns(Running)
end
function Terminal.press(terminal_key_press, on_terminal_press_result)
	--: is(terminal_key_press, Press)
	--: is(on_terminal_press_result, results.ResultCallback(Nothing))
	--: returns(Running)
end
function Terminal.paste(terminal_paste, on_terminal_paste_result)
	--: is(terminal_paste, Paste)
	--: is(on_terminal_paste_result, results.ResultCallback(Nothing))
	--: returns(Running)
end
Terminal.tell_focus = {} --: is_interface_field(Terminal.tell_focus, Optional(Function({ Focus, results.ResultCallback(Nothing) }, { Running })))
Terminal.point = {} --: is_interface_field(Terminal.point, Optional(Function({ Point, results.ResultCallback(Nothing) }, { Running })))
Terminal.resize = {} --: is_interface_field(Terminal.resize, Optional(Function({ Size, results.ResultCallback(Nothing) }, { Running })))
Terminal.rename = {} --: is_interface_field(Terminal.rename, Optional(Function({ String, results.ResultCallback(Nothing) }, { Running })))
function Terminal.ask_to_end(on_terminal_ask_to_end_result)
	--: is(on_terminal_ask_to_end_result, results.ResultCallback(Nothing))
	--: returns(Running)
end
function Terminal.kill_process(on_terminal_kill_process_result)
	--: is(on_terminal_kill_process_result, results.ResultCallback(Nothing))
	--: returns(Running)
end
function Terminal.remove(on_terminal_remove_result)
	--: is(on_terminal_remove_result, results.ResultCallback(Nothing))
	--: returns(Running)
end
Terminal.history = {} --: is_interface_field(Terminal.history, Optional(History))
--: Variable = { name = String, value = results.Confidential(String) }
--: UnclearCode = { exit_code = Number, why = String }
--: NewTerminal = { name = String, program_and_arguments = List(String), directory = String, environment = List(Variable), size = Size, unclear_codes = List(UnclearCode) }
local Terminals = {} --: is_interface(Terminals)
function Terminals.list(on_terminals_list_result)
	--: is(on_terminals_list_result, results.ResultCallback(List(Terminal)))
	--: returns(Running)
end
function Terminals.start(new_terminal, on_terminals_start_result)
	--: is(new_terminal, NewTerminal)
	--: is(on_terminals_start_result, results.ResultCallback(Terminal))
	--: returns(Running)
end
function Terminals.follow_list(terminals_follow_list_event_listener)
	--: is(terminals_follow_list_event_listener, results.EventListener(List(Terminal)))
	--: returns(Running)
end

local terminal_interface_function_effects = {
	[History.list_lines] = { changes_nothing_observable = true },
	[History.forget] = { is_safe_to_repeat = true, destroys_irrecoverably = true },
	[Terminal.follow] = { changes_nothing_observable = true },
	[Terminal.read_screen] = { changes_nothing_observable = true },
	[Terminal.tell_focus] = { is_safe_to_repeat = true },
	[Terminal.resize] = { is_safe_to_repeat = true },
	[Terminal.rename] = { is_safe_to_repeat = true },
	[Terminal.ask_to_end] = { is_safe_to_repeat = true },
	[Terminal.kill_process] = { is_safe_to_repeat = true, destroys_irrecoverably = true },
	[Terminal.remove] = { is_safe_to_repeat = true, destroys_irrecoverably = true },
	[Terminals.list] = { changes_nothing_observable = true },
	[Terminals.follow_list] = { changes_nothing_observable = true },
}
--: is(terminal_interface_function_effects, Map(InterfaceMember, results.InterfaceFunctionEffects))

-- The keys of KeyName, by the name that a key has in a key event.
local TERMINAL_KEY_NAMES_BY_KEY_NAME = { enter = "enter", tab = "tab", escape = "escape", backspace = "backspace", delete = "delete", insert = "insert", left = "left", right = "right", up = "up", down = "down",
	page_up = "page_up", page_down = "page_down", home = "home", ["end"] = "end", menu = "menu", f1 = "f1", f2 = "f2", f3 = "f3", f4 = "f4", f5 = "f5", f6 = "f6", f7 = "f7", f8 = "f8", f9 = "f9",
	f10 = "f10", f11 = "f11", f12 = "f12" }
--: is(TERMINAL_KEY_NAMES_BY_KEY_NAME, Map(String, KeyName))

return { History = History, Terminal = Terminal, Terminals = Terminals, terminal_interface_function_effects = terminal_interface_function_effects,
	TERMINAL_KEY_NAMES_BY_KEY_NAME = TERMINAL_KEY_NAMES_BY_KEY_NAME }
