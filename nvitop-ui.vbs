' nvitop-ui.vbs - launch the system-tray app with NO console window.
'
' Double-click this (or a shortcut pointing at it) to start the GPU dashboard.
' Resolves the repo from this file's own location, so it's path-portable - move
' the repo anywhere and it still works. Stop everything from the tray's Quit.
Set fso = CreateObject("Scripting.FileSystemObject")
repo = fso.GetParentFolderName(WScript.ScriptFullName)
cmd = "pwsh -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & repo & "\scripts\tray.ps1"""
' Run hidden (0), don't wait (False).
CreateObject("WScript.Shell").Run cmd, 0, False
