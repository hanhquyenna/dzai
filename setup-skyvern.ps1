param(
    [switch]$SkipTunnel
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$repoRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$backendEnvPath = Join-Path $repoRoot ".env"
$frontendEnvPath = Join-Path $repoRoot "skyvern-frontend\.env"
$secretsPath = Join-Path $repoRoot ".streamlit\secrets.toml"
$tunnelLogDir = Join-Path $repoRoot "log\tunnel"
$localTunnelStdOut = Join-Path $tunnelLogDir "localtunnel.stdout.log"
$localTunnelStdErr = Join-Path $tunnelLogDir "localtunnel.stderr.log"
$manualActions = New-Object "System.Collections.Generic.List[string]"

function Resolve-Executable {
    param(
        [string[]]$Candidates
    )

    foreach ($candidate in $Candidates) {
        if (Test-Path $candidate) {
            return $candidate
        }

        $command = Get-Command $candidate -ErrorAction SilentlyContinue
        if ($command) {
            return $command.Source
        }
    }

    return $null
}

function Normalize-EnvValue {
    param(
        [AllowNull()]
        [string]$RawValue
    )

    if ($null -eq $RawValue) {
        return ""
    }

    $value = $RawValue.Trim()
    if ($value.Length -ge 2 -and $value.StartsWith('"') -and $value.EndsWith('"')) {
        return $value.Substring(1, $value.Length - 2)
    }

    return $value
}

function Test-IsPlaceholderValue {
    param(
        [AllowNull()]
        [string]$Value
    )

    $normalized = Normalize-EnvValue $Value
    if ([string]::IsNullOrWhiteSpace($normalized)) {
        return $true
    }

    $placeholderValues = @(
        "YOUR_API_KEY",
        "REPLACE_WITH_FRESH_OPENAI_API_KEY",
        "GENERATED_ON_FIRST_STARTUP"
    )

    return $placeholderValues -contains $normalized
}

function Get-EnvValue {
    param(
        [string]$Path,
        [string]$Key
    )

    if (-not (Test-Path $Path)) {
        return $null
    }

    $pattern = "^\s*$([regex]::Escape($Key))\s*=\s*(.*)$"
    foreach ($line in Get-Content -Path $Path) {
        if ($line -match $pattern) {
            return Normalize-EnvValue $Matches[1]
        }
    }

    return $null
}

function Upsert-EnvValue {
    param(
        [string]$Path,
        [string]$Key,
        [string]$Value,
        [switch]$Force
    )

    $lines = New-Object "System.Collections.Generic.List[string]"
    if (Test-Path $Path) {
        foreach ($line in Get-Content -Path $Path) {
            [void]$lines.Add($line)
        }
    }

    $pattern = "^\s*$([regex]::Escape($Key))\s*=\s*(.*)$"
    $newLine = "$Key=$Value"
    $updated = $false

    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match $pattern) {
            $existingValue = Normalize-EnvValue $Matches[1]
            if ($Force -or (Test-IsPlaceholderValue $existingValue)) {
                $lines[$i] = $newLine
            }
            $updated = $true
            break
        }
    }

    if (-not $updated) {
        if ($lines.Count -gt 0 -and $lines[$lines.Count - 1] -ne "") {
            [void]$lines.Add("")
        }
        [void]$lines.Add($newLine)
    }

    $existingContent = if (Test-Path $Path) { (Get-Content -Path $Path -Raw) } else { "" }
    $newContent = [string]::Join([Environment]::NewLine, $lines)
    if ($newContent -ne "" -and -not $newContent.EndsWith([Environment]::NewLine)) {
        $newContent += [Environment]::NewLine
    }

    if ($newContent -ne $existingContent) {
        Set-Content -Path $Path -Value $newContent -Encoding ascii
    }
}

