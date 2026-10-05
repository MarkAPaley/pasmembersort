# Real-world test: sorting and rebuilding FPC and Lazarus

[Back to README](../README.md)

## Summary

pasmembersort was run over an entire fpcupdeluxe installation: the Free
Pascal 3.2.2 and Lazarus 4.6 source trees, plus the bundled examples and
the online-package-manager packages in the Lazarus configuration folder.
The sorted files then replaced the originals, FPC was test-built from its
sorted sources for both Linux and 64-bit Windows, and the Lazarus IDE was
clean-rebuilt from its sorted sources. Finally, a Windows cross-compiler
built from the sorted FPC sources compiled pasmembersort's own Windows
executable.

**Reproduced.** The whole procedure has been run three times, each
starting over from a fresh copy of the unsorted installation: twice on
2026-10-03 and once on 2026-10-04. All three runs produced exactly the
same sort summary (every figure in the table below). The logs linked
below are from the latest run.

**A bug this test found.** The first two runs built FPC for Linux only.
Installing a Windows cross-compiler afterwards then failed to compile
`varutils.pp`, a Windows-only unit: pasmembersort 1.0.0.3 and earlier
ended an `external` routine declaration at the `;` after its `external`
clause, so a trailing directive (`external oleaut; overload;`) was left
behind and glued onto the next routine. Every token was still present,
which is why the safety net could not notice. Version 1.0.0.4 fixed it,
and the build step now also compiles FPC for Windows, which is how this
bug would have been caught in the first place: with 1.0.0.3 the
Windows build fails, and with 1.0.0.4 it succeeds. Across the whole FPC
3.2.2 tree, the fix changed the sorted output of only that unit (and,
harmlessly, one other).

| Measure                        | Result                         |
| ------------------------------ | ------------------------------ |
| Files processed                | 20,398 (`.pas`, `.pp`, `.inc`) |
| Types sorted                   | 50,110                         |
| Types left as written          | 5,069 (by design, see below)   |
| Implementation runs sorted     | 13,121                         |
| Routines gathered (`--sync-impl`) | 3,522                       |
| Files failed                   | 0                              |
| Sort run time                  | 5 min 49 s                     |
| FPC test builds (Linux + win64) and IDE rebuild | Succeeded, 0 errors (4 min 50 s) |
| Windows cross-compiler from sorted FPC | Built and installed; it compiled pasmembersort for win64 |

**Left as written by design.** The 5,069 unchanged types are not
failures. They contain constructs pasmembersort does not reorder with
confidence (see "What is intentionally left unchanged" in the README), so
it left them byte-for-byte as written and said so in the log.

**What this shows, and what it doesn't.** Every file passed the token
and stability checks, FPC compiled from its sorted sources, and the IDE
compiled from its sorted sources, then started and reported its sorted
revision. Note the scope of the FPC part: the Linux and Windows builds
are *test builds*, compiled in the source tree and then cleaned away, not
installed. The IDE was compiled by the compiler and RTL units fpcupdeluxe
had already installed, so the rebuilt IDE runs on the original, unsorted
RTL. (The Windows cross-compiler of step 8, by contrast, is installed,
and is built from the sorted sources.) A
successful build does not by itself prove runtime behavior is identical
in every case -- for example, published properties are now streamed to
`.lfm` files in sorted order (see "What sorting does change" in the
README).

## Environment

- OS: x86_64 Linux, Lazarus built with the gtk2 widgetset
- FPC 3.2.2 and Lazarus 4.6 ("Stable"), installed with fpcupdeluxe 2.4.0l
- pasmembersort 1.0.0.4, default `--threads=4`; builds with `make -j12`
  and `lazbuild --max-process-count=12` (`buildme.sh` uses the CPU count)
- Install folder: `/home/mark/fpcupdeluxe` (fpcupdeluxe's own tree is
  in its `fpcupdeluxe/` subfolder)
- Timeline of the logged run, 2026-10-04 (EDT): sort 13:06-13:12,
  renaming 13:14-13:17, build 13:18-13:23

## Procedure

1. **Install FPC and Lazarus.** In fpcupdeluxe, install the *Stable*
   FPC and Lazarus builds.

   <img src="./01-fpcupdeluxe_install.png" alt="fpcupdeluxe after installing the Stable FPC and Lazarus builds" data-align="center">

2. **Configure the IDE rebuild.** In the Lazarus IDE, open
   **Tools > Configure "Build Lazarus"**, set *Profile to build* to
   **Clean Up + Build all**, uncheck **Update revision.inc**, and click
   **Save Settings**. `buildme.sh` (step 5) writes
   `ide/revision.inc` itself, appending "(sorted by pasmembersort
   1.0.0.4)" to the revision; unchecking the box stops the IDE build from
   regenerating that file, so the marker survives into the About dialog.
   The script warns if the marker was lost. The marker also flags that
   line numbers in this IDE's stack traces won't match upstream sources.

   <img src="./02-Revisions_checkbox.png" alt="Configure Build Lazarus dialog with Update revision.inc unchecked" data-align="center">

   Before sorting, **Help > About Lazarus** shows the stock revision
   (circled):

   | Before sorting | After sorting (step 6) |
   | :---: | :---: |
   | <img src="./03-lazarus-presort.png" alt="About Lazarus before sorting: Revision lazarus_4_6" width="380"> | <img src="./04-lazarus-sorted.png" alt="About Lazarus after sorting: Revision lazarus_4_6 (sorted by pasmembersort 1.0.0.4)" width="380"> |

