# SPDX-License-Identifier: MIT
<#
.SYNOPSIS
    One-click verifiable Windows 11 ARM64 driver updater for Apple Silicon Macs.

.DESCRIPTION
    Verifies every file in an aurora-updater-<sku> bundle against manifest.json
    (SHA-256), validates the running Mac's SMBIOS BaseBoardProduct against the
    bundle SKU, imports the signing certificate chain when present, and installs
    driver updates in Glass plan order.

    By default (-Mode LiveOnly), installs only zero-reboot PnP drivers
    (including Wave 7 live-update GPU/display/USB4/SMC drivers) and leaves
    boot-critical storage, PEP, HAL, and PE-only drivers untouched so no reboot
    is forced.

    Pass -IncludeBootCritical (or -Mode All) to also stage boot-critical
    packages with explicit safety guards:
      - AppleNvme storage: verifies 0x00000012 NOCLOBBER in INF, snapshots and
        preserves Start=0 and CriticalDeviceDatabase without live devnode
        restart.
      - AppleCpuFreqPep: invokes Install-AppleCpuFreqPep.ps1 (Primitive INF,
        PnpLockdown=1 + exit 259 safe, migrates legacy overrides).
      - AicHal: stages into DriverStore for next boot without live restart.
      - PE-only kernel drivers (e.g. AppleTso): stages verified .sys for next
        boot.

    Exit codes:
      0    - Verification or live zero-reboot update completed cleanly.
      3010 - Update completed cleanly; reboot required to activate changes.
      1    - Fail-closed validation or installation error.
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [ValidateSet('LiveOnly', 'All', 'VerifyOnly')]
    [string]$Mode = 'LiveOnly',

    [switch]$IncludeBootCritical,

    [string[]]$Drivers = @(),

    [switch]$SkipBoardCheck,

    [switch]$SkipCertImport,

    [string]$ReceiptPath = (Join-Path $PSScriptRoot 'aurora-update-receipt.json')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ($IncludeBootCritical -and $Mode -eq 'LiveOnly') {
    $Mode = 'All'
}

$BundleRoot = (Resolve-Path -LiteralPath $PSScriptRoot).Path
$ManifestPath = Join-Path $BundleRoot 'manifest.json'
if (-not (Test-Path -LiteralPath $ManifestPath -PathType Leaf)) {
    throw "Missing updater bundle manifest: $ManifestPath"
}

$Manifest = Get-Content -LiteralPath $ManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
if ($Manifest.schema -ne 'aurora.windows-updater.v1') {
    throw "Unsupported updater manifest schema: $($Manifest.schema)"
}

function Test-IsAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-DetectedBoardSku {
    try {
        $board = Get-CimInstance -ClassName Win32_BaseBoard -ErrorAction Stop | Select-Object -First 1
        if ($null -ne $board -and -not [string]::IsNullOrWhiteSpace($board.Product)) {
            $raw = $board.Product.Trim().ToLowerInvariant()
            if ($raw.EndsWith('ap')) {
                return $raw.Substring(0, $raw.Length - 2)
            }
            return $raw
        }
    } catch {
        return $null
    }
    return $null
}