function Ensure-BackendEnv {
    $defaults = [ordered]@{
        "ENV"                    = "local"
        "PORT"                   = "8000"
        "LOG_LEVEL"              = "INFO"
        "BROWSER_TYPE"           = "chromium-headful"
        "BROWSER_STREAMING_MODE" = "vnc"
        "ENABLE_CODE_BLOCK"      = "true"
        "LLM_PROVIDER"           = "google"
        "GOOGLE_API_KEY"         = ""
        "GOOGLE_MODEL"           = "gemini-3.1-pro-preview"
        "ENABLE_OPENAI"          = "false"
        "OPENAI_API_KEY"         = ""
        "OPENAI_API_BASE"        = ""
        "OPENAI_ORGANIZATION"    = ""
        "ENABLE_GEMINI"          = "true"
        "ENABLE_VERTEX_AI"       = "false"
        "GEMINI_API_KEY"         = ""
        "ENABLE_ANTHROPIC"       = "false"
        "ANTHROPIC_API_KEY"      = ""
        "LLM_KEY"                = "GEMINI_3_PRO"
        "SECONDARY_LLM_KEY"      = ""
        "SKYVERN_BASE_URL"       = "http://localhost:8000"
        "SKYVERN_APP_URL"        = "http://localhost:8080"
        "DATABASE_STRING"        = "postgresql+psycopg://skyvern@localhost/skyvern"
        "SKYVERN_API_KEY"        = ""
    }

    foreach ($entry in $defaults.GetEnumerator()) {
        $force = $entry.Key -in @(
            "LLM_PROVIDER",
            "GOOGLE_API_KEY",
            "GOOGLE_MODEL",
            "ENABLE_OPENAI",
            "OPENAI_API_KEY",
            "OPENAI_API_BASE",
            "OPENAI_ORGANIZATION",
            "ENABLE_GEMINI",
            "ENABLE_VERTEX_AI",
            "GEMINI_API_KEY",
            "LLM_KEY"
        )

        if ($force) {
            Upsert-EnvValue -Path $backendEnvPath -Key $entry.Key -Value $entry.Value -Force
        } else {
            Upsert-EnvValue -Path $backendEnvPath -Key $entry.Key -Value $entry.Value
        }
    }
}

function Ensure-FrontendEnv {
    $defaults = [ordered]@{
        "VITE_BROWSER_STREAMING_MODE"   = "vnc"
        "VITE_API_BASE_URL"             = "http://localhost:8000/api/v1"
        "VITE_ARTIFACT_API_BASE_URL"    = "http://localhost:9090"
        "VITE_WSS_BASE_URL"             = "ws://localhost:8000/api/v1"
        "VITE_SKYVERN_API_KEY"          = ""
        "VITE_ENABLE_LOG_ARTIFACTS"     = "false"
        "VITE_ENABLE_CODE_BLOCK"        = "true"
        "VITE_ENABLE_2FA_NOTIFICATIONS" = "true"
    }

    foreach ($entry in $defaults.GetEnumerator()) {
        Upsert-EnvValue -Path $frontendEnvPath -Key $entry.Key -Value $entry.Value
    }
}

function Get-DockerCli {
    return Resolve-Executable @(
        "docker",
        "C:\Program Files\Docker\Docker\resources\bin\docker.exe"
    )
}

function Get-NpxCli {
    return Resolve-Executable @(
        "npx.cmd",
        "C:\Program Files\nodejs\npx.cmd"
    )
}

function Wait-ForDockerDaemon {
    param(
        [string]$DockerCli,
        [int]$TimeoutSeconds = 240
    )

    $dockerDesktopExe = "C:\Program Files\Docker\Docker\Docker Desktop.exe"
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)

    while ((Get-Date) -lt $deadline) {
        try {
            & $DockerCli info | Out-Null
            return
        } catch {
            if (Test-Path $dockerDesktopExe) {
                $desktopProcess = Get-Process -Name "Docker Desktop" -ErrorAction SilentlyContinue
                if (-not $desktopProcess) {
                    Start-Process -FilePath $dockerDesktopExe | Out-Null
                }
            }
        }

        Start-Sleep -Seconds 5
    }

    throw "Docker is installed but the Docker daemon did not become ready within $TimeoutSeconds seconds."
}

function Wait-ForHttpSuccess {
    param(
        [string]$Url,
        [int]$TimeoutSeconds = 300,
        [hashtable]$Headers = @{}
    )

    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        try {
            $response = Invoke-WebRequest -Uri $Url -Headers $Headers -UseBasicParsing -TimeoutSec 15
            if ($response.StatusCode -ge 200 -and $response.StatusCode -lt 400) {
                return $response
            }
        } catch {
        }

        Start-Sleep -Seconds 5
    }

    throw "Timed out waiting for $Url"
}

function Wait-ForFile {
    param(
        [string]$Path,
        [int]$TimeoutSeconds = 300
    )

    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        if (Test-Path $Path) {
            return
        }

        Start-Sleep -Seconds 5
    }

    throw "Timed out waiting for $Path"
}

function Get-GeneratedApiKey {
    param(
        [string]$Path
    )

    $content = Get-Content -Path $Path -Raw
    $match = [regex]::Match($content, 'cred\s*=\s*"([^"]+)"')
    if (-not $match.Success) {
        throw "Could not parse the generated Skyvern API key from $Path"
    }

    return $match.Groups[1].Value
}

