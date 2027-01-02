-- print_compiled_outputs(outside, problems, outputs, read, show_all) -> false, after printing them, if there are problems; true, after printing each output,
-- if not.
return function(outside, problems, outputs, read, show_all)
	if #problems > 0 then
		outside.print_error(show_all(problems, read))
		return false
	end
	for _, one in ipairs(outputs) do
		outside.print("=== " .. one.name .. "\n" .. one.text:gsub("\n$", ""))
	end
	return true
end