3. **Sort.** In a terminal, change to the fpcupdeluxe installation
   folder (here `/home/mark/fpcupdeluxe`; for your own test, use
   wherever your FPC and Lazarus sources live -- an fpcupdeluxe install
   folder, or the source folders of a conventional installation) and run:

   ```bash
   pasmembersort -r --sync-impl "*.pas" "*.pp" "*.inc" 2>&1 \
     | tee "$(date +%Y-%m-%d_%H%M%S)_pasmembersort.log"
   ```

   The log file name starts with the date and time you start the run,
   so successive logs sort in order in a folder listing.

   The run ends with:

   ```
   Done: 20398 file(s), 50110 type(s) sorted, 5069 left unchanged, 13121 implementation run(s) sorted, 3522 routine(s) gathered, 0 failed.
   ```

   Full output: [sort log](./2026-10-04_130644_pasmembersort.log)

4. **Swap in the sorted files.** Rename each original with an
   `original_` prefix, and drop the `_sorted` suffix from each sorted
   file so it takes the original's place. An existing `original_` backup is
   never overwritten, and only names that end in `_sorted` before the
   extension are touched:

   ```bash
   bash ./renamepostsort.sh
   ```

   ```
   2026-10-04 13:17:16 Finished: 20398 file(s) renamed.
   ```

   [renamepostsort.sh](./renamepostsort.sh) ·
   [rename log](./2026-10-04_131427_renamepostsort.log)

5. **Build.** `buildme.sh` runs, in order: `make clean` and
   `make all` in the FPC source tree (the test build -- nothing is
   installed, so your installed FPC is never changed); test-builds FPC
   again for 64-bit Windows (`make all OS_TARGET=win64`), which compiles
   the Windows-only code a Linux build skips, using FPC's own
   cross-assembler and linker, so no extra tools are needed; sets the
   About-box revision marker; runs `make clean` in the FPC tree again, so
   the IDE build cannot mix the freshly built RTL units (Linux and
   Windows) with the installed
   ones (a "checksum changed" failure); then rebuilds the IDE with
   `lazbuild --build-ide= --build-mode="Clean Up + Build all"`. Paths and
   options are found automatically, for fpcupdeluxe and conventional
   installations alike: run `bash ./buildme.sh --check` from the same
   folder first to see what it found, without building anything. Any
   setting can be overridden on the command line (see
   `bash ./buildme.sh --help`). Run it as yourself, never with `sudo`:
   files created as root would break later builds.

   ```bash
   bash ./buildme.sh
   ```

   [buildme.sh](./buildme.sh) ·
   [build log](./2026-10-04_131812_build.log) -- all three builds completed
   with no `Error:` or `Fatal:` messages (the warnings and notes in it
   are FPC's and Lazarus's own, as in an unsorted build).

6. **Check the result.** Start the rebuilt IDE and open
   **Help > About Lazarus**. The revision now reads
   *lazarus_4_6 (sorted by pasmembersort 1.0.0.4)*, with the new build
   date, 2026-10-04 13:22 (see the "After sorting" image in step 2).

7. **Clean up, by hand.** Once satisfied with the results, I deleted the
   `original_` backup files manually. No script is provided for this on
   purpose: a tool that mass-deletes files on someone else's drive is a
   risk not worth shipping. To review what would be removed first, run
   this from the same folder you ran the sort and rename steps in. It
   only *lists* the files:

   ```bash
   find . -type f -name 'original_*' | less
   ```

   Check the list before deleting anything: a source tree can contain
   upstream files whose names genuinely start with `original_`, and those
   must stay.

8. **Optional: build a Windows program with it.** The test builds above
   prove the sorted FPC sources compile for Windows; this step puts that
   to work. In fpcupdeluxe's **Cross** tab, select CPU `x86_64` and OS
   `windows`, and click **Install compiler**. fpcupdeluxe compiles the
   cross-compiler, the Windows RTL and packages, and the Windows LCL --
   all from the sorted sources:

   <img src="./05-fpcupdeluxe-cross.png" alt="fpcupdeluxe Cross tab: x86_64/windows cross-compiler installed successfully" data-align="center">

   Then build any project in a Windows build mode. Here, pasmembersort
   itself was built for win64 by the cross-compiler made from the FPC
   sources it had just sorted:

   <img src="./06-lazarus-win64-build.png" alt="Lazarus Messages: pasmembersort compiled and linked for win64" data-align="center">

   This installs into your FPC, unlike the test builds; fpcupdeluxe's
   **Remove compiler** button takes it out again.
