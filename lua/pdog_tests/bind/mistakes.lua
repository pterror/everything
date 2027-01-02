-- Mistakes to put into lua/bind/, to see whether the tests notice each. lua/pdog_tests/bind/mistakes runs them.
--
--   luajit lua/pdog_tests/bind/run.lua mistakes                  prints how many there are
--   luajit lua/pdog_tests/bind/run.lua mistakes check <directory>  whether each can still be made there: lua/pdog_tests/bind_test.lua does it, too
--   luajit lua/pdog_tests/bind/run.lua mistakes <n> <directory>  makes the nth in the lua/bind/ that is there, and prints how it has to
--                                                       be noticed ("random" or "any") and what it is
local outside = ...

-- What was wrong in the first version, as an attack on it found, or what would let the same through now. The random
-- libraries have to find each. For each: the file, what stands in it once, and what
-- stands there instead.
local HOLES = {
	{ "1: what a callback was shown outlives what it needs", "lifetimes", "\t\t\t\tlink(cell, one)\n", "" },
	{ "2: the memory inside of a struct isn't kept", "call_plan_builder", "if not (keeps or one.is_free) or keeps and keeps.word ~= \"keeps_nothing\" then", "if not (keeps or one.is_free) then" },
	{ "3: a claim about an older version vanishes", "call_plan_builder", "if not order or order.word == \"needs_order\" and not ready then",
		"if order and order.word == \"needs_order\" and not ready then" },
	{ "3: a claim about an older version counts", "call_plan_builder", "claim, version)\n", "claim, version)\n\tif true then return true end\n" },
	{ "4: a name stands for two types", "call_plan_builder", "return name, \"the header has two types with the name \" .. name", "return name, \"\"",
		"core", "if known and known ~= text then", "if false then",
		"raw", "if ffi.sizeof(own_type) ~= layout.size then", "if false then" },
	{ "5: one length in two units", "wrappers", "(size.scale ~= 1 and \" * \" .. size.scale or \"\")",
		"((param.sizes[1] or size).scale ~= 1 and \" * \" .. (param.sizes[1] or size).scale or \"\")" },
	{ "6: what C wrote into a field isn't checked", "wrappers", "if #checked > 0 then", "if #checked > 1000 then" },
	{ "7: something is ready although nobody prepared it", "call_plan_builder", ",\n\tis_ready_after = \"an object that another function has to prepare\"", "" },
	{ "8: an object is free while what it lies in is in use", "lifetimes",
		"\t\t\tfor other in pairs(cell and cell.keeps or NONE) do\n\t\t\t\tadd(other)\n\t\t\tend\n", "" },
	{ "8: an object is free while what lies in it is in use", "lifetimes",
		"\t\t\tfor other in pairs(cell and cell.users or NONE) do\n\t\t\t\tadd(other)\n\t\t\tend\n", "" },
	{ "8: an object and what lies in it in one call", "lifetimes", "elseif reaches(one, other) and (other_writes or not is_static(other))\n"
		.. "\t\t\t\tor reaches(other, one) and (one_writes or not is_static(one)) then", "elseif false then" },
	{ "9: calls that get nothing can't call back", "wrappers", "local back = { \"library.callback_count > 0\" }",
		"local back = { \"library.callback_count > 0 and core.list(\" .. table.concat(given, \", \") .. \")[1]\" }" },
	{ "10: a name stands for the numbers of two libraries", "core", "own.kinds[own_name] = { name = own_name, is_number = kind.is_number, registry = kind.is_number and {} or objects }", "objects[own_name] = objects[own_name] or { name = own_name, "
		.. "is_number = kind.is_number, registry = kind.is_number and {} or objects }\n\t\t\t\town.kinds[own_name] = objects[own_name]" },
	{ "11: the same object twice in one call", "lifetimes", "if one == other then\n\t\t\t\terror(label", "if false then\n\t\t\t\terror(label" },
	{ "12: files that a program wrote are read", "core", "\t\t\t\tstate.is_in_use = true", "\t\t\t\tstate.is_in_use = false" },
	{ "13: no claim says whose a result is", "call_plan_builder", "\telse\n\t\tself:lack(lives and claims.serialize(lives.claim) .. \" isn't enough for an object",
		"\telseif lives then\n\t\tself:lack(lives and claims.serialize(lives.claim) .. \" isn't enough for an object" },
	{ "13: something ends that others need", "lifetimes", "elseif not is_plain and cell.count > 1 then", "elseif false then",
		"lifetimes", "if not ending or cell.count > 1 then", "if not ending or is_plain and cell.count > 1 then" },
}

