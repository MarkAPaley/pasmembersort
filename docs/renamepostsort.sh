#!/usr/bin/env bash
# Renames *_sorted.<ext> files over their originals (backing up the originals
# as original_<name> first), echoing every action to the console and to a
# datetime-stamped log file.
#
# Only files whose name WITHOUT its final extension ends in "_sorted" are
# processed, e.g. "Foo_sorted.pas" -> "Foo.pas".  Names such as
# "TAChart_sorted_source.ex-meta" or "Foo_sorted.bak.pas" are skipped.

logfile="$(date +%Y-%m-%d_%H%M%S)_renamepostsort.log"

log() {
    printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" | tee -a -- "$logfile"
}

log "Started in: $(pwd)"

count=0
while IFS= read -r -d '' f; do
    dir="$(dirname -- "$f")"
    base="$(basename -- "$f")"
    ext="${base##*.}"
    stem="${base%.*}"

    # Name-only (without extension) must end in "_sorted"
    [[ "$stem" == *_sorted && "$stem" != "_sorted" ]] || continue

    target="$dir/${stem%_sorted}.$ext"
    original="$dir/original_${stem%_sorted}.$ext"

    if [[ -e "$target" && ! -e "$original" ]]; then
        log "Backing up: $target -> $original"
        if ! mv -- "$target" "$original" 2>>"$logfile"; then
            log "ERROR: backup failed for $target"
        fi
    fi
    log "Renaming: $f -> $target"
    if mv -f -- "$f" "$target" 2>>"$logfile"; then
        ((count++))
    else
        log "ERROR: rename failed for $f"
    fi
done < <(find . -type f -name '*_sorted.*' -print0)

log "Finished: $count file(s) renamed."
