{ pasmembersort.lpr
  Command-line entry point. Option parsing, wildcard expansion, the
  help/version/license screens and the run header/footer live in
  uCommandLine.pas (the notice text itself in uLicense.pas); this file
  only runs the worker threads and prints the summary. See README.md
  (or run "pasmembersort --help") for usage, and license.txt (or run
  "pasmembersort --license") for the license.

  Each input file becomes a TFileJob; a pool of --threads worker
  threads (see uFileWorker) runs them, while this main thread reports
  each finished job in input order and frees it straight away -- so
  output appears as the run progresses, and memory stays flat however
  many files there are. }
program pasmembersort;

{$mode objfpc}{$H+}{$J-}

uses
  {$IFDEF UNIX}cthreads, cwstring,{$ENDIF}
  Classes, SysUtils, uSortTypes, uFileWorker, uJcfFormatter, uCommandLine;

const
  { How long the report may wait on one file before saying, once, which
    file it is waiting for -- so a very large unit holding up the
    in-order report is not mistaken for a hang. }
  StillWorkingAfterMs = 10000;

type
  TPoolArray = array of TJobPoolThread;

var
  Options: TSortOptions;
  InputFiles: TStringArray;
  Jobs: TFileJobArray;
  Pool: TPoolArray;
  NextJob: LongInt = 0;
  PoolSize: Integer = 0;
  J: Integer;
  TotalSorted: Integer = 0;
  TotalSkipped: Integer = 0;
  TotalFailed: Integer = 0;
  TotalImplRuns: Integer = 0;
  TotalWouldChange: Integer = 0;
  TotalGathered: Integer = 0;
  TotalFormatted: Integer = 0;
  TotalNotFormatted: Integer = 0;
  JcfProblem: UnicodeString = '';
  ActionWord: string = '';
  WaitStart: QWord = 0;
  StillWorkingShown: Boolean = False;

{ The counts for a result line, in brackets after a space; '' if there
  are none to show. }
function Counts(AJob: TFileJob; ADryRun: Boolean): string;
begin
  Result := JobCountsText(AJob.TypeBlocksSorted, AJob.TypeBlocksSkipped,
    AJob.ImplRunsSorted, AJob.ImplRoutinesGathered, ADryRun);
  if AJob.FormatState <> fsNone then
  begin
    if Result <> '' then
      Result := Result + ', ';
    if AJob.FormatState = fsFormatted then
      Result := Result + 'formatted'
    else
      Result := Result + 'not formatted';
  end;
  if Result <> '' then
    Result := ' (' + Result + ')';
end;

{ What a file that needed nothing already was. }
function AlreadyText(AJob: TFileJob): string;
begin
  Result := 'already sorted';
  if AJob.FormatState = fsFormatted then
    Result := Result + ' and formatted';
end;

{ The --jcf part of the closing "Done:" line; '' without --jcf.
  JcfProblem is only set here when JCF could not be used. }
function FormatTotals: string;
begin
  Result := '';
  if Options.Jcf then
    Result := Format(' %d formatted, %d could not be formatted.',
      [TotalFormatted, TotalNotFormatted])
  else if JcfProblem <> '' then
    Result := ' Not formatted: see the note at the start.';
end;

{ Prints one finished job's result line and log, and adds its counts to
  the run totals. Result lines are word-wrapped to a console window's
  width, continuing indented by ResultIndent. }
procedure ReportJob(AJob: TFileJob);
const
  ResultIndent = 4;
var
  Line: string = '';
begin
  if AJob.Success then
  begin
    if Options.DryRun or Options.ShowDiff then
    begin
      if AJob.WouldChange then
        WriteWrapped(UTF8Encode(string(AJob.InputFile)) + ': ' + ActionWord
          + Counts(AJob, True), ResultIndent)
      else
        WriteWrapped(UTF8Encode(string(AJob.InputFile)) + ': ' + AlreadyText(AJob) + ', no change',
          ResultIndent);
      if Options.ShowDiff and AJob.WouldChange then
        WriteLn(UTF8Encode(string(AJob.DiffText)));
    end
    else if Options.InPlace then
    begin
      if AJob.Written then
        WriteWrapped(UTF8Encode(string(AJob.InputFile)) + ': sorted in place'
          + Counts(AJob, False), ResultIndent)
      else
        WriteWrapped(UTF8Encode(string(AJob.InputFile)) + ': ' + AlreadyText(AJob)
          + ', not rewritten', ResultIndent);
    end
    else
    begin
      Line := Counts(AJob, False);
      if Line = '' then
        Line := ' (already sorted)';
      WriteWrapped(UTF8Encode(string(AJob.InputFile) + ' -> ' + string(AJob.OutputFile)) + Line,
        ResultIndent);
    end;
    Inc(TotalSorted, AJob.TypeBlocksSorted);
    Inc(TotalSkipped, AJob.TypeBlocksSkipped);
    Inc(TotalImplRuns, AJob.ImplRunsSorted);
    Inc(TotalGathered, AJob.ImplRoutinesGathered);
    if AJob.WouldChange then
      Inc(TotalWouldChange);
    if AJob.FormatState = fsFormatted then
      Inc(TotalFormatted)
    else if AJob.FormatState = fsFailed then
      Inc(TotalNotFormatted);
  end
  else
  begin
    WriteLn(UTF8Encode(string(AJob.InputFile) + ' -> FAILED'));
    Inc(TotalFailed);
  end;
  PrintLog(AJob.Log);
  { Redirected to a file or a pipe, standard output is block-buffered:
    without this, a run that is stopped (or seems stuck) leaves a log
    that ends partway through an earlier file's report, pointing at the
    wrong file. }
  Flush(Output);
