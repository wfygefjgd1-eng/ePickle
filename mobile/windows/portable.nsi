Unicode true
Icon "runner\resources\app_icon.ico"
Name "GaN"
OutFile "GaN-Windows-x64.exe"
RequestExecutionLevel user
SilentInstall silent
SetCompressor /SOLID lzma
Section
  InitPluginsDir
  SetOutPath "$PLUGINSDIR"
  File /r "..\build\windows\x64\runner\Release\*.*"
  ExecWait '"$PLUGINSDIR\GaN.exe"'
SectionEnd
