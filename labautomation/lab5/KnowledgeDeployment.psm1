Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Lab5Deployment.psm1')
$script:Root = Split-Path $PSScriptRoot -Parent
$script:Api = '2026-11-01-preview'
$script:Sources = @(
    @{ name = 'lab5-support-kb-source'; folder = 'kb'; container = 'lab5-knowledge-kb'; setting = 'SUPPORT_KB_INDEX_NAME' }
    @{ name = 'lab5-support-policy-source'; folder = 'policies'; container = 'lab5-knowledge-policies'; setting = 'SUPPORT_POLICY_INDEX_NAME' }
)

function Get-KnowledgeDocuments {
    param([string]$Root = $script:Root)
    $documents = @()
    foreach ($source in $script:Sources) {
        $folder = Join-Path $Root "knowledge-documents\$($source.folder)"
        $files = @(Get-ChildItem -LiteralPath $folder -File | Where-Object {
            $_.Extension -in '.md', '.txt' -or $_.Name -eq 'LICENSE'
        } | Sort-Object Name)
        if (-not $files.Count) { throw "No knowledge documents in $folder." }
        foreach ($file in $files) {
            if ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Knowledge sources must not be links.' }
            $bytes = [IO.File]::ReadAllBytes($file.FullName)
            if ($file.Name -ne 'LICENSE' -and [Text.Encoding]::UTF8.GetString($bytes) -notmatch
                '(?s)^---\r?\n.*?\barticle_id: (KB|POL)-[A-Z]+-[0-9]+.*?\r?\n---') {
                throw "Knowledge document $($file.Name) needs KB/POL front matter; never upload datasets or secrets."
            }
            $documents += @{
                name = $(if ($file.Name -eq 'LICENSE') { '_license.txt' } else { $file.Name })
                container = $source.container; source = $source.name; bytes = $bytes
                hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
            }
        }
    }
    return ,$documents
}

function Get-KnowledgeHeader {
    param($Response, [string]$Name)
    [string]@($Response.Headers[$Name])[0]
}

function Invoke-KnowledgeBlob {
    param([hashtable]$Config, [string]$Method, [hashtable]$Document, [hashtable]$Headers,
        [byte[]]$Body, [switch]$AllowMissing)
    $url = "$($Config.AZURE_KNOWLEDGE_STORAGE_ENDPOINT.TrimEnd('/'))/$($Document.container)"
    if ($Document.name) { $url += "/$([Uri]::EscapeDataString($Document.name))" }
    if ($Document['query']) { $url += "?$($Document.query)" }
    $deadline = (Get-Date).AddMinutes(5)
    do {
        $options = @{ Uri = $url; Method = $Method; Headers = $Headers; SkipHttpErrorCheck = $true; TimeoutSec = 120 }
        $options.Headers = $Headers.Clone()
        $options.Headers['x-ms-date'] = [DateTime]::UtcNow.ToString('R', [Globalization.CultureInfo]::InvariantCulture)
        if ($null -ne $Body) { $options.Body = $Body; $options.ContentType = 'text/plain; charset=utf-8' }
        $response = Invoke-WebRequest @options
        $status = [int]$response.StatusCode
        if ($status -eq 404 -and $AllowMissing) { return $null }
        if ($status -ge 200 -and $status -lt 300) { return $response }
        if ($status -in 401,403 -and (Get-Date) -lt $deadline) { Start-Sleep -Seconds 15; continue }
        throw "Knowledge Blob $Method failed: HTTP $status."
    } while ($true)
}

function Get-LabDocumentStorage {
    param([hashtable]$Config)
    $id = $Config.AZURE_KNOWLEDGE_STORAGE_RESOURCE_ID
    $prefix = "/subscriptions/$($Config.AZURE_SUBSCRIPTION_ID)/resourceGroups/$($Config.AZURE_RESOURCE_GROUP)/providers/Microsoft.Storage/storageAccounts/"
    if (-not $id -or -not $id.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Knowledge Storage must belong to the authenticated participant resource group.'
    }
    $storage = Invoke-LabRequest $Config GET "https://management.azure.com$id`?api-version=2023-05-01"
    if ($storage.properties.primaryEndpoints.blob -ne $Config.AZURE_KNOWLEDGE_STORAGE_ENDPOINT) {
        throw 'Knowledge Storage endpoint differs from the core deployment output.'
    }
    if ($storage.properties.allowSharedKeyAccess -ne $false -or $storage.properties.allowBlobPublicAccess -ne $false) {
        throw 'Document Storage must disable keys and anonymous blobs.'
    }
    return $storage
}

