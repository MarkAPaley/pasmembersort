{ uImplSorter.pas
  Decides how the routines of a unit's implementation section are to be
  reordered, given the item list built by
  uPasMemberParser.ParseImplementationSection. It never edits text
  itself: it fills APlan.Groups, each of which says "replace this
  contiguous run of routines with these routines, in this order", and
  uSourceRewriter applies them.

  Two modes:

  Default (run) mode
    Every maximal run of consecutive routines that belong to the same
    class (only whitespace between them) is sorted: constructors first
    (original relative order), then alphabetically by name (stable, so
    overloads keep their order), then destructors last. Runs of free
    routines are sorted alphabetically too, but never so that a routine
    ends up before another free routine it calls (which would no longer
    compile) -- see DependencySort.

  --sync-impl (gather) mode
    Additionally gathers each class's scattered method bodies together,
    MMX "Ctrl+Alt+I"-style but purely alphabetical, under these rules:

    * Hard barriers are never crossed: region markers, state-changing
      compiler directives ($R-, $DEFINE, $I file, ...), the uses
      clause, helper declarations, free operator overloads, and
      routines that contain such directives themselves. The stretch
      between two hard barriers is a "zone"; nothing leaves its zone,
      so methods never move from one $REGION into another.
    * Inside a zone, the other non-method items (var/const/type
      sections, free routines, free-standing comments) stay exactly
      where they are and divide the zone into "slots".
    * Free-standing comments (section headings, dividers) do not
      scatter a class. A class's slots form one "cluster" when only
      such comments separate them -- no code, no free routine, no
      slot holding other methods in between -- and each of them holds
      nothing but that class's methods. A class whose methods all lie
      in one cluster is already together and none of its methods move;
      each slot is just sorted on its own, so a unit organized into
      commented sections keeps its sections.
    * Otherwise the cluster with the most methods (earliest on a tie)
      is the anchor, and every method of that class outside it is
      moved into the anchor cluster's slot holding most of its
      methods (earliest on a tie) -- but only if it does not reference
      any name declared by the items it would move past (in either
      direction: moving down past a declaration can silently re-bind a
      name, moving up past one can leave a name undeclared). A method
      that cannot move safely stays where it is and is reported.
    * Within each slot, methods are grouped by class (interface type
      declaration order by default, or order of first appearance with
      --impl-class-order=appearance) and sorted within each class
      exactly as in run mode. }
unit uImplSorter;

{$mode objfpc}{$H+}{$J-}

interface

uses
  Classes, SysUtils, uSortTypes;

procedure PlanImplementation(APlan: TImplPlan; const ABlocks: TTypeBlockArray;
  const AOptions: TSortOptions; var ALog: TProcessLogArray);

implementation

const
  { Sorts before every identifier character, so "Create" < "CreateNew". }
  USep: UnicodeString = #1;

{ Records a group replacing items [AFirst..ALast] with ANewOrder -- but
  only if that actually changes anything. }
procedure AddGroupIfChanged(APlan: TImplPlan; AFirst, ALast: Integer; const ANewOrder: TIntArray);
var
  Changed: Boolean = False;
  I: Integer = 0;
  N: Integer = 0;
begin
  Changed := Length(ANewOrder) <> (ALast - AFirst + 1);
  if not Changed then
    for I := 0 to High(ANewOrder) do
      if ANewOrder[I] <> AFirst + I then
      begin
        Changed := True;
        Break;
      end;
  if not Changed then
    Exit;
  N := Length(APlan.Groups);
  SetLength(APlan.Groups, N + 1);
  APlan.Groups[N].ExtraBreaks := 0;
  APlan.Groups[N].FirstItem := AFirst;
  APlan.Groups[N].LastItem := ALast;
  APlan.Groups[N].NewOrder := Copy(ANewOrder, 0, Length(ANewOrder));
  Inc(APlan.GroupsReordered);
end;

{ Returns the first name declared by ADecl that AUser references, or ''
  if there is none. }
function FirstSharedName(ADecl, AUser: TImplItem): UnicodeString;
var
  I: Integer = 0;
begin
  Result := '';
  for I := 0 to High(ADecl.DeclaredNames) do
    if AUser.References(AsciiUpper(ADecl.DeclaredNames[I])) then
    begin
      Result := ADecl.DeclaredNames[I];
      Exit;
    end;
end;

function IsSortableRoutine(AItem: TImplItem): Boolean;
begin
  Result := (AItem.Kind = ikRoutine) and not AItem.IsHard;
