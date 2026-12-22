#!/bin/zsh
# The project's test command. Plain `swift test` with only the Command Line
# Tools builds the tests but silently runs none (see LESSONS.md), so this
# passes the swift-testing framework path and fails when no tests ran.
set -o pipefail
cd "${0:A:h}"
F=/Library/Developer/CommandLineTools/Library/Developer/Frameworks
out=$(swift test -Xswiftc -F -Xswiftc "$F" "$@" 2>&1)
rc=$?
print -r -- "$out"
if ! print -r -- "$out" | grep -qE "Test run with [1-9][0-9]* tests?"; then
  print -u2 "test.sh: FAIL - no tests ran"
  exit 1
fi
exit $rc
