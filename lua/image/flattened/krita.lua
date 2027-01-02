-- Reads what a Krita document (.kra, .krz) says about itself. maindoc.xml describes the image and its layers, documentinfo.xml the author
-- and the dates. The names are those of Krita's plugins/impex/libkra/kis_kra_tags.h and libs/pigment/KoColorModelStandardIds.cpp.
local metadata_entries = require("image.metadata.entries")
local exif_tags = require("image.metadata.exif_tags")
local property = require("search.property")
local xml = require("net.xml")

local M = {}

--: local Entry = metadata_entries.MetadataEntry
--: local Element = xml.XmlElement
-- width, height: In pixels, or nil if the file doesn't say.
-- sections: For the metadata view.
-- properties: What the file can be found by, except the width and height.
-- problems: Descriptions of what can't be read.
--: LayeredImageFacts = { width = Optional(Number), height = Optional(Number), sections = List(Entry), properties = List(property.Property), problems = List(String) }

M.MAX_LISTED_LAYERS = 10000

local LAYER_TYPE_LABELS = { paintlayer = "Paint layer", grouplayer = "Group layer", adjustmentlayer = "Filter layer", generatorlayer = "Fill layer", clonelayer = "Clone layer", shapelayer = "Vector layer", filelayer = "File layer",
	referenceimages = "Reference images", transparencymask = "Transparency mask", filtermask = "Filter mask", transformmask = "Transform mask", selectionmask = "Selection mask", colorizemask = "Colorize mask" } --: is(LAYER_TYPE_LABELS, Map(String, String))
-- Color space IDs start with the color model. Longer prefixes come first, because "GRAYA" starts with "GRAY".
local COLOR_MODEL_LABELS = { { "YCBCRA", "YCbCr/Alpha" }, { "YCBCR", "YCbCr/Alpha" }, { "CMYKA", "CMYK/Alpha" }, { "GRAYA", "Grayscale/Alpha" }, { "CMYK", "CMYK/Alpha" }, { "RGBA", "RGB/Alpha" }, { "LABA", "L*a*b*/Alpha" }, { "XYZA", "XYZ/Alpha" }, { "GRAY", "Grayscale" } } --: is(COLOR_MODEL_LABELS, List(List(String)))
local BIT_DEPTH_LABELS = { F16 = "16-bit float", F32 = "32-bit float", F64 = "64-bit float", U16 = "16-bit integer", ["16"] = "16-bit integer", U8 = "8-bit integer", ["8"] = "8-bit integer" } --: is(BIT_DEPTH_LABELS, Map(String, String))