-- Others. Any test may notice them.
local OTHERS = {
	{ "get reads one element too far", "raw", "function class:get(i)\n\t\t\tif not (i >= 0 and i < self.length) then",
		"function class:get(i)\n\t\t\tif not (i >= 0 and i <= self.length) then" },
	{ "get takes negative indexes", "raw", "function class:get(i)\n\t\t\tif not (i >= 0 and i < self.length) then",
		"function class:get(i)\n\t\t\tif not (i < self.length) then" },
	{ "get takes NaN", "raw", "function class:get(i)\n\t\t\tif not (i >= 0 and i < self.length) then",
		"function class:get(i)\n\t\t\tif i < 0 or i >= self.length then" },
	{ "a field takes any index", "core", "if not (index >= 0 and index < memory.length) then", "if false then" },
	{ "set doesn't check whether C has the memory", "raw", "\t\t\tif self.store.count ~= 0 then\n\t\t\t\ttools.writable(self)\n\t\t\tend\n", "" },
	{ "what C has can be written", "core", "if memory.store.count ~= 0 then", "if false then" },
	{ "ranges may start below 0", "core", "if not (from >= 0 and count >= 0 and", "if not (count >= 0 and" },
	{ "ranges may have less than nothing", "core", "if not (from >= 0 and count >= 0 and", "if not (from >= 0 and" },
	{ "ranges may be one too long", "core", "from + count <= memory.length)", "from + count <= memory.length + 1)" },
	{ "copies may not overlap", "raw", "system.move(self.p + to, source.p + from, count * layout.size)",
		"local n = count * layout.size ffi.fill(self.p + to, n) copy(self.p + to, source.p + from, n)" },
	{ "a part doesn't keep the whole", "raw", "return new_memory(layout, self.p + from, count, self, self.store)",
		"return new_memory(layout, self.p + from, count, nil, tools.new())" },
	{ "a view can be written", "core", "\t\tstore.count = 1\n", "" },
	{ "memory has no limit", "core", "not (size >= 0 and size < 2 ^ 31 / layout.size - 1) then", "false then" },
	{ "windows don't keep what they show", "core", "\t\t\tcells.keep(store, owner)\n", "" },
	{ "windows can be written", "core", "store.count = store.count + 1\n", "" },
	{ "a window of what is only shown stays", "core", "if owner.is_shown then", "if false then" },
	{ "memory may be shorter than C needs", "core", "elseif value.length < least then", "elseif false then" },
	{ "memories may overlap", "core", "and (one.is_written or two.is_written) and", "and false and" },
	{ "large numbers of C are rounded", "raw", "if not (result <= EXACT and result >= -EXACT) and", "if false and" },
	{ "a text may fill its field", "core", "local most = is_text and count - 1 or count", "local most = count" },
	{ "a text in a field needs no end", "core", "if not raw.string_of(raw.place(memory, index, offset), count):find(\"%z\") then", "if false then" },
	{ "what isn't set in a struct is given to C", "core", "elseif link.nullable then", "elseif true then" },
	{ "lengths in structs are one too large", "core", "local size, carrier = value.length * link.scale / link.per,", "local size, carrier = value.length * link.scale / link.per + 1," },
	{ "closed handles in structs are passed", "core", "cells.handle(label .. \".\" .. path, kind_of(library, link.kind), handle)", "" },
	{ "errors in callbacks get lost", "core", "error(call.message or \"\", 0)", "local _ = call" },
	{ "a callback goes on after an error", "core", "\t\tif call.failed then", "\t\tif false then" },
	{ "what a callback was given stays open", "core", "\t\tcells.hide(shown.list)\n", "" },
	{ "calls can be as deep as they like", "core", "if #running >= DEEPEST then", "if false then" },
	{ "what C gives up is freed at once", "lifetimes", "\t\t\tcells.note_gone(cell)\n", "\t\t\tcells.drop(cell)\n" },
	{ "all files have one digest", "raw", "value = mix(value, room, math.ceil(filled / 8))", "" },
	{ "descriptors are written without a look", "core", "if not is_channel or not is_channel(cell.key) then", "if false then" },
	{ "descriptors that were received are new", "core", "cells.object(kind, raw.address(number), ending, false, NOTHING, NOTHING)",
		"cells.object(kind, raw.address(number), ending, true, NOTHING, NOTHING)" },
	{ "numbers have no lower limit", "argument_checks", "not (value >= lo and value <= hi and value % 1 == 0)", "not (value <= hi and value % 1 == 0)" },
	{ "numbers have no upper limit", "argument_checks", "not (value >= lo and value <= hi and value % 1 == 0)", "not (value >= lo and value % 1 == 0)" },
	{ "numbers don't have to be whole", "argument_checks", "not (value >= lo and value <= hi and value % 1 == 0)", "not (value >= lo and value <= hi)" },
	{ "one bit of a flag is enough", "argument_checks", "if bit.band(value, mask) == bit.tobit(mask) then", "if bit.band(value, mask) ~= 0 then" },
	{ "flags that belong to a case aren't asked for", "argument_checks", "elseif bit.band(value, required) ~= bit.tobit(required) then", "elseif false then" },
	{ "any flags are taken", "argument_checks", "if not values[bit.band(value, bit.bnot(seen))] then", "if false then" },
	{ "choices aren't checked", "argument_checks", "if type(value) ~= \"number\" or not values[value] then", "if type(value) ~= \"number\" then" },
	{ "a String may have zero bytes", "argument_checks", "elseif value:find(\"\\0\", 1, true) then", "elseif false then" },
	{ "another kind of handle is taken", "lifetimes", "if type(value) ~= \"table\" or value.kind ~= kind then", "if type(value) ~= \"table\" then" },
	{ "handles in use are taken", "lifetimes", "elseif cell.blocked ~= 0 or freeing > 0 then", "elseif freeing > 0 then" },
	{ "while C frees something, all else can be used", "lifetimes", "elseif cell.blocked ~= 0 or freeing > 0 then", "elseif cell.blocked ~= 0 then" },
	{ "handles that nothing is known about are taken", "lifetimes", "elseif cell.is_unknown then", "elseif false then",
		"lifetimes", "cell.blocked = cell.blocked + (is_new and 0 or 1)", "", "lifetimes", "cell.blocked = cell.blocked - (one.is_new and 0 or 1)", "" },
	{ "what is only shown can be kept", "lifetimes", "if cell.is_shown and not refers then", "if false then" },
	{ "what C may change can be kept", "lifetimes", "elseif cell.pointer and not cell.kind then", "elseif false then" },
	{ "two may keep each other", "lifetimes", "if reaches(kept, keeper) or kept == keeper then", "if false then",
		"lifetimes", "elseif reaches(one, other) and (other_writes or not is_static(other))\n"
			.. "\t\t\t\tor reaches(other, one) and (one_writes or not is_static(one)) then", "elseif false then" },
	{ "what a call writes to may end what the other needs", "lifetimes", "(other_writes or not is_static(other))", "other_writes",
		"lifetimes", "(one_writes or not is_static(one))", "one_writes" },
	{ "a callback is connected to nothing", "core", "\t\tcell.leads_back = is_through or nil\n", "" },
	{ "what is connected later doesn't lead back", "lifetimes", "if keeper.leads_back ~= kept.leads_back then", "if false then" },
	{ "what is connected in a callback doesn't lead back", "lifetimes", "if cell.leads_back and cell.count > 0 then", "if false then" },
	{ "calls don't ask what leads back", "wrappers", ".. \".leads_back\"\n", ".. \".leads_back and false\"\n" },
	{ "what somebody else has can keep", "lifetimes", "if not keeper.is_new then", "if false then" },
	{ "keeping counts nothing", "lifetimes", "kept.count = kept.count + 1", "" },
	{ "nothing is freed", "lifetimes", "\t\t\t\t\t\tending.call(pointer)\n", "" },
	{ "what is freed still keeps others", "lifetimes", "waiting[#waiting + 1] = kept\n\t\t\t\t\tend\n\t\t\t\t\t--", "\n\t\t\t\t\tend\n\t\t\t\t\t--" },
	{ "a second reference isn't given back", "lifetimes", "\t\t\tending.call(pointer)\n\t\telseif ending then", "\t\telseif ending then" },
	{ "what lies in others doesn't keep them", "lifetimes", "\t\t\t\t\tkeep(cell, owner)\n", "" },
	{ "any function ends any object", "lifetimes", "if ending and ending.symbol ~= symbol then", "if false then" },
	{ "closing something of C's ends it", "lifetimes", "if not ending or cell.count > 1 then", "if cell.count > 1 then" },
	{ "what a call uses can be ended", "lifetimes", "cell.blocked, cell.count = cell.blocked + 1, cell.count + 1", "cell.count = cell.count + 1",
		"lifetimes", "cell.blocked = cell.blocked - 1\n\t\t\tif", "if" },
	{ "closing leaves the handle open", "lifetimes", "handle.cell, cell.is_held = nil, false", "cell.is_held = false" },
	{ "closing leaves the finalizer", "lifetimes", "\t\toutside.unguard(handle.guard)\n", "" },
	{ "a number that is given out again is the old object", "lifetimes", "elseif cell and ending and (is_new or kind.is_number) then", "elseif false then" },
	{ "a shown object stays open", "lifetimes", "\t\t\t\tif handle then\n\t\t\t\t\tempty(handle, cell)", "\t\t\t\tif false and handle then\n\t\t\t\t\tempty(handle, cell)" },
	{ "lengths are one too large", "wrappers", "or memory .. \".length\"", "or \"(\" .. memory .. \".length + 1)\"" },
	{ "a failure isn't noticed", "wrappers", "if test then\n\t\tlocal missing", "if false then\n\t\tlocal missing" },
	{ "C may write more than there was room for", "wrappers", "_place[0]) > \" .. own .. \"_size then", "_place[0]) > 1e99 then" },
	{ "the reason of a failure is an old one", "wrappers", "\t\tbody:add(\"core.errno[0] = 0\")\n", "" },
	{ "what C keeps isn't kept", "wrappers", "elseif param.keep == \"param\" then\n\t\t\tbody:add(", "elseif param.keep == \"param\" then\n\t\t\tlocal _ = (" },
	{ "nobody asks whether C keeps something", "call_plan_builder", "self:lack(\"no claim says whether C keeps or releases `\"", "local _ = tostring(\"no claim says whether C keeps or releases `\"" },
	{ "a claim that no rule uses is fine", "call_plan_builder", "self:lack(\"no rule uses the claim \"", "local _ = tostring(\"no rule uses the claim \"" },
	{ "a claim about another kind of thing is fine", "call_plan_builder", "\t\t\tself:lack(\"the claim \" .. claims.serialize(fact.claim) .. \" can't be",
		"\t\t\tlocal _ = tostring(\"the claim \" .. claims.serialize(fact.claim) .. \" can't be" },
	{ "nobody asks what a number is without its flags", "call_plan_builder", "if flags and not values then", "if false then" },
	{ "what goes in may be called static", "call_plan_builder", "if not is_eternal and", "if not lives and",
		"call_plan_builder", "if lives and not is_eternal and", "if false and" },
	{ "claims may contradict each other", "call_plan_builder", "self:lack(\"the claims contradict each other about `\"", "local _ = tostring(\"the claims contradict each other about `\"" },
	{ "nobody asks which numbers are safe", "call_plan_builder", "self:lack(\"no claim says which numbers are safe for `\"", "local _ = tostring(\"no claim says which numbers are safe for `\"" },
	{ "nobody asks whether any content is safe", "call_plan_builder", "self:lack(\"no claim says whether any content of `\"", "local _ = tostring(\"no claim says whether any content of `\"" },
	{ "nobody asks for new objects", "call_plan_builder", "self:lack(\"no claim says that the caller is the only owner of the result, which keeps `\"", "local _ = tostring(\"no claim says that the caller is the only owner of the result, which keeps `\"" },
	{ "an index in a list of an object isn't compared with its length", "call_plan_builder", "\t\tif one.length ~= \"\" then\n\t\t\tlocal ask", "\t\tif false then\n\t\t\tlocal ask" },
	{ "what a field may not be is let through", "wrappers", "(ask.is_not and \"not (\" .. test_ .. \")\" or test_)", "(ask.is_not and \"true\" or test_)" },
	{ "a NULL on the way to a field is followed", "raw", "\t\t\t\t\tif at == nil then\n\t\t\t\t\t\treturn nil", "\t\t\t\t\tif false then\n\t\t\t\t\t\treturn nil" },
	{ "an address in a union needs no claim", "fields", "if #shared > 0 then", "if false then" },
	{ "a claim about a struct counts for the union that it's in", "fields", "if (shared[at_] or 0) >= only.level then", "if (shared[at_] or 0) >= 0 then" },
	{ "nobody asks what a union holds", "wrappers", "core.right(answer == nil or \" .. (ask.is_not", "core.right(true or \" .. (ask.is_not" },
	{ "what isn't in a union for some value is there for it", "wrappers", "(ask.is_not and \"not \" or \"\") .. \"(\" .. test_ .. \"), \"", "\"(\" .. (ask.is_not and \"true\" or test_) .. \"), \"" },
	{ "the length of a list is read before anybody knows that it's one", "call_plan_builder", "if condition.access:find(\"#\", 1, true) then", "if true then" },
	{ "an element is read before its index is compared", "call_plan_builder", "if condition.access:find(\"#\", 1, true) then", "if false then" },
	{ "a length of two numbers takes only the first", "wrappers", "result.factor_call ~= \"\" and (\"core.product(%s(%s), %s(%s), %s)\"):format(", "false and (\"core.product(%s(%s), %s(%s), %s)\"):format(" },
	{ "a length of two numbers below 0 is one", "core", "rows < less or columns < less then", "false then" },
	{ "a length of two numbers loses nothing", "core", "return (rows - less) * (columns - less)", "return rows * columns" },
	{ "what is said of one element counts for the next", "fields", "level.path = level.path .. \".\" .. index", "level.path = level.path .. \".\" .. 1 - index" },
	{ "a length can be written", "call_plan_builder", "if tag and not is_old and COUNTERS[claim.name] then", "if false then" },
	{ "what decides about a union can be written", "call_plan_builder", "if found and other and around.offset", "if false and other and around.offset" },
	{ "a number can be written over an address", "fields", "elseif found.is_shared then", "elseif false then" },
	{ "a list in a larger type has zeros", "raw", "copy[index] = numbers[index]", "copy[index] = 0" },
	{ "numbers may be cut to a smaller type", "call_plan_builder", "resolve(to).size > resolve(theirs).size", "resolve(to).size ~= resolve(theirs).size" },
	{ "texts that C made for us stay", "wrappers", "result.how == \"string\" and \"core.string_at_and_release", "false and \"core.string_at_and_release" },
	{ "a number below 0 is no failure", "wrappers", "return \"result < \" .. number(failure.value)", "return \"false\"" },
	{ "a neighbor of the smallest number is taken for it", "raw", " and value == SMALLEST)", ")" },
	{ "descriptors that can be written to count as only for reading", "raw_linux", "constants.S_IWUSR) == 0 then", "constants.S_IWUSR) ~= 0 then" },
	{ "a call is only remembered for the first object of its type", "call_plan_builder", "if object_type and type and (plan.how", "if found == 0 and object_type and type and (plan.how" },
	{ "what was called for an object that C has is forgotten", "core", "return cell.is_new == true and cell.ending ~= nil", "return true" },
	{ "products of 64-bit numbers overflow", "wrappers", "return place.is_64_bit_integer and \"core.exact(\" .. text .. \")\" or text", "return text" },
	{ "memory that a running call reads can be written in a callback", "lifetimes", "(cell.count > 0 or not cell.kind)", "cell.count > 0" },
	{ "C can keep memory that a running call uses", "lifetimes", "elseif cell.blocked ~= 0 and cell.blocked == cell.count then", "elseif false then" },
	{ "objects are only destroyed after the arguments were checked", "wrappers", "\tbody:add(\"core.sweep()\")\n", "",
		"core", "\t\tlocal entered = cells.enter(used)\n", "\t\tlocal entered = cells.enter(used)\n\t\tcells.sweep()\n" },
	{ "a callback outside of a call always counts as failed", "core", "if #running == 0 then stray = stray or call end\n", "",
		"core", "\t\t\tcall = new_running(NOTHING, nil)\n", "\t\t\tcall = new_running(NOTHING, nil)\n\t\t\tstray = stray or call\n" },
	{ "a struct in use can have another address", "core", "raw.number_of(link.read(memory.p, index)) ~= raw.number_of(address)", "false" },
	{ "the output of a call that failed is copied", "core", "if has_worked and written.gives_lua_a_copy", "if written.gives_lua_a_copy" },
	{ "output that can't be copied stays allocated", "core", "first_error = first_error or not is_copied and tostring(copy_error) or nil", "if not is_copied then error(copy_error, 0) end" },
	{ "output of unknown length stays allocated", "call_plan_builder", "if lives and lives.word == \"is_released_by\" then", "if false then" },
	{ "a declared array can have fewer elements", "call_plan_builder", "if declared_count > ((", "if false and declared_count > ((" },
	{ "a parameter is another field of the object", "wrappers", "values[index] = add_asked(head, asked, param.part) .. \"(\" .. own .. \".cell.pointer)\"", "values[index] = add_asked(head, asked, param.part) .. \"(\" .. own .. \".cell.pointer + 8)\"" },
}

