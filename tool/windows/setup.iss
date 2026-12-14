; Установщик «Замер полей» для Windows (Inno Setup 6). Собирается в GitHub Actions.
#define AppVer GetEnv("APP_VERSION")
#if AppVer == ""
  #define AppVer "0.0.0"
#endif

[Setup]
AppId={{8F2B6C1E-5B7A-4C1D-9E21-6A3F0B7C9D10}
AppName=Замер полей
AppVersion={#AppVer}
AppVerName=Замер полей {#AppVer}
AppPublisher=К(Ф)Х Осёнов
DefaultDirName={localappdata}\Programs\ZamerPoley
DefaultGroupName=Замер полей
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
OutputDir=..\..\dist
OutputBaseFilename=field-measure-setup
SetupIconFile=app_icon.ico
UninstallDisplayIcon={app}\Zamer poley.exe
UninstallDisplayName=Замер полей
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
CloseApplications=yes
RestartApplications=no

[Languages]
Name: "ru"; MessagesFile: "compiler:Languages\Russian.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Files]
Source: "..\..\ZamerPoley\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\Замер полей"; Filename: "{app}\Zamer poley.exe"
Name: "{autodesktop}\Замер полей"; Filename: "{app}\Zamer poley.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\Zamer poley.exe"; Description: "{cm:LaunchProgram,Замер полей}"; Flags: nowait postinstall skipifsilent
