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
  with no gaps and no overlaps.

  Nested comments: in FPC's own modes (fpc -- the compiler's default --
  and objfpc) an opening brace inside a brace comment opens a nested
  comment, which needs its own closing brace before the outer comment
  can end; likewise a "(*" inside a "(* *)" comment. In every other
  mode (delphi, delphiunicode, tp, macpas, iso, extendedpascal) a
  comment simply ends at its first closing brace or "*)". Commented-out
  code that itself holds a comment depends on this, and reading it the
  wrong way turns part of a comment into code (or code into comment) --
  which can split a routine in two. So the tokenizer follows the
  compiler: nesting is on at the start of the text (FPC's default
  mode), and each $MODE and $MODESWITCH NESTEDCOMMENTS directive
  switches it as the compiler would from there on. (This very comment
  is written without brace characters, since this unit is compiled in
  objfpc mode, where they would nest.) }
function TokenizeSegments(const Source: UnicodeString): TSourceSegmentArray;

{ As TokenizeSegments, for a piece of a unit (e.g. one declaration's
  text): ANestedAtStart says whether comments nest at its start -- the
  state in force where the piece came from (see ApplyNestingDirective). }
function TokenizeSegmentsEx(const Source: UnicodeString;
  ANestedAtStart: Boolean): TSourceSegmentArray;

