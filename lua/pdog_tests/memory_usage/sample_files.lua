-- Creates the files that the scenarios of measure.lua open. All are made up. ffmpeg has to be in PATH.
--
--   create_sample_files(script_host, folder, wanted_sample_names): creates those of `wanted_sample_names` (a set of the names below) that aren't there yet
local SAMPLE_FILE_GENERATORS = {}

local function run_ffmpeg(script_host, arguments)
	local command = { "ffmpeg", "-nostdin", "-loglevel", "error", "-y", "-threads", "4" }
	for _, argument in ipairs(arguments) do command[#command + 1] = argument end
	script_host.run_or_fail(command, { output = "text" })
end
local function write_picture(script_host, path, width, height, seed)
	run_ffmpeg(script_host, { "-f", "lavfi", "-i", ("testsrc2=size=%dx%d:rate=1,hue=h=%d"):format(width, height, (seed or 0) * 37 % 360), "-frames:v", "1", "-q:v", "4", path })
end
local function write_film(script_host, path, width, height, seconds)
	-- No sound, so that nothing can be heard whatever goes wrong.
	run_ffmpeg(script_host, { "-f", "lavfi", "-i", ("testsrc2=size=%dx%d:rate=30"):format(width, height), "-t", tostring(seconds), "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", path })
end

SAMPLE_FILE_GENERATORS["folder_small"] = function(script_host, path)
	for index = 1, 12 do script_host.replace_file(("%s/note %02d.txt"):format(path, index), ("Line %d of a small file.\n"):format(index):rep(20)) end
end
local function write_many_files(count)
	return function(script_host, path)
		for index = 1, count do
			local file = assert(io.open(("%s/entry %05d.%s"):format(path, index, index % 3 == 0 and "log" or "dat"), "wb"))
			file:close()
		end
	end
end
SAMPLE_FILE_GENERATORS["folder_10000"] = write_many_files(10000)
SAMPLE_FILE_GENERATORS["folder_40000"] = write_many_files(40000)
-- Separate pictures, for going through them and for scrolling through previews.
SAMPLE_FILE_GENERATORS["pictures"] = function(script_host, path)
	run_ffmpeg(script_host, { "-f", "lavfi", "-i", "testsrc2=size=3000x2000:rate=10", "-frames:v", "150", "-q:v", "5", path .. "/picture %03d.jpg" })
end
SAMPLE_FILE_GENERATORS["previews"] = function(script_host, path)
	run_ffmpeg(script_host, { "-f", "lavfi", "-i", "testsrc2=size=1200x800:rate=30", "-frames:v", "1500", "-q:v", "6", path .. "/preview %04d.jpg" })
end
SAMPLE_FILE_GENERATORS["copied_pictures"] = function(script_host, path)
	run_ffmpeg(script_host, { "-f", "lavfi", "-i", "testsrc2=size=1920x1080:rate=30", "-frames:v", "60", path .. "/copied %02d.png" })
end
SAMPLE_FILE_GENERATORS["small.png"] = function(script_host, path) write_picture(script_host, path, 800, 600) end
SAMPLE_FILE_GENERATORS["photo.jpg"] = function(script_host, path) write_picture(script_host, path, 6000, 4000) end
SAMPLE_FILE_GENERATORS["huge.jpg"] = function(script_host, path) write_picture(script_host, path, 16000, 12000) end
SAMPLE_FILE_GENERATORS["film_1080p.mp4"] = function(script_host, path) write_film(script_host, path, 1920, 1080, 60) end
SAMPLE_FILE_GENERATORS["film_2160p.mp4"] = function(script_host, path) write_film(script_host, path, 3840, 2160, 60) end
SAMPLE_FILE_GENERATORS["small.txt"] = function(script_host, path) script_host.replace_file(path, ("A line of ordinary text, as in a note.\n"):rep(100)) end
SAMPLE_FILE_GENERATORS["large.txt"] = function(script_host, path)
	local lines = {}
	for index = 1, 250000 do lines[index] = ("%d: some words in a line of a long log file, %d of them different\n"):format(index, index * 7919 % 100003) end
	script_host.replace_file(path, table.concat(lines))
end
SAMPLE_FILE_GENERATORS["source.lua"] = function(script_host, path)
	local lines = {}
	for index = 1, 3000 do lines[index] = ("local function calculate_%d(first, second)\n\tif first > second then return first - second end -- %d\n\treturn \"text\" .. second\nend\n"):format(index, index) end
	script_host.replace_file(path, table.concat(lines))
end
local function to_little_endian_bytes(number) return string.char(number % 256, math.floor(number / 256) % 256, math.floor(number / 65536) % 256, math.floor(number / 16777216) % 256) end
-- Version 3.0. Its index is a Python pickle of protocol 2, { path: [(start, size, "")] }, in zlib's format without compression.
local function create_renpy_archive(file_count)
	local HEADER_SIZE, contents, content_size = #"RPA-3.0 0000000000000000 00000000\n", {}, 0
	local pickle_parts = { "\128\2}(" }
	for index = 1, file_count do
		local path, content = ("text/file %02d.txt"):format(index), ("Line of file %d.\n"):format(index):rep(20)
		pickle_parts[#pickle_parts + 1] = "X" .. to_little_endian_bytes(#path) .. path .. "]J" .. to_little_endian_bytes(HEADER_SIZE + content_size) .. "J" .. to_little_endian_bytes(#content) .. "U\0\135a"
		contents[index], content_size = content, content_size + #content
	end
	local pickle, first_sum, second_sum = table.concat(pickle_parts) .. "u.", 1, 0
	for position = 1, #pickle do
		first_sum = (first_sum + pickle:byte(position)) % 65521
		second_sum = (second_sum + first_sum) % 65521
	end
	local adler32 = to_little_endian_bytes(second_sum * 65536 + first_sum):reverse()
	local compressed_index = "\120\1\1" .. to_little_endian_bytes(#pickle):sub(1, 2) .. to_little_endian_bytes(65535 - #pickle):sub(1, 2) .. pickle .. adler32
	return ("RPA-3.0 %016x %08x\n"):format(HEADER_SIZE + content_size, 0) .. table.concat(contents) .. compressed_index
end
-- A small file of each of many kinds that differ in which part of the app shows them.
SAMPLE_FILE_GENERATORS["various_kinds"] = function(script_host, path)
	local function write(name, content) script_host.replace_file(path .. "/" .. name, content) end
	local function repeat_numbered(format, count)
		local parts = {}
		for index = 1, count do parts[index] = (format:gsub("#", tostring(index))) end
		return table.concat(parts)
	end
	write("document.md", "# Title\n\n" .. repeat_numbered("Paragraph # with **bold** text and $x_# = \\frac{a}{\\sqrt{b + #}}$.\n\n| a | b |\n| --- | --- |\n| # | two |\n\n---\n\n", 30))
	write("page.html", "<!DOCTYPE html><title>Page</title><style>p { color: teal }</style>" .. repeat_numbered("<p>Paragraph # <i>of a page</i></p><hr><details><summary>More</summary>text</details>", 60))
	write("table.csv", "number,name,value\n" .. repeat_numbered("#,entry #,0.#\n", 500))
	write("data.json", "[" .. repeat_numbered("{\"number\": #, \"list\": [1, 2, 3]}, ", 300) .. "null]\n")
	write("calendar.ics", "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:test\r\n" .. repeat_numbered("BEGIN:VEVENT\r\nUID:event#\r\nDTSTAMP:20260101T000000Z\r\nDTSTART:202601#T100000Z\r\nSUMMARY:Event #\r\nEND:VEVENT\r\n", 9):gsub("202601(%d)T", "2026010%1T") .. "END:VCALENDAR\r\n")
	write("person.vcf", "BEGIN:VCARD\r\nVERSION:3.0\r\nFN:Made Up\r\nEMAIL:made.up@example.com\r\nEND:VCARD\r\n")
	write("drawing.svg", '<svg xmlns="http://www.w3.org/2000/svg" width="400" height="300">' .. repeat_numbered('<circle cx="#0" cy="50" r="9" fill="teal"/>', 40) .. "</svg>\n")
	write("script.lua", repeat_numbered("local function calculate_#(first) return first * # end\n", 300))
	-- ustar with files of 20 bytes.
	local archive = {}
	for index = 1, 20 do
		local header = ("member %02d.txt"):format(index) .. ("\0"):rep(87) .. "0000644\0" .. "0000000\0" .. "0000000\0" .. "00000000024\0" .. "00000000000\0" .. "        " .. "0" .. ("\0"):rep(100) .. "ustar\00000" .. ("\0"):rep(247)
		local checksum = 0
		for position = 1, #header do checksum = checksum + header:byte(position) end
		archive[#archive + 1] = header:sub(1, 148) .. ("%06o\0 "):format(checksum) .. header:sub(157) .. ("x"):rep(20) .. ("\0"):rep(492)
	end
	write("archive.tar", table.concat(archive) .. ("\0"):rep(1024))
	write("document.rst", "Title\n=====\n\n" .. repeat_numbered("Paragraph # with **bold** text.\n\n* item #\n* another\n\n=====  =====\na      b\n=====  =====\n#      two\n=====  =====\n\n", 30))
	write("document.adoc", "= Title\n\n" .. repeat_numbered("== Section #\n\nParagraph # with *bold* text.\n\n* item #\n\n|===\n|a |b\n|# |two\n|===\n\n", 30))
	write("letter.rtf", "{\\rtf1\\ansi{\\fonttbl{\\f0 Serif;}}\\f0 " .. repeat_numbered("Paragraph # with {\\b bold} text.\\par\n", 100) .. "}")
	write("board.tldr", '{"tldrawFileFormatVersion":1,"schema":{"schemaVersion":2,"sequences":{"com.tldraw.store":5,"com.tldraw.shape":4,"com.tldraw.shape.geo":14}},"records":[{"typeName":"document","id":"document:document","gridSize":10},'
		.. '{"typeName":"page","id":"page:one","name":"One","index":"a1"}' .. repeat_numbered(
		',{"typeName":"shape","id":"shape:s#","type":"geo","parentId":"page:one","index":"a#1","x":#0,"y":#0,"rotation":0.1,"opacity":1,"isLocked":false,"meta":{},"props":{"geo":"ellipse","w":100,"h":50,"growY":0,"color":"blue","labelColor":"black","fill":"solid",'
			.. '"dash":"draw","size":"m","font":"draw","align":"middle","verticalAlign":"middle","url":"","scale":1,"flipX":false,"flipY":false,"richText":{"type":"doc","content":[{"type":"paragraph","content":[{"type":"text","text":"Shape #"}]}]}}}', 9) .. "]}\n")
	write("game_archive.rpa", create_renpy_archive(20))
	run_ffmpeg(script_host, { "-f", "lavfi", "-i", "anullsrc=r=44100:cl=mono", "-t", "20", path .. "/silence.flac" })
	run_ffmpeg(script_host, { "-f", "lavfi", "-i", "testsrc2=size=320x240:rate=10", "-t", "2", path .. "/animation.gif" })
end
-- PDF 1.4 with text on each page.
SAMPLE_FILE_GENERATORS["pages.pdf"] = function(script_host, path)
	local page_count = 100
	local objects, kids = {}, {}
	for page = 1, page_count do
		local lines = { "BT /F1 11 Tf 50 790 Td 14 TL" }
		for line = 1, 52 do lines[#lines + 1] = ("(Page %d, line %d: words that fill the page from the left to the right.) Tj T*"):format(page, line) end
		lines[#lines + 1] = "ET"
		local content = table.concat(lines, "\n")
		objects[2 + 2 * page] = ("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Resources << /Font << /F1 3 0 R >> >> /Contents %d 0 R >>"):format(3 + 2 * page)
		objects[3 + 2 * page] = ("<< /Length %d >>\nstream\n%s\nendstream"):format(#content, content)
		kids[page] = ("%d 0 R"):format(2 + 2 * page)
	end
	objects[1] = "<< /Type /Catalog /Pages 2 0 R >>"
	objects[2] = ("<< /Type /Pages /Count %d /Kids [%s] >>"):format(page_count, table.concat(kids, " "))
	objects[3] = "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"
	local parts, size, offsets = { "%PDF-1.4\n" }, 9, {}
	for number, object in ipairs(objects) do
		offsets[number] = ("%010d 00000 n \n"):format(size)
		parts[#parts + 1] = ("%d 0 obj\n%s\nendobj\n"):format(number, object)
		size = size + #parts[#parts]
	end
	parts[#parts + 1] = ("xref\n0 %d\n0000000000 65535 f \n%strailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n"):format(#objects + 1, table.concat(offsets), #objects + 1, size)
	script_host.replace_file(path, table.concat(parts))
end
-- glTF 2.0, binary: a wavy square of side * side * 2 triangles. is_moving: It turns in an animation.
local function write_model(side, is_moving)
	return function(script_host, path)
		local ffi = require("ffi")
		local vertex_count, index_count = (side + 1) ^ 2, side * side * 6
		local positions, indices = ffi.new("float[?]", vertex_count * 3), ffi.new("uint32_t[?]", index_count)
		for row = 0, side do for column = 0, side do
			local vertex = (row * (side + 1) + column) * 3
			positions[vertex], positions[vertex + 1], positions[vertex + 2] = column / side - 0.5, math.sin(column / side * 20) * math.cos(row / side * 20) * 0.05, row / side - 0.5
		end end
		local at = 0
		for row = 0, side - 1 do for column = 0, side - 1 do
			local first = row * (side + 1) + column
			for _, vertex in ipairs({ first, first + side + 1, first + 1, first + 1, first + side + 1, first + side + 2 }) do indices[at], at = vertex, at + 1 end
		end end
		local position_bytes, index_bytes = vertex_count * 12, index_count * 4
		local animation_fields, animation_view, animation_accessors, animation_data = "", "", "", ""
		if is_moving then
			-- Three times in seconds, and a rotation (x, y, z, w) for each.
			animation_data = ffi.string(ffi.new("float[15]", 0, 1, 2, 0, 0, 0, 1, 0, 1, 0, 0, 0, 0, 0, -1), 60)
			animation_fields = '"animations":[{"samplers":[{"input":2,"output":3}],"channels":[{"sampler":0,"target":{"node":0,"path":"rotation"}}]}],'
			animation_view = (',{"buffer":0,"byteOffset":%d,"byteLength":60}'):format(position_bytes + index_bytes)
			animation_accessors = ',{"bufferView":2,"componentType":5126,"count":3,"type":"SCALAR","min":[0],"max":[2]},{"bufferView":2,"byteOffset":12,"componentType":5126,"count":3,"type":"VEC4"}'
		end
		local buffer_bytes = position_bytes + index_bytes + #animation_data
		local description = ('{"asset":{"version":"2.0"},"scene":0,%s"scenes":[{"nodes":[0]}],"nodes":[{"mesh":0}],"meshes":[{"primitives":[{"attributes":{"POSITION":0},"indices":1}]}],"buffers":[{"byteLength":%d}],'
			.. '"bufferViews":[{"buffer":0,"byteOffset":0,"byteLength":%d,"target":34962},{"buffer":0,"byteOffset":%d,"byteLength":%d,"target":34963}%s],'
			.. '"accessors":[{"bufferView":0,"componentType":5126,"count":%d,"type":"VEC3","min":[-0.5,-0.05,-0.5],"max":[0.5,0.05,0.5]},{"bufferView":1,"componentType":5125,"count":%d,"type":"SCALAR"}%s]}'):format(
			animation_fields, buffer_bytes, position_bytes, position_bytes, index_bytes, animation_view, vertex_count, index_count, animation_accessors)
		description = description .. (" "):rep(-#description % 4)
		script_host.replace_file(path, "glTF" .. to_little_endian_bytes(2) .. to_little_endian_bytes(28 + #description + buffer_bytes) .. to_little_endian_bytes(#description) .. "JSON" .. description
			.. to_little_endian_bytes(buffer_bytes) .. "BIN\0" .. ffi.string(positions, position_bytes) .. ffi.string(indices, index_bytes) .. animation_data)
	end
end
SAMPLE_FILE_GENERATORS["model_small.glb"] = write_model(20)
SAMPLE_FILE_GENERATORS["model_moving.glb"] = write_model(20, true)
SAMPLE_FILE_GENERATORS["model_large.glb"] = write_model(500)

return function(script_host, folder, wanted_sample_names)
	script_host.make_dirs(folder)
	for name in pairs(wanted_sample_names) do
		local generate = SAMPLE_FILE_GENERATORS[name] or script_host.fail("no sample file is called " .. name)
		local path = folder .. "/" .. name
		if not script_host.files.find_file_type(path .. ".complete") then
			if not name:find("%.") then script_host.make_dirs(path) end
			generate(script_host, path)
			script_host.replace_file(path .. ".complete", "")
		end
	end
end
