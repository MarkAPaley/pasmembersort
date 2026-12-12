{ uVerify.pas
  Safety net run on every file before anything is written: sorting is
  only ever a rearrangement, so the sorted text must contain exactly the
  same tokens as the original -- the same identifiers, symbols, numbers,
  string literals, comments and directives, each the same number of
  times -- just in a different order. If anything was lost, duplicated
  or altered, the file is not written.

  The only tokens the tool legitimately adds or merges are excluded from
  the comparison:
    * its own "// [PasMemberSort] Note: ..." capitalization notes;
    * visibility keywords (strict/private/protected/public/published),
      because repeated sections of the same visibility are merged into
      one when a type is sorted;
    * $REGION/$ENDREGION markers inside type bodies, which are
      re-emitted (once per region, in normalized form) when a type is
      sorted. }
unit uVerify;

{$mode objfpc}{$H+}{$J-}

interface

uses
  Classes, SysUtils, uSortTypes;

{ Returns True if AOld and ANew contain the same multiset of tokens
  (apart from the exclusions above). Otherwise returns False and
  describes the first difference in AProblem. }
function VerifySameTokens(const AOld, ANew: UnicodeString; out AProblem: UnicodeString): Boolean;

implementation

uses
  uPasLexer;

procedure AddToken(var AList: TStringArray; var ACount: Integer; const AToken: UnicodeString);
begin
  if ACount >= Length(AList) then
    SetLength(AList, (ACount + 16) * 2);
  AList[ACount] := AToken;
  Inc(ACount);
end;

function CountOf(const A: TStringArray; AStart: Integer; const AToken: UnicodeString): Integer;
begin
  Result := 0;
  while (AStart + Result <= High(A)) and (A[AStart + Result] = AToken) do
    Inc(Result);
end;

function IsExcludedWord(const AWord: UnicodeString): Boolean;
var
  U: UnicodeString = '';
begin
  U := AsciiUpper(AWord);
  Result := (U = 'STRICT') or (U = 'PRIVATE') or (U = 'PROTECTED') or (U = 'PUBLIC')
    or (U = 'PUBLISHED');
end;

function IsRegionDirective(const AText: UnicodeString): Boolean;
var
  P: Integer = 3;
  Name: UnicodeString = '';
begin
  { AText is a whole directive, "(brace)$NAME ...(brace)". }
  P := 3;
  while (P <= Length(AText)) and IsIdentChar(AText[P]) do
    Inc(P);
  Name := AsciiUpper(Copy(AText, 3, P - 3));
  Result := (Name = 'REGION') or (Name = 'ENDREGION');
end;

type
  TCharCounts = array of Integer;

{ Collects S's tokens (with the exclusions described above). When
  ASingles is not nil, every token that is exactly one character long
  -- by far the most common kind: operators, brackets, ";" -- is only
  counted in ASingles (indexed by the character) instead of being added
  to the result as its own string, which saves millions of tiny string
  allocations and makes the sort much shorter on a large unit. }
function CollectTokensEx(const S: UnicodeString; ASingles: TCharCounts): TStringArray;
var
  Segments: TSourceSegmentArray;
  I: Integer = 0;
  P: Integer = 0;
  Q: Integer = 0;
  Count: Integer = 0;
  Text: UnicodeString = '';
  W: UnicodeString = '';

  procedure AddTokenOrCount(const AToken: UnicodeString);
  begin
    if (ASingles <> nil) and (Length(AToken) = 1) then
      Inc(ASingles[Ord(AToken[1])])
    else
      AddToken(Result, Count, AToken);
  end;

begin
  Result := Default(TStringArray);
  Count := 0;
  Segments := TokenizeSegments(S);
  for I := 0 to High(Segments) do
  begin
    Text := Copy(S, Segments[I].StartPos, Segments[I].EndPos - Segments[I].StartPos + 1);
    case Segments[I].Kind of
      skLineComment, skBlockComment:
        if Copy(Text, 1, Length('// [PasMemberSort]')) <> '// [PasMemberSort]' then
          AddTokenOrCount(TrimRight(Text));
      skDirective:
        if not IsRegionDirective(Text) then
          AddTokenOrCount(Text);
      skStringLiteral:
        AddTokenOrCount(Text);
      skCode:
        begin
          P := 1;
          while P <= Length(Text) do
          begin
            if Text[P] <= ' ' then
              Inc(P)
            else if IsIdentChar(Text[P]) then
            begin
              Q := P;
              while (P <= Length(Text)) and IsIdentChar(Text[P]) do
                Inc(P);
              W := Copy(Text, Q, P - Q);
              if not IsExcludedWord(W) then
              begin
                if (ASingles <> nil) and (Length(W) = 1) then
                  Inc(ASingles[Ord(W[1])])
                else
                  AddToken(Result, Count, W);
              end;
            end
            else
            begin
              if ASingles <> nil then
                Inc(ASingles[Ord(Text[P])])
              else
                AddToken(Result, Count, Text[P]);
              Inc(P);
            end;
          end;
        end;
    end;
  end;
  SetLength(Result, Count);
