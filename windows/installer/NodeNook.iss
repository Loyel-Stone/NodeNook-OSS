#ifndef AppVersion
  #define AppVersion "2.0.0"
#endif
#ifndef AppArch
  #define AppArch "x64"
#endif
#ifndef SourceDir
  #define SourceDir "..\dist\win-x64"
#endif

[Setup]
AppId={{8E7D2B19-6D3A-4E6E-B84C-7E8A2F4D9C10}
AppName=NodeNook
AppVersion={#AppVersion}
AppPublisher=Loyel-Stone
AppPublisherURL=https://github.com/Loyel-Stone/NodeNook-OSS
DefaultDirName={autopf}\NodeNook
DefaultGroupName=NodeNook
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
LicenseFile=..\LICENSE
SetupIconFile=..\src\NodeNook.App\Assets\NodeNook.ico
UninstallDisplayIcon={app}\NodeNook.exe
OutputDir=..\dist\installer
OutputBaseFilename=NodeNook-Setup-{#AppVersion}-{#AppArch}
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
#if AppArch == "arm64"
ArchitecturesAllowed=arm64
ArchitecturesInstallIn64BitMode=arm64
#else
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
#endif

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\NodeNook"; Filename: "{app}\NodeNook.exe"
Name: "{autodesktop}\NodeNook"; Filename: "{app}\NodeNook.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\NodeNook.exe"; Description: "{cm:LaunchProgram,NodeNook}"; Flags: nowait postinstall skipifsilent
