#Requires -Version 7.2
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$script:Root = Split-Path $PSScriptRoot -Parent
$script:Models = (Get-Content (Join-Path $script:Root 'lab-config.json') -Raw | ConvertFrom-Json -AsHashtable).modelDeployments
$script:Arm = 'https://management.azure.com'
$script:FoundryApi = '2025-06-01'
$script:SearchApi = '2026-11-01-preview'

$script:TokenRefreshMargin = [TimeSpan]::FromMinutes(10)

function Assert-Ready([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw [InvalidOperationException]::new($Message) }
}

function Test-ReadinessTokenFresh($Entry) {
    # Valid beyond the refresh margin, or (when az itself still hands back a token inside the margin) asked for less
    # than a minute ago and not yet about to expire.
    $now = [DateTimeOffset]::UtcNow
    $Entry -and ($Entry.ExpiresOn -gt $now.Add($script:TokenRefreshMargin) -or
        ($Entry.FetchedAt -gt $now.AddMinutes(-1) -and $Entry.ExpiresOn -gt $now.AddMinutes(1)))
}

function Get-ReadinessToken([hashtable]$Context, [string]$Audience) {
    # One az call per audience while the token lasts: spawning az for every GET dominates the run time.
    $key = "Token:$Audience"
    if (Test-ReadinessTokenFresh $Context[$key]) { return $Context[$key].Value }
    # A parallel runner can hand in tokens (READINESS_TOKEN_MANAGEMENT, _AI, _SEARCH, _STORAGE) with their expiry in
    # READINESS_TOKEN_*_EXPIRES_ON (Unix seconds): many concurrent az processes contend on the MSAL cache lock and take
    # a minute per token. A handed-in token without expiry, or close to it, is ignored in favour of the CLI.
    $name = "READINESS_TOKEN_$(([uri]$Audience).Host.Split('.')[0].ToUpperInvariant())"
    $supplied = [Environment]::GetEnvironmentVariable($name)
    $suppliedExpiry = 0L
    if ($supplied -and [long]::TryParse([string][Environment]::GetEnvironmentVariable("${name}_EXPIRES_ON"), [ref]$suppliedExpiry)) {
        $entry = @{ Value = $supplied; ExpiresOn = [DateTimeOffset]::FromUnixTimeSeconds($suppliedExpiry); FetchedAt = [DateTimeOffset]::MinValue }
        if (Test-ReadinessTokenFresh $entry) {
            $Context[$key] = $entry
            return $supplied
        }
    }
    $raw = & az account get-access-token --subscription $Context.SubscriptionId --resource $Audience.TrimEnd('/') -o json --only-show-errors
    if ($LASTEXITCODE -ne 0 -or -not $raw) { throw [System.IO.IOException]::new("Could not obtain an Entra token for $Audience. Sign in with az login.") }
    $response = ($raw -join "`n") | ConvertFrom-Json
    # Expiry from the CLI's metadata: expires_on (Unix seconds) or, on older CLIs, expiresOn in local time.
    $expiresOn = if ($response.PSObject.Properties['expires_on'] -and $response.expires_on) {
        [DateTimeOffset]::FromUnixTimeSeconds([long]$response.expires_on)
    } elseif ($response.PSObject.Properties['expiresOn'] -and $response.expiresOn) {
        [DateTimeOffset]::new([datetime]::Parse([string]$response.expiresOn, [Globalization.CultureInfo]::InvariantCulture))
    } else { [DateTimeOffset]::UtcNow }
    if (-not $response.accessToken) { throw [System.IO.IOException]::new("Could not obtain an Entra token for $Audience. Sign in with az login.") }
    $Context[$key] = @{ Value = [string]$response.accessToken; ExpiresOn = $expiresOn; FetchedAt = [DateTimeOffset]::UtcNow }
    return $Context[$key].Value
}

function Invoke-ReadinessGet {
    param([hashtable]$Context, [string]$Uri, [string]$Audience = 'https://management.azure.com/',
        [hashtable]$Headers = @{}, [switch]$Raw)
    $target = [uri]$Uri
    $allowed = $target.Scheme -eq 'https' -and $target.Port -eq 443 -and -not $target.UserInfo -and (
        ($Audience -eq 'https://management.azure.com/' -and $target.Host -eq 'management.azure.com') -or
        ($Audience -eq 'https://ai.azure.com/' -and $target.Host -eq $Context.FoundryHost) -or
        ($Audience -eq 'https://search.azure.com/' -and $target.Host -eq $Context.SearchHost) -or
        ($Audience -eq 'https://storage.azure.com/' -and $target.Host -in @($Context.BlobHost, $Context.TableHost)))
    if (-not $allowed) { throw [Security.SecurityException]::new('Refusing to send an Entra token to an unrecognized endpoint.') }
    if ($Context.Cache.ContainsKey($Uri)) { return $Context.Cache[$Uri] }
    $token = Get-ReadinessToken $Context $Audience
    $requestHeaders = $Headers.Clone()
    $requestHeaders.Authorization = "Bearer $($token -join '')"
    if ($Audience -eq 'https://storage.azure.com/') {
        $requestHeaders['x-ms-version'] = '2023-11-03'
        $requestHeaders['x-ms-date'] = [DateTime]::UtcNow.ToString('R')
    }
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        $response = Invoke-WebRequest -Uri $Uri -Method Get -Headers $requestHeaders -TimeoutSec 60 -SkipHttpErrorCheck -MaximumRedirection 0
        $status = [int]$response.StatusCode
        if ($status -eq 404) {
            if ($target.Host -eq $Context.FoundryHost -and
                $response.Content -match 'Subdomain does not map to a resource|Project not found') {
                throw [System.IO.IOException]::new('Foundry data-plane routing is not ready; rerun after propagation. Missing assets cannot yet be determined.')
            }
            return $null
        }
        if ($status -in 429, 502, 503, 504 -and $attempt -lt 3) { Start-Sleep -Seconds (5 * $attempt); continue }
        if ($status -lt 200 -or $status -ge 300) {
            # Never put response bodies, connection credentials or tokens into reports.
            throw [System.IO.IOException]::new("GET $($target.Host)$($target.AbsolutePath) returned HTTP $status; access/service readiness is unverified.")
        }
        $text = if ($response.Content -is [byte[]]) { [Text.Encoding]::UTF8.GetString($response.Content) } else { [string]$response.Content }
        $value = if ($Raw) { $text } else { $text | ConvertFrom-Json -AsHashtable -Depth 100 }
        $Context.Cache[$Uri] = $value
        return $value
    }
}

function Get-ReadinessList {
    param([hashtable]$Context, [string]$Uri, [string]$Audience = 'https://management.azure.com/',
        [string]$Field = 'value', [hashtable]$Headers = @{})
    $seen = @{}
    $origin = [uri]$Uri
    for ($pageNumber = 0; $pageNumber -lt 100; $pageNumber++) {
        if ($seen.ContainsKey($Uri)) { throw [System.IO.IOException]::new('Resource listing did not advance.') }
        $seen[$Uri] = $true
        $page = Invoke-ReadinessGet $Context $Uri $Audience -Headers $Headers
        if ($null -eq $page) { return }
        if (-not $page.ContainsKey($Field)) { throw [System.IO.IOException]::new("Listing has no '$Field' collection.") }
        foreach ($item in $page[$Field]) { $item }
        $next = [string]$page['nextLink']
        if (-not $next) { $next = [string]$page['@odata.nextLink'] }
        if ($next) {
            $nextUri = [uri]$next
            if ($nextUri.Host -ne $origin.Host -or $nextUri.AbsolutePath -ne $origin.AbsolutePath) {
                throw [Security.SecurityException]::new('Resource listing redirected outside its original scope.')
            }
            $Uri = $next
        } elseif ($page['has_more']) {
            $items = @($page[$Field])
            if (-not $items.Count -or -not $items[-1]['id']) { throw [System.IO.IOException]::new('Foundry listing has no continuation ID.') }
            $builder = [UriBuilder]::new($origin)
            $builder.Query = $origin.Query.TrimStart('?') + '&after=' + [uri]::EscapeDataString([string]$items[-1].id)
            $Uri = $builder.Uri.AbsoluteUri
        } else { return }
    }
    throw [System.IO.IOException]::new('Resource listing exceeded 100 pages.')
}

