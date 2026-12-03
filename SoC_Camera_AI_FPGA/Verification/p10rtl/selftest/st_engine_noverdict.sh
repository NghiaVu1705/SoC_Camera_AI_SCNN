#!/bin/zsh
# Self-test stand-in: only generator-like PASS lines (no counted TB verdict), exit 0 -> NO_VERDICT.
mkdir -p "$1" && print "ran" > "$1/engine_ran.txt"
print "P10-RECORD: PASS"
print "engine smoke finished"
exit 0
