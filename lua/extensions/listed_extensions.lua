-- The extensions of all programs that were found, as one list (search.item_list): a row for each extension in each program, so one that two programs have is two rows.
--
--   listed_extensions(tools, programs, update_record_storage, get_current_unix_seconds) -> ExtensionsOfAll. programs: extensions.extensible's, in the order in which they're shown
--     update_record_storage: where what the last check for updates found is kept; nil: only until the program ends. get_current_unix_seconds: nil with it
--     check_for_extension_updates(told): asks the marketplaces of all programs about their extensions, which sends them the list, so it's only called when the person asks or has turned checking on.
--       Rows then have what was found. told: how many updates there are, with a loss for each program that couldn't be asked
--     last_extension_update_check_unix_seconds() -> when check_for_extension_updates last started, or nil
--     rows_of_all: the Listing. Each `list` asks all programs again. It tells who follows it what look_at finds to be different; what other programs change in between is only seen by the next `list`
--     list_known_rows(told): as `list`, from what was found last if anything was, for who asks often
--     look_at(program, told): asks this program again
--     known_in(program) -> what was found there last, or nil
--     extension_at(key) -> the program and its extension that this row was last, or nil
--   Rows have no functions: what changes an extension can be undone, which the functions of rows can't (pdog.changing_extensions). Properties, of which a row has those that are known:
--     app: the program. program: its program_id. version. identifier: the extension's id. note: what it says it is. folder: where its files are
--     fixed: why it can't be changed or removed here, as extensions.extensible has it
--     available_update: the newer version that the last check found, "Up to date", "Not checked", or "Unknown: " and why that can't be told. Not set for one that can't be changed or whose program has no check. What was found no longer counts
--       once the extension or its program has another version
local extensible = require("extensions.extensible")
local property = require("search.property")
local results = require("results")
local rows = require("search.item_list")
local json = require("web.json")
local values = require("web.json_validation")

--: local Extensible = extensible.ExtensibleProgram
--: local Installed = extensible.InstalledExtension
--: local There = extensible.InstalledThere
--: ProgramExtension = { in_program = Extensible, there_extension = Installed }
--: ExtensionsOfAll = {
--:   rows_of_all = rows.Listing,
--:   list_known_rows = Function({ results.ResultCallback(results.ListPage(rows.Row)) }, { results.Operation }),
--:   look_at = Function({ Extensible, results.ResultCallback(results.WithDataLosses(There)) }, { results.Operation }),
--:   known_in = Function({ Extensible }, { Optional(There) }),
--:   extension_at = Function({ String }, { Optional(ProgramExtension) }),
--:   check_for_extension_updates = Function({ results.ResultCallback(results.WithDataLosses(UpdateCheckOutcome)) }, { results.Operation }),
--:   last_extension_update_check_unix_seconds = Function({}, { Optional(Number) }),
--: }
--: UpdateCheckOutcome = { available_update_count = Number }
-- checked_installed_version: "" for one without a version. One of available_version and unknown_update_reason is set.
--: ExtensionUpdateFinding = { checked_installed_version = String, found_available_version = Optional(String), unknown_update_reason = Optional(String) }
--: ProgramUpdateFindings = { checked_program_version = String, findings_by_extension_id = Map(String, ExtensionUpdateFinding) }
--: UpdateRecordStorage = { read_update_record = Function({}, { Optional(String) }), write_update_record = Function({ String }, {}) }
--: is_data_type(UpdateRecordStorage)

-- A key is part of an address, so it has letters, digits, "." and "-" as they are, and every other byte as "_" and two digits.
local function key_of(program, id)
	--: is(program, Extensible); is(id, String)
	--: returns(String)
	return ((program.program_id .. "/" .. id):gsub("[^%w.-]", function(one) return ("_%02x"):format(one:byte() or 0) end))
end

