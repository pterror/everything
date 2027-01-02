-- visit_child_syntax_nodes(node, visit): calls visit(child) for each node right below a node of syntax.lua, in the order of its `children`.
local children = require("annotated_lua.syntax").children

return function(node, visit)
	for _, field_name in ipairs(children[node.type]) do
		local child = node[field_name]
		if child and child.type then
			visit(child)
		else
			for _, element in ipairs(child or {}) do visit(element) end
		end
	end
end
