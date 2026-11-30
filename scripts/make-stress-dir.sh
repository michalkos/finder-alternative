#!/bin/sh
# Fills a folder with COUNT items (default 50000) for performance testing: empty files with varied
# extensions (so Kind sorting matters) plus one folder per 50 items.
#
#   scripts/make-stress-dir.sh /private/tmp/finderalt-stress [COUNT]
#
# The target must not exist yet (the script never deletes or overwrites anything).
set -eu

target=${1:?usage: make-stress-dir.sh TARGET_DIR [COUNT]}
count=${2:-50000}

if [ -e "$target" ]; then
    echo "error: $target already exists" >&2
    exit 1
fi
mkdir -p "$target"
cd "$target"

# awk writes the names NUL-separated; xargs batches them into few `touch`/`mkdir` processes.
awk -v n="$count" 'BEGIN {
    split("txt md pdf png jpg jpeg gif heic mov mp4 mp3 wav zip tar gz json xml html css js ts swift py c h rtf csv log plist dmg pages", ext, " ")
    e = length(ext)
    for (i = 1; i <= n; i++) {
        if (i % 50 == 0) printf "folder %d%c", i, 0 > ".folders"
        else printf "file %d.%s%c", i, ext[(i * 7) % e + 1], 0 > ".files"
    }
}'
xargs -0 touch < .files
xargs -0 mkdir < .folders
rm .files .folders
echo "created $count items in $target"