end;

function PadNum(AValue: Integer; AWidth: Integer): UnicodeString;
begin
  Result := UnicodeString(IntToStr(AValue));
  while Length(Result) < AWidth do
    Result := '0' + Result;
end;

{ Alphabetical order for a run of free routines that never places a
  routine before another routine of the run whose name it uses (and
  which originally came first) -- e.g. "Helper1" calling "Helper2"
  keeps "Helper2" above it. Among the routines that are free to go
  next, the alphabetically smallest is taken, so the result is as
  alphabetical as the dependencies allow. }
function DependencySort(APlan: TImplPlan; const AIdx: TIntArray): TIntArray;
var
  N: Integer = 0;
  Placed: array of Boolean;
  Count: Integer = 0;
  C: Integer = 0;
  D: Integer = 0;
  Best: Integer = 0;
  Ready: Boolean = False;
begin
  N := Length(AIdx);
  Result := Default(TIntArray);
  SetLength(Result, N);
  Placed := nil;
  SetLength(Placed, N);
  for C := 0 to N - 1 do
  begin
    Placed[C] := False;
    APlan.Items[AIdx[C]].SortKey := AsciiUpper(APlan.Items[AIdx[C]].RoutineName) + USep
      + PadNum(APlan.Items[AIdx[C]].OriginalIndex, 7);
  end;
  for Count := 0 to N - 1 do
  begin
    Best := -1;
    for C := 0 to N - 1 do
    begin
      if Placed[C] then
        Continue;
      Ready := True;
      for D := 0 to C - 1 do
        if (not Placed[D]) and (FirstSharedName(APlan.Items[AIdx[D]], APlan.Items[AIdx[C]]) <> '') then
        begin
          Ready := False;
          Break;
        end;
      if not Ready then
        Continue;
      if (Best < 0) or (APlan.Items[AIdx[C]].SortKey < APlan.Items[AIdx[Best]].SortKey) then
        Best := C;
    end;
    { Dependencies only ever point from a later routine to an earlier
      one, so the earliest unplaced routine is always ready; Best can
      therefore never stay -1. Guard anyway rather than loop forever. }
    if Best < 0 then
    begin
      for C := 0 to N - 1 do
        Result[C] := AIdx[C];
      Exit;
    end;
    Placed[Best] := True;
    Result[Count] := AIdx[Best];
  end;
end;

{ Sorts every run of consecutive free routines in [AFrom..ATo]. }
procedure PlanFreeRoutineRuns(APlan: TImplPlan; AFrom, ATo: Integer);
var
  I: Integer = 0;
  J: Integer = 0;
  K: Integer = 0;
  Idx: TIntArray;
begin
  I := AFrom;
  while I <= ATo do
  begin
    if IsSortableRoutine(APlan.Items[I]) and (APlan.Items[I].OwnerClass = '') then
    begin
      J := I;
      while (J + 1 <= ATo) and IsSortableRoutine(APlan.Items[J + 1])
        and (APlan.Items[J + 1].OwnerClass = '') do
        Inc(J);
      if J > I then
      begin
        Idx := Default(TIntArray);
        SetLength(Idx, J - I + 1);
        for K := I to J do
          Idx[K - I] := K;
        AddGroupIfChanged(APlan, I, J, DependencySort(APlan, Idx));
      end;
      I := J + 1;
    end
    else
      Inc(I);
  end;
end;

{ Constructors first (original order), then by name (stable), then
  destructors last (original order). }
function RoutineRoleKey(AItem: TImplItem): UnicodeString;
var
  RoleRank: Integer = 2;
  NamePart: UnicodeString = '';
begin
  if AItem.IsConstructor then
    RoleRank := 1
  else if AItem.IsDestructor then
    RoleRank := 3
  else
    RoleRank := 2;
  if RoleRank = 2 then
    NamePart := AsciiUpper(AItem.RoutineName)
  else
    NamePart := '';
  Result := PadNum(RoleRank, 1) + USep + NamePart + USep + PadNum(AItem.OriginalIndex, 7);
end;