end;

{$R *.res}

begin
  Options := DefaultSortOptions;
  InputFiles := Default(TStringArray);

  { No arguments at all: the user is most likely asking what this tool
    does, so show the help (a successful outcome, hence exit code 0). }
  if ParamCount = 0 then
  begin
    PrintUsage;
    Halt(0);
  end;

  { Every run opens by saying what ran, where and when -- the version
    and build, the command line, the working directory, the time -- so
    a saved log is self-describing. Not for a --help, --version or
    --license request. The build stamp is taken here because the main
    program is compiled on every build. }
  if not IsInfoRequest then
    PrintRunHeader({$I %DATE%} + ' ' + {$I %TIME%});

  Options := ParseOptions(InputFiles);

  { Arguments were given, but none of them named a file (only options,
    or wildcard patterns that matched nothing). }
  if Length(InputFiles) = 0 then
  begin
    WriteLn('No input files to sort -- run "pasmembersort --help" for usage.');
    Halt(1);
  end;

  if Options.Jcf then
  begin
    if CheckJcf(Options, JcfProblem) then
    begin
      WriteLn(UTF8Encode(string('JCF:       ' + Options.JcfProgram)));
      WriteLn(UTF8Encode(string('Settings:  ' + Options.JcfSettings)));
    end
    else
    begin
      { The files can still be sorted. }
      Options.Jcf := False;
      WriteWrapped(UTF8Encode(string('Note: sorting only, not formatting -- ' + JcfProblem + '.')), 6);
    end;
    WriteLn('');
  end;

  { --diff implies --dry-run behavior at the file-writing level (see
    TFileJob.Run), but ActionWord below is purely cosmetic
    -- it just picks which verb reads correctly in the per-file summary
    line, since "-> outputfile" is misleading when no file was written. }
  if Options.DryRun or Options.ShowDiff then
    ActionWord := 'would sort'
  else
    ActionWord := '->';

  Jobs := Default(TFileJobArray);
  SetLength(Jobs, Length(InputFiles));
  for J := 0 to High(InputFiles) do
    Jobs[J] := TFileJob.Create(InputFiles[J], Options);

  PoolSize := Options.MaxThreads;
  if PoolSize > Length(Jobs) then
    PoolSize := Length(Jobs);
  Pool := Default(TPoolArray);
  SetLength(Pool, PoolSize);
  NextJob := 0;
  for J := 0 to PoolSize - 1 do
  begin
    Pool[J] := TJobPoolThread.Create(Jobs, @NextJob);
    Pool[J].Start;
  end;

  { Report in input order as jobs complete. A finished job is never
    touched by a pool thread again, so it can be freed here at once.
    A 1 ms sleep while waiting costs nothing measurable next to parsing
    a file, and avoids TThread.WaitFor's 100 ms polling granularity.
    If one file keeps the report waiting for long, say which -- once,
    on standard error, so it never ends up inside a redirected log. }
  for J := 0 to High(Jobs) do
  begin
    WaitStart := GetTickCount64;
    StillWorkingShown := False;
    while not Jobs[J].Done do
    begin
      if (not StillWorkingShown) and (GetTickCount64 - WaitStart >= StillWorkingAfterMs) then
      begin
        WriteLn(StdErr, UTF8Encode('(still working on ' + string(Jobs[J].InputFile)
          + ' -- a very large unit can take a while)'));
        Flush(StdErr);
        StillWorkingShown := True;
      end;
      Sleep(1);
    end;
    ReportJob(Jobs[J]);
    FreeAndNil(Jobs[J]);
  end;

  for J := 0 to PoolSize - 1 do
  begin
    Pool[J].WaitFor;
    Pool[J].Free;
  end;

  WriteLn('');
  if Options.DryRun or Options.ShowDiff then
    WriteWrapped(Format('Done: %d file(s), %d would change, %d type(s), '
      + '%d implementation run(s), %d routine(s) gathered, %d failed.',
      [Length(InputFiles), TotalWouldChange, TotalSorted, TotalImplRuns, TotalGathered, TotalFailed])
      + FormatTotals, 6)
  else
    WriteWrapped(Format('Done: %d file(s), %d type(s) sorted, %d left unchanged, '
      + '%d implementation run(s) sorted, %d routine(s) gathered, %d failed.',
      [Length(InputFiles), TotalSorted, TotalSkipped, TotalImplRuns, TotalGathered, TotalFailed])
      + FormatTotals, 6);
  PrintRunFooter;

  if TotalFailed > 0 then
    Halt(1);
end.
