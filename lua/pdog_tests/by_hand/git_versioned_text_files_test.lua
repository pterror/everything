-- Versions of text files in a git repository (declared_state.git_versioned_text_files), with the real git. GIT says where it is.
local coroutine_tasks = require("coroutine_tasks")
local git = require("commands.made.git")
local neighbors = require("pdog_tests.neighbors")
local support = ...
local eq = support.eq
local T = {}

-- Runs body in a task until it has returned.
local function run_task(world, body)
	local results = nil
	coroutine_tasks.start_task(function() results = { body() } end)
	world.run(function() return results end)
	return unpack(results, 1, 2)
end

local function run_git(world, directory_path, call)
	local output = ""
	local function on_bytes(bytes) output = output .. bytes end
	local process_result = coroutine_tasks.await(function(continue)
		assert(assert(world.commands.open(world.need("git", "GIT"))):run(call, { process_working_directory = world.commands.create_path_capability(directory_path, "write") }, { on_output = on_bytes, on_stderr = on_bytes, on_exit = continue }))
	end)
	assert(process_result.process_exit_code == 0, output)
	return output
end

-- git_program: nil for the real one.
local open_files = require("pdog_tests.git_text_file_repository_opener")

local function create_repository(world)
	local directory_path = world.directory().path
	run_git(world, directory_path, git.init.call({ git.init.quiet(), git.init.bare() }))
	return open_files(world, directory_path), directory_path
end

local function save(files, expected_version_id, replaced, removed, joined_version_id, description)
	local outcome, save_error = files.local_versioned_text_files.save_text_file_version({ expected_newest_version_id = expected_version_id, replaced_text_files = replaced, removed_text_file_paths = removed or {}, requested_version_description = description or "change", joined_version_id = joined_version_id })
	if not outcome then return nil, save_error.discriminator end
	return outcome.saved_text_file_version_id, not outcome.saved_text_file_version_id and "outdated" or nil
end

local function in_world(body)
	return neighbors.create_test_in_new_neighbors_world(support, function(world) run_task(world, function() body(world) end) end)
end

