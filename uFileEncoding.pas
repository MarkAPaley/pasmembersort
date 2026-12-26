{ uFileEncoding.pas
  Reads a Pascal source file into a UnicodeString while recording enough
  information (byte-order-mark style, character encoding, line-ending
  style) to write the result back out with the file's original on-disk
  representation unchanged, so a diff shows only the intended member
  reordering.

  Character encodings understood:
    * UTF-16 LE/BE (with a BOM).
    * UTF-8, with or without a BOM -- but only if the bytes really are
      well-formed UTF-8. This is checked strictly here rather than left
      to TEncoding/the widestring manager, which silently turn every
      malformed byte into "?" (or U+FFFD) -- a change no later check
      could ever notice, because it happens before the tool has seen
      the original text at all.
    * Anything else -- typically a legacy 8-bit code page such as
      CP437/CP850 or Windows-1252/ISO-8859-x, which many older Pascal
      sources still use for accented letters in comments -- is read
      byte-transparently: every byte becomes the character with the
      same number (U+0000..U+00FF), and is written back as exactly that
      byte. Pascal syntax itself is pure ASCII, so the parser and sorter
      work unchanged, and every non-ASCII byte comes back out untouched,
      whatever code page it was meant in. }
unit uFileEncoding;

{$mode objfpc}{$H+}{$J-}

interface

uses
  Classes, SysUtils;

type
  TBomKind = (bomNone, bomUtf8, bomUtf16LE, bomUtf16BE);
  TEolKind = (eolCRLF, eolLF);

  TFileEncodingInfo = record
    Bom: TBomKind;
    Eol: TEolKind;
    { True when the body (after any BOM) is not well-formed UTF-8 and
      was therefore read byte-transparently, one character per byte;
      WriteSourceFile then writes one byte per character again. Only
      ever set for bomNone/bomUtf8 files. }
    Legacy8Bit: Boolean;
  end;

function DefaultEncodingInfo: TFileEncodingInfo;

