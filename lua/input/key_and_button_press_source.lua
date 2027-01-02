-- The presses and releases of keys and mouse buttons, whichever program has the keyboard. Having one means knowing everything that is typed, passwords
-- included, so only the process that reads the devices and what it draws or plays itself get it (docs/key_sounds.md).
--
-- follow_key_and_button_presses(listener): calls the listener for each press and release from then on, not for the repeats of a held key. Returns a function that ends this; without a listener, nothing is read.

-- linux_input_code: KEY_* and BTN_* of Linux (include/uapi/linux/input-event-codes.h). is_pressed_down: false at the release.
--: KeyOrButtonPress = { linux_input_code = Number, is_pressed_down = Boolean }

local KeyAndButtonPressSource = {} --: is_interface(KeyAndButtonPressSource)
function KeyAndButtonPressSource.follow_key_and_button_presses(key_or_button_press_listener)
	--: is(key_or_button_press_listener, Function({ KeyOrButtonPress }, {}))
	--: returns(Function({}, {}))
end

return { KeyAndButtonPressSource = KeyAndButtonPressSource }
