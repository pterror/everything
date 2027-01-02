-- Goes from one place to another in the same window, as file managers do, and back; and from a thing to its neighbors in the place it was opened from (pdog.neighbor_navigation).
-- A place is what is shown as one (Own.is_place): a folder, or a file as what is in it, such as an archive.
--
--   travel.new(options) -> thing_window's Travel, for windows that show a place. From any other, and from the shelf, into() says false.
--     beside(own, by), show(own, to): from any window that was handed a stepping, to a neighbor of its thing there; each is a visit that Back returns from
--     open(at, name, state, into, told, from, wanted): opens the thing with this state in that presentation, in which `from` is shown until then; told(its window), or told(nil, why).
--       With wanted.apart, what isn't shown as a place opens as it does by itself, and told() gets that window: one that isn't a place
--     again(own): what the window shows has another address by now (Own.thing has it already): it's shown again there, in the same window, as it is; no visit is left by it
--     before(key at) -> the state of a thing that was closed, or nil; took(at): it's shown again
--     quietly(own, is_quiet): the view of this window is closed without the person closing a window
--     steps_of: makes the stepping of a place that was left again, from what it wrote. is_alone(own): its window has no other tab
--   The window of a folder that another folder is gone to from stays as large as it is. Anything else gets its own size, as in a window of its own, and Back and Forward bring back
--   the size and the place that the window had there. A window with several tabs stays as it is.
--     is_place(at): what is at this address can be a place, if its view is one (Own.is_place)
--     parent_of(at) -> the address and the name of the folder that contains what is at this address, and the name that this has there; nil: there is none
--     add_as_tab_beside_window(new, beside): `new`, which was opened in beside.tab_here(), is a tab of that window from now on
--     With `from` nil, open() shows what is opened without replacing anything: in a window of its own, also if one shows it already, or in `into`, a tab_here()
--   travel.list_parent_folders(at) -> the folders above what is at this address, the nearest first: parent_folder_address, parent_folder_name, and selected_entry_name: what the next one on the way back down is
--     called in it
--   travel.show_in_parent_folder(own, at, folder_levels_up, open_destination): goes from `own` to the folder that is `folder_levels_up` above what is at `at` (1: the one that contains it), with the entry on the way there
--     selected. In own's window, so that Back returns, unless open_destination says otherwise, or replacing what the window shows would hide unsaved changes or stop something
--     (Own.replacing_view_would_lose_unsaved_or_running_work)
--     visits(saved) -> the pdog.navigation_history of a window, if they aren't made as that file makes them
--   Where addresses are paths on a disk, pdog.disk_navigation has both.
--   A place that is gone to has the selection and scroll position that it was left with: by Back and Forward the ones of that visit, else those of its last window.
local described = require("web.type_descriptions")
local json = require("web.json")
local thing = require("pdog.resource")
local thing_window = require("pdog.resource_window")
local values = require("web.json_validation")
local visits = require("pdog.navigation_history")
local presentations = require("pdog.presentation")
local stepping = require("pdog.neighbor_navigation")

local M = {}

local KIND = "folders.folder.Folder"
-- Of a window's state, what is the window's and not the shown thing's.
local OF_WINDOW = { "session", "place", "w", "h", "preview_grew", "tab_settings" } --: is(OF_WINDOW, List(String))
local NOT_KEPT = { steps = true, visits = true, through = true, session = true, place = true, w = true, h = true, preview_grew = true, tab_settings = true } --: is(NOT_KEPT, Set(String))

--: local Json = json.Json
--: local Own = thing_window.ResourceWindow
--: Options = {
--:   types = described.TypeDescriptions,
--:   open = Function({ String, String, Json, Optional(presentations.Presentation), Function({ Optional(Own), String }, {}), Optional(Own), Optional(thing_window.ViewRequest) }, {}),
--:   find_saved_state = Function({ String }, { Optional(Json) }),
--:   on_resource_reopened = Function({ String }, {}),
--:   quietly = Function({ Own, Boolean }, {}),
--:   steps_of = stepping.Make,
--:   is_only_tab = Function({ Own }, { Boolean }),
--:   can_be_navigation_container = Function({ String }, { Boolean }),
--:   parent_of = Function({ String }, { Optional(String), String, String }),
--:   visits = Optional(Function({ Optional(Json) }, { visits.Visits })),
--:   window_replacements = thing_window.WindowReplacements,
--:   add_as_tab_beside_window = Function({ Own, Own }, {}),
--: }
--: is_data_type(Options); extends(Options, thing_window.WindowReplacementsDependency)

local function fields_of(state)
	--: is(state, Optional(Json))
	--: returns(Map(String, Json))
	if type(state) == "table" and state.discriminator == "object" then return state.fields end
	return {}
end

local function name_of(path)
	--: is(path, String)
	--: returns(String)
	return path:match("([^/]+)/*$") or path
end

