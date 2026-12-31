; SPDX-License-Identifier: GPL-3.0-or-later
; makensis -DVERSION=… -DSOURCE=<folder from bundle.py> -DOUTPUT=<setup.exe> installer.nsi
Unicode true
!include "MUI2.nsh"
!include "x64.nsh"
!define KEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\CrimsonUSBWriter"
Name "Crimson USB Writer"
OutFile "${OUTPUT}"
InstallDir "$PROGRAMFILES64\Crimson USB Writer"
RequestExecutionLevel admin
SetCompressor /SOLID lzma
!define MUI_ICON "app.ico"
!insertmacro MUI_PAGE_INSTFILES
!define MUI_FINISHPAGE_RUN "$INSTDIR\crimson-usb-writer.exe"
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "English"

Function .onInit
  ${IfNot} ${RunningX64}
    MessageBox MB_OK "Crimson USB Writer needs 64-bit Windows 10 or later."
    Abort
  ${EndIf}
  SetRegView 64
  SetShellVarContext all
FunctionEnd
Function un.onInit
  SetRegView 64
  SetShellVarContext all
FunctionEnd

; The folder is fixed, so removing it can only remove this program.
Section
  RMDir /r "$PROGRAMFILES64\Crimson USB Writer"
  SetOutPath "$INSTDIR"
  File /r "${SOURCE}/*"
  WriteUninstaller "$INSTDIR\uninstall.exe"
  CreateShortcut "$SMPROGRAMS\Crimson USB Writer.lnk" "$INSTDIR\crimson-usb-writer.exe"
  WriteRegStr HKLM "${KEY}" "DisplayName" "Crimson USB Writer"
  WriteRegStr HKLM "${KEY}" "DisplayVersion" "${VERSION}"
  WriteRegStr HKLM "${KEY}" "DisplayIcon" "$INSTDIR\crimson-usb-writer.exe"
  WriteRegStr HKLM "${KEY}" "UninstallString" '"$INSTDIR\uninstall.exe"'
SectionEnd

Section "Uninstall"
  RMDir /r "$PROGRAMFILES64\Crimson USB Writer"
  Delete "$SMPROGRAMS\Crimson USB Writer.lnk"
  DeleteRegKey HKLM "${KEY}"
SectionEnd