function Assert-BundleIntegrity {
    param([Parameter(Mandatory = $true)]$ManifestObj, [Parameter(Mandatory = $true)][string]$Root)
    $verified = 0
    foreach ($entry in $ManifestObj.files) {
        $rel = [string]$entry.path
        if ($rel.Contains('..') -or [System.IO.Path]::IsPathRooted($rel)) {
            throw "Refusing unsafe manifest path: $rel"
        }
        $full = Join-Path $Root ($rel -replace '/', '\')
        if (-not (Test-Path -LiteralPath $full -PathType Leaf)) {
            throw "Missing bundle file: $rel"
        }
        $item = Get-Item -LiteralPath $full
        if ($item.Length -ne [int64]$entry.size) {
            throw "Size mismatch for ${rel}: expected $($entry.size), got $($item.Length)"
        }
        $actual = (Get-FileHash -LiteralPath $full -Algorithm SHA256).Hash.ToLowerInvariant()
        $expected = ([string]$entry.sha256).ToLowerInvariant()
        if ($actual -ne $expected) {
            throw "SHA-256 mismatch for ${rel}: expected $expected, got $actual"
        }
        $verified++
    }
    return $verified
}

function Assert-NvmeNoClobberInf {
    param([Parameter(Mandatory = $true)][string]$InfPath)
    $content = Get-Content -LiteralPath $InfPath -Raw
    if ($content -notmatch '(?i)0x0*12\b') {
        throw "Refusing storage INF without 0x00000012 (SPSVCINST_ASSOCSERVICE | SPSVCINST_NOCLOBBER_STARTTYPE): $InfPath"
    }
    if ($content -match '(?i)readonly\s*=\s*1') {
        throw "Refusing diagnostic readonly=1 storage INF: $InfPath"
    }
}

Write-Output "Aurora Silicon Windows Driver Updater ($($Manifest.sku) / $($Manifest.soc))"

# 1. Always verify full bundle SHA-256 integrity before touching the OS.
$verifiedCount = Assert-BundleIntegrity -ManifestObj $Manifest -Root $BundleRoot
Write-Output "Verified $verifiedCount bundle file(s) against SHA-256 manifest."

# 2. Verify running Mac board SKU matches bundle (fail-closed unless -SkipBoardCheck).
$detectedSku = Get-DetectedBoardSku
if (-not $SkipBoardCheck) {
    $expectedSku = ([string]$Manifest.sku).Trim().ToLowerInvariant()
    if ([string]::IsNullOrWhiteSpace($detectedSku)) {
        throw "Unable to read SMBIOS BaseBoardProduct; re-run with -SkipBoardCheck only if you have verified this bundle matches this Mac ($expectedSku)."
    }
    if ($detectedSku -ne $expectedSku) {
        throw "Board mismatch: this Mac reports '$detectedSku', but this bundle targets '$expectedSku'. Refusing to install wrong-SKU drivers."
    }
}

if ($Mode -eq 'VerifyOnly') {
    Write-Output "VerifyOnly complete: bundle integrity and board checks passed."
    exit 0
}

if (-not (Test-IsAdministrator)) {
    throw "Administrator privileges are required to install Windows drivers. Re-run from an elevated PowerShell prompt."
}

# 3. Import signing certificate chain when bundled.
$certReg = Join-Path $BundleRoot 'certs\certificate.reg'
if (-not $SkipCertImport -and (Test-Path -LiteralPath $certReg -PathType Leaf)) {
    if ($PSCmdlet.ShouldProcess($certReg, 'reg.exe import')) {
        & reg.exe import $certReg | Out-Null
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to import signing certificates from $certReg (exit $LASTEXITCODE)"
        }
    }
}

$filterSet = @{}
foreach ($d in $Drivers) {
    if (-not [string]::IsNullOrWhiteSpace($d)) {
        $filterSet[$d.Trim().ToLowerInvariant()] = $true
    }
}

$results = New-Object System.Collections.Generic.List[object]
$rebootRequired = $false

