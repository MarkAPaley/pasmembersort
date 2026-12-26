{ uJcfFormatter.pas
  Runs the Jedi Code Formatter's command-line program (jcf) on one
  unit's text, for --jcf. JCF is a separate program the user installs;
  nothing of it is built into this one.

  JCF never sees the user's file. The text goes to a copy in a private
  temporary folder, JCF formats that copy in place, and the result is
  read back -- so a crash, a parse error or a run that never ends leaves
  the original alone, and the caller can check the result (see
  uVerify.VerifySameCode) before using it.

  CheckJcf runs before any file is processed. It finds the program and
  tries it on a tiny unit with the chosen settings, so a missing
  program or a bad settings file is reported once, not once per file. The
  run then goes on and only sorts. It also finds out whether this JCF knows -ipaths: the
  Lazarus version does, the original does not -- and answers an option
  it does not know with its help text and exit code 0, as if all were
  well. }
unit uJcfFormatter;

{$mode objfpc}{$H+}{$J-}

interface

uses
  Classes, SysUtils, uSortTypes, uFileEncoding;

{ Fills in the full paths of the JCF program and settings file in
  AOptions, and tries them out. Returns False, with the reason in
  AProblem, if formatting cannot work. }
function CheckJcf(var AOptions: TSortOptions; out AProblem: UnicodeString): Boolean;

{ Formats ASource (LF line endings), the text of AFileName, returning
  the result (LF line endings again) in AResult. AInfo is how AFileName
  is encoded. Returns False, with the reason in AProblem, if JCF could
  not format it. Safe to call from several threads at once. }
function FormatWithJcf(const ASource, AFileName: UnicodeString; const AInfo: TFileEncodingInfo;
  const AOptions: TSortOptions; out AResult, AProblem: UnicodeString): Boolean;

implementation

uses
  process, uSmart{$IFDEF UNIX}, BaseUnix{$ENDIF};

const
  { JCF's own name for its settings file, which it looks for in the
    current directory when none is named. }
  DefaultSettingsName = 'jcfsettings.cfg';
  { JCF formats an ordinary unit in well under a second, but can take
    many minutes over a unit holding megabytes of constant data. }
  JcfTimeoutMs = 60000;
  { The console width JCF breaks its messages at, mid-word. }
  JcfMessageWidth = 80;

function CheckJcf(var AOptions: TSortOptions; out AProblem: UnicodeString): Boolean;
const
  ProbeUnit = 'unit probe;'#10#10'interface'#10#10'implementation'#10#10'end.'#10;
var
  Found: string = '';
  Ignored: UnicodeString = '';
begin
  AProblem := '';
  Result := False;
  if AOptions.JcfProgram = '' then
    Found := ExeSearch('jcf' + {$IFDEF WINDOWS}'.exe'{$ELSE}''{$ENDIF},
      GetEnvironmentVariable('PATH'))
  else if FileExists(string(AOptions.JcfProgram)) then
    Found := string(AOptions.JcfProgram)
  else
    Found := ExeSearch(string(AOptions.JcfProgram), GetEnvironmentVariable('PATH'));
  if Found = '' then
  begin
    if AOptions.JcfProgram = '' then
      AProblem := 'the Jedi Code Formatter (jcf) was not found on the PATH; '
        + 'name it with --jcf-program=FILE'
    else
      AProblem := 'the program "' + AOptions.JcfProgram + '" was not found';
    Exit;
  end;
  AOptions.JcfProgram := UnicodeString(ExpandFileName(Found));

  if AOptions.JcfSettings = '' then
  begin
    AOptions.JcfSettings := DefaultSettingsName;
    if not FileExists(DefaultSettingsName) then
    begin
      AProblem := 'there is no ' + DefaultSettingsName + ' in the current directory; '
        + 'name a settings file with --jcf-settings=FILE';
      Exit;
    end;
  end
  else if not FileExists(string(AOptions.JcfSettings)) then
  begin
    AProblem := 'the settings file "' + AOptions.JcfSettings + '" was not found';
    Exit;
  end;
  AOptions.JcfSettings := UnicodeString(ExpandFileName(string(AOptions.JcfSettings)));

  AOptions.JcfKnowsIncludePaths := True;
  Result := FormatWithJcf(ProbeUnit, 'probe.pas', DefaultEncodingInfo, AOptions, Ignored,
    AProblem);
  if not Result then
  begin
    AOptions.JcfKnowsIncludePaths := False;
    Result := FormatWithJcf(ProbeUnit, 'probe.pas', DefaultEncodingInfo, AOptions, Ignored,
      AProblem);
  end;
  if not Result then
    AProblem := '"' + AOptions.JcfProgram + '" could not format a test unit with the settings "'
      + AOptions.JcfSettings + '": ' + AProblem;
