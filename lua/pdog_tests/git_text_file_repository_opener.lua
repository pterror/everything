-- open_git_text_file_repository(world, directory_path, git_program) -> declared_state.git_versioned_text_files of the repository in
-- that directory, in a world of lua/pdog_tests/neighbors.lua. git_program: nil for the real one.
local git_versioned_text_files = require("declared_state.git_versioned_text_files")

return function(world, directory_path, git_program)
	return git_versioned_text_files.create_git_versioned_text_files({
		git_program = git_program or assert(world.commands.open(world.need("git", "GIT"))), git_directory = world.commands.create_path_capability(directory_path, "write"), text_file_branch_name = "main",
		version_author_name = "Ann", version_author_email_address = "ann@example.org", git_process_environment = {},
	})
end
