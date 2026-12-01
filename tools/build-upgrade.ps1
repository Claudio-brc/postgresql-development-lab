<#
.SYNOPSIS
    Builds a pgAdmin-compatible upgrade by expanding psql \ir directives.
#>

param(
    [Parameter(Mandatory = $true)]
    [string]$Upgrade
)

$ScriptRoot  = Split-Path -Parent $MyInvocation.MyCommand.Path
$ProjectRoot = Split-Path -Parent $ScriptRoot
$SourcePath  = Join-Path $ProjectRoot (Join-Path "schema/upgrades" $Upgrade)
$OutputRoot  = Join-Path $ProjectRoot "install/upgrades"
$OutputPath  = Join-Path $OutputRoot $Upgrade

if (!(Test-Path -LiteralPath $SourcePath)) {
    throw "Upgrade source not found: $SourcePath"
}

function Expand-SqlFile {
    param(
        [string]$Path,
        [System.Text.StringBuilder]$Builder
    )

    $ResolvedPath = (Resolve-Path -LiteralPath $Path).Path
    $BasePath = Split-Path -Parent $ResolvedPath

    foreach ($Line in Get-Content -LiteralPath $ResolvedPath) {
        if ($Line -match '^\s*\\ir\s+(.+?)\s*$') {
            $IncludedPath = Join-Path $BasePath $Matches[1]
            $null = $Builder.AppendLine()
            $null = $Builder.AppendLine("-- Expanded source: $($Matches[1])")
            Expand-SqlFile -Path $IncludedPath -Builder $Builder
        }
        else {
            $null = $Builder.AppendLine($Line)
        }
    }
}

if (!(Test-Path -LiteralPath $OutputRoot)) {
    New-Item -ItemType Directory -Path $OutputRoot | Out-Null
}

$Builder = New-Object System.Text.StringBuilder
$null = $Builder.AppendLine("-- AUTO-GENERATED FILE - DO NOT EDIT MANUALLY")
$null = $Builder.AppendLine("-- pgAdmin-compatible expansion of schema/upgrades/$Upgrade")
$null = $Builder.AppendLine()
Expand-SqlFile -Path $SourcePath -Builder $Builder

Set-Content `
    -LiteralPath $OutputPath `
    -Value ($Builder.ToString().TrimEnd() + [Environment]::NewLine) `
    -Encoding utf8 `
    -NoNewline
Write-Host "Generated: $OutputPath" -ForegroundColor Green

