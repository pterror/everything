-- Shows a file that contains files, such as a ZIP, as the folder that is in it (docs/archives.md). What shows it is the Way for folders.
--
--   archive({ find_archive_folder_address_from_file_address, folder }) -> { way, other }. folder: pdog.viewers.folder's Way
--     find_archive_folder_address_from_file_address(resource_client, address): as disk.inside_at_of (pdog.disk)
--     way: for what is opened as an archive
--     other(fits, kind, first) -> the Other (pdog.viewers.alternative_views) of a file that opens as something else. fits(begins): whether it has this view, by its first way.BEGINS bytes. kind, first: as the Other has them
local also = require("pdog.viewers.alternative_views")
local kinds = require("files.file_categories")
local results = require("results")
local thing = require("pdog.resource")
local way = require("pdog.viewer")
--: local reaching = require("pdog.resource_client")

--: Options = { find_archive_folder_address_from_file_address = Function({ reaching.ResourceClient, String }, { Optional(String) }), folder = way.Viewer }
--: is_data_type(Options)
--: Archive = { way = way.Viewer, other = Function({ Function({ String }, { Boolean }), Optional(Function({ way.ViewerContext }, { Optional(also.Kind) })), Optional(Function({ way.ViewerContext }, { Boolean })) }, { also.AlternativeView }) }

local KIND = "folders.folder.Folder"

return function(o)
	--: is(o, Options)
	-- hear: the folder that is in the file, or nil and why there is none.
	local function look(around, hear)
		--: is(around, way.ViewerContext); is(hear, Function({ Optional(thing.Resource), String }, {}))
		--: returns()
		local folder_at = o.find_archive_folder_address_from_file_address(around.resource_client, thing.strip_version(around.resource.address))
		if not folder_at then return hear(nil, "") end
		around.resource_client.find_resource(folder_at, function(found)
			if found.discriminator ~= "done" then
				return hear(nil, results.error_message_from_result(found))
			end
			local one = thing.read(around.types, found.value.type_name, found.value.value)
			local part = one and thing.find_part_of_type(around.types, one, KIND)
			if not part then return hear(nil, "") end
			hear({ address = folder_at, versioned_address = found.value.address, type_name = part.type_name, name = around.resource.name, value = part.value, can = part.can }, "")
		end)
	end
	local function open(around, told)
		--: is(around, way.ViewerContext); is(told, Function({ Optional(way.View) }, {}))
		--: returns()
		look(around, function(folder, why)
			if not folder then
				-- Of what is an archive by its name, people want to know why it doesn't open as one.
				if why ~= "" and kinds.category_id_from_file_name(around.resource.name) == "archive" then around.refuse(why) end
				return told(nil)
			end
			-- This table was made for this call alone, and the Way for folders always shows something once the folder was found.
			around.viewed_part = folder
			o.folder.open(around, told)
		end)
	end
	local own = { id = "archive", supported_type_name = "files.file.File", open = open } --: is(own, way.Viewer)
	local function other(fits, kind, first)
		--: is(fits, Function({ String }, { Boolean })); is(kind, Optional(Function({ way.ViewerContext }, { Optional(also.Kind) }))); is(first, Optional(Function({ way.ViewerContext }, { Boolean })))
		--: returns(also.AlternativeView)
		local out = { view_id = "archive", action = "as_archive", open = function(around, told)
			look(around, function(folder)
				if not folder then return told(nil) end
				-- As `around`, but of the folder, and with names and a state of its own.
				local derived = { is_draft = false, tried_background = around.tried_background, timers = around.timers, click = around.click, drag_of = around.drag_of, refuse = around.refuse, clock = around.clock, opens = around.opens, link_to = around.link_to,
					follow_link = around.follow_link, confirm = around.confirm, kept_view = around.kept_view, keep_view = around.keep_view, files = around.files, list = around.list, steps_in = around.steps_in, is_cut = around.is_cut, sample = around.sample, written = around.written, arrange = around.arrange, arrange_all = around.arrange_all, is_still = around.is_still, starts_still = around.starts_still, change_files = around.change_files,
					make_room = around.make_room, window_size = around.window_size, press = around.press, resource = around.resource, viewed_part = folder, saved_state = also.saved_of(around, "archive"), resource_client = around.resource_client, types = around.types, person = around.person,
					kept = around.kept:get_scoped_state("archive"), now_ms = around.now_ms, log = around.log, show_message = around.show_message, begins = around.begins, read = around.read, read_again = around.read_again, replace = around.replace, note = around.note, label = around.label,
					key = around.key, sign = around.sign, get_address = around.get_address, follow = around.follow, add = around.add, put_in_trash = around.put_in_trash, get_theme = around.get_theme, small = around.small, small_again = around.small_again, did = around.did, on_state_changed = around.on_state_changed,
					copy = around.copy, copied = around.copied, edited = around.edited, run = around.run } --: is(derived, way.ViewerContext)
				o.folder.open(derived, told)
			end)
		end, offers = function(_, begins, hear) hear(fits(begins)) end, shares = false, blocked = "", cant = "Can't show the file as an archive: it can't be read.", is_initial_view = first, kind = kind } --: is(out, also.AlternativeView)
		return out
	end
	return { way = own, other = other }
end
