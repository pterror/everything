-- What is in files (lua/files/formats): each format against the programs that make such files (gzip, GNU tar, and Git for ZIP), what
-- strangers put into them, and what unpacks to a lot.
local files = require("files.file")
local folders = require("folders.folder")
local insides = require("files.container_formats")
local neighbors = require("pdog_tests.neighbors")
local property = require("search.property")
local results = require("results")
local support = ...
local eq = support.eq

local M = {}

local function on_folder(f) return neighbors.create_test_in_new_neighbors_world(support, function(world)
	local own = world.directory()
	world.own, world.root = own, world.folder(own.path)
	function world.shell(script, ...)
		local ok, printed = support.run(60, "sh", "-c", 'cd "$1"; shift; set -e; ' .. script, "sh", own.path, ...)
		assert(ok, printed)
		return printed
	end
	function world.find(name) return world.value(function(told) return folders.get_entry_by_name(world.root, name, told) end).file end
	function world.inside(name, file) return world.value(function(told) return world.format(name).read_inner_content(file, told) end) end
	function world.why(start)
		local result = world.ask(start)
		assert(result.discriminator == "failed", result.discriminator)
		return result.error_message
	end
	f(world)
end) end

-- Git makes a ZIP of files here: zip [-0] NAME FILE...; -0: without packing them.
local ZIP = [[zip() {
	level=-6; if [ "$1" = -0 ]; then level=-0; shift; fi
	out=$1; shift
	( export GIT_DIR="$PWD/.made" GIT_WORK_TREE="$PWD" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
	git init -q; git add -f -- "$@"; git archive $level --format=zip -o new.zip "$(git write-tree)" )
	rm -rf .made; mv new.zip "$out"
}; ]]

local folder_entry_helpers = require("pdog_tests.folder_entry_helpers")
local list, names = folder_entry_helpers.list_folder_entries_by_name, folder_entry_helpers.describe_folder_entries
local add, read = folder_entry_helpers.add_file_to_folder, folder_entry_helpers.read_file_content
local function part(world, file, from, count) return world.value(function(told) return file.read_part({ from_byte = from, byte_count = count }, told) end) end
-- Such as noise, but that packs a little, so that formats have something to do.
local function mixed(world, size) return (world.tools.random_bytes(math.ceil(size / 40)):gsub(".", function(one) return one:rep(39) .. "\n" end)):sub(1, size) end

