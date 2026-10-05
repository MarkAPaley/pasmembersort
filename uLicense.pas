{ uLicense.pas
  Copyright and license notices for pasmembersort: the full notice
  printed by --license, the short GNU-style notice that follows the
  version line in --version, and the bug-report footer of --help.
  Kept in one unit so the program's own notices, license.txt and the
  header at the top of each source file stay in step.

  pasmembersort - alphabetize FPC Object Pascal .pas files
  https://gitlab.com/MarkAPaley/pasmembersort

  Copyright (C) 2026 Mark A. Paley

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.

  This program is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
  GNU General Public License for more details.

  You should have received a copy of the GNU General Public License
  along with this program; if not, see
  <https://www.gnu.org/licenses/old-licenses/gpl-2.0.html>. }
unit uLicense;

{$mode objfpc}{$H+}{$J-}

interface

{ All notice text is plain ASCII ("(C)", not the copyright sign), so it
  prints identically on every console and code page. }
const
  AppName = 'pasmembersort';
  AppTagline = 'alphabetize FPC Object Pascal .pas files';
  AppUrl = 'https://gitlab.com/MarkAPaley/pasmembersort';
  AppIssuesUrl = AppUrl + '/-/issues';
  AppCopyright = 'Copyright (C) 2026 Mark A. Paley';
  AppLicenseUrl = 'https://www.gnu.org/licenses/old-licenses/gpl-2.0.html';

{ Prints the closing lines of --help: where to report bugs, and the
  project's home page. }
procedure PrintHelpFooter;

{ Prints the full copyright and license notice (--license). }
procedure PrintLicense;

{ Prints the GNU-style short notice that follows the version line in
  --version: copyright, license, free software, no warranty. }
procedure PrintLicenseSummary;

implementation

procedure PrintHelpFooter;
begin
  WriteLn('Report bugs to: <' + AppIssuesUrl + '>');
  WriteLn(AppName + ' home page: <' + AppUrl + '>');
end;

procedure PrintLicense;
begin
  WriteLn(AppName + ' - ' + AppTagline);
  WriteLn(AppUrl);
  WriteLn('');
  WriteLn(AppCopyright);
  WriteLn('');
  WriteLn('This program is free software; you can redistribute it and/or modify');
  WriteLn('it under the terms of the GNU General Public License as published by');
  WriteLn('the Free Software Foundation; either version 2 of the License, or');
  WriteLn('(at your option) any later version.');
  WriteLn('');
  WriteLn('This program is distributed in the hope that it will be useful,');
  WriteLn('but WITHOUT ANY WARRANTY; without even the implied warranty of');
  WriteLn('MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the');
  WriteLn('GNU General Public License for more details.');
  WriteLn('');
  WriteLn('You should have received a copy of the GNU General Public License');
  WriteLn('along with this program; if not, see');
  WriteLn('<' + AppLicenseUrl + '>.');
  WriteLn('');
  WriteLn('Report bugs and questions at <' + AppIssuesUrl + '>.');
end;

procedure PrintLicenseSummary;
begin
  WriteLn(AppCopyright);
  WriteLn('License GPLv2+: GNU GPL version 2 or later <' + AppLicenseUrl + '>.');
  WriteLn('This is free software: you are free to change and redistribute it.');
  WriteLn('There is NO WARRANTY, to the extent permitted by law.');
end;

end.
