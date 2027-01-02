-- The format of the data files of games made with GameMaker.
local create_data_chunk_reader = require("game_engine_files.game_maker_data_chunk")
local create_game_maker_data_format = require("game_engine_files.game_maker_data_files")
local game_maker_data = require("game_engine_files.game_maker_data")
local game_maker_data_writer = require("game_engine_files.game_maker_data_writer")
local memories = require("bind.memory")
local results = require("results")

local M = {}

--: GameMakerDataFormatSources = { data_format_event_loop = results.EventLoop, run_computation_in_slices = results.RunInSlices, data_format_memory = memories.Memory }
--: is_data_type(GameMakerDataFormatSources)
--: extends(GameMakerDataFormatSources, results.SlicedComputationDependency)

function M.create_game_maker_data_format(sources)
	--: is(sources, GameMakerDataFormatSources)
	--: returns(game_maker_data.GameMakerDataFormat)
	return create_game_maker_data_format({
		game_file_event_loop = sources.data_format_event_loop, run_computation_in_slices = sources.run_computation_in_slices, data_file_memory = sources.data_format_memory, read_data_chunk_with_layout = create_data_chunk_reader(sources.data_format_memory), encode_data_file_from_original = game_maker_data_writer.create_changed_data_file_encoder(),
	})
end

return M
