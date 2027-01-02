-- pdog.disk's addresses whose codecs only carry data: none of what they address can be opened.
local codec = require("web.codec")
local disk_module = require("pdog.disk")
local resource_opener_codec = require("pdog.resource_opener_codec")

return disk_module.create_disk_addresses({ folder_to_open_json_codec = resource_opener_codec.Where(codec.DATA_ONLY_ENDPOINT), archive_to_open_json_codec = resource_opener_codec.Inside(codec.DATA_ONLY_ENDPOINT), remote_place_to_open_json_codec = resource_opener_codec.Place(codec.DATA_ONLY_ENDPOINT) })
