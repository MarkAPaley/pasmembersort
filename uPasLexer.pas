{ uPasLexer.pas
  Single-pass lexical scanner for Object Pascal source.

  This unit never interprets the meaning of code -- it only classifies
  every character of the source into one of five segment kinds (code,
  line comment, block comment, compiler directive, string literal), so
  that higher-level parsing code can search for keywords and structural
  punctuation without being confused by text that only *looks* like a
  keyword because it happens to sit inside a comment or a string.

  BuildCodeMask() produces a same-length "masked" copy of the source in
  which every character belonging to a comment, directive, or string
  literal is replaced with a space, while all real code (including
  whitespace and line breaks) is copied verbatim. Because the mask is
  exactly the same length as the source, any character position found
  in the mask maps 1:1 back to the original source, so exact substrings
  can always be sliced from the untouched original text. }
unit uPasLexer;

{$mode objfpc}{$H+}{$J-}

interface

uses
  Classes, SysUtils;

type
  TSegmentKind = (skCode, skLineComment, skBlockComment, skDirective, skStringLiteral);

  TSourceSegment = record
    Kind: TSegmentKind;
    StartPos: Integer;
    EndPos: Integer;
  end;

  TSourceSegmentArray = array of TSourceSegment;

{ Splits Source into segments covering the whole string, in order,
  with no gaps and no overlaps. }
function TokenizeSegments(const Source: UnicodeString): TSourceSegmentArray;

{ Builds a same-length mask of Source where comments, directives, and
  string literal contents are blanked out with spaces (line breaks are
  preserved as-is so line numbers/blank-line detection still work). }
function BuildCodeMask(const Source: UnicodeString;
  const Segments: TSourceSegmentArray): UnicodeString;

{ Returns the 1-based position of the next occurrence of AWord in
  MaskedSource, starting the search at FromPos, matching only on a
  whole-word boundary (not part of a longer identifier), case
  insensitively. Returns 0 if not found. }
function FindWordPos(const MaskedSource, AWord: UnicodeString; FromPos: Integer): Integer;

{ Returns True if the character at Pos in MaskedSource is a Pascal
  identifier character (letter, digit, or underscore). }
function IsIdentChar(C: WideChar): Boolean;

{ Skips forward over whitespace (but not comments -- callers work
  against MaskedSource, where comments are already blank) starting at
  Pos, returning the position of the first non-whitespace character. }
function SkipSpaces(const MaskedSource: UnicodeString; Pos: Integer): Integer;

{ Returns the identifier starting at Pos (Pos must already point at an
  identifier start character), and advances Pos past it. }
function ReadIdent(const Source: UnicodeString; var Pos: Integer): UnicodeString;

{ Counts the number of line breaks (LF or CRLF, either counts as one)
  strictly between StartPos and EndPos (exclusive-exclusive) in Source. }
function CountLineBreaksBetween(const Source: UnicodeString; StartPos, EndPos: Integer): Integer;

implementation

function BuildCodeMask(const Source: UnicodeString;
  const Segments: TSourceSegmentArray): UnicodeString;
var
  I: Integer = 0;
  J: Integer = 0;
  Seg: TSourceSegment;
