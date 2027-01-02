-- Which files of a repository aren't code that its people write, as `foreign` and `generated_file_patterns` of its conventions say.
--
--   is_third_party_path(conventions, path): whether it is in one of the foreign folders. path: from the root of the repository
--   is_generated_source(conventions, source): whether a program made it
local function is_third_party_path(conventions, path)
	for _, folder in ipairs(conventions.foreign) do
		if path:sub(1, #folder + 1) == folder .. "/" then return true end
	end
	return false
end

local function is_generated_source(conventions, source)
	for _, pattern in ipairs(conventions.generated_file_patterns or {}) do
		if source:find(pattern) then return true end
	end
	return false
end

return { is_third_party_path = is_third_party_path, is_generated_source = is_generated_source }
