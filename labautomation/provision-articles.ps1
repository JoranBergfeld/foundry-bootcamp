param(
    [Parameter(Mandatory = $true)]
    [string]$StorageAccountName,
    [Parameter(Mandatory = $true)]
    [string]$ContainerName
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'provisioning-http.ps1')

$archivePath = Join-Path $PSScriptRoot 'dataset\it-support-articles.zip'
$expectedHash = 'F5DC308A5A8208C241F6E8C53129F0B21259D927180E59A175B3632EBB3F9707'
if (-not (Test-Path -LiteralPath $archivePath -PathType Leaf) -or
    (Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash -ne $expectedHash) {
    throw 'The packaged IT support articles are missing or do not match the verified SHA-256.'
}

$archive = [IO.Compression.ZipFile]::OpenRead($archivePath)
try {
    $files = @($archive.Entries | Where-Object { $_.FullName -ne 'it-support-articles/' })
    if ($files.Count -ne 17 -or @($files | Where-Object {
        $_.FullName -cnotmatch '^it-support-articles/KB-[A-Za-z0-9_-]+\.md$'
    }).Count -gt 0) {
        throw 'The packaged IT support articles have an unexpected archive layout.'
    }
    foreach ($entry in $files) {
        $stream = $entry.Open()
        $buffer = [IO.MemoryStream]::new()
        try {
            $stream.CopyTo($buffer)
            $uri = "https://$StorageAccountName.blob.core.windows.net/$ContainerName/$($entry.FullName)"
            Publish-ProvisioningBlob $uri $buffer.ToArray() 'text/markdown; charset=utf-8'
        } finally {
            $stream.Dispose()
            $buffer.Dispose()
        }
    }
} finally {
    $archive.Dispose()
}
