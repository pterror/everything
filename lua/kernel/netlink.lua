-- Netlink, the way in which Linux talks about networks, devices and much else, as the kernel's own descriptions say it (data/kernel/netlink, from
-- Documentation/netlink/specs of Linux 7.3): what can be asked, and the bytes of questions and answers. This only turns the one into the other, and touches
-- no kernel: linux/netlink.lua does.
--
--   netlink(text) -> a Family, or nil and why. text: a description
--   family.name; family.protocol: its number for a socket of its own, or -1 if it goes through the "generic" one; family.version
--   family.operations: by name: { name, doc, does, dumps, ntf, needs_right }. does, dumps: can be asked for one thing, or for all; notifies: the kernel says it by itself
--   family.groups: names of what can be listened to, with their numbers, or 0 where only the running kernel knows
--   family:ask(name, how, fields, number, kind) -> the bytes of a question, or nil and why. how: "one", "all", or "new" for what has to be made and mustn't be there
--     yet, which networks ask for in the message. number: comes back with each answer; kind: the number of the family that
--     the kernel gave it, for a generic one
--   family:answer(type, bytes, is_notice) -> the operation's name and Fields, or nil and why. type: of the message; bytes: behind the netlink header;
--     is_notice: nobody asked
--   netlink.fields_of(value), netlink.items_of(value) -> what is in Fields or Items, or nil for anything else
--   netlink.split(bytes) -> a list of { type, flags, number, body } , for all that came at once
--
-- Values: numbers, Strings, Fields and Items as in library_process/protocol.lua. A value with names, as the description has them, comes as its name, flags as Items of names, and
-- addresses as people write them. Numbers above 2^53 are Wholes. What the description doesn't know is left out, as newer kernels say more.
local bit = require("bit")
local values = require("library_process.protocol")
local yaml = require("kernel.yaml")
local hash = require("web.hash")

--: local Value = values.Value
--: local Fields = values.Fields
--: local Node = yaml.Node
--: Attribute = { name = String, number = Number, type = String, node = Node }
--: Attributes = { by_name = Map(String, Attribute), by_number = Map(Number, Attribute) }
--: Operation = { name = String, doc = String, does = Boolean, dumps = Boolean, notifies = Boolean, needs_right = Boolean, request = Number, reply = Number,
--:     set = String, header = String, takes = List(String), group = String }
--: Message = { message_type = Number, flags = Number, number = Number, body = String }
--: Family = { name = String, protocol = Number, version = Number, operations = Map(String, Operation), groups = Map(String, Number),
--:     by_reply = Map(Number, Operation), by_notice = Map(Number, Operation), by_request = Map(Number, Operation), sets = Map(String, Attributes), definitions = Map(String, Node), subs = Map(String, Node), is_generic = Boolean,
--:     ask = Method({ String, String, Map(String, Value), Number, Number }, { Optional(String), Optional(String) }),
--:     decode_message = Method({ Number, String, Boolean }, { Optional(String), OneOf(String, Fields) }) }

local M = {}

local HALF = 2 ^ 32
-- linux/netlink.h
local REQUEST, ACK, DUMP, CREATE = 0x1, 0x4, 0x300, 0x600
local SIZES = { u8 = 1, s8 = 1, u16 = 2, s16 = 2, u32 = 4, s32 = 4, u64 = 8, s64 = 8 }

local function word(node, key)
	--: is(node, Optional(Node)); is(key, String)
	--: returns(String)
	local own = node and node.fields[key]
	return own and own.text or ""
end
function M.fields_of(value)
	--: is(value, Value)
	--: returns(Optional(Map(String, Value)))
	if type(value) == "table" and value.discriminator == "fields" then return value.fields else return nil end
end
function M.items_of(value)
	--: is(value, Value)
	--: returns(Optional(List(Value)))
	if type(value) == "table" and value.discriminator == "items" then return value.items else return nil end
