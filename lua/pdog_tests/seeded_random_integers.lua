-- random_from(seed) -> as math.random(most), always the same numbers for the same seed.
return function(seed)
	--: is(seed, Number)
	--: returns(Function({ Number }, { Number }))
	local state = seed % 2147483646 + 1
	return function(most)
		--: is(most, Number)
		state = state * 48271 % 2147483647
		return state % most + 1
	end
end
