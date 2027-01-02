-- Previews of things for lists. Each is made when it's first shown, by the first Way that supports it, a few at a time. Only a limited number is kept.
--
--   smalls({ reach, types, ways, side, most_bytes, target_of }) -> { small, small_at, of_bytes, again, forget }
--     of_bytes(name, begins, bytes, told): the preview of a file with this content (begins: its first way.BEGINS bytes) that doesn't exist yet: told(small), or told(nil)
--     small(thing) -> its preview, or nil if it isn't ready or there is none. Whoever calls it while drawing is notified when it's ready
--     small_at(at): the same for the thing with that address
--     again(things): makes new previews, and shows the old ones until then. For links, it looks at what they lead to again
--     again_where(is_meant): the same for every thing that a preview was asked for and whose address is meant, such as those of a server that is back
--     forget(paths): these files were permanently deleted, so what is kept of them is, too
--     side(): the maximum size of a picture, in device pixels. most_bytes: only the beginning of larger files is read
--     target_of(at): as in pdog.program: a link looks like what it leads to
--     glance: of pdog.local_folder_snapshot; nil: folders are listed
--     kept: where the pictures of Ways with keeps_small are kept on the disk between two starts (pdog.startup.thumbnails), or nil
--   Folders aren't watched for their previews: there is a new preview once the list with a folder was read again and its date is another one.
local changes = require("object_store.change_tracking")
local described = require("web.type_descriptions")
local json = require("web.json")
local listed = require("pdog.folder_snapshot")
local reaching = require("pdog.resource_client")
local results = require("results")
local texts = require("unicode.text_operations")
local thing = require("pdog.resource")
local way = require("pdog.viewer")
local json_codec_types = require("web.json_codec_types")

--: local Json = json.Json
local Kept = {} --: is_interface(Kept)
function Kept.around(file_address, create_thumbnail)
	--: is(file_address, String); is(create_thumbnail, Function({ String, Function({ results.ResultCallback(String) }, {}), Number, Function({ Optional(way.Thumbnail) }, {}), way.ThumbnailRequest }, {}))
	--: returns(Function({ String, Function({ results.ResultCallback(String) }, {}), Number, Function({ Optional(way.Thumbnail) }, {}), way.ThumbnailRequest }, {}))
end
function Kept.forget(deleted_file_paths)
	--: is(deleted_file_paths, List(String))
	--: returns()
end
function Kept.finish_forgetting_thumbnails()
	--: returns()
end

--: Options = { disk_cache = Optional(Kept), glance = Optional(Function({ String, Number, Function({ Optional(listed.Glance) }, {}) }, {})), resource_client = reaching.ResourceClient, types = described.TypeDescriptions, viewers = List(way.Viewer), get_max_size_px = Function({}, { Number }), most_bytes = Number, target_of = Function({ String }, { String }),
--:     get_preview_settings_key = Function({ thing.Resource }, { String }), follow_look = Function({ Function({}, {}) }, { Function({}, {}) }) }
--: is_data_type(Options)
-- looked(one): the settings that its preview depends on, as a text; "" for none. follow_look(hear): hear() when settings changed.
--: One = { at = String, small = Optional(way.Thumbnail), number = Number, ask = Optional(Function({}, {})) }
--: Smalls = { forget = Function({ List(String) }, {}), of_bytes = Function({ String, String, String, Function({ Optional(way.Thumbnail) }, {}) }, {}), find_thumbnail = Function({ thing.Resource }, { Optional(way.Thumbnail) }), find_thumbnail_by_address = Function({ String }, { Optional(way.Thumbnail) }), refresh_thumbnails = Function({ List(thing.Resource) }, {}), again_where = Function({ Function({ String }, { Boolean }) }, {}) }

local KEPT, AT_ONCE = 600, 4
-- The maximum number of names in the preview of a folder.
local NAMES = 12

