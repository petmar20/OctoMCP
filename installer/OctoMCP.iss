; OctoMCP setup wizard. The release build passes AppVersion and Payload (the unzipped release folder).
; The wizard asks for the agent's key, runs install.ps1, and shows how to connect.

#ifndef AppVersion
  #define AppVersion "dev"
#endif
#ifndef Payload
  #define Payload "..\dist\OctoMCP"
#endif

[Setup]
AppId=OctoMCP
AppName=OctoMCP
AppVersion={#AppVersion}
AppVerName=OctoMCP {#AppVersion}
AppPublisher=petmar20
AppPublisherURL=https://github.com/petmar20/OctoMCP
DefaultDirName=C:\OctoMCP
DisableDirPage=yes
DisableProgramGroupPage=yes
DisableReadyPage=yes
PrivilegesRequired=admin
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
WizardStyle=modern
SetupIconFile=..\assets\octomcp.ico
UninstallDisplayIcon={app}\octomcp.ico
UninstallDisplayName=OctoMCP
OutputBaseFilename=OctoMCP-Setup-{#AppVersion}
Compression=lzma2
SolidCompression=yes

[Files]
; Unpacked to a temporary folder; install.ps1 puts everything in place.
Source: "{#Payload}\*"; DestDir: "{tmp}\payload"; Flags: recursesubdirs createallsubdirs

[Run]
Filename: "powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File ""{app}\tray.ps1"""; \
  Description: "Show OctoMCP in the system tray"; Flags: postinstall nowait runhidden runasoriginaluser; Check: SetupSucceeded

[UninstallRun]
Filename: "powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -File ""{app}\uninstall.ps1"""; \
  Flags: runhidden waituntilterminated; RunOnceId: "OctoMCPUninstall"

[Code]
var
  KeyPage: TWizardPage;
  KeyMemo: TNewMemo;
  AccountEdit: TNewEdit;
  DetailsPage: TOutputMsgMemoWizardPage;
  Succeeded: Boolean;

function SetupSucceeded: Boolean;
begin
  Result := Succeeded;
end;

// Puts the key on one line, since pasting from a terminal can break it up.
function CleanKey(Text: String): String;
begin
  Result := Text;
  StringChangeEx(Result, #13, ' ', True);
  StringChangeEx(Result, #10, ' ', True);
  Result := Trim(Result);
end;

function LooksLikeKey(Key: String): Boolean;
begin
  Result := (Pos('ssh-', Key) = 1) or (Pos('ecdsa-', Key) = 1) or (Pos('sk-', Key) = 1);
end;

procedure OpenKeyFileClick(Sender: TObject);
var
  FileName: String;
  Contents: AnsiString;
begin
  FileName := '';
  if GetOpenFileName('Open the public key', FileName, '', 'Public keys (*.pub)|*.pub|All files (*.*)|*.*', 'pub') then
    if LoadStringFromFile(FileName, Contents) then
      KeyMemo.Text := CleanKey(String(Contents));
end;

function AddLabel(Page: TWizardPage; Caption: String; Top: Integer): TNewStaticText;
begin
  Result := TNewStaticText.Create(Page);
  Result.Parent := Page.Surface;
  Result.Caption := Caption;
  Result.Top := Top;
  Result.Width := Page.SurfaceWidth;
  Result.WordWrap := True;
  Result.AutoSize := True;
end;

procedure InitializeWizard;
var
  Hint, AccountLabel: TNewStaticText;
  OpenButton: TNewButton;
begin
  KeyPage := CreateCustomPage(wpWelcome, 'Agent key', 'Choose which SSH key can connect to this computer.');

  Hint := AddLabel(KeyPage,
    'Paste the public key of the computer the agent runs on. To show it, run this on that computer:' + #13#10 +
    'type %USERPROFILE%\.ssh\id_ed25519.pub', 0);

  KeyMemo := TNewMemo.Create(KeyPage);
  KeyMemo.Parent := KeyPage.Surface;
  KeyMemo.Top := Hint.Top + Hint.Height + ScaleY(8);
  KeyMemo.Width := KeyPage.SurfaceWidth;
  KeyMemo.Height := ScaleY(64);
  KeyMemo.ScrollBars := ssVertical;
  KeyMemo.WordWrap := True;

  OpenButton := TNewButton.Create(KeyPage);
  OpenButton.Parent := KeyPage.Surface;
  OpenButton.Caption := 'Open a .pub file...';
  OpenButton.Top := KeyMemo.Top + KeyMemo.Height + ScaleY(6);
  OpenButton.Width := ScaleX(130);
  OpenButton.Height := ScaleY(24);
  OpenButton.OnClick := @OpenKeyFileClick;

  AccountLabel := AddLabel(KeyPage, 'Windows account the agent signs in as:', OpenButton.Top + OpenButton.Height + ScaleY(16));

  AccountEdit := TNewEdit.Create(KeyPage);
  AccountEdit.Parent := KeyPage.Surface;
  AccountEdit.Top := AccountLabel.Top + AccountLabel.Height + ScaleY(4);
  AccountEdit.Width := ScaleX(220);
  AccountEdit.Text := GetUserNameString;

  DetailsPage := CreateOutputMsgMemoPage(wpInstalling, 'Connect the agent',
    'Run these on the computer the agent runs on.',
    'You can see this again from the OctoMCP tray icon: How to connect.', '');
end;

function NextButtonClick(CurPageID: Integer): Boolean;
begin
  Result := True;
  if CurPageID = KeyPage.ID then
  begin
    if not LooksLikeKey(CleanKey(KeyMemo.Text)) then
    begin
      MsgBox('That doesn''t look like an SSH public key. It starts with ssh-ed25519 or ssh-rsa.', mbError, MB_OK);
      Result := False;
    end
    else if Trim(AccountEdit.Text) = '' then
    begin
      MsgBox('Enter the Windows account the agent signs in as.', mbError, MB_OK);
      Result := False;
    end;
  end;
end;

function Quoted(Text: String): String;
begin
  Result := Text;
  StringChangeEx(Result, '''', '''''', True);
  Result := '''' + Result + '''';
end;

procedure RunInstallScript;
var
  KeyFile, LogFile, Command: String;
  ResultCode: Integer;
  Output, Details: AnsiString;
begin
  KeyFile := ExpandConstant('{tmp}\agent.pub');
  LogFile := ExpandConstant('{tmp}\install.log');
  SaveStringToFile(KeyFile, CleanKey(KeyMemo.Text), False);

  Command :=
    'try { & ' + Quoted(ExpandConstant('{tmp}\payload\install.ps1')) +
    ' -AuthorizedKey ' + Quoted(KeyFile) + ' -User ' + Quoted(Trim(AccountEdit.Text)) +
    ' *>&1 | Out-File -FilePath ' + Quoted(LogFile) + ' -Encoding ascii; exit 0 }' +
    ' catch { $_.Exception.Message | Out-File -FilePath ' + Quoted(LogFile) + ' -Encoding ascii -Append; exit 1 }';

  WizardForm.StatusLabel.Caption := 'Setting up OpenSSH, TightVNC and OctoMCP. This can take a few minutes...';
  Succeeded := Exec('powershell.exe', '-NoProfile -ExecutionPolicy Bypass -Command "' + Command + '"', '',
    SW_HIDE, ewWaitUntilTerminated, ResultCode) and (ResultCode = 0);

  if Succeeded and LoadStringFromFile(ExpandConstant('{commonappdata}\OctoMCP\connect.txt'), Details) then
    DetailsPage.RichEditViewer.Lines.Text := String(Details)
  else
  begin
    DetailsPage.Caption := 'Setup didn''t finish';
    DetailsPage.Description := 'Fix the problem below, then run setup again.';
    DetailsPage.SubCaptionLabel.Caption := '';
    if LoadStringFromFile(LogFile, Output) then
      DetailsPage.RichEditViewer.Lines.Text := String(Output)
    else
      DetailsPage.RichEditViewer.Lines.Text := 'PowerShell couldn''t run the setup script.';
  end;
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep = ssPostInstall then
    RunInstallScript;
end;
