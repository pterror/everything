-- Generates the reading, writing and fields of the stored types that modules declare (generate_stored_types.lua). For lua/ratings/rating.lua, writes
-- lua/ratings/rating_stored_types.lua.
--
--   bin/luajit lua/stored_values/types_from_annotations/write_stored_types.lua [--check] [module.name ...]
--
-- Without module names, updates all that exist. --check writes nothing and fails if one is outdated.
local REPOSITORY_ROOT = arg[0]:match("^(.*)/lua/stored_values/types_from_annotations/[^/]*$") or "."
local format_source = loadfile(REPOSITORY_ROOT .. "/lua/pdog/formatted_text.lua")(REPOSITORY_ROOT)
local modules = dofile(REPOSITORY_ROOT .. "/lua/sandbox.lua").modules(REPOSITORY_ROOT .. "/lua/")
local generator = modules.load_file(REPOSITORY_ROOT .. "/lua/stored_values/types_from_annotations/generate_stored_types.lua")()
local hash = modules.require("web.hash")
local search_folding = modules.require("unicode.search_folding")
local syntax = modules.load_file(REPOSITORY_ROOT .. "/lua/annotated_lua/syntax.lua")()

local module_names = { unpack(arg) }
local only_check = module_names[1] == "--check"
if only_check then table.remove(module_names, 1) end
if #module_names == 0 then
	local found = assert(io.popen("cd '" .. REPOSITORY_ROOT .. "/lua' && grep -rl --include='*_stored_types.lua' '^-- From lua/.*write_stored_types.lua' . | LC_ALL=C sort"))
	for path in found:lines() do module_names[#module_names + 1] = path:gsub("^%./", ""):gsub("_stored_types%.lua$", ""):gsub("/", ".") end
	found:close()
end
local function read_file(path)
	local file = io.open(path, "rb")
	if not file then return nil end
	local text = file:read("*a")
	file:close()
	return text
end
local function read_module(module_name) return assert(read_file(REPOSITORY_ROOT .. "/lua/" .. module_name:gsub("%.", "/") .. ".lua")) end
local function short_hash(text) return hash.hex_from_bytes(hash.sha256(text)):sub(1, 16) end

local outdated_count = 0
for _, module_name in ipairs(module_names) do
	local path = REPOSITORY_ROOT .. "/lua/" .. module_name:gsub("%.", "/") .. "_stored_types.lua"
	local text = format_source(generator.generate_stored_types_source(syntax.parse, search_folding.fold_for_search, module_name, read_module, short_hash))
	if read_file(path) ~= text then
		if only_check then
			outdated_count = outdated_count + 1
			io.stderr:write(path, " is outdated\n")
		else
			local file = assert(io.open(path, "wb"))
			file:write(text)
			file:close()
		end
	end
end
os.exit(outdated_count == 0 and 0 or 1)