local first = outside.arguments[1]
if not first then
	outside.print(#HOLES + #OTHERS)
	return
end
-- The files of lua/bind/ with this mistake, by their paths, or nil and why it can't be put there.
local function with(mistake)
	local files = {}
	for index = 2, #mistake, 3 do
		local path, old = outside.arguments[2] .. "/" .. mistake[index] .. ".lua", mistake[index + 1]
		local source = files[path] or outside.read(path)
		local from, to = source:find(old, 1, true)
		if not from or source:find(old, to + 1, true) then
			return nil, "not once in " .. mistake[index] .. ".lua: " .. old
		end
		files[path] = source:sub(1, from - 1) .. mistake[index + 2] .. source:sub(to + 1)
	end
	return files, nil
end
if first == "check" then
	local wrong = {}
	for number = 1, #HOLES + #OTHERS do
		local mistake = HOLES[number] or OTHERS[number - #HOLES]
		local files, why = with(mistake)
		if not files then
			wrong[#wrong + 1] = number .. ", " .. mistake[1] .. ": " .. why
		end
	end
	if #wrong > 0 then
		error(table.concat(wrong, "\n"), 0)
	end
	return
end
local number = tonumber(first)
local mistake = HOLES[number] or OTHERS[number - #HOLES]
local files, why = with(mistake)
if not files then
	error(why, 0)
end
for path, source in pairs(files) do
	outside.write(path, source)
end
outside.print((HOLES[number] and "random " or "any ") .. mistake[1])