end
local fields_of, items_of = M.fields_of, M.items_of

local function number_in(node, key)
	--: is(node, Optional(Node)); is(key, String)
	--: returns(Optional(Number))
	return tonumber(word(node, key))
end

-- Numbers of up to 8 bytes, in this machine's order, which is little-endian for all that this runs on, or the network's.
local function pack(number, size, is_big)
	--: is(number, Number); is(size, Number); is(is_big, Boolean)
	--: returns(String)
	local bytes = {}
	if number < 0 then number = number + 2 ^ (8 * size) end
	for index = 1, size do
		bytes[is_big and size + 1 - index or index] = string.char(number % 256)
		number = math.floor(number / 256)
	end
	return table.concat(bytes)
end
local function unpack_(bytes, at, size, is_big, is_signed)
	--: is(bytes, String); is(at, Number); is(size, Number); is(is_big, Boolean); is(is_signed, Boolean)
	--: returns(Value)
	local high, low = 0, 0
	for index = 1, size do
		local from = is_big and index or size + 1 - index
		local byte = bytes:byte(at + from - 1) or 0
		high = (high * 256 + math.floor(low / 2 ^ 24)) % HALF
		low = low % 2 ^ 24 * 256 + byte
	end
	if is_signed and size < 8 and low >= 2 ^ (8 * size - 1) then return low - 2 ^ (8 * size) end
	if is_signed and size == 8 and high >= HALF / 2 then high = high - HALF end
	if high >= 2 ^ 21 or high < -2 ^ 21 then
		local whole = { discriminator = "whole", high_32_bits = high, low_32_bits = low }
		--: is(whole, values.Int64)
		return whole
	end
	return high * HALF + low
end

-- Addresses, as people write them ----------------------------------------------------------------------------------

-- Each byte in two digits, or as people write numbers, with something between them.
local function each_byte(bytes, is_hexadecimal, between)
	--: is(bytes, String); is(is_hexadecimal, Boolean); is(between, String)
	--: returns(String)
	local out = {}
	for index = 1, #bytes do
		local byte = bytes:byte(index) or 0
		out[index] = is_hexadecimal and ("%02x"):format(byte) or ("%d"):format(byte)
	end
	return table.concat(out, between)
end

