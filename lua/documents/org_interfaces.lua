-- The interfaces for reading and writing Org. documents.org implements them.
local documents = require("documents.document")
local nested_markup = require("documents.nested_markup")
--: local source_mapped_document = require("documents.source_mapped_document")

local OrgParser = {} --: is_interface(OrgParser)
-- Returns a Document that can be changed in place, and where its blocks and marks are in the text. Returns nil, nil and the reason if the
-- text can't be parsed.
-- pause_if_slice_is_over: Called regularly, if it's given, so that a long text can be parsed in slices.
function OrgParser.parse_org_text(org_text, pause_if_slice_is_over)
	--: is(org_text, String); is(pause_if_slice_is_over, Optional(Function({}, {})))
	--: returns(Optional(documents.Document), Optional(source_mapped_document.ParsedDocument), Optional(String))
end

local OrgSerializer = {} --: is_interface(OrgSerializer)
function OrgSerializer.serialize_blocks_as_org(blocks, report_data_loss)
	--: is(blocks, List(documents.DocumentBlock)); is(report_data_loss, nested_markup.DataLossCallback)
	--: returns(String)
end

-- For options of constructors that read and write Org.
--: OrgParserAndSerializer = { org_parser = OrgParser, org_serializer = OrgSerializer }
--: is_data_type(OrgParserAndSerializer)

return { OrgParser = OrgParser, OrgSerializer = OrgSerializer }
