-- listed_sounds.listing({ tools, graph, windows, called }) -> the pdog.sound_rows Listing of what gives and takes sound.
--   graph: what gives and takes sound (audio_io.sound_graph.SoundGraph): its look, follow and disconnect are all that is used of it
--   windows(told): told(the windows of all programs), or told(nil) where the desktop doesn't say them
--   called(names) -> what a program's desktop entry calls it, or nil; names: applications.icon_files'
-- listed_sounds.thing_key(key) -> the key that the row's first thing has in the graph, of a row's key
--
-- It follows the graph only while it's followed itself, and then looks again whenever that says that something is different, and tells the rows that are others than
-- before. Nothing tells when the title of a window changes, so while it's followed it also asks for the titles again and again.
local icon_files = require("applications.icon_files")
local other_windows = require("wayland.other_windows")
local property = require("search.property")
local results = require("results")
local sound_connections = require("pdog.sound_connections")
local sound_rows = require("pdog.sound_rows")
local sound_graph = require("audio_io.sound_graph")

local M = {}

--: local Running = results.Operation
--: local Nothing = results.NoValue
--: local Row = sound_rows.Row
--: local Changes = sound_rows.Changes
--: local Listing = sound_rows.Listing
--: Options = {
--:   tools = results.EventLoop,
--:   graph = sound_graph.SoundGraph,
--:   windows = Function({ Function({ Optional(List(other_windows.WindowIdentity)) }, {}) }, {}),
--:   called = Function({ icon_files.Names }, { Optional(String) }),
--: }
--: is_data_type(Options)
-- sign: another one when the row is another.
--: Known = {
--:   row = Row,
--:   sign = String,
--: }

-- How many rows are told or listed at once, as each is written for who follows from afar.
local PART = 32
local KINDS = { program = "app", device = "device", monitor = "monitor" } --: is(KINDS, Map(String, String))

-- A key is part of an address, so it has letters, digits, "." and "-" as they are, and every other byte as "_" and two digits.
local function key_of(thing_key)
	--: is(thing_key, String)
	--: returns(String)
	return (thing_key:gsub("[^%w.-]", function(one) return ("_%02x"):format(one:byte() or 0) end))
end

function M.thing_key(key)
	--: is(key, String)
	--: returns(String)
	return (key:gsub("_(%x%x)", function(digits) return string.char(tonumber(digits, 16) or 0) end))
end

local function text(name, value)
	--: is(name, String); is(value, String)
	--: returns(property.TextProperty)
	local own = { discriminator = "text", name = name, text = value } --: is(own, property.TextProperty)
	return own
end

