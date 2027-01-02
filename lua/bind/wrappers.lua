-- Generates the Lua that calls C from the plans of call_plan_builder.lua: one text for each function and each struct. The output
-- should be readable for people: data/c/kept/ contains the shipped wrappers. They only access the FFI through core.lua, as
-- `core`, and `library` contains the library's C functions, structs, and kinds of handles.
--
-- wrappers.describe(library) -> a Description, which core.load takes
--
-- Each wrapper does this in order, and changes nothing before all checks have passed:
--   check the arguments; keep what C keeps; call; record what C ended; convert the results; raise errors of callbacks
local make = require("bind.call_plan")

--: local Param = make.Param
--: local Result = make.Result
--: local Field = make.Field
--: local Failure = make.Failure
--: local Callback = make.Callback
--: local Call = make.Call
--: local Layout = make.Layout
--: local Kind = make.Kind
--: local Library = make.Library
--: local Id = make.Id
--: local Place = make.Place
--: Description = { declarations = List(String), layouts = Map(String, String), calls = Map(String, String),
--:     kinds = Map(String, Kind), releases = Map(String, String), empties = Map(String, String), ids = Map(String, Id),
--:     starts = Map(String, String) }
--   layouts, calls: Lua source, by name. The rest is as in a Library
local wrappers = {}

-- Names used by wrappers themselves, or reserved by Lua.
local TAKEN = {}
for name in ([[core library C library_C call result reason cell shown answer func_ and break do else elseif end false for
	function goto if in local nil not or repeat return then true until while tonumber type pcall]]):gmatch("%S+") do
	TAKEN[name] = true
end

-- Suffixes that wrappers add to the names of parameters.
local ENDINGS = { "_size", "_place", "_cell", "_masks", "_values", "_never", "_reads", "_low", "_high", "_lent", "_pieces", "_slot", "_offset_in_string" }