function Sync-LabDocuments {
    param([hashtable]$Config)
    $storage = Get-LabDocumentStorage $Config
    if ($storage.properties.publicNetworkAccess -ne 'Enabled' -or $storage.properties.networkAcls.defaultAction -ne 'Allow') {
        throw 'Document upload requires the approved public Entra-only document endpoint.'
    }
    $token = Invoke-LabCli az @('account', 'get-access-token', '--subscription', $Config.AZURE_SUBSCRIPTION_ID,
        '--resource', 'https://storage.azure.com/', '--query', 'accessToken', '-o', 'tsv')
    $headers = @{ Authorization = "Bearer $token"; 'x-ms-version' = '2023-11-03' }
    $documents = Get-KnowledgeDocuments -Root $Config.Lab5AssetRoot
    foreach ($source in $script:Sources) {
        $listing = Invoke-KnowledgeBlob $Config GET @{
            container = $source.container; name = ''; query = 'restype=container&comp=list&maxresults=5000'
        } $headers
        $xml = [xml]([string]$listing.Content).TrimStart([char]0xFEFF)
        $marker = $xml.SelectSingleNode('/EnumerationResults/NextMarker')
        if ($marker -and $marker.InnerText) { throw 'Knowledge container exceeds the reviewed listing bound.' }
        $expected = @($documents | Where-Object { $_.container -eq $source.container } | ForEach-Object { $_.name })
        foreach ($blob in $xml.SelectNodes('/EnumerationResults/Blobs/Blob')) {
            if ($blob.Name -cnotin $expected) {
                throw 'Removed or unexpected Blob document detected; reconcile owned source deletions explicitly before deployment.'
            }
        }
    }
    $changed = @{}
    $modified = @{}
    foreach ($document in $documents) {
        $current = Invoke-KnowledgeBlob $Config HEAD $document $headers -AllowMissing
        if ($current -and (Get-KnowledgeHeader $current 'x-ms-meta-bootcamp') -ne 'foundry-bootcamp-lab5') {
            throw 'Refusing to overwrite a document without workshop ownership metadata.'
        }
        if (-not $current -or (Get-KnowledgeHeader $current 'x-ms-meta-source_hash') -cne $document.hash) {
            $write = $headers.Clone()
            $write['x-ms-blob-type'] = 'BlockBlob'
            $write['x-ms-meta-bootcamp'] = 'foundry-bootcamp-lab5'
            $write['x-ms-meta-source_hash'] = $document.hash
            $write['Content-MD5'] = [Convert]::ToBase64String([Security.Cryptography.MD5]::HashData($document.bytes))
            if ($current) { $write['If-Match'] = Get-KnowledgeHeader $current ETag }
            else { $write['If-None-Match'] = '*' }
            $current = Invoke-KnowledgeBlob $Config PUT $document $write $document.bytes
            $changed[$document.container] = $true
        }
        $time = [DateTimeOffset]::Parse((Get-KnowledgeHeader $current 'Last-Modified'), [Globalization.CultureInfo]::InvariantCulture)
        if (-not $modified.ContainsKey($document.container) -or $time -gt $modified[$document.container]) {
            $modified[$document.container] = $time
        }
    }
    Write-Host "Blob knowledge documents: $($documents.Count) files verified; $($changed.Count) containers changed."
    return @{ documents = $documents; changed = $changed; modified = $modified }
}

function New-LabKnowledgeSource {
    param([hashtable]$Config, [hashtable]$Source)
    return @{
        name = $Source.name; kind = 'azureBlob'
        description = "Bootcamp knowledge-documents: $($Config.AZURE_KNOWLEDGE_STORAGE_RESOURCE_ID)/$($Source.container)"
        azureBlobParameters = @{
            connectionString = "ResourceId=$($Config.AZURE_KNOWLEDGE_STORAGE_RESOURCE_ID)"
            containerName = $Source.container
            ingestionParameters = @{
                networkAccessMode = 'public'; contentExtractionMode = 'minimal'; disableImageVerbalization = $true
                ingestionSchedule = $null
                embeddingModel = @{ kind = 'azureOpenAI'; azureOpenAIParameters = @{
                    resourceUri = "https://$($Config.AZURE_AI_ACCOUNT_NAME).openai.azure.com"
                    deploymentId = $Config.EMBEDDING_MODEL_DEPLOYMENT_NAME; modelName = 'text-embedding-3-small'
                }}
            }
        }
    }
}

