-- Suggests emoji while a shortcode is typed (writing.typed_text_suggester): after ":" and at least two characters of a shortcode.
local binary_search = require("binary_search")
local emoji_shortcode_lists = require("writing.emoji_shortcode_list")
local typed_text_suggesters = require("writing.typed_text_suggester")

local M = {}

local MIN_TYPED_EMOJI_SHORTCODE_BYTE_COUNT = 2

local function list_emoji_shortcode_suggestions(emoji_shortcode_list, typed_shortcode_start)
	--: is(emoji_shortcode_list, emoji_shortcode_lists.EmojiShortcodeList); is(typed_shortcode_start, String)
	--: returns(List(typed_text_suggesters.TypedTextSuggestion))
	local suggestions = {} --: is(suggestions, List(typed_text_suggesters.TypedTextSuggestion))
	local replaced_byte_count = #typed_shortcode_start + 1
	typed_shortcode_start = typed_shortcode_start:lower()
	local sorted_emoji_shortcodes = emoji_shortcode_list.sorted_emoji_shortcodes
	local low = binary_search.find_index_of_first_text_not_less_than(sorted_emoji_shortcodes, typed_shortcode_start)
	-- One suggestion for each emoji, by the first of its shortcodes that fits. Skin tones only once they're asked for, as each would be there six times.
	local includes_skin_tone_shortcodes, is_emoji_suggested = typed_shortcode_start:find("_t") ~= nil, {} --: is(is_emoji_suggested, Set(String))
	local emoji_shortcode = sorted_emoji_shortcodes[low]
	while emoji_shortcode and emoji_shortcode:sub(1, #typed_shortcode_start) == typed_shortcode_start do
		local emoji = emoji_shortcode_list.emoji_by_shortcode[emoji_shortcode]
		if emoji and not is_emoji_suggested[emoji] and (includes_skin_tone_shortcodes or not emoji_shortcode:find("_tone%d")) then
			is_emoji_suggested[emoji] = true
			suggestions[#suggestions + 1] = { suggestion_label = ":" .. emoji_shortcode .. ": " .. emoji, typed_text_replacement = { replaced_byte_count_before_caret = replaced_byte_count, replacement_for_typed_text = emoji } }
		end
		low = low + 1
		emoji_shortcode = sorted_emoji_shortcodes[low]
	end
	return suggestions
end

function M.create_emoji_shortcode_suggester(dependencies)
	--: is(dependencies, emoji_shortcode_lists.EmojiShortcodeListDependency)
	--: returns(typed_text_suggesters.TypedTextSuggester)
	return {
		propose_typed_text_suggestions = function(line_text_before_caret)
			local text_before_colon, typed_shortcode_start = line_text_before_caret:match("^(.*):([%w_+%-]*)$")
			if not text_before_colon or not typed_shortcode_start or #typed_shortcode_start < MIN_TYPED_EMOJI_SHORTCODE_BYTE_COUNT or not emoji_shortcode_lists.can_emoji_shortcode_follow_text(text_before_colon) then return {}, nil end
			return list_emoji_shortcode_suggestions(dependencies.load_emoji_shortcode_list(), typed_shortcode_start), nil
		end,
	}
end

return M