foreach ($drv in $Manifest.drivers) {
    $pkgName = [string]$drv.package
    $profileId = [string]$drv.profile_id
    if ($filterSet.Count -gt 0) {
        if (-not $filterSet.ContainsKey($pkgName.ToLowerInvariant()) -and -not $filterSet.ContainsKey($profileId.ToLowerInvariant())) {
            continue
        }
    }

    $isBootCritical = [bool]$drv.boot_critical
    if ($isBootCritical -and $Mode -eq 'LiveOnly') {
        Write-Output "  SKIP  $pkgName (boot-critical; pass -IncludeBootCritical to stage for reboot)"
        $results.Add([ordered]@{
            package = $pkgName
            policy = [string]$drv.update_policy
            status = 'skipped-live-only'
            reboot_required = $false
        })
        continue
    }

    $method = [string]$drv.install_method
    if ($method -eq 'pnputil-live-install') {
        $infFull = Join-Path $BundleRoot (([string]$drv.inf) -replace '/', '\')
        if ($PSCmdlet.ShouldProcess($infFull, "pnputil /add-driver /install ($pkgName)")) {
            $out = & pnputil.exe /add-driver $infFull /install 2>&1
            $rc = $LASTEXITCODE
            if ($rc -eq 0 -or $rc -eq 259) {
                $status = if ($rc -eq 259) { 'already-current' } else { 'installed-live' }
                Write-Output "  PASS  $pkgName ($status)"
                $results.Add([ordered]@{ package = $pkgName; policy = 'live-zero-reboot'; status = $status; exit_code = $rc; reboot_required = $false })
            } elseif ($rc -eq 3010) {
                $rebootRequired = $true
                Write-Output "  PASS  $pkgName (installed; Windows requested reboot)"
                $results.Add([ordered]@{ package = $pkgName; policy = 'live-zero-reboot'; status = 'installed-reboot-requested'; exit_code = $rc; reboot_required = $true })
            } else {
                throw "pnputil failed for $pkgName (exit $rc): $($out -join [Environment]::NewLine)"
            }
        }
    } elseif ($method -eq 'primitive-pep-script') {
        $scriptRel = [string]$drv.install_script
        $scriptFull = Join-Path $BundleRoot ($scriptRel -replace '/', '\')
        $pkgDir = Split-Path -Parent $scriptFull
        if (-not (Test-Path -LiteralPath $scriptFull -PathType Leaf)) {
            throw "Missing PEP installer script: $scriptFull"
        }
        if ($PSCmdlet.ShouldProcess($pkgName, "Invoke $scriptRel")) {
            # Install-AppleCpuFreqPep.ps1 sets ErrorActionPreference='Stop' and throws on error;
            # it may leave pnputil's idempotent exit code (259 or 3010) in $LASTEXITCODE.
            $global:LASTEXITCODE = 0
            & $scriptFull -PackageDir $pkgDir
            $rebootRequired = $true
            Write-Output "  PASS  $pkgName (boot-start Primitive INF configured; reboot required)"
            $results.Add([ordered]@{ package = $pkgName; policy = 'reboot-required'; status = 'staged-reboot-required'; exit_code = 0; reboot_required = $true })
        }
    } elseif ($method -eq 'pnputil-stage-boot-storage') {
        $infFull = Join-Path $BundleRoot (([string]$drv.inf) -replace '/', '\')
        Assert-NvmeNoClobberInf -InfPath $infFull

        $svcName = [string]$Manifest.storage.service
        $acpiId = [string]$Manifest.storage.acpi_id
        $svcKey = "HKLM:\SYSTEM\CurrentControlSet\Services\$svcName"
        $cddKey = "HKLM:\SYSTEM\CurrentControlSet\Control\CriticalDeviceDatabase\acpi#$acpiId"
        $prevStart = $null
        if (Test-Path -LiteralPath $svcKey) {
            $svcProps = Get-ItemProperty -LiteralPath $svcKey -ErrorAction SilentlyContinue
            if ($null -ne $svcProps -and ($svcProps.PSObject.Properties.Name -contains 'Start')) {
                $prevStart = [int]$svcProps.Start
            }
        }
        $prevCdd = if (Test-Path -LiteralPath $cddKey) { Get-ItemProperty -LiteralPath $cddKey -ErrorAction SilentlyContinue } else { $null }

        if ($PSCmdlet.ShouldProcess($infFull, "Stage boot-critical storage driver ($pkgName) with NOCLOBBER guard")) {
            $out = & pnputil.exe /add-driver $infFull /install 2>&1
            $rc = $LASTEXITCODE
            if ($rc -ne 0 -and $rc -ne 259 -and $rc -ne 3010) {
                throw "pnputil failed for boot storage $pkgName (exit $rc): $($out -join [Environment]::NewLine)"
            }
            # Post-flight NOCLOBBER & CriticalDeviceDatabase guard: never permit Start=0 regression.
            if ($prevStart -eq 0 -and (Test-Path -LiteralPath $svcKey)) {
                $curStart = [int](Get-ItemProperty -LiteralPath $svcKey -Name 'Start' -ErrorAction Stop).Start
                if ($curStart -ne 0) {
                    Set-ItemProperty -Path $svcKey -Name 'Start' -Value 0 -Type DWord
                    throw "Guard restored $svcName Start=0 after unexpected change to $curStart"
                }
            }
            if ($null -ne $prevCdd -and -not (Test-Path -LiteralPath $cddKey)) {
                New-Item -Path $cddKey -Force | Out-Null
                if ($prevCdd.PSObject.Properties.Name -contains 'Service') {
                    New-ItemProperty -Path $cddKey -Name 'Service' -Value $prevCdd.Service -PropertyType String -Force | Out-Null
                }
                if ($prevCdd.PSObject.Properties.Name -contains 'ClassGUID') {
                    New-ItemProperty -Path $cddKey -Name 'ClassGUID' -Value $prevCdd.ClassGUID -PropertyType String -Force | Out-Null
                }
            }
            $rebootRequired = $true
            Write-Output "  PASS  $pkgName (boot storage staged with NOCLOBBER Start=$prevStart guard; reboot required)"
            $results.Add([ordered]@{ package = $pkgName; policy = 'reboot-required'; status = 'staged-reboot-required'; exit_code = $rc; reboot_required = $true })
        }
    } elseif ($method -eq 'halext-stage-reboot') {
        $infFull = Join-Path $BundleRoot (([string]$drv.inf) -replace '/', '\')
        if ($PSCmdlet.ShouldProcess($infFull, "Stage HAL extension ($pkgName) for next boot")) {
            $out = & pnputil.exe /add-driver $infFull 2>&1
            $rc = $LASTEXITCODE
            if ($rc -ne 0 -and $rc -ne 259 -and $rc -ne 3010) {
                throw "pnputil failed for HAL extension $pkgName (exit $rc): $($out -join [Environment]::NewLine)"
            }
            $rebootRequired = $true
            Write-Output "  PASS  $pkgName (HAL extension staged in DriverStore; reboot required)"
            $results.Add([ordered]@{ package = $pkgName; policy = 'reboot-required'; status = 'staged-reboot-required'; exit_code = $rc; reboot_required = $true })
        }
    } elseif ($method -eq 'pnputil-stage-reboot') {
        $infFull = Join-Path $BundleRoot (([string]$drv.inf) -replace '/', '\')
        if ($PSCmdlet.ShouldProcess($infFull, "Stage boot-start driver ($pkgName) for next boot")) {
            $out = & pnputil.exe /add-driver $infFull /install 2>&1
            $rc = $LASTEXITCODE
            if ($rc -ne 0 -and $rc -ne 259 -and $rc -ne 3010) {
                throw "pnputil failed for boot-start driver $pkgName (exit $rc): $($out -join [Environment]::NewLine)"
            }
            $rebootRequired = $true
            Write-Output "  PASS  $pkgName (boot-start driver staged; reboot required)"
            $results.Add([ordered]@{ package = $pkgName; policy = 'reboot-required'; status = 'staged-reboot-required'; exit_code = $rc; reboot_required = $true })
        }
    } elseif ($method -eq 'pe-only-stage-reboot') {
        $sysEntry = $drv.files | Where-Object { ([string]$_.path).ToLowerInvariant().EndsWith('.sys') } | Select-Object -First 1
        if ($null -eq $sysEntry) {
            throw "PE-only package $pkgName has no .sys binary"
        }
        $srcSys = Join-Path $BundleRoot (([string]$sysEntry.path) -replace '/', '\')
        $dstSys = Join-Path (Join-Path $env:SystemRoot 'System32\drivers') (Split-Path -Leaf $srcSys)
        if ($PSCmdlet.ShouldProcess($dstSys, "Stage PE-only driver $pkgName")) {
            $needCopy = $true
            if (Test-Path -LiteralPath $dstSys -PathType Leaf) {
                $dstHash = (Get-FileHash -LiteralPath $dstSys -Algorithm SHA256).Hash.ToLowerInvariant()
                if ($dstHash -eq ([string]$sysEntry.sha256).ToLowerInvariant()) {
                    $needCopy = $false
                }
            }
            if ($needCopy) {
                Copy-Item -LiteralPath $srcSys -Destination $dstSys -Force
            }
            $rebootRequired = $true
            Write-Output "  PASS  $pkgName (PE-only binary staged; reboot required)"
            $results.Add([ordered]@{ package = $pkgName; policy = 'reboot-required'; status = 'staged-reboot-required'; exit_code = 0; reboot_required = $true })
        }
    } else {
        throw "Unsupported install_method '$method' for $pkgName"
    }
}

$receipt = [ordered]@{
    schema = 'aurora.windows-updater-receipt.v1'
    sku = $Manifest.sku
    detected_sku = $detectedSku
    mode = $Mode
    verified_files = $verifiedCount
    reboot_required = $rebootRequired
    results = $results
}
if (-not $WhatIfPreference) {
    $receipt | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $ReceiptPath -Encoding UTF8
}

if ($rebootRequired) {
    Write-Output "Update complete. REBOOT REQUIRED to activate boot-critical driver changes. Receipt: $ReceiptPath"
    exit 3010
}
Write-Output "Live zero-reboot driver update complete. No reboot required. Receipt: $ReceiptPath"
exit 0