end;

function CollectTokens(const S: UnicodeString): TStringArray;
begin
  Result := CollectTokensEx(S, nil);
end;

{ Ordinal (binary) comparison -- never locale-dependent. }
procedure QuickSortTokens(var A: TStringArray; L, R: Integer);
var
  I: Integer = 0;
  J: Integer = 0;
  Pivot: UnicodeString = '';
  T: UnicodeString = '';
begin
  while L < R do
  begin
    I := L;
    J := R;
    Pivot := A[(L + R) div 2];
    repeat
      while A[I] < Pivot do
        Inc(I);
      while A[J] > Pivot do
        Dec(J);
      if I <= J then
      begin
        T := A[I];
        A[I] := A[J];
        A[J] := T;
        Inc(I);
        Dec(J);
      end;
    until I > J;
    { Recurse into the smaller half, loop on the larger, to bound the
      stack depth on large files. }
    if (J - L) < (R - I) then
    begin
      if L < J then
        QuickSortTokens(A, L, J);
      L := I;
    end
    else
    begin
      if I < R then
        QuickSortTokens(A, I, R);
      R := J;
    end;
  end;
end;

{ True if AOld and ANew hold the same multiset of tokens. The tokens are
  split by their own value -- one character long or longer -- so the
  multisets are equal exactly when both parts are equal: the one-
  character tokens are compared as counts, only the longer ones are
  sorted and compared as strings. }
function SameTokenMultisets(const AOld, ANew: UnicodeString): Boolean;
var
  OldSingles: TCharCounts;
  NewSingles: TCharCounts;
  OldT: TStringArray;
  NewT: TStringArray;
  I: Integer = 0;
begin
  Result := False;
  OldSingles := nil;
  NewSingles := nil;
  SetLength(OldSingles, 65536);
  SetLength(NewSingles, 65536);
  OldT := CollectTokensEx(AOld, OldSingles);
  NewT := CollectTokensEx(ANew, NewSingles);
  for I := 0 to 65535 do
    if OldSingles[I] <> NewSingles[I] then
      Exit;
  if Length(OldT) <> Length(NewT) then
    Exit;
  if Length(OldT) > 1 then
    QuickSortTokens(OldT, 0, High(OldT));
  if Length(NewT) > 1 then
    QuickSortTokens(NewT, 0, High(NewT));
  for I := 0 to High(OldT) do
    if OldT[I] <> NewT[I] then
      Exit;
  Result := True;
end;

function ShortToken(const AToken: UnicodeString): UnicodeString;
begin
  Result := UnicodeStringReplace(AToken, #10, ' ', [rfReplaceAll]);
  if Length(Result) > 60 then
    Result := Copy(Result, 1, 57) + '...';
end;

function VerifySameTokens(const AOld, ANew: UnicodeString; out AProblem: UnicodeString): Boolean;
var
  OldT: TStringArray;
  NewT: TStringArray;
  I: Integer = 0;
  J: Integer = 0;
  Tok: UnicodeString = '';
begin
  AProblem := '';
  { The common case -- nothing lost or duplicated -- is answered by the
    cheaper comparison; only a real difference takes the full path
    below, which finds the first differing token for the message. }
  if SameTokenMultisets(AOld, ANew) then
  begin
    Result := True;
    Exit;
  end;
  OldT := CollectTokens(AOld);
  NewT := CollectTokens(ANew);
  if Length(OldT) > 1 then
    QuickSortTokens(OldT, 0, High(OldT));
  if Length(NewT) > 1 then
    QuickSortTokens(NewT, 0, High(NewT));
  I := 0;
  J := 0;
  while (I <= High(OldT)) and (J <= High(NewT)) do
  begin
    if OldT[I] = NewT[J] then
    begin
      Inc(I);
      Inc(J);
      Continue;
    end;
    if OldT[I] < NewT[J] then
      Tok := OldT[I]
    else
      Tok := NewT[J];
    Break;
  end;
  if (Tok = '') and (I <= High(OldT)) then
    Tok := OldT[I]
  else if (Tok = '') and (J <= High(NewT)) then
    Tok := NewT[J];
  if Tok = '' then
  begin
    Result := True;
    Exit;
  end;
  Result := False;
  { Count the token on both sides for the message. }
  I := 0;
  while (I <= High(OldT)) and (OldT[I] <> Tok) do
    Inc(I);
  J := 0;
  while (J <= High(NewT)) and (NewT[J] <> Tok) do
    Inc(J);
  AProblem := 'the token "' + ShortToken(Tok) + '" occurs '
    + UnicodeString(IntToStr(CountOf(OldT, I, Tok))) + ' time(s) in the original but '
    + UnicodeString(IntToStr(CountOf(NewT, J, Tok))) + ' time(s) in the sorted output';
end;

end.
