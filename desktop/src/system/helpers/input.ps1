# Starts input.cs, which moves the mouse and types on Windows. Fixed text: nothing is put into it, and it takes no arguments.
$ErrorActionPreference = 'Stop'
Add-Type -LiteralPath (Join-Path $PSScriptRoot 'input.cs') -IgnoreWarnings
[Novrin.Input]::Run()
