#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
#
# Behaviour diff between a git revision (default HEAD) and the working tree:
#
#   tests/compare.sh [<rev>]
#
# Exit 0 and "no behaviour change" when every scenario of tests/run.sh
# produces the same output for both.
set -eu

TESTS="$(cd "$(dirname "$0")" && pwd)"
FEED="$(cd "$TESTS/.." && pwd)"
REV="${1:-HEAD}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/custos-compare.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT INT TERM

mkdir -p "$WORK/base"
git -C "$FEED" archive "$REV" custos | tar -x -C "$WORK/base"

"$TESTS/run.sh" "$WORK/base" "$WORK/out-base"
"$TESTS/run.sh" "$FEED" "$WORK/out-new"

if diff -ru "$WORK/out-base" "$WORK/out-new"; then
	echo "==> no behaviour change against $REV"
else
	echo "==> BEHAVIOUR CHANGED against $REV (diff above)" >&2
	exit 1
fi
