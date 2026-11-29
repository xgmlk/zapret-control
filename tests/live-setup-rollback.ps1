# Opt-in integration test: fail Setup after AcquirePayload and assert that
# app binaries, payload and the previously running service all come back.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$target = Join-Path $env:ProgramFiles 'ZapretControl'
$payload = Join-Path $target 'zapret'
$candidate = Join-Path $root 'dist\ZapretControl.Setup.exe'
$token = [guid]::NewGuid().ToString('N')
$testSetup = Join-Path $target ('.setup-live-test-' + $token + '.exe')
$staging = Join-Path $env:ProgramData 'ZapretControl\staging'
$rescueZip = Join-Path $staging ('setup-rollback-rescue-' + $token + '.zip')
if (Get-Process ZapretControl -ErrorAction SilentlyContinue) {
    throw 'Exit Zapret Control from the tray before running the live test.'
}
if ((Get-Service zapret).Status -ne 'Running') {
    throw 'zapret must be Running before the live test.'
}
$files = @('ZapretControl.exe', 'ZapretControl.Cli.exe', 'ZapretControl.Setup.exe',
           'zapret\bin\winws.exe')
$hashes = @{}
foreach ($name in $files) {
    $hashes[$name] = (Get-FileHash -LiteralPath (Join-Path $target $name) -Algorithm SHA256).Hash
}
$serviceKey = 'HKLM:\SYSTEM\CurrentControlSet\Services\zapret'
$before = Get-ItemProperty -LiteralPath $serviceKey
$restored = $false
try {
    New-Item -ItemType Directory -Path $staging -Force | Out-Null
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [System.IO.Compression.ZipFile]::CreateFromDirectory($payload, $rescueZip)
    Copy-Item -LiteralPath $candidate -Destination $testSetup
    if ((Get-FileHash -LiteralPath $candidate -Algorithm SHA256).Hash -ne
        (Get-FileHash -LiteralPath $testSetup -Algorithm SHA256).Hash) {
        throw 'Copied test Setup hash differs from the built Setup.'
    }
    $process = Start-Process -FilePath $testSetup -ArgumentList @(
        '--selftest-update-rollback', ('/payload=' + $rescueZip)) -Wait -PassThru
    if ($process.ExitCode -ne 0) {
        throw "Setup rollback test failed: exit $($process.ExitCode)"
    }
    $after = Get-ItemProperty -LiteralPath $serviceKey
    $restored = (Get-Service zapret).Status -eq 'Running' -and
        $before.ImagePath -ceq $after.ImagePath -and
        $before.Start -eq $after.Start -and
        $before.'zapret-discord-youtube' -ceq $after.'zapret-discord-youtube'
    foreach ($name in $files) {
        if ($hashes[$name] -ne
            (Get-FileHash -LiteralPath (Join-Path $target $name) -Algorithm SHA256).Hash) {
            $restored = $false
        }
    }
    if (-not $restored) {
        throw 'Setup rollback did not restore app, payload, strategy or running service.'
    }
    Write-Host 'LIVE SETUP ROLLBACK OK (app/payload/service restored)'
}
finally {
    if (Test-Path -LiteralPath $testSetup) {
        try {
            Remove-Item -LiteralPath $testSetup -Force
        }
        catch {
            # Windows may still hold the just-exited executable briefly.
            Write-Warning ('Remove the temporary Setup after it exits: ' + $testSetup)
        }
    }
    if ($restored) {
        Remove-Item -LiteralPath $rescueZip -Force
    }
    else {
        Write-Host ('Rescue ZIP retained: ' + $rescueZip)
    }
}
