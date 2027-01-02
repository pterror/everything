-- Computes the style of each element of a page: the cascade (CSS Cascade 5) over the user agent's and the page's style sheets. Declarations
-- that we don't support take part in the cascade, so that pages.unsupported_features can name those that would have won.
local binary_search = require("binary_search")
local css = require("pages.css")
local user_agent_styles = require("pages.user_agent_styles")
local media = require("pages.media")
local properties = require("pages.properties")
local selectors = require("pages.selectors")
local tree = require("pages.dom_tree")

local M = {}

--: local Token = css.Token
--: local Element = tree.Element
--: local Style = properties.Style
--: local Selector = selectors.Selector
-- sheet_name: "" for a style attribute, "HTML" for the user agent's styles, "<style> " and its number, "sheet " and its number for one of
-- Options.additional_sheets, or the URL. line: from 1, or 0 for an attribute. start_byte: offset in the sheet, or of the element for an
-- attribute.
--: SourceLocation = { sheet_name = String, line = Number, start_byte = Number }
-- A use of something that we don't support. description: as in the source. condition: "" if the feature itself isn't supported, otherwise
-- the selector or condition that we can't evaluate. is_interactive: it only applies during a user interaction, such as with :hover.
--: UnsupportedFeature = { id = Number, description = String, condition = String, location = SourceLocation, is_interactive = Boolean }
--: UnresolvedDeclaration = { property_name = String, value_tokens = List(Token) }
-- unresolved: set if the value contains var(); it's parsed after substitution. custom_property: set if it declares one. Otherwise,
-- longhands has the values.
--: ParsedDeclaration = { id = Number, longhands = List(properties.LonghandValue), unresolved = Optional(UnresolvedDeclaration), custom_property = Optional(UnresolvedDeclaration), is_important = Boolean, location = SourceLocation, text = String }
--: UnknownCondition = { discriminator = "unknown", text = String }
--: MediaCondition = { discriminator = "media", condition_tokens = List(Token) }
--: SupportsCondition = { discriminator = "supports", condition_tokens = List(Token) }
--: Condition = OneOf(UnknownCondition, MediaCondition, SupportsCondition)
-- origin_rank: 0 for the user agent, 2 for the page. Presentational hints have 1 and style attributes 3.
--: CascadeRule = { id = Number, selector = Selector, declarations = List(ParsedDeclaration), conditions = List(Condition), origin_rank = Number }
-- An @font-face rule. urls: those in its `src`.
--: FontFace = { family = String, urls = List(String), feature = UnsupportedFeature }
-- unsupported_features: those that don't belong to an element. missing_urls: the style sheets that find_style_sheet didn't have.
--: StyleSheets = { page = tree.Page, rules = List(CascadeRule), unsupported_features = List(UnsupportedFeature), font_faces = List(FontFace), missing_urls = List(String), is_quirks_mode = Boolean, last_id = Number }
-- unsupported_features: the declarations that would have won for this element.
--: ComputedStyle = { id = Number, style = Style, custom_properties = Map(String, List(Token)), unsupported_features = List(UnsupportedFeature) }
-- The styles in one environment. get_pseudo_element_style returns nil if no rule is for that pseudo-element. find_author_declaration
-- returns the text of some declaration of the page's rules for the element, or nil if there is none.
--: Styling = { get_computed_style = Function({ Element }, { ComputedStyle }), get_pseudo_element_style = Function({ Element, OneOf("before", "after") }, { Optional(ComputedStyle) }), find_author_declaration = Function({ Element }, { Optional(String) }), environment = media.MediaEnvironment }
-- Gets a URL and the name of the importing sheet, or "" if the document links to it. Returns the text, or nil if it isn't available (yet).
--: FindStyleSheet = Function({ String, String }, { Optional(String) })
-- additional_sheets: CSS that comes before the page's own style sheets. pause_style_loading: called regularly.
--: Options = { pause_style_loading = Optional(Function({}, {})), additional_sheets = Optional(List(String)), find_style_sheet = Optional(FindStyleSheet) }
--: is_data_type(Options)
-- order: among declarations with the same priority, the one with the highest order wins.
--: MatchedDeclaration = { priority = Number, order = Number, declaration = ParsedDeclaration, match_result = selectors.MatchResult, unknown_condition = String }

local ORIGIN_RANK_WEIGHT = 1e14
local SPECIFICITY = 1e6

local function has_var_function(tokens)
	--: is(tokens, List(Token))
	--: returns(Boolean)
	for _, token in ipairs(tokens) do if token.token_type == "function" and token.text == "var" then return true end end
	return false
end

-- Loading style sheets --------------------------------------------------------------------------------------------------------

