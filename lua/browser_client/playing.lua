-- Plays films and sound in a page, with the browser's own player and its controls. On the desktop it's pdog.viewers.video.
--
--   playing.new(browser, put_there, from) -> a Way with the id "film". put_there(put): a document that is a <div> of the page, and put(node) when it's there
--     from: spectrograms(told): told(the computer's audio_analysis.spectrogram_images); file_of(part): the File that a Thing is; bytes: as in browser_client.resource_requests
--
-- A file with sound alone has its spectrogram below the player, once the computer has made it: a <figure> with the picture as an <img>, the frequencies and the
-- times as lists of labels over it, and a line at the position. A click in it goes to that time. docs/media.md, "The spectrogram", says what a window has more.
local asking = require("browser_client.resource_requests")
local browsers = require("web.browser")
local changes = require("object_store.change_tracking")
local contents = require("browser_client.file_urls")
local files = require("files.file")
local invoking = require("actions.action")
local json = require("web.json")
local results = require("results")
local scales = require("audio_analysis.spectrogram_axes")
local shown = require("ui.window_renderer")
local spectrograms = require("audio_analysis.spectrogram_images")
local thing = require("pdog.resource")
local values = require("web.json_validation")
local way = require("pdog.viewer")

local M = {}

--: local Json = json.Json
-- A label of the spectrogram. at: where it is, as CSS.
--: Label = { text = String, at = String }

-- Until its own size is known, and of sound (CSS pixels).
local WIDE, HIGH, SOUND_WIDE, SOUND_HIGH = 640, 360, 420, 90
-- MediaError's.
local NETWORK = 2
-- The spectrogram: its size below the player, how far two labels are apart at least along the frequencies and along the time, and how long the computer is
-- asked again when it can't answer now (CSS pixels, ms).
local PICTURE_WIDE, PICTURE_HIGH, APART_HZ, APART_TIME, AGAIN_MS = 640, 256, 28, 72, 1000
local LABEL = "position:absolute;font:11px/1 system-ui,sans-serif;color:#fff;text-shadow:0 0 2px #000,0 0 2px #000,0 0 3px #000;white-space:nowrap;pointer-events:none;"

--: From = {
--:   spectrograms = Function({ Function({ spectrograms.SpectrogramImages }, {}) }, {}),
--:   file_of = Function({ thing.Resource }, { files.File }),
--:   bytes = asking.Bytes,
--: }
--: is_data_type(From)

-- A share from 0 to 1 as CSS, to a hundredth of a percent.
local function percent(share)
	--: is(share, Number)
	--: returns(String)
	local all = math.floor(share * 10000 + 0.5)
	return ("%d.%02d%%"):format(math.floor(all / 100), all % 100)
end

function M.new(browser, put_there, from)
	--: is(browser, browsers.Window); is(put_there, Function({ Function({ browsers.HTMLElement }, {}) }, { shown.DocumentView })); is(from, From)
	--: returns(way.Viewer)
	local function open(around, told)
		--: is(around, way.ViewerContext); is(told, Function({ Optional(way.View) }, {}))
		--: returns()
		local type_ = contents.media_type(around.resource.name)
		local node = browser.document.createElement("video")
		local video = browser.HTMLVideoElement.of(node)
		if not type_ or not video then return told(nil) end
		local noted, trouble = changes.create_change_log(), nil --: is(trouble, Optional(String))
		local worked, saved_position = pcall(function() return values.expect_number(values.expect_fields(around.saved_state).at) end)
		local at = worked and saved_position or 0
		node.setAttribute("aria-label", around.resource.name)
		video.controls, video.preload = true, "metadata"
		video.src = contents.address(browser, around.viewed_part, type_)
		if at > 0 then video.currentTime = at end
		video.listen.loadedmetadata(function() noted:record_change("size") end)
		video.listen.play(function() noted:record_change("playing") end)
		video.listen.pause(function()
			noted:record_change("playing")
			around.on_state_changed()
		end)
		video.listen.volumechange(function() noted:record_change("playing") end)
		video.listen.error(function()
			local why = video.error
			trouble = why and why.code == NETWORK and "The connection was lost while playing." or "This browser can't play this file. “Download” saves it on this device."
			noted:record_change("says")
		end)
		local function toggle()
			-- A browser can refuse to play before the user has done something in the page. Then its controls are there to begin.
			if video.paused then video.play()["then"](function() end, function() end) else video.pause() end
		end
		local function action(id, run)
			--: is(id, String); is(run, Function({}, {}))
			--: returns(invoking.Action)
			return { id = id, required_parameters = {}, run = function(_, context)
				run()
				context.finish()
			end }
		end
		local actions = { action("play_pause", toggle), action("mute", function() video.muted = not video.muted end) } --: is(actions, List(invoking.Action))
		local is_sound = type_:find("^audio/") ~= nil
		-- place: where the player is. figure: the spectrogram, once it's there. address: of its picture, which is this view's to revoke.
		local place, figure, address, is_closed = nil, nil, nil, false
		--: is(place, Optional(browsers.HTMLElement)); is(figure, Optional(browsers.HTMLElement)); is(address, Optional(String))
		local document = put_there(function(there)
			place = there
			there.replaceChildren(node)
			if figure then there.append(figure) end
		end)
		local function labeled(name, texts)
			--: is(name, String); is(texts, List(Label))
			--: returns(browsers.HTMLElement)
			local list = browser.document.createElement("ol")
			list.setAttribute("aria-label", name)
			list.style.cssText = "list-style:none;margin:0;padding:0;"
			for _, one in ipairs(texts) do
				local item = browser.document.createElement("li")
				item.textContent = one.text
				item.style.cssText = LABEL .. one.at
				list.append(item)
			end
			return list
		end
		local function show(look, picture)
			--: is(look, spectrograms.SpectrogramInfo); is(picture, String)
			--: returns()
			local new, image, line = browser.document.createElement("figure"), browser.document.createElement("img"), browser.document.createElement("div")
			local name = ("Spectrogram of %s: frequencies up to %s over %s"):format(around.resource.name, scales.format_frequency(look.samples_per_second / 2), scales.format_time(look.duration_seconds, false))
			new.style.cssText = ("position:relative;inline-size:min(100%%,%dpx);block-size:%dpx;margin-block-start:8px;overflow:hidden;cursor:pointer;"):format(PICTURE_WIDE, PICTURE_HIGH)
			image.setAttribute("alt", name)
			image.setAttribute("src", picture)
			image.style.cssText = "display:block;inline-size:100%;block-size:100%;"
			line.style.cssText = "position:absolute;inset-block:0;inline-size:1px;background:#fff;box-shadow:0 0 0 1px rgb(0 0 0 / 60%);pointer-events:none;left:0;"
			line.setAttribute("aria-hidden", "true")
			local function place_at(hz)
				--: is(hz, Number)
				--: returns(Number)
				return (1 - scales.height_from_frequency(look.frequency_scale, look.samples_per_second, hz)) * PICTURE_HIGH
			end
			local low, high = scales.frequency_from_height(look.frequency_scale, look.samples_per_second, 0), look.samples_per_second / 2
			local hertz, times = {}, {} --: is(hertz, List(Label)); is(times, List(Label))
			local values = look.frequency_scale == "linear" and scales.list_multiples(scales.FREQUENCY_STEPS_HZ, low, high, APART_HZ * high / PICTURE_HIGH) or scales.list_round_numbers(low, high, place_at, APART_HZ)
			table.sort(values)
			for i = #values, 1, -1 do
				local y = place_at(values[i] or 0)
				-- The highest ones leave the top to the times.
				if y >= 30 and y <= PICTURE_HIGH - 6 then hertz[#hertz + 1] = { text = scales.format_frequency(values[i] or 0), at = ("left:4px;top:%dpx;transform:translateY(-50%%);"):format(math.floor(y + 0.5)) } end
			end
			local a_pixel = look.duration_seconds / PICTURE_WIDE
			for _, time in ipairs(scales.list_multiples(scales.TIME_STEPS_SECONDS, 0, look.duration_seconds, APART_TIME * a_pixel)) do
				if time / look.duration_seconds < 0.93 then times[#times + 1] = { text = scales.format_time(time, APART_TIME * a_pixel <= 0.5), at = ("left:calc(%s + 3px);top:10px;"):format(percent(time / look.duration_seconds)) } end
			end
			new.append(image)
			new.append(labeled("Frequencies", hertz))
			new.append(labeled("Times", times))
			new.append(line)
			local function follow()
				line.style.setProperty("left", percent(math.max(0, math.min(1, video.currentTime / look.duration_seconds))))
			end
			video.listen.timeupdate(follow)
			follow()
			new.listen.click(function(e)
				local box = new.getBoundingClientRect()
				if box.width <= 0 then return end
				video.currentTime = math.max(0, math.min(1, (e.clientX - box.left) / box.width)) * look.duration_seconds
				follow()
			end)
			figure = new
			noted:record_change("size")
			if place then place.append(new) end
		end
		-- Asks the computer until it answers, as it may be measuring: told(value), or nothing if there is none.
		local function patiently(call, told)
			--: is(call, Function({ results.ResultCallback(T) }, { results.Operation })); is(told, Function({ T }, {}))
			--: returns()
			local function go()
				if is_closed then return end
				call(function(result)
					if is_closed then return end
					if result.discriminator == "done" then return told(result.value) end
					if result.discriminator == "not now" then
						browser.setTimeout(go, result.retry_after_ms or AGAIN_MS)
					else
						-- A file without sound, or one the computer can't read: no spectrogram.
					end
				end)
			end
			go()
		end
		if is_sound then
			from.spectrograms(function(there)
				local file = from.file_of(around.viewed_part)
				patiently(function(hear) return there.read_info(file, hear) end, function(look)
					--: is(look, spectrograms.SpectrogramInfo)
					patiently(function(hear) return there.read_image(file, hear) end, function(content)
						--: is(content, String)
						local made = browser.URL.createObjectURL(browser.Blob.new({ from.bytes.bytes_of(content) }, { type = "image/jpeg" }))
						address = made
						show(look, made)
					end)
				end)
			end)
		end
		local function size()
			--: returns(Number, Number)
			noted:record_read("size")
			if video.videoWidth > 0 and video.videoHeight > 0 then return video.videoWidth, video.videoHeight end
			if figure then return PICTURE_WIDE, SOUND_HIGH + PICTURE_HIGH + 8 end
			if is_sound or video.readyState > 0 then return SOUND_WIDE, SOUND_HIGH end
			return WIDE, HIGH
		end
		told({ page = function()
			local name = around.resource.name
			return { title = name, style_sheet = around.get_theme("unknown", around.resource).unknown, header_elements = {}, main_element = { discriminator = "document", key = "film", document_name = "film", accessible_name = name } }
		end, documents = function() return document end, size = function(w, h)
			local wide, high = size()
			local by = math.min(1, (w or wide) / wide, (h or high) / high)
			return wide * by, high * by
		end, shape = function()
			local wide, high = size()
			return video.videoWidth > 0 and wide / high or nil
		end, get_status_message = function()
			noted:record_read("says")
			return trouble
		end, actions = function() return actions end, label = function(id)
			noted:record_read("playing")
			if id == "play_pause" then return video.paused and "Play" or "Pause" end
			return id == "mute" and video.muted and "Unmute" or nil
		end, serialize_state = function()
			local now = video.ended and 0 or video.currentTime --: is(now, Number)
			return { discriminator = "object", fields = { at = now } }
		end, check_for_changes = way.do_nothing, close = function(done)
			is_closed = true
			local made = address
			if made then browser.URL.revokeObjectURL(made) end
			video.pause()
			-- Ends the connection.
			node.removeAttribute("src")
			video.load()
			done()
		end })
		if around.saved_state == nil then toggle() end
	end
	local own = { id = "film", supported_type_name = "files.file.File", open = open, create_thumbnail = nil } --: is(own, way.Viewer)
	return own
end

return M
