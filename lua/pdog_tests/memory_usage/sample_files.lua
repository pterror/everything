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
-- glTF 2.0, binary: a wavy square of side * side * 2 triangles.
local function write_model(side)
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
		local description = ('{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],"nodes":[{"mesh":0}],"meshes":[{"primitives":[{"attributes":{"POSITION":0},"indices":1}]}],"buffers":[{"byteLength":%d}],'
			.. '"bufferViews":[{"buffer":0,"byteOffset":0,"byteLength":%d,"target":34962},{"buffer":0,"byteOffset":%d,"byteLength":%d,"target":34963}],'
			.. '"accessors":[{"bufferView":0,"componentType":5126,"count":%d,"type":"VEC3","min":[-0.5,-0.05,-0.5],"max":[0.5,0.05,0.5]},{"bufferView":1,"componentType":5125,"count":%d,"type":"SCALAR"}]}'):format(
			position_bytes + index_bytes, position_bytes, position_bytes, index_bytes, vertex_count, index_count)
		description = description .. (" "):rep(-#description % 4)
		local function number_bytes(number) return ffi.string(ffi.new("uint32_t[1]", number), 4) end
		script_host.replace_file(path, "glTF" .. number_bytes(2) .. number_bytes(28 + #description + position_bytes + index_bytes) .. number_bytes(#description) .. "JSON" .. description
			.. number_bytes(position_bytes + index_bytes) .. "BIN\0" .. ffi.string(positions, position_bytes) .. ffi.string(indices, index_bytes))
	end
end
SAMPLE_FILE_GENERATORS["model_small.glb"] = write_model(20)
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
