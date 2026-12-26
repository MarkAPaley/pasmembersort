**What's new in 1.0.11.0**

- New option `--jcf`: after sorting, format each file with the Jedi Code Formatter, so sorting and formatting make one change instead of two. `--jcf-settings=FILE` names the JCF settings file, so all your projects can follow the same one:

  `pasmembersort --sync-impl --in-place --jcf-settings=house-style.jcf *.pas`

- JCF is not included. You need its command-line program, `jcf`, on the `PATH` or named with `--jcf-program=FILE`; its source comes with Lazarus. If `jcf` or the settings file is missing or does not work, the files are still sorted, and a note says why they were not formatted.
- Formatting is checked before anything is written: the result must be the same code in the same order. JCF settings that rewrite code, such as sorting the `uses` clause or adding `begin`/`end`, are therefore not supported.
- A file that JCF cannot format, or takes more than a minute on, is sorted only, with a note.
- Running it again normally changes nothing, even on units where JCF by itself switches between two layouts every time.

Without `--jcf`, sorting works exactly as before. See "Formatting with JCF" in the README for the details.

Check a download with `sha256sum -c pasmembersort-1.0.11.0-SHA256SUMS.txt --ignore-missing`.
