; Per-user installer, no administrator rights. Built by build.ps1, which passes Version, Stage and Dist.

[Setup]
AppId={{7B0C6D0E-3C55-4C0B-9C7A-2F4E6D1B8A53}
AppName=BloodFlow
AppVersion={#Version}
AppVerName=BloodFlow {#Version}
VersionInfoVersion={#Version}
DefaultDirName={localappdata}\Programs\BloodFlow
DisableProgramGroupPage=yes
DisableDirPage=auto
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.17763
LicenseFile={#Stage}\LICENSE.txt
SetupIconFile={#SourcePath}\..\..\assets\BloodFlow.ico
UninstallDisplayIcon={app}\BloodFlow.exe
OutputDir={#Dist}
OutputBaseFilename=BloodFlow-{#Version}-setup
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
; The lock BloodFlow holds while it runs: asks the user to quit it first.
AppMutex=Local\BloodFlow.Instance
CloseApplications=yes

[Files]
Source: "{#Stage}\*"; DestDir: "{app}"; Excludes: "BloodFlow.exe"; Flags: recursesubdirs ignoreversion
; Last, so that an installation that was cut off is tried again by the version that is there.
Source: "{#Stage}\BloodFlow.exe"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{autoprograms}\BloodFlow"; Filename: "{app}\BloodFlow.exe"

[Registry]
; The app writes this itself for "launch at login"; uninstalling must not leave it behind.
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: none; ValueName: "BloodFlow"; Flags: uninsdeletevalue dontcreatekey

[Run]
Filename: "{app}\BloodFlow.exe"; Description: "Start BloodFlow"; Flags: nowait postinstall skipifsilent

[Code]
{ The app updates itself by running this installer silently with /BLOODFLOWUPDATE=1, and then quits. Here: wait for
  that, keep a copy of the old files, bring them back when something goes wrong, and start the app again. }

const
  Lock = 'Local\BloodFlow.Instance';
  Longest = 120;

var
  Folder, Kept: String;
  Finished: Boolean;

function IsUpdate: Boolean;
begin
  Result := ExpandConstant('{param:BLOODFLOWUPDATE|0}') = '1';
end;

function InitializeSetup: Boolean;
var
  Waited: Integer;
begin
  Result := True;
  if not IsUpdate then exit;
  Waited := 0;
  while CheckForMutexes(Lock) and (Waited < Longest * 4) do begin
    Sleep(250);
    Waited := Waited + 1;
  end;
  { It has not quit after all, so it simply goes on as it is. }
  Result := not CheckForMutexes(Lock);
end;

{ Files only, one folder deep: that is all BloodFlow has. }
function CopyFiles(const Source, Target: String): Boolean;
var
  Found: TFindRec;
begin
  Result := ForceDirectories(Target);
  if Result and FindFirst(Source + '\*', Found) then
  try
    repeat
      if (Found.Attributes and FILE_ATTRIBUTE_DIRECTORY) = 0 then
        Result := FileCopy(Source + '\' + Found.Name, Target + '\' + Found.Name, False);
    until not Result or not FindNext(Found);
  finally
    FindClose(Found);
  end;
end;

function CopyApp(const Source, Target: String): Boolean;
begin
  Result := CopyFiles(Source + '\models', Target + '\models') and CopyFiles(Source + '\fonts', Target + '\fonts')
    and CopyFiles(Source + '\licenses', Target + '\licenses')
    and FileCopy(Source + '\bloodflow-clean.exe', Target + '\bloodflow-clean.exe', False)
    and FileCopy(Source + '\BloodFlow.exe', Target + '\BloodFlow.exe', False);
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  Code: Integer;
begin
  Result := '';
  if not IsUpdate then exit;
  Folder := ExpandConstant('{app}');
  { Copies that serve an AI assistant hold the file; the assistant starts them again. }
  Exec(ExpandConstant('{sys}\taskkill.exe'), '/F /IM BloodFlow.exe', '', SW_HIDE, ewWaitUntilTerminated, Code);
  Exec(ExpandConstant('{sys}\taskkill.exe'), '/F /IM bloodflow-clean.exe', '', SW_HIDE, ewWaitUntilTerminated, Code);
  Sleep(500);
  if CopyApp(Folder, ExpandConstant('{tmp}\before')) then
    Kept := ExpandConstant('{tmp}\before')
  else
    Result := 'The files of the old version could not be put aside.';
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep = ssPostInstall then Finished := True;
end;

procedure DeinitializeSetup;
var
  Code: Integer;
begin
  if Folder = '' then exit;
  if not Finished and (Kept <> '') then begin
    Log('Not finished: the old version comes back.');
    if not CopyApp(Kept, Folder) then Log('Some of its files could not be written.');
  end;
  Exec(Folder + '\BloodFlow.exe', '', Folder, SW_SHOWNORMAL, ewNoWait, Code);
end;
