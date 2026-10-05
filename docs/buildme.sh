#!/bin/bash
#
# buildme.sh -- test-builds FPC (with make) and rebuilds the Lazarus IDE
# (with lazbuild, exactly as Tools -> Configure Build Lazarus does) from
# pasmembersort-sorted source trees, logging everything to
# <date>_<time>_build.log in the current folder.
#
# WHERE THINGS ARE: the script finds your Lazarus source tree, Lazarus
# configuration, compiler and FPC sources by itself, for an fpcupdeluxe
# installation or a conventional one. Run
#
#     bash ./buildme.sh --check
#
# first: it prints what it found and exits without building anything.
# If something is wrong or not found, set it on the command line, e.g.
#
#     LAZARUS_DIR=~/dev/lazarus FPC_SRC_DIR=~/dev/fpcsrc bash ./buildme.sh
#
# Every setting in the "Configuration" section can be overridden this way.
#
# Lazarus is searched for in this order: $LAZARUS_DIR; ./lazarus;
# ./<any folder>/lazarus (so running from the folder above an fpcupdeluxe
# install works); the folder of the lazbuild found on your PATH. The
# Lazarus and FPC source trees must be writable by you -- sort and build
# copies of a system-wide installation, not the installation itself.
# Do not run this script with sudo.
#
# FPC BUILD: BUILD_FPC=yes compiles FPC in its source tree first, to prove
# the sorted FPC sources compile. It is a test build only: nothing is
# installed, so your installed FPC is never changed, and the IDE is built
# with -- and links -- that installed FPC. The test build's output is
# cleaned out of the source tree again before the IDE is built -- see
# "Build the Lazarus IDE".
#
# STARTING COMPILER: FPC's own Makefile only accepts certain compiler
# versions to start a build of its sources with -- the releases named by
# REQUIREDVERSION/REQUIREDVERSION2 in fpcsrc/Makefile (3.2.2 or 3.2.0 for
# trunk 3.3.1 sources). Your installed FPC can be any version, 3.2.2 or
# later: if the Makefile does not accept it (e.g. it is trunk itself),
# the test build starts from a release compiler instead -- the one in
# FPC_BOOTSTRAP_EXE, else one found in fpcupdeluxe's fpcbootstrap folder
# or a system FPC install. If there is none, the build goes ahead with
# your installed compiler and FPC's OVERRIDEVERSIONCHECK=1, with a
# warning: that usually works for a trunk compiler building its own
# sources, but FPC does not support it.
#
# WINDOWS CHECK: BUILD_FPC_WIN64=yes (with BUILD_FPC=yes) also compiles
# the sorted FPC sources -- compiler, RTL and all packages -- for 64-bit
# Windows. Much of FPC is Windows-only code inside {$IFDEF WINDOWS}
# blocks, which a Linux build never compiles; this is what catches a
# sorting mistake hiding there. FPC cross-compiles to win64 with its own
# assembler and linker, so no extra tools or cross-compiler install are
# needed. It is a test build too: nothing is installed, and its output
# is cleaned away again.
#
# ABOUT BOX: with MARK_SORTED=yes, the IDE's Help -> About "Revision"
# line gets a marker -- e.g. "lazarus_4_6 (sorted by pasmembersort
# 1.0.0.2)" -- so a build made from pasmembersort-sorted sources is
# recognizable (its line numbers in stack traces will not match upstream
# sources). MARK_SORTED=no removes the marker again.
#
# One-time setup in the IDE (the marker only survives the build if the
# build mode does not regenerate revision.inc):
#   Tools -> Configure Build Lazarus -> set "Profile to build" to the
#   mode named in IDE_BUILD_MODE below -> untick "Update revision.inc"
#   -> Save settings.

set -Eeuo pipefail

# ---- Configuration (each can be overridden from the environment) ----------

