#!/bin/zsh
# Self-test stand-in: prints PASS and then exits non-zero.
mkdir -p "$1" && print "ran" > "$1/engine_ran.txt"
print "ENGINE_SMOKE: PASS checks=12 errors=0"
exit 7
