-- What the package.json of an extension for VS Code and its relatives says, in words for people. It's from a stranger: everything in it is what the extension claims, and what isn't understood
-- is shown as it's written, not left out.
--
--   vscode_manifest.read(text, translations) -> an ExtensionManifest, or nil and why not. text: of package.json. translations: of package.nls.json, which has the texts that stand as "%key%" there; nil: none
--   ExtensionManifest:
--     claimed_id: "publisher.name", by which programs know it. claimed_name: what it calls itself. claimed_publisher, claimed_version, claimed_about, claimed_license, claimed_homepage, claimed_repository
--     made_for_program_name: the program it's an extension of. made_for: the versions of that program it's made for. has_code: whether the program runs code of it
--     can_do: what it can do on the computer, a sentence each. begins_when: when its code begins to run, likewise
--     contributions: what it adds to the program: point_label, point_count, and point_items, of which there are at most MOST. {}: nothing
--     needed_ids: the extensions that it needs. brought_ids: those that are installed and removed with it. The program fetches either from its marketplace
--
-- Sources: code.visualstudio.com/api, "Extension Manifest", "Activation Events", "Contribution Points", "Web Extensions", and "Extension runtime security" for the rights that code has. What starts an
-- extension without being in its activationEvents is in the source of VS Code, at each `activationEventsGenerator`. VS Code runs the script "vscode:uninstall" with Node.js once the extension is
-- removed (src/vs/platform/extensionManagement/node/extensionLifecycle.ts).
local json = require("web.json")
local texts = require("unicode.text_operations")

local M = {}

--: local Json = json.Json
--: Contribution = {
--:   point_label = String,
--:   point_count = Number,
--:   point_items = List(String),
--: }
--: ExtensionManifest = {
--:   claimed_id = String,
--:   claimed_name = String,
--:   claimed_publisher = Optional(String),
--:   claimed_version = String,
--:   claimed_about = Optional(String),
--:   made_for_program_name = String,
--:   made_for = Optional(String),
--:   claimed_license = Optional(String),
--:   claimed_homepage = Optional(String),
--:   claimed_repository = Optional(String),
--:   has_code = Boolean,
--:   capability_descriptions = List(String),
--:   activation_descriptions = List(String),
--:   contributions = List(Contribution),
--:   needed_ids = List(String),
--:   brought_ids = List(String),
--: }

-- Of one kind of thing it adds, and of a single text of it, in characters.
M.MOST = 200
local LONGEST = 300

-- What the points are called where something is added, in the order in which they're shown. Others follow under their own names.
local POINTS = {
	{ "commands", "Commands" }, { "configuration", "Settings" }, { "configurationDefaults", "Changed defaults of other settings" }, { "keybindings", "Keyboard shortcuts" }, { "languages", "Languages" },
	{ "grammars", "Syntax highlighting" }, { "snippets", "Snippets" }, { "themes", "Color themes" }, { "iconThemes", "File icon themes" }, { "productIconThemes", "Product icon themes" }, { "colors", "Colors" },
	{ "debuggers", "Debuggers" }, { "breakpoints", "Breakpoints" }, { "taskDefinitions", "Tasks" }, { "problemMatchers", "Problem matchers" }, { "terminal", "Terminals" }, { "viewsContainers", "Places for views" },
	{ "views", "Views" }, { "viewsWelcome", "Texts in empty views" }, { "menus", "Menu entries" }, { "submenus", "Submenus" }, { "customEditors", "Editors" }, { "notebooks", "Notebooks" },
	{ "notebookRenderer", "Notebook output" }, { "authentication", "Sign-in" }, { "walkthroughs", "Walkthroughs" }, { "jsonValidation", "JSON schemas" }, { "typescriptServerPlugins", "TypeScript plugins" },
	{ "localizations", "Translations" }, { "chatParticipants", "Chat participants" }, { "languageModelTools", "Tools for language models" }, { "mcpServerDefinitionProviders", "MCP servers" },
} --: is(POINTS, List(List(String)))
-- What an item is called, the best first.
local NAMES = { "displayName", "label", "title", "languageName", "name", "id", "type", "viewType", "command", "language", "key", "fileMatch", "scopeName", "path", "view" }

