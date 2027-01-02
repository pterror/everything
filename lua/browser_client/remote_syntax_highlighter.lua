-- The syntax highlighter of a web page: the computer highlights the text.
--
--   remote_syntax_highlighter(request_text_colors) -> a SyntaxHighlighter of writing.syntax_highlighter
--
-- Each request for highlights sends the whole text, so long texts aren't highlighted, and apply_edits has nothing to keep.
--: local colorers = require("writing.syntax_highlighter")
--: local in_page = require("browser_client.javascript_modules")

-- The longest text that page/colored.js draws colors for, 2^18 UTF-16 code units, is at most this many bytes of UTF-8.
local LONGEST_TEXT_BYTES = 3 * 262144

return function(request_text_colors)
	--: is(request_text_colors, in_page.Color)
	--: returns(colorers.SyntaxHighlighter)
	local highlighter = { open_session = function(language_name, read_text, surrounding_language_name)
		--: is(language_name, String); is(read_text, Function({ Number }, { Optional(String) })); is(surrounding_language_name, Optional(String))
		--: returns(Optional(colorers.HighlightingSession))
		local latest_request_number = 0
		local cancel_running_request = function() end
		local function cancel_latest_request()
			latest_request_number = latest_request_number + 1
			cancel_running_request()
			cancel_running_request = function() end
		end
		local session = {
			apply_edits = function() end,
			request_highlights = function(start_byte, end_byte, on_highlights)
				--: is(start_byte, Number); is(end_byte, Number); is(on_highlights, colorers.HighlightCallback)
				cancel_latest_request()
				local text = read_text(LONGEST_TEXT_BYTES)
				if not text then return end
				local this_request_number = latest_request_number
				local operation = request_text_colors({ language = language_name, host_language = surrounding_language_name, text = text }, function(result)
					if this_request_number ~= latest_request_number or result.discriminator ~= "done" then return end
					local highlight_names, token_ranges = result.value.names, result.value.token_ranges
					local highlighted_ranges = {} --: is(highlighted_ranges, List(colorers.HighlightedRange))
					for i = 1, #token_ranges - 2, 3 do
						local range_start_byte, range_end_byte = token_ranges[i] or 0, token_ranges[i + 1] or 0
						if range_start_byte < end_byte and range_end_byte > start_byte then
							highlighted_ranges[#highlighted_ranges + 1] = { start_byte = range_start_byte, end_byte = range_end_byte, highlight_name = highlight_names[token_ranges[i + 2] or 0] or "" }
						end
					end
					on_highlights(highlighted_ranges, false)
				end)
				cancel_running_request = function() operation.cancel() end
			end,
			close = cancel_latest_request,
		} --: is(session, colorers.HighlightingSession)
		return session
	end } --: is(highlighter, colorers.SyntaxHighlighter)
	return highlighter
end