function Wait-LabKnowledgeSource {
    param([hashtable]$Config, [hashtable]$Source, [DateTimeOffset]$Modified)
    $base = "$($Config.AZURE_SEARCH_ENDPOINT)/knowledgesources/$($Source.name)"
    $deadline = (Get-Date).AddMinutes(15)
    do {
        $status = Invoke-LabRequest $Config GET "$base/status?api-version=$script:Api"
        $last = $status['lastSynchronizationState']
        if ($last -and $last['endTime'] -and [DateTimeOffset]$last.endTime -ge $Modified) {
            if (-not $last.ContainsKey('itemsUpdatesFailed') -or [int]$last.itemsUpdatesFailed -gt 0 -or
                ($last.ContainsKey('status') -and $last.status -ne 'success') -or
                @($last['errors'] | Where-Object { $null -ne $_ }).Count) {
                throw "Knowledge source $($Source.name) failed ingestion; inspect its status before cutover."
            }
            return Invoke-LabRequest $Config GET "$base`?api-version=$script:Api"
        }
        if ((Get-Date) -ge $deadline) { throw "Knowledge source $($Source.name) has not completed current Blob ingestion." }
        Start-Sleep -Seconds 10
    } while ($true)
}

function Sync-LabKnowledgeContent {
    param([hashtable]$Config)
    if ([string]::IsNullOrWhiteSpace($Config['JUDGE_MODEL_DEPLOYMENT_NAME'])) {
        throw 'Knowledge retrieval requires the configured judge model deployment.'
    }
    $uploaded = Sync-LabDocuments $Config
    foreach ($source in $script:Sources) {
        $desired = New-LabKnowledgeSource $Config $source
        $url = "$($Config.AZURE_SEARCH_ENDPOINT)/knowledgesources/$($source.name)?api-version=$script:Api"
        $current = Invoke-LabRequest $Config GET $url -AllowMissing
        $minimum = $uploaded.modified[$source.container]
        if (-not $current) {
            $null = Invoke-LabRequest $Config PUT $url $desired
            $current = Invoke-LabRequest $Config GET $url
        }
        else {
            $expected = @{
                name = $desired.name; kind = 'azureBlob'; description = $desired.description
                azureBlobParameters = @{ containerName = $source.container; ingestionParameters = @{
                    contentExtractionMode = 'minimal'; disableImageVerbalization = $true; networkAccessMode = 'public'
                    embeddingModel = @{ azureOpenAIParameters = @{
                        deploymentId = $Config.EMBEDDING_MODEL_DEPLOYMENT_NAME; modelName = 'text-embedding-3-small'
                    }}
                }}
            }
            if (-not (Test-LabContains $current $expected) -or
                $current.azureBlobParameters.ingestionParameters['ingestionSchedule']) {
                throw 'Existing knowledge source differs or is not owned; do not regenerate it.'
            }
            $status = Invoke-LabRequest $Config GET "$($Config.AZURE_SEARCH_ENDPOINT)/knowledgesources/$($source.name)/status?api-version=$script:Api"
            $last = $status['lastSynchronizationState']
            if ($uploaded.changed[$source.container] -or -not $last -or -not $last['endTime'] -or
                ($last.ContainsKey('status') -and $last.status -ne 'success') -or [int]$last['itemsUpdatesFailed'] -gt 0 -or
                [DateTimeOffset]$last.endTime -lt $minimum) {
                $indexer = $current.azureBlobParameters.createdResources.indexer
                $minimum = [DateTimeOffset]::UtcNow
                try { $null = Invoke-LabRequest $Config POST "$($Config.AZURE_SEARCH_ENDPOINT)/indexers/$indexer/run?api-version=$script:Api" }
                catch { if ($_.Exception.Message -notlike '*HTTP 409*') { throw } }
            }
        }
        $ready = if ($Config['VERIFY_LAB5']) { Wait-LabKnowledgeSource $Config $source $minimum } else { $current }
        $index = $ready.azureBlobParameters.createdResources.index
        if (-not $index -or $index -notmatch '^[a-z0-9-]+$') { throw 'Knowledge source returned an unexpected index name.' }
        $Config[$source.setting] = $index
        if (-not $Config['VERIFY_LAB5']) {
            Write-Host "Knowledge source $($source.name): configured; ingestion runs asynchronously."
            continue
        }
        $schema = Invoke-LabRequest $Config GET "$($Config.AZURE_SEARCH_ENDPOINT)/indexes/$index`?api-version=$script:Api"
        $vectors = @($schema.fields | Where-Object { $_['dimensions'] })
        if (-not $vectors.Count -or @($vectors | Where-Object { $_.dimensions -ne 1536 }).Count) {
            throw 'Knowledge indexes must use actual 1536-dimensional small embedding vectors.'
        }
        $urlField = @($schema.fields | Where-Object { $_.name -in 'blob_url', 'url' })
        if ($urlField.Count -ne 1) { throw 'Knowledge index must expose one supported source URL field.' }
        $urlField = $urlField[0].name
        $page = Invoke-LabRequest $Config POST "$($Config.AZURE_SEARCH_ENDPOINT)/indexes/$index/docs/search?api-version=$script:Api" @{
            search = '*'; select = $urlField; top = 1000
        }
        $urls = @{}
        foreach ($item in $page.value) { $urls[[Uri]::UnescapeDataString($item[$urlField])] = $true }
        foreach ($doc in @($uploaded.documents | Where-Object { $_.container -eq $source.container })) {
            $url = "$($Config.AZURE_KNOWLEDGE_STORAGE_ENDPOINT)$($doc.container)/$($doc.name)"
            if (-not $urls.ContainsKey($url)) { throw "Indexed source coverage is missing $($doc.name)." }
        }
        Write-Host "Knowledge source $($source.name): Blob ingestion and source coverage verified."
    }
    $name = 'lab5-support-knowledge'
    $desired = @{
        name = $name; description = 'Bootcamp knowledge-documents knowledge base'
        knowledgeSources = @($script:Sources | ForEach-Object { @{ name = $_.name } })
        models = @(@{ kind = 'azureOpenAI'; azureOpenAIParameters = @{
            resourceUri = "https://$($Config.AZURE_AI_ACCOUNT_NAME).openai.azure.com"
            deploymentId = $Config.JUDGE_MODEL_DEPLOYMENT_NAME; modelName = 'gpt-5.4-nano'
        }})
        retrievalReasoningEffort = @{ kind = 'low' }; outputMode = 'extractiveData'
        retrieveDefaults = @{ maxRuntimeInSeconds = 45; maxOutputDocuments = 8; maxOutputSizeInTokens = 9000 }
    }
    $url = "$($Config.AZURE_SEARCH_ENDPOINT)/knowledgebases/$name`?api-version=$script:Api"
    $current = Invoke-LabRequest $Config GET $url -AllowMissing
    if ($current -and $current.description -ne $desired.description) { throw 'Existing knowledge base is not owned by this workshop.' }
    if (-not $current -or -not (Test-LabContains $current $desired)) { $null = Invoke-LabRequest $Config PUT $url $desired }
    foreach ($entry in @{ KNOWLEDGE_BASE_NAME = $name
        KNOWLEDGE_BASE_MCP_ENDPOINT = "$($Config.AZURE_SEARCH_ENDPOINT)/knowledgebases/$name/mcp?api-version=$script:Api" }.GetEnumerator()) {
        $Config[$entry.Key] = $entry.Value
    }
}

