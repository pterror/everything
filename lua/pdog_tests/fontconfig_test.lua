local fc = require("text.fontconfig")

local eq = require("pdog_tests.assert_values_are_identical")

local function list_eq(a, b)
	local sa, sb = table.concat(a or {}, ", "), table.concat(b, ", ")
	if sa ~= sb then error(("expected { %s }, got { %s }"):format(sb, sa), 2) end
end

-- An in-memory filesystem: files maps absolute paths to contents; their
-- parent directories exist.
local function memfs(files)
	local dirs = {}
	for p in pairs(files) do
		local d = p:match("^(.*)/[^/]*$")
		while d and d ~= "" do
			dirs[d] = true
			d = d:match("^(.*)/[^/]*$")
		end
	end
	dirs["/"] = true
	return {
		read_file = function(p)
			if files[p] then return files[p] end
			return nil, "cannot open " .. p
		end,
		find_file_type = function(p)
			if files[p] then return "file" end
			if dirs[p] then return "dir" end
		end,
		is_link = function() return false end,
		realpath = function(p)
			if files[p] or dirs[p] then return p end
			return nil, "cannot resolve " .. p
		end,
		list_directory = function(dir)
			if not dirs[dir] then return nil, "cannot list " .. dir end
			local out = {}
			for p in pairs(files) do
				local name = p:match("^" .. dir:gsub("%p", "%%%0") .. "/([^/]+)$")
				if name then out[#out + 1] = { name = name, file_type = "file" } end
			end
			table.sort(out, function(a, b) return a.name < b.name end)
			return out
		end,
	}
end

local function env(vars)
	return function(name) return vars[name] end
end

local HEAD = '<?xml version="1.0"?>\n<!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">\n<fontconfig>\n'
local TAIL = "</fontconfig>\n"

-- A configuration of one fonts.conf (body inside <fontconfig>) plus files.
local function load(body, files, vars)
	files = files or {}
	files["/etc/fonts/fonts.conf"] = HEAD .. body .. TAIL
	local cfg, err = fc.load_configuration({
		files = memfs(files), getenv = env(vars or { HOME = "/home/u" }), cwd = "/work",
		default_directory = "/etc/fonts",
	})
	assert(cfg, err)
	return cfg
end

local T = {}

function T.xml_entities_cdata_comments()
	local root = assert(fc.parse_xml(
		'<?xml version="1.0"?><!DOCTYPE x [ <!ENTITY y "z"> ]><!-- c -->'
			.. '<a k="1 &amp; 2"><b>x &lt;&#x41;&#66;&gt; <![CDATA[<raw>&amp;]]></b><c/><!-- <b>no</b> --></a>'))
	eq(root.name, "a")
	eq(root.attributes.k, "1 & 2")
	eq(#root.child_elements, 2)
	eq(root.child_elements[1].text, "x <AB> <raw>&amp;")
	eq(root.child_elements[2].name, "c")
end

function T.xml_rejects_malformed()
	assert(not fc.parse_xml("<a><b></a></b>"))
	assert(not fc.parse_xml("<a>&nope;</a>"))
	assert(not fc.parse_xml("<a>"))
	assert(not fc.parse_xml("<a/><b/>"))
end

function T.fontconfig_file_and_path()
	local files = {
		["/a/fonts.conf"] = HEAD .. "<dir>/from-a</dir>" .. TAIL,
		["/b/other.conf"] = HEAD .. "<dir>/from-b</dir>" .. TAIL,
	}
	local cfg = fc.load_configuration({ files = memfs(files), getenv = env({ FONTCONFIG_PATH = "/x:/a" }), cwd = "/", default_directory = "/etc/fonts" })
	list_eq(cfg.directories, { "/from-a" })
	list_eq(cfg.missing_paths, { "/x/fonts.conf" })
	cfg = fc.load_configuration({ files = memfs(files), getenv = env({ FONTCONFIG_FILE = "/b/other.conf" }), cwd = "/", default_directory = "/etc/fonts" })
	list_eq(cfg.directories, { "/from-b" })
	cfg = fc.load_configuration({ files = memfs(files), getenv = env({ FONTCONFIG_FILE = "other.conf", FONTCONFIG_PATH = "/b" }), cwd = "/", default_directory = "/etc/fonts" })
	list_eq(cfg.directories, { "/from-b" })
end

function T.dirs_prefixes_and_dedup()
	local cfg = load([[
		<dir>/usr/share/fonts/</dir>
		<dir>~/.fonts</dir>
		<dir prefix="xdg">fonts</dir>
		<dir prefix="cwd">rel</dir>
		<dir prefix="relative">here</dir>
		<dir>/usr/share/fonts</dir>
		<dir salt="x">/opt//f/./g/../h</dir>
	]], nil, { HOME = "/home/u", XDG_DATA_DIRS = "/d1/:/d2:/d1" })
	list_eq(cfg.directories, {
		"/home/u/.fonts", "/home/u/.local/share/fonts", "/d1/fonts", "/d2/fonts", "/work/rel",
		"/etc/fonts/here", "/usr/share/fonts", "/opt/f/h",
	})
end

function T.includes_dir_file_xdg_missing()
	local files = {
		["/etc/fonts/conf.d/20-b.conf"] = HEAD .. "<dir>/b</dir>" .. TAIL,
		["/etc/fonts/conf.d/10-a.conf"] = HEAD .. "<dir>/a</dir><include>extra.conf</include>" .. TAIL,
		["/etc/fonts/conf.d/README"] = "not xml",
		["/etc/fonts/conf.d/x.conf"] = "not xml",
		["/etc/fonts/extra.conf"] = HEAD .. "<dir>/extra</dir>" .. TAIL,
		["/cfg/fontconfig/fonts.conf"] = HEAD .. "<dir>/user</dir>" .. TAIL,
	}
	local cfg = load([[
		<include ignore_missing="yes">conf.d</include>
		<include ignore_missing="yes">/nowhere.conf</include>
		<include ignore_missing="yes" prefix="xdg">fontconfig/conf.d</include>
		<include ignore_missing="yes" prefix="xdg">fontconfig/fonts.conf</include>
		<include>conf.d</include>
	]], files, { HOME = "/home/u", XDG_CONFIG_HOME = "/cfg" })
	list_eq(cfg.directories, { "/a", "/extra", "/b", "/user" })
	list_eq(cfg.loaded_paths, {
		"/etc/fonts/fonts.conf", "/etc/fonts/conf.d", "/etc/fonts/conf.d/10-a.conf", "/etc/fonts/extra.conf",
		"/etc/fonts/conf.d/20-b.conf", "/cfg/fontconfig/fonts.conf",
	})
	list_eq(cfg.missing_paths, { "/nowhere.conf", "/cfg/fontconfig/conf.d" })
	eq(#cfg.errors, 0)
end

function T.include_cycle_and_required_missing()
	local files = { ["/etc/fonts/loop.conf"] = HEAD .. "<include>fonts.conf</include><dir>/l</dir>" .. TAIL }
	local cfg = load("<include>loop.conf</include><include>gone.conf</include><dir>/top</dir>", files)
	list_eq(cfg.directories, { "/l", "/top" })
	eq(#cfg.errors, 1)
	assert(cfg.errors[1]:find("gone.conf", 1, true))
end

function T.alias_binding_and_order()
	local cfg = load([[
		<alias binding="strong">
			<family>sans-serif</family>
			<prefer><family>P1</family><family>P2</family></prefer>
			<accept><family>A1</family></accept>
			<default><family>D1</family></default>
		</alias>
		<alias binding="same">
			<family>P1</family>
			<default><family>Same</family></default>
		</alias>
		<alias>
			<family>Sans  Serif</family>
			<accept><family>Never</family></accept>
		</alias>
	]])
	local out, b = cfg:substitute_pattern({ family = { "X", "sans-serif", "Y" } })
	list_eq(out.family, { "X", "P1", "P2", "sans-serif", "A1", "Y", "D1", "Same" })
	list_eq(b.family, { "strong", "strong", "strong", "strong", "strong", "strong", "strong", "weak" })
	-- family tests of aliases ignore blanks and case
	out = cfg:substitute_pattern({ family = "sansserif" })
	list_eq(out.family, { "sansserif", "Never" })
	out = cfg:substitute_pattern({ family = "Sans_Serif" })
	list_eq(out.family, { "Sans_Serif" })
end

function T.lang_conditional_prepend()
	local cfg = load([[
		<match target="pattern">
			<test name="lang" compare="contains"><string>ja</string></test>
			<test name="family"><string>sans-serif</string></test>
			<edit name="family" mode="prepend"><string>JP Gothic</string></edit>
		</match>
		<match>
			<test name="lang"><string>zh-tw</string></test>
			<edit name="family" mode="prepend_first" binding="strong"><string>TW Sans</string></edit>
		</match>
	]])
	list_eq(cfg:substitute_pattern({ family = { "Foo", "sans-serif" }, lang = "ja" }).family, { "Foo", "JP Gothic", "sans-serif" })
	list_eq(cfg:substitute_pattern({ family = { "Foo", "sans-serif" }, lang = "ja-JP" }).family, { "Foo", "JP Gothic", "sans-serif" })
	list_eq(cfg:substitute_pattern({ family = "sans-serif", lang = "ko" }).family, { "sans-serif" })
	-- eq on langsets is set equality: zh-tw, not zh
	list_eq(cfg:substitute_pattern({ family = "sans-serif", lang = "ZH-TW" }).family, { "TW Sans", "sans-serif" })
	list_eq(cfg:substitute_pattern({ family = "sans-serif", lang = "zh" }).family, { "sans-serif" })
	-- no lang at all: a qual="any" test fails
	list_eq(cfg:substitute_pattern({ family = "sans-serif" }).family, { "sans-serif" })
end

function T.qual_all_not_eq_and_absent()
	local cfg = load([[
		<match target="pattern">
			<test qual="all" name="family" compare="not_eq"><string>sans-serif</string></test>
			<test qual="all" name="family" compare="not_eq"><string>serif</string></test>
			<edit name="family" mode="append_last"><string>sans-serif</string></edit>
		</match>
	]])
	list_eq(cfg:substitute_pattern({ family = "Foo" }).family, { "Foo", "sans-serif" })
	list_eq(cfg:substitute_pattern({ family = { "Foo", "Sans-Serif" } }).family, { "Foo", "Sans-Serif" })
	list_eq(cfg:substitute_pattern({ lang = "en" }).family, { "sans-serif" })
end

function T.qual_first_not_first()
	local cfg = load([[
		<match><test qual="first" name="family"><string>a</string></test>
			<edit name="style" mode="append"><string>first</string></edit></match>
		<match><test qual="not_first" name="family"><string>a</string></test>
			<edit name="style" mode="append"><string>not_first</string></edit></match>
	]])
	list_eq(cfg:substitute_pattern({ family = { "a", "b" } }).style, { "first" })
	list_eq(cfg:substitute_pattern({ family = { "b", "a" } }).style, { "not_first" })
end

function T.edit_modes()
	local cfg = load([[
		<match><test name="family"><string>b</string></test>
			<edit name="family" mode="assign"><string>B1</string><string>B2</string></edit></match>
		<match><test name="family"><string>c</string></test>
			<edit name="family" mode="assign_replace"><string>only</string></edit></match>
		<match><test name="family"><string>d</string></test>
			<edit name="family" mode="delete"/></match>
		<match><test name="family"><string>e</string></test>
			<edit name="family" mode="delete_all"/></match>
		<match><test name="family"><string>f</string></test>
			<edit name="family" mode="append"><string>after-f</string></edit>
			<edit name="family" mode="prepend"><string>before-f</string></edit></match>
	]])
	list_eq(cfg:substitute_pattern({ family = { "a", "b", "z" } }).family, { "a", "B1", "B2", "z" })
	list_eq(cfg:substitute_pattern({ family = { "a", "c", "z" } }).family, { "only" })
	list_eq(cfg:substitute_pattern({ family = { "a", "d", "z" } }).family, { "a", "z" })
	eq(cfg:substitute_pattern({ family = { "a", "e" }, lang = "en" }).family, nil)
	list_eq(cfg:substitute_pattern({ family = { "a", "f", "z" } }).family, { "a", "before-f", "f", "after-f", "z" })
end

function T.values_name_const_if_and_types()
	local cfg = load([[
		<match>
			<test name="pixelsize" compare="more_eq"><double>12</double></test>
			<edit name="size" mode="assign"><times><name>pixelsize</name><double>0.5</double></times></edit>
			<edit name="weight" mode="assign"><const>bold</const></edit>
			<edit name="family" mode="append_last"><plus><name>family</name><string> Bold</string></plus></edit>
			<edit name="hinting" mode="assign">
				<if><less><name>pixelsize</name><int>20</int></less><bool>true</bool><bool>false</bool></if>
			</edit>
			<edit name="slant" mode="assign"><string>not a number</string></edit>
		</match>
		<match>
			<test name="family" compare="contains" ignore-blanks="true"><string>BOLD</string></test>
			<edit name="style" mode="assign"><string>Bold</string></edit>
		</match>
	]])
	local out = cfg:substitute_pattern({ family = "Foo", pixelsize = 16, slant = 0 })
	eq(out.size[1], 8)
	eq(out.weight[1], 200)
	list_eq(out.family, { "Foo", "Foo Bold" })
	eq(out.hinting[1], true)
	eq(out.slant, nil)
	list_eq(out.style, { "Bold" })
	out = cfg:substitute_pattern({ family = "Foo", pixelsize = 10 })
	eq(out.size, nil)
end

function T.unsupported_values_make_the_rule_not_apply()
	local cfg = load([[
		<match><test name="charset"><charset><int>0x41</int></charset></test>
			<edit name="family" mode="append"><string>charset</string></edit></match>
		<match><edit name="family" mode="append_last"><string>applied</string></edit></match>
	]])
	list_eq(cfg:substitute_pattern({ family = "x" }).family, { "x", "applied" })
end

function T.selectfont_glob_and_pattern()
	local cfg = load([[
		<selectfont>
			<rejectfont>
				<glob>/usr/share/fonts/bitmap/*</glob>
				<glob>*.pcf.gz</glob>
				<pattern><patelt name="fontformat"><string>Type 1</string></patelt></pattern>
				<pattern><patelt name="scalable"><bool>false</bool></patelt></pattern>
				<pattern><patelt name="family"><string>Bad Family</string></patelt></pattern>
			</rejectfont>
			<acceptfont>
				<glob>/usr/share/fonts/bitmap/keep.otb</glob>
				<pattern><patelt name="family"><string>badfamily</string></patelt>
					<patelt name="style"><string>Regular</string></patelt></pattern>
			</acceptfont>
		</selectfont>
	]])
	eq(cfg:accepts_font({ file = "/usr/share/fonts/bitmap/x.otb", family = "X" }), false)
	eq(cfg:accepts_font({ file = "/usr/share/fonts/bitmap/keep.otb", family = "X" }), true)
	eq(cfg:accepts_font({ file = "/home/u/f/a.pcf.gz", family = "X" }), false)
	eq(cfg:accepts_font({ file = "/f/t1.pfb", family = "X", fontformat = "Type 1" }), false)
	eq(cfg:accepts_font({ file = "/f/a.ttf", family = "X", fontformat = "TrueType", scalable = true }), true)
	eq(cfg:accepts_font({ file = "/f/a.otb", family = "X", scalable = false }), false)
	eq(cfg:accepts_font({ file = "/f/b.ttf", family = { "Bad Family" }, style = { "Bold" } }), false)
	eq(cfg:accepts_font({ file = "/f/b.ttf", family = { "Bad Family" }, style = { "Bold", "Regular" } }), true)
	eq(cfg:accepts_path("/usr/share/fonts/bitmap"), true)
	eq(cfg:accepts_path("/usr/share/fonts/bitmap/sub"), false)
end

function T.selectfont_lang_pattern()
	local cfg = load([[
		<selectfont><rejectfont><pattern><patelt name="lang"><string>ja</string></patelt></pattern></rejectfont></selectfont>
	]])
	eq(cfg:accepts_font({ file = "/f/a.ttf", lang = { "en|ja-jp" } }), false)
	eq(cfg:accepts_font({ file = "/f/a.ttf", lang = { "en|ko" } }), true)
end

function T.invalid_elements_are_skipped()
	local cfg = load([[
		<match><test name="family" compare="bogus"><string>x</string></test>
			<edit name="family" mode="append_last"><string>any</string></edit></match>
		<match><edit name="family" mode="bogus"><string>never</string></edit></match>
	]])
	list_eq(cfg:substitute_pattern({ family = "y" }).family, { "y", "any" })
	eq(#cfg.warnings, 2)
end

return T
