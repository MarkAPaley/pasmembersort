#!/bin/bash
#
# bundleme.sh -- packages a pasmembersort release:
#   * pasmembersort-<version>-x86_64.AppImage, from the executable in
#     ./AppDir, built with linuxdeploy (which must be on your PATH, and
#     must NOT live inside AppDir, or it gets bundled too). It is built
#     to AppImageHub's checklist: a reverse-DNS desktop file that passes
#     desktop-file-validate, an icon, AppStream metainfo (with the
#     screenshots found in docs/) that passes appstreamcli, embedded
#     update information and a .zsync file, and a glibc check against
#     the oldest Ubuntu LTS still supported;
#   * pasmembersort-<version>-win64.zip, holding pasmembersort.exe from
#     src/releases (skipped, with a note, if there is no .exe);
#   * pasmembersort-<version>-setup-win64.exe, a Windows installer built
#     from src/pasmembersort-setup.iss by Inno Setup's command-line
#     compiler (ISCC.exe) running under Wine: it installs the .exe in its
#     own folder, adds that to the PATH, and can be uninstalled from
#     Settings > Apps (skipped, with a note, if Wine or Inno Setup is not
#     installed; WINE, WINEPREFIX and ISCC choose them);
#   * pasmembersort-<version>-win64.msix, the same .exe as an unsigned
#     MSIX package for Microsoft Store submission (Partner Center signs
#     it); needs python3 with Pillow;
#   * pasmembersort-<version>-SHA256SUMS.txt, the SHA-256 checksum of
#     each download, for users to check it (sha256sum -c <file>);
#   all but the MSIX are then moved into src/releases, replacing the
#   previous version's files there (the MSIX stays here, for Partner
#   Center), and src/README.md is updated to name the new files;
#   * appimagehub/pasmembersort, the one-line data file to submit to
#     AppImageHub (a pull request adding it to the data/ folder of
#     https://github.com/AppImage/appimage.github.io).
#
# Each version comes from the file itself -- "pasmembersort --version"
# for the Linux executable, the version resource for the .exe -- so the
# names always match what is inside. The Store requires the 4th version
# part to be 0 and every submission to be higher than the last (see
# msix-packaging-notes.md: untick "Automatically increment build number"
# and raise the 3rd part by hand for each release).
#
# linuxdeploy is itself an AppImage. This script never runs that
# AppImage: it unpacks it with unsquashfs (squashfs-tools) into a cache
# folder, re-unpacking only when the .AppImage on your PATH changes, and
# runs the unpacked copy. That avoids two failures seen when running it:
#   * FUSE problems ("fuse: memory allocation failed");
#   * AppImageLauncher, whose binfmt_misc hook takes over every AppImage
#     you run -- even with --appimage-extract -- and whose older versions
#     cannot read new-runtime AppImages ("doesn't look like a squashfs
#     image"). A Qt "XDG_SESSION_TYPE=wayland" warning is its signature.
# APPIMAGE_EXTRACT_AND_RUN=1 is also set, in case linuxdeploy starts any
# AppImage of its own.
#
# Optional tools, used when installed (AppImageHub's own checks run them
# anyway, so it is better to find problems here first):
#   desktop-file-validate (desktop-file-utils), appstreamcli (appstream),
#   readelf (binutils), makemsix (from Microsoft's msix-packaging).
#
# It lives in src (the repository); run it from the folder above, which
# holds src and AppDir:
#   bash src/bundleme.sh 1.0.7.0  set that version in src/pasmembersort.lpi,
#                                 build both modes with lazbuild, package
#   bash src/bundleme.sh --nobuild
#                                 package the executables already built
#   bash src/bundleme.sh --publish 1.0.7.0
#                                 create the GitLab release (see below)
# Add --dry-run to any of these to run every check and print what would
# be done, changing nothing: no file is written, nothing is built or
# packaged, and --publish only reads from GitLab.
# Building is the default, so the version stamped into both executables
# is always the one asked for; the build stops if either reports another.
# Before building, pasmembersort sorts its own sources (src/*.pas, *.pp,
# *.lpr) in place, so each release is built from -- and committed as --
# sorted code. The sorting is done by an installed pasmembersort ($PASMEMBERSORT,
# else the PATH, else ~/.local/bin), not the one about to be built from
# these sources. It also formats them with the Jedi Code Formatter (jcf),
# see JCF_SETTINGS below. Add --nosort to skip both; if no pasmembersort
# is found, a warning says so and the build goes on without.
#
# --publish runs on its own, after the release files are committed to
# src/releases and pushed. Through the GitLab API it tags the pushed
# commit, creates the release with its notes, and links the files
# committed in src/releases at that tag -- the AppImage and .zsync with
# the version-free filepaths the AppImage's update information points
# at -- then downloads both through those permalinks to check them.
# Run again after a failure, it skips what is already done.
# It needs a GitLab personal access token with the "api" scope, in
# $GITLAB_TOKEN or in the file $GITLAB_TOKEN_FILE (default: token.txt
# next to this script). The token is never printed or put on a command
# line. The release notes come from src/release-notes/pasmembersort-
# VERSION-notes.md (tracked: commit it before publishing), else from
# release-notes-VERSION.md in the folder above src, else from the tagged
# commit's message.

set -euo pipefail
cd -- "$(dirname -- "$0")"
# Work from the folder that holds src and AppDir: this script lives in
# src, so move up from there.
if [[ ! -d AppDir && ! -d src && -d ../AppDir && -d ../src ]]; then
    cd ..
fi

# ---- Settings ----------------------------------------------------------------

# The Jedi Code Formatter settings the sources are formatted with after
# sorting: one file for all the projects, kept in filey's repository.
# JCF_SETTINGS names another. Without it (or without the jcf program)
# pasmembersort only sorts, and says so.
JCF_SETTINGS="${JCF_SETTINGS:-$PWD/../filey/main/src/jcfsettings.jcf}"

APP_NAME="pasmembersort"
# Reverse-DNS id: names the desktop file and the AppStream component.
APP_ID="io.gitlab.markapaley.pasmembersort"
DEVELOPER_ID="io.gitlab.markapaley"
DEVELOPER_NAME="Mark A. Paley"
REPO_URL="https://gitlab.com/MarkAPaley/pasmembersort"
REPO_BRANCH="master"
# The bug tracker link in the AppStream metainfo. It must be reachable by
# someone who is not signed in to GitLab (Settings -> General -> Visibility:
# Issues (now called "Work items") set to "Everyone with access"), or
# appstreamcli fails the build. GitLab moved the issue list from /-/issues
# to /-/work_items in 2026.
# Set to "" to leave the link out.
BUGTRACKER_URL="${BUGTRACKER_URL-$REPO_URL/-/work_items}"

# Highest glibc symbol version the AppImage may need. AppImageHub
# requires it to run on the oldest Ubuntu LTS still supported:
# 22.04 (glibc 2.35) until its standard support ends in April 2027.
GLIBC_MAX="2.35"

# A URL that always serves the latest AppImage, with no version in it
# (AppImageHub's "stable URL"). GitLab serves one for each release
# asset link whose "filepath" is set: give the AppImage's link the
# filepath /pasmembersort-x86_64.AppImage and the .zsync's link the
# filepath /pasmembersort-x86_64.AppImage.zsync when creating a release.
STABLE_APPIMAGE_URL="$REPO_URL/-/releases/permalink/latest/downloads/$APP_NAME-x86_64.AppImage"
# Embedded in the AppImage, for AppImageUpdate and AppImageLauncher.
# Set to "" to build without update information (and without .zsync).
UPDATE_INFO="zsync|$STABLE_APPIMAGE_URL.zsync"

# Microsoft Store identity: must match Partner Center ->
# Product management -> Product identity exactly.
MSIX_IDENTITY_NAME="28112MarkAPaleySoftware.PasMemberSort"
MSIX_PUBLISHER="CN=C2D6BF2F-AF54-4772-A100-2AFC9AF9495D"
MSIX_PUBLISHER_DISPLAY="Mark A Paley Software"
MSIX_DISPLAY_NAME="PasMemberSort"
MSIX_DESCRIPTION="Alphabetizes class/record members in Object Pascal units"
# The first Store submission; each new one must be higher. The script
# records every MSIX version it builds in .msix-last-version.
MSIX_FIRST_STORE_VERSION="1.0.6.0"

# Screenshots for the AppStream metainfo, as file names in docs/,
# separated by spaces. Empty: every .png/.jpg in docs/ except icon and
# logo images (Sort_*, *logo*, *icon*). The images must be committed and
# pushed to $REPO_BRANCH: the metainfo links to them on GitLab.
SCREENSHOTS="${SCREENSHOTS:-}"

# ---- Helpers -----------------------------------------------------------------

die() { printf '%s\n' "$@" >&2; exit 1; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }

