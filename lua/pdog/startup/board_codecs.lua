-- Creates the codec of each file format for boards that pdog supports, by the name of the format.
local canvas = require("boards.canvas")
local excalidraw = require("boards.excalidraw")
local reader = require("boards.reader")
local tldraw = require("boards.tldraw")

return function(dependencies)
	--: is(dependencies, reader.BoardReaderDependencies)
	--: returns(Map(String, reader.BoardCodec))
	return { excalidraw = excalidraw.reader(dependencies), canvas = canvas.reader(dependencies), tldraw = tldraw.create_tldraw_board_codec(dependencies) }
end
