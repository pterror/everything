-- add_changed_file_differences(problems, paths, found_files, expected_files): adds a problem for each of paths whose new source isn't the expected one.
--   paths: { [path] = anything }. found_files, expected_files: { [path] = new source, or nil for an unchanged one }
return function(problems, paths, found_files, expected_files)
	for path in pairs(paths) do
		if found_files[path] ~= expected_files[path] then problems[#problems + 1] = path .. ":\n" .. (found_files[path] or "(unchanged)") .. "\n  expected:\n" .. (expected_files[path] or "(unchanged)") end
	end
end