# Lazarus source tree, Lazarus primary config folder (--pcp) and FPC
# source tree. Empty = find automatically.
LAZARUS_DIR="${LAZARUS_DIR:-}"
LAZARUS_PCP="${LAZARUS_PCP:-}"
FPC_SRC_DIR="${FPC_SRC_DIR:-}"
# The compiler to build with. Empty = the one the Lazarus configuration
# names, else the fpc on your PATH.
FPC_EXE="${FPC_EXE:-}"
# The compiler the FPC test build starts from (a ppcx64-style compiler
# binary of a version FPC's Makefile accepts). Empty = FPC_EXE if the
# Makefile accepts its version, else found automatically.
FPC_BOOTSTRAP_EXE="${FPC_BOOTSTRAP_EXE:-}"
# The IDE build mode to build (see the one-time setup above).
IDE_BUILD_MODE="${IDE_BUILD_MODE:-Clean Up + Build all}"
# yes: test-build FPC from its source tree first; no: build the IDE only.
BUILD_FPC="${BUILD_FPC:-yes}"
# yes: also test-build FPC for win64 (needs BUILD_FPC=yes); no: skip it.
BUILD_FPC_WIN64="${BUILD_FPC_WIN64:-yes}"
THREADS="${THREADS:-$(nproc 2>/dev/null || echo 4)}"
# yes: mark the About box revision as sorted; no: remove the marker.
MARK_SORTED="${MARK_SORTED:-yes}"

CHECK_ONLY=no
case "${1:-}" in
    "") ;;
    --check) CHECK_ONLY=yes ;;
    -h|--help)
        sed -n '2,/^set -Eeuo/{/^set -Eeuo/d;s/^# \{0,1\}//;p}' "$0"
        exit 0 ;;
    *) echo "Unknown argument: $1 (use --check or --help)"; exit 1 ;;
esac

die() { printf '%s\n' "$@" >&2; exit 1; }

[[ "$(id -u)" -ne 0 ]] || die \
    "Do not run this script as root or with sudo: files it creates would" \
    "be owned by root and break later builds. Run it as yourself."

# ---- Find Lazarus -----------------------------------------------------------

is_lazarus_tree() { [[ -x "$1/lazbuild" && -d "$1/ide" ]]; }

if [[ -z "$LAZARUS_DIR" ]]; then
    for cand in "$PWD/lazarus" "$PWD"/*/lazarus; do
        if is_lazarus_tree "$cand"; then LAZARUS_DIR="$cand"; break; fi
    done
fi
if [[ -z "$LAZARUS_DIR" ]] && command -v lazbuild >/dev/null 2>&1; then
    cand="$(dirname -- "$(readlink -f -- "$(command -v lazbuild)")")"
    is_lazarus_tree "$cand" && LAZARUS_DIR="$cand"
fi
[[ -n "$LAZARUS_DIR" ]] || die \
    "Lazarus source tree not found. Run this script from the folder that" \
    "holds it (or an fpcupdeluxe install), or set LAZARUS_DIR=<folder>."
LAZARUS_DIR="$(readlink -f -- "$LAZARUS_DIR")"
is_lazarus_tree "$LAZARUS_DIR" || die \
    "$LAZARUS_DIR is not a Lazarus source tree with a built lazbuild in it."
[[ -w "$LAZARUS_DIR/ide" ]] || die \
    "$LAZARUS_DIR is not writable by you. Sort and build a copy of it" \
    "in your home folder, and point LAZARUS_DIR at that copy."
INSTALL_ROOT="$(dirname -- "$LAZARUS_DIR")"   # fpcupdeluxe's base folder

# ---- Find the Lazarus configuration ----------------------------------------

if [[ -z "$LAZARUS_PCP" ]]; then
    if [[ -d "$INSTALL_ROOT/config_lazarus" ]]; then
        LAZARUS_PCP="$INSTALL_ROOT/config_lazarus"     # fpcupdeluxe
    else
        LAZARUS_PCP="$HOME/.lazarus"                    # conventional
    fi
fi
[[ -d "$LAZARUS_PCP" ]] || die \
    "Lazarus config folder not found: $LAZARUS_PCP" \
    "Set LAZARUS_PCP to the --pcp value your Lazarus shortcut uses."

# ---- Find the compiler ------------------------------------------------------

if [[ -z "$FPC_EXE" && -f "$LAZARUS_PCP/environmentoptions.xml" ]]; then
    cand="$(sed -n 's/.*<CompilerFilename Value="\([^"]*\)".*/\1/p' \
            "$LAZARUS_PCP/environmentoptions.xml" | head -n1)"
    # Only a plain path; a value with IDE macros in it is left alone.
    if [[ -n "$cand" && "$cand" != *'$'* && -x "$cand" ]]; then
        FPC_EXE="$cand"
    fi
