# The MicroHack runner image ships Az PowerShell, Azure CLI and Bicep but no azd.
$script:BootcampAzdVersion = '1.40.0'
$script:BootcampAzdSha256 = @{
    'linux-amd64' = 'BB0FC0AC252BEB55F8D6F3A8A62E45CA0BAB66F782C90C67311A3C5649694EF7'
    'linux-arm64' = '6382320215E439225E655D1276C34FEF076C1796E44B5DBF8AF00B10F62CA0C6'
}
$script:BootcampAzdExtensions = [ordered]@{
    'azure.ai.agents' = '1.2.0'
    'azure.ai.projects' = '1.1.1'
    'azure.ai.skills' = '1.0.0'
    'azure.ai.toolboxes' = '1.1.0'
}

function Get-BootcampAzdPlatform {
    if (-not $IsLinux) { return $null }
    switch ([Runtime.InteropServices.RuntimeInformation]::OSArchitecture) {
        'X64' { return 'linux-amd64' }
        'Arm64' { return 'linux-arm64' }
        default { return $null }
    }
}

function Invoke-BootcampAzd([string[]]$Arguments) {
    $output = & azd @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) { throw "azd $($Arguments -join ' ') failed: $($output -join "`n")" }
}

function Initialize-BootcampAzd {
    # An operator-installed azd keeps its own login and extensions.
    if (Get-Command azd -ErrorAction SilentlyContinue) { return }
    $platform = Get-BootcampAzdPlatform
    if (-not $platform) {
        throw 'azd is not installed. Install azd with the Foundry extensions; automatic installation supports only the Linux MicroHack runner. No resources were changed.'
    }
    $root = Join-Path ([IO.Path]::GetTempPath()) "bootcamp-azd-$([guid]::NewGuid().ToString('N'))"
    $bin = Join-Path $root 'bin'
    $null = New-Item -ItemType Directory -Path $bin -Force
    $archive = Join-Path $root 'azd.tar.gz'
    $uri = "https://github.com/Azure/azure-dev/releases/download/azure-dev-cli_$script:BootcampAzdVersion/azd-$platform.tar.gz"
    Invoke-WebRequest -Uri $uri -OutFile $archive -MaximumRetryCount 3 -RetryIntervalSec 5
    if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne $script:BootcampAzdSha256[$platform]) {
        Remove-Item -LiteralPath $root -Recurse -Force
        throw "azd $script:BootcampAzdVersion download failed its SHA-256 check. No resources were changed."
    }
    tar -xzf $archive -C $bin
    if ($LASTEXITCODE -ne 0) { throw 'azd archive extraction failed. No resources were changed.' }
    Move-Item -LiteralPath (Join-Path $bin "azd-$platform") -Destination (Join-Path $bin 'azd')
    Remove-Item -LiteralPath $archive

    $env:PATH = "$bin$([IO.Path]::PathSeparator)$env:PATH"
    # Parallel labs share the runner HOME; keep azd config and extensions private to this run.
    $env:AZD_CONFIG_DIR = Join-Path $root 'config'
    $env:AZURE_DEV_COLLECT_TELEMETRY = 'no'
    # Reuse the platform's lab-isolated Azure CLI login instead of a separate azd login.
    Invoke-BootcampAzd @('config', 'set', 'auth.useAzCliAuth', 'true')
    # azd stages dependency archives at fixed names in the OS temp directory, not AZD_CONFIG_DIR.
    $temp = Join-Path $root 'tmp'
    $null = New-Item -ItemType Directory -Path $temp -Force
    $previousTmpDir = $env:TMPDIR
    $previousTmp = $env:TMP
    $previousTemp = $env:TEMP
    try {
        $env:TMPDIR = $env:TMP = $env:TEMP = $temp
        foreach ($extension in $script:BootcampAzdExtensions.GetEnumerator()) {
            Invoke-BootcampAzd @('extension', 'install', $extension.Key, '--version', $extension.Value, '--force', '--no-prompt')
        }
    } finally {
        $env:TMPDIR = $previousTmpDir
        $env:TMP = $previousTmp
        $env:TEMP = $previousTemp
    }
}