# Puts the names of the release files $2... into README $1, each in place
# of the same file's name from an earlier version (NAME-1.2.3.0-win64.zip).
# Only file names are touched, and the version $README_VERSION in the "current
# release" line and the bundleme.sh examples, so version numbers in ordinary
# text, such as "before 1.0.10", stay as they are. Prints the changed
# lines; with --dry-run, does only that.
update_readme() {
    local readme="$1" new f suffix ver='[0-9]+(\.[0-9]+)+'
    local -a edits=(
        -e "s/(The current release, \*\*)$ver(\*\*)/\1$README_VERSION\3/"
        -e "s/(bundleme\.sh (--publish )?)$ver/\1$README_VERSION/"
        -e "s/(commit -m \"Version )$ver\"/\1$README_VERSION\"/"
    )
    shift
    [[ -f "$readme" ]] || { warn "$readme not found -- no version numbers updated."; return 0; }
    for f in "$@"; do
        suffix="$(sed -E "s/^pasmembersort-$ver(\+$ver)?//" <<< "$f")"
        edits+=(-e "s/pasmembersort-$ver(\+$ver)?${suffix//./\\.}/$f/g")
    done
    grep -qE "pasmembersort-$ver" -- "$readme" \
        || warn "$readme names no release files -- nothing to update there."
    new="$(mktemp)"
    sed -E "${edits[@]}" -- "$readme" > "$new" || { rm -f -- "$new"; die "Could not update $readme."; }
    if cmp -s -- "$readme" "$new"; then
        echo "$readme already names these files."
    else
        diff -- "$readme" "$new" | grep '^>' | cut -c1-110 || true
        # Copied over, not moved: that keeps the file's permissions.
        (( DRY )) || cat -- "$new" > "$readme"
    fi
    rm -f -- "$new"
}

# Warns about each release file README $1 names that is not in folder $2.
check_readme() {
    local f
    [[ -f "$1" ]] || return 0
    while IFS= read -r f; do
        [[ -f "$2/$f" ]] || warn "$1 names $f, which is not in $2."
    done < <(grep -oE 'pasmembersort-[0-9]+(\.[0-9]+)+[-+A-Za-z0-9_.]*[A-Za-z0-9]' -- "$1" | sort -u)
}
have() { command -v "$1" >/dev/null 2>&1; }

# The version in a Windows executable's version resource: the binary
# VS_FIXEDFILEINFO block, found by its signature and structure version
# (matched together, so machine code that happens to contain the
# signature is skipped). Its FileVersion is two 32-bit numbers, read here
# as little-endian 16-bit words: minor, major, build, release.
pe_version() {
    local off
    off=$(LC_ALL=C grep -obUaP '\xBD\x04\xEF\xFE\x00\x00\x01\x00' "$1" 2>/dev/null \
          | head -n1 | cut -d: -f1)
    [[ -n "$off" ]] || return 1
    od -An -tu2 -j $((off + 8)) -N 8 "$1" | awk '{print $2"."$1"."$4"."$3}'
}

is_version() { [[ "$1" =~ ^[0-9]+(\.[0-9]+)*$ ]]; }

# True when version $1 is lower than version $2.
version_lt() {
    [[ "$1" != "$2" && "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n1)" == "$1" ]]
}

# Where the squashfs payload starts in a type-2 AppImage: right after the
# runtime, an ELF64 file whose end is its section header table
# (e_shoff + e_shentsize * e_shnum, read from the ELF header).
appimage_offset() {
    local shoff shentsize shnum off
    [[ "$(od -An -c -j 0 -N 4 "$1" | tr -d ' ')" == '177ELF' ]] || return 1
    shoff=$(od -An -tu8 -j 40 -N 8 "$1" | tr -d ' ')
    shentsize=$(od -An -tu2 -j 58 -N 2 "$1" | tr -d ' ')
    shnum=$(od -An -tu2 -j 60 -N 2 "$1" | tr -d ' ')
    off=$((shoff + shentsize * shnum))
    # A squashfs image starts with the magic "hsqs".
    [[ "$(od -An -c -j "$off" -N 4 "$1" | tr -d ' ')" == 'hsqs' ]] || return 1
    printf '%s\n' "$off"
}

# Unpacks AppImage $1 into the new folder $2 without executing it.
unpack_appimage() {
    local off img
    off="$(appimage_offset "$1")" || {
        echo "$1 does not look like a type-2 AppImage (no squashfs found)." >&2
        return 1
    }
    img="$(mktemp -- "$CACHE/payload.XXXXXX")"
    tail -c +"$((off + 1))" -- "$1" > "$img" || { rm -f -- "$img"; return 1; }
    # -n: no progress bar; -d: destination (must not exist yet).
    if ! unsquashfs -n -d "$2" "$img" >/dev/null; then
        rm -f -- "$img"
        return 1
    fi
    rm -f -- "$img"
}

# Linux path $1 (which must exist) as Wine sees it on its Z: drive.
winpath() {
    local p
    p="$(readlink -f -- "$1")" || return 1
    printf 'Z:%s\n' "${p//\//\\}"
}

# ISCC.exe in $WINEPREFIX: $ISCC if set, else the newest "Inno Setup <n>".
find_iscc() {
    local d f found=""
    if [[ -n "${ISCC:-}" ]]; then
        [[ -f "$ISCC" ]] || return 1
        printf '%s\n' "$ISCC"; return 0
    fi
    for d in "$WINEPREFIX/drive_c/Program Files (x86)" \
             "$WINEPREFIX/drive_c/Program Files"; do
        for f in "$d"/Inno\ Setup\ */ISCC.exe; do
            [[ -f "$f" ]] && found="$f"
        done
        if [[ -n "$found" ]]; then printf '%s\n' "$found"; return 0; fi
    done
    return 1
}

# The modification date of file $1, as YYYY-MM-DD (AppStream release date).
file_date() { date -u -r "$1" +%Y-%m-%d; }

# ---- Arguments ---------------------------------------------------------------

usage() {
    cat <<'EOF'
Usage (from the folder that holds src and AppDir):
  bash src/bundleme.sh VERSION    set VERSION (e.g. 1.0.7.0) in the Lazarus
                                  project, build the Linux and Windows modes
                                  with lazbuild, then package them
  bash src/bundleme.sh --nobuild  package the executables already built
  bash src/bundleme.sh --publish VERSION
                                  create GitLab release VERSION from the files
                                  committed and pushed in src/releases
  bash src/bundleme.sh --help     show this help
Add --nosort to build without first sorting and formatting the sources with
pasmembersort.
Add --dry-run to check everything and show what would be done, changing
nothing (with --publish it only reads from GitLab).

VERSION must have four parts and end in .0 (a Microsoft Store rule), and
must not be lower than the last MSIX version built.
Environment: LAZBUILD (lazbuild to use), LAZARUS_PCP (its config folder),
PASMEMBERSORT (the pasmembersort that sorts the sources), JCF_SETTINGS (the JCF
settings file they are formatted with; default: filey's jcfsettings.jcf), GITLAB_TOKEN or GITLAB_TOKEN_FILE (default token.txt) for --publish,
WINE, WINEPREFIX (default ~/.wine) and ISCC (ISCC.exe) for the Windows installer.
EOF
}

BUILD=1
SORT=1
PUBLISH=0
DRY=0
BUILD_VERSION=""
while (( $# )); do
    case "$1" in
        --nobuild) BUILD=0 ;;
        --nosort) SORT=0 ;;
        --publish) PUBLISH=1 ;;
        --dry-run) DRY=1 ;;
        -h|--help) usage; exit 0 ;;
        -*) usage >&2; die "" "Unknown option: $1" ;;
        *)  [[ -z "$BUILD_VERSION" ]] || { usage >&2; die "" "Only one VERSION, please."; }
            BUILD_VERSION="$1" ;;
    esac
    shift
done
if (( PUBLISH )); then
    (( BUILD )) || die "--publish and --nobuild do not go together: --publish builds nothing."
    [[ -n "$BUILD_VERSION" ]] || { usage >&2; die "" "Give the version to publish, e.g. --publish 1.0.7.0."; }
elif (( BUILD )); then
    [[ -n "$BUILD_VERSION" ]] || { usage >&2; die "" \
        "Give the version to build (e.g. bash src/bundleme.sh 1.0.7.0)," \
        "or --nobuild to package the executables already built."; }
elif [[ -n "$BUILD_VERSION" ]]; then
    die "--nobuild takes no VERSION: the version comes from the executables."
fi

# ---- Python helper (icon, metainfo, zsync header, MSIX) ----------------------

WORK="$(mktemp -d)"
trap 'rm -rf -- "$WORK"' EXIT
HELPER="$WORK/helper.py"
cat > "$HELPER" <<'PYEOF'
"""Helper for bundleme.sh. Subcommands:
  icon <src.ico|src.png> <out.png>  -- standard-size square PNG; prints its size
  metainfo <out.xml>                -- AppStream metainfo (settings from env)
  zsync-url <file.zsync> <url>      -- point the zsync's URL: header at <url>
  msix <exe> <logo> <out.msix>      -- unsigned Store MSIX (settings from env)
"""
import base64, hashlib, io, os, re, sys, time, zipfile
from urllib.parse import quote
from xml.sax.saxutils import escape, quoteattr

STD_SIZES = (16, 24, 32, 48, 64, 128, 256, 512)


def env(name):
    value = os.environ.get(name)
    if value is None:
        sys.exit(f"helper: {name} is not set")
    return value


# ---- icon -------------------------------------------------------------------