function Sync-LabKnowledgeBase {
    param([hashtable]$Config)
    if ($Config['KNOWLEDGE_PUBLIC_ACCESS_APPROVED'] -ne 'true') {
        throw 'Public document access needs approval: deploy-knowledge.ps1 -ApprovePublicDocumentAccess.'
    }
    $storage = Get-LabDocumentStorage $Config
    if ($storage.properties.publicNetworkAccess -ne 'Enabled' -or
        $storage.properties.networkAcls.defaultAction -ne 'Allow') {
        throw 'Public document endpoint is unavailable; provision the approved Bicep dependency or resolve policy.'
    }
    Sync-LabKnowledgeContent $Config
}

function Test-LabKnowledgeBase {
    param([hashtable]$Config)
    $result = Invoke-LabRequest $Config POST (
        "$($Config.AZURE_SEARCH_ENDPOINT)/knowledgebases/$($Config.KNOWLEDGE_BASE_NAME)/retrieve?api-version=$script:Api"
    ) @{
        messages = @(@{ role = 'user'; content = @(@{ type = 'text'; text = 'Standard support on Saturday; export CSV row and file size limits for version 4.2' }) })
        retrievalReasoningEffort = @{ kind = 'low' }; outputMode = 'extractiveData'; includeActivity = $true
        maxRuntimeInSeconds = 45; maxOutputDocuments = 8; maxOutputSize = 9000
        knowledgeSourceParams = @($script:Sources | ForEach-Object { @{
            knowledgeSourceName = $_.name; kind = 'azureBlob'; alwaysQuerySource = $true; failOnError = $true
            includeReferences = $true; includeReferenceSourceData = $true
        }})
    }

    if (-not $result.response.Count -or -not $result.references.Count) { throw 'Knowledge base returned no grounded results or references.' }
    foreach ($source in $script:Sources) {
        if (-not @($result.activity | Where-Object { $_['knowledgeSourceName'] -eq $source.name }).Count) {
            throw "Knowledge base did not retrieve $($source.name)."
        }
    }
    Write-Host 'Foundry IQ knowledge base verified: KB and policies retrieved with source references.'
}

