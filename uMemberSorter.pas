{ uMemberSorter.pas
  Turns a parsed TTypeBlockInfo's raw, source-order member list into
  its final render order, applying the grouping rules agreed for this
  tool:

    1. Visibility section, in canonical order: (implicit default),
       strict private, private, strict protected, protected, public,
       published.
    2. Within a visibility section, by region marker: members outside
       any region first, then each named region in the order it was
       first encountered (unless FlattenRegions is set, in which case
       region boundaries are ignored entirely).
    3. Within a region: fields first, then methods, then properties.
       FPC and Delphi both reject a field declared after a method or
       property in the same visibility section (this applies across
       class-level vs. instance members too), and FPC requires a
       property's accessors to be declared before the property itself.
       For record and object types, fields also keep their original
       relative order (their order is the memory layout) unless
       --sort-record-fields is given.
    4. Within that, class-level members (class var/const/function/
       procedure/property/operator) before instance members.
    5. Within that, constructors first and destructors last (each
       group keeping its original relative order), everything else
       alphabetically by name, case-insensitively, with ties (e.g.
       overloads) kept in their original relative order. A symbolic
       operator (e.g. ":=", "+", "=") sorts by its symbol text.

  It also detects members whose name is spelled with inconsistent
  capitalization elsewhere in the same class, and marks them so the
  rewriter can flag it -- deliberately, per the user's own wording,
  so it "sticks out like a sore thumb". }
unit uMemberSorter;

{$mode objfpc}{$H+}{$J-}

interface

uses
  Classes, SysUtils, uSortTypes, uPasLexer;

{ Sorts one supported type block in place. For record and object types
  (whose field order is their memory layout) fields keep their original
  relative order unless Options.SortRecordFields is set; if even that
  cannot be guaranteed -- because fields are spread over several
  visibility sections or regions that sorting would regroup -- the
  block is marked unsupported and left exactly as written. }
procedure SortTypeBlock(Block: TTypeBlockInfo; const Options: TSortOptions);

implementation

const
  { A separator for the composite sort key that is guaranteed to sort
    before every identifier character (letters, digits, underscore),
    so that a shorter name which is a prefix of a longer one (e.g.
    "Create" vs "CreateDefault") still compares correctly: without
    this, a printable separator like "|" (which sorts after letters)
    would put "CreateDefault" before "Create". }
  USep: UnicodeString = #1;

{ For each visibility, computes the first-encountered order of its
  distinct region names (the no-region bucket always ranks first),
  and writes a sortable rank string into a lookup used by
  ComputeSortKeys below. }
procedure ComputeRegionRanks(Block: TTypeBlockInfo; var AKeys: array of UnicodeString;
  var ARanks: array of Integer; out AKeyCount: Integer);
var
  I, J: Integer;
  Combo: UnicodeString;
  Found: Boolean;
begin
  AKeyCount := 0;
  for I := 0 to High(Block.Members) do
  begin
    Combo := UnicodeString(IntToStr(Ord(Block.Members[I].Visibility))) + '|' + Block.Members[I].RegionName;
    Found := False;
    for J := 0 to AKeyCount - 1 do
      if AKeys[J] = Combo then
      begin
        Found := True;
        Break;
      end;
    if not Found then
    begin
      AKeys[AKeyCount] := Combo;
      if Block.Members[I].RegionName = '' then
        ARanks[AKeyCount] := 0
      else
        ARanks[AKeyCount] := AKeyCount + 1;
      Inc(AKeyCount);
    end;
  end;
end;

{ Marks every real (non-floating-comment) member whose name is used
  elsewhere in the same block with a different capitalization. }
procedure DetectCaseMismatches(Block: TTypeBlockInfo);
var
  I, J: Integer;
  UpperI, UpperJ: UnicodeString;
  OtherCasings: UnicodeString;
  Seen: UnicodeString;
  Note: UnicodeString = '';
  Present: Boolean = False;
  { Every member's upper-cased name, computed once rather than once per
    pair (a type with thousands of members made that the bulk of the
    sorting time). }
  Uppers: TStringArray;