T.saving_and_reading = in_world(function(world)
	local files = create_repository(world)
	local versions = files.local_versioned_text_files
	eq(assert(versions.find_newest_text_file_version_id()), "")
	local first = assert(save(files, "", { ["a b/é.toml"] = "x = 1\n", ["a b/c/d.toml"] = "\0\r\n", ["top"] = "" }, nil, nil, "first: \"ä\"\n\nand more"))
	local second = assert(save(files, first, { ["a b/é.toml"] = "x = 2" }, { "top" }))
	eq(assert(versions.find_newest_text_file_version_id()), second)
	local before, after = assert(versions.read_text_files_of_version(first, { "a b/", "top" })), assert(versions.read_text_files_of_version(second, { "a b/", "top" }))
	eq(before["a b/é.toml"], "x = 1\n") eq(before["a b/c/d.toml"], "\0\r\n") eq(before.top, "")
	eq(after["a b/é.toml"], "x = 2") eq(after["a b/c/d.toml"], "\0\r\n") eq(after.top, nil)
	eq(next(assert(versions.read_text_files_of_version(second, { "missing/" }))), nil)
	local listed = assert(versions.list_text_file_versions(second, 10))
	eq(#listed, 2) eq(listed[2].text_file_version_description, "first: \"ä\"\n\nand more") eq(listed[2].text_file_version_author, "Ann")
	eq(listed[1].parent_text_file_version_ids[1], first) eq(#assert(versions.list_text_file_versions(second, 1)), 1)
	-- A version without changes, and one that removes the last file.
	local third = assert(save(files, second, {}))
	assert(third ~= second)
	local fourth = assert(save(files, third, {}, { "a b/é.toml", "a b/c/d.toml" }))
	eq(next(assert(versions.read_text_files_of_version(fourth, { "a b/" }))), nil)
end)

T.what_is_refused = in_world(function(world)
	local files, directory_path = create_repository(world)
	local first = assert(save(files, "", { a = "1" }))
	local _, outdated = save(files, "", { a = "2" })
	eq(outdated, "outdated")
	for _, bad_path in ipairs({ "../a", "/a", "a//b", ".git/config", "a/", "" }) do eq((save(files, first, { [bad_path] = "x" })), nil, bad_path) end
	-- Of two that save at the same time, one gets through.
	local outcomes = {}
	local other_files = open_files(world, directory_path)
	for i, one in ipairs({ files, other_files }) do
		coroutine_tasks.start_task(function()
			local version_id, save_error = save(one, first, { a = "from " .. i })
			outcomes[#outcomes + 1] = version_id and "saved" or save_error
		end)
	end
	coroutine_tasks.await(function(continue)
		local function look() if #outcomes == 2 then continue(true) else world.tools.schedule(look, world.tools.now_ms() + 5) end end
		look()
	end)
	table.sort(outcomes)
	eq(table.concat(outcomes, ", "), "outdated, saved")
end)

T.a_branch_that_is_checked_out_stays = in_world(function(world)
	local directory_path = world.directory().path
	run_git(world, directory_path, git.init.call({ git.init.quiet(), git.init.raw("--initial-branch=main") }))
	local files = open_files(world, directory_path .. "/.git")
	eq((save(files, "", { a = "1" })), nil)
	-- A directory that is no repository, in one that is.
	assert(support.run(5, "mkdir", directory_path .. "/inner"))
	local inner_files = open_files(world, directory_path .. "/inner")
	eq((inner_files.local_versioned_text_files.find_newest_text_file_version_id()), nil)
end)

T.exchanging_with_another_computer = in_world(function(world)
	local _, shared_path = create_repository(world)
	local files_a, path_a = create_repository(world)
	local files_b, path_b = create_repository(world)
	for _, path in ipairs({ path_a, path_b }) do assert(support.run(5, support.program("GIT", "git"), "-C", path, "remote", "add", "shared", shared_path)) end
	local a, b = files_a.text_file_version_exchange, files_b.text_file_version_exchange
	eq(assert(a.fetch_newest_version_of_copy("shared")), "")
	local first = assert(save(files_a, "", { a = "1", b = "1" }))
	assert(a.send_newest_version_to_copy("shared"))
	eq(assert(b.fetch_newest_version_of_copy("shared")), first)
	assert(b.advance_to_text_file_version("", first))
	local from_a, from_b = assert(save(files_a, first, { a = "2" })), assert(save(files_b, first, { b = "2" }))
	assert(a.send_newest_version_to_copy("shared"))
	eq(assert(b.send_newest_version_to_copy("shared")), "newest version outdated")
	eq(assert(b.fetch_newest_version_of_copy("shared")), from_a)
	local common = assert(b.list_newest_common_version_ids(from_a, from_b))
	eq(#common, 1) eq(common[1], first)
	eq((b.advance_to_text_file_version(from_b, from_a)), nil)
	local joined = assert(save(files_b, from_b, { a = "2" }, nil, from_a))
	assert(b.send_newest_version_to_copy("shared"))
	eq(assert(a.fetch_newest_version_of_copy("shared")), joined)
	assert(a.advance_to_text_file_version(from_a, joined))
	eq(#assert(files_a.local_versioned_text_files.list_text_file_versions(joined, 1))[1].parent_text_file_version_ids, 2)
	-- Versions that began separately.
	local separate_files = create_repository(world)
	local separate = assert(save(separate_files, "", { z = "1" }))
	eq(#separate, #first)
	eq((a.fetch_newest_version_of_copy("--upload-pack=x")), nil) eq((a.fetch_newest_version_of_copy("missing")), nil)
end)

-- The process is killed while the git command with this number runs: what was saved stays, and the new version is there completely or not at all.
T.a_save_that_is_killed_at_any_git_command = in_world(function(world)
	local files, directory_path = create_repository(world)
	local newest = assert(save(files, "", { ["d/a"] = "old a", ["d/b"] = "old b" }))
	local real_program = assert(world.commands.open(world.need("git", "GIT")))
	local saved_count, failed_count, command_count = 0, 0, 0
	for killed_index = 1, 40 do
		command_count = 0
		local killing_program = { path = real_program.path, name = real_program.name, is_sandboxed = false, run = function(_, call, options, listener)
			command_count = command_count + 1
			local process, error_message, error_code = real_program:run(call, options, listener)
			if process and command_count == killed_index then process:stop() end
			return process, error_message, error_code
		end }
		local text = "new " .. killed_index
		save(open_files(world, directory_path, killing_program), newest, { ["d/a"] = text, ["d/b"] = text })
		local now = assert(files.local_versioned_text_files.find_newest_text_file_version_id())
		local content = assert(files.local_versioned_text_files.read_text_files_of_version(now, { "d/" }))
		eq(content["d/a"]:gsub("old a", ""), (content["d/b"]:gsub("old b", "")))
		if now == newest then failed_count = failed_count + 1 else
			saved_count = saved_count + 1
			eq(content["d/a"], text)
			newest = now
		end
		if killed_index > command_count then break end
	end
	assert(failed_count > 3 and saved_count > 0, failed_count .. " " .. saved_count)
	run_git(world, directory_path, git.fsck.call({ git.fsck.raw("--strict") }))
end)

return T
