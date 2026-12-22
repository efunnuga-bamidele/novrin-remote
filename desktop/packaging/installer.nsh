; Removing the app also removes what it wrote for itself: starting with Windows, and opening novrinremote: links.
!macro customUnInstall
  ${ifNot} ${isUpdated}
    DeleteRegValue HKCU "Software\Microsoft\Windows\CurrentVersion\Run" "Novrin Remote"
    DeleteRegKey HKCU "Software\Classes\novrinremote"
  ${endIf}
!macroend