return function(file_byte_range_codec, o)
	--: is(file_byte_range_codec, json_codec_types.FileByteRangeCodec); is(o, Options)
	local reach, noted, known, count, last, waiting, busy = o.resource_client, changes.create_change_log(), {}, 0, 0, {}, 0
	--: is(known, Map(String, One)); is(waiting, List(Function({ Function({}, {}) }, {}))); is(busy, Number)
	local function go_on()
		--: returns()
		while busy < AT_ONCE and #waiting > 0 do
			local next_ = table.remove(waiting, 1)
			busy = busy + 1
			if next_ then
				next_(function()
					busy = busy - 1
					go_on()
				end)
			end
		end
	end
	-- The Way that makes the preview of a thing that is no file, such as a row of a list. By the thing's type; false: there is none.
	local thumbnail_viewer_by_type_name = {} --: is(thumbnail_viewer_by_type_name, Map(String, OneOf(way.Viewer, Boolean)))
	local function find_viewer_for_thumbnail(one)
		--: is(one, thing.Resource)
		--: returns(Optional(way.Viewer))
		local known_viewer = thumbnail_viewer_by_type_name[one.type_name]
		if known_viewer == nil then
			known_viewer = false
			for _, viewer in ipairs(o.viewers) do
				if viewer.create_thumbnail and thing.find_part_of_type(o.types, one, viewer.supported_type_name) then
					known_viewer = viewer
					break
				end
			end
			thumbnail_viewer_by_type_name[one.type_name] = known_viewer
		end
		return type(known_viewer) == "table" and known_viewer or nil
	end
	local function find(one, told, done)
		--: is(one, thing.Resource)
		--: is(told, Function({ Optional(way.Thumbnail) }, {})); is(done, Function({}, {}))
		local file, content = thing.find_part_of_type(o.types, one, "files.file.File"), nil
		--: is(content, Optional(results.Result(String)))
		local folder = thing.find_part_of_type(o.types, one, "folders.folder.Folder")
		if folder then
			-- The preview of a folder is a list of its content.
			local function list(given)
				--: is(given, Optional(listed.Glance))
				--: returns()
				if given then
					told({ picture = nil, text = table.concat(given.names, "\n"), way = "folder", count = given.count })
					return done()
				end
				thing.list(reach, o.types, folder.address, function(all)
					local names = {} --: is(names, List(String))
					for _, each in ipairs(all or {}) do if not thing.is_hidden(each) then names[#names + 1] = each.name end end
					table.sort(names, function(a, b) return texts.lowercase_ascii(a) < texts.lowercase_ascii(b) end)
					local seen = {} --: is(seen, List(String))
					for i, name in ipairs(names) do if i <= NAMES then seen[#seen + 1] = name end end
					told({ picture = nil, text = table.concat(seen, "\n"), way = "folder", count = #names })
					done()
				end)
			end
			local glance = o.glance
			if glance then return glance(folder.address, NAMES, list) end
			return list(nil)
		end
		if not file then
			-- Made from what the row has, as there is nothing to read.
			local viewer = find_viewer_for_thumbnail(one)
			local create_thumbnail, part = viewer and viewer.create_thumbnail, viewer and thing.find_part_of_type(o.types, one, viewer.supported_type_name)
			if not viewer or not create_thumbnail or not part then return done() end
			local of = { at = one.address, name = one.name, reach = reach, types = o.types, viewed_part = part } --: is(of, way.ThumbnailRequest)
			return create_thumbnail("", function(hear) hear(results.failed("It isn't a file.")) end, o.get_max_size_px(), function(found)
				if found then
					found.way = viewer.id
					told(found)
				end
				done()
			end, of)
		end
		local file_at, size = file.versioned_address, file.value.size_bytes
		local function read(hear)
			--: is(hear, results.ResultCallback(String))
			--: returns()
			local there = content
			if there then return hear(there) end
			if type(size) ~= "number" or size > o.most_bytes then return hear(results.failed("The file is too large.")) end
			reach.call(file_at, "read", nil, function(got)
				local value = got.discriminator == "done" and got.value.value or nil
				if type(value) ~= "string" then return hear(results.failed("Can't read the file.")) end
				local result = results.success(value) --: is(result, results.Result(String))
				content = result
				hear(result)
			end)
		end
		reach.call(file_at, "read_part", file_byte_range_codec.write({ from_byte = 0, byte_count = way.BEGINS }, ""), function(got)
			local begins = got.discriminator == "done" and got.value.value or nil
			if type(begins) ~= "string" then return done() end
			local last = 0
			local function ask()
				--: returns()
				last = last + 1
				local own = o.viewers[last]
				if not own then return done() end
				local small = own.create_thumbnail
				local part = thing.find_part_of_type(o.types, one, own.supported_type_name)
				if not small or not part then return ask() end
				local of = { at = one.address, name = one.name, reach = reach, types = o.types, viewed_part = part } --: is(of, way.ThumbnailRequest)
				local is_told = false
				local function got(found)
					--: is(found, Optional(way.Thumbnail))
					--: returns()
					-- A Way can tell a better preview of the same thing later (way.small).
					if is_told then
						if found then
							found.way = own.id
							told(found)
						end
						return
					end
					if not found then return ask() end
					is_told = true
					found.way = own.id
					told(found)
					done()
				end
				local kept = o.disk_cache
				if kept and own.keeps_small and own.keeps_small(begins, one.name) then small = kept.around(one.address, small) end
				small(begins, read, o.get_max_size_px(), got, of)
			end
			ask()
		end)
	end
	o.follow_look(function() noted:record_change("looked") end)
	-- Changed content needs a new preview.
	local function key_of(one)
		--: is(one, thing.Resource)
		--: returns(Optional(String))
		local folder = thing.find_part_of_type(o.types, one, "folders.folder.Folder")
		local own = thing.find_part_of_type(o.types, one, "files.file.File") or folder
		if not own then
			local viewer = find_viewer_for_thumbnail(one)
			local get_thumbnail_source_key = viewer and viewer.get_thumbnail_source_key
			return one.address .. " " .. one.versioned_address .. (get_thumbnail_source_key and " " .. get_thumbnail_source_key(one) or "")
		end
		local entity_tag = thing.find_entity_tag(one)
		local changed, size = own.value.changed_at_unix_seconds, own.value.size_bytes
		local key = one.address --: is(key, String)
		if entity_tag then key = key .. " " .. entity_tag end
		-- For a folder, entity_tag doesn't tell whether its content has changed.
		if folder then changed = one.value.changed_at_unix_seconds end
		if not entity_tag or folder then
			if type(changed) == "number" then key = key .. " " .. changed end
			if type(size) == "number" then key = key .. " " .. size .. " B" end
		end
		local looked = o.get_preview_settings_key(one)
		if looked ~= "" then
			noted:record_read("looked")
			key = key .. " " .. looked
		end
		return key
	end
	-- By address: the key of the preview that was made last.
	local latest = {} --: is(latest, Map(String, String))
	local leads = {} --: is(leads, Map(String, String))
	local small_at
	local function small_of(one)
		--: is(one, thing.Resource)
		--: returns(Optional(way.Thumbnail))
		if one.type_name == thing.LINK then
			local to = leads[one.address] or o.target_of(one.address)
			leads[one.address] = to
			return to ~= one.address and small_at(to) or nil
		end
		local key = key_of(one)
		if not key then return nil end
		noted:record_read(key)
		local there = known[key]
		last = last + 1
		if there then
			there.number = last
			return there.small
		end
		-- What it looked like before is shown until the new one is there.
		local before = known[latest[one.address] or ""]
		latest[one.address] = key
		local new = { at = one.address, small = before and before.small, number = last, ask = nil } --: is(new, One)
		local function ask()
			--: returns()
			waiting[#waiting + 1] = function(done)
				local found, is_done = nil, false --: is(found, Optional(way.Thumbnail))
				find(one, function(small)
					found = small
					-- A better one that comes later takes its place.
					if is_done then
						new.small = small
						noted:record_change(key)
					end
				end, function()
					is_done = true
					new.small = found
					noted:record_change(key)
					done()
				end)
			end
			go_on()
		end
		new.ask = ask
		known[key], count = new, count + 1
		if count > KEPT then
			local all = {} --: is(all, List(Number))
			for _, each in pairs(known) do all[#all + 1] = each.number end
			table.sort(all)
			local least = all[KEPT / 2] or 0
			for name, each in pairs(known) do
				if each.number < least then
					known[name], count = nil, count - 1
					if latest[each.at] == name then latest[each.at] = nil end
				end
			end
		end
		ask()
		return new.small
	end
	local by_at, asked = {}, {} --: is(by_at, Map(String, thing.Resource)); is(asked, Set(String))
	local function look_at(at)
		--: is(at, String)
		--: returns()
		if asked[at] then return end
		asked[at] = true
		reach.find_resource(at, function(found)
			-- One that isn't there isn't asked for again at each frame.
			if found.discriminator ~= "done" then return end
			local own, seen = thing.read(o.types, found.value.type_name, found.value.value), found.value.address
			if not own then return end
			asked[at] = nil
			by_at[at] = { address = at, versioned_address = seen, type_name = own.type_name, name = own.name, value = own.value, can = own.can }
			noted:record_change("at " .. at)
		end)
	end
	function small_at(at)
		--: is(at, String)
		--: returns(Optional(way.Thumbnail))
		noted:record_read("at " .. at)
		local one = by_at[at]
		if one then return small_of(one) end
		look_at(at)
		return nil
	end
	-- Of something that has no file yet.
	local function of_bytes(name, begins, bytes, told)
		--: is(name, String); is(begins, String); is(bytes, String); is(told, Function({ Optional(way.Thumbnail) }, {}))
		--: returns()
		local nowhere, last = { address = "", versioned_address = "", type_name = "files.file.File", name = name, value = {}, can = {} }, 0 --: is(nowhere, thing.Resource)
		local function ask()
			--: returns()
			last = last + 1
			local own = o.viewers[last]
			if not own then return told(nil) end
			local small = own.create_thumbnail
			if not small or own.supported_type_name ~= nowhere.type_name then return ask() end
			small(begins, function(hear) hear(results.success(bytes)) end, o.get_max_size_px(), function(found)
				if not found then return ask() end
				found.way = own.id
				told(found)
			end, { at = "", name = name, reach = reach, types = o.types, viewed_part = nowhere })
		end
		ask()
	end
	local smalls = { forget = function(paths)
		local kept = o.disk_cache
		if kept then kept.forget(paths) end
	end, of_bytes = of_bytes, find_thumbnail = small_of, find_thumbnail_by_address = small_at, refresh_thumbnails = function(all)
		for _, one in ipairs(all) do
			local to = leads[one.address]
			leads[one.address] = nil
			if to and by_at[to] then look_at(to) end
			local there = known[key_of(one) or ""]
			local ask = there and there.ask
			if ask then ask() end
		end
	end, again_where = function(is_meant)
		for _, one in pairs(known) do
			local ask = one.ask
			if ask and is_meant(one.at) then ask() end
		end
	end } --: is(smalls, Smalls)
	return smalls
end