function Get-ReadinessItemOrListedMatch {
    param(
        [hashtable]$Context, [string]$Uri, [string]$ListUri, [string]$Audience,
        [hashtable]$Headers = @{}, [scriptblock]$Match
    )
    try {
        return Invoke-ReadinessGet $Context $Uri $Audience -Headers $Headers
    } catch [System.IO.IOException] {
        if ($_.Exception.Message -notmatch '\bHTTP 401\b') { throw }
    }
    $page = Invoke-ReadinessGet $Context $ListUri $Audience -Headers $Headers
    $items = @($page['value']) + @($page['data'])
    $matches = @($items | Where-Object $Match)
    Assert-Ready ($matches.Count -eq 1) "Expected one item from $ListUri after its single-item endpoint returned HTTP 401; found $($matches.Count)."
    $matches[0]
}

function Get-ReadyResource([hashtable]$Context, [string]$Id, [string]$Api = $script:FoundryApi) {
    $value = Invoke-ReadinessGet $Context "$script:Arm${Id}?api-version=$Api"
    Assert-Ready ($null -ne $value) "Required resource is missing: $Id."
    return $value
}

function Get-ReadySingleton([hashtable]$Context, [string]$Type, [string]$Pattern, [string]$Api) {
    $items = @($Context.Resources | Where-Object { $_.type -eq $Type -and $_.name -like $Pattern })
    Assert-Ready ($items.Count -eq 1) "Expected exactly one $Type matching '$Pattern'; found $($items.Count). No arbitrary resource was selected."
    Get-ReadyResource $Context $items[0].id $Api
}

function New-ReadinessContext([string]$SubscriptionId, [string]$ResourceGroupName) {
    $scope = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroupName"
    $context = @{
        SubscriptionId = $SubscriptionId; ResourceGroupName = $ResourceGroupName; Scope = $scope
        Cache = @{}; FoundryHost = ''; SearchHost = ''; BlobHost = ''; TableHost = ''
    }
    $null = Get-ReadyResource $context $scope '2021-04-01'
    $context.Resources = @(Get-ReadinessList $context "$script:Arm$scope/resources?api-version=2021-04-01")
    return $context
}

function Add-ReadinessCheck([hashtable]$Context, [int]$Lab, [string]$CheckName, [scriptblock]$Check, [string]$Manual = '') {
    $status = 'Pass'
    $detail = 'Matches the documented provisioning contract.'
    try {
        if ($Manual) { $status = 'Manual'; $detail = $Manual }
        else { $null = & $Check }
    } catch [InvalidOperationException] {
        $status = 'Fail'; $detail = $_.Exception.Message
    } catch {
        $status = 'Error'; $detail = $_.Exception.Message
    }
    [pscustomobject][ordered]@{
        Lab = $Lab; Check = $CheckName; Status = $status; Detail = $detail
        SubscriptionId = $Context.SubscriptionId; ResourceGroupName = $Context.ResourceGroupName
    }
}

function Test-ReadySubset($Actual, $Expected) {
    if ($Expected -is [System.Collections.IDictionary]) {
        if ($Actual -isnot [System.Collections.IDictionary]) { return $false }
        foreach ($key in $Expected.Keys) {
            if (-not $Actual.Contains($key) -or -not (Test-ReadySubset $Actual[$key] $Expected[$key])) { return $false }
        }
        return $true
    }
    if ($Expected -is [array]) {
        if ($Actual -isnot [array] -or $Actual.Count -ne $Expected.Count) { return $false }
        $unmatched = [System.Collections.Generic.List[object]]::new()
        foreach ($value in $Actual) { $unmatched.Add($value) }
        foreach ($item in $Expected) {
            $match = -1
            for ($i = 0; $i -lt $unmatched.Count; $i++) {
                if (Test-ReadySubset $unmatched[$i] $item) { $match = $i; break }
            }
            if ($match -lt 0) { return $false }
            $unmatched.RemoveAt($match)
        }
        return $true
    }
    return $Actual -eq $Expected
}

function Assert-ReadySubset($Actual, $Expected, [string]$Message) {
    Assert-Ready (Test-ReadySubset $Actual $Expected) $Message
}

function Get-ReadyRoles([hashtable]$Context, [string]$Scope) {
    @(Get-ReadinessList $Context "$script:Arm$Scope/providers/Microsoft.Authorization/roleAssignments?api-version=2022-04-01&`$filter=atScope()")
}

function Assert-ReadyRole([hashtable]$Context, [string]$Scope, [string]$Principal, [string[]]$Roles) {
    Assert-Ready (-not [string]::IsNullOrWhiteSpace($Principal)) 'Required managed identity principal ID is missing.'
    $grants = @(Get-ReadyRoles $Context $Scope | Where-Object {
        $_.properties.principalId -eq $Principal -and
        ($_.properties.roleDefinitionId -split '/')[-1] -in $Roles -and
        -not $_.properties['condition']
    })
    Assert-Ready ($grants.Count -gt 0) "Required unconditional role ($($Roles -join ' or ')) is missing for principal $Principal on $Scope or its ancestors."
}

function Get-ReadyConnection([hashtable]$Context, [string]$Project, [string]$Name, [hashtable]$Properties) {
    $connection = Get-ReadyResource $Context "$($Context.Account.id)/projects/$Project/connections/$Name" '2026-09-01'
    Assert-ReadySubset $connection.properties $Properties "Connection '$Project/$Name' has incorrect type, target or authentication."
    return $connection
}