fi
if [[ -z "$FPC_EXE" ]] && command -v fpc >/dev/null 2>&1; then
    FPC_EXE="$(command -v fpc)"
fi
[[ -n "$FPC_EXE" && -x "$FPC_EXE" ]] || die \
    "No FPC compiler found. Set FPC_EXE=<path to fpc>."
FPC_BIN_DIR="$(dirname -- "$FPC_EXE")"
# The FPC make (and anything it starts) uses this compiler; lazbuild
# takes its compiler from the Lazarus configuration instead.
export PATH="$FPC_BIN_DIR:$PATH"

FPC_VERSION="$("$FPC_EXE" -iV)"
FPC_FULLVER="$("$FPC_EXE" -iW)"
FPC_TARGET="$("$FPC_EXE" -iTP)-$("$FPC_EXE" -iTO)"

# ---- Find the FPC sources ---------------------------------------------------

is_fpc_src() { [[ -f "$1/Makefile" && -d "$1/rtl" && -d "$1/compiler" ]]; }

if [[ -z "$FPC_SRC_DIR" ]]; then
    for cand in "$INSTALL_ROOT/fpcsrc" "${FPCDIR:-}" \
                "/usr/share/fpcsrc/$FPC_VERSION" \
                "/usr/local/share/fpcsrc/$FPC_VERSION"; do
        if [[ -n "$cand" ]] && is_fpc_src "$cand"; then
            FPC_SRC_DIR="$cand"; break
        fi
    done
fi
if [[ "$BUILD_FPC" == yes ]]; then
    [[ -n "$FPC_SRC_DIR" ]] || die \
        "FPC source tree not found. Set FPC_SRC_DIR=<folder>, or BUILD_FPC=no."
    is_fpc_src "$FPC_SRC_DIR" || die \
        "$FPC_SRC_DIR is not an FPC source tree."
    [[ -w "$FPC_SRC_DIR" ]] || die \
        "$FPC_SRC_DIR is not writable by you. Sort and build a copy of it" \
        "in your home folder, and point FPC_SRC_DIR at that copy."
fi

# ---- Choose the compiler the FPC test build starts from --------------------

# The Makefile's own list of accepted starting versions.
accepted_start_versions() {
    sed -n 's/^REQUIREDVERSION2\{0,1\}=\([0-9.]*\).*/\1/p' "$FPC_SRC_DIR/Makefile"
}

# True if compiler $1 runs, targets this CPU, and its version is one the
# Makefile accepts.
is_accepted_start() {
    local exe="$1" v cpu
    [[ -f "$exe" && -x "$exe" ]] || return 1
    v="$("$exe" -iV 2>/dev/null)" || return 1
    cpu="$("$exe" -iTP 2>/dev/null)" || return 1
    [[ "$cpu" == "$FPC_CPU" ]] || return 1
    grep -qxF -- "$v" <<< "$ACCEPTED_VERSIONS"
}

# The compiler binary name FPC uses for this CPU (fpcupdeluxe's bootstrap
# compilers and system installs use these names).
ppc_name() {
    case "$1" in
        x86_64) echo ppcx64 ;;      i386) echo ppc386 ;;
        aarch64) echo ppca64 ;;     arm) echo ppcarm ;;
        powerpc64) echo ppcppc64 ;; powerpc) echo ppcppc ;;
        riscv64) echo ppcrv64 ;;    loongarch64) echo ppcloongarch64 ;;
        sparc64) echo ppcsparc64 ;;
        *) echo "ppc_unknown_$1" ;;
    esac
}