end;

{ Creates a new folder only this user can read, and returns its name. }
function CreatePrivateTempDir: string;
var
  Id: TGUID;
  Created: Boolean = False;
begin
  Id := Default(TGUID);
  CreateGUID(Id);
  Result := IncludeTrailingPathDelimiter(GetTempDir(False)) + 'pasmembersort-'
    + Copy(GUIDToString(Id), 2, 36);
  {$IFDEF UNIX}
  Created := fpMkDir(Result, &700) = 0;
  {$ELSE}
  Created := CreateDir(Result);
  {$ENDIF}
  if not Created then
    raise EInOutError.Create('Could not create the temporary folder "' + Result + '"');
end;

{ JCF's messages as one line. A line of exactly JcfMessageWidth
  characters was broken there by JCF and is joined back together. }
function JoinMessages(const AText: string): string;
var
  Lines: TStringList;
  LinesOwner: specialize TOwned<TStringList>;
  I: Integer = 0;
begin
  Result := '';
  Lines := LinesOwner.Own(TStringList.Create);
  Lines.Text := AText;
  for I := 0 to Lines.Count - 1 do
  begin
    Result := Result + Lines[I];
    if Length(Lines[I]) <> JcfMessageWidth then
      Result := Result + ' ';
  end;
  Result := Trim(Result);
end;

{ The useful part of what JCF printed about a file it could not format:
  "(12,3) Unexpected token ...", without the temporary file's name, which
  JCF puts before every message. }
function ErrorFromOutput(const AOutput, ATempFile: string): string;
const
  ErrorMark = ' Error ';
  MaxLength = 300;
var
  P: Integer = 0;
  Place: string = '';
begin
  Result := StringReplace(JoinMessages(AOutput), ATempFile, '', [rfReplaceAll]);
  P := Pos(ErrorMark, Result);
  if P > 0 then
  begin
    Place := Trim(Copy(Result, 1, P - 1));
    Place := Copy(Place, LastDelimiter(' ', Place) + 1, MaxInt);
    Result := Trim(Copy(Result, P + Length(ErrorMark), MaxInt));
    Result := Trim(StringReplace(Result, 'Exception TEParseError', '', []));
    Result := Trim(StringReplace(Result, 'Aborted due to error', '', []));
    if (Place <> '') and (Place[1] = '(') then
      Result := Place + ' ' + Result;
  end;
  if Length(Result) > MaxLength then
    Result := Copy(Result, 1, MaxLength) + '...';
end;

{ Appends whatever AProcess has printed so far to AOutput. Returns False
  if there was nothing. }
function ReadAvailable(AProcess: TProcess; var AOutput: string): Boolean;
var
  Chunk: string = '';
  Count: LongInt = 0;
begin
  Count := AProcess.Output.NumBytesAvailable;
  Result := Count > 0;
  if not Result then
    Exit;
  SetLength(Chunk, Count);
  Count := AProcess.Output.Read(Chunk[1], Count);
  AOutput := AOutput + Copy(Chunk, 1, Count);
end;

