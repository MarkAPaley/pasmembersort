# pasmembersort

![Logo](./docs/Sort_01_64.png)

A standalone, multi-threaded, Unicode-correct Lazarus/FreePascal console
tool that alphabetizes the fields, properties, and methods inside
`class`/`record`/`object` type declarations in Object Pascal `.pas`
files, and the routine bodies in the implementation section -- similar
in spirit to the "Sort and Rearrange" feature in MMX Code Explorer for
Delphi, including (optionally) MMX's "Method Implementation Order
Rearranging" (Ctrl+Alt+I), done purely alphabetically. No drag-and-drop
rearranging, no IDE integration.

[MMX Code Explorer's "Sort and Rearrange"](https://www.mmx-delphi.de/articles/sort-and-rearrange/)
is part of an add-in for the Delphi IDE, so it isn't available to Lazarus
and Free Pascal users. pasmembersort brings its alphabetical cleanup to
them -- and, as a standalone command-line tool, not only to Lazarus: it
works just as well alongside VS Code or any other editor, and from
scripts and batch files that sort a whole source tree in one go (see
[Using it from your editor or an AI agent](#using-it-from-your-editor-or-an-ai-agent)).

pasmembersort is written and tested for Free Pascal (`{$mode objfpc}`
and `{$mode delphi}` sources compiled by FPC). It is not tested against
the Delphi compiler, and Delphi-only syntax -- attributes, inline
variables, multi-line string literals -- may leave types or whole
implementation sections unsorted. Delphi users already have MMX.

By default the original file is never modified. Each input file is read,
sorted, and written to a new file with a suffix inserted before the
extension (`uWidget.pas` -> `uWidget_sorted.pas` by default). To sort a
file where it is -- from an editor, say -- ask for it explicitly with
`--in-place` (see [Sorting in place](#sorting-in-place)). Re-running the tool
on the same input overwrites that same `_sorted` file again rather than
piling up numbered copies (`uWidget_sorted_sorted.pas`, etc.) -- these
outputs are expendable and regenerable, not something to keep
incrementally-numbered history of. (Because of this rule, an input whose
name already ends with the suffix is treated as a previous output and
overwritten in place -- so avoid choosing a `--suffix` that real unit
names end with.)

The guiding principle throughout: **when there is any doubt about where
something belongs, leave it exactly where it is and say so in the run
summary.** Nothing is ever guessed at.

**Tested at scale.** pasmembersort was run over a complete fpcupdeluxe
install of Free Pascal 3.2.2 and Lazarus 4.6: 20,398 files, 50,110 types
sorted (5,069 left as written by design, per the rule above), 0 failures.
FPC then compiled from its sorted sources for Linux and Windows, the
Lazarus IDE was rebuilt from its sorted sources and started normally, and
a Windows cross-compiler built from the sorted FPC compiled
pasmembersort's own Windows executable. Three runs, each from a fresh
install, gave identical results. See [Real-world test](#real-world-test) below, or the
[full procedure, scripts and logs](docs/real-world-test.md).

pasmembersort is free software, released under the GNU General Public
License, version 2 or (at your option) any later version -- see
[License](#license).

[[_TOC_]]

---

## Downloads

### Microsoft Store (Windows 10/11)

<a href="https://apps.microsoft.com/detail/9nv5p3q43rdx">
  <img src="https://get.microsoft.com/images/en-us%20dark.svg" width="200" alt="Get it from Microsoft" />
</a>

pasmembersort is available from the
[Microsoft Store](https://apps.microsoft.com/detail/9nv5p3q43rdx). It is
the same console program as the zip below, installed and kept up to date
by the Store. After installing, run `pasmembersort` from any command
prompt, PowerShell or Windows Terminal window: the package registers it
as a command, so there is no `PATH` to set up. Requires Windows 10
version 1809 or newer, x86-64.

### Direct downloads

The current release, **1.0.11.0**, is in the [`releases/`](releases/)
folder:

| File                                           | For                                      |
| ---------------------------------------------- | ---------------------------------------- |
| `pasmembersort-1.0.11.0-setup-win64.exe`       | Windows x86-64, installer                |
| `pasmembersort-1.0.11.0-win64.zip`             | Windows x86-64, just the program         |
| `pasmembersort-1.0.11.0-x86_64.AppImage`       | Linux x86-64                             |
| `pasmembersort-1.0.11.0-x86_64.AppImage.zsync` | Update data for the AppImage (see below) |
| `pasmembersort-1.0.11.0-SHA256SUMS.txt`        | SHA-256 checksums of the downloads       |

**Windows:** run the installer. It puts `pasmembersort.exe` in its own
folder and adds that folder to your `PATH`, so `pasmembersort` works
from any new command prompt, PowerShell or Windows Terminal window. It
installs just for you, without administrator rights, unless you choose
to install it for all users. Uninstall it like any other program, from
Settings > Apps; that takes it off the `PATH` again.

Or take the zip: `pasmembersort.exe` is a single self-contained console
program, with no DLLs and nothing to configure. Unzip it anywhere
(ideally a folder on your `PATH`) and run it from a command prompt.

**Linux:** the AppImage is the whole program in one file. Make it
executable and, to run it as plain `pasmembersort`, put it on your
`PATH` under that name:

```
chmod +x pasmembersort-1.0.11.0-x86_64.AppImage
mv pasmembersort-1.0.11.0-x86_64.AppImage ~/.local/bin/pasmembersort
```

It has been run on Arch, Fedora, Manjaro, openSUSE Leap and Zorin OS
(Ubuntu 22.04 based). It needs glibc 2.34 or newer (Ubuntu 22.04+,
Debian 12+, Fedora 35+, RHEL 9+); on older systems, build from source
(see below) -- it takes a minute or two and needs only FPC.

**Updating the AppImage:** the AppImage carries its own update
information, so an AppImage updater (`appimageupdatetool`,
AppImageLauncher, Gear Lever, ...) can bring it up to the latest
release in place. Using the `.zsync` file, it downloads only the parts
that changed. You never need to download the `.zsync` file yourself.

**Checking a download:** the checksum file lets you confirm a file
arrived intact and is the one released here. On Linux, in the folder
holding the downloads:

```
sha256sum -c pasmembersort-1.0.11.0-SHA256SUMS.txt --ignore-missing
```

On Windows, `certutil -hashfile pasmembersort-1.0.11.0-win64.zip SHA256`
prints the checksum to compare with the one in the file.

## Building

Open `pasmembersort.lpi` in Lazarus. It has two build modes, and both
write to the `releases/` folder. Their file names differ only by
extension, so building both never overwrites one with the other:

| Build mode | Target           | Output                       |
| ---------- | ---------------- | ---------------------------- |
| `Linux`    | Linux (host CPU) | `releases/pasmembersort`     |
| `Windows`  | Windows x86-64   | `releases/pasmembersort.exe` |

Intermediate `.o`/`.ppu` files go to `lib/<cpu>-<os>/`, kept separate
per target. To build both at once, use Run -> Compile Many Modes and
tick both. Building the Windows mode on Linux needs the Win64
cross-compiler units installed (on Debian/Ubuntu:
`fp-units-win-rtl-3.2.2`; fpcupdeluxe installs them as the
x86_64/win64 cross-compiler).

From the command line:

```
lazbuild --build-mode=Linux pasmembersort.lpi
lazbuild --build-mode=Windows pasmembersort.lpi
```

or, without Lazarus, for the current platform:

```
fpc -Mobjfpc -O2 -Sh pasmembersort.lpr -FEreleases -FUlib
```

Requires FPC 3.2+. No external packages or LCL are required -- it's a
plain console application built only on the RTL/FCL (`Classes`,
`SysUtils`, `Math`, `fileinfo`).

## Version number

The version is set in one place: Lazarus's **Project -> Project Options
-> Version Info**. It is compiled into the executable's resources (so
it also shows in Windows Explorer's file properties, together with the
copyright line) and read back at run time for `--version` and the
`--help` header. A build made without the Lazarus-generated `.res`
(e.g. the plain `fpc` command above with no `.res` present) reports
`unknown`.

Release numbers end in `.0` and raise the third part (1.0.7.0, 1.0.8.0,
...): the Microsoft Store requires the fourth part to be 0 and each
submission to be higher than the last. **Automatically increment build
number** is therefore off, so the Linux and Windows modes always carry
the same number; set it by hand before building a release, or let
`bundleme.sh` set it (below).

## Making a release

`bundleme.sh` builds, packages and publishes a release. Run it from
the folder that holds `src` (this repository) and `AppDir` (the
AppImage's folder tree); it works there wherever it is started from.

```
bash src/bundleme.sh 1.0.11.0                    # build and package
git -C src add -A releases pasmembersort.lpi pasmembersort.res README.md '*.pas' '*.lpr'
git -C src commit -m "Version 1.0.11.0"        # then push
bash src/bundleme.sh --publish 1.0.11.0          # create the GitLab release
```

- **Build and package** (the default): first sorts pasmembersort's own
  sources in place with the installed `pasmembersort` (`PASMEMBERSORT`,
  else the `PATH`, else `~/.local/bin`), so each release is built from
  sorted code, and formats them with JCF, using the settings file in
  `JCF_SETTINGS`; `--nosort` skips both. Then it writes the version into
  `pasmembersort.lpi` (automatic build numbers off), builds the Linux
  and Windows modes with `lazbuild`, and checks that both executables
  report that version. It then makes the AppImage and its `.zsync`, the
  Windows zip, the MSIX for the Microsoft Store and the checksum file,
  and moves all but the MSIX into `releases/`, replacing the previous
  version's files, and puts the new file names and version into this
  README. The version must end in `.0` and be higher than the
  last one sent to the Store. `--nobuild` packages what is already
  built instead.
- **Publish** (`--publish VERSION`, after the commit is pushed): tags
  that commit, creates the GitLab release with its notes, and links the
  files committed in `releases/` -- the AppImage and `.zsync` under the
  version-free names the AppImage's update information points at. It
  then downloads both through those links to check them. The notes come
  from `release-notes-VERSION.md` next to the script if it exists, else
  from the commit message. It needs a GitLab access token with the `api`
  scope, in `GITLAB_TOKEN` or in `token.txt` next to the script (never in
  the repository). The project must not be marked as a CI/CD Catalog
  project, or GitLab refuses the release.
- **`--dry-run`**, with any of the above, runs every check and shows
  what would be done, changing nothing.

It needs `lazbuild` with the Win64 cross-compiler (fpcupdeluxe's is
found by itself; otherwise set `LAZBUILD`), `linuxdeploy` on the `PATH`,
`python3` with Pillow, `zip`, and for `--publish` `curl` and `jq`.
`bash src/bundleme.sh --help` lists the options; the comments at the top
of the script give the details.

## Usage

```
pasmembersort [options] file1.pas [file2.pas ...]
pasmembersort --help | --version | --license

Options:
  --flatten-regions      Ignore {$REGION} grouping inside type bodies;
                         sort each visibility section as one flat list.
  --sync-impl            Also gather each class's scattered method
                         bodies together in the implementation section
                         (see "Implementation section" below).
  --impl-class-order=interface|appearance
                         With --sync-impl: order the class groups by
                         their type declarations (default) or by first
                         appearance in the implementation section.
  --sort-record-fields   Also alphabetize the fields of record/object
                         types (off by default -- see below).
  --suffix=TEXT          Output filename suffix (default: _sorted).
                         Must not be empty -- see --in-place.
  --in-place             Write each result back over its input file
                         (only files that change). Not with --suffix.
  --jcf                  After sorting, format each file with the Jedi Code
                         Formatter (see "Formatting with JCF" below).
  --jcf-settings=FILE    JCF settings file (default: jcfsettings.cfg in the
                         current directory). Turns on --jcf.
  --jcf-program=FILE     The jcf program (default: found on the PATH).
                         Turns on --jcf.
  --threads=N            Max files sorted in parallel (default: 4).
  --dry-run              Report what would change; write nothing.
  --diff                 Like --dry-run, and also print a diff per file
                         (a very large change is summarized instead).
  -r, --recursive        Match wildcard patterns in subdirectories too.
  --version              Print the version number and a short copyright
                         and license notice, and exit.
  --license              Print the full copyright and license notice,
                         and exit.
  --help, -h, -?, /?     Show usage and exit. Running the program with no
                         arguments at all shows the same help.
```

`--version` follows the usual GNU layout:

```
pasmembersort 1.0.7.0
Copyright (C) 2026 Mark A. Paley
License GPLv2+: GNU GPL version 2 or later <https://www.gnu.org/licenses/old-licenses/gpl-2.0.html>.
This is free software: you are free to change and redistribute it.
There is NO WARRANTY, to the extent permitted by law.
```

The exit code is 0 on success (including `--help`, `--version` and
`--license`), and 1 if any file failed or the arguments were invalid (an
unknown option, `--in-place` together with `--suffix`, an empty
`--suffix=`, or no input files left after wildcard expansion).

Every run (anything but `--help` / `--version` / `--license`) opens with
a short header and closes with the finish time, so a saved log -- of a
`--dry-run` over a whole source tree, say -- records exactly how it was
produced:

```
pasmembersort 1.0.0.0 (built 2026-10-02 08:33:56, FPC 3.2.2, x86_64-linux)
Command:   /home/mark/bin/pasmembersort --sync-impl --dry-run -r "*.pas" "*.pp"
Directory: /home/mark/fpc-3.2.2/rtl
Started:   2026-10-02 08:41:07 -04:00

...one result line (and any notes) per file...

Done: 812 file(s), 640 would change, 1913 type(s), ...
Finished:  2026-10-02 08:43:45 -04:00 (0:02:38)
```

The build time comes from the program file itself, so it tells two
builds of the same version number apart. The command line is shown as
the program received it -- after any expansion by the shell -- with
every option; if the shell expanded a pattern into a very long list of
file names, the line stops listing them after about 2,000 characters
and gives the count of the rest instead.

Each file's result line gives only the counts that aren't zero, e.g.
`uWidget.pas: sorted in place (2 types sorted, 1 implementation run
sorted)`; the closing `Done:` line gives every count. In a console
window, a line wider than the window is word-wrapped to fit, its
continuation indented. Redirected to a file or a pipe, every line is
written whole, one line each, so a saved log or a script reading the
output is not affected by the window's size.

Input file arguments may contain the wildcards `*` and `?` (e.g.
`*.pas`, `uWidget?.pas`), which are expanded against the filesystem by
the tool itself -- so behavior is identical whether run from a shell
that expands wildcards itself (most Unix-like shells) or one that
doesn't (e.g. Windows' `cmd.exe`). A wildcard pattern that matches no
files prints a warning and is skipped rather than aborting the whole
run; a plain filename with no wildcard characters is always passed
through as-is. Wildcards are supported in the file-name part only, not
in directory names. An unrecognized `--option` stops the run with a
message rather than being mistaken for a file name.

Recursion is opt-in, as with `grep -r` or `cp -r`: with `-r` /
`--recursive`, a wildcard pattern's file-name part is matched in its
directory *and* every subdirectory below it
(`pasmembersort -r --dry-run "src/*.pas"`). Hidden `.`-directories
(`.git`, ...) and symbolic links to directories are not entered. On
Linux/macOS, **quote** a pattern used with `-r`: unquoted, the shell
expands `src/*.pas` to the files directly in `src/` before
pasmembersort ever sees a wildcard. Plain file names are unaffected by
`-r`.

Files matched by a wildcard whose name already ends with the output
suffix (`uWidget_sorted.pas`) are skipped as previous outputs, with a
note; naming such a file explicitly still processes it. The same file
named twice (e.g. by overlapping patterns) is sorted only once.

Multiple files are sorted concurrently by a pool of `--threads` worker
threads (default 4), each taking the next waiting file as soon as it
finishes one. Results are still printed in input order, each as soon as
its file (and every file before it) is done, and each file's results
are released once printed -- so output appears as the run progresses
and memory stays flat however many files there are.

## Sorting in place

`--in-place` writes the sorted result back over the input file itself,
instead of to a `_sorted` copy:

```
pasmembersort --sync-impl --in-place uWidget.pas
```

- **Only files that change are rewritten.** An already-sorted file is
  left untouched -- same bytes, same timestamp -- so an editor that has
  it open has nothing to reload.
- **The same safety net applies.** The result is verified (see below)
  before anything is written; a file that fails the token check is
  reported as FAILED and left exactly as it was.
- **The original is never left half-written.** The new content is
  written in full to a temporary file beside it
  (`uWidget.pas.pasmembersort-tmp`), which then takes the original's
  place -- on Linux/macOS in one atomic rename that keeps the file's
  permissions; on Windows by renaming the original aside and restoring
  it if the replacement fails. If the write fails (a full disk, say),
  the original is untouched. A symbolic link stays a link: the file it
  points to is updated.
- `--dry-run` and `--diff` still write nothing.
- `--in-place` cannot be combined with `--suffix`, and `--suffix=` with
  no text is refused: overwriting originals is always asked for by name.

There is no undo: commit to version control (or keep a copy) first. And
as with any sorting, rebuild cleanly afterwards (see
[What sorting does change](#what-sorting-does-change)).

## Formatting with JCF

With `--jcf`, each file is also run through the
[Jedi Code Formatter](https://gitlab.com/freepascal.org/lazarus/lazarus/-/tree/main/components/jcf2)
after it is sorted, so sorting and formatting make one change instead of
two. Name the settings file to hold several projects to one standard:

```
pasmembersort --sync-impl --in-place --jcf-settings="$HOME/pascal/house-style.jcf" *.pas
```

JCF is not part of pasmembersort. It needs JCF's *command-line* program,
`jcf`, on the `PATH` or named with `--jcf-program=`. Lazarus comes with
its source: build `components/jcf2/CommandLine/Lazarus/jcf.lpi`. The
settings file is the one the JCF options in Lazarus save. With `--jcf`
alone, `jcfsettings.cfg` in the current directory is used, as `jcf`
itself does. If `jcf` is not found, or the settings file is missing or
does not work, the files are sorted but not formatted: a note at the
start says why, and the `Done:` line repeats that nothing was formatted.

- **Formatting is checked too.** The formatted text must be the same
  tokens in the same order. Only the things JCF normally changes may
  differ: white space and line breaks, the letter case of words outside
  strings and comments, empty comments (dropped), and a `;` before an
  `end` (added). JCF settings that rewrite code -- sorting the `uses`
  clause, adding `begin`/`end`, find and replace -- therefore do not work
  here: a file they change is reported as not formatted.
- **A file that cannot be formatted is still sorted.** JCF does not
  understand all FPC syntax, and it is stopped if it takes over a minute,
  as it can on megabytes of constant data. The file's result line then
  says `not formatted`, a note says why, and the `Done:` line counts such
  files. The exit code stays 0.
- **Running it again changes nothing.** JCF by itself often changes its
  own output when run a second time, and on some units goes back and
  forth between two layouts for ever. pasmembersort repeats sorting and
  formatting until the result settles, or always picks the same one of
  the layouts JCF alternates between. If a file has not settled after 12
  rounds, a note says so.
- Line endings, encoding and byte-order mark stay as they were, whatever
  the JCF settings say. `--dry-run` and `--diff` include the formatting.
- JCF works on a copy in the temporary folder, never on your file.

## Using it from your editor or an AI agent

pasmembersort is a plain command-line program, so it fits wherever you
work: Lazarus, VS Code, Vim, or a build server with no editor at all.

**Lazarus:** Tools -> Configure External Tools -> Add, with program
`pasmembersort` and parameters `--sync-impl $EdFile()`. It then writes a
sorted copy of the file in the active editor tab (`umain.pas` ->
`umain_sorted.pas`) from the Tools menu. To sort the file in the editor
itself, use these parameters instead:

```
--sync-impl --in-place $EdFile()
```

**Save the file (Ctrl+S) before running the tool.** An external tool
only sees what is on disk, so unsaved edits are not sorted -- and they
then conflict with the sorted file: reloading it discards them, and
keeping them and saving overwrites the sort. Lazarus offers to reload
the file once it notices the change on disk; File -> Revert reloads it
at once.

`$EdFile()` passes the file name as the project (`.lpi`) records it. If
the editor tab shows `uMain.pas` but the tool reports `umain.pas`, the
`.lpi` has the old lowercase name: correct it there (or remove the unit
from the project and add it again).

**VS Code:** a task in `.vscode/tasks.json` previews the reordering of
the file being edited (Terminal -> Run Task); a second task with
`--in-place` instead of `--diff` sorts the file itself (save it first;
VS Code reloads it automatically when it has no unsaved changes):

```json
{
  "version": "2.0.0",
  "tasks": [
    {
      "label": "pasmembersort: preview this file",
      "type": "process",
      "command": "pasmembersort",
      "args": ["--sync-impl", "--diff", "${file}"],
      "problemMatcher": []
    },
    {
      "label": "pasmembersort: sort this file in place",
      "type": "process",
      "command": "pasmembersort",
      "args": ["--sync-impl", "--in-place", "${file}"],
      "problemMatcher": []
    }
  ]
}
```

**Vim:** `:!pasmembersort --sync-impl --diff %` to preview, then
`:w | !pasmembersort --sync-impl --in-place %` and `:e` to sort and
reload.

**AI coding agents** such as Claude Code work by running commands, so
they can run pasmembersort themselves -- and reordering is better left to
it than done by the agent. An AI moving declarations around a large unit
can silently drop, duplicate or alter code; pasmembersort writes nothing
that is not an exact rearrangement of its input (see the safety net
below), and gives the same result every time. One line in your
project's `CLAUDE.md` (or your agent's equivalent) makes it routine:

> After editing `.pas` files, run `pasmembersort --sync-impl --in-place`
> on them, and review the change with `git diff`.

---

## Safety net: every result is verified before it is written

Sorting only ever rearranges text, so before any file is written:

1. **Token check.** The output must contain exactly the same tokens as
   the input -- identifiers, symbols, numbers, string literals,
   comments and directives, each the same number of times. If anything
   was lost, duplicated or altered, the file is reported as FAILED and
   nothing is written. (The only tokens excluded from the comparison
   are the ones the tool legitimately adds or merges: its own
   `// [PasMemberSort] Note:` lines, visibility keywords -- repeated
   sections of one visibility are merged -- and `{$REGION}` markers
   inside type bodies, which are re-emitted in normalized form.)
2. **Stability check.** The whole pipeline is run again on its own
   output, which must come back unchanged. If it doesn't, the file is
   still written (nothing was lost) but a note asks you to report it.

With `--jcf`, the formatted text gets a check of its own: see
[Formatting with JCF](#formatting-with-jcf).

The token check proves nothing was lost; it cannot prove the result
compiles. That is what the rules below are for -- and what the test
harness in `tests/` checks by compiling units before and after sorting.
In particular, a declaration inside a type body that the parser cannot
classify with confidence is never moved: the whole type is left as
written and the summary quotes the declaration it could not classify.

## Sorting rules applied within each class/record (interface section)

1. **Visibility section**, in canonical order: (implicit default --
   members before any explicit visibility keyword, left as the
   author wrote them), strict private, private, strict protected,
   protected, public, published.
2. **Region**, within a visibility section: members outside any
   `{$REGION}` first, then each named region in the order it was
   first encountered in the source (unless `--flatten-regions` is
   given). Only one level of region nesting is understood.
3. **Kind**, within a region: fields first, then methods, then
   properties. FPC rejects a field declared after a method or property
   in the same section, and requires a property's `read`/`write`/
   `stored` accessor to be declared *before* the property -- so
   properties can never be interleaved alphabetically with the methods
   they use. After sorting, every property is checked against its
   accessors; if any accessor would still end up after its property
   (e.g. because it sits in a later visibility section), the type is
   left unchanged and reported. Likewise, repeated sections of the same
   visibility are merged into one, and region order is decided before
   kind order -- so if that merge would put a field after a method or
   property in the same section (a region of fields landing after a
   region of methods), the type is left unchanged and reported.
4. **Scope**, within that: class-level members (`class function`,
   `class procedure`, `class property`, `class operator`) before
   instance members.
5. **Role**, within that: constructors first (original relative order),
   then everything else alphabetically by name (case-insensitively,
   with overloads and other exact-name ties kept in original relative
   order), then destructors last.

**Parameter names never clash with earlier members.** In FPC's
`objfpc` mode, a method's parameter (or an array property's index) may
not have the same name as a field, method or property declared *earlier*
in the same type -- "Duplicate identifier" -- although a member declared
later is fine (`{$mode delphi}` allows both). So where the source
declares `property Nodes[Index: Integer]` before `property Index`,
sorting keeps `Nodes` ahead of `Index` even though alphabetical order
would swap them; every other member is still sorted around such a pair.
If keeping a pair in order would move a member out of its visibility
section or region, the type is left unchanged and reported.

**Records and objects keep their field order.** A record's (or old-style
object's) field order *is* its memory layout: typed constants
(`const R: TRec = (X: 1; Y: 2)`) must list fields in declaration order,
and records used for binary file I/O, streams or OS/API structures
silently change meaning if reordered. So by default their fields keep
their original relative order (methods and properties are still
sorted); if even that cannot be guaranteed -- fields spread over
several visibility sections or regions that sorting would regroup --
the type is left unchanged. `--sort-record-fields` turns this off.

**Already-sorted types are left byte-for-byte as written.** If sorting
would not move any real member (and no note is needed), the type's
text is copied through untouched -- comments, blank lines and all.

**Inline record field types move as one field.** A field whose type is
an anonymous record -- `FData: record ... end;` or
`FItems: array[0..255] of record ... end;`, packed or not, nested or
with a variant part -- is a single declaration from its name to the
`;` after the record's `end`, and is sorted as one field by its name.

**Generic methods and escaped names are understood.**
`generic [class] function Foo<T>(...)` sorts as method `Foo`, and an
escaped identifier such as `&Type`, `&End` or `function &Begin` sorts
by its name and is never mistaken for a keyword.

Sort comparisons use a fixed ASCII-range uppercase mapping, not the
OS's collation, so order is identical on Windows and Linux.

Type headers are understood in these forms, and the whole header
(including modifiers and a same-line trailing comment) stays put:
`class`, `class(TAncestor, IIntf)`, `class sealed`, `class abstract`,
`class helper [(TParent)] for TFoo`, `record helper for TFoo`,
`type helper for Integer`, `packed record`, `bitpacked record`,
`object`, and generic declarations (`generic TFoo<T> = class`,
`TFoo<T> = class`).

## Implementation section

The implementation section is read as a flat list of items with only
whitespace between them: **routines** (with their documentation
comments -- see "Comments that travel with a routine" below -- and
same-line trailing comment), **other code** (uses clause,
`const`/`var`/`type` sections, ...), **free-standing comments** (e.g.
Lazarus's `{ TFoo }` dividers and section headings) and
**free-standing directives**. Comments and directives that are not
attached to a routine are never moved and never dropped.

### Comments that travel with a routine

- Comments directly above a routine (no blank line in between) are
  its documentation and move with it -- except a Lazarus class-name
  divider among them (`{ TFoo }`, naming the routine's own class or a
  type declared in the unit): it stays put, with anything above it and
  any pure separator lines right below it, and the routine takes only
  the comments below the divider.
- If nothing is directly above it, the comment group (comment lines
  with no blank line between them) sitting **exactly one blank line**
  above the routine is its documentation header and moves with it --
  the common "header block, blank line, routine" style. Only that
  nearest group: anything further up, past another blank line, stays
  where it is.
- Except when that group is a **divider or heading**, which labels a
  stretch of code rather than the routine below it, and stays put:
  - a Lazarus class-name divider, `{ TFoo }` (a single type name or
    single word -- here even `{ TODO }` counts, unlike in the directly
    attached chain above, where the divider must name a real type);
  - a pure separator line with no words (`//------`, `(*****)`);
  - a section heading: its first worded line is in capitals
    (`MANAGING THE FLOW OF CONTROL`) and it does not mention the
    routine. A capitalised doc line that names its routine
    (`ELSE[] : ELSE` above `Ins_ELSE`, also matching the part of the
    name after its last underscore, when that part is at least two
    characters long) is documentation.
- A comment that shares its line with code before it
  (`Limit = 10; // note`) belongs to that code and never moves.
- Informational directives (see the list under hard barriers below)
  directly above a routine move with it, like comments. A header group
  one blank line up holds comments only: a directive of any kind
  above its comments ends the group there, so the comments between the
  directive and the routine are still the routine's header and move
  with it, while the directive (and anything above it) stays put. A
  directive at the bottom of that group, right above the blank line,
  means the group is not taken at all.
- A moved routine keeps the indentation of its first line.
- **A label stays a label after sorting.** A comment that stays put
  (because the routine below it has its own documentation, say) can end
  up just above a different routine once the run is sorted -- or once
  `--sync-impl` gathers a routine away from under it. If, written with
  the usual single blank line, that comment would read as the new
  routine's documentation (so that sorting the result again would move
  it), a second blank line is added between them. Sorting the output
  again therefore never changes it.

Limitation: documentation split into two blocks separated by a blank
line keeps only the nearer block with the routine; the upper block
stays behind (above whatever sorts there next).

Some items are **hard barriers** that nothing is ever moved across:

- `{$REGION}` / `{$ENDREGION}` markers -- so methods never leave their
  region;
- directives that change compiler state for the code after them
  (`{$R-}`, `{$Q+}`, `{$H-}`, `{$DEFINE}`, `{$MODESWITCH}`,
  `{$WARNINGS}`, `{$I file.inc}`, `{$PUSH}`/`{$POP}`, ...) -- purely
  informational ones are not barriers: the message directives
  (`{$NOTE}`, `{$HINT}`, `{$WARNING}`, `{$MESSAGE}`, `{$INFO}`,
  `{$FATAL}`, `{$ERROR}`, `{$STOP}`), resource files (`{$R *.lfm}`,
  but not `{$R+}`/`{$R-}`) and compile-time string includes
  (`{$I %DATE%}`, but not `{$I file.inc}`);
- a routine that itself contains such a directive (unless it is wrapped
  in a balanced `{$PUSH}`...`{$POP}` inside the routine);
- any item that a conditional-compilation block starts or ends inside
  of, but continues outside of (e.g. a routine whose
  `{$IFDEF} ... {$ELSE} ... {$ENDIF}` wraps only half of it);
- the `uses` clause, helper type declarations, and free `operator`
  overloads (these change how later code compiles without being named);
- the old-style `begin ... end.` unit initialization block.

A routine wrapped whole in `{$IFDEF}...{$ENDIF}` (optionally with a
platform-variant twin in the `{$ELSE}` branch) is one atomic item and
moves as a unit. `{$IFDEF}` blocks around other code are simply part of
that code.

### Default mode

Every run of consecutive routines of the same class (only whitespace
between them, no barrier) is sorted: constructors first, then
alphabetically, then destructors last. Runs of free (unqualified)
routines are sorted alphabetically too -- but a routine is never moved
above another free routine of the run that it calls (and that
originally came first), since that would no longer compile.

Unlike the interface section, the implementation ignores visibility
and `class` scope: class-level methods sort alphabetically among the
instance methods, so a class's methods can appear in a different order
in each section.

### `--sync-impl`: gather each class's methods together

In addition to the above, each class's scattered method bodies are
gathered together, purely alphabetically (not in interface visibility
order), under these rules:

- The stretch between two hard barriers is a **zone**; nothing ever
  leaves its zone.
- Inside a zone, all non-method items (`var`/`const`/`type` sections,
  free routines, free-standing comments) stay exactly where they are
  and divide the zone into **slots**.
- **Free-standing comments do not scatter a class.** A class's slots
  form one **cluster** when only such comments (section headings,
  dividers, separator lines) stand between them -- no code, no free
  routine, no slot holding other methods in between -- and each of
  them holds nothing but that class's methods. A class whose methods
  all lie in one cluster is already together: none of its methods
  move, and each slot is just sorted on its own, so a unit organized
  into commented sections keeps its sections.
- A class with more than one cluster -- its methods separated by real
  code, free routines or other classes' methods -- is anchored to the
  cluster with the most methods (the earliest on a tie), and its other
  methods are moved into that cluster's slot holding most of them.
- **A method is only moved if it does not use any name declared by the
  items it would move past** -- in either direction. Moving it up past
  a declaration it uses would leave the name undeclared; moving it
  down past a declaration with the same name as something it uses
  (e.g. a local `Max` shadowing `Math.Max`) would compile but silently
  call something else. A method that cannot move safely stays where it
  is, and the summary says which name blocked it.
- Within each slot, class groups are ordered by the classes' type
  declarations (or by first appearance, with
  `--impl-class-order=appearance`), and each group is sorted as in the
  default mode.
- A class whose methods sit in more than one zone (e.g. in two
  different regions) is reported; each zone is gathered on its own.

If anything in the implementation section cannot be parsed with
confidence, the *whole* implementation section is left untouched (never
partially reordered) and reported -- the interface section is still
sorted.

## What is preserved exactly

- Attached leading comments (no blank line between the comment and the
  declaration) travel with their member/routine. Inside type bodies, a
  comment separated from the next declaration by a blank line is a
  free-floating divider and is lifted to the top of its region/
  visibility bucket. In the implementation section, a routine's
  documentation header one blank line above it travels with it too,
  while dividers and section headings stay exactly where they are (see
  "Comments that travel with a routine").
- Trailing same-line comments.
- Default parameter values, directive suffixes (`virtual;`,
  `override;`, `message WM_PAINT;`, an array property's `default;`,
  `deprecated '...';`, calling conventions, conditionally compiled
  suffixes such as `{$IFDEF USE_INLINE}inline;{$ENDIF}`, etc.) -- kept
  glued to their declaration.
- The file's original character encoding (UTF-8 with/without BOM,
  UTF-16 LE/BE with BOM) and line-ending style (CRLF/LF) -- restored
  exactly on write, so a version-control diff shows only the intended
  reordering.
- **Files that are not valid UTF-8** -- typically older sources saved
  in a legacy code page such as CP437/CP850 or Windows-1252, with
  accented letters in comments -- are detected (UTF-8 is checked
  strictly, never by trial conversion) and read byte-transparently: one
  character per byte, written back as exactly the same byte, whatever
  code page it was meant in. The summary notes when a file was handled
  this way. (Before, such bytes were silently replaced with `?` on
  reading -- too early for the token check to notice.)

## What sorting does change

The verification above proves the code is the same, merely rearranged --
but the *order* of declarations is something the compiler and the
streaming system see too:

- **A sorted unit must be rebuilt, together with everything that uses
  it.** A unit's compiled `.ppu` carries a checksum of its interface,
  and declaration order is part of that interface -- as is the order of
  a class's virtual methods, which is the layout of its VMT. Compiled
  units from before and after sorting therefore never mix: FPC reports
  "Recompiling *X*, checksum changed for *Y*" and recompiles *X* if its
  source can be found, or stops with "Can't find unit *X*" if it can't
  (a third-party unit shipped as `.ppu` only, or the units of a
  different FPC build sitting on the search path). After sorting, do a
  clean build: Run -> Clean up and Build... in Lazarus, `lazbuild -B`, or
  `make clean all` for FPC. (`interface` types, whose method order is a
  binary contract, are never reordered; neither are record and object
  fields unless `--sort-record-fields` is given.)
- **Published properties are streamed in declaration order.** When a
  form is saved, each component's published properties are written to
  the `.lfm` in the order its class declares them, and on loading they
  are set in the order the file lists them. Existing `.lfm` files still
  load unchanged (properties are matched by name), but the next save
  writes the new, sorted order -- expect a reordered diff -- and from
  then on the properties are also *set* in that order. A component
  whose property setters rely on another property having been set
  first (instead of settling that in `Loaded`) can then behave
  differently. If you write such components, check them after sorting,
  or leave their units out of the run.

## Real-world test

As a large-scale check, pasmembersort sorted the complete Free Pascal
3.2.2 and Lazarus 4.6 source trees (20,398 `.pas`/`.pp`/`.inc` files)
with `-r --sync-impl`, and both were then built from the sorted
sources -- exercising the "rebuild everything" advice above. FPC was
built for both Linux and 64-bit Windows, since much of it is
Windows-only code a Linux build never compiles. (These FPC builds were
test builds, not installed, so the IDE was compiled with the original
FPC installation.) Every file
passed the token and stability checks (0 failed); 5,069 types were left
as written by design. The rebuilt IDE started and reported its sorted
revision.

This shows the sorted sources compile. It does not by itself prove that
runtime behavior is identical in every case (see "What sorting does
change" above). The step-by-step procedure, the helper scripts and all
logs are in [docs/real-world-test.md](docs/real-world-test.md).

## Capitalization consistency check

Object Pascal identifiers are case-insensitive, so a method's
*interface* declaration and its *implementation* heading can legally be
spelled with different capitalization. pasmembersort cross-checks every
`TClassName.MethodName` implementation heading against its interface
declaration and, if the capitalization differs, prepends a generated
`// [PasMemberSort] Note:` comment so it sticks out. Only routine
headings count -- a call such as `TFoo.create` inside some routine's
body is not a heading and adds no note -- and a note that is already
there (sorting a file that was sorted before) is not added again.

## What is intentionally left unchanged

Anything this version cannot confidently and safely reorder is left
completely untouched in the output (byte-identical to the input for
that type) and reported in the run summary:

- A `{$REGION}` nested inside another `{$REGION}` in a type body, or a
  region marker in the middle of a declaration.
- A `{$IFDEF}`/`{$IFNDEF}`/`{$IF}` nested inside another one in a type
  body, or a conditional block guarding more than one member (a block
  guarding exactly one member -- optionally with a platform-variant twin
  in the `{$ELSE}` branch -- is fully supported).
- A compiler directive that changes compiler state (`{$PUSH}`,
  `{$WARNINGS OFF}`, `{$R-}`, ...) anywhere in a type body.
- A variant (`case ... of`) part inside a record (a variant part inside
  an inline record *field type* is fine -- it belongs to that field).
- A nested type declaration or a nested `type`/`var`/`const` section
  inside a type body, or a `{$REGION}`/conditional directive inside an
  inline record field type.
- A `class var` or `class const` section.
- A type whose last declaration omits its terminating `;` (as in
  one-line records: `record X: Integer; Y: Integer end`).
- A declaration the parser cannot classify with confidence (the
  summary quotes it).
- COM-style `interface`/`dispinterface` type declarations.
- In the implementation section, anything that prevents confidently
  locating every routine's true end leaves the *whole* implementation
  section untouched, all or nothing. (Generic method bodies,
  `generic function TFoo.Bar<T>(...)`, currently fall in this group.)

---

## Future ideas (not in this version)

- **Sorting `var`/`const` blocks.** Workable with each
  `{$IFDEF}` block treated as a barrier (so nothing crosses a
  conditional) and a dependency-aware sort for constants
  (`const B = A * 2;` must stay after `A`).
- **`--suggest-regions`**: *report* suggested `{$REGION}` groupings for
  a large, unstructured implementation section, without writing them --
  keeping this tool a re-organizer rather than a re-writer.

## Ideas considered and rejected

- **Sorting `resourcestring` sections.** Technically workable, but there
  is no order most people would agree on. Few projects keep these
  sections alphabetical: of the 241 sections with five or more strings
  in the FPC and Lazarus sources, 1 was fully sorted and 7 nearly so.
  Many are grouped by unit, dialog or feature instead. A plain
  alphabetical sort would break up those groups. Sorting only within
  them means guessing where each group ends, and whether a comment is a
  heading, a subheading or a note on the string below it.

## Project layout

```
pasmembersort.lpi/.lpr   Lazarus project / program entry point
pasmembersort.ico/.res   Program icon / compiled resource
license.txt              Copyright and license notice
Privacy_Policy.txt       Privacy policy (nothing is transmitted)
uSortTypes.pas           Shared types
uSmart.pas               Frees objects when they go out of scope
uPasLexer.pas            Segment tokenizer (code/comment/string/directive)
uPasMemberParser.pas     Finds type bodies and members; parses the
                         implementation section into items
uMemberSorter.pas        Applies the member ordering rules
uImplSorter.pas          Plans implementation-section reordering
                         (default runs and --sync-impl gathering)
uSourceRewriter.pas      Reassembles the final source text
uVerify.pas              Token-multiset verification; same-code check for --jcf
uJcfFormatter.pas        Runs the Jedi Code Formatter (--jcf)
uFileEncoding.pas        BOM/encoding/line-ending detection and
                         preservation
uFileWorker.pas          Per-file job, worker-thread pool and pipeline
uCommandLine.pas         Option parsing, wildcard expansion,
                         help/version/license output
uLicense.pas             Copyright, license and bug-report notices
                         (--license, --version, --help footer)
releases/                Release downloads: Windows zip, Linux AppImage, checksums
bundleme.sh              Builds, packages and publishes a release
lib/                     Intermediate compiler output (not versioned)
tests/                   Test units and a compile-before/after script
```

## Reporting bugs

Please report bugs, and ask questions, on the project's
[GitLab issue tracker](https://gitlab.com/MarkAPaley/pasmembersort/-/issues).
Including the header that every run prints (version, build, command
line) and the file that misbehaved, or a cut-down version of it, makes
a problem much quicker to track down.

## Privacy

pasmembersort sends nothing anywhere: it makes no network connections
and does not record your name. It reads only the files you name on the
command line, writes only their sorted copies (or, with `--in-place`,
the files themselves), and with `--dry-run` changes none of them. With
`--jcf` it also runs the JCF program on this computer, on a temporary
copy that is deleted afterwards. The full statement is in
[`Privacy_Policy.txt`](Privacy_Policy.txt).

## License

pasmembersort - alphabetize FPC Object Pascal .pas files  
Copyright (C) 2026 Mark A. Paley

This program is free software; you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation; either version 2 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful, but
WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU
General Public License for more details.

You should have received a copy of the GNU General Public License
along with this program; if not, see
<https://www.gnu.org/licenses/old-licenses/gpl-2.0.html>.

The same notice is in [`license.txt`](license.txt), and
`pasmembersort --license` prints it.