FPC_CPU="$("$FPC_EXE" -iTP)"
FPC_START_EXE=""          # passed as PP= to FPC's make; empty = plain fpc
FPC_START_NOTE=""
FPC_MAKE_ARGS=()
if [[ "$BUILD_FPC" == yes ]]; then
    ACCEPTED_VERSIONS="$(accepted_start_versions)"
    if [[ -z "$ACCEPTED_VERSIONS" ]]; then
        # An FPC source tree without the check: any compiler will do.
        FPC_START_NOTE="$FPC_EXE (the Makefile names no required version)"
    elif [[ -n "$FPC_BOOTSTRAP_EXE" ]]; then
        is_accepted_start "$FPC_BOOTSTRAP_EXE" || die \
            "FPC_BOOTSTRAP_EXE=$FPC_BOOTSTRAP_EXE is not a working $FPC_CPU compiler" \
            "of a version FPC's Makefile accepts ($(echo $ACCEPTED_VERSIONS | sed 's/ / or /g'))."
        FPC_START_EXE="$FPC_BOOTSTRAP_EXE"
    elif grep -qxF -- "$FPC_VERSION" <<< "$ACCEPTED_VERSIONS"; then
        FPC_START_NOTE="$FPC_EXE ($FPC_VERSION)"
    else
        PPC="$(ppc_name "$FPC_CPU")"
        for v in $ACCEPTED_VERSIONS; do
            for cand in "$INSTALL_ROOT/fpcbootstrap/$PPC" \
                        "$INSTALL_ROOT"/fpcbootstrap/*/"$PPC" \
                        "$INSTALL_ROOT"/fpcbootstrap/*"$PPC"* \
                        "/usr/lib/fpc/$v/$PPC" "/usr/local/lib/fpc/$v/$PPC" \
                        "/usr/lib64/fpc/$v/$PPC" "/usr/lib/x86_64-linux-gnu/fpc/$v/$PPC" \
                        "$HOME/fpc-$v/lib/fpc/$v/$PPC"; do
                if is_accepted_start "$cand"; then FPC_START_EXE="$cand"; break 2; fi
            done
        done
        if [[ -z "$FPC_START_EXE" ]]; then
            FPC_MAKE_ARGS+=(OVERRIDEVERSIONCHECK=1)
            FPC_START_NOTE="$FPC_EXE ($FPC_VERSION) with OVERRIDEVERSIONCHECK=1 -- no $(echo $ACCEPTED_VERSIONS | sed 's/ / or /g') compiler found; see the WARNING below"
        fi
    fi
    if [[ -n "$FPC_START_EXE" ]]; then
        FPC_START_EXE="$(readlink -f -- "$FPC_START_EXE")"
        FPC_MAKE_ARGS+=(PP="$FPC_START_EXE")
        FPC_START_NOTE="$FPC_START_EXE ($("$FPC_START_EXE" -iV))"
    fi
fi

# ---- Validate settings -----------------------------------------------------

for v in BUILD_FPC BUILD_FPC_WIN64 MARK_SORTED; do
    [[ "${!v}" == yes || "${!v}" == no ]] || \
        die "$v must be yes or no (it is \"${!v}\")."
done
[[ "$THREADS" =~ ^[1-9][0-9]*$ ]] || die "THREADS must be a number (it is \"$THREADS\")."

# ---- Report ----------------------------------------------------------------

report() {
    echo "Lazarus:     $LAZARUS_DIR"
    echo "Config:      $LAZARUS_PCP"
    echo "FPC:         $FPC_EXE ($FPC_FULLVER, $FPC_TARGET)"
    echo "FPC sources: ${FPC_SRC_DIR:-(not found)}"
    [[ -z "$FPC_START_NOTE" ]] || echo "FPC start:   $FPC_START_NOTE"
    echo "Build mode:  $IDE_BUILD_MODE"
    if [[ "$BUILD_FPC" == yes ]]; then
        if [[ "$BUILD_FPC_WIN64" == yes ]]; then
            echo "Build FPC:   yes, for $FPC_TARGET and x86_64-win64 (test builds, not installed)"
        else
            echo "Build FPC:   yes, for $FPC_TARGET (test build, not installed)"
        fi
    else
        echo "Build FPC:   no"
    fi
    echo "Mark sorted: $MARK_SORTED"
    # Lazarus's Makefiles take FPC's units from $FPCDIR when it is set.
    echo "FPCDIR:      ${FPCDIR:-(not set)}"
    echo "Threads:     $THREADS"
}

# Printed after the report whenever the version check has to be overridden.
override_warning() {
    if [[ " ${FPC_MAKE_ARGS[*]-} " == *" OVERRIDEVERSIONCHECK=1 "* ]]; then
        echo
        echo "WARNING: FPC's Makefile only supports starting a build of these sources"
        echo "         with FPC $(echo $ACCEPTED_VERSIONS | sed 's/ / or /g'), and none was found, so the test build"
        echo "         starts from FPC $FPC_VERSION with OVERRIDEVERSIONCHECK=1. If it fails"
        echo "         in a way that does not look like a sorting problem, point"
        echo "         FPC_BOOTSTRAP_EXE at a release compiler (e.g. fpcupdeluxe's"
        echo "         fpcbootstrap/$(ppc_name "$FPC_CPU")) and run again."
    fi
}

if [[ "$CHECK_ONLY" == yes ]]; then
    report
    override_warning
    echo
    echo "Check only: nothing was built. Run without --check to build."
    exit 0
fi

# ---- Logging ---------------------------------------------------------------

LOG="$PWD/$(date +%Y-%m-%d_%H%M%S)_build.log"
# Send everything to both the terminal and the log file.
exec > >(tee -a "$LOG") 2>&1
trap 'printf "\n*** FAILED at line %s (exit code %s) -- see %s\n" "$LINENO" "$?" "$LOG"' ERR

# ---- About box revision marker ---------------------------------------------

REVISION_INC="$LAZARUS_DIR/ide/revision.inc"
MARKER_TAG="sorted by pasmembersort"

# The RevisionStr in ide/revision.inc, or nothing if the file is missing.
# A string cut short at the end of its line (as an older buildme.sh could
# leave it, with the sorter's notice spilling onto the next lines) still
# yields what is on that line, so the base revision is kept.
current_revision() {
    [[ -f "$REVISION_INC" ]] || return 0
    local line re_full re_cut
    line="$(grep -m1 'RevisionStr' "$REVISION_INC" || true)"
    re_full="RevisionStr *= *'(.*)';"
    re_cut="RevisionStr *= *'(.*)\$"
    if [[ "$line" =~ $re_full ]]; then
        printf '%s\n' "${BASH_REMATCH[1]//\'\'/\'}"
    elif [[ "$line" =~ $re_cut ]]; then
        printf '%s\n' "${BASH_REMATCH[1]}"
    fi
}

# Writes ide/revision.inc with RevisionStr = $1, in the form lazbuild
# itself writes it. A Pascal string literal must stay on one line and
# doubles any single quote, so line breaks are dropped and quotes
# doubled -- whatever $1 holds, the file always compiles.
write_revision() {
    local rev="${1//$'\r'/}"
    rev="${rev//$'\n'/ }"
    rev="${rev//\'/\'\'}"
    printf "// Written by buildme.sh (MARK_SORTED=%s)\nconst RevisionStr = '%s';\n" \
        "$MARK_SORTED" "$rev" > "$REVISION_INC"
}

# ---- Header ----------------------------------------------------------------

echo "========================================"
echo "FPC + Lazarus build"
echo "Started:     $(date)"
# "pasmembersort --version" prints "pasmembersort <version>" on its first
# line, followed by a multi-line copyright and license notice: only the
# version word of the first line is wanted, and only if it looks like one.
PMS_VERSION=""
if command -v pasmembersort >/dev/null 2>&1; then
    PMS_VERSION="$(pasmembersort --version 2>/dev/null | awk 'NR == 1 {print $2; exit}')" || true
    [[ "$PMS_VERSION" =~ ^[A-Za-z0-9._+-]+$ ]] || PMS_VERSION=""
    echo "Sorter:      pasmembersort ${PMS_VERSION:-(version unknown)}"
fi
report
echo "Log:         $LOG"
override_warning
echo "========================================"
echo

# ---- Test-build FPC --------------------------------------------------------

if [[ "$BUILD_FPC" == yes ]]; then
    echo "===== Test-building FPC (in $FPC_SRC_DIR) ====="
    cd "$FPC_SRC_DIR"

    # A release compiler's version string ends in a revision, e.g.
    # "<version>-r<REVSTR>". Left to itself, FPC's Makefile asks
    # svnversion for it, which in a git checkout (fpcupdeluxe's) answers
    # "Unversioned directory" -- a value with a space in it. Pass the
    # revision the installed compiler reports instead (else the git
    # commit of the FPC sources, as for a trunk compiler), so the
    # test-built compiler identifies itself the same way.
    if [[ "$FPC_FULLVER" == *-r* ]]; then
        FPC_REVSTR="${FPC_FULLVER#*-r}"
    else
        FPC_REVSTR="$(git -C "$FPC_SRC_DIR" log -1 --format=%h 2>/dev/null || true)"
    fi
    [[ "$FPC_REVSTR" =~ ^[A-Za-z0-9._-]+$ ]] || FPC_REVSTR="sorted"
    echo "Compiler revision: $FPC_REVSTR"
    echo

    echo "Starting compiler: $FPC_START_NOTE"
    echo

    make clean "${FPC_MAKE_ARGS[@]}"
    make all -j"$THREADS" REVSTR="$FPC_REVSTR" "${FPC_MAKE_ARGS[@]}"

    echo
    echo "===== FPC test build completed successfully ====="
    echo

    if [[ "$BUILD_FPC_WIN64" == yes ]]; then
        echo "===== Test-building FPC for win64 (in $FPC_SRC_DIR) ====="
        make all -j"$THREADS" OS_TARGET=win64 CPU_TARGET=x86_64 REVSTR="$FPC_REVSTR" \
            "${FPC_MAKE_ARGS[@]}"
        echo
        echo "===== FPC win64 test build completed successfully ====="
        echo
    fi
fi

# ---- Mark the revision -----------------------------------------------------

# The revision without any earlier marker; if revision.inc is missing,
# what git says (lazbuild writes it the same way when it is missing).
REVISION="$(current_revision)"
BASE_REVISION="${REVISION%% ("$MARKER_TAG"*}"
if [[ -z "$BASE_REVISION" ]]; then
    BASE_REVISION="$(git -C "$LAZARUS_DIR" describe --long --tags --always 2>/dev/null || echo unknown)"
fi
if [[ "$MARK_SORTED" == yes ]]; then
    NEW_REVISION="$BASE_REVISION ($MARKER_TAG${PMS_VERSION:+ $PMS_VERSION})"
else
    NEW_REVISION="$BASE_REVISION"
fi
write_revision "$NEW_REVISION"
echo "About box revision: $NEW_REVISION"
echo

# ---- Build the Lazarus IDE -------------------------------------------------

# The IDE must be built against ONE copy of FPC's units: the installed
# ones its fpc.cfg points to. With FPCDIR set to the FPC source tree,
# Lazarus's Makefile (which lazbuild runs for the final IDE step) also
# adds the source tree's own units/ folders -- and after a test build
# those hold a second, freshly compiled RTL. Mixing the two fails with
# "checksum changed for .../rtl/units/.../system.ppu" and then
# "Can't find unit clocale used by Lazarus". So the source tree is
# cleaned first (every time, in case an earlier run left units there).
if [[ -n "$FPC_SRC_DIR" && -w "$FPC_SRC_DIR" ]]; then
    echo "===== Cleaning FPC build output out of $FPC_SRC_DIR ====="
    make -C "$FPC_SRC_DIR" clean "${FPC_MAKE_ARGS[@]}" > /dev/null
    # A plain "make clean" only cleans the host target; the win64 test
    # build's output is cleaned separately (always, in case an earlier
    # run left it there), so the tree is left as it was found.
    make -C "$FPC_SRC_DIR" clean OS_TARGET=win64 CPU_TARGET=x86_64 "${FPC_MAKE_ARGS[@]}" > /dev/null
    for T in "$FPC_TARGET" x86_64-win64; do
        if [[ -d "$FPC_SRC_DIR/rtl/units/$T" ]]; then
            echo "WARNING: $FPC_SRC_DIR/rtl/units/$T is still there after 'make clean';"
            echo "         the IDE build may pick up those units."
        fi
    done
    echo
fi

echo "===== Building Lazarus IDE (lazbuild, build mode \"$IDE_BUILD_MODE\") ====="
cd "$LAZARUS_DIR"

./lazbuild --pcp="$LAZARUS_PCP" --build-ide= --build-mode="$IDE_BUILD_MODE" \
    --max-process-count="$THREADS"

echo
echo "===== Lazarus build completed successfully ====="

# The build mode must not have regenerated revision.inc, or the marker
# is not in the IDE just built.
if [[ "$(current_revision)" != "$NEW_REVISION" ]]; then
    echo
    echo "WARNING: the build rewrote ide/revision.inc, so the About box shows"
    echo "         \"$(current_revision)\" rather than \"$NEW_REVISION\"."
    echo "         Untick \"Update revision.inc\" in build mode \"$IDE_BUILD_MODE\""
    echo "         (Tools -> Configure Build Lazarus), Save settings, and run again."
fi

echo
echo "Finished: $(date)"
echo "Log saved to: $LOG"