-- Those that pack one content: who else unpacks them, and who packs. $1: the file, $2: the content
local ONE = { gzip = { pack = 'gzip -c "$2" > "$1"', unpack = 'gzip -dc "$1" > "$2"' } }
for name, own in pairs(ONE) do
	M["one_content_in_" .. name] = on_folder(function(world)
		local function run(script) return world.shell(script, "packed", "plain") end
		local content = mixed(world, 3 * 2 ^ 20 + 17)
		world.own.write("plain", content)
		run(own.pack)
		local outer = world.find("packed")
		eq(#world.value(function(told) return insides.find_formats({ world.format(name), world.format("ZIP"), world.format("tar") }, outer, told) end), 1)
		local inside = world.inside(name, outer)
		eq(inside.discriminator, "one content")
		local file = inside.file
		eq(file.size_bytes, nil)
		eq(file.unpacked_bytes_before_start, 0)
		eq(read(world, file) == content, true)
		-- Going on, skipping some, going back, and beyond the end.
		for _, one in ipairs({ { 0, 100 }, { 100, 1000 }, { 2000000, 70000 }, { 5, 10 }, { #content - 3, 100 }, { #content, 10 }, { #content + 5, 1 } }) do
			eq(part(world, file, one[1], one[2]) == content:sub(one[1] + 1, one[1] + one[2]), true, one[1])
		end
		-- Another content, in pieces, and as a whole.
		content = mixed(world, 5 * 2 ^ 20)
		local writing = world.value(function(told) return file.replace_in_chunks({ size_bytes = #content }, told) end)
		for at = 1, #content, 2 ^ 21 do world.value(function(told) return writing.write(content:sub(at, at + 2 ^ 21 - 1), told) end) end
		local new = world.value(writing.finish)
		eq(new.is_same_as(file), true)
		eq(read(world, new) == content, true)
		run(own.unpack)
		eq(world.own.read("plain") == content, true)
		eq(world.ask(function(told) return file.replace("x", told) end).discriminator, "failed")
		new = world.value(function(told) return new.replace("short", told) end)
		eq(read(world, new), "short")
		run(own.unpack)
		eq(world.own.read("plain"), "short")
		-- Given up, nothing has happened.
		writing = world.value(function(told) return new.replace_in_chunks({ size_bytes = nil }, told) end)
		world.value(function(told) return writing.write("x", told) end)
		world.value(writing.cancel)
		eq(read(world, new), "short")
		new = world.value(function(told) return new.replace(content, told) end)
		-- A part of it is missing, or isn't what it was.
		local packed = world.own.read("packed")
		world.own.write("short", packed:sub(1, -20))
		eq(world.ask(world.inside(name, world.find("short")).file.read).discriminator, "failed")
		world.own.write("other", packed:sub(1, 2 ^ 17) .. ("\85"):rep(100) .. packed:sub(2 ^ 17 + 101))
		eq(world.ask(world.inside(name, world.find("other")).file.read).discriminator, "failed")
		world.own.write("none", "something else")
		eq(world.ask(function(told) return world.format(name).read_inner_content(world.find("none"), told) end).discriminator, "failed")
	end)
end

M.what_gzip_says_of_its_content = on_folder(function(world)
	world.own.write("a name", "1")
	world.shell('touch -d @1000000000 "a name"; gzip "a name"')
	local file = world.inside("gzip", world.find("a name.gz")).file
	eq(file.changed_at_unix_seconds, 1000000000)
	eq(property.list_texts(world.value(file.list_properties), "name")[1], "a name")
	file = world.value(function(told) return file.replace("2", told) end)
	eq(property.list_texts(world.value(file.list_properties), "name")[1], "a name")
	assert(math.abs(file.changed_at_unix_seconds - world.tools.now_unix_seconds()) < 60)
end)

-- tar in each way that GNU tar can write it, changed here, and unpacked there again.
for _, kind in ipairs({ "gnu", "pax", "ustar", "v7" }) do
	M["tar_as_" .. kind] = on_folder(function(world)
		local tar = world.need("tar", "TAR")
		local long, large = kind == "gnu" and ("long/"):rep(30) .. "name" or kind == "pax" and ("lang/"):rep(60) .. "é" or "short", mixed(world, 300000)
		world.own.write("large", large)
		world.shell([[mkdir -p "$(dirname "$3")" in; printf long > "$3"; echo 1 > in/a; chmod 750 in/a; ln in/a in/b; ln in/a in/c; ln -s ../large in/link; touch -d @1000000000.5 large
			"$1" --format=$2 -cf made.tar in "$3" large in/link]], tar, kind, long)
		local file = world.find("made.tar")
		eq(world.value(function(told) return world.format("tar").is_recognized(file, told) end), true)
		local inside = world.inside("tar", file)
		local folder = inside.folder
		-- "in/link" was packed twice.
		eq(table.concat(inside.problems, "; "), "in/link occurs more than once; only the last one is shown")
		local top = list(world, folder)
		eq(top.large.file.size_bytes, #large)
		eq(top.large.file.changed_at_unix_seconds, kind == "pax" and 1000000000.5 or 1000000000)
		eq(read(world, top.large) == large, true)
		local all = list(world, top["in"])
		eq(read(world, all.c), "1\n")
		eq(all.c.known_hard_link_count, 3)
		eq(all.c.file.is_same_as(all.a.file), true)
		eq(all.c.file.replace, nil)
		eq(all.c.file.is_program, true)
		eq(all.link.link_target, "../large")
		-- The one that has the content for all of them goes.
		world.value(all.a.remove)
		world.value(function(told) return list(world, top["in"]).b.rename(("b"):rep(120), told) end)
		world.value(function(told) return top.large.rename("enormous", told) end)
		world.value(function(told) return list(world, folder)["in"].rename("inner", told) end)
		add(world, folder, "new é", "new")
		local small = list(world, list(world, folder).inner).c
		small = world.value(function(told) return small.file.set_is_program(false, told) end)
		eq(small.is_program, false)
		world.shell('rm -rf in long lang; mkdir out; cd out; "$1" -xf ../made.tar', tar)
		eq(world.shell([[cd out; ls inner | wc -l; cat inner/c inner/b*; [ inner/c -ef "$(echo inner/b*)" ] && echo same; readlink inner/link; cat "new é"; [ -x inner/c ] || echo " no program"; cmp enormous ../large]], tar, kind, long),
			"3\n1\n1\nsame\n../large\nnew no program")
		if long ~= "short" then eq(world.shell('cat "out/$1"; echo', long), "long") end
	end)
end

M.tar_with_holes = on_folder(function(world)
	world.shell('truncate -s 3M holes; echo x >> holes; for i in 1 2 3 4 5 6 7 8 9; do printf y | dd of=holes bs=1 seek=${i}00000 conv=notrunc 2>/dev/null; done; echo 1 > a; "$1" --format=gnu -S -cf made.tar holes a; "$1" --format=pax -S -cf pax.tar holes a', world.need("tar", "TAR"))
	for _, name in ipairs({ "made.tar", "pax.tar" }) do
		local all = {}
		for _, one in pairs(list(world, world.inside("tar", world.find(name)).folder)) do all[#all + 1] = one end
		local folder = world.inside("tar", world.find(name)).folder
		eq(read(world, list(world, folder).a), "1\n")
		-- pax keeps them in a folder that has GNU tar's name.
		local holes = list(world, folder).holes or list(world, list(world, folder)["GNUSparseFile.0"] or list(world, folder)["."] or folder).holes
		if holes then assert(world.why(holes.file.read):find("sparse", 1, true)) end
	end
end)

-- Whoever changes something in it has changed the file, and knows its place still.
M.changed_inside_and_then_renamed = on_folder(function(world)
	world.own.write("a", "one")
	world.shell(ZIP .. "zip all.zip a")
	local folder = world.folder(world.own.path)
	local placed = list(world, folder)["all.zip"]
	local first = list(world, world.inside("ZIP", placed.file).folder).a
	local second = world.value(function(told) return first.file.replace("and two", told) end)
	world.value(function(told) return second.replace("three", told) end)
	local renamed = world.value(function(told) return first.rename("b", told) end)
	eq(read(world, renamed), "three")
	local other = world.value(function(told) return placed.rename("other.zip", told) end)
	eq(names(world, world.inside("ZIP", other.file).folder), "file b")
	world.value(other.remove)
	eq(names(world, folder), "file a")
end)

-- An archive that contains itself is one more file, and nothing looks into it by itself.
M.an_archive_in_itself = on_folder(function(world)
	-- A gzip whose content is itself (after Russ Cox, "Zip Files All The Way Down"), here only as deep as somebody goes.
	world.own.write("a", "1")
	world.shell(ZIP .. "zip a.zip a; zip a.zip a a.zip; zip a.zip a a.zip")
	local file, depth = world.find("a.zip"), 0
	while file do
		local inner = list(world, world.inside("ZIP", file).folder)["a.zip"]
		file, depth = inner and inner.file, depth + 1
	end
	eq(depth, 3)
end)

local function octal(number, digits) return ("%0" .. digits .. "o\0"):format(number) end
local function entry(name, kind, content, link, size)
	local head = name .. ("\0"):rep(100 - #name) .. octal(420, 7) .. octal(0, 7):rep(2) .. octal(size or #content, 11) .. octal(1e9, 11) .. (" "):rep(8) .. kind .. (link or "") .. ("\0"):rep(100 - #(link or "")) .. "ustar\00000" .. ("\0"):rep(247)
	local sum = 0
	for i = 1, #head do sum = sum + head:byte(i) end
	return head:sub(1, 148) .. ("%06o\0 "):format(sum) .. head:sub(157) .. content .. ("\0"):rep(-#content % 512)
end
local THE_END = ("\0"):rep(1024)

M.what_strangers_put_into_a_tar = on_folder(function(world)
	world.own.write("bad.tar", entry("../out", "0", "out") .. entry("/etc/x", "0", "out") .. entry("a/../../b", "0", "out") .. entry("twice", "0", "first") .. entry("twice", "0", "last") .. entry("both", "0", "file") .. entry("both/in", "0", "in")
		.. entry("up", "2", "", "../../etc") .. entry("root", "2", "", "/etc") .. entry("near", "2", "", "both/in") .. entry("lost", "1", "", "/etc/shadow") .. entry("device", "3", "") .. THE_END)
	local inside = world.inside("tar", world.find("bad.tar"))
	local folder = inside.folder
	eq(names(world, folder), "file twice, folder both, link near, link root, link up, other device, other lost")
	eq(read(world, list(world, folder).twice), "last")
	eq(#inside.problems, 6)
	-- Changing something doesn't change what can't be shown.
	local before = world.own.read("bad.tar")
	add(world, folder, "new", "1")
	eq(world.own.read("bad.tar"):sub(1, #before - 1024) == before:sub(1, -1025), true)
	-- Out on a disk nothing is outside, and what is left out is told.
	local copied = world.value(function(told) return folders.copy_folder(folder, { folder = world.root, name = "copy" }, nil, told) end)
	eq(names(world, list(world, world.root).copy), "file new, file twice, folder both, link near")
	eq(#copied.data_losses, 4)
	-- A size that isn't true, and one that is larger than there is.
	world.own.write("short.tar", entry("a", "0", "1", nil, 5000))
	eq(world.ask(world.inside("tar", world.find("short.tar")).folder.list).discriminator, "done")
	eq(world.ask(list(world, world.inside("tar", world.find("short.tar")).folder).a.file.read).discriminator, "failed")
	world.own.write("broken.tar", entry("a", "0", "1") .. "not a head" .. ("x"):rep(502))
	eq(world.ask(function(told) return world.format("tar").read_inner_content(world.find("broken.tar"), told) end).discriminator, "failed")
end)

M.what_strangers_put_into_a_zip = on_folder(function(world)
	world.shell(ZIP .. "printf 1 > aaaaaaaa; printf 2 > bbbb; printf 3 > cccc; zip bad.zip aaaaaaaa bbbb cccc")
	local text = world.own.read("bad.zip")
	world.own.write("bad.zip", (text:gsub("aaaaaaaa", "../../aa"):gsub("cccc", "bbbb")))
	local inside = world.inside("ZIP", world.find("bad.zip"))
	eq(names(world, inside.folder), "file bbbb")
	eq(read(world, list(world, inside.folder).bbbb), "3")
	eq(#inside.problems, 2)
	world.value(list(world, inside.folder).bbbb.remove)
	eq(world.own.read("bad.zip"):find("../../aa", 1, true) ~= nil, true)
	-- It says 1 GB, or 1 byte, and is neither. And it says so little that much of nothing comes out.
	world.shell(ZIP .. "head -c 1001 /dev/zero > zeros; zip zeros.zip zeros")
	text = world.own.read("zeros.zip")
	for _, size in ipairs({ "\1\0\0\0", "\0\0\0\64" }) do
		world.own.write("lies.zip", (text:gsub("\233\3%z%z", size)))
		local file = list(world, world.inside("ZIP", world.find("lies.zip")).folder).zeros.file
		eq(world.ask(file.read).discriminator, "failed")
		eq(world.ask(function(told) return files.read_in_chunks(file, 65536, function(_, taken) return results.deliver_later(world.tools, taken, results.success_without_value) end, told) end).discriminator, "failed")
	end
	-- Two entries that have the same bytes, as in the small archives that unpack to a petabyte.
	local first, second = text:find("PK\1\2", 1, true), text:find("PK\5\6", 1, true)
	local listed = text:sub(first, second - 1)
	local ending = text:sub(second)
	world.own.write("overlap.zip", text:sub(1, first - 1) .. listed .. listed:gsub("zeros", "zeroz") .. ending:sub(1, 8) .. "\2\0\2\0" .. string.char(#listed * 2 % 256, math.floor(#listed * 2 / 256), 0, 0) .. ending:sub(17))
	eq(world.ask(function(told) return world.format("ZIP").read_inner_content(world.find("overlap.zip"), told) end).discriminator, "failed")
end)

M.what_unpacks_to_a_lot = on_folder(function(world)
	-- 400 MB of zeros. Nobody gets them at once, and whoever takes them piece by piece can stop.
	world.shell('head -c 400000000 /dev/zero | gzip -1 > zeros.gz')
	local file = world.inside("gzip", world.find("zeros.gz")).file
	assert(world.why(file.read):find("too large", 1, true))
	local taken = 0
	local result = world.ask(function(told)
		local running
		running = files.read_in_chunks(file, 2 ^ 20, function(piece, took)
			taken = taken + #piece
			if taken > 5 * 2 ^ 20 then running.cancel() end
			return results.deliver_later(world.tools, took, results.success_without_value)
		end, told)
		return running
	end)
	eq(result.discriminator, "stopped")
	assert(taken < 8 * 2 ^ 20, taken)
end)

M.what_strangers_put_into_an_asar = on_folder(function(world)
	local function make(names_)
		local padded = names_ .. ("\0"):rep(-#names_ % 4)
		local function four(n) return string.char(n % 256, math.floor(n / 256) % 256, 0, 0) end
		return four(4) .. four(#padded + 8) .. four(#padded + 4) .. four(#names_) .. padded .. "0123456789"
	end
	world.own.write("bad.asar", make('{"files":{"..":{"files":{"x":{"size":1,"offset":"0"}}},"/etc/y":{"size":1,"offset":"0"},"far":{"size":1,"offset":"999"},"minus":{"size":1,"offset":"-5"},"a":{"size":3,"offset":"2"}}}'))
	local inside = world.inside("asar", world.find("bad.asar"))
	eq(names(world, inside.folder), "file a, file far, file minus")
	-- A folder that is only on the way to something is told by that.
	eq(#inside.problems, 3)
	local all = list(world, inside.folder)
	eq(read(world, all.a), "234")
	eq(world.ask(all.far.file.read).discriminator, "failed")
	eq(world.ask(all.minus.file.read).discriminator, "failed")
	world.value(function(told) return all.a.file.replace("4", told) end)
	local text = world.own.read("bad.asar")
	eq(text:find('"/etc/y"', 1, true) ~= nil and text:find('"..":{"files":{"x"', 1, true) ~= nil, true)
end)

-- The signature of a jar is about what is in it. That is told before anything is changed, also of a file in it, and of what is around that.
M.what_a_change_would_lose = on_folder(function(world)
	world.shell(ZIP .. "mkdir META-INF; echo 1 > META-INF/MADE.RSA; echo 1 > a.class; zip signed.jar META-INF/MADE.RSA a.class; zip -0 all.zip signed.jar; zip plain.jar a.class")
	local jar = world.inside("ZIP", world.find("signed.jar"))
	eq(jar.data_losses_on_inner_change[1].lost_item_description, "its signature")
	eq(list(world, jar.folder)["a.class"].file.data_losses_on_change[1].lost_item_description, "its signature")
	eq(#world.inside("ZIP", world.find("plain.jar")).data_losses_on_inner_change, 0)
	local inner = list(world, world.inside("ZIP", world.find("all.zip")).folder)["signed.jar"].file
	eq(#inner.data_losses_on_change, 0)
	eq(#list(world, world.inside("ZIP", inner).folder)["a.class"].file.data_losses_on_change, 1)
end)

local function number(value, count)
	local all = {}
	for i = 1, count do all[i], value = string.char(value % 256), math.floor(value / 256) end
	return table.concat(all)
end
-- A program of Windows as small as it can be, with a section that has resources. signature: what it's signed with, or nil
local function windows_program(signature, appended)
	-- One type (3: icon), one name ("é1"), one language
	local function directory(is_named, id, to) return ("\0"):rep(12) .. number(is_named and 1 or 0, 2) .. number(is_named and 0 or 1, 2) .. number(id, 4) .. number(to, 4) end
	local tables = directory(false, 3, 2 ^ 31 + 24) .. directory(true, 2 ^ 31 + 88, 2 ^ 31 + 48) .. directory(false, 1031, 72) .. number(0x1000 + 96, 4) .. number(4, 4) .. ("\0"):rep(8) .. number(2, 2) .. "\233\0001\0" .. "\0\0"
	local section = tables .. "icon"
	section = section .. ("\0"):rep(512 - #section)
	local directories = {}
	for i = 1, 16 do directories[i] = ("\0"):rep(8) end
	directories[3] = number(0x1000, 4) .. number(#tables, 4)
	if signature then directories[5] = number(1024 + #appended, 4) .. number(#signature, 4) end
	local optional = number(0x20b, 2) .. ("\0"):rep(58) .. number(512, 4) .. ("\0"):rep(44) .. number(16, 4) .. table.concat(directories)
	local head = "MZ" .. ("\0"):rep(58) .. number(64, 4) .. "PE\0\0" .. number(0x8664, 2) .. number(1, 2) .. ("\0"):rep(12) .. number(#optional, 2) .. number(2, 2) .. optional .. ".rsrc\0\0\0" .. number(512, 4) .. number(0x1000, 4) .. number(512, 4) .. number(512, 4) .. ("\0"):rep(16)
	return head .. ("\0"):rep(512 - #head) .. section .. appended .. (signature or "")
end
local function find(world, inside, name, text)
	return world.value(function(told) return inside.collection.find_items({ { discriminator = "text is", name = name, text = text } }, told) end).items
end

M.a_program_with_a_zip_behind_it = on_folder(function(world)
	world.own.write("a", "1")
	world.shell(ZIP .. 'zip in.zip a; cat "$1" > linux', support.files.realpath(support.program("TAR", "tar")))
	local formats = {}
	for i, name in ipairs({ "ZIP", "tar", "gzip", "asar", "Windows program", "Linux program" }) do formats[i] = world.format(name) end
	local function which(name)
		local found = {}
		for i, one in ipairs(world.value(function(told) return insides.find_formats(formats, world.find(name), told) end)) do found[i] = one.name end
		return table.concat(found, ", ")
	end
	world.own.write("setup.exe", windows_program(nil, world.own.read("in.zip")))
	eq(which("setup.exe"), "ZIP, Windows program")
	eq(read(world, list(world, world.inside("ZIP", world.find("setup.exe")).folder).a), "1")
	local program = world.inside("Windows program", world.find("setup.exe"))
	eq(#program.problems, 0)
	eq(read(world, find(world, program, "kind", "appended")[1]) == world.own.read("in.zip"), true)
	-- That one is a ZIP, too, and only that.
	eq(#world.value(function(told) return insides.find_formats(formats, find(world, program, "kind", "appended")[1], told) end), 1)
	local icon = find(world, program, "type", "icon")
	eq(#icon, 1)
	eq(read(world, icon[1]), "icon")
	local properties = world.value(icon[1].list_properties)
	eq(property.list_texts(properties, "name")[1], "é1")
	eq(#find(world, program, "name", ".rsrc"), 1)
	-- A change in the ZIP leaves the program before it as it was.
	add(world, world.inside("ZIP", world.find("setup.exe")).folder, "b", "2")
	eq(world.own.read("setup.exe"):sub(1, 1024) == windows_program(nil, ""), true)

	world.own.write("setup.exe", windows_program("made up", world.own.read("in.zip")))
	program = world.inside("Windows program", world.find("setup.exe"))
	eq(program.data_losses_on_inner_change[1].lost_item_description, "its signature")
	eq(read(world, find(world, program, "kind", "signature")[1]), "made up")

	eq(which("linux"), "Linux program")
	local linux = world.inside("Linux program", world.find("linux"))
	assert(#find(world, linux, "name", ".text") == 1 and #find(world, linux, "kind", "appended") == 0)
	world.shell("printf 'behind it' >> linux")
	eq(read(world, find(world, world.inside("Linux program", world.find("linux")), "kind", "appended")[1]), "behind it")
	eq(which("a"), "")
end)


return M