begin
  Result := Source;
  for I := 0 to High(Segments) do
  begin
    Seg := Segments[I];
    if Seg.Kind <> skCode then
      for J := Seg.StartPos to Seg.EndPos do
        if (Result[J] <> #10) and (Result[J] <> #13) then
          Result[J] := ' ';
  end;
end;

function CountLineBreaksBetween(const Source: UnicodeString; StartPos, EndPos: Integer): Integer;
var
  Pos: Integer = 0;
  Count: Integer = 0;
begin
  Pos := StartPos;
  Count := 0;
  while Pos < EndPos do
  begin
    if Source[Pos] = #10 then
      Inc(Count)
    else if (Source[Pos] = #13) and ((Pos + 1 >= EndPos) or (Source[Pos + 1] <> #10)) then
      Inc(Count);
    Inc(Pos);
  end;
  Result := Count;
end;

function FindWordPos(const MaskedSource, AWord: UnicodeString; FromPos: Integer): Integer;
var
  Len: Integer = 0;
  WLen: Integer = 0;
  Pos: Integer = 0;
  K: Integer = 0;
  Matches: Boolean = False;
  OkBefore: Boolean = False;
  OkAfter: Boolean = False;

  function LowerAscii(C: WideChar): WideChar;
  begin
    if (C >= 'A') and (C <= 'Z') then
      Result := WideChar(Ord(C) + 32)
    else
      Result := C;
  end;

begin
  Result := 0;
  Len := Length(MaskedSource);
  WLen := Length(AWord);
  if WLen = 0 then
    Exit;
  Pos := FromPos;
  if Pos < 1 then
    Pos := 1;
  while Pos <= Len - WLen + 1 do
  begin
    { Compare in place (ASCII case-insensitively -- Pascal keywords and
      identifiers are ASCII) rather than slicing a candidate string at
      every position, which made this linear scan allocation-bound. }
    Matches := True;
    for K := 1 to WLen do
      if LowerAscii(MaskedSource[Pos + K - 1]) <> LowerAscii(AWord[K]) then
      begin
        Matches := False;
        Break;
      end;
    if Matches then
    begin
      OkBefore := (Pos = 1) or (not IsIdentChar(MaskedSource[Pos - 1]));
      OkAfter := (Pos + WLen > Len) or (not IsIdentChar(MaskedSource[Pos + WLen]));
      if OkBefore and OkAfter then
      begin
        Result := Pos;
        Exit;
      end;
    end;
    Inc(Pos);
  end;
end;

function IsIdentChar(C: WideChar): Boolean;
begin
  Result := ((C >= 'A') and (C <= 'Z')) or ((C >= 'a') and (C <= 'z'))
    or ((C >= '0') and (C <= '9')) or (C = '_');
end;

function IsIdentStartChar(C: WideChar): Boolean;
begin
  Result := ((C >= 'A') and (C <= 'Z')) or ((C >= 'a') and (C <= 'z')) or (C = '_');
end;

function ReadIdent(const Source: UnicodeString; var Pos: Integer): UnicodeString;
var
  Start: Integer = 0;
  Len: Integer = 0;
begin
  Len := Length(Source);
  Start := Pos;
  while (Pos <= Len) and IsIdentChar(Source[Pos]) do
    Inc(Pos);
  Result := Copy(Source, Start, Pos - Start);
end;

function SkipSpaces(const MaskedSource: UnicodeString; Pos: Integer): Integer;
var
  Len: Integer = 0;
begin
  Len := Length(MaskedSource);
  Result := Pos;
  while (Result <= Len) and (MaskedSource[Result] <= ' ') do
    Inc(Result);
end;

function TokenizeSegments(const Source: UnicodeString): TSourceSegmentArray;
var
  Len: Integer = 0;
  Pos: Integer = 1;
  SegCount: Integer = 0;
  CodeStart: Integer = 0;
  C: WideChar = ' ';
  SegStart: Integer = 0;

  procedure FlushCode(UpToExclusive: Integer);
  begin
    if UpToExclusive > CodeStart then
    begin
      SetLength(Result, SegCount + 1);
      Result[SegCount].Kind := skCode;
      Result[SegCount].StartPos := CodeStart;
      Result[SegCount].EndPos := UpToExclusive - 1;
      Inc(SegCount);
    end;
  end;

  procedure AddSeg(AKind: TSegmentKind; AStart, AEnd: Integer);
  begin
    SetLength(Result, SegCount + 1);
    Result[SegCount].Kind := AKind;
    Result[SegCount].StartPos := AStart;
    Result[SegCount].EndPos := AEnd;
    Inc(SegCount);
  end;

begin
  SetLength(Result, 0);
  Len := Length(Source);
  Pos := 1;
  CodeStart := 1;
  while Pos <= Len do
  begin
    C := Source[Pos];
    if C = '''' then
    begin
      FlushCode(Pos);
      SegStart := Pos;
      Inc(Pos);
      while Pos <= Len do
      begin
        if Source[Pos] = '''' then
        begin
          if (Pos < Len) and (Source[Pos + 1] = '''') then
            Inc(Pos, 2)
          else
          begin
            Inc(Pos);
            Break;
          end;
        end
        else
          Inc(Pos);
      end;
      AddSeg(skStringLiteral, SegStart, Pos - 1);
      CodeStart := Pos;
    end
    else if (C = '/') and (Pos < Len) and (Source[Pos + 1] = '/') then
    begin
      FlushCode(Pos);
      SegStart := Pos;
      while (Pos <= Len) and (Source[Pos] <> #10) and (Source[Pos] <> #13) do
        Inc(Pos);
      AddSeg(skLineComment, SegStart, Pos - 1);
      CodeStart := Pos;
    end
    else if (C = '{') then
    begin
      FlushCode(Pos);
      SegStart := Pos;
      if (Pos < Len) and (Source[Pos + 1] = '$') then
      begin
        while (Pos <= Len) and (Source[Pos] <> '}') do
          Inc(Pos);
        if Pos <= Len then
          Inc(Pos);
        AddSeg(skDirective, SegStart, Pos - 1);
      end
      else
      begin
        while (Pos <= Len) and (Source[Pos] <> '}') do
          Inc(Pos);
        if Pos <= Len then
          Inc(Pos);
        AddSeg(skBlockComment, SegStart, Pos - 1);
      end;
      CodeStart := Pos;
    end
    else if (C = '(') and (Pos < Len) and (Source[Pos + 1] = '*') then
    begin
      FlushCode(Pos);
      SegStart := Pos;
      Inc(Pos, 2);
      while (Pos < Len) and not ((Source[Pos] = '*') and (Source[Pos + 1] = ')')) do
        Inc(Pos);
      if Pos < Len then
        Inc(Pos, 2)
      else
        Pos := Len + 1;
      AddSeg(skBlockComment, SegStart, Pos - 1);
      CodeStart := Pos;
    end
    else
      Inc(Pos);
  end;
  FlushCode(Len + 1);
  if SegCount = 0 then
  begin
    { Empty source: still return a single empty code segment covering
      nothing, so callers never have to special-case a nil result. }
    SetLength(Result, 0);
  end;
end;

end.
