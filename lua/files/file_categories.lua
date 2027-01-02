-- Categories of files by their name alone, for sorting, filtering and rules, which shouldn't have to read each file.
local text_operations = require("unicode.text_operations")

local M = {}

-- label: For the user, in the plural.
-- type_noun: What a single file is called after its extension, as in "PNG image".
-- count_noun_singular, count_noun_plural: What files are called after their number, as in "9 audio files".
--: FileCategory = { id = String, label = String, type_noun = String, count_noun_singular = String, count_noun_plural = String }

-- In the order in which they are listed.
M.categories = {
	{ id = "folder", label = "Folders", type_noun = "folder", count_noun_singular = "folder", count_noun_plural = "folders" },
	{ id = "image", label = "Images", type_noun = "image", count_noun_singular = "image", count_noun_plural = "images" },
	{ id = "video", label = "Videos", type_noun = "video", count_noun_singular = "video", count_noun_plural = "videos" },
	{ id = "audio", label = "Audio", type_noun = "audio", count_noun_singular = "audio file", count_noun_plural = "audio files" },
	{ id = "document", label = "Documents", type_noun = "document", count_noun_singular = "document", count_noun_plural = "documents" },
	{ id = "table", label = "Spreadsheets and tables", type_noun = "table", count_noun_singular = "table", count_noun_plural = "tables" },
	{ id = "text", label = "Text and code", type_noun = "file", count_noun_singular = "text file", count_noun_plural = "text files" },
	{ id = "archive", label = "Archives", type_noun = "archive", count_noun_singular = "archive", count_noun_plural = "archives" },
	{ id = "model", label = "3D models", type_noun = "3D model", count_noun_singular = "3D model", count_noun_plural = "3D models" },
	{ id = "font", label = "Fonts", type_noun = "font", count_noun_singular = "font", count_noun_plural = "fonts" },
	{ id = "other", label = "Other files", type_noun = "file", count_noun_singular = "other file", count_noun_plural = "other files" },
}
--: is(M.categories, List(FileCategory))

local EXTENSIONS_BY_CATEGORY_ID = {
	image = "png jpg jpeg jpe jfif gif webp avif jxl bmp svg svgz tif tiff ico heic heif psd psb xcf kra raw dng cr2 cr3 nef arw orf rw2 tga exr hdr qoi ora krz",
	video = "mp4 m4v mkv webm mov avi wmv flv mpg mpeg mts m2ts ogv 3gp vob",
	audio = "mp3 m4a m4b aac flac ogg oga opus wav wma aiff aif ape alac mid midi",
	document = "pdf doc docx docm odt rtf ppt pptx odp epub mobi azw3 djvu pages key",
	table = "xls xlsx xlsm ods csv tsv sqlite db numbers parquet",
	text = "txt md markdown log json jsonl yaml yml toml ini cfg conf env xml html htm css js mjs cjs ts tsx jsx lua luau c h cc cpp cxx hpp hh rs py rb go java kt swift cs php pl sh bash fish zsh ps1 bat nix sql tex bib rst org diff patch vue svelte zig hs ml ex exs erl clj scala dart r jl asm glsl hlsl wgsl cmake make mk lock srt vtt",
	archive = "zip tar gz tgz bz2 xz txz zst 7z rar cab iso img dmg deb rpm jar apk vsix rpa",
	model = "glb gltf obj stl fbx blend 3mf ply step stp usdz dae vrm",
	font = "ttf otf woff woff2 ttc",
}
--: is(EXTENSIONS_BY_CATEGORY_ID, Map(String, String))

local category_id_by_extension = {} --: is(category_id_by_extension, Map(String, String))
for id, extensions in pairs(EXTENSIONS_BY_CATEGORY_ID) do for extension in extensions:gmatch("%S+") do category_id_by_extension[extension] = id end end

-- Returns the extension in lowercase, without the dot, or "".
function M.file_extension_from_name(name)
	--: is(name, String)
	--: returns(String)
	-- A name that only starts with a dot has no extension.
	return text_operations.lowercase_ascii(name:match("^.+%.([^.%s]+)$") or "")
end

-- Returns "other" if the extension isn't known.
function M.category_id_from_file_name(name)
	--: is(name, String)
	--: returns(String)
	return category_id_by_extension[M.file_extension_from_name(name)] or "other"
end

local type_noun_by_category_id = {} --: is(type_noun_by_category_id, Map(String, String))
for _, category in ipairs(M.categories) do type_noun_by_category_id[category.id] = category.type_noun end

-- Returns what the file is, for the user, such as "PNG image".
function M.type_label_from_file_name(name)
	--: is(name, String)
	--: returns(String)
	local file_extension, type_noun = M.file_extension_from_name(name), type_noun_by_category_id[M.category_id_from_file_name(name)] or "file"
	if file_extension == "" then return "File" end
	if not file_extension:find("^%w+$") then return file_extension .. " " .. type_noun end
	return text_operations.uppercase_ascii(file_extension) .. " " .. type_noun
end

return M
