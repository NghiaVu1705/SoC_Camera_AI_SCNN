#!/bin/zsh
# Self-test stand-in: prints a FAIL verdict but exits 0.
mkdir -p "$1" && print "ran" > "$1/engine_ran.txt"
print "ENGINE_SMOKE: FAIL checks=12 errors=3"
exit 0