{ Formats the file ATempFile in place. AIncludeDir, if not '', is where
  JCF should look for the unit's include files. }
function RunJcf(const ATempFile, AIncludeDir: string; const AOptions: TSortOptions;
  out AProblem: string): Boolean;
var
  Jcf: TProcess;
  JcfOwner: specialize TOwned<TProcess>;
  Started: QWord = 0;
  Printed: string = '';
begin
  AProblem := '';
  Result := False;
  Jcf := JcfOwner.Own(TProcess.Create(nil));
  Jcf.Executable := string(AOptions.JcfProgram);
  Jcf.Parameters.Add('-clarify');
  Jcf.Parameters.Add('-config=' + string(AOptions.JcfSettings));
  if AOptions.JcfKnowsIncludePaths and (AIncludeDir <> '') then
    Jcf.Parameters.Add('-ipaths=' + AIncludeDir);
  Jcf.Parameters.Add('-y');
  Jcf.Parameters.Add('-inplace');
  Jcf.Parameters.Add('-F');
  Jcf.Parameters.Add(ATempFile);
  Jcf.Options := [poUsePipes, poStderrToOutPut, poNoConsole];
  BlockFileWrites;
  try
    Jcf.Execute;
  finally
    UnblockFileWrites;
  end;
  Jcf.CloseInput;
  Started := GetTickCount64;
  { Its output is read while it runs: a full pipe would block it. }
  while Jcf.Running do
  begin
    if ReadAvailable(Jcf, Printed) then
      Continue;
    if GetTickCount64 - Started > JcfTimeoutMs then
    begin
      Jcf.Terminate(1);
      AProblem := 'it was still not done after ' + IntToStr(JcfTimeoutMs div 1000)
        + ' seconds and was stopped';
      Exit;
    end;
    Sleep(2);
  end;
  while ReadAvailable(Jcf, Printed) do
    ;
  if Pos('Unknown option', Printed) > 0 then
    AProblem := JoinMessages(Copy(Printed, Pos('Unknown option', Printed), 60))
  else if Jcf.ExitStatus <> 0 then
  begin
    AProblem := ErrorFromOutput(Printed, ATempFile);
    if AProblem = '' then
      AProblem := 'it ended with exit status ' + IntToStr(Jcf.ExitStatus);
  end
  else
    Result := True;
end;

function FormatWithJcf(const ASource, AFileName: UnicodeString; const AInfo: TFileEncodingInfo;
  const AOptions: TSortOptions; out AResult, AProblem: UnicodeString): Boolean;
var
  Dir: string = '';
  TempFile: string = '';
  Problem: string = '';
  TempInfo: TFileEncodingInfo;
begin
  AResult := '';
  AProblem := '';
  Result := False;
  { UTF-8 with a BOM is read correctly by every JCF version. Legacy
    8-bit text goes through as the bytes it is. Lines end in CRLF: on
    Windows JCF indents some comments and directives wrongly after a
    plain LF, while on Linux it reads both the same way. }
  TempInfo := AInfo;
  TempInfo.Eol := eolCRLF;
  if AInfo.Legacy8Bit then
    TempInfo.Bom := bomNone
  else
    TempInfo.Bom := bomUtf8;
  try
    Dir := CreatePrivateTempDir;
    try
      TempFile := IncludeTrailingPathDelimiter(Dir) + 'unit.pas';
      WriteSourceFile(UnicodeString(TempFile), ASource, TempInfo);
      Result := RunJcf(TempFile, ExtractFileDir(ExpandFileName(string(AFileName))), AOptions,
        Problem);
      if Result then
        AResult := ReadSourceFile(UnicodeString(TempFile), TempInfo);
    finally
      SysUtils.DeleteFile(TempFile);
      RemoveDir(Dir);
    end;
  except
    on E: Exception do
    begin
      Result := False;
      Problem := E.Message;
    end;
  end;
  AProblem := UnicodeString(Problem);
end;

end.
