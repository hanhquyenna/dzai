param(
    [int]$Port = 8000
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$repoRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$logDir = Join-Path $repoRoot "log\tunnel"
$stdoutLog = Join-Path $logDir "ngrok.stdout.log"
$stderrLog = Join-Path $logDir "ngrok.stderr.log"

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

function Get-NgrokCli {
    return Resolve-Executable @(
        "ngrok",
        "ngrok.exe",
        "C:\Users\phung\AppData\Local\Microsoft\WinGet\Packages\Ngrok.Ngrok_Microsoft.Winget.Source_8wekyb3d8bbwe\ngrok.exe"
    )
}

function Install-Ngrok {
    $chocoCli = Resolve-Executable @("choco", "choco.exe")
    if ($chocoCli) {
        & $chocoCli install ngrok -y | Out-Null
        return
    }

    $wingetCli = Resolve-Executable @("winget", "winget.exe", "C:\Users\phung\AppData\Local\Microsoft\WindowsApps\winget.exe")
    if ($wingetCli) {
        & $wingetCli install --id Ngrok.Ngrok -e --accept-source-agreements --accept-package-agreements | Out-Null
        return
    }

    throw "ngrok is not installed and neither Chocolatey nor WinGet is available."
}

function Get-TunnelApiResponse {
    param(
        [int[]]$Ports
    )

    foreach ($apiPort in $Ports) {
        try {
            return Invoke-RestMethod -Uri ("http://127.0.0.1:" + $apiPort + "/api/tunnels") -TimeoutSec 3
        } catch {
        }
    }

    return $null
}

function Get-HttpsTunnelForPort {
    param(
        [Parameter(Mandatory = $true)]
        [object]$ApiResponse,
        [int]$Port
    )

    foreach ($tunnel in @($ApiResponse.tunnels)) {
        $addr = [string]$tunnel.config.addr
        if ($tunnel.public_url -like "https://*" -and $addr -match (":" + $Port + "$")) {
            return [string]$tunnel.public_url
        }
    }

    return $null
}

function Start-NgrokProcess {
    param(
        [string]$NgrokCli,
        [int]$Port
    )

    New-Item -ItemType Directory -Force -Path $logDir | Out-Null
    Remove-Item -Path $stdoutLog, $stderrLog -Force -ErrorAction SilentlyContinue

    return Start-Process `
        -FilePath $NgrokCli `
        -ArgumentList @("http", "$Port") `
        -WorkingDirectory $repoRoot `
        -RedirectStandardOutput $stdoutLog `
        -RedirectStandardError $stderrLog `
        -PassThru `
        -WindowStyle Hidden
}

function Get-AuthFailureMessage {
    $combined = ""
    foreach ($path in @($stdoutLog, $stderrLog)) {
        if (Test-Path $path) {
            $combined += (Get-Content -Path $path -Raw) + "`n"
        }
    }

    if ($combined -match "ERR_NGROK_4018|ERR_NGROK_4019|authtoken|authentication failed|before you can serve HTML content") {
        return "ngrok started but requires a valid authenticated account/authtoken. Run 'ngrok config add-authtoken <your-token>' and rerun the script."
    }

    if ([string]::IsNullOrWhiteSpace($combined)) {
        return "ngrok exited before publishing a tunnel."
    }

    return $combined.Trim()
}

$ngrokCli = Get-NgrokCli
if (-not $ngrokCli) {
    Install-Ngrok
    $ngrokCli = Get-NgrokCli
}

if (-not $ngrokCli) {
    throw "ngrok installation did not produce an executable on PATH."
}

$existingResponse = Get-TunnelApiResponse -Ports @(4040, 4041, 4042)
if ($existingResponse) {
    $existingUrl = Get-HttpsTunnelForPort -ApiResponse $existingResponse -Port $Port
    if ($existingUrl) {
        Write-Output ("YOUR_SKYVERN_API_URL: " + $existingUrl)
        Write-Output "Next Step: Give this URL to Tracy so she can send API requests to your local Skyvern instance."
        exit 0
    }
}

$process = Start-NgrokProcess -NgrokCli $ngrokCli -Port $Port
$deadline = (Get-Date).AddMinutes(2)

while ((Get-Date) -lt $deadline) {
    $apiResponse = Get-TunnelApiResponse -Ports @(4040)
    if ($apiResponse) {
        $publicUrl = Get-HttpsTunnelForPort -ApiResponse $apiResponse -Port $Port
        if ($publicUrl) {
            Write-Output ("YOUR_SKYVERN_API_URL: " + $publicUrl)
            Write-Output "Next Step: Give this URL to Tracy so she can send API requests to your local Skyvern instance."
            exit 0
        }
    }

    if ($process.HasExited) {
        throw (Get-AuthFailureMessage)
    }

    Start-Sleep -Seconds 2
    $process.Refresh()
}

throw "Timed out waiting for ngrok to publish the Skyvern tunnel."
