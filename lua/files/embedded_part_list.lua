-- Fills the list of the parts that are embedded in a file.
local results = require("results")
local property = require("search.property")

local M = {}

-- Has to be within the file.
--: EmbeddedPart = { from_byte = Number, byte_count = Number, properties = List(property.Property) }
--: EmbeddedPartList = { parts = List(EmbeddedPart), problems = List(String), data_losses_on_part_change = List(results.DataLoss) }

-- Adds the part if all of it is in the file, and otherwise the problem that the file is truncated.
function M.add_embedded_part_unless_truncated(listing, file_byte_count, from_byte, byte_count, properties)
	--: is(listing, EmbeddedPartList); is(file_byte_count, Number); is(from_byte, Number); is(byte_count, Number)
	--: is(properties, List(property.Property))
	--: returns()
	if from_byte + byte_count <= file_byte_count then listing.parts[#listing.parts + 1] = { from_byte = from_byte, byte_count = byte_count, properties = properties }
	else listing.problems[#listing.problems + 1] = "it's truncated" end
end

return M