{ If ADirective (a whole directive's text, braces included) is a
  $MODE x or a $MODESWITCH NESTEDCOMMENTS[+|-|ON|OFF], sets ANested to
  the comment nesting it selects and returns True; otherwise returns
  False. Walking a unit's directive segments in order with this,
  starting from True, gives the nesting in force at any point (as
  TokenizeSegments does). }
function ApplyNestingDirective(const ADirective: UnicodeString; var ANested: Boolean): Boolean;

{ True if Source contains a comment that only nesting makes one comment
  (an inner opening brace inside a brace comment, or an inner "(*"),
  at a point where no $MODE or $MODESWITCH NESTEDCOMMENTS directive in
  the file has said which rule applies -- so the file is read with
  FPC's default (nested) rule, which callers may want to mention. }
function HasImplicitNestedComment(const Source: UnicodeString): Boolean;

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

{ Segments are in source order, contiguous and non-overlapping, so a
  position can be located by binary search instead of a walk from the
  start of the file -- once per declaration or routine, that walk made
  parsing a large unit quadratic. }

{ Index of the first segment whose StartPos is >= APos, or
  Length(Segments) if there is none. }
function FirstSegmentAtOrAfter(const Segments: TSourceSegmentArray; APos: Integer): Integer;

{ Index of the last segment whose StartPos is < APos, or -1. }
function LastSegmentBefore(const Segments: TSourceSegmentArray; APos: Integer): Integer;

{ Index of the segment that starts exactly at APos, or -1. }
function SegmentStartingAt(const Segments: TSourceSegmentArray; APos: Integer): Integer;

implementation

function FirstSegmentAtOrAfter(const Segments: TSourceSegmentArray; APos: Integer): Integer;
var
  Lo: Integer = 0;
  Hi: Integer = 0;
  Mid: Integer = 0;
begin
  Lo := 0;
  Hi := Length(Segments);
  while Lo < Hi do
  begin
    Mid := (Lo + Hi) div 2;
    if Segments[Mid].StartPos < APos then
      Lo := Mid + 1
    else
      Hi := Mid;
  end;
  Result := Lo;
end;

function LastSegmentBefore(const Segments: TSourceSegmentArray; APos: Integer): Integer;
begin
  Result := FirstSegmentAtOrAfter(Segments, APos) - 1;
end;

function SegmentStartingAt(const Segments: TSourceSegmentArray; APos: Integer): Integer;
begin
  Result := FirstSegmentAtOrAfter(Segments, APos);
  if (Result >= Length(Segments)) or (Segments[Result].StartPos <> APos) then
    Result := -1;
end;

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

function ApplyNestingDirective(const ADirective: UnicodeString; var ANested: Boolean): Boolean;

  function UpperAscii(const S: UnicodeString): UnicodeString;
  var
    K: Integer = 0;
  begin
    Result := S;
    UniqueString(Result);
    for K := 1 to Length(Result) do
      if (Result[K] >= 'a') and (Result[K] <= 'z') then
        Result[K] := WideChar(Ord(Result[K]) - 32);
  end;

var
  P: Integer = 3;
  Name: UnicodeString = '';
  Arg: UnicodeString = '';
  Rest: UnicodeString = '';
begin
  Result := False;
  P := 3;
  while (P <= Length(ADirective)) and IsIdentChar(ADirective[P]) do
    Inc(P);
  Name := UpperAscii(Copy(ADirective, 3, P - 3));
  if (Name <> 'MODE') and (Name <> 'MODESWITCH') then
    Exit;
  while (P <= Length(ADirective)) and (ADirective[P] <= ' ') do
    Inc(P);
  Rest := Copy(ADirective, P, Length(ADirective) - P + 1);
  P := 1;
  while (P <= Length(Rest)) and IsIdentChar(Rest[P]) do
    Inc(P);
  Arg := UpperAscii(Copy(Rest, 1, P - 1));
  if Name = 'MODE' then
  begin
    if (Arg = 'FPC') or (Arg = 'OBJFPC') then
    begin
      ANested := True;
      Result := True;
    end
    else if (Arg = 'DELPHI') or (Arg = 'DELPHIUNICODE') or (Arg = 'TP') or (Arg = 'MACPAS')
      or (Arg = 'ISO') or (Arg = 'EXTENDEDPASCAL') then
    begin
      ANested := False;
      Result := True;
    end;
    Exit;
  end;
  if Arg <> 'NESTEDCOMMENTS' then
    Exit;
  { What follows the switch name: nothing, "+", "-", " ON" or " OFF". }
  while (P <= Length(Rest)) and (Rest[P] <= ' ') do
    Inc(P);
  if (P <= Length(Rest)) and (Rest[P] = '-') then
    ANested := False
  else if UpperAscii(Copy(Rest, P, 3)) = 'OFF' then
    ANested := False
  else
    ANested := True;
  Result := True;
end;

{ The tokenizer proper. ANested is the comment nesting in force at the
  start; AExplicit says whether that came from a directive (False: it
  is only FPC's default). AImplicitNesting is set if a nested comment
  was found while the rule was still only the default. }
function DoTokenize(const Source: UnicodeString; ANested, AExplicit: Boolean;
  out AImplicitNesting: Boolean): TSourceSegmentArray;
var
  Len: Integer = 0;
  Pos: Integer = 1;
  SegCount: Integer = 0;
  CodeStart: Integer = 0;
  C: WideChar = ' ';
  SegStart: Integer = 0;

  { Grows the result geometrically (it is trimmed to SegCount at the
    end); growing it by one element per segment made tokenizing a large
    unit quadratic in the worst case. }
  procedure EnsureRoom;
  begin
    if SegCount >= Length(Result) then
      SetLength(Result, 2 * SegCount + 64);
  end;

  procedure FlushCode(UpToExclusive: Integer);
  begin
    if UpToExclusive > CodeStart then
    begin
      EnsureRoom;
      Result[SegCount].Kind := skCode;
      Result[SegCount].StartPos := CodeStart;
      Result[SegCount].EndPos := UpToExclusive - 1;
      Inc(SegCount);
    end;
  end;

  procedure AddSeg(AKind: TSegmentKind; AStart, AEnd: Integer);
  begin
    EnsureRoom;
    Result[SegCount].Kind := AKind;
    Result[SegCount].StartPos := AStart;
    Result[SegCount].EndPos := AEnd;
    Inc(SegCount);
  end;

var
  Depth: Integer = 0;
begin
  AImplicitNesting := False;
  Result := nil;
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
        { A brace comment, ended by the closing brace that brings the
          nesting depth back to 0 -- with nesting off, simply the first. }
        Inc(Pos);
        Depth := 1;
        while Pos <= Len do
        begin
          if Source[Pos] = '}' then
          begin
            Inc(Pos);
            Dec(Depth);
            if Depth = 0 then
              Break;
          end
          else
          begin
            if ANested and (Source[Pos] = '{') then
            begin
              Inc(Depth);
              if not AExplicit then
                AImplicitNesting := True;
            end;
            Inc(Pos);
          end;
        end;
        AddSeg(skBlockComment, SegStart, Pos - 1);
      end;
      if (SegCount > 0) and (Result[SegCount - 1].Kind = skDirective)
        and ApplyNestingDirective(Copy(Source, SegStart, Pos - SegStart), ANested) then
        AExplicit := True;
      CodeStart := Pos;
    end
    else if (C = '(') and (Pos < Len) and (Source[Pos + 1] = '*') then
    begin
      FlushCode(Pos);
      SegStart := Pos;
      Inc(Pos, 2);
      Depth := 1;
      while Pos <= Len do
      begin
        if (Source[Pos] = '*') and (Pos < Len) and (Source[Pos + 1] = ')') then
        begin
          Inc(Pos, 2);
          Dec(Depth);
          if Depth = 0 then
            Break;
        end
        else if ANested and (Source[Pos] = '(') and (Pos < Len) and (Source[Pos + 1] = '*') then
        begin
          Inc(Depth);
          if not AExplicit then
            AImplicitNesting := True;
          Inc(Pos, 2);
        end
        else
          Inc(Pos);
      end;
      AddSeg(skBlockComment, SegStart, Pos - 1);
      CodeStart := Pos;
    end
    else
      Inc(Pos);
  end;
  FlushCode(Len + 1);
  { Drop the spare capacity (and, for an empty source, return an empty
    array, so callers never see a segment covering nothing). }
  SetLength(Result, SegCount);
end;

function TokenizeSegments(const Source: UnicodeString): TSourceSegmentArray;
var
  Implicit: Boolean = False;
begin
  Result := DoTokenize(Source, True, False, Implicit);
end;

function TokenizeSegmentsEx(const Source: UnicodeString;
  ANestedAtStart: Boolean): TSourceSegmentArray;
var
  Implicit: Boolean = False;
begin
  { A piece's starting state was decided by the unit it came from. }
  Result := DoTokenize(Source, ANestedAtStart, True, Implicit);
end;

function HasImplicitNestedComment(const Source: UnicodeString): Boolean;
begin
  DoTokenize(Source, True, False, Result);
end;

end.
