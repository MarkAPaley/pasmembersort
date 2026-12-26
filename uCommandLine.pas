{ uCommandLine.pas
  Command-line handling for pasmembersort: option parsing, wildcard
  (and --recursive) expansion, help/version/license output, the run
  header and footer, and log printing.
  Kept out of pasmembersort.lpr so these routines live in a unit's
  implementation section, where pasmembersort can sort them itself.

  Usage:
    pasmembersort [options] file1.pas [file2.pas ...]

  Options:
    --flatten-regions   Ignore region grouping and sort every
                         visibility section as one flat list.
    --suffix=TEXT        Output filename suffix, inserted before the
                         extension. Default: _sorted
                         (input.pas -> input_sorted.pas). Must not be
                         empty: overwriting the input is --in-place.
    --in-place           Write the result back over each input file
                         itself (only when it changes), instead of to
                         a suffixed copy. Cannot be combined with
                         --suffix.
    --jcf                After sorting, format each file with the Jedi
                         Code Formatter's command-line program, jcf.
    --jcf-settings=FILE  The JCF settings file to use (turns on --jcf).
                         Default: jcfsettings.cfg in the current
                         directory, as for jcf itself.
    --jcf-program=FILE   The jcf program (turns on --jcf). Default: jcf
                         on the PATH.
    --threads=N          Maximum number of files to sort in parallel.
                         Default: 4
    --dry-run            Parse and sort as usual but do not write any
                         output file; just report what would change.
    --diff                Like --dry-run, but also prints a line-based
                         diff of what would change for each file.
    --recursive, -r      Wildcard patterns also match in every
                         subdirectory of the pattern's directory.
    --version            Print the program version, followed by the
                         short GNU-style copyright and license notice,
                         and exit.
    --license            Print the full copyright and license notice
                         (GNU GPL version 2 or later) and exit.
    --help, -h, -?, /?   Print usage and exit (also shown when the
                         program is run with no arguments at all).
    --sync-impl          Also gather each class's scattered method
                         bodies together in the implementation section
                         (MMX "Ctrl+Alt+I"-style, pure alphabetical),
                         wherever that is provably safe.
    --impl-class-order=interface|appearance
                         With --sync-impl: order class groups by the
                         interface type declarations (default) or by
                         first appearance in the implementation.
    --sort-record-fields Also alphabetize the fields of record/object
                         types. Off by default: a record's field order
                         is its memory layout (typed constants, binary
                         file I/O, OS/API structures depend on it).

  The notices themselves (copyright holder, license, project and
  bug-report URLs) live in uLicense.pas.

  Every run that processes files starts with a short header -- program
  version and build, the command line as received, the working
  directory and the start time -- and ends with the finish time and
  elapsed time, so a saved log (of a --dry-run, say) records exactly how
  it was produced.

  The version number comes from the project's Version Info
  (Project -> Project Options -> Version Info in Lazarus), compiled
  into the executable's resources, so it is set in exactly one place.
  A build made without that resource reports "unknown".

  Each input file argument may contain the wildcards "*" and "?" (e.g.
  "*.pas"), expanded against the filesystem the same way regardless of
  whether the calling shell already expanded them -- this keeps
  behavior identical on Windows (where shells generally do not expand
  wildcards themselves) and Unix-like shells (which normally do, but
  can be told not to by quoting the argument). With --recursive, the
  pattern's file-name part is matched in its directory and in every
  subdirectory below it (hidden "."-directories and symbolic links to
  directories are not entered). Files a wildcard matches whose name
  already ends with the output suffix (previous outputs, e.g.
  uWidget_sorted.pas) are skipped. A wildcard pattern that matches no
  files prints a warning and is skipped rather than aborting the whole
  run; a plain filename with no wildcard characters is always passed
  through as-is, even if it does not (yet) exist, so any
  "file not found"-style failure is reported per-file in the normal way
  rather than during argument expansion. The same file named twice
  (e.g. by overlapping patterns) is sorted only once.

  Each input file is read, its class/record members are alphabetized
  per-visibility-section (with constructors first and destructors
  last), and the result is written to a new file -- the original is
  not modified unless --in-place is given. Constructs this version does not confidently support
  (nested types, nested regions, nested conditional-compilation
  directives, a conditional block guarding more than one member,
  variant "case" records, COM-style interface types) are left
  completely unchanged in the output, and reported in the summary. }
unit uCommandLine;

{$mode objfpc}{$H+}{$J-}

interface

uses
  Classes, SysUtils, uSortTypes;

