{ uFileWorker.pas
  Carries input files through the pipeline -- read -> parse -> sort ->
  rewrite -> write -- on a pool of worker threads.

  Each input file is one TFileJob. A fixed pool of TJobPoolThread
  workers (--threads of them) shares one job counter: each worker
  claims the next unclaimed job with an atomic increment, runs it, marks
  it Done, and claims the next, until none are left. Sorting a single
  class is fast, but sorting a batch of many units in parallel is not --
  that is where the threads pay for themselves -- and a pool of a few
  workers, rather than one thread per file, keeps a run over tens of
  thousands of files cheap. The main program reports and frees each job
  in input order as soon as it is Done; a pool thread never touches a
  job again after marking it Done, so that is safe at any moment.

  With --in-place, the result replaces the input file itself -- but only
  when sorting actually changes it, so an already-sorted file keeps its
  timestamp and an editor that has it open sees nothing to reload. The
  new content goes to a temporary file beside the original first, which
  then takes the original's place, so a failed write (a full disk, say)
  can never leave the original half-written.

  With --jcf, the sorted text is then formatted by the Jedi Code
  Formatter (uJcfFormatter), see TFileJob.FormatSorted.

  Before anything is written, every result is checked twice:
    1. uVerify confirms the output holds exactly the same tokens as the
       input (a pure rearrangement: nothing lost, nothing duplicated).
       If not, the file is reported as FAILED and nothing is written.
    2. The whole pipeline is run again on its own output, which must
       come back unchanged (sorting is idempotent). If it does not, the
       file is still written -- nothing was lost -- but a warning is
       logged, since it points at an unstable ordering decision. }
unit uFileWorker;

{$mode objfpc}{$H+}{$J-}

interface

uses
  Classes, SysUtils, uSortTypes, uFileEncoding, uPasLexer, uPasMemberParser, uMemberSorter,
  uImplSorter, uSourceRewriter, uVerify, uJcfFormatter;

type
  { What --jcf did for a file: not asked for, done, or not possible (the
    log says why; the file is then sorted only). }
  TFormatState = (fsNone, fsFormatted, fsFailed);

  TProcessStats = record
    TypeBlocksSorted: Integer;
    TypeBlocksSkipped: Integer;
    ImplGroupsReordered: Integer;
    ImplRoutinesGathered: Integer;
  end;

  { Runs the full parse -> sort -> plan -> rewrite pipeline on one
    unit's source text (LF line endings) and returns the result. Pure:
    touches no files. }
function ProcessSource(const Source: UnicodeString; const AOptions: TSortOptions;
  var ALog: TProcessLogArray; out AStats: TProcessStats): UnicodeString;