function Test-LabKnowledgeMcp {
        param([hashtable]$Config)
        $token = Invoke-LabCli az @('account', 'get-access-token', '--subscription', $Config.AZURE_SUBSCRIPTION_ID,
            '--resource', 'https://search.azure.com/', '--query', 'accessToken', '-o', 'tsv')
        $headers = @{ Authorization = "Bearer $token"; Accept = 'application/json, text/event-stream' }
        $messages = @(
            @{ jsonrpc = '2.0'; id = 1; method = 'initialize'; params = @{
                protocolVersion = '2025-03-26'; capabilities = @{}; clientInfo = @{ name = 'bootcamp-readiness'; version = '1' }
            }}
            @{ jsonrpc = '2.0'; method = 'notifications/initialized' }
            @{ jsonrpc = '2.0'; id = 2; method = 'tools/list'; params = @{} }
        )
        foreach ($message in $messages) {
            $response = Invoke-WebRequest -Uri $Config.KNOWLEDGE_BASE_MCP_ENDPOINT -Method POST -Headers $headers `
                -ContentType 'application/json' -Body ($message | ConvertTo-Json -Depth 20 -Compress) -TimeoutSec 60
            $session = Get-KnowledgeHeader $response 'Mcp-Session-Id'
            if ($session) { $headers['Mcp-Session-Id'] = $session }
            if ($message.method -ne 'tools/list') { continue }
            $text = [string]$response.Content
            if ($text.StartsWith('event:') -or $text.StartsWith('data:')) {
                $text = @($text -split '\r?\n' | Where-Object { $_.StartsWith('data:') } |
                    ForEach-Object { $_.Substring(5).Trim() }) -join "`n"
            }
            $rpc = $text | ConvertFrom-Json -AsHashtable -Depth 100
            if ($rpc['error'] -or -not @($rpc.result.tools | Where-Object {
                $_.name -eq 'knowledge_base_retrieve' -and $_.inputSchema.type -eq 'object'
            }).Count) { throw 'Knowledge MCP has no supported knowledge_base_retrieve tool schema.' }
        }
        Write-Host 'Knowledge MCP initialization and retrieval tool schema verified.'
    }

Export-ModuleMember -Function Get-KnowledgeDocuments, Invoke-KnowledgeBlob, Sync-LabDocuments,
    Get-LabDocumentStorage, New-LabKnowledgeSource, Wait-LabKnowledgeSource, Sync-LabKnowledgeContent,
    Sync-LabKnowledgeBase, Test-LabKnowledgeBase, Test-LabKnowledgeMcp