begin
  Uppers := Default(TStringArray);
  SetLength(Uppers, Length(Block.Members));
  for I := 0 to High(Block.Members) do
    Uppers[I] := AsciiUpper(Block.Members[I].SortName);
  for I := 0 to High(Block.Members) do
  begin
    if Block.Members[I].IsFloatingComment or (Block.Members[I].SortName = '') then
      Continue;
    UpperI := Uppers[I];
    OtherCasings := '';
    Seen := ',' + Block.Members[I].SortName + ',';
    for J := 0 to High(Block.Members) do
    begin
      if (J = I) or Block.Members[J].IsFloatingComment or (Block.Members[J].SortName = '') then
        Continue;
      UpperJ := Uppers[J];
      if (UpperJ = UpperI) and (Block.Members[J].SortName <> Block.Members[I].SortName) then
        if Pos(',' + Block.Members[J].SortName + ',', Seen) = 0 then
        begin
          if OtherCasings <> '' then
            OtherCasings := OtherCasings + ', ';
          OtherCasings := OtherCasings + '''' + Block.Members[J].SortName + '''';
          Seen := Seen + Block.Members[J].SortName + ',';
        end;
    end;
    if (OtherCasings <> '') and (Copy(Trim(Block.Members[I].RawText), 1, Length('// [PasMemberSort]'))
      <> '// [PasMemberSort]') then
    begin
      Note := '// [PasMemberSort] Note: capitalization differs elsewhere in this type -- also seen as '
        + OtherCasings + '.';
      { Not again if an earlier run already added it (the input being a
        sorted output): it is then part of some member's or comment's
        text in this block. }
      Present := False;
      for J := 0 to High(Block.Members) do
        if Pos(Note, Block.Members[J].RawText) > 0 then
        begin
          Present := True;
          Break;
        end;
      if not Present then
      begin
        Block.Members[I].HasCaseMismatch := True;
        Block.Members[I].CaseMismatchNote := Note;
      end;
    end;
  end;
end;

{ True if the fields of Block (in its current, sorted order) still
  appear in their original relative order. }
function FieldOrderPreserved(Block: TTypeBlockInfo): Boolean;
var
  I: Integer = 0;
  LastIdx: Integer = -1;
begin
  Result := True;
  LastIdx := -1;
  for I := 0 to High(Block.Members) do
  begin
    if Block.Members[I].IsFloatingComment or (Block.Members[I].KindTag <> mkField) then
      Continue;
    if Block.Members[I].OriginalIndex < LastIdx then
    begin
      Result := False;
      Exit;
    end;
    LastIdx := Block.Members[I].OriginalIndex;
  end;
end;