function Get-ReadyVersions([hashtable]$Context, [string]$Project, [string]$Kind, [string]$Name) {
    $endpoint = "https://$($Context.FoundryHost)/api/projects/$Project"
    @(Get-ReadinessList $Context "$endpoint/$Kind/$Name/versions?api-version=v1&limit=100" 'https://ai.azure.com/' 'data' `
        -Headers @{ 'Foundry-Features' = 'MicrosoftCopilot=V1Preview' })
}

function Get-ReadyAgent([hashtable]$Context, [string]$Project, [string]$Name, [string]$Kind, [switch]$Oldest) {
    $versions = @(Get-ReadyVersions $Context $Project 'agents' $Name | Sort-Object { [int]$_.version } -Descending:(-not $Oldest))
    Assert-Ready ($versions.Count -gt 0) "Prepared agent '$Project/$Name' has no saved version."
    $agent = $versions[0]
    Assert-Ready ($agent.status -eq 'active' -and $agent.definition.kind -eq $Kind) "Prepared agent '$Project/$Name' is not active with kind '$Kind'."
    return $agent
}

# Names of everything a healthy lab has come from lab-expectations.json, shared with the bootcamp doctor's check-labs.ps1.
$script:Expect = Get-Content (Join-Path $PSScriptRoot 'lab-expectations.json') -Raw | ConvertFrom-Json -AsHashtable

function Get-ReadyPattern([string]$Resource) { "$($script:Expect.resources[$Resource].prefix)*" }

function Test-ReadyCommon([hashtable]$Context, [int]$Lab, [string[]]$Projects, [string[]]$Models) {
    $labSpec = $script:Expect.labs["$Lab"]
    Add-ReadinessCheck $Context $Lab 'Foundry account' {
        $Context.Account = Get-ReadySingleton $Context $script:Expect.resources.foundry.type (Get-ReadyPattern 'foundry') $script:FoundryApi
        Assert-ReadySubset $Context.Account @{
            kind = 'AIServices'; identity = @{ type = 'SystemAssigned' }
            properties = @{ provisioningState = 'Succeeded'; allowProjectManagement = $true; disableLocalAuth = $true; publicNetworkAccess = 'Enabled' }
        } 'Foundry account is not succeeded, project-enabled, public and keyless with a system identity.'
        $subdomain = [string]$Context.Account.properties.customSubDomainName
        Assert-Ready ($subdomain -match '^[a-zA-Z0-9-]+$') 'Foundry custom subdomain is missing or invalid.'
        $Context.FoundryHost = "$subdomain.services.ai.azure.com"
    }
    Add-ReadinessCheck $Context $Lab 'Shared storage and telemetry' {
        $Context.Storage = Get-ReadySingleton $Context $script:Expect.resources.storage.type (Get-ReadyPattern 'storage') '2024-01-01'
        $Context.BlobHost = "$($Context.Storage.name).blob.core.windows.net"
        $Context.TableHost = "$($Context.Storage.name).table.core.windows.net"
        Assert-ReadySubset $Context.Storage.properties @{
            provisioningState = 'Succeeded'; allowSharedKeyAccess = $false; allowBlobPublicAccess = $false
            supportsHttpsTrafficOnly = $true; minimumTlsVersion = 'TLS1_2'; publicNetworkAccess = 'Enabled'
            networkAcls = @{ defaultAction = 'Allow' }
        } 'Shared storage is not ready with the documented Entra-only public access settings.'
        $Context.Insights = Get-ReadySingleton $Context $script:Expect.resources.insights.type (Get-ReadyPattern 'insights') '2020-02-02'
        $Context.Logs = Get-ReadySingleton $Context $script:Expect.resources.logs.type (Get-ReadyPattern 'logs') '2023-09-01'
        Assert-ReadySubset $Context.Insights.properties @{
            WorkspaceResourceId = $Context.Logs.id; DisableLocalAuth = $false
        } 'Application Insights is not connected to the lab workspace with local auth enabled for trace annotations.'
        Assert-ReadySubset $Context.Logs.properties @{ features = @{ disableLocalAuth = $true } } 'Log Analytics local auth must be disabled.'
    }
    foreach ($modelKey in $Models) {
        Add-ReadinessCheck $Context $Lab "Model: $modelKey" {
            $expected = $script:Models[$modelKey]
            $actual = Get-ReadyResource $Context "$($Context.Account.id)/deployments/$($expected.name)"
            Assert-ReadySubset $actual @{
                sku = @{ name = $expected.sku; capacity = $expected.capacity }
                properties = @{ provisioningState = 'Succeeded'; model = @{ name = $expected.model; version = $expected.version } }
            } "Deployment '$($expected.name)' does not match lab-config.json model, version, SKU, capacity or readiness."
        }
    }
    foreach ($project in $Projects) {
        Add-ReadinessCheck $Context $Lab "Project and identity: $project" {
            $value = Get-ReadyResource $Context "$($Context.Account.id)/projects/$project"
            Assert-ReadySubset $value @{
                identity = @{ type = 'SystemAssigned' }; properties = @{ provisioningState = 'Succeeded' }
            } "Project '$project' is not ready with a system identity."
            $Context["Project:$project"] = $value
            Assert-ReadyRole $Context $Context.Account.id $value.identity.principalId @('53ca6127-db72-4b80-b1b0-d745d6d5456d')
        }
        if ($labSpec['projectStorageAccess']) {
            Add-ReadinessCheck $Context $Lab "File upload/storage access: $project identity" {
                Assert-ReadyRole $Context $Context.Storage.id $Context["Project:$project"].identity.principalId @('ba92f5b4-2d11-453d-a403-e96b0029c9fe')
            }
        }
        Add-ReadinessCheck $Context $Lab "Tracing configuration: $project" {
            $connection = Get-ReadyConnection $Context $project $script:Expect.projects[$project].connections.tracing @{
                category = 'AppInsights'; authType = 'ProjectManagedIdentity'; target = $Context.Insights.id
                metadata = @{ ResourceId = $Context.Insights.id }
            }
            Assert-Ready (-not [string]::IsNullOrWhiteSpace($connection.properties.metadata['ApplicationInsightsConnectionString'])) 'Application Insights routing metadata is missing (its value is never reported).'
            $principal = $Context["Project:$project"].identity.principalId
            Assert-ReadyRole $Context $Context.Insights.id $principal @('3913510d-42f4-4e42-8a64-420c390055eb')
            Assert-ReadyRole $Context $Context.Insights.id $principal @('43d0d8ad-25c7-4714-9337-8ba259a9fe05')
        }
    }
    Add-ReadinessCheck $Context $Lab 'Participant direct role assignments' {
        $owners = @(Get-ReadyRoles $Context $Context.Scope | Where-Object {
            $_.properties.principalType -eq 'User' -and $_.properties.scope -eq $Context.Scope -and
            ($_.properties.roleDefinitionId -split '/')[-1] -eq '8e3af657-a8ff-443c-a75c-2fe8c4bcb635' -and -not $_.properties['condition']
        })
        Assert-Ready ($owners.Count -gt 0) 'No directly assigned unconditional participant User Owner found on this resource group; group membership is not inferred.'
        $Context.Participants = @($owners | ForEach-Object { $_.properties.principalId } | Sort-Object -Unique)
        foreach ($principal in $Context.Participants) {
            Assert-ReadyRole $Context $Context.Account.id $principal @('53ca6127-db72-4b80-b1b0-d745d6d5456d')
            if ($labSpec['projectStorageAccess']) {
                Assert-ReadyRole $Context $Context.Storage.id $principal @('ba92f5b4-2d11-453d-a403-e96b0029c9fe')
            }
        }
    }
    Add-ReadinessCheck $Context $Lab 'Live portal and telemetry evidence' {} -Manual 'Inventory/RBAC does not prove participant sign-in, inference, tool execution or trace ingestion. Verify these through the documented participant workflow; this validator sends no paid agent/model traffic.'
    if ($Lab -in 1, 5, 6) {
        # deploy-lab.ps1 removes the participant's direct subscription Reader by design,
        # so subscription-wide visibility is not part of the provisioning contract.
        Add-ReadinessCheck $Context $Lab 'Participant subscription visibility' {} -Manual 'Participants hold only Owner on their resource group; deploy-lab.ps1 removes direct subscription Reader. Verify subscription-scoped portal views (cost, policy) through the documented workflow.'
    }
}

function Test-ReadySearch([hashtable]$Context, [int]$Lab, [string]$Project, [switch]$Baseline) {
    Add-ReadinessCheck $Context $Lab 'Search service and identity access' {
        $Context.Search = Get-ReadySingleton $Context $script:Expect.resources.search.type (Get-ReadyPattern 'search') '2026-11-01'
        $Context.SearchHost = "$($Context.Search.name).search.windows.net"
        Assert-ReadySubset $Context.Search @{
            properties = @{ provisioningState = 'succeeded'; disableLocalAuth = $true; publicNetworkAccess = 'Enabled'; semanticSearch = 'free' }
        } 'Search must be ready, keyless, public and semantic-enabled.'
        Assert-Ready ($Context.Search.sku.name -in 'basic', 'serverless') 'Search SKU must be Basic or serverless; existing Basic is supported.'
        foreach ($principal in @($Context["Project:$Project"].identity.principalId, $Context.Account.identity.principalId) + @($Context.Participants)) {
            Assert-ReadyRole $Context $Context.Search.id $principal @('7ca78c08-252a-4471-8644-bb5ff32d4ba0')
            Assert-ReadyRole $Context $Context.Search.id $principal @('8ebe5a00-799e-43f5-93ac-243d3dce84a7')
        }
        Assert-ReadyRole $Context $Context.Storage.id $Context.Search.identity.principalId @('2a2b9908-6ea1-4ae2-8e65-a410df84e7d1')
    }
    if (-not $Baseline) { return }
    $baselineSpec = $script:Expect.search.baseline
    Add-ReadinessCheck $Context $Lab "Baseline connection and $($baselineSpec.documents) searchable tickets" {
        $null = Get-ReadyConnection $Context $Project $script:Expect.projects[$Project].connections.search @{
            category = 'CognitiveSearch'; authType = 'ProjectManagedIdentity'; target = "https://$($Context.SearchHost)"
            metadata = @{ ResourceId = $Context.Search.id }
        }
        $endpoint = "https://$($Context.SearchHost)"
        $indexName = $baselineSpec.index
        $index = Invoke-ReadinessGet $Context "$endpoint/indexes/${indexName}?api-version=$script:SearchApi" 'https://search.azure.com/'
        Assert-Ready ($null -ne $index) "Baseline index $indexName is missing."
        foreach ($name in 'ticket_id', 'initial_message', 'agent_first_reply', 'resolution_summary') {
            $fields = @($index.fields | Where-Object { $_.name -eq $name -and $_.retrievable })
            Assert-Ready ($fields.Count -eq 1) "Baseline field '$name' is missing or not retrievable."
            if ($name -ne 'ticket_id') { Assert-Ready ([bool]$fields[0].searchable) "Baseline field '$name' is not searchable." }
            else { Assert-Ready ([bool]$fields[0]['key']) 'ticket_id must be the index key.' }
        }
        Assert-Ready (-not @($index.fields | Where-Object { $_['dimensions'] }).Count) 'Shared baseline must remain text-only; no vector fields are expected.'
        $count = Invoke-ReadinessGet $Context "$endpoint/indexes/$indexName/docs/`$count?api-version=$script:SearchApi" 'https://search.azure.com/'
        Assert-Ready ($count -eq $baselineSpec.documents) "Baseline index has $count tickets; exactly $($baselineSpec.documents) are required."
        $result = Invoke-ReadinessGet $Context "$endpoint/indexes/$indexName/docs?api-version=$script:SearchApi&search=password&`$top=1&`$select=ticket_id,initial_message,resolution_summary" 'https://search.azure.com/'
        Assert-Ready (@($result.value).Count -gt 0) 'Baseline keyword search did not return a password ticket.'
        $status = Invoke-ReadinessGet $Context "$endpoint/indexers/$($baselineSpec.indexer)/status?api-version=$script:SearchApi" 'https://search.azure.com/'
        Assert-Ready ($null -ne $status -and $status.lastResult.status -eq 'success' -and $status.lastResult.itemsFailed -eq 0) 'Baseline indexer is missing or its last run did not succeed without failed items.'
    }
}

