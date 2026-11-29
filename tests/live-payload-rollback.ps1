# Opt-in destructive integration test: briefly stops zapret, injects a broken
# winws.exe in a ZIP and verifies automatic restoration of the running service.
# The installed GUI must be closed. Requires an elevated PowerShell session.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$target = Join-Path $env:ProgramFiles 'ZapretControl'
$installed = Join-Path $target 'ZapretControl.Cli.exe'
$candidate = Join-Path $root 'dist\ZapretControl.Cli.exe'
$backup = Join-Path $target ('.cli-live-test-' + [guid]::NewGuid().ToString('N'))
$copied = $false
if (-not (Test-Path -LiteralPath $installed) -or
    -not (Test-Path -LiteralPath $candidate)) {
    throw 'CLI must be installed and built before the live test.'
}
if (Get-Process ZapretControl -ErrorAction SilentlyContinue) {
    throw 'Exit Zapret Control from the tray before running the live test.'
}
if ((Get-Service zapret).Status -ne 'Running') {
    throw 'zapret must be Running before the live test.'
}
$originalHash = (Get-FileHash -LiteralPath $installed -Algorithm SHA256).Hash
$candidateHash = (Get-FileHash -LiteralPath $candidate -Algorithm SHA256).Hash
try {
    Copy-Item -LiteralPath $installed -Destination $backup
    Copy-Item -LiteralPath $candidate -Destination $installed -Force
    $copied = $true
    if ((Get-FileHash -LiteralPath $installed -Algorithm SHA256).Hash -ne $candidateHash) {
        throw 'Installed test CLI hash differs from the built CLI.'
    }
    & $installed --selftest-live-payload-rollback
    if ($LASTEXITCODE -ne 0) {
        throw "Live payload rollback failed: exit $LASTEXITCODE"
    }
}
finally {
    if ($copied) {
        Copy-Item -LiteralPath $backup -Destination $installed -Force
    }
    if ((Get-FileHash -LiteralPath $installed -Algorithm SHA256).Hash -ne $originalHash) {
        throw "Original installed CLI was not restored; backup: $backup"
    }
    if (Test-Path -LiteralPath $backup) {
        Remove-Item -LiteralPath $backup -Force
    }
}
Write-Host 'LIVE PAYLOAD ROLLBACK OK (installed CLI restored)'