{ FileVersion from the executable's version resource, or 'unknown'. }
function AppVersion: string;

{ Parses every command-line argument. Prints help, the version or the
  license and halts (exit code 0) if asked; halts with exit code 1 on
  an unknown option. Returns the options and the expanded,
  de-duplicated list of input files. }
function ParseOptions(out AInputFiles: TStringArray): TSortOptions;

{ True if the command line asks only for the help screen, the version
  or the license (or is empty), so no file will be processed. }
function IsInfoRequest: Boolean;

{ The counts in one file's result line, e.g. "2 types sorted,
  1 implementation run sorted". Counts of zero are left out, so most
  lines stay short; '' when every count is zero. ADryRun gives the
  --dry-run wording ("2 types, 1 implementation run"). The run's closing
  "Done:" line still gives every count. }
function JobCountsText(ASorted, ASkipped, AImplRuns, AGathered: Integer; ADryRun: Boolean): string;

{ Prints one file's processing log, one prefixed line per entry. }
procedure PrintLog(const ALog: TProcessLogArray);

{ Prints the closing line of a run: when it finished and how long it
  took since PrintRunHeader. }
procedure PrintRunFooter;

{ Prints the lines that open a run's output: the program version and
  build, the command line as received, the working directory and the
  start time. ABuildStamp is when this executable was compiled
  ("YYYY/MM/DD HH:MM:SS", from $I %DATE% and %TIME% in the .lpr -- the
  main program is compiled on every build, while a unit's own stamp
  would only change when that unit is recompiled); '' leaves it out. }
procedure PrintRunHeader(const ABuildStamp: string);

{ Prints the --help screen. }
procedure PrintUsage;

{ Writes AText (UTF-8) and a line break. When standard output is a
  console window, a line wider than the window is word-wrapped to fit,
  each continuation line indented by AIndent spaces; redirected to a
  file or a pipe, every line is written whole, as one line, so logs and
  scripts reading them see the same output as always. }
procedure WriteWrapped(const AText: string; AIndent: Integer);

{ Prints "pasmembersort <version>", followed by the short GNU-style
  copyright and license notice. }
procedure PrintVersion;

implementation

uses
  uLicense, uSmart, fileinfo
  {$IFDEF WINDOWS}, Windows, winpeimagereader{$ENDIF}
  {$IFDEF UNIX}, BaseUnix, TermIO{$ENDIF}
  {$IFDEF LINUX}, elfreader{$ENDIF}
  {$IFDEF DARWIN}, machoreader{$ENDIF};

const
  { Longest command line echoed in full by PrintRunHeader. Past it,
    further file-name arguments are only counted: a "*.pas" the shell
    expanded over a whole source tree can run to thousands of names. }
  MaxEchoedCommandLength = 2000;

var
  { Cache for AppVersion. A global, not a typed constant: the $J- switch makes
    typed constants read-only. }
  CachedVersion: string = '';
  { GetTickCount64 when PrintRunHeader ran, for PrintRunFooter. }
  RunStartTick: QWord = 0;
  { Cache for ConsoleWidth; -1 until it is first read. }
  CachedConsoleWidth: Integer = -1;

function AppVersion: string;
var
  Info: TFileVersionInfo;
  InfoOwner: specialize TOwned<TFileVersionInfo>;
begin
  if CachedVersion <> '' then
    Exit(CachedVersion);
  Result := '';
  Info := InfoOwner.Own(TFileVersionInfo.Create(nil));
  try
    Info.ReadFileInfo;
    Result := Trim(Info.VersionStrings.Values['FileVersion']);
  except
    on E: Exception do
      Result := '';
  end;
  if Result = '' then
    Result := 'unknown';
  CachedVersion := Result;
end;

{ Returns True if AArg contains a wildcard character ("*" or "?"). }
function HasWildcard(const AArg: UnicodeString): Boolean;
var
  I: Integer = 0;
begin
  Result := False;
  for I := 1 to Length(AArg) do
    if (AArg[I] = '*') or (AArg[I] = '?') then
    begin
      Result := True;
      Exit;
    end;
end;

procedure PrintVersion;
begin
  WriteLn(AppName + ' ' + AppVersion);
  PrintLicenseSummary;
end;

{ Compares two file names (or paths) the way the host filesystem does:
  case-sensitively on Unix-like systems, case-insensitively on Windows
  and macOS. Uses UnicodeString comparisons throughout. }
function SameFileNameU(const A, B: UnicodeString): Boolean;
begin
  if FileNameCaseSensitive then
    Result := A = B
  else
    Result := UnicodeLowerCase(A) = UnicodeLowerCase(B);
end;

{ True if AFileName's name without extension already ends with ASuffix
  -- i.e. it is most likely an output of a previous run (uWidget_sorted.pas
  for the default suffix). Used only to filter wildcard matches; a file
  named explicitly on the command line is always honored. }
function IsPreviousOutput(const AFileName, ASuffix: UnicodeString): Boolean;
var
  Stem: UnicodeString = '';
begin
  Result := False;
  if ASuffix = '' then
    Exit;
  Stem := UnicodeString(ChangeFileExt(ExtractFileName(string(AFileName)), ''));
  if Length(Stem) <= Length(ASuffix) then
    Exit;
  Result := SameFileNameU(Copy(Stem, Length(Stem) - Length(ASuffix) + 1, Length(ASuffix)),
    ASuffix);
end;

{ Fully expanded paths of every file already in the input list (lower-
  cased first where the filesystem is case-insensitive), kept sorted so
  each duplicate check is a binary search. Exists only while
  ParseOptions runs. }
var
  SeenFiles: TStringList = nil;

{ Appends AFile to AInputFiles unless the same file (compared by its
  fully expanded path, with the filesystem's case rules) is already in
  the list. Two workers writing the same output file at once would race,
  so duplicates from overlapping patterns must never get through. The
  array grows by doubling (ParseOptions trims it to N at the end), and
  the duplicate check is a sorted-list lookup, so a recursive run over
  tens of thousands of files stays fast. }
procedure AddInputFile(const AFile: UnicodeString; var AInputFiles: TStringArray;
  var N: Integer);
var
  Key: UnicodeString = '';
  Idx: Integer = 0;
begin
  Key := UnicodeString(ExpandFileName(string(AFile)));
  if not FileNameCaseSensitive then
    Key := UnicodeLowerCase(Key);
  if SeenFiles.Find(UTF8Encode(Key), Idx) then
    Exit;
  SeenFiles.Add(UTF8Encode(Key));
  if N >= Length(AInputFiles) then
  begin
    if Length(AInputFiles) < 16 then
      SetLength(AInputFiles, 16)
    else
      SetLength(AInputFiles, Length(AInputFiles) * 2);
  end;
  AInputFiles[N] := AFile;
  Inc(N);
end;

{ Matches AMask against the files directly in ADir (ADir = '' means the
  current directory) and, when ARecursive is set, in every subdirectory
  below it. FindFirst/FindNext only ever return the bare name, so each
  match is re-joined onto the directory it was found in. Hidden
  "."-directories (.git, .svn, ...) and symbolic links to directories
  are not descended into -- the latter so a link cycle cannot recurse
  forever. Returns the number of files matched (including ones already
  in the list from an earlier pattern); ASkipped counts matches
  dropped as previous outputs. }
function CollectMatches(const ADir, AMask, ASuffix: UnicodeString; ARecursive: Boolean;
  var AInputFiles: TStringArray; var N: Integer; var ASkipped: Integer): Integer;
var
  SearchRec: TSearchRec;
  FullPath: UnicodeString = '';
  SubDirs: TStringArray;
  SubN: Integer = 0;
  I: Integer = 0;
begin
  Result := 0;
  if FindFirst(string(CombinePath(ADir, AMask)), faAnyFile and not faDirectory,
    SearchRec) = 0 then
  begin
    try
      repeat
        if (SearchRec.Attr and faDirectory) = 0 then
        begin
          FullPath := CombinePath(ADir, UnicodeString(SearchRec.Name));
          if IsPreviousOutput(FullPath, ASuffix) then
            Inc(ASkipped)
          else
          begin
            Inc(Result);
            AddInputFile(FullPath, AInputFiles, N);
          end;
        end;
      until FindNext(SearchRec) <> 0;
    finally
      SysUtils.FindClose(SearchRec);
    end;
  end;

  if not ARecursive then
    Exit;

  { Collect subdirectory names first and recurse afterwards, so only one
    search handle is open per directory level at any time. }
  SubDirs := Default(TStringArray);
  SubN := 0;
  if FindFirst(string(CombinePath(ADir, '*')), faAnyFile or faDirectory, SearchRec) = 0 then
  begin
    try
      repeat
        { faSymLink is flagged "not portable", but FPC defines it on
          every target this tool builds for; the warning is expected. }
        {$PUSH}{$WARN SYMBOL_PLATFORM OFF}
        if ((SearchRec.Attr and faDirectory) <> 0)
          and ((SearchRec.Attr and faSymLink) = 0)
          and (SearchRec.Name <> '') and (SearchRec.Name[1] <> '.') then
        begin
          SetLength(SubDirs, SubN + 1);
          SubDirs[SubN] := CombinePath(ADir, UnicodeString(SearchRec.Name));
          Inc(SubN);
        end;
        {$POP}
      until FindNext(SearchRec) <> 0;
    finally
      SysUtils.FindClose(SearchRec);
    end;
  end;
  for I := 0 to SubN - 1 do
    Inc(Result, CollectMatches(SubDirs[I], AMask, ASuffix, True, AInputFiles, N, ASkipped));
end;

{ The width of the console window standard output is shown in, in
  characters; 0 when standard output is not a console (redirected to a
  file or a pipe) or the width cannot be read. Read once and cached:
  the result lines of one run all wrap the same way. }
function ConsoleWidth: Integer;
{$IFDEF WINDOWS}
var
  Info: TConsoleScreenBufferInfo;
{$ENDIF}
{$IFDEF UNIX}
var
  Size: TWinSize;
{$ENDIF}
begin
  if CachedConsoleWidth >= 0 then
    Exit(CachedConsoleWidth);
  CachedConsoleWidth := 0;
  {$IFDEF WINDOWS}
  Info := Default(TConsoleScreenBufferInfo);
  { The visible window, not the screen buffer: the buffer can be much
    wider than the window, and what lies past the window's edge is only
    seen by scrolling sideways. }
  if GetConsoleScreenBufferInfo(GetStdHandle(STD_OUTPUT_HANDLE), Info) then
    CachedConsoleWidth := Info.srWindow.Right - Info.srWindow.Left + 1;
  {$ENDIF}
  {$IFDEF UNIX}
  Size := Default(TWinSize);
  if (IsATTY(StdOutputHandle) = 1) and (FpIOCtl(StdOutputHandle, TIOCGWINSZ, @Size) = 0) then
    CachedConsoleWidth := Size.ws_col;
  {$ENDIF}
  if CachedConsoleWidth < 0 then
    CachedConsoleWidth := 0;
  Result := CachedConsoleWidth;
end;

{ "1 type" or "3 types". }
function CountOf(ACount: Integer; const ASingular, APlural: string): string;
begin
  if ACount = 1 then
    Result := '1 ' + ASingular
  else
    Result := IntToStr(ACount) + ' ' + APlural;
end;

{ True when the word ending at AText[AEnd] is a number ("8", "0"): a
  line is not broken after one, so a count stays with what it counts
  ("0 failed", not "0" at a line's end and "failed" on the next). }
function EndsWithNumber(const AText: UnicodeString; AEnd: Integer): Boolean;
var
  I: Integer = 0;
begin
  I := AEnd;
  while (I >= 1) and (AText[I] >= '0') and (AText[I] <= '9') do
    Dec(I);
  Result := (I < AEnd) and ((I < 1) or (AText[I] = ' ') or (AText[I] = '('));
end;

{ Expands one wildcard argument against the filesystem (recursively with
  --recursive). If nothing matches, prints a warning and adds nothing --
  one empty pattern among several should not abort the whole run. }
procedure ExpandWildcardArg(const APattern, ASuffix: UnicodeString; ARecursive: Boolean;
  var AInputFiles: TStringArray; var N: Integer);
var
  DirPart: UnicodeString = '';
  MaskPart: UnicodeString = '';
  Skipped: Integer = 0;
  Matched: Integer = 0;
begin
  DirPart := UnicodeString(ExtractFilePath(string(APattern)));
  MaskPart := UnicodeString(ExtractFileName(string(APattern)));
  if HasWildcard(DirPart) then
  begin
    WriteLn(UTF8Encode('Warning: wildcards are only supported in the file-name part of "'
      + APattern + '" -- skipped.'));
    Exit;
  end;
  Skipped := 0;
  Matched := CollectMatches(DirPart, MaskPart, ASuffix, ARecursive, AInputFiles, N, Skipped);
  if Skipped > 0 then
    WriteLn(UTF8Encode('Note: pattern "' + APattern + '" -- skipped ' + UnicodeString(IntToStr(Skipped))
      + ' file(s) already ending in "' + ASuffix + '" (previous outputs).'));
  if (Matched = 0) and (Skipped = 0) then
    WriteLn(UTF8Encode('Warning: pattern "' + APattern + '" matched no files -- skipped.'));
end;

{ True when AText[I] is a double quote's inside: an odd number of quotes
  comes before it. A quoted path ("C:\Users\Jo Smith\...") is kept on
  one line, its spaces included. }
function InsideQuotes(const AText: UnicodeString; I: Integer): Boolean;
var
  J: Integer = 0;
begin
  Result := False;
  for J := 1 to I - 1 do
    if AText[J] = '"' then
      Result := not Result;
end;

{ True when a line may be broken at the space AText[P]: not after a
  number, and not inside double quotes. }
function CanBreakAt(const AText: UnicodeString; P: Integer): Boolean;
begin
  Result := (AText[P] = ' ') and not EndsWithNumber(AText, P - 1) and not InsideQuotes(AText, P);
end;

{ True for any of the usual ways of asking a console tool for help. The
  "/?" and "/h" forms are what Windows users tend to type. }
function IsHelpArg(const AArg: UnicodeString): Boolean;
begin
  Result := (AArg = '--help') or (AArg = '-h') or (AArg = '-?') or (AArg = '/?')
    or (AArg = '/h') or (AArg = '/H');
end;

function IsInfoRequest: Boolean;
var
  I: Integer = 0;
  Arg: UnicodeString = '';
begin
  Result := ParamCount = 0;
  for I := 1 to ParamCount do
  begin
    Arg := UnicodeString(ParamStr(I));
    if IsHelpArg(Arg) or (Arg = '--version') or (Arg = '--license') then
    begin
      Result := True;
      Exit;
    end;
  end;
end;

function JobCountsText(ASorted, ASkipped, AImplRuns, AGathered: Integer; ADryRun: Boolean): string;
var
  Verb: string = '';
  Text: string = '';

  procedure Add(ACount: Integer; const APart: string);
  begin
    if ACount = 0 then
      Exit;
    if Text <> '' then
      Text := Text + ', ';
    Text := Text + APart;
  end;

begin
  if not ADryRun then
    Verb := ' sorted';
  Add(ASorted, CountOf(ASorted, 'type', 'types') + Verb);
  if not ADryRun then
    Add(ASkipped, CountOf(ASkipped, 'type', 'types') + ' left unchanged');
  Add(AImplRuns, CountOf(AImplRuns, 'implementation run', 'implementation runs') + Verb);
  Add(AGathered, CountOf(AGathered, 'routine', 'routines') + ' gathered');
  Result := Text;
end;

{ Fixed, locale-independent formats for the run header and footer, so a
  log reads the same whatever the machine's regional settings. }
function LogFormatSettings: TFormatSettings;
begin
  Result := DefaultFormatSettings;
  Result.DateSeparator := '-';
  Result.TimeSeparator := ':';
  Result.DecimalSeparator := '.';
end;

{ "2.4 s" under a minute, otherwise "h:mm:ss". }
function FormatElapsed(AMilliseconds: QWord): string;
var
  Ms: Int64 = 0;
begin
  Ms := Int64(AMilliseconds);
  if Ms < 60000 then
    Result := Format('%.1f s', [Ms / 1000], LogFormatSettings)
  else
    Result := Format('%d:%.2d:%.2d', [Ms div 3600000, (Ms div 60000) mod 60, (Ms div 1000) mod 60]);
end;

{ True for a character a shell would treat specially (or that splits
  arguments), so an argument holding it is shown quoted. }
function NeedsQuotingChar(C: WideChar): Boolean;
begin
  case C of
    ' ', #9, '"', '''', '*', '?', '[', ']', '{', '}', '(', ')', '<', '>', '|', '&', ';', '$',
    '`', '!', '#', '~':
      Result := True;
  else
    Result := False;
  end;
end;

procedure PrintLog(const ALog: TProcessLogArray);
var
  I: Integer = 0;
  Prefix: string = '';
begin
  for I := 0 to High(ALog) do
  begin
    case ALog[I].Kind of
      lkError: Prefix := '  [error] ';
      lkWarning: Prefix := '  [note]  ';
    else
      Prefix := '  [info]  ';
    end;
    WriteWrapped(UTF8Encode(Prefix + string(ALog[I].Message)), Length(Prefix));
  end;
end;

procedure PrintUsage;
begin
  WriteLn('pasmembersort ' + AppVersion + ' -- alphabetizes class/record/object members and');
  WriteLn('implementation-section routines in Object Pascal units, MMX Code Explorer-style.');
  WriteLn('');
  WriteLn('Usage: pasmembersort [options] file1.pas [file2.pas ...]');
  WriteLn('       pasmembersort --help | --version | --license');
  WriteLn('');
  WriteLn('By default originals are never modified: each result is written next to its');
  WriteLn('input with a suffix (uWidget.pas -> uWidget_sorted.pas). With --in-place it');
  WriteLn('replaces the input instead (only if anything changed). Either way it is only');
  WriteLn('written after verifying that it holds exactly the same code, comments and');
  WriteLn('directives, merely rearranged.');
  WriteLn('Anything that cannot be reordered safely is left as written and reported.');
  WriteLn('');
  WriteLn('Input files may use wildcards ("*.pas"); a pattern matching nothing prints a');
  WriteLn('warning and is skipped rather than aborting the whole run. Matches already');
  WriteLn('ending in the suffix (previous outputs) are skipped. On Linux/macOS, quote a');
  WriteLn('pattern used with -r ("src/*.pas") so the shell does not expand it first.');
  WriteLn('');
  WriteLn('Options:');
  WriteLn('  --dry-run             Report what would change; write nothing.');
  WriteLn('  --diff                Like --dry-run, and also print a diff per file');
  WriteLn('                        (a very large change is summarized instead).');
  WriteLn('  -r, --recursive       Match wildcard patterns in subdirectories too.');
  WriteLn('  --sync-impl           Also gather each class''s scattered method bodies');
  WriteLn('                        together in the implementation section (only where');
  WriteLn('                        provably safe; never across a region, a state-');
  WriteLn('                        changing directive, or a declaration the method uses).');
  WriteLn('  --impl-class-order=interface|appearance');
  WriteLn('                        Order of class groups for --sync-impl: by the type');
  WriteLn('                        declarations (default) or by first appearance.');
  WriteLn('  --sort-record-fields  Also alphabetize record/object fields. Off by default:');
  WriteLn('                        a record''s field order is its memory layout.');
  WriteLn('  --flatten-regions     Ignore {$REGION} grouping inside type bodies.');
  WriteLn('  --suffix=TEXT         Output filename suffix (default: _sorted).');
  WriteLn('  --in-place            Overwrite each input file with its sorted version');
  WriteLn('                        (only files that change). Not with --suffix.');
  WriteLn('  --jcf                 After sorting, format with the Jedi Code Formatter (jcf,');
  WriteLn('                        installed separately). Checked like the sorting: a');
  WriteLn('                        result that is not the same code is not used.');
  WriteLn('  --jcf-settings=FILE   JCF settings file (default: jcfsettings.cfg in the');
  WriteLn('                        current directory). Turns on --jcf.');
  WriteLn('  --jcf-program=FILE    The jcf program (default: found on the PATH). Turns on');
  WriteLn('                        --jcf.');
  WriteLn('  --threads=N           Max files sorted in parallel (default: 4).');
  WriteLn('  --version             Show the version and a short license notice, and exit.');
  WriteLn('  --license             Show the full copyright and license notice, and exit.');
  WriteLn('  --help, -h, -?, /?    Show this help. Running with no arguments does too.');
  WriteLn('');
  WriteLn('Examples:');
  WriteLn('  pasmembersort --dry-run *.pas            See what would change.');
  WriteLn('  pasmembersort --sync-impl --diff uMain.pas');
  WriteLn('                                           Preview gathering one unit.');
  WriteLn('  pasmembersort --sync-impl *.pas          Write *_sorted.pas files.');
  WriteLn('  pasmembersort --sync-impl --in-place uMain.pas');
  WriteLn('                                           Sort uMain.pas itself.');
  WriteLn('  pasmembersort --in-place --jcf-settings=my.cfg *.pas');
  WriteLn('                                           Sort and format every unit here.');
  WriteLn('  pasmembersort -r --dry-run "src/*.pas"   Whole source tree, preview only.');
  WriteLn('');
  WriteLn('Exit code: 0 on success, 1 if any file failed or the arguments were invalid.');
  WriteLn('See README.md for the full rules.');
  WriteLn('');
  PrintHelpFooter;
end;

{ AArg roughly as one would type it: in double quotes if it is empty or
  holds a space or a shell-special character (wildcards included -- a
  quoted pattern is how one reaches this program unexpanded), with an
  embedded double quote escaped. For display only. }
function QuoteArgForDisplay(const AArg: UnicodeString): UnicodeString;
var
  I: Integer = 0;
  Quote: Boolean = False;
  SB: TUnicodeStringBuilder;
  SBOwner: specialize TOwned<TUnicodeStringBuilder>;
begin
  Quote := AArg = '';
  for I := 1 to Length(AArg) do
    if NeedsQuotingChar(AArg[I]) then
    begin
      Quote := True;
      Break;
    end;
  if not Quote then
  begin
    Result := AArg;
    Exit;
  end;
  SB := SBOwner.Own(TUnicodeStringBuilder.Create);
  SB.Append('"');
  for I := 1 to Length(AArg) do
  begin
    if AArg[I] = '"' then
      SB.Append('\');
    SB.Append(AArg[I]);
  end;
  SB.Append('"');
  Result := UnicodeString(SB.ToString);
end;

{ The command line this program was started with, as received (after
  any expansion by the shell). Options are always shown; once the line
  reaches MaxEchoedCommandLength, the remaining file-name arguments are
  counted instead of listed. }
function EchoedCommandLine: UnicodeString;
var
  SB: TUnicodeStringBuilder;
  SBOwner: specialize TOwned<TUnicodeStringBuilder>;
  I: Integer = 0;
  Arg: UnicodeString = '';
  Shown: UnicodeString = '';
  Omitted: Integer = 0;
begin
  SB := SBOwner.Own(TUnicodeStringBuilder.Create);
  SB.Append(QuoteArgForDisplay(UnicodeString(ParamStr(0))));
  Omitted := 0;
  for I := 1 to ParamCount do
  begin
    Arg := UnicodeString(ParamStr(I));
    Shown := QuoteArgForDisplay(Arg);
    if (Copy(Arg, 1, 1) <> '-')
      and ((Omitted > 0) or (SB.Length + 1 + Length(Shown) > MaxEchoedCommandLength)) then
    begin
      Inc(Omitted);
      Continue;
    end;
    SB.Append(' ');
    SB.Append(Shown);
  end;
  if Omitted > 0 then
    SB.Append(' ... (+' + UnicodeString(IntToStr(Omitted)) + ' more file arguments)');
  Result := UnicodeString(SB.ToString);
end;

{ What follows the first APrefixLength characters of AArg ("--name=").
  Stops the run if that is nothing. }
function RequiredValue(const AArg: UnicodeString; APrefixLength: Integer): UnicodeString;
begin
  Result := Copy(AArg, APrefixLength + 1, Length(AArg) - APrefixLength);
  if Result <> '' then
    Exit;
  WriteLn(UTF8Encode(AArg + ' needs a file name -- run "pasmembersort --help" for usage.'));
  Halt(1);
end;

function ParseOptions(out AInputFiles: TStringArray): TSortOptions;
var
  I: Integer = 0;
  Arg: UnicodeString = '';
  N: Integer = 0;
  RawArgs: TStringArray;
  RawN: Integer = 0;
  Recursive: Boolean = False;
  SuffixGiven: Boolean = False;
  ImplClassOrderGiven: Boolean = False;
begin
  Result := DefaultSortOptions;
  AInputFiles := Default(TStringArray);
  RawArgs := Default(TStringArray);
  RawN := 0;
  for I := 1 to ParamCount do
  begin
    Arg := UnicodeString(ParamStr(I));
    if IsHelpArg(Arg) then
    begin
      { Help wins over everything else on the line: print it and stop,
        without touching any file. }
      PrintUsage;
      Halt(0);
    end
    else if Arg = '--version' then
    begin
      PrintVersion;
      Halt(0);
    end
    else if Arg = '--license' then
    begin
      PrintLicense;
      Halt(0);
    end
    else if (Arg = '--recursive') or (Arg = '-r') then
      Recursive := True
    else if Arg = '--flatten-regions' then
      Result.FlattenRegions := True
    else if Arg = '--dry-run' then
      Result.DryRun := True
    else if Arg = '--diff' then
      Result.ShowDiff := True
    else if Arg = '--sync-impl' then
      Result.SyncImpl := True
    else if Arg = '--sort-record-fields' then
      Result.SortRecordFields := True
    else if Arg = '--impl-class-order=interface' then
    begin
      Result.ImplClassOrder := icoInterface;
      ImplClassOrderGiven := True;
    end
    else if Arg = '--impl-class-order=appearance' then
    begin
      Result.ImplClassOrder := icoAppearance;
      ImplClassOrderGiven := True;
    end
    else if Arg = '--in-place' then
      Result.InPlace := True
    else if Copy(Arg, 1, 9) = '--suffix=' then
    begin
      Result.OutputSuffix := Copy(Arg, 10, Length(Arg) - 9);
      SuffixGiven := True;
      { An empty suffix would name the input file itself as the output.
        Overwriting originals is what --in-place is for: it says so on
        the command line, and only rewrites files that change. }
      if Result.OutputSuffix = '' then
      begin
        WriteLn('--suffix= needs some text; to sort files in place, use --in-place '
          + 'instead -- run "pasmembersort --help" for usage.');
        Halt(1);
      end;
    end
    else if Arg = '--jcf' then
      Result.Jcf := True
    else if Copy(Arg, 1, 15) = '--jcf-settings=' then
    begin
      Result.Jcf := True;
      Result.JcfSettings := RequiredValue(Arg, 15);
    end
    else if Copy(Arg, 1, 14) = '--jcf-program=' then
    begin
      Result.Jcf := True;
      Result.JcfProgram := RequiredValue(Arg, 14);
    end
    else if Copy(Arg, 1, 10) = '--threads=' then
      Result.MaxThreads := StrToIntDef(string(Copy(Arg, 11, Length(Arg) - 10)), Result.MaxThreads)
    else if Copy(Arg, 1, 2) = '--' then
    begin
      WriteLn(UTF8Encode('Unknown option "' + Arg + '" -- run "pasmembersort --help" for usage.'));
      Halt(1);
    end
    else
    begin
      SetLength(RawArgs, RawN + 1);
      RawArgs[RawN] := Arg;
      Inc(RawN);
    end;
  end;
  if Result.MaxThreads < 1 then
    Result.MaxThreads := 1;
  if Result.InPlace and SuffixGiven then
  begin
    WriteLn('--in-place and --suffix cannot be used together: --in-place writes back '
      + 'to the input file itself -- run "pasmembersort --help" for usage.');
    Halt(1);
  end;
  { Class groups are only ordered when --sync-impl gathers them; on its
    own the option changes nothing, so say so rather than ignore it. }
  if ImplClassOrderGiven and not Result.SyncImpl then
    WriteLn('Note: --impl-class-order has no effect without --sync-impl -- ignored.');
  { Wildcard expansion happens after every flag is parsed (so --suffix
    and --recursive apply regardless of where they appear on the line)
    and after all raw positional arguments are collected, so N below
    only ever grows. }
  N := 0;
  SeenFiles := TStringList.Create;
  try
    { Keys are already case-folded where needed, so compare exactly. }
    SeenFiles.CaseSensitive := True;
    SeenFiles.Sorted := True;
    for I := 0 to RawN - 1 do
    begin
      if HasWildcard(RawArgs[I]) then
        ExpandWildcardArg(RawArgs[I], Result.OutputSuffix, Recursive, AInputFiles, N)
      else
        { A plain filename (no wildcard characters) is always passed
          through as-is, even if it does not exist -- that failure
          surfaces later as a normal per-file read error, exactly as it
          always has, rather than being treated as a zero-match wildcard
          pattern here. }
        AddInputFile(RawArgs[I], AInputFiles, N);
    end;
  finally
    FreeAndNil(SeenFiles);
  end;
  { AddInputFile grows the array by doubling; trim the spare capacity. }
  SetLength(AInputFiles, N);
end;

{ The current local time with its offset from UTC:
  "2026-10-02 14:05:09 +02:00". }
function TimestampNow: string;
var
  Offset: Integer = 0;
  Sign: string = '+';
begin
  { GetLocalTimeOffset is UTC minus local time, in minutes. }
  Offset := -GetLocalTimeOffset;
  if Offset < 0 then
  begin
    Sign := '-';
    Offset := -Offset;
  end;
  Result := FormatDateTime('yyyy-mm-dd hh:nn:ss', Now, LogFormatSettings) + ' ' + Sign
    + Format('%.2d:%.2d', [Offset div 60, Offset mod 60]);
end;

procedure PrintRunFooter;
begin
  WriteLn('Finished:  ' + TimestampNow + ' (' + FormatElapsed(GetTickCount64 - RunStartTick) + ')');
end;

procedure PrintRunHeader(const ABuildStamp: string);
var
  Build: string = '';
begin
  RunStartTick := GetTickCount64;
  Build := 'FPC ' + {$I %FPCVERSION%} + ', ' + {$I %FPCTARGETCPU%} + '-'
    + LowerCase({$I %FPCTARGETOS%});
  if ABuildStamp <> '' then
    Build := 'built ' + StringReplace(ABuildStamp, '/', '-', [rfReplaceAll]) + ', ' + Build;
  WriteLn('pasmembersort ' + AppVersion + ' (' + Build + ')');
  WriteWrapped(UTF8Encode('Command:   ' + EchoedCommandLine), 11);
  WriteWrapped(UTF8Encode('Directory: ' + UnicodeString(GetCurrentDir)), 11);
  WriteLn('Started:   ' + TimestampNow);
  WriteLn('');
end;

procedure WriteWrapped(const AText: string; AIndent: Integer);
var
  Width: Integer = 0;
  Rest: UnicodeString = '';
  Indent: UnicodeString = '';
  Avail: Integer = 0;
  P: Integer = 0;
  Lead: Integer = 0;
  First: Boolean = True;
begin
  Width := ConsoleWidth;
  Rest := UTF8Decode(AText);
  { One column is kept free: a line that fills the window exactly makes
    some consoles add an empty line after it. }
  if (Width <= 0) or (Length(Rest) < Width) then
  begin
    WriteLn(AText);
    Exit;
  end;
  if AIndent > Width div 2 then
    AIndent := Width div 2;
  Indent := UnicodeString(StringOfChar(' ', AIndent));
  { Leading spaces (the "  [note]" indent) are kept and never broken at,
    and neither is the first line's label ("Command:   "): within the
    indent's width, a break would leave the label alone on its line. }
  Lead := 0;
  while (Lead < Length(Rest)) and (Rest[Lead + 1] = ' ') do
    Inc(Lead);
  if Lead < AIndent then
    Lead := AIndent;
  while True do
  begin
    if First then
      Avail := Width - 1
    else
      Avail := Width - 1 - AIndent;
    if Length(Rest) <= Avail then
      Break;
    { The last space that leaves a piece that fits; failing that (a long
      path, say), the first space after it, so the line runs over rather
      than splitting a word. }
    P := Avail + 1;
    while (P > Lead + 1) and not CanBreakAt(Rest, P) do
      Dec(P);
    if P <= Lead + 1 then
    begin
      P := Avail + 2;
      while (P <= Length(Rest)) and not CanBreakAt(Rest, P) do
        Inc(P);
      if P > Length(Rest) then
        Break;
    end;
    if First then
      WriteLn(UTF8Encode(TrimRight(Copy(Rest, 1, P - 1))))
    else
      WriteLn(UTF8Encode(Indent + TrimRight(Copy(Rest, 1, P - 1))));
    Rest := TrimLeft(Copy(Rest, P + 1, Length(Rest)));
    First := False;
    Lead := 0;
  end;
  if First then
    WriteLn(UTF8Encode(Rest))
  else
    WriteLn(UTF8Encode(Indent + Rest));
end;

end.
