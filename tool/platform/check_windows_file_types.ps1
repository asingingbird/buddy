$ErrorActionPreference = 'Stop'
$root = 'HKCU:\Software\BuddyFileTypesTest-' + [guid]::NewGuid().ToString('N')
$executable = Join-Path $env:TEMP ('buddy-file-types-' + [guid]::NewGuid().ToString('N') + '.exe')
try {
  New-Item -ItemType File -Path $executable | Out-Null
  New-Item -Path $root | Out-Null
  New-Item -Path "$root\.bbk" | Out-Null
  New-ItemProperty -Path "$root\.bbk" -Name Sentinel -Value 'keep me' | Out-Null
  New-Item -Path "$root\.bbk\OpenWithProgids" | Out-Null
  New-ItemProperty -Path "$root\.bbk\OpenWithProgids" -Name 'other.application' -Value '' | Out-Null
  New-Item -Path "$root\io.github.asingingbird.buddy.backup" | Out-Null
  New-Item -Path "$root\io.github.asingingbird.buddy.backup\shell" | Out-Null
  New-Item -Path "$root\io.github.asingingbird.buddy.backup\shell\open" | Out-Null
  New-Item -Path "$root\io.github.asingingbird.buddy.backup\shell\open\command" | Out-Null
  New-ItemProperty -Path "$root\io.github.asingingbird.buddy.backup\shell\open\command" -Name Sentinel -Value 'keep command metadata' | Out-Null
  # An extension another app owns, as Notepad owns .txt.
  New-Item -Path "$root\.txt" -Value 'txtfile' | Out-Null
  New-Item -Path "$root\.txt\OpenWithProgids" | Out-Null
  New-ItemProperty -Path "$root\.txt\OpenWithProgids" -Name 'other.editor' -Value '' | Out-Null
  $script = Join-Path $PSScriptRoot '..\..\windows\register_file_types.ps1'
  # The first pass also covers fresh nested parents; the second is a re-register.
  1..2 | ForEach-Object { & $script -Executable $executable -RegistryRoot $root }
  if ((Get-ItemProperty -Path "$root\.bbk").Sentinel -ne 'keep me') { throw 'Extension metadata lost' }
  if (!(Get-ItemProperty -Path "$root\.bbk\OpenWithProgids").PSObject.Properties['other.application']) { throw 'OpenWithProgids lost' }
  if ((Get-ItemProperty -Path "$root\io.github.asingingbird.buddy.backup\shell\open\command").Sentinel -ne 'keep command metadata') { throw 'Command metadata lost' }
  foreach ($pair in @(@('.bbk', 'backup'), @('.bs', 'share'))) {
    $identifier = 'io.github.asingingbird.buddy.' + $pair[1]
    if ((Get-Item -Path "$root\$($pair[0])").GetValue('') -ne $identifier) { throw 'Association missing' }
    if ((Get-Item -Path "$root\$identifier\shell\open\command").GetValue('') -ne ('"' + $executable + '" "%1"')) { throw 'Open command incorrect' }
  }
  foreach ($pair in @(@('.md', 'share'), @('.markdown', 'share'), @('.txt', 'share'), @('.json', 'share'))) {
    $identifier = 'io.github.asingingbird.buddy.' + $pair[1]
    if (!(Get-ItemProperty -Path "$root\$($pair[0])\OpenWithProgids").PSObject.Properties[$identifier]) { throw 'Open with entry missing' }
    $default = if ($pair[0] -eq '.txt') { 'txtfile' } else { $null }
    if ((Get-Item -Path "$root\$($pair[0])").GetValue('') -ne $default) { throw 'Buddy became the default app' }
  }
  if (!(Get-ItemProperty -Path "$root\.txt\OpenWithProgids").PSObject.Properties['other.editor']) { throw 'Other Open with entry lost' }
  Write-Output 'File registration preserves existing metadata, creates missing parents, and lists Buddy in Open with without taking a default.'
} finally {
  if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse }
  if (Test-Path -LiteralPath $executable) { Remove-Item -LiteralPath $executable }
}
