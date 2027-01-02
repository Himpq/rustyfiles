param()
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
if ($env:GITHUB_ACTIONS -cne 'true' -or $env:RUNNER_ENVIRONMENT -cne 'github-hosted' -or $env:GITHUB_REPOSITORY -cne 'Himpq/rustyfiles' -or $env:GITHUB_REF -cne 'refs/heads/automation') { throw 'This test may only run on the disposable GitHub-hosted Windows runner' }
$base = Join-Path $env:RUNNER_TEMP ('rf-candidate-acceptance-' + $env:GITHUB_RUN_ID)
if (Test-Path -LiteralPath $base) { throw 'Test root already exists' }
$new = New-Item -ItemType Directory -Path (Join-Path $base 'candidate') -Force
$old = New-Item -ItemType Directory -Path (Join-Path $base 'official-old') -Force
$officialSame = New-Item -ItemType Directory -Path (Join-Path $base 'official-same') -Force
$install = Join-Path $base 'install'
$config = New-Item -ItemType Directory -Path (Join-Path $base 'settings') -Force
$env:RUSTYFILES_CONFIG_DIR = $config.FullName
$sentinel = Join-Path $config.FullName 'retained-test-state.txt'
Set-Content -LiteralPath $sentinel -Value 'synthetic state outside current directory'
$sentinelHash = (Get-FileHash -LiteralPath $sentinel -Algorithm SHA256).Hash
$fullName = 'rustyfiles-1.3.6-beta.4-full.nupkg'
$oldFullName = 'rustyfiles-1.3.5-full.nupkg'
$full = Join-Path $new.FullName $fullName
$oldFull = Join-Path $old.FullName $oldFullName
$oldSetup = Join-Path $old.FullName 'rustyfiles-win-Setup.exe'
$sameFull = Join-Path $officialSame.FullName $fullName
$sourceSha = 'ec3adf1334ac05b12a4c2baed4990ca429f06c43'
function Assert-Hash($File,$Hash,$Size) {
  $f=Get-Item -LiteralPath $File
  if ($f.Length -ne $Size -or (Get-FileHash -LiteralPath $File -Algorithm SHA256).Hash -ine $Hash) { throw "Hash/size mismatch: $($f.Name)" }
}
function Check-Gh([string]$Expected) {
  if ($LASTEXITCODE -ne 0) { throw "GitHub CLI failed: $Expected" }
}
function Test-ForkAttestation([string]$File,[bool]$Accept) {
  & gh attestation verify $File --repo Himpq/rustyfiles --signer-workflow Himpq/rustyfiles/.github/workflows/candidate.yml --source-ref refs/heads/automation --source-digest $sourceSha --deny-self-hosted-runners
  $ok = $LASTEXITCODE -eq 0
  if ($ok -ne $Accept) { throw "Unexpected attestation result: $(Split-Path $File -Leaf)" }
}
& gh release download candidate-v1.3.6-beta.4 --repo Himpq/rustyfiles --dir $new.FullName --pattern $fullName --pattern 'releases.win.json' --pattern 'source-provenance.json'
Check-Gh 'candidate draft download'
& gh release download v1.3.5 --repo gelenmedya/rustyfiles --dir $old.FullName --pattern $oldFullName --pattern 'rustyfiles-win-Setup.exe'
Check-Gh 'official prior release'
& gh release download v1.3.6-beta.4 --repo gelenmedya/rustyfiles --dir $officialSame.FullName --pattern $fullName
Check-Gh 'official same version cache fixture'
Assert-Hash $full '356105522f4653aabd11f2ba82beef60cc41cc3dcb2cb51b8556e2b9536f430c' 51114172
Assert-Hash (Join-Path $new.FullName 'releases.win.json') '2c0b2011a3d97b99afe882f527b28c1b93cb676b9a32ac724bb9c2c0a59aac25' 268
Assert-Hash (Join-Path $new.FullName 'source-provenance.json') '97aa9dccf47c26469c979f3f01f5e426ac64c42e9b784d7de857d5d64d5b6e10' 366
Assert-Hash $oldFull '7e5d37d112e611f3d85892f606a03e7f5ee89a6649a85c0124fca53a6f15a689' 48950242
Assert-Hash $oldSetup 'a5d15f64d6b2fc692d145aa2e6d9f44713c93ccb385b381b142581f406d195a9' 56845794
Assert-Hash $sameFull '07d3c746fe0aa3a47f456837047300c63951c82f89acbf6e3c0f0a16de84cd0e' 50784905
Test-ForkAttestation $full $true
Test-ForkAttestation (Join-Path $new.FullName 'releases.win.json') $true
Test-ForkAttestation (Join-Path $new.FullName 'source-provenance.json') $true
Test-ForkAttestation $sameFull $false
$feed = Get-Content (Join-Path $new.FullName 'releases.win.json') -Raw | ConvertFrom-Json
$asset = @($feed.Assets | Where-Object { $_.PackageId -ceq 'rustyfiles' -and $_.Type -ieq 'Full' -and $_.Version -ceq '1.3.6-beta.4' -and $_.FileName -ceq $fullName })
if ($asset.Count -ne 1) { throw 'Incorrect feed asset' }
Assert-Hash $full $asset[0].SHA256 $asset[0].Size
Add-Type -AssemblyName System.IO.Compression.FileSystem
function Get-PkgIdentity([string]$Package,[string]$Version) {
  $zip = [IO.Compression.ZipFile]::OpenRead($Package)
  try {
    $reader = [IO.StreamReader]::new($zip.GetEntry('rustyfiles.nuspec').Open())
    try { [xml]$manifest=$reader.ReadToEnd() } finally { $reader.Dispose() }
    $m=$manifest.package.metadata
    if ($m.id -cne 'rustyfiles' -or $m.version -cne $Version -or $m.channel -cne 'win' -or $m.rid -cne 'win-x64' -or $m.machineArchitecture -cne 'x64' -or $m.mainExe -cne 'rustyfiles.exe') { throw 'Incorrect package manifest' }
    $stream=$zip.GetEntry('lib/app/rustyfiles.exe').Open()
    try { return (Get-FileHash -InputStream $stream -Algorithm SHA256).Hash } finally { $stream.Dispose() }
  } finally { $zip.Dispose() }
}
$oldExeHash=Get-PkgIdentity $oldFull '1.3.5'
$newExeHash=Get-PkgIdentity $full '1.3.6-beta.4'
$null=Get-PkgIdentity $sameFull '1.3.6-beta.4'
Write-Host "PACKAGE_BINDING_PASS: oldExe=$oldExeHash newExe=$newExeHash"
# All executable processes below are confined to a brand-new GitHub-hosted VM and a dedicated test installation.
# Do not pass the read-only credential to applications.
Remove-Item Env:GH_TOKEN -ErrorAction SilentlyContinue
Remove-Item Env:GITHUB_TOKEN -ErrorAction SilentlyContinue
function Run-Exe([string]$Exe,[string]$Args,[string]$Name) {
  $p=Start-Process -FilePath $Exe -ArgumentList $Args -WindowStyle Hidden -PassThru
  if (-not $p.WaitForExit(180000)) { throw "$Name timed out" }
  if ($p.ExitCode -ne 0) { throw "$Name exit $($p.ExitCode)" }
}
function Assert-Installed([string]$Version,[string]$Hash) {
  $manifest = Join-Path $install 'current\sq.version'
  $exe = Join-Path $install 'current\rustyfiles.exe'
  [xml]$xml=Get-Content -LiteralPath $manifest -Raw
  if ($xml.package.metadata.version -cne $Version -or (Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash -ine $Hash) { throw "Installed version/exe mismatch for $Version" }
  if ((Get-FileHash -LiteralPath $sentinel -Algorithm SHA256).Hash -ne $sentinelHash) { throw 'Synthetic external state changed' }
}
Run-Exe $oldSetup ('--silent --installto "' + $install + '"') 'baseline install'
Assert-Installed '1.3.5' $oldExeHash
Write-Host 'BASELINE_INSTALL_PASS'
$update=Join-Path $install 'Update.exe'
$packages=Join-Path $install 'packages'
New-Item -ItemType Directory -Path $packages -Force | Out-Null
$cached=Join-Path $packages $fullName
# Reproduce a same-name same-version legacy cache collision. The old exact official bytes
# have already failed the pinned fork attestation; do not give them to Update.exe.
if(Test-Path -LiteralPath $cached){throw 'Unexpected preexisting cache in clean installation'}
Copy-Item -LiteralPath $sameFull -Destination $cached
if ((Get-FileHash -LiteralPath $cached -Algorithm SHA256).Hash -ieq $asset[0].SHA256) {throw 'Fixture did not simulate cache collision'}
Assert-Installed '1.3.5' $oldExeHash
$quarantine=Join-Path $base 'legacy-cache-quarantine.nupkg'
Move-Item -LiteralPath $cached -Destination $quarantine
Assert-Hash $quarantine '07d3c746fe0aa3a47f456837047300c63951c82f89acbf6e3c0f0a16de84cd0e' 50784905
Copy-Item -LiteralPath $full -Destination $cached
Assert-Hash $cached $asset[0].SHA256 $asset[0].Size
Write-Host 'LEGACY_CACHE_COLLISION_REJECT_AND_REPLACE_PASS (harness, not integrated client)'
function Apply-Full([string]$Package,[string]$Name) {
  $arg='--silent apply --rootDir "'+$install+'" --packageDir "'+$packages+'" --package "'+$Package+'" --norestart'
  Run-Exe $update $arg $Name
}
Apply-Full $cached 'apply genuine fork full package'
Assert-Installed '1.3.6-beta.4' $newExeHash
Write-Host 'GENUINE_FORK_UPDATE_PASS'
# Explicit, manual rollback fixture to a known-good pinned upstream artifact; automatic downgrade remains forbidden.
$originalCached=Join-Path $packages $oldFullName
if(Test-Path -LiteralPath $originalCached) { Assert-Hash $originalCached '7e5d37d112e611f3d85892f606a03e7f5ee89a6649a85c0124fca53a6f15a689' 48950242 } else { Copy-Item -LiteralPath $oldFull -Destination $originalCached }
Apply-Full $originalCached 'explicit rollback to pinned official full package'
Assert-Installed '1.3.5' $oldExeHash
Write-Host 'EXPLICIT_ROLLBACK_PASS (not automatic downgrade)'
Write-Host 'ISOLATED_ACCEPTANCE_PASS: package, cache collision, actual updater, rollback, external state unchanged'
