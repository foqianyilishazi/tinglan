; Inno Setup 6.3+, compile after flutter build windows --release.
#define Bundle "..\build\windows\x64\runner\Release"
#define Version GetFileVersion(Bundle + "\openm.exe")
#if !FileExists(Bundle + "\openm_core.dll") || !FileExists(Bundle + "\data\app.so") || !FileExists(Bundle + "\flutter_windows.dll")
  #error Missing native assets or Flutter release bundle
#endif
[Setup]
AppId=app.openm.openm
AppName=听澜
AppVersion={#Version}
VersionInfoVersion={#Version}
DefaultDirName={localappdata}\Programs\Tinglan
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir=..\build\installers
OutputBaseFilename=Tinglan-{#Version}-windows-x64-setup
SetupIconFile=..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\openm.exe
Compression=lzma2
SolidCompression=yes
[Files]
Source: "{#Bundle}\*"; DestDir: "{app}"; Flags: recursesubdirs createallsubdirs ignoreversion
[Icons]
Name: "{userprograms}\听澜"; Filename: "{app}\openm.exe"