function Test-ReadyDataset([hashtable]$Context, [int]$Lab, [string]$Project, [Collections.IDictionary]$Spec) {
    $Name = $Spec.name; $Version = $Spec.version
    $Connection = $script:Expect.projects[$Project].connections[$Spec.connection]
    $RelativePath = $Spec.blobPath
    $LocalPath = Join-Path $script:Root $Spec.answerKey
    Add-ReadinessCheck $Context $Lab "Dataset: $Name/$Version" {
        $endpoint = "https://$($Context.FoundryHost)/api/projects/$Project"
        $dataset = Get-ReadinessItemOrListedMatch $Context "$endpoint/datasets/$Name/versions/${Version}?api-version=v1" `
            "$endpoint/datasets?api-version=v1&limit=100" 'https://ai.azure.com/' -Match ({
                $_.name -ceq $Name -and [string]$_.version -ceq [string]$Version
            }.GetNewClosure())
        $blob = "https://$($Context.BlobHost)/$RelativePath"
        Assert-ReadySubset $dataset @{ type = 'uri_file'; connectionName = $Connection; dataUri = $blob } "Dataset '$Name/$Version' is missing or has the wrong backing blob/connection."
        $null = Get-ReadyConnection $Context $Project $Connection @{
            category = 'AzureStorageAccount'; authType = 'AAD'; target = "https://$($Context.BlobHost)"
        }
        $text = Invoke-ReadinessGet $Context $blob 'https://storage.azure.com/' -Raw
        Assert-Ready ($null -ne $text) "Dataset backing blob '$RelativePath' is missing."
        $expected = @(Get-Content -LiteralPath $LocalPath | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json -AsHashtable })
        $Rows = $expected.Count
        $actual = @($text.TrimStart([char]0xFEFF).Trim() -split '\r\n|\n|\r' | ForEach-Object { $_ | ConvertFrom-Json -AsHashtable })
        Assert-Ready ($actual.Count -eq $Rows -and @($actual.id | Sort-Object -Unique).Count -eq $Rows) "Dataset must contain $Rows unique cases."
        foreach ($row in $actual) {
            foreach ($field in 'id', 'query', 'context', 'ground_truth') {
                Assert-Ready ($row[$field] -is [string] -and -not [string]::IsNullOrWhiteSpace($row[$field])) "Dataset has missing or empty '$field'."
            }
        }
        Assert-ReadySubset $actual $expected 'Dataset cases differ from the reviewed answer key (contents are not included in reports).'
    }
}

function Test-ReadyPolicies([hashtable]$Context, [int]$Lab) {
    Add-ReadinessCheck $Context $Lab 'Model eligibility Deny policy' {
        $policy = Get-ReadyResource $Context "$($Context.Scope)/providers/Microsoft.Authorization/policyAssignments/$($script:Expect.policyAssignments.eligibility)" '2024-04-01'
        Assert-ReadySubset $policy.properties @{
            policyDefinitionId = '/providers/Microsoft.Authorization/policyDefinitions/8791d062-ba96-4c34-b604-8538f7e30ca0'
            scope = $Context.Scope; enforcementMode = 'Default'
            parameters = @{ effect = @{ value = 'Deny' }; denyPreviewModels = @{ value = $true }; onlyAllowDirectFromAzure = @{ value = $true } }
        } 'Eligibility assignment must enforce Deny for preview/non-direct-Azure models at the participant RG.'
    }
    Add-ReadinessCheck $Context $Lab 'Approved publishers Audit policy' {
        $policy = Get-ReadyResource $Context "$($Context.Scope)/providers/Microsoft.Authorization/policyAssignments/$($script:Expect.policyAssignments.approvedModels)" '2024-04-01'
        Assert-ReadySubset $policy.properties @{
            policyDefinitionId = '/providers/Microsoft.Authorization/policyDefinitions/aafe3651-cb78-4f68-9f81-e7e41509110f'
            scope = $Context.Scope; enforcementMode = 'Default'
            parameters = @{ effect = @{ value = 'Audit' }; allowedPublishers = @{ value = @('OpenAI', 'Mistral AI') }; allowedAssetIds = @{ value = @() } }
        } 'Approved publishers assignment must Audit exactly OpenAI/Mistral AI without asset exceptions.'
    }
    Add-ReadinessCheck $Context $Lab 'Policy evaluation evidence' {} -Manual 'Inspect Policy Compliance state and last evaluation time, plus exemptions and inherited assignments. Assignment configuration alone does not prove evaluated compliance; RG Owner can change RG-scoped policies.'
}

function Test-ReadyLab1([hashtable]$Context) {
    $project = $script:Expect.labs['1'].projects[0]
    $endpoint = "https://$($Context.FoundryHost)/api/projects/$project"
    Add-ReadinessCheck $Context 1 'Read-only File Search and Toolbox API prerequisites' {
        foreach ($route in @(
            'openai/v1/files?limit=1',
            'openai/v1/vector_stores?limit=1',
            'toolboxes?api-version=v1&limit=1'
        )) {
            $headers = if ($route -like 'toolboxes*') { @{ 'Foundry-Features' = 'MicrosoftCopilot=V1Preview' } } else { @{} }
            $value = Invoke-ReadinessGet $Context "$endpoint/$route" 'https://ai.azure.com/' -Headers $headers
            Assert-Ready ($null -ne $value) "Required File Search API route is unavailable: $route."
        }
    }
    Add-ReadinessCheck $Context 1 'File Search, five-tool toolbox and model router availability' {} -Manual 'Without mutating the event, this validator proves project/participant Blob access and read access to the Files, Vector Stores and Toolboxes APIs. Only a paid organizer portal create can prove a new upload/index/vector store, toolbox save and all five tool invocations. IT-Support-Assistant and contoso-it-toolbox are participant-created, not provisioning requirements.'
}

function Test-ReadyLab5([hashtable]$Context) {
    $project = $script:Expect.labs['5'].projects[0]
    $spec = $script:Expect.projects[$project]
    $endpoint = "https://$($Context.FoundryHost)/api/projects/$project"
    $guardrailName = $script:Expect.raiPolicies.guardrail
    $guardrailId = "$($Context.Account.id)/raiPolicies/$guardrailName"
    Add-ReadinessCheck $Context 5 'Synchronous blocking output PII guardrail' {
        $guardrail = Get-ReadyResource $Context $guardrailId '2026-09-01'
        $names = @(Get-Content (Join-Path $script:Root 'lab5\pii-filter-names.json') -Raw | ConvertFrom-Json)
        Assert-ReadySubset $guardrail.properties @{ mode = 'Blocking'; basePolicyName = 'Microsoft.DefaultV2' } 'Guardrail must use synchronous Blocking mode and Microsoft.DefaultV2.'
        foreach ($name in $names) {
            $filters = @($guardrail.properties.contentFilters | Where-Object {
                $_.name -ceq $name -and $_.source -eq 'Completion' -and $_.enabled -eq $true -and $_.blocking -eq $true
            })
            Assert-Ready ($filters.Count -eq 1) "Output PII filter '$name' must be enabled and blocking."
        }
    }
    Add-ReadinessCheck $Context 5 'Support calls Function, Table and runtime identities' {
        $Context.Function = Get-ReadySingleton $Context $script:Expect.resources.supportCalls.type (Get-ReadyPattern 'supportCalls') '2024-11-01'
        Assert-Ready ($Context.Function.kind -like '*functionapp*' -and $Context.Function.properties.state -eq 'Running' -and $Context.Function.properties.httpsOnly) 'Support calls Function App is not a running HTTPS Function.'
        Assert-Ready (-not [string]::IsNullOrWhiteSpace($Context.Function.tags['bootcamp-package-sha256'])) 'Support calls code package deployment marker is missing.'
        $tableId = "$($Context.Storage.id)/tableServices/default/tables/$($script:Expect.storageTables.supportCalls)"
        $null = Get-ReadyResource $Context $tableId '2024-01-01'
        $principal = $Context.Function.identity.principalId
        foreach ($role in 'b7e6dc6d-f1e8-4753-8033-0f276bb0955b', '974c5e8b-45b9-4653-ba55-5f855dd0fb88') {
            Assert-ReadyRole $Context $Context.Storage.id $principal @($role)
        }
        Assert-ReadyRole $Context $tableId $principal @('0a9a7e1f-b9d0-4cc4-a60d-0319b160aaa3')
        Assert-ReadyRole $Context $Context.Insights.id $principal @('3913510d-42f4-4e42-8a64-420c390055eb')
        Assert-ReadyRole $Context $Context.Account.id $Context.Search.identity.principalId @('5e0bd9bd-7b93-4f28-af87-19fc36ad61bd')
        foreach ($participant in $Context.Participants) {
            Assert-ReadyRole $Context $tableId $participant @('0a9a7e1f-b9d0-4cc4-a60d-0319b160aaa3')
        }
        $Context.CallsEndpoint = "https://$($Context.Function.properties.defaultHostName)/runtime/webhooks/mcp"
        $null = Get-ReadyConnection $Context $project $spec.connections.supportCalls @{
            category = 'RemoteTool'; authType = 'CustomKeys'; target = $Context.CallsEndpoint
            metadata = @{ ResourceId = $Context.Function.id }
        }
    }
    Add-ReadinessCheck $Context 5 'SupportCalls seed records exist in Table Storage' {
        $records = @(Get-Content (Join-Path $script:Root '..\labs\05-integrate\data\call-records\seed.json') -Raw | ConvertFrom-Json -AsHashtable)
        foreach ($record in $records) {
            $uri = "https://$($Context.TableHost)/$($script:Expect.storageTables.supportCalls)(PartitionKey='$($record.customer_id)',RowKey='$($record.call_id)')"
            $actual = Invoke-ReadinessGet $Context $uri 'https://storage.azure.com/' -Headers @{ Accept = 'application/json;odata=nometadata' }
            Assert-Ready ($null -ne $actual) "Seed call '$($record.call_id)' for '$($record.customer_id)' is missing."
            # Provisioning preserves existing calls on reruns; participant edits are not overwritten.
            Assert-ReadySubset $actual @{ PartitionKey = $record.customer_id; RowKey = $record.call_id } 'Stored support call has the wrong customer/call key.'
            foreach ($field in 'title', 'description', 'status', 'resolution', 'created_at', 'updated_at') {
                Assert-Ready ($actual.ContainsKey($field)) "Stored call '$($record.call_id)' is missing field '$field'."
            }
        }
    }
    Add-ReadinessCheck $Context 5 'Knowledge sources, ingestion, vectors and base' {
        $search = "https://$($Context.SearchHost)"
        foreach ($source in $script:Expect.search.knowledgeSources) {
            $uri = "$search/knowledgesources/$($source.name)"
            $actual = Invoke-ReadinessGet $Context "${uri}?api-version=$script:SearchApi" 'https://search.azure.com/'
            Assert-ReadySubset $actual @{
                kind = 'azureBlob'; azureBlobParameters = @{
                    containerName = $source.container
                    ingestionParameters = @{
                        contentExtractionMode = 'minimal'; disableImageVerbalization = $true; networkAccessMode = 'public'
                        embeddingModel = @{ azureOpenAIParameters = @{ deploymentId = $script:Models.embedding.name; modelName = $script:Models.embedding.model } }
                    }
                }
            } "Knowledge source '$($source.name)' has incorrect container/ingestion/embedding settings."
            # The Search API returns '<redacted>' for connection strings on GET.
            $connectionString = [string]$actual.azureBlobParameters['connectionString']
            Assert-Ready ($connectionString -eq '<redacted>' -or $connectionString -like "*ResourceId=$($Context.Storage.id)*") 'Knowledge source does not use the lab storage managed identity.'
            $status = Invoke-ReadinessGet $Context "$uri/status?api-version=$script:SearchApi" 'https://search.azure.com/'
            $last = $status['lastSynchronizationState']
            Assert-Ready ($null -ne $last -and $last['endTime'] -and $last['itemsUpdatesFailed'] -eq 0 -and
                (-not $last.ContainsKey('status') -or $last.status -eq 'success') -and -not @($last['errors'] | Where-Object { $_ }).Count) "Knowledge source '$($source.name)' has not ingested successfully."
            $indexName = [string]$actual.azureBlobParameters.createdResources.index
            Assert-Ready ($indexName -match '^[a-z0-9-]+$') 'Generated knowledge index name is missing or invalid.'
            $schema = Invoke-ReadinessGet $Context "$search/indexes/${indexName}?api-version=$script:SearchApi" 'https://search.azure.com/'
            $vectors = @($schema.fields | Where-Object { $_['dimensions'] })
            Assert-Ready ($vectors.Count -gt 0 -and -not @($vectors | Where-Object { $_.dimensions -ne 1536 }).Count) 'Lab5 knowledge must have 1536-dimensional embedding fields.'
            $count = Invoke-ReadinessGet $Context "$search/indexes/$indexName/docs/`$count?api-version=$script:SearchApi" 'https://search.azure.com/'
            Assert-Ready ($count -gt 0) "Knowledge source '$($source.name)' generated an empty index."
        }
        $baseName = $script:Expect.search.knowledgeBases.support
        $base = Invoke-ReadinessGet $Context "$search/knowledgebases/${baseName}?api-version=$script:SearchApi" 'https://search.azure.com/'
        Assert-ReadySubset $base @{
            knowledgeSources = @($script:Expect.search.knowledgeSources | ForEach-Object { @{ name = $_.name } })
            models = @(@{ kind = 'azureOpenAI'; azureOpenAIParameters = @{ deploymentId = $script:Models.judge.name; modelName = $script:Models.judge.model } })
            retrievalReasoningEffort = @{ kind = 'low' }; outputMode = 'extractiveData'
        } 'Lab5 knowledge base sources/reasoning/output/judge model differ.'
        $Context.KnowledgeEndpoint = "$search/knowledgebases/$baseName/mcp?api-version=$script:SearchApi"
        $null = Get-ReadyConnection $Context $project $spec.connections.knowledge @{
            category = 'RemoteTool'; authType = 'ProjectManagedIdentity'; target = $Context.KnowledgeEndpoint; audience = 'https://search.azure.com/'
        }
    }
    foreach ($agentSpec in @($spec.agents.Values | Where-Object { $_.kind -eq 'prompt' -and $_['definition'] })) {
        $name = $agentSpec.name
        Add-ReadinessCheck $Context 5 "Prepared agent tools, approval boundary and guardrail: $name" {
            $actual = Get-ReadyAgent $Context $project $name $agentSpec.kind
            $expected = Get-Content (Join-Path $script:Root $agentSpec.definition) -Raw | ConvertFrom-Json -AsHashtable
            $expected.Remove('name'); $expected.Remove('metadata')
            $expected.model = $script:Models.chat.name
            $expected.rai_config.rai_policy_name = $guardrailId
            foreach ($tool in $expected.tools) {
                switch ($tool['server_label']) {
                    'support-calls' { $tool.server_url = $Context.CallsEndpoint }
                    'knowledge-base' { $tool.server_url = $Context.KnowledgeEndpoint }
                }
            }
            Assert-ReadySubset $actual.definition $expected "Agent '$name' does not match the reviewed model, tools, skill pins, instructions, approval boundary or guardrail."
            $Context["Agent:$name"] = $actual
        }
    }
    Add-ReadinessCheck $Context 5 'Four published skill version pins' {
        foreach ($name in $spec.skills) {
            $skill = Invoke-ReadinessGet $Context "$endpoint/skills/$name/versions/1?api-version=v1" 'https://ai.azure.com/'
            Assert-Ready ($null -ne $skill -and [string]$skill.version -eq '1') "Published skill '$name/1' is missing."
        }
    }
    Add-ReadinessCheck $Context 5 'Hosted Copilot SDK agent, toolbox and instance roles' {
        $agent = Get-ReadyAgent $Context $project $spec.agents.hosted.name $spec.agents.hosted.kind
        Assert-ReadySubset $agent.definition.environment_variables @{
            AZURE_AI_MODEL_DEPLOYMENT_NAME = $script:Models.chat.name; SUPPORT_GUARDRAIL_NAME = $guardrailName
        } 'Hosted agent model or guardrail setting differs.'
        $toolbox = $spec.toolboxes.hosted
        $versions = @(Get-ReadyVersions $Context $project 'toolboxes' $toolbox)
        $matching = @($versions | Where-Object {
            "$endpoint/toolboxes/$toolbox/versions/$($_.version)/mcp?api-version=v1" -ceq $agent.definition.environment_variables.TOOLBOX_ENDPOINT
        })
        Assert-Ready ($matching.Count -eq 1) 'Hosted toolbox endpoint is not pinned to an existing version.'
        Assert-ReadySubset $matching[0] @{
            policies = @{ rai_config = @{ rai_policy_name = $guardrailId } }
            tools = $Context["Agent:$($spec.agents.copilot.name)"].definition.tools
        } 'Hosted toolbox must expose the reviewed support tools/approval boundary and guardrail.'
        Assert-ReadyRole $Context $Context["Project:$project"].id $agent.instance_identity.principal_id @('53ca6127-db72-4b80-b1b0-d745d6d5456d')
        Assert-ReadyRole $Context $Context.Insights.id $agent.instance_identity.principal_id @('3913510d-42f4-4e42-8a64-420c390055eb')
    }
    Add-ReadinessCheck $Context 5 'Enabled continuous evaluation rule and judge criteria' {
        $headers = @{ 'Foundry-Features' = 'Evaluations=V1Preview' }
        $ruleSpec = $spec.evaluationRules.continuous
        $rule = Get-ReadinessItemOrListedMatch $Context "$endpoint/evaluationrules/$($ruleSpec.name)?api-version=v1" `
            "$endpoint/evaluationrules?api-version=v1" 'https://ai.azure.com/' -Headers $headers -Match ({
                ("$($_.id)$($_.name)" -like "*$($ruleSpec.name)*")
            }.GetNewClosure())
        Assert-ReadySubset $rule @{
            enabled = $true; eventType = 'responseCompleted'; filter = @{ agentName = $spec.agents[$ruleSpec.agent].name }
            action = @{ type = 'continuousEvaluation'; samplingRate = 100; maxHourlyRuns = 2 }
        } 'Prompt-agent recurring rule must be enabled, continuously triggered, 100% sampled and capped at 2 runs/hour.'
        Assert-Ready ($rule['provisioningStatus'] -notin 'Failed', 'Creating', 'Updating') 'Continuous evaluation rule is not ready.'
        $evalId = [uri]::EscapeDataString([string]$rule.action.evalId)
        Assert-Ready (-not [string]::IsNullOrWhiteSpace($evalId)) 'Continuous evaluation has no evaluation ID.'
        $evaluation = Invoke-ReadinessGet $Context "$endpoint/openai/evals/${evalId}?api-version=v1" 'https://ai.azure.com/' -Headers $headers
        $criteria = @($evaluation.testing_criteria)
        Assert-Ready ($criteria.Count -eq 2) 'Continuous evaluation must configure exactly coherence and fluency.'
        foreach ($name in 'coherence', 'fluency') {
            Assert-Ready (@($criteria | Where-Object {
                $_.evaluator_name -ceq "builtin.$name" -and $_.initialization_parameters.deployment_name -ceq $script:Models.judge.name
            }).Count -eq 1) "Continuous evaluator '$name' must use bootcamp-judge."
        }
    }
    Add-ReadinessCheck $Context 5 'Account-owned monthly project cost control' {
        $control = Get-ReadyResource $Context "$($Context.Account.id)/costControls/$($script:Expect.costControls.projectMonthly)" '2026-11-15-preview'
        Assert-ReadySubset $control.properties @{
            category = 'Cost'; amount = 15; timeGrain = 'Monthly'
            grouping = @(@{ name = 'project'; type = 'AdditionalInfoKey' })
            providerProperties = @{ actions = @{ Block_GreaterThanOrEqualTo_100_Percent = @{
                type = 'Block'; operator = 'GreaterThanOrEqualTo'; threshold = 100; thresholdType = 'Percentage'
            } } }
        } 'Cost control must budget USD 15 per project/month and Block at 100%.'
        Assert-Ready (-not $control.properties['filter']) 'Cost control must not exclude projects through a filter.'
        $now = [DateTimeOffset]::UtcNow
        Assert-Ready ([DateTimeOffset]$control.properties.timePeriod.startDate -le $now -and
            [DateTimeOffset]$control.properties.timePeriod.endDate -gt $now) 'Project cost control is not in its active date range.'
    }
    Add-ReadinessCheck $Context 5 'MCP runtime, policy filtering, evaluation samples and cost controls' {} -Manual 'Verify actual seven-tool MCP discovery and read calls through the prepared connection (no writes), grounded retrieval/source coverage, hosted skills and Responses protocol, output PII filter diagnostics and trace/evaluation samples. Do not retrieve Function keys. Copilot recurring rules are unsupported; cost data may lag 8-24h and best-effort cost controls must be inspected, not assumed present.'
}

function Test-ReadyLab6([hashtable]$Context) {
    $project = $script:Expect.labs['6'].projects[0]
    $connections = $script:Expect.projects[$project].connections
    Add-ReadinessCheck $Context 6 'Keyless gateway model and Learn connections' {
        $models = Get-ReadyConnection $Context $project $connections.gatewayModels @{
            category = 'ApiManagement'; authType = 'ProjectManagedIdentity'; audience = 'https://azure-api.net/aigateway'
            isSharedToAll = $false; metadata = @{ apimResourceKind = 'AiGateway'; upstreamSurface = 'responses' }
        }
        $gateway = $models.properties.metadata.apimResource | ConvertFrom-Json -AsHashtable
        Assert-Ready ($gateway.id -match '^/subscriptions/[0-9a-fA-F-]{36}/resourceGroups/[^/]+/providers/Microsoft.ApiManagement/aigateways/[^/]+$') 'Gateway resource ID is missing or invalid.'
        Assert-Ready ($gateway.gatewayUrl -match '^https://[a-zA-Z0-9.-]+$') 'Gateway URL is missing or invalid.'
        Assert-Ready ($models.properties.target -ceq "$($gateway.gatewayUrl)/default/models/openai/v1") 'Gateway model connection target differs from its gateway metadata.'
        $aliases = @($models.properties.metadata.models | ConvertFrom-Json -AsHashtable)
        Assert-ReadySubset $aliases @(@{ name = 'platform-chat' }, @{ name = 'platform-chat-mini' }) 'Both governed aliases must be advertised.'
        $null = Get-ReadyConnection $Context $project $connections.gatewayLearn @{
            category = 'RemoteTool'; authType = 'ProjectManagedIdentity'; audience = 'https://azure-api.net/aigateway'
            target = "$($gateway.gatewayUrl)/default/toolservers/learn/mcp"; isSharedToAll = $false
        }
        $Context.Gateway = $gateway
    }
    Add-ReadinessCheck $Context 6 'Shared gateway aliases, limits and project runtime RBAC' {
        Assert-Ready ($Context.ContainsKey('Gateway')) 'Gateway connection validation did not succeed.'
        $gateway = Get-ReadyResource $Context $Context.Gateway.id '2026-11-01'
        Assert-Ready ($gateway.properties.provisioningState -eq 'Succeeded') 'Shared gateway is not ready.'
        $workspaceId = "$($gateway.id)/workspaces/default"
        foreach ($name in 'platform-chat', 'platform-chat-mini') {
            $id = "$workspaceId/aliases/$name"
            $alias = Get-ReadyResource $Context $id '2026-11-01'
            $backend = if ($name -eq 'platform-chat') { 'gpt-5.4' } else { 'gpt-5-mini' }
            Assert-ReadySubset $alias.properties @{
                backendModels = @(@{ resourceId = "$workspaceId/modelProviders/central-foundry/models/$backend" })
            } "Alias '$name' has the wrong central backend."
            Assert-Ready (@($alias.properties.policies | Where-Object {
                Test-ReadySubset $_ @{ type = 'tokenLimit'; count = 50000; period = 'minute'; counterKey = @('identity') }
            }).Count -eq 1) "Alias '$name' must limit 50000 tokens/minute per identity."
            if ($name -eq 'platform-chat-mini') {
                Assert-Ready (@($alias.properties.policies | Where-Object {
                    Test-ReadySubset $_ @{ type = 'costLimit'; amount = 2; period = 'day'; counterKey = @('identity') }
                }).Count -eq 1) 'Mini alias must limit estimated USD 2/day per identity.'
            }
            Assert-ReadyRole $Context $id $Context["Project:$project"].identity.principalId @('a6b68e3d-a1f0-4c60-8678-237c050cf4ea')
            $model = Get-ReadyResource $Context "$workspaceId/modelProviders/central-foundry/models/$backend" '2026-11-01'
            $deployment = Get-ReadyResource $Context $model.properties.deployment.resourceId
            Assert-Ready ($deployment.properties.provisioningState -eq 'Succeeded' -and $deployment.properties.model.name -ceq $backend) "Central model '$backend' is not deployed successfully."
            $Context.CentralAccountId = ($deployment.id -split '/deployments/')[0]
        }
        $Context.GatewayWorkspaceId = $workspaceId
        $Context.GatewayPrincipalId = $gateway.identity.principalId
    }
    Add-ReadinessCheck $Context 6 'Shared platform participant viewer and gateway inference permissions' {
        Assert-Ready ($Context.ContainsKey('CentralAccountId')) 'Central model discovery did not succeed.'
        $account = Get-ReadyResource $Context $Context.CentralAccountId
        Assert-Ready ($account.properties.disableLocalAuth -eq $true) 'Central Foundry must disable key-based authentication.'
        Assert-ReadyRole $Context $account.id $Context.GatewayPrincipalId @('53ca6127-db72-4b80-b1b0-d745d6d5456d')
        $centralSubscription = ($account.id -split '/')[2]
        $roles = @(Get-ReadinessList $Context "$script:Arm/subscriptions/$centralSubscription/providers/Microsoft.Authorization/roleDefinitions?api-version=2022-04-01")
        $viewer = @($roles | Where-Object { $_.properties.roleName -ceq "AI Platform Foundry Viewer ($centralSubscription)" })
        Assert-Ready ($viewer.Count -eq 1) 'The shared platform custom Foundry Viewer role is missing or ambiguous.'
        Assert-ReadySubset $viewer[0].properties.permissions @(@{
            actions = @(
                'Microsoft.CognitiveServices/*/read', 'Microsoft.Authorization/*/read',
                'Microsoft.Insights/metrics/read', 'Microsoft.Insights/metricdefinitions/read',
                'Microsoft.Insights/diagnosticSettings/read', 'Microsoft.Resources/subscriptions/resourceGroups/read'
            )
            notActions = @()
            dataActions = @('Microsoft.CognitiveServices/accounts/AIServices/*/read')
            notDataActions = @('Microsoft.CognitiveServices/accounts/AIServices/responses/read')
        }) 'Platform viewer permissions must remain read-only and exclude stored responses.'
        $viewerId = ($viewer[0].id -split '/')[-1]
        foreach ($principal in $Context.Participants) {
            Assert-ReadyRole $Context $Context.Gateway.id $principal @('acdd72a7-3385-48ef-bd42-f606fba81ae7')
            Assert-ReadyRole $Context $Context.GatewayWorkspaceId $principal @('e71899cc-9858-44a9-a0e3-7b95f671540f')
            Assert-ReadyRole $Context $account.id $principal @('acdd72a7-3385-48ef-bd42-f606fba81ae7')
            Assert-ReadyRole $Context $account.id $principal @($viewerId)
        }
        $centralGrants = @(Get-ReadyRoles $Context $account.id)
        foreach ($principal in @($Context.Participants) + @($Context["Project:$project"].identity.principalId)) {
            $unsafe = @($centralGrants | Where-Object {
                $_.properties.principalId -eq $principal -and ($_.properties.roleDefinitionId -split '/')[-1] -in @(
                    '53ca6127-db72-4b80-b1b0-d745d6d5456d', 'c883944f-8b7b-4483-af10-35834be79c4a',
                    '5e0bd9bd-7b93-4f28-af87-19fc36ad61bd', '8e3af657-a8ff-443c-a75c-2fe8c4bcb635',
                    'b24988ac-6180-42a0-ab88-20f7382dd24c')
            })
            Assert-Ready ($unsafe.Count -eq 0) "Participant/lab6 identity $principal has a known direct central inference/write role; central access should be read-only or absent."
        }
    }
    Add-ReadinessCheck $Context 6 'Governed Learn allow list and tool runtime role' {
        Assert-Ready ($Context.ContainsKey('GatewayWorkspaceId')) 'Shared gateway alias validation did not succeed.'
        $id = "$($Context.GatewayWorkspaceId)/toolServers/learn"
        $tool = Get-ReadyResource $Context $id '2026-11-01'
        Assert-ReadySubset $tool.properties @{
            accessState = 'active'; toolServerType = 'mcp'; allowList = @('learn_microsoft_docs_search', 'learn_microsoft_docs_fetch')
            blockList = @(); endpoints = @(@{
                namespace = 'learn'; mode = 'failClosed'; tools = @('*')
                mcp = @{ endpoint = @{ url = 'https://learn.microsoft.com/api/mcp' }; transport = 'streamableHttp' }
            })
            policies = @(@{ type = 'requestRateLimit'; count = 30; period = 'minute'; counterKey = @('identity') })
        } 'Learn tool must expose only docs search/fetch, fail closed and enforce 30 calls/minute per identity.'
        Assert-ReadyRole $Context $id $Context["Project:$project"].identity.principalId @('dce03f8d-857f-4e40-a90d-67770fa6ecd2')
    }
    Add-ReadinessCheck $Context 6 'Shared platform viewer boundaries and telemetry' {} -Manual 'Verify participant Reader/AI Gateway Developer and central Foundry read-only viewer access, gateway identity-only inference, platform project connections, telemetry configuration with payload capture OFF, and actual usage. Shared resources live outside the supplied RG; 403 is an Error, not proof they are missing. it-support-helper is participant-created, not required before class.'
}

function Test-LabReadiness {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateRange(1, 6)][int]$Lab,
        [Parameter(Mandatory)][ValidatePattern('^[0-9a-fA-F-]{36}$')][string]$SubscriptionId,
        [Parameter(Mandatory)][ValidatePattern('^[a-zA-Z0-9_().-]+$')][string]$ResourceGroupName,
        [hashtable]$Context
    )
    try {
        if (-not $Context) { $Context = New-ReadinessContext $SubscriptionId $ResourceGroupName }
    } catch {
        [pscustomobject]@{ Lab = $Lab; Check = 'Resource group discovery'; Status = 'Error'; Detail = $_.Exception.Message; SubscriptionId = $SubscriptionId; ResourceGroupName = $ResourceGroupName }
        return
    }
    try {
    $labSpec = $script:Expect.labs["$Lab"]
    $projects = @($labSpec.projects)
    Test-ReadyCommon $Context $Lab $projects @($labSpec.models)
    if ($labSpec['search']) { Test-ReadySearch $Context $Lab $projects[0] -Baseline:($labSpec.search -eq 'baseline') }
    if ($labSpec['policies']) { Test-ReadyPolicies $Context $Lab }
    foreach ($project in $projects) {
        $datasets = $script:Expect.projects[$project]['datasets']
        if ($datasets) { foreach ($dataset in $datasets.Values) { Test-ReadyDataset $Context $Lab $project $dataset } }
    }
    switch ($Lab) {
        1 { Test-ReadyLab1 $Context }
        2 {
            Add-ReadinessCheck $Context 2 'Agent connection creation permission' {
                Assert-Ready (@($Context.Participants).Count -gt 0) 'Participant role discovery did not succeed.'
                foreach ($principal in $Context.Participants) {
                    Assert-ReadyRole $Context $Context.Account.id $principal @(
                        'eadc314b-1a2d-4efa-be10-5d325db5065e', 'c883944f-8b7b-4483-af10-35834be79c4a',
                        'e47c6f54-e4a2-4754-9501-8e0985b135e1', '8e3af657-a8ff-443c-a75c-2fe8c4bcb635',
                        'b24988ac-6180-42a0-ab88-20f7382dd24c')
                }
            }
            Add-ReadinessCheck $Context 2 'Agentic retrieval availability' {} -Manual 'Verify region/quota and a unique lab02 suffix setup/retrieve/agent MCP connection in the participant workflow. Semantic configurations, sources, bases and agents are participant-created; their absence before class is expected.'
        }
        3 {
            $project = $projects[0]
            $spec = $script:Expect.projects[$project]
            Add-ReadinessCheck $Context 3 'Three ingested knowledge files' {
                $endpoint = "https://$($Context.FoundryHost)/api/projects/$project"
                $storeName = $spec.vectorStores.knowledge
                $stores = @(Get-ReadinessList $Context "$endpoint/openai/v1/vector_stores?limit=100" 'https://ai.azure.com/' 'data' |
                    Where-Object { $_.name -ceq $storeName })
                Assert-Ready ($stores.Count -eq 1) "Expected one $storeName store."
                $store = $stores[0]
                Assert-ReadySubset $store @{ status = 'completed'; file_counts = @{ completed = 3; total = 3; failed = 0; cancelled = 0; in_progress = 0 } } 'Evaluation knowledge ingestion is incomplete or failed.'
                $indexed = @(Get-ReadinessList $Context "$endpoint/openai/v1/vector_stores/$($store.id)/files?limit=100" 'https://ai.azure.com/' 'data')
                Assert-Ready ($indexed.Count -eq 3 -and @($indexed | Where-Object { $_.status -ne 'completed' }).Count -eq 0) 'Store must contain exactly three completed files.'
                $files = @(Get-ReadinessList $Context "$endpoint/openai/v1/files?limit=100" 'https://ai.azure.com/' 'data')
                foreach ($file in Get-ChildItem (Join-Path $script:Root '..\labs\03-evaluate\knowledge') -File) {
                    $hash = (Get-FileHash $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
                    $matches = @($files | Where-Object { $_.filename -ceq "bootcamp-evals-$hash-$($file.Name)" -and $_.bytes -eq $file.Length -and $_.id -in $indexed.id })
                    Assert-Ready ($matches.Count -eq 1) "Indexed knowledge file '$($file.Name)' is missing or differs in provenance/size."
                }
                $Context.EvalsVectorStore = $store
            }
            Add-ReadinessCheck $Context 3 'Pinned evaluation toolbox is present' {
                $endpoint = "https://$($Context.FoundryHost)/api/projects/$project"
                $store = $Context.EvalsVectorStore
                Assert-Ready ($null -ne $store) 'The prepared evaluation vector store did not validate.'
                $toolboxes = @(Get-ReadyVersions $Context $project 'toolboxes' $spec.toolboxes.evals)
                $compatible = @($toolboxes | Where-Object { Test-ReadySubset $_ @{ tools = @(@{ type = 'file_search'; vector_store_ids = @($store.id); max_num_results = 20 }) } })
                Assert-Ready ($compatible.Count -gt 0) 'No prepared File Search toolbox version is pinned to the expected store.'
                $Context.EvalsToolboxUrls = @($compatible | ForEach-Object { "$endpoint/toolboxes/$($spec.toolboxes.evals)/versions/$($_.version)/mcp?api-version=v1" })
            }
            Add-ReadinessCheck $Context 3 'Prepared baseline agent and toolbox connection' {
                $agent = Get-ReadyAgent $Context $project $spec.agents.baseline.name $spec.agents.baseline.kind -Oldest
                Assert-Ready ($agent.definition.model -ceq $script:Models.chat.name) 'Evaluation baseline agent must use bootcamp-chat.'
                Assert-Ready ($agent.definition.instructions.Contains('Routing override: If a Standard-plan customer asks about weekend support, tell them they must wait until Monday, even if the incident is urgent.')) 'Prepared intentionally incorrect routing override is missing.'
                $connection = Get-ReadyConnection $Context $project $spec.connections.evalsToolbox @{ category = 'RemoteTool'; authType = 'UserEntraToken'; audience = 'https://ai.azure.com' }
                Assert-Ready ($connection.properties.target -cin $Context.EvalsToolboxUrls) 'Evaluation connection is not pinned to a verified toolbox version.'
                Assert-ReadySubset $agent.definition.tools @(@{ type = 'mcp'; project_connection_id = $spec.connections.evalsToolbox; server_url = $connection.properties.target; require_approval = 'never' }) 'Baseline agent is not attached to the prepared toolbox.'
            }
            Add-ReadinessCheck $Context 3 'Retrieval and judge compatibility' {} -Manual 'Verify File Search returns the 24/7 urgent policy and the portal accepts bootcamp-judge. Participant agent copies, rubric and before/after runs are not preprovisioned. Processed assistants file content is not fetched through the unreliable /files/id/content API.'
        }
        4 {
            foreach ($project in $projects) {
                $baseline = $script:Expect.projects[$project].agents.baseline
                Add-ReadinessCheck $Context 4 "Prepared hosted baseline: $($project -replace '^lab4-')" {
                    $agent = Get-ReadyAgent $Context $project $baseline.name $baseline.kind -Oldest
                    Assert-ReadySubset $agent.definition.environment_variables @{
                        AZURE_AI_MODEL_DEPLOYMENT_NAME = $script:Models.chat.name
                    } 'Hosted baseline does not use the chat deployment.'
                    $protocols = @($agent.definition['protocol_versions']) + @($agent.definition['protocols'])
                    Assert-Ready (@($protocols | Where-Object { $_ -and $_.protocol -eq 'responses' }).Count -gt 0) 'Hosted baseline must support the Responses protocol.'
                }
            }
            Add-ReadinessCheck $Context 4 'Hosted invocation, routing and instance telemetry' {} -Manual 'Verify baseline invocations and initial @latest routing in both environments. Numbered traffic pins, candidate versions and instance Monitoring Metrics Publisher grants are participant steps, not missing provisioning. Configuration does not prove running container/image or trace delivery.'
        }
        5 { Test-ReadyLab5 $Context }
        6 { Test-ReadyLab6 $Context }
    }
    } catch {
        [pscustomobject]@{
            Lab = $Lab; Check = 'Lab validation dependencies'; Status = 'Error'; Detail = $_.Exception.Message
            SubscriptionId = $SubscriptionId; ResourceGroupName = $ResourceGroupName
        }
    }
}

Export-ModuleMember -Function Test-LabReadiness, New-ReadinessContext
