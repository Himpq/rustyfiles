$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
if ($env:GITHUB_ACTIONS -cne 'true' -or $env:RUNNER_ENVIRONMENT -cne 'github-hosted' -or $env:GITHUB_REPOSITORY -cne 'Himpq/rustyfiles' -or $env:GITHUB_REF -cne 'refs/heads/automation') { throw 'Only disposable GitHub-hosted Windows runner allowed' }
if ($env:BASELINE_TAG -cnotmatch '^v(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(-beta\.(0|[1-9]\d*))?$' -or $env:RELEASE_VERSION -cnotmatch '^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(-beta\.(0|[1-9]\d*)(\.himpq\.[1-9]\d*)?)?$') { throw 'Invalid version input' }
$baselineVersion=$env:BASELINE_TAG.Substring(1)
$targetVersion=$env:RELEASE_VERSION
$base=Join-Path $env:RUNNER_TEMP ('rf-accept-production-'+$env:GITHUB_RUN_ID)
if (Test-Path -LiteralPath $base) { throw 'Test root already exists' }
$base=(New-Item -ItemType Directory -Path $base).FullName
$candidate=(Resolve-Path -LiteralPath 'candidate').Path
$clientTest=(Resolve-Path -LiteralPath 'client-test\client-trust-tests.exe').Path
$old=(New-Item -ItemType Directory -Path (Join-Path $base 'baseline')).FullName
$install=Join-Path $base 'install'
$config=(New-Item -ItemType Directory -Path (Join-Path $base 'settings')).FullName
$env:RUSTYFILES_CONFIG_DIR=$config
$sentinel=Join-Path $config 'retained-test-state.txt'
Set-Content -LiteralPath $sentinel -Value 'synthetic configuration state outside current directory'
$sentinelHash=(Get-FileHash -LiteralPath $sentinel -Algorithm SHA256).Hash
$fullName="rustyfiles-$targetVersion-full.nupkg"
$oldFullName="rustyfiles-$baselineVersion-full.nupkg"
$full=Join-Path $candidate $fullName
$oldFull=Join-Path $old $oldFullName
$oldPortable=Join-Path $old 'rustyfiles-win-Portable.zip'
function Check-Gh([string]$Step){ if($LASTEXITCODE -ne 0){throw "GitHub CLI failed: $Step"} }
function Assert-Hash([string]$File,[string]$Hash,[long]$Size){if((Get-Item -LiteralPath $File).Length -ne $Size -or (Get-FileHash -LiteralPath $File -Algorithm SHA256).Hash -ine $Hash){throw "Hash/size mismatch: $(Split-Path $File -Leaf)"} }
function Test-Attest([string]$File,[bool]$Accept,[string]$Workflow='Himpq/rustyfiles/.github/workflows/candidate.yml'){
 & gh attestation verify $File --repo Himpq/rustyfiles --signer-workflow $Workflow --source-ref refs/heads/automation --source-digest $env:GITHUB_SHA --deny-self-hosted-runners
 if(($LASTEXITCODE -eq 0) -ne $Accept){throw "Unexpected attestation result: $(Split-Path $File -Leaf)"}
}
foreach($file in @($full,(Join-Path $candidate 'releases.win.json'),(Join-Path $candidate 'source-provenance.json'),(Join-Path $candidate 'rustyfiles-win-Portable.zip'),(Join-Path $candidate 'rustyfiles-win-Setup.exe'),$clientTest)){Test-Attest $file $true}
Test-Attest $full $false 'Himpq/rustyfiles/.github/workflows/not-candidate.yml'
$prov=Get-Content -LiteralPath (Join-Path $candidate 'source-provenance.json') -Raw | ConvertFrom-Json
if($prov.controller_commit -cne $env:GITHUB_SHA -or $prov.release_version -cne $targetVersion -or $prov.reviewed_patch -cnotmatch '^[0-9a-f]{40}$' -or $prov.build_tree -cnotmatch '^[0-9a-f]{40}$'){throw 'Production provenance mismatch'}
$feed=Get-Content -LiteralPath (Join-Path $candidate 'releases.win.json') -Raw | ConvertFrom-Json
$asset=@($feed.Assets | Where-Object {$_.PackageId -ceq 'rustyfiles' -and $_.Version -ceq $targetVersion -and $_.Type -ieq 'Full' -and $_.FileName -ceq $fullName})
if($asset.Count -ne 1 -or @($feed.Assets).Count -ne 1){throw 'Expected single verified full asset'}
Assert-Hash $full $asset[0].SHA256 $asset[0].Size
$bad=Join-Path $candidate 'negative-tampered.nupkg'
Copy-Item -LiteralPath $full -Destination $bad
$stream=[IO.File]::Open($bad,[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite)
try{$stream.Position=12345; $b=$stream.ReadByte(); if($b -lt 0){throw 'Short package'}; $stream.Position=12345; $stream.WriteByte([byte]($b -bxor 1))}finally{$stream.Dispose()}
if((Get-FileHash -LiteralPath $bad -Algorithm SHA256).Hash -ieq $asset[0].SHA256){throw 'Wrong tamper fixture'}
Test-Attest $bad $false
& gh release download $env:BASELINE_TAG --repo gelenmedya/rustyfiles --dir $old --pattern $oldFullName --pattern 'rustyfiles-win-Portable.zip' --pattern 'releases.win.json'
Check-Gh 'official baseline release download'
$oldFeed=Get-Content -LiteralPath (Join-Path $old 'releases.win.json') -Raw | ConvertFrom-Json
$oldAsset=@($oldFeed.Assets | Where-Object {$_.PackageId -ceq 'rustyfiles' -and $_.Version -ceq $baselineVersion -and $_.Type -ieq 'Full' -and $_.FileName -ceq $oldFullName})
if($oldAsset.Count -ne 1){throw 'Official baseline manifest missing'}
Assert-Hash $oldFull $oldAsset[0].SHA256 $oldAsset[0].Size
Test-Attest $oldFull $false
Add-Type -AssemblyName System.IO.Compression.FileSystem
function Get-PkgIdentity([string]$Package,[string]$Version){
 $zip=[IO.Compression.ZipFile]::OpenRead($Package)
 try{
  $reader=[IO.StreamReader]::new($zip.GetEntry('rustyfiles.nuspec').Open()); try{[xml]$manifest=$reader.ReadToEnd()}finally{$reader.Dispose()}
  $m=$manifest.package.metadata
  if($m.id -cne 'rustyfiles' -or $m.version -cne $Version -or $m.channel -cne 'win' -or $m.rid -cne 'win-x64' -or $m.machineArchitecture -cne 'x64' -or $m.mainExe -cne 'rustyfiles.exe'){throw 'Incorrect package manifest'}
  $f=$zip.GetEntry('lib/app/rustyfiles.exe').Open(); try{return (Get-FileHash -InputStream $f -Algorithm SHA256).Hash}finally{$f.Dispose()}
 }finally{$zip.Dispose()}
}
$oldExeHash=Get-PkgIdentity $oldFull $baselineVersion
$newExeHash=Get-PkgIdentity $full $targetVersion
# The existing real client uses only an authenticated, publisher-signed official gh, and removes env tokens itself.
# On this ephemeral runner, set up the ordinary CLI login with the runner's own temporary read-only token, never embed it in artifacts.
$runnerToken=$env:GH_TOKEN
Remove-Item Env:GH_TOKEN -ErrorAction SilentlyContinue
Remove-Item Env:GITHUB_TOKEN -ErrorAction SilentlyContinue
$runnerToken | & gh auth login --hostname github.com --with-token
$runnerToken=$null
Check-Gh 'isolated official GitHub CLI login'
$env:RF_TEST_FORK_FIXTURE=$candidate
$env:RF_TEST_CURRENT_VERSION=$baselineVersion
& $clientTest installer::fork_trust::tests --include-ignored --test-threads=1
if($LASTEXITCODE -ne 0){throw 'Real client signed-package/cache/tamper tests failed'}
Write-Host 'REAL_CLIENT_VERIFIER_PASS'
& gh auth logout --hostname github.com
Check-Gh 'ephemeral CLI logout'
function Run-Apply([string]$Package,[string]$Name){
 $out=Join-Path $base 'update-stdout.txt'; $err=Join-Path $base 'update-stderr.txt'
 $argsline='apply --package "'+$Package+'" --silent --norestart --root "'+$install+'" --packageDir "'+$packages+'"'
 $p=Start-Process -FilePath (Join-Path $install 'Update.exe') -ArgumentList $argsline -WorkingDirectory $install -RedirectStandardOutput $out -RedirectStandardError $err -WindowStyle Hidden -PassThru
 if(-not $p.WaitForExit(180000)){throw "$Name timed out"}
 if($p.ExitCode -ne 0){Get-Content -LiteralPath $out,$err -Tail 30 | Write-Host; throw "$Name exit $($p.ExitCode)"}
}
function Assert-Installed([string]$Version,[string]$Hash){
 [xml]$xml=Get-Content -LiteralPath (Join-Path $install 'current\sq.version') -Raw
 if($xml.package.metadata.version -cne $Version -or (Get-FileHash -LiteralPath (Join-Path $install 'current\rustyfiles.exe') -Algorithm SHA256).Hash -ine $Hash){throw "Installed version/exe mismatch for $Version"}
 if((Get-FileHash -LiteralPath $sentinel -Algorithm SHA256).Hash -ne $sentinelHash){throw 'Synthetic external configuration changed'}
}
[IO.Compression.ZipFile]::ExtractToDirectory($oldPortable,$install)
Assert-Installed $baselineVersion $oldExeHash
$packages=Join-Path $install 'packages'; New-Item -ItemType Directory -Path $packages -Force|Out-Null
$cached=Join-Path $packages $fullName
# Quarantine a deliberately corrupted same-name cache in the test VM only. The actual client cache helper was validated above.
Copy-Item -LiteralPath $bad -Destination $cached
Move-Item -LiteralPath $cached -Destination (Join-Path $base 'tampered-cache-quarantine.nupkg')
Copy-Item -LiteralPath $full -Destination $cached
Assert-Hash $cached $asset[0].SHA256 $asset[0].Size
Run-Apply $cached 'apply verified production candidate'
Assert-Installed $targetVersion $newExeHash
$rollback=Join-Path $packages $oldFullName
if(Test-Path -LiteralPath $rollback){Assert-Hash $rollback $oldAsset[0].SHA256 $oldAsset[0].Size}else{Copy-Item -LiteralPath $oldFull -Destination $rollback}
Run-Apply $rollback 'explicit rollback to known official baseline'
Assert-Installed $baselineVersion $oldExeHash
Write-Host 'PRODUCTION_ACCEPTANCE_PASS: real-client verifier, actual isolated Velopack update/rollback, external state unchanged'
exit 0
