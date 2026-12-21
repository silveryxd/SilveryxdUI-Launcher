' ============================================================
'  SilveryxdUI Launcher - windowless entry point
'  Double-click "Play Azeroth Survivors.vbs" (this file).
'  This file itself never opens a window; it starts Launcher.ps1
'  with a hidden console so only the launcher window shows.
'  (Troubleshoot.cmd does the same thing with a visible console
'  window, which is handy for debugging.)
' ============================================================
Set fso = CreateObject("Scripting.FileSystemObject")
dir = fso.GetParentFolderName(WScript.ScriptFullName)
Set ws = CreateObject("WScript.Shell")
ws.Run "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & dir & "\Launcher.ps1""", 0, False
