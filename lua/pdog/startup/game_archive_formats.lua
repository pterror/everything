-- The formats of archives with the files of games.
local archives = require("files.archive")
local container_formats = require("files.container_formats")
local create_renpy_archive_codec = require("game_engine_files.renpy_archives")
local create_zlib_data_codec = require("game_engine_files.zlib_data")
local memories = require("bind.memory")
local python_pickle = require("game_engine_files.python_pickle")
local results = require("results")

local M = {}

--: GameArchiveFormatSources = { archive_format_event_loop = results.EventLoop, run_computation_in_slices = results.RunInSlices, archive_format_memory = memories.Memory }
--: is_data_type(GameArchiveFormatSources)
--: extends(GameArchiveFormatSources, results.SlicedComputationDependency)

function M.create_game_archive_formats(sources)
	--: is(sources, GameArchiveFormatSources)
	--: returns(List(container_formats.ContainerFormat))
	local event_loop, memory = sources.archive_format_event_loop, sources.archive_format_memory
	local renpy_archive_codec = create_renpy_archive_codec({
		game_file_event_loop = event_loop, run_computation_in_slices = sources.run_computation_in_slices, parse_pickle = python_pickle.create_python_pickle_reader(memory), encode_pickle_value = python_pickle.create_pickle_value_encoder(memory),
		zlib_data_codec = create_zlib_data_codec(memory),
	})
	return { archives.create_archive_format({ event_loop = event_loop, codec = renpy_archive_codec }) }
end

return M
