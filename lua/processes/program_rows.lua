-- What runs, as a list that can be followed (search.item_list): a row for each running program, with what it uses now.
--
--   Listing: as search.item_list's, of these rows. It measures only while it's followed, and then tells the rows whose numbers are others than the last time
--   Row: key, name, properties: as search.item_list's. The functions are processes.running_program's, for the program with what it has started:
--     pause, go_on: nil where it can't be paused. ask_to_end, end_now
--   Properties, of which a row has those that are known:
--     desktop_file_id: the name of its application's desktop entry, without ".desktop"
--     command: what it was started with. It can have private things in it. process_number. parent_key: of the one that started it. user_name: whose it is. state: "running", "waiting", "paused", "ended"
--     started_at: a time. processor_share: of one processor since the time before, so 2 is two of them in full. memory_bytes: its own, without what others would have to load anyway
--     read_bytes_per_second, written_bytes_per_second: from and to disks since the time before. read_bytes, written_bytes: since it began
--     started_count: how many programs that it started, or that those started, still run; not there if none
local listing = require("search.item_list")
local property = require("search.property")
local results = require("results")

--: local Running = results.Operation
--: local Nothing = results.NoValue
local Row = {} --: is_interface(Row)
Row.key = {} --: is_interface_field(Row.key, results.Key(String))
Row.name = {} --: is_interface_field(Row.name, String)
Row.properties = {} --: is_interface_field(Row.properties, List(property.Property))
Row.pause = {} --: is_interface_field(Row.pause, Optional(Function({ results.ResultCallback(Nothing) }, { Running })))
Row.go_on = {} --: is_interface_field(Row.go_on, Optional(Function({ results.ResultCallback(Nothing) }, { Running })))
function Row.ask_to_end(on_program_row_ask_to_end_result)
	--: is(on_program_row_ask_to_end_result, results.ResultCallback(Nothing))
	--: returns(Running)
end
function Row.end_now(on_program_row_end_now_result)
	--: is(on_program_row_end_now_result, results.ResultCallback(Nothing))
	--: returns(Running)
end
--: extends(Row, listing.Row)
--: Changes = {
--:   changed_rows = List(Row),
--:   removed_keys = List(String),
--: }
local Listing = {} --: is_interface(Listing)
function Listing.list(on_program_listing_list_result)
	--: is(on_program_listing_list_result, results.ResultCallback(results.ListPage(Row)))
	--: returns(Running)
end
function Listing.find_row_by_key(program_row_key, on_program_listing_find_row_by_key_result)
	--: is(program_row_key, results.Key(String))
	--: is(on_program_listing_find_row_by_key_result, results.ResultCallback(Optional(Row)))
	--: returns(Running)
end
Listing.subscribe_to_changes = {} --: is_interface_field(Listing.subscribe_to_changes, Optional(Function({ results.EventListener(Changes) }, { Running })))

local program_rows_interface_function_effects = {
	[Row.pause] = { is_safe_to_repeat = true },
	[Row.go_on] = { is_safe_to_repeat = true },
	[Row.ask_to_end] = { is_safe_to_repeat = true },
	[Row.end_now] = { is_safe_to_repeat = true, destroys_irrecoverably = true },
	[Listing.list] = { changes_nothing_observable = true },
	[Listing.find_row_by_key] = { changes_nothing_observable = true },
	[Listing.subscribe_to_changes] = { changes_nothing_observable = true },
}
--: is(program_rows_interface_function_effects, Map(InterfaceMember, results.InterfaceFunctionEffects))

return { Row = Row, Listing = Listing, program_rows_interface_function_effects = program_rows_interface_function_effects }
