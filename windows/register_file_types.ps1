param(
  [Parameter(Mandatory=$true)][string]$Executable,
  [string]$RegistryRoot = 'HKCU:\Software\Classes'
)
$Executable = (Resolve-Path $Executable).Path
# Buddy's own kinds: Buddy is their default app.
$types = @{
  '.bbk' = 'io.github.asingingbird.buddy.backup'
  '.bs' = 'io.github.asingingbird.buddy.share'
}
# Skills and agents in common formats: Buddy joins their Open with list through
# its share ProgID (registered above with its open command) and never becomes
# their default app.
$openWith = @{
  '.md' = 'io.github.asingingbird.buddy.share'
  '.markdown' = 'io.github.asingingbird.buddy.share'
  '.txt' = 'io.github.asingingbird.buddy.share'
  '.json' = 'io.github.asingingbird.buddy.share'
}

function Ensure-RegistryKey([string]$Path) {
  if (Test-Path -LiteralPath $Path) { return }
  $parent = Split-Path -Path $Path -Parent
  if ($parent) { Ensure-RegistryKey $parent }
  # New-Item -Force recreates registry keys and loses unrelated values.
  New-Item -Path $Path -ErrorAction Stop | Out-Null
}

foreach ($extension in $types.Keys) {
  $identifier = $types[$extension]
  $extensionKey = "$RegistryRoot\$extension"
  Ensure-RegistryKey $extensionKey
  Set-Item -Path $extensionKey -Value $identifier
  $commandKey = "$RegistryRoot\$identifier\shell\open\command"
  Ensure-RegistryKey $commandKey
  Set-Item -Path $commandKey -Value ('"' + $Executable + '" "%1"')
}

foreach ($extension in $openWith.Keys) {
  # Only Buddy's value under OpenWithProgids: the extension's default and other
  # apps' entries stay as they are.
  $progIdsKey = "$RegistryRoot\$extension\OpenWithProgids"
  Ensure-RegistryKey $progIdsKey
  Set-ItemProperty -Path $progIdsKey -Name $openWith[$extension] -Value ''
}
