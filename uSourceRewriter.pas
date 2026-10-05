{ uSourceRewriter.pas
  Reassembles a full unit's source text from the original Source plus
  the already-sorted type blocks and the implementation-section plan.

  Only two kinds of text are ever regenerated:
    * the body of a Supported type block (members re-emitted in sorted
      order, each member's own text copied verbatim), and
    * a planned implementation-section group (a contiguous run of
      routines replaced by the same routines -- plus any gathered from
      elsewhere in the same stretch -- in their new order), preceded,
      where a comment above would otherwise read differently the next
      time the file is sorted, by an extra line break or two (see
      RewriteSource).
  Every other character of the file is copied through unchanged. A type
  block that lies inside a moved routine (e.g. a local record type) is
  rendered in place inside that routine's text, so the two kinds of
  edit never collide. }
unit uSourceRewriter;

{$mode objfpc}{$H+}{$J-}

interface

uses
  Classes, SysUtils, uSortTypes;

{ Reassembles the unit; see the comment above the implementation for how
  a reordered implementation section is kept stable under re-sorting. }
function RewriteSource(const Source: UnicodeString; const Blocks: TTypeBlockArray;
  APlan: TImplPlan; var ALog: TProcessLogArray): UnicodeString;

implementation

uses
  uPasMemberParser;

const
  { The working text is LF-only (uFileEncoding normalizes on read and
    restores the file's own line-ending style on write), so generated
    line breaks must be a bare LF too -- sLineBreak would inject CRLF
    on Windows, which the writer would then turn into CR CR LF. }
  UEol: UnicodeString = #10;

procedure Emit(SB: TUnicodeStringBuilder; const S: UnicodeString);
begin
  SB.Append(S);
end;

function RenderBlockText(Block: TTypeBlockInfo): UnicodeString;
var
  SB: TUnicodeStringBuilder;
  I: Integer = 0;
  CurVisibility: TVisibilityKind;
  CurRegion: UnicodeString = '';
  HaveCurrent: Boolean = False;
  NeedBlankBefore: Boolean = False;
  MemberIndent: UnicodeString = '';
  VisIndent: UnicodeString = '';
  Kw: UnicodeString = '';

  procedure EmitBlankIfNeeded;
  begin
    if NeedBlankBefore then
      Emit(SB, UEol);
    NeedBlankBefore := True;
  end;

begin
  SB := TUnicodeStringBuilder.Create;
  try
    CurVisibility := vsImplicitDefault;
    VisIndent := Block.IndentText;
    { Members always sit one level deeper than the visibility keywords
      and the closing "end" -- including members that come before any
      visibility keyword. }
    MemberIndent := VisIndent + Block.IndentText;
    Emit(SB, Block.HeaderText);
    Emit(SB, UEol);
    for I := 0 to High(Block.Members) do
    begin
      if (not HaveCurrent) or (Block.Members[I].Visibility <> CurVisibility) then
      begin
        if HaveCurrent and (CurRegion <> '') then
        begin
          EmitBlankIfNeeded;
          Emit(SB, MemberIndent);
          Emit(SB, '{$ENDREGION}');
          Emit(SB, UEol);
          CurRegion := '';
        end;
        CurVisibility := Block.Members[I].Visibility;
        Kw := VisibilityKeyword(CurVisibility);
        if Kw <> '' then
        begin
          EmitBlankIfNeeded;
          Emit(SB, VisIndent);
          Emit(SB, Kw);
          Emit(SB, UEol);
          NeedBlankBefore := False;
        end;
        HaveCurrent := True;
      end;
      if Block.Members[I].RegionName <> CurRegion then
      begin
        if CurRegion <> '' then
        begin
          EmitBlankIfNeeded;
          Emit(SB, MemberIndent);
          Emit(SB, '{$ENDREGION}');
          Emit(SB, UEol);
        end;
        CurRegion := Block.Members[I].RegionName;
        if CurRegion <> '' then
        begin
          EmitBlankIfNeeded;
          Emit(SB, MemberIndent);
          Emit(SB, '{$REGION ''');
          Emit(SB, CurRegion);
          Emit(SB, '''}');
          Emit(SB, UEol);
          NeedBlankBefore := False;
        end;
      end;
      if (not Block.Members[I].IsFloatingComment) and Block.Members[I].HasCaseMismatch then
      begin
        Emit(SB, MemberIndent);
        Emit(SB, Block.Members[I].CaseMismatchNote);
        Emit(SB, UEol);
      end;
      Emit(SB, MemberIndent);
      Emit(SB, Block.Members[I].RawText);
      Emit(SB, UEol);
      { A blank line is only ever wanted ahead of the next *structural*
        boundary (a new visibility keyword, or a region opening/closing)
        -- never between two ordinary members sitting in the same
        visibility section and region. Those boundaries each call
        EmitBlankIfNeeded themselves, so all this needs to do is arm
        the flag for whichever one (if any) comes next. }
      NeedBlankBefore := True;
    end;
    if HaveCurrent and (CurRegion <> '') then
    begin
      EmitBlankIfNeeded;
      Emit(SB, MemberIndent);
      Emit(SB, '{$ENDREGION}');
      Emit(SB, UEol);
    end;
    Emit(SB, VisIndent);
    Emit(SB, Block.FooterText);
    Result := UnicodeString(SB.ToString);
  finally
    SB.Free;
  end;
end;

type
  TRewriter = class(TObject)
  private
    { Where each plain copy of source text landed in the output, so a
      source position can be found again in the output: AnchorSrc[K]..
      AnchorSrc[K] + AnchorLen[K] - 1 was copied to AnchorOut[K].. }
    FAnchorCount: Integer;
    FAnchorLen: TIntArray;
    FAnchorOut: TIntArray;
    FAnchorSrc: TIntArray;
    FBlocks: TTypeBlockArray;
    FBlockTexts: TStringArray;
    FSource: UnicodeString;
    procedure AddAnchor(ASrc, AOut, ALen: Integer);

  public
    constructor Create(const ASource: UnicodeString; const ABlocks: TTypeBlockArray);
    { Source[AFrom..ATo] (inclusive), with every type block that lies
      entirely inside that range replaced by its rendered text. }
    procedure AppendSpan(SB: TUnicodeStringBuilder; AFrom, ATo: Integer);
    procedure ClearAnchors;
    { The output position of the source character at ASrcPos, or -1 if
      it was not copied as is (dropped, or inside a re-rendered type). }
    function MapPos(ASrcPos: Integer): Integer;
  end;

constructor TRewriter.Create(const ASource: UnicodeString; const ABlocks: TTypeBlockArray);
var
  I: Integer = 0;
begin
  inherited Create;
  FSource := ASource;
  FBlocks := ABlocks;
  FBlockTexts := Default(TStringArray);
  SetLength(FBlockTexts, Length(ABlocks));
  for I := 0 to High(ABlocks) do
    if ABlocks[I].Supported and not ABlocks[I].KeepOriginalText then
      FBlockTexts[I] := RenderBlockText(ABlocks[I])
    else
      FBlockTexts[I] := Copy(ASource, ABlocks[I].BlockStartPos,
        ABlocks[I].BlockEndPos - ABlocks[I].BlockStartPos + 1);
  ClearAnchors;
end;

procedure TRewriter.AddAnchor(ASrc, AOut, ALen: Integer);
begin
  if ALen <= 0 then
    Exit;
  if FAnchorCount >= Length(FAnchorSrc) then
  begin
    SetLength(FAnchorSrc, 2 * FAnchorCount + 16);
    SetLength(FAnchorOut, Length(FAnchorSrc));
    SetLength(FAnchorLen, Length(FAnchorSrc));
  end;
  FAnchorSrc[FAnchorCount] := ASrc;
  FAnchorOut[FAnchorCount] := AOut;
  FAnchorLen[FAnchorCount] := ALen;
  Inc(FAnchorCount);
end;

procedure TRewriter.AppendSpan(SB: TUnicodeStringBuilder; AFrom, ATo: Integer);
var
  Cur: Integer = 0;
  I: Integer = 0;
  Lo: Integer = 0;
  Hi: Integer = 0;
  Mid: Integer = 0;
begin
  Cur := AFrom;
  { FindTypeBlocks returns blocks in file order, non-overlapping, so the
    blocks starting before AFrom -- which the loop would only skip --
    are passed over with a binary search; this runs once per routine. }
  Lo := 0;
  Hi := Length(FBlocks);
  while Lo < Hi do
  begin
    Mid := (Lo + Hi) div 2;
    if FBlocks[Mid].BlockStartPos < Cur then
      Lo := Mid + 1
    else
      Hi := Mid;
  end;
  for I := Lo to High(FBlocks) do
  begin
    if FBlocks[I].BlockEndPos > ATo then
      Break;
    if FBlocks[I].BlockStartPos > Cur then
    begin
      AddAnchor(Cur, SB.Length + 1, FBlocks[I].BlockStartPos - Cur);
      SB.Append(Copy(FSource, Cur, FBlocks[I].BlockStartPos - Cur));
    end;
    SB.Append(FBlockTexts[I]);
    Cur := FBlocks[I].BlockEndPos + 1;
  end;
  if Cur <= ATo then
  begin
    AddAnchor(Cur, SB.Length + 1, ATo - Cur + 1);
    SB.Append(Copy(FSource, Cur, ATo - Cur + 1));
  end;
end;

procedure TRewriter.ClearAnchors;
begin
  FAnchorCount := 0;
  FAnchorSrc := Default(TIntArray);
  FAnchorOut := Default(TIntArray);
  FAnchorLen := Default(TIntArray);
end;

function TRewriter.MapPos(ASrcPos: Integer): Integer;
var
  K: Integer = 0;
begin
  Result := -1;
  for K := 0 to FAnchorCount - 1 do
    if (ASrcPos >= FAnchorSrc[K]) and (ASrcPos < FAnchorSrc[K] + FAnchorLen[K]) then
    begin
      Result := FAnchorOut[K] + (ASrcPos - FAnchorSrc[K]);
      Exit;
    end;
end;

{ Stable insertion sort of group indices by the position of their first
  item, so groups can be applied in one left-to-right pass. }
procedure SortGroupsByPosition(APlan: TImplPlan; var AOrder: TIntArray);
var
  I: Integer = 0;
  J: Integer = 0;
  Temp: Integer = 0;
begin
  for I := 1 to High(AOrder) do
  begin
    Temp := AOrder[I];
    J := I - 1;
    while (J >= 0) and (APlan.Groups[AOrder[J]].FirstItem > APlan.Groups[Temp].FirstItem) do
    begin
      AOrder[J + 1] := AOrder[J];
      Dec(J);
    end;
    AOrder[J + 1] := Temp;
  end;
end;

const
  { At most this many line breaks are ever added above one group. }
  MaxExtraBreaks = 2;

{ Reordering implementation routines must give a result that reads back
  the same way: sorting the output again has to find each routine with
  exactly the leading comments it carried here, or the second run would
  move different text (a "not stable" warning, and a file that keeps
  changing). The only place that can go wrong is just above the first
  routine of a reordered run -- and just below a run whose routines were
  all gathered elsewhere -- since only there does a routine end up under
  comments it did not sit under before. A typical case: a section label
  one blank line above a routine that has its own documentation stays
  put, correctly; if sorting brings an undocumented routine to the top
  of that section, the label would look like ITS documentation next
  time. So after rendering, each such routine is checked against the
  output itself (with the same attachment rules the parser uses), and
  wherever the answer differs a line break is added above the group --
  "label, two blank lines, routine" is never read as documentation --
  and the output is rendered again. }
function RewriteSource(const Source: UnicodeString; const Blocks: TTypeBlockArray;
  APlan: TImplPlan; var ALog: TProcessLogArray): UnicodeString;
var
  RW: TRewriter;
  I: Integer = 0;
  Attempt: Integer = 0;
  Order: TIntArray;
  ItemGroup: TIntArray;
  GroupOutEnd: TIntArray;

  function RenderOnce: UnicodeString;
  var
    SB: TUnicodeStringBuilder;
    G: Integer = 0;
    GI: Integer = 0;
    K: Integer = 0;
    Cur: Integer = 0;
    SpanStart: Integer = 0;
    SpanEnd: Integer = 0;
    P: Integer = 0;
    LastLineBreak: Integer = 0;
    BeforeBreaks: Integer = 0;
    AfterBreaks: Integer = 0;
    Item: TImplItem;
  begin
    RW.ClearAnchors;
    SB := TUnicodeStringBuilder.Create;
    try
      Cur := 1;
      for G := 0 to High(Order) do
      begin
        GI := Order[G];
        SpanStart := APlan.Items[APlan.Groups[GI].FirstItem].StartPos;
        SpanEnd := APlan.Items[APlan.Groups[GI].LastItem].EndPos;
        if Length(APlan.Groups[GI].NewOrder) = 0 then
        begin
          { Every routine of this run was gathered elsewhere: drop the run
            together with the whitespace that followed it, so the items
            around it keep exactly one separator between them. That
            separator is the wider of the two that surrounded the run
            (a blank line on either side is kept), and it never includes
            the indentation at the start of the next line, which belongs
            to whatever comes next. }
          BeforeBreaks := 0;
          P := SpanStart - 1;
          while (P >= 1) and (Source[P] <= ' ') do
          begin
            if Source[P] = #10 then
              Inc(BeforeBreaks);
            Dec(P);
          end;
          P := SpanEnd + 1;
          LastLineBreak := 0;
          AfterBreaks := 0;
          while (P <= Length(Source)) and (Source[P] <= ' ') do
          begin
            if Source[P] = #10 then
            begin
              Inc(AfterBreaks);
              { Drop line breaks only up to as many as already precede
                the run; any extra ones after it stay. }
              if AfterBreaks <= BeforeBreaks then
                LastLineBreak := P;
            end;
            Inc(P);
          end;
          if AfterBreaks = 0 then
            SpanEnd := P - 1
          else if LastLineBreak > 0 then
            SpanEnd := LastLineBreak;
        end;
        if SpanStart > Cur then
          RW.AppendSpan(SB, Cur, SpanStart - 1);
        for K := 1 to APlan.Groups[GI].ExtraBreaks do
          SB.Append(UEol);
        for K := 0 to High(APlan.Groups[GI].NewOrder) do
        begin
          if K > 0 then
          begin
            SB.Append(UEol);
            SB.Append(UEol);
          end;
          Item := APlan.Items[APlan.Groups[GI].NewOrder[K]];
          RW.AppendSpan(SB, Item.StartPos, Item.EndPos);
        end;
        GroupOutEnd[GI] := SB.Length;
        Cur := SpanEnd + 1;
      end;
      if Cur <= Length(Source) then
        RW.AppendSpan(SB, Cur, Length(Source));
      Result := UnicodeString(SB.ToString);
    finally
      SB.Free;
    end;
  end;

  function IsDropped(AGroup: Integer): Boolean;
  begin
    Result := Length(APlan.Groups[AGroup].NewOrder) = 0;
  end;

  { Where, in the output, the previous routine above item AIdx ends (+1)
    -- the routine ParseImplementationSection would have just finished
    when it reaches AIdx -- or where the section starts; -1 if unknown. }
  function OutChunkStartBefore(AIdx: Integer): Integer;
  var
    J: Integer = 0;
    GI: Integer = 0;
  begin
    J := AIdx - 1;
    while J >= 0 do
    begin
      GI := ItemGroup[J];
      if GI >= 0 then
      begin
        if not IsDropped(GI) then
        begin
          Result := GroupOutEnd[GI] + 1;
          Exit;
        end;
        J := APlan.Groups[GI].FirstItem - 1;
        Continue;
      end;
      if APlan.Items[J].Kind = ikRoutine then
      begin
        Result := RW.MapPos(APlan.Items[J].EndPos);
        if Result > 0 then
          Inc(Result);
        Exit;
      end;
      Dec(J);
    end;
    Result := RW.MapPos(APlan.SectionStart);
  end;

  { Checks the rendered AOut as described above; returns True if it
    added line breaks somewhere (so the output must be rendered again). }
  function AddBreaksWhereAttachmentChanges(const AOut: UnicodeString): Boolean;
  var
    Queries: TAttachQueryArray;
    Expected: TIntArray;
    Blame: TIntArray;
    Answers: TIntArray;
    Count: Integer = 0;
    G: Integer = 0;
    J: Integer = 0;
    K: Integer = 0;

    procedure AddQuery(AItemIdx, AChunkStart, ABlame: Integer);
    var
      It: TImplItem;
      CodeStart: Integer = 0;
      Start: Integer = 0;
    begin
      It := APlan.Items[AItemIdx];
      if (It.Kind <> ikRoutine) or (AChunkStart <= 0) then
        Exit;
      CodeStart := RW.MapPos(It.HeaderPos);
      Start := RW.MapPos(It.StartPos);
      if (CodeStart <= 0) or (Start <= 0) or (AChunkStart > Start) then
        Exit;
      if Count >= Length(Queries) then
      begin
        SetLength(Queries, 2 * Count + 8);
        SetLength(Expected, Length(Queries));
        SetLength(Blame, Length(Queries));
      end;
      Queries[Count].ChunkStart := AChunkStart;
      Queries[Count].CodeStart := CodeStart;
      Queries[Count].RoutineName := It.RoutineName;
      Queries[Count].Owner := It.OwnerClass;
      Expected[Count] := Start;
      Blame[Count] := ABlame;
      Inc(Count);
    end;

  begin
    Result := False;
    Queries := Default(TAttachQueryArray);
    Expected := Default(TIntArray);
    Blame := Default(TIntArray);
    Count := 0;
    for G := 0 to High(APlan.Groups) do
    begin
      if not IsDropped(G) then
      begin
        { The run's (possibly new) first routine, under whatever was
          above the run. }
        AddQuery(APlan.Groups[G].NewOrder[0], OutChunkStartBefore(APlan.Groups[G].FirstItem), G);
        Continue;
      end;
      { A run that disappeared: the routine now below whatever was above
        it -- unless that is the first routine of another run (checked
        as such) or another run that disappeared too (which checks it). }
      J := APlan.Groups[G].LastItem + 1;
      while (J <= High(APlan.Items)) and (APlan.Items[J].Kind = ikComment) do
        Inc(J);
      if (J <= High(APlan.Items)) and (APlan.Items[J].Kind = ikRoutine) and (ItemGroup[J] < 0) then
        AddQuery(J, OutChunkStartBefore(J), G);
    end;
    SetLength(Queries, Count);
    Answers := ResolveImplAttachmentsInText(AOut, Blocks, Queries);
    for K := 0 to Count - 1 do
      if (Answers[K] <> Expected[K]) and (APlan.Groups[Blame[K]].ExtraBreaks < MaxExtraBreaks) then
      begin
        Inc(APlan.Groups[Blame[K]].ExtraBreaks);
        Result := True;
      end;
  end;

  procedure MapItemsToGroups;
  var
    G: Integer = 0;
    J: Integer = 0;
  begin
    ItemGroup := Default(TIntArray);
    SetLength(ItemGroup, Length(APlan.Items));
    for J := 0 to High(ItemGroup) do
      ItemGroup[J] := -1;
    for G := 0 to High(APlan.Groups) do
      for J := APlan.Groups[G].FirstItem to APlan.Groups[G].LastItem do
        ItemGroup[J] := G;
  end;

begin
  for I := 0 to High(Blocks) do
    if not Blocks[I].Supported then
      AddLogEntry(ALog, lkWarning, 'Type "' + Blocks[I].TypeName + '" left unchanged: '
        + Blocks[I].UnsupportedReason + '.');
  Order := Default(TIntArray);
  GroupOutEnd := Default(TIntArray);
  ItemGroup := Default(TIntArray);
  if APlan <> nil then
  begin
    SetLength(Order, Length(APlan.Groups));
    for I := 0 to High(Order) do
      Order[I] := I;
    SortGroupsByPosition(APlan, Order);
    SetLength(GroupOutEnd, Length(APlan.Groups));
    MapItemsToGroups;
  end;
  RW := TRewriter.Create(Source, Blocks);
  try
    Result := RenderOnce;
    if Length(Order) > 0 then
      for Attempt := 1 to MaxExtraBreaks do
      begin
        if not AddBreaksWhereAttachmentChanges(Result) then
          Break;
        Result := RenderOnce;
      end;
  finally
    RW.Free;
  end;
end;

end.
