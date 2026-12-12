{ uPasMemberParser.pas
  Finds class/record type bodies in a unit's source and splits each one
  into an ordered list of member declarations (fields, properties,
  methods), attached comments, region groupings, and conditional-
  compilation wrappers -- ready for uMemberSorter to reorder and
  uSourceRewriter to reassemble.

  Also parses the unit's implementation section into a flat list of
  items (routines, other code, free-standing comments, free-standing
  directives) -- ready for uImplSorter to plan a safe reordering.

  Anything this parser cannot confidently and safely re-order (nested
  regions, nested conditionals, a conditional block guarding more than
  one member, variant "case" records, COM-style interface types,
  forward declarations, metaclass references) is left completely
  untouched in the output: the corresponding TTypeBlockInfo is marked
  Supported := False with a human-readable UnsupportedReason, and the
  rewriter copies that block's original text through verbatim. }
unit uPasMemberParser;

{$mode objfpc}{$H+}{$J-}

interface

uses
  Classes, SysUtils, Math, uSortTypes, uPasLexer;

{ Scans the whole file and returns every class/record/object type body
  it can find (whether ultimately supported or not), in file order. }
function FindTypeBlocks(const Source: UnicodeString): TTypeBlockArray;

{ Parses the member declarations inside an already-located, still-
  Supported type block, filling Block.Members / Block.FloatingComments.
  On any construct this version does not confidently support, it
  instead sets Block.Supported := False and Block.UnsupportedReason.
  Segments and Mask are the whole unit's (TokenizeSegments and
  BuildCodeMask of Source), built once by the caller: rebuilding the
  mask for every type made a unit with thousands of types quadratic. }
procedure ParseMembers(const Source: UnicodeString; const Segments: TSourceSegmentArray;
  const Mask: UnicodeString; Block: TTypeBlockInfo);

{ Cross-checks every "TClassName.MethodName" implementation heading
  against the interface declaration it implements, and flags the
  interface member if the implementation spells the name with
  different capitalization -- this is the one place a genuine,
  compilable case-spelling inconsistency can occur (two declarations
  in the same interface member list can never differ only by case,
  since Pascal identifiers are case-insensitive and the compiler
  would reject the duplicate). }
procedure DetectImplementationCaseMismatches(const Source: UnicodeString; var Blocks: TTypeBlockArray);

{ Parses the unit's implementation section into APlan.Items: a flat,
  source-ordered list of routines, other code, free-standing comments
  and free-standing directives, with only whitespace between them.
  Every item carries what the planner needs to decide what may safely
  move: which names it declares, which names it references, and
  whether it is a hard barrier. Returns False (APlan left with no
  items) if anything could not be confidently parsed; in that case the
  whole implementation section is left untouched. A unit with no
  implementation section returns True with APlan.SectionFound False. }
function ParseImplementationSection(const Source: UnicodeString;
  const Blocks: TTypeBlockArray; APlan: TImplPlan; out ABailoutReason: UnicodeString): Boolean;

{ Answers each query against AText (a whole unit) with the position
  where ParseImplementationSection would start that routine's item --
  i.e. how much leading comment text it would take as the routine's own.
  The rewriter uses this to check that a reordered implementation
  section reads back the same way when it is parsed again. }
function ResolveImplAttachmentsInText(const AText: UnicodeString; const Blocks: TTypeBlockArray;
  const AQueries: TAttachQueryArray): TIntArray;

implementation

{ ---------------------------------------------------------------------
  Small scanning helpers shared by every pass below. All of them work
  on the masked source (comments, directives and string literals
  blanked to spaces), so nothing inside a comment or string can ever
  be mistaken for code.
  --------------------------------------------------------------------- }

{ Advances P to the next ";" at parenthesis/bracket depth 0 and returns
  its position, or 0 if none is found before the end of the text. }
function FindSemicolonAtDepth0(const Mask: UnicodeString; P: Integer): Integer;
var
  Depth: Integer = 0;
  Len: Integer = 0;
begin
  Result := 0;
  Len := Length(Mask);
  Depth := 0;
  while P <= Len do
  begin
    case Mask[P] of
      '(', '[': Inc(Depth);
      ')', ']': Dec(Depth);
      ';':
        if Depth <= 0 then
        begin
          Result := P;
          Exit;
        end;
    end;
    Inc(P);
  end;
end;

function IsDigitChar(C: WideChar): Boolean;
begin
  Result := (C >= '0') and (C <= '9');
end;

function IsIdentStartCharPublic(C: WideChar): Boolean;
begin
  Result := ((C >= 'A') and (C <= 'Z')) or ((C >= 'a') and (C <= 'z')) or (C = '_');
end;

function IsPrecededByEquals(const MaskedSource: UnicodeString; Pos: Integer): Boolean;
var
  P: Integer = 0;
begin
  P := Pos - 1;
  while (P >= 1) and (MaskedSource[P] <= ' ') do
    Dec(P);
  Result := (P >= 1) and (MaskedSource[P] = '=');
end;

