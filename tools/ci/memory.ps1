# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# One line with the free memory, the commit charge, the free disk, and the
# three largest processes of a Windows runner, for the log of the unit
# tests in .github/workflows/ci.yml. With -Every N it writes a line each N
# seconds until it is stopped, and with -Summary FILE also into that file,
# the summary of the step, which a runner that ends the step keeps.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools/ci/memory.ps1 [-Every N] [-Summary FILE]
param([int]$Every = 0, [string]$Summary = "")

function Get-MemoryLine {
    $os = Get-CimInstance Win32_OperatingSystem
    $free = [math]::Round($os.FreePhysicalMemory / 1MB, 1)
    $used = [math]::Round(($os.TotalVirtualMemorySize - $os.FreeVirtualMemory) / 1MB, 1)
    $most = [math]::Round($os.TotalVirtualMemorySize / 1MB, 1)
    $disk = (Get-PSDrive -PSProvider FileSystem | Where-Object { $null -ne $_.Free } | ForEach-Object { "$($_.Name): $([math]::Round($_.Free / 1GB, 1)) GB" }) -join ", "
    $top = (Get-Process | Sort-Object WorkingSet64 -Descending | Select-Object -First 3 | ForEach-Object { "$($_.ProcessName) $([math]::Round($_.WorkingSet64 / 1GB, 2)) GB" }) -join ", "
    "$(Get-Date -Format HH:mm:ss) memory: $free GB free, commit $used of $most GB; disk free: $disk; largest: $top"
}

do {
    $line = Get-MemoryLine
    Write-Output $line
    if ($Summary -ne "") { Add-Content -Path $Summary -Value "    $line" }
    if ($Every -gt 0) { Start-Sleep -Seconds $Every }
} while ($Every -gt 0)
