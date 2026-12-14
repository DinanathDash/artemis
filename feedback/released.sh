#!/bin/zsh
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

# Adds a released build's commit to the list the Worker reads from KV key "released",
# oldest first; refuses one that doesn't descend from the last. Writes only the file.
set -eu
(( $# == 2 )) || { print -u2 "usage: $0 <list file> <released commit>"; exit 2 }
list=$1
sha=$(git rev-parse --verify --quiet "$2^{commit}") || { print -u2 "unknown commit: $2"; exit 1 }
entry=${sha[1,8]}
if [[ -s $list ]]; then
  grep -qx $entry $list && { print "$entry is already listed"; exit 0 }
  last=$(tail -n 1 $list)
  git merge-base --is-ancestor $last $sha ||
    { print -u2 "refused: $entry does not descend from $last, the last listed build"; exit 1 }
fi
print $entry >> $list
