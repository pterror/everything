-- The part of XML that descriptions of D-Bus use, with its comments, as those often hold all the documentation there is.
--
--   xml.read(text) -> the root Element, or nil and why. Nothing outside of the text is ever read: a DOCTYPE is passed over, and
--     only the entities that XML itself has are known
-- An Element: name, attributes, children, text (its own, without that of its children), comment: the one directly before it.
local utf8 = require("unicode.utf8")

local M = {}

--: Element = { name = String, attributes = Map(String, String), children = List(Element), text = String, comment = String }

local ENTITIES = { lt = "<", gt = ">", amp = "&", quot = '"', apos = "'" }
--: is(ENTITIES, Map(String, String))
local DEEPEST = 200

function M.plain(text)
	--: is(text, String)
	--: returns(String)
	return (text:gsub("&(#?x?)(%w+);", function(kind, name)
		if kind == "" then return ENTITIES[name] or "&" .. name .. ";" end
		local code = tonumber(name, kind == "#x" and 16 or 10)
		return code and code > 0 and code <= 0x10FFFF and utf8.encode_code_point(code) or "?"
	end))
end

local function element(name)
	--: is(name, String)
	--: returns(Element)
	local attributes, children = {}, {}
	--: is(attributes, Map(String, String))
	--: is(children, List(Element))
	return { name = name, attributes = attributes, children = children, text = "", comment = "" }
end

local function read(text)
	--: is(text, String)
	--: returns(Element)
	local top = element("")
	local stack = { top }
	--: is(stack, List(Element))
	local at, comment = 1, ""
	while true do
		local inside = stack[#stack] or top
		local open = text:find("<", at, true)
		local between = text:sub(at, (open or #text + 1) - 1)
		if between:find("%S") then
			inside.text = inside.text .. M.plain(between)
			comment = ""
		end
		if not open then break end
		local function past(ending, what)
			--: is(ending, String)
			--: is(what, String)
			--: returns(Number)
			local _, stop = text:find(ending, open, true)
			if not stop then error(what .. " has no end", 0) end
			return stop + 1
		end
		if text:sub(open, open + 3) == "<!--" then
			at = past("-->", "a comment")
			comment = text:sub(open + 4, at - 4)
		elseif text:sub(open, open + 8) == "<![CDATA[" then
			at = past("]]>", "a text")
			inside.text = inside.text .. text:sub(open + 9, at - 4)
		elseif text:sub(open, open + 1) == "<?" then
			at = past("?>", "an instruction")
		elseif text:sub(open, open + 1) == "<!" then
			local bracket, stop = text:find("[", open, true), past(">", "a declaration")
			at = bracket and bracket < stop and past("]>", "a declaration") or stop
		elseif text:sub(open, open + 1) == "</" then
			local name, after = text:match("^</([^%s>]+)%s*>()", open)
			if #stack == 1 or name ~= inside.name or type(after) ~= "number" then error("</" .. tostring(name) .. "> ends nothing", 0) end
			stack[#stack] = nil
			at, comment = after, ""
		else
			local name, after = text:match("^<([^%s/>]+)()", open)
			if type(name) ~= "string" or type(after) ~= "number" then error("a < that begins nothing", 0) end
			local new = element(name)
			new.comment, comment = comment, ""
			while true do
				local key, quote, value_at = text:match("^%s*([^%s=/>]+)%s*=%s*([\"'])()", after)
				if type(key) ~= "string" or type(quote) ~= "string" or type(value_at) ~= "number" then break end
				local stop = text:find(quote, value_at, true)
				if not stop then error("the value of " .. key .. " has no end", 0) end
				new.attributes[key] = M.plain(text:sub(value_at, stop - 1))
				after = stop + 1
			end
			local slash, last = text:match("^%s*(/?)>()", after)
			if type(last) ~= "number" then error("<" .. name .. "> has no end", 0) end
			inside.children[#inside.children + 1] = new
			if slash == "" then
				if #stack > DEEPEST then error("too many elements in each other", 0) end
				stack[#stack + 1] = new
			end
			at = last
		end
	end
	if #stack > 1 then error("<" .. (stack[#stack] or top).name .. "> has no end", 0) end
	local root = top.children[1]
	if not root or #top.children > 1 then error("not one element", 0) end
	return root
end

function M.read(text)
	--: is(text, String)
	local worked, value_or_why = pcall(function() return read(text) end)
	if not worked then return nil, value_or_why end
	return value_or_why, nil
end

return M
