**What's new in 1.0.7.0**

- `--diff` now handles very large units without running out of memory; a very large change is summarized in one line instead of shown in full.
- A routine keeps its documentation comment when an informational directive (such as `{$NOTE}`) sits above it.
- A note is now shown when `--impl-class-order` is given without `--sync-impl`, where it has no effect.

The version numbering now follows the Microsoft Store's rules (the last part is always 0), so this release follows 1.0.0.6 as 1.0.7.0.

Check a download with `sha256sum -c pasmembersort-1.0.7.0-SHA256SUMS.txt --ignore-missing`.
