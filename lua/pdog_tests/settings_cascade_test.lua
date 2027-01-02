-- Layers of settings: their order, presets, and which one a change goes to (pdog.settings_cascade, pdog.settings_editor, pdog.layered_settings).
local appearances = require("pdog.appearance")
local cascades = require("pdog.settings_cascade")
local data_value = require("data.data_value")
local languages = require("data.languages")
local layered_settings = require("pdog.layered_settings")
local program_settings = require("pdog.settings")
local shipped = require("pdog.default_configuration")
local support = ...
local eq = support.eq
local T = {}

local function read_toml(text) return assert(data_value.read(languages.find_format_by_file_name("settings.toml").language, text)) end

local function create_settings_file(text)
	local settings = program_settings.new({ description = { names = {}, initially_expanded_paths = {}, has_all = true }, now_ms = function() return 0 end, wake = function() end, told = function(message) error(message, 0) end, problem = function() end,
		read = function() return text end, write = function(new_text, on_written)
			text = new_text
			on_written(true, "")
		end })
	return settings, function()
		settings.flush()
		return text or ""
	end
end

local function create_program(text_for_everything, text_of_device)
	local changed_layers = {}
	local for_everything, read_text_for_everything = create_settings_file(text_for_everything)
	local of_device, read_text_of_device = create_settings_file(text_of_device)
	local settings, settings_document_store = layered_settings.create_layered_settings({ settings_for_everything = for_everything, settings_of_device = of_device, show_changed_layer = function(layer_description) changed_layers[#changed_layers + 1] = layer_description end })
	local appearance = appearances.new({ first = shipped.default_appearance, settings = settings, settings_document_store = settings_document_store })
	local tab_settings = {}
	return { changed_layers = changed_layers, settings = settings, appearance = appearance, editor = appearance.appearance_editor, read_text_for_everything = read_text_for_everything, read_text_of_device = read_text_of_device,
		picture = { subject_type_name = "picture", address_key = "/a.png", tab_settings_store = { read_tab_settings = function() return tab_settings end, write_tab_settings = function(new_tab_settings) tab_settings = new_tab_settings end } },
		read_tab_settings = function() return tab_settings end }
end

local function get_layer_order(everything, device, tab, context)
	local resolved = cascades.resolve_settings_cascade({ { settings_document_id = "everything", document_fields = read_toml(everything) }, { settings_document_id = "device", document_fields = read_toml(device or "") }, { settings_document_id = "tab", document_fields = read_toml(tab or "") } }, context or {})
	return table.concat(resolved.layer_order, " "), resolved.is_layer_order_circular
end

local function get_opacity(program, type_name, address_key, tab_settings) return program.appearance.seen_in(type_name, address_key, nil, {}, false, tab_settings).window end

function T.the_order_of_layers()
	eq(get_layer_order(""), "tab device path type everything")
	eq(get_layer_order('layer_order = ["type", "device"]'), "type device tab path everything")
	-- Another order for one device.
	eq(get_layer_order('layer_order = ["type", "device"]', 'layer_order = ["path"]'), "path tab device type everything")
	-- With this, the order of the device would only count as long as it doesn't count.
	local _, is_circular = get_layer_order('layer_order = ["device"]', 'layer_order = ["everything"]')
	eq(is_circular, true)
	-- What isn't known doesn't matter.
	eq(get_layer_order('layer_order = ["preset:Gone", "path", "path"]'), "path tab device type everything")
end

function T.presets_are_right_above_the_layer_that_turns_them_on()
	local presets = "\n[presets.A]\n[presets.B]\n[presets.C]\nenabled_presets = [\"B\"]\n"
	eq(get_layer_order('enabled_presets = ["A", "B"]' .. presets), "tab device path type preset:A preset:B everything")
	eq(get_layer_order('enabled_presets = ["B", "A"]' .. presets), "tab device path type preset:B preset:A everything")
	eq(get_layer_order(presets, 'enabled_presets = ["A"]'), "tab preset:A device path type everything")
	eq(get_layer_order(presets, "", 'enabled_presets = ["A"]'), "preset:A tab device path type everything")
	-- A preset that turns on another one.
	eq(get_layer_order('enabled_presets = ["C"]' .. presets), "tab device path type preset:B preset:C everything")
	-- A layer that counts more turns one off.
	eq(get_layer_order('enabled_presets = ["A", "B"]' .. presets, 'disabled_presets = ["A"]'), "tab device path type preset:B everything")
	eq(get_layer_order('enabled_presets = ["A"]\nlayer_order = ["preset:A"]' .. presets), "preset:A tab device path type everything")
	eq(get_layer_order('enabled_presets = ["Gone"]' .. presets), "tab device path type everything")
	-- Only for a type of file.
	local by_type = presets .. '[by_type.text]\nenabled_presets = ["A"]\n'
	eq(get_layer_order(by_type, "", "", { subject_type_name = "text" }), "tab device path preset:A type everything")
	eq(get_layer_order(by_type, "", "", { subject_type_name = "picture" }), "tab device path type everything")
end

function T.an_order_that_contradicts_itself_ends()
	local _, is_circular = get_layer_order('enabled_presets = ["A"]\n[presets.A]\nenabled_presets = ["B"]\n[presets.B]\ndisabled_presets = ["A"]\n')
	eq(is_circular, true)
	_, is_circular = get_layer_order('enabled_presets = ["A"]\n[presets.A]\nenabled_presets = ["A"]\n')
	eq(is_circular, false)
	-- Two that turn each other on.
	local order
	order, is_circular = get_layer_order('enabled_presets = ["A"]\n[presets.A]\nenabled_presets = ["B"]\n[presets.B]\nenabled_presets = ["A"]\n')
	eq(order, "tab device path type preset:B preset:A everything")
	eq(is_circular, false)
end

function T.settings_from_before_layers_mean_the_same()
	local program = create_program('window_main_row_controls.picture = ["edit"]\n[appearance.default]\nopacity.window = 0.5\n[appearance.by_type.picture]\nopacity.window = 0.6\n[appearance.by_path."/a.png"]\nopacity.window = 0.7\n[appearance.by_path."/a.png".unfocused]\nopacity.window = 0.2\n')
	eq(get_opacity(program, "text", "/b"), 0.5)
	eq(get_opacity(program, "picture", "/b"), 0.6)
	eq(get_opacity(program, "picture", "/a.png"), 0.7)
	eq(program.appearance.seen_in("picture", "/a.png", nil, { "unfocused" }, false).window, 0.2)
	eq(program.appearance.settings_editor.read_settings_of_thing(program.picture).window_main_row_controls.value.picture[1], "edit")
end

function T.what_the_device_and_the_tab_say_counts_more()
	local program = create_program("[appearance.by_path.\"/a.png\"]\nopacity.window = 0.7\n[sound]\nmaster_volume_percent = 40\n", "[appearance.default]\nopacity.window = 0.3\n[sound]\nmaster_volume_percent = 20\n")
	eq(get_opacity(program, "picture", "/a.png"), 0.3)
	eq(get_opacity(program, "picture", "/a.png", read_toml("appearance.default.opacity.window = 0.9")), 0.9)
	eq(program.settings.now().sound.master_volume_percent.value, 20)
	-- A change goes where the value comes from, and removing it shows what is below.
	eq(program.settings.change({ program.settings.now().sound.master_volume_percent.create_change(60) }), nil)
	eq(program.settings.now().sound.master_volume_percent.value, 60)
	eq(program.read_text_for_everything():find("master_volume_percent = 40", 1, true) ~= nil, true)
	eq(program.settings.change({ program.settings.now().sound.master_volume_percent.create_change(nil) }), nil)
	eq(program.settings.now().sound.master_volume_percent.value, 40)
end

local function get_volume_changes(program, master_volume_percent, default_volume_percent)
	local sound = program.settings.now().sound
	return { sound.master_volume_percent.create_change(master_volume_percent), sound.default_volume_percent.create_change(default_volume_percent) }
end

function T.a_change_of_two_files_is_made_completely_or_not_at_all()
	local text_for_everything, text_of_device = "[sound]\nmaster_volume_percent = 40\n", "[sound]\ndefault_volume_percent = 20\n"
	local program = create_program(text_for_everything, text_of_device)
	eq(program.settings.change(get_volume_changes(program, 50, 30)), nil)
	eq(program.settings.now().sound.master_volume_percent.value, 50)
	eq(program.settings.now().sound.default_volume_percent.value, 30)

	for broken_file = 1, 2 do
		local texts = { text_for_everything, text_of_device }
		local files = {}
		for i = 1, 2 do
			files[i] = program_settings.new({ description = { names = {}, initially_expanded_paths = {}, has_all = true }, now_ms = function() return 0 end, wake = function() end, told = function() end, problem = function() end,
				read = function() return texts[i] end, write = function() error("nothing may be written") end })
		end
		local settings = layered_settings.create_layered_settings({ settings_for_everything = files[1], settings_of_device = files[2], show_changed_layer = function() error("nothing was changed") end })
		texts[broken_file] = texts[broken_file] .. "[[["
		settings.again()
		assert(settings.change(get_volume_changes({ settings = settings }, 50, 30)))
		eq(settings.now().sound.master_volume_percent.value, 40)
		eq(settings.now().sound.default_volume_percent.value, 20)
		eq(settings.out(), nil)
	end
end

function T.a_change_that_goes_to_a_preset_is_told()
	local program = create_program('enabled_presets = ["Quiet"]\n[sound]\ndefault_volume_percent = 20\n[presets.Quiet.sound]\nmaster_volume_percent = 10\n')
	eq(program.settings.change(get_volume_changes(program, nil, 30)), nil)
	eq(table.concat(program.changed_layers, ", "), "Preset “Quiet”")
	eq(program.settings.change({ program.settings.now().sound.default_volume_percent.create_change(40) }), nil)
	eq(#program.changed_layers, 1)
	-- A list of files, which isn't among the steps that can be undone.
	program = create_program('enabled_presets = ["Sorted"]\n[presets.Sorted.appearance.by_path."/f"]\nlists.folder.sort_by = "size"\n')
	eq(assert(program.editor.arrange_list({ subject_type_name = "folder", address_key = "/f" }, "folder", { sort = { by = "name" } })).changed_layer_description, "Preset “Sorted”, only this folder")
end

function T.an_appearance_is_changed_where_it_comes_from()
	local function set_mode(program, mode) return program.editor.change_appearance_of_thing(program.picture, function(layer) return { layer.picture.scaling_mode.create_change(mode) } end) end
	local function get_mode(program, address_key) return program.appearance.get_theme("picture", address_key).picture_mode end
	-- Nothing is set yet: only this picture changes.
	local program = create_program("")
	local usual_mode = get_mode(program, "/b.png")
	local step = assert(set_mode(program, "cover"))
	eq(step.changed_layer_description, nil)
	eq(get_mode(program, "/b.png"), usual_mode)
	assert(get_mode(program, "/a.png") ~= usual_mode)
	eq(step.undo_settings_change(), nil)
	eq(program.read_text_for_everything(), "")

	program = create_program('enabled_presets = ["Full"]\n[presets.Full.appearance.default]\npicture.scaling_mode = "cover"\n')
	step = assert(set_mode(program, "fit"))
	eq(step.changed_layer_description, "Preset “Full”")
	eq(get_mode(program, "/b.png"), get_mode(program, "/a.png"))
	eq(program.read_text_for_everything():find('scaling_mode = "fit"', 1, true) ~= nil, true)
	eq(step.undo_settings_change(), nil)
	eq(program.read_text_for_everything():find('scaling_mode = "cover"', 1, true) ~= nil, true)
	-- As a window keeps it when the program ends.
	local restored_step = program.editor.change_from_saved(step.serialize_settings_change("Fit"), program.picture)
	eq(restored_step.redo_settings_change(), nil)
	eq(program.read_text_for_everything():find('scaling_mode = "fit"', 1, true) ~= nil, true)
end

function T.a_list_is_arranged_for_itself()
	local program = create_program('[appearance.by_type.folder]\nlists.folder.sort_by = "size"\n')
	local folder = { subject_type_name = "folder", address_key = "/f" }
	assert(program.editor.arrange_list(folder, "folder", { sort = { by = "name" } }))
	eq(program.appearance.get_theme("folder", "/f").lists.folder.sort.by, "name")
	eq(program.appearance.get_theme("folder", "/g").lists.folder.sort.by, "size")
end

function T.the_main_row_is_an_ordinary_setting()
	local program = create_program('enabled_presets = ["Short"]\n[presets.Short]\nwindow_main_row_controls.picture = ["close"]\n[window_main_row_controls]\npicture = ["edit", "close"]\n')
	local function read_row() return table.concat(program.appearance.settings_editor.read_settings_of_thing(program.picture).window_main_row_controls.value.picture or { "none" }, " ") end
	eq(read_row(), "close")
	eq(program.settings.change({ { names = { "disabled_presets" }, value = { discriminator = "list", items = { "Short" } } }, { names = { "enabled_presets" }, value = nil } }), nil)
	eq(read_row(), "edit close")
	program.picture.tab_settings_store.write_tab_settings(read_toml('window_main_row_controls.picture = []'))
	eq(read_row(), "")
end

return T
