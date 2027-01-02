-- The formats of saves of games.
local compression_codecs = require("game_engine_files.compression_codecs")
local container_formats = require("files.container_formats")
local create_lz_string_base64_codec = require("game_engine_files.lz_string")
local create_memory_file = require("files.memory_file")
local create_zlib_data_codec = require("game_engine_files.zlib_data")
local game_save = require("game_engine_files.game_save")
local indexed_json = require("game_engine_files.indexed_json")
local memories = require("bind.memory")
local python_pickle = require("game_engine_files.python_pickle")
local renpy_saves = require("game_engine_files.renpy_saves")
local results = require("results")
local rpg_maker_saves = require("game_engine_files.rpg_maker_saves")

local M = {}

-- now_unix_seconds, zip_format: As in game_engine_files.renpy_saves. renpy_security_keys_text: Its security_keys_text.
--: GameSaveFormatSources = { save_format_event_loop = results.EventLoop, run_computation_in_slices = results.RunInSlices, save_format_memory = memories.Memory, save_archive_zip_format = container_formats.ContainerFormat, get_current_unix_seconds = Function({}, { Number }), renpy_security_keys_text = Optional(String) }
--: is_data_type(GameSaveFormatSources)
--: extends(GameSaveFormatSources, results.SlicedComputationDependency)

function M.create_game_save_formats(sources)
	--: is(sources, GameSaveFormatSources)
	--: returns(List(game_save.GameSaveFormat))
	local event_loop, memory = sources.save_format_event_loop, sources.save_format_memory
	local zlib_data_codec = create_zlib_data_codec(memory) --: is(zlib_data_codec, compression_codecs.ZlibDataCodec)
	local renpy_dependencies = {
		game_file_event_loop = event_loop, run_computation_in_slices = sources.run_computation_in_slices, parse_pickle = python_pickle.create_python_pickle_reader(memory), encode_pickle_value = python_pickle.create_pickle_value_encoder(memory),
		zlib_data_codec = zlib_data_codec, zip_format = sources.save_archive_zip_format, create_replaceable_memory_file = function(content, on_content_replaced) return create_memory_file(event_loop, content, on_content_replaced) end,
		security_keys_text = sources.renpy_security_keys_text, get_persistent_data_change_time = sources.get_current_unix_seconds,
	} --: is(renpy_dependencies, renpy_saves.RenpySaveDependencies)
	local rpg_maker_dependencies = { game_file_event_loop = event_loop, run_computation_in_slices = sources.run_computation_in_slices, parse_indexed_json = indexed_json.create_indexed_json_parser(memory) } --: is(rpg_maker_dependencies, indexed_json.IndexedJsonFileFormatDependencies)
	return {
		renpy_saves.create_renpy_save_format(renpy_dependencies), renpy_saves.create_renpy_persistent_data_format(renpy_dependencies),
		rpg_maker_saves.create_rpg_maker_mv_save_format(rpg_maker_dependencies, create_lz_string_base64_codec(memory)), rpg_maker_saves.create_rpg_maker_mz_save_format(rpg_maker_dependencies, zlib_data_codec),
	}
end

return M
