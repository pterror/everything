-- The libraries whose headers and claims ship with this: entries for library.lua. `root` is the directory of data/.
local kept = require("bind.binding_cache")

--: local Entry = kept.Entry

return function(root)
	--: is(root, String)
	local c = root .. "data/c/"
	local all = { "linux-x86_64", "linux-aarch64", "windows-x86_64" }
	local list = {
		libc = { name = "libc", version = "musl 1.2.6",
			headers = { "dirent.h", "errno.h", "fcntl.h", "limits.h", "netinet/in.h", "netinet/tcp.h", "poll.h", "signal.h", "spawn.h", "stdio.h", "stdlib.h", "string.h", "sys/epoll.h", "sys/inotify.h", "sys/mman.h", "sys/prctl.h", "sys/resource.h",
				"sys/file.h", "sys/ioctl.h", "sys/socket.h", "sys/stat.h", "sys/statvfs.h", "sys/syscall.h", "sys/wait.h", "sys/xattr.h", "termios.h", "time.h", "unistd.h",
				"linux/filter.h", "linux/input.h", "linux/landlock.h", "linux/netlink.h", "linux/seccomp.h" },
			directories = { c .. "LIBC/", c .. "linux/ARCH/", c .. "linux/" }, defines = { _GNU_SOURCE = "1" },
			claims = { c .. "claims/libc/man-pages.claims", c .. "claims/libc/syzkaller.claims", c .. "claims/libc/llvm.claims",
				c .. "claims/libc/vala.claims", c .. "claims/libc/looked-up.claims" },
			root = root, kept = c .. "kept/libc.PLATFORM",
			-- Those in bin/. No function of musl says its version.
			builds = { ["linux-x86_64"] = { d1656128169ecc566bb0afcbbcbda02c5ac8cd74 = "musl 1.2.6" },
				["linux-aarch64"] = { a2407ccede8e47850e8ee6af52d0f8cc2effa2e0 = "musl 1.2.6" } } },
		harfbuzz = { name = "harfbuzz", version = "harfbuzz 15.2.0", headers = { "hb.h", "hb-ot.h", "hb-subset.h" },
			directories = { c .. "harfbuzz/", c .. "LIBC/" }, defines = {},
			claims = { c .. "claims/harfbuzz/comments.claims", c .. "claims/harfbuzz/looked-up.claims" },
			platforms = all, root = root, kept = c .. "kept/harfbuzz.PLATFORM", builds = {} },
		ffmpeg = { name = "ffmpeg", version = "ffmpeg 9.1", headers = { "libavformat/avformat.h", "libavcodec/avcodec.h", "libavutil/imgutils.h",
				"libavutil/pixdesc.h", "libavutil/channel_layout.h", "libavutil/mem.h", "libavutil/log.h", "libavutil/display.h",
				"libswscale/swscale.h", "libswresample/swresample.h", "comb.h" },
			directories = { c .. "ffmpeg/", c .. "LIBC/" }, defines = {},
			claims = { c .. "claims/ffmpeg/looked-up.claims" },
			platforms = all, root = root, kept = c .. "kept/ffmpeg.PLATFORM", builds = {},
			-- ffmpeg_small, and the full one as lua/built_from_source/ffmpeg_build.lua builds it (lua/built_from_source/native.lua).
			also = { ["linux-x86_64"] = { "c89f75cdb81509de", "b6630be1f7f711c4" } } },
		box3d = { name = "box3d", version = "box3d 0.1.0", headers = { "box3d.h" },
			directories = { c .. "box3d/", c .. "LIBC/" }, defines = {},
			claims = { c .. "claims/box3d/checks.claims", c .. "claims/box3d/looked-up.claims" },
			root = root, kept = c .. "kept/box3d.PLATFORM",
			builds = { ["linux-x86_64"] = { ["748d4ec6986ac7cb"] = "box3d 0.1.0" }, ["linux-aarch64"] = { ["6ab1e8b80ec3b267"] = "box3d 0.1.0" } } },
		sqlite = { name = "sqlite", version = "sqlite 3.55.0", headers = { "sqlite3.h" },
			directories = { c .. "sqlite/", c .. "LIBC/" }, defines = { SQLITE_OMIT_DEPRECATED = "1" },
			claims = { c .. "claims/sqlite/looked-up.claims" },
			platforms = all, root = root, kept = c .. "kept/sqlite.PLATFORM", builds = {} },
		tls = { name = "tls", version = "tls 1", headers = { "tls.h" },
			directories = { c .. "tls/", c .. "LIBC/" }, defines = {},
			claims = { c .. "claims/tls/looked-up.claims" },
			platforms = all, root = root, kept = c .. "kept/tls.PLATFORM", builds = {} },
		-- Not in native/, as it isn't built here and is large: lua/pdf/libraries.lua says where it comes from.
		pdfium = { name = "pdfium", version = "pdfium 8230", headers = { "fpdfview.h", "fpdf_text.h", "fpdf_doc.h", "fpdf_sysfontinfo.h" },
			directories = { c .. "pdfium/", c .. "LIBC/" }, defines = { __WINDOWS__ = "1", HDC = "void *" },
			claims = { c .. "claims/pdfium/looked-up.claims" },
			platforms = all, root = root, kept = c .. "kept/pdfium.PLATFORM",
			builds = { ["linux-x86_64"] = { ["896fe4b59f6d0654"] = "pdfium 8230" }, ["linux-aarch64"] = { eb22aeb8abf3ee9d = "pdfium 8230" },
				["windows-x86_64"] = { cdbe3a4f62c2f57a = "pdfium 8230" } } },
		shut = { name = "shut", version = "shut 1", headers = { "shut.h" },
			directories = { c .. "shut/", c .. "LIBC/" }, defines = {},
			claims = { c .. "claims/shut/looked-up.claims" }, platforms = { "windows-x86_64" },
			root = root, kept = c .. "kept/shut.PLATFORM", builds = {} },
		colors = { name = "colors", version = "colors 2", headers = { "colors.h" },
			directories = { c .. "colors/", c .. "LIBC/" }, defines = {},
			claims = { c .. "claims/colors/looked-up.claims" }, platforms = all,
			root = root, kept = c .. "kept/colors.PLATFORM", builds = {} },
		-- Not in native/: lua/built_from_source/image_encoder_build.lua builds these two on the person's computer, always the same, and these are those builds.
		webp = { name = "webp", version = "webp 1.6.0", headers = { "webp/encode.h", "webp/mux.h" },
			directories = { c .. "webp/", c .. "LIBC/" }, defines = {},
			claims = { c .. "claims/webp/looked-up.claims" }, platforms = { "linux-x86_64" },
			root = root, kept = c .. "kept/webp.PLATFORM", builds = { ["linux-x86_64"] = { ["310e162706b30c65"] = "webp 1.6.0" } } },
		avif = { name = "avif", version = "avif 1.4.2", headers = { "avif/avif.h" },
			directories = { c .. "avif/", c .. "LIBC/" }, defines = {},
			claims = { c .. "claims/avif/looked-up.claims" }, platforms = { "linux-x86_64" },
			root = root, kept = c .. "kept/avif.PLATFORM", builds = { ["linux-x86_64"] = { ["52320f53a0a8803b"] = "avif 1.4.2" } } },
		win = { name = "win", version = "win 1", headers = { "win.h" },
			directories = { c .. "win/", c .. "LIBC/" }, defines = {},
			claims = { c .. "claims/win/looked-up.claims" }, platforms = { "windows-x86_64" },
			root = root, kept = c .. "kept/win.PLATFORM", builds = {} },
	}
	--: is(list, Map(String, Entry))
	return list
end
