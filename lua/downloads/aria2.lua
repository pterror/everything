-- Downloads by aria2 (https://aria2.github.io/manual/en/html/aria2c.html#rpc-interface), of files and torrents.
--
--   aria2({ tools, ask, secret, folder, directory, poll_ms }) -> Downloads
--     ask: net.json_rpc_http_client's. secret: what it was started with (--rpc-secret). directory: where it puts files. folder: a folder.Folder of the same, as aria2 itself leaves what
--     isn't complete of what is removed
-- It keeps its list only as long as it runs, unless it's started with --save-session and --input-file. A torrent by magnet is two of its downloads, one after the other; here
-- it's one. After a restart it says of what is paused that nothing is there, until that goes on, which it does from where it was.
local downloads = require("downloads.download")
local folders = require("folders.folder")
local hash = require("web.hash")
local json = require("web.json")
local json_rpc = require("net.json_rpc_http_client")
local json_responses = require("downloads.json_responses")
local results = require("results")
local schema = require("net.json_schema")

--: local Json = json.Json
--: local Running = results.Operation
--: local Nothing = results.NoValue
--: Options = { tools = results.EventLoop, ask = json_rpc.CallJsonRpcMethod, secret = String, folder = folders.Folder, directory = String, poll_ms = Number }
--: Known = { id = String, state = downloads.State, next_id = Optional(String), is_only_about = Boolean, is_over = Boolean }
--: Fail = Function({ results.ErrorResult }, {})
--: extends(results.ResultCallback(T), Fail)

local STATES = { active = "loading", waiting = "waiting", paused = "paused", error = "failed", complete = "complete", removed = "failed" }
--: is(STATES, Map(String, OneOf("waiting", "loading", "paused", "complete", "failed")))

local TRIES = 100

return function(options)
	--: is(options, Options)
	local tools = options.tools
	local function ask(method, arguments, effect, told)
		--: is(method, String)
		--: is(arguments, List(Json))
		--: is(effect, json_rpc.MethodEffect)
		--: is(told, results.ResultCallback(Json))
		--: returns(Running)
		local all = { "token:" .. options.secret }
		--: is(all, List(Json))
		for _, one in ipairs(arguments) do all[#all + 1] = one end
		return options.ask("aria2." .. method, { discriminator = "list", items = all }, effect, told)
	end
	local function count(value)
		--: is(value, Optional(Json))
		--: returns(Number)
		return tonumber(schema.text_from_json(value) or "") or 0
	end
	local function known_of(value)
		--: is(value, Json)
		--: returns(Known)
		local own = schema.fields_from_json(value) or {}
		--: is(own, schema.Fields)
		local files, first = {}, nil
		--: is(files, List(downloads.LoadedFile)); is(first, Optional(String))
		local torrent = schema.fields_from_json(own.bittorrent)
		local info = torrent and schema.fields_from_json(torrent.info)
		local is_only_about = false
		for _, one in ipairs(schema.items_from_json(own.files) or {}) do
			local file = schema.fields_from_json(one)
			local path = file and schema.text_from_json(file.path) or ""
			if path:find("^%[METADATA%]") then is_only_about = true end
			if file and path:sub(1, #options.directory + 1) == options.directory .. "/" then files[#files + 1] = { path = path:sub(#options.directory + 2), size_bytes = count(file.length), done_bytes = count(file.completedLength) } end
			for _, each in ipairs(file and schema.items_from_json(file.uris) or {}) do
				local from = schema.fields_from_json(each)
				first = first or from and schema.text_from_json(from.uri)
			end
		end
		local one = files[1]
		local is = STATES[schema.text_from_json(own.status) or ""] or "waiting"
		local total, done = count(own.totalLength), count(own.completedLength)
		local is_shared = own.seeder == "true" and is == "loading"
		-- It stays "active" while it gives it to others.
		if is_shared or is == "paused" and total > 0 and done == total then is = "complete" end
		local followers = schema.items_from_json(own.followedBy)
		return { id = schema.text_from_json(own.gid) or "", next_id = followers and schema.text_from_json(followers[1]), is_only_about = is_only_about, is_over = own.status == "complete" or own.status == "error" or own.status == "removed", state = { stage = is, why = schema.text_from_json(own.errorMessage) or "",
			name = info and schema.text_from_json(info.name) or one and one.path:match("[^/]*$") or first or "", done_bytes = is_only_about and 0 or done, total_bytes = total > 0 and not is_only_about and total or nil, is_shared = is_shared, files = files } }
	end
	-- The one that counts now: what follows a torrent's description.
	local function look(id, told)
		--: is(id, String)
		--: is(told, results.ResultCallback(Known))
		--: returns(Running)
		local steps = results.create_operation_sequence()
		local function go(at)
			--: is(at, String)
			--: returns()
			steps.set_current_operation(ask("tellStatus", { at }, "read_only", function(result)
				if result.discriminator ~= "done" then return told(result) end
				local known = known_of(result.value)
				local next_id = known.next_id
				if next_id then return go(next_id) end
				if known.is_only_about and known.state.stage == "complete" then known.state.stage = "waiting" end
				told(results.success(known))
			end))
		end
		go(id)
		return steps.operation
	end

	local function simple(method, id, told)
		--: is(method, String)
		--: is(id, String)
		--: is(told, results.ResultCallback(Nothing))
		--: returns(Running)
		return ask(method, { id }, "change", json_responses.create_result_callback_that_ignores_response_value(told))
	end
	-- address: where it's from, as long as anybody knows: aria2 forgets it once it failed.
	-- saved: the file in which it keeps the torrent that it was handed (--rpc-save-upload-metadata), if that's known.
	local function download_of(first_id, address, saved)
		--: is(first_id, String)
		--: is(address, Optional(String))
		--: is(saved, Optional(String))
		--: returns(downloads.Download)
		local function read_state(told)
			--: is(told, results.ResultCallback(downloads.State))
			--: returns(Running)
			return look(first_id, function(result)
				if result.discriminator == "done" then told(results.success(result.value.state)) else told(result) end
			end)
		end
		local function changing(told, change)
			--: is(told, results.ResultCallback(Nothing))
			--: is(change, Function({ results.OperationSequence, Known }, {}))
			--: returns(Running)
			local steps = results.create_operation_sequence()
			steps.set_current_operation(look(first_id, function(result)
				if result.discriminator ~= "done" then return told(result) end
				if steps.is_canceled() then return told({ discriminator = "stopped" }) end
				change(steps, result.value)
			end))
			return steps.operation
		end
		return { read_state = read_state, follow = function(follower) return downloads.following(tools, read_state, options.poll_ms, follower) end, pause = function(told)
			return changing(told, function(steps, known)
				local state = known.state
				if state.stage == "paused" or state.stage == "failed" or state.stage == "complete" and not state.is_shared then return told(results.success_without_value) end
				steps.set_current_operation(simple("forcePause", known.id, told))
			end)
		end, go_on = function(told)
			return changing(told, function(steps, known)
				if known.state.stage == "paused" or known.state.stage == "complete" then
					-- "complete" and not paused has nothing to go on with, which it calls an error.
					return steps.set_current_operation(simple("unpause", known.id, function(result) told(known.state.stage == "complete" and result.discriminator == "failed" and results.success_without_value or result) end))
				end
				if known.state.stage ~= "failed" then return told(results.success_without_value) end
				-- What failed can't go on there, but what it has is found again by a new one that takes its place.
				if not address then return told(results.failed("aria2 doesn't know any more where it's from")) end
				steps.set_current_operation(ask("addUri", { { discriminator = "list", items = { address } }, { discriminator = "object", fields = { dir = options.directory, continue = "true" } } }, "change", function(added)
					if added.discriminator ~= "done" then return told(added) end
					local old = known.id
					first_id = schema.text_from_json(added.value) or first_id
					steps.set_current_operation(simple("removeDownloadResult", old, told))
				end))
			end)
		end, remove = function(told)
			local steps, left = results.create_operation_sequence(), { saved }
			--: is(left, List(String))
			local function clean(result)
				--: is(result, results.Result(Nothing))
				if result.discriminator ~= "done" then return told(result) end
				local path = table.remove(left)
				if path then steps.set_current_operation(downloads.remove_file(options.folder, path, clean)) else told(results.success_without_value) end
			end
			--: is(clean, results.ResultCallback(Nothing))
			-- It lets go of one only after a moment, in which it can be nowhere.
			local function go(tries, why)
				--: is(tries, Number)
				--: is(why, String)
				--: returns()
				if tries == 0 then return told(results.failed(why)) end
				local function again(result)
					--: is(result, results.Result(Nothing))
					if result.discriminator ~= "done" and result.discriminator ~= "failed" then return told(result) end
					local next_why = result.discriminator == "failed" and result.error_message or "it doesn't let go of it"
					tools.schedule(function() go(tries - 1, next_why) end, tools.now_ms() + 50)
				end
				--: is(again, results.ResultCallback(Nothing))
				steps.set_current_operation(look(first_id, function(result)
					if result.discriminator == "failed" and tries < TRIES then return clean(results.success_without_value) end
					if result.discriminator ~= "done" then return told(result) end
					local known = result.value
					if known.state.stage ~= "complete" and #left < 2 then
						for _, one in ipairs(known.state.files) do left[#left + 1] = one.path end
						local one = known.state.files[1]
						-- What it knows of an unfinished one lies beside it, named like the torrent if there's one.
						if one then left[#left + 1] = (one.path:match("^([^/]*)/") or one.path) .. ".aria2" end
					end
					if not known.is_over then return steps.set_current_operation(simple("forceRemove", known.id, again)) end
					steps.set_current_operation(simple("removeDownloadResult", known.id, function(removed)
						if removed.discriminator ~= "done" then return again(removed) end
						if known.id ~= first_id then return steps.set_current_operation(simple("removeDownloadResult", first_id, function() clean(results.success_without_value) end)) end
						clean(results.success_without_value)
					end))
				end))
			end
			go(TRIES, "")
			return steps.operation
		end }
	end
	local function add(method, arguments, address, saved, told)
		--: is(method, String)
		--: is(arguments, List(Json))
		--: is(address, Optional(String))
		--: is(saved, Optional(String))
		--: is(told, results.ResultCallback(downloads.Download))
		--: returns(Running)
		return ask(method, arguments, "change", function(result)
			if result.discriminator ~= "done" then return told(result) end
			told(results.success(download_of(schema.text_from_json(result.value) or "", address, saved)))
		end)
	end
	-- That a file with this name is there already isn't a reason to write into it.
	local SETTINGS = { discriminator = "object", fields = { dir = options.directory, ["auto-file-renaming"] = "true", ["allow-overwrite"] = "false" } } --: is(SETTINGS, Json)
	return { start = function(address, told) return add("addUri", { { discriminator = "list", items = { address } }, SETTINGS }, address, nil, told) end,
		start_torrent = function(content, told) return add("addTorrent", { hash.base64_from_bytes(content), { discriminator = "list", items = {} }, SETTINGS }, nil, hash.hex_from_bytes(hash.sha1(content)) .. ".torrent", told) end,
		list = function(told)
			local steps, all, skipped = results.create_operation_sequence(), {}, {}
			--: is(all, List(downloads.Download)); is(skipped, Set(String))
			local kinds = { { "tellActive" }, { "tellWaiting", 0, 1000 }, { "tellStopped", 0, 1000 } }
			--: is(kinds, List(List(Json)))
			local rows = {}
			--: is(rows, List(Json))
			local function go(i)
				--: is(i, Number)
				--: returns()
				local kind = kinds[i]
				if not kind then
					for _, one in ipairs(rows) do for _, id in ipairs(schema.items_from_json(schema.get_field_from_json_object(one, "followedBy")) or {}) do skipped[schema.text_from_json(id) or ""] = true end end
					for _, one in ipairs(rows) do
						local id = schema.text_from_json(schema.get_field_from_json_object(one, "gid")) or ""
						if not skipped[id] then all[#all + 1] = download_of(id, nil, nil) end
					end
					return told(results.success(all))
				end
				steps.set_current_operation(ask(schema.text_from_json(kind[1]) or "", { unpack(kind, 2) }, "read_only", function(result)
					if result.discriminator ~= "done" then return told(result) end
					for _, one in ipairs(schema.items_from_json(result.value) or {}) do rows[#rows + 1] = one end
					go(i + 1)
				end))
			end
			go(1)
			return steps.operation
		end,
		limit_speed = function(bytes_per_second, told)
			return ask("changeGlobalOption", { { discriminator = "object", fields = { ["max-overall-download-limit"] = ("%d"):format(bytes_per_second or 0) } } }, "change", json_responses.create_result_callback_that_ignores_response_value(told))
		end }
end
