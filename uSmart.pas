{ uSmart.pas
  Frees objects without a try..finally around their use: a record that
  the compiler finalizes on every way out of a routine, including an
  exception. }
unit uSmart;

{$mode objfpc}{$H+}{$J-}
{$MODESWITCH ADVANCEDRECORDS}

interface

type
  { Frees the object it is given when it goes out of scope, however the
    routine is left:
      List := ListOwner.Own(TStringList.Create);
    Several of these in one routine are freed in no particular order:
    where the order matters, call FreeInstance. Never copy one that
    holds an object -- both copies would free it. }
  generic TOwned<T: class> = record
  private
    FInstance: T;

  public
    class operator Finalize(var ARecord: TOwned);
    class operator Initialize(var ARecord: TOwned);
    { Frees the object before the end of the scope. Safe to call twice. }
    procedure FreeInstance;
    { Returns AValue, which may be nil. Frees what was held before. }
    function Own(AValue: T): T;
  end;

implementation

uses
  SysUtils;

class operator TOwned.Finalize(var ARecord: TOwned);
begin
  ARecord.FreeInstance;
end;

procedure TOwned.FreeInstance;
begin
  FreeAndNil(FInstance);
end;

class operator TOwned.Initialize(var ARecord: TOwned);
begin
  ARecord.FInstance := nil;
end;

function TOwned.Own(AValue: T): T;
begin
  if FInstance <> AValue then
    FreeInstance;
  FInstance := AValue;
  Result := AValue;
end;

end.