function Start-LocalTunnel {
    param(
        [string]$RepoRoot,
        [int]$Port
    )

    $npxCli = Get-NpxCli
    if (-not $npxCli) {
        throw "npx.cmd was not found. Install Node.js so localtunnel can run."
    }

    New-Item -ItemType Directory -Force -Path $tunnelLogDir | Out-Null
    Remove-Item -Path $localTunnelStdOut, $localTunnelStdErr -Force -ErrorAction SilentlyContinue

    $process = Start-Process `
        -FilePath $npxCli `
        -ArgumentList @("--yes", "localtunnel", "--port", "$Port") `
        -WorkingDirectory $RepoRoot `
        -RedirectStandardOutput $localTunnelStdOut `
        -RedirectStandardError $localTunnelStdErr `
        -PassThru `
        -WindowStyle Hidden

    $deadline = (Get-Date).AddSeconds(120)
    while ((Get-Date) -lt $deadline) {
        foreach ($logPath in @($localTunnelStdOut, $localTunnelStdErr)) {
            if (Test-Path $logPath) {
                $match = Select-String -Path $logPath -Pattern "https://[a-zA-Z0-9.-]+" -AllMatches -ErrorAction SilentlyContinue |
                    Select-Object -First 1
                if ($match -and $match.Matches.Count -gt 0) {
                    return @{
                        Url       = $match.Matches[0].Value
                        ProcessId = $process.Id
                        StdOut    = $localTunnelStdOut
                        StdErr    = $localTunnelStdErr
                    }
                }
            }
        }

        if ($process.HasExited) {
            $stderr = if (Test-Path $localTunnelStdErr) { Get-Content -Path $localTunnelStdErr -Raw } else { "" }
            throw "localtunnel exited before publishing a URL. $stderr"
        }

        Start-Sleep -Seconds 2
        $process.Refresh()
    }

    throw "Timed out waiting for localtunnel to publish a public URL."
}

Ensure-BackendEnv
Ensure-FrontendEnv

$dockerCli = Get-DockerCli
if (-not $dockerCli) {
    throw "Docker Desktop is not installed or not on PATH. Install Docker Desktop and rerun setup-skyvern.ps1."
}

Push-Location $repoRoot
try {
    Wait-ForDockerDaemon -DockerCli $dockerCli

    & $dockerCli compose up -d --force-recreate skyvern skyvern-ui | Out-Null

    Wait-ForHttpSuccess -Url "http://localhost:8000/openapi.json" | Out-Null
    Wait-ForHttpSuccess -Url "http://localhost:8080" | Out-Null
    Wait-ForFile -Path $secretsPath

    $skyvernApiKey = Get-GeneratedApiKey -Path $secretsPath
    Upsert-EnvValue -Path $backendEnvPath -Key "SKYVERN_API_KEY" -Value $skyvernApiKey -Force
    Upsert-EnvValue -Path $frontendEnvPath -Key "VITE_SKYVERN_API_KEY" -Value $skyvernApiKey -Force

    & $dockerCli compose restart skyvern-ui | Out-Null
    Wait-ForHttpSuccess -Url "http://localhost:8080" | Out-Null

    $apiResponse = Wait-ForHttpSuccess -Url "http://localhost:8000/v1/workflows" -Headers @{ "x-api-key" = $skyvernApiKey }

    $publicTunnelUrl = $null
    if (-not $SkipTunnel) {
        $tunnelInfo = Start-LocalTunnel -RepoRoot $repoRoot -Port 8000
        $publicTunnelUrl = $tunnelInfo.Url
        Wait-ForHttpSuccess -Url "$publicTunnelUrl/openapi.json" | Out-Null
    }

    Write-Host ""
    Write-Host "Skyvern local setup summary"
    Write-Host "API: http://localhost:8000"
    Write-Host "UI: http://localhost:8080"
    Write-Host "Artifact API: http://localhost:9090"
    Write-Host "Authenticated API check: $($apiResponse.StatusCode)"
    Write-Host "Skyvern API key source: $secretsPath"
    if ($publicTunnelUrl) {
        Write-Host "Public API URL: $publicTunnelUrl"
    }
    if ($manualActions.Count -gt 0) {
        Write-Host "Manual actions:"
        foreach ($item in $manualActions) {
            Write-Host "- $item"
        }
    }
} finally {
    Pop-Location
}