{ Reads AFileName fully, detects its BOM, character encoding and
  dominant line-ending style, and returns its content decoded to a
  UnicodeString with all line endings normalized to a single LF (#10)
  so the rest of the tool never has to think about CRLF-vs-LF. Call
  WriteSourceFile to restore the original representation on output.
  Raises an exception (the file is then reported as failed) only for a
  UTF-16 file with an odd number of bytes, which cannot be read back
  faithfully. }
function ReadSourceFile(const AFileName: UnicodeString;
  out AInfo: TFileEncodingInfo): UnicodeString;

{ Writes AContent (with LF-only line endings) to AFileName, re-applying
  the BOM, character encoding and line-ending style captured in AInfo.
  The complete byte image is built before the file is created, so a
  content that cannot be represented in the file's encoding raises an
  exception without creating or truncating anything. }
procedure WriteSourceFile(const AFileName: UnicodeString; const AContent: UnicodeString;
  const AInfo: TFileEncodingInfo);

{ Hold this while starting another program, from any thread; no
  WriteSourceFile has a file open meanwhile. On Unix a new process
  inherits every open file together with the lock a file being written
  has, and would keep that file locked for as long as it runs. }
procedure BlockFileWrites;
procedure UnblockFileWrites;

implementation

uses
  uSmart;

var
  FileWriteLock: TRTLCriticalSection;

procedure BlockFileWrites;
begin
  EnterCriticalSection(FileWriteLock);
end;

{ One character per byte, U+0000..U+00FF: the exact inverse of
  EncodeLegacy8Bit, whatever code page the bytes were meant in. }
function DecodeLegacy8Bit(const ABytes: TBytes): UnicodeString;
var
  I: Integer = 0;
begin
  Result := '';
  SetLength(Result, Length(ABytes));
  for I := 0 to High(ABytes) do
    Result[I + 1] := WideChar(ABytes[I]);
end;

function DefaultEncodingInfo: TFileEncodingInfo;
begin
  Result := Default(TFileEncodingInfo);
  Result.Bom := bomUtf8;
  Result.Eol := eolLF;
  Result.Legacy8Bit := False;
end;

function DetectBom(const ABytes: TBytes; out APrefixLen: Integer): TBomKind;
begin
  Result := bomNone;
  APrefixLen := 0;
  if Length(ABytes) >= 3 then
    if (ABytes[0] = $EF) and (ABytes[1] = $BB) and (ABytes[2] = $BF) then
    begin
      Result := bomUtf8;
      APrefixLen := 3;
      Exit;
    end;
  if Length(ABytes) >= 2 then
  begin
    if (ABytes[0] = $FF) and (ABytes[1] = $FE) then
    begin
      Result := bomUtf16LE;
      APrefixLen := 2;
      Exit;
    end;
    if (ABytes[0] = $FE) and (ABytes[1] = $FF) then
    begin
      Result := bomUtf16BE;
      APrefixLen := 2;
      Exit;
    end;
  end;
end;

function DetectDominantEol(const AText: UnicodeString): TEolKind;
var
  I: Integer = 0;
  Len: Integer = 0;
  CrLfCount: Integer = 0;
  LoneLfCount: Integer = 0;
begin
  Len := Length(AText);
  I := 1;
  while I <= Len do
  begin
    if AText[I] = #10 then
    begin
      if (I > 1) and (AText[I - 1] = #13) then
        Inc(CrLfCount)
      else
        Inc(LoneLfCount);
    end;
    Inc(I);
  end;
  if CrLfCount >= LoneLfCount then
    Result := eolCRLF
  else
    Result := eolLF;
end;

{ One byte per character. Every character of a legacy-8-bit file was
  read as U+0000..U+00FF; anything above that can only have come from
  text the tool added, and has no byte to go back to -- refuse rather
  than write a substitute. }
function EncodeLegacy8Bit(const AText: UnicodeString): TBytes;
var
  I: Integer = 0;
begin
  Result := nil;
  SetLength(Result, Length(AText));
  for I := 1 to Length(AText) do
  begin
    if Word(AText[I]) > $FF then
      raise Exception.Create('the sorted text contains a character (U+'
        + IntToHex(Word(AText[I]), 4) + ') that cannot be written back in the file''s '
        + 'original 8-bit encoding; nothing was written');
    Result[I - 1] := Byte(Word(AText[I]));
  end;
end;

{ Encodes AText as UTF-8. A lone (unpaired) UTF-16 surrogate has no
  UTF-8 form; rather than silently writing a substitute character, this
  raises an exception so the file is reported and nothing is written. }
function EncodeUtf8(const AText: UnicodeString): TBytes;
var
  I: Integer = 0;
  Len: Integer = 0;
  OutIdx: Integer = 0;
  CP: Cardinal = 0;
  W: Word = 0;
  W2: Word = 0;
begin
  Result := nil;
  Len := Length(AText);
  { At most three bytes per UTF-16 code unit (a surrogate pair -- two
    units -- needs four). }
  SetLength(Result, Len * 3);
  OutIdx := 0;
  I := 1;
  while I <= Len do
  begin
    W := Word(AText[I]);
    if (W >= $D800) and (W <= $DBFF) then
    begin
      if I = Len then
        raise Exception.Create('the sorted text contains an unpaired UTF-16 surrogate, '
          + 'which cannot be written as UTF-8; nothing was written');
      W2 := Word(AText[I + 1]);
      if (W2 < $DC00) or (W2 > $DFFF) then
        raise Exception.Create('the sorted text contains an unpaired UTF-16 surrogate, '
          + 'which cannot be written as UTF-8; nothing was written');
      CP := $10000 + ((Cardinal(W) - $D800) shl 10) + (Cardinal(W2) - $DC00);
      Inc(I, 2);
    end
    else if (W >= $DC00) and (W <= $DFFF) then
      raise Exception.Create('the sorted text contains an unpaired UTF-16 surrogate, '
        + 'which cannot be written as UTF-8; nothing was written')
    else
    begin
      CP := W;
      Inc(I);
    end;
    if CP < $80 then
    begin
      Result[OutIdx] := Byte(CP);
      Inc(OutIdx);
    end
    else if CP < $800 then
    begin
      Result[OutIdx] := Byte($C0 or (CP shr 6));
      Result[OutIdx + 1] := Byte($80 or (CP and $3F));
      Inc(OutIdx, 2);
    end
    else if CP < $10000 then
    begin
      Result[OutIdx] := Byte($E0 or (CP shr 12));
      Result[OutIdx + 1] := Byte($80 or ((CP shr 6) and $3F));
      Result[OutIdx + 2] := Byte($80 or (CP and $3F));
      Inc(OutIdx, 3);
    end
    else
    begin
      Result[OutIdx] := Byte($F0 or (CP shr 18));
      Result[OutIdx + 1] := Byte($80 or ((CP shr 12) and $3F));
      Result[OutIdx + 2] := Byte($80 or ((CP shr 6) and $3F));
      Result[OutIdx + 3] := Byte($80 or (CP and $3F));
      Inc(OutIdx, 4);
    end;
  end;
  SetLength(Result, OutIdx);
end;

function NormalizeToLF(const AText: UnicodeString): UnicodeString;
var
  I: Integer = 0;
  Len: Integer = 0;
  OutIdx: Integer = 0;
begin
  Result:= '';
  { CRLF-to-LF normalization only ever shrinks the string, so a single
    same-size buffer with a running output index is both simpler and
    faster than building the result through repeated appends. }
  Len := Length(AText);
  SetLength(Result, Len);
  OutIdx := 0;
  I := 1;
  while I <= Len do
  begin
    if (AText[I] = #13) and (I < Len) and (AText[I + 1] = #10) then
    begin
      Inc(OutIdx);
      Result[OutIdx] := #10;
      Inc(I, 2);
    end
    else if AText[I] = #13 then
    begin
      Inc(OutIdx);
      Result[OutIdx] := #10;
      Inc(I);
    end
    else
    begin
      Inc(OutIdx);
      Result[OutIdx] := AText[I];
      Inc(I);
    end;
  end;
  SetLength(Result, OutIdx);
end;

procedure SwapByteOrderBytes(var ABytes: TBytes);
var
  I: Integer = 0;
  Tmp: Byte = 0;
begin
  I := 0;
  while I + 1 < Length(ABytes) do
  begin
    Tmp := ABytes[I];
    ABytes[I] := ABytes[I + 1];
    ABytes[I + 1] := Tmp;
    Inc(I, 2);
  end;
end;

procedure SwapByteOrderString(const ASource: UnicodeString; var ADest: UnicodeString;
  ACharCount: Integer);
var
  I: Integer = 0;
  C: WideChar = #0;
  B0: Byte = 0;
  B1: Byte = 0;
begin
  for I := 1 to ACharCount do
  begin
    C := ASource[I];
    B0 := Byte(Word(C) and $FF);
    B1 := Byte(Word(C) shr 8);
    ADest[I] := WideChar((Word(B0) shl 8) or Word(B1));
  end;
end;

{ Decodes ABytes as UTF-8 into AText, strictly: any malformed sequence
  (a stray continuation byte, a truncated sequence, an overlong form, an
  encoded UTF-16 surrogate, or a code point above U+10FFFF) makes the
  whole decode fail, returning False with AText empty. Code points
  above U+FFFF become a UTF-16 surrogate pair. Independent of the
  platform's widestring manager, so Windows and Linux behave alike. }
function TryDecodeUtf8Strict(const ABytes: TBytes; out AText: UnicodeString): Boolean;
var
  I: Integer = 0;
  N: Integer = 0;
  OutIdx: Integer = 0;
  B: Byte = 0;
  Need: Integer = 0;
  K: Integer = 0;
  CP: Cardinal = 0;
  MinCP: Cardinal = 0;
begin
  Result := False;
  AText := '';
  N := Length(ABytes);
  { Never more UTF-16 code units than input bytes. }
  SetLength(AText, N);
  OutIdx := 0;
  I := 0;
  while I < N do
  begin
    B := ABytes[I];
    if B < $80 then
    begin
      Inc(OutIdx);
      AText[OutIdx] := WideChar(B);
      Inc(I);
      Continue;
    end;
    if (B and $E0) = $C0 then
    begin
      Need := 1;
      CP := B and $1F;
      MinCP := $80;
    end
    else if (B and $F0) = $E0 then
    begin
      Need := 2;
      CP := B and $0F;
      MinCP := $800;
    end
    else if (B and $F8) = $F0 then
    begin
      Need := 3;
      CP := B and $07;
      MinCP := $10000;
    end
    else
    begin
      { A continuation byte without a lead byte, or $F8..$FF. }
      AText := '';
      Exit;
    end;
    if I + Need >= N then
    begin
      AText := '';
      Exit;
    end;
    for K := 1 to Need do
    begin
      B := ABytes[I + K];
      if (B and $C0) <> $80 then
      begin
        AText := '';
        Exit;
      end;
      CP := (CP shl 6) or (B and $3F);
    end;
    if (CP < MinCP) or (CP > $10FFFF) or ((CP >= $D800) and (CP <= $DFFF)) then
    begin
      AText := '';
      Exit;
    end;
    if CP >= $10000 then
    begin
      Dec(CP, $10000);
      Inc(OutIdx);
      AText[OutIdx] := WideChar($D800 or (CP shr 10));
      Inc(OutIdx);
      AText[OutIdx] := WideChar($DC00 or (CP and $3FF));
    end
    else
    begin
      Inc(OutIdx);
      AText[OutIdx] := WideChar(CP);
    end;
    Inc(I, Need + 1);
  end;
  SetLength(AText, OutIdx);
  Result := True;
end;

function ReadSourceFile(const AFileName: UnicodeString;
  out AInfo: TFileEncodingInfo): UnicodeString;
var
  Stream: TFileStream;
  StreamOwner: specialize TOwned<TFileStream>;
  RawBytes: TBytes;
  PrefixLen: Integer = 0;
  BodyBytes: TBytes;
  DecodedText: UnicodeString = '';
begin
  AInfo := DefaultEncodingInfo;
  RawBytes := nil;
  Stream := StreamOwner.Own(TFileStream.Create(string(UTF8Encode(AFileName)),
    fmOpenRead or fmShareDenyWrite));
  SetLength(RawBytes, Stream.Size);
  if Stream.Size > 0 then
    Stream.ReadBuffer(RawBytes[0], Stream.Size);
  { Closed before the decoding below, which can take a while. }
  StreamOwner.FreeInstance;

  AInfo.Bom := DetectBom(RawBytes, PrefixLen);
  BodyBytes := Copy(RawBytes, PrefixLen, Length(RawBytes) - PrefixLen);

  case AInfo.Bom of
    bomUtf16LE, bomUtf16BE:
      begin
        if Odd(Length(BodyBytes)) then
          raise Exception.Create('the file has a UTF-16 byte-order mark but an odd number of '
            + 'bytes, so it cannot be read back faithfully; it was left alone');
        SetLength(DecodedText, Length(BodyBytes) div 2);
        if Length(DecodedText) > 0 then
          Move(BodyBytes[0], DecodedText[1], Length(BodyBytes));
        { Byte-swap BE into native UTF-16LE UnicodeString storage. }
        if AInfo.Bom = bomUtf16BE then
          SwapByteOrderString(DecodedText, DecodedText, Length(DecodedText));
      end;
  else
    { bomUtf8 or bomNone: UTF-8 if (and only if) the bytes really are
      well-formed UTF-8; otherwise a legacy 8-bit code page, read one
      character per byte so every byte is written back unchanged. }
    if not TryDecodeUtf8Strict(BodyBytes, DecodedText) then
    begin
      AInfo.Legacy8Bit := True;
      DecodedText := DecodeLegacy8Bit(BodyBytes);
    end;
  end;

  AInfo.Eol := DetectDominantEol(DecodedText);
  Result := NormalizeToLF(DecodedText);
end;

procedure UnblockFileWrites;
begin
  LeaveCriticalSection(FileWriteLock);
end;

procedure WriteSourceFile(const AFileName: UnicodeString; const AContent: UnicodeString;
  const AInfo: TFileEncodingInfo);
var
  Stream: TFileStream;
  StreamOwner: specialize TOwned<TFileStream>;
  OutText: UnicodeString = '';
  BodyBytes: TBytes;
  BomBytes: TBytes;
begin
  BodyBytes := nil;
  BomBytes := nil;
  if AInfo.Eol = eolCRLF then
    OutText := UnicodeStringReplace(AContent, #10, #13#10, [rfReplaceAll])
  else
    OutText := AContent;

  { Build the complete byte image first: if any character cannot be
    represented, the exception is raised before the output file is
    created (or an existing one truncated). }
  case AInfo.Bom of
    bomUtf16LE, bomUtf16BE:
      begin
        SetLength(BomBytes, 2);
        if AInfo.Bom = bomUtf16LE then
        begin
          BomBytes[0] := $FF;
          BomBytes[1] := $FE;
        end
        else
        begin
          BomBytes[0] := $FE;
          BomBytes[1] := $FF;
        end;
        SetLength(BodyBytes, Length(OutText) * 2);
        if Length(OutText) > 0 then
          Move(OutText[1], BodyBytes[0], Length(BodyBytes));
        if AInfo.Bom = bomUtf16BE then
          SwapByteOrderBytes(BodyBytes);
      end;
  else
    if AInfo.Bom = bomUtf8 then
    begin
      SetLength(BomBytes, 3);
      BomBytes[0] := $EF;
      BomBytes[1] := $BB;
      BomBytes[2] := $BF;
    end;
    { A legacy-8-bit file goes back out byte for byte in its own code
      page; everything else as UTF-8 (with or without the BOM it had). }
    if AInfo.Legacy8Bit then
      BodyBytes := EncodeLegacy8Bit(OutText)
    else
      BodyBytes := EncodeUtf8(OutText);
  end;

  BlockFileWrites;
  try
    Stream := StreamOwner.Own(TFileStream.Create(string(UTF8Encode(AFileName)), fmCreate));
    if Length(BomBytes) > 0 then
      Stream.WriteBuffer(BomBytes[0], Length(BomBytes));
    if Length(BodyBytes) > 0 then
      Stream.WriteBuffer(BodyBytes[0], Length(BodyBytes));
  finally
    { Closed here, not at the end of the routine: the file must not be
      open once writes are unblocked. }
    StreamOwner.FreeInstance;
    UnblockFileWrites;
  end;
end;

initialization
  InitCriticalSection(FileWriteLock);

finalization
  DoneCriticalSection(FileWriteLock);

end.
