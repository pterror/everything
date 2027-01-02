-- Decides how each function is called, based on C's declarations and on claims: a plan (call_plan.lua), and the type for
-- checked Lua. If a claim is missing, the function can't be called. docs/c.md, "What the
-- rules assume", has the model that every rule here must follow, and the meaning of every claim.
--
-- derive(input) -> a Derived. input:
--   header: from declarations.lua. claims: from all sources, as read by claims.lua
--   version: of the available library, in the form of claims, such as "harfbuzz 15.2.0", or "" if unknown. Claims with the source
--     seen_in_code only apply to their version
--   names: the requested names: functions ("open", or "open.O_CREAT" for a case), constants, "struct x" or a typedef of a
--     struct, for its constructor, and "Bytes" and the other memories of numbers
-- derived.missing: the missing facts of each function that can't be called
-- derived.texts, signatures: types in the notation of docs/types.md
-- derived.strange: claims about types that the header doesn't have, or with an unknown word
--
-- Invariant: an additional claim may only allow more if a rule understands it, and removing claims never allows more. So rules
-- must request each answer, and a claim about a function that no rule requested is an error (Deriver:check_used).
local bit = require("bit")
local claims = require("bind.claims")
local declarations = require("bind.declarations")
local expressions = require("bind.expressions")
local fields = require("bind.fields")
local passing = require("bind.struct_calling_convention")
local make = require("bind.call_plan")

--: local Header = declarations.Header
--: local Type = expressions.Type
--: local Param_ = expressions.Param
--: local Record = expressions.Record
--: local Claim = claims.Claim
--: local Argument = claims.Argument
--: local Param = make.Param
--: local Slot = make.Slot
--: local RememberedCall = make.RememberedCall
--: local Result = make.Result
--: local Field = make.Field
--: local Failure = make.Failure
--: local Callback = make.Callback
--: local Call = make.Call
--: local Layout = make.Layout
--: local Kind = make.Kind
--: local Id = make.Id
--: local Place = make.Place
--: local Ask = make.Ask
--: local Order = make.Order
--: local Check = make.Check
--: local Library = make.Library
--: local Field_ = fields.Field
--: local Said = fields.Said
--: Fact = { word = String, question = String, subject = String, rest = List(Argument), claim = Claim, tier = Number }
--   subject: "p1" for the first parameter in C, "p1.x" for the parameter x of a callback or the field x of a struct,
--     "result", or "". The names in rest have the same form. tier: 1 for a claim about this function, 2 for one about the
--     function that it's a case of, 3 for one about a type
--: Missing = { name = String, question = String, answers = String, subject = String, from = Number, to = Number,
--:     claims = List(Claim), is_old = Boolean }
--   question: what is unknown. answers: claims that would answer it. from, to: tokens of the header, or 0
--   claims: contradictory ones, or ones that no rule understands. is_old: they are for another version
--: Derived = { library = Library, missing = List(Missing), constants = Map(String, Number), strings = Map(String, String),
--:     texts = Map(String, String), signatures = Map(String, String), strange = List(Claim), fields = Function({}, { List(String) }) }
--   fields: the names of all readable fields of objects. texts: the declarations of all types that are used. signatures: the type of each function
--: Word = { question = String, shape = String }
--: Shape = { layout = Layout, trouble = String, inside = List(Inside), released_unmeasured_fields = List(ReleasedField), record = Record, is_open = Boolean }
--   The analysis of a struct. trouble: why it can't be used at all, or "". is_open: it ends in an array of unspecified length
--: ReleasedField = { unmeasured_field_path = String, unmeasured_field_release = Fact }
--   A field of unknown length, which Lua therefore can't read, into which C writes the address of memory that the caller owns
--: CallToRemember = { claim_about_calls = Claim, object_argument_index = Number, function_name_in_claim = String }
--   A claim that needs to know whether a function was called for an id or object. object_argument_index: of the claim's argument that
--     names the id or object
--: local Level = fields.Level
--   A field, relative to one of the structs that contain it: the key of claims about that struct, and the path in it
--: Inside = { path = String, memory = String, is_handle = Boolean, is_free = Boolean, type_level_release = Optional(Fact) }
--   An address in it that C dereferences, or a handle. memory: the layout that it points to.
--     is_free: no function keeps it. type_level_release: the claim is_released_by about the field itself, which is for all functions
--: Input = { header = Header, claims = List(Claim), version = String, names = List(String), platform = String }

local resolve = expressions.resolve

local EXACT = 2 ^ 53 - 1
-- The largest finite values by size in bytes.
local LARGEST = { [4] = (2 - 2 ^ -23) * 2 ^ 127, [8] = (2 - 2 ^ -52) * 2 ^ 1023 }

-- The keeper of a callback that C never stops calling.
local FOREVER = -1

local NO_ARGUMENT = { kind = "", text = "", number = 0 }
--: is(NO_ARGUMENT, Argument)
local NO_FACT = { word = "", question = "", subject = "", rest = {}, claim = { name = "", arguments = {}, file = "", evidence = {}, subject = "", params = {}, from = 0, to = 0 }, tier = 0 }
--: is(NO_FACT, Fact)

-- Each word: the question that it answers, and the types of its arguments. Different answers to the same question
-- contradict each other. s: the parameter, result, field or type that it's about. p: another parameter. v: a constant. f: a function of
-- the header, or a field of an object, which also counts as a function. e: a field of an object. k: a name for a kind that has no type in C. t: a type. c: a constant or a call. a: anything. A "*"
-- after it: any number of them
local WORDS = {}
--: is(WORDS, Map(String, Word))
for word, question, shape in ([[
	is_string:what:s is_length_of:what:ps is_size_of:what:ps is_count_of:what:psv are_below:each:sp are_together_between:sum:svvp* has_length_times:what:sppv has_length:what:sv is_one:what:s is_length_at:what:ps is_size_at:what:ps
	is_string_at:what:s is_field_of:part:se is_null_before:before:s releases_at:keeps:s is_never_for:only:sfv*
	has_length_from_both:what:sffp is_data_for:what:sp has_size_at:what:sa is_list_of_strings:what:s has_length_from:what:sfpp* is_place_in:what:sp moves_pointer_forward:advances:s
	is_handle:handle:sk points_to:target:st is_plain:target:s is_same:same:sp
	keeps_nothing:keeps:s is_kept_by:keeps:sp releases:keeps:s is_kept_forever:keeps:s releases_on_success:keeps:s
	is_kept_in:keeps:spkp* empties_place:empties:skp*
	is_not_captured:captured:s takes_reference:refers:s
	only_reads:direction:s only_writes:direction:s reads_and_writes:direction:s may_be_null:null:s never_null:null:s
	is_between:number:svv takes_any:number:s is_one_of:values:sv* is_flags:flags:sv* is_boolean:boolean:s
	is_case:case:sv* has_type:type:st needs_no_more:more: tells_version:version:st is_always_same:always:s
	is_released_by:lives:sf points_into:lives:sp is_valid_until:lives:sa* is_static:lives:s is_valid_during:during:sp
	is_failure:failure:c never_fails:failure: is_failure_below:failure:v is_failure_if:failure:f has_reason:reason:f
	is_zero_on_success:zero:s sets_errno:errno: is_written_on_failure:both:s
	writes_to:leads:s never_writes_to:leads:s is_new:new:s is_new_or_kept_by:new:sp may_change:change:s may_be_used_during:use:s
	is_called_through:through:sp is_called_during:called:s is_called_until:called:sp is_called_forever:called:s is_called_on_other_threads:caller:s is_called_on_same_thread:caller:s
	gives_error_number:failure: is_never:never:sv*
	is_answer_after_error:answer:sv takes_any_answer:answers:s answers_between:answers:svv is_followed_by:followed:skf
	takes_any_order:order:s needs_order:order:s is_always_ready:ready:s is_ready_after:ready:sf
	needs_no_start:start: is_started_by:start:f
	is_id:id:s is_checked_by:checked:sf is_only_for:only:sfv* is_only_through:only:sffv is_never_after:after:sf is_unfinished_until:unfinished:sfp is_finished:finished:s is_true:truth:s is_false:truth:s is_unit:unit:sv are_apart_in_turn:turn:sv is_below:below:sfp belongs_to:belongs:sfp is_another:another:sp
	is_at_most:most:spv* are_apart:apart:spv is_finite:number:s is_bits:number:s is_only_handed_back:handed:s starts_as:starts:sf
	writes_output_through:output:sfpt is_set_by_library:set:s starts_threads:threads:sv is_sealed:sealed:s is_from:origin:sf changes_limits:limits:
	]]):gmatch("([%w_]+):(%w+):([%l*]*)") do
	WORDS[word] = { question = question or "", shape = shape or "" }
end

-- Claims that can be written but aren't supported yet. A function with one of them can't be called.
local UNBUILT = {
	releases_on_success = "releasing something only in some cases",
	is_failure_if = "calling a function to find out whether something failed",
	has_reason = "calling a function for the reason of a failure",
	may_change = "changing what C keeps", may_be_used_during = "using something that a running call uses",
	is_ready_after = "an object that another function has to prepare", changes_limits = "changing what is safe for other functions" }

-- The kinds of parameters or results that a claim can be about, and the kinds of its second argument:
--   N a number that goes in, or comes back   O an object   M memory   T a text   P an address of numbers
--   H an address of objects, or of a text   F a field of an object that is passed
--   C a callback   D the data pointer of a callback   A an address inside of a struct, or that a callback receives
-- For is_length_of and similar words, `other` is the length, although it's the first argument. is_one applies to any object.
-- Without this check, a claim about something else would be ignored without notice.
--: Fit = { about = String, other = String }
local FITS = {}
--: is(FITS, Map(String, Fit))
for word, about, other in ([[
	is_string_at:H: is_place_in:H:TM moves_pointer_forward:T: is_written_on_failure:H: is_field_of:OF: is_null_before:H: releases_at:O: is_never_for:IONA:
	is_string:TA: is_length_of:MTAH:N is_size_of:MTA:N is_count_of:A:N has_length_times:A:N are_below:MA:NA are_together_between:M:MA is_length_at:MTH:P is_size_at:MT:P has_length:MPHA: has_length_from:MA: has_length_from_both:M: is_one:MPHOA:
	is_sealed:M: is_from:M: is_list_of_strings:M: is_never:NMPA:
	is_data_for:DA:COD has_size_at:MA: is_handle:OHA: points_to:MA: is_plain:MAH: is_same:OMT:OMT
	keeps_nothing:OMTPHANF: is_not_captured:OMTPHAF: is_kept_by:OMTA:OIH is_kept_in:TM:O empties_place:O: is_kept_forever:M: releases:O: takes_reference:O:
	only_reads:OMTPHAF: only_writes:OMPHAF: reads_and_writes:OMPHAF: may_be_null:OMTPHCDAIF: never_null:OMTPHCDAI:
	is_between:NMPA: takes_any:NMTPA: is_one_of:NMPA: is_flags:NMPA: is_boolean:NMPA:
	is_released_by:OHAMT: points_into:OMTH:OMT is_valid_until:OMTH: is_static:OMTHA: is_valid_during:OA:C is_called_during:C: is_called_forever:C: is_called_on_other_threads:C: is_called_on_same_thread:C:
	is_checked_by:IVMNA: is_only_for:IONA: is_below:N:IOA belongs_to:IA:I is_another:IA:IA is_only_through:I: is_never_after:IO: is_unfinished_until:O:I is_finished:O: is_true:N: is_false:N: is_unit:V: are_apart:VA:VA are_apart_in_turn:MA: is_at_most:NAF:NA is_finite:NMPA:
	writes_output_through:A: is_bits:NA: is_only_handed_back:DAC: starts_threads:NA:
	is_zero_on_success:N: writes_to:O: never_writes_to:O: is_new:OHMT: is_new_or_kept_by:O:O is_called_until:C:OI
	is_called_through:C:O
	is_answer_after_error:C: takes_any_answer:C: answers_between:C: takes_any_order:O: needs_order:O: is_always_ready:O:
	is_always_same:O: tells_version:T:
	]]):gmatch("([%w_]+):(%u*):(%u*)") do
	FITS[word] = { about = about or "", other = other or "" }
end

-- Functions that don't return exactly once, in the thread that called them, or that can cause code to run at any time. Headers
-- don't show that. docs/c.md, "What a C type doesn't ask"
local UNUSUAL = {}
for name in ([[vfork setjmp _setjmp sigsetjmp __sigsetjmp longjmp _longjmp siglongjmp clone pthread_exit signal sigaction
	bsd_signal sigset getcontext setcontext makecontext swapcontext timer_create thrd_exit]]):gmatch("%S+") do
	UNUSUAL[name] = true
end

-- The questions that become checks before a call, see Deriver:asks.
local ASKED = { only = true, below = true, belongs = true, another = true, most = true, checked = true, apart = true, after = true, truth = true,
	unit = true }
--: is(ASKED, Map(String, Boolean))

local ELEMENTS = { int8_t = "Bytes", uint8_t = "Bytes", int16_t = "Int16s", uint16_t = "UInt16s", int32_t = "Int32s",
	uint32_t = "UInt32s", int64_t = "Int64s", uint64_t = "UInt64s", float = "Floats", double = "Doubles" }
local PLAIN = {}
for _, name in pairs(ELEMENTS) do
	PLAIN[name] = true
end

local Deriver = {}
Deriver.__index = Deriver

-- Claims -------------------------------------------------------------------------------------------------------------

-- Whether a claim applies to the version in use.
local function holds(claim, version)
	--: is(claim, Claim); is(version, String)
	--: returns(Boolean)
	local source_concluded_for_every_kernel, was_seen_in_other_code = nil, false
	--: is(source_concluded_for_every_kernel, Optional(String))
	for _, evidence in ipairs(claim.evidence) do
		if evidence.how == "from" or evidence.how == "documented"
			or evidence.how == "seen_in_code" and evidence.source .. " " .. evidence.version == version then
			return true
		elseif evidence.how == "concluded_for_every_kernel" then
			source_concluded_for_every_kernel = evidence.source
		end
	end
	-- A conclusion for every kernel says nothing about other code that the claim was seen in, such as musl's.
	for _, evidence in ipairs(claim.evidence) do
		was_seen_in_other_code = was_seen_in_other_code or evidence.how == "seen_in_code" and evidence.source ~= source_concluded_for_every_kernel
	end
	return source_concluded_for_every_kernel ~= nil and not was_seen_in_other_code
end

-- The index of the parameter that a name in a claim refers to, and the rest of the name.
local function split(text, params)
	--: is(text, String); is(params, List(String))
	--: returns(Number, String)
	local first, rest = text:match("^([^.]+)(.*)$")
	for index, name in ipairs(params) do
		if name == first then
			return index, rest or ""
		end
	end
	return 0, rest or ""
end

