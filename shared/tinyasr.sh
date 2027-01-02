#!/bin/bash
# Downloads TinyASR, the speech recognition that runs on the user's own computer, into shared/tinyasr:
# pinned, and without the 2 GB of models in its repository. Both apps build it.
set -euo pipefail
cd "$(dirname "$0")"
commit=388ffb2eb7d3ba39d9c6b39272f2d6a47b1dc454
if [ "$(cat tinyasr/.commit 2>/dev/null)" = $commit ]; then exit; fi
rm -rf tinyasr
git init -q tinyasr
cd tinyasr
git remote add origin https://github.com/dkaraush/tinyasr
# Not as arguments: Git Bash on Windows would turn /src into C:/Program Files/Git/src.
printf '%s\n' /src /include /Cargo.toml /LICENSE | git sparse-checkout set --no-cone --stdin
git fetch -q --depth 1 --filter=blob:none origin $commit
git checkout -q FETCH_HEAD
echo $commit > .commit
