-- Announces what plays to the desktop's media keys and "now playing" display (pdog.mpris_service), where there is a session bus.
--
--   media_controls({ stage, path_of, bus, wake, now_ms, now_unix_seconds, provide_cover_art_file })
--     stage: pdog.exclusive_playback's. path_of(at): pdog.disk's
--     bus(): a new connection to the session bus, as linux.system's bus("session"); nil: this system has none
--     wake(f, time), now_ms(), now_unix_seconds(): linux.system's
--     provide_cover_art_file(path, announce_cover_art_file): calls announce_cover_art_file(image_file_path, remove_cover_art_file), then or later, if the media file at
--       the path has cover art; nil: the desktop gets none
local mpris_service = require("pdog.mpris_service")
local one_playing = require("pdog.exclusive_playback")
local services = require("dbus.service")

--: Options = {
--:   stage = one_playing.Stage,
--:   path_of = Function({ String }, { Optional(String) }),
--:   bus = Optional(Function({}, { services.Bus })),
--:   wake = Function({ Function({}, {}), Optional(Number) }, {}),
--:   now_ms = Function({}, { Number }),
--:   now_unix_seconds = Function({}, { Number }),
--:   provide_cover_art_file = Optional(Function({ String, Function({ String, Function({}, {}) }, {}) }, {})),
--: }
--: is_data_type(Options)

-- RFC 8089, with all but RFC 3986's unreserved characters and "/" written as their bytes.
local function file_url(path)
	--: is(path, String)
	--: returns(String)
	return "file://" .. path:gsub("[^%w%-%._~/]", function(c)
		--: is(c, String)
		return ("%%%02X"):format(c:byte() or 0)
	end)
end

return function(o)
	--: is(o, Options)
	local open = o.bus
	if not open then return end
	local tries = 0
	mpris_service.announce({ stage = o.stage, bus = open, url_of = function(at)
		local path = o.path_of(at)
		return path and file_url(path) or nil
	end, provide_cover_art = function(at, announce_cover_art_url)
		local path, provide_cover_art_file = o.path_of(at), o.provide_cover_art_file
		if not path or not provide_cover_art_file then return end
		provide_cover_art_file(path, function(image_file_path, remove_cover_art_file)
			announce_cover_art_url(file_url(image_file_path), remove_cover_art_file)
		end)
	end, soon = function(f) o.wake(f, o.now_ms()) end, instance = function()
		tries = tries + 1
		return ("%.0f"):format(o.now_unix_seconds()) .. tries
	end })
end