def cmd_icon(src, out):
    from PIL import Image
    im = Image.open(src)            # an .ico opens at its largest size
    im = im.convert("RGBA")
    side = max(im.size)
    if im.width != im.height:       # centre on a transparent square
        sq = Image.new("RGBA", (side, side), (0, 0, 0, 0))
        sq.paste(im, ((side - im.width) // 2, (side - im.height) // 2), im)
        im = sq
    fits = [s for s in STD_SIZES if s <= side]
    if not fits:
        sys.exit(f"helper: {src} is only {side}x{side}; an icon needs 16x16 or more")
    target = fits[-1]
    if target != side:
        im = im.resize((target, target), Image.LANCZOS)
    im.save(out, "PNG", optimize=True)
    print(target)


# ---- AppStream metainfo -----------------------------------------------------

DESCRIPTION = [
    "pasmembersort is a command-line tool that alphabetizes the fields, "
    "properties and methods inside class, record and object type declarations "
    "in Object Pascal (Free Pascal / Lazarus) source files, and can also "
    "gather and sort the routine bodies in the implementation section.",
    "Every result is verified before it is written: the output must contain "
    "exactly the same tokens as the input, and anything the tool cannot "
    "reorder with confidence is left exactly as written and reported. "
    "The file's encoding and line endings are preserved, and several files "
    "are sorted in parallel.",
    "It works from a terminal, from Lazarus, VS Code or Vim as an external "
    "tool, and from scripts that sort a whole source tree in one run. "
    "Run it with --help for the options.",
]


def image_size(path):
    try:
        from PIL import Image
        with Image.open(path) as im:
            return im.size
    except Exception:
        return None


def caption_for(name):
    stem = os.path.splitext(name)[0]
    words = re.sub(r"[_\-]+", " ", stem).strip()
    words = re.sub(r"\s+", " ", words)
    return words[:1].upper() + words[1:] if words else name


def find_screenshots(docs, chosen):
    if not docs or not os.path.isdir(docs):
        return []
    if chosen.strip():
        names = chosen.split()
        missing = [n for n in names if not os.path.isfile(os.path.join(docs, n))]
        if missing:
            sys.exit("helper: screenshot(s) not found in " + docs + ": " + ", ".join(missing))
        return names
    names = []
    for n in sorted(os.listdir(docs), key=str.casefold):
        low = n.casefold()
        if not low.endswith((".png", ".jpg", ".jpeg")):
            continue
        if low.startswith("sort_") or "logo" in low or "icon" in low:
            continue
        if os.path.isfile(os.path.join(docs, n)):
            names.append(n)
    return names


def cmd_metainfo(out):
    app_id, app_name = env("APP_ID"), env("APP_NAME")
    repo, branch = env("REPO_URL"), env("REPO_BRANCH")
    docs = os.environ.get("DOCS_DIR", "")
    shots = find_screenshots(docs, os.environ.get("SCREENSHOTS", ""))
    x = []
    a = x.append
    a('<?xml version="1.0" encoding="UTF-8"?>')
    a('<component type="console-application">')
    a(f"  <id>{escape(app_id)}</id>")
    a("  <metadata_license>CC0-1.0</metadata_license>")
    a("  <project_license>GPL-2.0-or-later</project_license>")
    a(f"  <name>{escape(app_name)}</name>")
    a("  <summary>Alphabetize the members of Object Pascal type declarations</summary>")
    a(f"  <developer id={quoteattr(env('DEVELOPER_ID'))}>")
    a(f"    <name>{escape(env('DEVELOPER_NAME'))}</name>")
    a("  </developer>")
    a("  <description>")
    for p in DESCRIPTION:
        a(f"    <p>{escape(p)}</p>")
    a("  </description>")
    a(f'  <launchable type="desktop-id">{escape(app_id)}.desktop</launchable>')
    a("  <provides>")
    a(f"    <binary>{escape(app_name)}</binary>")
    a("  </provides>")
    a("  <categories>")
    a("    <category>Development</category>")
    a("  </categories>")
    a("  <keywords>")
    for k in ("Pascal", "Free Pascal", "Lazarus", "Delphi", "sort", "refactoring"):
        a(f"    <keyword>{escape(k)}</keyword>")
    a("  </keywords>")
    a(f'  <url type="homepage">{escape(repo)}</url>')
    bugs = os.environ.get("BUGTRACKER_URL", "")
    if bugs:
        a(f'  <url type="bugtracker">{escape(bugs)}</url>')
    if shots:
        a("  <screenshots>")
        for i, n in enumerate(shots):
            url = f"{repo}/-/raw/{quote(branch)}/docs/{quote(n)}"
            kind = ' type="default"' if i == 0 else ""
            size = image_size(os.path.join(docs, n))
            dims = f' width="{size[0]}" height="{size[1]}"' if size else ""
            a(f"    <screenshot{kind}>")
            a(f"      <caption>{escape(caption_for(n))}</caption>")
            a(f'      <image type="source"{dims}>{escape(url)}</image>')
            a("    </screenshot>")
            if size and size[0] < 620:
                print(f"WARNING: screenshot {n} is {size[0]} px wide; "
                      "software centres expect 620 px or more.", file=sys.stderr)
        a("  </screenshots>")
    a('  <content_rating type="oars-1.1" />')
    a("  <releases>")
    a(f'    <release version={quoteattr(env("VERSION"))} date={quoteattr(env("RELEASE_DATE"))} />')
    a("  </releases>")
    a("</component>")
    with open(out, "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(x) + "\n")
    for n in shots:
        print(n)


# ---- zsync header -----------------------------------------------------------

def cmd_zsync_url(path, url):
    data = open(path, "rb").read()
    end = data.find(b"\n\n")
    if end < 0:
        sys.exit(f"helper: {path} has no zsync header")
    lines = data[:end].split(b"\n")
    found = False
    for i, line in enumerate(lines):
        if line.startswith(b"URL:"):
            lines[i] = b"URL: " + url.encode("utf-8")
            found = True
    if not found:
        sys.exit(f"helper: {path} has no URL: line")
    with open(path, "wb") as f:
        f.write(b"\n".join(lines) + data[end:])


# ---- MSIX -------------------------------------------------------------------
# Files are stored uncompressed (like "makeappx pack /nc"), which keeps the
# block map exact without per-block compressed sizes.

BLOCK = 65536
EXE_NAME = "pasmembersort.exe"


def logo(src, w, h, fill):
    """Centre the source logo on a transparent w x h canvas; fill = share of the short side."""
    from PIL import Image
    side = int(min(w, h) * fill)
    im = src.copy()
    if im.width != side or im.height != side:
        im = im.resize((side, side), Image.LANCZOS)
    canvas = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    canvas.paste(im, ((w - im.width) // 2, (h - im.height) // 2), im)
    buf = io.BytesIO()
    canvas.save(buf, "PNG", optimize=True)
    return buf.getvalue()


def manifest():
    q = quoteattr
    exe = q(EXE_NAME)
    return f'''<?xml version="1.0" encoding="utf-8"?>
<Package
  xmlns="http://schemas.microsoft.com/appx/manifest/foundation/windows10"
  xmlns:uap="http://schemas.microsoft.com/appx/manifest/uap/windows10"
  xmlns:uap5="http://schemas.microsoft.com/appx/manifest/uap/windows10/5"
  xmlns:rescap="http://schemas.microsoft.com/appx/manifest/foundation/windows10/restrictedcapabilities"
  IgnorableNamespaces="uap uap5 rescap">

  <Identity Name={q(env("MSIX_IDENTITY_NAME"))} Publisher={q(env("MSIX_PUBLISHER"))} Version={q(env("MSIX_VERSION"))} ProcessorArchitecture="x64" />

  <Properties>
    <DisplayName>{escape(env("MSIX_DISPLAY_NAME"))}</DisplayName>
    <PublisherDisplayName>{escape(env("MSIX_PUBLISHER_DISPLAY"))}</PublisherDisplayName>
    <Logo>Assets\\StoreLogo.png</Logo>
    <Description>{escape(env("MSIX_DESCRIPTION"))}</Description>
  </Properties>

  <Dependencies>
    <TargetDeviceFamily Name="Windows.Desktop" MinVersion="10.0.17763.0" MaxVersionTested="10.0.26100.0" />
  </Dependencies>

  <Resources>
    <Resource Language="en-us" />
  </Resources>

  <Applications>
    <Application Id="PasMemberSort" Executable={exe} EntryPoint="Windows.FullTrustApplication">
      <uap:VisualElements
        DisplayName={q(env("MSIX_DISPLAY_NAME"))}
        Description={q(env("MSIX_DESCRIPTION"))}
        BackgroundColor="transparent"
        Square150x150Logo="Assets\\Square150x150Logo.png"
        Square44x44Logo="Assets\\Square44x44Logo.png">
        <uap:DefaultTile Wide310x150Logo="Assets\\Wide310x150Logo.png" />
      </uap:VisualElements>
      <Extensions>
        <uap5:Extension Category="windows.appExecutionAlias" Executable={exe} EntryPoint="Windows.FullTrustApplication">
          <uap5:AppExecutionAlias>
            <uap5:ExecutionAlias Alias={exe} />
          </uap5:AppExecutionAlias>
        </uap5:Extension>
      </Extensions>
    </Application>
  </Applications>

  <Capabilities>
    <rescap:Capability Name="runFullTrust" />
  </Capabilities>
</Package>
'''


CONTENT_TYPES = '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="exe" ContentType="application/x-msdownload" />
  <Default Extension="png" ContentType="image/png" />
  <Override PartName="/AppxManifest.xml" ContentType="application/vnd.ms-appx.manifest+xml" />
  <Override PartName="/AppxBlockMap.xml" ContentType="application/vnd.ms-appx.blockmap+xml" />
</Types>
'''


def blockmap(files):
    out = ['<?xml version="1.0" encoding="UTF-8" standalone="yes"?>',
           '<BlockMap xmlns="http://schemas.microsoft.com/appx/2010/blockmap" '
           'HashMethod="http://www.w3.org/2001/04/xmlenc#sha256">']
    for name, data in files:
        lfh = 30 + len(name.encode("utf-8"))  # local file header: no extra field, no data descriptor
        out.append(f'  <File Name={quoteattr(name.replace("/", chr(92)))} Size="{len(data)}" LfhSize="{lfh}">')
        for i in range(0, len(data), BLOCK):
            h = base64.b64encode(hashlib.sha256(data[i:i + BLOCK]).digest()).decode()
            out.append(f'    <Block Hash="{h}" />')
        out.append("  </File>")
    out.append("</BlockMap>")
    return "\n".join(out).encode("utf-8")


def cmd_msix(exe, logo_png, out):
    from PIL import Image
    src = Image.open(logo_png).convert("RGBA")
    files = [(EXE_NAME, open(exe, "rb").read())]
    files.append(("Assets/StoreLogo.png", logo(src, 50, 50, 0.96)))
    files.append(("Assets/Square44x44Logo.png", logo(src, 44, 44, 0.92)))
    files.append(("Assets/Square150x150Logo.png", logo(src, 150, 150, 0.70)))
    files.append(("Assets/Wide310x150Logo.png", logo(src, 310, 150, 0.70)))
    for t in (16, 24, 32, 48, 256):
        files.append((f"Assets/Square44x44Logo.targetsize-{t}_altform-unplated.png",
                      logo(src, t, t, 0.96)))
    files.append(("AppxManifest.xml", manifest().encode("utf-8")))

    stamp = time.gmtime(max(os.path.getmtime(exe), 315532800))[:6]  # ZIP dates start in 1980
    bm = blockmap(files)
    tmp = out + ".part"
    with zipfile.ZipFile(tmp, "w", zipfile.ZIP_STORED) as z:
        def add(name, data):
            zi = zipfile.ZipInfo(name, date_time=stamp)
            zi.compress_type = zipfile.ZIP_STORED
            zi.create_system = 0
            z.writestr(zi, data)
        for name, data in files:
            add(name, data)
        add("AppxBlockMap.xml", bm)
        add("[Content_Types].xml", CONTENT_TYPES.encode("utf-8"))

    # Check that every local header is exactly the size the block map
    # promises (no extra field, no data descriptor).
    with zipfile.ZipFile(tmp) as z:
        for zi in z.infolist():
            if zi.extra or zi.flag_bits & 0x08 or zi.compress_type != zipfile.ZIP_STORED:
                os.remove(tmp)
                sys.exit(f"helper: {zi.filename} was not stored as the block map requires")
        if z.testzip() is not None:
            os.remove(tmp)
            sys.exit("helper: the MSIX failed its ZIP integrity test")
    os.replace(tmp, out)


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    cmd, args = sys.argv[1], sys.argv[2:]
    table = {"icon": (cmd_icon, 2), "metainfo": (cmd_metainfo, 1),
             "zsync-url": (cmd_zsync_url, 2), "msix": (cmd_msix, 3)}
    if cmd not in table or len(args) != table[cmd][1]:
        sys.exit(__doc__)
    table[cmd][0](*args)


main()
PYEOF

py() { python3 -I "$HELPER" "$@"; }

# ---- Publish (--publish): the GitLab release --------------------------------

if (( PUBLISH )); then
    V="$BUILD_VERSION"
    [[ "$V" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] \
        || die "Version \"$V\" must have four numeric parts, e.g. 1.0.7.0."
    have curl || die "curl is not installed."
    have jq || die "jq is not installed (on Debian/Ubuntu: sudo apt install jq)."
    have git || die "git is not installed."
    [[ -d src/.git || -f src/.git ]] || die "src is not a git repository."

    GL_HOST="${REPO_URL%%/*}//$(cut -d/ -f3 <<< "$REPO_URL")"
    GL_PATH="${REPO_URL#"$GL_HOST"/}"
    GL_API="$GL_HOST/api/v4/projects/$(jq -rn --arg p "$GL_PATH" '$p|@uri')"

    # The files to link: those committed in src/releases for this version.
    ASSETS=("$APP_NAME-$V-x86_64.AppImage" "$APP_NAME-$V-x86_64.AppImage.zsync"
            "$APP_NAME-$V-win64.zip" "$APP_NAME-$V-SHA256SUMS.txt")
    # The installer, when this version has one (it needs Wine to build).
    if git -C src ls-files --error-unmatch -- "releases/$APP_NAME-$V-setup-win64.exe" >/dev/null 2>&1; then
        ASSETS=("${ASSETS[@]:0:3}" "$APP_NAME-$V-setup-win64.exe" "${ASSETS[@]:3}")
    fi
    for A in "${ASSETS[@]}"; do
        git -C src ls-files --error-unmatch -- "releases/$A" >/dev/null 2>&1 \
            || die "src/releases/$A is not committed -- package, copy it there and commit first."
    done
    git -C src diff --quiet HEAD -- releases/ pasmembersort.lpi \
        || die "src/releases or src/pasmembersort.lpi has uncommitted changes -- commit them first."
    SHA="$(git -C src rev-parse HEAD)"
    LPI_V="$(sed -n 's/.*<\(MajorVersionNr\|MinorVersionNr\|RevisionNr\|BuildNr\) Value="\([0-9]*\)".*/\1 \2/p' src/pasmembersort.lpi \
             | awk '{v[$1]=$2} END {printf "%d.%d.%d.%d", v["MajorVersionNr"], v["MinorVersionNr"], v["RevisionNr"], v["BuildNr"]}')"
    [[ "$LPI_V" == "$V" ]] || die "src/pasmembersort.lpi at HEAD is version $LPI_V, not $V."
    (cd src/releases && sha256sum --quiet -c "$APP_NAME-$V-SHA256SUMS.txt" --ignore-missing) \
        || die "The files in src/releases do not match $APP_NAME-$V-SHA256SUMS.txt."

    # The token goes to curl in a header file only it reads, never on a
    # command line (where other users could see it) or in the output.
    TOKEN="${GITLAB_TOKEN:-}"
    if [[ -z "$TOKEN" ]]; then
        TOKEN_FILE="${GITLAB_TOKEN_FILE:-token.txt}"
        [[ -r "$TOKEN_FILE" ]] || die "No GitLab token: set GITLAB_TOKEN, or put it in $TOKEN_FILE."
        TOKEN="$(tr -d ' \t\r\n' < "$TOKEN_FILE")"
    fi
    [[ -n "$TOKEN" ]] || die "The GitLab token is empty."
    HDR="$WORK/auth-header"
    (umask 077; printf 'PRIVATE-TOKEN: %s\n' "$TOKEN" > "$HDR")
    unset TOKEN

    # api METHOD PATH [JSON]: the response body goes to $WORK/api.json,
    # the HTTP status to stdout.
    api() {
        local args=(-sS -o "$WORK/api.json" -w '%{http_code}' -X "$1" -H @"$HDR")
        [[ $# -ge 3 ]] && args+=(-H 'Content-Type: application/json' --data-binary "$3")
        curl "${args[@]}" "$GL_API$2" || echo "000"
    }
    api_fail() { die "$1 (HTTP $2): $(jq -r '.message // .error // . | tostring' "$WORK/api.json" 2>/dev/null | head -c 400)"; }

    echo "===== Publishing GitLab release $V of $GL_PATH ====="
    CODE="$(api GET "")"
    case "$CODE" in
        200) ;;
        401) api_fail "GitLab rejected the token -- is it valid, unexpired, with the api scope?" "$CODE" ;;
        *)   api_fail "Could not read project $GL_PATH" "$CODE" ;;
    esac

    CODE="$(api GET "/repository/commits/$SHA")"
    [[ "$CODE" == 200 ]] || die "Commit ${SHA:0:8} (src HEAD) is not on GitLab yet -- push it first."

    # The tag: created at src HEAD, or kept if it already points there.
    CODE="$(api GET "/repository/tags/$(jq -rn --arg t "$V" '$t|@uri')")"
    if [[ "$CODE" == 200 ]]; then
        TAG_SHA="$(jq -r '.commit.id' "$WORK/api.json")"
        [[ "$TAG_SHA" == "$SHA" ]] || die "Tag $V already exists on GitLab at ${TAG_SHA:0:8}, not at src HEAD ${SHA:0:8}."
        echo "Tag $V: already at ${SHA:0:8}."
    elif [[ "$CODE" == 404 ]] && (( DRY )); then
        echo "Tag $V: would be created at ${SHA:0:8}."
    elif [[ "$CODE" == 404 ]]; then
        CODE="$(api POST "/repository/tags" "$(jq -n --arg t "$V" --arg r "$SHA" '{tag_name:$t, ref:$r}')")"
        [[ "$CODE" == 201 ]] || api_fail "Could not create tag $V" "$CODE"
        echo "Tag $V: created at ${SHA:0:8}."
    else
        api_fail "Could not look up tag $V" "$CODE"
    fi

    # The notes: src/release-notes/pasmembersort-VERSION-notes.md, else
    # release-notes-VERSION.md, else the tagged commit's message without
    # its subject line and trailers.
    NOTES_FILE=""
    for F in "src/release-notes/pasmembersort-$V-notes.md" "release-notes-$V.md"; do
        if [[ -z "$NOTES_FILE" && -f "$F" ]]; then NOTES_FILE="$F"; fi
    done
    if [[ -n "$NOTES_FILE" ]]; then
        NOTES="$(cat -- "$NOTES_FILE")"
        echo "Notes: from $NOTES_FILE."
    else
        NOTES="$(git -C src log -1 --format=%b "$SHA" | grep -v -E '^(Co-Authored-By|Signed-off-by):' \
                 | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}')"
        echo "Notes: from the message of commit ${SHA:0:8} (no notes file for $V found)."
    fi

    CODE="$(api GET "/releases/$(jq -rn --arg t "$V" '$t|@uri')")"
    if [[ "$CODE" == 200 ]]; then
        echo "Release $V: already exists -- adding any missing links."
    elif [[ "$CODE" == 404 ]] && (( DRY )); then
        echo "Release $V: would be created, titled \"$V\", with these notes:"
        sed 's/^/    | /' <<< "$NOTES"
        printf '{}' > "$WORK/api.json"
    elif [[ "$CODE" == 404 ]]; then
        CODE="$(api POST "/releases" "$(jq -n --arg t "$V" --arg n "$V" --arg d "$NOTES" \
                '{tag_name:$t, name:$n, description:$d}')")"
        if [[ "$CODE" != 201 ]] && grep -q 'must contain components' "$WORK/api.json" 2>/dev/null; then
            die "GitLab refused the release: the project is marked as a CI/CD Catalog project," \
                "so every release must hold CI/CD components (a templates/ folder)." \
                "Turn it off in Settings -> General -> Visibility, project features," \
                "permissions -> \"CI/CD Catalog project\", save, and run this again" \
                "(the tag already made is kept and reused)."
        fi
        [[ "$CODE" == 201 ]] || api_fail "Could not create release $V" "$CODE"
        echo "Release $V: created."
    else
        api_fail "Could not look up release $V" "$CODE"
    fi
    EXISTING="$(jq -r '.assets.links[]?.name' "$WORK/api.json" 2>/dev/null || true)"

    # The links: each file as committed at the tag. The AppImage and its
    # .zsync also get the version-free filepath behind the permalink.
    for A in "${ASSETS[@]}"; do
        if grep -qxF -- "$A" <<< "$EXISTING"; then
            echo "Link $A: already there."
            continue
        fi
        URL="$REPO_URL/-/raw/$V/releases/$A?inline=false"
        case "$A" in
            *.AppImage)       DAP="/$APP_NAME-x86_64.AppImage" ;;
            *.AppImage.zsync) DAP="/$APP_NAME-x86_64.AppImage.zsync" ;;
            *)                DAP="" ;;
        esac
        TYPE=other
        [[ "$A" == *.AppImage || "$A" == *.zip ]] && TYPE=package
        [[ "$A" == *.exe ]] && TYPE=package
        BODY="$(jq -n --arg n "$A" --arg u "$URL" --arg d "$DAP" --arg t "$TYPE" \
                '{name:$n, url:$u, link_type:$t} + (if $d == "" then {} else {direct_asset_path:$d} end)')"
        if (( DRY )); then
            echo "Link $A${DAP:+ (filepath $DAP)}: would be added -> $URL"
            continue
        fi
        CODE="$(api POST "/releases/$(jq -rn --arg t "$V" '$t|@uri')/assets/links" "$BODY")"
        [[ "$CODE" == 201 ]] || api_fail "Could not link $A" "$CODE"
        echo "Link $A${DAP:+ (filepath $DAP)}: added."
    done
    rm -f -- "$HDR"
    if (( DRY )); then
        echo
        echo "Dry run: nothing was changed on GitLab. Without --dry-run the permalinks"
        echo "$STABLE_APPIMAGE_URL(.zsync)"
        echo "would then be downloaded and compared with src/releases."
        exit 0
    fi

    # Check, as an anonymous user would: the permalinks behind the
    # AppImage's update information serve exactly the committed files.
    echo "===== Checking the permalinks ====="
    CHECK_OK=1
    for PAIR in "$STABLE_APPIMAGE_URL.zsync|$APP_NAME-$V-x86_64.AppImage.zsync" \
                "$STABLE_APPIMAGE_URL|$APP_NAME-$V-x86_64.AppImage"; do
        URL="${PAIR%%|*}"; A="${PAIR#*|}"
        if curl -sSfL -o "$WORK/check" -- "$URL" && cmp -s -- "$WORK/check" "src/releases/$A"; then
            echo "OK: $URL serves $A."
        else
            warn "$URL does not serve src/releases/$A (yet?). If the project or its" \
                 "releases are not public, anonymous updaters cannot reach it either."
            CHECK_OK=0
        fi
    done
    echo
    echo "Release: $REPO_URL/-/releases/$V"
    (( CHECK_OK )) || exit 1
    exit 0
fi

# ---- Find the files ----------------------------------------------------------

have python3 || die "python3 is not installed."
python3 -c 'import PIL' 2>/dev/null || die \
    "Python's Pillow library is not installed (on Debian/Ubuntu: sudo apt install python3-pil)." \
    "It makes the icon sizes for the AppImage and the logos for the MSIX."

# ---- Build (the default; skipped with --nobuild) ----------------------------

if (( BUILD )); then
    PROJECT="src/pasmembersort.lpi"
    [[ -f "$PROJECT" ]] || die "No $PROJECT here -- run this from the folder that holds src and AppDir."

    # The version: four parts, the 4th 0 and each at most 65535 (Store
    # rules), and not below the last MSIX built (Partner Center rejects
    # a lower one).
    [[ "$BUILD_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] \
        || die "Version \"$BUILD_VERSION\" must have four numeric parts, e.g. 1.0.7.0."
    IFS=. read -r BV1 BV2 BV3 BV4 <<< "$BUILD_VERSION"
    [[ "$BV4" == "0" ]] || die "Version $BUILD_VERSION must end in .0 (Microsoft Store rule):" \
        "raise the 3rd part instead, e.g. $BV1.$BV2.$((BV3 + 1)).0."
    (( BV1 <= 65535 && BV2 <= 65535 && BV3 <= 65535 )) \
        || die "Version $BUILD_VERSION has a part above 65535."
    BUILD_LAST="$MSIX_FIRST_STORE_VERSION"
    if [[ -f .msix-last-version ]]; then
        READ_LAST="$(head -n1 -- .msix-last-version)"
        is_version "$READ_LAST" && BUILD_LAST="$READ_LAST"
    fi
    version_lt "$BUILD_VERSION" "$BUILD_LAST" \
        && die "Version $BUILD_VERSION is lower than $BUILD_LAST, already packaged for the Store."

    # lazbuild: fpcupdeluxe's (which has the Win64 cross-compiler) with
    # its own config folder, else whichever is on the PATH.
    LAZBUILD="${LAZBUILD:-}"
    if [[ -z "$LAZBUILD" ]]; then
        for CAND in "$HOME/fpcupdeluxe/fpcupdeluxe/lazarus/lazbuild" "$(command -v lazbuild || true)"; do
            if [[ -n "$CAND" && -x "$CAND" ]]; then LAZBUILD="$CAND"; break; fi
        done
    fi
    [[ -n "$LAZBUILD" && -x "$LAZBUILD" ]] || die "lazbuild not found: set LAZBUILD=/path/to/lazbuild."
    LAZARUS_PCP="${LAZARUS_PCP:-}"
    if [[ -z "$LAZARUS_PCP" && -d "$(dirname -- "$LAZBUILD")/../config_lazarus" ]]; then
        LAZARUS_PCP="$(cd -- "$(dirname -- "$LAZBUILD")/../config_lazarus" && pwd)"
    fi

    # A running Lazarus keeps the project options in memory and may save
    # them over the version written below.
    if pgrep -x lazarus >/dev/null 2>&1 || pgrep -x startlazarus >/dev/null 2>&1; then
        warn "Lazarus is running. If it has $PROJECT open, close the project (or" \
             "reload it when Lazarus offers) before saving it there, or Lazarus" \
             "may write the old version back."
    fi

    # The installed pasmembersort that sorts these sources before the build.
    SORTER=""
    if (( SORT )); then
        SORTER="${PASMEMBERSORT:-$(command -v pasmembersort || true)}"
        [[ -z "$SORTER" && -x "$HOME/.local/bin/pasmembersort" ]] && SORTER="$HOME/.local/bin/pasmembersort"
        if [[ -z "$SORTER" || ! -x "$SORTER" ]]; then
            warn "pasmembersort not found (set PASMEMBERSORT): building the sources unsorted and unformatted."
            SORTER=""
        fi
    fi
    SORT_FILES=()
    for F in src/*.pas src/*.pp src/*.lpr; do
        [[ -f "$F" ]] && SORT_FILES+=("$F")
    done

    if (( DRY )); then
        echo "Dry run -- nothing changed. Without --dry-run this would:"
        if [[ -n "$SORTER" ]]; then
            echo "  * sort and format the sources in place with $SORTER; it reports:"
            "$SORTER" --dry-run "--jcf-settings=$JCF_SETTINGS" "${SORT_FILES[@]}" 2>&1 \
                | grep -E 'would sort|Not formatted|^Note: |^Done' | sed 's/^/      /' || true
        fi
        echo "  * set version $BUILD_VERSION in $PROJECT (automatic build numbers off)"
        echo "  * build the Linux and Windows modes with $LAZBUILD${LAZARUS_PCP:+ --pcp=$LAZARUS_PCP}"
        echo "  * copy src/releases/pasmembersort to AppDir/usr/bin"
        echo "  * package $APP_NAME-$BUILD_VERSION-x86_64.AppImage (+ .zsync)," \
             "$APP_NAME-$BUILD_VERSION-win64.zip, $APP_NAME-$BUILD_VERSION-setup-win64.exe," \
             "$APP_NAME-$BUILD_VERSION-win64.msix and" \
             "$APP_NAME-$BUILD_VERSION-SHA256SUMS.txt"
        echo "  * move all but the MSIX into src/releases, removing other versions' downloads there"
        echo "  * update src/README.md:"
        README_VERSION="$BUILD_VERSION" update_readme src/README.md \
            "$APP_NAME-$BUILD_VERSION"-{x86_64.AppImage,x86_64.AppImage.zsync,win64.zip,setup-win64.exe,SHA256SUMS.txt} \
            | sed 's/^/      /'
        exit 0
    fi

    if [[ -n "$SORTER" ]]; then
        echo "===== Sorting and formatting the sources with $SORTER ====="
        "$SORTER" --in-place "--jcf-settings=$JCF_SETTINGS" "${SORT_FILES[@]}" \
            || die "pasmembersort failed on the sources."
        echo
    fi

    echo "===== Setting version $BUILD_VERSION in $PROJECT ====="
    # Rewrites the version numbers inside <VersionInfo> and turns off
    # "Automatically increment build number", so both modes get exactly
    # this version. Everything else in the file is kept byte for byte.
    BUILD_VERSION="$BUILD_VERSION" python3 -I - "$PROJECT" <<'PYEOF'
import os, re, sys
path = sys.argv[1]
with open(path, encoding='utf-8', newline='') as f:
    text = f.read()
m = re.search(r'(?s)(<VersionInfo>)(.*?)(\n[ \t]*</VersionInfo>)', text)
if not m:
    sys.exit(f'{path}: no <VersionInfo> section (enable Project Options -> Version Info).')
body = m.group(2)
nl = '\r\n' if '\r\n' in body else '\n'
indent = re.search(r'\n([ \t]*)<', body).group(1)
tags = ('AutoIncrementBuild', 'MajorVersionNr', 'MinorVersionNr', 'RevisionNr', 'BuildNr')
for t in tags:
    body = re.sub(r'\r?\n[ \t]*<' + t + r' Value="[^"]*"/>', '', body)
parts = os.environ['BUILD_VERSION'].split('.')
new = ''.join(f'{nl}{indent}<{t} Value="{v}"/>' for t, v in
              zip(tags, ['False'] + parts))
anchor = re.search(r'\r?\n[ \t]*<UseVersionInfo [^>]*/>', body)
pos = anchor.end() if anchor else 0
body = body[:pos] + new + body[pos:]
with open(path, 'w', encoding='utf-8', newline='') as f:
    f.write(text[:m.start(2)] + body + text[m.end(2):])
PYEOF

    for MODE in Linux Windows; do
        echo "===== Building the $MODE mode with lazbuild ====="
        "$LAZBUILD" ${LAZARUS_PCP:+--pcp="$LAZARUS_PCP"} --build-all --build-mode="$MODE" "$PROJECT" \
            || die "lazbuild failed for the $MODE mode."
        echo
    done

    # postbuild.sh copies the Linux executable into AppDir when Lazarus
    # runs it; copy it here as well, so AppDir always holds this build.
    [[ -x src/releases/pasmembersort ]] || die "The Linux build left no src/releases/pasmembersort."
    mkdir -p -- AppDir/usr/bin 2>/dev/null || true
    cp -f -- src/releases/pasmembersort AppDir/usr/bin/pasmembersort
fi

if [[ -x AppDir/bin/pasmembersort && ! -x AppDir/usr/bin/pasmembersort ]]; then
    die "pasmembersort is in AppDir/bin; move it to AppDir/usr/bin." \
        "linuxdeploy's AppRun and AppImageHub's checks expect usr/bin."
fi
EXE="AppDir/usr/bin/pasmembersort"
[[ -x "$EXE" ]] || die "No pasmembersort executable found in AppDir/usr/bin."

RELEASES=""
for CAND in ../src/releases src/releases; do
    if [[ -d "$CAND" ]]; then RELEASES="$CAND"; break; fi
done
SRC="${RELEASES:+$(dirname -- "$RELEASES")}"

if (( DRY )); then
    DRY_V="$(QT_QPA_PLATFORM=offscreen "$EXE" --version 2>/dev/null | awk 'NR==1 {print $2}')"
    echo "Dry run -- nothing changed. Without --dry-run this would package:"
    echo "  * $EXE, version $DRY_V, as $APP_NAME-$DRY_V-x86_64.AppImage (+ .zsync)"
    DRY_WIN="${RELEASES:+$RELEASES/pasmembersort.exe}"
    if [[ -n "$DRY_WIN" && -f "$DRY_WIN" ]]; then
        DRY_WV="$(pe_version "$DRY_WIN" || echo "?")"
        echo "  * $DRY_WIN, version $DRY_WV, as $APP_NAME-$DRY_WV-win64.zip, -setup-win64.exe and .msix"
        [[ "$DRY_WV" == "$DRY_V" ]] || warn "The two executables carry different versions."
    else
        echo "  * no pasmembersort.exe in src/releases: no zip, installer or MSIX"
    fi
    echo "  * $APP_NAME-$DRY_V-SHA256SUMS.txt"
    echo "  * move all but the MSIX into ${RELEASES:-src/releases}, removing other versions' downloads there"
    echo "  * update the version numbers in README.md"
    exit 0
fi

DOCS=""
for CAND in ${SRC:+"$SRC/docs"} ../docs docs; do
    if [[ -d "$CAND" ]]; then DOCS="$CAND"; break; fi
done

# The icon: the largest image in the program's .ico, else the 64x64 logo.
ICON_SRC=""
for CAND in ${SRC:+"$SRC/pasmembersort.ico"} ${DOCS:+"$DOCS/Sort_01_64.png"} \
            pasmembersort.ico Sort_01_64.png; do
    if [[ -f "$CAND" ]]; then ICON_SRC="$CAND"; break; fi
done
[[ -n "$ICON_SRC" ]] || die \
    "No icon found: looked for pasmembersort.ico in src and Sort_01_64.png in docs."

# ---- linuxdeploy, run without FUSE -------------------------------------------

LINUXDEPLOY_AI="$(command -v linuxdeploy-x86_64.AppImage || true)"
[[ -n "$LINUXDEPLOY_AI" ]] || die \
    "linuxdeploy-x86_64.AppImage is not on your PATH." \
    "Get it from https://github.com/linuxdeploy/linuxdeploy/releases and chmod +x it."
LINUXDEPLOY_AI="$(readlink -f -- "$LINUXDEPLOY_AI")"

have unsquashfs || die \
    "unsquashfs is not installed (on Debian/Ubuntu: sudo apt install squashfs-tools)."

CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/pasmembersort-bundle"
LD_DIR="$CACHE/linuxdeploy"
LD_STAMP="$LD_DIR/.extracted-from"

# Extract when there is no cached copy, or when the cached copy came from
# a different or older linuxdeploy-x86_64.AppImage.
if [[ ! -x "$LD_DIR/AppRun" || ! -f "$LD_STAMP" \
      || "$(cat -- "$LD_STAMP")" != "$LINUXDEPLOY_AI" \
      || "$LINUXDEPLOY_AI" -nt "$LD_STAMP" ]]; then
    echo "===== Extracting $LINUXDEPLOY_AI (one time) ====="
    mkdir -p -- "$CACHE"
    rm -rf -- "$LD_DIR"
    TMP_EXTRACT="$(mktemp -d -- "$CACHE/extract.XXXXXX")"
    # Unpacked here, never executed, so neither FUSE nor AppImageLauncher
    # is involved.
    if ! unpack_appimage "$LINUXDEPLOY_AI" "$TMP_EXTRACT/root"; then
        rm -rf -- "$TMP_EXTRACT"
        die "Could not unpack $LINUXDEPLOY_AI." \
            "If unsquashfs reported an unknown compression, update squashfs-tools," \
            "or download linuxdeploy again (the file may be damaged)."
    fi
    [[ -x "$TMP_EXTRACT/root/AppRun" ]] || {
        rm -rf -- "$TMP_EXTRACT"
        die "Unpacking $LINUXDEPLOY_AI produced no AppRun."
    }
    mv -- "$TMP_EXTRACT/root" "$LD_DIR"
    rmdir -- "$TMP_EXTRACT"
    printf '%s' "$LINUXDEPLOY_AI" > "$LD_STAMP"
    echo
fi

# Any AppImage that linuxdeploy starts in turn (plugins, appimagetool)
# extracts itself to a temp folder instead of mounting through FUSE.
export APPIMAGE_EXTRACT_AND_RUN=1

# ---- Linux: version ----------------------------------------------------------

# offscreen: the Qt build needs no display just to print its version
# (this also silences Qt's "Ignoring XDG_SESSION_TYPE=wayland" warning).
exe_version() {
    QT_QPA_PLATFORM=offscreen "$1" --version 2>/dev/null | awk 'NR==1 {print $2}'
}
VERSION="$(exe_version "$EXE")"
is_version "$VERSION" || die "Could not read the version from $EXE (got \"$VERSION\")."
if (( BUILD )) && [[ "$VERSION" != "$BUILD_VERSION" ]]; then
    die "$EXE reports version $VERSION, not $BUILD_VERSION as built." \
        "Check Project Options -> Version Info in $PROJECT."
fi

# Warn if AppDir holds an older build than the one in releases. The files
# themselves are not compared: linuxdeploy rewrites the AppDir copy (its
# rpath) on every run, so after the first bundle they never match byte
# for byte. A different version, or a releases build newer than the
# AppDir copy (postbuild.sh not run since the last build), is the sign.
if [[ -n "$RELEASES" && -x "$RELEASES/pasmembersort" ]]; then
    RELVERSION="$(exe_version "$RELEASES/pasmembersort")"
    if [[ "$RELVERSION" != "$VERSION" ]]; then
        warn "$EXE is version $VERSION, but $RELEASES/pasmembersort is" \
             "version $RELVERSION -- is AppDir up to date?"
    elif [[ "$RELEASES/pasmembersort" -nt "$EXE" ]]; then
        warn "$RELEASES/pasmembersort is newer than $EXE -- is AppDir up to date?"
    fi
fi

# ---- Linux: desktop file, icon and AppStream metainfo ------------------------

echo "===== Preparing AppImageHub metadata for $APP_ID ====="

# Desktop files and metainfo left in AppDir by earlier bundles (under
# other names) would be bundled too and confuse AppImageHub's checks:
# move them out, into AppDir.stale, rather than delete them.
STALE_DIR="AppDir.stale"
move_stale() {
    local f
    for f in "$@"; do
        [[ -e "$f" || -L "$f" ]] || continue
        case "$(basename -- "$f")" in
            "$APP_ID.desktop"|"$APP_ID.appdata.xml") continue ;;
        esac
        mkdir -p -- "$STALE_DIR"
        mv -f -- "$f" "$STALE_DIR/"
        echo "Moved stale $f to $STALE_DIR/"
    done
}
shopt -s nullglob
move_stale AppDir/*.desktop AppDir/usr/share/applications/*.desktop \
           AppDir/usr/share/metainfo/*.xml
shopt -u nullglob

ICON_DIR="$WORK/icon"
mkdir -p -- "$ICON_DIR"
ICON_PNG="$ICON_DIR/$APP_NAME.png"
ICON_SIZE="$(py icon "$ICON_SRC" "$ICON_PNG")"
echo "Icon: ${ICON_SIZE}x${ICON_SIZE}, from $ICON_SRC"
[[ "$ICON_SIZE" -ge 64 ]] || warn \
    "The icon is only ${ICON_SIZE}x${ICON_SIZE}; AppImageHub and software centres want 64x64 or more."

DESKTOP="$WORK/$APP_ID.desktop"
cat > "$DESKTOP" <<EOF
[Desktop Entry]
Type=Application
Name=$APP_NAME
GenericName=Pascal Source Sorter
Comment=Alphabetize the members of Object Pascal class and record declarations
Exec=$APP_NAME
Icon=$APP_NAME
Terminal=true
Categories=Development;ConsoleOnly;
Keywords=Pascal;FreePascal;Lazarus;Delphi;sort;refactor;
EOF

if have desktop-file-validate; then
    desktop-file-validate "$DESKTOP" || die "The desktop file failed desktop-file-validate."
else
    echo "NOTE: desktop-file-validate is not installed (desktop-file-utils);" \
         "AppImageHub runs it, so install it to check here first."
fi

METAINFO_DIR="AppDir/usr/share/metainfo"
METAINFO="$METAINFO_DIR/$APP_ID.appdata.xml"
mkdir -p -- "$METAINFO_DIR"
APP_ID="$APP_ID" APP_NAME="$APP_NAME" REPO_URL="$REPO_URL" \
REPO_BRANCH="$REPO_BRANCH" DEVELOPER_ID="$DEVELOPER_ID" \
DEVELOPER_NAME="$DEVELOPER_NAME" VERSION="$VERSION" BUGTRACKER_URL="$BUGTRACKER_URL" \
RELEASE_DATE="$(file_date "$EXE")" DOCS_DIR="$DOCS" SCREENSHOTS="$SCREENSHOTS" \
    py metainfo "$METAINFO" > "$WORK/screenshots.txt" \
    || die "Could not write $METAINFO."
mapfile -t SHOTS < "$WORK/screenshots.txt"
if [[ ${#SHOTS[@]} -eq 0 ]]; then
    warn "No screenshots found${DOCS:+ in $DOCS} -- the metainfo has none." \
         "AppImageHub will show only its own screenshot of the program."
else
    echo "Screenshots: ${SHOTS[*]}"
fi

if have appstreamcli; then
    # The same check, links and all, that appimagetool runs inside
    # linuxdeploy (where a failure stops the build) and that AppImageHub
    # runs again -- done here first, so a broken link is caught before
    # linuxdeploy starts.
    appstreamcli validate --explain "$METAINFO" || die \
        "$METAINFO failed appstreamcli validate." \
        "A screenshot-image-not-found or url-not-reachable warning means GitLab" \
        "does not serve that address to someone who is not signed in: commit and" \
        "push the screenshot (the name must match, including upper/lower case)," \
        "or check that the page is public. Leave a screenshot out with SCREENSHOTS," \
        "and the bug tracker link with BUGTRACKER_URL=\"\"."
else
    echo "NOTE: appstreamcli is not installed (appstream); AppImageHub runs it," \
         "so install it to check here first."
fi
echo

# ---- Linux: AppImage ---------------------------------------------------------

APPIMAGE="$APP_NAME-$VERSION-x86_64.AppImage"
echo "===== Packaging $EXE, version $VERSION, as $APPIMAGE ====="

rm -f -- "$APPIMAGE" "$APPIMAGE.zsync"
# linuxdeploy names its output after LINUXDEPLOY_OUTPUT_VERSION, and its
# appimage plugin embeds LDAI_UPDATE_INFORMATION and writes the .zsync
# file (the older name, UPDATE_INFORMATION, now draws a warning).
unset UPDATE_INFORMATION
if [[ -n "$UPDATE_INFO" ]]; then
    export LDAI_UPDATE_INFORMATION="$UPDATE_INFO"
else
    unset LDAI_UPDATE_INFORMATION
fi
LINUXDEPLOY_OUTPUT_VERSION="$VERSION" ARCH=x86_64 "$LD_DIR/AppRun" \
    --appdir ./AppDir \
    --desktop-file "$DESKTOP" \
    --icon-file "$ICON_PNG" \
    --output appimage

[[ -f "$APPIMAGE" ]] || die \
    "linuxdeploy finished, but $APPIMAGE was not created -- check its output above."
chmod +x -- "$APPIMAGE"
OUTPUTS=("$APPIMAGE")
SUMS_VERSION="$VERSION"

# The .zsync names the AppImage relative to itself (the versioned file
# name); point it at the stable URL instead, so AppImageUpdate finds the
# file however GitLab redirects the permalink.
ZSYNC=""
SETUP_EXE=""
if [[ -n "$UPDATE_INFO" ]]; then
    if [[ -f "$APPIMAGE.zsync" ]]; then
        ZSYNC="$APPIMAGE.zsync"
        py zsync-url "$ZSYNC" "$STABLE_APPIMAGE_URL"
    else
        warn "No $APPIMAGE.zsync was created, so AppImageUpdate cannot update" \
             "this AppImage. Is zsyncmake or a recent appimagetool in use?"
    fi
fi

# AppImageHub requires the oldest supported Ubuntu LTS to run it: no
# bundled or bundling file may need a newer glibc than GLIBC_MAX.
if have readelf; then
    NEED="$(
        find AppDir -type f -print0 | while IFS= read -r -d '' F; do
            [[ "$(od -An -c -N 4 -- "$F" 2>/dev/null | tr -d ' ')" == '177ELF' ]] || continue
            readelf -W -V -- "$F" 2>/dev/null | grep -o 'GLIBC_[0-9][0-9.]*' || true
        done | sed 's/^GLIBC_//' | sort -uV | tail -n1
    )"
    if [[ -z "$NEED" ]]; then
        echo "glibc: not needed by anything in AppDir."
    elif version_lt "$GLIBC_MAX" "$NEED"; then
        warn "AppDir needs glibc $NEED, newer than $GLIBC_MAX (the oldest supported" \
             "Ubuntu LTS). AppImageHub's test will fail: build on an older system."
    else
        echo "glibc: needs $NEED at most (limit $GLIBC_MAX) -- OK."
    fi
else
    echo "NOTE: readelf is not installed (binutils); the glibc check was skipped."
fi
echo

# ---- Windows: zip and MSIX ---------------------------------------------------

WINEXE="${RELEASES:+$RELEASES/pasmembersort.exe}"
if [[ -z "$WINEXE" || ! -f "$WINEXE" ]]; then
    echo "NOTE: no pasmembersort.exe found in src/releases -- Windows zip, installer and MSIX skipped."
else
    have zip || die "The zip command is not installed (on Debian/Ubuntu: sudo apt install zip)."
    WINVERSION="$(pe_version "$WINEXE" || true)"
    is_version "$WINVERSION" || die "Could not read the version resource of $WINEXE."
    if (( BUILD )) && [[ "$WINVERSION" != "$BUILD_VERSION" ]]; then
        die "$WINEXE has version $WINVERSION, not $BUILD_VERSION as built."
    fi
    if [[ "$WINVERSION" != "$VERSION" ]]; then
        warn "$WINEXE is version $WINVERSION, the Linux executable is $VERSION." \
             "Each file is named after its own version. Untick \"Automatically" \
             "increment build number\" in Project Options -> Version Info so" \
             "both builds carry the same number."
    fi

    WINZIP="$APP_NAME-$WINVERSION-win64.zip"
    echo "===== Packaging $WINEXE, version $WINVERSION, as $WINZIP ====="
    rm -f -- "$WINZIP"
    # -j: store just "pasmembersort.exe", without the src/releases path;
    # -X: leave out Unix-only file attributes.
    zip -j -X -q "$WINZIP" "$WINEXE"
    zip -T -q "$WINZIP" >/dev/null || die "$WINZIP failed its own integrity test."
    OUTPUTS+=("$WINZIP")
    [[ "$WINVERSION" == "$VERSION" ]] || SUMS_VERSION="$VERSION+$WINVERSION"
    echo

    # The installer: Inno Setup's ISCC.exe, run under Wine.
    SETUP_BASE="$APP_NAME-$WINVERSION-setup-win64"
    ISS="${SRC:-src}/pasmembersort-setup.iss"
    WINE="${WINE:-wine}"
    export WINEPREFIX="${WINEPREFIX:-$HOME/.wine}"
    ISCC_EXE=""
    if [[ ! -f "$ISS" ]]; then
        echo "NOTE: no $ISS -- Windows installer skipped."
    elif ! have "$WINE"; then
        echo "NOTE: $WINE is not installed -- Windows installer skipped (it runs Inno Setup)."
    elif [[ "$(readlink -- "$WINEPREFIX/dosdevices/z:" 2>/dev/null || true)" != "/" ]]; then
        echo "NOTE: drive Z: in $WINEPREFIX does not map to / -- Windows installer skipped." \
             "Add it back with winecfg (Drives tab, Autodetect)."
    elif ! ISCC_EXE="$(find_iscc)"; then
        echo "NOTE: Inno Setup's ISCC.exe was not found in $WINEPREFIX -- Windows installer" \
             "skipped (set WINEPREFIX or ISCC)."
    else
        echo "===== Building $SETUP_BASE.exe with $(basename -- "$(dirname -- "$ISCC_EXE")") (Wine) ====="
        rm -f -- "$SETUP_BASE.exe"
        # The installer's own icon, made from the program's logo.
        SETUP_ICO="$WORK/setup.ico"
        python3 -I -c 'import sys; from PIL import Image
im = Image.open(sys.argv[1]).convert("RGBA")
im.save(sys.argv[2], sizes=[(s, s) for s in (16, 24, 32, 48, 64, 128, 256) if s <= max(im.size)] or [im.size])' \
            "$ICON_PNG" "$SETUP_ICO" || SETUP_ICO=""
        # /Q: errors only. WINEDEBUG=-all hides Wine's chatter; the DLL
        # overrides stop a first run from offering Wine Mono and Gecko.
        # The output goes to a log file: a wineserver that wine starts
        # stays running and keeps whatever it was given open, so piping
        # this script into another program would never finish.
        ISCC_LOG="$WORK/iscc.log"
        if ! WINEDEBUG=-all WINEDLLOVERRIDES='mscoree,mshtml=' \
                "$WINE" "$ISCC_EXE" /Q \
                "/O$(winpath .)" "/F$SETUP_BASE" \
                "/DPasmVersion=$WINVERSION" \
                "/DPasmExe=$(winpath "$WINEXE")" \
                "/DPasmRoot=$(winpath "$(dirname -- "$ISS")")" \
                ${SETUP_ICO:+"/DPasmIcon=$(winpath "$SETUP_ICO")"} \
                "$(winpath "$ISS")" < /dev/null > "$ISCC_LOG" 2>&1; then
            cat -- "$ISCC_LOG" >&2
            die "Inno Setup could not build $SETUP_BASE.exe -- see its messages above."
        fi
        [[ -f "$SETUP_BASE.exe" ]] || die "Inno Setup finished, but $SETUP_BASE.exe is missing."
        SETUP_EXE="$SETUP_BASE.exe"
        OUTPUTS+=("$SETUP_EXE")
        echo
    fi

    # The Store needs Major.Minor.Build.0, each part at most 65535.
    MSIX="$APP_NAME-$WINVERSION-win64.msix"
    IFS=. read -r V1 V2 V3 V4 EXTRA <<< "$WINVERSION"
    if [[ -n "${EXTRA:-}" || -z "${V4:-}" ]]; then
        warn "Version $WINVERSION does not have four parts -- MSIX skipped."
    elif [[ "$V4" != "0" ]]; then
        warn "Version $WINVERSION does not end in .0, which the Microsoft Store" \
             "requires -- MSIX skipped. Untick \"Automatically increment build" \
             "number\", set the 4th part to 0 and raise the 3rd part instead."
    elif (( V1 > 65535 || V2 > 65535 || V3 > 65535 )); then
        warn "Version $WINVERSION has a part above 65535 -- MSIX skipped."
    else
        echo "===== Packaging $WINEXE, version $WINVERSION, as $MSIX ====="
        LAST_FILE=".msix-last-version"
        LAST="$MSIX_FIRST_STORE_VERSION"
        if [[ -f "$LAST_FILE" ]]; then
            READ_LAST="$(head -n1 -- "$LAST_FILE")"
            is_version "$READ_LAST" && LAST="$READ_LAST"
        fi
        if version_lt "$WINVERSION" "$LAST"; then
            warn "MSIX version $WINVERSION is lower than $LAST, built before;" \
                 "Partner Center rejects a version lower than the one in the Store."
        elif [[ "$WINVERSION" == "$LAST" ]]; then
            echo "NOTE: version $WINVERSION was packaged before; Partner Center accepts" \
                 "it only if that package was never submitted."
        fi
        rm -f -- "$MSIX"
        MSIX_IDENTITY_NAME="$MSIX_IDENTITY_NAME" MSIX_PUBLISHER="$MSIX_PUBLISHER" \
        MSIX_PUBLISHER_DISPLAY="$MSIX_PUBLISHER_DISPLAY" \
        MSIX_DISPLAY_NAME="$MSIX_DISPLAY_NAME" MSIX_DESCRIPTION="$MSIX_DESCRIPTION" \
        MSIX_VERSION="$WINVERSION" \
            py msix "$WINEXE" "$ICON_PNG" "$MSIX"
        # makemsix (Microsoft's msix-packaging SDK) checks the block map
        # and manifest the same way Windows does, when it is installed.
        if have makemsix; then
            CHECK_DIR="$WORK/msix-check"
            makemsix unpack -p "$MSIX" -d "$CHECK_DIR" -ss >/dev/null \
                || die "makemsix could not unpack $MSIX -- the package is invalid."
            echo "makemsix: package unpacks and validates."
        fi
        printf '%s\n' "$WINVERSION" > "$LAST_FILE"
        OUTPUTS+=("$MSIX")
        echo "Unsigned, for Partner Center (the Store signs it). To sideload" \
             "it for testing, sign it first with a certificate whose subject" \
             "is $MSIX_PUBLISHER."
        echo
    fi
fi

# ---- AppImageHub data file ---------------------------------------------------

mkdir -p appimagehub
printf '%s\n' "$STABLE_APPIMAGE_URL" > "appimagehub/$APP_NAME"

# ---- Checksums ---------------------------------------------------------------

SUMS="$APP_NAME-$SUMS_VERSION-SHA256SUMS.txt"
sha256sum -- "${OUTPUTS[@]}" > "$SUMS"
# ---- Into src/releases -------------------------------------------------------

# The downloads move into src/releases, where they are committed and
# where --publish links them from; other versions' downloads there are
# removed (git shows them as deleted). The MSIX stays here: it goes to
# Partner Center, not into the repository.
MOVED=()
if [[ -n "$RELEASES" ]]; then
    echo "===== Moving the downloads into $RELEASES ====="
    KEEP=()
    for F in "$APPIMAGE" ${ZSYNC:+"$ZSYNC"} ${WINZIP:+"$WINZIP"} ${SETUP_EXE:+"$SETUP_EXE"} "$SUMS"; do
        [[ -f "$F" ]] || continue
        KEEP+=("$(basename -- "$F")")
    done
    for OLD in "$RELEASES/$APP_NAME"-*-x86_64.AppImage "$RELEASES/$APP_NAME"-*-x86_64.AppImage.zsync \
               "$RELEASES/$APP_NAME"-*-win64.zip "$RELEASES/$APP_NAME"-*-setup-win64.exe \
               "$RELEASES/$APP_NAME"-*-SHA256SUMS.txt; do
        [[ -f "$OLD" ]] || continue
        printf '%s\n' "${KEEP[@]}" | grep -qxF -- "$(basename -- "$OLD")" && continue
        rm -f -- "$OLD"
        echo "Removed $OLD"
    done
    for F in "${KEEP[@]}"; do
        mv -f -- "$F" "$RELEASES/$F"
        MOVED+=("$RELEASES/$F")
        echo "Moved $F"
    done
    (cd "$RELEASES" && sha256sum --quiet -c "$(basename -- "$SUMS")" --ignore-missing) \
        || die "The files moved into $RELEASES do not match $(basename -- "$SUMS")."
    echo
    echo "===== Updating $RELEASES/../README.md ====="
    README_VERSION="$VERSION" update_readme "$RELEASES/../README.md" "${KEEP[@]}"
    check_readme "$RELEASES/../README.md" "$RELEASES"
    echo
else
    warn "No src/releases folder found -- the downloads stay here."
    MOVED=("$APPIMAGE" ${ZSYNC:+"$ZSYNC"} ${WINZIP:+"$WINZIP"} ${SETUP_EXE:+"$SETUP_EXE"} "$SUMS")
fi

echo "===== Created ====="
for F in "${MOVED[@]}" ${MSIX:+"$MSIX"} "appimagehub/$APP_NAME"; do
    [[ -f "$F" ]] || continue
    printf '  %-58s %s\n' "$F" "$(du -h -- "$F" | cut -f1)"
done
echo
echo "Next:"
echo "  1. Look over the changes in src/README.md, then commit src/releases and push:"
echo "       git -C src add -A releases pasmembersort.lpi pasmembersort.res README.md '*.pas' '*.lpr'"
echo "  2. bash src/bundleme.sh --publish $VERSION   (try --dry-run first)"
[[ -z "${MSIX:-}" || ! -f "${MSIX:-}" ]] || \
echo "  3. Microsoft Store: submit $MSIX in Partner Center."
echo
echo "AppImageHub (once): submit appimagehub/$APP_NAME as data/$APP_NAME in a pull"
echo "                    request to https://github.com/AppImage/appimage.github.io"