local function row_of(program, one, available_update)
	--: is(program, Extensible); is(one, Installed); is(available_update, Optional(String))
	--: returns(rows.Row)
	local properties = {} --: is(properties, List(property.Property))
	local function add(name, value)
		--: is(name, String); is(value, Optional(String))
		--: returns()
		if value then properties[#properties + 1] = { discriminator = "text", name = name, text = value } end
	end
	add("app", program.app_name)
	add("program", program.program_id)
	add("version", one.extension_version)
	add("identifier", one.extension_id)
	add("note", one.extension_about)
	add("folder", one.extension_folder)
	add("fixed", one.extension_fixed)
	add("available_update", available_update)
	local row = { key = key_of(program, one.extension_id), name = one.extension_name, properties = properties } --: is(row, rows.Row)
	return row
end

local function is_same(one, other)
	--: is(one, Installed); is(other, Installed)
	--: returns(Boolean)
	return one.extension_name == other.extension_name and one.extension_version == other.extension_version and one.extension_about == other.extension_about and one.extension_folder == other.extension_folder and one.extension_fixed == other.extension_fixed
end

-- A damaged record is the same as none: everything in it can be asked again.
local function parse_update_record(text)
	--: is(text, String)
	--: returns(Optional(Number), Map(String, ProgramUpdateFindings))
	local whole = json.parse(text)
	local by_program = {} --: is(by_program, Map(String, ProgramUpdateFindings))
	if whole == nil then return nil, by_program end
	local worked, checked_at = pcall(function()
		local fields = values.expect_fields(whole)
		for program_id, value in pairs(values.expect_fields(fields.programs)) do
			local of = values.expect_fields(value)
			local findings = {} --: is(findings, Map(String, ExtensionUpdateFinding))
			for id, one in pairs(values.expect_fields(of.extensions)) do
				local found = values.expect_fields(one)
				local available, unknown = found.available, found.unknown
				findings[id] = { checked_installed_version = values.expect_text(found.installed), found_available_version = type(available) == "string" and available or nil, unknown_update_reason = type(unknown) == "string" and unknown or nil }
			end
			by_program[program_id] = { checked_program_version = values.expect_text(of.version), findings_by_extension_id = findings }
		end
		return values.expect_number(fields.checked_at)
	end)
	if not worked then return nil, {} end
	return checked_at, by_program
end

local function serialize_update_record(checked_at, by_program)
	--: is(checked_at, Number); is(by_program, Map(String, ProgramUpdateFindings))
	--: returns(String)
	local programs = {} --: is(programs, Map(String, json.Json))
	for program_id, of in pairs(by_program) do
		local extensions = {} --: is(extensions, Map(String, json.Json))
		for id, one in pairs(of.findings_by_extension_id) do
			local fields = { installed = one.checked_installed_version } --: is(fields, Map(String, json.Json))
			fields.available, fields.unknown = one.found_available_version, one.unknown_update_reason
			extensions[id] = { discriminator = "object", fields = fields }
		end
		programs[program_id] = { discriminator = "object", fields = { version = of.checked_program_version, extensions = { discriminator = "object", fields = extensions } } }
	end
	return json.serialize({ discriminator = "object", fields = { checked_at = checked_at, programs = { discriminator = "object", fields = programs } } })
end

return function(tools, programs, update_record_storage, get_current_unix_seconds)
	--: is(tools, results.EventLoop); is(programs, List(Extensible)); is(update_record_storage, Optional(UpdateRecordStorage)); is(get_current_unix_seconds, Optional(Function({}, { Number })))
	local states = {} --: is(states, Map(String, There))
	local followers = {} --: is(followers, List(results.EventListener(rows.ListChanges)))
	local last_check_unix_seconds, findings_by_program_id = parse_update_record(update_record_storage and update_record_storage.read_update_record() or "") --: is(last_check_unix_seconds, Optional(Number)); is(findings_by_program_id, Map(String, ProgramUpdateFindings))

	-- The property available_update of a row.
	local function available_update_of(program, one)
		--: is(program, Extensible); is(one, Installed)
		--: returns(Optional(String))
		local reason, state = program.update_check_unavailable_reason, states[program.program_id]
		if reason then return "Unknown: " .. reason end
		-- What can't be changed here has no updates to speak of: why it can't is said beside it.
		if not program.find_extension_updates or not state or state.program_fixed or one.extension_fixed then return nil end
		local of, installed = findings_by_program_id[program.program_id], one.extension_version or ""
		local finding = of and of.checked_program_version == (state.installed_program_version or "") and of.findings_by_extension_id[one.extension_id] or nil
		if not finding then return "Not checked" end
		if finding.found_available_version == installed then return "Up to date" end
		if finding.checked_installed_version ~= installed then return "Not checked" end
		if finding.unknown_update_reason then return "Unknown: " .. finding.unknown_update_reason end
		return finding.found_available_version or "Up to date"
	end
	local function row_now(program, one)
		--: is(program, Extensible); is(one, Installed)
		--: returns(rows.Row)
		return row_of(program, one, available_update_of(program, one))
	end
	local function tell_followers(changed, gone)
		--: is(changed, List(rows.Row)); is(gone, List(String))
		--: returns()
		if #changed + #gone > 0 then for _, one in ipairs({ unpack(followers) }) do one.on_event({ changed_rows = changed, removed_keys = gone }) end end
	end

	local function look(program, told)
		--: is(program, Extensible); is(told, results.ResultCallback(results.WithDataLosses(There)))
		--: returns(results.Operation)
		return program.list_extensions(function(listed)
			if listed.discriminator ~= "done" then return told(listed) end
			local before, now = states[program.program_id], listed.value.value
			local said_before = {} --: is(said_before, Map(String, String))
			for _, one in ipairs(before and before.extensions or {}) do said_before[one.extension_id] = available_update_of(program, one) or "" end
			states[program.program_id] = now
			if before and #followers > 0 then
				local changed, gone, was = {}, {}, {} --: is(changed, List(rows.Row)); is(gone, List(String)); is(was, Map(String, Installed))
				for _, one in ipairs(before.extensions) do was[one.extension_id] = one end
				for _, one in ipairs(now.extensions) do
					local old = was[one.extension_id]
					if not old or not is_same(old, one) or said_before[one.extension_id] ~= (available_update_of(program, one) or "") then changed[#changed + 1] = row_now(program, one) end
					was[one.extension_id] = nil
				end
				for id in pairs(was) do gone[#gone + 1] = key_of(program, id) end
				tell_followers(changed, gone)
			end
			told(listed)
		end)
	end

	-- All programs at once, as each takes a second or more. asks_again: also those that answered before.
	local function list(told, asks_again)
		--: is(told, results.ResultCallback(results.ListPage(rows.Row))); is(asks_again, Boolean)
		--: returns(results.Operation)
		local running, left, is_stopped = {}, #programs, false --: is(running, List(results.Operation))
		local losses = {} --: is(losses, List(results.DataLoss))
		local function finish()
			--: returns()
			local all = {} --: is(all, List(rows.Row))
			for _, program in ipairs(programs) do
				local state = states[program.program_id]
				for _, one in ipairs(state and state.extensions or {}) do all[#all + 1] = row_now(program, one) end
			end
			told(results.success_with_list_page(all, nil, losses))
		end
		if left == 0 then return results.deliver_later(tools, told, results.success_with_list_page({}, nil, losses)) end
		local function over()
			--: returns()
			left = left - 1
			if left == 0 and not is_stopped then finish() end
		end
		for _, program in ipairs(programs) do
			if states[program.program_id] and not asks_again then
				tools.schedule(function() over() end, tools.now_ms())
				continue
			end
			running[#running + 1] = look(program, function(listed)
				if listed.discriminator == "done" then for _, one in ipairs(listed.value.data_losses) do losses[#losses + 1] = one end
				else
					states[program.program_id] = nil
					losses[#losses + 1] = { lost_item_description = "the extensions of " .. program.app_name, reason = results.error_message_from_result(listed) }
				end
				over()
			end)
		end
		return { cancel = function()
			if is_stopped or left == 0 then return end
			is_stopped = true
			for _, one in ipairs(running) do one.cancel() end
			told({ discriminator = "stopped" })
		end }
	end

	local function find(key)
		--: is(key, String)
		--: returns(Optional(ProgramExtension))
		for _, program in ipairs(programs) do
			local state = states[program.program_id]
			for _, one in ipairs(state and state.extensions or {}) do if key_of(program, one.extension_id) == key then return { in_program = program, there_extension = one } end end
		end
		return nil
	end

	local listing = { list = function(told) return list(told, true) end, find_row_by_key = function(key, told)
		local steps = results.create_operation_sequence()
		steps.set_current_operation(list(function(listed)
			if listed.discriminator ~= "done" then return told(listed) end
			local found = find(key)
			told(results.success(found and row_now(found.in_program, found.there_extension) or nil))
		end, false))
		return steps.operation
	end, subscribe_to_changes = function(follower)
		followers[#followers + 1] = follower
		tools.schedule(function() follower.on_started({ can_have_missed_events = false }) end, tools.now_ms())
		return { cancel = function() for i, one in ipairs(followers) do if one == follower then table.remove(followers, i) break end end end }
	end } --: is(listing, rows.Listing)
	local waiting_for_check = {} --: is(waiting_for_check, List(results.ResultCallback(results.WithDataLosses(UpdateCheckOutcome))))

	local function save_findings()
		--: returns()
		local storage, at = update_record_storage, last_check_unix_seconds
		if storage and at then storage.write_update_record(serialize_update_record(at, findings_by_program_id)) end
	end
	-- Asks one program's marketplace. done(count of updates, why it couldn't be asked or nil).
	local function check_program(program, done)
		--: is(program, Extensible); is(done, Function({ Number, Optional(String) }, {}))
		--: returns()
		local find_updates = program.find_extension_updates
		if not find_updates then return done(0, nil) end
		look(program, function(listed)
			if listed.discriminator ~= "done" then return done(0, results.error_message_from_result(listed)) end
			local state = listed.value.value
			local checkable, version_by_id = {}, {} --: is(checkable, List(Installed)); is(version_by_id, Map(String, String))
			-- What can't be changed here can't be updated either, so it isn't sent.
			for _, one in ipairs(not state.program_fixed and state.extensions or {}) do
				if not one.extension_fixed then checkable[#checkable + 1], version_by_id[one.extension_id] = one, one.extension_version or "" end
			end
			local function store_program_findings(by_id, count)
				--: is(by_id, Map(String, ExtensionUpdateFinding)); is(count, Number)
				--: returns()
				local said_before = {} --: is(said_before, Map(String, String))
				for _, one in ipairs(state.extensions) do said_before[one.extension_id] = available_update_of(program, one) or "" end
				findings_by_program_id[program.program_id] = { checked_program_version = state.installed_program_version or "", findings_by_extension_id = by_id }
				local changed = {} --: is(changed, List(rows.Row))
				for _, one in ipairs(state.extensions) do
					if said_before[one.extension_id] ~= (available_update_of(program, one) or "") then changed[#changed + 1] = row_now(program, one) end
				end
				tell_followers(changed, {})
				done(count, nil)
			end
			if #checkable == 0 then return store_program_findings({}, 0) end
			find_updates(checkable, function(found)
				if found.discriminator ~= "done" then return done(0, results.error_message_from_result(found)) end
				local by_id, count = {}, 0 --: is(by_id, Map(String, ExtensionUpdateFinding))
				-- One that nothing is said about has no newer version that the program can run.
				for id, installed in pairs(version_by_id) do by_id[id] = { checked_installed_version = installed, found_available_version = nil, unknown_update_reason = nil } end
				for _, update in ipairs(found.value.value) do
					local installed = version_by_id[update.updatable_extension_id]
					if installed then
						by_id[update.updatable_extension_id], count = { checked_installed_version = installed, found_available_version = update.available_version, unknown_update_reason = nil }, count + 1
					end
				end
				for _, loss in ipairs(found.value.data_losses) do
					local installed = version_by_id[loss.lost_item_description]
					if installed then by_id[loss.lost_item_description] = { checked_installed_version = installed, found_available_version = nil, unknown_update_reason = loss.reason } end
				end
				store_program_findings(by_id, count)
			end)
		end)
	end

	local function check_for_extension_updates(told)
		--: is(told, results.ResultCallback(results.WithDataLosses(UpdateCheckOutcome)))
		--: returns(results.Operation)
		-- A check that is running answers for those who ask meanwhile.
		local operation = { cancel = function() end } --: is(operation, results.Operation)
		waiting_for_check[#waiting_for_check + 1] = told
		if #waiting_for_check > 1 then return operation end
		last_check_unix_seconds = get_current_unix_seconds and get_current_unix_seconds() or 0
		save_findings()
		local left, total, losses = #programs, 0, {} --: is(losses, List(results.DataLoss))
		local function finish()
			--: returns()
			save_findings()
			local asking = waiting_for_check
			waiting_for_check = {}
			local outcome = { available_update_count = total } --: is(outcome, UpdateCheckOutcome)
			for _, one in ipairs(asking) do one(results.success_with_data_losses(outcome, losses)) end
		end
		if left == 0 then
			tools.schedule(finish, tools.now_ms())
			return operation
		end
		for _, program in ipairs(programs) do
			check_program(program, function(count, why)
				total, left = total + count, left - 1
				if why then losses[#losses + 1] = { lost_item_description = program.app_name, reason = why } end
				if left == 0 then finish() end
			end)
		end
		return operation
	end

	local own = { check_for_extension_updates = check_for_extension_updates, last_extension_update_check_unix_seconds = function() return last_check_unix_seconds end, rows_of_all = listing, list_known_rows = function(told) return list(told, false) end, look_at = look, known_in = function(program) return states[program.program_id] end, extension_at = find } --: is(own, ExtensionsOfAll)
	return own
end
