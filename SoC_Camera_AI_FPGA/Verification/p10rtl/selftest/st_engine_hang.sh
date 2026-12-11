#!/bin/zsh
# Self-test stand-in: never finishes (the runner must time it out and kill the process group).
mkdir -p "$1" && print "ran" > "$1/engine_ran.txt"
sleep 600