{ Words that, when found immediately after a declaration's terminating
  ";", are routine/property directives continuing the SAME declaration
  rather than starting a new one (e.g. "destructor Destroy; override;",
  "procedure WMPaint(var Msg); message WM_PAINT;", or an array
  property's "default;"). }
function IsTrailingDirectiveWord(const AWord: UnicodeString): Boolean;
const
  Words: array[0..53] of UnicodeString = (
    'virtual', 'override', 'overload', 'reintroduce', 'abstract', 'dynamic',
    'static', 'inline', 'noinline', 'assembler', 'cdecl', 'stdcall', 'register',
    'pascal', 'safecall', 'varargs', 'external', 'deprecated', 'experimental',
    'platform', 'unimplemented', 'library', 'forward', 'near', 'far', 'noreturn',
    'nostackframe', 'export', 'interrupt', 'iocheck', 'local', 'winapi',
    'vectorcall', 'mwpascal', 'hardfloat', 'softfloat', 'cppdecl', 'oldfpccall',
    'saveregisters', 'ms_abi_default', 'ms_abi_cdecl', 'sysv_abi_default',
    'sysv_abi_cdecl', 'syscall', 'final', 'message', 'dispid', 'enumerator',
    'default', 'weakexternal', 'compilerproc', 'rtlproc', 'far16', 'cblock'
  );
var
  I: Integer = 0;
begin
  Result := False;
  if AWord = '' then
    Exit;
  for I := 0 to High(Words) do
    if SameIdent(AWord, Words[I]) then
    begin
      Result := True;
      Exit;
    end;
end;

function NextNonSpaceChar(const MaskedSource: UnicodeString; Pos: Integer): WideChar;
var
  P: Integer = 0;
begin
  P := SkipSpaces(MaskedSource, Pos);
  if P <= Length(MaskedSource) then
    Result := MaskedSource[P]
  else
    Result := #0;
end;

{ True if the text starting at APos (just after a ";") is a trailing
  directive of the declaration that ";" ended. A directive word that is
  immediately followed by ":", "," or "=" is really the name of the
  next field or constant (e.g. a field called "Message" or "Default"),
  not a directive. }
function IsTrailingDirectiveAt(const Mask: UnicodeString; APos: Integer): Boolean;
var
  P: Integer = 0;
  W: UnicodeString = '';
  C: WideChar = ' ';
begin
  Result := False;
  P := SkipSpaces(Mask, APos);
  if (P > Length(Mask)) or not IsIdentStartCharPublic(Mask[P]) then
    Exit;
  W := ReadIdent(Mask, P);
  if not IsTrailingDirectiveWord(W) then
    Exit;
  C := NextNonSpaceChar(Mask, P);
  Result := (C <> ':') and (C <> ',') and (C <> '=');
end;

function NextWordAfter(const MaskedSource: UnicodeString; Pos: Integer): UnicodeString;
var
  P: Integer = 0;
begin
  P := SkipSpaces(MaskedSource, Pos);
  if (P <= Length(MaskedSource)) and IsIdentStartCharPublic(MaskedSource[P]) then
    Result := ReadIdent(MaskedSource, P)
  else
    Result := '';
end;

{ The last non-whitespace character before Pos, or #0 at file start. }
function PrevSignificantChar(const MaskedSource: UnicodeString; Pos: Integer): WideChar;
var
  P: Integer = 0;
begin
  P := Pos - 1;
  while (P >= 1) and (MaskedSource[P] <= ' ') do
    Dec(P);
  if P >= 1 then
    Result := MaskedSource[P]
  else
    Result := #0;
end;

{ The identifier ending just before Pos (skipping whitespace), or ''
  if the previous significant token is not an identifier. }
function PrevWordBefore(const MaskedSource: UnicodeString; Pos: Integer): UnicodeString;
var
  P: Integer = 0;
  EndP: Integer = 0;
begin
  Result := '';
  P := Pos - 1;
  while (P >= 1) and (MaskedSource[P] <= ' ') do
    Dec(P);
  EndP := P;
  while (P >= 1) and IsIdentChar(MaskedSource[P]) do
    Dec(P);
  if EndP > P then
    Result := Copy(MaskedSource, P + 1, EndP - P);
end;

function ResolveTrailingComment(const Source: UnicodeString;
  const Segments: TSourceSegmentArray; DeclEnd: Integer): Integer; forward;

{ Skips a generic parameter/argument list "<...>" starting at P (which
  must point at "<"), allowing only the characters that can legally
  appear in one (identifiers, separators, nested lists). Leaves P just
  after the matching ">". Returns False -- leaving P unchanged -- if
  the text is not a plausible generic list (e.g. a "<" comparison). }
function SkipGenericList(const Mask: UnicodeString; var P: Integer): Boolean;
var
  Q: Integer = 0;
  Depth: Integer = 0;
  Len: Integer = 0;
  C: WideChar = ' ';
begin
  Result := False;
  Len := Length(Mask);
  Q := P;
  Depth := 0;
  while Q <= Len do
  begin
    C := Mask[Q];
    if C = '<' then
      Inc(Depth)
    else if C = '>' then
    begin
      Dec(Depth);
      if Depth = 0 then
      begin
        P := Q + 1;
        Result := True;
        Exit;
      end;
    end
    else if not (IsIdentChar(C) or (C <= ' ') or (C = ',') or (C = ';') or (C = ':')
      or (C = '.')) then
      Exit;
    Inc(Q);
  end;
end;

{ Skips a balanced "(...)" starting at P (which must point at "(").
  Leaves P just after the matching ")". Returns False if unbalanced. }
function SkipParens(const Mask: UnicodeString; var P: Integer): Boolean;
var
  Depth: Integer = 0;
  Len: Integer = 0;
begin
  Result := False;
  Len := Length(Mask);
  Depth := 0;
  while P <= Len do
  begin
    if Mask[P] = '(' then
      Inc(Depth)
    else if Mask[P] = ')' then
    begin
      Dec(Depth);
      if Depth = 0 then
      begin
        Inc(P);
        Result := True;
        Exit;
      end;
    end;
    Inc(P);
  end;
end;

{ ---------------------------------------------------------------------
  Header scanning: locate "<Ident> = class|record|object ... end;"
  blocks, skipping forward declarations and "class of" metaclass refs.
  --------------------------------------------------------------------- }

{ Given the position just after a "class" keyword that follows "=",
  decides whether it opens a body with its own "end" (as opposed to a
  metaclass "class of", a forward "class;", or a body-less
  "class(TAncestor);"). }
function ClassKeywordOpensBody(const Mask: UnicodeString; PosAfterKw: Integer): Boolean;
var
  P: Integer = 0;
  W: UnicodeString = '';
begin
  Result := False;
  W := NextWordAfter(Mask, PosAfterKw);
  if SameIdent(W, 'of') then
    Exit;
  P := SkipSpaces(Mask, PosAfterKw);
  if SameIdent(W, 'sealed') or SameIdent(W, 'abstract') then
  begin
    ReadIdent(Mask, P);
    P := SkipSpaces(Mask, P);
    W := NextWordAfter(Mask, P);
  end;
  if SameIdent(W, 'helper') then
  begin
    Result := True;
    Exit;
  end;
  if (P <= Length(Mask)) and (Mask[P] = '(') then
  begin
    if not SkipParens(Mask, P) then
      Exit;
  end;
  Result := NextNonSpaceChar(Mask, P) <> ';';
end;

{ Finds the position of the "end" keyword that closes a type body
  starting at BodyStart. Nested bodies are depth-tracked: every
  "record" (named, anonymous, or packed) and every "object" that is not
  part of "of object" has its own "end"; "class"/"interface" only open
  a body when used as a type constructor after "=". Returns False and
  sets ABailoutReason if a variant "case" part is found at the top
  level, which this version intentionally does not support. }
function FindMatchingEnd(const MaskedSource: UnicodeString; BodyStart: Integer;
  out AEndPos: Integer; out ABailoutReason: UnicodeString): Boolean;
var
  Pos: Integer = 0;
  Len: Integer = 0;
  Depth: Integer = 1;
  Word: UnicodeString = '';
  WordStart: Integer = 0;
  PrevW: UnicodeString = '';
  P: Integer = 0;
begin
  Result := False;
  AEndPos := 0;
  ABailoutReason := '';
  Len := Length(MaskedSource);
  Pos := BodyStart;
  while Pos <= Len do
  begin
    if IsIdentStartCharPublic(MaskedSource[Pos]) then
    begin
      WordStart := Pos;
      Word := ReadIdent(MaskedSource, Pos);
      if (WordStart > 1) and (MaskedSource[WordStart - 1] = '&') then
        { An escaped identifier ("&End", "&Record") is a name, never a
          keyword. }
      else if SameIdent(Word, 'end') then
      begin
        Dec(Depth);
        if Depth = 0 then
        begin
          AEndPos := WordStart;
          Result := True;
          Exit;
        end;
      end
      else if (Depth = 1) and SameIdent(Word, 'case') then
      begin
        ABailoutReason := 'contains a variant ("case ... of") record part, which this version leaves unchanged';
        Exit;
      end
      else if SameIdent(Word, 'record') then
        Inc(Depth)
      else if SameIdent(Word, 'object') then
      begin
        PrevW := PrevWordBefore(MaskedSource, WordStart);
        if not SameIdent(PrevW, 'of') then
          Inc(Depth);
      end
      else if SameIdent(Word, 'class') then
      begin
        PrevW := PrevWordBefore(MaskedSource, WordStart);
        if IsPrecededByEquals(MaskedSource, WordStart)
          or SameIdent(PrevW, 'packed') then
        begin
          if ClassKeywordOpensBody(MaskedSource, Pos) then
            Inc(Depth);
        end;
      end
      else if SameIdent(Word, 'interface') or SameIdent(Word, 'dispinterface') then
      begin
        if IsPrecededByEquals(MaskedSource, WordStart) then
        begin
          P := SkipSpaces(MaskedSource, Pos);
          if (P <= Len) and (MaskedSource[P] = '(') then
            SkipParens(MaskedSource, P);
          if NextNonSpaceChar(MaskedSource, P) <> ';' then
            Inc(Depth);
        end;
      end;
    end
    else if IsDigitChar(MaskedSource[Pos]) then
    begin
      while (Pos <= Len) and IsIdentChar(MaskedSource[Pos]) do
        Inc(Pos);
    end
    else
      Inc(Pos);
  end;
  { Ran off the end of the file without a matching "end": treat as a
    parse failure for this block. }
  AEndPos := 0;
end;

function FindTypeBlocks(const Source: UnicodeString): TTypeBlockArray;
var
  Segments: TSourceSegmentArray;
  Mask: UnicodeString = '';
  Len: Integer = 0;
  Pos: Integer = 0;
  Count: Integer = 0;
  IdentStart: Integer = 0;
  TypeName: UnicodeString = '';
  AfterName: Integer = 0;
  AfterEquals: Integer = 0;
  Kw: UnicodeString = '';
  KwPos: Integer = 0;
  BodyKeywordEnd: Integer = 0;
  HeaderEnd: Integer = 0;
  EndPos: Integer = 0;
  BailReason: UnicodeString = '';
  Block: TTypeBlockInfo;
  SemiPos: Integer = 0;
  BodyKind: TTypeBodyKind = tbClass;
  IsPackedKw: Boolean = False;
  IsHelper: Boolean = False;
  Modifier: UnicodeString = '';
  P: Integer = 0;
  Recognized: Boolean = False;
  { Comment nesting in force at the blocks found so far: the directive
    segments before each block are applied once, in order. }
  Nested: Boolean = True;
  NextSeg: Integer = 0;
begin
  Result := Default(TTypeBlockArray);
  Segments := TokenizeSegments(Source);
  Mask := BuildCodeMask(Source, Segments);
  Len := Length(Mask);
  Pos := 1;
  Count := 0;
  while Pos <= Len do
  begin
    if IsIdentStartCharPublic(Mask[Pos]) and ((Pos = 1) or not IsIdentChar(Mask[Pos - 1])) then
    begin
      IdentStart := Pos;
      TypeName := ReadIdent(Mask, Pos);
      AfterName := Pos;
      { A generic type declaration: "TFoo<T> = class" (optionally
        preceded by the "generic" keyword, which is simply scanned past
        as an ordinary word on the previous iteration). }
      if (AfterName <= Len) and (Mask[AfterName] = '<') then
      begin
        P := AfterName;
        if SkipGenericList(Mask, P) then
          AfterName := P
        else
          Continue;
      end;
      AfterEquals := SkipSpaces(Mask, AfterName);
      if not ((AfterEquals <= Len) and (Mask[AfterEquals] = '=')) then
        Continue;
      KwPos := SkipSpaces(Mask, AfterEquals + 1);
      if (KwPos > Len) or not IsIdentStartCharPublic(Mask[KwPos]) then
        Continue;
      P := KwPos;
      Kw := ReadIdent(Mask, P);
      IsPackedKw := False;
      if SameIdent(Kw, 'packed') or SameIdent(Kw, 'bitpacked') then
      begin
        IsPackedKw := True;
        P := SkipSpaces(Mask, P);
        Kw := NextWordAfter(Mask, P);
        if Kw <> '' then
          ReadIdent(Mask, P);
      end;
      IsHelper := False;
      Recognized := True;
      if SameIdent(Kw, 'class') then
        BodyKind := tbClass
      else if SameIdent(Kw, 'record') then
        BodyKind := tbRecord
      else if SameIdent(Kw, 'object') then
        BodyKind := tbObject
      else if SameIdent(Kw, 'interface') or SameIdent(Kw, 'dispinterface') then
        BodyKind := tbInterface
      else if SameIdent(Kw, 'type') and SameIdent(NextWordAfter(Mask, P), 'helper') then
        BodyKind := tbHelper
      else
        Recognized := False;
      if not Recognized then
        Continue;
      BodyKeywordEnd := P;
      if SameIdent(NextWordAfter(Mask, BodyKeywordEnd), 'of') then
      begin
        { metaclass reference "TFooClass = class of TFoo;" -- not a body,
          continue scanning right after this word. }
        Pos := BodyKeywordEnd;
        Continue;
      end;
      if NextNonSpaceChar(Mask, BodyKeywordEnd) = ';' then
      begin
        { forward declaration -- not a body. }
        Pos := BodyKeywordEnd;
        Continue;
      end;
      { Class modifiers that belong to the header, not the body:
        "class sealed", "class abstract", "class external" (the last is
        an Objective-C/JVM import this version does not touch). }
      if BodyKind = tbClass then
      begin
        Modifier := NextWordAfter(Mask, BodyKeywordEnd);
        if SameIdent(Modifier, 'sealed') or SameIdent(Modifier, 'abstract') then
        begin
          BodyKeywordEnd := SkipSpaces(Mask, BodyKeywordEnd);
          ReadIdent(Mask, BodyKeywordEnd);
        end
        else if SameIdent(Modifier, 'external') then
        begin
          Pos := BodyKeywordEnd;
          Continue;
        end;
      end;
      { "class helper [(TParentHelper)] for TFoo", "record helper for
        TFoo", "type helper for Integer": the whole "helper ... for
        <type>" clause is part of the header. }
      if SameIdent(NextWordAfter(Mask, BodyKeywordEnd), 'helper') then
      begin
        IsHelper := True;
        BodyKeywordEnd := SkipSpaces(Mask, BodyKeywordEnd);
        ReadIdent(Mask, BodyKeywordEnd);
      end;
      { The header ends right after the keyword (and modifiers) -- not at
        the first code character after it -- so a comment on the lines
        that follow belongs to the body (attached to the first member)
        rather than being frozen into the header text. }
      HeaderEnd := BodyKeywordEnd;
      { Skip an optional ancestor/interface list "(...)" before the
        body proper begins. }
      P := SkipSpaces(Mask, BodyKeywordEnd);
      if (P <= Len) and (Mask[P] = '(') then
      begin
        if not SkipParens(Mask, P) then
        begin
          Pos := BodyKeywordEnd;
          Continue;
        end;
        HeaderEnd := P;
      end;
      if IsHelper then
      begin
        if not SameIdent(NextWordAfter(Mask, HeaderEnd), 'for') then
        begin
          Pos := BodyKeywordEnd;
          Continue;
        end;
        HeaderEnd := SkipSpaces(Mask, HeaderEnd);
        ReadIdent(Mask, HeaderEnd);
        HeaderEnd := SkipSpaces(Mask, HeaderEnd);
        { The extended type: possibly unit-qualified and/or a
          specialized generic. }
        while (HeaderEnd <= Len) and IsIdentStartCharPublic(Mask[HeaderEnd]) do
        begin
          ReadIdent(Mask, HeaderEnd);
          if (HeaderEnd <= Len) and (Mask[HeaderEnd] = '<') then
            if not SkipGenericList(Mask, HeaderEnd) then
              Break;
          if (HeaderEnd <= Len) and (Mask[HeaderEnd] = '.') then
            Inc(HeaderEnd)
          else
            Break;
        end;
        BodyKind := tbHelper;
      end;
      { A body-less declaration with an ancestor list --
        "EFoo = class(Exception);" is the classic idiom for a new
        exception type that adds no members of its own -- looks
        exactly like a real body until this point, since the ";"
        immediately following "class" is only checked for the
        no-ancestor case above ("TFoo = class;"). Without this check,
        FindMatchingEnd would be handed a starting position that has
        no body at all and no "end" to find. }
      if NextNonSpaceChar(Mask, HeaderEnd) = ';' then
      begin
        Pos := HeaderEnd;
        Continue;
      end;
      if FindMatchingEnd(Mask, HeaderEnd, EndPos, BailReason) then
      begin
        { A comment on the same line as the header stays with it. }
        HeaderEnd := ResolveTrailingComment(Source, Segments, HeaderEnd);
        while (NextSeg <= High(Segments)) and (Segments[NextSeg].StartPos < IdentStart) do
        begin
          if Segments[NextSeg].Kind = skDirective then
            ApplyNestingDirective(Copy(Source, Segments[NextSeg].StartPos,
              Segments[NextSeg].EndPos - Segments[NextSeg].StartPos + 1), Nested);
          Inc(NextSeg);
        end;
        Block := TTypeBlockInfo.Create;
        Block.NestedComments := Nested;
        Block.TypeName := TypeName;
        Block.BodyKind := BodyKind;
        Block.IsPacked := IsPackedKw;
        Block.BlockStartPos := IdentStart;
        { HeaderEnd may have been skipped forward past whitespace that
          separates the header from the first real body content;
          RenderBlockBody always appends its own line break after
          HeaderText, so keeping that whitespace here would double up
          into a spurious blank line -- trim it off. BodyStartPos (used
          for member scanning) is left pointing at HeaderEnd. }
        Block.HeaderText := TrimRight(Copy(Source, IdentStart, HeaderEnd - IdentStart));
        Block.BodyStartPos := HeaderEnd;
        Block.BodyEndPos := EndPos - 1;
        { EndPos points at the "end" keyword itself; consume the
          keyword plus its trailing ";" (and any hint directives such
          as "end deprecated;") into FooterText/BlockEndPos. }
        SemiPos := EndPos + 3;
        while (SemiPos <= Len) and (Mask[SemiPos] <> ';') do
          Inc(SemiPos);
        Block.FooterText := Copy(Source, EndPos, SemiPos - EndPos + 1);
        Block.BlockEndPos := SemiPos;
        if BodyKind = tbInterface then
        begin
          Block.Supported := False;
          Block.UnsupportedReason :=
            'COM-style interface/dispinterface types are not supported by this version';
        end
        else if BailReason <> '' then
        begin
          Block.Supported := False;
          Block.UnsupportedReason := BailReason;
        end;
        if Block.Supported then
          ParseMembers(Source, Segments, Mask, Block);
        SetLength(Result, Count + 1);
        Result[Count] := Block;
        Inc(Count);
        Pos := SemiPos + 1;
        Continue;
      end
      else
      begin
        { Could not find a matching "end" -- give up on this file
          region gracefully and keep scanning past the keyword. }
        Pos := HeaderEnd;
        Continue;
      end;
    end
    else if IsIdentChar(Mask[Pos]) then
    begin
      { Mid-identifier or a number: skip the whole run. }
      while (Pos <= Len) and IsIdentChar(Mask[Pos]) do
        Inc(Pos);
    end
    else
      Inc(Pos);
  end;
end;

{ ---------------------------------------------------------------------
  Member parsing within an already-located type body.
  --------------------------------------------------------------------- }

type
  TBoundaryKind = (bkSemicolon, bkVisibility, bkRegionOpen, bkRegionClose,
    bkIfdefOpen, bkIfdefElse, bkIfdefClose);

  TBoundary = record
    Kind: TBoundaryKind;
    StartPos: Integer;
    EndPos: Integer;
    Visibility: TVisibilityKind;
    DirectiveArg: UnicodeString;
  end;

  TBoundaryArray = array of TBoundary;

{ Pass A: walks the masked body once, collecting semicolon and
  visibility-keyword boundaries and detecting the constructs this
  version bails out on (variant records, nested types, var/const/type
  sections). An anonymous record used as a field's type (including as
  an array's element type) is skipped as a whole -- its inner ";",
  "end", "case" and visibility words belong to it, not to this type --
  so the field and its record stay one atomic declaration; each such
  span is returned in AOpaqueSpans (StartPos = the "record" keyword,
  EndPos = just after its matching "end"). }
function CollectCodeBoundaries(const Mask: UnicodeString; BodyStart, BodyEnd: Integer;
  out ABoundaries: TBoundaryArray; out AOpaqueSpans: TBoundaryArray;
  out ABailout: UnicodeString): Boolean;
var
  Pos: Integer = 0;
  Cnt: Integer = 0;
  SpanCnt: Integer = 0;
  ParenDepth: Integer = 0;
  BracketDepth: Integer = 0;
  C: WideChar = ' ';
  WordStart: Integer = 0;
  Word: UnicodeString = '';
  NextW: UnicodeString = '';
  P2: Integer = 0;
  P3: Integer = 0;
  Kw2: UnicodeString = '';
  RecDepth: Integer = 0;
  InnerStart: Integer = 0;
  InnerWord: UnicodeString = '';

  procedure Add(AKind: TBoundaryKind; AStart, AEnd: Integer; AVis: TVisibilityKind);
  begin
    SetLength(ABoundaries, Cnt + 1);
    ABoundaries[Cnt].Kind := AKind;
    ABoundaries[Cnt].StartPos := AStart;
    ABoundaries[Cnt].EndPos := AEnd;
    ABoundaries[Cnt].Visibility := AVis;
    ABoundaries[Cnt].DirectiveArg := '';
    Inc(Cnt);
  end;

begin
  Result := True;
  ABailout := '';
  ABoundaries := Default(TBoundaryArray);
  AOpaqueSpans := Default(TBoundaryArray);
  Cnt := 0;
  SpanCnt := 0;
  Pos := BodyStart;
  while Pos <= BodyEnd do
  begin
    C := Mask[Pos];
    if C = '(' then begin Inc(ParenDepth); Inc(Pos); end
    else if C = ')' then begin Dec(ParenDepth); Inc(Pos); end
    else if C = '[' then begin Inc(BracketDepth); Inc(Pos); end
    else if C = ']' then begin Dec(BracketDepth); Inc(Pos); end
    else if (C = ';') and (ParenDepth = 0) and (BracketDepth = 0) then
    begin
      if IsTrailingDirectiveAt(Mask, Pos + 1) then
        { A method/property directive (e.g. "virtual;", "override;",
          "message WM_PAINT;", an array property's "default;", or
          "deprecated 'msg';") immediately follows -- this semicolon
          does not end the declaration, it only ends this directive
          clause. Do not register a boundary here; keep scanning so
          the directive's own text (and any further chained
          directives) stay glued to the same declaration. }
      else
        Add(bkSemicolon, Pos, Pos + 1, vsImplicitDefault);
      Inc(Pos);
    end
    else if IsIdentStartCharPublic(C) and (ParenDepth = 0) and (BracketDepth = 0) then
    begin
      WordStart := Pos;
      Word := ReadIdent(Mask, Pos);
      if (WordStart > 1) and (Mask[WordStart - 1] = '&') then
        { An escaped identifier ("&Type", "&Record") is a name, never a
          keyword. }
      else if SameIdent(Word, 'strict') then
      begin
        NextW := NextWordAfter(Mask, Pos);
        if SameIdent(NextW, 'private') or SameIdent(NextW, 'protected') then
        begin
          P2 := SkipSpaces(Mask, Pos) + Length(NextW);
          if SameIdent(NextW, 'private') then
            Add(bkVisibility, WordStart, P2, vsStrictPrivate)
          else
            Add(bkVisibility, WordStart, P2, vsStrictProtected);
          Pos := P2;
        end;
      end
      else if SameIdent(Word, 'private') then
        Add(bkVisibility, WordStart, Pos, vsPrivate)
      else if SameIdent(Word, 'protected') then
        Add(bkVisibility, WordStart, Pos, vsProtected)
      else if SameIdent(Word, 'public') then
        Add(bkVisibility, WordStart, Pos, vsPublic)
      else if SameIdent(Word, 'published') then
        Add(bkVisibility, WordStart, Pos, vsPublished)
      else if SameIdent(Word, 'case') then
      begin
        ABailout := 'contains a variant ("case ... of") record part, which this version leaves unchanged';
        Result := False;
        Exit;
      end
      else if SameIdent(Word, 'record') then
      begin
        { An anonymous record field type -- "FData: record ... end;", or
          as an array's element type, "FItems: array[0..9] of record
          ... end;" (note: the "of" in front must not be mistaken for
          "of object"). Its inner semicolons, its own "end", and any
          "case"/visibility words inside it belong to the record, not
          to this type: skip to its matching "end" (nested records
          counted, as in FindMatchingEnd) so the ";" after that "end"
          closes the field as one atomic declaration. }
        RecDepth := 1;
        while (Pos <= BodyEnd) and (RecDepth > 0) do
        begin
          if IsIdentStartCharPublic(Mask[Pos]) then
          begin
            InnerStart := Pos;
            InnerWord := ReadIdent(Mask, Pos);
            if (InnerStart > 1) and (Mask[InnerStart - 1] = '&') then
              { an escaped identifier, never a keyword }
            else if SameIdent(InnerWord, 'end') then
              Dec(RecDepth)
            else if SameIdent(InnerWord, 'record') then
              Inc(RecDepth)
            else if SameIdent(InnerWord, 'object')
              and not SameIdent(PrevWordBefore(Mask, InnerStart), 'of') then
              Inc(RecDepth);
          end
          else if IsDigitChar(Mask[Pos]) then
          begin
            while (Pos <= BodyEnd) and IsIdentChar(Mask[Pos]) do
              Inc(Pos);
          end
          else
            Inc(Pos);
        end;
        if RecDepth > 0 then
        begin
          ABailout := 'contains an inline record field type whose "end" could not be found, '
            + 'which this version leaves unchanged';
          Result := False;
          Exit;
        end;
        SetLength(AOpaqueSpans, SpanCnt + 1);
        AOpaqueSpans[SpanCnt].Kind := bkSemicolon;
        AOpaqueSpans[SpanCnt].StartPos := WordStart;
        AOpaqueSpans[SpanCnt].EndPos := Pos;
        AOpaqueSpans[SpanCnt].Visibility := vsImplicitDefault;
        AOpaqueSpans[SpanCnt].DirectiveArg := '';
        Inc(SpanCnt);
      end
      else if SameIdent(Word, 'object') then
      begin
        { "procedure ... of object" is a method-pointer type, not a body.
          Any other "object" here would be an anonymous object type,
          which FPC rejects -- but if one ever appears, leave the type
          alone rather than guess. }
        if not SameIdent(PrevWordBefore(Mask, WordStart), 'of') then
        begin
          ABailout := 'contains an inline object field type, which this version leaves unchanged';
          Result := False;
          Exit;
        end;
      end
      else if SameIdent(Word, 'var') or SameIdent(Word, 'const')
        or SameIdent(Word, 'type') or SameIdent(Word, 'threadvar') then
      begin
        { A section keyword inside a type body: every declaration after
          it (until the next visibility keyword or section keyword)
          silently belongs to that section, so moving members in or out
          of it would change their meaning. }
        if not SameIdent(PrevWordBefore(Mask, WordStart), 'of') then
        begin
          ABailout := 'contains a "' + LowerCase(Word)
            + '" section inside the type, which this version leaves unchanged';
          Result := False;
          Exit;
        end;
      end
      else if SameIdent(Word, 'class') then
      begin
        NextW := NextWordAfter(Mask, Pos);
        if SameIdent(NextW, 'var') or SameIdent(NextW, 'const')
          or SameIdent(NextW, 'threadvar') then
        begin
          { "class var"/"class const" is a section keyword: every bare
            field declared after it (until the next visibility keyword
            or a plain "var"/"const") silently becomes class-level too.
            Reordering members would change which fields fall under
            that state, which can silently change a field's semantics
            -- far too risky to attempt, so this version leaves the
            whole type unchanged instead. }
          ABailout := 'contains a "class var" or "class const" section, which this version leaves unchanged';
          Result := False;
          Exit;
        end;
        { "class function/procedure/constructor/destructor/property/
          operator" are self-contained per declaration and carry no
          such risk -- skip the next word too so it is not mistaken
          for a section keyword. }
      end
      else
      begin
        P2 := SkipSpaces(Mask, Pos);
        if (P2 <= BodyEnd) and (Mask[P2] = '=') then
        begin
          Kw2 := NextWordAfter(Mask, P2 + 1);
          if SameIdent(Kw2, 'class') or SameIdent(Kw2, 'record')
            or SameIdent(Kw2, 'object') or SameIdent(Kw2, 'interface')
            or SameIdent(Kw2, 'dispinterface') or SameIdent(Kw2, 'packed')
            or SameIdent(Kw2, 'bitpacked') then
          begin
            P3 := SkipSpaces(Mask, P2 + 1) + Length(Kw2);
            if SameIdent(NextWordAfter(Mask, P3), 'of') then
              { metaclass type reference used as a field's type -- harmless }
            else if NextNonSpaceChar(Mask, P3) = ';' then
              { forward-declared type reference -- harmless }
            else
            begin
              ABailout := 'contains a nested type declaration, which this version leaves unchanged';
              Result := False;
              Exit;
            end;
          end;
        end;
      end;
    end
    else if IsDigitChar(C) then
    begin
      while (Pos <= BodyEnd) and IsIdentChar(Mask[Pos]) do
        Inc(Pos);
    end
    else
      Inc(Pos);
  end;
end;

function ExtractRegionTitle(const AArg: UnicodeString): UnicodeString;
var
  S: UnicodeString = '';
begin
  S := Trim(AArg);
  if (Length(S) >= 2) and (S[1] = '''') and (S[Length(S)] = '''') then
    Result := Copy(S, 2, Length(S) - 2)
  else
    Result := S;
end;

function FirstCodeCharPos(const Mask: UnicodeString; AFrom, ATo: Integer): Integer;
var
  P: Integer = 0;
begin
  P := AFrom;
  while (P <= ATo) and (Mask[P] <= ' ') do
    Inc(P);
  if P > ATo then
    Result := ATo
  else
    Result := P;
end;

{ True for the reserved words that can never begin a member declaration
  (the ones that can -- "class", "procedure", "function",
  "constructor", "destructor", "operator", "property" -- are handled by
  ClassifyDeclaration before this is consulted). A "field" whose name
  is one of these means the declaration boundaries were misread, e.g.
  the "end" of an inline record type showing up as a member of its
  own. Escaped identifiers ("&End") are legal names and are never
  passed here. }
function IsReservedWord(const AWord: UnicodeString): Boolean;
const
  Words: array[0..57] of UnicodeString = (
    'and', 'array', 'as', 'asm', 'begin', 'bitpacked', 'case', 'const',
    'dispinterface', 'div', 'do', 'downto', 'else', 'end', 'except', 'exports',
    'file', 'finalization', 'finally', 'for', 'goto', 'if', 'implementation',
    'in', 'inherited', 'initialization', 'interface', 'is', 'label', 'library',
    'mod', 'nil', 'not', 'object', 'of', 'or', 'packed', 'program', 'raise',
    'record', 'repeat', 'resourcestring', 'set', 'shl', 'shr', 'string',
    'then', 'threadvar', 'to', 'try', 'type', 'unit', 'until', 'uses', 'var',
    'while', 'with', 'xor'
  );
var
  I: Integer = 0;
begin
  Result := False;
  for I := 0 to High(Words) do
    if SameIdent(AWord, Words[I]) then
    begin
      Result := True;
      Exit;
    end;
end;

procedure MergeBoundariesByPos(var A: TBoundaryArray; const B: TBoundaryArray);
var
  Merged: TBoundaryArray;
  I: Integer = 0;
  J: Integer = 0;
  K: Integer = 0;
begin
  Merged := Default(TBoundaryArray);
  SetLength(Merged, Length(A) + Length(B));
  I := 0;
  J := 0;
  K := 0;
  while (I < Length(A)) and (J < Length(B)) do
  begin
    if A[I].StartPos <= B[J].StartPos then
    begin
      Merged[K] := A[I];
      Inc(I);
    end
    else
    begin
      Merged[K] := B[J];
      Inc(J);
    end;
    Inc(K);
  end;
  while I < Length(A) do
  begin
    Merged[K] := A[I];
    Inc(I);
    Inc(K);
  end;
  while J < Length(B) do
  begin
    Merged[K] := B[J];
    Inc(J);
    Inc(K);
  end;
  A := Merged;
end;

function ParseDirectiveName(const Source: UnicodeString; const Seg: TSourceSegment;
  out AArg: UnicodeString): UnicodeString;
var
  Inner: UnicodeString = '';
  P: Integer = 0;
  NameStart: Integer = 0;
begin
  { Seg spans a full directive from its opening brace to its closing
    brace, inclusive. }
  Inner := Copy(Source, Seg.StartPos + 2, Seg.EndPos - Seg.StartPos - 2);
  P := 1;
  NameStart := 1;
  while (P <= Length(Inner)) and IsIdentChar(Inner[P]) do
    Inc(P);
  Result := Copy(Inner, NameStart, P - NameStart);
  while (P <= Length(Inner)) and (Inner[P] <= ' ') do
    Inc(P);
  AArg := Trim(Copy(Inner, P, Length(Inner) - P + 1));
end;

{ Pass A continued: pulls the structural REGION/ENDREGION/IFDEF-family
  directives out of Segments within the body range. }
function CollectDirectiveBoundaries(const Source: UnicodeString;
  const Segments: TSourceSegmentArray; BodyStart, BodyEnd: Integer;
  out ABoundaries: TBoundaryArray): Boolean;
var
  I: Integer = 0;
  Cnt: Integer = 0;
  Name: UnicodeString = '';
  Arg: UnicodeString = '';
begin
  Result := True;
  ABoundaries := Default(TBoundaryArray);
  Cnt := 0;
  for I := FirstSegmentAtOrAfter(Segments, BodyStart) to High(Segments) do
  begin
    if Segments[I].StartPos > BodyEnd then
      Break;
    if Segments[I].Kind <> skDirective then
      Continue;
    if Segments[I].EndPos > BodyEnd then
      Continue;
    Name := ParseDirectiveName(Source, Segments[I], Arg);
    SetLength(ABoundaries, Cnt + 1);
    ABoundaries[Cnt].StartPos := Segments[I].StartPos;
    ABoundaries[Cnt].EndPos := Segments[I].EndPos + 1;
    ABoundaries[Cnt].Visibility := vsImplicitDefault;
    ABoundaries[Cnt].DirectiveArg := Arg;
    if SameIdent(Name, 'REGION') then
      ABoundaries[Cnt].Kind := bkRegionOpen
    else if SameIdent(Name, 'ENDREGION') then
      ABoundaries[Cnt].Kind := bkRegionClose
    else if SameIdent(Name, 'IFDEF') or SameIdent(Name, 'IFNDEF')
      or SameIdent(Name, 'IF') or SameIdent(Name, 'IFOPT') then
      ABoundaries[Cnt].Kind := bkIfdefOpen
    else if SameIdent(Name, 'ELSE') or SameIdent(Name, 'ELSEIF') then
      ABoundaries[Cnt].Kind := bkIfdefElse
    else if SameIdent(Name, 'ENDIF') or SameIdent(Name, 'IFEND') then
      ABoundaries[Cnt].Kind := bkIfdefClose
    else
    begin
      { A benign directive (e.g. $WARN, $HINTS) we don't treat as
        structural: drop it from the boundary list so it is handled
        purely as attachable text, same as a comment. }
      SetLength(ABoundaries, Cnt);
      Continue;
    end;
    Inc(Cnt);
  end;
end;

{ Reads a member name at P, which may be written as an escaped
  identifier ("&Type", "&End" -- a reserved word used as a name). P is
  left just after the name. AEscaped reports whether the "&" was
  there. Returns '' if no identifier starts at P. }
function ReadMemberName(const Mask: UnicodeString; var P: Integer;
  out AEscaped: Boolean): UnicodeString;
begin
  AEscaped := False;
  Result := '';
  if (P < Length(Mask)) and (Mask[P] = '&') and IsIdentStartCharPublic(Mask[P + 1]) then
  begin
    AEscaped := True;
    Inc(P);
  end;
  if (P <= Length(Mask)) and IsIdentStartCharPublic(Mask[P]) then
    Result := ReadIdent(Mask, P);
end;

{ Reads the "name" of an operator declaration starting at Pos (which
  must already be past "operator" and any separating whitespace).
  Some operators are spelled with an identifier ("Explicit", "Implicit",
  "In", "Is", etc.) and are read exactly like any other identifier; but
  most are spelled with one or more symbol characters that are not
  identifier characters at all ("+", "-", "*", "/", "=", "<>", "<=",
  ">=", ":=", "**"), so ReadIdent alone would return an empty string
  for them. This reads either form, stopping at the parameter list's
  opening "(" or at whitespace, whichever comes first. }
function ReadOperatorName(const Mask: UnicodeString; var Pos: Integer): UnicodeString;
var
  Start: Integer = 0;
  Len: Integer = 0;
begin
  Len := Length(Mask);
  if (Pos <= Len) and IsIdentStartCharPublic(Mask[Pos]) then
  begin
    Result := ReadIdent(Mask, Pos);
    Exit;
  end;
  Start := Pos;
  while (Pos <= Len) and (Mask[Pos] > ' ') and (Mask[Pos] <> '(') do
    Inc(Pos);
  Result := Copy(Mask, Start, Pos - Start);
end;

{ Classifies one declaration's text (Name, Kind, Scope, ctor/dtor).
  AName is returned empty when the declaration cannot be classified
  with confidence -- the caller must then leave the whole type alone
  rather than move text it does not understand. }
procedure ClassifyDeclaration(const Mask: UnicodeString; DeclCodeStart, DeclEnd: Integer;
  out AName: UnicodeString; out AKind: TMemberKindTag; out AScope: TClassScopeKind;
  out AIsCtor, AIsDtor: Boolean);
var
  P: Integer = 0;
  Q: Integer = 0;
  Word1: UnicodeString = '';
  Escaped: Boolean = False;
begin
  AName := '';
  AKind := mkField;
  AScope := scInstance;
  AIsCtor := False;
  AIsDtor := False;
  P := SkipSpaces(Mask, DeclCodeStart);
  Word1 := ReadMemberName(Mask, P, Escaped);
  if Escaped then
  begin
    { "&Type: Integer;" -- an escaped name can only be a field. }
    if (Word1 <> '') and (DeclEnd >= DeclCodeStart) then
      AName := Word1
    else
      AKind := mkOther;
    Exit;
  end;
  { A generic method: "generic [class] function Foo<T>(...)". Only a
    prefix when another word follows -- "Generic: Integer;" is a field
    that happens to be called Generic. }
  if SameIdent(Word1, 'generic') then
  begin
    Q := SkipSpaces(Mask, P);
    if (Q <= Length(Mask)) and IsIdentStartCharPublic(Mask[Q]) then
    begin
      P := Q;
      Word1 := ReadIdent(Mask, P);
    end;
  end;
  if SameIdent(Word1, 'class') then
  begin
    AScope := scClassLevel;
    P := SkipSpaces(Mask, P);
    Word1 := ReadIdent(Mask, P);
  end;
  if SameIdent(Word1, 'procedure') or SameIdent(Word1, 'function')
    or SameIdent(Word1, 'constructor') or SameIdent(Word1, 'destructor')
    or SameIdent(Word1, 'operator') then
  begin
    AKind := mkMethod;
    AIsCtor := SameIdent(Word1, 'constructor');
    AIsDtor := SameIdent(Word1, 'destructor');
    P := SkipSpaces(Mask, P);
    if SameIdent(Word1, 'operator') then
      AName := ReadOperatorName(Mask, P)
    else
      AName := ReadMemberName(Mask, P, Escaped);
  end
  else if SameIdent(Word1, 'property') then
  begin
    AKind := mkProperty;
    P := SkipSpaces(Mask, P);
    AName := ReadMemberName(Mask, P, Escaped);
  end
  else if (Word1 <> '') and (DeclEnd >= DeclCodeStart) and not IsReservedWord(Word1) then
  begin
    AKind := mkField;
    AName := Word1;
  end
  else
    AKind := mkOther;
end;

{ Splits off any leading attached comment(s) from [AChunkStart, ACodeStart)
  and returns the position the declaration's RawText should really start
  at. Everything before that attach point which contains real comment
  text is returned (verbatim, in original order) in AFloatingText. }
function ResolveLeadingAttachment(const Source: UnicodeString;
  const Segments: TSourceSegmentArray; AChunkStart, ACodeStart: Integer;
  out AFloatingText: UnicodeString): Integer;
var
  I: Integer = 0;
  AttachStart: Integer = 0;
  Gap: Integer = 0;
begin
  AFloatingText := '';
  AttachStart := ACodeStart;
  { Walk comment/directive segments inside the chunk from last to first,
    extending AttachStart backwards while there is no blank line
    between the segment and whatever currently starts the attachment.
    Segments are in order, so the walk starts at the last one before
    ACodeStart and ends at the first one before AChunkStart. }
  for I := LastSegmentBefore(Segments, ACodeStart) downto 0 do
  begin
    if Segments[I].StartPos < AChunkStart then
      Break;
    if (Segments[I].Kind <> skLineComment) and (Segments[I].Kind <> skBlockComment)
      and (Segments[I].Kind <> skDirective) then
      Continue;
    if Segments[I].EndPos >= ACodeStart then
      Continue;
    if Segments[I].EndPos >= AttachStart then
      Continue;
    Gap := CountLineBreaksBetween(Source, Segments[I].EndPos + 1, AttachStart);
    if (Gap <= 1) and (Trim(Copy(Source, Segments[I].EndPos + 1,
      AttachStart - Segments[I].EndPos - 1)) = '') then
      AttachStart := Segments[I].StartPos
    else
      Break;
  end;
  if AttachStart > AChunkStart then
    AFloatingText := Trim(Copy(Source, AChunkStart, AttachStart - AChunkStart));
  Result := AttachStart;
end;

{ Extends DeclEnd (position right after the terminating ";") forward to
  swallow a same-line trailing comment, if one immediately follows on
  the same source line. }
function ResolveTrailingComment(const Source: UnicodeString;
  const Segments: TSourceSegmentArray; DeclEnd: Integer): Integer;
var
  I: Integer = 0;
  P: Integer = 0;
begin
  Result := DeclEnd;
  P := DeclEnd;
  while (P <= Length(Source)) and ((Source[P] = ' ') or (Source[P] = #9)) do
    Inc(P);
  I := SegmentStartingAt(Segments, P);
  if (I >= 0) and ((Segments[I].Kind = skLineComment) or (Segments[I].Kind = skBlockComment)) then
    Result := Segments[I].EndPos + 1;
end;

type
  { What a compiler directive does, as far as moving code across it is
    concerned. }
  TDirectiveClass = (
    dcRegion,       { REGION / ENDREGION: an organisational boundary }
    dcConditional,  { IF/IFDEF/IFNDEF/IFOPT/ELSE/ELSEIF/ENDIF/IFEND }
    dcHarmless,     { messages ($NOTE, $HINT, ...), resource files,
                      compile-time string includes: no state change }
    dcPush,
    dcPop,
    dcState         { anything else: changes how following code compiles }
  );

function ClassifyDirective(const AName, AArg: UnicodeString): TDirectiveClass;
var
  N: UnicodeString = '';
begin
  N := AsciiUpper(AName);
  if (N = 'REGION') or (N = 'ENDREGION') then
    Result := dcRegion
  else if (N = 'IF') or (N = 'IFDEF') or (N = 'IFNDEF') or (N = 'IFOPT') or (N = 'ELSE')
    or (N = 'ELSEIF') or (N = 'ENDIF') or (N = 'IFEND') then
    Result := dcConditional
  else if (N = 'NOTE') or (N = 'HINT') or (N = 'WARNING') or (N = 'MESSAGE') or (N = 'INFO')
    or (N = 'FATAL') or (N = 'ERROR') or (N = 'STOP') then
    Result := dcHarmless
  else if ((N = 'R') or (N = 'RESOURCE')) and (AArg <> '') and (AArg[1] <> '+')
    and (AArg[1] <> '-') then
    Result := dcHarmless
  else if ((N = 'I') or (N = 'INCLUDE')) and (AArg <> '') and (AArg[1] = '%') then
    Result := dcHarmless
  else if N = 'PUSH' then
    Result := dcPush
  else if N = 'POP' then
    Result := dcPop
  else
    Result := dcState;
end;

type
  { How a conditional block found in the middle of a declaration
    relates to that declaration's terminating ";". }
  TMidDeclClass = (
    mdcEndsInside,  { every non-empty branch ends the declaration: "inline;" }
    mdcContinues,   { no branch contains ";": the ";" comes after $ENDIF }
    mdcFail         { anything else }
  );

{ True if ANote already appears in the block -- in a member's own text
  or in a free-standing comment -- e.g. because the input is itself the
  output of an earlier run. }
function BlockAlreadyHasNote(Block: TTypeBlockInfo; const ANote: UnicodeString): Boolean;
var
  K: Integer = 0;
begin
  Result := True;
  for K := 0 to High(Block.Members) do
    if System.Pos(ANote, Block.Members[K].RawText) > 0 then
      Exit;
  for K := 0 to High(Block.FloatingComments) do
    if System.Pos(ANote, Block.FloatingComments[K].RawText) > 0 then
      Exit;
  Result := False;
end;

procedure ParseMembers(const Source: UnicodeString; const Segments: TSourceSegmentArray;
  const Mask: UnicodeString; Block: TTypeBlockInfo);
var
  CodeB: TBoundaryArray;
  DirB: TBoundaryArray;
  All: TBoundaryArray;
  OpaqueSpans: TBoundaryArray;
  Bailout: UnicodeString = '';
  CurVisibility: TVisibilityKind = vsImplicitDefault;
  CurRegionName: UnicodeString = '';
  RegionOpen: Boolean = False;
  I: Integer = 0;
  ChunkStart: Integer = 0;
  MemberCount: Integer = 0;
  FloatCount: Integer = 0;
  OrigIdx: Integer = 0;
  J: Integer = 0;
  ElseIdx: Integer = 0;
  CloseIdx: Integer = 0;
  Branch1Count: Integer = 0;
  Branch2Count: Integer = 0;
  FloatText: UnicodeString = '';
  AttachStart: Integer = 0;
  DeclCodeStart: Integer = 0;
  RawEnd: Integer = 0;
  SemiInBranch: Integer = 0;
  DirName: UnicodeString = '';
  DirArg: UnicodeString = '';
  { Code text of the first declaration EmitDeclaration could not
    classify; non-empty means the type must be left unchanged. }
  DeclFailure: UnicodeString = '';

  function MakeFloating(AText: UnicodeString; AVis: TVisibilityKind; ARegion: UnicodeString): Boolean;
  var
    FC: TFloatingComment;
  begin
    Result := Trim(AText) <> '';
    if not Result then
      Exit;
    FC := TFloatingComment.Create;
    FC.RawText := Trim(AText);
    FC.Visibility := AVis;
    FC.RegionName := ARegion;
    FC.OriginalIndex := OrigIdx;
    Inc(OrigIdx);
    SetLength(Block.FloatingComments, FloatCount + 1);
    Block.FloatingComments[FloatCount] := FC;
    Inc(FloatCount);
  end;

  procedure EmitDeclaration(ARawStart, ARawEndExclusive: Integer; ADeclCodeStart, ADeclSemiPos: Integer);
  var
    Rec: TMemberRecord;
    Name: UnicodeString = '';
    Kind: TMemberKindTag;
    Scope: TClassScopeKind;
    IsCtor: Boolean = False;
    IsDtor: Boolean = False;
  begin
    Kind := mkOther;
    Scope := scInstance;
    ClassifyDeclaration(Mask, ADeclCodeStart, ADeclSemiPos, Name, Kind, Scope, IsCtor, IsDtor);
    if Name = '' then
    begin
      { A declaration that could not be classified with confidence
        (e.g. a stray "end;" because an inline type was not
        recognized, or an attribute) must not be moved: as a
        free-floating chunk it would be lifted above the fields and
        could leave the type uncompilable. Leave the whole type
        exactly as written instead, and say which text was the
        problem. }
      if DeclFailure = '' then
        DeclFailure := Trim(Copy(Mask, ADeclCodeStart, ADeclSemiPos - ADeclCodeStart + 1));
      Exit;
    end;
    Rec := TMemberRecord.Create;
    Rec.SortName := Name;
    Rec.RawText := Copy(Source, ARawStart, ARawEndExclusive - ARawStart);
    Rec.KindTag := Kind;
    Rec.ScopeKind := Scope;
    Rec.Visibility := CurVisibility;
    Rec.RegionName := CurRegionName;
    Rec.IsConstructor := IsCtor;
    Rec.IsDestructor := IsDtor;
    Rec.OriginalIndex := OrigIdx;
    Inc(OrigIdx);
    SetLength(Block.Members, MemberCount + 1);
    Block.Members[MemberCount] := Rec;
    Inc(MemberCount);
  end;

  function ClassifyMidDeclConditional(AOpenIdx, AElseIdx, ACloseIdx: Integer;
    out ASemiPos: Integer): TMidDeclClass;
  var
    BFrom: array[0..1] of Integer;
    BTo: array[0..1] of Integer;
    B: Integer = 0;
    K: Integer = 0;
    Semis: Integer = 0;
    LastSemi: Integer = 0;
    LastCode: Integer = 0;
    AnyEnds: Boolean = False;
    AnyContinues: Boolean = False;
  begin
    ASemiPos := 0;
    Result := mdcFail;
    BFrom[0] := All[AOpenIdx].EndPos;
    if AElseIdx >= 0 then
    begin
      BTo[0] := All[AElseIdx].StartPos;
      BFrom[1] := All[AElseIdx].EndPos;
      BTo[1] := All[ACloseIdx].StartPos;
    end
    else
    begin
      BTo[0] := All[ACloseIdx].StartPos;
      BFrom[1] := 0;
      BTo[1] := 0;
    end;
    for B := 0 to 1 do
    begin
      if BTo[B] <= BFrom[B] then
        Continue;
      Semis := 0;
      LastSemi := 0;
      LastCode := 0;
      for K := BFrom[B] to BTo[B] - 1 do
      begin
        if Mask[K] = ';' then
        begin
          Inc(Semis);
          LastSemi := K;
        end;
        if Mask[K] > ' ' then
          LastCode := K;
      end;
      if LastCode = 0 then
        Continue; { empty branch }
      if Semis = 0 then
        AnyContinues := True
      else if (Semis = 1) and (LastSemi = LastCode) then
      begin
        AnyEnds := True;
        if ASemiPos = 0 then
          ASemiPos := LastSemi;
      end
      else
        Exit;
    end;
    if AnyEnds and AnyContinues then
      Exit;
    if AnyEnds then
      Result := mdcEndsInside
    else
      Result := mdcContinues;
  end;

  { True if the first code in a branch is a directive clause of the
    previous declaration ("inline;", "deprecated;"), not a member. }
  function BranchStartsWithDirectiveClause(AFrom: Integer): Boolean;
  begin
    Result := IsTrailingDirectiveAt(Mask, AFrom);
  end;

  function CountSemicolonsInRange(AFrom, ATo: Integer): Integer;
  var
    K: Integer = 0;
  begin
    Result := 0;
    for K := 0 to High(All) do
      if (All[K].Kind = bkSemicolon) and (All[K].StartPos >= AFrom) and (All[K].StartPos < ATo) then
        Inc(Result);
  end;

  function FindMatchingIfdefClose(AOpenIdx: Integer; out AElseIdx, ACloseIdx: Integer): Boolean;
  var
    K: Integer = 0;
  begin
    AElseIdx := -1;
    ACloseIdx := -1;
    Result := False;
    for K := AOpenIdx + 1 to High(All) do
    begin
      if All[K].Kind = bkIfdefClose then
      begin
        ACloseIdx := K;
        Result := True;
        Exit;
      end
      else if (All[K].Kind = bkIfdefElse) and (AElseIdx < 0) then
        AElseIdx := K;
    end;
  end;

  { True (and the block marked unsupported) if the region marker at
    All[I] sits in the MIDDLE of a declaration -- code of the
    declaration already precedes it in the current chunk. Treating the
    marker as a boundary there would turn half a declaration into a
    free-floating chunk and move it away from the rest. }
  function RegionMarkerInsideDeclaration: Boolean;
  begin
    Result := Trim(Copy(Mask, ChunkStart, All[I].StartPos - ChunkStart)) <> '';
    if Result then
    begin
      Block.Supported := False;
      Block.UnsupportedReason := 'contains a {$REGION}/{$ENDREGION} marker in the middle of a '
        + 'declaration, which this version leaves unchanged';
    end;
  end;

begin
  { A directive that changes compiler state ($PUSH/$POP, $WARNINGS,
    $R-, $DEFINE, ...) applies to every member after it; reordering
    members across it would change which members it applies to. }
  for I := FirstSegmentAtOrAfter(Segments, Block.BodyStartPos) to High(Segments) do
  begin
    if Segments[I].StartPos < Block.BodyStartPos then
      Continue;
    if Segments[I].EndPos > Block.BodyEndPos then
      Break;
    if Segments[I].Kind <> skDirective then
      Continue;
    DirName := ParseDirectiveName(Source, Segments[I], DirArg);
    if ClassifyDirective(DirName, DirArg) in [dcState, dcPush, dcPop] then
    begin
      Block.Supported := False;
      Block.UnsupportedReason := 'contains the ' + Copy(Source, Segments[I].StartPos,
        Min(Segments[I].EndPos - Segments[I].StartPos + 1, 40))
        + ' directive, which changes how the members after it compile, so it is left unchanged';
      Exit;
    end;
  end;
  if not CollectCodeBoundaries(Mask, Block.BodyStartPos, Block.BodyEndPos, CodeB, OpaqueSpans,
    Bailout) then
  begin
    Block.Supported := False;
    Block.UnsupportedReason := Bailout;
    Exit;
  end;
  CollectDirectiveBoundaries(Source, Segments, Block.BodyStartPos, Block.BodyEndPos, DirB);
  { A region marker or conditional inside an inline record field type
    would be taken for a boundary between members of THIS type and
    split the field apart. Leave such a type alone. }
  for I := 0 to High(OpaqueSpans) do
    for J := 0 to High(DirB) do
      if (DirB[J].StartPos > OpaqueSpans[I].StartPos) and (DirB[J].StartPos < OpaqueSpans[I].EndPos) then
      begin
        Block.Supported := False;
        Block.UnsupportedReason := 'contains a {$REGION} or conditional-compilation directive inside '
          + 'an inline record field type, which this version leaves unchanged';
        Exit;
      end;
  All := CodeB;
  MergeBoundariesByPos(All, DirB);

  ChunkStart := Block.BodyStartPos;
  I := 0;
  while I <= High(All) do
  begin
    case All[I].Kind of
      bkSemicolon:
        begin
          DeclCodeStart := FirstCodeCharPos(Mask, ChunkStart, All[I].StartPos);
          AttachStart := ResolveLeadingAttachment(Source, Segments, ChunkStart, DeclCodeStart, FloatText);
          if FloatText <> '' then
            MakeFloating(FloatText, CurVisibility, CurRegionName);
          RawEnd := ResolveTrailingComment(Source, Segments, All[I].EndPos);
          EmitDeclaration(AttachStart, RawEnd, DeclCodeStart, All[I].StartPos);
          ChunkStart := RawEnd;
          Inc(I);
        end;
      bkVisibility:
        begin
          MakeFloating(Copy(Source, ChunkStart, All[I].StartPos - ChunkStart), CurVisibility, CurRegionName);
          CurVisibility := All[I].Visibility;
          ChunkStart := All[I].EndPos;
          Inc(I);
        end;
      bkRegionOpen:
        begin
          if RegionOpen then
          begin
            Block.Supported := False;
            Block.UnsupportedReason := 'contains nested {$REGION} blocks, which this version leaves unchanged';
            Exit;
          end;
          if RegionMarkerInsideDeclaration then
            Exit;
          MakeFloating(Copy(Source, ChunkStart, All[I].StartPos - ChunkStart), CurVisibility, CurRegionName);
          RegionOpen := True;
          CurRegionName := ExtractRegionTitle(All[I].DirectiveArg);
          ChunkStart := All[I].EndPos;
          Inc(I);
        end;
      bkRegionClose:
        begin
          if not RegionOpen then
          begin
            Block.Supported := False;
            Block.UnsupportedReason := 'contains an unbalanced {$ENDREGION} directive, which this version leaves unchanged';
            Exit;
          end;
          if RegionMarkerInsideDeclaration then
            Exit;
          MakeFloating(Copy(Source, ChunkStart, All[I].StartPos - ChunkStart), CurVisibility, CurRegionName);
          RegionOpen := False;
          CurRegionName := '';
          ChunkStart := All[I].EndPos;
          Inc(I);
        end;
      bkIfdefOpen:
        begin
          if not FindMatchingIfdefClose(I, ElseIdx, CloseIdx) then
          begin
            Block.Supported := False;
            Block.UnsupportedReason := 'contains an unbalanced conditional-compilation directive, which this version leaves unchanged';
            Exit;
          end;
          for J := I + 1 to High(All) do
            if (All[J].Kind = bkIfdefOpen) and (J < CloseIdx) then
            begin
              Block.Supported := False;
              Block.UnsupportedReason := 'contains nested conditional-compilation directives, which this version leaves unchanged';
              Exit;
            end;
          { A conditional in the MIDDLE of a declaration -- code of the
            declaration already precedes it in this chunk, e.g.
            "function Foo: Integer; $IFDEF USE_INLINE inline; $ENDIF" or
            "procedure Bar $IFDEF X (A: Integer) $ENDIF;" -- is part of
            that one declaration, not a member of its own. }
          if Trim(Copy(Mask, ChunkStart, All[I].StartPos - ChunkStart)) <> '' then
          begin
            case ClassifyMidDeclConditional(I, ElseIdx, CloseIdx, SemiInBranch) of
              mdcEndsInside:
                begin
                  DeclCodeStart := FirstCodeCharPos(Mask, ChunkStart, All[I].StartPos);
                  AttachStart := ResolveLeadingAttachment(Source, Segments, ChunkStart, DeclCodeStart, FloatText);
                  if FloatText <> '' then
                    MakeFloating(FloatText, CurVisibility, CurRegionName);
                  RawEnd := ResolveTrailingComment(Source, Segments, All[CloseIdx].EndPos);
                  EmitDeclaration(AttachStart, RawEnd, DeclCodeStart, SemiInBranch);
                  ChunkStart := RawEnd;
                  I := CloseIdx + 1;
                  Continue;
                end;
              mdcContinues:
                begin
                  { The declaration's own ";" comes after the conditional:
                    just step past the conditional and let that ";" end
                    the declaration as usual (ChunkStart unchanged). }
                  I := CloseIdx + 1;
                  Continue;
                end;
            else
              Block.Supported := False;
              Block.UnsupportedReason := 'contains a conditional-compilation block inside a declaration '
                + 'that this version cannot safely keep together, so it is left unchanged';
              Exit;
            end;
          end;
          if BranchStartsWithDirectiveClause(All[I].EndPos)
            or ((ElseIdx >= 0) and BranchStartsWithDirectiveClause(All[ElseIdx].EndPos)) then
          begin
            Block.Supported := False;
            Block.UnsupportedReason := 'contains a conditionally compiled directive clause that is '
              + 'separated from its declaration, which this version leaves unchanged';
            Exit;
          end;
          if ElseIdx >= 0 then
          begin
            Branch1Count := CountSemicolonsInRange(All[I].EndPos, All[ElseIdx].StartPos);
            Branch2Count := CountSemicolonsInRange(All[ElseIdx].EndPos, All[CloseIdx].StartPos);
          end
          else
          begin
            Branch1Count := CountSemicolonsInRange(All[I].EndPos, All[CloseIdx].StartPos);
            Branch2Count := 0;
          end;
          if (Branch1Count > 1) or (Branch2Count > 1) then
          begin
            Block.Supported := False;
            Block.UnsupportedReason :=
              'a conditional-compilation block guards more than one member, which this version leaves unchanged';
            Exit;
          end;
          if Branch1Count + Branch2Count = 0 then
          begin
            MakeFloating(Copy(Source, ChunkStart, All[CloseIdx].EndPos - ChunkStart),
              CurVisibility, CurRegionName);
            ChunkStart := All[CloseIdx].EndPos;
            I := CloseIdx + 1;
            Continue;
          end;
          AttachStart := ResolveLeadingAttachment(Source, Segments, ChunkStart, All[I].StartPos, FloatText);
          if FloatText <> '' then
            MakeFloating(FloatText, CurVisibility, CurRegionName);
          if AttachStart > All[I].StartPos then
            AttachStart := All[I].StartPos;
          RawEnd := ResolveTrailingComment(Source, Segments, All[CloseIdx].EndPos);
          for J := 0 to High(All) do
            if (All[J].Kind = bkSemicolon) and (All[J].StartPos > All[I].EndPos)
              and (All[J].StartPos < All[CloseIdx].StartPos) then
            begin
              EmitDeclaration(AttachStart, RawEnd, FirstCodeCharPos(Mask, All[I].EndPos, All[J].StartPos), All[J].StartPos);
              Break;
            end;
          ChunkStart := RawEnd;
          I := CloseIdx + 1;
          Continue;
        end;
      bkIfdefElse, bkIfdefClose:
        begin
          Block.Supported := False;
          Block.UnsupportedReason := 'contains an unbalanced conditional-compilation directive, which this version leaves unchanged';
          Exit;
        end;
    end;
  end;
  if DeclFailure <> '' then
  begin
    { Collapse the offending text onto one short line for the summary. }
    DeclFailure := UnicodeStringReplace(DeclFailure, #10, ' ', [rfReplaceAll]);
    while System.Pos('  ', DeclFailure) > 0 do
      DeclFailure := UnicodeStringReplace(DeclFailure, '  ', ' ', [rfReplaceAll]);
    if Length(DeclFailure) > 50 then
      DeclFailure := Copy(DeclFailure, 1, 47) + '...';
    Block.Supported := False;
    Block.UnsupportedReason := 'contains a declaration this version cannot classify with '
      + 'confidence ("' + DeclFailure + '"), so it is left unchanged';
    Exit;
  end;
  { Pascal lets the last declaration before "end" omit its ";" (common
    in one-line records: "record X: Integer; Y: Integer end"). Such a
    declaration cannot be moved -- it would need a ";" the tool never
    adds -- so leave the type as written. }
  if Trim(Copy(Mask, ChunkStart, Block.BodyEndPos - ChunkStart + 1)) <> '' then
  begin
    Block.Supported := False;
    Block.UnsupportedReason := 'its last declaration has no terminating ";", so it is left unchanged';
    Exit;
  end;
  MakeFloating(Copy(Source, ChunkStart, Block.BodyEndPos - ChunkStart + 1), CurVisibility, CurRegionName);
  if RegionOpen then
  begin
    Block.Supported := False;
    Block.UnsupportedReason := 'contains an unbalanced {$REGION} directive, which this version leaves unchanged';
  end;
end;

{ True if the identifier ending just before APos (spaces, and comments
  -- blanked in Mask -- skipped) is a routine-heading keyword, i.e.
  "TFoo.Bar" at APos is the name in a routine heading rather than, say,
  a constructor call "TFoo.Create" in some routine's body. }
function PrecededByRoutineKeyword(const Mask: UnicodeString; APos: Integer): Boolean;
var
  P: Integer = 0;
  E: Integer = 0;
  W: UnicodeString = '';
begin
  Result := False;
  P := APos - 1;
  while (P >= 1) and (Mask[P] <= ' ') do
    Dec(P);
  E := P;
  while (P >= 1) and IsIdentChar(Mask[P]) do
    Dec(P);
  if E <= P then
    Exit;
  W := AsciiUpper(Copy(Mask, P + 1, E - P));
  Result := (W = 'PROCEDURE') or (W = 'FUNCTION') or (W = 'CONSTRUCTOR')
    or (W = 'DESTRUCTOR') or (W = 'OPERATOR');
end;

procedure DetectImplementationCaseMismatches(const Source: UnicodeString; var Blocks: TTypeBlockArray);
var
  Segments: TSourceSegmentArray;
  Mask: UnicodeString = '';
  Pos: Integer = 0;
  WordStart: Integer = 0;
  Len: Integer = 0;
  Word1: UnicodeString = '';
  Word2: UnicodeString = '';
  P2: Integer = 0;
  BI: Integer = 0;
  MI: Integer = 0;
  Note: UnicodeString = '';
  Matched: Boolean = False;
  NameIdx: TNameIndex;
  NI: Integer = 0;
  Key: UnicodeString = '';
begin
  Segments := TokenizeSegments(Source);
  Mask := BuildCodeMask(Source, Segments);
  Len := Length(Mask);
  Pos := 1;
  { Type names are identifiers (ASCII), so an upper-cased key finds
    exactly the blocks SameIdent would; equal names are visited in
    block order, as the original linear search did. }
  NameIdx := TNameIndex.Create;
  try
    for BI := 0 to High(Blocks) do
      NameIdx.Add(AsciiUpper(Blocks[BI].TypeName), BI);
    NameIdx.Build;
    while Pos <= Len do
    begin
      if IsIdentStartCharPublic(Mask[Pos]) then
      begin
        WordStart := Pos;
        Word1 := ReadIdent(Mask, Pos);
        if (Pos <= Len) and (Mask[Pos] = '.') and PrecededByRoutineKeyword(Mask, WordStart) then
        begin
          P2 := Pos + 1;
          if (P2 <= Len) and IsIdentStartCharPublic(Mask[P2]) then
          begin
            Word2 := ReadIdent(Mask, P2);
            Matched := False;
            Key := AsciiUpper(Word1);
            NI := NameIdx.FindFirst(Key);
            while (NI >= 0) and (NI < NameIdx.Count) and (NameIdx.KeyAt(NI) = Key) do
            begin
              BI := NameIdx.ValueAt(NI);
              Inc(NI);
              for MI := 0 to High(Blocks[BI].Members) do
              begin
                if Blocks[BI].Members[MI].IsFloatingComment then
                  Continue;
                if not SameIdent(Blocks[BI].Members[MI].SortName, Word2) then
                  Continue;
                if (Blocks[BI].Members[MI].SortName <> Word2)
                  and (Copy(Trim(Blocks[BI].Members[MI].RawText), 1, Length('// [PasMemberSort]'))
                    <> '// [PasMemberSort]') then
                begin
                  Note := '// [PasMemberSort] Note: the implementation spells this '''
                    + Word2 + ''' -- declared here as ''' + Blocks[BI].Members[MI].SortName + '''.';
                  if BlockAlreadyHasNote(Blocks[BI], Note) then
                    { already there from an earlier run }
                  else if Blocks[BI].Members[MI].HasCaseMismatch then
                  begin
                    if System.Pos(Note, Blocks[BI].Members[MI].CaseMismatchNote) = 0 then
                      Blocks[BI].Members[MI].CaseMismatchNote :=
                        Blocks[BI].Members[MI].CaseMismatchNote + ' ' + Note;
                  end
                  else
                  begin
                    Blocks[BI].Members[MI].HasCaseMismatch := True;
                    Blocks[BI].Members[MI].CaseMismatchNote := Note;
                  end;
                end;
                Matched := True;
                Break;
              end;
              if Matched then
                Break;
            end;
            Pos := P2;
            Continue;
          end;
        end;
      end
      else if IsIdentChar(Mask[Pos]) then
      begin
        while (Pos <= Len) and IsIdentChar(Mask[Pos]) do
          Inc(Pos);
      end
      else
        Inc(Pos);
    end;
  finally
    NameIdx.Free;
  end;
end;

{ =====================================================================
  Implementation-section parsing.
  ===================================================================== }

type
  TRoutineHeadInfo = record
    EndPos: Integer;        { position just after the whole routine }
    Owner: UnicodeString;   { '' for a free routine; may be dotted }
    Name: UnicodeString;
    IsCtor: Boolean;
    IsDtor: Boolean;
    IsOperator: Boolean;
    IsForward: Boolean;
  end;

  TBranchClass = (bcEmpty, bcRoutine, bcCode, bcFail);

type
  { Everything the implementation-section passes need about the file,
    computed once. }
  TImplContext = record
    Source: UnicodeString;
    Mask: UnicodeString;
    Segments: TSourceSegmentArray;
    { Indices into Segments of every directive segment, in order. }
    DirSegIdx: TIntArray;
    Blocks: TTypeBlockArray;
    { Positions of every line break in Source (see BuildLineIndex);
      only built where line numbers are needed. }
    LineBreaks: TIntArray;
  end;

{ Returns the index of the type block starting exactly at APos, or -1.
  FindTypeBlocks returns blocks in file order with strictly increasing
  start positions, so this is a binary search: it is asked at almost
  every position of the implementation section. }
function BlockStartingAt(const Blocks: TTypeBlockArray; APos: Integer): Integer;
var
  Lo: Integer = 0;
  Hi: Integer = 0;
  Mid: Integer = 0;
begin
  Result := -1;
  Lo := 0;
  Hi := Length(Blocks);
  while Lo < Hi do
  begin
    Mid := (Lo + Hi) div 2;
    if Blocks[Mid].BlockStartPos < APos then
      Lo := Mid + 1
    else
      Hi := Mid;
  end;
  if (Lo < Length(Blocks)) and (Blocks[Lo].BlockStartPos = APos) then
    Result := Lo;
end;

{ Builds Ctx.DirSegIdx: the indices of every directive segment. }
procedure BuildDirectiveIndex(var Ctx: TImplContext);
var
  K: Integer = 0;
  N: Integer = 0;
begin
  Ctx.DirSegIdx := Default(TIntArray);
  N := 0;
  for K := 0 to High(Ctx.Segments) do
    if Ctx.Segments[K].Kind = skDirective then
      Inc(N);
  SetLength(Ctx.DirSegIdx, N);
  N := 0;
  for K := 0 to High(Ctx.Segments) do
    if Ctx.Segments[K].Kind = skDirective then
    begin
      Ctx.DirSegIdx[N] := K;
      Inc(N);
    end;
end;

{ Positions of every line break in Ctx.Source, in order, so a line
  number is a binary search rather than a count from the top of the
  file (which, once per item, was quadratic). }
procedure BuildLineIndex(var Ctx: TImplContext);
var
  I: Integer = 0;
  N: Integer = 0;
begin
  Ctx.LineBreaks := Default(TIntArray);
  N := 0;
  for I := 1 to Length(Ctx.Source) do
    if Ctx.Source[I] = #10 then
      Inc(N);
  SetLength(Ctx.LineBreaks, N);
  N := 0;
  for I := 1 to Length(Ctx.Source) do
    if Ctx.Source[I] = #10 then
    begin
      Ctx.LineBreaks[N] := I;
      Inc(N);
    end;
end;

{ Collects the upper-cased set of every identifier in Mask[AFrom..ATo]
  as ",A,B,C," (numbers, including hex and exponent forms, are skipped
  so their letters are never mistaken for identifiers). }
function CollectReferencedNames(const Mask: UnicodeString; AFrom, ATo: Integer): UnicodeString;
var
  List: TStringList;
  P: Integer = 0;
  W: UnicodeString = '';
  SB: TUnicodeStringBuilder;
  I: Integer = 0;
begin
  List := TStringList.Create;
  SB := TUnicodeStringBuilder.Create;
  try
    List.Sorted := True;
    List.Duplicates := dupIgnore;
    List.CaseSensitive := True;
    P := AFrom;
    while P <= ATo do
    begin
      if IsIdentStartCharPublic(Mask[P]) then
      begin
        W := ReadIdent(Mask, P);
        List.Add(string(AsciiUpper(W)));
      end
      else if IsDigitChar(Mask[P]) or (Mask[P] = '$') or (Mask[P] = '#') or (Mask[P] = '%')
        or (Mask[P] = '&') then
      begin
        Inc(P);
        while (P <= ATo) and IsIdentChar(Mask[P]) do
          Inc(P);
      end
      else
        Inc(P);
    end;
    SB.Append(',');
    for I := 0 to List.Count - 1 do
    begin
      SB.Append(UnicodeString(List[I]));
      SB.Append(',');
    end;
    Result := UnicodeString(SB.ToString);
  finally
    SB.Free;
    List.Free;
  end;
end;

{ A comment's text without its delimiters (curly braces, "(* *)" or
  "//"), trimmed. }
function CommentInnerText(const Source: UnicodeString; const Seg: TSourceSegment): UnicodeString;
var
  S: UnicodeString = '';
begin
  S := Copy(Source, Seg.StartPos, Seg.EndPos - Seg.StartPos + 1);
  if Copy(S, 1, 2) = '//' then
    Delete(S, 1, 2)
  else if Copy(S, 1, 2) = '(*' then
  begin
    Delete(S, 1, 2);
    if Copy(S, Length(S) - 1, 2) = '*)' then
      SetLength(S, Length(S) - 2);
  end
  else if Copy(S, 1, 1) = '{' then
  begin
    Delete(S, 1, 1);
    if (S <> '') and (S[Length(S)] = '}') then
      SetLength(S, Length(S) - 1);
  end;
  Result := Trim(S);
end;

{ True if any comment of the group Segments[AFirst..ALast] mentions,
  as a whole word, ARoutineName or -- for prefixed names such as
  "Ins_ELSE" -- the part after its last underscore ("ELSE"). }
function CommentGroupMentionsName(const Ctx: TImplContext; AFirst, ALast: Integer;
  const ARoutineName: UnicodeString): Boolean;
var
  K: Integer = 0;
  P: Integer = 0;
  T: UnicodeString = '';
  W: UnicodeString = '';
  Tail: UnicodeString = '';
begin
  Result := False;
  if ARoutineName = '' then
    Exit;
  Tail := '';
  P := Length(ARoutineName);
  while (P >= 1) and (ARoutineName[P] <> '_') do
    Dec(P);
  if (P >= 1) and (Length(ARoutineName) - P >= 2) then
    Tail := Copy(ARoutineName, P + 1, Length(ARoutineName) - P);
  for K := AFirst to ALast do
  begin
    if not (Ctx.Segments[K].Kind in [skLineComment, skBlockComment]) then
      Continue;
    T := CommentInnerText(Ctx.Source, Ctx.Segments[K]);
    P := 1;
    while P <= Length(T) do
    begin
      if IsIdentStartCharPublic(T[P]) and ((P = 1) or not IsIdentChar(T[P - 1])) then
      begin
        W := ReadIdent(T, P);
        if SameIdent(W, ARoutineName) or ((Tail <> '') and SameIdent(W, Tail)) then
        begin
          Result := True;
          Exit;
        end;
      end
      else
        Inc(P);
    end;
  end;
end;

function DirectiveDisplay(const Ctx: TImplContext; ASegIdx: Integer): UnicodeString;
var
  S: UnicodeString = '';
begin
  S := Copy(Ctx.Source, Ctx.Segments[ASegIdx].StartPos,
    Ctx.Segments[ASegIdx].EndPos - Ctx.Segments[ASegIdx].StartPos + 1);
  if Length(S) > 40 then
    S := Copy(S, 1, 37) + '...}';
  Result := S;
end;

{ Locates the [start, end] span of the implementation section (the
  text strictly between the "implementation" keyword and whichever of
  "initialization"/"finalization"/the unit's final "end." comes first).
  Returns False (with an empty span) if there is no implementation
  section at all, which is not an error -- there's simply nothing to
  reorder. }
function FindImplementationSectionRange(const Mask: UnicodeString;
  out AStart, AEnd: Integer): Boolean;
var
  ImplPos: Integer = 0;
  InitPos: Integer = 0;
  FinalPos: Integer = 0;
  Len: Integer = 0;
  P: Integer = 0;
  WordStart: Integer = 0;
  LastEndDot: Integer = 0;
begin
  Result := False;
  AStart := 0;
  AEnd := 0;
  Len := Length(Mask);
  ImplPos := FindWordPos(Mask, 'implementation', 1);
  if ImplPos = 0 then
    Exit;
  AStart := ImplPos + Length('implementation');
  InitPos := FindWordPos(Mask, 'initialization', AStart);
  FinalPos := FindWordPos(Mask, 'finalization', AStart);
  if (InitPos > 0) and ((FinalPos = 0) or (InitPos < FinalPos)) then
    AEnd := InitPos - 1
  else if FinalPos > 0 then
    AEnd := FinalPos - 1
  else
  begin
    { No initialization/finalization section: fall back to the unit's
      final top-level "end." }
    LastEndDot := 0;
    P := AStart;
    while P <= Len do
    begin
      if IsIdentStartCharPublic(Mask[P]) then
      begin
        WordStart := P;
        if SameIdent(ReadIdent(Mask, P), 'end') then
        begin
          if (SkipSpaces(Mask, P) <= Len) and (Mask[SkipSpaces(Mask, P)] = '.') then
            LastEndDot := WordStart;
        end;
      end
      else
        Inc(P);
    end;
    if LastEndDot > 0 then
      AEnd := LastEndDot - 1
    else
      AEnd := Len;
  end;
  Result := True;
end;

{ Finds the matching "$ELSE" (optional, first one at the same nesting
  level) and "$ENDIF" for the conditional opened at ADirs[AOpenIdx],
  honouring nesting. }
function FindMatchingIfdefNested(const ADirs: TBoundaryArray; AOpenIdx: Integer;
  out AElseIdx, ACloseIdx: Integer): Boolean;
var
  K: Integer = 0;
  Depth: Integer = 0;
begin
  AElseIdx := -1;
  ACloseIdx := -1;
  Result := False;
  Depth := 0;
  for K := AOpenIdx + 1 to High(ADirs) do
  begin
    case ADirs[K].Kind of
      bkIfdefOpen:
        Inc(Depth);
      bkIfdefElse:
        if (Depth = 0) and (AElseIdx < 0) then
          AElseIdx := K;
      bkIfdefClose:
        begin
          if Depth = 0 then
          begin
            ACloseIdx := K;
            Result := True;
            Exit;
          end;
          Dec(Depth);
        end;
    else
    end;
  end;
end;

{ Index of the first boundary whose StartPos is >= APos (Length(A) if
  none); A must be in source order. }
function FirstBoundaryAtOrAfter(const A: TBoundaryArray; APos: Integer): Integer;
var
  Lo: Integer = 0;
  Hi: Integer = 0;
  Mid: Integer = 0;
begin
  Lo := 0;
  Hi := Length(A);
  while Lo < Hi do
  begin
    Mid := (Lo + Hi) div 2;
    if A[Mid].StartPos < APos then
      Lo := Mid + 1
    else
      Hi := Mid;
  end;
  Result := Lo;
end;

{ Index into Ctx.DirSegIdx of the first directive starting at or after
  APos (Length(Ctx.DirSegIdx) if none). The span checks below run once
  per item; starting them here instead of at the first directive of the
  file keeps a unit with many directives from going quadratic. }
function FirstDirectiveAtOrAfter(const Ctx: TImplContext; APos: Integer): Integer;
var
  Lo: Integer = 0;
  Hi: Integer = 0;
  Mid: Integer = 0;
begin
  Lo := 0;
  Hi := Length(Ctx.DirSegIdx);
  while Lo < Hi do
  begin
    Mid := (Lo + Hi) div 2;
    if Ctx.Segments[Ctx.DirSegIdx[Mid]].StartPos < APos then
      Lo := Mid + 1
    else
      Hi := Mid;
  end;
  Result := Lo;
end;

{ Conditional-compilation nesting depth at APos, counting only the
  directives in [AFrom, APos). }
function ConditionalDepthAt(const Ctx: TImplContext; AFrom, APos: Integer): Integer;
var
  K: Integer = 0;
  SI: Integer = 0;
  Name: UnicodeString = '';
  Arg: UnicodeString = '';
  N: UnicodeString = '';
begin
  Result := 0;
  for K := FirstDirectiveAtOrAfter(Ctx, AFrom) to High(Ctx.DirSegIdx) do
  begin
    SI := Ctx.DirSegIdx[K];
    if Ctx.Segments[SI].StartPos >= APos then
      Break;
    Name := ParseDirectiveName(Ctx.Source, Ctx.Segments[SI], Arg);
    N := AsciiUpper(Name);
    if (N = 'IF') or (N = 'IFDEF') or (N = 'IFNDEF') or (N = 'IFOPT') then
      Inc(Result)
    else if ((N = 'ENDIF') or (N = 'IFEND')) and (Result > 0) then
      Dec(Result);
  end;
end;

{ True if the first line of S that contains any letter has capitals
  only ("MANAGING THE STACK", "=== HELPERS ==="): the style of a
  section heading, as opposed to a routine's documentation, which is
  written in ordinary mixed case ("DUP[] : Duplicate top element",
  "Function : Norm"). }
function FirstWordedLineIsCapitals(const S: UnicodeString): Boolean;
var
  I: Integer = 0;
  HasUpper: Boolean = False;
  HasLower: Boolean = False;
  C: WideChar = ' ';
begin
  HasUpper := False;
  HasLower := False;
  for I := 1 to Length(S) do
  begin
    C := S[I];
    if C = #10 then
    begin
      if HasUpper or HasLower then
        Break;
      Continue;
    end;
    if (C >= 'a') and (C <= 'z') then
      HasLower := True
    else if (C >= 'A') and (C <= 'Z') then
      HasUpper := True;
  end;
  Result := HasUpper and not HasLower;
end;

{ True if S contains a letter or digit (as opposed to pure decoration
  such as a row of "-" or "*"). }
function HasAlphaNum(const S: UnicodeString): Boolean;
var
  I: Integer = 0;
begin
  Result := False;
  for I := 1 to Length(S) do
    if IsIdentChar(S[I]) and (S[I] <> '_') then
    begin
      Result := True;
      Exit;
    end;
end;

function IsRoutineHeaderKeyword(const AWord: UnicodeString): Boolean;
begin
  Result := SameIdent(AWord, 'procedure') or SameIdent(AWord, 'function')
    or SameIdent(AWord, 'constructor') or SameIdent(AWord, 'destructor')
    or SameIdent(AWord, 'operator');
end;

{ Returns True and sets AHeaderPos to Pos if a routine header (with an
  optional leading "class") begins at Pos. A "procedure"/"function"
  keyword that follows "=", ":", "(", "," or "[" is a procedural TYPE
  ("TCallback = procedure(...)", "var F: function: Integer"), not a
  routine definition, and is rejected. }
function IsAtRoutineHeaderStart(const Mask: UnicodeString; Pos: Integer;
  out AHeaderPos: Integer): Boolean;
var
  P: Integer = 0;
  Word: UnicodeString = '';
  PrevC: WideChar = ' ';
begin
  Result := False;
  AHeaderPos := Pos;
  P := Pos;
  if (P > Length(Mask)) or not IsIdentStartCharPublic(Mask[P]) then
    Exit;
  if (P > 1) and IsIdentChar(Mask[P - 1]) then
    Exit;
  PrevC := PrevSignificantChar(Mask, P);
  if (PrevC = '=') or (PrevC = ':') or (PrevC = '(') or (PrevC = ',') or (PrevC = '[') then
    Exit;
  if SameIdent(PrevWordBefore(Mask, P), 'of') then
    Exit;
  Word := ReadIdent(Mask, P);
  if SameIdent(Word, 'class') then
  begin
    P := SkipSpaces(Mask, P);
    Word := ReadIdent(Mask, P);
  end;
  Result := IsRoutineHeaderKeyword(Word);
end;

{ Upper-cased names of every free routine declared unconditionally in
  the interface section; such routines are visible throughout the
  implementation no matter where their bodies sit. (A declaration
  inside an $IFDEF may not exist in every build, so it does not
  count.) }
function CollectInterfaceRoutineNames(const Ctx: TImplContext; AImplStart: Integer): TStringList;
var
  IntfPos: Integer = 0;
  P: Integer = 0;
  Hdr: Integer = 0;
  BI: Integer = 0;
  W: UnicodeString = '';
begin
  Result := TStringList.Create;
  Result.Sorted := True;
  Result.Duplicates := dupIgnore;
  Result.CaseSensitive := True;
  IntfPos := FindWordPos(Ctx.Mask, 'interface', 1);
  if (IntfPos = 0) or (IntfPos >= AImplStart) then
    Exit;
  P := IntfPos + Length('interface');
  while P < AImplStart do
  begin
    BI := BlockStartingAt(Ctx.Blocks, P);
    if BI >= 0 then
    begin
      P := Ctx.Blocks[BI].BlockEndPos + 1;
      Continue;
    end;
    if IsIdentStartCharPublic(Ctx.Mask[P]) then
    begin
      if IsAtRoutineHeaderStart(Ctx.Mask, P, Hdr) then
      begin
        W := ReadIdent(Ctx.Mask, P);
        if SameIdent(W, 'class') then
        begin
          P := SkipSpaces(Ctx.Mask, P);
          ReadIdent(Ctx.Mask, P);
        end;
        P := SkipSpaces(Ctx.Mask, P);
        if (P < AImplStart) and IsIdentStartCharPublic(Ctx.Mask[P]) then
        begin
          if ConditionalDepthAt(Ctx, IntfPos, Hdr) = 0 then
            Result.Add(string(AsciiUpper(ReadIdent(Ctx.Mask, P))))
          else
            ReadIdent(Ctx.Mask, P);
        end;
        Continue;
      end;
      ReadIdent(Ctx.Mask, P);
    end
    else if IsIdentChar(Ctx.Mask[P]) then
    begin
      while (P < AImplStart) and IsIdentChar(Ctx.Mask[P]) do
        Inc(P);
    end
    else
      Inc(P);
  end;
end;

{ True if S is exactly one type name -- "TForm1", "TOuter.TInner",
  "TList<T>" -- and nothing else. }
function IsSingleTypeName(const S: UnicodeString): Boolean;
var
  P: Integer = 1;
  Len: Integer = 0;
begin
  Result := False;
  Len := Length(S);
  P := 1;
  while True do
  begin
    if (P > Len) or not IsIdentStartCharPublic(S[P]) then
      Exit;
    while (P <= Len) and IsIdentChar(S[P]) do
      Inc(P);
    if (P <= Len) and (S[P] = '<') then
      if not SkipGenericList(S, P) then
        Exit;
    if (P <= Len) and (S[P] = '.') then
      Inc(P)
    else
      Break;
  end;
  Result := P > Len;
end;

{ True if comment segment K is a class-name divider in Lazarus's style:
  its text is just a type name ("TForm1", "TOuter.TInner", "TList<T>")
  naming the routine's own class AOwner or a type declared in this
  unit. A single word that names no type ("TODO") is not one. }
function IsClassNameDividerSegment(const Ctx: TImplContext; K: Integer;
  const AOwner: UnicodeString): Boolean;
var
  T: UnicodeString = '';
  N: UnicodeString = '';
  LastPart: UnicodeString = '';
  P: Integer = 0;
  I: Integer = 0;
begin
  Result := False;
  if not (Ctx.Segments[K].Kind in [skLineComment, skBlockComment]) then
    Exit;
  T := CommentInnerText(Ctx.Source, Ctx.Segments[K]);
  if not IsSingleTypeName(T) then
    Exit;
  N := T;
  P := Pos('<', N);
  if P > 0 then
    N := Copy(N, 1, P - 1);
  LastPart := N;
  P := Length(LastPart);
  while (P >= 1) and (LastPart[P] <> '.') do
    Dec(P);
  if P >= 1 then
    LastPart := Copy(LastPart, P + 1, Length(LastPart) - P);
  if (AOwner <> '') and (SameIdent(T, AOwner) or SameIdent(N, AOwner)
    or SameIdent(LastPart, AOwner)) then
  begin
    Result := True;
    Exit;
  end;
  for I := 0 to High(Ctx.Blocks) do
    if SameIdent(Ctx.Blocks[I].TypeName, N)
      or SameIdent(Ctx.Blocks[I].TypeName, LastPart) then
    begin
      Result := True;
      Exit;
    end;
end;

{ True if the comment group Segments[AFirst..ALast] is a divider or a
  heading rather than the documentation of the routine ARoutineName
  below it:
    * Lazarus's class-name divider -- a brace comment holding just
      "TClassName" (one bare type name, optionally boxed in decoration
      lines);
    * pure decoration with no words at all ("//------");
    * a section heading: its first worded line is in capitals
      ("MANAGING THE FLOW OF CONTROL") and it does not mention the
      routine -- a capitalised doc line names its routine
      ("ELSE[] : ELSE" above Ins_ELSE).
  These label or separate a stretch of code, not the routine that
  happens to sit below them, so they stay where they are. }
function IsDividerCommentGroup(const Ctx: TImplContext; AFirst, ALast: Integer;
  const ARoutineName: UnicodeString): Boolean;
var
  K: Integer = 0;
  Named: Integer = 0;
  T: UnicodeString = '';
begin
  Result := False;
  Named := 0;
  for K := AFirst to ALast do
  begin
    if not (Ctx.Segments[K].Kind in [skLineComment, skBlockComment]) then
      Continue;
    T := CommentInnerText(Ctx.Source, Ctx.Segments[K]);
    if not HasAlphaNum(T) then
      Continue;
    Inc(Named);
    if (Named = 1) and FirstWordedLineIsCapitals(T) then
    begin
      Result := not CommentGroupMentionsName(Ctx, AFirst, ALast, ARoutineName);
      Exit;
    end;
    if (Named > 1) or not IsSingleTypeName(T) then
      Exit;
  end;
  Result := True;
end;

{ The 1-based line number of APos in Ctx.Source: 1 + the number of line
  breaks before APos (APos clamped to the end of the text). }
function LineOfPosIndexed(const Ctx: TImplContext; APos: Integer): Integer;
var
  Lo: Integer = 0;
  Hi: Integer = 0;
  Mid: Integer = 0;
begin
  if APos > Length(Ctx.Source) then
    APos := Length(Ctx.Source);
  { Count line breaks at positions <= APos - 1. }
  Lo := 0;
  Hi := Length(Ctx.LineBreaks);
  while Lo < Hi do
  begin
    Mid := (Lo + Hi) div 2;
    if Ctx.LineBreaks[Mid] <= APos - 1 then
      Lo := Mid + 1
    else
      Hi := Mid;
  end;
  Result := Lo + 1;
end;

{ Why the conditional opened at ADirs[AOpenIdx] has no $ENDIF before
  ASecEnd, the end of the implementation section. Usually it has one
  further on: an initialization or finalization part (or the unit's final
  "end.") starts inside one branch, as in
    $IFDEF GTK2 ... finalization ... $ELSE ... $ENDIF
  so the section ends inside the block. Only if no $ENDIF follows anywhere
  is it really missing. }
function OpenConditionalReason(const Ctx: TImplContext; const ADirs: TBoundaryArray;
  AOpenIdx, ASecEnd: Integer): UnicodeString;
var
  AllB: TBoundaryArray;
  K: Integer = 0;
  OpenIdx: Integer = -1;
  ElseIdx: Integer = 0;
  CloseIdx: Integer = 0;
  P: Integer = 0;
  EndWord: UnicodeString = '';
  OpenLine: UnicodeString = '';
begin
  OpenLine := UnicodeString(IntToStr(LineOfPosIndexed(Ctx, ADirs[AOpenIdx].StartPos)));
  AllB := Default(TBoundaryArray);
  CollectDirectiveBoundaries(Ctx.Source, Ctx.Segments, ADirs[AOpenIdx].StartPos,
    Length(Ctx.Source), AllB);
  for K := 0 to High(AllB) do
    if AllB[K].StartPos = ADirs[AOpenIdx].StartPos then
    begin
      OpenIdx := K;
      Break;
    end;
  if (OpenIdx < 0) or not FindMatchingIfdefNested(AllB, OpenIdx, ElseIdx, CloseIdx) then
  begin
    Result := 'an {$IF...} directive near line ' + OpenLine + ' has no matching {$ENDIF}';
    Exit;
  end;
  { The word the section ends at: initialization, finalization or end. }
  P := SkipSpaces(Ctx.Mask, ASecEnd + 1);
  if (P <= Length(Ctx.Mask)) and IsIdentStartCharPublic(Ctx.Mask[P]) then
    EndWord := LowerCase(ReadIdent(Ctx.Mask, P));
  if (EndWord = 'initialization') or (EndWord = 'finalization') then
    EndWord := 'its "' + EndWord + '" part starts'
  else
    EndWord := 'the unit ends';
  Result := 'the conditional block from line ' + OpenLine + ' to line '
    + UnicodeString(IntToStr(LineOfPosIndexed(Ctx, AllB[CloseIdx].StartPos)))
    + ' runs past the end of the implementation section (' + EndWord + ' inside it)';
end;

{ Consumes one full routine definition (header, optional trailing
  directives, and either "forward;"/"external ...;" or a full local-
  declarations-and-body block) starting at Pos, which must already
  point at the routine-header keyword (or a leading "class"). Nested
  routines defined in the local-declarations area are consumed
  recursively as part of the outer routine and never surfaced
  separately. Returns False if anything unexpected is encountered, so
  the caller can safely bail out rather than guess. }
function ParseRoutineUnit(const Mask: UnicodeString; Pos: Integer;
  out AInfo: TRoutineHeadInfo): Boolean;
var
  P: Integer = 0;
  Q: Integer = 0;
  Len: Integer = 0;
  Word1: UnicodeString = '';
  Part: UnicodeString = '';
  Parts: TStringArray;
  PartCount: Integer = 0;
  I: Integer = 0;
  Nested: TRoutineHeadInfo;
  Depth: Integer = 0;
  W: UnicodeString = '';
  HeaderKwStart: Integer = 0;

  procedure AddPart(const S: UnicodeString);
  begin
    SetLength(Parts, PartCount + 1);
    Parts[PartCount] := S;
    Inc(PartCount);
  end;

  { True if the text at APos (just after a ";") is another directive
    clause of this same routine heading: "overload;", "inline;",
    "message WM_PAINT;", "public name 'x';", "alias: 'x';", ... A
    directive word followed by ":", "," or "=" is really the start of
    other code (e.g. a constant called "Default"), not a directive. }
  function IsChainedDirectiveAt(APos: Integer): Boolean;
  var
    R: Integer = 0;
    DW: UnicodeString = '';
    DC: WideChar = ' ';
  begin
    Result := False;
    R := SkipSpaces(Mask, APos);
    if (R > Len) or not IsIdentStartCharPublic(Mask[R]) then
      Exit;
    DW := ReadIdent(Mask, R);
    DC := NextNonSpaceChar(Mask, R);
    if SameIdent(DW, 'public') then
      Result := (DC = ';') or SameIdent(NextWordAfter(Mask, R), 'name')
    else if SameIdent(DW, 'alias') then
      Result := DC = ':'
    else
      Result := IsTrailingDirectiveWord(DW) and (DC <> ':') and (DC <> ',') and (DC <> '=');
  end;

begin
  Result := False;
  AInfo := Default(TRoutineHeadInfo);
  Nested := Default(TRoutineHeadInfo);
  Parts := Default(TStringArray);
  PartCount := 0;
  Len := Length(Mask);
  P := Pos;
  Word1 := ReadIdent(Mask, P);
  if SameIdent(Word1, 'class') then
  begin
    P := SkipSpaces(Mask, P);
    Word1 := ReadIdent(Mask, P);
  end;
  if not IsRoutineHeaderKeyword(Word1) then
    Exit;
  AInfo.IsCtor := SameIdent(Word1, 'constructor');
  AInfo.IsDtor := SameIdent(Word1, 'destructor');
  AInfo.IsOperator := SameIdent(Word1, 'operator');
  P := SkipSpaces(Mask, P);
  { The (possibly qualified) name: "Name", "TOwner.Name",
    "TOuter.TInner.Name", "TOwner<T>.Name", or for operators a symbol
    such as "+", ":=", "TOwner.+". }
  while True do
  begin
    if P > Len then
      Exit;
    if AInfo.IsOperator and not IsIdentStartCharPublic(Mask[P]) then
    begin
      Part := ReadOperatorName(Mask, P);
      if Part = '' then
        Exit;
      AddPart(Part);
      Break;
    end;
    { An escaped name part: "TFoo.&Begin". }
    if (Mask[P] = '&') and (P < Len) and IsIdentStartCharPublic(Mask[P + 1]) then
      Inc(P);
    if not IsIdentStartCharPublic(Mask[P]) then
      Exit;
    AddPart(ReadIdent(Mask, P));
    if (P <= Len) and (Mask[P] = '<') then
    begin
      if not SkipGenericList(Mask, P) then
        Exit;
      if (P > Len) or (Mask[P] <> '.') then
        Exit;
    end;
    if (P <= Len) and (Mask[P] = '.') then
    begin
      Inc(P);
      Continue;
    end;
    Break;
  end;
  if PartCount = 0 then
    Exit;
  AInfo.Name := Parts[PartCount - 1];
  AInfo.Owner := '';
  for I := 0 to PartCount - 2 do
  begin
    if I > 0 then
      AInfo.Owner := AInfo.Owner + '.';
    AInfo.Owner := AInfo.Owner + Parts[I];
  end;
  { Skip an optional parameter list, tracking paren depth so a ")"
    inside a default-value expression doesn't end it early. }
  P := SkipSpaces(Mask, P);
  if (P <= Len) and (Mask[P] = '(') then
  begin
    if not SkipParens(Mask, P) then
      Exit;
  end;
  P := SkipSpaces(Mask, P);
  { A free operator may name its result: "operator + (A, B: T) R: T;". }
  if AInfo.IsOperator and (P <= Len) and IsIdentStartCharPublic(Mask[P]) then
  begin
    ReadIdent(Mask, P);
    P := SkipSpaces(Mask, P);
  end;
  { Skip an optional ": ReturnType". }
  if (P <= Len) and (Mask[P] = ':') then
  begin
    Q := FindSemicolonAtDepth0(Mask, P + 1);
    if Q = 0 then
      Exit;
    P := Q;
  end;
  P := SkipSpaces(Mask, P);
  if (P > Len) or (Mask[P] <> ';') then
    Exit;
  Inc(P);
  { Chained trailing directives ("overload; inline;", "message
    WM_PAINT;", "public name 'x';", "alias: 'x';"), or the end of a
    body-less forward/external declaration. }
  while IsChainedDirectiveAt(P) do
  begin
    Q := SkipSpaces(Mask, P);
    W := ReadIdent(Mask, Q);
    Q := FindSemicolonAtDepth0(Mask, Q);
    if Q = 0 then
      Exit;
    P := Q + 1;
    if SameIdent(W, 'forward') or SameIdent(W, 'external') then
    begin
      { No body follows -- but directives may still follow the clause
        ("external oleaut; overload;", "external 'lib'; deprecated;"),
        and they belong to THIS declaration. Ending it at the clause's
        ";" would leave them behind, to be glued onto whichever routine
        is sorted after it -- every token still present, so the token
        check cannot notice, yet the result does not compile. }
      while IsChainedDirectiveAt(P) do
      begin
        Q := SkipSpaces(Mask, P);
        ReadIdent(Mask, Q);
        Q := FindSemicolonAtDepth0(Mask, Q);
        if Q = 0 then
          Exit;
        P := Q + 1;
      end;
      AInfo.IsForward := True;
      AInfo.EndPos := P;
      Result := True;
      Exit;
    end;
  end;
  { Local-declarations-and-body phase: keep scanning for either a
    nested routine (consume it whole, recursively) or this routine's
    own "begin" (or "asm" for a pure assembler routine). Anything else
    in between (var/const/type/label sections) is ordinary code we
    don't need to interpret -- we only need to recognize these
    triggers. }
  while True do
  begin
    P := SkipSpaces(Mask, P);
    if P > Len then
      Exit;
    if not IsIdentStartCharPublic(Mask[P]) then
    begin
      if IsIdentChar(Mask[P]) then
        while (P <= Len) and IsIdentChar(Mask[P]) do
          Inc(P)
      else
        Inc(P);
      Continue;
    end;
    if IsAtRoutineHeaderStart(Mask, P, HeaderKwStart) then
    begin
      if not ParseRoutineUnit(Mask, P, Nested) then
        Exit;
      P := Nested.EndPos;
      Continue;
    end;
    W := ReadIdent(Mask, P);
    if SameIdent(W, 'begin') or SameIdent(W, 'asm') then
    begin
      Depth := 1;
      while (Depth > 0) and (P <= Len) do
      begin
        P := SkipSpaces(Mask, P);
        if P > Len then
          Exit;
        if not IsIdentStartCharPublic(Mask[P]) then
        begin
          if IsIdentChar(Mask[P]) then
            while (P <= Len) and IsIdentChar(Mask[P]) do
              Inc(P)
          else
            Inc(P);
          Continue;
        end;
        W := ReadIdent(Mask, P);
        if (P - Length(W) > 1) and (Mask[P - Length(W) - 1] = '&') then
          { An escaped identifier ("X.&End") is a name, never a keyword. }
        else if SameIdent(W, 'begin') or SameIdent(W, 'case')
          or SameIdent(W, 'try') or SameIdent(W, 'asm') then
          Inc(Depth)
        else if SameIdent(W, 'end') then
          Dec(Depth);
      end;
      if Depth <> 0 then
        Exit;
      { P now sits right after the matching "end" -- consume its
        terminating ";". }
      Q := SkipSpaces(Mask, P);
      if (Q <= Len) and (Mask[Q] = ';') then
        P := Q + 1;
      AInfo.EndPos := P;
      Result := True;
      Exit;
    end;
    { Anything else here is ordinary local-declaration code; keep
      scanning for the next trigger. }
  end;
end;

{ True if a routine header appears anywhere in Mask[AFrom, ATo) outside
  a known type block. }
function RangeHasRoutineHeader(const Ctx: TImplContext; AFrom, ATo: Integer): Boolean;
var
  P: Integer = 0;
  Hdr: Integer = 0;
  BI: Integer = 0;
begin
  Result := False;
  P := AFrom;
  while P < ATo do
  begin
    BI := BlockStartingAt(Ctx.Blocks, P);
    if BI >= 0 then
    begin
      P := Ctx.Blocks[BI].BlockEndPos + 1;
      Continue;
    end;
    if IsIdentStartCharPublic(Ctx.Mask[P]) then
    begin
      if IsAtRoutineHeaderStart(Ctx.Mask, P, Hdr) then
      begin
        Result := True;
        Exit;
      end;
      ReadIdent(Ctx.Mask, P);
    end
    else if IsIdentChar(Ctx.Mask[P]) then
    begin
      while (P < ATo) and IsIdentChar(Ctx.Mask[P]) do
        Inc(P);
    end
    else
      Inc(P);
  end;
end;

{ Classifies one branch [BFrom, BTo) of a conditional block in the
  implementation section: empty, exactly one complete routine and
  nothing else, only non-routine code, or anything else (bcFail). }
function ClassifyIfdefBranch(const Ctx: TImplContext; BFrom, BTo: Integer;
  out AInfo: TRoutineHeadInfo): TBranchClass;
var
  P: Integer = 0;
  HdrPos: Integer = 0;
begin
  AInfo := Default(TRoutineHeadInfo);
  P := SkipSpaces(Ctx.Mask, BFrom);
  if P >= BTo then
  begin
    Result := bcEmpty;
    Exit;
  end;
  if IsAtRoutineHeaderStart(Ctx.Mask, P, HdrPos) then
  begin
    Result := bcFail;
    if not ParseRoutineUnit(Ctx.Mask, HdrPos, AInfo) then
      Exit;
    if AInfo.EndPos > BTo then
      Exit;
    if Trim(Copy(Ctx.Mask, AInfo.EndPos, BTo - AInfo.EndPos)) <> '' then
      Exit;
    Result := bcRoutine;
    Exit;
  end;
  if RangeHasRoutineHeader(Ctx, P, BTo) then
    Result := bcFail
  else
    Result := bcCode;
end;

{ Leading attachment for implementation routines -- the text that
  travels with a routine when it moves:

    * Comments and harmless informational directives directly above the
      routine (no blank line in between), as one chain -- except a
      Lazarus class-name divider in that chain (see
      IsClassNameDividerSegment): it, everything above it, and any pure
      decoration lines right below it stay where they are.
    * If nothing is directly above it, the comment group (comments with
      no blank line between them) that sits exactly ONE blank line
      above the routine: that is the routine's documentation header,
      the common "header block, blank line, routine" style. Only that
      nearest group is taken -- a group further up, past another blank
      line, is a section heading and stays where it is -- and never a
      divider (see IsDividerCommentGroup), so Lazarus's class-name
      divider lines stay put.

  A comment that shares its line with code before it (e.g.
  "X = 1; // note") belongs to that code and is never taken. Region
  markers, conditionals and state-changing directives never attach --
  they stay where they are as separate items. Finally the start is
  moved back over the indentation of its line, so a routine that moves
  keeps the indentation of its first line. }
function ResolveImplLeadingAttachment(const Ctx: TImplContext; AChunkStart,
  ACodeStart: Integer; const ARoutineName, AOwner: UnicodeString): Integer;
var
  DirectFirst: Integer = -1;
  DirectLast: Integer = -1;
  DividerIdx: Integer = -1;
  K: Integer = 0;
  I: Integer = 0;
  AttachStart: Integer = 0;
  Gap: Integer = 0;
  Name: UnicodeString = '';
  Arg: UnicodeString = '';
  Chained: Boolean = False;
  IsComment: Boolean = False;
  InDocGroup: Boolean = False;
  DocFirst: Integer = -1;
  DocLast: Integer = -1;
  DocStart: Integer = 0;
  LineStart: Integer = 0;
  P: Integer = 0;
begin
  AttachStart := ACodeStart;
  { Every segment starting at or after ACodeStart would be skipped, so
    start at the last one before it. }
  for I := LastSegmentBefore(Ctx.Segments, ACodeStart) downto 0 do
  begin
    if Ctx.Segments[I].EndPos < AChunkStart then
      Break;
    if Ctx.Segments[I].StartPos < AChunkStart then
      Break;
    if Ctx.Segments[I].Kind = skCode then
    begin
      { Only the part of this code segment that lies before the header
        matters (the segment holding the header itself extends past
        it); any real code there ends the attachment. }
      if Trim(Copy(Ctx.Source, Ctx.Segments[I].StartPos,
        Min(Ctx.Segments[I].EndPos, AttachStart - 1) - Ctx.Segments[I].StartPos + 1)) <> '' then
        Break;
      Continue;
    end;
    if Ctx.Segments[I].Kind = skStringLiteral then
      Break;
    IsComment := Ctx.Segments[I].Kind in [skLineComment, skBlockComment];
    if Trim(Copy(Ctx.Source, Ctx.Segments[I].EndPos + 1,
      AttachStart - Ctx.Segments[I].EndPos - 1)) <> '' then
      Break;
    Gap := CountLineBreaksBetween(Ctx.Source, Ctx.Segments[I].EndPos + 1, AttachStart);
    Chained := Gap <= 1;
    if Ctx.Segments[I].Kind = skDirective then
    begin
      Name := ParseDirectiveName(Ctx.Source, Ctx.Segments[I], Arg);
      if ClassifyDirective(Name, Arg) <> dcHarmless then
        Break;
      { A documentation group reached across a blank line holds
        comments only: a directive above its comments ends the group
        there, exactly as a state-changing directive does above --
        the comments below it are still the routine's header, and the
        directive (with anything above it) stays where it is. }
      if InDocGroup then
        Break;
    end;
    if Chained then
    begin
      AttachStart := Ctx.Segments[I].StartPos;
      if InDocGroup then
        DocFirst := I
      else
      begin
        if DirectLast < 0 then
          DirectLast := I;
        DirectFirst := I;
      end;
    end
    else if (Gap = 2) and IsComment and (AttachStart = ACodeStart) then
    begin
      { Exactly one blank line between this comment and the routine,
        and nothing directly attached: the nearest comment group is the
        routine's documentation header (decided below, once the whole
        group is known). }
      InDocGroup := True;
      DocFirst := I;
      DocLast := I;
      AttachStart := Ctx.Segments[I].StartPos;
    end
    else
      Break;
  end;
  if InDocGroup and IsDividerCommentGroup(Ctx, DocFirst, DocLast, ARoutineName) then
  begin
    InDocGroup := False;
    AttachStart := ACodeStart;
  end
  else if (not InDocGroup) and (DirectLast >= 0) then
  begin
    { A class-name divider inside the directly attached chain stays
      put, with everything above it; the routine takes only what is
      below it -- skipping pure decoration lines that belong to the
      divider's box -- if anything. }
    DividerIdx := -1;
    for K := DirectLast downto DirectFirst do
      if IsClassNameDividerSegment(Ctx, K, AOwner) then
      begin
        DividerIdx := K;
        Break;
      end;
    if DividerIdx >= 0 then
    begin
      AttachStart := ACodeStart;
      for K := DividerIdx + 1 to DirectLast do
      begin
        if Ctx.Segments[K].Kind = skDirective then
        begin
          AttachStart := Ctx.Segments[K].StartPos;
          Break;
        end;
        if (Ctx.Segments[K].Kind in [skLineComment, skBlockComment])
          and HasAlphaNum(CommentInnerText(Ctx.Source, Ctx.Segments[K])) then
        begin
          AttachStart := Ctx.Segments[K].StartPos;
          Break;
        end;
      end;
    end;
  end;
  if AttachStart < ACodeStart then
  begin
    { Something other than whitespace before AttachStart on its line (a
      statement or declaration with a trailing comment) owns the
      comment(s) on that line: start at the next line instead. A
      documentation group cut that way is not taken at all. }
    LineStart := AttachStart;
    while (LineStart > AChunkStart) and ((Ctx.Source[LineStart - 1] = ' ')
      or (Ctx.Source[LineStart - 1] = #9)) do
      Dec(LineStart);
    { At AChunkStart itself the character before is the end of the
      previous item (or of the "implementation" keyword) -- also code. }
    if (LineStart > 1) and (Ctx.Source[LineStart - 1] <> #10) then
    begin
      DocStart := AttachStart;
      P := AttachStart;
      while (P < ACodeStart) and (Ctx.Source[P] <> #10) do
        Inc(P);
      if P >= ACodeStart then
        AttachStart := ACodeStart
      else
      begin
        AttachStart := SkipSpaces(Ctx.Source, P + 1);
        if AttachStart > ACodeStart then
          AttachStart := ACodeStart;
      end;
      if InDocGroup and (AttachStart > DocStart) then
        AttachStart := ACodeStart;
    end;
  end;
  { Include the indentation of the first line, so it moves too. }
  LineStart := AttachStart;
  while (LineStart > AChunkStart) and ((Ctx.Source[LineStart - 1] = ' ')
    or (Ctx.Source[LineStart - 1] = #9)) do
    Dec(LineStart);
  if (LineStart > AChunkStart) and (Ctx.Source[LineStart - 1] = #10) then
    AttachStart := LineStart;
  Result := AttachStart;
end;

function ResolveImplAttachmentsInText(const AText: UnicodeString; const Blocks: TTypeBlockArray;
  const AQueries: TAttachQueryArray): TIntArray;
var
  Ctx: TImplContext;
  K: Integer = 0;
begin
  Result := Default(TIntArray);
  SetLength(Result, Length(AQueries));
  if Length(AQueries) = 0 then
    Exit;
  Ctx.Source := AText;
  Ctx.Segments := TokenizeSegments(AText);
  Ctx.Mask := BuildCodeMask(AText, Ctx.Segments);
  Ctx.Blocks := Blocks;
  BuildDirectiveIndex(Ctx);
  Ctx.LineBreaks := Default(TIntArray);
  for K := 0 to High(AQueries) do
    Result[K] := ResolveImplLeadingAttachment(Ctx, AQueries[K].ChunkStart, AQueries[K].CodeStart,
      AQueries[K].RoutineName, AQueries[K].Owner);
end;

{ Trailing attachment for implementation routines: only a comment on
  the SAME line as the routine's final "end;" travels with it. A
  comment on the following line belongs to whatever comes next. }
function ResolveImplTrailingAttachment(const Ctx: TImplContext; AFromPos: Integer): Integer;
var
  P: Integer = 0;
  I: Integer = 0;
begin
  Result := AFromPos;
  P := AFromPos;
  while (P <= Length(Ctx.Source)) and ((Ctx.Source[P] = ' ') or (Ctx.Source[P] = #9)) do
    Inc(P);
  I := SegmentStartingAt(Ctx.Segments, P);
  if (I >= 0) and ((Ctx.Segments[I].Kind = skLineComment)
    or (Ctx.Segments[I].Kind = skBlockComment)) then
    Result := Ctx.Segments[I].EndPos + 1;
end;

{ Scans a stretch of non-routine code and returns the names
  it declares for the code after it: const/var/threadvar/type/
  resourcestring/label names (including every name of a comma list),
  enumeration constants of enumerated types, and the names of type
  blocks found by FindTypeBlocks. It errs on the side of reporting too
  much (e.g. the field names of an anonymous record), never too little,
  since an extra name can only make the planner more cautious. }
function ScanCodeDeclarations(const Ctx: TImplContext; AFrom, ATo: Integer): TStringArray;
type
  TSectionKind = (secNone, secConst, secVar, secType, secResStr, secLabel, secUses, secExports);
var
  Sec: TSectionKind = secNone;
  AtDeclStart: Boolean = False;
  Depth: Integer = 0;
  EnumDepth: Integer = 0;
  P: Integer = 0;
  Q: Integer = 0;
  W: UnicodeString = '';
  U: UnicodeString = '';
  BI: Integer = 0;
  C: WideChar = ' ';
  PrevC: WideChar = ' ';
  PrevW: UnicodeString = '';
  Names: TStringArray;
  NameCount: Integer = 0;

  procedure AddName(const AName: UnicodeString);
  var
    K: Integer = 0;
  begin
    for K := 0 to NameCount - 1 do
      if SameIdent(Names[K], AName) then
        Exit;
    SetLength(Names, NameCount + 1);
    Names[NameCount] := AName;
    Inc(NameCount);
  end;

  function IsDeclaringSection: Boolean;
  begin
    Result := Sec in [secConst, secVar, secType, secResStr, secLabel];
  end;

begin
  Names := Default(TStringArray);
  NameCount := 0;
  Sec := secNone;
  AtDeclStart := False;
  Depth := 0;
  EnumDepth := 0;
  P := AFrom;
  while P <= ATo do
  begin
    BI := BlockStartingAt(Ctx.Blocks, P);
    if BI >= 0 then
    begin
      AddName(Ctx.Blocks[BI].TypeName);
      P := Ctx.Blocks[BI].BlockEndPos + 1;
      AtDeclStart := IsDeclaringSection;
      Continue;
    end;
    C := Ctx.Mask[P];
    if (C = '(') or (C = '[') then
    begin
      if (Depth = 0) and (C = '(') and (Sec in [secType, secVar, secConst]) then
      begin
        PrevC := PrevSignificantChar(Ctx.Mask, P);
        PrevW := PrevWordBefore(Ctx.Mask, P);
        if (PrevC = '=') or (PrevC = ':') or SameIdent(PrevW, 'of') then
          EnumDepth := 1;
      end;
      Inc(Depth);
      Inc(P);
    end
    else if (C = ')') or (C = ']') then
    begin
      Dec(Depth);
      if Depth < EnumDepth then
        EnumDepth := 0;
      Inc(P);
    end
    else if (C = ';') and (Depth <= 0) then
    begin
      Depth := 0;
      AtDeclStart := IsDeclaringSection;
      Inc(P);
    end
    else if IsIdentStartCharPublic(C) then
    begin
      Q := P;
      W := ReadIdent(Ctx.Mask, P);
      U := AsciiUpper(W);
      if (Depth = 0) and ((U = 'CONST') or (U = 'VAR') or (U = 'THREADVAR') or (U = 'TYPE')
        or (U = 'RESOURCESTRING') or (U = 'LABEL') or (U = 'USES') or (U = 'EXPORTS')) then
      begin
        PrevC := PrevSignificantChar(Ctx.Mask, Q);
        PrevW := PrevWordBefore(Ctx.Mask, Q);
        { "TMyInt = type Integer" and "array of const" use these words
          without starting a section. }
        if (PrevC <> '=') and not SameIdent(PrevW, 'of') then
        begin
          if U = 'CONST' then Sec := secConst
          else if (U = 'VAR') or (U = 'THREADVAR') then Sec := secVar
          else if U = 'TYPE' then Sec := secType
          else if U = 'RESOURCESTRING' then Sec := secResStr
          else if U = 'LABEL' then Sec := secLabel
          else if U = 'USES' then Sec := secUses
          else Sec := secExports;
          AtDeclStart := IsDeclaringSection;
          Continue;
        end;
      end;
      if EnumDepth > 0 then
      begin
        AddName(W);
        Continue;
      end;
      if AtDeclStart and (Depth = 0) then
      begin
        if U = 'GENERIC' then
          Continue;
        AddName(W);
        AtDeclStart := False;
        { "A, B, C: Integer;" / "label L1, L2;" }
        while True do
        begin
          Q := SkipSpaces(Ctx.Mask, P);
          if (Q > ATo) or (Ctx.Mask[Q] <> ',') then
            Break;
          Q := SkipSpaces(Ctx.Mask, Q + 1);
          if (Q > ATo) or not IsIdentStartCharPublic(Ctx.Mask[Q]) then
            Break;
          P := Q;
          AddName(ReadIdent(Ctx.Mask, P));
        end;
      end;
    end
    else if IsIdentChar(C) or (C = '$') or (C = '#') or (C = '%') or (C = '&') then
    begin
      Inc(P);
      while (P <= ATo) and IsIdentChar(Ctx.Mask[P]) do
        Inc(P);
    end
    else
      Inc(P);
  end;
  Result := Names;
end;

{ True if every conditional-compilation block opened in [AFrom, ATo] is
  also closed there, and no $ELSE/$ENDIF there belongs to a block
  opened outside it. An item that fails this straddles a conditional
  boundary (e.g. a routine whose "$IFDEF X ... $ELSE ... $ENDIF" wraps
  only part of it), so moving it -- or anything past it -- would move
  code into or out of a conditional branch. }
function SpanConditionalsBalanced(const Ctx: TImplContext; AFrom, ATo: Integer): Boolean;
var
  K: Integer = 0;
  SI: Integer = 0;
  Depth: Integer = 0;
  Name: UnicodeString = '';
  Arg: UnicodeString = '';
  N: UnicodeString = '';
begin
  Result := False;
  Depth := 0;
  for K := FirstDirectiveAtOrAfter(Ctx, AFrom) to High(Ctx.DirSegIdx) do
  begin
    SI := Ctx.DirSegIdx[K];
    if Ctx.Segments[SI].EndPos > ATo then
      Break;
    Name := ParseDirectiveName(Ctx.Source, Ctx.Segments[SI], Arg);
    N := AsciiUpper(Name);
    if (N = 'IF') or (N = 'IFDEF') or (N = 'IFNDEF') or (N = 'IFOPT') then
      Inc(Depth)
    else if (N = 'ELSE') or (N = 'ELSEIF') then
    begin
      if Depth = 0 then
        Exit;
    end
    else if (N = 'ENDIF') or (N = 'IFEND') then
    begin
      if Depth = 0 then
        Exit;
      Dec(Depth);
    end;
  end;
  Result := Depth = 0;
end;

{ Examines every directive inside [AFrom, ATo] and decides whether the
  span must be treated as a hard barrier: a state-changing directive
  (outside a balanced $PUSH/$POP pair), or -- unless ARegionsOk -- any
  region marker, or an unbalanced region/push. }
function SpanDirectivesMakeHard(const Ctx: TImplContext; AFrom, ATo: Integer;
  ARegionsOk: Boolean; out AReason: UnicodeString): Boolean;
var
  K: Integer = 0;
  SI: Integer = 0;
  Name: UnicodeString = '';
  Arg: UnicodeString = '';
  PushDepth: Integer = 0;
  RegionDepth: Integer = 0;
  Cls: TDirectiveClass;
begin
  Result := False;
  AReason := '';
  PushDepth := 0;
  RegionDepth := 0;
  for K := FirstDirectiveAtOrAfter(Ctx, AFrom) to High(Ctx.DirSegIdx) do
  begin
    SI := Ctx.DirSegIdx[K];
    if Ctx.Segments[SI].EndPos > ATo then
      Break;
    Name := ParseDirectiveName(Ctx.Source, Ctx.Segments[SI], Arg);
    Cls := ClassifyDirective(Name, Arg);
    case Cls of
      dcRegion:
        begin
          if not ARegionsOk then
          begin
            AReason := 'a ' + DirectiveDisplay(Ctx, SI) + ' marker';
            Result := True;
            Exit;
          end;
          if SameIdent(Name, 'REGION') then
            Inc(RegionDepth)
          else
            Dec(RegionDepth);
          if RegionDepth < 0 then
          begin
            AReason := 'an unbalanced ' + DirectiveDisplay(Ctx, SI) + ' marker';
            Result := True;
            Exit;
          end;
        end;
      dcPush:
        Inc(PushDepth);
      dcPop:
        begin
          Dec(PushDepth);
          if PushDepth < 0 then
          begin
            AReason := 'an unbalanced ' + DirectiveDisplay(Ctx, SI) + ' directive';
            Result := True;
            Exit;
          end;
        end;
      dcState:
        if PushDepth = 0 then
        begin
          AReason := 'the ' + DirectiveDisplay(Ctx, SI)
            + ' directive, which changes how the code after it compiles';
          Result := True;
          Exit;
        end;
    else
      { conditional / harmless: no effect on what may move }
    end;
  end;
  if PushDepth <> 0 then
  begin
    AReason := 'an unbalanced {$PUSH} directive';
    Result := True;
  end
  else if RegionDepth <> 0 then
  begin
    AReason := 'an unbalanced {$REGION} marker';
    Result := True;
  end;
end;

function SpanHasConditional(const Ctx: TImplContext; AFrom, AToExcl: Integer): Boolean;
var
  K: Integer = 0;
  SI: Integer = 0;
  Name: UnicodeString = '';
  Arg: UnicodeString = '';
begin
  Result := False;
  for K := FirstDirectiveAtOrAfter(Ctx, AFrom) to High(Ctx.DirSegIdx) do
  begin
    SI := Ctx.DirSegIdx[K];
    if Ctx.Segments[SI].StartPos >= AToExcl then
      Break;
    Name := ParseDirectiveName(Ctx.Source, Ctx.Segments[SI], Arg);
    if ClassifyDirective(Name, Arg) = dcConditional then
    begin
      Result := True;
      Exit;
    end;
  end;
end;

function ParseImplementationSection(const Source: UnicodeString;
  const Blocks: TTypeBlockArray; APlan: TImplPlan; out ABailoutReason: UnicodeString): Boolean;
var
  Ctx: TImplContext;
  SecStart: Integer = 0;
  SecEnd: Integer = 0;
  DirB: TBoundaryArray;
  Pos: Integer = 0;
  OldPos: Integer = 0;
  PrevEnd: Integer = 0;
  HeaderPos: Integer = 0;
  AttachStart: Integer = 0;
  TrailingEnd: Integer = 0;
  K: Integer = 0;
  BI: Integer = 0;
  IfdefIdx: Integer = 0;
  ElseDirIdx: Integer = 0;
  CloseDirIdx: Integer = 0;
  Branch1Class: TBranchClass;
  Branch2Class: TBranchClass;
  Branch1Info: TRoutineHeadInfo;
  Branch2Info: TRoutineHeadInfo;
  Info: TRoutineHeadInfo;
  ItemCount: Integer = 0;
  IntfNames: TStringList;
  FreeNameCounts: TStringList;
  Idx: Integer = 0;
  U: UnicodeString = '';
  Item: TImplItem;
  Failed: Boolean = False;

  procedure Fail(const AReason: UnicodeString);
  begin
    ABailoutReason := AReason;
    Failed := True;
  end;

  procedure AddItem(AItem: TImplItem);
  begin
    AItem.OriginalIndex := ItemCount;
    AItem.LineNumber := LineOfPosIndexed(Ctx, AItem.StartPos);
    { Grown geometrically and trimmed to ItemCount once parsing ends. }
    if ItemCount >= Length(APlan.Items) then
      SetLength(APlan.Items, 2 * ItemCount + 64);
    APlan.Items[ItemCount] := AItem;
    Inc(ItemCount);
  end;

  { Turns the text between two routines, [AFrom, AToExcl), into items:
    one code item if it contains any code (or any conditional
    directive), otherwise one item per free-standing comment group or
    directive. Pure whitespace produces no item. }
  procedure AddGapItems(AFrom, AToExcl: Integer);
  var
    S: Integer = 0;
    E: Integer = 0;
    It: TImplItem;
    Reason: UnicodeString = '';
    SI: Integer = 0;
    Name: UnicodeString = '';
    Arg: UnicodeString = '';
    Cls: TDirectiveClass;
    CurComment: TImplItem;
  begin
    if AFrom >= AToExcl then
      Exit;
    if Trim(Copy(Source, AFrom, AToExcl - AFrom)) = '' then
      Exit;
    if (Trim(Copy(Ctx.Mask, AFrom, AToExcl - AFrom)) <> '')
      or SpanHasConditional(Ctx, AFrom, AToExcl) then
    begin
      S := AFrom;
      while (S < AToExcl) and (Source[S] <= ' ') do
        Inc(S);
      E := AToExcl - 1;
      while (E > S) and (Source[E] <= ' ') do
        Dec(E);
      It := TImplItem.Create;
      It.Kind := ikCode;
      It.StartPos := S;
      It.EndPos := E;
      It.DeclaredNames := ScanCodeDeclarations(Ctx, S, E);
      It.RefNames := CollectReferencedNames(Ctx.Mask, S, E);
      if not SpanConditionalsBalanced(Ctx, S, E) then
      begin
        It.IsHard := True;
        It.HardReason := 'a conditional-compilation block that spans more than one routine or section';
      end
      else if SpanDirectivesMakeHard(Ctx, S, E, False, Reason) then
      begin
        It.IsHard := True;
        It.HardReason := Reason;
      end
      else if It.References('USES') then
      begin
        It.IsHard := True;
        It.HardReason := 'the implementation uses clause';
      end
      else if It.References('HELPER') then
      begin
        It.IsHard := True;
        It.HardReason := 'a helper type declaration (helpers change how later code compiles)';
      end
      else if It.References('BEGIN') then
      begin
        It.IsHard := True;
        It.HardReason := 'the unit initialization block';
      end;
      AddItem(It);
      Exit;
    end;
    { Only comments and directives: one item per comment group (lines
      with no blank line between them) and one per directive. }
    CurComment := nil;
    for SI := FirstSegmentAtOrAfter(Ctx.Segments, AFrom) to High(Ctx.Segments) do
    begin
      if Ctx.Segments[SI].StartPos >= AToExcl then
        Break;
      case Ctx.Segments[SI].Kind of
        skLineComment, skBlockComment:
          begin
            if (CurComment <> nil) and (CountLineBreaksBetween(Source, CurComment.EndPos + 1,
              Ctx.Segments[SI].StartPos) <= 1) then
              CurComment.EndPos := Ctx.Segments[SI].EndPos
            else
            begin
              CurComment := TImplItem.Create;
              CurComment.Kind := ikComment;
              CurComment.StartPos := Ctx.Segments[SI].StartPos;
              CurComment.EndPos := Ctx.Segments[SI].EndPos;
              AddItem(CurComment);
            end;
          end;
        skDirective:
          begin
            CurComment := nil;
            Name := ParseDirectiveName(Source, Ctx.Segments[SI], Arg);
            Cls := ClassifyDirective(Name, Arg);
            It := TImplItem.Create;
            It.StartPos := Ctx.Segments[SI].StartPos;
            It.EndPos := Ctx.Segments[SI].EndPos;
            if Cls = dcHarmless then
              It.Kind := ikComment
            else
            begin
              It.Kind := ikDirective;
              It.IsHard := True;
              if Cls = dcRegion then
                It.HardReason := 'a ' + DirectiveDisplay(Ctx, SI) + ' marker'
              else
                It.HardReason := 'the ' + DirectiveDisplay(Ctx, SI)
                  + ' directive, which changes how the code after it compiles';
            end;
            AddItem(It);
          end;
      else
        { whitespace-only code segments }
      end;
    end;
  end;

  procedure AddRoutineItem(AStart, AHeaderPos, AEndIncl: Integer; const AInfo,
    ATwinInfo: TRoutineHeadInfo; AHasTwin: Boolean);
  var
    It: TImplItem;
    Reason: UnicodeString = '';
  begin
    It := TImplItem.Create;
    It.Kind := ikRoutine;
    It.StartPos := AStart;
    It.HeaderPos := AHeaderPos;
    It.EndPos := AEndIncl;
    It.OwnerClass := AInfo.Owner;
    It.RoutineName := AInfo.Name;
    It.IsConstructor := AInfo.IsCtor;
    It.IsDestructor := AInfo.IsDtor;
    It.IsOperator := AInfo.IsOperator;
    It.IsForward := AInfo.IsForward;
    It.RefNames := CollectReferencedNames(Ctx.Mask, AStart, AEndIncl);
    if AInfo.Owner = '' then
    begin
      SetLength(It.DeclaredNames, 1);
      It.DeclaredNames[0] := AInfo.Name;
      if AHasTwin and not SameIdent(ATwinInfo.Name, AInfo.Name) then
      begin
        SetLength(It.DeclaredNames, 2);
        It.DeclaredNames[1] := ATwinInfo.Name;
      end;
    end;
    if not SpanConditionalsBalanced(Ctx, AStart, AEndIncl) then
    begin
      It.IsHard := True;
      It.HardReason := It.DisplayName + ' (a conditional-compilation block starts or ends '
        + 'inside it and continues outside it)';
    end
    else if SpanDirectivesMakeHard(Ctx, AStart, AEndIncl, True, Reason) then
    begin
      It.IsHard := True;
      It.HardReason := It.DisplayName + ' (it contains ' + Reason + ')';
    end
    else if AInfo.IsOperator and (AInfo.Owner = '') then
    begin
      It.IsHard := True;
      It.HardReason := 'the free operator overload "' + AInfo.Name
        + '" (operators are used implicitly, so code must not move past it)';
    end
    else if AHasTwin and ((not SameIdent(ATwinInfo.Owner, AInfo.Owner))
      or (ATwinInfo.IsOperator <> AInfo.IsOperator)) then
    begin
      It.IsHard := True;
      It.HardReason := 'a conditional block whose branches define different routines';
    end;
    AddItem(It);
  end;

begin
  Result := False;
  ABailoutReason := '';
  Ctx.Source := Source;
  Ctx.Segments := TokenizeSegments(Source);
  Ctx.Mask := BuildCodeMask(Source, Ctx.Segments);
  Ctx.Blocks := Blocks;
  BuildDirectiveIndex(Ctx);
  BuildLineIndex(Ctx);
  APlan.Items := Default(TImplItemArray);
  Branch1Info := Default(TRoutineHeadInfo);
  Branch2Info := Default(TRoutineHeadInfo);
  Info := Default(TRoutineHeadInfo);
  if not FindImplementationSectionRange(Ctx.Mask, SecStart, SecEnd) then
  begin
    APlan.SectionFound := False;
    Result := True;
    Exit;
  end;
  APlan.SectionFound := True;
  APlan.SectionStart := SecStart;
  APlan.SectionEnd := SecEnd;
  CollectDirectiveBoundaries(Source, Ctx.Segments, SecStart, SecEnd, DirB);
  ItemCount := 0;
  Pos := SecStart;
  PrevEnd := SecStart;
  while (Pos <= SecEnd) and not Failed do
  begin
    OldPos := Pos;
    Pos := SkipSpaces(Ctx.Mask, Pos);
    if Pos > SecEnd then
      Break;
    { Conditional directives are masked to blanks like comments, so the
      SkipSpaces above may have jumped straight over one. If a routine
      lives inside it, the whole conditional block (one routine, or a
      platform-variant pair) is a single atomic routine item;
      otherwise it is simply part of the surrounding code. }
    IfdefIdx := -1;
    { DirB is in source order: start at the first entry at or after
      OldPos instead of walking it from the top at every step. }
    K := FirstBoundaryAtOrAfter(DirB, OldPos);
    while (K <= High(DirB)) and (DirB[K].StartPos < Pos) do
    begin
      if DirB[K].Kind = bkIfdefOpen then
      begin
        IfdefIdx := K;
        Break;
      end;
      Inc(K);
    end;
    if IfdefIdx >= 0 then
    begin
      if not FindMatchingIfdefNested(DirB, IfdefIdx, ElseDirIdx, CloseDirIdx) then
      begin
        Fail(OpenConditionalReason(Ctx, DirB, IfdefIdx, SecEnd));
        Break;
      end;
      if ElseDirIdx >= 0 then
      begin
        Branch1Class := ClassifyIfdefBranch(Ctx, DirB[IfdefIdx].EndPos, DirB[ElseDirIdx].StartPos, Branch1Info);
        Branch2Class := ClassifyIfdefBranch(Ctx, DirB[ElseDirIdx].EndPos, DirB[CloseDirIdx].StartPos, Branch2Info);
      end
      else
      begin
        Branch1Class := ClassifyIfdefBranch(Ctx, DirB[IfdefIdx].EndPos, DirB[CloseDirIdx].StartPos, Branch1Info);
        Branch2Class := bcEmpty;
      end;
      if (Branch1Class = bcFail) or (Branch2Class = bcFail)
        or ((Branch1Class = bcRoutine) and (Branch2Class = bcCode))
        or ((Branch1Class = bcCode) and (Branch2Class = bcRoutine)) then
      begin
        Fail('the conditional block near line ' + UnicodeString(IntToStr(LineOfPosIndexed(Ctx,
          DirB[IfdefIdx].StartPos))) + ' mixes routines with other code (or holds more than one routine)');
        Break;
      end;
      if (Branch1Class <> bcRoutine) and (Branch2Class <> bcRoutine) then
      begin
        { Only code (or nothing) inside: part of the surrounding code.
          Resume scanning after the whole conditional so nothing inside
          is mistaken for a routine or re-examined. }
        Pos := DirB[CloseDirIdx].EndPos;
        Continue;
      end;
      HeaderPos := DirB[IfdefIdx].StartPos;
      if Branch1Class = bcRoutine then
        AttachStart := ResolveImplLeadingAttachment(Ctx, PrevEnd, HeaderPos, Branch1Info.Name,
          Branch1Info.Owner)
      else
        AttachStart := ResolveImplLeadingAttachment(Ctx, PrevEnd, HeaderPos, Branch2Info.Name,
          Branch2Info.Owner);
      TrailingEnd := ResolveImplTrailingAttachment(Ctx, DirB[CloseDirIdx].EndPos);
      AddGapItems(PrevEnd, AttachStart);
      if Branch1Class = bcRoutine then
        AddRoutineItem(AttachStart, HeaderPos, TrailingEnd - 1, Branch1Info, Branch2Info,
          Branch2Class = bcRoutine)
      else
        AddRoutineItem(AttachStart, HeaderPos, TrailingEnd - 1, Branch2Info, Branch1Info, False);
      PrevEnd := TrailingEnd;
      Pos := TrailingEnd;
      Continue;
    end;
    { A type declared in the implementation section: skip its body
      entirely so its method headings are never taken for routines. }
    BI := BlockStartingAt(Blocks, Pos);
    if BI >= 0 then
    begin
      Pos := Blocks[BI].BlockEndPos + 1;
      Continue;
    end;
    if not IsIdentStartCharPublic(Ctx.Mask[Pos]) then
    begin
      if IsIdentChar(Ctx.Mask[Pos]) then
        while (Pos <= SecEnd) and IsIdentChar(Ctx.Mask[Pos]) do
          Inc(Pos)
      else
        Inc(Pos);
      Continue;
    end;
    if not IsAtRoutineHeaderStart(Ctx.Mask, Pos, HeaderPos) then
    begin
      ReadIdent(Ctx.Mask, Pos);
      Continue;
    end;
    HeaderPos := Pos;
    if not ParseRoutineUnit(Ctx.Mask, HeaderPos, Info) then
    begin
      Fail('the routine starting at line ' + UnicodeString(IntToStr(LineOfPosIndexed(Ctx, HeaderPos)))
        + ' could not be parsed with confidence');
      Break;
    end;
    AttachStart := ResolveImplLeadingAttachment(Ctx, PrevEnd, HeaderPos, Info.Name, Info.Owner);
    if Info.EndPos - 1 > SecEnd then
    begin
      Fail('the routine starting at line ' + UnicodeString(IntToStr(LineOfPosIndexed(Ctx, HeaderPos)))
        + ' appears to run past the end of the implementation section');
      Break;
    end;
    TrailingEnd := ResolveImplTrailingAttachment(Ctx, Info.EndPos);
    AddGapItems(PrevEnd, AttachStart);
    AddRoutineItem(AttachStart, HeaderPos, TrailingEnd - 1, Info, Info, False);
    PrevEnd := TrailingEnd;
    Pos := TrailingEnd;
  end;
  if Failed then
  begin
    for K := 0 to ItemCount - 1 do
      APlan.Items[K].Free;
    APlan.Items := Default(TImplItemArray);
    Exit;
  end;
  AddGapItems(PrevEnd, SecEnd + 1);
  SetLength(APlan.Items, ItemCount);

  { A free routine whose name the interface section already declares
    (and which is its only implementation-section definition) makes
    nothing new visible by where its body sits. }
  IntfNames := CollectInterfaceRoutineNames(Ctx, SecStart);
  FreeNameCounts := TStringList.Create;
  try
    FreeNameCounts.Sorted := True;
    FreeNameCounts.CaseSensitive := True;
    for K := 0 to High(APlan.Items) do
    begin
      Item := APlan.Items[K];
      if (Item.Kind = ikRoutine) and (Item.OwnerClass = '') then
      begin
        U := AsciiUpper(Item.RoutineName);
        Idx := FreeNameCounts.IndexOf(string(U));
        if Idx < 0 then
          FreeNameCounts.AddObject(string(U), TObject(PtrInt(1)))
        else
          FreeNameCounts.Objects[Idx] := TObject(PtrInt(FreeNameCounts.Objects[Idx]) + 1);
      end;
    end;
    for K := 0 to High(APlan.Items) do
    begin
      Item := APlan.Items[K];
      if (Item.Kind = ikRoutine) and (Item.OwnerClass = '') and (Length(Item.DeclaredNames) = 1) then
      begin
        U := AsciiUpper(Item.RoutineName);
        Idx := FreeNameCounts.IndexOf(string(U));
        if (IntfNames.IndexOf(string(U)) >= 0) and (Idx >= 0)
          and (PtrInt(FreeNameCounts.Objects[Idx]) = 1) then
          Item.DeclaredNames := Default(TStringArray);
      end;
    end;
  finally
    FreeNameCounts.Free;
    IntfNames.Free;
  end;
  Result := True;
end;

end.