type
  { One input file's trip through the pipeline, and its results. The
    main program creates it, whichever pool thread claims it calls Run
    and then MarkDone, and the main program reads the results and frees
    it once Done is True. }
  TFileJob = class(TObject)
  private
    FDiffText: UnicodeString;
    { 0 while the job is pending or running, 1 once it is finished;
      only ever accessed atomically (see MarkDone and GetDone). }
    FDone: LongInt;
    FFormatState: TFormatState;
    FImplRoutinesGathered: Integer;
    FImplRunsSorted: Integer;
    FInputFile: UnicodeString;
    FLog: TProcessLogArray;
    FOptions: TSortOptions;
    FOutputFile: UnicodeString;
    FSuccess: Boolean;
    FTypeBlocksSkipped: Integer;
    FTypeBlocksSorted: Integer;
    FWouldChange: Boolean;
    FWritten: Boolean;
    { --jcf: formats ASorted, the sorted text of ASource, in AText.
      Returns False, leaving AText alone, if that cannot be done.

      JCF run again on its own output often changes it again, and on
      about one unit in seven it goes back and forth between two layouts
      for ever. Formatting can also change what sorting sees. So sorting
      and formatting are repeated until a result comes back that was seen
      before: the only one in the round from there on when they have
      settled, else one of a few, of which the first in plain character
      order is taken. Either way the next run on that result ends up at
      the same one, so a file is not rewritten each time. }
    function FormatSorted(const ASource, ASorted: UnicodeString;
      const AInfo: TFileEncodingInfo; var AText: UnicodeString): Boolean;
    function GetDone: Boolean;

  public
    constructor Create(const AInputFile: UnicodeString; const AOptions: TSortOptions);
    { Called by the pool thread as its very last access to the job: once
      Done reads True, the main program may free the job at any moment.
      The atomic exchange also makes every result written by Run
      visible to the main thread before Done does. }
    procedure MarkDone;
    { Records a failure that escaped Run itself, so the job is still
      reported (as FAILED, with the message) instead of being lost. }
    procedure RecordFailure(const AMessage: UnicodeString);
    { Runs the whole pipeline for this file and stores the results.
      Every error is caught and logged; Success says how it went. }
    procedure Run;
    { Populated only when Options.ShowDiff is set: a unified-style,
      line-based diff between the original and the would-be sorted
      source, ready to print. Empty if ShowDiff is False or if
      WouldChange is False. }
    property DiffText: UnicodeString read FDiffText;
    { True once the job has finished (successfully or not) and no pool
      thread will touch it again. Safe to poll from any thread. }
    property Done: Boolean read GetDone;
    property FormatState: TFormatState read FFormatState;
    property ImplRoutinesGathered: Integer read FImplRoutinesGathered;
    property ImplRunsSorted: Integer read FImplRunsSorted;
    property InputFile: UnicodeString read FInputFile;
    property Log: TProcessLogArray read FLog;
    property OutputFile: UnicodeString read FOutputFile;
    property Success: Boolean read FSuccess;
    property TypeBlocksSkipped: Integer read FTypeBlocksSkipped;
    property TypeBlocksSorted: Integer read FTypeBlocksSorted;
    { True if sorting would change (or did change) the file's content.
      Meaningful in every mode, but this is the property callers care
      about specifically for --dry-run/--diff, where WriteSourceFile is
      never called and OutputFile/Success alone can't answer "did this
      file actually need sorting?". }
    property WouldChange: Boolean read FWouldChange;
    { True if Run wrote a file: always the output file in the normal
      mode, never with --dry-run/--diff, and with --in-place only when
      the input file actually changed. }
    property Written: Boolean read FWritten;
  end;

  TFileJobArray = array of TFileJob;

  { One worker of the pool. All workers share the job array and one
    counter of claimed jobs; each keeps claiming the next unclaimed job
    (an atomic increment of that counter) and running it until none are
    left, then ends. }
  TJobPoolThread = class(TThread)
  private
    FJobs: TFileJobArray;
    FNextJob: PLongInt;

  protected
    procedure Execute; override;

  public
    { AJobs is shared, not copied: the main program frees finished jobs
      (and nils their slots) while the pool is still running. ANextJob
      points at the pool's shared counter, which must start at 0. The
      thread is created suspended; call Start. }
    constructor Create(const AJobs: TFileJobArray; ANextJob: PLongInt);
  end;

implementation

uses
  uSmart{$IFDEF UNIX}, BaseUnix{$ENDIF};

function BuildOutputFileName(const AInputFile, ASuffix: UnicodeString): UnicodeString;
var
  Ext: UnicodeString = '';
  Base: UnicodeString = '';
begin
  Ext := UnicodeString(ExtractFileExt(string(AInputFile)));
  Base := Copy(AInputFile, 1, Length(AInputFile) - Length(Ext));
  { Re-running pasmembersort on its own previous output (e.g.
    "uWidget_sorted.pas") should overwrite that same file again, not
    pile up "uWidget_sorted_sorted.pas" -- these outputs are expendable
    and regenerable, not something to keep incrementally-numbered
    copies of. If the base name already ends with the suffix, don't
    append it a second time. }
  if (ASuffix <> '') and (Length(Base) >= Length(ASuffix))
    and (Copy(Base, Length(Base) - Length(ASuffix) + 1, Length(ASuffix)) = ASuffix) then
    Result := Base + Ext
  else
    Result := Base + ASuffix + Ext;
end;

const
  { Largest changed region --diff compares line by line, in cells
    (changed old lines x changed new lines): one bit each, so 500M cells
    -- about 22,000 x 22,000 lines -- is 62 MB and a few seconds. Beyond
    it the diff would be both slow and far too long to read, so a
    one-line summary is shown. }
  MaxDiffCells = Int64(500000000);
  { Most rounds of sorting and formatting tried with --jcf. Two or three
    settle most units. }
  MaxFormatRounds = 12;

{ Builds a minimal unified-style line diff between AOldLines and
  ANewLines. Output uses "+"/"-" line prefixes and a leading
  "@@ file @@" header, deliberately simple rather than full unified-diff
  hunk-header format, since this is meant for a human skimming --diff
  output in a terminal, not for feeding to `patch`.

  The lines both versions share at the start and at the end are skipped
  first; the rest is compared with the classic longest-common-
  subsequence (LCS) method. Only two rows of LCS lengths are kept, plus
  one bit per cell recording which way the walk goes, so memory is
  (changed old lines x changed new lines) / 8 bytes rather than four
  bytes per cell -- the full table ran out of memory on units of a
  hundred thousand lines and more. A changed region larger than
  MaxDiffCells is summarized instead of diffed. }
function BuildUnifiedDiff(const AFileLabel: UnicodeString;
  const AOldLines, ANewLines: TStringArray): UnicodeString;
var
  N: Integer = 0;
  M: Integer = 0;
  Lo: Integer = 0;
  OldHi: Integer = 0;
  NewHi: Integer = 0;
  RN: Integer = 0;
  RM: Integer = 0;
  I: Integer = 0;
  J: Integer = 0;
  Cell: Int64 = 0;
  Cur: array of Integer;
  Next: array of Integer;
  Tmp: array of Integer;
  { Bit (I * RM + J) set: at that cell, take the new line ("+") when
    the two lines differ; clear: take the old line ("-"). }
  TakeNew: array of Byte;
  SB: TUnicodeStringBuilder;
  SBOwner: specialize TOwned<TUnicodeStringBuilder>;
begin
  N := Length(AOldLines);
  M := Length(ANewLines);
  { Common prefix and suffix: unchanged lines produce no output. }
  Lo := 0;
  while (Lo < N) and (Lo < M) and (AOldLines[Lo] = ANewLines[Lo]) do
    Inc(Lo);
  OldHi := N;
  NewHi := M;
  while (OldHi > Lo) and (NewHi > Lo) and (AOldLines[OldHi - 1] = ANewLines[NewHi - 1]) do
  begin
    Dec(OldHi);
    Dec(NewHi);
  end;
  RN := OldHi - Lo;
  RM := NewHi - Lo;
  SB := SBOwner.Own(TUnicodeStringBuilder.Create);
  SB.Append('@@ ' + AFileLabel + ' @@' + sLineBreak);
  if Int64(RN) * Int64(RM) > MaxDiffCells then
  begin
    SB.Append('(diff not shown: the changed part spans ' + UnicodeString(IntToStr(RN))
      + ' original and ' + UnicodeString(IntToStr(RM)) + ' sorted lines, lines '
      + UnicodeString(IntToStr(Lo + 1)) + '-' + UnicodeString(IntToStr(OldHi))
      + ' of the original -- too large to compare line by line; write the sorted '
      + 'file (without --dry-run/--diff) and compare it with a diff tool)' + sLineBreak);
    Result := UnicodeString(SB.ToString);
    Exit;
  end;
  TakeNew := nil;
  Cur := nil;
  Next := nil;
  if (RN > 0) and (RM > 0) then
  begin
    SetLength(TakeNew, (Int64(RN) * RM + 7) div 8);
    SetLength(Cur, RM + 1);
    SetLength(Next, RM + 1);
    { Next is row I + 1 of the LCS lengths (all zero below the last
      row), Cur is row I; column RM is always zero. }
    for I := RN - 1 downto 0 do
    begin
      Cur[RM] := 0;
      for J := RM - 1 downto 0 do
        if AOldLines[Lo + I] = ANewLines[Lo + J] then
          Cur[J] := Next[J + 1] + 1
        else if Next[J] >= Cur[J + 1] then
          Cur[J] := Next[J]
        else
        begin
          Cur[J] := Cur[J + 1];
          Cell := Int64(I) * RM + J;
          TakeNew[Cell shr 3] := TakeNew[Cell shr 3] or (1 shl (Cell and 7));
        end;
      Tmp := Next;
      Next := Cur;
      Cur := Tmp;
    end;
  end;
  I := 0;
  J := 0;
  while (I < RN) and (J < RM) do
  begin
    if AOldLines[Lo + I] = ANewLines[Lo + J] then
    begin
      Inc(I);
      Inc(J);
      Continue;
    end;
    Cell := Int64(I) * RM + J;
    if (TakeNew[Cell shr 3] and (1 shl (Cell and 7))) = 0 then
    begin
      SB.Append('-' + AOldLines[Lo + I] + sLineBreak);
      Inc(I);
    end
    else
    begin
      SB.Append('+' + ANewLines[Lo + J] + sLineBreak);
      Inc(J);
    end;
  end;
  while I < RN do
  begin
    SB.Append('-' + AOldLines[Lo + I] + sLineBreak);
    Inc(I);
  end;
  while J < RM do
  begin
    SB.Append('+' + ANewLines[Lo + J] + sLineBreak);
    Inc(J);
  end;
  Result := UnicodeString(SB.ToString);
end;

{ --in-place: writes AContent over AFileName without ever leaving it
  half-written. The new content is written in full to a temporary file
  in the same folder (WriteSourceFile builds the whole byte image before
  creating it), which then takes the original's place:
    * on Unix-like systems with one atomic rename, after giving the
      temporary file the original's permission bits;
    * on Windows, where a file cannot be renamed over an existing one,
      by renaming the original aside first and restoring it if the
      second rename fails.
  A symbolic link on Unix is written through instead, so it stays a
  link to the same file. On any failure the temporary file is removed,
  the original is left as it was, and the exception is passed on (the
  file is then reported as failed). }
procedure ReplaceSourceFile(const AFileName, AContent: UnicodeString;
  const AInfo: TFileEncodingInfo);
var
  TmpName: UnicodeString = '';
  {$IFDEF UNIX}
  Info: Stat;
  {$ELSE}
  BakName: UnicodeString = '';
  {$ENDIF}
begin
  TmpName := CombinePath(UnicodeString(ExtractFileDir(string(AFileName))),
    UnicodeString(ExtractFileName(string(AFileName))) + '.pasmembersort-tmp');
  {$IFDEF UNIX}
  Info := Default(Stat);
  if (fpLStat(string(AFileName), Info) = 0) and fpS_ISLNK(Info.st_mode) then
  begin
    WriteSourceFile(AFileName, AContent, AInfo);
    Exit;
  end;
  {$ENDIF}
  try
    WriteSourceFile(TmpName, AContent, AInfo);
    {$IFDEF UNIX}
    if fpStat(string(AFileName), Info) = 0 then
      fpChmod(string(TmpName), Info.st_mode and &7777);
    if fpRename(string(TmpName), string(AFileName)) <> 0 then
      raise EInOutError.Create('Could not replace "' + string(AFileName) + '": '
        + SysErrorMessage(fpGetErrno));
    {$ELSE}
    BakName := CombinePath(UnicodeString(ExtractFileDir(string(AFileName))),
      UnicodeString(ExtractFileName(string(AFileName))) + '.pasmembersort-bak');
    if FileExists(string(BakName)) then
      DeleteFile(string(BakName));
    if not RenameFile(string(AFileName), string(BakName)) then
      raise EInOutError.Create('Could not replace "' + string(AFileName)
        + '": it could not be renamed (is it open in another program?)');
    if not RenameFile(string(TmpName), string(AFileName)) then
    begin
      RenameFile(string(BakName), string(AFileName));
      raise EInOutError.Create('Could not replace "' + string(AFileName)
        + '": the sorted copy could not be renamed into its place');
    end;
    DeleteFile(string(BakName));
    {$ENDIF}
  except
    if FileExists(string(TmpName)) then
      DeleteFile(string(TmpName));
    raise;
  end;
end;

{ Splits AText (LF-only line endings, as produced by ReadSourceFile)
  into an array of lines with the line breaks stripped, for line-based
  diffing. A trailing empty "line" after a final LF is dropped so a
  file ending in a newline doesn't show a spurious empty final line in
  the diff -- matching how every ordinary text-file diff tool treats
  a trailing newline. }
function SplitLines(const AText: UnicodeString): TStringArray;
var
  Parts: TStringArray;
  Count: Integer = 0;
  Start: Integer = 0;
  I: Integer = 0;
  Len: Integer = 0;
begin
  Len := Length(AText);
  Parts := Default(TStringArray);
  Count := 0;
  Start := 1;
  I := 1;
  while I <= Len do
  begin
    if AText[I] = #10 then
    begin
      SetLength(Parts, Count + 1);
      Parts[Count] := Copy(AText, Start, I - Start);
      Inc(Count);
      Start := I + 1;
    end;
    Inc(I);
  end;
  if Start <= Len then
  begin
    SetLength(Parts, Count + 1);
    Parts[Count] := Copy(AText, Start, Len - Start + 1);
    Inc(Count);
  end;
  Result := Parts;
end;

constructor TFileJob.Create(const AInputFile: UnicodeString; const AOptions: TSortOptions);
begin
  inherited Create;
  FInputFile := AInputFile;
  FOptions := AOptions;
  FLog := Default(TProcessLogArray);
  FSuccess := False;
  FOutputFile := '';
  FTypeBlocksSorted := 0;
  FTypeBlocksSkipped := 0;
  FFormatState := fsNone;
  FImplRunsSorted := 0;
  FImplRoutinesGathered := 0;
  FWouldChange := False;
  FWritten := False;
  FDiffText := '';
  FDone := 0;
end;

function TFileJob.FormatSorted(const ASource, ASorted: UnicodeString;
  const AInfo: TFileEncodingInfo; var AText: UnicodeString): Boolean;
var
  Seen: TStringArray;
  Current: UnicodeString = '';
  Formatted: UnicodeString = '';
  Problem: UnicodeString = '';
  Round: Integer = 0;
  I: Integer = 0;
  J: Integer = 0;
  Best: Integer = 0;
  ScratchLog: TProcessLogArray;
  ScratchStats: TProcessStats;
begin
  Result := False;
  { What is comment and what is code is uncertain here (see
    ProcessSource), so the result could not be checked. }
  if HasImplicitNestedComment(ASource) then
  begin
    AddLogEntry(FLog, lkWarning, 'Not formatted either, for the same reason.');
    Exit;
  end;
  ScratchLog := Default(TProcessLogArray);
  ScratchStats := Default(TProcessStats);
  Seen := Default(TStringArray);
  SetLength(Seen, 1);
  Seen[0] := ASource;
  Current := ASorted;
  for Round := 1 to MaxFormatRounds do
  begin
    if not FormatWithJcf(Current, FInputFile, AInfo, FOptions, Formatted, Problem) then
    begin
      AddLogEntry(FLog, lkWarning, 'Not formatted: JCF could not format it -- '
        + Problem + '.');
      Exit;
    end;
    if not VerifySameCode(Current, Formatted, Problem) then
    begin
      AddLogEntry(FLog, lkWarning, 'Not formatted: JCF changed more than the layout '
        + '-- ' + Problem + '. This may be a setting that rewrites code, such as sorting the '
        + 'uses clause or adding begin/end.');
      Exit;
    end;
    for I := 0 to High(Seen) do
      if Seen[I] = Formatted then
      begin
        Best := I;
        for J := I + 1 to High(Seen) do
          if Seen[J] < Seen[Best] then
            Best := J;
        AText := Seen[Best];
        Result := True;
        Exit;
      end;
    SetLength(Seen, Length(Seen) + 1);
    Seen[High(Seen)] := Formatted;
    Current := ProcessSource(Formatted, FOptions, ScratchLog, ScratchStats);
    if (Current <> Formatted) and not VerifySameTokens(Formatted, Current, Problem) then
    begin
      AddLogEntry(FLog, lkWarning, 'Not formatted: sorting the formatted text failed '
        + 'verification -- ' + Problem + '. Please report this as a bug.');
      Exit;
    end;
  end;
  AddLogEntry(FLog, lkWarning, 'JCF still changes the layout after '
    + UnicodeString(IntToStr(MaxFormatRounds)) + ' rounds, so formatting this file again may '
    + 'change it again.');
  AText := Formatted;
  Result := True;
end;

function TFileJob.GetDone: Boolean;
begin
  { An atomic read (compare-and-swap with itself) carries the memory
    barrier that makes the results written before MarkDone visible to
    the reading thread. }
  Result := InterlockedCompareExchange(FDone, 0, 0) <> 0;
end;

procedure TFileJob.MarkDone;
begin
  InterlockedExchange(FDone, 1);
end;

procedure TFileJob.RecordFailure(const AMessage: UnicodeString);
begin
  FSuccess := False;
  AddLogEntry(FLog, lkError, AMessage);
end;

procedure TFileJob.Run;
var
  EncInfo: TFileEncodingInfo;
  Source: UnicodeString = '';
  NewSource: UnicodeString = '';
  SecondPass: UnicodeString = '';
  Stats: TProcessStats;
  SecondStats: TProcessStats;
  ScratchLog: TProcessLogArray;
  Problem: UnicodeString = '';
begin
  EncInfo := Default(TFileEncodingInfo);
  Stats := Default(TProcessStats);
  SecondStats := Default(TProcessStats);
  ScratchLog := Default(TProcessLogArray);
  try
    Source := ReadSourceFile(FInputFile, EncInfo);
    if EncInfo.Legacy8Bit then
      AddLogEntry(FLog, lkInfo, 'This file is not valid UTF-8 (probably a legacy code page such '
        + 'as CP437, CP850 or Windows-1252); its non-ASCII bytes are kept exactly as they are, '
        + 'byte for byte, rather than converted.');
    NewSource := ProcessSource(Source, FOptions, FLog, Stats);
    FTypeBlocksSorted := Stats.TypeBlocksSorted;
    FTypeBlocksSkipped := Stats.TypeBlocksSkipped;
    FImplRunsSorted := Stats.ImplGroupsReordered;
    FImplRoutinesGathered := Stats.ImplRoutinesGathered;
    if FOptions.InPlace then
      FOutputFile := FInputFile
    else
      FOutputFile := BuildOutputFileName(FInputFile, FOptions.OutputSuffix);
    if NewSource <> Source then
    begin
      if not VerifySameTokens(Source, NewSource, Problem) then
      begin
        AddLogEntry(FLog, lkError, 'Verification failed -- ' + Problem
          + '. Nothing was written for this file; please report this as a bug.');
        FSuccess := False;
        Exit;
      end;
      SecondPass := ProcessSource(NewSource, FOptions, ScratchLog, SecondStats);
      if SecondPass <> NewSource then
        AddLogEntry(FLog, lkWarning, 'Sorting this file a second time would change it again '
          + '(the result is not stable); the first result was still verified as a pure '
          + 'rearrangement and written. Please report this.');
    end;
    if FOptions.Jcf then
    begin
      if FormatSorted(Source, NewSource, EncInfo, NewSource) then
        FFormatState := fsFormatted
      else
        FFormatState := fsFailed;
    end;
    FWouldChange := NewSource <> Source;
    if FOptions.ShowDiff and FWouldChange then
      FDiffText := BuildUnifiedDiff(FInputFile, SplitLines(Source), SplitLines(NewSource));
    { --dry-run (and, implicitly, --diff, which is only useful as a
      preview and would be pointless if it also wrote a file) never
      touches the filesystem beyond the read above -- parsing, sorting,
      and rewriting all still run in full, since that's the only way to
      know whether -- and how -- the file would change. }
    if not (FOptions.DryRun or FOptions.ShowDiff) then
    begin
      if not FOptions.InPlace then
      begin
        WriteSourceFile(FOutputFile, NewSource, EncInfo);
        FWritten := True;
      end
      else if FWouldChange then
      begin
        ReplaceSourceFile(FInputFile, NewSource, EncInfo);
        FWritten := True;
      end;
    end;
    FSuccess := True;
  except
    on E: Exception do
    begin
      FSuccess := False;
      AddLogEntry(FLog, lkError, UnicodeString(E.Message));
    end;
  end;
end;

constructor TJobPoolThread.Create(const AJobs: TFileJobArray; ANextJob: PLongInt);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FJobs := AJobs;
  FNextJob := ANextJob;
end;

procedure TJobPoolThread.Execute;
var
  Idx: LongInt = 0;
  Job: TFileJob;
begin
  while not Terminated do
  begin
    { InterlockedIncrement returns the new value: the first claim on a
      counter starting at 0 gets job 0. }
    Idx := InterlockedIncrement(FNextJob^) - 1;
    if Idx > High(FJobs) then
      Break;
    Job := FJobs[Idx];
    try
      try
        Job.Run;
      except
        { Run catches every Exception itself; this only guards against
          anything that still escapes, so the job is reported as failed
          instead of the pool thread dying with it. }
        on E: Exception do
          Job.RecordFailure('Unexpected error: ' + UnicodeString(E.Message));
        else
          Job.RecordFailure('Unexpected error.');
      end;
    finally
      { Last access to Job: from here on the main program may free it. }
      Job.MarkDone;
    end;
  end;
end;

function ProcessSource(const Source: UnicodeString; const AOptions: TSortOptions;
  var ALog: TProcessLogArray; out AStats: TProcessStats): UnicodeString;
var
  Blocks: TTypeBlockArray;
  Plan: TImplPlan;
  ImplBailout: UnicodeString = '';
  I: Integer = 0;
begin
  AStats := Default(TProcessStats);
  Blocks := Default(TTypeBlockArray);
  { Where a comment holds another comment, what is comment and what is
    code depends on the compiler mode: FPC's own modes nest comments,
    Delphi/TP modes end a comment at its first closing brace. If the
    file does not say which mode applies before such a comment (its
    mode may come from an include file or the compiler's command line),
    either reading could be wrong -- and a wrong one can cut a routine
    in two -- so the file is left exactly as it is. }
  if HasImplicitNestedComment(Source) then
  begin
    AddLogEntry(ALog, lkWarning, 'File left unchanged: it has a comment inside a comment, which '
      + 'FPC and ObjFPC modes read as nested and Delphi/TP modes do not, and the file does not '
      + 'say which mode it is compiled in before that point (it may come from an include file '
      + 'or the compiler''s command line). Adding the right {$mode ...} line near the top lets '
      + 'it be sorted.');
    Result := Source;
    Exit;
  end;
  Plan := TImplPlan.Create;
  try
    Blocks := FindTypeBlocks(Source);
    DetectImplementationCaseMismatches(Source, Blocks);
    for I := 0 to High(Blocks) do
      if Blocks[I].Supported then
        SortTypeBlock(Blocks[I], AOptions);
    { SortTypeBlock itself may decline a block (e.g. when a record's
      field order could not be preserved), so count afterwards. }
    for I := 0 to High(Blocks) do
      if Blocks[I].Supported then
        Inc(AStats.TypeBlocksSorted)
      else
        Inc(AStats.TypeBlocksSkipped);
    if ParseImplementationSection(Source, Blocks, Plan, ImplBailout) then
    begin
      PlanImplementation(Plan, Blocks, AOptions, ALog);
      AStats.ImplGroupsReordered := Plan.GroupsReordered;
      AStats.ImplRoutinesGathered := Plan.RoutinesGathered;
    end
    else
      AddLogEntry(ALog, lkWarning, 'Implementation section left unchanged: ' + ImplBailout + '.');
    Result := RewriteSource(Source, Blocks, Plan, ALog);
  finally
    Plan.Free;
    for I := 0 to High(Blocks) do
      Blocks[I].Free;
  end;
end;

end.