{ Stable insertion sort of item indices by each item's SortKey. }
procedure SortIndicesByKey(APlan: TImplPlan; var AIdx: TIntArray);
var
  I: Integer = 0;
  J: Integer = 0;
  Temp: Integer = 0;
begin
  for I := 1 to High(AIdx) do
  begin
    Temp := AIdx[I];
    J := I - 1;
    while (J >= 0) and (APlan.Items[AIdx[J]].SortKey > APlan.Items[Temp].SortKey) do
    begin
      AIdx[J + 1] := AIdx[J];
      Dec(J);
    end;
    AIdx[J + 1] := Temp;
  end;
end;

procedure PlanRunMode(APlan: TImplPlan);
var
  I: Integer = 0;
  J: Integer = 0;
  K: Integer = 0;
  Idx: TIntArray;
begin
  I := 0;
  while I <= High(APlan.Items) do
  begin
    if IsSortableRoutine(APlan.Items[I]) and APlan.Items[I].IsMethod then
    begin
      J := I;
      while (J + 1 <= High(APlan.Items)) and IsSortableRoutine(APlan.Items[J + 1])
        and UnicodeSameText(APlan.Items[J + 1].OwnerClass, APlan.Items[I].OwnerClass) do
        Inc(J);
      if J > I then
      begin
        Idx := Default(TIntArray);
        SetLength(Idx, J - I + 1);
        for K := I to J do
        begin
          Idx[K - I] := K;
          APlan.Items[K].SortKey := RoutineRoleKey(APlan.Items[K]);
        end;
        SortIndicesByKey(APlan, Idx);
        AddGroupIfChanged(APlan, I, J, Idx);
      end;
      I := J + 1;
    end
    else
      Inc(I);
  end;
  PlanFreeRoutineRuns(APlan, 0, High(APlan.Items));
end;

{ ---------------------------------------------------------------------
  --sync-impl
  --------------------------------------------------------------------- }

type
  TClassInfo = record
    UpperName: UnicodeString;
    DisplayName: UnicodeString;
    Rank: Integer;
    FirstItem: Integer;
    ZoneCount: Integer;
    LastZone: Integer;
    FirstSplitReason: UnicodeString;
  end;

  TClassInfoArray = array of TClassInfo;

{ Interface type-declaration order (FindTypeBlocks returns blocks in
  file order, so a type declared in the implementation section ranks
  after every interface type); classes with no parsed declaration rank
  last, in order of first appearance. }
function ComputeClassRank(const ABlocks: TTypeBlockArray; const AOwner: UnicodeString;
  AFirstItem: Integer; AOrder: TImplClassOrder): Integer;
var
  I: Integer = 0;
  Head: UnicodeString = '';
  DotPos: Integer = 0;
begin
  if AOrder = icoAppearance then
  begin
    Result := AFirstItem;
    Exit;
  end;
  Head := AOwner;
  DotPos := Pos('.', Head);
  if DotPos > 0 then
    Head := Copy(Head, 1, DotPos - 1);
  for I := 0 to High(ABlocks) do
    if UnicodeSameText(ABlocks[I].TypeName, AOwner) or UnicodeSameText(ABlocks[I].TypeName, Head) then
    begin
      Result := I;
      Exit;
    end;
  Result := 100000 + AFirstItem;
end;

function FindClassInfo(const AClasses: TClassInfoArray; const AUpper: UnicodeString): Integer;
var
  I: Integer = 0;
begin
  Result := -1;
  for I := 0 to High(AClasses) do
    if AClasses[I].UpperName = AUpper then
    begin
      Result := I;
      Exit;
    end;
end;

procedure PlanSyncMode(APlan: TImplPlan; const ABlocks: TTypeBlockArray;
  const AOptions: TSortOptions; var ALog: TProcessLogArray);
var
  ClassList: TClassInfoArray;
  I: Integer = 0;
  CI: Integer = 0;
  ZoneStart: Integer = 0;
  ZoneNo: Integer = 0;
  LastHardReason: UnicodeString = '';

  procedure RegisterClasses;
  var
    K: Integer = 0;
    U: UnicodeString = '';
    N: Integer = 0;
  begin
    for K := 0 to High(APlan.Items) do
      if APlan.Items[K].IsMethod then
      begin
        U := AsciiUpper(APlan.Items[K].OwnerClass);
        if FindClassInfo(ClassList, U) < 0 then
        begin
          N := Length(ClassList);
          SetLength(ClassList, N + 1);
          ClassList[N].UpperName := U;
          ClassList[N].DisplayName := APlan.Items[K].OwnerClass;
          ClassList[N].FirstItem := K;
          ClassList[N].Rank := ComputeClassRank(ABlocks, APlan.Items[K].OwnerClass, K,
            AOptions.ImplClassOrder);
          ClassList[N].ZoneCount := 0;
          ClassList[N].LastZone := -1;
          ClassList[N].FirstSplitReason := '';
        end;
      end;
  end;

  procedure ProcessZone(A, B: Integer; AZoneNo: Integer; const APrevHardReason: UnicodeString);
  var
    FixedIdx: TIntArray;
    FixedCount: Integer = 0;
    SlotOf: TIntArray;
    Target: TIntArray;
    NumSlots: Integer = 0;
    Counts: array of TIntArray;
    Anchor: TIntArray;
    K: Integer = 0;
    S: Integer = 0;
    C: Integer = 0;
    Lo: Integer = 0;
    Hi: Integer = 0;
    F: Integer = 0;
    Shared: UnicodeString = '';
    Blocker: TImplItem;
    Members: TIntArray;
    MemberCount: Integer = 0;
    SlotKeepsMethods: array of Boolean;
    SlotCovered: array of Boolean;
    G: Integer = 0;
    RunIdx: TIntArray;
    RunNew: TIntArray;
    RunChanged: Boolean = False;
    FirstOrig: Integer = 0;
    LastOrig: Integer = 0;
    ClassIdx: Integer = 0;
    { Number of methods (of every class) in each slot. }
    SlotTotal: TIntArray;
    { Per class: the cluster each slot belongs to (-1 if the slot holds
      none of its methods), the anchor cluster (-1: nothing to gather). }
    ClusterOfSlot: array of TIntArray;
    AnchorCluster: TIntArray;
    ClusterSize: TIntArray;
    NumClusters: Integer = 0;
    PrevSlot: Integer = 0;
    BestCluster: Integer = 0;

    { True if slots S1 < S2, the class's consecutive slots holding its
      methods, belong to one cluster: only free-standing comments stand
      between them (fixed item #F separates slot F from slot F + 1),
      no slot between them holds any method, and both hold nothing but
      this class's methods -- so after sorting, nothing but those
      comments can come between its methods there. }
    function SlotsConnected(AClass, S1, S2: Integer): Boolean;
    var
      X: Integer = 0;
    begin
      Result := False;
      if (Counts[AClass][S1] <> SlotTotal[S1]) or (Counts[AClass][S2] <> SlotTotal[S2]) then
        Exit;
      for X := S1 to S2 - 1 do
        if APlan.Items[FixedIdx[X]].Kind <> ikComment then
          Exit;
      for X := S1 + 1 to S2 - 1 do
        if SlotTotal[X] > 0 then
          Exit;
      Result := True;
    end;

  begin
    if A > B then
      Exit;
    FixedIdx := Default(TIntArray);
    SlotOf := Default(TIntArray);
    Target := Default(TIntArray);
    SetLength(SlotOf, B - A + 1);
    SetLength(Target, B - A + 1);
    FixedCount := 0;
    for K := A to B do
    begin
      if APlan.Items[K].IsMethod then
        SlotOf[K - A] := FixedCount
      else
      begin
        SlotOf[K - A] := -1;
        SetLength(FixedIdx, FixedCount + 1);
        FixedIdx[FixedCount] := K;
        Inc(FixedCount);
      end;
    end;
    NumSlots := FixedCount + 1;
    { Per-class method counts per slot, and each class's anchor slot. }
    Counts := nil;
    SetLength(Counts, Length(ClassList));
    for C := 0 to High(ClassList) do
    begin
      SetLength(Counts[C], NumSlots);
      for S := 0 to NumSlots - 1 do
        Counts[C][S] := 0;
    end;
    for K := A to B do
      if APlan.Items[K].IsMethod then
      begin
        ClassIdx := FindClassInfo(ClassList, AsciiUpper(APlan.Items[K].OwnerClass));
        Inc(Counts[ClassIdx][SlotOf[K - A]]);
        if ClassList[ClassIdx].LastZone <> AZoneNo then
        begin
          if (ClassList[ClassIdx].LastZone >= 0) and (ClassList[ClassIdx].FirstSplitReason = '') then
            ClassList[ClassIdx].FirstSplitReason := APrevHardReason;
          ClassList[ClassIdx].LastZone := AZoneNo;
          Inc(ClassList[ClassIdx].ZoneCount);
        end;
      end;
    SlotTotal := Default(TIntArray);
    SetLength(SlotTotal, NumSlots);
    for S := 0 to NumSlots - 1 do
    begin
      SlotTotal[S] := 0;
      for C := 0 to High(ClassList) do
        Inc(SlotTotal[S], Counts[C][S]);
    end;
    { Each class's slots form clusters (see the unit header): a class
      whose methods all lie in one cluster is already together --
      free-standing comments between them (section headings, dividers)
      do not scatter it -- and none of its methods move. Otherwise the
      cluster with the most methods (the earliest on a tie) is the
      anchor, and the class's methods outside it move into the anchor
      cluster's slot that holds most of them (the earliest on a tie). }
    Anchor := Default(TIntArray);
    AnchorCluster := Default(TIntArray);
    ClusterOfSlot := nil;
    SetLength(Anchor, Length(ClassList));
    SetLength(AnchorCluster, Length(ClassList));
    SetLength(ClusterOfSlot, Length(ClassList));
    for C := 0 to High(ClassList) do
    begin
      Anchor[C] := -1;
      AnchorCluster[C] := -1;
      SetLength(ClusterOfSlot[C], NumSlots);
      ClusterSize := Default(TIntArray);
      NumClusters := 0;
      PrevSlot := -1;
      for S := 0 to NumSlots - 1 do
      begin
        ClusterOfSlot[C][S] := -1;
        if Counts[C][S] = 0 then
          Continue;
        if (PrevSlot < 0) or not SlotsConnected(C, PrevSlot, S) then
        begin
          Inc(NumClusters);
          SetLength(ClusterSize, NumClusters);
          ClusterSize[NumClusters - 1] := 0;
        end;
        ClusterOfSlot[C][S] := NumClusters - 1;
        Inc(ClusterSize[NumClusters - 1], Counts[C][S]);
        PrevSlot := S;
      end;
      if NumClusters <= 1 then
        Continue;
      BestCluster := 0;
      for S := 1 to NumClusters - 1 do
        if ClusterSize[S] > ClusterSize[BestCluster] then
          BestCluster := S;
      AnchorCluster[C] := BestCluster;
      for S := 0 to NumSlots - 1 do
        if (ClusterOfSlot[C][S] = BestCluster)
          and ((Anchor[C] < 0) or (Counts[C][S] > Counts[C][Anchor[C]])) then
          Anchor[C] := S;
    end;
    { Decide each method's target slot. }
    for K := A to B do
    begin
      Target[K - A] := SlotOf[K - A];
      if not APlan.Items[K].IsMethod then
        Continue;
      ClassIdx := FindClassInfo(ClassList, AsciiUpper(APlan.Items[K].OwnerClass));
      S := Anchor[ClassIdx];
      if (S < 0) or (ClusterOfSlot[ClassIdx][SlotOf[K - A]] = AnchorCluster[ClassIdx]) then
        Continue;
      if S < SlotOf[K - A] then
      begin
        Lo := S;
        Hi := SlotOf[K - A];
      end
      else
      begin
        Lo := SlotOf[K - A];
        Hi := S;
      end;
      { Fixed item #F separates slot F from slot F + 1. }
      Shared := '';
      Blocker := nil;
      for F := Lo to Hi - 1 do
      begin
        Shared := FirstSharedName(APlan.Items[FixedIdx[F]], APlan.Items[K]);
        if Shared <> '' then
        begin
          Blocker := APlan.Items[FixedIdx[F]];
          Break;
        end;
      end;
      if Blocker = nil then
      begin
        Target[K - A] := S;
        Inc(APlan.RoutinesGathered);
      end
      else
        AddLogEntry(ALog, lkWarning, 'Implementation: ' + APlan.Items[K].DisplayName
          + ' (line ' + UnicodeString(IntToStr(APlan.Items[K].LineNumber))
          + ') left in place -- moving it next to the other ' + ClassList[ClassIdx].DisplayName
          + ' methods would carry it past the declaration of "' + Shared + '" (line '
          + UnicodeString(IntToStr(Blocker.LineNumber)) + '), which it uses.');
    end;
    { Which slots will still hold methods once the moves are done. }
    SlotKeepsMethods := nil;
    SlotCovered := nil;
    SetLength(SlotKeepsMethods, NumSlots);
    SetLength(SlotCovered, NumSlots);
    for S := 0 to NumSlots - 1 do
    begin
      SlotKeepsMethods[S] := False;
      SlotCovered[S] := False;
    end;
    for K := A to B do
      if APlan.Items[K].IsMethod then
        SlotKeepsMethods[Target[K - A]] := True;
    { Runs of free routines are sorted on the adjacency that will exist
      AFTER the moves: two free routines separated only by methods that
      are all being gathered elsewhere form one run. (Sorting on the
      original adjacency would leave work for a second pass.) Fixed
      item #F sits between slot F and slot F + 1. }
    F := 0;
    while F < FixedCount do
    begin
      if IsSortableRoutine(APlan.Items[FixedIdx[F]]) and (APlan.Items[FixedIdx[F]].OwnerClass = '') then
      begin
        G := F;
        while (G + 1 < FixedCount) and IsSortableRoutine(APlan.Items[FixedIdx[G + 1]])
          and (APlan.Items[FixedIdx[G + 1]].OwnerClass = '') and not SlotKeepsMethods[G + 1] do
          Inc(G);
        if G > F then
        begin
          RunIdx := Default(TIntArray);
          SetLength(RunIdx, G - F + 1);
          for K := F to G do
            RunIdx[K - F] := FixedIdx[K];
          RunNew := DependencySort(APlan, RunIdx);
          RunChanged := False;
          for K := 0 to High(RunNew) do
            if RunNew[K] <> RunIdx[K] then
              RunChanged := True;
          if RunChanged then
          begin
            { One group spanning the whole run; the methods inside it
              are all emitted by their destination slot's group. }
            AddGroupIfChanged(APlan, FixedIdx[F], FixedIdx[G], RunNew);
            for K := F + 1 to G do
              SlotCovered[K] := True;
          end;
        end;
        F := G + 1;
      end
      else
        Inc(F);
    end;
    { Build each slot's new content. }
    for S := 0 to NumSlots - 1 do
    begin
      FirstOrig := -1;
      LastOrig := -1;
      Members := Default(TIntArray);
      MemberCount := 0;
      for K := A to B do
      begin
        if not APlan.Items[K].IsMethod then
          Continue;
        if SlotOf[K - A] = S then
        begin
          if FirstOrig < 0 then
            FirstOrig := K;
          LastOrig := K;
        end;
        if Target[K - A] = S then
        begin
          ClassIdx := FindClassInfo(ClassList, AsciiUpper(APlan.Items[K].OwnerClass));
          APlan.Items[K].SortKey := PadNum(ClassList[ClassIdx].Rank, 7) + USep
            + ClassList[ClassIdx].UpperName + USep + RoutineRoleKey(APlan.Items[K]);
          SetLength(Members, MemberCount + 1);
          Members[MemberCount] := K;
          Inc(MemberCount);
        end;
      end;
      if (FirstOrig < 0) or SlotCovered[S] then
        Continue;
      SortIndicesByKey(APlan, Members);
      AddGroupIfChanged(APlan, FirstOrig, LastOrig, Members);
    end;
  end;

begin
  ClassList := Default(TClassInfoArray);
  RegisterClasses;
  ZoneStart := 0;
  ZoneNo := 0;
  LastHardReason := '';
  for I := 0 to High(APlan.Items) do
    if APlan.Items[I].IsHard then
    begin
      ProcessZone(ZoneStart, I - 1, ZoneNo, LastHardReason);
      Inc(ZoneNo);
      LastHardReason := APlan.Items[I].HardReason;
      ZoneStart := I + 1;
    end;
  ProcessZone(ZoneStart, High(APlan.Items), ZoneNo, LastHardReason);
  for CI := 0 to High(ClassList) do
    if ClassList[CI].ZoneCount > 1 then
      AddLogEntry(ALog, lkInfo, 'Implementation: ' + ClassList[CI].DisplayName + ' methods sit in '
        + UnicodeString(IntToStr(ClassList[CI].ZoneCount))
        + ' separate stretches (divided by, e.g., ' + ClassList[CI].FirstSplitReason
        + '); each stretch was gathered and sorted on its own.');
end;

procedure PlanImplementation(APlan: TImplPlan; const ABlocks: TTypeBlockArray;
  const AOptions: TSortOptions; var ALog: TProcessLogArray);
begin
  APlan.Groups := Default(TImplGroupArray);
  APlan.GroupsReordered := 0;
  APlan.RoutinesGathered := 0;
  if Length(APlan.Items) = 0 then
    Exit;
  if AOptions.SyncImpl then
    PlanSyncMode(APlan, ABlocks, AOptions, ALog)
  else
    PlanRunMode(APlan);
end;

end.
