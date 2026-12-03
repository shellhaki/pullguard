$ErrorActionPreference = 'Stop'

$Repo = 'shellhaki/pullguard'
$Version = if ($env:PULLGUARD_VERSION) { $env:PULLGUARD_VERSION } else { 'latest' }
$Dest = if ($env:PULLGUARD_INSTALL_DIR) { $env:PULLGUARD_INSTALL_DIR } else { Join-Path $env:LOCALAPPDATA 'pullguard\bin' }
$Asset = 'pullguard-windows-x86_64.exe'

if ($Version -eq 'latest') {
    $Base = "https://github.com/$Repo/releases/latest/download"
} else {
    $Base = "https://github.com/$Repo/releases/download/$Version"
}

function Say($Message) { Write-Host 'pullguard: ' -ForegroundColor Cyan -NoNewline; Write-Host $Message }

$Tmp = Join-Path ([System.IO.Path]::GetTempPath()) ([System.Guid]::NewGuid())
New-Item -ItemType Directory -Path $Tmp | Out-Null

try {
    Say "downloading $Asset ($Version)"
    $Exe = Join-Path $Tmp 'pullguard.exe'
    Invoke-WebRequest -UseBasicParsing -Uri "$Base/$Asset" -OutFile $Exe

    $Sums = Join-Path $Tmp 'checksums.txt'
    try { Invoke-WebRequest -UseBasicParsing -Uri "$Base/checksums.txt" -OutFile $Sums } catch { $Sums = $null }
    if ($Sums) {
        $Line = Get-Content $Sums | Where-Object { $_ -match " $([regex]::Escape($Asset))$" }
        $Expected = ($Line -split ' ')[0]
        $Actual = (Get-FileHash -Algorithm SHA256 $Exe).Hash.ToLower()
        if ($Expected -ne $Actual) { throw "checksum mismatch for $Asset" }
        Say 'checksum verified'
    }

    New-Item -ItemType Directory -Force -Path $Dest | Out-Null
    Move-Item -Force $Exe (Join-Path $Dest 'pullguard.exe')
    Say "installed to $Dest\pullguard.exe"

    $UserPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    if (-not ($UserPath -split ';' | Where-Object { $_ -eq $Dest })) {
        [Environment]::SetEnvironmentVariable('Path', "$UserPath;$Dest", 'User')
        Say "added $Dest to your user PATH (open a new terminal)"
    }

    Say "next: run 'pullguard init --global' to guard every repository"
} finally {
    Remove-Item -Recurse -Force $Tmp
}