local function key_of(fact)
	--: is(fact, Fact)
	--: returns(String)
	local texts = { fact.word }
	for _, argument in ipairs(fact.rest) do
		texts[#texts + 1] = argument.text
	end
	return table.concat(texts, " ")
end

local function index_of(facts, fact)
	--: is(facts, List(Fact)); is(fact, Fact)
	--: returns(Number)
	for index, one in ipairs(facts) do
		if one == fact then
			return index
		end
	end
	return #facts + 1
end

local function overrules(fact, other)
	--: is(fact, Fact); is(other, Fact)
	--: returns(Boolean)
	for _, evidence in ipairs(fact.claim.evidence) do
		if evidence.how == "overrules" then
			for _, theirs in ipairs(other.claim.evidence) do
				if theirs.source == evidence.source then
					return true
				end
			end
		end
	end
	return false
end

function Deriver:miss(name, question, answers, subject, from, to, list)
	--: is(name, String); is(question, String); is(answers, String); is(subject, String); is(from, Number)
	--: is(to, Number); is(list, List(Claim))
	--: returns()
	local missing = { name = name, question = question, answers = answers, subject = subject, from = from, to = to,
		claims = list, is_old = false }
	--: is(missing, Missing)
	self.missing[#self.missing + 1] = missing
end

-- The name of a subject for messages.
function Deriver:show(subject)
	--: is(subject, String)
	--: returns(String)
	local index, rest = subject:match("^p(%d+)(.*)$")
	local number = index and tonumber(index) or 0
	return number > 0 and (self.labels[number] or "") .. (rest or "") or subject
end

-- Records a missing fact about the current function. `it` in `answers` stands for the subject.
function Deriver:lack(question, answers, subject, list)
	--: is(question, String); is(answers, String); is(subject, String); is(list, Optional(List(Claim)))
	--: returns()
	local index = subject:match("^p(%d+)")
	local param = self.params[index and tonumber(index) or 0]
	local from, to = param and param.from or self.from, param and param.to or self.to
	local label = self:show(subject)
	self.is_whole = false
	self:miss(self.name, question, (answers:gsub("%f[%a]it%f[%A]", (label:gsub("%%", "%%%%")))), label, from, to, list or {})
end

function Deriver:unsupported(what, subject)
	--: is(what, String); is(subject, String)
	--: returns()
	self:lack(what, "", subject, nil)
end

-- Follows a path from a type: through pointers, to the parameters of a callback by name,
-- and to the fields of structs. nil if it doesn't exist.
local function follow(type, path)
	--: is(type, Type); is(path, String)
	--: returns(Optional(Type))
	local one = type
	--: is(one, Optional(Type))
	for part in path:gmatch("[^.]+") do
		local now = one and resolve(one)
		if now and now.kind == "pointer" then
			local to = now.to
			now = to and resolve(to)
		end
		one = nil
		if now and now.kind == "function" then
			for index, param in ipairs(now.params or {}) do
				if (param.name or tostring(index)) == part then
					one = param.type
				end
			end
		elseif now and now.kind == "record" then
			local waiting = {}
			--: is(waiting, List(Record))
			waiting[1] = now.record
			while #waiting > 0 do
				local record = table.remove(waiting)
				for _, field in ipairs(record and record.fields or {}) do
					local inner = resolve(field.type)
					if field.name == part then
						one = field.type
					elseif not field.name and inner.kind == "record" and inner.record then
						waiting[#waiting + 1] = inner.record
					end
				end
			end
		elseif now and now.kind == "array" and (tonumber(part) or math.huge) < (now.count or 0) then
			-- An element of an array.
			one = now.to
		end
	end
	return one
end

-- What is wrong with the arguments of a claim, or nil. place(text): the same for the name of a parameter
function Deriver:wrong_with(claim, place)
	--: is(claim, Claim); is(place, Function({ String }, { Optional(String) }))
	--: returns(Optional(String))
	local word = WORDS[claim.name]
	if not word then
		return "there's no claim with this name"
	end
	local at, last = 0, ""
	for one, many in word.shape:gmatch("(%l)(%*?)") do
		at = at + 1
		last = many == "*" and one or ""
	end
	local fixed = last ~= "" and at - 1 or at
	if #claim.arguments < fixed or last == "" and #claim.arguments > at then
		return "it takes " .. at .. (last ~= "" and " or more" or "") .. " arguments"
	end
	for index, argument in ipairs(claim.arguments) do
		local want = index > fixed and last or word.shape:sub(index, index)
		local text = argument.text
		if want == "s" or want == "p" then
			local why = argument.kind ~= "name" and text .. " isn't a name" or place(text)
			if why then
				return why
			end
		elseif want == "e" and not self:field(text, true) then
			return "there's no field " .. text .. " in an object"
		elseif want == "f" and claim.subject == "" and text:find(".", 1, true) then
			local own = (claim.arguments[1] or NO_ARGUMENT).text
			local why = own:match("^[^.]+") ~= text:match("^[^.]+") and text .. " isn't in the same struct as " .. own or place(text)
			if why then
				return why
			end
		elseif want == "f" and not self.header.functions[text] and not self:field(text, false)
			or want == "c" and argument.kind == "call" and not self.header.functions[text] then
			return "the header has no function " .. text
		elseif (want == "v" or want == "c") and argument.kind == "name" and text ~= "NULL"
			and not self.header:constant(text) then
			return "the header has no constant " .. text
		elseif want == "t" and claim.name ~= "tells_version" and not self.header:named_type(text)
			and not self.header:type("struct " .. text) then
			return "the header has no type " .. text
		end
	end
	return nil
end

-- The claims of a function as Facts. tier: see Fact. params: of the function in C. is_old: those for other versions,
-- without the invalid ones
function Deriver:facts_of(name, params, is_open, tier, is_old)
	--: is(name, String); is(params, List(Param_)); is(is_open, Boolean); is(tier, Number); is(is_old, Boolean)
	--: returns(List(Fact))
	local facts = {}
	--: is(facts, List(Fact))
	for _, claim in ipairs((is_old and self.old_by_subject or self.by_subject)[name] or {}) do
		local word = WORDS[claim.name]
		local wrong
		--: is(wrong, Optional(String))
		if #claim.params ~= #params and not (is_open and #claim.params > #params) then
			wrong = "the function has a different number of parameters"
		else
			wrong = self:wrong_with(claim, function(text)
				local index, rest = split(text, claim.params)
				local param = params[index]
				if index == 0 then
					return text ~= "result" and "there's no parameter " .. text or nil
				elseif param and rest ~= "" and not follow(param.type, rest) then
					return "there's nothing called " .. text
				end
				return nil
			end)
		end
		if wrong or not word then
			if not is_old then
				self:lack("the claim " .. claims.serialize(claim) .. " isn't understood: " .. (wrong or ""), "", "", { claim })
			end
			continue
		elseif UNBUILT[claim.name] and not is_old then
			self:lack((UNBUILT[claim.name] or "") .. " isn't supported, but " .. claims.serialize(claim) .. " needs it", "", "", { claim })
		end
		local rest, subject = {}, ""
		--: is(rest, List(Argument))
		for index, argument in ipairs(claim.arguments) do
			local text = argument.text
			-- The last letter can apply to several arguments.
			local letters = word.shape:gsub("%*", "")
			local kind = letters:sub(math.min(index, #letters), -1):sub(1, 1)
			if kind == "s" or kind == "p" then
				local at, more = split(text, claim.params)
				text = at > 0 and "p" .. at .. more or text
			end
			if kind == "s" then
				subject = text
			else
				rest[#rest + 1] = { kind = argument.kind, text = text, number = argument.number }
			end
		end
		facts[#facts + 1] = { word = claim.name, question = word.question, subject = subject, rest = rest, claim = claim,
			tier = tier }
	end
	return facts
end

-- Whether another fact about the same question overrules this one, regardless of their order.
local function is_overruled(facts, fact)
	--: is(facts, List(Fact)); is(fact, Fact)
	--: returns(Boolean)
	for _, one in ipairs(facts) do if one.question == fact.question and one.subject == fact.subject and overrules(one, fact) then return true end end
	return false
end

-- The fact that answers a question, or nil. Contradictions, also with facts for other versions, are
-- passed to `report`. mark: called with each claim that was used
local function choose(facts, old, subject, question, mark, report)
	--: is(facts, List(Fact)); is(old, List(Fact)); is(subject, String); is(question, String)
	--: is(mark, Function({ Claim }, {})); is(report, Function({ Fact, Fact }, {}))
	--: returns(Optional(Fact))
	local found
	--: is(found, Optional(Fact))
	for _, fact in ipairs(facts) do
		if fact.question == question and fact.subject == subject then
			mark(fact.claim)
			if not found or overrules(fact, found) then
				found = fact
			elseif key_of(fact) ~= key_of(found) and not is_overruled(facts, fact) then
				if (question == "flags" or question == "values") and found.tier < fact.tier and fact.tier == 2 then
					-- Each case has its own flags or values, which must include those that select the case, see Deriver:parameter.
					continue
				elseif question == "direction" and fact.tier == 3 and found.tier == 3 then
					-- Some calls read the field, and others write it.
					found = { word = "reads_and_writes", question = question, subject = subject, rest = {}, claim = fact.claim, tier = 3 }
				else
					report(found, fact)
					return found
				end
			end
		end
	end
	for _, fact in ipairs(old) do
		if found and fact.question == question and fact.subject == subject and key_of(fact) ~= key_of(found) then
			report(found, fact)
			return found
		end
	end
	return found
end

-- The answer of the claims to a question about the current function, or nil.
function Deriver:answer(subject, question)
	--: is(subject, String); is(question, String)
	--: returns(Optional(Fact))
	local found = choose(self.facts, self.old_facts, subject, question, function(claim)
		self.used[claim] = true
	end, function(one, other)
		self:lack("the claims contradict each other about `" .. self:show(subject) .. "`: " .. claims.serialize(one.claim) .. " and "
			.. claims.serialize(other.claim), "", subject, { one.claim, other.claim })
	end)
	if not found then
		for _, fact in ipairs(self.old_facts) do
			if fact.question == question and fact.subject == subject then
				self.old[#self.old + 1] = fact.claim
			end
		end
	end
	return found
end

-- Reports claims that no rule has requested.
function Deriver:check_used()
	for _, fact in ipairs(self.facts) do
		local claim = fact.claim
		-- These are used elsewhere, or apply to the function as a whole.
		if not self.used[claim] and fact.question ~= "version" and fact.question ~= "always" then
			self.used[claim] = true
			self:lack("no rule uses the claim " .. claims.serialize(claim), "", fact.subject, { claim })
		end
	end
end

-- Types --------------------------------------------------------------------------------------------------------------

-- The types for which one claim can cover all numbers.
local FLOATS = { float = true, double = true }
--: is(FLOATS, Map(String, Boolean))

-- The key of claims about a type: the struct's tag, by whichever name the claim uses, or the typedef.
function Deriver:key_of_type(name)
	--: is(name, String)
	--: returns(Optional(String))
	local type = self.header:type(name) or self.header:type("struct " .. name) or self.header:type("union " .. name)
	if FLOATS[name] then
		return name
	elseif not type then
		return nil
	end
	local target = resolve(type)
	local to = target.to
	if target.kind == "pointer" and to then
		target = resolve(to)
	end
	local record = target.record
	return target.kind == "record" and record and record.tag or name
end

-- The facts about a type, applied to a subject of that type.
function Deriver:facts_about(type, subject)
	--: is(type, Type); is(subject, String)
	--: returns(List(Fact), List(Fact))
	local facts, old = {}, {}
	--: is(facts, List(Fact)); is(old, List(Fact))
	local function add(key)
		--: is(key, String)
		--: returns()
		for index, map in ipairs({ self.by_type, self.old_by_type }) do
			local list = index == 1 and facts or old
			for _, claim in ipairs(map[key] or {}) do
				local word = WORDS[claim.name]
				local rest = {}
				--: is(rest, List(Argument))
				for at = 2, #claim.arguments do
					rest[at - 1] = claim.arguments[at]
				end
				if word then
					list[#list + 1] = { word = claim.name, question = word.question, subject = subject, rest = rest, claim = claim, tier = 3 }
				end
			end
		end
	end
	local one = type
	while one.kind == "name" do
		local to = one.to
		add(one.name or "")
		if not to then
			break
		end
		one = to
	end
	local to = one.to
	local target = one.kind == "pointer" and to and resolve(to) or one
	local record = target.record
	if target.kind == "record" and record then
		add(record.tag)
	end
	return facts, old
end

-- Whether it's a struct, or a pointer to one.
local function holds_struct(type)
	--: is(type, Type)
	--: returns(Boolean)
	local target = resolve(type)
	local to = target.kind == "pointer" and target.to or nil
	return target.kind == "record" or to ~= nil and resolve(to).kind == "record"
end

-- Questions about a struct that are also answered when its layout is created.
local OF_LAYOUTS = { followed = true, id = true, checked = true, starts = true, set = true, most = true }
--: is(OF_LAYOUTS, Map(String, Boolean))

-- Applies the claims about its type to a parameter or result.
function Deriver:adopt(type, subject)
	--: is(type, Type); is(subject, String)
	--: returns()
	local facts, old = self:facts_about(type, subject)
	for _, fact in ipairs(facts) do
		-- Claims about the content of a struct are used when its layout is created.
		local is_content = fact.question == "number" and holds_struct(type)
		if fact.word ~= "has_size_at" and not OF_LAYOUTS[fact.question] and not is_content then
			self.facts[#self.facts + 1] = fact
		end
	end
	for _, fact in ipairs(old) do
		self.old_facts[#self.old_facts + 1] = fact
	end
end

local function is_boolean_type(self, type)
	--: is(self, Deriver); is(type, Type)
	--: returns(Boolean)
	if resolve(type).kind == "boolean" then
		return true
	end
	local facts = self:facts_about(type, "")
	for _, fact in ipairs(facts) do
		if fact.word == "is_boolean" then
			return true
		end
	end
	return false
end
-- The type in the notation of LuaJIT's C parser. "" if there is none.
local function c_type(type)
	--: is(type, Type)
	--: returns(String)
	type = resolve(type)
	if type.kind == "boolean" then
		return "bool"
	elseif type.kind == "integer" or type.kind == "enum" then
		return (type.unsigned and "uint" or "int") .. type.size * 8 .. "_t"
	elseif type.kind == "float" then
		return type.size == 4 and "float" or type.size == 8 and "double" or ""
	elseif type.kind == "pointer" then
		return "void *"
	elseif type.kind == "void" then
		return "void"
	end
	return ""
end

local function limits(type)
	--: is(type, Type)
	--: returns(Number, Number)
	type = resolve(type)
	local bits = type.size * 8
	if bits >= 64 then
		return type.unsigned and 0 or -EXACT, EXACT
	elseif type.unsigned then
		return 0, 2 ^ bits - 1
	end
	return -2 ^ (bits - 1), 2 ^ (bits - 1) - 1
end

local function is_number(type)
	--: is(type, Type)
	--: returns(Boolean)
	local kind = resolve(type).kind
	return kind == "integer" or kind == "enum" or kind == "boolean" or kind == "float" and c_type(type) ~= ""
end

-- The value of a constant in a claim.
function Deriver:value_of(argument, subject)
	--: is(argument, Argument); is(subject, String)
	--: returns(Number)
	if argument.kind == "number" then
		return argument.number
	end
	local value, why = self.header:constant(argument.text)
	local number = value and expressions.to_number(value)
	if not number then
		self:lack("the value of " .. argument.text .. " isn't known: " .. (why or "a Number can't represent it exactly"), "", subject, nil)
	end
	return number or 0
end

-- Writes the numbers that the claims allow into `plan`. Returns whether there is such a claim. get(question) -> the Fact
function Deriver:allow(plan, type, subject, get)
	--: is(plan, Param); is(type, Type); is(subject, String); is(get, Function({ String }, { Optional(Fact) }))
	--: returns(Boolean)
	plan.lo, plan.hi = limits(type)
	local target = resolve(type)
	local range, values, flags = get("number"), get("values"), get("flags")
	if not range and not values and not flags and target.kind == "float" then
		-- Without a more specific claim, one about all floats of the library applies.
		for _, claim in ipairs(self.by_type[target.size == 4 and "float" or "double"] or {}) do
			local rest = { claim.arguments[2], claim.arguments[3] }
			--: is(rest, List(Argument))
			range = { word = claim.name, question = "number", subject = subject, rest = rest, claim = claim, tier = 3 }
		end
	end
	local is_boolean = get("boolean") ~= nil or target.kind == "boolean"
	local record = target.record
	if range and (values or flags) or is_boolean and (range or values or flags) then
		self:unsupported("the claims allow different numbers for `" .. self:show(subject) .. "`", subject)
	end
	if is_boolean then
		plan.how = "boolean"
		return true
	elseif target.kind == "float" then
		plan.how, plan.lo, plan.hi = "float", -math.huge, math.huge
	else
		plan.how = "number"
	end
	if range and range.word == "is_finite" then
		local most = LARGEST[target.size]
		if target.kind ~= "float" or not most then
			self:unsupported("`" .. self:show(subject) .. "` isn't a `float`, so it's always finite", subject)
			return false
		end
		plan.lo, plan.hi = -most, most
		return true
	elseif range and range.word == "is_bits" then
		plan.how = "bits"
		if target.kind ~= "integer" or target.size ~= 8 then
			self:unsupported("`" .. self:show(subject) .. "` doesn't have 64 bits", subject)
		end
		return true
	end
	if range and range.word == "is_between" then
		local low, high = range.rest[1], range.rest[2]
		if low and high then
			plan.lo = math.max(plan.lo, self:value_of(low, subject))
			plan.hi = math.min(plan.hi, self:value_of(high, subject))
		end
	elseif range and target.kind == "enum" and record then
		-- Any of the enum's constants.
		plan.how = "choice"
		for _, name in ipairs(record.constants) do
			local value = self.header:constant(name)
			plan.values[#plan.values + 1] = value and expressions.to_number(value) or 0
		end
	end
	for _, argument in ipairs(values and values.rest or {}) do
		plan.values[#plan.values + 1] = self:value_of(argument, subject)
		plan.how = "choice"
	end
	for _, argument in ipairs(flags and flags.rest or {}) do
		plan.masks[#plan.masks + 1] = self:value_of(argument, subject)
		plan.how = "flags"
	end
	if flags and not values then
		-- Assuming that there are none would mean that removing a claim allows more.
		self:lack("no claim says what `" .. self:show(subject) .. "` is apart from its flags", "is_one_of(it, 0)", subject, nil)
	end
	local never = get("never")
	for _, argument in ipairs(never and never.rest or {}) do
		plan.never[#plan.never + 1] = self:value_of(argument, subject)
		if plan.how ~= "number" then
			self:unsupported("excluding a single value is only supported for whole numbers", subject)
		end
	end
	return range ~= nil or values ~= nil or flags ~= nil
end

local NUMBER_ANSWERS = "is_between(it, ...), is_one_of(it, ...), is_flags(it, ...), or takes_any(it)"

-- Values and ids -----------------------------------------------------------------------------------------------------

-- The first claim with this word about a type, by its key.
function Deriver:claim_about(key, word)
	--: is(key, String); is(word, String)
	--: returns(Optional(Claim))
	for _, claim in ipairs(self.by_type[key] or {}) do
		if claim.name == word then
			return claim
		end
	end
	return nil
end

-- If a struct is an id: its description, else nil. The layout for memory with several ids has its name plus "s".
function Deriver:id_of(record)
	--: is(record, Record)
	--: returns(Optional(Id))
	if record.is_enum or not self:claim_about(record.tag, "is_id") then
		return nil
	end
	local name, trouble = self:name_of(record)
	local known = self.library.ids[name]
	if known then
		return known
	end
	local checked = self:claim_about(record.tag, "is_checked_by")
	local by = checked and checked.arguments[2]
	local shape, why = self:shape_of(record)
	if trouble ~= "" or not by or not shape then
		self:lack("`" .. name .. "` can't be used as an id: " .. (trouble ~= "" and trouble or not by
			and "no claim says how to check whether one still exists" or why), by and "" or "is_checked_by(" .. name .. ", ...)", "", nil)
		return nil
	end
	local struct = shape.layout.c_name
	local new = { name = name, type = passing.integer(record) or struct, struct = struct, size = record.size, check = "" }
	--: is(new, Id)
	-- What checks it can take one itself, so it's there before that is looked at.
	local ids = self.library.ids
	ids[name] = new
	local id = ids[name]
	self.texts[name] = name .. " = { is_open = Method({}, { Boolean }) }"
	id.check = self:asked(by.text, record, "")
	return id
end

-- The C type for passing a value, or "" if that isn't possible.
function Deriver:passed_type(type)
	--: is(type, Type)
	--: returns(String)
	local target = resolve(type)
	local record = target.record
	if target.kind ~= "record" or not record then
		return c_type(type)
	end
	local id = self:id_of(record)
	local shape = not id and self:shape_of(record) or nil
	return id and id.type or shape and shape.layout.c_name or ""
end

-- A function or a field that is queried before a call. record: the struct that it's queried about, if any. Returns its name for
-- `library.find`, or its access, or "", and the type of the struct that it takes, or "" if it takes an address.
function Deriver:asked(name, record, subject, others)
	--: is(name, String); is(record, Optional(Record)); is(subject, String); is(others, Optional(List(Param_)))
	--: returns(String, String)
	local fn = self.header.functions[name]
	local field = not fn and self:field(name, false) or nil
	if field then
		if field.record ~= record or field.is_set or #field.indexes > 0 or #field.conditions > 0 or field.is_shared then
			self:unsupported("`" .. name .. "` isn't a field of `" .. self:show(subject) .. "`", subject)
		end
		return field.access, ""
	end
	local params = fn and fn.type.params or {}
	local first, result = params[1], fn and fn.type.to
	local more = others or {}
	if not fn or not first or not result or #params ~= 1 + #more or fn.type.variadic or fn.is_inline or UNUSUAL[name] then
		self:unsupported("`" .. name .. "` can't be used for a check, because it isn't a function of the library with "
			.. (#more == 0 and "one parameter" or 1 + #more .. " parameters"), subject)
		return "", ""
	end
	local target = resolve(first.type)
	local to = target.kind == "pointer" and target.to or nil
	local own = to and resolve(to).record or target.record
	local type = to and "void *" or self:passed_type(first.type)
	local gives = self:passed_type(result)
	if own ~= record or type == "" or gives == "" or gives == "void" then
		self:unsupported("`" .. name .. "` can't be used to check `" .. self:show(subject) .. "`, because its parameter has a different type", subject)
		return "", ""
	end
	local types = { type }
	for index, other in ipairs(more) do
		local theirs = params[index + 1]
		-- The same type, as the wrapper has checked the number for that one.
		if not theirs or not is_number(theirs.type) or not is_number(other.type) or c_type(theirs.type) ~= c_type(other.type) then
			self:unsupported("`" .. name .. "` takes something else in place of `" .. (other.name or "") .. "`", subject)
			return "", ""
		end
		types[index + 1] = c_type(theirs.type)
	end
	self:declare("@ask_" .. name, fn.symbol, gives, types)
	return "ask_" .. name, to and "" or type
end

-- Fields of objects ---------------------------------------------------------------------------------------------------

-- What claims say about the target of an address in a field, for lua/bind/fields.lua.
local LEADS = { is_one = "one", is_string = "string", is_length_of = "list", has_length_times = "product", has_length = "fixed" }
--: is(LEADS, Map(String, String))
-- The arguments of a claim that are numbers for a length.
local COUNTERS = { is_length_of = { 1 }, is_size_of = { 1 }, is_count_of = { 1 }, has_length_times = { 2, 3 } }
--: is(COUNTERS, Map(String, List(Number)))
function Deriver:about_fields()
	local function about(levels)
		--: is(levels, List(Level))
		local said = { leads = "", level = 0, length = "", times = "", less = 0, count = 0, only = {} }
		--: is(said, Said)
		for index, level in ipairs(levels) do
			for _, claim in ipairs(self.by_type[level.key .. "/" .. level.path] or {}) do
				local path = (claim.arguments[claim.name == "is_length_of" and 1 or 2] or NO_ARGUMENT).text:match("^[^.]+%.(.+)$") or ""
				local leads = LEADS[claim.name]
				if claim.name == "is_only_for" or claim.name == "is_never_for" then
					said.only[#said.only + 1] = { level = index, path = path, claim = claim }
				elseif leads and said.leads == "" then
					said.leads, said.level, said.length = leads, index, path
					if leads == "product" then
						said.times = (claim.arguments[3] or NO_ARGUMENT).text:match("^[^.]+%.(.+)$") or ""
						said.less = self:value_of(claim.arguments[4] or NO_ARGUMENT, "")
					elseif leads == "fixed" then
						said.count = self:value_of(claim.arguments[2] or NO_ARGUMENT, "")
					end
				end
			end
		end
		return said
	end
	--: is(about, fields.About)
	return about
end

-- A field of an object, by a name such as "AVFrame.width", or nil and why. is_address: as in fields.find
function Deriver:field(name, is_address)
	--: is(name, String); is(is_address, Boolean)
	local struct, path = name:match("^([^.]+)%.(.+)$")
	local type = self.header:type(struct or "") or self.header:type("struct " .. (struct or ""))
	local own = type and resolve(type)
	local object = own and own.kind == "record" and own.record or nil
	if not object or not path or not object.is_complete then
		return nil, "the header doesn't have it"
	end
	local found, why = fields.find(object, path, self:about_fields(), is_address)
	if found and not self.objects[found.record] then
		return nil, "no claim says that `" .. (struct or "") .. "` is an object: is_handle(..., " .. (struct or "") .. ")"
	end
	for _, around in ipairs(found and found.is_set and found.within or {}) do
		for _, decider in ipairs(self.deciders[around.record.tag] or {}) do
			-- Changing the deciding field would make C interpret a number as an address, or the opposite.
			local other = fields.find_nested(around.record, decider)
			if found and other and around.offset < other.offset + resolve(other.type).size
				and other.offset < around.offset + resolve(found.type).size then
				return nil, "`" .. decider .. "` decides what else is in the struct, so only the library can write it"
			end
		end
		if self.counters[around.record.tag .. "/" .. around.path] then
			return nil, "`" .. around.path .. "` is a length, so only the library can write it"
		end
	end
	return found, why
end

function Deriver:field_names()
	local names, about = {}, self:about_fields()
	--: is(names, List(String))
	for record, name in pairs(self.objects) do
		if record.is_complete then
			for _, path in ipairs(fields.names(record, about, self.objects)) do
				names[#names + 1] = name .. "." .. path
			end
		end
	end
	return names
end

-- Represents a field as a function that takes the object, the indexes, and the new value for setters.
function Deriver:function_of(field, name)
	--: is(field, Field_); is(name, String)
	local function made(kind, to)
		--: is(kind, String); is(to, Optional(Type))
		--: returns(Type)
		local type = { kind = kind, size = 8, unsigned = false, variadic = false, const = false, to = to }
		--: is(type, Type)
		return type
	end
	local object = made("record", nil)
	object.record, object.const = field.record, not field.is_set
	local params = {}
	--: is(params, List(Param_))
	local function add(label, type)
		--: is(label, String); is(type, Type)
		--: returns()
		params[#params + 1] = { name = label, type = type, from = field.at, to = field.at }
	end
	add("object", made("pointer", object))
	for at = 1, #field.indexes do
		add(at == 1 and "index" or "index_" .. at, made("integer", nil))
	end
	if field.is_set then
		add("value", field.type)
	end
	local type = made("function", not field.is_set and field.type or nil)
	type.params = params
	return { type = type, from = field.at, to = field.at, is_inline = false, symbol = name, attributes = {} }
end

-- A parameter that takes a field of an object. Lua passes the object instead.
function Deriver:part(index, param, fact)
	--: is(index, Number); is(param, Param_); is(fact, Fact)
	--: returns(Param, String)
	local subject = "p" .. index
	local plan = make.param("part", self:show(subject))
	local field = self:field((fact.rest[1] or NO_ARGUMENT).text, true)
	local target = resolve(param.type)
	if not field then
		return plan, ""
	end
	local own, to = resolve(field.type), target.to
	local is_place = field.access:sub(1, 1) == " "
	local theirs = own.kind == "pointer" and own.to or own.kind == "array" and own.to or is_place and own or nil
	local fits = false
	if target.kind == "pointer" and to and theirs then
		local one, other = resolve(to), resolve(theirs)
		fits = one.kind == other.kind and one.size == other.size and one.record == other.record
	elseif not theirs then
		fits = is_number(param.type) and is_number(field.type) and target.size == own.size and (target.kind == "float") == (own.kind == "float")
	end
	-- The same integers in a larger type: C gets a converted copy during the call, with the length of the original.
	local number, larger = theirs and fields.value_type(theirs) or "", to and fields.value_type(to) or ""
	local is_copy = not fits and own.kind == "array" and to ~= nil and (to.const or resolve(to).const) and theirs ~= nil
		and number:find("^u?int%d+_t$") ~= nil and larger:find("^u?int%d+_t$") ~= nil and resolve(to).size > resolve(theirs).size
		and (number:sub(1, 1) == "u" or larger:sub(1, 1) == "i")
	if is_copy then
		fits, plan.part = true, ("%s*%d=%s%s"):format(number, own.count or 0, larger, field.access)
	end
	if not fits or #field.indexes > 0 or field.is_optional or field.is_set or #field.conditions > 0 or field.is_shared then
		self:unsupported(claims.serialize(fact.claim) .. " isn't about a field with the type of the parameter, in the object itself", subject)
	end
	plan.part, plan.type = is_copy and plan.part or field.access, "void *"
	local first = self.part_plans[1]
	local known = self.part_record
	if not first then
		local name, trouble = self:name_of(field.record)
		if trouble ~= "" then
			self:unsupported("the object can't be passed to Lua: " .. trouble, subject)
		end
		plan.how, plan.kind = "handle", self:kind(name, false, subject)
		self.part_record, plan.part_of = field.record, index
		local order = false
		for _, claim in ipairs(self.by_type[field.record.tag] or {}) do
			order = order or claim.name == "takes_any_order"
		end
		if not order then
			self:lack("no claim says whether the object of `" .. plan.label .. "` can be used in any state",
				"takes_any_order(" .. name .. ") for all functions", subject, nil)
		end
	elseif known ~= field.record then
		self:unsupported("its parameters are fields of several objects, which isn't supported", subject)
	else
		plan.part_of = first.part_of
	end
	self.part_plans[#self.part_plans + 1] = plan
	if to then
		local null = self:answer(subject, "null")
		if own.kind == "pointer" and not null then
			self:lack("no claim says whether `" .. plan.label .. "` can be NULL, as the field may be", "may_be_null(it), or never_null(it)", subject, nil)
		end
		local direction = self:answer(subject, "direction")
		local is_read = to.const or resolve(to).const or direction ~= nil and direction.word == "only_reads"
		self:keep(plan, subject, is_read, direction, false)
		if plan.keep ~= "nothing" then
			self:unsupported("C keeps or releases a field of an object, which isn't supported", subject)
		end
		for _, one in ipairs(self.part_plans) do
			one.writes = one.writes or not is_read
		end
	end
	return plan, first and "" or plan.kind
end

-- Handles and memory -------------------------------------------------------------------------------------------------

-- The name of a struct in Lua, and why it can't have one, or "". Names are unique.
function Deriver:name_of(record)
	--: is(record, Record)
	--: returns(String, String)
	if not self.typedef_names then
		-- For each struct, the alphabetically first typedef, or else the first one for its address.
		local names = {}
		--: is(names, Map(Record, String))
		for _, is_address in ipairs({ false, true }) do
			local found = {}
			--: is(found, Map(Record, String))
			for name, type in pairs(self.header.typedefs) do
				local to = type.to
				local own = is_address and type.kind == "pointer" and to and to.record or not is_address and type.record or nil
				if own and not own.is_enum and (not found[own] or name < (found[own] or "")) then
					found[own] = name
				end
			end
			for own, name in pairs(found) do
				names[own] = names[own] or name
			end
		end
		self.typedef_names = names
	end
	local names = self.typedef_names or {}
	local tag = record.tag:match("^%a+ ([%w_]+)$")
	local name = names[record] or tag or ""
	local typedef = self.header.typedefs[name]
	local function is_other(type)
		--: is(type, Optional(Type))
		--: returns(Boolean)
		local target = type and resolve(type)
		local to = target and target.kind == "pointer" and target.to or nil
		return target ~= nil and target.record ~= record and not (to and resolve(to).record == record)
	end
	if name == "" then
		return name, "it has no name"
	elseif PLAIN[name] or is_other(typedef) or is_other((self.header:type("struct " .. name)))
		or is_other((self.header:type("union " .. name))) then
		return name, "the header has two types with the name " .. name
	end
	return name, ""
end

-- If a pointer points to an object of the library: the kind of its handle, or nil.
function Deriver:kind_at(type, subject)
	--: is(type, Type); is(subject, String)
	--: returns(Optional(String))
	local fact = self:answer(subject, "handle")
	local to = resolve(type).to
	local target = to and resolve(to)
	local record = target and target.record
	if not target or target.kind ~= "void" and target.kind ~= "record" then
		return nil
	elseif fact then
		local text = (fact.rest[1] or NO_ARGUMENT).text
		local named = self.header:type(text) or self.header:type("struct " .. text)
		local own = named and resolve(named)
		local inner = own and own.kind == "pointer" and own.to or nil
		local claimed = inner and resolve(inner).record or own and own.record
		if not claimed or record and record ~= claimed then
			self:lack("`" .. self:show(subject) .. "` isn't a " .. text .. " in the header", "", subject, { fact.claim })
			return nil
		end
		record = claimed
	elseif not record or record.is_complete and not self.objects[record] then
		return nil
	end
	if not record then
		return nil
	end
	local name, trouble = self:name_of(record)
	if trouble ~= "" then
		self:unsupported("`" .. self:show(subject) .. "` can't be passed to Lua: " .. trouble, subject)
	end
	return self:kind(name, false, subject)
end

-- The kind of a number that represents something, such as a descriptor. Only claims have names for these kinds.
function Deriver:number_kind(name, subject)
	--: is(name, String); is(subject, String)
	--: returns(String)
	if self.header:type(name) or self.header:type("struct " .. name) or PLAIN[name] then
		self:unsupported("`" .. name .. "` is something else in the header", subject)
	end
	return self:kind(name, true, subject)
end

function Deriver:kind(name, is_number_, subject)
	--: is(name, String); is(is_number_, Boolean); is(subject, String)
	--: returns(String)
	local known = self.library.kinds[name]
	if not known then
		local kind = { name = name, is_number = is_number_ }
		--: is(kind, Kind)
		self.library.kinds[name] = kind
		self.texts[name] = name .. " = { is_open = Method({}, { Boolean })" .. (is_number_ and ", get_number = Method({}, { Number })" or "") .. " }"
	elseif known.is_number ~= is_number_ then
		self:unsupported("`" .. name .. "` is a number in one place and an address in another", subject)
	end
	return name
end

-- Declares the function that ends something of a type. type: nil for a descriptor. Returns its name
-- in C.
function Deriver:released_by(release, type, subject)
	--: is(release, String); is(type, Optional(Type)); is(subject, String)
	--: returns(String)
	local fn = self.header.functions[release]
	local params = fn and fn.type.params or {}
	local first = params[1]
	if not fn or not first or #params ~= 1 or fn.type.variadic or fn.is_inline or UNUSUAL[release] then
		self:unsupported("`" .. release .. "`, which should release it, isn't a function with one parameter", subject)
		return ""
	end
	local own, to = resolve(first.type).to, type and resolve(type).to
	local is_same, is_at = false, false
	for _, claim in ipairs(self.by_subject[release] or {}) do
		is_at = is_at or claim.name == "releases_at"
	end
	if is_at then
		own = own and resolve(own).to
	end
	if type then
		is_same = own ~= nil and to ~= nil and (resolve(own).kind == "void" or resolve(own).record ~= nil
			and resolve(own).record == resolve(to).record)
	else
		is_same = resolve(first.type).kind == "integer"
	end
	if not is_same then
		self:unsupported("`" .. release .. "`, which should release it, takes something else", subject)
	end
	self.library.releases[fn.symbol] = (is_at and "*" or "") .. "release_" .. release
	self:declare("@release_" .. release, fn.symbol, "void", { c_type(first.type) })
	return fn.symbol
end

function Deriver:declare(c_name, symbol, result, params)
	--: is(c_name, String); is(symbol, String); is(result, String); is(params, List(String))
	--: returns()
	if not self.declared[c_name] then
		self.declared[c_name] = true
		local list = self.library.declarations
		list[#list + 1] = result .. " " .. c_name .. "(" .. (#params > 0 and table.concat(params, ", ") or "void")
			.. ") __asm__(\"" .. symbol .. "\");"
	end
end

-- Whether Lua must not change a field, because of a claim about it or about something that contains it.
function Deriver:is_fixed(levels)
	--: is(levels, List(Level))
	--: returns(Boolean)
	for _, level in ipairs(levels) do
		local path = level.path:gsub("%.$", "")
		while path do
			if self:claim_about(level.key .. (path ~= "" and "/" .. path or ""), "is_set_by_library") then
				return true
			elseif path == "" then
				break
			end
			path = path:match("^(.*)%.[^.]*$") or ""
		end
	end
	return false
end

-- The fields of a struct as C, laid out as in the header. nil, and why, if LuaJIT can't represent it.
local function c_fields(record)
	--: is(record, Record)
	local texts = {}
	for index, field in ipairs(record.fields) do
		local type, dimensions = resolve(field.type), ""
		while type.kind == "array" do
			local to = type.to
			dimensions = dimensions .. "[" .. tostring(type.count or -1) .. "]"
			if not to then
				break
			end
			type = resolve(to)
		end
		local text = c_type(type)
		local inner = type.record
		if type.kind == "record" and inner then
			local body, why = c_fields(inner)
			if not body then
				return nil, why
			end
			text = body
		elseif text == "" then
			return nil, "`" .. (field.name or "a field") .. "` has a type that can't be passed to Lua"
		end
		if dimensions:find("-1", 1, true) then
			if index ~= #record.fields then
				return nil, "the length of `" .. (field.name or "a field") .. "` isn't known"
			end
			dimensions = "[0]"
		end
		local bits = field.bits
		texts[#texts + 1] = text .. " " .. (field.name or "") .. dimensions .. (bits and ":" .. bits or "") .. ";"
	end
	if record.pack > 0 and not record.is_packed then
		return nil, "its layout uses `#pragma pack`"
	end
	return (record.is_union and "union" or "struct") .. (record.is_packed and " __attribute__((packed))" or "")
		.. (record.demanded > 0 and " __attribute__((aligned(" .. record.demanded .. ")))" or "") .. " { "
		.. table.concat(texts, " ") .. " }", nil
end

-- Macros of a header that abbreviate a path, such as st_atime for st_atim.tv_sec.
function Deriver:short_name(path)
	--: is(path, String)
	--: returns(String)
	if not self.short_names then
		local names = {}
		--: is(names, Map(String, String))
		for name, macro in pairs(self.header.macros) do
			local first = macro.body[1]
			if not macro.params and first and first.kind == "name" and #macro.body > 1 then
				local texts, is_path = {}, true
				for _, token in ipairs(self.header.expand(name)) do
					texts[#texts + 1] = token.text
					is_path = is_path and (token.kind == "name" or token.text == ".")
				end
				local whole = table.concat(texts)
				if is_path and (not names[whole] or name < (names[whole] or "")) then
					names[whole] = name
				end
			end
		end
		self.short_names = names
	end
	return (self.short_names or {})[path] or (path:gsub("%.", "_"))
end

-- A field that isn't a struct. It's added to the layout if Lua can use it. Returns why C must not read it, or "".
function Deriver:add_field(shape, struct_name, path, type, offset, in_union, levels, whole, outer)
	--: is(shape, Shape); is(struct_name, String); is(path, String); is(type, Type); is(offset, Number)
	--: is(in_union, Boolean); is(levels, List(Level)); is(whole, Optional(Claim)); is(outer, Optional(Outer))
	--: returns(String)
	local layout = shape.layout
	local target = resolve(type)
	local full = struct_name .. "." .. path
	local field = make.field(self:short_name(outer and outer.path .. "." .. path or path), "number")
	field.path, field.offset = path, offset
	if outer then
		full = struct_name .. "." .. outer.path .. "[]." .. path
		field.outer, field.outer_count, field.outer_size = outer.path, outer.count, outer.size
	end
	local is_fixed = self:is_fixed(levels)
	field.is_fixed = is_fixed
	local facts, old = self:facts_about(type, "")
	local is_length = false
	-- Claims about the field relative to an outer struct are more specific than those relative to the struct that directly contains it.
	local said = { 0, 0 }
	for depth, level in ipairs(levels) do
		local key = level.key .. "/" .. level.path
		is_length = is_length or self.lengths[key] == true
		for index, map in ipairs({ self.by_type, self.old_by_type }) do
			local list = index == 1 and facts or old
			for _, claim in ipairs(map[key] or {}) do
				local word = WORDS[claim.name]
				local rest = {}
				--: is(rest, List(Argument))
				for at, argument in ipairs(claim.arguments) do
					local kind = word and word.shape:sub(at, at) or "s"
					local other = kind == "p" and argument.text:match("^[^.]+(%..+)$")
					if other then
						-- Another field of the same struct, relative to the outermost one.
						local text = struct_name .. "." .. path:sub(1, #path - #level.path) .. other:sub(2)
						rest[#rest + 1] = { kind = argument.kind, text = text, number = argument.number }
					elseif kind ~= "s" then
						rest[#rest + 1] = argument
					end
				end
				local before = said[index] or 0
				if word and (word.question ~= "number" or before == 0 or before == depth) then
					said[index] = word.question == "number" and depth or before
					list[#list + 1] = { word = claim.name, question = word.question, subject = "", rest = rest, claim = claim, tier = 3 }
				end
			end
		end
	end
	local element = target.kind == "array" and target.to or type
	local is_covered = whole ~= nil and is_number(element)
	for _, fact in ipairs(facts) do
		-- Without a more specific claim, the one about the whole struct applies.
		is_covered = is_covered and not ((" number values flags boolean handle "):find(" " .. fact.question .. " ", 1, true))
	end
	if whole and is_covered and not is_length then
		facts[#facts + 1] = { word = "takes_any", question = "number", subject = "", rest = {}, claim = whole, tier = 3 }
	end
	local asked = {}
	--: is(asked, Map(Claim, Boolean))
	local function get(question)
		--: is(question, String)
		--: returns(Optional(Fact))
		return choose(facts, old, "", question, function(claim)
			asked[claim] = true
		end, function(one, other)
			shape.trouble = "the claims contradict each other about `" .. full .. "`: " .. claims.serialize(one.claim) .. " and "
				.. claims.serialize(other.claim)
		end)
	end
	-- These are used elsewhere: `is_fixed`, Deriver:shape_of.
	-- `only` doesn't matter for numbers, which can be read whatever the union contains. Everything else is handled below.
	local only = get("only")
	get("set")
	get("most")
	get("starts")
	get("order")
	local keeps = get("keeps")
	local is_free = keeps ~= nil and keeps.word == "keeps_nothing"
	local handle, what, null, lives = get("handle"), get("what"), get("null"), get("lives")
	local handed, threads = get("handed"), get("threads")
	local id = target.kind == "record" and target.record and self:id_of(target.record) or nil
	local to = target.to
	local why = "no claim says which values of `" .. full .. "` are safe"
	local is_static = lives ~= nil and lives.word == "is_static"
	field.nullable = null ~= nil and null.word == "may_be_null"
	-- Padding, or a field for the library's own macros.
	local is_hidden = field.name:find("^_") ~= nil
	local is_added = false
	if id then
		field.how, field.kind, field.can_set, field.is_limited, is_added, why = "id", id.name, true, true, true, ""
	elseif handed and to and resolve(to).kind == "void" then
		field.how, field.can_set, field.hi, is_added, why = "handed", true, EXACT, true, ""
	elseif target.kind == "pointer" and to and resolve(to).kind == "function" and get("called") and not outer and not in_union then
		local called = get("called")
		-- Without a word about NULL, nobody has looked whether it may be.
		if called and (called.word == "is_called_during" or called.word == "is_called_until" or called.word == "is_called_forever") and (null ~= nil or self:claim_about(shape.record.tag, "starts_as")) then
			local callback, text = self:field_callback(type, layout.name, path)
			-- field_callback has said if one of these wasn't needed.
			for _, question in ipairs({ "through", "caller", "answers", "answer" }) do
				get(question)
			end
			field.how, field.callback, field.can_set, is_added = "callback", callback, true, true
			layout.has_addresses = true
			why = ""
			self.field_types[layout.name .. "." .. field.name] = text
		else
			why = "no claim says whether the function may be NULL"
		end
	elseif target.kind == "pointer" and to and what and what.word == "is_string" and not outer and not in_union then
		local number, direction = get("number"), get("direction")
		field.how, is_added = "string", true
		field.can_set = number ~= nil and number.word == "takes_any" and (to.const or direction ~= nil
			and direction.word == "only_reads")
		field.is_copied = lives ~= nil
		layout.has_addresses = true
		why = field.can_set and "" or "no claim says whether any text is safe in `" .. full .. "`"
		shape.inside[#shape.inside + 1] = { path = path, memory = "", is_handle = true, is_free = is_free }
	elseif outer and (target.kind == "array" or target.kind == "pointer") then
		why = "`" .. full .. "` is an array or an address in an array of structs, which isn't supported"
	elseif target.kind == "array" and to and target.count then
		local element, bytes = resolve(to), declarations.size(to)
		local number = get("number")
		field.count = target.count or 0
		if bytes == 1 then
			local is_text = what ~= nil and what.word == "is_string"
			field.how = is_text and "text" or "bytes"
			field.is_limited = is_text
			field.can_set = number ~= nil and number.word == "takes_any"
			is_added = true
		elseif is_number(to) and element.kind ~= "boolean" then
			field.how, field.wide, field.float = "numbers", bytes == 8 and element.kind ~= "float", element.kind == "float" and bytes or 0
			is_added = true
		end
		if number and number.word == "takes_any" and is_number(to) then
			why = ""
		end
	elseif is_number(type) then
		local kind_argument = handle and handle.rest[1]
		if is_length then
			get("number")
			-- core.lua writes it, together with the address.
			field.wide = declarations.size(type) == 8
			why = ""
		elseif kind_argument then
			field.how, field.kind, field.nothing = "handle", self:number_kind(kind_argument.text, ""), "-1"
			field.nullable, field.can_set = true, true
			shape.inside[#shape.inside + 1] = { path = path, memory = "", is_handle = true, is_free = is_free }
			layout.has_addresses = true
			why = ""
		elseif what and what.word == "is_length_at" then
			why = "`" .. full .. "` is a length in both directions, which isn't supported"
		else
			local numbers = make.param("number", "")
			field.can_set = self:allow(numbers, type, "", get)
			field.how, field.lo, field.hi, field.masks, field.values, field.never = numbers.how, numbers.lo, numbers.hi,
				numbers.masks, numbers.values, numbers.never
			field.wide = declarations.size(type) == 8 and target.kind ~= "float"
			field.float = target.kind == "float" and declarations.size(type) or 0
			local number = get("number")
			-- Every floating-point number is checked, because of NaNs: core.is_float.
			field.is_limited = field.can_set and field.how ~= "boolean" and field.how ~= "bits"
				and not (field.float == 0 and number and number.word == "takes_any" and field.how ~= "choice" and #field.never == 0)
			why = field.can_set and "" or why
			local most = threads and threads.rest[1]
			if most then
				field.threads = self:value_of(most, "")
			end
		end
		is_added = true
	elseif target.kind == "pointer" and to and handle and handle.rest[1] and not outer and not in_union then
		-- A handle that must be open while C reads the struct.
		field.how, field.kind = "handle", self:kind((handle.rest[1] or NO_ARGUMENT).text, false, "")
		field.can_set, is_added = lives == nil, true
		shape.inside[#shape.inside + 1] = { path = path, memory = "", is_handle = true, is_free = is_free }
		layout.has_addresses = true
		why = ""
	elseif target.kind == "pointer" and to and is_static then
		local inner = resolve(to).record
		if inner and not inner.is_complete then
			field.how, field.kind = "owner", self:kind((self:name_of(inner)), false, "")
			is_added = true
		end
		-- Lua can't set it, so it contains either NULL or an address from C.
		why = field.nullable and "" or "no claim says that `" .. full .. "` may be NULL"
	elseif target.kind == "pointer" and to and what and not in_union
		and (what.word == "is_length_of" or what.word == "is_size_of" or what.word == "is_count_of"
			or what.word == "has_length_times") and not (field.nullable and not get("target")
		and resolve(to).kind == "void") then
		-- Lua assigns a memory, and core.lua writes the address and the length.
		local length, about, direction = what.rest[1], get("target"), get("direction")
		local target_name, problem = self:memory_name(to, about)
		local second = what.rest[2]
		if what.word == "has_length_times" and length and second then
			local paths = { (length.text:match("^[^.]+%.(.+)$")) or "", (second.text:match("^[^.]+%.(.+)$")) or "" }
			for _, factor in ipairs(paths) do
				local factor_type = follow({ kind = "record", size = 0, unsigned = false, variadic = false, const = false,
					record = shape.record }, factor)
				if not factor_type or not is_number(factor_type) or declarations.size(factor_type) == 8 then
					target_name, problem = nil, "`" .. full .. "` has a length from something that isn't a number"
				end
			end
			field.factors, field.less = paths, self:value_of(what.rest[3] or NO_ARGUMENT, "")
			length = { kind = length.kind, text = "", number = length.number }
		end
		if length and target_name then
			field.how, field.memory, field.can_set, is_added = "memory", target_name, lives == nil, true
			field.is_copied = lives ~= nil
			field.length_path = length.text:match("^[^.]+%.(.+)$") or ""
			local own_layout = self.library.layouts[target_name]
			field.per = what.word == "is_count_of" and self:value_of(what.rest[2] or NO_ARGUMENT, "") or 1
			field.scale = what.word == "is_size_of" and (own_layout and own_layout.size or declarations.size(to)) or 1
			-- The largest length that its type can hold.
			local length_type = follow({ kind = "record", size = 0, unsigned = false, variadic = false, const = false,
				record = shape.record }, field.length_path)
			if length_type and is_number(length_type) then
				local _, most = limits(length_type)
				field.hi = most
			elseif #field.factors > 0 then
				-- It must equal the product, whose factors have their own limits.
				field.hi = math.huge
			end
			-- Claims about the length itself.
			local last = levels[#levels] or { key = "", path = "" }
			local said_of = self:claim_about(last.key .. "/" .. field.length_path:sub(#path - #last.path + 1), "is_between")
			if said_of then
				field.lo = self:value_of(said_of.arguments[2] or NO_ARGUMENT, "")
				field.hi = math.min(field.hi, self:value_of(said_of.arguments[3] or NO_ARGUMENT, ""))
			end
			field.reads = direction ~= nil and direction.word == "only_reads" or to.const
			shape.inside[#shape.inside + 1] = { path = path, memory = target_name, is_handle = false, is_free = is_free, type_level_release = lives and lives.word == "is_released_by" and lives or nil }
			layout.has_addresses = true
			why = ""
		else
			why = problem
		end
	elseif target.kind == "pointer" and field.nullable and not in_union then
		-- Lua can only set it to NULL, and an address from C is removed.
		field.how, is_added = "null", true
		layout.has_addresses = true
		why = ""
		-- As it's NULL, the direction doesn't matter.
		get("direction")
		local is_measured = what ~= nil and (what.word == "is_count_of" or what.word == "has_length_times" or what.word == "is_length_of" or what.word == "is_size_of")
		local length = is_measured and what ? what.rest[1] : nil
		field.length_path = length and length.text:match("^[^.]+%.(.+)$") or ""
		if lives and lives.word == "is_released_by" then
			shape.released_unmeasured_fields[#shape.released_unmeasured_fields + 1] = { unmeasured_field_path = path, unmeasured_field_release = lives }
		end
	else
		why = "no claim describes the address `" .. full .. "`"
	end
	if only and not is_number(type) then
		is_added, why = false, "`" .. full .. "` only exists for some values of another field, which isn't supported in memory allocated by Lua"
	end
	for _, fact in ipairs(facts) do
		-- The structs in a memory are checked like all others.
		local is_known = fact.question == "checked" and field.how == "memory" or id and (fact.question == "id" or fact.question == "checked")
		if not asked[fact.claim] and not is_known then
			why = "no rule uses the claim " .. claims.serialize(fact.claim)
		end
	end
	if is_fixed then
		-- It only contains values from the library, or zeros.
		field.can_set, why = false, field.how ~= "memory" and field.how ~= "handle" and "" or why
	end
	if is_added and (not is_hidden or field.how == "null") then
		layout.fields[#layout.fields + 1] = field
	end
	return why
end

function Deriver:any_content(key)
	--: is(key, String)
	--: returns(Optional(Claim))
	for _, claim in ipairs(self.by_type[key] or {}) do
		if claim.name == "takes_any" then
			return claim
		end
	end
	return nil
end

--: Outer = { path = String, count = Number, size = Number }
-- Adds the checks that the library provides for a struct before it's read, also for nested structs.
function Deriver:add_check(layout, record, path, outer)
	--: is(layout, Layout); is(record, Record); is(path, String); is(outer, Optional(Outer))
	--: returns()
	local claim = self:claim_about(record.tag, "is_checked_by")
	local by = claim and claim.arguments[2]
	if by then
		local call, type = self:asked(by.text, record, "")
		local check = { call = call, type = type, path = path, outer = outer and outer.path or "", outer_count = outer and outer.count or 0 }
		--: is(check, Check)
		layout.checks[#layout.checks + 1] = check
	end
end

-- whole: the claim that any content of the struct is safe. outer: the array that the struct is an element of
function Deriver:add_fields(shape, struct_name, prefix, record, offset, in_union, levels, whole, outer)
	--: is(shape, Shape); is(struct_name, String); is(prefix, String); is(record, Record); is(offset, Number)
	--: is(in_union, Boolean); is(levels, List(Level)); is(whole, Optional(Claim)); is(outer, Optional(Outer))
	--: returns()
	local layout = shape.layout
	for _, field in ipairs(record.fields) do
		local name = field.name
		local type = resolve(field.type)
		local inner = type.record
		local path = name and prefix .. name or prefix
		local why = ""
		local is_struct = type.kind == "record" and inner ~= nil and not (name and self:id_of(inner))
		local to = type.kind == "array" and type.to and resolve(type.to) or nil
		local element = to and to.kind == "record" and to.record or nil
		local own = {}
		--: is(own, List(Level))
		for index, level in ipairs(levels) do
			own[index] = { key = level.key, path = level.path .. (name and name .. (is_struct and "." or "") or "") }
		end
		if is_struct and inner then
			local inside = whole
			for _, level in ipairs(own) do
				inside = self:any_content(level.key .. "/" .. level.path:gsub("%.$", "")) or inside
			end
			own[#own + 1] = { key = inner.tag, path = "" }
			if name then
				self:add_check(layout, inner, path, outer)
			end
			self:add_fields(shape, struct_name, name and path .. "." or prefix, inner, offset + field.offset,
				in_union or record.is_union, own, self:any_content(inner.tag) or inside, outer)
		elseif name and element and type.count and not outer and not in_union and not record.is_union and not self:id_of(element) then
			-- An array of structs: each of its fields takes an additional index.
			for _, level in ipairs(own) do
				level.path = level.path .. "."
			end
			own[#own + 1] = { key = element.tag, path = "" }
			local list = { path = path, count = type.count or 0, size = element.size }
			--: is(list, Outer)
			self:add_check(layout, element, "", list)
			self:add_fields(shape, struct_name, "", element, offset + field.offset, false, own, self:any_content(element.tag), list)
		elseif type.kind == "array" and not type.count then
			shape.is_open = true
			why = "no claim says how long `" .. struct_name .. "." .. path .. "` is"
		elseif name and field.bits then
			why = "`" .. struct_name .. "." .. path .. "` isn't a whole number of bytes, which isn't supported"
		elseif name then
			why = self:add_field(shape, struct_name, path, field.type, offset + field.offset, in_union or record.is_union, own, whole,
				outer)
		end
		if layout.unknown == "" then
			layout.unknown = why
		end
	end
end

local GET = { number = "Number", flags = "Number", choice = "Number", float = "Number", boolean = "Boolean",
	numbers = "Number", bytes = "String", text = "String", bits = "Number, Number", handed = "Number", string = "Optional(String)" }

-- field_types: of callback fields, by "Struct.field"
local function layout_text(layout, field_types)
	--: is(layout, Layout); is(field_types, Map(String, String))
	--: returns(String)
	local lines = { "size = Method({}, { Number })" }
	for _, field in ipairs(layout.element == "struct" and layout.fields or {}) do
		-- Only some calls write to the memory, so a read-only View can be assigned too. `connect` checks it for each call.
		local memory = field.memory == "Bytes" and "View" or field.memory
		local type = GET[field.how] or "Optional(" .. (field.how == "memory" and memory or field_types[layout.name .. "." .. field.name]
			or field.kind) .. ")"
		local index = field.outer ~= "" and "Number, Number" or "Number"
		if field.how ~= "null" then
			lines[#lines + 1] = "get_" .. field.name .. " = Method({ " .. index .. (field.how == "numbers" and ", Number" or "")
				.. " }, { " .. type .. " })"
		end
		if field.can_set then
			lines[#lines + 1] = "set_" .. field.name .. " = Method({ " .. index .. ", " .. type .. " }, {})"
		end
	end
	if layout.element == "records" then
		lines[#lines + 1] = "get_handles = Method({}, { List(" .. layout.kind .. ") })"
		lines[#lines + 1] = "set_handles = Method({ List(" .. layout.kind .. ") }, {})"
	elseif not layout.has_addresses then
		lines[#lines + 1] = "part = Method({ Number, Number }, { " .. layout.name .. " })"
		lines[#lines + 1] = "copy = Method({ Number, " .. layout.name .. ", Number, Number }, {})"
	end
	return layout.name .. " = { " .. table.concat(lines, ",\n\t") .. " }"
end

-- The cached analysis of a struct. nil, and why, if Lua can't use it.
function Deriver:shape_of(record)
	--: is(record, Record)
	--: returns(Optional(Shape), String)
	local known = self.shapes[record]
	if known then
		return known, ""
	elseif not record.is_complete or record.trouble or self.objects[record] then
		return nil, record.trouble or "the header doesn't define its fields"
	end
	local name, trouble = self:name_of(record)
	local body, why = c_fields(record)
	if trouble ~= "" or not body then
		return nil, trouble ~= "" and trouble or why or ""
	end
	local is_id = self:claim_about(record.tag, "is_id") ~= nil
	name = is_id and name .. "s" or name
	local new_layout = { name = name, c_name = "@type_" .. name, size = record.size, fields = {}, element = "struct",
		has_addresses = false, constants = {}, size_path = "", kind = "", release = "", unknown = "", starts = "", checks = {},
		orders = self.orders[record.tag] or {} }
	--: is(new_layout, Layout)
	local new = { layout = new_layout, trouble = "", inside = {}, released_unmeasured_fields = {}, record = record, is_open = false }
	--: is(new, Shape)
	-- Its fields can lead back to it, so it's there before they are looked at.
	local shapes = self.shapes
	shapes[record] = new
	local shape = shapes[record]
	local layout = shape.layout
	self.library.layouts[name] = layout
	-- Must precede the declarations for its fields.
	local list = self.library.declarations
	list[#list + 1] = "typedef " .. body .. " " .. layout.c_name .. ";"
	if is_id then
		local field = make.field("id", "id")
		field.path, field.kind, field.can_set, field.is_limited = "", name:sub(1, -2), true, true
		layout.fields[1] = field
	else
		self:add_check(layout, record, "", nil)
		self:add_fields(shape, name, "", record, 0, record.is_union, { { key = record.tag, path = "" } },
			self:any_content(record.tag), nil)
	end
	local starts = self:claim_about(record.tag, "starts_as")
	local first = starts and starts.arguments[2]
	local maker = first and self.header.functions[first.text]
	if first then
		if maker and not maker.is_inline and #(maker.type.params or {}) == 0 and maker.type.to
			and resolve(maker.type.to).record == record then
			layout.starts = "start_" .. first.text
			self:declare("@start_" .. first.text, maker.symbol, layout.c_name, {})
		else
			shape.trouble = "`" .. first.text .. "`, which should initialize a new one, isn't a function of the library that returns one"
		end
	end
	local size, followed
	--: is(size, Optional(Claim)); is(followed, Optional(Claim))
	for _, claim in ipairs(self.by_type[record.tag] or {}) do
		size = claim.name == "has_size_at" and claim or size
		followed = claim.name == "is_followed_by" and claim or followed
	end
	for _, claim in ipairs(self.wrong_by_type[record.tag] or {}) do
		shape.trouble = "the claim " .. claims.serialize(claim) .. " isn't understood"
	end
	local size_path, kind, ending = size and size.arguments[2], followed and followed.arguments[2], followed and followed.arguments[3]
	if size_path and kind and ending then
		-- A struct that contains its own size, followed by handles.
		layout.element = "records"
		layout.size_path = size_path.text:match("%.(.+)$") or ""
		layout.kind = self:number_kind(kind.text, "")
		layout.release = self:released_by(ending.text, nil, "")
		for _, field in ipairs(layout.fields) do
			if #field.values == 1 then
				layout.constants[#layout.constants + 1] = { path = field.path, value = field.values[1] or 0, offset = field.offset }
			end
		end
		layout.has_addresses, layout.unknown, shape.is_open = false, "", false
	end
	self.texts[name] = layout_text(layout, self.field_types)
	return shape, ""
end

-- The name of the memory for the target of a pointer: "Bytes", "Int32s", or that of a struct. nil, and why, if there's
-- none.
function Deriver:memory_name(to, target)
	--: is(to, Type); is(target, Optional(Fact))
	--: returns(Optional(String), String)
	local struct = target ? target.word == "points_to" ? target.rest[1] : nil : nil
	if struct then
		to = self.header:type(struct.text) or self.header:type("struct " .. struct.text) or to
	end
	local resolved = resolve(to)
	local record = resolved.record
	-- With is_plain, C takes even a struct as bytes of any length, such as struct sockaddr.
	if target and target.word == "is_plain" then
		return "Bytes", ""
	elseif resolved.kind == "void" then
		return target and "Bytes" or nil, "no claim says whether there are addresses in what it points to"
	elseif resolved.kind == "record" and record then
		local shape, why = self:shape_of(record)
		if not shape or shape.trouble ~= "" then
			return nil, shape and shape.trouble or why
		end
		return shape.layout.name, ""
	end
	local name = ELEMENTS[c_type(to)]
	return name, name and "" or "it points to something that can't be passed to Lua"
end

-- The same for a parameter or result, where it's required.
function Deriver:memory_at(to, subject)
	--: is(to, Type); is(subject, String)
	--: returns(String)
	local name, why = self:memory_name(to, self:answer(subject, "target"))
	if not name then
		self:lack("`" .. self:show(subject) .. "` can't be passed to Lua: " .. why,
			resolve(to).kind == "void" and "is_plain(it), or points_to(it, \"struct ...\")" or "", subject, nil)
	end
	return name or ""
end

-- Parameters ---------------------------------------------------------------------------------------------------------

-- The index of the parameter that a claim refers to, or 0
local function index_in(fact, position)
	--: is(fact, Fact); is(position, Number)
	--: returns(Number)
	local argument = fact.rest[position]
	return argument and tonumber(argument.text:match("^p(%d+)$") or "") or 0
end

-- How long C uses an argument after the call. is_read: C only reads it. is_result: it's an out parameter
function Deriver:keep(plan, subject, is_read, direction, is_result)
	--: is(plan, Param); is(subject, String); is(is_read, Boolean); is(direction, Optional(Fact)); is(is_result, Boolean)
	--: returns()
	if self.own_field then
		-- Accessing a field runs no code of the library.
		return
	end
	local fact, captured = self:answer(subject, "keeps"), self:answer(subject, "captured")
	local lives, refers = self:answer(subject, "lives"), self:answer(subject, "refers")
	plan.refers = refers ~= nil
	-- Only a type claim can make an argument live forever, because nothing created by Lua does.
	local is_eternal = lives ~= nil and lives.word == "is_static" and lives.tier == 3 and plan.how == "handle"
	if lives and not is_eternal and not is_result then
		self:lack(claims.serialize(lives.claim) .. " is about something that is passed to C", "", subject, { lives.claim })
	end
	if not fact then
		local only = is_read or direction ~= nil and direction.word == "only_writes"
		if not is_eternal and not (is_result and lives) and not (captured and only) then
			-- is_not_captured only says that C keeps no address. C could still end the object, unless it only reads or only writes it.
			self:lack("no claim says whether C keeps or releases `" .. self:show(subject) .. "`",
				"keeps_nothing(it), is_kept_by(it, ...), or releases(it)", subject, nil)
		end
	elseif fact.word == "is_kept_by" then
		local keeper = fact.rest[1]
		plan.keeper = index_in(fact, 1)
		plan.keep = keeper and keeper.text == "result" and "result" or "param"
		if plan.keep == "param" and plan.keeper == 0 then
			self:unsupported("what keeps `" .. self:show(subject) .. "` is neither the result nor a parameter", subject)
		elseif plan.how == "memory" and not is_read then
			self:lack("C may still write to `" .. self:show(subject) .. "` while it keeps it, which isn't supported", "only_reads(it)",
				subject, nil)
		end
	elseif fact.word == "is_kept_in" then
		local at, name = fact.rest[3], (fact.rest[2] or NO_ARGUMENT).text
		plan.keep, plan.keeper, plan.slot = "place", index_in(fact, 1), { of = index_in(fact, 1), name = name, index = index_in(fact, 3) }
		if plan.how ~= "string" and plan.how ~= "bytes" then
			self:unsupported("only a string or bytes that C reads can be kept in a place until something replaces them, and `" .. self:show(subject) .. "` is something else",
				subject)
		elseif #fact.rest > 3 or at and plan.slot.index == 0 then
			self:unsupported(claims.serialize(fact.claim) .. " can only have one parameter as the number of the place", subject)
		end
	elseif fact.word == "is_kept_forever" then
		plan.keep = "forever"
		if plan.how ~= "memory" or plan.nullable then
			self:unsupported("only memory that is always there can be kept forever, and `" .. self:show(subject) .. "` is something else", subject)
		elseif not is_read then
			self:lack("C may still write to `" .. self:show(subject) .. "` while it keeps it, which isn't supported", "only_reads(it)", subject, nil)
		end
	elseif fact.word == "releases" or fact.word == "releases_at" then
		plan.keep, plan.nullable = "release", false
		if (fact.word == "releases_at") ~= plan.is_at then
			self:unsupported(claims.serialize(fact.claim) .. " doesn't fit the type of `" .. self:show(subject) .. "`", subject)
		end
		if plan.how ~= "handle" then
			self:unsupported("the call ends `" .. self:show(subject) .. "`, which isn't a handle", subject)
		end
	end
	if self.enders[self.name] and not subject:find(".", 1, true) and subject ~= "result" and plan.keep ~= "release" then
		-- A claim about another function says that this one ends an object. Without `releases`, the object would still count as alive.
		self:lack("is_released_by names " .. self.name .. " for something, but no claim says that it releases `"
			.. self:show(subject) .. "`", "releases(it)", subject, nil)
	end
	if refers and plan.keep ~= "param" and plan.keep ~= "result" then
		self:unsupported("nothing keeps `" .. self:show(subject) .. "`, but a reference is taken", subject)
	end
end

-- The claims by which a parameter is the length of others.
function Deriver:lengths_for(subject)
	--: is(subject, String)
	--: returns(List(Fact))
	local list = {}
	--: is(list, List(Fact))
	for _, fact in ipairs(self.facts) do
		local first = fact.rest[1]
		if fact.question == "what" and first and first.text == subject and fact.word ~= "has_length_from"
			and fact.word ~= "is_data_for" and fact.word ~= "is_place_in" then
			self.used[fact.claim] = true
			list[#list + 1] = fact
		end
	end
	return list
end

-- Requires a claim that any content of a text or a memory is safe.
function Deriver:check_content(subject)
	--: is(subject, String)
	--: returns()
	local fact = self:answer(subject, "number")
	if not fact then
		self:lack("no claim says whether any content of `" .. self:show(subject) .. "` is safe", "takes_any(it)", subject, nil)
	elseif fact.word ~= "takes_any" then
		self:unsupported("limits on the content of `" .. self:show(subject) .. "` aren't supported", subject)
	end
end

-- Whether the claims say that a number is a pattern of 64 bits instead of a quantity.
function Deriver:allow_bits(type, subject)
	--: is(type, Type); is(subject, String)
	--: returns(Boolean)
	local plan = make.param("number", "")
	local range = self:answer(subject, "number")
	return range ~= nil and range.word == "is_bits" and self:allow(plan, type, subject, function(question)
		return question == "number" and range or nil
	end)
end

function Deriver:callback(type, subject, is_field)
	--: is(type, Type); is(subject, String); is(is_field, Boolean)
	--: returns(Callback, String)
	local pointer = resolve(type)
	local to = pointer.to
	local own = to and resolve(to)
	local label = self:show(subject)
	local answer = make.param("number", label)
	local callback = { type = "", params = {}, answer = 0, keeper = 0, is_through = false, is_during = false, stays = false, has_threads = false, unused = 0 }
	--: is(callback, Callback)
	if not own then
		return callback, ""
	end
	local params, types = own.params or {}, {}
	local arguments = {}
	--: is(types, List(String)); is(arguments, List(String))
	if own.variadic then
		self:unsupported("`" .. label .. "` has a variable number of arguments", subject)
	end
	local pieces_of, unused = passing.create_argument_classifier(self.platform)
	local stacked = {}
	--: is(stacked, List(String))
	for index, param in ipairs(params) do
		local name = param.name or tostring(index)
		local pieces, unpassed, where = pieces_of(param.type)
		local inside = subject .. "." .. name
		local plan = make.param("null", label .. "." .. name)
		local target = resolve(param.type)
		local to_type = target.to
		self:adopt(param.type, inside)
		types[index] = c_type(param.type)
		local text = ""
		if is_number(param.type) then
			plan.how = target.kind == "float" and "float" or "number"
			plan.wide = declarations.size(param.type) == 8 and target.kind ~= "float"
			if target.kind == "boolean" or self:answer(inside, "boolean") then
				plan.how = "boolean"
			end
			-- A number for Lua is always safe, so the claim isn't required.
			self:answer(inside, "number")
			text = plan.how == "boolean" and "Boolean" or "Number"
			if #self:lengths_for(inside) > 0 then
				plan.how, text = "null", ""
			end
			if self:answer(inside, "number") and self:allow_bits(param.type, inside) then
				plan.how, text = "bits", "Number, Number"
			end
		elseif target.kind == "record" and target.record then
			local record = target.record
			local id = record and self:id_of(record)
			local shape, why = nil, ""
			--: is(shape, Optional(Shape))
			if record and not id then
				shape, why = self:shape_of(record)
			end
			if not pieces or not id and (not shape or shape.trouble ~= "" or shape.layout.has_addresses) then
				self:unsupported("`" .. self:show(inside) .. "` can't be passed to Lua: " .. (unpassed or shape and shape.trouble or why
					or "it contains addresses"), inside)
			else
				local list = {}
				--: is(list, List(String))
				for at, piece in ipairs(pieces or {}) do
					list[at] = piece.type
				end
				plan.pieces, types[index] = pieces or {}, table.concat(list, ", ")
				plan.how, plan.kind = id and "id" or "value", id and id.name or ""
				plan.memory = shape and shape.layout.name or ""
				text = id and id.name or plan.memory
				if where == "stack" then
					plan.is_on_stack, types[index] = true, ""
					for _, piece in ipairs(list) do
						stacked[#stacked + 1] = piece
					end
				elseif where == "copy" then
					plan.how, plan.least, types[index] = "memory", 1, "const void *"
				end
				if where ~= "" and id then
					self:unsupported("`" .. self:show(inside) .. "` can't be passed to Lua: an id of more than 16 bytes isn't supported", inside)
				end
			end
		elseif target.kind == "pointer" and to_type and self:answer(inside, "handed") then
			plan.how, text = "handed", "Number"
		elseif target.kind == "pointer" and to_type then
			local what, null = self:answer(inside, "what"), self:answer(inside, "null")
			local kind = not (what and what.word == "is_data_for") and self:kind_at(param.type, inside) or nil
			plan.nullable = not (null and null.word == "never_null")
			if what and what.word == "is_data_for" then
				callback.params[index] = plan
				continue
			end
			local during, lives = self:answer(inside, "during"), self:answer(inside, "lives")
			if lives and lives.word ~= "is_static" or not during and not lives then
				self:lack("no claim says how long `" .. self:show(inside) .. "` is valid", "is_valid_during(it, " .. label .. ")", inside,
					nil)
			end
			if kind then
				plan.how, plan.kind, text = "handle", kind, kind
				plan.is_new = self:answer(inside, "new") ~= nil or lives ~= nil
				-- Required where a function takes such an object.
				self:answer(inside, "order")
			elseif what and what.word == "is_string" then
				plan.how, text, types[index] = "string", "String", "const char *"
			elseif what and (what.word == "is_one" or what.word == "is_length_of" or what.word == "is_size_of"
				or what.word == "has_length") then
				local direction = self:answer(inside, "direction")
				local count = what.rest[1]
				plan.how, plan.least = "memory", 1
				plan.memory = self:memory_at(to_type, inside)
				text = plan.memory
				if what.word == "has_length" and count then
					plan.least = self:value_of(count, inside)
				elseif what.word ~= "is_one" and count then
					for other, one in ipairs(params) do
						if count.text == subject .. "." .. (one.name or tostring(other)) then
							plan.sizes[1] = { of = other, scale = 1 }
						end
					end
					if not plan.sizes[1] or what.word == "is_size_of" and plan.memory ~= "Bytes" then
						self:unsupported("the length of `" .. self:show(inside) .. "` isn't a parameter of the callback that counts its elements",
							inside)
					end
				end
				if direction and direction.word == "only_writes" then
					-- C gets whatever Lua leaves there.
					local content = self:answer(inside, "number")
					if plan.memory ~= "Bytes" or not (content and content.word == "takes_any") then
						self:lack("no claim says that any content of `" .. self:show(inside) .. "` is safe, or it isn't bytes", "takes_any(it)", inside, nil)
					end
					plan.how = "room"
					if not null then
						self:lack("no claim says whether `" .. self:show(inside) .. "`, which the callback fills, is always there", "never_null(it), or may_be_null(it)", inside, nil)
					end
				elseif not to_type.const and not (direction and direction.word == "only_reads") then
					self:lack("no claim says whether C expects the callback to write to `" .. self:show(inside) .. "`",
						"only_reads(it), if the callback only reads it, or only_writes(it)", inside, nil)
				end
			else
				self:lack("no claim says what `" .. self:show(inside) .. "` points to",
					"is_string(it), is_one(it), is_length_of(..., it), or is_data_for(it, " .. label .. ")", inside, nil)
			end
			if plan.nullable then
				text = "Optional(" .. text .. ")"
			end
		else
			self:unsupported("`" .. self:show(inside) .. "` has a type that can't be passed to Lua", inside)
		end
		if plan.how ~= "null" then
			arguments[#arguments + 1] = text
		end
		callback.params[index] = plan
	end
	local result = own.to
	local result_text = ""
	if result and resolve(result).kind ~= "void" then
		result_text = "Number"
		local answers, after = self:answer(subject, "answers"), self:answer(subject, "answer")
		local is_handed = resolve(result).kind == "pointer" and self:answer(subject, "handed") ~= nil
		if is_handed then
			answer.how, answer.hi = "handed", EXACT
			callback.result = answer
		elseif not is_number(result) then
			self:unsupported("`" .. label .. "` returns a type that Lua can't create", subject)
		else
			answer.lo, answer.hi = limits(result)
			if resolve(result).kind == "float" then
				answer.how, answer.lo, answer.hi = "float", -math.huge, math.huge
			elseif is_boolean_type(self, result) then
				answer.how, result_text = "boolean", "Boolean"
			end
			if answers and answers.word == "answers_between" then
				answer.lo = math.max(answer.lo, self:value_of(answers.rest[1] or NO_ARGUMENT, subject))
				answer.hi = math.min(answer.hi, self:value_of(answers.rest[2] or NO_ARGUMENT, subject))
			end
			callback.result = answer
		end
		if not answers then
			self:lack("no claim says whether any answer of `" .. label .. "` is safe", "takes_any_answer(it)", subject, nil)
		end
		local value = after and after.rest[1]
		if not value then
			self:lack("no claim says what C receives if `" .. label .. "` fails", "is_answer_after_error(it, ...)", subject, nil)
		else
			callback.answer = self:value_of(value, subject)
			if answer.how == "handed" and callback.answer ~= 0 then self:unsupported("only NULL can be the answer of `" .. label .. "` after an error", subject) end
		end
	end
	local called = self:answer(subject, "called")
	callback.is_during = called ~= nil and called.word == "is_called_during"
	if called and called.word == "is_called_forever" then
		callback.keeper, callback.stays = FOREVER, is_field
	elseif called and not callback.is_during then
		callback.keeper = index_in(called, 1)
		callback.stays = is_field and (called.rest[1] or NO_ARGUMENT).text == "result"
	end
	local caller = self:answer(subject, "caller")
	callback.has_threads = caller ~= nil and caller.word == "is_called_on_other_threads"
	if self.starts_threads and not callback.is_during and not caller then
		self:lack("no claim says which threads call `" .. label .. "`, and the library starts some",
			"is_called_on_other_threads(it), or is_called_on_same_thread(it)", subject, nil)
	end
	if callback.has_threads and not self.starts_threads then
		self:lack("no claim says when the library starts the threads that call `" .. label .. "`", "starts_threads(...)", subject, nil)
	end
	if callback.keeper == 0 and not callback.is_during and not callback.stays then
		self:lack("no claim says how long C calls `" .. label .. "`", "is_called_until(it, ...) with the parameter that keeps it, or is_called_during(it)",
			subject, nil)
	end
	local through = self:answer(subject, "through")
	if through and (callback.stays and (through.rest[1] or NO_ARGUMENT).text == "result"
		or not callback.stays and index_in(through, 1) == callback.keeper) then
		callback.is_through = true
	elseif through then
		self:unsupported("C calls `" .. label .. "` through a different object than the one that keeps it", subject)
	end
	local passed = {}
	--: is(passed, List(String))
	for index, text in ipairs(types) do
		local plan = callback.params[index]
		if not (plan and plan.is_on_stack) then
			passed[#passed + 1] = text == "" and "void *" or text
		end
	end
	if #stacked > 0 then
		-- Parameters on the stack follow those in registers, so unused registers are declared too.
		local free = unused()
		if not free then
			self:unsupported("`" .. label .. "` gets a struct and something else on the stack, which isn't supported", subject)
		end
		callback.unused = free or 0
		for _ = 1, callback.unused do
			passed[#passed + 1] = "uint64_t"
		end
		for _, piece in ipairs(stacked) do
			passed[#passed + 1] = piece
		end
	end
	types = passed
	local name = "@callback_" .. self.name:gsub("%.", "_") .. "_" .. label:gsub("%.", "_")
	callback.type = name
	local list = self.library.declarations
	list[#list + 1] = "typedef " .. (result and c_type(result) or "void") .. " (*" .. name .. ")("
		.. (#types > 0 and table.concat(types, ", ") or "void") .. ");"
	return callback, "Function({ " .. table.concat(arguments, ", ") .. " }, { " .. result_text .. " })"
end

-- A callback in a struct, which C calls only until the call that receives the struct returns, or until the object that this call
-- returns ends. Its claims are about the field, and names after the field are its parameters.
function Deriver:field_callback(type, struct_name, path)
	--: is(type, Type); is(struct_name, String); is(path, String)
	--: returns(Callback, String)
	local name, is_whole, params, labels = self.name, self.is_whole, self.params, self.labels
	local facts, old_facts, old, used = self.facts, self.old_facts, self.old, self.used
	self.name, self.params, self.labels = struct_name .. "." .. path, {}, { path }
	local own_facts, own_old = {}, {}
	--: is(own_facts, List(Fact)); is(own_old, List(Fact))
	for index, map in ipairs({ self.by_type, self.old_by_type }) do
		local list = index == 1 and own_facts or own_old
		for _, claims_ in pairs(map) do
			for _, claim in ipairs(claims_) do
				local rest, subject = {}, ""
				--: is(rest, List(Argument))
				local word = WORDS[claim.name]
				for at, argument in ipairs(claim.arguments) do
					local own = argument.text:sub(1, #self.name) == self.name and argument.text:sub(#self.name + 1) or nil
					local text = own and (own == "" or own:sub(1, 1) == ".") and "p1" .. own or argument.text
					if word and word.shape:sub(at, at) == "s" then
						subject = text
					else
						rest[#rest + 1] = { kind = argument.kind, text = text, number = argument.number }
					end
				end
				if word and subject:find("^p1%f[^%w]") then
					list[#list + 1] = { word = claim.name, question = word.question, subject = subject, rest = rest, claim = claim, tier = 1 }
				end
			end
		end
	end
	self.facts, self.old_facts, self.old, self.used = own_facts, own_old, {}, {}
	-- Used for the struct.
	self:answer("p1", "null")
	local callback, text = self:callback(type, "p1", true)
	self:check_used()
	-- Facts missing here are missing for the function that takes the struct.
	self.is_whole = is_whole and self.is_whole
	self.name, self.params, self.labels = name, params, labels
	self.facts, self.old_facts, self.old, self.used = facts, old_facts, old, used
	return callback, text
end

-- Checks everything that a struct argument points to. Each address in it needs its own claims.
function Deriver:check_inside(plan, name, subject, prefix)
	--: is(plan, Param); is(name, String); is(subject, String); is(prefix, String)
	--: returns()
	local record
	--: is(record, Optional(Record))
	for one, shape in pairs(self.shapes) do
		if shape.layout.name == name then
			record = one
		end
	end
	local shape = record and self.shapes[record]
	if not shape then
		return
	end
	for _, one in ipairs(shape.released_unmeasured_fields) do
		self:plan_address_written_by_c(plan, shape.record, one.unmeasured_field_path, prefix, subject .. "." .. prefix .. one.unmeasured_field_path, one.unmeasured_field_release, false)
	end
	for _, one in ipairs(shape.inside) do
		local path = prefix .. one.path
		local inside = subject .. "." .. path
		local keeps, direction = self:answer(inside, "keeps"), self:answer(inside, "direction")
		if not (keeps or one.is_free) or keeps and keeps.word ~= "keeps_nothing" then
			self:lack(keeps and "C keeps or releases `" .. self:show(inside) .. "`, which isn't supported"
				or "no claim says whether C keeps `" .. self:show(inside) .. "`", keeps and "" or "keeps_nothing(it)", inside, nil)
		end
		local lifetime = self:answer(inside, "lives") ?? one.type_level_release
		if lifetime then
			self:plan_address_written_by_c(plan, shape.record, one.path, prefix, inside, lifetime, true)
		end
		if not one.is_handle then
			if direction and direction.word == "only_reads" then
				plan.reads[#plan.reads + 1] = path
			end
			local layout = self.library.layouts[one.memory]
			if PLAIN[one.memory] and not (direction and direction.word == "only_writes") then
				self:check_content(inside)
			elseif layout and layout.unknown ~= "" then
				self:unsupported("C may read `" .. self:show(inside) .. "`: " .. layout.unknown, inside)
			end
			if one.memory ~= name then
				self:check_inside(plan, one.memory, subject, path .. ".")
			else
				self:unsupported("`" .. self:show(inside) .. "` refers to another struct of its own type, which isn't supported", inside)
			end
		end
	end
end

-- A field of a struct into which C writes the address of new memory: is_released_by(it, f). f is called with the address right after the
-- call. is_measured: a claim says how long the memory is, and Lua gets a copy.
function Deriver:plan_address_written_by_c(plan, struct_record, field_path, prefix, subject, lifetime, is_measured)
	--: is(plan, Param); is(struct_record, Record); is(field_path, String); is(prefix, String); is(subject, String); is(lifetime, Fact); is(is_measured, Boolean)
	--: returns()
	local release, layout = lifetime.rest[1], self.library.layouts[plan.memory]
	local is_nullable_field = false
	for _, field in ipairs(layout and layout.fields or {}) do
		is_nullable_field = is_nullable_field or field.name == field_path and field.how == (is_measured and "memory" or "null") and field.nullable
	end
	if not is_measured and not plan.writes then
		-- It's NULL before the call, because Lua can't set it, and stays so.
		return
	elseif lifetime.word ~= "is_released_by" or not release or prefix ~= "" or not is_nullable_field then
		self:unsupported(claims.serialize(lifetime.claim) .. (is_measured and " is only supported for a field that may be NULL and has a length, in a struct that is passed itself"
			or " is only supported for a field that may be NULL, in a struct that is passed itself"), subject)
		return
	end
	local pointer_field_type = follow({ kind = "record", size = 0, unsigned = false, variadic = false, const = false, record = struct_record }, field_path)
	local symbol = self:released_by(release.text, pointer_field_type, subject)
	plan.addresses_written_by_c[#plan.addresses_written_by_c + 1] = { written_field_name = field_path, release_function_symbol = symbol, is_copied_for_lua = is_measured }
end

-- Whether a pointer must be NULL: is_one_of(it, NULL).
function Deriver:is_left_out(subject)
	--: is(subject, String)
	--: returns(Boolean)
	for _, fact in ipairs(self.facts) do
		if fact.subject == subject and fact.word == "is_one_of" and (fact.rest[1] or NO_ARGUMENT).text == "NULL" then
			return true
		end
	end
	return false
end

-- That takes precedence over all other claims about it.
function Deriver:leave_out(plan, subject)
	--: is(plan, Param); is(subject, String)
	--: returns()
	local values = self:answer(subject, "values")
	if not plan.nullable or values and #values.rest ~= 1 then
		self:unsupported("`" .. plan.label .. "` can only be omitted if it may be NULL, and has no other value: may_be_null(it)", subject)
	end
end

-- A pointer parameter. Returns its plan and its type in Lua, "" if Lua doesn't pass it.
function Deriver:pointer(param, subject)
	--: is(param, Param_); is(subject, String)
	--: returns(Param, String)
	local plan = make.param("null", self:show(subject))
	local target = resolve(param.type)
	local to = target.to
	plan.type = "void *"
	if not to then
		self:unsupported("`" .. plan.label .. "` has a type that can't be passed to Lua", subject)
		return plan, ""
	end
	local element = resolve(to)
	local null = self:answer(subject, "null")
	plan.nullable = null ~= nil and null.word == "may_be_null"
	if element.kind == "function" then
		if self:is_left_out(subject) then
			self:leave_out(plan, subject)
			return plan, ""
		elseif plan.nullable and not self:answer(subject, "called") then
			-- Without a claim about when C calls it, an optional callback is always NULL.
			return plan, ""
		end
		local callback, text = self:callback(param.type, subject, false)
		plan.how, plan.callback, plan.type, plan.nullable = "callback", callback, callback.type, false
		return plan, text
	end
	local what, direction = self:answer(subject, "what"), self:answer(subject, "direction")
	if self:is_left_out(subject) then
		self:leave_out(plan, subject)
		return plan, ""
	elseif what and what.word == "is_data_for" then
		-- Lua functions are closures, so the data pointer isn't needed.
		return plan, ""
	elseif self:answer(subject, "handed") and element.kind == "void" then
		plan.how, plan.hi, plan.nullable = "handed", EXACT, false
		return plan, "Number"
	end
	-- `const` in the header counts as a claim by the library.
	local is_read = to.const or element.const or direction ~= nil and direction.word == "only_reads"
	local kind = self:kind_at(param.type, subject)
	if self:answer(subject, "advances") then
		return self:derive_forward_moving_pointer_parameter(plan, to, what, direction, subject)
	elseif what and (what.word == "is_length_at" or what.word == "is_length_of") and self:is_output_for_caller_freed_memory(subject) then
		-- C writes the address of memory that the caller frees. Deriver:results copies it.
		plan.how, plan.least, plan.type, plan.nullable = "place", 1, "void *", false
		if not (direction and direction.word == "only_writes") then
			self:lack("`" .. plan.label .. "` isn't an address that C only writes", "only_writes(it)", subject, nil)
		end
		self:keep(plan, subject, false, direction, true)
		return plan, ""
	end
	if element.kind == "pointer" then
		for _, fact in ipairs(self.facts) do
			plan.is_at = plan.is_at or fact.subject == subject and fact.word == "releases_at"
		end
		kind = plan.is_at and self:kind_at(to, subject) or nil
		if plan.is_at then
			self:adopt(to, subject)
		end
		is_read = is_read and not plan.is_at
	end
	local lengths = self:lengths_for(subject)
	plan.writes = not is_read
	local lives, record = self:answer(subject, "lives"), element.record
	if kind and record and lives and lives.word == "is_released_by" and direction and direction.word == "only_writes" then
		-- C initializes an object in a struct that the caller provides. It's in our memory, at a fixed address while the handle exists.
		plan.how, plan.least, plan.nullable = "place", 1, false
		plan.type = self:own_type(record, kind, subject)
		self:answer(subject, "order")
		self:keep(plan, subject, false, direction, true)
		return plan, ""
	elseif kind then
		plan.how, plan.kind = "handle", kind
		local order, ready = self:answer(subject, "order"), self:answer(subject, "ready")
		if not order or order.word == "needs_order" and not ready then
			self:lack("no claim says whether `" .. plan.label .. "` can be used in any state",
				"takes_any_order(" .. kind .. ") for all functions, or is_always_ready(it) after needs_order(" .. kind .. ")", subject, nil)
		end
		self:keep(plan, subject, is_read, direction, false)
		return plan, plan.nullable and "Optional(" .. kind .. ")" or kind
	elseif #lengths > 0 then
		-- An in/out length: the capacity before the call, and the count after it.
		plan.type, plan.nullable = c_type(to), false
		plan.lo, plan.hi = limits(to)
		plan.how, plan.least = "place", 1
		for _, length in ipairs(lengths) do
			local of = tonumber(length.subject:match("^p(%d+)$") or "") or 0
			if length.word ~= "is_length_at" and length.word ~= "is_size_at" or not is_number(to) then
				self:unsupported("`" .. plan.label .. "` is an address, not a length", subject)
			elseif of > 0 and not self:is_output_for_caller_freed_memory(length.subject) then
				plan.how = "count"
				-- The wrapper counts the elements that Lua sees, which are bytes with is_plain.
				local memory, target = self:find_type_counted_by_length_parameter(of), self:answer(length.subject, "target")
				local is_one_byte = memory and declarations.size(memory) == 1
				local is_bytes = target ~= nil and target.word == "is_plain"
				if not is_one_byte and is_bytes ~= (length.word == "is_size_at") then
					self:unsupported("`" .. plan.label .. "` can't be the length that " .. claims.serialize(length.claim) .. " says", subject)
				end
				local known = plan.sizes[1]
				if known and known.of ~= of then
					self:unsupported("`" .. plan.label .. "` is the length of two memories, which isn't supported", subject)
				end
				plan.sizes[1] = { of = of, scale = 1 }
			end
		end
		local wrong = plan.how == "count" and "only_writes" or plan.how == "place" and "reads_and_writes" or ""
		if direction and (direction.word == wrong or direction.word == "only_reads") or not direction and to.const then
			self:unsupported("what C does with `" .. plan.label .. "` doesn't fit the claim that it has a length", subject)
		end
		self:keep(plan, subject, false, direction, false)
		return plan, ""
	elseif not what then
		self:lack("no claim says what `" .. plan.label .. "` points to", element.size == 1 and element.kind == "integer"
			and "is_string(it), is_length_of(..., it), has_length(it, ...), or is_one(it)"
			or "is_length_of(..., it), has_length(it, ...), or is_one(it)", subject, nil)
		self:keep(plan, subject, is_read, direction, false)
		return plan, ""
	end
	local count_argument = what.word == "has_length" ? what.rest[1] : nil
	local count = count_argument and self:value_of(count_argument, subject) or 1
	local declared_count = param.count or 0
	if declared_count > ((what.word == "has_length" or what.word == "is_one") and count or 0) then
		-- C compilers ignore the count of an array parameter, but the library's author states with it how much the function uses.
		self:lack("the header declares `" .. plan.label .. "` with " .. declared_count .. " elements, and no claim says that it has as many",
			"has_length(it, " .. declared_count .. ")", subject, nil)
	end
	if what.word == "is_string" then
		plan.how, plan.type = "string", "const char *"
		if not is_read or element.size ~= 1 then
			self:lack("no claim says that C doesn't write to `" .. plan.label .. "`", "only_reads(it)", subject, nil)
		end
		self:check_content(subject)
		self:keep(plan, subject, is_read, direction, false)
		return plan, plan.nullable and "Optional(String)" or "String"
	end
	if what.word == "is_list_of_strings" then
		plan.how, plan.type = "strings", "const char *const *"
		local text = resolve(to).to
		if not text or resolve(text).size ~= 1 then
			self:unsupported("`" .. plan.label .. "` isn't a list of strings in the header", subject)
		elseif not (direction and direction.word == "only_reads") then
			-- `const` in the header may only apply to the list and not to the texts.
			self:lack("no claim says that C doesn't write to `" .. plan.label .. "`", "only_reads(it)", subject, nil)
		end
		self:check_content(subject)
		self:keep(plan, subject, is_read, direction, false)
		if plan.keep ~= "nothing" then
			self:unsupported("C keeps the list `" .. plan.label .. "`, which isn't supported", subject)
		end
		return plan, plan.nullable and "Optional(List(String))" or "List(String)"
	elseif what.word == "has_length_from" then
		self:unsupported("a length that another function gives is only supported for results", subject)
	end
	local origin, sealed = self:answer(subject, "origin"), self:answer(subject, "sealed")
	local maker = origin and origin.rest[1]
	if maker then
		plan.origin = maker.text
		if not self.header.functions[maker.text] or not is_read then
			self:unsupported("`" .. plan.label .. "` can't be what `" .. maker.text .. "` wrote", subject)
		end
	end
	if sealed then
		plan.is_sealed = true
		if is_read or not self.gives or not is_number(self.gives) then
			self:unsupported("`" .. plan.label .. "` can only be sealed if C writes it and returns its length", subject)
		end
	end
	local number_kind = is_number(to) and self:answer(subject, "handle") or nil
	local text_type = element.to
	if what.word == "is_string_at" then
		plan.how, plan.least, plan.type, plan.nullable = "place", 1, "const char *", false
		if not text_type or resolve(text_type).size ~= 1 or not (direction and direction.word == "only_writes") then
			self:lack("`" .. plan.label .. "` isn't an address that a string is only written to", "only_writes(it)", subject, nil)
		end
		self:keep(plan, subject, false, direction, true)
		return plan, ""
	end
	if what.word == "is_place_in" then
		plan.how, plan.least, plan.type, plan.nullable = "place", 1, "const char *", false
		if element.kind ~= "pointer" or not (direction and direction.word == "only_writes") then
			self:lack("`" .. plan.label .. "` isn't an address that C only writes", "only_writes(it)", subject, nil)
		end
		self:keep(plan, subject, false, direction, true)
		return plan, ""
	end
	if not is_read and (what.word == "is_one" and (is_number(to) or element.kind == "pointer") or number_kind) then
		-- An out parameter for numbers or handles. Deriver:results handles the values.
		plan.least, plan.type = count, c_type(to)
		self:keep(plan, subject, false, direction, true)
		if plan.keep ~= "nothing" then
			self:unsupported("C keeps the place `" .. plan.label .. "`, which isn't supported", subject)
		end
		plan.nullable = false
		if direction and direction.word == "only_writes" or element.kind == "pointer" and self:answer(subject, "before") then
			plan.how = "place"
			return plan, ""
		end
		if number_kind or not is_number(to) or not self:allow(plan, to, subject, function(question)
			return self:answer(subject, question)
		end) or plan.how ~= "number" and plan.how ~= "float" then
			self:lack("no claim says what C expects in `" .. plan.label .. "`",
				"only_writes(it) if nothing, or is_between(it, ...) or takes_any(it)", subject, nil)
		end
		plan.how = "exchange"
		return plan, "Number"
	end
	plan.how, plan.least = "memory", (what.word == "is_one" or what.word == "has_length") and count or 0
	plan.memory = self:memory_at(to, subject)
	plan.is_read = not (direction and direction.word == "only_writes")
	local layout = self.library.layouts[plan.memory]
	for _, shape in pairs(self.shapes) do
		if shape.layout == layout and shape.is_open then
			self:unsupported("no claim says how much memory C reads or writes at `" .. plan.label .. "`", subject)
		end
	end
	if layout and plan.is_read and layout.unknown ~= "" then
		self:lack("C may read all of `" .. plan.label .. "`: " .. layout.unknown, "only_writes(it), or a claim about the field", subject,
			nil)
	elseif plan.is_read and PLAIN[plan.memory] and plan.origin == "" then
		self:check_content(subject)
	end
	self:check_inside(plan, plan.memory, subject, "")
	local kept_ = self:answer(subject, "keeps")
	if kept_ and kept_.word == "is_kept_in" and plan.memory == "Bytes" and is_read then
		-- A String can't change, whatever happens until C lets go of it.
		plan.how, plan.type = "bytes", "const char *"
		self:keep(plan, subject, is_read, direction, false)
		return plan, plan.nullable and "Optional(String)" or "String"
	end
	self:keep(plan, subject, is_read, direction, false)
	local has_others = false
	for _, field in ipairs(layout and layout.fields or {}) do has_others = has_others or field.memory ~= "" or field.how == "string" or field.how == "handle" or field.how == "owner" end
	if layout and layout.has_addresses and plan.keep ~= "nothing" and (plan.keep ~= "forever" or has_others) then
		self:unsupported("C keeps `" .. plan.label .. "`, which has addresses, and that isn't supported", subject)
	end
	plan.is_read = plan.is_read and (layout ~= nil or plan.memory == "Floats" or plan.memory == "Doubles")
	local text = plan.memory == "Bytes" and is_read and "View" or plan.memory
	return plan, plan.nullable and "Optional(" .. text .. ")" or text
end

-- Whether a parameter is the address of a pointer into which C writes memory that the caller frees.
function Deriver:is_output_for_caller_freed_memory(subject)
	--: is(subject, String)
	--: returns(Boolean)
	local own = self.params[tonumber(subject:match("^p(%d+)$") or "") or 0]
	local to = own and resolve(own.type).to
	if not to or resolve(to).kind ~= "pointer" or self:kind_at(to, subject) then
		return false
	end
	local lives = self:answer(subject, "lives")
	return lives ~= nil and lives.word == "is_released_by"
end

-- The type that the length of a parameter counts: what it points to, or, if C moves the pointer there forward, what that one points to.
function Deriver:find_type_counted_by_length_parameter(index)
	--: is(index, Number)
	--: returns(Optional(Type))
	local own = self.params[index]
	local to = own and resolve(own.type).to
	if to and self:answer("p" .. index, "advances") then
		return resolve(to).to
	end
	return to
end

-- moves_pointer_forward(p): p is the address of a pointer into a text that C only reads and doesn't keep. C moves that pointer forward, at most to
-- the end. In Lua it's the text and how many bytes of it are behind the pointer, and the new number is a result.
function Deriver:derive_forward_moving_pointer_parameter(plan, to, what, direction, subject)
	--: is(plan, Param); is(to, Type); is(what, Optional(Fact)); is(direction, Optional(Fact)); is(subject, String)
	--: returns(Param, String)
	plan.how, plan.type, plan.least, plan.nullable = "position_in_string", "const char *", 1, false
	local pointer = resolve(to)
	local text = pointer.kind == "pointer" and pointer.to or nil
	local is_bytes = what ~= nil and (what.word == "is_length_of" or what.word == "is_size_of" or what.word == "is_length_at"
		or what.word == "is_size_at")
	if not text or resolve(text).size ~= 1 and not (resolve(text).kind == "void" and self:answer(subject, "target")) then
		self:unsupported("`" .. plan.label .. "` isn't the address of a pointer to bytes in the header", subject)
	elseif not (text.const or resolve(text).const) and not (direction and direction.word == "only_reads") then
		self:lack("no claim says that C doesn't write where `" .. plan.label .. "` points", "only_reads(it)", subject, nil)
	end
	if direction and direction.word == "only_writes" then
		self:unsupported("C reads the pointer in `" .. plan.label .. "`, so it doesn't only write it", subject)
	end
	if not what or not is_bytes and what.word ~= "is_string" then
		self:lack("no claim says how far C may read from `" .. plan.label .. "`", "is_string(it), or is_length_of(..., it), is_length_at(..., it)",
			subject, nil)
	end
	plan.has_separate_length_parameter = is_bytes
	self:check_content(subject)
	self:keep(plan, subject, true, direction, false)
	if plan.keep ~= "nothing" then
		self:unsupported("C keeps `" .. plan.label .. "`, which it moves forward, and that isn't supported", subject)
	end
	return plan, "String, Number"
end

-- A struct that C takes by value.
function Deriver:value(plan, record, subject)
	--: is(plan, Param); is(record, Record); is(subject, String)
	--: returns(Param, String)
	local id = self:id_of(record)
	local null = self:answer(subject, "null")
	if id then
		plan.how, plan.kind, plan.type, plan.nullable = "id", id.name, id.type, null ~= nil and null.word == "may_be_null"
		return plan, plan.nullable and "Optional(" .. id.name .. ")" or id.name
	end
	local shape, why = self:shape_of(record)
	if not shape or shape.trouble ~= "" or shape.is_open then
		self:unsupported("`" .. plan.label .. "` can't be passed to Lua: " .. (shape and shape.trouble or why), subject)
		return plan, ""
	end
	local layout = shape.layout
	plan.how, plan.memory, plan.type, plan.least, plan.is_read = "value", layout.name, layout.c_name, 1, true
	if layout.unknown ~= "" then
		self:lack("C may read all of `" .. plan.label .. "`: " .. layout.unknown, "a claim about the field", subject, nil)
	end
	self:check_inside(plan, plan.memory, subject, "")
	return plan, plan.memory
end

function Deriver:parameter(index, param)
	--: is(index, Number); is(param, Param_)
	--: returns(Param, String)
	local subject = "p" .. index
	local target = resolve(param.type)
	local own_index = self.own_field and not (self.own_field.is_set) and self.own_field.indexes[index - 1] or nil
	if own_index then
		local plan = make.param("number", self:show(subject))
		plan.hi = own_index.length ~= "" and 2 ^ 31 - 1 or own_index.count - 1
		return plan, "Number"
	end
	local part = self:answer(subject, "part")
	if part then
		return self:part(index, param, part)
	end
	self:adopt(param.type, subject)
	if target.kind == "pointer" or target.kind == "array" then
		return self:pointer(param, subject)
	end
	local plan = make.param("number", self:show(subject))
	plan.type = c_type(param.type)
	if target.kind == "record" and target.record then
		return self:value(plan, target.record, subject)
	elseif not is_number(param.type) then
		self:unsupported("`" .. plan.label .. "` has a type that can't be passed to Lua", subject)
		return plan, ""
	end
	plan.lo, plan.hi = limits(param.type)
	local lengths, case, handle = self:lengths_for(subject), self:answer(subject, "case"), self:answer(subject, "handle")
	for _, fact in ipairs(self.facts) do
		if handle and fact.subject == subject and fact.question == "number" and overrules(fact, handle) then
			-- Any number is accepted, not only one with a handle.
			table.remove(self.facts, index_of(self.facts, handle))
			handle = nil
			break
		end
	end
	local kind = handle and handle.rest[1]
	if kind then
		plan.how, plan.kind = "handle", self:number_kind(kind.text, subject)
		self:keep(plan, subject, false, nil, false)
		local leads = self:answer(subject, "leads")
		if plan.keep ~= "release" and not leads then
			self:lack("no claim says whether C writes through `" .. plan.label .. "`",
				"writes_to(it), or never_writes_to(it)", subject, nil)
		end
		plan.leads = leads ~= nil and leads.word == "writes_to"
		return plan, kind.text
	elseif #lengths > 0 then
		local range = self:answer(subject, "number")
		if range and range.word == "is_between" then
			self:allow(plan, param.type, subject, function(question)
				return question == "number" and range or nil
			end)
		end
		plan.how = "length"
		for _, length in ipairs(lengths) do
			local of = tonumber(length.subject:match("^p(%d+)$") or "") or 0
			local memory = self:find_type_counted_by_length_parameter(of)
			local fact = self:answer(length.subject, "target")
			local struct = fact ? fact.word == "points_to" ? fact.rest[1] : nil : nil
			local pointed = struct and (self.header:type(struct.text) or self.header:type("struct " .. struct.text)) or memory
			local is_bytes = fact ~= nil and fact.word == "is_plain"
			local size = pointed and not is_bytes and declarations.size(pointed) or 1
			local scale = length.word == "is_size_of" and size or 1
			local is_known = false
			for _, one in ipairs(plan.sizes) do
				is_known = is_known or one.of == of and one.scale == scale
			end
			if not is_known then
				plan.sizes[#plan.sizes + 1] = { of = of, scale = scale }
			end
			if length.word == "is_length_at" or length.word == "is_length_of"
				and (struct or is_bytes and memory and resolve(memory).kind == "record") then
				self:unsupported("`" .. plan.label .. "` can't be the length that " .. claims.serialize(length.claim) .. " says", subject)
			end
		end
		return plan, ""
	end
	local is_allowed = self:allow(plan, param.type, subject, function(question)
		return self:answer(subject, question)
	end)
	if case and plan.how == "flags" then
		for _, argument in ipairs(case.rest) do
			local mask = self:value_of(argument, subject)
			local is_there = false
			for _, one in ipairs(plan.masks) do
				is_there = is_there or one == mask
			end
			if not is_there then
				self:unsupported("the flags don't include " .. argument.text .. ", which defines this case", subject)
			end
			plan.required = bit.bor(plan.required, mask)
		end
		plan.required = plan.required % 2 ^ 32
		return plan, "Number"
	elseif case then
		local constant = case.rest[1]
		plan.how = "constant"
		plan.lo = constant and self:value_of(constant, subject) or 0
		if #case.rest ~= 1 then
			self:unsupported("a case can only have several constants if they're flags", subject)
		end
		return plan, ""
	elseif not is_allowed and self:answer(subject, "below") then
		plan.lo = math.max(plan.lo, 0)
	elseif not is_allowed then
		self:lack("no claim says which numbers are safe for `" .. plan.label .. "`", NUMBER_ANSWERS, subject, nil)
	end
	local threads = self:answer(subject, "threads")
	local most = threads and threads.rest[1]
	if most then
		plan.threads = self:value_of(most, subject)
	end
	return plan, plan.how == "boolean" and "Boolean" or plan.how == "bits" and "Number, Number" or "Number"
end

-- Results ------------------------------------------------------------------------------------------------------------

-- Sets who ends an object or a number returned by C in `result`. type: nil for a descriptor
function Deriver:owned_by(result, type, params, subject)
	--: is(result, Result); is(type, Optional(Type)); is(params, List(Param)); is(subject, String)
	--: returns()
	local lives = self:answer(subject, "lives")
	local first = lives and lives.rest[1]
	local new = self:answer(subject, "new")
	result.is_new = new ~= nil
	result.except = new and new.word == "is_new_or_kept_by" and index_in(new, 1) or 0
	local other = params[result.except]
	if new and new.word == "is_new_or_kept_by" and not (other and other.how == "handle" and not other.nullable
		and other.keep ~= "release" and type) then
		self:unsupported(claims.serialize(new.claim) .. " isn't about an object that can't be NULL", subject)
	end
	for index, param in ipairs(params) do
		if param.keep == "result" and subject == (param.keeper > 0 and "p" .. param.keeper or "result") then
			result.needs[#result.needs + 1] = index
		end
	end
	if lives and lives.word == "is_released_by" and first then
		result.release = self:released_by(first.text, type, subject)
		if #result.needs > 0 and not result.is_new then
			local kept = params[result.needs[1] or 0]
			self:lack("no claim says that the caller is the only owner of the result, which keeps `" .. (kept and kept.label or "") .. "`",
				"is_new(it), or is_new_or_kept_by(it, ...)", subject, nil)
		end
	elseif lives and lives.word == "points_into" then
		self:lies_in(result, lives, params, subject)
	elseif lives and lives.word == "is_static" and type and #result.needs == 0 then
		return
	else
		self:lack(lives and claims.serialize(lives.claim) .. " isn't enough for an object, which can't be copied"
			or "no claim says who releases what C returns in `" .. self:show(subject) .. "`",
			"is_released_by(it, ...), points_into(it, ...), or is_static(it)", subject, nil)
	end
	if result.is_new and result.release == "" then
		self:unsupported("`" .. self:show(subject) .. "` is new, but Lua doesn't own it", subject)
	end
end

-- For a result that is valid as long as a parameter.
function Deriver:lies_in(result, fact, params, subject)
	--: is(result, Result); is(fact, Fact); is(params, List(Param)); is(subject, String)
	--: returns()
	local index = index_in(fact, 1)
	local param = params[index]
	if not param or param.nullable or param.keep == "release"
		or param.how ~= "handle" and param.how ~= "memory" and param.how ~= "string" then
		self:unsupported("what `" .. self:show(subject) .. "` points into isn't an object or memory that can't be NULL", subject)
	else
		result.owners[1] = index
	end
end

-- A returned address.
function Deriver:returned_pointer(type, params, failure)
	--: is(type, Type); is(params, List(Param)); is(failure, Failure)
	--: returns(Result, String)
	local subject = "result"
	local result = make.create_result("window", 0)
	local target = resolve(type)
	local to = target.to
	result.type = "void *"
	local null = self:answer(subject, "null")
	result.nullable = not (null and null.word == "never_null") and failure.how ~= "null" and failure.how ~= "object"
	if to and resolve(to).kind == "void" and self:answer(subject, "handed") then
		result.how, result.nullable = "handed", false
		return result, "Number"
	end
	local kind = self:kind_at(type, subject)
	if kind then
		result.how, result.kind = "handle", kind
		self:answer(subject, "order")
		self:owned_by(result, type, params, subject)
		return result, kind
	end
	local what, lives, same = self:answer(subject, "what"), self:answer(subject, "lives"), self:answer(subject, "same")
	local first = lives and lives.rest[1]
	local text = ""
	-- With is_same, the result is the memory that was passed in, and is_released_by only applies without it.
	-- Memory that the caller has to free is copied and freed right after the call, so Lua never holds C's address.
	local release = lives and lives.word == "is_released_by" and first and not same and first.text or nil
	if release and not self:kind_at(type, subject) then
		self:require_new_to_free(subject)
	end
	local own = self.own_field
	if own and (own.length ~= "" or own.count > 0) and to then
		-- It's copied immediately, so its lifetime doesn't matter.
		result.how, result.length_call, result.nullable = "copy", own.length, true
		result.factor_call, result.less, result.times = own.times, own.less, own.count
		result.memory = self:memory_at(to, subject)
		local layout = self.library.layouts[result.memory]
		if layout and layout.has_addresses then
			self:unsupported("the result contains addresses, which isn't supported", subject)
		end
		return result, result.memory
	end
	if not to then
		self:unsupported("the result has a type that can't be passed to Lua", subject)
	elseif not what then
		self:lack("no claim says what the result points to",
			"is_string(it), is_length_at(..., it), has_length(it, ...), or is_one(it)", subject, nil)
	elseif not lives and not ((same or own) and what.word == "is_string") then
		self:lack("no claim says how long the result is valid",
			"points_into(it, ...), is_valid_until(it, ...), or is_static(it)", subject, nil)
	elseif what.word == "is_string" then
		result.how, result.type, text = "string", "const char *", "String"
		if resolve(to).size ~= 1 then
			self:unsupported("the result isn't a string in the header", subject)
		end
		if release then
			result.freed = self:released_by(release, type, subject)
		end
	else
		local length = what.rest[1]
		result.memory = self:memory_at(to, subject)
		text = result.memory
		result.how = (release or lives and lives.word == "is_valid_until") and "copy" or "window"
		if release then
			result.freed = self:released_by(release, type, subject)
		end
		if lives and lives.word == "points_into" then
			self:lies_in(result, lives, params, subject)
		end
		if what.word == "is_length_at" and length then
			result.length = tonumber(length.text:match("^p(%d+)$") or "") or 0
			local place = params[result.length]
			if not place or place.how ~= "place" then
				self:unsupported("the length of the result isn't in an output parameter of its own", subject)
			end
		elseif what.word == "has_length" and length then
			result.times = self:value_of(length, subject)
		elseif what.word == "has_size_at" and length then
			result.how, result.size_field = "copy", length.text
		elseif what.word == "has_length_from" and length then
			result.length = index_in(what, 2)
			local param, own = params[result.length], self.params[result.length]
			local target = own and resolve(own.type)
			local record = target and (target.to and resolve(target.to).record or target.record) or nil
			local others = {}
			--: is(others, List(Param_))
			for at = 3, #what.rest do
				local index = index_in(what, at)
				local other, plan = self.params[index], params[index]
				if not other or not plan or plan.how ~= "number" and plan.how ~= "choice" then
					self:unsupported(claims.serialize(what.claim) .. " can only pass on numbers after the object", subject)
				else
					others[#others + 1], result.length_with[#result.length_with + 1] = other, index
				end
			end
			result.length_call = self:asked(length.text, record, subject, others)
			if not param or param.how ~= "handle" and param.how ~= "id" or param.nullable or param.keep == "release" or result.how ~= "copy" then
				self:unsupported(claims.serialize(what.claim) .. " is only supported for an object that is a parameter, and a result that is copied", subject)
			end
			result.is_sealed = self:answer(subject, "sealed") ~= nil
			if result.memory == "Bytes" and to.const and not result.is_sealed then
				-- Copied anyway, and nobody can write to it.
				result.how, text = "text", "String"
			end
		elseif what.word == "has_length_from_both" and length then
			-- The length is the product, such as of the bytes of a row and the rows.
			result.length = index_in(what, 3)
			local param, own = params[result.length], self.params[result.length]
			local target = own and resolve(own.type)
			local record = target and target.to and resolve(target.to).record or nil
			result.length_call = self:asked(length.text, record, subject)
			result.factor_call = self:asked((what.rest[2] or NO_ARGUMENT).text, record, subject)
			if not param or param.how ~= "handle" or param.nullable or result.how ~= "window" then
				self:unsupported(claims.serialize(what.claim) .. " is only supported for an object that is a parameter, and that the result lies in", subject)
			end
		elseif what.word ~= "is_one" then
			self:unsupported("the length of the result isn't in an output parameter of its own", subject)
		end
		local layout = self.library.layouts[result.memory]
		if release and layout and layout.has_addresses then
			self:unsupported("the result contains addresses of memory that may be freed with it, which isn't supported", subject)
		end
		if result.how == "window" and layout and layout.has_addresses then
			-- Lua could write addresses into memory that belongs to the library.
			self:unsupported("the result contains addresses, which isn't supported", subject)
		end
		for _, shape in pairs(self.shapes) do
			if shape.layout == layout and shape.is_open and result.size_field == "" then
				self:unsupported("no claim says how large the result is", subject)
			end
		end
		if text == "Bytes" and result.how == "window" then
			text = "View"
		end
	end
	return result, text
end

function Deriver:failure(type, has_places)
	--: is(type, Type); is(has_places, Boolean)
	--: returns(Failure)
	local failure = { how = "never", value = 0, name = "" }
	--: is(failure, Failure)
	local target = resolve(type)
	local fact = self:answer("", "failure")
	if target.kind == "void" or self.own_field then
		return failure
	elseif not fact then
		-- For a Boolean, an enum or an id, a failure is visible in the result itself.
		local record = target.record
		local is_id = target.kind == "record" and record ~= nil and self:id_of(record) ~= nil
		if has_places or target.kind ~= "enum" and not is_id and not is_boolean_type(self, type) then
			self:lack("no claim says which result means failure", "is_failure(...), or never_fails()", "result", nil)
		end
		return failure
	end
	local argument = fact.rest[1]
	if fact.word == "gives_error_number" then
		failure.how = "error"
		if target.kind ~= "integer" and target.kind ~= "enum" or target.size ~= 4 or self:answer("", "errno") then
			self:unsupported("the result isn't an error code, or not the only one", "result")
		end
		return failure
	elseif fact.word == "is_failure_below" and argument then
		failure.how, failure.value = "below", self:value_of(argument, "result")
		if target.kind ~= "integer" and target.kind ~= "enum" or target.unsigned or self:answer("", "errno") then
			self:unsupported("the result isn't an error code, or not the only one", "result")
		end
		return failure
	elseif fact.word ~= "is_failure" or not argument then
		return failure
	elseif argument.kind == "call" then
		local fn = self.header.functions[argument.text]
		local is_same, never_fails = false, false
		for _, claim in ipairs(fn and self.by_subject[argument.text] or {}) do
			is_same = is_same or claim.name == "is_always_same"
			never_fails = never_fails or claim.name == "never_fails"
		end
		if not fn or not is_same or not never_fails or #(fn.type.params or {}) > 0 or target.kind ~= "pointer" then
			self:unsupported("no claim says that `" .. argument.text .. "()` always gives the same object, and never fails",
				"result")
		end
		failure.how, failure.name = "object", argument.text
		self.library.empties[argument.text] = "empty_" .. argument.text
		self:declare("@empty_" .. argument.text, fn and fn.symbol or "", "void *", {})
	elseif target.kind == "pointer" then
		failure.how = "null"
		if argument.text ~= "NULL" then
			self:unsupported("a failure that is an address, as " .. claims.serialize(fact.claim) .. " says, isn't supported", "result")
		end
	else
		failure.how, failure.value = "value", self:value_of(argument, "result")
		if target.unsigned and failure.value < 0 then
			if target.size == 8 then
				self:unsupported("a failure value of -1 in an unsigned 64-bit integer isn't supported", "result")
			end
			failure.value = failure.value + 2 ^ (target.size * 8)
		end
	end
	return failure
end

-- Functions ----------------------------------------------------------------------------------------------------------

-- Declares the type of an object whose struct is in our own memory.
function Deriver:own_type(record, name, subject)
	--: is(record, Record); is(name, String); is(subject, String)
	--: returns(String)
	local type = "@type_" .. name
	local body, why = c_fields(record)
	if not body then
		self:unsupported("`" .. self:show(subject) .. "` can't be in Lua's memory: " .. (why or ""), subject)
	elseif not self.declared[type] then
		self.declared[type] = true
		self.library.declarations[#self.library.declarations + 1] = "typedef " .. body .. " " .. type .. ";"
	end
	return type
end

-- A struct that C returns by value.
function Deriver:returned_value(type, params, failure)
	--: is(type, Type); is(params, List(Param)); is(failure, Failure)
	--: returns(Result, String)
	local subject = "result"
	local record = resolve(type).record
	local result = make.create_result("value", 0)
	local id = record and self:id_of(record)
	if not record then
		return result, ""
	elseif failure.how ~= "never" then
		self:unsupported("a failure that is a struct isn't supported", subject)
	end
	if id then
		local null = self:answer(subject, "null")
		result.how, result.kind, result.type = "id", id.name, id.type
		result.nullable = not (null and null.word == "never_null")
		return result, id.name
	elseif self.objects[record] then
		-- An object without a fixed address in C: our copy provides the address.
		local handle = self:answer(subject, "handle")
		local name, trouble = self:name_of(record)
		if not handle or trouble ~= "" then
			self:lack("the result can't be passed to Lua: " .. (trouble ~= "" and trouble or "no claim says what it is"),
				"is_handle(it, " .. name .. ")", subject, nil)
			return result, ""
		end
		result.how, result.kind, result.is_own, result.type = "handle", self:kind(name, false, subject), true,
			self:own_type(record, name, subject)
		self:answer(subject, "order")
		local pointer = { kind = "pointer", size = 8, unsigned = false, variadic = false, const = false, to = type }
		--: is(pointer, Type)
		self:owned_by(result, pointer, params, subject)
		return result, name
	end
	local shape, why = self:shape_of(record)
	if not shape or shape.trouble ~= "" or shape.is_open then
		self:unsupported("the result can't be passed to Lua: " .. (shape and shape.trouble or why), subject)
		return result, ""
	end
	result.memory, result.type = shape.layout.name, shape.layout.c_name
	local released = shape.released_unmeasured_fields[1]
	local release = released and released.unmeasured_field_release
	for _, one in ipairs(shape.inside) do release = release ?? one.type_level_release end
	if release then
		self:unsupported(claims.serialize(release.claim) .. " isn't supported for a struct that is returned", subject)
	end
	for _, field in ipairs(shape.layout.fields) do
		if (field.how == "memory" or field.how == "string") and not field.is_copied or field.how == "handle" or field.how == "callback" then
			self:unsupported("no claim says how long the target of `" .. self:show(subject) .. "." .. field.path .. "` is valid", subject)
		end
	end
	return result, result.memory
end

function Deriver:results(type, params, failure)
	--: is(type, Type); is(params, List(Param)); is(failure, Failure)
	--: returns(List(Result), List(String))
	local results, texts = {}, {}
	local places = {}
	--: is(results, List(Result)); is(texts, List(String)); is(places, List(String))
	local target = resolve(type)
	local can_fail = failure.how ~= "never"
	if target.kind == "pointer" then
		local result, text = self:returned_pointer(type, params, failure)
		results[1], texts[1] = result, (can_fail or result.nullable) and "Optional(" .. text .. ")" or text
	elseif target.kind == "record" then
		local result, text = self:returned_value(type, params, failure)
		results[1], texts[1] = result, result.nullable and "Optional(" .. text .. ")" or text
	elseif is_number(type) and self:allow_bits(type, "result") then
		results[1], texts[1] = make.create_result("bits", 0), "Number, Number"
		if can_fail then
			self:unsupported("a failure value in a 64-bit integer isn't supported", "result")
		end
	elseif is_number(type) then
		local result = make.create_result("number", 0)
		local handle = self:answer("result", "handle")
		local kind = handle and handle.rest[1]
		local text = "Number"
		local zero = self:answer("result", "zero")
		result.type = c_type(type)
		result.wide = declarations.size(type) == 8 and target.kind ~= "float"
		local is_boolean = target.kind == "boolean" or self:answer("result", "boolean") ~= nil
		if kind then
			result.how, result.kind, text = "handle", self:number_kind(kind.text, "result"), kind.text
			self:owned_by(result, nil, params, "result")
		elseif is_boolean and failure.how == "value" and failure.value == 0 then
			result.how, text = "done", "Boolean"
		elseif is_boolean then
			result.how, text = "boolean", "Boolean"
		elseif zero and can_fail or failure.how == "error" then
			result.how, text = "done", "Boolean"
		end
		-- An address on the way to a field can be NULL.
		result.nullable = self.own_field ~= nil and self.own_field.is_optional
		results[1], texts[1] = result, (can_fail and result.how ~= "done" or result.nullable) and "Optional(" .. text .. ")" or text
	elseif target.kind ~= "void" then
		self:unsupported("the result has a type that can't be passed to Lua", "result")
	end
	for index, param in ipairs(params) do
		local subject = "p" .. index
		local own = self.params[index]
		local to = own and resolve(own.type).to
		if to and (param.how == "count" or param.how == "exchange" or param.how == "position_in_string"
			or param.how == "place" and #self:lengths_for(subject) == 0) then
			local handle = is_number(to) and self:answer(subject, "handle") or nil
			local kind = handle and handle.rest[1]
			local result = make.create_result("number", index)
			local text = "Number"
			local what = self:answer(subject, "what")
			result.type, result.count = param.type, param.how == "place" and math.max(param.least, 1) or 1
			result.wide = declarations.size(to) == 8 and resolve(to).kind ~= "float"
			if param.how == "position_in_string" then
				result.how, result.length = "offset", index
			elseif what and (what.word == "is_length_at" or what.word == "is_length_of") and self:is_output_for_caller_freed_memory(subject) then
				local lives = self:answer(subject, "lives")
				local release = lives and lives.rest[1]
				local length = what.rest[1] or NO_ARGUMENT
				result.how, result.nullable = "copy", true
				result.memory = self:memory_at(resolve(to).to or to, subject)
				result.freed = self:released_by((release or NO_ARGUMENT).text, to, subject)
				self:require_new_to_free(subject)
				text = "Optional(" .. result.memory .. ")"
				local count_param = params[index_in(what, 1)]
				if what.word == "is_length_at" and count_param and count_param.how == "place" then
					result.length = index_in(what, 1)
				elseif what.word == "is_length_of" and length.text == "result" and is_number(type) then
					result.length = -1
				else
					self:unsupported("the length of `" .. param.label .. "` is neither in an output parameter of its own nor C's result", subject)
				end
				local layout = self.library.layouts[result.memory]
				if layout and layout.has_addresses then
					self:unsupported("`" .. param.label .. "` receives memory that contains addresses, which isn't supported", subject)
				end
				self:mark_memory_to_free_after_failure(result, subject)
			elseif resolve(to).record and not is_number(to) then
				local own_kind = self:kind_at(own and own.type or to, subject) or ""
				result.how, result.kind, result.is_own, text = "handle", own_kind, true, own_kind
				self:owned_by(result, own and own.type or to, params, subject)
			elseif kind then
				result.how, result.kind, text = "handle", self:number_kind(kind.text, subject), kind.text
				self:owned_by(result, nil, params, subject)
			elseif param.type == "const char *" and (self:answer(subject, "what") or NO_FACT).word == "is_place_in" then
				local of = index_in(what or NO_FACT, 1)
				local base = params[of]
				result.how, result.length = "offset", of
				if not base or base.nullable or base.how ~= "string" and base.how ~= "bytes" and not (base.how == "memory" and base.memory == "Bytes") then
					self:unsupported("`" .. param.label .. "` isn't a place in a string or bytes that are always passed", subject)
				end
			elseif param.type == "const char *" and resolve(to).kind == "pointer" then
				local lives = self:answer(subject, "lives")
				local release = lives and lives.word == "is_released_by" and lives.rest[1]
				result.how, result.nullable, text = "string", true, "Optional(String)"
				if release then
					result.freed = self:released_by(release.text, to, subject)
					self:require_new_to_free(subject)
					self:mark_memory_to_free_after_failure(result, subject)
				elseif not lives or lives.word ~= "is_static" then
					-- It's copied immediately, so static texts need nothing else.
					self:lack("no claim says who releases the string in `" .. param.label .. "`", "is_released_by(it, ...)", subject, nil)
				end
			elseif resolve(to).kind == "pointer" then
				-- An out parameter for an object.
				local own_kind = self:kind_at(to, subject)
				result.how, result.kind, result.nullable = "handle", own_kind or "", true
				text = "Optional(" .. result.kind .. ")"
				if own_kind then
					self:owned_by(result, to, params, subject)
				else
					self:unsupported("`" .. param.label .. "` receives an address, and no claim says of what", subject)
				end
				if self:answer(subject, "both") then
					result.is_both = true
					if result.release == "" then self:unsupported("`" .. param.label .. "` is written on failure, too, but Lua doesn't own it", subject) end
				end
			elseif is_boolean_type(self, to) then
				result.how, text = "boolean", "Boolean"
			end
			results[#results + 1] = result
			for _ = 1, result.count do
				places[#places + 1] = text
				texts[#texts + 1] = can_fail and not text:find("^Optional") and "Optional(" .. text .. ")" or text
			end
		end
	end
	local first = results[1]
	if first and #results > 1 and first.how == "done" and not (table.concat(places)):find("Optional") then
		-- If the out parameters are never nil on success, they already show it, so the Boolean is omitted. The reason of a failure
		-- still follows the results.
		table.remove(results, 1)
		table.remove(texts, 1)
	end
	return results, texts
end

-- A text or memory is only freed if the call created it. Otherwise it could be what was passed in, which would then be freed twice.
function Deriver:require_new_to_free(subject)
	--: is(subject, String)
	--: returns()
	local new = self:answer(subject, "new")
	if not new or new.word ~= "is_new" then
		self:lack("no claim says that the call creates what `" .. self:show(subject) .. "` receives, which is freed", "is_new(it)", subject, nil)
	end
end

-- is_written_on_failure(p) for memory that the caller frees: after a failure, it's freed before the call returns.
function Deriver:mark_memory_to_free_after_failure(result, subject)
	--: is(result, Result); is(subject, String)
	--: returns()
	if self:answer(subject, "both") then
		result.is_both = true
	end
end

-- Derives one function, or one case of it. name: "open" or "open.O_CREAT"
function Deriver:call(name)
	--: is(name, String)
	--: returns()
	local c_name = name:match("^[^.]+") or name
	local fn = self.header.functions[c_name]
	local own_field, why_none
	self.own_field, self.part_plans, self.part_record = nil, {}, nil
	if not fn and name ~= c_name then
		own_field, why_none = self:field(name, false)
		if own_field then
			c_name, self.own_field, fn = name, own_field, self:function_of(own_field, name)
		end
	end
	self.name, self.is_whole, self.params, self.labels, self.from, self.to = name, true, {}, {}, 0, 0
	self.facts, self.old_facts, self.old, self.used = {}, {}, {}, {}
	if not fn then
		local unread = self.header.unread[c_name]
		local macro = self.header.macros[c_name]
		self:miss(name, unread and "its declaration can't be read: " .. unread.message
			or macro and "it's a macro, which isn't in the library" or why_none or "the header doesn't have it", "", "", unread and unread.at or 0,
			unread and unread.at or 0, {})
		return
	end
	self.from, self.to = fn.from, fn.to
	if fn.is_inline then
		self:lack("it's an inline function, which isn't in the library", "", "", nil)
		return
	elseif UNUSUAL[c_name] then
		self:lack("it doesn't return exactly once in the calling thread, or it can cause code to run at any time", "", "", nil)
		return
	end
	for _, attribute in ipairs(fn.attributes) do
		local word = attribute.name:gsub("^__", ""):gsub("__$", "")
		if word == "noreturn" or word == "returns_twice" then
			self:lack("the header says that it doesn't return exactly once", "", "", nil)
			return
		end
	end
	local params = {}
	--: is(params, List(Param_))
	for index, param in ipairs(fn.type.params or {}) do
		params[index] = param
		self.labels[index] = param.name or "parameter " .. index
	end
	local count = #params
	self.params, self.gives = params, fn.type.to
	local own = self.by_subject[name] or {}
	-- If the header doesn't name its parameters, the names in the claims are used.
	for _, list in ipairs({ own, self.by_subject[c_name] or {} }) do
		for _, claim in ipairs(list) do
			for index, param in ipairs(params) do
				local known = claim.params[index]
				if not param.name and known and not known:find("^_") and #claim.params >= count then
					self.labels[index] = known
				end
			end
		end
	end
	if fn.type.variadic then
		-- The additional parameters of a case. Together, all cases can have more names than the header.
		local first = own[1]
		local names = first and first.params or {}
		for index = count + 1, name ~= c_name and #names or count do
			local label = names[index] or ""
			self.labels[index] = label
			local type, why
			for _, claim in ipairs(own) do
				local about, text = claim.arguments[1], (claim.arguments[2] or NO_ARGUMENT).text
				if claim.name == "has_type" and about and split(about.text, claim.params) == index then
					type, why = self.header:named_type(text)
				end
			end
			if type then
				local added = { type = type, name = label, from = fn.from, to = fn.to } --: is(added, Param_)
				self.params[index] = added
			else
				self:lack("no claim says which type `" .. label .. "` has" .. (why and ": " .. why or ""),
					"has_type(it, \"...\")", "", nil)
				return
			end
		end
	end
	for tier, subject in ipairs(name ~= c_name and { name, c_name } or { name }) do
		-- Claims about the function itself can't refer to the additional parameters of a case.
		local known = {}
		--: is(known, List(Param_))
		for index = 1, tier == 1 and #params or count do
			known[index] = params[index]
		end
		for _, fact in ipairs(self:facts_of(subject, known, fn.type.variadic and #known == count, tier, false)) do
			self.facts[#self.facts + 1] = fact
		end
		for _, fact in ipairs(self:facts_of(subject, known, fn.type.variadic and #known == count, tier, true)) do
			self.old_facts[#self.old_facts + 1] = fact
		end
	end
	for _, key in ipairs(own_field and not own_field.is_set and own_field.keys or {}) do
		-- Claims about the field apply to the result of its getter.
		for _, claim in ipairs(self.by_type[key] or {}) do
			local word = WORDS[claim.name]
			if word and (claim.name == "is_string" or word.question == "null") then
				local fact = { word = claim.name, question = word.question, subject = "result", rest = {}, claim = claim, tier = 3 }
				--: is(fact, Fact)
				self.facts[#self.facts + 1] = fact
			end
		end
	end
	if fn.type.variadic and name == c_name and not self:answer("", "more") then
		self:lack("it takes a variable number of parameters, and no claim says which",
			"needs_no_more(), or cases such as c." .. name .. ".SOMETHING", "", nil)
	end
	-- Claims about additional parameters of the function itself don't apply to the case.
	self:answer("", "more")
	local is_case = name == c_name
	for index = 1, #params do
		self:answer("p" .. index, "type")
		is_case = is_case or self:answer("p" .. index, "case") ~= nil or self:answer("p" .. index, "part") ~= nil
	end
	if not is_case then
		self:lack("no claim says what defines this case", "is_case(..., " .. (name:match("%.(.*)$") or "") .. ")", "", nil)
	end
	local start = false
	for _, claim in ipairs(self.by_type[""] or {}) do
		start = start or claim.name == "needs_no_start"
	end
	for _, claim in ipairs(self.by_type[""] or {}) do
		if claim.name == "is_started_by" then
			local starter = (claim.arguments[1] or NO_ARGUMENT).text
			local own = self.header.functions[starter]
			local shape = own and resolve(own.type)
			local returned = shape and shape.to
			if not own or not shape or #(shape.params or {}) > 0 or not returned or resolve(returned).kind ~= "void" then
				self:unsupported("the library has to be started by " .. starter .. ", which isn't a function without parameters and result", "")
			else
				self.library.starts[own.symbol] = "start_" .. starter
				self:declare("@start_" .. starter, own.symbol, "void", {})
				start = true
			end
		end
	end
	if not start then
		self:lack("no claim says whether the library has to be started first", "needs_no_start(), or is_started_by(...)", "", nil)
	end
	local arguments, types = {}, {}
	--: is(arguments, List(String)); is(types, List(String))
	local call = { name = name, symbol = fn.symbol, c_name = "@" .. name:gsub("%.", "_"), params = {}, results = {},
		failure = { how = "never", value = 0, name = "" }, sets_errno = self:answer("", "errno") ~= nil,
		arguments = 0, asks = {}, calls_remembered_before = {}, calls_remembered_after_success = {}, empties = {}, unfinished = 0, until_ = "", finisher = 0, access = own_field and own_field.access or "",
		is_set = own_field ~= nil and own_field.is_set }
	--: is(call, Call)
	local plans = call.params
	local has_places, releases = false, 0
	for index, param in ipairs(params) do
		local plan, text = self:parameter(index, param)
		plans[index] = plan
		if text ~= "" then
			plan.index = call.arguments + 1
			call.arguments = call.arguments + ((plan.how == "bits" or plan.how == "position_in_string") and 2 or 1)
			arguments[#arguments + 1] = text
		end
		has_places = has_places or plan.how == "place" or plan.how == "count" or plan.how == "exchange"
		releases = releases + (plan.keep == "release" and 1 or 0)
		types[index] = (plan.how == "callback" or plan.how == "value" or plan.how == "id") and plan.type or (plan.how == "string" or plan.how == "bytes") and "const char *"
			or (resolve(param.type).kind == "pointer" or resolve(param.type).kind == "array") and "void *" or c_type(param.type)
	end
	for _, plan in ipairs(plans) do
		local keeper = plans[plan.keeper]
		if plan.keep == "param" and keeper and keeper.how == "place" then
			-- Kept by the object that comes back there.
			plan.keep = "result"
		end
	end
	for _, fact in ipairs(self.facts) do
		if fact.question == "empties" then
			self.used[fact.claim] = true
			local slot = { of = tonumber(fact.subject:match("^p(%d+)$")) or 0, name = (fact.rest[1] or NO_ARGUMENT).text, index = index_in(fact, 2) }
				--: is(slot, Slot)
			local index = plans[slot.index]
			if #fact.rest > 2 or fact.rest[2] and not (index and index.how == "number") then
				self:unsupported(claims.serialize(fact.claim) .. " can only have one number as the number of the place", fact.subject)
			end
			call.empties[#call.empties + 1] = slot
		end
	end
	if releases > 1 then
		self:unsupported("it releases more than one object, which isn't supported", "")
	end
	local result = fn.type.to
	local texts = {}
	--: is(texts, List(String))
	if result then
		self:adopt(result, "result")
		call.failure = self:failure(result, has_places)
		local results, list = self:results(result, plans, call.failure)
		call.results, texts = results, list
	end
	self:asks(plans, call)
	self:remember_calls(plans, call)
	self:plan_output_writers(call, arguments, types)
	for index, plan in ipairs(plans) do
		for _, written in ipairs(plan.addresses_written_by_c) do
			if written.is_copied_for_lua and result and resolve(result).kind ~= "void" and not self:answer("", "failure") then
				self:lack("no claim says which result means that `" .. plan.label .. "." .. written.written_field_name .. "` doesn't have the whole output",
					"is_failure(...), is_failure_below(...), gives_error_number(), or never_fails()", "p" .. index, nil)
			end
		end
	end
	if self.is_whole then
		self:check_plan(plans, call)
		self:check_fit(call)
	end
	if call.sets_errno or call.failure.how == "error" or call.failure.how == "below" then
		texts[#texts + 1] = "Optional(Number)"
	end
	self:check_used()
	if not self.is_whole then
		self:explain_old()
		return
	end
	self.library.calls[name] = call
	if own_field then
		self.signatures[name] = "Function({ " .. table.concat(arguments, ", ") .. " }, { " .. table.concat(texts, ", ") .. " })"
		return
	end
	local first = call.results[1]
	local is_text = first and first.from == 0 and first.how == "string"
	local own_type = first and first.from == 0 and result and resolve(result).kind == "record" and first.type or ""
	self:declare(call.c_name, fn.symbol, is_text and "const char *" or own_type ~= "" and own_type or result and c_type(result)
		or "void", types)
	self.signatures[name] = "Function({ " .. table.concat(arguments, ", ") .. " }, { " .. table.concat(texts, ", ") .. " })"
end

local function returned_c_type(type)
	--: is(type, Optional(Type))
	--: returns(String)
	return type and c_type(type) or "void"
end

-- writes_output_through(struct.function_field, f, struct.data_field, Writer): C writes its output with a function that the caller puts into
-- a struct, which gets a pointer that the caller puts there too. The Lua function takes one more argument, a Writer, and during the call
-- the two fields have the library's own f and the address of the Writer. Lua can set neither. The Writer is zeroed before the call, and
-- the claims about its fields say how Lua reads and releases what f has written.
function Deriver:plan_output_writers(call, arguments, types)
	--: is(call, Call); is(arguments, List(String)); is(types, List(String))
	--: returns()
	for _, fact in ipairs(self.facts) do
		if fact.question == "output" then
			self.used[fact.claim] = true
			local at, function_field_name = fact.subject:match("^p(%d+)%.([%w_]+)$")
			local index = tonumber(at) or 0
			local filled, filled_param = call.params[index], self.params[index]
			local function_name, data_field, type_name = (fact.rest[1] or NO_ARGUMENT).text, (fact.rest[2] or NO_ARGUMENT).text, (fact.rest[3] or NO_ARGUMENT).text
			local data_at, data_field_name = data_field:match("^p(%d+)%.([%w_]+)$")
			local writer_function, writer_type = self.header.functions[function_name], self.header:named_type(type_name)
			local function_field = filled_param and function_field_name and follow(filled_param.type, "." .. function_field_name)
			local data_type = filled_param and data_field_name and follow(filled_param.type, "." .. data_field_name)
			local is_same_function = false
			local field_target = function_field and resolve(function_field).kind == "pointer" and resolve(function_field).to
			if field_target and writer_function and not writer_function.is_inline then
				local field_function = resolve(field_target)
				local field_params, writer_params = field_function.params or {}, writer_function.type.params or {}
				is_same_function = field_function.kind == "function" and returned_c_type(field_function.to) == returned_c_type(writer_function.type.to)
					and #field_params == #writer_params
				for position, param in ipairs(field_params) do
					local theirs = writer_params[position]
					is_same_function = is_same_function and theirs ~= nil and c_type(param.type) == c_type(theirs.type)
				end
			end
			local data_target = data_type and resolve(data_type).kind == "pointer" and resolve(data_type).to
			if not filled or filled.how ~= "memory" or filled.nullable or filled.least ~= 1 or data_at ~= at or not is_same_function
				or not data_target or resolve(data_target).kind ~= "void" or not writer_type or resolve(writer_type).kind ~= "record" then
				self:unsupported(claims.serialize(fact.claim) .. " needs a struct that is passed, with a field for a function like this one and a field for any address, and a struct type", fact.subject)
				continue
			end
			local position = #self.params + 1
			local writer_param = { name = "output_writer", type = { kind = "pointer", size = 8, unsigned = false, variadic = false, const = false, to = writer_type }, from = 0, to = 0 }
				--: is(writer_param, Param_)
			self.params[position], self.labels[position] = writer_param, "output_writer"
			-- It is one struct that C keeps nothing of, as the two fields are NULL again after the call.
			for _, word in ipairs({ "is_one", "keeps_nothing", "only_writes" }) do
				local meaning = WORDS[word] or { question = "", shape = "" }
				self.facts[#self.facts + 1] = { word = word, question = meaning.question, subject = "p" .. position, rest = {}, claim = fact.claim, tier = fact.tier }
			end
			-- Whatever Lua has put into the struct never reaches C, as it's zeroed before each call.
			local writer_record, takes_any = resolve(writer_type).record, WORDS.takes_any or { question = "", shape = "" }
			for _, member in ipairs(writer_record and writer_record.fields or {}) do
				local member_name = member.name
				if resolve(member.type).kind == "pointer" and member_name then
					self.facts[#self.facts + 1] = { word = "takes_any", question = takes_any.question, subject = "p" .. position .. "." .. member_name,
						rest = {}, claim = fact.claim, tier = fact.tier }
				end
			end
			local writer_plan, text = self:parameter(position, writer_param)
			writer_plan.index = call.arguments + 1
			call.arguments = call.arguments + 1
			arguments[#arguments + 1] = text
			call.params[position] = writer_plan
			local declared_name, written_types = "output_writer_" .. function_name, {}
			--: is(written_types, List(String))
			for _, param in ipairs(writer_function and writer_function.type.params or {}) do
				written_types[#written_types + 1] = resolve(param.type).kind == "pointer" and "void *" or c_type(param.type)
			end
			self:declare("@" .. declared_name, writer_function and writer_function.symbol or "", returned_c_type(writer_function and writer_function.type.to), written_types)
			writer_plan.output_writer_targets[1] = { filled_param_index = index, writer_function_field_name = function_field_name or "",
				writer_data_field_name = data_field_name or "", declared_writer_function_name = declared_name }
		end
	end
end

-- Conditions on the arguments that the library or the wrapper can check at run time.
function Deriver:asks(plans, call)
	--: is(plans, List(Param)); is(call, Call)
	--: returns()
	local nothing = { of = 0, path = "", kind = "" }
	--: is(nothing, Place)
	-- The location of a value, and its struct if it is one.
	local function place_of(subject, accepts_nullable_memory)
		--: is(subject, String); is(accepts_nullable_memory, Optional(Boolean))
		--: returns(Place, Optional(Record))
		local at, path = subject:match("^p(%d+)%.?(.*)$")
		local index = at and tonumber(at) or 0
		local plan, param = plans[index], self.params[index]
		if plan and plan.how == "handle" and plan.part ~= "" and path == "" then
			local object = { of = index, path = "", kind = "" }
			--: is(object, Place)
			return object, self.part_record
		end
		local type = param and follow(param.type, path or "")
		local target = type and resolve(type)
		local to = target and target.kind == "pointer" and target.to or nil
		local record = to and resolve(to).record or target and target.record
		if not plan or not target or plan.nullable and not accepts_nullable_memory or path ~= "" and plan.how ~= "value" and not (plan.how == "memory" and plan.least == 1)
			or path ~= "" and to or path == "" and plan.how == "memory" and plan.least ~= 1 then
			self:unsupported("`" .. self:show(subject) .. "` isn't a value that is always there", subject)
			return nothing, nil
		end
		local id = not to and target.kind == "record" and record and self:id_of(record) or nil
		local place = { of = index, path = path or "", kind = id and id.name or "", is_64_bit_integer = type ~= nil and is_number(type) and target.kind ~= "float" and target.size == 8 }
		--: is(place, Place)
		return place, record
	end
	for index, one in ipairs(self.own_field and self.own_field.indexes or {}) do
		if one.length ~= "" then
			local ask = { how = "index", call = one.length, through = "", place = { of = index + 1, path = "", kind = "" }, other = { of = 1, path = "",
				kind = "" }, value = 0, high = 0, type = "", fields = {}, values = {}, message = "there are fewer than that" }
			--: is(ask, Ask)
			call.asks[#call.asks + 1] = ask
		end
	end
	-- Conditions for the existence of the list are checked before its length, and those of an element afterwards.
	local first = 0
	for _, condition in ipairs(self.own_field and self.own_field.conditions or {}) do
		local claim = condition.claim
		local ask = { how = "holds", call = condition.access, through = "", place = { of = 1, path = "", kind = "" }, other = nothing, value = 0,
			high = 0, type = "", fields = {}, values = {}, message = "" }
		--: is(ask, Ask)
		local names = {}
		--: is(names, List(String))
		for at = 3, #claim.arguments do
			local value = claim.arguments[at] or NO_ARGUMENT
			names[at - 2], ask.values[at - 2] = value.text, self:value_of(value, "p1")
		end
		ask.is_not = claim.name == "is_never_for" or nil
		ask.message = (claim.arguments[2] or NO_ARGUMENT).text .. (ask.is_not and " mustn't be " or " has to be ") .. table.concat(names, " or ")
		if condition.access:find("#", 1, true) then
			call.asks[#call.asks + 1] = ask
		else
			first = first + 1
			table.insert(call.asks, first, ask)
		end
	end
	for _, fact in ipairs(self.facts) do
		-- This function accepts a smaller range for a number in a struct than others.
		local at, path = fact.subject:match("^p(%d+)%.(.+)$")
		local own = plans[at and tonumber(at) or 0]
		if fact.word == "is_between" and path and own and (own.how == "memory" or own.how == "value") then
			local place, record = place_of(fact.subject)
			local param = self.params[place.of]
			local type = param and follow(param.type, path)
			self.used[fact.claim] = true
			if record or not type or not is_number(type) then
				self:unsupported(claims.serialize(fact.claim) .. " isn't about a number", fact.subject)
			end
			local ask = { how = "between", call = "", through = "", place = place, other = nothing, value = self:value_of(fact.rest[1] or NO_ARGUMENT,
				fact.subject), high = self:value_of(fact.rest[2] or NO_ARGUMENT, fact.subject), message = "", type = "", fields = {}, values = {} }
			--: is(ask, Ask)
			ask.message = ("it has to be from %.9g to %.9g"):format(ask.value, ask.high)
			call.asks[#call.asks + 1] = ask
		elseif fact.question == "turn" then
			self.used[fact.claim] = true
			local index = tonumber(fact.subject:match("^p(%d+)")) or 0
			local plan, param = plans[index], self.params[index]
			local type = param and follow(param.type, path or "")
			local to = type and resolve(type).to
			local record = to and resolve(to).record
			local ask = { how = "turn", call = "", through = "", place = { of = index, path = path or "", kind = "" }, other = nothing,
				value = self:value_of(fact.rest[1] or NO_ARGUMENT, fact.subject), high = 0, type = "", fields = {}, values = {},
				message = "each has to be farther than " .. (fact.rest[1] or NO_ARGUMENT).text .. " from the next, and the last from the first" }
			--: is(ask, Ask)
			for _, field in ipairs(record and record.fields or {}) do
				ask.fields[#ask.fields + 1] = resolve(field.type).kind == "float" and field.name or nil
			end
			if not plan or plan.how ~= "memory" or plan.nullable or path and (plan.least ~= 1 or path:find(".", 1, true)) or #ask.fields == 0
				or #ask.fields ~= #(record and record.fields or {}) then
				self:unsupported(claims.serialize(fact.claim) .. " isn't about memory of structs of numbers", fact.subject)
			end
			call.asks[#call.asks + 1] = ask
		elseif fact.question == "unfinished" then
			self.used[fact.claim] = true
			local index, by = tonumber(fact.subject:match("^p(%d+)$")) or 0, index_in(fact, 2)
			local plan, keeper = plans[index], plans[by]
			if not plan or plan.how ~= "handle" or plan.nullable or not keeper or keeper.how ~= "id" or keeper.nullable then
				self:unsupported(claims.serialize(fact.claim) .. " isn't about an object and an id", fact.subject)
			end
			call.unfinished, call.until_, call.finisher = index, (fact.rest[1] or NO_ARGUMENT).text, by
		elseif fact.question == "finished" then
			self.used[fact.claim] = true
			local index = tonumber(fact.subject:match("^p(%d+)$")) or 0
			local plan = plans[index]
			if not plan or plan.how ~= "handle" or plan.nullable then
				self:unsupported(claims.serialize(fact.claim) .. " isn't about an object", fact.subject)
			end
			local place = { of = index, path = "", kind = "" }
			--: is(place, Place)
			local ask = { how = "finished", call = "", through = "", place = place, other = nothing, value = 0, high = 0, type = "", fields = {},
				values = {}, message = "it isn't finished" }
			--: is(ask, Ask)
			call.asks[#call.asks + 1] = ask
		elseif fact.question == "sum" then
			self.used[fact.claim] = true
			local index = tonumber(fact.subject:match("^p(%d+)$")) or 0
			local plan = plans[index]
			local layout = plan and self.library.layouts[plan.memory]
			local low, high = self:value_of(fact.rest[1] or NO_ARGUMENT, fact.subject), self:value_of(fact.rest[2] or NO_ARGUMENT, fact.subject)
			local ask = { how = "sum", call = "", through = "", place = { of = index, path = "", kind = "" }, other = nothing, value = low,
				high = high, type = "", fields = {}, values = {}, message = ("there have to be %d to %d in all"):format(low, high) }
			--: is(ask, Ask)
			for at = 3, #fact.rest do
				local of, path = (fact.rest[at] or NO_ARGUMENT).text:match("^p(%d+)%.(.+)$")
				local is_there = false
				for _, field in ipairs(layout and layout.fields or {}) do
					is_there = is_there or field.how == "memory" and field.name == path and tonumber(of) == index
				end
				if not is_there or plan and plan.least ~= 1 then
					self:unsupported(claims.serialize(fact.claim) .. " isn't about memories in one struct", fact.subject)
				end
				ask.fields[#ask.fields + 1] = path or ""
			end
			if #ask.fields == 0 then
				self:unsupported(claims.serialize(fact.claim) .. " names no memory", fact.subject)
			end
			call.asks[#call.asks + 1] = ask
		elseif fact.question == "each" then
			self.used[fact.claim] = true
			local index = tonumber(fact.subject:match("^p(%d+)")) or 0
			local plan, param = plans[index], self.params[index]
			local limit = (fact.rest[1] or NO_ARGUMENT).text
			local of, limit_path = limit:match("^p(%d+)%.(.+)$")
			local layout = plan and self.library.layouts[plan.memory]
			local ask = { how = "below_all", call = "", through = "", place = { of = index, path = "", kind = "" }, other = { of = index, path = "",
				kind = "" }, value = 0, high = 0, type = "", fields = {}, values = {}, message = "each has to be less than " .. self:show(limit) }
			--: is(ask, Ask)
			-- The limit is the length of another memory of the struct.
			for _, field in ipairs(layout and layout.fields or {}) do
				if field.how == "memory" and field.path == path then
					ask.place.path = field.name
				elseif field.how == "memory" and field.length_path == limit_path and field.scale == 1 and field.per == 1 then
					ask.other.path = field.name
				end
			end
			local type = param and path and follow(param.type, path)
			local to = type and resolve(type).to
			if tonumber(of) ~= index or ask.place.path == "" or ask.other.path == "" or not to or not is_number(to) or plan and plan.least ~= 1 then
				self:unsupported(claims.serialize(fact.claim) .. " isn't about the lengths of two memories in one struct", fact.subject)
			end
			call.asks[#call.asks + 1] = ask
		elseif ASKED[fact.question] then
			self.used[fact.claim] = true
			local first, second = fact.rest[1] or NO_ARGUMENT, fact.rest[2] or NO_ARGUMENT
			-- Two fields of one struct can be compared whenever there is a struct.
			local same_struct_prefix = fact.question == "most" and fact.subject:match("^(p%d+%.)")
			-- is_at_most(x.field, ...) of a handle x reads the field with its getter.
			local at, field_name = fact.subject:match("^p(%d+)%.(.+)$")
			local object, param = plans[tonumber(at) or 0], self.params[tonumber(at) or 0]
			local to = param and resolve(param.type).to
			local object_record = fact.question == "most" and object and object.how == "handle" and to and resolve(to).record
			local place, record = { of = tonumber(at) or 0, path = "", kind = "" }, nil
			--: is(place, Place); is(record, Optional(Record))
			local getter = ""
			if object_record and field_name then
				getter = self:asked(object_record.tag .. "." .. field_name, object_record, fact.subject)
				local field_type = param and follow(param.type, field_name)
				place.is_64_bit_integer = field_type ~= nil and is_number(field_type) and resolve(field_type).kind ~= "float" and resolve(field_type).size == 8
			else
				place, record = place_of(fact.subject, same_struct_prefix and first.text:sub(1, #same_struct_prefix) == same_struct_prefix)
			end
			local ask = { how = fact.question, call = "", through = "", place = place, other = nothing, value = 0, high = 0, message = "", type = "", fields = {}, values = {} }
			--: is(ask, Ask)
			if fact.question == "checked" then
				ask.call, ask.type = self:asked(first.text, record, fact.subject)
				ask.message = first.text .. " rejects it"
			elseif fact.question == "only" then
				local names = {}
				if fact.word == "is_only_through" then
					-- The check applies to what another function returns for it.
					local on = self.header.functions[first.text]
					local value = fact.rest[3] or NO_ARGUMENT
					ask.through = self:asked(first.text, record, fact.subject)
					ask.call = self:asked(second.text, on and on.type.to and resolve(on.type.to).record, fact.subject)
					ask.values, names[1] = { self:value_of(value, fact.subject) }, value.text
				else
					ask.call = self:asked(first.text, record, fact.subject)
					for at = 2, #fact.rest do
						local value = fact.rest[at] or NO_ARGUMENT
						names[at - 1] = value.text
						if value.text ~= "NULL" then
							ask.values[#ask.values + 1] = self:value_of(value, fact.subject)
						end
					end
					ask.is_not = fact.word == "is_never_for" or nil
					local is_address = ask.call:find("^void") ~= nil
					if #names == 0 or #ask.values ~= (is_address and 0 or #names) then
						self:unsupported(claims.serialize(fact.claim) .. " compares things of different types", fact.subject)
					end
				end
				ask.message = (ask.through ~= "" and second or first).text .. (ask.is_not and " mustn't return " or " has to return ") .. table.concat(names, " or ") .. " for "
					.. (ask.through ~= "" and "what " .. first.text .. " returns" or "it")
			elseif fact.question == "below" or fact.question == "belongs" then
				local other, theirs = place_of(second.text)
				ask.other = other
				local is_below = fact.question == "below"
				ask.call = self:asked(first.text, is_below and theirs or record, is_below and second.text or fact.subject)
				ask.message = is_below and "it has to be less than what " .. first.text .. " returns" or "it belongs to another one, as "
					.. first.text .. " says"
				local fn = self.header.functions[first.text]
				local gives = fn and fn.type.to and resolve(fn.type.to)
				if not is_below and (other.kind == "" or not gives or gives.record ~= theirs) or is_below and (record or not gives
					or not is_number(gives)) then
					self:unsupported(claims.serialize(fact.claim) .. " compares things of different types", fact.subject)
				end
			elseif fact.question == "after" then
				ask.message = "it can't be used for this one any more, since " .. first.text .. " was called for it"
				ask.call = first.text
				local object_plan = plans[place.of]
				if place.path ~= "" or place.kind == "" and (not object_plan or object_plan.how ~= "handle") then
					self:unsupported(claims.serialize(fact.claim) .. " isn't about an id or an object", fact.subject)
				end
			elseif fact.question == "truth" then
				ask.value = fact.word == "is_true" and 1 or 0
				ask.message = "it has to be " .. (fact.word == "is_true" and "true" or "false")
			elseif fact.question == "unit" then
				ask.value, ask.message = self:value_of(first, fact.subject), "its length has to be 1"
				for _, field in ipairs(record and record.fields or {}) do
					ask.fields[#ask.fields + 1] = resolve(field.type).kind == "float" and field.name or nil
				end
				if #ask.fields == 0 or #ask.fields ~= #(record and record.fields or {}) then
					self:unsupported(claims.serialize(fact.claim) .. " isn't about a struct of numbers", fact.subject)
				end
			else
				local other, theirs = place_of(first.text, same_struct_prefix and first.text:sub(1, #same_struct_prefix) == same_struct_prefix)
				ask.other = other
				if fact.question == "most" then
					ask.value = second == NO_ARGUMENT and 1 or self:value_of(second, fact.subject)
					if ask.value < 1 or ask.value % 1 ~= 0 then
						self:unsupported(claims.serialize(fact.claim) .. " needs a whole number from 1 as the factor", fact.subject)
					end
					ask.call = getter
				end
				if fact.question == "apart" then
					ask.value = self:value_of(second, fact.subject)
					for _, field in ipairs(record and record.fields or {}) do
						ask.fields[#ask.fields + 1] = resolve(field.type).kind == "float" and field.name or nil
					end
					if #ask.fields == 0 or record ~= theirs or #ask.fields ~= #(record and record.fields or {}) then
						self:unsupported(claims.serialize(fact.claim) .. " isn't about two structs of the same numbers", fact.subject)
					end
				end
				ask.message = fact.question == "apart" and "it has to be farther than " .. second.text .. " from " .. self:show(first.text)
					or fact.question == "most" and "it can't be larger than " .. self:show(first.text) .. (ask.value == 1 and "" or " divided by " .. ask.value)
					or "it can't be the same as " .. self:show(first.text)
				if record ~= theirs or fact.question == "another" and other.kind == "" or fact.question == "most" and record then
					self:unsupported(claims.serialize(fact.claim) .. " compares things of different types", fact.subject)
				end
			end
			for _, one in ipairs({ place.kind, ask.other.kind }) do
				local id = self.library.ids[one]
				if id and id.type == id.struct and fact.question ~= "only" and fact.question ~= "below" and fact.question ~= "after" then
					self:unsupported("ids of " .. id.size .. " bytes can't be compared", fact.subject)
				end
			end
			call.asks[#call.asks + 1] = ask
		end
	end
	-- Memory that only the library fills starts as zeros, which the function may not accept.
	for index, plan in ipairs(plans) do
		local layout = self.library.layouts[plan.memory]
		if layout and layout.starts == "" and (plan.how == "value" or plan.how == "memory" and plan.is_read and plan.least == 1
			and not plan.nullable) then
			for _, field in ipairs(layout.fields) do
				if field.is_fixed and field.how == "number" and field.outer == "" and (field.lo > 0 or field.hi < 0) then
					local place = { of = index, path = field.path, kind = "" }
					--: is(place, Place)
					local ask = { how = "between", call = "", through = "", place = place, other = nothing, value = field.lo, high = field.hi,
						message = "nothing has filled it yet", type = "", fields = {}, values = {} }
					--: is(ask, Ask)
					call.asks[#call.asks + 1] = ask
				end
			end
		end
	end
end

local function is_type_of_same_object(one, other)
	--: is(one, Type); is(other, Type)
	--: returns(Boolean)
	one, other = resolve(one), resolve(other)
	local one_target, other_target = one.to, other.to
	if one.kind == "pointer" and other.kind == "pointer" and one_target and other_target then
		one, other = resolve(one_target), resolve(other_target)
	end
	return one.kind == other.kind and one.record == other.record and (one.kind ~= "integer" and one.kind ~= "enum" or one.size == other.size)
end

-- The type of the parameter that an argument of a claim about a function names.
function Deriver:type_of_claim_argument(claim, argument_index)
	--: is(claim, Claim); is(argument_index, Number)
	--: returns(Optional(Type))
	local index, path = split((claim.arguments[argument_index] or NO_ARGUMENT).text, claim.params)
	local own = self.header.functions[claim.subject:match("^[^.]+") or ""]
	if not own then
		local field = self:field(claim.subject, false)
		own = field and self:function_of(field, claim.subject)
	end
	local param = path == "" and own and (own.type.params or {})[index]
	return param and param.type or nil
end

-- Whether a struct, or one that it points to, has an id or object of one of these kinds.
function Deriver:has_field_of_kind(layout_name, kinds, seen)
	--: is(layout_name, String); is(kinds, Set(String)); is(seen, Set(String))
	--: returns(Boolean)
	local layout = self.library.layouts[layout_name]
	if not layout or seen[layout_name] then
		return false
	end
	seen[layout_name] = true
	for _, field in ipairs(layout.fields) do
		if field.kind ~= "" and kinds[field.kind] or self:has_field_of_kind(field.memory, kinds, seen) then
			return true
		end
	end
	return false
end

-- For is_never_after and is_unfinished_until in claims about other functions.
function Deriver:remember_calls(plans, call)
	--: is(plans, List(Param)); is(call, Call)
	--: returns()
	local calls_to_remember, kinds, is_remembered = {}, {}, {}
	--: is(calls_to_remember, List(CallToRemember)); is(kinds, Set(String)); is(is_remembered, Set(String))
	local c_name = call.name:match("^[^.]+") or call.name
	for _, name in ipairs(call.name ~= c_name and { call.name, c_name } or { c_name }) do
		for _, one in ipairs(self.remembered[name] or {}) do
			calls_to_remember[#calls_to_remember + 1] = one
		end
	end
	-- An object that isn't Lua's alone can outlive what is recorded for it: C still has it when Lua's last handle is gone.
	local function require_created_and_owned_by_lua(param_index)
		--: is(param_index, Number)
		--: returns()
		local key = "object " .. param_index
		if is_remembered[key] then
			return
		end
		is_remembered[key] = true
		local ask = { how = "created_and_owned_by_lua", call = "", through = "", place = { of = param_index, path = "", kind = "" }, other = { of = 0, path = "", kind = "" },
			value = 0, high = 0, type = "", fields = {}, values = {}, message = "what is called for it has to be remembered, which is only possible for an object that Lua created and owns" }
		--: is(ask, Ask)
		call.asks[#call.asks + 1] = ask
	end
	if call.unfinished > 0 then
		require_created_and_owned_by_lua(call.unfinished)
	end
	for _, to_remember in ipairs(calls_to_remember) do
		local is_after_success = to_remember.claim_about_calls.name == "is_unfinished_until"
		local object_type, found = self:type_of_claim_argument(to_remember.claim_about_calls, to_remember.object_argument_index), 0
		for index, plan in ipairs(plans) do
			local param = self.params[index]
			local type = param and param.type
			if type and plan.is_at then
				type = resolve(type).to
			end
			if object_type and type and (plan.how == "id" or plan.how == "handle") and is_type_of_same_object(object_type, type) then
				found = found + 1
				kinds[plan.kind] = true
				local key = to_remember.function_name_in_claim .. (is_after_success and " after " or " before ") .. index
				if is_after_success and (plan.how ~= "id" or plan.nullable) then
					found = 0
				elseif not is_remembered[key] then
					is_remembered[key] = true
					if plan.how == "handle" then
						require_created_and_owned_by_lua(index)
					end
					-- An object that the call ends has nothing to record any more.
					if plan.keep ~= "release" then
						local list = is_after_success and call.calls_remembered_after_success or call.calls_remembered_before
						list[#list + 1] = { remembering_param_index = index, remembered_function_name = to_remember.function_name_in_claim }
					end
				end
			end
		end
		if found == 0 or is_after_success and found > 1 then
			self:unsupported(claims.serialize(to_remember.claim_about_calls) .. " needs its calls to be remembered, but it has no " .. (found > 1 and "single " or "") .. "parameter for that id or object", "")
		elseif is_after_success and call.failure.how == "never" and self.gives and resolve(self.gives).kind ~= "void" and not self:answer("", "failure") then
			self:lack("no claim says which result means failure, after which " .. claims.serialize(to_remember.claim_about_calls) .. " isn't fulfilled", "is_failure(...), or never_fails()", "result", nil)
		end
	end
	for index, plan in ipairs(plans) do
		if #calls_to_remember > 0 and (plan.how == "memory" or plan.how == "value") and self:has_field_of_kind(plan.memory, kinds, {}) then
			self:unsupported("its calls have to be remembered for every id or object that it gets, which isn't supported for those in a struct", "p" .. index)
		end
	end
end

local ROLES = { position_in_string = "T", part = "F", id = "I", value = "V", handed = "D", handle = "O", memory = "M", window = "M", copy = "M", string = "T", text = "M", bytes = "M", offset = "P", strings = "M", place = "P", count = "P", exchange = "P",
	callback = "C", null = "D" }
--: is(ROLES, Map(String, String))

-- The kind of a claim's subject, as a letter of FITS. "" if it's checked elsewhere
function Deriver:role(subject, call)
	--: is(subject, String); is(call, Call)
	--: returns(String)
	local at, path = subject:match("^p(%d+)%.?(.*)$")
	local plan = call.params[at and tonumber(at) or 0]
	local param = self.params[at and tonumber(at) or 0]
	if plan and param and path == "" then
		for _, result in ipairs(call.results) do
			if at and result.from == tonumber(at) and result.from > 0 and result.how ~= "number" and result.how ~= "boolean"
				and plan.how ~= "position_in_string" then
				return "H"
			end
		end
		local to = resolve(param.type).to
		if plan.how == "null" and to and self:is_left_out(subject) then
			return is_number(to) and "P" or "M"
		end
		return ROLES[plan.how] or "N"
	elseif param and path then
		local type = follow(param.type, path)
		-- A parameter of a callback.
		local callback = plan and plan.callback
		local names = callback and resolve(param.type).to
		for index, inner in ipairs(names and resolve(names).params or {}) do
			local own = callback and callback.params[index]
			if (inner.name or tostring(index)) == path and own and own.how == "handle" then
				return "O"
			end
		end
		local record = type and resolve(type).record
		if type and record and resolve(type).kind == "record" then
			return self:id_of(record) and "I" or "V"
		end
		return type and is_number(type) and "N" or "A"
	elseif subject == "result" then
		local first = call.results[1]
		return first and first.from == 0 and (ROLES[first.how] or "N") or ""
	end
	return ""
end

function Deriver:leads_to_void(subject)
	--: is(subject, String)
	--: returns(Boolean)
	local at, path = subject:match("^p(%d+)%.?(.*)$")
	local param = self.params[at and tonumber(at) or 0]
	local type = param and follow(param.type, path or "")
	local to = type and resolve(type).to
	return to ~= nil and resolve(to).kind == "void"
end

function Deriver:is_struct_name(name)
	--: is(name, String)
	--: returns(Boolean)
	local type = self.header:type(name) or self.header:type("struct " .. name)
	return type ~= nil and resolve(type).kind == "record"
end

-- Checks that each claim is about the kind of subject that its word is for.
function Deriver:check_fit(call)
	--: is(call, Call)
	--: returns()
	local fn = self.header.functions[call.name:match("^[^.]+") or ""]
	local is_open = fn ~= nil and fn.type.variadic
	for _, fact in ipairs(self.facts) do
		local fits, other = FITS[fact.word], fact.rest[1]
		local about, wrong = self:role(fact.subject, call), ""
		if fact.word == "has_type" and not is_open or fact.word == "needs_no_more" and not is_open
			or fact.word == "is_case" and not call.name:find(".", 1, true) or fact.word == "sets_errno" and call.failure.how == "never" then
			wrong = call.name
		elseif (fact.word == "is_always_same" or fact.word == "tells_version" or fact.word == "is_new_or_kept_by"
				or fact.word == "has_size_at" and fact.tier < 3)
			and fact.subject ~= "result"
			or fact.word == "is_data_for" and not self:leads_to_void(fact.subject) or fact.word == "points_to" and fact.tier < 3
			and not self:leads_to_void(fact.subject) and not self:is_struct_name((other or NO_ARGUMENT).text)
			or fact.question == "order" and fact.tier < 3 and not fact.subject:find("^p%d+$") then
			wrong = self:show(fact.subject)
		elseif fact.word == "is_released_by" and self:answer(fact.subject, "same") then
			-- It applies to calls without the optional memory, as for realpath.
			wrong = ""
		elseif fact.tier < 3 and fits then
			if about ~= "" and not fits.about:find(about, 1, true) then
				wrong = self:show(fact.subject)
			elseif other and fits.other ~= "" and other.kind == "name" then
				local role = self:role(other.text, call)
				wrong = role ~= "" and not fits.other:find(role, 1, true) and self:show(other.text) or ""
				-- Claims about a callback's parameters can only refer to that callback.
				if fits.other:find("C", 1, true) and fact.subject:find(".", 1, true) and fact.subject:match("^p%d+") ~= other.text then
					wrong = self:show(other.text)
				end
			end
		end
		if wrong ~= "" and not is_overruled(self.facts, fact) then
			self:lack("the claim " .. claims.serialize(fact.claim) .. " can't be about `" .. wrong .. "`", "", fact.subject, { fact.claim })
		end
	end
end

-- Whether C calls one of the functions in this layout forever.
function Deriver:is_called_forever(name)
	--: is(name, String)
	--: returns(Boolean)
	local layout = self.library.layouts[name]
	for _, field in ipairs(layout and layout.fields or {}) do
		local callback = field.callback
		if callback and callback.keeper == FOREVER then
			return true
		end
	end
	return false
end

-- 0 if no callback in this layout, or in what it points to, stays after a call. 1: only in itself. 2: further in
function Deriver:depth_of_staying(name, seen)
	--: is(name, String); is(seen, Map(String, Boolean))
	--: returns(Number)
	local layout, depth = self.library.layouts[name], 0
	if not layout or seen[name] then
		return 0
	end
	seen[name] = true
	for _, field in ipairs(layout.fields) do
		local callback = field.callback
		if callback and callback.stays then
			depth = math.max(depth, 1)
		elseif field.memory ~= "" and self:depth_of_staying(field.memory, seen) > 0 then
			depth = 2
		end
	end
	return depth
end

-- Checks relationships between parameters.
function Deriver:check_plan(plans, call)
	--: is(plans, List(Param)); is(call, Call)
	--: returns()
	local first = call.results[1]
	for index, plan in ipairs(plans) do
		local subject = "p" .. index
		if plan.how == "memory" or plan.how == "value" then
			local depth = self:depth_of_staying(plan.memory, {})
			local is_kept = first ~= nil and #call.results == 1 and first.how == "handle" and first.from == 0 and first.is_new and call.failure.how == "null"
			if plan.keep ~= "forever" and self:is_called_forever(plan.memory) then
				self:unsupported("C calls the functions in `" .. plan.label .. "` forever, and no claim says that it keeps them: is_kept_forever(it)", subject)
			elseif depth > 0 and not is_kept and plan.keep ~= "forever" then
				self:unsupported("the result has to keep the functions in `" .. plan.label .. "`, and isn't a new object, or NULL after a failure", subject)
			elseif depth > 1 then
				self:unsupported("functions that the result keeps are in a struct inside of `" .. plan.label .. "`", subject)
			end
		end
		for _, size in ipairs(plan.sizes) do
			local memory = plans[size.of]
			if not memory or memory.how ~= "memory" and memory.how ~= "bytes" and memory.how ~= "position_in_string"
				or plan.how == "count" and not memory.writes and memory.how ~= "position_in_string" then
				self:unsupported("`" .. plan.label .. "` is the length of something that isn't memory for it", subject)
			end
		end
		local callback = plan.callback
		local keeper = plans[callback and callback.keeper or plan.keeper]
		local is_during = callback ~= nil and callback.is_during
		if (callback or plan.keep == "param") and not is_during and (not keeper or keeper.how ~= "handle" and keeper.how ~= "id"
			or keeper.nullable or keeper.keep == "release" or keeper == plan
			or keeper.how == "id" and callback ~= nil and callback.is_through) then
			self:unsupported("what keeps `" .. plan.label .. "` isn't an object that is always there", subject)
		elseif plan.keep == "result" and plan.keeper > 0 then
			local is_there = false
			for _, result in ipairs(call.results) do is_there = is_there or result.from == plan.keeper and result.how == "handle" end
			if not is_there then self:unsupported("what keeps `" .. plan.label .. "` isn't an object", subject) end
		elseif plan.keep == "place" then
			local index = plans[plan.slot.index]
			if not keeper or keeper.how ~= "handle" or keeper.nullable or keeper.keep == "release" or plan.slot.index > 0 and not (index and index.how == "number") then
				self:unsupported("what keeps `" .. plan.label .. "` isn't an object that is always there, or the number of the place isn't one", subject)
			end
		elseif plan.keep == "result" and not (first and (first.how == "handle" or first.how == "id") and first.from == 0) then
			self:unsupported("the result keeps `" .. plan.label .. "`, and isn't an object", subject)
		end
	end
end

-- Reports claims that would have helped if they were for this version.
function Deriver:explain_old()
	if #self.old == 0 then
		return
	end
	local list, seen = {}, {}
	--: is(list, List(Claim)); is(seen, Map(Claim, Boolean))
	for _, claim in ipairs(self.old) do
		if not seen[claim] then
			seen[claim] = true
			list[#list + 1] = claim
		end
	end
	local theirs = list[1]
	local evidence = theirs and theirs.evidence[1]
	self:miss(self.name, (self.version == "" and "no claim says which version of the library this is" or "this is " .. self.version)
		.. ", and " .. (#list == 1 and "this claim was" or "these " .. #list .. " claims were") .. " only seen in the code of "
		.. (evidence and evidence.source .. " " .. evidence.version or "another"), "", "", 0, 0, list)
	local last = self.missing[#self.missing]
	if last then
		last.is_old = true
	end
end

-- A name that isn't a function: a constant, or a struct for a constructor.
function Deriver:other_name(name)
	--: is(name, String)
	--: returns()
	if PLAIN[name] then
		return
	end
	local type = self.header:type(name) or self.header:type("struct " .. name)
	local record = type and resolve(type).record
	if type and record and resolve(type).kind == "record" then
		local shape, why = self:shape_of(record)
		if not shape or shape.trouble ~= "" then
			self:miss(name, "it can't be passed to Lua: " .. (shape and shape.trouble or why), "", "", 0, 0, {})
		end
		return
	end
	local value, why = self.header:constant(name)
	local number = value and expressions.to_number(value)
	if value and value.kind == "string" then
		self.strings[name] = value.text
	elseif number then
		self.constants[name] = number
	else
		self:miss(name, value and "it has no exact Number" or why or "the header doesn't have it", "", "", 0, 0, {})
	end
end

-- Groups the claims by subject.
function Deriver:sort_claims(list)
	--: is(list, List(Claim))
	--: returns()
	for _, claim in ipairs(list) do
		local is_old = not holds(claim, self.version)
		if (claim.name == "is_never_after" or claim.name == "is_unfinished_until") and not is_old then
			local remembered_function_name = (claim.arguments[2] or NO_ARGUMENT).text
			local calls_to_remember = self.remembered[remembered_function_name] or {}
			local to_remember = { claim_about_calls = claim, object_argument_index = claim.name == "is_never_after" and 1 or 3, function_name_in_claim = remembered_function_name }
			--: is(to_remember, CallToRemember)
			calls_to_remember[#calls_to_remember + 1] = to_remember
			self.remembered[remembered_function_name] = calls_to_remember
		end
		if claim.subject ~= "" then
			self.starts_threads = self.starts_threads or claim.name == "starts_threads" and not is_old
			if claim.name == "is_released_by" and not is_old then
				self.enders[(claim.arguments[2] or NO_ARGUMENT).text] = true
			end
			local map = is_old and self.old_by_subject or self.by_subject
			local own = map[claim.subject] or {}
			own[#own + 1] = claim
			map[claim.subject] = own
		else
			local word = WORDS[claim.name]
			local about = word and word.shape:find("s", 1, true)
			local text = about and (claim.arguments[about] or NO_ARGUMENT).text or ""
			local name, path = text:match("^([^.]*)%.?(.*)$")
			local tag = name ~= "" and self:key_of_type(name or "") or nil
			local key = about and (tag or "") .. (path ~= "" and "/" .. (path or "") or "") or ""
			local wrong = self:wrong_with(claim, function(one)
				if one == "result" and (claim.name == "is_called_until" or claim.name == "is_called_through") then
					return nil
				end
				local own, rest = one:match("^([^.]*)%.?(.*)$")
				local type = self.header:type(own or "") or self.header:type("struct " .. (own or ""))
					or self.header:type("union " .. (own or ""))
				if FLOATS[one] then
					return nil
				elseif not type then
					return "the header has no type " .. (own or "")
				elseif rest ~= "" and not follow(type, rest or "") then
					return "there's no field " .. one
				end
				return nil
			end)
			if wrong or about and not tag then
				self.strange[#self.strange + 1] = claim
				if tag then
					local own = self.wrong_by_type[tag] or {}
					own[#own + 1] = claim
					self.wrong_by_type[tag] = own
				end
			else
				local map = is_old and self.old_by_type or self.by_type
				local own = map[key] or {}
				own[#own + 1] = claim
				map[key] = own
				local other = (claim.arguments[2] or NO_ARGUMENT).text:match("^[^.]+%.(.+)$")
				if claim.name == "is_at_most" and tag and other and not is_old then
					local orders = self.orders[tag] or {}
					local order = { low = path or "", high = other }
					--: is(order, Order)
					orders[#orders + 1] = order
					self.orders[tag] = orders
				elseif claim.name == "starts_threads" and not is_old then
					self.starts_threads = true
				end
				if tag and other and (claim.name == "is_only_for" or claim.name == "is_never_for") then
					local deciders = self.deciders[tag] or {}
					deciders[#deciders + 1] = other
					self.deciders[tag] = deciders
				end
				if tag and not is_old and COUNTERS[claim.name] then
					for _, at in ipairs(COUNTERS[claim.name] or {}) do
						self.counters[tag .. "/" .. ((claim.arguments[at] or NO_ARGUMENT).text:match("^[^.]+%.(.+)$") or "")] = true
					end
				end
				if claim.name == "is_length_of" or claim.name == "is_size_of" or claim.name == "is_count_of" then
					local length = (claim.arguments[1] or NO_ARGUMENT).text:match("^[^.]+%.(.+)$")
					self.lengths[(tag or "") .. "/" .. (length or "")] = true
				end
			end
		end
	end
end

-- Finds the structs that any claim calls an object. They count as objects in all functions.
function Deriver:find_objects(list)
	--: is(list, List(Claim))
	--: returns()
	for _, claim in ipairs(list) do
		local name = claim.arguments[2]
		if claim.name == "is_handle" and name then
			local type = self.header:type(name.text) or self.header:type("struct " .. name.text)
			local target = type and resolve(type)
			local to = target and target.kind == "pointer" and target.to or nil
			local record = to and resolve(to).record or target and target.record
			if record then
				self.objects[record] = self.objects[record] ?? name.text
			end
		end
	end
end

return function(input)
	--: is(input, Input)
	local library = { declarations = {}, layouts = {}, calls = {}, kinds = {}, releases = {}, empties = {}, ids = {}, starts = {} }
	--: is(library, Library)
	local self = setmetatable({ header = input.header, library = library, version = input.version, missing = {}, strange = {},
		platform = input.platform, remembered = {}, enders = {}, orders = {}, deciders = {}, counters = {}, field_types = {}, starts_threads = false,
		constants = {}, strings = {}, texts = {}, signatures = {}, declared = {}, shapes = {}, objects = {}, lengths = {},
		by_subject = {}, by_type = {}, old_by_subject = {}, old_by_type = {}, wrong_by_type = {},
		name = "", is_whole = true, from = 0, to = 0, params = {}, labels = {}, facts = {}, old_facts = {}, old = {},
		used = {}, own_field = nil, part_plans = {}, part_record = nil }, Deriver)
	self:find_objects(input.claims)
	self:sort_claims(input.claims)
	for _, name in ipairs(input.names) do
		if input.header.functions[name:match("^[^.]+") or name] then
			self:call(name)
		elseif PLAIN[name] or input.header:type(name) or input.header:type("struct " .. name) or input.header.macros[name]
			or input.header:constant(name) then
			self:other_name(name)
		else
			self:call(name)
		end
	end
	local derived = { library = library, missing = self.missing, constants = self.constants, strings = self.strings,
		texts = self.texts, signatures = self.signatures, strange = self.strange, fields = function()
			return self:field_names()
		end }
	--: is(derived, Derived)
	return derived
end
