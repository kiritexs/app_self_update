; Per-user installer for the self-update example, compiled by
; tool/build_release.ps1 with /DAppVersion=<version>. It follows
; app_self_update's Inno Setup contract (the package README): per user,
; waits for the running app, reopens it after a silent update.

#ifndef AppVersion
  #define AppVersion "1.0.0"
#endif

#define AppName "Self-update example"
#define AppExe "app_self_update_example.exe"

[Setup]
AppId={{4C0E5B7A-2F7D-4E39-9B61-6A3E1F2C8D54}
AppName={#AppName}
AppVersion={#AppVersion}
AppPublisher=Self-update example
DefaultDirName={autopf}\SelfUpdateExample
DisableProgramGroupPage=yes
DisableDirPage=yes
PrivilegesRequired=lowest
OutputBaseFilename=SelfUpdateExample-Setup-{#AppVersion}
Compression=lzma2
SolidCompression=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
UninstallDisplayIcon={app}\{#AppExe}
; The app's own wait below handles a running copy.
CloseApplications=no

[Files]
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\{#AppName}"; Filename: "{app}\{#AppExe}"

[Run]
Filename: "{app}\{#AppExe}"; Description: "Open {#AppName}"; Flags: nowait postinstall skipifsilent
Filename: "{app}\{#AppExe}"; Flags: nowait; Check: ShouldRelaunch

[Code]
function HasSwitch(const Name: String): Boolean;
var I: Integer;
begin
  Result := False;
  for I := 1 to ParamCount do
    if CompareText(ParamStr(I), Name) = 0 then Result := True;
end;

function ShouldRelaunch: Boolean;
begin
  Result := HasSwitch('/UPDATE') and not HasSwitch('/NORELAUNCH');
end;

function InitializeSetup: Boolean;
var Waited: Integer;
begin
  Result := True;
  // The app holds this mutex while it runs (windows/runner/main.cpp).
  if HasSwitch('/UPDATE') then
  begin
    // The app is quitting to update: wait up to 30 seconds.
    Waited := 0;
    while CheckForMutexes('AppSelfUpdateExample.SingleInstance') do
    begin
      if Waited >= 60 then begin Result := False; Exit; end;
      Sleep(500);
      Waited := Waited + 1;
    end;
  end
  else
    // Run by hand: ask the person to close it.
    while CheckForMutexes('AppSelfUpdateExample.SingleInstance') do
      if WizardSilent or (MsgBox('Close {#AppName}, then click OK.',
          mbError, MB_OKCANCEL) = IDCANCEL) then
      begin
        Result := False;
        Exit;
      end;
end;
