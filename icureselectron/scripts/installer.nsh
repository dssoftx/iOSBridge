; scripts/installer.nsh
; Custom NSIS hooks for iOSBridge.
; All native tools now ship inside the app (resources\bin), so nothing is
; copied to C:\iCures any more. Uninstall just cleans up the legacy
; dependency folder left behind by older versions.

!macro customUninstall
  RMDir /r "C:\iCures\Dependencies"
!macroend