-- The graph without what an app put there for its own use, and without what is remembered: only what is there.
local function others_of(graph)
	--: is(graph, sound_connections.Graph)
	--: returns(sound_connections.Graph)
	local out, has = { things = {}, lines = {}, remembered = {} }, {} --: is(out, sound_connections.Graph); is(has, Set(String))
	for _, one in ipairs(graph.things) do
		if one.kind ~= "internal" then out.things[#out.things + 1], has[one.key] = one, true end
	end
	for _, line in ipairs(graph.lines) do if has[line.from] and has[line.to] then out.lines[#out.lines + 1] = line end end
	return out
end

function M.listing(options)
	--: is(options, Options)
	--: returns(Listing)
	local tools, views = options.tools, options.graph
	local known = {} --: is(known, Map(String, Known))
	local is_listed = false
	local followers = {} --: is(followers, List(results.EventListener(Changes)))
	local following = nil --: is(following, Optional(Running))
	-- The windows that the rows were last made with.
	local window_identities_of_rows = nil --: is(window_identities_of_rows, Optional(List(other_windows.WindowIdentity)))

	local function disconnect(members, name)
		--: is(members, Set(String)); is(name, String)
		--: returns(Function({ results.ResultCallback(Nothing) }, { Running }))
		return function(told)
			--: is(told, results.ResultCallback(Nothing))
			local running, is_over = nil, false --: is(running, Optional(Running))
			local function fail(why)
				--: is(why, String)
				--: returns()
				told(results.failed("Can't disconnect “" .. name .. "”: " .. (why:gsub("%.$", "")) .. "."))
			end
			running = views.read_graph(function(looked)
				if is_over then return end
				if looked.discriminator ~= "done" then
					is_over = true
					return fail(results.error_message_from_result(looked))
				end
				local lines = others_of(sound_connections.graph_of(looked.value)).lines
				local at = 0
				local go = function(_) end --: is(go, results.ResultCallback(Nothing))
				go = function(result)
					if is_over then return end
					if result.discriminator ~= "done" then
						is_over = true
						return fail(results.error_message_from_result(result))
					end
					while true do
						at = at + 1
						local line = lines[at]
						if not line then
							is_over = true
							return told(results.success_without_value)
						end
						if members[line.from] or members[line.to] then
							running = views.disconnect({ source_key = line.from, destination_key = line.to }, go)
							return
						end
					end
				end
				go(results.success_without_value)
			end)
			return { cancel = function()
				if is_over then return end
				is_over = true
				local now = running
				if now then now.cancel() end
				told({ discriminator = "stopped" })
			end }
		end
	end

	local function rows_of(graph, windows)
		--: is(graph, sound_connections.Graph); is(windows, List(other_windows.WindowIdentity))
		--: returns(List(Known))
		local laid = sound_connections.layout_graph(sound_connections.filter_visible_graph(sound_connections.replace_program_names(others_of(graph), options.called), true, {}), {}, windows)
		local is_busy = {} --: is(is_busy, Map(String, Boolean))
		for _, one in ipairs(graph.things) do is_busy[one.key] = one.is_busy end
		-- By the key of a tile, what the tiles at the other ends of its lines are called.
		local beside = {} --: is(beside, Map(String, List(String)))
		for _, line in ipairs(laid.lines) do
			local from, to = laid.by_key[line.from], laid.by_key[line.to]
			if from and to and #line.pairs > 0 then
				local at_from, at_to = beside[from.key] or {}, beside[to.key] or {}
				at_from[#at_from + 1], at_to[#at_to + 1] = sound_connections.full_title(laid, to), sound_connections.full_title(laid, from)
				beside[from.key], beside[to.key] = at_from, at_to
			end
		end
		local found = {} --: is(found, List(Known))
		for _, tile in ipairs(laid.tiles) do
			local thing, name, small = tile.thing, sound_connections.full_title(laid, tile), tile.small
			-- A monitor's tile is called as its device's: what it says small tells them apart.
			if thing.kind == "monitor" and small then name = name .. " · " .. small end
			local all = { text(property.names.title, name) } --: is(all, List(property.Property))
			local kind = KINDS[thing.kind]
			if thing.kind == "program" then all[#all + 1] = text("app", thing.name) end
			if kind then all[#all + 1] = text("kind", kind) end
			if tile.column == 2 then all[#all + 1] = text("direction", "both")
			elseif thing.kind == "program" then all[#all + 1] = text("direction", thing.gives and "plays" or "records")
			elseif thing.kind == "device" then all[#all + 1] = text("direction", thing.gives and "records" or "plays") end
			local others = beside[tile.key]
			if others then
				table.sort(others)
				all[#all + 1] = text("connected_to", table.concat(others, ", "))
			end
			local members, is_active = {}, false --: is(members, Set(String))
			for _, key in ipairs(tile.members) do members[key], is_active = true, is_active or is_busy[key] == true end
			all[#all + 1] = { discriminator = "yes or no", name = "is_active", is_true = is_active }
			local signs = { name, table.concat(tile.members, "\n") } --: is(signs, List(String))
			for _, one in ipairs(all) do signs[#signs + 1] = one.name .. "=" .. (one.discriminator == "text" and one.text or one.discriminator == "yes or no" and tostring(one.is_true) or "") end
			local row = { key = key_of(tile.key), name = name, properties = all, disconnect_all_audio = others and disconnect(members, name) or nil } --: is(row, Row)
			found[#found + 1] = { row = row, sign = table.concat(signs, "\n\n") }
		end
		return found
	end

	-- Looks at what there is now: done(the rows), or done(nil, why). Whoever asked, those that follow are told what is different from the last time.
	local function look(done)
		--: is(done, Function({ Optional(List(Row)), Optional(String) }, {}))
		--: returns(Running)
		local is_over = false
		local running = views.read_graph(function(looked)
			if is_over then return end
			if looked.discriminator ~= "done" then
				is_over = true
				return done(nil, results.error_message_from_result(looked))
			end
			options.windows(function(windows)
				if is_over then return end
				is_over = true
				window_identities_of_rows = windows or {}
				local new, rows, changes = {}, {}, { changed_rows = {}, removed_keys = {} } --: is(new, Map(String, Known)); is(rows, List(Row)); is(changes, Changes)
				for i, one in ipairs(rows_of(sound_connections.graph_of(looked.value), windows or {})) do
					local before = known[one.row.key]
					-- The row that was told stays the one that is found, so that its functions are the ones that were handed out.
					if before and before.sign == one.sign then one = before else changes.changed_rows[#changes.changed_rows + 1] = one.row end
					new[one.row.key], rows[i] = one, one.row
				end
				for key in pairs(known) do if not new[key] then changes.removed_keys[#changes.removed_keys + 1] = key end end
				local was_listed = is_listed
				known, is_listed = new, true
				if was_listed and (#changes.changed_rows > 0 or #changes.removed_keys > 0) then
					for from = 1, math.max(#changes.changed_rows, 1), PART do
						local part = { changed_rows = {}, removed_keys = from == 1 and changes.removed_keys or {} } --: is(part, Changes)
						for i = from, math.min(from + PART - 1, #changes.changed_rows) do part.changed_rows[#part.changed_rows + 1] = changes.changed_rows[i] end
						for _, follower in ipairs({ unpack(followers) }) do follower.on_event(part) end
					end
				end
				done(rows, nil)
			end)
		end)
		return { cancel = function()
			if is_over then return end
			is_over = true
			running.cancel()
		end }
	end

	local function poll_window_titles()
		--: returns()
		tools.schedule(poll_window_titles, tools.now_ms() + other_windows.WINDOW_TITLE_POLLING_INTERVAL_MS)
		options.windows(function(window_identities)
			local previous_window_identities = window_identities_of_rows
			if following and previous_window_identities and not other_windows.have_same_window_identities(window_identities or {}, previous_window_identities) then look(function() end) end
		end)
	end

	local own = { list = function(told)
		--: is(told, results.ResultCallback(results.ListPage(Row)))
		local is_over = false
		local running = look(function(found, why)
			if is_over then return end
			is_over = true
			if not found then return told(results.failed("Can't list audio apps and devices: " .. ((why or "unknown"):gsub("%.$", "")) .. ".")) end
			local function part(from)
				--: is(from, Number)
				--: returns(results.Success(results.ListPage(Row)))
				local items = {} --: is(items, List(Row))
				for i = from, math.min(from + PART - 1, #found) do items[#items + 1] = found[i] end
				local more = nil --: is(more, Optional(Function({ results.ResultCallback(results.ListPage(Row)) }, { Running })))
				if from + PART <= #found then more = function(hear) return results.deliver_later(tools, hear, part(from + PART)) end end
				return results.success_with_list_page(items, more, {})
			end
			told(part(1))
		end)
		return { cancel = function()
			if is_over then return end
			is_over = true
			running.cancel()
			told({ discriminator = "stopped" })
		end }
	end, find_row_by_key = function(key, told)
		--: is(key, String)
		--: is(told, results.ResultCallback(Optional(Row)))
		local function answer()
			--: returns(results.Success(Optional(Row)))
			local one = known[key]
			return results.success(one and one.row or nil)
		end
		-- While it's followed, what is known is what there is.
		if is_listed and following then return results.deliver_later(tools, told, answer()) end
		local is_over = false
		local running = look(function()
			if is_over then return end
			is_over = true
			told(answer())
		end)
		return { cancel = function()
			if is_over then return end
			is_over = true
			running.cancel()
			told({ discriminator = "stopped" })
		end }
	end, subscribe_to_changes = function(follower)
		--: is(follower, results.EventListener(Changes))
		followers[#followers + 1] = follower
		follower.on_started({ can_have_missed_events = false })
		if not following then
			following = views.subscribe_to_changes({ on_started = function(gap)
				if not gap.can_have_missed_events then return end
				for _, one in ipairs({ unpack(followers) }) do
					one.on_interrupted("the sound server was away")
					one.on_started({ can_have_missed_events = true })
				end
			end, on_interrupted = function() end, on_event = function()
				look(function() end)
			end })
			tools.schedule(poll_window_titles, tools.now_ms() + other_windows.WINDOW_TITLE_POLLING_INTERVAL_MS)
		end
		return { cancel = function()
			for i, one in ipairs(followers) do
				if one == follower then
					table.remove(followers, i)
					break
				end
			end
			if #followers > 0 then return end
			local now = following
			following = nil
			if now then now.cancel() end
			tools.schedule(poll_window_titles, nil)
		end }
	end } --: is(own, Listing)
	return own
end

return M