-- Whether a parameter's name can be used in the generated code.
local function is_usable(name)
	--: is(name, String)
	--: returns(Boolean)
	for _, ending in ipairs(ENDINGS) do
		if name:sub(-#ending) == ending then
			return false
		end
	end
	return name:find("^[%a_][%w_]*$") ~= nil and not TAKEN[name] and not name:find("^[op]%d+$") and not name:find("^new_")
		and not name:find("^call_") and not name:find("^ask_")
end

local Writer = {}
Writer.__index = Writer

local function new_writer()
	local lines = {}
	--: is(lines, List(String))
	return setmetatable({ lines = lines, depth = 0 }, Writer)
end

function Writer:add(text)
	--: is(text, String)
	--: returns()
	self.lines[#self.lines + 1] = ("\t"):rep(self.depth) .. text
end

-- Adds a line and increases the indentation.
function Writer:open(text)
	--: is(text, String)
	--: returns()
	self:add(text)
	self.depth = self.depth + 1
end

function Writer:close(text)
	--: is(text, String)
	--: returns()
	self.depth = self.depth - 1
	self:add(text)
end

-- The other branch of a condition.
function Writer:other(text)
	--: is(text, String)
	--: returns()
	self:close(text)
	self.depth = self.depth + 1
end

function Writer:finish()
	return table.concat(self.lines, "\n") .. "\n"
end

-- The local name of a library function used in a check, which is declared if necessary.
local function add_asked(head, seen, name)
	--: is(head, Writer); is(seen, Map(String, Boolean)); is(name, String)
	--: returns(String)
	-- Accesses of fields.lua contain spaces.
	local is_field = name:find(" ", 1, true) ~= nil
	local own = is_field and "read_" .. name:gsub("[^%w_]", { ["+"] = "_", ["#"] = "x", [">"] = "p" }):gsub("[^%w_]", "_") or name
	if not seen[own] then
		seen[own] = true
		head:add("local " .. own .. " = " .. (is_field and "core.reader" or "library.find") .. "(\"" .. name .. "\")")
	end
	return own
end

-- The expression that passes a nested struct to C by value. It's cast, because LuaJIT has a separate type for references to structs.
local function loaded(head, seen, type, place)
	--: is(head, Writer); is(seen, Map(String, Boolean)); is(type, String); is(place, String)
	--: returns(String)
	if type == "" then
		return place
	end
	local name = "ask_" .. type:gsub("[^%w_]", "")
	if not seen[name] then
		seen[name] = true
		head:add("local " .. name .. " = library.type(\"" .. type .. " *\")")
	end
	return "core.load(" .. name .. ", " .. place .. ")"
end

local function number(value)
	--: is(value, Number)
	--: returns(String)
	return value == math.huge and "math.huge" or value == -math.huge and "-math.huge" or ("%.17g"):format(value)
end

local function quoted(text)
	--: is(text, String)
	--: returns(String)
	return (("%q"):format(text))
end

local function list_of(values)
	--: is(values, List(Number))
	--: returns(String)
	local texts = {}
	for index, value in ipairs(values) do
		texts[index] = number(value)
	end
	return "{ " .. table.concat(texts, ", ") .. " }"
end

local function set_of(values)
	--: is(values, List(Number))
	--: returns(String)
	local texts = {}
	for index, value in ipairs(values) do
		texts[index] = "[" .. number(value) .. "] = true"
	end
	return "{ " .. table.concat(texts, ", ") .. " }"
end

-- `.name`, or an index expression if the name isn't valid in Lua.
local function member(name)
	--: is(name, String)
	--: returns(String)
	return name:find("^[%a_][%w_]*$") and not TAKEN[name] and "." .. name or "[" .. quoted(name) .. "]"
end

-- The same for a key in a table constructor.
local function key_for(name)
	--: is(name, String)
	--: returns(String)
	return name:find("^[%a_][%w_]*$") and not TAKEN[name] and name or "[" .. quoted(name) .. "]"
end

-- The expression for a field in C, from its path: `.a.b`.
local function access(path)
	--: is(path, String)
	--: returns(String)
	local text = ""
	for part in path:gmatch("[^.]+") do
		text = text .. member(part)
	end
	return text
end

-- The line that raises an error unless a number is allowed, or "" if all are. Constant lists are added to `head`, with names
-- that begin with `name`.
local function number_check(head, how, label, value, name, lo, hi, masks, required, values, never)
	--: is(head, Writer); is(how, String); is(label, String); is(value, String); is(name, String); is(lo, Number)
	--: is(hi, Number); is(masks, List(Number)); is(required, Number); is(values, List(Number)); is(never, List(Number))
	--: returns(String)
	local start = "(" .. quoted(label) .. ", " .. value
	if how == "float" then
		return "core.float" .. start .. ", " .. number(lo) .. ", " .. number(hi) .. ")"
	elseif how == "choice" then
		head:add("local " .. name .. "_values = " .. set_of(values))
		return "core.choice" .. start .. ", " .. name .. "_values)"
	elseif how == "flags" then
		head:add("local " .. name .. "_masks = " .. list_of(masks))
		head:add("local " .. name .. "_values = " .. set_of(values))
		return "core.flags" .. start .. ", " .. name .. "_masks, " .. number(required) .. ", " .. name .. "_values)"
	elseif how == "boolean" then
		return "core.boolean" .. start .. ")"
	end
	if #never > 0 then
		head:add("local " .. name .. "_never = " .. set_of(never))
	end
	return "core.whole" .. start .. ", " .. number(lo) .. ", " .. number(hi) .. (#never > 0 and ", " .. name .. "_never" or "") .. ")"
end

-- What C gets if a callback fails. LuaJIT makes NULL of nil.
local function failed_answer(callback)
	--: is(callback, Callback)
	--: returns(String)
	local result = callback.result
	return result and result.how ~= "handed" and number(callback.answer) or "nil"
end

local function kind_of(name)
	--: is(name, String)
	--: returns(String)
	return "library.kinds" .. member(name)
end

local function layout_of(name)
	--: is(name, String)
	--: returns(String)
	return "library.layouts" .. member(name)
end

-- Structs ------------------------------------------------------------------------------------------------------------

local function id_kind_of(name)
	--: is(name, String)
	--: returns(String)
	return "library.ids" .. member(name)
end

local LINKS = { memory = true, handle = true, null = true, string = true, callback = true }
--: is(LINKS, Map(String, Boolean))

-- The expression for a field, relative to the struct.
local function place_of(field)
	--: is(field, Field)
	--: returns(String)
	return (field.outer ~= "" and access(field.outer) .. "[j]" or "") .. access(field.path)
end

-- A call of a function of raw.lua with the location of a floating-point number: in p[i], in the element j of an array of
-- structs, and at the index `place` of an array, or "".
local function of_float(call, p, field, place)
	--: is(call, String); is(p, String); is(field, Field); is(place, String)
	--: returns(String)
	local offset = tostring(field.offset)
	if field.outer ~= "" then
		offset = offset .. " + j * " .. field.outer_size
	end
	return "core." .. call .. field.float * 8 .. "(" .. p .. " + i, " .. offset .. (place ~= "" and " + " .. place .. " * " .. field.float or "") .. ")"
end

-- The same as place_of, for messages.
local function shown_path(field)
	--: is(field, Field)
	--: returns(String)
	return (field.outer ~= "" and "." .. field.outer .. "[]" or "") .. (field.path ~= "" and "." .. field.path or "")
end

local function write_field(head, body, layout, field)
	--: is(head, Writer); is(body, Writer); is(layout, Layout); is(field, Field)
	--: returns()
	local at = "self.p[i]" .. place_of(field)
	local index = field.outer ~= "" and "i, j" or "i"
	local getter, setter = "get_" .. field.name, "set_" .. field.name
	local how = field.how
	if how == "null" then
		return
	end
	body:open("function class:" .. getter .. "(" .. index .. (how == "numbers" and ", j" or "") .. ")")
	body:add("core.index(self, i)")
	if field.outer ~= "" then
		body:add("core.within(j, " .. field.outer_count .. ")")
	end
	local read = field.wide and "core.exact" or "tonumber"
	local counted = nil
	--: is(counted, Optional(Field))
	for _, other in ipairs(layout.fields) do
		counted = other.is_copied and other.how == "memory" and other.length_path == field.path and field.outer == "" and other or counted
	end
	if counted then
		-- The memory from C was already copied, and the struct contains neither its address nor its length any more.
		body:add("local copy = core.get_link(self, i, links" .. member(counted.name) .. ")")
		body:add("return copy and copy:size()" .. (counted.scale ~= 1 and " * " .. number(counted.scale) or "") .. " or 0")
	elseif how == "boolean" then
		body:add("return " .. at .. " ~= 0 and " .. at .. " ~= false")
	elseif how == "numbers" then
		body:add("core.within(j, " .. field.count .. ")")
		body:add("return " .. (field.float > 0 and of_float("read_float", "self.p", field, "j") or read .. "(" .. at .. "[j])"))
	elseif how == "bytes" or how == "text" then
		body:add("return core.bytes_at(self, i, " .. field.offset .. ", " .. field.count .. ", " .. tostring(how == "text") .. ")")
	elseif how == "owner" then
		body:add("local result = " .. at)
		body:add("if result == nil then return nil end")
		body:add("return core.object(" .. kind_of(field.kind) .. ", result, nil, false, core.none, core.none)")
	elseif LINKS[how] then
		body:add("return core.get_link(self, i, links" .. member(field.name) .. ")")
	elseif how == "id" then
		body:add("return core.get_id(" .. id_kind_of(field.kind) .. ", " .. at .. ")")
	elseif how == "bits" then
		body:add("return core.low(" .. at .. "), core.high(" .. at .. ")")
	elseif how == "handed" then
		body:add("return core.handed_back(" .. at .. ")")
	elseif field.float > 0 then
		body:add("return " .. of_float("read_float", "self.p", field, ""))
	else
		body:add("return " .. read .. "(" .. at .. ")")
	end
	body:close("end")
	if not field.can_set then
		return
	end
	body:open("function class:" .. setter .. "(" .. index .. ", " .. (how == "bits" and "low, high" or "value") .. ")")
	body:add("core.index(self, i)")
	if field.outer ~= "" then
		body:add("core.within(j, " .. field.outer_count .. ")")
	end
	body:add("core.writable(self)")
	if how == "id" then
		body:open("if value ~= nil then")
		body:add("core.id(" .. quoted(setter) .. ", " .. id_kind_of(field.kind) .. ", value)")
		body:close("end")
		body:add("core.store_id(" .. id_kind_of(field.kind) .. ", " .. at .. ", value)")
	elseif how == "bits" then
		body:add("core.whole(" .. quoted(setter) .. ", low, 0, 4294967295)")
		body:add("core.whole(" .. quoted(setter) .. ", high, 0, 4294967295)")
		body:add(at .. " = core.bits(low, high)")
	elseif how == "handed" then
		body:add("core.whole(" .. quoted(setter) .. ", value, 0, " .. number(field.hi) .. ")")
		body:add(at .. " = core.handed(value)")
	elseif how == "boolean" then
		body:add("core.boolean(" .. quoted(setter) .. ", value)")
		body:add(at .. " = value and 1 or 0")
	elseif LINKS[how] then
		body:add("core.put_link(" .. quoted(setter) .. ", self, i, links" .. member(field.name) .. ", value, library)")
	elseif how == "bytes" or how == "text" then
		body:add("core.put_bytes(" .. quoted(setter) .. ", self, i, " .. field.offset .. ", " .. field.count .. ", value, "
			.. tostring(how == "text") .. ")")
	else
		body:add(number_check(head, how, setter, "value", field.name, field.lo, field.hi, field.masks, 0, field.values, field.never))
		body:add(at .. " = value")
	end
	body:close("end")
	if layout.has_addresses then
		body:add("")
	end
end

-- The initial values of new structs, where zeros aren't allowed.
local function first_value(field)
	--: is(field, Field)
	--: returns(Optional(Number))
	if field.is_fixed then
		return nil
	elseif field.how == "choice" then
		for _, value in ipairs(field.values) do
			if value == 0 then
				return nil
			end
		end
		return field.values[1]
	elseif field.how == "number" and field.lo > 0 then
		return field.lo
	elseif field.how == "number" and field.hi < 0 then
		return field.hi
	end
	return nil
end

local write_callback

-- Whether the length field is shared with another memory that isn't optional.
local function is_shared(layout, field)
	--: is(layout, Layout); is(field, Field)
	--: returns(Boolean)
	for _, other in ipairs(field.nullable and layout.fields or {}) do
		if other ~= field and other.how == "memory" and other.length_path == field.length_path and not other.nullable then
			return true
		end
	end
	return false
end

local function write_layout(layout)
	--: is(layout, Layout)
	--: returns(String)
	local head, body = new_writer(), new_writer()
	head:add("-- " .. layout.name .. ", " .. layout.size .. " bytes")
	head:add("local core, library = ...")
	head:add("local class = {}")
	local offsets, links, link_names, first, checked, smallest = {}, {}, {}, {}, {}, 0
	--: is(offsets, List(String)); is(links, List(String)); is(link_names, List(String)); is(first, List(String))
	--: is(checked, List(String))
	-- The lines for each array of structs in it.
	local inner, outers, asked = {}, {}, {}
	--: is(inner, Map(String, List(String))); is(outers, List(Field)); is(asked, Map(String, Boolean))
	local function add_checked(field, line)
		--: is(field, Field); is(line, String)
		--: returns()
		if field.outer ~= "" and not inner[field.outer] then
			inner[field.outer] = { line }
			outers[#outers + 1] = field
			return
		end
		local list = inner[field.outer] or checked
		list[#list + 1] = line
	end
	for _, check in ipairs(layout.checks) do
		local name = add_asked(head, asked, check.call)
		local field = make.field(check.path, "")
		field.outer, field.outer_count = check.outer, check.outer_count
		add_checked(field, "core.right(core.has_worked(" .. name .. "(" .. loaded(head, asked, check.type, "p[i]" .. place_of(field)) .. ")), label .. "
			.. quoted(shown_path(field)) .. ", " .. quoted(name:gsub("^ask_", "") .. " rejects it") .. ")")
	end
	for _, field in ipairs(layout.fields) do
		local how = field.how
		if field.outer == "" and field.path ~= "" and not field.path:find(".", 1, true) then
			offsets[#offsets + 1] = key_for(field.path) .. " = " .. field.offset
		end
		if how ~= "text" and field.outer == "" then
			smallest = math.max(smallest, field.offset + 1)
		end
		local value = first_value(field)
		if value and field.outer == "" and layout.starts == "" then
			first[#first + 1] = "p[i]" .. access(field.path) .. " = " .. number(value)
		end
		if field.threads >= 0 then
			add_checked(field, "core.threads(label .. " .. quoted(shown_path(field)) .. ", tonumber(p[i]" .. place_of(field) .. "), "
				.. number(field.threads) .. ", library)")
		end
		local callback = field.callback
		if callback then
			write_callback(head, callback, layout.name .. "." .. field.path, "call_" .. field.name)
		end
		if LINKS[how] then
			links[#links + 1] = "links" .. member(field.name)
			link_names[#link_names + 1] = field.name
			head:open("local link_" .. field.name .. " = {")
			head:add("name = " .. quoted(field.name) .. ", how = " .. quoted(how) .. ", nullable = " .. tostring(field.nullable)
				.. ", memory = " .. quoted(field.memory) .. ", kind = " .. quoted(field.kind) .. ",")
			head:add("per = " .. number(field.per) .. ", length_of = " .. quoted(field.length_path) .. ",")
			head:add("scale = " .. field.scale .. ", least = " .. number(field.lo) .. ", most = " .. number(field.hi) .. ", reads = " .. tostring(field.reads) .. ",")
			if callback then
				head:add("type = " .. quoted(callback.type) .. ", convert = call_" .. field.name .. ", answer = "
					.. failed_answer(callback) .. ", has_threads = " .. tostring(callback.has_threads) .. ", starts = "
					.. tostring(layout.starts ~= "") .. ", is_through = " .. tostring(callback.is_through) .. ",")
			end
			head:add("read = function(p, i) return p[i]" .. access(field.path) .. " end,")
			head:open("write = function(p, i, value, size)")
			local place = "p[i]" .. access(field.path)
			if how == "handle" and field.nothing ~= "nil" then
				-- For descriptors, the value for none is -1, because 0 is valid.
				head:add(place .. " = value or " .. field.nothing)
			else
				head:add(place .. " = value")
			end
			if field.length_path ~= "" and is_shared(layout, field) then
				-- If this is NULL, the required one that shares the field writes the length.
				head:add("if value ~= nil then p[i]" .. access(field.length_path) .. " = size end")
			elseif field.length_path ~= "" then
				head:add("p[i]" .. access(field.length_path) .. " = size")
			end
			head:close("end,")
			local rows, columns = field.factors[1], field.factors[2]
			if rows and columns then
				local product = "core.product(p[i]" .. access(rows) .. ", p[i]" .. access(columns) .. ", " .. number(field.less) .. ")"
				head:add("needed = function(p, i) return " .. product .. " end,")
				head:add("length = function(p, i) return " .. product .. " end,")
			elseif field.length_path ~= "" then
				head:add("length = function(p, i) return tonumber(p[i]" .. access(field.length_path) .. ") end,")
			end
			head:close("}")
		elseif field.is_limited and how == "text" then
			add_checked(field, "core.ends(label .. " .. quoted("." .. field.path) .. ", memory, i, " .. field.offset .. ", "
				.. field.count .. ")")
		elseif field.is_limited and how == "id" then
			add_checked(field, "core.right(core.has_id(" .. id_kind_of(field.kind) .. ", p[i]" .. place_of(field) .. ", "
				.. tostring(field.nullable) .. "), label .. " .. quoted(shown_path(field)) .. ", "
				.. quoted("the " .. field.kind .. " doesn't exist") .. ")")
		elseif field.is_limited then
			local value = field.float > 0 and of_float("read_float", "p", field, "") or "tonumber(p[i]" .. place_of(field) .. ")"
			if field.float > 0 and field.lo == -math.huge and field.hi == math.huge then
				add_checked(field, "core.right(" .. of_float("is_float", "p", field, "") .. ", label .. " .. quoted(shown_path(field)) .. ", "
					.. quoted("it isn't a number, but a NaN with extra bits") .. ")")
				continue
			end
			local line = number_check(head, how, "", value, "read_" .. field.name, field.lo, field.hi, field.masks, 0, field.values,
				field.never)
			-- The label is only known at the call.
			add_checked(field, (line:gsub('^([%w_.]+)%(""', function(name)
				return name .. "(label .. " .. quoted(shown_path(field))
			end)))
		end
	end
	for _, field in ipairs(outers) do
		checked[#checked + 1] = "for j = 0, " .. field.outer_count - 1 .. " do"
		for _, line in ipairs(inner[field.outer] or {}) do
			checked[#checked + 1] = "\t" .. line
		end
		checked[#checked + 1] = "end"
	end
	for _, order in ipairs(layout.orders) do
		local low, high = "p[i]" .. access(order.low), "p[i]" .. access(order.high)
		for _, field in ipairs(layout.fields) do
			-- As cdata, a signed and an unsigned integer aren't compared by their values.
			if field.wide and field.path == order.low then low = "core.exact(" .. low .. ")" end
			if field.wide and field.path == order.high then high = "core.exact(" .. high .. ")" end
		end
		checked[#checked + 1] = "core.right(" .. low .. " <= " .. high .. ", label .. "
			.. quoted("." .. order.low) .. ", " .. quoted("it can't be larger than ." .. order.high) .. ")"
	end
	if #links > 0 then
		local names = {}
		--: is(names, List(String))
		for index, link in ipairs(link_names) do
			names[index] = key_for(link) .. " = link_" .. link
		end
		head:add("local links = { " .. table.concat(names, ", ") .. " }")
	end
	head:add("")
	for _, field in ipairs(layout.fields) do
		if layout.element ~= "records" then
			write_field(head, body, layout, field)
		end
	end
	body:open("return {")
	body:add("name = " .. quoted(layout.name) .. ", type = library.type(" .. quoted(layout.c_name) .. "), size = " .. layout.size
		.. ", smallest = " .. smallest .. ", class = class,")
	body:add("offsets = { " .. table.concat(offsets, ", ") .. " },")
	if layout.element == "records" then
		local constants, size_at = {}, 0
		--: is(constants, List(String))
		for index, constant in ipairs(layout.constants) do
			constants[index] = "{ at = " .. constant.offset / 4 .. ", value = " .. number(constant.value) .. " }"
		end
		for _, field in ipairs(layout.fields) do
			if field.path == layout.size_path then
				size_at = field.offset / 4
			end
		end
		body:add("records = { head = " .. layout.size .. ", size_at = " .. size_at .. ", constants = { "
			.. table.concat(constants, ", ") .. " }, kind = " .. quoted(layout.kind) .. ", ending = " .. quoted(layout.release)
			.. " },")
	else
		if #links > 0 then
			body:add("links = { " .. table.concat(links, ", ") .. " },")
		end
		if layout.starts ~= "" then
			body:open("start = function(p, count)")
			body:add("local first = library.find(" .. quoted(layout.starts) .. ")()")
			body:open("for i = 0, count - 1 do")
			body:add("p[i] = first")
			body:close("end")
			body:close("end,")
		elseif #first > 0 then
			body:open("start = function(p, count)")
			body:open("for i = 0, count - 1 do")
			for _, line in ipairs(first) do
				body:add(line)
			end
			body:close("end")
			body:close("end,")
		end
		if #checked > 0 then
			body:open("check = function(label, memory)")
			body:add("local p = memory.p")
			body:open("for i = 0, memory.length - 1 do")
			for _, line in ipairs(checked) do
				body:add(line)
			end
			body:close("end")
			body:close("end,")
		end
	end
	body:close("}")
	return head:finish() .. body:finish()
end

-- Callbacks ----------------------------------------------------------------------------------------------------------

-- Generates the function that converts C's arguments, calls `func_`, and converts its result.
function write_callback(head, callback, label, name)
	--: is(head, Writer); is(callback, Callback); is(label, String); is(name, String)
	--: returns()
	local names, given, passed, stacked = {}, {}, {}, {}
	--: is(names, List(String)); is(given, List(String)); is(passed, List(String)); is(stacked, List(String))
	local seen = { shown = true, func_ = true }
	--: is(seen, Map(String, Boolean))
	--: Room = { own = String, is_optional = Boolean, make = String }
	local rooms = {}
	--: is(rooms, List(Room))
	for index, param in ipairs(callback.params) do
		local own = param.label:match("([%a_][%w_]*)$") or ""
		names[index] = (seen[own] or not is_usable(own)) and "p" .. index or own
		seen[names[index] or ""] = true
		if #param.pieces == 0 then
			passed[#passed + 1] = names[index] or ""
		end
		for at in ipairs(param.pieces) do
			local list = param.is_on_stack and stacked or passed
			list[#list + 1] = (names[index] or "") .. "_" .. at
		end
	end
	for index = 1, callback.unused do
		passed[#passed + 1] = "unused_" .. index
	end
	for _, piece in ipairs(stacked) do
		passed[#passed + 1] = piece
	end
	for index, param in ipairs(callback.params) do
		local own, how = names[index] or "", param.how
		if how == "number" and param.wide then
			given[#given + 1] = "core.exact(" .. own .. ")"
		elseif how == "number" or how == "float" then
			given[#given + 1] = own
		elseif how == "boolean" then
			given[#given + 1] = "(" .. own .. " ~= 0 and " .. own .. " ~= false)"
		elseif how == "bits" then
			given[#given + 1] = "core.low(" .. own .. "), core.high(" .. own .. ")"
		elseif how == "handed" then
			given[#given + 1] = "core.handed_back(" .. own .. ")"
		elseif how == "id" or how == "value" then
			local pieces, values = {}, {}
			--: is(pieces, List(String)); is(values, List(String))
			for at, piece in ipairs(param.pieces) do
				pieces[at], values[at] = "{ " .. piece.offset .. ", " .. quoted(piece.type) .. " }", own .. "_" .. at
			end
			head:add("local " .. name .. "_" .. own .. "_pieces = core.pieces({ " .. table.concat(pieces, ", ") .. " })")
			given[#given + 1] = (how == "id" and "core.id_from(" .. id_kind_of(param.kind) or "core.value_from(" .. layout_of(param.memory))
				.. ", " .. name .. "_" .. own .. "_pieces, " .. table.concat(values, ", ") .. ")"
		elseif how == "string" then
			given[#given + 1] = "core.string_at(" .. own .. ")"
		elseif how == "memory" then
			local size = param.sizes[1]
			local value = "core.copied(" .. layout_of(param.memory) .. ", " .. own .. ", "
				.. (size and "tonumber(" .. (names[size.of] or "") .. ")" or number(param.least)) .. ")"
			given[#given + 1] = "(" .. own .. " ~= nil and " .. value .. " or nil)"
		elseif how == "room" then
			local size = param.sizes[1]
			rooms[#rooms + 1] = { own = own, is_optional = param.nullable, make = (param.nullable and own .. " ~= nil and " or "") .. "core.room(" .. layout_of(param.memory) .. ", "
				.. (size and "tonumber(" .. (names[size.of] or "") .. ")" or number(param.least)) .. ")" .. (param.nullable and " or nil" or "") }
			given[#given + 1] = own .. "_room"
		elseif how == "handle" then
			given[#given + 1] = "core.shown(shown, " .. kind_of(param.kind) .. ", " .. own .. ", " .. tostring(param.is_new) .. ")"
		end
	end
	local result = callback.result
	head:open("local function " .. name .. "(func_, shown" .. (#passed > 0 and ", " or "") .. table.concat(passed, ", ") .. ")")
	for _, room in ipairs(rooms) do
		head:add("local " .. room.own .. "_room = " .. room.make)
	end
	head:add((result and "local answer = " or "") .. "func_(" .. table.concat(given, ", ") .. ")")
	for _, room in ipairs(rooms) do
		head:add((room.is_optional and "if " .. room.own .. "_room then " or "") .. "core.fill(" .. room.own .. ", " .. room.own .. "_room)" .. (room.is_optional and " end" or ""))
	end
	if result then
		-- Lists are created at each call instead of once, which doesn't matter because callbacks aren't compiled anyway.
		head:add(number_check(head, result.how, label .. ", the answer", "answer", "answer", result.lo, result.hi, result.masks, 0,
			result.values, result.never))
		head:add(result.how == "boolean" and "return answer and 1 or 0" or result.how == "handed" and "return core.handed(answer)" or "return answer")
	end
	head:close("end")
end

-- Functions ----------------------------------------------------------------------------------------------------------

-- The expression that is true after a failure, or nil.
local function test_of(failure)
	--: is(failure, Failure)
	--: returns(Optional(String))
	if failure.how == "value" then
		-- LuaJIT converts _Bool to a Boolean.
		return "result == " .. number(failure.value) .. (failure.value == 0 and " or result == false" or failure.value == 1
			and " or result == true" or "")
	elseif failure.how == "error" then
		return "result ~= 0"
	elseif failure.how == "below" then
		return "result < " .. number(failure.value)
	elseif failure.how == "null" then
		return "result == nil"
	elseif failure.how == "object" then
		return "result == nil or result == library.empties" .. member(failure.name)
	end
	return nil
end

-- The expression that converts a result to Lua. source: the expression for it in C. cells, cell_of: return the expressions for the
-- cells of several parameters, and of one
local function value_of(result, source, count, cells, cell_of)
	--: is(result, Result); is(source, String); is(count, String); is(cells, Function({ List(Number) }, { String }))
	--: is(cell_of, Function({ Number }, { String }))
	--: returns(String)
	local how = result.how
	if how == "done" then
		return "true"
	elseif how == "number" then
		return (result.wide and "core.exact(" or "tonumber(") .. source .. ")"
	elseif how == "boolean" then
		return source .. " ~= 0 and " .. source .. " ~= false"
	elseif how == "string" then
		return "core.string_at(" .. source .. ")"
	elseif how == "text" then
		return "core.string_of(" .. source .. ", " .. count .. ")"
	elseif how == "id" then
		return "core.id_o" .. (result.nullable and "r_nil" or "f") .. "(" .. id_kind_of(result.kind) .. ", " .. source .. ")"
	elseif how == "value" then
		return "core.value(" .. layout_of(result.memory) .. ", " .. source .. ", library)"
	elseif how == "handed" then
		return "core.handed_back(" .. source .. ")"
	elseif how == "handle" then
		if result.is_own and result.from == 0 then
			source = "core.own(library.type(" .. quoted(result.type) .. "), " .. source .. ")"
		end
		return "core.object(" .. kind_of(result.kind) .. ", " .. source .. ", "
			.. (result.release ~= "" and "library.endings" .. member(result.release) or "nil") .. ", " .. tostring(result.is_new)
			.. ", " .. cells(result.owners) .. ", " .. cells(result.needs)
			.. (result.except > 0 and ", " .. cell_of(result.except) or "") .. ")"
	elseif result.size_field ~= "" then
		return "core.copied_whole(" .. layout_of(result.memory) .. ", " .. source .. ", " .. quoted(result.size_field) .. ")"
	elseif how == "copy" then
		return "core.copied(" .. layout_of(result.memory) .. ", " .. source .. ", " .. count .. ")"
	end
	return "core.window(" .. layout_of(result.memory) .. ", " .. source .. ", " .. count .. ", " .. cells(result.owners) .. ")"
end

-- Before the name of a function, for calls that have succeeded: see calls_remembered_after_success.
local SUCCESSFUL_CALL_KEY_PREFIX = "success of "

local function write_call(call, library)
	--: is(call, Call); is(library, Library)
	--: returns(String)
	local head, body = new_writer(), new_writer()
	body.depth = 1
	head:add("-- " .. call.name .. (call.name ~= call.symbol and ", which is C's " .. call.symbol or ""))
	head:add("local core, library = ...")
	if call.access ~= "" then
		head:add("local C = core." .. (call.is_set and "writer" or "reader") .. "(" .. quoted(call.access) .. ")")
	else
		head:add("local C = library.find(" .. quoted(call.c_name:sub(2)) .. ")")
	end

	-- names: the local variable of each parameter; for those that Lua doesn't pass, that of the value created for C.
	local names, arguments, values, taken = {}, {}, {}, {}
	--: is(names, List(String)); is(arguments, List(String)); is(values, List(String)); is(taken, Map(String, Boolean))
	for index, param in ipairs(call.params) do
		local own = param.label
		if taken[own] or not is_usable(own) then
			own = "p" .. index
		end
		names[index], taken[own] = own, true
		if param.index > 0 and param.how == "bits" then
			arguments[param.index], arguments[param.index + 1] = own .. "_low", own .. "_high"
		elseif param.index > 0 and param.how == "position_in_string" then
			arguments[param.index], arguments[param.index + 1] = own, own .. "_offset_in_string"
		elseif param.index > 0 then
			arguments[param.index] = own
		end
	end
	local function is_memory(param)
		--: is(param, Param)
		--: returns(Boolean)
		return param.how == "memory" or param.how == "value"
	end
	local function has_links(param)
		--: is(param, Param)
		--: returns(Boolean)
		local layout = is_memory(param) and library.layouts[param.memory] or nil
		return layout and layout.has_addresses or false
	end
	-- Whether it has callbacks, which C may call until the call returns.
	local function lends(param)
		--: is(param, Param)
		--: returns(Boolean)
		local layout = is_memory(param) and library.layouts[param.memory] or nil
		for _, field in ipairs(layout and layout.fields or {}) do
			if field.how == "callback" then
				return true
			end
		end
		return false
	end
	-- Whether the object that the call returns keeps these.
	local function is_staying(param)
		--: is(param, Param)
		--: returns(Boolean)
		local layout = library.layouts[param.memory]
		for _, field in ipairs(layout and layout.fields or {}) do
			local callback = field.callback
			if callback and callback.stays then
				return true
			end
		end
		return false
	end

	-- The expression for the cell of a parameter.
	local function cell_of(index)
		--: is(index, Number)
		--: returns(String)
		local param, own = call.params[index], names[index] or ""
		local how = param and param.how or ""
		local text = own .. (how == "handle" and ".cell" or ".store")
		if how == "string" then
			text = "core.kept_text(" .. own .. ")"
		elseif how == "callback" then
			text = own .. "_cell"
		end
		return param and param.nullable and how ~= "callback" and "(" .. own .. " and " .. text .. ")" or text
	end
	local function cells(list)
		--: is(list, List(Number))
		--: returns(String)
		local texts = {}
		--: is(texts, List(String))
		for index, one in ipairs(list) do
			texts[index] = cell_of(one)
		end
		return #texts > 0 and "core.list(" .. table.concat(texts, ", ") .. ")" or "core.none"
	end

	-- Before all checks, because it can run callbacks, which can change what was checked. See `begin` in core.lua.
	body:add("core.sweep()")

	-- Structs that the wrapper writes to even if C only reads them. Of others, `connect` only writes the addresses.
	local is_changed_by_wrapper = {} --: is(is_changed_by_wrapper, Map(Number, Boolean))
	for index, param in ipairs(call.params) do
		if lends(param) or #param.addresses_written_by_c > 0 then is_changed_by_wrapper[index] = true end
		for _, target in ipairs(param.output_writer_targets) do is_changed_by_wrapper[target.filled_param_index] = true end
	end

	local asked = {}
	--: is(asked, Map(String, Boolean))
	local given, after = {}, {}
	--: is(given, List(String)); is(after, List(String))
	local releasing
	--: is(releasing, Optional(Number))
	for index, param in ipairs(call.params) do
		local own, how = names[index] or "", param.how
		local label = call.name .. ", " .. param.label
		local optional = param.nullable and param.index > 0
		if optional then
			body:open("if " .. own .. " ~= nil then")
		end
		values[index] = own
		if how == "number" or how == "float" or how == "flags" or how == "choice" or how == "boolean" then
			body:add(number_check(head, how, label, own, own, param.lo, param.hi, param.masks, param.required, param.values, param.never))
			if how == "boolean" and param.type ~= "bool" then
				values[index] = own .. " and 1 or 0"
			end
			if param.threads >= 0 then
				body:add("core.threads(" .. quoted(label) .. ", " .. own .. ", " .. number(param.threads) .. ", library)")
			end
		elseif how == "bits" then
			body:add("core.whole(" .. quoted(label) .. ", " .. own .. "_low, 0, 4294967295)")
			body:add("core.whole(" .. quoted(label) .. ", " .. own .. "_high, 0, 4294967295)")
			values[index] = "core.bits(" .. own .. "_low, " .. own .. "_high)"
		elseif how == "handed" then
			body:add("core.whole(" .. quoted(label) .. ", " .. own .. ", 0, " .. number(param.hi) .. ")")
			values[index] = "core.handed(" .. own .. ")"
		elseif how == "id" then
			body:add("core.id(" .. quoted(label) .. ", " .. id_kind_of(param.kind) .. ", " .. own .. ")")
			values[index] = param.nullable and "(" .. own .. " and " .. own .. ".value or " .. id_kind_of(param.kind) .. ".none)"
				or own .. ".value"
		elseif how == "value" then
			body:add("core.memory(" .. quoted(label) .. ", " .. layout_of(param.memory) .. ", " .. own .. ", 1)")
			if has_links(param) then
				body:add("core.writable(" .. own .. ")")
			end
			values[index] = own .. ".p[0]"
			given[#given + 1] = own
		elseif how == "part" then
			values[index] = add_asked(head, asked, param.part) .. "(" .. (names[param.part_of] or "") .. ".cell.pointer)"
		elseif how == "constant" then
			values[index] = number(param.lo)
		elseif how == "null" then
			values[index] = "nil"
		elseif how == "string" then
			body:add("core.text(" .. quoted(label) .. ", " .. own .. ")")
			given[#given + 1] = own
		elseif how == "bytes" then
			body:add("core.bytes(" .. quoted(label) .. ", " .. own .. ", " .. param.least .. ")")
			given[#given + 1] = own
		elseif how == "position_in_string" then
			if param.has_separate_length_parameter then
				body:add("core.bytes(" .. quoted(label) .. ", " .. own .. ", 0)")
			else
				body:add("core.text(" .. quoted(label) .. ", " .. own .. ")")
			end
			body:add("core.whole(" .. quoted(label .. ", offset") .. ", " .. own .. "_offset_in_string, 0, #" .. own .. ")")
			given[#given + 1] = own
		elseif how == "strings" then
			body:add("core.texts(" .. quoted(label) .. ", " .. own .. ")")
			values[index] = param.nullable and "(" .. own .. " and core.text_list(" .. own .. "))" or "core.text_list(" .. own .. ")"
		elseif how == "memory" then
			body:add("core.memory(" .. quoted(label) .. ", " .. layout_of(param.memory) .. ", " .. own .. ", " .. param.least .. ")")
			if param.writes or is_changed_by_wrapper[index] then
				body:add("core.writable(" .. own .. ")")
			end
			if param.origin ~= "" then
				body:add("core.from(" .. quoted(label) .. ", " .. own .. ", " .. quoted(param.origin) .. ")")
			end
			values[index] = param.nullable and "(" .. own .. " and " .. own .. ".p)" or own .. ".p"
			given[#given + 1] = own
		elseif how == "exchange" then
			local is_float = param.type == "float" or param.type == "double"
			body:add(number_check(head, is_float and "float" or "number", label, own, own, param.lo, param.hi, {}, 0, {}, param.never))
		elseif how == "handle" then
			body:add("core.handle(" .. quoted(label) .. ", " .. kind_of(param.kind) .. ", " .. own .. ")")
			if param.leads then
				body:add("core.channel(" .. quoted(label) .. ", " .. own .. ")")
			end
			values[index] = param.nullable and "(" .. own .. " and " .. own .. ".cell.pointer)" or own .. ".cell.pointer"
			if param.part ~= "" then
				values[index] = add_asked(head, asked, param.part) .. "(" .. own .. ".cell.pointer)"
			end
			if param.keep == "release" then
				releasing = index
				values[index] = param.is_at and "core.placed(cell.pointer)" or "cell.pointer"
				given[#given + 1] = "cell"
			else
				given[#given + 1] = own
			end
		end
		if param.keep == "param" or param.keep == "result" or param.keep == "forever" then
			body:add("core.keepable(" .. quoted(label) .. ", " .. cell_of(index) .. ", " .. tostring(param.refers) .. ")")
		end
		if optional then
			body:close("end")
		end
	end

	-- Checks that involve several parameters.
	local memories, links = {}, false
	--: is(memories, List(String))
	for index, param in ipairs(call.params) do
		local own = names[index] or ""
		for other = 1, index - 1 do
			local before = call.params[other]
			local is_thing = param.how == "handle" or is_memory(param)
			local was_thing = before and (before.how == "handle" or is_memory(before))
			if before and is_thing and was_thing and (param.how == "handle" or before.how == "handle")
				and (param.writes or before.writes) then
				body:add("core.apart(" .. quoted(call.name .. ", " .. before.label .. " and " .. param.label) .. ", " .. cell_of(other)
					.. ", " .. cell_of(index) .. ", " .. tostring(before.writes) .. ", " .. tostring(param.writes) .. ")")
			end
		end
		if is_memory(param) then
			local reads = {}
			--: is(reads, List(String))
			for at, path in ipairs(param.reads) do
				reads[at] = "[" .. quoted(path) .. "] = true"
			end
			links = links or has_links(param)
			if has_links(param) then
				head:add("local " .. own .. "_reads = { " .. table.concat(reads, ", ") .. " }")
			end
			memories[#memories + 1] = own .. " or false, " .. tostring(param.writes) .. ", " .. (has_links(param) and own .. "_reads"
				or "core.none")
		end
	end
	local is_written = links
	for _, param in ipairs(call.params) do
		is_written = is_written or param.how == "memory" and param.writes
	end
	local lending = {}
	--: is(lending, List(Number))
	for index, param in ipairs(call.params) do
		local layout = is_memory(param) and library.layouts[param.memory] or nil
		if lends(param) then
			lending[#lending + 1] = index
		elseif layout or is_memory(param) and param.is_read then
			local own = names[index] or ""
			local line = "core.connect(" .. quoted(call.name .. ", " .. param.label) .. ", " .. own .. ", "
				.. tostring(param.is_read) .. ", " .. (has_links(param) and own .. "_reads" or "core.none") .. ", library)"
			if has_links(param) then
				after[#after + 1] = own
			end
			for _, written in ipairs(param.addresses_written_by_c) do
				if not written.is_copied_for_lua then
					continue
				end
				-- The copy from an earlier call isn't passed to C, which could release it: the field is NULL, and its length 0.
				local clear = "core.clear_address_written_by_c(" .. own .. ", " .. quoted(written.written_field_name) .. ")"
				body:add(param.nullable and "if " .. own .. " then " .. clear .. " end" or clear)
			end
			if has_links(param) or param.is_read then
				body:add(param.nullable and "if " .. own .. " then " .. line .. " end" or line)
			end
		end
	end
	if is_written and (#memories > 1 or links) then
		body:add("core.separate(" .. quoted(call.name) .. ", { " .. table.concat(memories, ", ") .. " })")
	end

	-- Checks by the library itself. They come after all others, because they pass the arguments to C.
	local function text_of(place)
		--: is(place, Place)
		--: returns(String)
		local param, own = call.params[place.of], names[place.of] or ""
		if not param then
			return ""
		elseif place.path ~= "" then
			local at = own .. ".p[0]" .. access(place.path)
			return place.kind ~= "" and "core.load_id(" .. id_kind_of(place.kind) .. ", " .. at .. ")" or at
		elseif param.how == "id" then
			return own .. ".value"
		elseif param.how == "handle" then
			return own .. ".cell.pointer"
		end
		return values[place.of] or own
	end
	-- The same for calculations.
	local function number_of(place)
		--: is(place, Place)
		--: returns(String)
		local text = text_of(place)
		return place.is_64_bit_integer and "core.exact(" .. text .. ")" or text
	end
	for _, ask in ipairs(call.asks) do
		local param = call.params[ask.place.of]
		local label = quoted(call.name .. ", " .. (param and param.label or "") .. (ask.place.path ~= "" and "." .. ask.place.path or ""))
		local one, other = text_of(ask.place), text_of(ask.other)
		local call_ = ask.call ~= "" and ask.how ~= "after" and add_asked(head, asked, ask.call) or ""
		local test = ""
		if ask.how == "holds" then
			-- Takes the indexes too. The result is nil if an address on the way is NULL.
			local tests = {}
			for at, value in ipairs(ask.values) do
				tests[at] = "answer == " .. number(value)
			end
			local objects = { one }
			for index = 2, #call.params - (call.is_set and 1 or 0) do
				objects[index] = values[index] or ""
			end
			local test_ = table.concat(tests, " or ")
			body:open("do")
			body:add("local answer = " .. call_ .. "(" .. table.concat(objects, ", ") .. ")")
			body:add("core.right(answer == nil or " .. (ask.is_not and "not " or "") .. "(" .. test_ .. "), " .. label .. ", " .. quoted(ask.message) .. ")")
			body:close("end")
			continue
		elseif ask.how == "index" then
			body:open("do")
			body:add("local answer = " .. call_ .. "(" .. other .. ")")
			body:add("core.right(answer == nil or " .. one .. " < answer, " .. label .. ", " .. quoted(ask.message) .. ")")
			body:close("end")
			continue
		elseif ask.how == "checked" then
			test = "core.has_worked(" .. call_ .. "(" .. (ask.place.path ~= "" and loaded(head, asked, ask.type, one) or one) .. "))"
		elseif ask.how == "only" then
			local about = ask.through ~= "" and add_asked(head, asked, ask.through) .. "(" .. one .. ")" or one
			local tests = {}
			for at, value in ipairs(ask.values) do
				tests[at] = "answer == " .. number(value)
			end
			-- In a block of its own, as there can be several.
			body:open("do")
			local is_null = #tests == 0
			body:add("local answer = " .. (is_null and "" or "tonumber(") .. call_ .. "(" .. about .. ")" .. (is_null and "" or ")"))
			local test_ = is_null and "answer == nil" or table.concat(tests, " or ")
			body:add("core.right(" .. (ask.is_not and "not (" .. test_ .. ")" or test_) .. ", " .. label .. ", " .. quoted(ask.message) .. ")")
			body:close("end")
			continue
		elseif ask.how == "after" then
			test = (param and param.how == "handle" and "not core.was_called_for_object(" .. (names[ask.place.of] or "") .. ".cell, " or "not core.was_called(" .. (names[ask.place.of] or "") .. ", ") .. quoted(ask.call) .. ")"
		elseif ask.how == "created_and_owned_by_lua" then
			local own = names[ask.place.of] or ""
			test = (param and param.nullable and own .. " == nil or " or "") .. "core.is_created_and_owned_by_lua(" .. own .. ".cell)"
		elseif ask.how == "truth" then
			test = one .. " == " .. tostring(ask.value == 1)
			-- A field of a struct is read as C has it, and a flag there can be an integer.
			if ask.place.path ~= "" then
				test = "(" .. one .. " ~= 0 and " .. one .. " ~= false) == " .. tostring(ask.value == 1)
			end
		elseif ask.how == "unit" then
			local squares = {}
			for at, field in ipairs(ask.fields) do
				squares[at] = one .. member(field) .. " ^ 2"
			end
			test = "math.abs((" .. table.concat(squares, " + ") .. ") ^ 0.5 - 1) < " .. number(ask.value)
		elseif ask.how == "below" then
			test = number_of(ask.place) .. " < tonumber(" .. call_ .. "(" .. other .. "))"
		elseif ask.how == "belongs" then
			test = call_ .. "(" .. one .. ") == " .. other
		elseif ask.how == "another" then
			test = one .. " ~= " .. other
		elseif ask.how == "apart" then
			local squares = {}
			for at, field in ipairs(ask.fields) do
				squares[at] = "(" .. one .. member(field) .. " - " .. other .. member(field) .. ") ^ 2"
			end
			test = table.concat(squares, " + ") .. " > " .. number(ask.value * ask.value)
		elseif ask.how == "between" then
			local value = number_of(ask.place)
			test = value .. " >= " .. number(ask.value) .. " and " .. value .. " <= " .. number(ask.high)
		else
			local value = ask.call == "" and number_of(ask.place) or (ask.place.is_64_bit_integer and "core.exact(" or "tonumber(") .. call_ .. "(" .. one .. "))"
			test = value .. (ask.value == 1 and "" or " * " .. number(ask.value)) .. " <= " .. number_of(ask.other)
			if param and param.nullable and ask.place.path ~= "" then
				test = (names[ask.place.of] or "") .. " == nil or " .. test
			end
		end
		if ask.how == "finished" then
			test = "core.is_finished(" .. (names[ask.place.of] or "") .. ".cell)"
		elseif ask.how == "sum" then
			local fields = {}
			--: is(fields, List(String))
			for at, field in ipairs(ask.fields) do
				fields[at] = quoted(field)
			end
			test = "core.is_sum_between(" .. (names[ask.place.of] or "") .. ", { " .. table.concat(fields, ", ") .. " }, " .. number(ask.value)
				.. ", " .. number(ask.high) .. ")"
		elseif ask.how == "below_all" then
			test = "core.are_below(" .. (names[ask.place.of] or "") .. ", " .. quoted(ask.place.path) .. ", " .. quoted(ask.other.path) .. ")"
		elseif ask.how == "turn" then
			local fields = {}
			for at, field in ipairs(ask.fields) do
				fields[at] = quoted(field)
			end
			test = "core.are_apart(" .. (names[ask.place.of] or "") .. ", " .. quoted(ask.place.path) .. ", core.list("
				.. table.concat(fields, ", ") .. "), " .. number(ask.value) .. ")"
		end
		body:add("core.right(" .. test .. ", " .. label .. ", " .. quoted(ask.message) .. ")")
	end

	-- Lengths and out parameters.
	for index, param in ipairs(call.params) do
		local own, how = names[index] or "", param.how
		local label = quoted(call.name .. ", " .. param.label)
		if how == "length" or how == "count" then
			local sizes = {}
			--: is(sizes, List(String))
			for at, size in ipairs(param.sizes) do
				local memory, theirs = names[size.of] or "", call.params[size.of] or param
				local length = theirs.how == "bytes" and "#" .. memory or theirs.how == "position_in_string" and "#" .. memory .. " - " .. memory .. "_offset_in_string"
					or memory .. ".length"
				sizes[at] = (theirs.nullable and "(" .. memory .. " and " .. length .. " or 0)" or length)
					.. (size.scale ~= 1 and " * " .. size.scale or "")
			end
			body:add("local " .. own .. "_size = " .. (sizes[1] or "0"))
			for at = 2, #sizes do
				local other = sizes[at] or "0"
				body:add("if " .. other .. " ~= " .. own .. "_size then core.refuse(" .. label
					.. ', "the same length in both memories", ' .. other .. ") end")
			end
			body:add("core.whole(" .. label .. ", " .. own .. "_size, " .. number(param.lo) .. ", " .. number(param.hi) .. ")")
			values[index] = own .. "_size"
		end
		if how == "position_in_string" then
			head:add("local new_" .. own .. " = library.type(\"const char *[1]\")")
			body:add("local " .. own .. "_place = new_" .. own .. "()")
			body:add(own .. "_place[0] = core.address_at_offset_in_string(" .. own .. ", " .. own .. "_offset_in_string)")
			values[index] = own .. "_place"
		elseif how == "count" or how == "place" or how == "exchange" then
			head:add("local new_" .. own .. " = library.type(" .. quoted(param.type .. "[" .. math.max(param.least, 1) .. "]")
				.. ")")
			body:add("local " .. own .. "_place = new_" .. own .. "()")
			if how ~= "place" then
				body:add(own .. "_place[0] = " .. (how == "count" and own .. "_size" or own))
			end
			values[index] = own .. "_place"
		end
	end

	-- What C keeps in a place. It's checked here, and put there right before the call: see Held in lifetimes.lua.
	for index, param in ipairs(call.params) do
		if param.keep == "place" then
			body:add("local " .. (names[index] or "") .. "_slot = core.held(" .. quoted(call.name .. ", " .. param.label) .. ", " .. cell_of(param.slot.of)
				.. ", " .. quoted(param.slot.name) .. ")")
		end
	end

	if releasing then
		local is_plain = #call.results == 0 and #call.params == 1
		body:add("local cell = core.ending(" .. quoted(call.name) .. ", " .. (names[releasing] or "") .. ", " .. quoted(call.symbol)
			.. ", " .. tostring(is_plain) .. ")")
		body:add("if not cell then return end")
	end

	-- What C keeps is recorded before the call, so that an error in between can't prevent it.
	local after_call = {}
	--: is(after_call, List(String))
	for index, param in ipairs(call.params) do
		local own, callback = names[index] or "", param.callback
		local label = call.name .. ", " .. param.label
		if callback then
			write_callback(head, callback, label, "call_" .. own)
			body:add("local " .. own .. "_cell = core.callback(library, " .. quoted(label) .. ", " .. quoted(callback.type) .. ", "
				.. own .. ", call_" .. own .. ", " .. failed_answer(callback) .. ", " .. tostring(callback.is_through) .. ", "
				.. tostring(callback.has_threads) .. ")")
			local keeper = call.params[callback.keeper]
			if callback.is_during then
				body:add("core.lend_callback(" .. own .. "_cell)")
				after_call[#after_call + 1] = "core.drop(" .. own .. "_cell)"
			elseif keeper and keeper.how == "id" then
				body:add("core.keep_for(library, " .. (names[callback.keeper] or "") .. ", " .. own .. "_cell)")
			else
				body:add("core.attach(" .. quoted(label) .. ", " .. cell_of(callback.keeper) .. ", " .. own .. "_cell)")
			end
			values[index] = own .. "_cell.pointer"
		elseif param.keep == "param" and (call.params[param.keeper] or param).how == "id" then
			body:add((param.nullable and "if " .. own .. " then " or "") .. "core.keep_for(library, " .. (names[param.keeper] or "")
				.. ", " .. cell_of(index) .. ")" .. (param.nullable and " end" or ""))
		elseif param.keep == "param" then
			body:add((param.nullable and "if " .. own .. " then " or "") .. "core.attach(" .. quoted(label) .. ", "
				.. cell_of(param.keeper) .. ", " .. cell_of(index) .. ")" .. (param.nullable and " end" or ""))
		end
	end

	local staying = {}
	--: is(staying, List(String))
	for _, index in ipairs(lending) do
		local own, param = names[index] or "", call.params[index]
		if param then
			body:add("local " .. own .. "_lent = core.lend(" .. quoted(call.name .. ", " .. param.label) .. ", " .. own .. ", "
				.. tostring(param.is_read) .. ", " .. own .. "_reads, library)")
			if param.keep == "forever" then
				table.insert(after_call, 1, "core.keep_lent_forever(library, " .. own .. "_lent, " .. own .. ".store)")
			elseif is_staying(param) then
				staying[#staying + 1] = own .. "_lent"
			else
				table.insert(after_call, 1, "core.give_back(" .. own .. "_lent)")
			end
		end
	end
	for _, one in ipairs(call.calls_remembered_before) do
		local param, own, name = call.params[one.remembering_param_index], names[one.remembering_param_index] or "", quoted(one.remembered_function_name)
		-- The cell is what all handles of an object share.
		body:add((param and param.nullable and "if " .. own .. " then " or "") .. (param and param.how == "handle" and "core.remember_for_object(" .. own .. ".cell, " or "core.remember(library, " .. own .. ", ")
			.. name .. ")" .. (param and param.nullable and " end" or ""))
	end
	if call.unfinished > 0 then
		body:add("core.leave_unfinished(library, " .. (names[call.unfinished] or "") .. ".cell, " .. (names[call.finisher] or "") .. ", "
			.. quoted(SUCCESSFUL_CALL_KEY_PREFIX .. call.until_) .. ")")
	end
	body:add("local call = C")
	local back = { "library.callback_count > 0" }
	--: is(back, List(String))
	for index, param in ipairs(call.params) do
		if has_links(param) then
			back[#back + 1] = "library.through_count > 0"
		elseif param.how == "handle" or is_memory(param) then
			local own = names[index] or ""
			back[#back + 1] = index == releasing and "cell.leads_back" or (param.nullable and own .. " and " or "") .. own .. (param.how == "handle" and ".cell" or ".store")
				.. ".leads_back"
		end
	end
	body:add("if " .. table.concat(back, " or ") .. " then call = core.calling(library, C, core.list(" .. table.concat(given, ", ")
		.. ")) end")
	if call.sets_errno then
		body:add("core.errno[0] = 0")
	end
	local first = call.results[1]
	local test = test_of(call.failure)
	local returns = first ~= nil and first.from == 0 or test ~= nil
	local placed, both = {}, {}
	--: is(placed, List(String)); is(both, List(String))
	for index, param in ipairs(call.params) do
		if param.keep == "place" then
			local own, at = names[index] or "", param.slot.index > 0 and names[param.slot.index] or "0"
			local start, stop = param.nullable and "if " .. own .. " then " or "", param.nullable and " end" or ""
			body:add(own .. "_slot.next[" .. at .. "] = " .. own)
			both[#both + 1] = start .. "core.keep_both(" .. own .. "_slot, " .. at .. ", " .. own .. ")" .. stop
			placed[#placed + 1] = own .. "_slot.kept[" .. at .. "] = " .. own
		end
	end
	for _, slot in ipairs(call.empties) do
		placed[#placed + 1] = "core.empty_place(" .. cell_of(slot.of) .. ", " .. quoted(slot.name) .. ", " .. (slot.index > 0 and names[slot.index] or "0") .. ")"
	end
	local taken_back = {} --: is(taken_back, List(String))
	for index, param in ipairs(call.params) do
		for _, target in ipairs(param.output_writer_targets) do
			-- Such a parameter isn't one in C. They're the last ones.
			values[index] = nil
			head:add("local " .. target.declared_writer_function_name .. " = library.find(" .. quoted(target.declared_writer_function_name) .. ")")
			local fields = (names[target.filled_param_index] or "") .. ", " .. quoted(target.writer_function_field_name) .. ", " .. quoted(target.writer_data_field_name)
			body:add("core.lend_output_writer(" .. fields .. ", " .. target.declared_writer_function_name .. ", " .. (names[index] or "") .. ")")
			taken_back[#taken_back + 1] = "core.take_back_output_writer(" .. fields .. ")"
		end
	end
	body:add((returns and "local result = " or "") .. "call(" .. table.concat(values, ", ") .. ")")
	for _, line in ipairs(taken_back) do body:add(line) end
	if call.sets_errno then
		body:add("local reason = core.last_errno()")
	end
	if test and #both > 0 then
		body:open("if " .. test .. " then")
		for _, line in ipairs(both) do body:add(line) end
		body:other("else")
		for _, line in ipairs(placed) do body:add(line) end
		body:close("end")
	elseif test and #placed > 0 then
		for _, line in ipairs(placed) do body:add("if not (" .. test .. ") then " .. line .. " end") end
	else
		for _, line in ipairs(placed) do body:add(line) end
	end
	for _, one in ipairs(call.calls_remembered_after_success) do
		body:add((test and "if not (" .. test .. ") then " or "") .. "core.remember(library, " .. (names[one.remembering_param_index] or "") .. ", "
			.. quoted(SUCCESSFUL_CALL_KEY_PREFIX .. one.remembered_function_name) .. ")" .. (test and " end" or ""))
	end
	if releasing then
		body:add("core.drop(cell)")
	end
	for _, line in ipairs(after_call) do
		body:add(line)
	end
	-- One call for all, because each address has to be released even if a copy fails.
	local written_addresses = {} --: is(written_addresses, List(String))
	for index, param in ipairs(call.params) do
		for _, written in ipairs(param.addresses_written_by_c) do
			written_addresses[#written_addresses + 1] = "{ struct_memory = " .. (names[index] or "") .. ", address_field_name = " .. quoted(written.written_field_name) .. ", address_release = library.endings"
				.. member(written.release_function_symbol) .. ", gives_lua_a_copy = " .. tostring(written.is_copied_for_lua) .. " }"
		end
	end
	if #written_addresses > 0 then
		body:add("local copy_error = core.release_addresses_written_by_c(library, " .. (test and "not (" .. test .. ")" or "true") .. ", { " .. table.concat(written_addresses, ", ") .. " })")
	end
	for _, own in ipairs(after) do
		body:add("core.settle(" .. own .. ", " .. own .. "_reads, " .. (test and "not (" .. test .. ")" or "true") .. ")")
	end
	if test then
		local missing = {}
		--: is(missing, List(String))
		for _, result in ipairs(call.results) do
			for _ = 1, result.count do
				missing[#missing + 1] = result.how == "done" and "false" or "nil"
			end
		end
		if call.sets_errno then
			missing[#missing + 1] = "reason ~= 0 and reason or nil"
		elseif call.failure.how == "error" or call.failure.how == "below" then
			missing[#missing + 1] = "tonumber(result)"
		end
		body:open("if " .. test .. " then")
		for _, result in ipairs(call.results) do
			if result.is_both then
				local place = (names[result.from] or "") .. "_place[0]"
				local ending = result.freed ~= "" and result.freed or result.release
				-- C's texts can be `const`, and what frees them takes them without it.
				local address = result.freed ~= "" and "core.unconst(" .. place .. ")" or place
				body:add("if " .. place .. " ~= nil then library.endings" .. member(ending) .. ".call(" .. address .. ") end")
			end
		end
		for _, own in ipairs(staying) do
			body:add("core.give_back(" .. own .. ")")
		end
		body:add("core.raise()")
		body:add("return " .. table.concat(missing, ", "))
		body:close("end")
	end
	for index, param in ipairs(call.params) do
		if param.is_sealed then
			local own = names[index] or ""
			body:add((param.nullable and "if " .. own .. " then " or "") .. "core.seal(" .. own .. ", " .. quoted(call.name)
				.. ", tonumber(result))" .. (param.nullable and " end" or ""))
		end
	end
	-- C has replaced the count with the number of elements it wrote.
	for index, param in ipairs(call.params) do
		local own = names[index] or ""
		if param.how == "count" then
			body:open("if tonumber(" .. own .. "_place[0]) > " .. own .. "_size then")
			body:add('error("' .. call.name .. ": C says it wrote more than there was room for\", 2)")
			body:close("end")
		end
	end
	local out = {}
	--: is(out, List(String))
	-- Objects come first, because Lua owns them as soon as they have a handle, and converting another result can fail.
	local ordered_results, first_output_numbers, output_count = {}, {}, 0
	--: is(ordered_results, List(Result)); is(first_output_numbers, Map(Result, Number))
	for _, result in ipairs(call.results) do
		first_output_numbers[result] = output_count + 1
		output_count = output_count + result.count
		if result.how == "handle" then ordered_results[#ordered_results + 1] = result end
	end
	for _, result in ipairs(call.results) do
		if result.how ~= "handle" then ordered_results[#ordered_results + 1] = result end
	end
	for _, result in ipairs(ordered_results) do
		for at = 0, result.count - 1 do
			local output_number = (first_output_numbers[result] or 1) + at
			local own = "o" .. output_number
			if result.how == "bits" then
				out[1], out[2] = "core.low(result)", "core.high(result)"
				continue
			end
			local place = (names[result.from] or "") .. "_place"
			local size = result.type == "float" and 4 or result.type == "double" and 8 or 0
			local source = result.from == 0 and "result" or result.is_own and place or size == 0 and place .. "[" .. at .. "]"
				or "core.read_float" .. size * 8 .. "(" .. place .. ", " .. at * size .. ")"
			-- The length of the target of a field is read with the same indexes.
			local about = call.access ~= "" and table.concat(values, ", ") or values[result.length] or ""
			for _, other in ipairs(result.length_with) do
				about = about .. ", " .. (values[other] or "")
			end
			local count = result.factor_call ~= "" and ("core.product(%s(%s), %s(%s), %s)"):format(add_asked(head, asked, result.length_call), about,
				add_asked(head, asked, result.factor_call), about, number(result.less))
				or result.length == -1 and "tonumber(result)"
				or result.length_call ~= "" and "tonumber(" .. add_asked(head, asked, result.length_call) .. "(" .. about .. "))" or result.length > 0 and "tonumber(" .. (names[result.length] or "") .. "_place[0])" or number(result.times)
			local value = value_of(result, source, count, cells, cell_of)
			local base = result.how == "offset" and call.params[result.length]
			if base then
				local passed = names[result.length] or ""
				value = "core.offset_in(" .. quoted(call.name .. ", " .. (names[result.from] or "")) .. ", " .. source .. ", " .. (base.how == "memory" and passed .. ".p, " .. passed .. ".length" or passed .. ", #" .. passed) .. ")"
			end
			out[output_number] = own
			if result.freed ~= "" and result.how ~= "string" then
				-- The copy is made first, and what C allocated is freed even if that fails.
				local copy_function, copy_arguments = value:match("^(core%.[%w_]+)%((.*)%)$")
				value = "core.release_address_after_copy(library.endings" .. member(result.freed) .. ", " .. source .. ", pcall(" .. (copy_function or "")
					.. ", " .. (copy_arguments or "") .. "))"
			end
			if result.nullable and result.how ~= "string" and result.how ~= "id" then
				body:add("local " .. own .. " = nil")
				body:add("if " .. source .. " ~= nil then " .. own .. " = " .. value .. " end")
			else
				body:add("local " .. own .. " = " .. (result.freed ~= "" and result.how == "string" and "core.string_at_and_release(" .. source .. ", library.endings" .. member(result.freed) .. ")" or value))
			end
			if result.is_sealed then
				body:add((result.nullable and "if " .. own .. " then " or "") .. "core.seal(" .. own .. ", " .. quoted(call.name) .. ", "
					.. own .. ".length)" .. (result.nullable and " end" or ""))
			end
		end
	end
	-- call_plan_builder.lua makes sure that there is one new object, or a failure.
	for _, own in ipairs(staying) do
		body:add("core.keep_lent(" .. quoted(call.name) .. ", " .. own .. ", o1.cell)")
	end
	for index, param in ipairs(call.params) do
		if first and first.how == "id" and param.keep == "result" then
			local own = names[index] or ""
			body:add((param.nullable and "if " .. own .. " then " or "") .. "core.keep_for(library, o1, " .. cell_of(index) .. ")"
				.. (param.nullable and " end" or ""))
		end
	end
	if #written_addresses > 0 then
		body:add("if copy_error then error(copy_error, 0) end")
	end
	body:add("core.raise()")
	if #out > 0 then
		body:add("return " .. table.concat(out, ", "))
	end
	head:add("")
	head:add("return function(" .. table.concat(arguments, ", ") .. ")")
	return head:finish() .. body:finish() .. "end\n"
end

function wrappers.describe(library)
	--: is(library, Library)
	--: returns(Description)
	local layouts, calls = {}, {}
	--: is(layouts, Map(String, String)); is(calls, Map(String, String))
	for name, layout in pairs(library.layouts) do
		layouts[name] = write_layout(layout)
	end
	for name, call in pairs(library.calls) do
		calls[name] = write_call(call, library)
	end
	local description = { declarations = library.declarations, layouts = layouts, calls = calls, kinds = library.kinds,
		releases = library.releases, empties = library.empties, ids = library.ids, starts = library.starts }
	--: is(description, Description)
	return description
end

return wrappers
