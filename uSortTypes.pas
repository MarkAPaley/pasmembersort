{ uSortTypes.pas
  Shared type definitions used across the pasmembersort tool.
  No Delphi-specific language extensions are used anywhere in this project. }
unit uSortTypes;

{$mode objfpc}{$H+}{$J-}

interface

uses
  Classes, SysUtils;

type
  TStringArray = array of UnicodeString;
  TIntArray = array of Integer;

  { Canonical visibility ordering used when re-emitting a class/record body.
    vsImplicitDefault represents members that appear before any explicit
    visibility keyword in the source (their original semantics are left
    untouched; we never insert a visibility keyword in front of them). }
  TVisibilityKind = (
    vsImplicitDefault,
    vsStrictPrivate,
    vsPrivate,
    vsStrictProtected,
    vsProtected,
    vsPublic,
    vsPublished
  );

  TClassScopeKind = (scInstance, scClassLevel);

  TMemberKindTag = (mkField, mkProperty, mkMethod, mkOther);

  { One physical declaration inside a class/record body: a field, a
    property, or a method heading. RawText always contains the full,
    verbatim, reproducible text of the declaration -- including any
    attached leading comment, conditional-compilation wrapper, initializer
    value, and trailing same-line comment. Nothing is ever paraphrased
    or reconstructed from parts; RawText is sliced directly from the
    original source. }
  TMemberRecord = class(TObject)
  public
    CaseMismatchNote: UnicodeString;
    HasCaseMismatch: Boolean;
    IsConstructor: Boolean;
    IsDestructor: Boolean;
    IsFloatingComment: Boolean;
    KindTag: TMemberKindTag;
    OriginalIndex: Integer;
    RawText: UnicodeString;
    RegionName: UnicodeString;
    ScopeKind: TClassScopeKind;
    SortKey: UnicodeString;
    SortName: UnicodeString;
    Visibility: TVisibilityKind;
    constructor Create;
  end;

  { A free-floating (unattached) comment that could not be tied to a
    specific declaration -- see design note in uPasMemberParser.pas. }
  TFloatingComment = class(TObject)
  public
    OriginalIndex: Integer;
    RawText: UnicodeString;
    RegionName: UnicodeString;
    Visibility: TVisibilityKind;
    constructor Create;
  end;

  { Which structured-type keyword introduced a type body. Records and
    old-style objects are distinguished from classes because their
    field order is part of their memory layout (typed constants,
    binary file I/O, OS/API structures), so it is never changed unless
    the user explicitly asks for it. }
  TTypeBodyKind = (tbClass, tbRecord, tbObject, tbInterface, tbHelper);

  { One parsed class/record/object type body found in the source file. }
  TTypeBlockInfo = class(TObject)
  public
    BlockEndPos: Integer;
    BlockStartPos: Integer;
    BodyEndPos: Integer;
    BodyKind: TTypeBodyKind;
    BodyStartPos: Integer;
    FloatingComments: array of TFloatingComment;
    FooterText: UnicodeString;
    HeaderText: UnicodeString;
    IndentText: UnicodeString;
    IsPacked: Boolean;
    { Set by SortTypeBlock when sorting left every real member where it
      was and no note needs adding: the block is then copied through
      byte-for-byte instead of being re-rendered, so already-sorted
      types keep their exact formatting. }
    KeepOriginalText: Boolean;
    Members: array of TMemberRecord;
    Supported: Boolean;
    TypeName: UnicodeString;
    UnsupportedReason: UnicodeString;
    constructor Create;
    destructor Destroy; override;
  end;

  TTypeBlockArray = array of TTypeBlockInfo;

  { The implementation section is modelled as a flat, source-ordered
    list of items, with nothing but whitespace between consecutive
    items:

      ikRoutine    one routine definition (method or free routine),
                   including its attached leading comments, any
                   conditional-compilation wrapper around it, and a
                   same-line trailing comment.
      ikCode       any other top-level code (uses clause, const/var/
                   type/resourcestring sections, exports, ...), together
                   with any comments or directives mixed into it.
      ikComment    a free-standing comment (e.g. Lazarus's class-name divider
                   comment) or a purely informational directive such as
                   $NOTE; it declares nothing and changes no compiler
                   state, so routines may move past it freely.
      ikDirective  a free-standing compiler directive that is either a
                   $REGION/$ENDREGION marker or changes compiler
                   state ($R-, $DEFINE, $I file, ...). These are
                   always hard barriers. }
  TImplItemKind = (ikRoutine, ikCode, ikComment, ikDirective);

  TImplItem = class(TObject)
  public
    { Identifiers (as spelled in the source) this item makes visible to
      code that follows it (a free routine's name, a var/const/type
      name, an enumeration constant, ...). }
    DeclaredNames: TStringArray;
    EndPos: Integer;
    HardReason: UnicodeString;
    { ikRoutine only: where the routine's own code starts (its heading,
      or the conditional directive wrapping it), after any attached
      leading comments that StartPos includes. }
    HeaderPos: Integer;
    IsConstructor: Boolean;
    IsDestructor: Boolean;
    { "forward;" or "external ...;" declaration: a heading with no body. }
    IsForward: Boolean;
    { A hard barrier: nothing is ever moved across it, and it is never
      moved itself. HardReason says why, for the run summary. }
    IsHard: Boolean;
    IsOperator: Boolean;
    Kind: TImplItemKind;
    LineNumber: Integer;
    OriginalIndex: Integer;
    OwnerClass: UnicodeString;
    { Upper-cased set of every identifier this item's code mentions,
      stored as ",NAME1,NAME2," for fast whole-name lookups. }
    RefNames: UnicodeString;
    RoutineName: UnicodeString;
    SortKey: UnicodeString;
    { Inclusive character positions in the (LF-normalized) source. }
    StartPos: Integer;
    constructor Create;
    function DisplayName: UnicodeString;
    function IsMethod: Boolean;
    function References(const AUpperName: UnicodeString): Boolean;
  end;

  TImplItemArray = array of TImplItem;

  { A contiguous run of items [FirstItem..LastItem] (all routines) that
    is replaced, in the output, by the routines listed in NewOrder
    (item indices, possibly including routines gathered from elsewhere
    in the same stretch; possibly empty when every routine in the run
    was gathered away). }
  TImplGroup = record
    { Line breaks the rewriter adds just before the group's output (or,
      for a group whose routines were all gathered away, where it was):
      set only where a free-standing comment above would otherwise be
      read as the new first routine's documentation the next time the
      file is sorted. See RewriteSource. }
    ExtraBreaks: Integer;
    FirstItem: Integer;
    LastItem: Integer;
    NewOrder: TIntArray;
  end;

  TImplGroupArray = array of TImplGroup;

  { One "which leading text would this routine take?" question, asked of
    a whole unit's text: the routine's code starts at CodeStart, and the
    previous routine (or the "implementation" keyword) ends just before
    ChunkStart. }
  TAttachQuery = record
    ChunkStart: Integer;
    CodeStart: Integer;
    Owner: UnicodeString;
    RoutineName: UnicodeString;
  end;

  TAttachQueryArray = array of TAttachQuery;

  TImplPlan = class(TObject)
  public
    Groups: TImplGroupArray;
    GroupsReordered: Integer;
    Items: TImplItemArray;
    RoutinesGathered: Integer;
    SectionEnd: Integer;
    SectionFound: Boolean;
    SectionStart: Integer;
    constructor Create;
    destructor Destroy; override;
  end;

  TImplClassOrder = (icoInterface, icoAppearance);

  TSortOptions = record
    FlattenRegions: Boolean;
    OutputSuffix: UnicodeString;
    MaxThreads: Integer;
    DryRun: Boolean;
    ShowDiff: Boolean;
    { Allow alphabetizing the fields of record/object types (their
      field order is their memory layout, so this is off by default). }
    SortRecordFields: Boolean;
    { Gather each class's scattered method bodies together in the
      implementation section (MMX's Ctrl+Alt+I, pure-alphabetical). }
    SyncImpl: Boolean;
    ImplClassOrder: TImplClassOrder;
  end;

  TProcessLogKind = (lkInfo, lkWarning, lkError);

  TProcessLogEntry = record
    Kind: TProcessLogKind;
    Message: UnicodeString;
  end;

  TProcessLogArray = array of TProcessLogEntry;

function DefaultSortOptions: TSortOptions;
function VisibilityKeyword(const AVisibility: TVisibilityKind): UnicodeString;

{ Fixed ASCII-range uppercase mapping, independent of the OS collation,
  so results are identical on Windows and Linux. }
function AsciiUpper(const S: UnicodeString): UnicodeString;

{ Joins a directory and a file name with exactly one separator,
  regardless of whether ADir already ends in one (or is empty). }
function CombinePath(const ADir, AFileName: UnicodeString): UnicodeString;

procedure AddLogEntry(var ALog: TProcessLogArray; AKind: TProcessLogKind;
  const AMsg: UnicodeString);

implementation

procedure AddLogEntry(var ALog: TProcessLogArray; AKind: TProcessLogKind;
  const AMsg: UnicodeString);
var
  N: Integer = 0;
begin
  N := Length(ALog);
  SetLength(ALog, N + 1);
  ALog[N].Kind := AKind;
  ALog[N].Message := AMsg;
end;

function AsciiUpper(const S: UnicodeString): UnicodeString;
var
  I: Integer = 0;
  C: WideChar = ' ';
begin
  Result := S;
  UniqueString(Result);
  for I := 1 to Length(Result) do
  begin
    C := Result[I];
    if (C >= 'a') and (C <= 'z') then
      Result[I] := WideChar(Ord(C) - 32);
  end;
end;

function CombinePath(const ADir, AFileName: UnicodeString): UnicodeString;
begin
  if ADir = '' then
    Result := AFileName
  else
    Result := ConcatPaths([ADir, AFileName]);
end;

function DefaultSortOptions: TSortOptions;
begin
  Result := Default(TSortOptions);
  Result.FlattenRegions := False;
  Result.OutputSuffix := '_sorted';
  Result.MaxThreads := 4;
  Result.DryRun := False;
  Result.ShowDiff := False;
  Result.SortRecordFields := False;
  Result.SyncImpl := False;
  Result.ImplClassOrder := icoInterface;
end;

function VisibilityKeyword(const AVisibility: TVisibilityKind): UnicodeString;
begin
  Result := '';
  case AVisibility of
    vsImplicitDefault: Result := '';
    vsStrictPrivate: Result := 'strict private';
    vsPrivate: Result := 'private';
    vsStrictProtected: Result := 'strict protected';
    vsProtected: Result := 'protected';
    vsPublic: Result := 'public';
    vsPublished: Result := 'published';
  end;
end;

constructor TMemberRecord.Create;
begin
  inherited Create;
  SortName := '';
  RawText := '';
  KindTag := mkOther;
  ScopeKind := scInstance;
  Visibility := vsImplicitDefault;
  RegionName := '';
  IsConstructor := False;
  IsDestructor := False;
  OriginalIndex := 0;
  HasCaseMismatch := False;
  CaseMismatchNote := '';
  IsFloatingComment := False;
  SortKey := '';
end;

constructor TFloatingComment.Create;
begin
  inherited Create;
  RawText := '';
  Visibility := vsImplicitDefault;
  RegionName := '';
  OriginalIndex := 0;
end;

constructor TTypeBlockInfo.Create;
begin
  inherited Create;
  TypeName := '';
  BodyKind := tbClass;
  IsPacked := False;
  BlockStartPos := 0;
  BlockEndPos := 0;
  BodyStartPos := 0;
  BodyEndPos := 0;
  HeaderText := '';
  FooterText := '';
  Supported := True;
  UnsupportedReason := '';
  KeepOriginalText := False;
  SetLength(Members, 0);
  SetLength(FloatingComments, 0);
  IndentText := '  ';
end;

destructor TTypeBlockInfo.Destroy;
var
  I: Integer = 0;
begin
  for I := 0 to High(Members) do
    Members[I].Free;
  for I := 0 to High(FloatingComments) do
    FloatingComments[I].Free;
  inherited Destroy;
end;

constructor TImplItem.Create;
begin
  inherited Create;
  Kind := ikCode;
  StartPos := 0;
  EndPos := 0;
  HeaderPos := 0;
  OwnerClass := '';
  RoutineName := '';
  IsConstructor := False;
  IsDestructor := False;
  IsOperator := False;
  IsForward := False;
  IsHard := False;
  HardReason := '';
  DeclaredNames := Default(TStringArray);
  RefNames := ',';
  OriginalIndex := 0;
  SortKey := '';
  LineNumber := 0;
end;

function TImplItem.DisplayName: UnicodeString;
begin
  if OwnerClass <> '' then
    Result := OwnerClass + '.' + RoutineName
  else
    Result := RoutineName;
end;

function TImplItem.IsMethod: Boolean;
begin
  Result := (Kind = ikRoutine) and (OwnerClass <> '');
end;

function TImplItem.References(const AUpperName: UnicodeString): Boolean;
begin
  Result := Pos(',' + AUpperName + ',', RefNames) > 0;
end;

constructor TImplPlan.Create;
begin
  inherited Create;
  SectionFound := False;
  SectionStart := 0;
  SectionEnd := 0;
  Items := Default(TImplItemArray);
  Groups := Default(TImplGroupArray);
  GroupsReordered := 0;
  RoutinesGathered := 0;
end;

destructor TImplPlan.Destroy;
var
  I: Integer = 0;
begin
  for I := 0 to High(Items) do
    Items[I].Free;
  inherited Destroy;
end;

end.