function M.new(o)
	--: is(o, Options)
	--: returns(thing_window.Travel)
	local function is_place(own)
		--: is(own, Own)
		--: returns(Boolean)
		return own.is_navigation_container() and o.can_be_navigation_container(own.resource.address)
	end

	-- What was asked of a window whose next place isn't there yet, by the window's id: it's done there, one after the other.
	local waiting = {} --: is(waiting, Map(Number, List(Function({ Own }, {}))))
	local function in_turn(own, ask)
		--: is(own, Own); is(ask, Function({ Own }, {}))
		--: returns()
		local queue = waiting[own.id]
		if queue then queue[#queue + 1] = ask else ask(own) end
	end
	local function arrived(from, now)
		--: is(from, Own); is(now, Own)
		--: returns()
		local queue = waiting[from.id] or {}
		waiting[from.id] = nil
		for _, ask in ipairs(queue) do in_turn(now, ask) end
	end

	-- entry: what the place was left as, or nil. steps: what the thing was opened from. keeps_size: the window stays as large as it is. done(): after it's there, with its new window. view: as thing_window's Wanted has it.
	-- apart: nil: whatever it is. "window", "tab": only if it's shown as a place; anything else opens as it does by itself, in a window of its own or as another tab, with `steps`.
	local function go(own, at, name, entry, steps, keeps_size, done, view, apart)
		--: is(own, Own); is(at, String); is(name, String); is(entry, Optional(visits.Entry)); is(steps, Optional(stepping.Stepping)); is(keeps_size, Boolean); is(done, Function({ Own, visits.Entry }, {})); is(view, Optional(String)); is(apart, Optional(String))
		--: returns(Boolean)
		local into = own.again_here()
		if not into then return false end
		local now, state = fields_of(own.serialize_state()), {} --: is(state, Map(String, Json))
		for id, one in pairs(fields_of(o.find_saved_state(at))) do if not NOT_KEPT[id] then state[id] = one end end
		if entry then
			state.view, state.kept = entry.view, entry.kept
		end
		for _, id in ipairs(OF_WINDOW) do state[id] = now[id] end
		if not keeps_size and o.is_only_tab(own) then
			if not entry then state.w, state.h = nil, nil
			elseif entry.w ~= nil and entry.h ~= nil then state.w, state.h, state.place = entry.w, entry.h, entry.place or now.place end
		end
		state.at = at
		local left = { address = own.resource.address, name = own.resource.name, view = now.view, kept = now.kept, steps = now.steps, w = now.w, h = now.h, place = now.place } --: is(left, visits.Entry)
		local make = o.visits
		local before = own.visits or (make and make(nil) or visits.new(nil))
		o.quietly(own, true)
		waiting[own.id] = waiting[own.id] or {}
		local wanted = nil --: is(wanted, Optional(thing_window.ViewRequest))
		if apart then wanted = { view = view, fallback_target = { saved_state = nil, target_presentation = apart == "tab" and own.tab_here() or nil, opened = nil } }
		elseif view then wanted = { view = view } end
		o.open(at, name, { discriminator = "object", fields = state }, into, function(new, why)
			if not new then
				o.quietly(own, false)
				own.show_message(why)
				return arrived(own, own)
			end
			-- It isn't a place and is shown elsewhere: nothing was left here.
			if apart and not new.is_navigation_container() then
				o.quietly(own, false)
				if steps then new.hand(steps) end
				return arrived(own, own)
			end
			o.on_resource_reopened(new.resource.address)
			new.visits = before
			-- A place has no neighbors to go to.
			new.hand(not apart and steps or nil)
			done(new, left)
			arrived(own, new)
		end, own, wanted)
		return true
	end
	local function left_by(new, left)
		--: is(new, Own); is(left, visits.Entry)
		--: returns()
		if new.visits then new.visits.left(left) end
	end
	-- A view is made for one address, and what it's given there (way.Around) holds it. So for another address there is another view, with the state of this one.
	local function again(own)
		--: is(own, Own)
		--: returns()
		local into = own.again_here()
		if not into then return end
		local state = {} --: is(state, Map(String, Json))
		for id, one in pairs(fields_of(own.serialize_state())) do state[id] = one end
		-- These stay with the window, and are handed to the new view below.
		state.visits, state.steps = nil, nil
		-- What it was doing goes on (way.Around's goes_on), as in a tab that moves to another window.
		state.at, state.goes_on = own.resource.address, true
		local before, steps = own.visits, own.steps
		o.quietly(own, true)
		waiting[own.id] = waiting[own.id] or {}
		o.window_replacements.begin_replacement(own)
		o.open(own.resource.address, own.resource.name, { discriminator = "object", fields = state }, into, function(new, why)
			if not new then
				o.quietly(own, false)
				o.window_replacements.finish_replacement(own, nil, false)
				own.show_message(why)
				return arrived(own, own)
			end
			o.on_resource_reopened(new.resource.address)
			new.visits = before
			new.hand(steps)
			o.window_replacements.finish_replacement(own, new, true)
			arrived(own, new)
		end, own, nil)
	end

	local parent_of = o.parent_of

	-- More than any real path is deep.
	local MOST_PARENT_FOLDERS = 512
	local function list_parent_folders(at)
		--: is(at, String)
		--: returns(List(thing_window.ParentFolder))
		local out, below = {}, at --: is(out, List(thing_window.ParentFolder)); is(below, String)
		for i = 1, MOST_PARENT_FOLDERS do
			local folder_at, folder_name, entry_name = parent_of(below)
			if not folder_at then break end
			out[i] = { parent_folder_address = folder_at, parent_folder_name = folder_name, selected_entry_name = entry_name }
			below = folder_at
		end
		return out
	end

	local function show_in_parent_folder(own, at, folder_levels_up, open_destination)
		--: is(own, Own); is(at, String); is(folder_levels_up, Number); is(open_destination, Optional(String))
		--: returns()
		local folder = list_parent_folders(at)[folder_levels_up]
		if not folder then return end
		if not open_destination and (not own.again_here() or own.replacing_view_would_lose_unsaved_or_running_work()) then open_destination = "new_window" end
		if open_destination then
			local into = open_destination == "new_tab" and own.tab_here() or nil
			local state = { discriminator = "object", fields = { at = folder.parent_folder_address } } --: is(state, Json)
			return o.open(folder.parent_folder_address, folder.parent_folder_name, state, into, function(new, why)
				if not new then
					if why ~= "" then own.show_message(why) end
					return
				end
				if into then o.add_as_tab_beside_window(new, own) end
				if folder.selected_entry_name ~= "" then new.select(folder.selected_entry_name) end
			end, nil, nil)
		end
		in_turn(own, function(now)
			-- A folder that is gone to from a folder stays as large; one that takes the place of a file gets its own size.
			go(now, folder.parent_folder_address, folder.parent_folder_name, nil, nil, is_place(now), function(new, left)
				left_by(new, left)
				-- As file managers do, so that Return leads back in.
				if folder.selected_entry_name ~= "" then new.select(folder.selected_entry_name) end
			end)
		end)
	end

	local function revisit(own, is_forth)
		--: is(own, Own); is(is_forth, Boolean)
		--: returns(Optional(Function({}, {})))
		local been = own.visits
		local entry = been and been.next(is_forth)
		if not been or not entry then return nil end
		return function()
			in_turn(own, function(now)
				local to = been.next(is_forth)
				local steps = to and to.steps
				if to then go(now, to.address, to.name, to, steps and o.steps_of(steps) or nil, false, function(_, left) been.went(is_forth, left) end) end
			end)
		end
	end

	-- What a window's stepping knows the shown thing as: by the name that it was opened under, if that was a link.
	local function known_of(own)
		--: is(own, Own)
		--: returns(stepping.Known)
		local through = own.through
		return { at = own.resource.address, name = through and name_of(through) or own.resource.name }
	end
	-- find(steps, from, told): asks the place for what is to be shown instead. none: said if there is nothing.
	local function step(own, none, find)
		--: is(own, Own); is(none, String); is(find, Function({ stepping.Stepping, stepping.Known, Function({ Optional(stepping.Known) }, {}) }, {}))
		--: returns()
		in_turn(own, function(now)
			local steps = now.steps
			if not steps then return end
			-- Until the place has answered, what is asked of the window waits as well.
			waiting[now.id] = {}
			find(steps, known_of(now), function(to)
				if to and go(now, to.at, to.name, nil, steps, false, left_by, nil) then return end
				if not to then now.show_message(none) end
				arrived(now, now)
			end)
		end)
	end

	return { get_current_entry = known_of, again = function(own) in_turn(own, again) end, prepare_navigation_to_neighbor = function(own, by)
		if not own.steps or not own.again_here() then return nil end
		return function() step(own, by > 0 and "No next item" or "No previous item", function(steps, from, told) steps.step(from, by, told) end) end
	end, show_neighbor = function(own, to) step(own, "", function(_, _, told) told(to) end) end, navigate_into = function(one, own, is_any, steps, view, as_tab)
		if not is_place(own) then return false end
		-- Pressed again while the first press is still being followed: that was meant once.
		if waiting[own.id] then return true end
		-- Whether a file or a link is shown as a place is only known once it has a view.
		local is_folder = thing.find_part_of_type(o.types, one, KIND) ~= nil
		local is_sure = is_any or is_folder
		return go(own, one.address, one.name, nil, steps, is_folder or not is_any, left_by, view, not is_sure and (as_tab and "tab" or "window") or nil)
	end, prepare_navigation_to_address = function(at, name, own)
		if not is_place(own) or own.resource.address == at then return nil end
		return function() if not waiting[own.id] then go(own, at, name, nil, nil, true, left_by, nil, nil) end end
	end, prepare_navigation_back = function(own) return revisit(own, false) end, forward = function(own) return revisit(own, true) end, list_parent_folders = list_parent_folders, show_in_parent_folder = show_in_parent_folder }
end

return M