local function fields_of(value)
	--: is(value, Optional(Json))
	--: returns(Map(String, Json))
	if type(value) == "table" and value.discriminator == "object" then return value.fields end
	return {}
end
local function items_of(value)
	--: is(value, Optional(Json))
	--: returns(List(Json))
	if type(value) == "table" and value.discriminator == "list" then return value.items end
	return {}
end
local function sorted_names(fields)
	--: is(fields, Map(String, Json))
	--: returns(List(String))
	local out = {} --: is(out, List(String))
	for name in pairs(fields) do out[#out + 1] = name end
	table.sort(out)
	return out
end

function M.read(text, translations)
	--: is(text, String); is(translations, Optional(String))
	--: returns(Optional(ExtensionManifest), Optional(String))
	local function parsed(written)
		--: is(written, String)
		--: returns(Optional(Json), Optional(String))
		written = texts.strip_prefix(written, "\239\187\191") or written
		if not json.is_utf8(written) then return nil, "it isn't UTF-8" end
		return json.parse(written)
	end
	local whole, why = parsed(text)
	if whole == nil then return nil, "its package.json can't be read: " .. (why or "it isn't JSON") end
	local own, translated = fields_of(whole), fields_of((parsed(translations or "")))

	-- One line of a text for people, with what the translations have for it.
	local function said(value)
		--: is(value, Optional(Json))
		--: returns(Optional(String))
		if type(value) ~= "string" then return nil end
		local key = value:match("^%%([^%%]+)%%$")
		local found = key and translated[key]
		local message = fields_of(found).message
		local full = type(found) == "string" and found or type(message) == "string" and message or value
		local line = full:gsub("%c+", " "):match("^%s*(.-)%s*$") or ""
		if line == "" then return nil end
		local short = texts.first_code_points(line, LONGEST)
		return short == line and line or short .. "…"
	end
	local function ids(value)
		--: is(value, Optional(Json))
		--: returns(List(String))
		local out = {} --: is(out, List(String))
		for _, one in ipairs(items_of(value)) do
			local id = said(one)
			if id then out[#out + 1] = id end
		end
		return out
	end

	local called, publisher, version = own.name, own.publisher, own.version
	if type(called) ~= "string" or type(publisher) ~= "string" or type(version) ~= "string" then return nil, "its package.json has no name, publisher or version" end
	-- As VS Code has it (EXTENSION_IDENTIFIER_PATTERN), so that no other text reaches a command.
	if not called:find("^%w[%w-]*$") or not publisher:find("^%w[%w-]*$") then return nil, "its package.json has a name or publisher that no extension can have" end
	local repository = own.repository
	local contributes = fields_of(own.contributes)
	local has_main, has_web = type(own.main) == "string", type(own.browser) == "string"
	local has_code = has_main or has_web

	-- What it adds -----------------------------------------------------------------------------------------

	local function name_of(value)
		--: is(value, Json)
		--: returns(String)
		local direct = said(value)
		if direct then return direct end
		local fields = fields_of(value)
		for _, name in ipairs(NAMES) do
			local found = said(fields[name]) or said(items_of(fields[name])[1])
			if found then return found end
		end
		return "Unnamed"
	end
	local function named_twice(name, id)
		--: is(name, String); is(id, Optional(String))
		--: returns(String)
		return id and id ~= name and name .. " (" .. id .. ")" or name
	end
	local function listed(point)
		--: is(point, String)
		--: returns(List(String))
		local value = contributes[point]
		local out = {} --: is(out, List(String))
		if value == nil then return out end
		-- One that a list is usual for can also stand alone.
		local all = type(value) == "table" and value.discriminator == "list" and value.items or { value } --: is(all, List(Json))
		if point == "commands" then
			for _, one in ipairs(all) do
				local fields = fields_of(one)
				local category, title = said(fields.category), name_of(one)
				out[#out + 1] = named_twice(category and category .. ": " .. title or title, said(fields.command))
			end
		elseif point == "configuration" then
			for _, one in ipairs(all) do
				local properties = fields_of(fields_of(one).properties)
				for _, name in ipairs(sorted_names(properties)) do
					local fields = fields_of(properties[name])
					local about = said(fields.description) or said(fields.markdownDescription)
					out[#out + 1] = name .. (about and ": " .. about or "")
				end
			end
		elseif point == "keybindings" then
			for _, one in ipairs(all) do
				local fields = fields_of(one)
				out[#out + 1] = (said(fields.key) or said(fields.linux) or said(fields.mac) or said(fields.win) or "No key") .. ": " .. (said(fields.command) or "no command")
			end
		elseif point == "languages" then
			for _, one in ipairs(all) do
				local fields = fields_of(one)
				local endings = ids(fields.extensions)
				out[#out + 1] = (said(items_of(fields.aliases)[1]) or said(fields.id) or "Unnamed") .. (#endings > 0 and " (" .. table.concat(endings, " ") .. ")" or "")
			end
		elseif type(value) == "table" and value.discriminator == "object" then
			-- By a name of the program's, such as a menu or a place for views: what is added there.
			for _, name in ipairs(sorted_names(value.fields)) do
				local inner = items_of(value.fields[name])
				for _, one in ipairs(inner) do out[#out + 1] = name .. ": " .. name_of(one) end
				if #inner == 0 then out[#out + 1] = name end
			end
		else for _, one in ipairs(all) do out[#out + 1] = name_of(one) end end
		return out
	end
	local adds, is_known = {}, {} --: is(adds, List(Contribution)); is(is_known, Set(String))
	local function add(point, label)
		--: is(point, String); is(label, String)
		--: returns()
		local all, shown = listed(point), {} --: is(shown, List(String))
		if #all == 0 then return end
		for i = 1, math.min(#all, M.MOST) do shown[i] = all[i] end
		adds[#adds + 1] = { point_label = label, point_count = #all, point_items = shown }
	end
	for _, one in ipairs(POINTS) do
		local point, label = one[1] or "", one[2] or ""
		is_known[point] = true
		add(point, label)
	end
	for _, point in ipairs(sorted_names(contributes)) do if not is_known[point] then add(point, said(point) or "Unnamed") end end

	-- What it can do ---------------------------------------------------------------------------------------

	local needs, brings = ids(own.extensionDependencies), ids(own.extensionPack)
	local can = {} --: is(can, List(String))
	if has_main then can[#can + 1] = "Runs its own code with all your rights: it can read, change and delete your files, start programs and use the network. Nothing confines it."
	elseif has_web then can[#can + 1] = "Runs its own code as a web extension: that code can't start programs by itself, but it can use everything that the app offers extensions, which includes files, tasks and terminals." end
	for _, one in ipairs(items_of(contributes.debuggers)) do
		local fields = fields_of(one)
		local program = said(fields.program) or said(fields.runtime)
		if program then can[#can + 1] = "Starts a program for debugging “" .. name_of(one) .. "”: " .. program end
	end
	if #items_of(contributes.typescriptServerPlugins) > 0 then can[#can + 1] = "Adds code to the app's TypeScript service, which runs with all your rights." end
	local uninstalling = said(fields_of(own.scripts)["vscode:uninstall"])
	if uninstalling then can[#can + 1] = "Runs a script with all your rights after it was uninstalled: " .. uninstalling end
	if #brings > 0 then can[#can + 1] = "Has the app install more extensions from its marketplace, and removes them with itself: " .. table.concat(brings, ", ") end
	if #needs > 0 then can[#can + 1] = "Has the app install the extensions it needs from its marketplace: " .. table.concat(needs, ", ") end
	if has_code then
		local supported = fields_of(fields_of(own.capabilities).untrustedWorkspaces).supported
		if supported == true or supported == "limited" then can[#can + 1] = "Also runs in folders that you haven't marked as trusted" .. (supported == true and "." or ", with restrictions of its own.") end
	end
	if #can == 0 then can[1] = "Has no code of its own that the app runs." end

	-- When it starts ---------------------------------------------------------------------------------------

	local starts, is_told, is_contributed = {}, {}, {} --: is(starts, List(String)); is(is_told, Set(String)); is(is_contributed, Set(String))
	local function start(text_)
		--: is(text_, String)
		--: returns()
		if is_told[text_] then return end
		starts[#starts + 1], is_told[text_] = text_, true
	end
	if has_code then
		for _, one in ipairs(items_of(contributes.commands)) do
			local command = fields_of(one).command
			if type(command) == "string" then is_contributed[command] = true end
		end
		local events = ids(own.activationEvents)
		for _, event in ipairs(events) do
			local kind, what = event:match("^([^:]+):(.+)$")
			if event == "*" then start("As soon as the app starts")
			elseif event == "onStartupFinished" then start("Each time the app has started")
			elseif event == "onLanguage" then start("When a file of any language is opened")
			elseif event == "onUri" then start("When a link to it is opened, also from a browser")
			elseif event == "onDebug" then start("When debugging starts")
			elseif kind == "onLanguage" and what then start("When a file of the language “" .. what .. "” is opened")
			elseif kind == "workspaceContains" and what then start("When the opened folder contains " .. what)
			elseif kind == "onFileSystem" and what then start("When something at an address with “" .. what .. ":” is opened")
			elseif kind == "onView" and what then start("When the view “" .. what .. "” is opened")
			elseif kind == "onCustomEditor" and what then start("When its editor “" .. what .. "” is opened")
			elseif kind == "onCommand" and what then if not is_contributed[what] then start("When the command “" .. what .. "” is run") end
			else start("At the event “" .. event .. "”") end
		end
		-- These start it without being among the events.
		if next(is_contributed) then start("When one of its commands is run") end
		for _, one in ipairs(items_of(contributes.languages)) do
			local fields = fields_of(one)
			local id = said(fields.id)
			if id and type(fields.configuration) == "string" then start("When a file of the language “" .. id .. "” is opened") end
		end
		for _, pair in ipairs({ { "views", "When one of its views is opened" }, { "customEditors", "When one of its editors is opened" }, { "authentication", "When something wants to sign in with it" },
			{ "taskDefinitions", "When its tasks are listed or run" }, { "notebooks", "When one of its notebooks is opened" }, { "notebookRenderer", "When it's to show the output of a notebook" }, { "walkthroughs", "When one of its walkthroughs is opened" },
			{ "chatParticipants", "When it's asked something in a chat" }, { "languageModelTools", "When a language model uses one of its tools" }, { "languageModelChatProviders", "When its language models are listed or used" } }) do
			local value = contributes[pair[1] or ""]
			if #items_of(value) > 0 or next(fields_of(value)) then start(pair[2] or "") end
		end
		if #starts == 0 then start("It doesn't say when") end
	end

	local manifest = { claimed_id = publisher .. "." .. called, claimed_name = said(own.displayName) or called, claimed_publisher = publisher, claimed_version = said(version) or version, claimed_about = said(own.description),
		made_for_program_name = "VS Code", made_for = said(fields_of(own.engines).vscode), claimed_license = said(own.license), claimed_homepage = said(own.homepage), claimed_repository = said(repository) or said(fields_of(repository).url), has_code = has_code,
		capability_descriptions = can, activation_descriptions = starts, contributions = adds, needed_ids = needs, brought_ids = brings } --: is(manifest, ExtensionManifest)
	return manifest, nil
end

return M
