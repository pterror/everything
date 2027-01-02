-- Reads what an OpenRaster file (.ora) says about itself in stack.xml: its size, its resolution and its layers (Layer Stack Specification,
-- openraster.org/baseline/layer-stack-spec.html).
local metadata_entries = require("image.metadata.entries")
local krita = require("image.flattened.krita")
local xml = require("net.xml")

local M = {}

--: local Entry = metadata_entries.MetadataEntry
--: local Element = xml.XmlElement

-- The first element of a stack is the top layer. Missing attributes have the defaults of the specification.
local function list_layers(stack, list_limit)
	--: is(stack, Element); is(list_limit, krita.LayerListLimit)
	--: returns(List(Entry))
	local layer_entries = {} --: is(layer_entries, List(Entry))
	for _, element in ipairs(xml.get_child_elements(stack, nil, nil)) do
		if element.name ~= "layer" and element.name ~= "stack" then continue end
		if list_limit.remaining_layer_count <= 0 then
			list_limit.omitted_layer_count = list_limit.omitted_layer_count + 1
			continue
		end
		list_limit.remaining_layer_count = list_limit.remaining_layer_count - 1
		local attributes = element.attributes
		local name, layer_type = attributes.name or "", element.name == "stack" and "Group" or "Layer"
		local properties = krita.describe_layer("", attributes.visibility ~= "hidden", tonumber(attributes.opacity or "") or 1, attributes["composite-op"] or "svg:src-over"):sub(#" · " + 1)
		if name == "" then name = "(unnamed)" end
		if element.name == "layer" then
			layer_entries[#layer_entries + 1] = metadata_entries.create_text_entry(name, layer_type .. " · " .. properties)
		else
			local child_entries = list_layers(element, list_limit)
			table.insert(child_entries, 1, metadata_entries.create_text_entry(layer_type, properties))
			layer_entries[#layer_entries + 1] = metadata_entries.create_group_entry(name, child_entries)
		end
	end
	return layer_entries
end

-- read_facts(texts_by_path): Returns the facts. texts_by_path: The contents of the entries that exist.
function M.read_facts(texts)
	--: is(texts, Map(String, String))
	--: returns(krita.LayeredImageFacts)
	local facts = { width = nil, height = nil, sections = {}, properties = {}, problems = {} } --: is(facts, krita.LayeredImageFacts)
	local stack_xml = texts["stack.xml"]
	local image, parse_error = nil, nil --: is(image, Optional(Element)); is(parse_error, Optional(String))
	if stack_xml then image, parse_error = xml.parse(stack_xml) end
	if image and image.name ~= "image" then image = nil end
	if not stack_xml then facts.problems[1] = "there is no stack.xml in the file" elseif not image then facts.problems[1] = "stack.xml can't be read: " .. (parse_error or "it has no image") end
	if not image then return facts end
	local attributes, image_entries = image.attributes, {} --: is(image_entries, List(Entry))
	local width, height = tonumber(attributes.w or ""), tonumber(attributes.h or "")
	krita.set_image_dimensions_if_valid(facts, width, height)
	-- In pixels per inch. The default is 72.
	local across, down = tonumber(attributes.xres or "") or 72, tonumber(attributes.yres or "") or 72
	if across >= 1 and down >= 1 then metadata_entries.add_text(image_entries, "Resolution", (across == down and tostring(across) or across .. " × " .. down) .. " ppi") end
	metadata_entries.add_text(image_entries, "OpenRaster version", attributes.version)
	if #image_entries > 0 then facts.sections[1] = metadata_entries.create_group_entry("Image", image_entries) end
	local count = { remaining_layer_count = krita.MAX_LISTED_LAYERS, omitted_layer_count = 0 } --: is(count, krita.LayerListLimit)
	local top = xml.find_child_element(image, "stack", nil)
	local layers = top and list_layers(top, count) or {}
	if #layers > 0 then facts.sections[#facts.sections + 1] = metadata_entries.create_group_entry("Layers", layers) end
	if count.omitted_layer_count > 0 then facts.problems[#facts.problems + 1] = count.omitted_layer_count .. " more layers aren't listed" end
	return facts
end

return M
