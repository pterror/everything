-- Whether lua/pdog_tests/apart.lua keeps what the tests start away from the person's folders, screen and sound. There is a pretended person here,
-- with folders and variables of their own, and nothing may be written there.
local handed = require("pdog_tests.handed")
local support = ... or error("lua/pdog_tests/run.lua runs this", 0)
--: is(support, handed.Support)

local T = {}

local eq = require("pdog_tests.assert_values_are_identical")

-- A shell script that the pretended person runs, with $1 and so on. root: the repository, dir: the test's own directory.
local PERSON = [[
root=$1 dir=$2
shift 2
unset TESTS_APART
person=$dir/person
mkdir -p "$person/home" "$person/state" "$person/config" "$person/cache" "$person/data" "$person/run" "$dir/own"
chmod 700 "$person/run"
export HOME="$person/home" XDG_STATE_HOME="$person/state" XDG_CONFIG_HOME="$person/config" XDG_CACHE_HOME="$person/cache" \
	XDG_DATA_HOME="$person/data" XDG_RUNTIME_DIR="$person/run" WAYLAND_DISPLAY=wayland-of-the-person DISPLAY=:97 \
	PULSE_SERVER="unix:$person/run/sound" DBUS_SESSION_BUS_ADDRESS="unix:path=$person/run/bus" root dir
]]
-- -> whether it went well, what it said, and what is in the person's folders then.
local function as_person(script, ...)
	local directory = support.directory()
	local ok, said = support.run(90, "sh", "-c", PERSON .. script, "sh", support.root, directory.path, ...)
	local _, written = support.run(10, "sh", "-c", 'cd "$1/person" && find . -mindepth 2 | LC_ALL=C sort | head -n 20', "sh", directory.path)
	directory.remove()
	return ok, said, written
end

function T.the_folders_and_variables_are_others()
	local ok, said, written = as_person([[
		"$root/bin/luajit" "$root/lua/pdog_tests/apart.lua" sh -c 'for name in HOME XDG_STATE_HOME XDG_CONFIG_HOME XDG_CACHE_HOME XDG_DATA_HOME XDG_RUNTIME_DIR; do
			eval "path=\$$name"
			case $path in "$TESTS_APART"/*) [ -w "$path" ] || echo "$name cannot be written" ;; *) echo "$name is $path" ;; esac
		done
		env | grep "=.*$1\|of-the-person\|^DISPLAY" | grep -v "^dir=" || echo nothing of theirs' sh "$dir/person"]])
	eq(ok, true, said) eq(said, "nothing of theirs") eq(written, "")
end

function T.what_runs_the_tests_goes_through_it()
	-- This runs in lua/pdog_tests/run.lua, however that was started.
	local ok, said = support.run(10, "sh", "-c", 'test -n "$TESTS_APART" && test "$HOME" = "$TESTS_APART/home"')
	eq(ok, true, "lua/pdog_tests/run.lua didn't: " .. said)
	-- And it does so when a person starts it. There is no such test.
	local _, fresh, written = as_person([=["$root/bin/luajit" "$root/lua/pdog_tests/run.lua" by_hand/apart "none of these"]=])
	eq(fresh:find("there is no such test", 1, true) ~= nil, true, fresh) eq(written, "")
end

local function writes_nothing(kind)
	--: is(kind, String)
	--: returns()
	local bun, browser = support.find_bun_and_browser_programs(kind)
	local ok, said, written = as_person([["$root/bin/luajit" "$root/lua/pdog_tests/apart.lua" "$1" "$root/data/tests/apart.js" "$2" "$3" "$dir/own"]], bun, kind, browser)
	eq(ok, true, said) eq(written, "")
	-- Bun keeps larger scripts compiled, before any of it runs.
	ok, said, written = as_person([[BUN_RUNTIME_TRANSPILER_CACHE_PATH=0 "$1" "$root/data/tests/apart.js" "$2" "$3" "$dir/own"]], bun, kind, browser)
	eq(ok, false, "it starts without lua/pdog_tests/apart.lua") eq(said:find("lua/pdog_tests/apart.lua has to run this", 1, true) ~= nil, true, said) eq(written, "")
end
function T.chromium_writes_nothing_to_the_person() writes_nothing("chromium") end
function T.firefox_writes_nothing_to_the_person() writes_nothing("firefox") end

return T
