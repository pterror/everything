-- What the settings view lists and changes (pdog.settings_overview).
local data_value = require("data.data_value")
local languages = require("data.languages")
local cascades = require("pdog.settings_cascade")
local declared = require("data.declared")
local settings_editors = require("pdog.settings_editor")
local settings_overview = require("pdog.settings_overview")
local support = ...
local eq = support.eq
local T = {}

local function read_toml(text) return assert(data_value.read(languages.find_format_by_file_name("settings.toml").language, text)) end

-- unchangeable_document_id: as for a browser that can't change the settings for everything.
local function create_program(text_by_document_id, unchangeable_document_id)
	local fields_by_id, tab_settings = {}, read_toml(text_by_document_id.tab or "")
	for _, id in ipairs({ "everything", "device" }) do fields_by_id[id] = read_toml(text_by_document_id[id] or "") end
	local settings_editor = settings_editors.create_settings_editor({ settings_document_store = {
		list_settings_documents = function() return { { settings_document_id = "everything", document_fields = fields_by_id.everything }, { settings_document_id = "device", document_fields = fields_by_id.device } } end,
		can_change_settings_document = function(id) return id ~= unchangeable_document_id end,
		change_settings_document = function(id, changes)
			assert(id ~= unchangeable_document_id, "a document that can't be changed was changed")
			fields_by_id[id] = declared.apply_changes(fields_by_id[id], changes)
		end,
		refresh_settings_documents = function() end,
	} })
	local subject = { subject_type_name = "picture", address_key = "/a.png", tab_settings_store = { read_tab_settings = function() return tab_settings end, write_tab_settings = function(new_tab_settings) tab_settings = new_tab_settings end } }
	local program = { editor = settings_editor, subject = subject }
	-- Each line as "label = value < layer", and after it the layers that it counts more than.
	function program.list_lines()
		local texts = {}
		for _, line in ipairs(settings_overview.list_effective_settings_lines(settings_editor, subject, true)) do
			local text = line.line_label .. " = " .. settings_overview.format_setting_value(line.line_value) .. " < " .. settings_editors.describe_settings_layer(line.line_layer_table.settings_layer, "picture")
			for _, outranked in ipairs(line.outranked_layer_tables) do text = text .. " < " .. settings_editors.describe_settings_layer(outranked.settings_layer, "picture") end
			texts[#texts + 1] = text
		end
		return table.concat(texts, "\n")
	end
	function program.find_line(label)
		for _, line in ipairs(settings_overview.list_effective_settings_lines(settings_editor, subject, true)) do if line.line_label == label then return line end end
		error("no line " .. label)
	end
	function program.find_layer(description)
		for _, layer in ipairs(settings_overview.list_layers_to_choose(settings_editor, subject, nil)) do if settings_editors.describe_settings_layer(layer, "picture") == description then return layer end end
		error("no layer " .. description)
	end
	function program.make(changes, error_message)
		assert(changes, error_message)
		local step, why = settings_editor.change_documents(changes, subject)
		return assert(step, why)
	end
	function program.list_presets()
		local texts = {}
		for _, preset in ipairs(settings_overview.list_presets(settings_editor, subject)) do texts[#texts + 1] = preset.listed_preset_name .. ": " .. (preset.enabling_layer and settings_editors.describe_settings_layer(preset.enabling_layer, "picture") or "off") end
		return table.concat(texts, ", ")
	end
	function program.get_layer_order() return table.concat(settings_editor.resolve_settings(subject).layer_order, " ") end
	return program
end

function T.lines_say_which_layer_they_are_from()
	local program = create_program({ everything = '[appearance.default.opacity]\nwindow = 0.5\n[appearance.dark]\ntext_scale = 2\n[appearance.by_type.text]\ntext_scale = 3\n[sound]\nmaster_volume_percent = 40\n[window_main_row_controls]\npicture = ["edit"]',
		device = "[appearance.default.opacity]\nwindow = 0.75" })
	eq(program.list_lines(), "Opacity › Window = 0.75 < This device < Everywhere\nSound › Master volume percent = 40 < Everywhere\nText scale = 2 < Everywhere\nWindow main row controls › Picture = edit < Everywhere")
end

function T.removing_a_value_shows_the_one_that_counts_less()
	local program = create_program({ everything = "[appearance.default.opacity]\nwindow = 0.5", device = "[appearance.default.opacity]\nwindow = 0.75" })
	local step = program.make(settings_overview.create_line_removal(program.find_line("Opacity › Window")))
	eq(program.list_lines(), "Opacity › Window = 0.5 < Everywhere")
	step.undo_settings_change()
	eq(program.list_lines(), "Opacity › Window = 0.75 < This device < Everywhere")
end

function T.moving_a_value_to_another_layer()
	local program = create_program({ everything = "[appearance.default]\ntext_scale = 2" })
	local step = program.make(settings_overview.create_line_move(program.find_line("Text scale"), program.find_layer("This tab")))
	eq(program.list_lines(), "Text scale = 2 < This tab")
	program.make(settings_overview.create_line_move(program.find_line("Text scale"), program.find_layer("This file")))
	eq(program.list_lines(), "Text scale = 2 < This file")
	step.undo_settings_change()
end

function T.a_preset_is_turned_on_and_off()
	local program = create_program({ everything = "[appearance.default]\ntext_scale = 2\n[presets.Large.appearance.default]\ntext_scale = 3" })
	eq(program.list_presets(), "Large: off")
	program.make(settings_overview.create_preset_switch(program.editor, program.subject, "Large", program.find_layer("Everywhere")))
	eq(program.list_presets(), "Large: Everywhere")
	eq(program.list_lines(), "Text scale = 3 < Preset “Large” < Everywhere")
	-- Somewhere else, where it counts more.
	program.make(settings_overview.create_preset_switch(program.editor, program.subject, "Large", program.find_layer("This device")))
	eq(program.list_presets(), "Large: This device")
	eq(program.get_layer_order(), "tab preset:Large device path type everything")
	program.make(settings_overview.create_preset_switch(program.editor, program.subject, "Large", nil))
	eq(program.list_presets(), "Large: off")
	eq(program.list_lines(), "Text scale = 2 < Everywhere")
	eq(program.editor.read_settings_document("device", program.subject).enabled_presets, nil)
end

function T.a_preset_that_another_one_turns_on_is_turned_off()
	local program = create_program({ everything = 'enabled_presets = ["A"]\n[presets.A]\nenabled_presets = ["B"]\n[presets.B.appearance.default]\ntext_scale = 3' })
	eq(program.list_presets(), "A: Everywhere, B: Preset “A”")
	program.make(settings_overview.create_preset_switch(program.editor, program.subject, "B", nil))
	eq(program.list_presets(), "A: Everywhere, B: off")
	program.make(settings_overview.create_preset_switch(program.editor, program.subject, "B", program.find_layer("Everywhere")))
	-- A still turns it on as well, and counts more.
	eq(program.list_presets(), "A: Everywhere, B: Preset “A”")
end

function T.the_order_of_the_layers_is_changed()
	local program = create_program({ everything = "[appearance.default]\ntext_scale = 2", device = "[appearance.default]\ntext_scale = 3" })
	eq(program.get_layer_order(), "tab device path type everything")
	for _ = 1, 3 do program.make(settings_overview.create_layer_order_change(program.editor, program.subject, "everything", true)) end
	eq(program.get_layer_order(), "tab everything device path type")
	eq(program.list_lines(), "Text scale = 2 < Everywhere < This device")
	local layer_with_order = settings_overview.find_layer_with_layer_order(program.editor, program.subject)
	eq(layer_with_order.settings_document_id, cascades.SETTINGS_FOR_EVERYTHING_ID)
	program.make(settings_overview.create_layer_order_removal(layer_with_order))
	eq(program.get_layer_order(), "tab device path type everything")
	eq((settings_overview.create_layer_order_change(program.editor, program.subject, "tab", true)), nil)
end

function T.a_preset_is_created_and_deleted()
	local program = create_program({ everything = "[appearance.default]\ntext_scale = 2" })
	program.make(settings_overview.create_preset(program.editor, program.subject, "Large"))
	eq((settings_overview.create_preset(program.editor, program.subject, "Large")), nil)
	eq((settings_overview.create_preset(program.editor, program.subject, "")), nil)
	program.make(settings_overview.create_preset_switch(program.editor, program.subject, "Large", program.find_layer("Everywhere")))
	local large = nil
	for _, layer in ipairs(settings_overview.list_layers_to_choose(program.editor, program.subject, "appearance")) do if layer.settings_document_id == "preset:Large" and not layer.thing_kind then large = layer end end
	program.make(settings_overview.create_line_move(program.find_line("Text scale"), assert(large)))
	eq(program.list_lines(), "Text scale = 2 < Preset “Large”")
	local step = program.make(settings_overview.create_preset_deletion(program.editor, program.subject, "Large"))
	eq(program.list_lines(), "")
	eq(program.list_presets(), "")
	step.undo_settings_change()
	eq(program.list_lines(), "Text scale = 2 < Preset “Large”")
end

function T.a_browser_with_only_its_own_settings()
	local program = create_program({ everything = 'enabled_presets = ["Large"]\n[presets.Large.appearance.default]\ntext_scale = 3', device = "" }, "everything")
	local layer = program.find_line("Text scale").line_layer_table.settings_layer
	eq(program.editor.can_change_layer(layer, program.subject), false)
	for _, offered in ipairs(settings_overview.list_layers_to_choose(program.editor, program.subject, "appearance")) do eq(program.editor.can_change_layer(offered, program.subject), true) end
	-- What it can't remove from the computer's settings, it turns off for itself.
	program.make(settings_overview.create_preset_switch(program.editor, program.subject, "Large", nil))
	eq(program.list_presets(), "Large: off")
	program.make(settings_overview.create_layer_order_change(program.editor, program.subject, "path", true))
	eq(program.get_layer_order(), "tab path device type everything")
end

return T
