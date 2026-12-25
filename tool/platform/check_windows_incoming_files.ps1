# Run from a Visual Studio Developer PowerShell; no Buddy/user files are opened.
$ErrorActionPreference = 'Stop'
$root = Join-Path $env:TEMP ('buddy-incoming-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $root | Out-Null
try {
  $source = Join-Path $PSScriptRoot '..\..\windows\runner\tests\incoming_file_startup_test.cpp'
  & cl.exe /nologo /EHsc /std:c++17 $source "/Fo$root\test.obj" "/Fe$root\test.exe" /link user32.lib
  if ($LASTEXITCODE -ne 0) { throw 'Native incoming-file regression failed to compile' }
  & "$root\test.exe"
  if ($LASTEXITCODE -ne 0) { throw 'Native incoming-file regression failed' }
  Write-Output 'Native inbox and delayed-window forwarding pass.'
} finally {
  Remove-Item -LiteralPath $root -Recurse
}
