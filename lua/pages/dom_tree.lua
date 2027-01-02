-- The tree of elements and texts of a page. HTML is parsed into it, and Documents are converted to it.
local M = {}

--: ElementNamespace = OneOf("html", "svg", "math")
-- attributes: By name. The names are lowercase, except for those of SVG and MathML that contain uppercase letters.
-- child_index: The position in `child_nodes` of the parent, from 1; 0 without a parent.
-- start_byte: The offset of the start tag in the source, from 0; -1 if the element has no tag there.
--: Element = { discriminator = "element", name = String, element_namespace = ElementNamespace, attributes = Map(String, String), child_nodes = List(Node), parent = Optional(Element), child_index = Number, start_byte = Number }
--: Text = { discriminator = "text", text = String, parent = Optional(Element), child_index = Number }
--: Node = OneOf(Element, Text)
-- quirks_mode: The mode of a document in the DOM standard: no-quirks, limited-quirks or quirks.
--: Page = { root = Element, quirks_mode = OneOf("no", "limited", "quirks") }

-- Creates an element without child nodes. `namespace` is "html" by default.
function M.create_element(name, attributes, start_byte, namespace)
	--: is(name, String); is(start_byte, Number); is(attributes, Map(String, String)); is(namespace, Optional(ElementNamespace))
	--: returns(Element)
	return { discriminator = "element", name = name, element_namespace = namespace or "html", attributes = attributes, child_nodes = {}, parent = nil, child_index = 0, start_byte = start_byte }
end

function M.create_text(text)
	--: is(text, String)
	--: returns(Text)
	return { discriminator = "text", text = text, parent = nil, child_index = 0 }
end

local function update_child_indexes(parent, first_index)
	--: is(parent, Element); is(first_index, Number)
	--: returns()
	for index = first_index, #parent.child_nodes do
		local node = parent.child_nodes[index]
		if node then node.child_index = index end
	end
end

-- Removes a node from its parent, if it has one.
function M.remove_node(node)
	--: is(node, Node)
	--: returns()
	local parent = node.parent
	if not parent then return end
	table.remove(parent.child_nodes, node.child_index)
	update_child_indexes(parent, node.child_index)
	node.parent, node.child_index = nil, 0
end

-- Inserts a node before a child of `parent`. The node is removed from its previous parent.
function M.insert_before(parent, node, reference_node)
	--: is(parent, Element); is(node, Node); is(reference_node, Node)
	--: returns()
	M.remove_node(node)
	if reference_node.parent ~= parent then error("The reference node isn't a child of this parent.") end
	node.parent = parent
	table.insert(parent.child_nodes, reference_node.child_index, node)
	update_child_indexes(parent, reference_node.child_index)
end

-- Adds a node as the last child. The node is removed from its previous parent.
function M.append_child(parent, node)
	--: is(parent, Element); is(node, Node)
	--: returns()
	M.remove_node(node)
	parent.child_nodes[#parent.child_nodes + 1] = node
	node.parent, node.child_index = parent, #parent.child_nodes
end

local function find_descendants(element, name, pause)
	--: is(element, Element); is(name, Optional(String)); is(pause, Optional(Function({}, {})))
	--: returns(List(Element))
	local elements = {}
	--: is(elements, List(Element))
	local function visit(ancestor)
		--: is(ancestor, Element)
		--: returns()
		for _, node in ipairs(ancestor.child_nodes) do
			if node.discriminator == "element" then
				if pause then pause() end
				if not name or node.name == name then elements[#elements + 1] = node end
				visit(node)
			else continue end
		end
	end
	visit(element)
	return elements
end

-- Returns all descendants in document order. pause: called regularly.
function M.list_descendant_elements(element, pause)
	--: is(element, Element); is(pause, Optional(Function({}, {})))
	--: returns(List(Element))
	return find_descendants(element, nil, pause)
end

-- Returns the descendants with this name in document order. pause: called regularly.
function M.list_descendant_elements_by_name(element, name, pause)
	--: is(element, Element); is(name, String); is(pause, Optional(Function({}, {})))
	--: returns(List(Element))
	return find_descendants(element, name, pause)
end

-- Returns the text of all descendants, as `textContent` in the DOM.
function M.get_text_content(element)
	--: is(element, Element)
	--: returns(String)
	local parts = {}
	--: is(parts, List(String))
	local function visit(ancestor)
		--: is(ancestor, Element)
		--: returns()
		for _, node in ipairs(ancestor.child_nodes) do
			if node.discriminator == "text" then parts[#parts + 1] = node.text else visit(node) end
		end
	end
	visit(element)
	return table.concat(parts)
end

return M