local function shown(bytes, hint)
	--: is(bytes, String); is(hint, String)
	--: returns(String)
	if hint == "mac" then return each_byte(bytes, true, ":") end
	if (hint == "ipv4" or hint == "ipv4-or-v6") and #bytes == 4 then return each_byte(bytes, false, ".") end
	if (hint == "ipv6" or hint == "ipv4-or-v6") and #bytes == 16 then
		local groups = {}
		for at = 1, 16, 2 do groups[#groups + 1] = ("%x"):format((bytes:byte(at) or 0) * 256 + (bytes:byte(at + 1) or 0)) end
		-- The longest run of zeros is left out: RFC 5952, 4.2
		local best, from = 1, 0
		for at = 1, 8 do
			local count = 0
			while groups[at + count] == "0" do count = count + 1 end
			if count > best then best, from = count, at end
		end
		if from == 0 then return table.concat(groups, ":") end
		return table.concat(groups, ":", 1, from - 1) .. "::" .. table.concat(groups, ":", from + best)
	end
	if hint == "hex" or hint == "uuid" then return each_byte(bytes, true, "") end
	return bytes
end
local function hidden(text, hint)
	--: is(text, String); is(hint, String)
	--: returns(String)
	if hint == "mac" and text:find("^%x%x:") or hint == "hex" and text:find("^%x+$") and #text % 2 == 0 then
		return (hash.bytes_from_hex((text:gsub(":", ""))))
	elseif hint:find("^ipv4") and text:find("^%d+%.%d+%.%d+%.%d+$") then
		return (text:gsub("(%d+)%.?", function(one) return string.char((tonumber(one) or 0) % 256) end))
	elseif (hint == "ipv6" or hint == "ipv4-or-v6") and text:find(":", 1, true) then
		local before, behind = text:match("^(.-)::(.*)$")
		local function groups(part)
			--: is(part, String)
			--: returns(String)
			local out = {}
			for one in part:gmatch("%x+") do out[#out + 1] = pack(tonumber(one, 16) or 0, 2, true) end
			return table.concat(out)
		end
		if not before then return groups(text) end
		local first, last = groups(before), groups(behind or "")
		return first .. ("\0"):rep(math.max(16 - #first - #last, 0)) .. last
	end
	return text
end

-- Names of numbers -------------------------------------------------------------------------------------------------

local Family = {}
Family.__index = Family

-- by_number: of an enum or of flags, whose entries are bits.
local function entries_of(self, name)
	--: is(self, Family); is(name, String)
	--: returns(Map(Number, String), Map(String, Number), Boolean)
	local definition = self.definitions[name]
	local by_number, by_name = {}, {}
	--: is(by_number, Map(Number, String)); is(by_name, Map(String, Number))
	local next_ = number_in(definition, "value-start") or 0
	local entries = definition and definition.fields.entries
	for _, entry in ipairs(entries and entries.items or {}) do
		local own = entry.text ~= "" and entry.text or word(entry, "name")
		next_ = number_in(entry, "value") or next_
		by_number[next_], by_name[own] = own, next_
		next_ = next_ + 1
	end
	return by_number, by_name, word(definition, "type") == "flags"
end

local function named(self, node, value)
	--: is(self, Family); is(node, Node); is(value, Value)
	--: returns(Value)
	local enum = word(node, "enum")
	if enum == "" or type(value) ~= "number" then return value end
	local by_number, _, is_flags = entries_of(self, enum)
	if not is_flags and word(node, "enum-as-flags") ~= "true" then return by_number[value] ?? value end
	local items, rest = {}, value
	--: is(items, List(Value))
	for index = 0, 31 do
		if math.floor(value / 2 ^ index) % 2 == 1 and by_number[index] then
			items[#items + 1] = by_number[index]
			rest = rest - 2 ^ index
		end
	end
	if rest ~= 0 then items[#items + 1] = rest end
	local out = { discriminator = "items", items = items }
	--: is(out, values.Items)
	return out
end

local function numbered(self, node, value)
	--: is(self, Family); is(node, Node); is(value, Value)
	--: returns(Optional(Number))
	if type(value) == "number" then return value end
	if type(value) == "boolean" then return value and 1 or 0 end
	local enum = word(node, "enum")
	local _, by_name, is_flags = entries_of(self, enum)
	if type(value) == "string" then
		local own = by_name[value] or tonumber(value)
		return own and ((is_flags or word(node, "enum-as-flags") == "true") and by_name[value] and 2 ^ own or own)
	elseif value.discriminator == "whole" then return value.high_32_bits * HALF + value.low_32_bits
	elseif value.discriminator == "items" then
		local sum = 0
		for _, one in ipairs(value.items) do
			local own = type(one) == "string" and by_name[one] or nil
			if not own then return nil end
			sum = sum + 2 ^ own
		end
		return sum
	end
	return nil
end

-- Structs ----------------------------------------------------------------------------------------------------------

local function size_of(self, name)
	--: is(self, Family); is(name, String)
	--: returns(Number)
	local sum = 0
	local members = self.definitions[name] and self.definitions[name].fields.members
	for _, member in ipairs(members and members.items or {}) do
		local type_ = word(member, "type")
		sum = sum + (SIZES[type_] or number_in(member, "len") or word(member, "struct") ~= "" and size_of(self, word(member, "struct")) or 0)
	end
	return sum
end

local function read_struct(self, name, bytes)
	--: is(self, Family); is(name, String); is(bytes, String)
	--: returns(Fields)
	local fields, at = {}, 1
	--: is(fields, Map(String, Value))
	local members = self.definitions[name] and self.definitions[name].fields.members
	for _, member in ipairs(members and members.items or {}) do
		local type_, size = word(member, "type"), 0
		local whole = SIZES[type_]
		if whole then
			size = whole
			-- A kernel can know a shorter struct.
			if at + size - 1 <= #bytes then
				fields[word(member, "name")] = named(self, member, unpack_(bytes, at, size, word(member, "byte-order") == "big-endian", type_:find("^s") ~= nil))
			end
		else
			local inner = word(member, "struct")
			size = number_in(member, "len") or inner ~= "" and size_of(self, inner) or 0
			local own = bytes:sub(at, at + size - 1)
			if type_ ~= "pad" and #own == size and size > 0 then
				if inner ~= "" then fields[word(member, "name")] = read_struct(self, inner, own)
				else fields[word(member, "name")] = shown(type_ == "string" and own:match("^[^%z]*") or own, word(member, "display-hint")) end
			end
		end
		at = at + size
	end
	local out = { discriminator = "fields", fields = fields }
	--: is(out, Fields)
	return out
end

local function write_struct(self, name, fields)
	--: is(self, Family); is(name, String); is(fields, Map(String, Value))
	--: returns(String)
	local out = {}
	local members = self.definitions[name] and self.definitions[name].fields.members
	for _, member in ipairs(members and members.items or {}) do
		local type_, own = word(member, "type"), fields[word(member, "name")]
		local size, inner = SIZES[type_], word(member, "struct")
		if size then
			local number = own ~= nil and numbered(self, member, own) or 0
			out[#out + 1] = pack(number, size, word(member, "byte-order") == "big-endian")
		elseif inner ~= "" then
			out[#out + 1] = write_struct(self, inner, type(own) == "table" and own.discriminator == "fields" and own.fields or {})
		else
			local length = number_in(member, "len") or 0
			local bytes = type(own) == "string" and hidden(own, word(member, "display-hint")) or ""
			out[#out + 1] = bytes:sub(1, length) .. ("\0"):rep(math.max(length - #bytes, 0))
		end
	end
	return table.concat(out)
end

-- Attributes -------------------------------------------------------------------------------------------------------

local function attributes_in(bytes, visit)
	--: is(bytes, String); is(visit, Function({ Number, String }, {}))
	--: returns()
	local at = 1
	while at + 3 <= #bytes do
		local length = (bytes:byte(at) or 0) + (bytes:byte(at + 1) or 0) * 256
		-- The upper two bits say that it's nested, or in the network's order: linux/netlink.h, "nlattr".
		local number = (bytes:byte(at + 2) or 0) + bit.band(bytes:byte(at + 3) or 0, 0x3f) * 256
		if length < 4 or at + length - 1 > #bytes then return end
		visit(number, bytes:sub(at + 4, at + length - 1))
		at = at + math.ceil(length / 4) * 4
	end
end

local read_set
-- outer: what was read around it, where the kind of a sub-message is said.
local function read_value(self, node, type_, bytes, outer)
	--: is(self, Family); is(node, Node); is(type_, String); is(bytes, String); is(outer, List(Map(String, Value)))
	--: returns(Value)
	local size = SIZES[type_]
	if type_ == "uint" or type_ == "sint" then size = #bytes >= 8 and 8 or 4 end
	if size then return named(self, node, unpack_(bytes, 1, math.min(size, #bytes), word(node, "byte-order") == "big-endian", type_:find("^s") ~= nil)) end
	if type_ == "flag" then return true end
	if type_ == "string" then return bytes:match("^[^%z]*") or "" end
	if type_ == "bitfield32" then
		local out = { discriminator = "fields", fields = { value = unpack_(bytes, 1, 4, false, false), selector = unpack_(bytes, 5, 4, false, false) } }
		--: is(out, Fields)
		return out
	end
	if type_ == "nest" then return read_set(self, word(node, "nested-attributes"), bytes, outer) end
	if type_ == "indexed-array" or type_ == "nest-type-value" then
		local items = {}
		--: is(items, List(Value))
		attributes_in(bytes, function(_, own) items[#items + 1] = read_value(self, node, type_ == "nest-type-value" and "nest" or word(node, "sub-type"), own, outer) end)
		local out = { discriminator = "items", items = items }
		--: is(out, values.Items)
		return out
	end
	if type_ == "sub-message" then
		local selector, sub = word(node, "selector"), self.subs[word(node, "sub-message")]
		local kind = nil
		--: is(kind, Optional(Value))
		for index = #outer, 1, -1 do kind = kind ?? (outer[index] or {})[selector] end
		for _, format in ipairs(sub and sub.fields.formats and sub.fields.formats.items or {}) do
			if word(format, "value") == kind then
				local header = word(format, "fixed-header")
				local room = header ~= "" and size_of(self, header) or 0
				local set = word(format, "attribute-set")
				local out = header ~= "" and read_struct(self, header, bytes:sub(1, room)) or nil
				if set ~= "" then
					local own = read_set(self, set, bytes:sub(room + 1), outer)
					for name, one in pairs(out and out.fields or {}) do own.fields[name] = one end
					return own
				end
				return out ?? bytes
			end
		end
		return bytes
	end
	if word(node, "struct") ~= "" then return read_struct(self, word(node, "struct"), bytes) end
	size = SIZES[word(node, "sub-type")]
	if size and size > 0 then
		local items = {}
		--: is(items, List(Value))
		for at = 1, #bytes - size + 1, size do items[#items + 1] = named(self, node, unpack_(bytes, at, size, word(node, "byte-order") == "big-endian", word(node, "sub-type"):find("^s") ~= nil)) end
		local out = { discriminator = "items", items = items }
		--: is(out, values.Items)
		return out
	end
	return shown(bytes, word(node, "display-hint"))
end

function read_set(self, name, bytes, outer)
	--: is(self, Family); is(name, String); is(bytes, String); is(outer, List(Map(String, Value)))
	--: returns(Fields)
	local fields, lists, set = {}, {}, self.sets[name]
	--: is(fields, Map(String, Value)); is(lists, Map(String, values.Items))
	local around = {}
	--: is(around, List(Map(String, Value)))
	for index, one in ipairs(outer) do around[index] = one end
	around[#around + 1] = fields
	attributes_in(bytes, function(number, own)
		local attribute = set and set.by_number[number]
		if not attribute or attribute.type == "pad" or attribute.type == "unused" then return end
		local value = read_value(self, attribute.node, attribute.type, own, around)
		if word(attribute.node, "multi-attr") == "true" then
			local list = { discriminator = "items", items = {} }
			--: is(list, values.Items)
			list = lists[attribute.name] ?? list
			list.items[#list.items + 1] = value
			lists[attribute.name], fields[attribute.name] = list, list
		else
			fields[attribute.name] = value
		end
	end)
	local out = { discriminator = "fields", fields = fields }
	--: is(out, Fields)
	return out
end

local function attribute_bytes(number, bytes)
	--: is(number, Number); is(bytes, String)
	--: returns(String)
	return pack(4 + #bytes, 2, false) .. pack(number, 2, false) .. bytes .. ("\0"):rep(-#bytes % 4)
end

local write_set
local function write_value(self, node, type_, value, outer)
	--: is(self, Family); is(node, Node); is(type_, String); is(value, Value); is(outer, Map(String, Value))
	--: returns(Optional(String), Optional(String))
	local size = SIZES[type_]
	local name = word(node, "name")
	if type_ == "uint" or type_ == "sint" then
		local number = numbered(self, node, value)
		size = number and number >= HALF and 8 or 4
	end
	if size then
		local number = numbered(self, node, value)
		if not number then return nil, name .. ": a number or a name of the description expected" end
		return pack(number, size, word(node, "byte-order") == "big-endian")
	end
	if type_ == "flag" then return "" end
	if type_ == "string" then
		if type(value) ~= "string" then return nil, name .. ": a text expected" end
		return value .. "\0"
	end
	local fields, items = fields_of(value), items_of(value)
	if fields then
		if type_ == "bitfield32" then
			local bits, selector = fields.value, fields.selector
			if type(bits) ~= "number" or type(selector) ~= "number" then return nil, name .. ": value and selector expected" end
			return pack(bits, 4, false) .. pack(selector, 4, false)
		end
		if type_ == "nest" then return write_set(self, word(node, "nested-attributes"), fields, outer) end
		if type_ == "sub-message" then
			local kind, sub = outer[word(node, "selector")], self.subs[word(node, "sub-message")]
			for _, format in ipairs(sub and sub.fields.formats and sub.fields.formats.items or {}) do
				if word(format, "value") == kind then
					local header = word(format, "fixed-header")
					local rest, why = "", nil
					if word(format, "attribute-set") ~= "" then rest, why = write_set(self, word(format, "attribute-set"), fields, outer) end
					return rest and (header ~= "" and write_struct(self, header, fields) or "") .. rest, why
				end
			end
			return nil, name .. ": the description has no such kind"
		end
		if word(node, "struct") ~= "" then return write_struct(self, word(node, "struct"), fields) end
	end
	if type_ == "indexed-array" and items then
		local out = {}
		for index, one in ipairs(items) do
			local bytes, why = write_value(self, node, word(node, "sub-type"), one, outer)
			if not bytes then return nil, why end
			out[index] = attribute_bytes(index, bytes)
		end
		return table.concat(out)
	end
	if type_ == "binary" and type(value) == "string" then return hidden(value, word(node, "display-hint")) end
	return nil, name .. ": this can't be a " .. type_
end

-- What isn't an attribute is left to whoever asked, who may have it in the header.
function write_set(self, name, fields, outer)
	--: is(self, Family); is(name, String); is(fields, Map(String, Value)); is(outer, Map(String, Value))
	--: returns(Optional(String), Optional(String))
	local out, set = {}, self.sets[name]
	local names = {}
	for one in pairs(fields) do names[#names + 1] = one end
	table.sort(names)
	for _, one in ipairs(names) do
		local attribute, value = set and set.by_name[one], fields[one]
		if attribute and value ~= nil then
			local list = { value }
			--: is(list, List(Value))
			if word(attribute.node, "multi-attr") == "true" then list = items_of(value) ?? list end
			-- `false` for a flag is that it isn't there.
			if attribute.type == "flag" and value == false then list = {} end
			for _, own in ipairs(list) do
				local bytes, why = write_value(self, attribute.node, attribute.type, own, fields)
				if not bytes then return nil, why end
				out[#out + 1] = attribute_bytes(attribute.number, bytes)
			end
		end
	end
	return table.concat(out)
end

-- Messages ---------------------------------------------------------------------------------------------------------

function Family:ask(name, how, fields, number, kind)
	--: is(self, Family); is(name, String); is(how, String); is(fields, Map(String, Value)); is(number, Number); is(kind, Number)
	--: returns(Optional(String), Optional(String))
	local operation = self.operations[name]
	if not operation then return nil, self.name .. " has no " .. name end
	local dump = how == "all"
	if dump and not operation.dumps or not dump and not operation.does then
		return nil, name .. " can't be asked " .. (dump and "for all" or "for one")
	end
	for one in pairs(fields) do
		local struct = self.definitions[operation.header]
		local members = struct and struct.fields.members
		local is_known = self.sets[operation.set] ~= nil and (self.sets[operation.set] or { by_name = {} }).by_name[one] ~= nil
		for _, member in ipairs(members and members.items or {}) do is_known = is_known or word(member, "name") == one end
		if not is_known then return nil, name .. " has no field " .. one end
	end
	local attributes, why = write_set(self, operation.set, fields, fields)
	if not attributes then return nil, why end
	local header = operation.header ~= "" and write_struct(self, operation.header, fields) or ""
	local command = self.is_generic and pack(operation.request, 1, false) .. pack(self.version, 1, false) .. "\0\0" or ""
	local body = command .. header .. ("\0"):rep(-#header % 4) .. attributes
	return pack(16 + #body, 4, false) .. pack(self.is_generic and kind or operation.request, 2, false) .. pack(REQUEST + (dump and DUMP or ACK) + (how == "new" and CREATE or 0), 2, false)
		.. pack(number, 4, false) .. pack(0, 4, false) .. body
end

function Family:decode_message(type_, bytes, is_notice)
	--: is(self, Family); is(type_, Number); is(bytes, String); is(is_notice, Boolean)
	--: returns(Optional(String), OneOf(String, Fields))
	local command, from = type_, 1
	if self.is_generic then command, from = bytes:byte(1) or 0, 5 end
	-- A deletion is told like the wish for one, which has no answer.
	local operation = is_notice and self.by_notice[command] or self.by_reply[command] or is_notice and self.by_request[command] or nil
	if not operation then return nil, self.name .. " says something that its description doesn't have: " .. command end
	local size = operation.header ~= "" and size_of(self, operation.header) or 0
	local fields = operation.header ~= "" and read_struct(self, operation.header, bytes:sub(from, from + size - 1)) or nil
	local own = read_set(self, operation.set, bytes:sub(from + math.ceil(size / 4) * 4), {})
	for name, value in pairs(fields and fields.fields or {}) do
		if own.fields[name] == nil then own.fields[name] = value end
	end
	return operation.name, own
end

function M.split(bytes)
	--: is(bytes, String)
	--: returns(List(Message))
	local out, at = {}, 1
	--: is(out, List(Message))
	while at + 15 <= #bytes do
		local function whole(from, size)
			--: is(from, Number); is(size, Number)
			--: returns(Number)
			local value = 0
			for index = size, 1, -1 do value = value * 256 + (bytes:byte(at + from + index - 1) or 0) end
			return value
		end
		local length = whole(0, 4)
		if length < 16 or at + length - 1 > #bytes then break end
		out[#out + 1] = { message_type = whole(4, 2), flags = whole(6, 2), number = whole(8, 4), body = bytes:sub(at + 16, at + length - 1) }
		at = at + math.ceil(length / 4) * 4
	end
	return out
end

local function read_sets(self, list)
	--: is(self, Family); is(list, List(Node))
	--: returns()
	-- Those that are part of another one take their numbers from there.
	for _, pass in ipairs({ false, true }) do
		for _, node in ipairs(list) do
			local parent = self.sets[word(node, "subset-of")]
			if (word(node, "subset-of") ~= "") == pass then
				local set, next_ = { by_name = {}, by_number = {} }, 1
				--: is(set, Attributes)
				for _, one in ipairs(node.fields.attributes and node.fields.attributes.items or {}) do
					local name = word(one, "name")
					local whole = parent and parent.by_name[name]
					local number = whole and whole.number or number_in(one, "value") or next_
					-- What it says itself goes before what the whole one says.
					local own = one
					if whole then
						local both = { text = "", items = {}, fields = {}, order = {} }
						--: is(both, Node)
						own = both
						for key, value in pairs(whole.node.fields) do own.fields[key] = value end
						for key, value in pairs(one.fields) do own.fields[key] = value end
					end
					local attribute = { name = name, number = number, type = word(own, "type"), node = own }
					--: is(attribute, Attribute)
					set.by_name[name], set.by_number[number] = attribute, attribute
					next_ = number + 1
				end
				self.sets[word(node, "name")] = set
			end
		end
	end
end

local function read_operations(self, node)
	--: is(self, Family); is(node, Node)
	--: returns()
	local request, reply = 1, 1
	local is_directional = word(node, "enum-model") == "directional"
	for _, one in ipairs(node.fields.list and node.fields.list.items or {}) do
		local does, dumps, notify, event = one.fields["do"], one.fields.dump, word(one, "notify"), one.fields.event
		local shape = does or dumps
		local is_reply = true
		if not is_directional then
			request = number_in(one, "value") or request
			reply = request
		elseif notify ~= "" or event then
			reply = number_in(one, "value") or reply
		else
			request = number_in(shape and shape.fields.request, "value") or request
			reply = number_in(shape and shape.fields.reply, "value") or reply
			is_reply = shape ~= nil and shape.fields.reply ~= nil
		end
		local takes = {}
		local attributes = shape and shape.fields.request and shape.fields.request.fields.attributes
		for _, name in ipairs(attributes and attributes.items or {}) do takes[#takes + 1] = name.text end
		local flags = one.fields.flags
		local needs_right = false
		for _, flag in ipairs(flags and flags.items or {}) do needs_right = needs_right or flag.text:find("admin", 1, true) ~= nil end
		local operation = { name = word(one, "name"), doc = word(one, "doc"), does = does ~= nil, dumps = dumps ~= nil, notifies = notify ~= "" or event ~= nil or word(one, "mcgrp") ~= "",
			needs_right = needs_right, request = request, reply = reply, set = word(one, "attribute-set"), header = one.fields["fixed-header"] and word(one, "fixed-header") or word(node, "fixed-header"),
			takes = takes, group = word(one, "mcgrp") }
		--: is(operation, Operation)
		self.operations[operation.name] = operation
		if notify ~= "" or event then self.by_notice[reply] = operation elseif not self.by_request[request] then self.by_request[request] = operation end
		if is_reply and (not self.by_reply[reply] or does or dumps) then self.by_reply[reply] = operation end
		if not is_directional then request = request + 1
		elseif notify ~= "" or event then reply = reply + 1
		else request, reply = request + 1, reply + (is_reply and 1 or 0) end
	end
	-- What the kernel says by itself about something looks like the answer to a question for it.
	for _, one in ipairs(node.fields.list and node.fields.list.items or {}) do
		local like, own = self.operations[word(one, "notify")], self.operations[word(one, "name")]
		if like and own then
			if own.set == "" then own.set = like.set end
			if own.header == "" then own.header = like.header end
		end
	end
end

function M.netlink(text)
	--: is(text, String)
	--: returns(Optional(Family), Optional(String))
	local node, why = yaml(text)
	if not node then return nil, why end
	local protocol = word(node, "protocol")
	local self = setmetatable({ name = word(node, "name"), protocol = number_in(node, "protonum") or -1, version = number_in(node, "version") or 1, operations = {}, groups = {},
		by_reply = {}, by_notice = {}, by_request = {}, sets = {}, definitions = {}, subs = {}, is_generic = protocol ~= "netlink-raw" }, Family)
	--: is(self, Family)
	for _, one in ipairs(node.fields.definitions and node.fields.definitions.items or {}) do self.definitions[word(one, "name")] = one end
	for _, one in ipairs(node.fields["sub-messages"] and node.fields["sub-messages"].items or {}) do self.subs[word(one, "name")] = one end
	read_sets(self, node.fields["attribute-sets"] and node.fields["attribute-sets"].items or {})
	if node.fields.operations then read_operations(self, node.fields.operations) end
	local groups = node.fields["mcast-groups"] and node.fields["mcast-groups"].fields.list
	for _, one in ipairs(groups and groups.items or {}) do self.groups[word(one, "name")] = number_in(one, "value") or 0 end
	return self
end

return M
