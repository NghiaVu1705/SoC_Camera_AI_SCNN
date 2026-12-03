#!/bin/zsh
# Self-test stand-in for tools/run_engine_smoke.sh: generator-like PASS lines without counts, then the counted TB
# verdict, exit 0.  $1 = output directory.
mkdir -p "$1" && print "ran" > "$1/engine_ran.txt"
print "P10-PROGRAM: PASS"
print "gen_engine_vectors: PASS wrote vec (3460 beats)"
print "ENGINE_SMOKE: PASS checks=12 errors=0"
exit 0
