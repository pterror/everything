-- count_random_program_outcome(outside, outcome, seed, source) -> 1 or 0 for whether the checker accepted the program, and 1 or 0 for whether that is a failure,
-- which it prints: a program that is broken, or that was accepted and crashed. outcome: of tests/runner.lua
return function(outside, outcome, seed, source)
	local accepted, failed = #outcome.errors == 0 and 1 or 0, 0
	if outcome.broken or accepted == 1 and outcome.crash then
		failed = 1
		outside.print(("seed %d: %s\n%s"):format(seed, outcome.broken or outcome.crash, source))
	end
	return accepted, failed
end