local function request_style_sheet(sheets, url, importing_sheet_name, options, requested_sheets, add_sheet_text)
	--: is(sheets, StyleSheets); is(url, String); is(importing_sheet_name, String); is(options, Options); is(requested_sheets, Set(String)); is(add_sheet_text, Function({ String }, {}))
	--: returns()
	local key = importing_sheet_name .. "\0" .. url
	-- Prevents endless imports of a sheet that imports itself.
	if importing_sheet_name ~= "" and requested_sheets[key] then return end
	requested_sheets[key] = true
	local text = options.find_style_sheet and options.find_style_sheet(url, importing_sheet_name) or nil
	if text then add_sheet_text(text) else sheets.missing_urls[#sheets.missing_urls + 1] = url end
end

local function parse_declaration(declaration, id, location, allows_quirks)
	--: is(declaration, css.Declaration); is(id, Number); is(location, SourceLocation); is(allows_quirks, Boolean)
	--: returns(ParsedDeclaration)
	local parsed_declaration = { id = id, longhands = {}, unresolved = nil, custom_property = nil, is_important = declaration.is_important, location = location, text = declaration.name .. ": " .. css.serialize_tokens(declaration.value_tokens) }
	--: is(parsed_declaration, ParsedDeclaration)
	if declaration.name:sub(1, 2) == "--" then parsed_declaration.custom_property = { property_name = declaration.name, value_tokens = declaration.value_tokens }
	elseif has_var_function(declaration.value_tokens) then parsed_declaration.unresolved = { property_name = declaration.name, value_tokens = declaration.value_tokens }
	else parsed_declaration.longhands = properties.parse_declaration(declaration.name, declaration.value_tokens, allows_quirks) end
	return parsed_declaration
end

-- Returns the selector of a nested rule as one that doesn't need the parent rule (CSS Nesting 1).
local function expand_nested_selector(prelude, parent_selector_tokens)
	--: is(prelude, List(Token)); is(parent_selector_tokens, List(Token))
	--: returns(List(Token))
	local expanded_tokens = {}
	--: is(expanded_tokens, List(Token))
	local function add_token(token_type, text)
		--: is(token_type, String); is(text, String)
		--: returns()
		expanded_tokens[#expanded_tokens + 1] = { token_type = token_type, text = text, number = 0, unit = "", start_byte = 0, is_whole = false }
	end
	local function add_parent_selector()
		add_token(":", ":")
		add_token("function", "is")
		for _, token in ipairs(parent_selector_tokens) do expanded_tokens[#expanded_tokens + 1] = token end
		add_token(")", ")")
	end
	for i, selector_tokens in ipairs(css.split_tokens(prelude, ",")) do
		if i > 1 then add_token(",", ",") end
		selector_tokens = css.trim_whitespace(selector_tokens)
		local has_nesting_selector = false
		for _, token in ipairs(selector_tokens) do has_nesting_selector = has_nesting_selector or token.token_type == "&" end
		local first_token = selector_tokens[1]
		if not has_nesting_selector or first_token and (first_token.token_type == ">" or first_token.token_type == "+" or first_token.token_type == "~") then
			add_parent_selector()
			add_token("whitespace", " ")
		end
		for _, token in ipairs(selector_tokens) do if token.token_type == "&" then add_parent_selector() else expanded_tokens[#expanded_tokens + 1] = token end end
	end
	return expanded_tokens
end

function M.load(page, options)
	--: is(page, tree.Page); is(options, Options)
	--: returns(StyleSheets)
	local sheets = { page = page, rules = {}, unsupported_features = {}, font_faces = {}, missing_urls = {}, is_quirks_mode = page.quirks_mode == "quirks", last_id = 0 }
	--: is(sheets, StyleSheets)
	local requested_sheets = {}
	--: is(requested_sheets, Set(String))

	local function add_style_sheet(text, sheet_name, origin_rank, conditions)
		--: is(text, String); is(sheet_name, String); is(origin_rank, Number); is(conditions, List(Condition))
		--: returns()
		local line_starts = { 0 }
		--: is(line_starts, List(Number))
		for line_start in text:gmatch("\n()") do if type(line_start) == "number" then line_starts[#line_starts + 1] = line_start - 1 end end
		local function get_location(byte)
			--: is(byte, Number)
			--: returns(SourceLocation)
			-- The first line begins at byte 0, so there is always such a line.
			return { sheet_name = sheet_name, line = binary_search.find_index_of_last_number_not_greater_than(line_starts, byte), start_byte = byte }
		end
		local function create_unsupported_feature(description, condition, start_byte)
			--: is(description, String); is(condition, String); is(start_byte, Number)
			--: returns(UnsupportedFeature)
			sheets.last_id = sheets.last_id + 1
			return { id = sheets.last_id, description = description, condition = condition, location = get_location(start_byte), is_interactive = false }
		end
		local function parse_declarations(declarations)
			--: is(declarations, List(css.Declaration))
			--: returns(List(ParsedDeclaration))
			local parsed_declarations = {}
			--: is(parsed_declarations, List(ParsedDeclaration))
			for _, declaration in ipairs(declarations) do
				sheets.last_id = sheets.last_id + 1
				parsed_declarations[#parsed_declarations + 1] = parse_declaration(declaration, sheets.last_id, get_location(declaration.start_byte), sheets.is_quirks_mode and origin_rank > 0)
			end
			return parsed_declarations
		end
		local add_rules
		local function add_conditional_rules(condition, inner_rules, declarations, parent_selector_tokens, outer_conditions)
			--: is(condition, Condition); is(inner_rules, List(css.Rule)); is(declarations, List(css.Declaration)); is(parent_selector_tokens, Optional(List(Token))); is(outer_conditions, List(Condition))
			--: returns()
			local all_conditions = {}
			--: is(all_conditions, List(Condition))
			for i, outer_condition in ipairs(outer_conditions) do all_conditions[i] = outer_condition end
			all_conditions[#all_conditions + 1] = condition
			add_rules(inner_rules, parent_selector_tokens, all_conditions)
			-- Declarations directly in a conditional rule that is nested in a style rule.
			if parent_selector_tokens and #declarations > 0 then
				for _, selector in ipairs(selectors.parse(parent_selector_tokens) or {}) do
					sheets.rules[#sheets.rules + 1] = { id = #sheets.rules + 1, selector = selector, declarations = parse_declarations(declarations), conditions = all_conditions, origin_rank = origin_rank }
				end
			end
		end
		-- parent_selector_tokens: the selector list of the style rule that contains these rules, or nil.
		function add_rules(rule_list, parent_selector_tokens, outer_conditions)
			--: is(rule_list, List(css.Rule)); is(parent_selector_tokens, Optional(List(Token))); is(outer_conditions, List(Condition))
			--: returns()
			local can_import = true
			for _, rule in ipairs(rule_list) do
				if rule.discriminator == "style_rule" then
					can_import = false
					local prelude = parent_selector_tokens and expand_nested_selector(rule.prelude, parent_selector_tokens) or rule.prelude
					local selector_list = selectors.parse(prelude)
					if selector_list then
						local declarations = parse_declarations(rule.declarations)
						if #declarations > 0 then
							for _, selector in ipairs(selector_list) do sheets.rules[#sheets.rules + 1] = { id = #sheets.rules + 1, selector = selector, declarations = declarations, conditions = outer_conditions, origin_rank = origin_rank } end
						end
						if #rule.rules > 0 then add_rules(rule.rules, prelude, outer_conditions) end
					end
				elseif rule.name == "import" then
					if can_import and not rule.has_block then
						local prelude = css.trim_whitespace(rule.prelude)
						local first_token = prelude[1]
						local url, position = nil, 2
						--: is(url, Optional(String))
						if first_token and (first_token.token_type == "string" or first_token.token_type == "url") then url = first_token.text
						elseif first_token and first_token.token_type == "function" and first_token.text == "url" then
							local arguments, next_position = css.get_block_contents(prelude, 1)
							local url_token = css.trim_whitespace(arguments)[1]
							url, position = url_token and url_token.text or nil, next_position
						end
						local import_url = url
						if import_url then
							local condition_tokens, is_supported = {}, true
							--: is(condition_tokens, List(Token))
							for token_position = position, #prelude do
								local token = prelude[token_position]
								if token then
									condition_tokens[#condition_tokens + 1] = token
									if token.token_type == "function" or token.token_type == "ident" and token.text:lower() == "layer" then is_supported = false end
								end
							end
							local import_conditions = {}
							--: is(import_conditions, List(Condition))
							for condition_index, condition in ipairs(outer_conditions) do import_conditions[condition_index] = condition end
							condition_tokens = css.trim_whitespace(condition_tokens)
							if not is_supported then import_conditions[#import_conditions + 1] = { discriminator = "unknown", text = "@import " .. css.serialize_tokens(condition_tokens) } elseif #condition_tokens > 0 then import_conditions[#import_conditions + 1] = { discriminator = "media", condition_tokens = condition_tokens } end
							request_style_sheet(sheets, import_url, sheet_name, options, requested_sheets, function(sheet_text) add_style_sheet(sheet_text, import_url, origin_rank, import_conditions) end)
						end
					end
				elseif rule.name == "media" then
					can_import = false
					add_conditional_rules({ discriminator = "media", condition_tokens = rule.prelude }, rule.rules, rule.declarations, parent_selector_tokens, outer_conditions)
				elseif rule.name == "supports" then
					can_import = false
					add_conditional_rules({ discriminator = "supports", condition_tokens = rule.prelude }, rule.rules, rule.declarations, parent_selector_tokens, outer_conditions)
				elseif rule.name == "layer" or rule.name == "container" or rule.name == "scope" then
					if rule.has_block then
						can_import = false
						add_conditional_rules({ discriminator = "unknown", text = "@" .. rule.name .. " " .. css.serialize_tokens(css.trim_whitespace(rule.prelude)) }, rule.rules, rule.declarations, parent_selector_tokens, outer_conditions)
					end
				elseif rule.name == "font-face" then
					can_import = false
					local family, urls = "", {}
					--: is(urls, List(String))
					for _, descriptor in ipairs(rule.declarations) do
						if descriptor.name == "font-family" then
							local first_token = css.trim_whitespace(descriptor.value_tokens)[1]
							if first_token and first_token.token_type == "string" then family = first_token.text else family = css.serialize_tokens(css.trim_whitespace(descriptor.value_tokens)) end
						elseif descriptor.name == "src" then
							for position, token in ipairs(descriptor.value_tokens) do
								if token.token_type == "url" then urls[#urls + 1] = token.text
								elseif token.token_type == "function" and token.text == "url" then
									local arguments = css.get_block_contents(descriptor.value_tokens, position)
									local url_token = css.trim_whitespace(arguments)[1]
									if url_token then urls[#urls + 1] = url_token.text end
								end
							end
						end
					end
					sheets.font_faces[#sheets.font_faces + 1] = { family = family, urls = urls, feature = create_unsupported_feature("@font-face " .. family, "", rule.start_byte) }
				elseif rule.name == "namespace" then
					can_import = false
					sheets.unsupported_features[#sheets.unsupported_features + 1] = create_unsupported_feature("@namespace", "", rule.start_byte)
				elseif rule.name ~= "charset" then can_import = false end
				-- Other rules, such as @page, @keyframes or @counter-style, only take effect through declarations that are reported as
				-- unsupported.
			end
		end
		add_rules(css.parse_style_sheet(text), nil, conditions)
	end

	add_style_sheet(user_agent_styles.STYLE_SHEET, "HTML", 0, {})
	if sheets.is_quirks_mode then add_style_sheet(user_agent_styles.QUIRKS_STYLE_SHEET, "HTML", 0, {}) end
	for i, text in ipairs(options.additional_sheets or {}) do add_style_sheet(text, "sheet " .. i, 2, {}) end
	local style_element_count, pause = 0, options.pause_style_loading
	for _, element in ipairs(tree.list_descendant_elements(page.root, pause)) do
		if pause then pause() end
		local attributes = element.attributes
		local media_tokens = attributes.media and css.trim_whitespace(css.tokenize(attributes.media)) or {}
		local conditions = {}
		--: is(conditions, List(Condition))
		if #media_tokens > 0 then conditions[1] = { discriminator = "media", condition_tokens = media_tokens } end
		if element.name == "style" and element.element_namespace ~= "math" then
			local mime_type = (attributes.type or ""):lower()
			style_element_count = style_element_count + 1
			if mime_type == "" or mime_type == "text/css" then add_style_sheet(tree.get_text_content(element), "<style> " .. style_element_count, 2, conditions) end
		elseif element.name == "link" and element.element_namespace == "html" and attributes.href and attributes.href ~= "" and not attributes.disabled then
			local link_types, is_style_sheet, is_alternate = (attributes.rel or ""):lower(), false, false
			for link_type in link_types:gmatch("%S+") do
				is_style_sheet = is_style_sheet or link_type == "stylesheet"
				is_alternate = is_alternate or link_type == "alternate"
			end
			local mime_type = (attributes.type or "text/css"):lower()
			local url = attributes.href
			if url and is_style_sheet and not is_alternate and (mime_type == "text/css" or mime_type == "") then
				request_style_sheet(sheets, url, "", options, requested_sheets, function(sheet_text) add_style_sheet(sheet_text, url, 2, conditions) end)
			end
		end
	end
	return sheets
end

-- Conditions -------------------------------------------------------------------------------------------------------------------

local function evaluate_supports_condition(tokens)
	--: is(tokens, List(Token))
	--: returns(media.ConditionResult)
	tokens = css.trim_whitespace(tokens)
	local result, operator, is_negated, position = nil, "", false, 1
	--: is(result, Optional(media.ConditionResult))
	while position <= #tokens do
		local token = tokens[position]
		if not token then break end
		local keyword = token.token_type == "ident" and token.text:lower() or ""
		if token.token_type == "whitespace" then position = position + 1
		elseif keyword == "not" then is_negated, position = true, position + 1
		elseif keyword == "and" or keyword == "or" then operator, position = keyword, position + 1
		elseif token.token_type == "(" or token.token_type == "function" then
			local block_tokens, next_position = css.get_block_contents(tokens, position)
			local operand = "unknown"
			--: is(operand, media.ConditionResult)
			block_tokens = css.trim_whitespace(block_tokens)
			local name_token, colon_token = block_tokens[1], block_tokens[2]
			if token.token_type == "(" and name_token then
				if colon_token and colon_token.token_type == "whitespace" then colon_token = block_tokens[3] end
				if name_token.token_type == "ident" and colon_token and colon_token.token_type == ":" then
					local value_tokens, is_after_colon = {}, false
					--: is(value_tokens, List(Token))
					for _, inner_token in ipairs(block_tokens) do
						if is_after_colon then value_tokens[#value_tokens + 1] = inner_token elseif inner_token.token_type == ":" then is_after_colon = true end
					end
					operand = properties.check_browser_support(name_token.text:lower(), css.trim_whitespace(value_tokens))
				else operand = evaluate_supports_condition(block_tokens) end
			end
			if is_negated then
				is_negated = false
				if operand == "yes" then operand = "no" elseif operand == "no" then operand = "yes" end
			end
			if result == nil then result = operand
			elseif operator == "and" then result = (result == "no" or operand == "no") and "no" or (result == "unknown" or operand == "unknown") and "unknown" or "yes"
			else result = (result == "yes" or operand == "yes") and "yes" or (result == "unknown" or operand == "unknown") and "unknown" or "no" end
			position = next_position
		else return "no" end
	end
	return result or "no"
end

-- Returns whether all conditions hold, and the text of the first one that we can't evaluate, or "".
local function evaluate_conditions(conditions, environment)
	--: is(conditions, List(Condition)); is(environment, media.MediaEnvironment)
	--: returns(media.ConditionResult, String)
	local unknown_condition = ""
	for _, condition in ipairs(conditions) do
		local result, condition_text = "unknown", ""
		--: is(result, media.ConditionResult)
		if condition.discriminator == "media" then result, condition_text = media.evaluate(condition.condition_tokens, environment), "@media " .. css.serialize_tokens(css.trim_whitespace(condition.condition_tokens))
		elseif condition.discriminator == "supports" then result, condition_text = evaluate_supports_condition(condition.condition_tokens), "@supports " .. css.serialize_tokens(css.trim_whitespace(condition.condition_tokens))
		else condition_text = condition.text end
		if result == "no" then return "no", "" end
		if result == "unknown" and unknown_condition == "" then unknown_condition = condition_text end
	end
	return unknown_condition == "" and "yes" or "unknown", unknown_condition
end

-- Lists the viewport widths, sorted, at which the result of a media query can change: at each of them or right above it.
function M.list_width_breakpoints(sheets, environment)
	--: is(sheets, StyleSheets); is(environment, media.MediaEnvironment)
	--: returns(List(Number))
	local width_breakpoints, seen_widths, unique_widths = {}, {}, {}
	--: is(width_breakpoints, List(Number)); is(seen_widths, Set(Number)); is(unique_widths, List(Number))
	local seen_conditions = {}
	--: is(seen_conditions, Set(List(Condition)))
	for _, rule in ipairs(sheets.rules) do
		if not seen_conditions[rule.conditions] then
			seen_conditions[rule.conditions] = true
			for _, condition in ipairs(rule.conditions) do if condition.discriminator == "media" then media.collect_width_breakpoints(condition.condition_tokens, environment, width_breakpoints) else end end
		end
	end
	for _, width in ipairs(width_breakpoints) do
		if width > 0 and not seen_widths[width] then
			seen_widths[width] = true
			unique_widths[#unique_widths + 1] = width
		end
	end
	table.sort(unique_widths)
	return unique_widths
end

-- The cascade --------------------------------------------------------------------------------------------------------------------

--: ActiveRule = { rule = CascadeRule, condition_result = media.ConditionResult, unknown_condition = String }
--: RuleMatch = { active_rule = ActiveRule, match_result = selectors.MatchResult }

local function add_rule_to_index(rules_by_key, key, active_rule)
	--: is(rules_by_key, Map(String, List(ActiveRule))); is(key, String); is(active_rule, ActiveRule)
	--: returns()
	local rules = rules_by_key[key]
	if rules then rules[#rules + 1] = active_rule else rules_by_key[key] = { active_rule } end
end

-- Pseudo-elements that we don't support and that change how the element looks without user interaction.
local VISIBLE_PSEUDO_ELEMENTS = { ["first-letter"] = true, ["first-line"] = true, marker = true }
--: is(VISIBLE_PSEUDO_ELEMENTS, Set(String))

function M.create_styling(sheets, environment)
	--: is(sheets, StyleSheets); is(environment, media.MediaEnvironment)
	--: returns(Styling)
	local rules_by_id, rules_by_class, rules_by_type, other_rules = {}, {}, {}, {}
	--: is(rules_by_id, Map(String, List(ActiveRule))); is(rules_by_class, Map(String, List(ActiveRule))); is(rules_by_type, Map(String, List(ActiveRule))); is(other_rules, List(ActiveRule))
	local is_quirks_mode = sheets.is_quirks_mode
	local condition_results, unknown_conditions = {}, {}
	--: is(condition_results, Map(List(Condition), media.ConditionResult)); is(unknown_conditions, Map(List(Condition), String))
	for _, rule in ipairs(sheets.rules) do
		local condition_result = condition_results[rule.conditions]
		if not condition_result then
			local new_result, unknown_condition = evaluate_conditions(rule.conditions, environment)
			condition_result, condition_results[rule.conditions], unknown_conditions[rule.conditions] = new_result, new_result, unknown_condition
		end
		if condition_result ~= "no" then
			local active_rule = { rule = rule, condition_result = condition_result, unknown_condition = unknown_conditions[rule.conditions] or "" }
			--: is(active_rule, ActiveRule)
			local feature_kind, feature_name = selectors.get_required_feature(rule.selector)
			if feature_kind == "id" then add_rule_to_index(rules_by_id, is_quirks_mode and feature_name:lower() or feature_name, active_rule)
			elseif feature_kind == "class" then add_rule_to_index(rules_by_class, is_quirks_mode and feature_name:lower() or feature_name, active_rule)
			elseif feature_kind == "type" then add_rule_to_index(rules_by_type, feature_name, active_rule)
			else other_rules[#other_rules + 1] = active_rule end
		end
	end

	local last_id = sheets.last_id
	local function next_id()
		last_id = last_id + 1
		return last_id
	end
	local default_font_size = environment.default_font_size
	local initial_style = properties.create_initial_style(default_font_size, false)
	local initial_computed_style = { id = 0, style = initial_style, custom_properties = {}, unsupported_features = {} }
	--: is(initial_computed_style, ComputedStyle)
	local root_font_size, body_color = default_font_size, initial_style.color

	-- Lists the rules that match an element or one of its pseudo-elements.
	local function match_rules(element)
		--: is(element, Element)
		--: returns(List(RuleMatch))
		local matches = {}
		--: is(matches, List(RuleMatch))
		local function add_matches(active_rules)
			--: is(active_rules, Optional(List(ActiveRule)))
			--: returns()
			for _, active_rule in ipairs(active_rules or {}) do
				local match_result = selectors.match(active_rule.rule.selector, element, is_quirks_mode)
				if match_result ~= "no" then matches[#matches + 1] = { active_rule = active_rule, match_result = match_result } end
			end
		end
		local attributes = element.attributes
		local id = attributes.id
		if id then add_matches(rules_by_id[is_quirks_mode and id:lower() or id]) end
		if attributes.class then
			local seen_classes = {}
			--: is(seen_classes, Set(String))
			for class_name in attributes.class:gmatch("[^ \t\r\n\f]+") do
				if is_quirks_mode then class_name = class_name:lower() end
				if not seen_classes[class_name] then
					seen_classes[class_name] = true
					add_matches(rules_by_class[class_name])
				end
			end
		end
		add_matches(rules_by_type[element.name:lower()])
		add_matches(other_rules)
		return matches
	end

	local function substitute_variables(tokens, custom_properties, depth)
		--: is(tokens, List(Token)); is(custom_properties, Map(String, List(Token))); is(depth, Number)
		--: returns(Optional(List(Token)))
		if not has_var_function(tokens) then return tokens end
		if depth > 30 then return nil end
		local substituted_tokens, position = {}, 1
		--: is(substituted_tokens, List(Token))
		while position <= #tokens do
			local token = tokens[position]
			if not token then break end
			if token.token_type == "function" and token.text == "var" then
				local arguments, next_position = css.get_block_contents(tokens, position)
				local argument_lists = css.split_tokens(arguments, ",")
				local name_token = css.trim_whitespace(argument_lists[1] or {})[1]
				local variable_tokens = name_token and custom_properties[name_token.text] or nil
				local replacement = variable_tokens and substitute_variables(variable_tokens, custom_properties, depth + 1) or nil
				if not replacement and #argument_lists > 1 then
					local fallback_tokens, is_after_comma = {}, false
					--: is(fallback_tokens, List(Token))
					for _, argument_token in ipairs(arguments) do
						if is_after_comma then fallback_tokens[#fallback_tokens + 1] = argument_token elseif argument_token.token_type == "," then is_after_comma = true end
					end
					replacement = substitute_variables(css.trim_whitespace(fallback_tokens), custom_properties, depth + 1)
				end
				if not replacement then return nil end
				for _, replacement_token in ipairs(replacement) do substituted_tokens[#substituted_tokens + 1] = replacement_token end
				position = next_position
			else substituted_tokens[#substituted_tokens + 1], position = token, position + 1 end
		end
		return substituted_tokens
	end

	local features_by_key = {}
	--: is(features_by_key, Map(String, UnsupportedFeature))
	local function get_unsupported_feature(declaration, condition, is_interactive, description)
		--: is(declaration, ParsedDeclaration); is(condition, String); is(is_interactive, Boolean); is(description, Optional(String))
		--: returns(UnsupportedFeature)
		local key = declaration.id .. (is_interactive and "p" or "a") .. condition .. (description or "")
		local feature = features_by_key[key]
		if not feature then
			feature = { id = next_id(), description = description or declaration.text, condition = condition, location = declaration.location, is_interactive = is_interactive }
			--: is(feature, UnsupportedFeature)
			features_by_key[key] = feature
		end
		return feature
	end

	local function compute_style(parent, matched_declarations, is_table)
		--: is(parent, ComputedStyle); is(matched_declarations, List(MatchedDeclaration)); is(is_table, Boolean)
		--: returns(ComputedStyle)
		table.sort(matched_declarations, function(a, b)
			--: is(a, MatchedDeclaration); is(b, MatchedDeclaration)
			if a.priority ~= b.priority then return a.priority > b.priority end
			return a.order > b.order
		end)
		local unsupported_features, seen_feature_ids = {}, {}
		--: is(unsupported_features, List(UnsupportedFeature)); is(seen_feature_ids, Set(Number))
		local function note_unsupported(matched_declaration, is_interactive, description)
			--: is(matched_declaration, MatchedDeclaration); is(is_interactive, Boolean); is(description, Optional(String))
			--: returns()
			local feature = get_unsupported_feature(matched_declaration.declaration, matched_declaration.unknown_condition, is_interactive, description)
			if not seen_feature_ids[feature.id] then
				seen_feature_ids[feature.id] = true
				unsupported_features[#unsupported_features + 1] = feature
			end
		end
		-- Custom properties come first, as all other values can contain them.
		local custom_properties, declared_custom_properties = parent.custom_properties, nil
		--: is(declared_custom_properties, Optional(Map(String, List(Token))))
		for _, matched_declaration in ipairs(matched_declarations) do
			local custom_property = matched_declaration.declaration.custom_property
			if custom_property then
				if not declared_custom_properties then
					declared_custom_properties = {}
				end
				if not declared_custom_properties[custom_property.property_name] then
					if matched_declaration.match_result == "yes" then declared_custom_properties[custom_property.property_name] = custom_property.value_tokens else note_unsupported(matched_declaration, matched_declaration.match_result == "interactive") end
				end
			end
		end
		if declared_custom_properties then
			local specified_custom_properties = {}
			--: is(specified_custom_properties, Map(String, List(Token)))
			for name, tokens in pairs(parent.custom_properties) do specified_custom_properties[name] = tokens end
			for name, tokens in pairs(declared_custom_properties) do
				local first_token = tokens[1]
				local keyword = first_token and #tokens == 1 and first_token.token_type == "ident" and first_token.text:lower() or ""
				if keyword == "initial" then specified_custom_properties[name] = nil elseif keyword ~= "inherit" and keyword ~= "unset" then specified_custom_properties[name] = tokens end
			end
			-- var() in custom properties is substituted on the element that declares them, not where they are used.
			custom_properties = {}
			for name, tokens in pairs(specified_custom_properties) do custom_properties[name] = substitute_variables(tokens, specified_custom_properties, 0) end
		end
		local style = properties.create_inherited_style(parent.style)
		local context = { style = style, parent_style = parent.style, root_font_size = root_font_size, viewport_width = environment.viewport_width, viewport_height = environment.viewport_height, prefers_dark = environment.prefers_dark, zero_width_ratio = environment.get_zero_width_ratio(parent.style.font_families), default_font_size = default_font_size, body_color = body_color, device_pixel_ratio = environment.device_pixel_ratio, is_quirks_mode = is_quirks_mode }
		--: is(context, properties.ComputationContext)
		local longhands_by_index = {}
		--: is(longhands_by_index, List(List(properties.LonghandValue)))
		for i, matched_declaration in ipairs(matched_declarations) do
			local declaration = matched_declaration.declaration
			local unresolved, longhands = declaration.unresolved, declaration.longhands
			if unresolved then
				local value_tokens = substitute_variables(unresolved.value_tokens, custom_properties, 0)
				longhands = value_tokens and properties.parse_declaration(unresolved.property_name, css.trim_whitespace(value_tokens), false) or {}
				-- Invalid at computed-value time: it behaves like "unset", without falling back to declarations of lower priority.
				if #longhands == 0 then longhands = properties.parse_declaration(unresolved.property_name, css.tokenize("unset"), false) end
			end
			longhands_by_index[i] = longhands
		end
		local function find_winning_value(property_name)
			--: is(property_name, String)
			--: returns(Optional(properties.ApplyValue))
			for i, matched_declaration in ipairs(matched_declarations) do
				if matched_declaration.match_result == "yes" then
					for _, longhand in ipairs(longhands_by_index[i] or {}) do if longhand.name == property_name and longhand.apply then return longhand.apply end end
				end
			end
			return nil
		end
		local apply_direction = find_winning_value("direction")
		if apply_direction then apply_direction(context) end
		local winning_values, winning_declarations = {}, {}
		--: is(winning_values, Map(String, properties.ApplyValue)); is(winning_declarations, Map(String, MatchedDeclaration))
		for i, matched_declaration in ipairs(matched_declarations) do
			-- If a declaration sets a longhand twice, the last value counts.
			local longhands = longhands_by_index[i] or {}
			for longhand_index = #longhands, 1, -1 do
				local longhand = longhands[longhand_index]
				if longhand then
					local property_name = properties.get_physical_property(longhand.name, style.is_rtl)
					if property_name == "all" then note_unsupported(matched_declaration, matched_declaration.match_result == "interactive")
					elseif not winning_values[property_name] then
						if matched_declaration.match_result == "yes" and longhand.apply then winning_values[property_name], winning_declarations[property_name] = longhand.apply, matched_declaration else note_unsupported(matched_declaration, matched_declaration.match_result == "interactive") end
					end
				end
			end
		end
		for _, property_name in ipairs(properties.EARLY_PROPERTIES) do
			local apply = winning_values[property_name]
			if apply then apply(context) end
			if property_name == "font-size" then properties.adjust_monospace_font_size(context) end
		end
		context.zero_width_ratio = environment.get_zero_width_ratio(style.font_families)
		for property_name, apply in pairs(winning_values) do if not properties.is_early_property(property_name) then apply(context) end end
		-- Values that are only unsupported in combination with others.
		if style.is_relatively_positioned and style.has_inset then
			local position_declaration = winning_declarations.position
			if position_declaration then note_unsupported(position_declaration, false, "position: relative; top, right, bottom or left") end
		end
		if style.overflow_y == "auto" and (style.height or style.max_height) then
			local overflow_declaration = winning_declarations["overflow-y"]
			if overflow_declaration then note_unsupported(overflow_declaration, false, "overflow: auto; height") end
		end
		-- Table boxes can clip their overflow, but not scroll it.
		local table_display = style.display
		if table_display == "table" or table_display == "table-row" or table_display == "table-row-group" or table_display == "table-header-group" or table_display == "table-footer-group" then
			if style.overflow_x ~= style.overflow_y or style.overflow_x == "auto" then style.overflow_x, style.overflow_y = "visible", "visible" end
		end
		-- If one axis isn't `visible` or `clip`, `visible` computes to `auto` for the other (CSS Overflow 3).
		if style.overflow_x ~= "visible" and style.overflow_x ~= "clip" and style.overflow_y == "visible" then style.overflow_y = "auto" end
		if style.overflow_y ~= "visible" and style.overflow_y ~= "clip" and style.overflow_x == "visible" then style.overflow_x = "auto" end
		-- <center> and the like align a table, but not the content of its cells.
		if is_table and style.aligns_descendant_blocks then style.text_align, style.aligns_descendant_blocks = "start", false end
		-- Text decorations propagate to in-flow descendants, but not into inline-level blocks (CSS Text Decoration 3).
		local display = style.display
		if display == "inline-block" or display == "inline-table" then style.text_decorations = {} end
		if #style.text_decoration_lines > 0 then
			local decorations = {}
			--: is(decorations, List(properties.TextDecoration))
			for i, decoration in ipairs(style.text_decorations) do decorations[i] = decoration end
			for _, line_keyword in ipairs(style.text_decoration_lines) do
				local line = line_keyword == "underline" and "underline" or line_keyword == "overline" and "overline" or "line-through"
				local thickness = style.text_decoration_thickness
				decorations[#decorations + 1] = { line = line, style = style.text_decoration_style, color = style.text_decoration_color or style.color, thickness = thickness and thickness.px or nil, font_size = style.font_size, offset = style.text_underline_offset }
			end
			style.text_decorations = decorations
		end
		return { id = next_id(), style = style, custom_properties = custom_properties, unsupported_features = unsupported_features }
	end

	local declarations_by_hint, declarations_by_style_attribute = {}, {}
	--: is(declarations_by_hint, Map(String, List(ParsedDeclaration))); is(declarations_by_style_attribute, Map(String, List(ParsedDeclaration)))
	local function parse_cached_declarations(cache, text, sheet_name, start_byte)
		--: is(cache, Map(String, List(ParsedDeclaration))); is(text, String); is(sheet_name, String); is(start_byte, Number)
		--: returns(List(ParsedDeclaration))
		local declarations = cache[text]
		if not declarations then
			declarations = {}
			for _, declaration in ipairs(css.parse_style_attribute(text)) do
				declarations[#declarations + 1] = parse_declaration(declaration, next_id(), { sheet_name = sheet_name, line = 0, start_byte = start_byte }, sheets.is_quirks_mode or sheet_name ~= "")
			end
			cache[text] = declarations
		end
		return declarations
	end

	local function list_matched_declarations(rule_matches, pseudo_element, presentational_hints, style_attribute_declarations)
		--: is(rule_matches, List(RuleMatch)); is(pseudo_element, String); is(presentational_hints, List(ParsedDeclaration)); is(style_attribute_declarations, List(ParsedDeclaration))
		--: returns(List(MatchedDeclaration))
		local matched_declarations = {}
		--: is(matched_declarations, List(MatchedDeclaration))
		local function add_declaration(declaration, origin_rank, specificity, order, match_result, unknown_condition)
			--: is(declaration, ParsedDeclaration); is(origin_rank, Number); is(specificity, Number); is(order, Number); is(match_result, selectors.MatchResult); is(unknown_condition, String)
			--: returns()
			if declaration.is_important then origin_rank = origin_rank == 0 and 7 or origin_rank + 2 end
			matched_declarations[#matched_declarations + 1] = { priority = origin_rank * ORIGIN_RANK_WEIGHT + specificity, order = order, declaration = declaration, match_result = match_result, unknown_condition = unknown_condition }
		end
		local order = 0
		for _, rule_match in ipairs(rule_matches) do
			local rule = rule_match.active_rule.rule
			local selector, match_result, unknown_condition = rule.selector, rule_match.match_result, rule_match.active_rule.unknown_condition
			local is_visible_pseudo_element = pseudo_element == "" and VISIBLE_PSEUDO_ELEMENTS[selector.pseudo_element] == true
			if selector.pseudo_element == pseudo_element or is_visible_pseudo_element then
				if match_result == "unknown" then unknown_condition = selector.text .. (unknown_condition ~= "" and ", " .. unknown_condition or "")
				elseif rule_match.active_rule.condition_result == "unknown" then match_result = "unknown" end
				if is_visible_pseudo_element then match_result, unknown_condition = "unknown", selector.text end
				for declaration_index, declaration in ipairs(rule.declarations) do add_declaration(declaration, rule.origin_rank, selector.specificity, rule.id * 1000 + declaration_index, match_result, unknown_condition) end
			end
		end
		for _, declaration in ipairs(presentational_hints) do
			order = order + 1
			add_declaration(declaration, 1, 0, order, "yes", "")
		end
		for _, declaration in ipairs(style_attribute_declarations) do
			order = order + 1
			add_declaration(declaration, 3, 0, order, "yes", "")
		end
		return matched_declarations
	end

	local computed_styles_by_key, computed_styles, pseudo_element_styles_by_key = {}, {}, {}
	--: is(computed_styles_by_key, Map(String, ComputedStyle)); is(computed_styles, Map(Element, ComputedStyle)); is(pseudo_element_styles_by_key, Map(String, ComputedStyle))
	local rule_matches_by_element = {}
	--: is(rule_matches_by_element, Map(Element, List(RuleMatch)))

	local function get_sharing_key(parent, rule_matches, pseudo_element)
		--: is(parent, ComputedStyle); is(rule_matches, List(RuleMatch)); is(pseudo_element, String)
		--: returns(String)
		local parts = { pseudo_element, ("%d"):format(parent.id) }
		--: is(parts, List(String))
		for _, rule_match in ipairs(rule_matches) do parts[#parts + 1] = rule_match.active_rule.rule.id .. rule_match.match_result end
		return table.concat(parts, " ")
	end

	local function get_computed_style(element)
		--: is(element, Element)
		--: returns(ComputedStyle)
		local computed_style = computed_styles[element]
		if computed_style then return computed_style end
		-- Starts at the outermost element instead of recursing, so that deep nesting can't overflow the stack.
		local pending_elements, ancestor = {}, element
		--: is(pending_elements, List(Element)); is(ancestor, Optional(Element))
		while ancestor and not computed_styles[ancestor] do
			if ancestor.name:sub(1, 1) ~= "#" then pending_elements[#pending_elements + 1] = ancestor end
			ancestor = ancestor.parent
		end
		local parent_style = ancestor and computed_styles[ancestor] or initial_computed_style
		for i = #pending_elements, 1, -1 do
			local pending_element = pending_elements[i]
			if pending_element then
				local rule_matches = match_rules(pending_element)
				rule_matches_by_element[pending_element] = rule_matches
				local presentational_hints, style_attribute = user_agent_styles.get_presentational_hints(pending_element), pending_element.attributes.style or ""
				local key = get_sharing_key(parent_style, rule_matches, "") .. "\0" .. presentational_hints .. "\0" .. style_attribute
				local shared_style = computed_styles_by_key[key]
				if not shared_style then
					shared_style = compute_style(parent_style, list_matched_declarations(rule_matches, "", presentational_hints == "" and {} or parse_cached_declarations(declarations_by_hint, presentational_hints, "HTML", pending_element.start_byte), style_attribute == "" and {} or parse_cached_declarations(declarations_by_style_attribute, style_attribute, "", pending_element.start_byte)), pending_element.name == "table")
					if parent_style == initial_computed_style then
						root_font_size = shared_style.style.font_size
						if shared_style.style.display == "inline" or shared_style.style.display == "contents" then shared_style.style.display = "block" end
					end
					computed_styles_by_key[key] = shared_style
				end
				if pending_element.name == "body" then body_color = shared_style.style.color end
				computed_styles[pending_element] = shared_style
				parent_style = shared_style
			end
		end
		return parent_style
	end

	local function get_pseudo_element_style(element, pseudo_element)
		--: is(element, Element); is(pseudo_element, OneOf("before", "after"))
		--: returns(Optional(ComputedStyle))
		local parent_style = get_computed_style(element)
		local rule_matches = rule_matches_by_element[element] or {}
		local has_rules = false
		for _, rule_match in ipairs(rule_matches) do has_rules = has_rules or rule_match.active_rule.rule.selector.pseudo_element == pseudo_element end
		if not has_rules then return nil end
		local key = get_sharing_key(parent_style, rule_matches, pseudo_element)
		local computed_style = pseudo_element_styles_by_key[key]
		if not computed_style then
			computed_style = compute_style(parent_style, list_matched_declarations(rule_matches, pseudo_element, {}, {}), false)
			pseudo_element_styles_by_key[key] = computed_style
		end
		return computed_style
	end

	local function find_author_declaration(element)
		--: is(element, Element)
		--: returns(Optional(String))
		get_computed_style(element)
		for _, rule_match in ipairs(rule_matches_by_element[element] or {}) do
			if rule_match.active_rule.rule.origin_rank > 0 then
				for _, declaration in ipairs(rule_match.active_rule.rule.declarations) do
					if declaration.text:lower():match("^[%w-]+") ~= "box-sizing" then return declaration.text end
				end
			end
		end
		return nil
	end

	return { get_computed_style = get_computed_style, get_pseudo_element_style = get_pseudo_element_style, find_author_declaration = find_author_declaration, environment = environment }
end

return M