-- Returns "RGB/Alpha" and "16-bit float" for "RGBAF16". IDs without a bit depth have 8 bits, except "LABA", which has 16.
local function find_color_space_labels(id)
	--: is(id, String)
	--: returns(Optional(String), Optional(String))
	local upper = id:upper()
	for _, prefix_and_label in ipairs(COLOR_MODEL_LABELS) do
		local prefix, model = prefix_and_label[1] or "", prefix_and_label[2] or ""
		if upper:sub(1, #prefix) == prefix then
			local depth_id = upper:sub(#prefix + 1)
			local depth = depth_id == "" and (prefix == "LABA" and "16-bit integer" or "8-bit integer") or BIT_DEPTH_LABELS[depth_id]
			if depth then return model, depth end
		end
	end
	return nil, nil
end

-- Formats "2024-07-04T18:30:05" in the same way as the times of other metadata.
local function format_time(text)
	--: is(text, String)
	--: returns(String)
	local year, month, day, clock = text:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)[T ](%d%d:%d%d:%d%d)")
	if not year or not month or not day or not clock then return text end
	return exif_tags.format_exif_date(year .. ":" .. month .. ":" .. day .. " " .. clock)
end

local function format_duration(seconds)
	--: is(seconds, Number)
	--: returns(String)
	local hours, minutes = math.floor(seconds / 3600), math.floor(seconds % 3600 / 60)
	if hours > 0 then return hours .. " h " .. minutes .. " min" end
	if minutes > 0 then return minutes .. " min" end
	return math.floor(seconds) .. " s"
end

-- describe_layer(layer_type, is_visible, opacity, blend_mode): Returns a text such as "Paint layer · visible · 100% · normal". opacity:
-- 0 to 1, or nil if the file doesn't say.
function M.describe_layer(layer_type, is_visible, opacity, blend_mode)
	--: is(layer_type, String); is(is_visible, Boolean); is(opacity, Optional(Number)); is(blend_mode, Optional(String))
	--: returns(String)
	local parts = { layer_type, is_visible and "visible" or "hidden" } --: is(parts, List(String))
	if opacity then parts[#parts + 1] = math.floor(math.max(0, math.min(1, opacity)) * 100 + 0.5) .. "%" end
	if blend_mode and blend_mode ~= "" then parts[#parts + 1] = blend_mode end
	return table.concat(parts, " · ")
end

--: LayerListLimit = { remaining_layer_count = Number, omitted_layer_count = Number }

-- Lists the layers in `element`. The masks and child layers of each layer are its child entries. The first layer is the top one, as in the
-- file.
local function list_layers(element, list_limit)
	--: is(element, Element); is(list_limit, LayerListLimit)
	--: returns(List(Entry))
	local layer_entries = {} --: is(layer_entries, List(Entry))
	for _, container_name in ipairs({ "layers", "masks" }) do
		local container = xml.find_child_element(element, container_name, nil)
		for _, layer in ipairs(container and xml.get_child_elements(container, nil, nil) or {}) do
			if list_limit.remaining_layer_count <= 0 then
				list_limit.omitted_layer_count = list_limit.omitted_layer_count + 1
				continue
			end
			list_limit.remaining_layer_count = list_limit.remaining_layer_count - 1
			local attributes = layer.attributes
			local name, layer_type = attributes.name or "", attributes.nodetype or ""
			local opacity = tonumber(attributes.opacity or "")
			local blend_mode = attributes.passthrough == "1" and "pass through" or attributes.compositeop
			-- Masks have no blend mode and no opacity.
			local description = M.describe_layer(LAYER_TYPE_LABELS[layer_type] or layer_type, attributes.visible ~= "0", container_name == "layers" and opacity and opacity / 255 or nil, container_name == "layers" and blend_mode or nil)
			local child_entries = list_layers(layer, list_limit)
			if name == "" then name = "(unnamed)" end
			if #child_entries == 0 then
				layer_entries[#layer_entries + 1] = metadata_entries.create_text_entry(name, description)
			else
				table.insert(child_entries, 1, metadata_entries.create_text_entry(LAYER_TYPE_LABELS[layer_type] or layer_type, description:match(" · (.*)$") or ""))
				layer_entries[#layer_entries + 1] = metadata_entries.create_group_entry(name, child_entries)
			end
		end
	end
	return layer_entries
end

-- Returns the texts of the child elements by element name, without empty ones.
local function collect_texts(element)
	--: is(element, Optional(Element))
	--: returns(Map(String, String))
	local texts = {} --: is(texts, Map(String, String))
	for _, child in ipairs(element and xml.get_child_elements(element, nil, nil) or {}) do
		local text = xml.get_text_content(child):gsub("^%s+", ""):gsub("%s+$", "")
		if text ~= "" and not texts[child.name] then texts[child.name] = text end
	end
	return texts
end

-- Takes width and height over into the facts if both are whole numbers of pixels that an image can have.
function M.set_image_dimensions_if_valid(facts, width, height)
	--: is(facts, LayeredImageFacts); is(width, Optional(Number)); is(height, Optional(Number))
	--: returns()
	if width and height and width >= 1 and height >= 1 and width % 1 == 0 and height % 1 == 0 and width < 2 ^ 31 and height < 2 ^ 31 then
		facts.width, facts.height = width, height
	end
end

-- read_facts(texts_by_path): Returns the facts. texts_by_path: The contents of the entries that exist.
function M.read_facts(texts_by_path)
	--: is(texts_by_path, Map(String, String))
	--: returns(LayeredImageFacts)
	local facts = { width = nil, height = nil, sections = {}, properties = {}, problems = {} } --: is(facts, LayeredImageFacts)
	local function add_property(name, text)
		--: is(name, String); is(text, Optional(String))
		--: returns()
		if text and text ~= "" then facts.properties[#facts.properties + 1] = { discriminator = "text", name = name, text = text } end
	end
	local main_document_text = texts_by_path["maindoc.xml"]
	local main_document, parse_error = nil, nil --: is(main_document, Optional(Element)); is(parse_error, Optional(String))
	if main_document_text then main_document, parse_error = xml.parse(main_document_text) end
	local image = main_document and main_document.name == "DOC" and xml.find_child_element(main_document, "IMAGE", nil) or nil
	local image_entries, layer_entries = {}, {} --: is(image_entries, List(Entry)); is(layer_entries, List(Entry))
	if not main_document_text then facts.problems[1] = "there is no maindoc.xml in the file" elseif not image then facts.problems[1] = "maindoc.xml can't be read: " .. (parse_error or "it has no image") end
	if main_document and image then
		local attributes = image.attributes
		local width, height = tonumber(attributes.width or ""), tonumber(attributes.height or "")
		M.set_image_dimensions_if_valid(facts, width, height)
		-- In pixels per inch (kis_kra_saver.cpp writes the resolution in points times 72).
		local horizontal_ppi, vertical_ppi = tonumber(attributes["x-res"] or ""), tonumber(attributes["y-res"] or "")
		if horizontal_ppi and vertical_ppi and horizontal_ppi > 0 and vertical_ppi > 0 then
			local function round(value)
				--: is(value, Number)
				--: returns(String, Number)
				return ("%.2f"):format(value):gsub("%.?0+$", "")
			end
			metadata_entries.add_text(image_entries, "Resolution", (horizontal_ppi == vertical_ppi and round(horizontal_ppi) or round(horizontal_ppi) .. " × " .. round(vertical_ppi)) .. " ppi")
		end
		local color_space_id = attributes.colorspacename or ""
		local model, depth = find_color_space_labels(color_space_id)
		metadata_entries.add_text(image_entries, "Color model", model or color_space_id)
		metadata_entries.add_text(image_entries, "Bit depth", depth)
		metadata_entries.add_text(image_entries, "Color profile", attributes.profile)
		metadata_entries.add_text(image_entries, "Description", attributes.description)
		local editor, version = main_document.attributes.editor or "", main_document.attributes.kritaVersion or ""
		local software = editor .. (editor ~= "" and version ~= "" and " " or "") .. version
		metadata_entries.add_text(image_entries, "Software", software)
		add_property("software", software)
		local list_limit = { remaining_layer_count = M.MAX_LISTED_LAYERS, omitted_layer_count = 0 } --: is(list_limit, LayerListLimit)
		layer_entries = list_layers(image, list_limit)
		if list_limit.omitted_layer_count > 0 then facts.problems[#facts.problems + 1] = list_limit.omitted_layer_count .. " more layers aren't listed" end
	end
	local document_entries = {} --: is(document_entries, List(Entry))
	local info_text = texts_by_path["documentinfo.xml"]
	local document_info, document_info_error = nil, nil --: is(document_info, Optional(Element)); is(document_info_error, Optional(String))
	if info_text then document_info, document_info_error = xml.parse(info_text) end
	if info_text and not document_info then facts.problems[#facts.problems + 1] = "documentinfo.xml can't be read: " .. (document_info_error or "") end
	if document_info then
		local about_texts, author_texts = collect_texts(xml.find_child_element(document_info, "about", nil)), collect_texts(xml.find_child_element(document_info, "author", nil))
		local name = author_texts["full-name"] or ((author_texts["creator-first-name"] or "") .. " " .. (author_texts["creator-last-name"] or "")):gsub("^%s+", ""):gsub("%s+$", "")
		local seconds, created, changed = tonumber(about_texts["editing-time"] or ""), about_texts["creation-date"], about_texts.date
		metadata_entries.add_text(document_entries, "Title", about_texts.title)
		metadata_entries.add_text(document_entries, "Subject", about_texts.subject)
		metadata_entries.add_text(document_entries, "Description", about_texts.abstract or about_texts.description)
		metadata_entries.add_text(document_entries, "Keywords", about_texts.keyword)
		metadata_entries.add_text(document_entries, "Author", name)
		metadata_entries.add_text(document_entries, "First author", about_texts["initial-creator"] ~= name and about_texts["initial-creator"] or nil)
		metadata_entries.add_text(document_entries, "Created", created and format_time(created))
		metadata_entries.add_text(document_entries, "Modified", changed and format_time(changed))
		metadata_entries.add_text(document_entries, "Editing time", seconds and seconds > 0 and format_duration(seconds) or nil)
		metadata_entries.add_text(document_entries, "Revisions", about_texts["editing-cycles"])
		metadata_entries.add_text(document_entries, "License", about_texts.license)
		add_property("description", about_texts.title)
		add_property("description", about_texts.abstract or about_texts.description)
		add_property("keywords", about_texts.keyword)
		add_property("author", name)
	end
	if #document_entries > 0 then facts.sections[#facts.sections + 1] = metadata_entries.create_group_entry("Document", document_entries) end
	if #image_entries > 0 then facts.sections[#facts.sections + 1] = metadata_entries.create_group_entry("Image", image_entries) end
	if #layer_entries > 0 then facts.sections[#facts.sections + 1] = metadata_entries.create_group_entry("Layers", layer_entries) end
	return facts
end

return M