{ Returns the name of the first field that ends up after a method or
  property within the same visibility section, or '' if there is none.
  FPC rejects that ("Fields cannot appear after a method or property
  definition, start a new visibility section first"). Fields normally
  sort to the top of their region, but region order is decided before
  kind order, and repeated sections of one visibility are merged into
  one -- so a region holding only fields can land after a region
  holding methods in the merged section. The renderer emits a
  visibility keyword only when the visibility changes, so consecutive
  members of one visibility form a single section; regions do not
  start a new one. }
function FirstFieldAfterMethod(Block: TTypeBlockInfo): UnicodeString;
var
  I: Integer = 0;
  HaveVis: Boolean = False;
  CurVis: TVisibilityKind = vsImplicitDefault;
  SeenNonField: Boolean = False;
begin
  Result := '';
  for I := 0 to High(Block.Members) do
  begin
    if Block.Members[I].IsFloatingComment then
      Continue;
    if (not HaveVis) or (Block.Members[I].Visibility <> CurVis) then
    begin
      HaveVis := True;
      CurVis := Block.Members[I].Visibility;
      SeenNonField := False;
    end;
    if Block.Members[I].KindTag = mkField then
    begin
      if SeenNonField then
      begin
        Result := Block.Members[I].SortName;
        Exit;
      end;
    end
    else
      SeenNonField := True;
  end;
end;

{ Returns the name of the first property accessor (read/write/stored
  target) that is declared in this same type but ends up AFTER the
  property that uses it -- which FPC rejects -- or '' if there is none.
  (Visibility sections and regions are regrouped before members are
  sorted, so an accessor in a later section/region than its property
  can still end up behind it.) }
function FirstMisplacedAccessor(Block: TTypeBlockInfo): UnicodeString;
var
  I: Integer = 0;
  J: Integer = 0;
  Segs: TSourceSegmentArray;
  Masked: UnicodeString = '';
  P: Integer = 0;
  W: UnicodeString = '';
  Accessor: UnicodeString = '';
begin
  Result := '';
  for I := 0 to High(Block.Members) do
  begin
    if Block.Members[I].IsFloatingComment or (Block.Members[I].KindTag <> mkProperty) then
      Continue;
    Segs := TokenizeSegmentsEx(Block.Members[I].RawText, Block.NestedComments);
    Masked := BuildCodeMask(Block.Members[I].RawText, Segs);
    P := 1;
    while P <= Length(Masked) do
    begin
      if IsIdentChar(Masked[P]) and ((P = 1) or not IsIdentChar(Masked[P - 1])) then
      begin
        W := AsciiUpper(ReadIdent(Masked, P));
        if (W = 'READ') or (W = 'WRITE') or (W = 'STORED') then
        begin
          P := SkipSpaces(Masked, P);
          if (P <= Length(Masked)) and IsIdentChar(Masked[P]) then
          begin
            Accessor := ReadIdent(Masked, P);
            for J := I + 1 to High(Block.Members) do
              if (not Block.Members[J].IsFloatingComment)
                and (Block.Members[J].KindTag <> mkProperty)
                and SameIdent(Block.Members[J].SortName, Accessor) then
              begin
                Result := Accessor;
                Exit;
              end;
          end;
        end;
      end
      else
        Inc(P);
    end;
  end;
end;

procedure InsertionSortMembers(Block: TTypeBlockInfo);
var
  I, J: Integer;
  Temp: TMemberRecord;
begin
  for I := 1 to High(Block.Members) do
  begin
    Temp := Block.Members[I];
    J := I - 1;
    while (J >= 0) and (Block.Members[J].SortKey > Temp.SortKey) do
    begin
      Block.Members[J + 1] := Block.Members[J];
      Dec(J);
    end;
    Block.Members[J + 1] := Temp;
  end;
end;

function LookupRegionRank(const AKeys: array of UnicodeString; const ARanks: array of Integer;
  AKeyCount: Integer; AVisibility: TVisibilityKind; const ARegionName: UnicodeString): Integer;
var
  I: Integer = 0;
  Combo: UnicodeString = '';
begin
  Combo := UnicodeString(IntToStr(Ord(AVisibility))) + '|' + ARegionName;
  Result := 0;
  for I := 0 to AKeyCount - 1 do
    if AKeys[I] = Combo then
    begin
      Result := ARanks[I];
      Exit;
    end;
end;

{ True if every real member is still in its original relative order and
  no capitalization note has to be inserted -- i.e. the type is already
  sorted and re-rendering it would only reformat it. }
function MemberOrderUnchanged(Block: TTypeBlockInfo): Boolean;
var
  I: Integer = 0;
  LastIdx: Integer = -1;
begin
  Result := True;
  LastIdx := -1;
  for I := 0 to High(Block.Members) do
  begin
    if Block.Members[I].IsFloatingComment then
      Continue;
    if Block.Members[I].HasCaseMismatch or (Block.Members[I].OriginalIndex < LastIdx) then
    begin
      Result := False;
      Exit;
    end;
    LastIdx := Block.Members[I].OriginalIndex;
  end;
end;

{ Merges Block.FloatingComments into Block.Members as pseudo-members
  (IsFloatingComment := True) so the rest of the pipeline, and the
  rewriter, only ever has to walk one ordered list. The original
  TFloatingComment objects are left in place and still owned/freed by
  Block itself; these are separate copies used purely for rendering. }
procedure MergeFloatingCommentsIntoMembers(Block: TTypeBlockInfo);
var
  I: Integer = 0;
  Rec: TMemberRecord;
  BaseCount: Integer = 0;
begin
  BaseCount := Length(Block.Members);
  SetLength(Block.Members, BaseCount + Length(Block.FloatingComments));
  for I := 0 to High(Block.FloatingComments) do
  begin
    Rec := TMemberRecord.Create;
    Rec.SortName := '';
    Rec.RawText := Block.FloatingComments[I].RawText;
    Rec.KindTag := mkOther;
    Rec.ScopeKind := scInstance;
    Rec.Visibility := Block.FloatingComments[I].Visibility;
    Rec.RegionName := Block.FloatingComments[I].RegionName;
    Rec.IsConstructor := False;
    Rec.IsDestructor := False;
    Rec.OriginalIndex := Block.FloatingComments[I].OriginalIndex;
    Rec.IsFloatingComment := True;
    Block.Members[BaseCount + I] := Rec;
  end;
end;

function PadNum(AValue: Integer; AWidth: Integer): UnicodeString;
begin
  Result := UnicodeString(IntToStr(AValue));
  while Length(Result) < AWidth do
    Result := '0' + Result;
end;

procedure ComputeSortKeys(Block: TTypeBlockInfo; ALockFieldOrder: Boolean);
var
  Keys: array of UnicodeString;
  Ranks: array of Integer;
  KeyCount: Integer = 0;
  I: Integer = 0;
  RoleRank: Integer = 0;
  ScopeOrd: Integer = 0;
  RegionRank: Integer = 0;
  KindRank: Integer = 0;
  NamePart: UnicodeString = '';
begin
  Keys := Default(TStringArray);
  Ranks := Default(TIntArray);
  SetLength(Keys, Length(Block.Members) + 1);
  SetLength(Ranks, Length(Block.Members) + 1);
  ComputeRegionRanks(Block, Keys, Ranks, KeyCount);
  for I := 0 to High(Block.Members) do
  begin
    if Block.Members[I].IsFloatingComment then
      RoleRank := 0
    else if Block.Members[I].IsConstructor then
      RoleRank := 1
    else if Block.Members[I].IsDestructor then
      RoleRank := 3
    else
      RoleRank := 2;
    if Block.Members[I].ScopeKind = scClassLevel then
      ScopeOrd := 0
    else
      ScopeOrd := 1;
    RegionRank := LookupRegionRank(Keys, Ranks, KeyCount, Block.Members[I].Visibility,
      Block.Members[I].RegionName);
    { FPC (and Delphi) reject a field declared after a method or
      property within the same visibility section -- "Fields cannot
      appear after a method or property definition, start a new
      visibility section first" -- for class, record, AND object
      bodies alike, not just records, and the restriction crosses the
      class-level/instance-level boundary too (a field after a
      class-level method is still rejected). Since role/name
      alphabetizing would otherwise happily interleave fields between
      methods and properties by name, fields need their own tier ahead
      of every other kind -- and ahead of the class-level/instance
      split below -- within the same visibility/region bucket, so the
      output stays legal. Floating comments are pinned to the same top
      tier as fields (rather than getting sorted to the bottom by
      falling into the "not a field" bucket) so they still land at the
      very top of their bucket per the rule described where
      MakeFloating is used -- RoleRank alone (0 for floating comments,
      2 for fields) keeps floating comments ahead of the fields
      themselves within that shared tier. }
    { Properties come after methods: FPC requires a property's read/
      write/stored accessor to be declared BEFORE the property within
      the class, so alphabetically interleaving the two (e.g. property
      "Filename" ahead of its accessor "GetFilename") would not compile. }
    if Block.Members[I].IsFloatingComment or (Block.Members[I].KindTag = mkField) then
      KindRank := 0
    else if Block.Members[I].KindTag = mkProperty then
      KindRank := 2
    else
      KindRank := 1;
    { Constructors, destructors, and floating comments keep their
      original relative order rather than being alphabetized, so the
      name component of the key is blank for them -- only the trailing
      OriginalIndex then decides their order within that role. }
    { With ALockFieldOrder (records and objects, whose field order is
      their memory layout), fields are treated like constructors: they
      keep their original relative order within their bucket. }
    if (RoleRank = 2) and not (ALockFieldOrder and (Block.Members[I].KindTag = mkField)) then
      NamePart := AsciiUpper(Block.Members[I].SortName)
    else
      NamePart := '';
    Block.Members[I].SortKey :=
      PadNum(Ord(Block.Members[I].Visibility), 2) + USep +
      PadNum(RegionRank, 3) + USep +
      PadNum(KindRank, 1) + USep +
      PadNum(ScopeOrd, 1) + USep +
      PadNum(RoleRank, 1) + USep +
      NamePart + USep +
      PadNum(Block.Members[I].OriginalIndex, 6);
  end;
end;

{ The parameter names of a method's parameter list "(...)" or an array
  property's index list "[...]", in declaration order (upper-cased);
  empty for anything else. Modifiers (const/var/out/constref), types
  and default values are skipped; an escaped name ("&Type") is returned
  without its "&". ANestedComments: whether comments nest where the
  declaration comes from (see uPasLexer.TokenizeSegments). }
function ParamNamesOf(const ARawText: UnicodeString; AKind: TMemberKindTag;
  ANestedComments: Boolean): TStringArray;
var
  Segs: TSourceSegmentArray;
  Mask: UnicodeString = '';
  Len: Integer = 0;
  P: Integer = 0;
  Q: Integer = 0;
  Depth: Integer = 0;
  OpenPos: Integer = 0;
  W: UnicodeString = '';
  Inner: UnicodeString = '';
  Group: UnicodeString = '';
  Count: Integer = 0;
  OpenCh: WideChar = '(';
  Found: Boolean = False;

  procedure AddNamesOfGroup(const AGroup: UnicodeString);
  var
    G: UnicodeString = '';
    K: Integer = 0;
    D: Integer = 0;
    Name: UnicodeString = '';
    U: UnicodeString = '';
  begin
    { Only the part before the type: "const A, B: Integer = 0" }
    G := AGroup;
    D := 0;
    for K := 1 to Length(G) do
    begin
      if (G[K] = '(') or (G[K] = '[') or (G[K] = '<') then
        Inc(D)
      else if (G[K] = ')') or (G[K] = ']') or (G[K] = '>') then
        Dec(D)
      else if (G[K] = ':') and (D = 0) then
      begin
        G := Copy(G, 1, K - 1);
        Break;
      end;
    end;
    K := 1;
    while K <= Length(G) do
    begin
      if IsIdentChar(G[K]) and ((K = 1) or not IsIdentChar(G[K - 1])) then
      begin
        Name := ReadIdent(G, K);
        U := AsciiUpper(Name);
        if (U = 'CONST') or (U = 'VAR') or (U = 'OUT') or (U = 'CONSTREF') then
          Continue;
        SetLength(Result, Count + 1);
        Result[Count] := U;
        Inc(Count);
      end
      else
        Inc(K);
    end;
  end;

begin
  Result := Default(TStringArray);
  Count := 0;
  if AKind = mkMethod then
    OpenCh := '('
  else if AKind = mkProperty then
    OpenCh := '['
  else
    Exit;
  Segs := TokenizeSegmentsEx(ARawText, ANestedComments);
  Mask := BuildCodeMask(ARawText, Segs);
  Len := Length(Mask);
  { The declaring keyword ("class" and "generic" may come first). }
  P := 1;
  Found := False;
  while P <= Len do
  begin
    if IsIdentChar(Mask[P]) and ((P = 1) or not IsIdentChar(Mask[P - 1])) then
    begin
      W := AsciiUpper(ReadIdent(Mask, P));
      if (W = 'PROCEDURE') or (W = 'FUNCTION') or (W = 'CONSTRUCTOR') or (W = 'DESTRUCTOR')
        or (W = 'OPERATOR') or (W = 'PROPERTY') then
      begin
        Found := True;
        Break;
      end;
      Continue;
    end;
    Inc(P);
  end;
  if not Found then
    Exit;
  { The name: a symbol for an operator, else an identifier (possibly
    escaped), possibly followed by a generic parameter list. }
  P := SkipSpaces(Mask, P);
  if W = 'OPERATOR' then
  begin
    while (P <= Len) and (Mask[P] > ' ') and (Mask[P] <> '(') do
      Inc(P);
  end
  else
  begin
    if (P <= Len) and (Mask[P] = '&') then
      Inc(P);
    while (P <= Len) and IsIdentChar(Mask[P]) do
      Inc(P);
    P := SkipSpaces(Mask, P);
    if (P <= Len) and (Mask[P] = '<') then
    begin
      Depth := 0;
      while P <= Len do
      begin
        if Mask[P] = '<' then
          Inc(Depth)
        else if Mask[P] = '>' then
        begin
          Dec(Depth);
          if Depth = 0 then
          begin
            Inc(P);
            Break;
          end;
        end;
        Inc(P);
      end;
    end;
  end;
  P := SkipSpaces(Mask, P);
  if (P > Len) or (Mask[P] <> OpenCh) then
    Exit;
  OpenPos := P;
  Depth := 0;
  while P <= Len do
  begin
    if (Mask[P] = '(') or (Mask[P] = '[') then
      Inc(Depth)
    else if (Mask[P] = ')') or (Mask[P] = ']') then
    begin
      Dec(Depth);
      if Depth = 0 then
        Break;
    end;
    Inc(P);
  end;
  if P > Len then
    Exit;
  Inner := Copy(Mask, OpenPos + 1, P - OpenPos - 1);
  { One group per ";" at depth 0. }
  Depth := 0;
  Q := 1;
  for P := 1 to Length(Inner) do
  begin
    if (Inner[P] = '(') or (Inner[P] = '[') or (Inner[P] = '<') then
      Inc(Depth)
    else if (Inner[P] = ')') or (Inner[P] = ']') or (Inner[P] = '>') then
      Dec(Depth)
    else if (Inner[P] = ';') and (Depth = 0) then
    begin
      Group := Copy(Inner, Q, P - Q);
      AddNamesOfGroup(Group);
      Q := P + 1;
    end;
  end;
  AddNamesOfGroup(Copy(Inner, Q, Length(Inner) - Q + 1));
end;

{ FPC's objfpc mode (also for records and objects) rejects a method or
  array-property parameter that has the same name as a member declared
  EARLIER in the type -- "Duplicate identifier" -- while a member with
  that name declared later is fine (Delphi mode allows both). So where
  the source declares member M, with a parameter called X, before a
  member named X, sorting must keep X after M ("property Nodes[Index:
  Integer]" before "property Index"). This reorders the sorted list as
  little as possible to honour every such pair: each member is placed
  at the first point in sorted order where every member it must follow
  has been placed. Returns False, leaving the order unchanged and
  ADetail describing the clash, if honouring a pair would move a member
  out of its visibility section or region. }
function EnforceParamNameOrder(Block: TTypeBlockInfo; out ADetail: UnicodeString): Boolean;
var
  N: Integer = 0;
  I: Integer = 0;
  J: Integer = 0;
  K: Integer = 0;
  Pick: Integer = 0;
  Params: array of TStringArray;
  Preds: array of TIntArray;
  Placed: array of Boolean;
  NewOrder: array of TMemberRecord;
  Any: Boolean = False;
  Ready: Boolean = False;
  UName: UnicodeString = '';
  FromName: UnicodeString = '';
  HeldName: UnicodeString = '';
begin
  Result := True;
  ADetail := '';
  N := Length(Block.Members);
  Params := nil;
  Preds := nil;
  SetLength(Params, N);
  SetLength(Preds, N);
  for I := 0 to N - 1 do
  begin
    Params[I] := Default(TStringArray);
    Preds[I] := Default(TIntArray);
    if not Block.Members[I].IsFloatingComment then
      Params[I] := ParamNamesOf(Block.Members[I].RawText, Block.Members[I].KindTag,
        Block.NestedComments);
  end;
  Any := False;
  for J := 0 to N - 1 do
  begin
    if Block.Members[J].IsFloatingComment or (Block.Members[J].SortName = '') then
      Continue;
    UName := AsciiUpper(Block.Members[J].SortName);
    for I := 0 to N - 1 do
    begin
      if (I = J) or (Block.Members[I].OriginalIndex >= Block.Members[J].OriginalIndex) then
        Continue;
      for K := 0 to High(Params[I]) do
        if Params[I][K] = UName then
        begin
          SetLength(Preds[J], Length(Preds[J]) + 1);
          Preds[J][High(Preds[J])] := I;
          Any := True;
          Break;
        end;
    end;
  end;
  if not Any then
    Exit;
  Placed := nil;
  NewOrder := nil;
  SetLength(Placed, N);
  SetLength(NewOrder, N);
  for I := 0 to N - 1 do
    Placed[I] := False;
  for K := 0 to N - 1 do
  begin
    Pick := -1;
    for J := 0 to N - 1 do
    begin
      if Placed[J] then
        Continue;
      Ready := True;
      for I := 0 to High(Preds[J]) do
        if not Placed[Preds[J][I]] then
        begin
          Ready := False;
          Break;
        end;
      if Ready then
      begin
        Pick := J;
        Break;
      end;
    end;
    { Every pair points from an earlier to a later original position,
      so the earliest unplaced member is always ready; guard anyway. }
    if Pick < 0 then
    begin
      Result := False;
      ADetail := 'its member order could not be kept free of parameter-name clashes';
      Exit;
    end;
    Placed[Pick] := True;
    NewOrder[K] := Block.Members[Pick];
  end;
  { The first two key fields are visibility and region: they must still
    be in order, or a member would have left its section. }
  for K := 1 to N - 1 do
    if Copy(NewOrder[K].SortKey, 1, 7) < Copy(NewOrder[K - 1].SortKey, 1, 7) then
    begin
      { The member held back is the one with a member to follow -- the
        one just placed, normally. }
      HeldName := '';
      FromName := '';
      for J := 0 to N - 1 do
        if ((Block.Members[J] = NewOrder[K]) or (Block.Members[J] = NewOrder[K - 1]))
          and (Length(Preds[J]) > 0) and (HeldName = '') then
        begin
          HeldName := Block.Members[J].SortName;
          FromName := Block.Members[Preds[J][0]].SortName;
        end;
      Result := False;
      ADetail := 'sorting would declare "' + HeldName + '" before "' + FromName
        + '", which has a parameter of the same name (FPC''s objfpc mode rejects that), '
        + 'and keeping them in their original order would split a visibility section or region';
      Exit;
    end;
  for K := 0 to N - 1 do
    Block.Members[K] := NewOrder[K];
end;

procedure SortTypeBlock(Block: TTypeBlockInfo; const Options: TSortOptions);
var
  I: Integer = 0;
  LockFields: Boolean = False;
  Accessor: UnicodeString = '';
  Detail: UnicodeString = '';
begin
  if not Block.Supported then
    Exit;
  LockFields := (Block.BodyKind in [tbRecord, tbObject]) and not Options.SortRecordFields;
  if Options.FlattenRegions then
    for I := 0 to High(Block.FloatingComments) do
      Block.FloatingComments[I].RegionName := '';
  if Options.FlattenRegions then
    for I := 0 to High(Block.Members) do
      Block.Members[I].RegionName := '';
  MergeFloatingCommentsIntoMembers(Block);
  DetectCaseMismatches(Block);
  ComputeSortKeys(Block, LockFields);
  InsertionSortMembers(Block);
  if not EnforceParamNameOrder(Block, Detail) then
  begin
    Block.Supported := False;
    Block.UnsupportedReason := Detail;
    Exit;
  end;
  Block.KeepOriginalText := MemberOrderUnchanged(Block);
  Accessor := FirstFieldAfterMethod(Block);
  if Accessor <> '' then
  begin
    Block.Supported := False;
    Block.UnsupportedReason := 'sorting would place the field "' + Accessor
      + '" after a method or property in the same visibility section (its regions '
      + 'would be merged into one section), which FPC does not allow';
    Exit;
  end;
  Accessor := FirstMisplacedAccessor(Block);
  if Accessor <> '' then
  begin
    Block.Supported := False;
    Block.UnsupportedReason := 'sorting would place a property ahead of its accessor "'
      + Accessor + '" (FPC requires the accessor to be declared first)';
    Exit;
  end;
  if LockFields and not FieldOrderPreserved(Block) then
  begin
    { Fields spread over several visibility sections or regions would
      be regrouped -- changing the layout. Leave the type as written. }
    Block.Supported := False;
    Block.UnsupportedReason := 'sorting would change the order of its fields (a record/object''s '
      + 'field order is its memory layout); use --sort-record-fields to allow this';
  end;
end;

end.
