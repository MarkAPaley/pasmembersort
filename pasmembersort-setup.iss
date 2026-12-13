; Inno Setup script for the pasmembersort Windows installer,
; pasmembersort-<version>-setup-win64.exe.
;
; Built by bundleme.sh (Inno Setup's ISCC.exe under Wine), which passes:
;   /DPasmVersion=<version>   the version resource of pasmembersort.exe
;   /DPasmExe=<file>          src\releases\pasmembersort.exe
;   /DPasmRoot=<folder>       src: license.txt, README.md
;   /DPasmIcon=<file>         optional: an .ico for the installer itself
; and /O, /F for the output folder and file name.
;
; pasmembersort is a console program, so the installer's real job is the
; PATH: it puts pasmembersort.exe in its own folder (Program Files, or
; %LOCALAPPDATA%\Programs for a per-user install) and adds that folder to
; the PATH -- the user's own, or the system's when installing for all
; users. Uninstalling (Settings > Apps) removes the folder from the PATH
; again. It installs for the current user by default (no administrator
; rights needed); the first page offers installing for all users instead.

#ifndef PasmVersion
  #error PasmVersion is not defined (run this through bundleme.sh)
#endif
#ifndef PasmExe
  #error PasmExe is not defined (run this through bundleme.sh)
#endif
#ifndef PasmRoot
  #error PasmRoot is not defined (run this through bundleme.sh)
#endif

[Setup]
; Never change AppId: it is how a newer installer finds the older install.
AppId={{6D1B3E52-8A4F-4C77-9E0B-2F5A7C9D41E8}
AppName=pasmembersort
AppVersion={#PasmVersion}
AppVerName=pasmembersort {#PasmVersion}
AppPublisher=Mark A Paley Software
AppPublisherURL=https://gitlab.com/MarkAPaley/pasmembersort
AppSupportURL=https://gitlab.com/MarkAPaley/pasmembersort/-/work_items
AppUpdatesURL=https://gitlab.com/MarkAPaley/pasmembersort/-/releases
VersionInfoVersion={#PasmVersion}
VersionInfoProductName=pasmembersort
VersionInfoDescription=pasmembersort setup
DefaultDirName={autopf}\pasmembersort
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
; Tells running programs (Explorer, new command prompts) that the PATH
; changed, after installing and after uninstalling.
ChangesEnvironment=yes
LicenseFile={#PasmRoot}\license.txt
#ifdef PasmIcon
SetupIconFile={#PasmIcon}
#endif
UninstallDisplayIcon={app}\pasmembersort.exe
UninstallDisplayName=pasmembersort {#PasmVersion}
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible

[Files]
Source: "{#PasmExe}"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#PasmRoot}\license.txt"; DestDir: "{app}\docs"
Source: "{#PasmRoot}\README.md"; DestDir: "{app}\docs"

[Messages]
FinishedLabel=Setup has installed [name] and added it to your PATH.%n%nOpen a new command prompt, PowerShell or Windows Terminal window and type%n%n    pasmembersort --help%n%nto start. (Windows that were already open don't see the new PATH.)

[Code]
const
  SystemEnvKey = 'SYSTEM\CurrentControlSet\Control\Session Manager\Environment';
  UserEnvKey = 'Environment';

{ The PATH this install changes: the system's when installing for all
  users, else the user's own. The uninstaller runs in the same mode as
  the install it removes, so it finds the same one. }
procedure GetEnvKey(var Root: Integer; var Key: string);
begin
  if IsAdminInstallMode then
  begin
    Root := HKEY_LOCAL_MACHINE;
    Key := SystemEnvKey;
  end
  else
  begin
    Root := HKEY_CURRENT_USER;
    Key := UserEnvKey;
  end;
end;

{ One PATH entry, normalized for comparing: no trailing backslash, upper
  case. }
function NormDir(const Dir: string): string;
begin
  Result := Uppercase(RemoveBackslashUnlessRoot(Trim(Dir)));
end;

{ Path with every entry equal to Dir taken out, and everything else
  kept as it was; Found tells whether Dir was there. }
function WithoutDir(Path: string; const Dir: string; var Found: Boolean): string;
var
  P: Integer;
  Entry: string;
  First: Boolean;
begin
  Result := '';
  Found := False;
  First := True;
  Path := Path + ';';
  while Path <> '' do
  begin
    P := Pos(';', Path);
    Entry := Copy(Path, 1, P - 1);
    Delete(Path, 1, P);
    if (Trim(Entry) <> '') and (NormDir(Entry) = NormDir(Dir)) then
    begin
      Found := True;
      Continue;
    end;
    if not First then
      Result := Result + ';';
    Result := Result + Entry;
    First := False;
  end;
end;

procedure AddAppToPath;
var
  Root: Integer;
  Key, Path, Dir, Rest: string;
  Found: Boolean;
begin
  GetEnvKey(Root, Key);
  Dir := ExpandConstant('{app}');
  if not RegQueryStringValue(Root, Key, 'Path', Path) then
    Path := '';
  Rest := WithoutDir(Path, Dir, Found);
  if Found then
    Exit;
  { Appended to the PATH exactly as it was, so nothing else in it changes. }
  if (Path <> '') and (Path[Length(Path)] <> ';') then
    Path := Path + ';';
  if not RegWriteExpandStringValue(Root, Key, 'Path', Path + Dir) then
    MsgBox('Could not add ' + Dir + ' to the PATH. Add it yourself to run pasmembersort from any folder.',
      mbError, MB_OK);
end;

procedure RemoveAppFromPath;
var
  Root: Integer;
  Key, Path, Dir, Rest: string;
  Found: Boolean;
begin
  GetEnvKey(Root, Key);
  Dir := ExpandConstant('{app}');
  if not RegQueryStringValue(Root, Key, 'Path', Path) then
    Exit;
  Rest := WithoutDir(Path, Dir, Found);
  if Found then
    RegWriteExpandStringValue(Root, Key, 'Path', Rest);
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep = ssPostInstall then
    AddAppToPath;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if CurUninstallStep = usPostUninstall then
    RemoveAppFromPath;
end;
