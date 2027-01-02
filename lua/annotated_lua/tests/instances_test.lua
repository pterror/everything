-- instances_test.lua <seed> <programs> [show]: random classes whose objects don't all have the same fields, made and used in
-- any order, in the class, by a type that it extends, and in lists. One that is accepted must run without a crash.
local outside = ...
local run = require("annotated_lua.tests.runner")(outside)
local seed, count = tonumber(outside.arguments[1]), tonumber(outside.arguments[2])

local VALUES = { a = { '"x"', '"x"', '"x"', "nil", "1" }, b = { "2", "2", "2", "nil" }, c = { "{ 1 }", "{ 1 }", "{}", "nil" } }
local USES = { a = "%s.a:upper()", b = "%s.b + 1", c = "#%s.c" }
local FIELDS = { "a", "b", "c" }

local function program(random)
	local function pick(list)
		return list[random(#list)]
	end
	local function object()
		local items = {}
		for _, field in ipairs(FIELDS) do
			if random(4) > 1 then
				items[#items + 1] = field .. " = " .. pick(VALUES[field])
			end
		end
		return "setmetatable({ " .. table.concat(items, ", ") .. " }, C)"
	end
	local function use(of)
		local field = pick(FIELDS)
		local text = USES[field]:format(of)
		return random(3) == 1 and of .. "." .. field .. " and " .. text or text
	end
	local lines, made = { "--: Shape = { a = String }", "local C = {}", "C.__index = C",
		"local function shape(s) --: is(s, Shape)", "\treturn s.a:upper()", "end" }, 0
	local pieces = {
		function()
			made = made + 1
			lines[#lines + 1] = "local o" .. made .. " = " .. object()
		end,
		function()
			lines[#lines + 1] = "function C:m" .. #lines .. "() return " .. use("self") .. " end"
			local name = lines[#lines]:match("C:(m%d+)")
			made = made + 1
			lines[#lines + 1] = "local o" .. made .. " = " .. object()
			lines[#lines + 1] = "o" .. made .. ":" .. name .. "()"
		end,
		function()
			lines[#lines + 1] = "function C.new" .. #lines .. "() return " .. object() .. " end"
			made = made + 1
			lines[#lines + 1] = "local o" .. made .. " = " .. lines[#lines]:match("(C%.new%d+)") .. "()"
		end,
		function()
			lines[#lines + 1] = "for _, one in ipairs({ " .. object() .. ", " .. object() .. " }) do local _ = " .. use("one") .. " end"
		end,
		function()
			if made > 0 then
				lines[#lines + 1] = "local _ = " .. use("o" .. random(made))
			end
		end,
		function()
			if made > 0 then
				lines[#lines + 1] = "o" .. random(made) .. "." .. pick({ 'a = "y"', "b = 3", "a = nil" })
			end
		end,
	}
	for _ = 1, 2 + random(4) do
		pick(pieces)()
	end
	if made > 0 and random(3) == 1 then
		lines[#lines + 1] = "--: extends(C, Shape)"
		lines[#lines + 1] = "shape(o" .. random(made) .. ")"
	end
	return table.concat(lines, "\n") .. "\nreturn 1"
end

local failures, accepted = 0, 0
for index = 0, count - 1 do
	local source = program(outside.random(seed + index))
	local outcome = run({ main = source })
	if outside.arguments[3] then
		outside.print(source .. "\n-- " .. (outcome.errors[1] and outcome.errors[1].message or "accepted") .. "\n")
	end
	local is_accepted, is_failure = require("annotated_lua.tests.random_program_outcome_counting")(outside, outcome, seed + index, source)
	accepted, failures = accepted + is_accepted, failures + is_failure
end
outside.print(("%d programs with classes, %d accepted, %d failures"):format(count, accepted, failures))
return failures == 0
