-- Torrents by Transmission, 4.1 or newer (https://github.com/transmission/transmission/blob/main/docs/rpc-spec.md).
--
--   transmission({ tools, ask, directory, poll_ms }) -> Downloads. ask: net.json_rpc_http_client's, with its token_header "X-Transmission-Session-Id". directory: where it puts files
-- It has only torrents: other addresses fail. A torrent's address can also be that of a .torrent file on the web, which it gets itself.
-- Just after it was started it answers before it has read its torrents, so `list` can be too short then, and nothing says so.
local downloads = require("downloads.download")
local hash = require("web.hash")
local json = require("web.json")
local json_rpc = require("net.json_rpc_http_client")
local json_responses = require("downloads.json_responses")
local results = require("results")
local schema = require("net.json_schema")

--: local Json = json.Json
--: local Running = results.Operation
--: local Nothing = results.NoValue
--: Options = { tools = results.EventLoop, ask = json_rpc.CallJsonRpcMethod, directory = String, poll_ms = Number }

local FIELDS = { discriminator = "list", items = { "name", "status", "error", "error_string", "left_until_done", "size_when_done", "have_valid", "files", "metadata_percent_complete" } }
--: is(FIELDS, Json)
-- "status" there: 0 stopped, 1 and 2 checking, 3 and 5 waiting for their turn, 4 loading, 6 giving. "error" 3: of this machine; 1 and 2 are a tracker's, which others make up for.
local WAITING = { [1] = true, [2] = true, [3] = true }
--: is(WAITING, Set(Number))

return function(options)
	--: is(options, Options)
	local tools, ask = options.tools, options.ask
	local function object(fields)
		--: is(fields, schema.Fields)
		--: returns(Json)
		return { discriminator = "object", fields = fields }
	end
	local function count(value)
		--: is(value, Optional(Json))
		--: returns(Number)
		return type(value) == "number" and value or 0
	end
	local function download_of(id)
		--: is(id, String)
		--: returns(downloads.Download)
		local ids = { discriminator = "list", items = { id } } --: is(ids, Json)
		local function read_state(told)
			--: is(told, results.ResultCallback(downloads.State))
			--: returns(Running)
			return ask("torrent_get", object({ ids = ids, fields = FIELDS }), "read_only", function(result)
				if result.discriminator ~= "done" then return told(result) end
				local own = schema.fields_from_json((schema.items_from_json(schema.get_field_from_json_object(result.value, "torrents")) or {})[1])
				if not own then return told(results.failed("it was removed")) end
				local status, total, left, files = count(own.status), count(own.size_when_done), count(own.left_until_done), {}
				--: is(files, List(downloads.LoadedFile))
				for _, one in ipairs(schema.items_from_json(own.files) or {}) do
					local file = schema.fields_from_json(one)
					if file then files[#files + 1] = { path = schema.text_from_json(file.name) or "", size_bytes = count(file.length), done_bytes = count(file.bytes_completed) } end
				end
				local is_known = count(own.metadata_percent_complete) >= 1
				local is_complete = is_known and left == 0 and not WAITING[status]
				local has_failed, why = count(own.error) == 3, schema.text_from_json(own.error_string) or ""
				local state = { stage = has_failed and "failed" or is_complete and "complete" or status == 0 and "paused" or (WAITING[status] or not is_known) and "waiting" or "loading", why = why, name = schema.text_from_json(own.name) or "",
					done_bytes = is_known and total - left or 0, total_bytes = is_known and total or nil, is_shared = is_complete and status >= 5, files = files } --: is(state, downloads.State)
				told(results.success(state))
			end)
		end
		local function simple(method, more, told)
			--: is(method, String)
			--: is(more, schema.Fields)
			--: is(told, results.ResultCallback(Nothing))
			--: returns(Running)
			more.ids = ids
			return ask(method, object(more), "change", json_responses.create_result_callback_that_ignores_response_value(told))
		end
		return { read_state = read_state, follow = function(follower) return downloads.following(tools, read_state, options.poll_ms, follower) end, pause = function(told) return simple("torrent_stop", {}, told) end,
			go_on = function(told) return simple("torrent_start", {}, told) end, remove = function(told)
				local steps = results.create_operation_sequence()
				steps.set_current_operation(read_state(function(state)
					if state.discriminator ~= "done" then return told(state) end
					if steps.is_canceled() then return told({ discriminator = "stopped" }) end
					steps.set_current_operation(simple("torrent_remove", { delete_local_data = state.value.stage ~= "complete" }, told))
				end))
				return steps.operation
			end }
	end
	local function add(fields, told)
		--: is(fields, schema.Fields)
		--: is(told, results.ResultCallback(downloads.Download))
		--: returns(Running)
		fields.download_dir = options.directory
		return ask("torrent_add", object(fields), "change", function(result)
			if result.discriminator ~= "done" then return told(result) end
			local id = schema.text_from_json(schema.get_field_from_json_object(schema.get_field_from_json_object(result.value, "torrent_added") or schema.get_field_from_json_object(result.value, "torrent_duplicate"), "hash_string"))
			if id then told(results.success(download_of(id))) else told(results.failed("it didn't say which one it is")) end
		end)
	end
	return { start = function(address, told) return add({ filename = address }, told) end, start_torrent = function(content, told) return add({ metainfo = hash.base64_from_bytes(content) }, told) end, list = function(told)
		return ask("torrent_get", object({ fields = { discriminator = "list", items = { "hash_string" } } }), "read_only", function(result)
			if result.discriminator ~= "done" then return told(result) end
			local all = {}
			--: is(all, List(downloads.Download))
			for _, one in ipairs(schema.items_from_json(schema.get_field_from_json_object(result.value, "torrents")) or {}) do all[#all + 1] = download_of(schema.text_from_json(schema.get_field_from_json_object(one, "hash_string")) or "") end
			told(results.success(all))
		end)
	end, limit_speed = function(bytes_per_second, told)
		-- It counts in thousands of bytes.
		return ask("session_set", object({ speed_limit_down_enabled = bytes_per_second ~= nil, speed_limit_down = math.max(1, math.floor((bytes_per_second or 100000) / 1000)) }), "change", json_responses.create_result_callback_that_ignores_response_value(told))
	end }
end
