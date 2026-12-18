# Bootcamp doctor, all labs: READ-ONLY check of every Foundry bootcamp lab against what deploy-lab.ps1 provisions. GET calls only,
# one parallel worker per lab (~14 minutes for 376 labs at -Throttle 80). Control plane (resources, every RG deployment, models,
# projects, connections, policies, RAI, cost control, containers, apps), Search (indexes, knowledge base, baseline doc count,
# indexers) and Foundry (agents, datasets, toolboxes, eval rule). Then it lists items most labs have (>= 90%) but some lack.
param([int]$Throttle = 80, [string]$Out = (Join-Path ([IO.Path]::GetTempPath()) "bootcamp-doctor-labs-$([DateTime]::UtcNow.ToString('yyyyMMddHHmmss')).json"), [string[]]$Only)
# `pwsh -File x.ps1 -ResourceGroup a,b` passes one string 'a,b'; split it so lists work from -File and -Command alike.
foreach ($listParam in 'ResourceGroup', 'Only', 'Lab', 'LabSubscriptionId', 'SubscriptionId') { if ($PSBoundParameters.ContainsKey($listParam)) { Set-Variable $listParam @($PSBoundParameters[$listParam] -split ',' | ForEach-Object Trim | Where-Object { $_ }) } }
$ErrorActionPreference = 'Stop'

# What a healthy lab has comes from the provisioning-owned manifest shared with labautomation/validation/Readiness.psm1.
$labAutomation = Join-Path $PSScriptRoot '..\..\..\..\labautomation'
$exp = Get-Content (Join-Path $labAutomation 'validation\lab-expectations.json') -Raw | ConvertFrom-Json -AsHashtable
$exp.models = (Get-Content (Join-Path $labAutomation $exp.modelConfig) -Raw | ConvertFrom-Json -AsHashtable).modelDeployments

$q = "resources | where type =~ '$($exp.resources.foundry.type)' and name startswith '$($exp.resources.foundry.prefix)' and resourceGroup startswith 'rg-labuser-' | project subscriptionId, resourceGroup, account = name"
Import-Module (Join-Path $PSScriptRoot 'DoctorCommon.psm1') -Force
$doctor = Get-DoctorShare
$labs = @(Invoke-DoctorResourceGraph $q)
if ($Only) { $Only = @($Only -split ','); $labs = @($labs | Where-Object resourceGroup -in $Only) }
Write-Host "Labs: $($labs.Count)"

$sw = [Diagnostics.Stopwatch]::StartNew()
$byRg = @{}; $todo = $labs
for ($pass = 1; $pass -le 2 -and $todo; $pass++) {
# DoctorCommon shares one token cache across the runspaces, refreshes a token with less than 10 minutes left and
# retries a 401 once with a fresh token. Pass 2 is a safety net that rechecks labs that still saw a 401.
foreach ($audience in 'arm', 'search', 'foundry') { $null = Get-DoctorToken $audience -Force:($pass -gt 1) }
$swept = $todo | ForEach-Object -ThrottleLimit $Throttle -Parallel {
    $lab = $_; $ds = $using:doctor; Import-Module $ds.ModulePath; Use-DoctorShare $ds
    function Get([string]$Uri, [string]$Resource, [hashtable]$Extra = @{}) {
        $r = Invoke-DoctorRest -Uri $Uri -Resource $Resource -Headers $Extra -MaxAttempts 5 -TimeoutSec 60
        return [pscustomobject]@{ S = $r.Status; J = $r.Json }
    }
    function Arm([string]$Path) { Get "https://management.azure.com$Path" 'arm' }
    function Vals($r) { if ($r.S -eq 200 -and $r.J -and $r.J.PSObject.Properties['value']) { @($r.J.value) } else { @() } }
    $exp = $using:exp
    $issues = [Collections.Generic.List[string]]::new(); $unv = [Collections.Generic.List[string]]::new()
    $sets = [ordered]@{}
    $rg = "/subscriptions/$($lab.subscriptionId)/resourceGroups/$($lab.resourceGroup)"
    $acc = "$rg/providers/Microsoft.CognitiveServices/accounts/$($lab.account)"
    $sfx = $lab.account.Substring($exp.resources.foundry.prefix.Length)
    function Named([string]$Resource) { "$($exp.resources[$Resource].prefix)$sfx" }

    # Control plane ---------------------------------------------------------------------------------------
    $res = Vals (Arm "$rg/resources?`$expand=provisioningState&api-version=2021-04-01")
    $sets.resources = @($res | ForEach-Object { "$($_.type)|$($_.name -replace [regex]::Escape($sfx), '<sfx>')" })
    foreach ($r in $res | Where-Object { $_.provisioningState -and $_.provisioningState -ne 'Succeeded' }) { $issues.Add("resource $($r.type) $($r.name) $($r.provisioningState)") }
    foreach ($k in $exp.resources.Keys) {
        $t = $exp.resources[$k].type; $n = Named $k
        if (-not ($res | Where-Object { $_.type -eq $t -and $_.name -like "$n*" })) { $issues.Add("missing resource $t") }
    }
    # A replacement Search service may carry a suffix (deploy-lab.ps1 reuses the one in the group).
    $srchName = @($res | Where-Object { $_.type -eq $exp.resources.search.type } | ForEach-Object name)[0]
    if (-not $srchName) { $srchName = Named 'search' }

    $deps = Vals (Arm "$rg/providers/Microsoft.Resources/deployments?api-version=2021-04-01")
    $sets.rgDeployments = @($deps | ForEach-Object { $_.name -replace '\d{6,}', '<n>' })
    foreach ($d in $deps | Where-Object { $_.properties.provisioningState -ne 'Succeeded' }) {
        $msg = "$($d.properties.error.code)"; if ($d.properties.error.details) { $msg += ':' + (@($d.properties.error.details | ForEach-Object code) -join ',') }
        $issues.Add("rg deployment $($d.name) $($d.properties.provisioningState) $msg")
    }

    $a = Arm "$acc`?api-version=2025-06-01"
    if ($a.J.properties.provisioningState -ne 'Succeeded') { $issues.Add("account state $($a.J.properties.provisioningState)") }
    $mds = Vals (Arm "$acc/deployments?api-version=2025-06-01")
    $sets.modelDeployments = @($mds | ForEach-Object { "$($_.name)|$($_.properties.model.name)|$($_.sku.capacity)" })
    $want = @($exp.labs.Values | ForEach-Object { $_.models }) | Sort-Object -Unique | ForEach-Object { $exp.models[$_] }
    foreach ($m in $want) {
        $n = $m.name; $x = $mds | Where-Object name -eq $n
        if (-not $x) { $issues.Add("missing model deployment $n") } elseif ($x.properties.provisioningState -ne 'Succeeded' -or $x.properties.model.name -ne $m.model) { $issues.Add("model deployment $n $($x.properties.model.name) $($x.properties.provisioningState)") }
    }
    $projects = Vals (Arm "$acc/projects?api-version=2025-06-01")
    $pn = @($projects | ForEach-Object { $_.name.Split('/')[-1] })
    foreach ($p in $exp.projects.Keys) { if ($p -notin $pn) { $issues.Add("missing project $p") } }
    foreach ($p in $projects | Where-Object { $_.properties.provisioningState -ne 'Succeeded' }) { $issues.Add("project $($p.name) $($p.properties.provisioningState)") }
    $conn = @()
    foreach ($p in $pn) {
        $cs = @(Vals (Arm "$acc/projects/$p/connections?api-version=2025-06-01") | ForEach-Object name)
        $conn += $cs | ForEach-Object { "$p/$_" }
        $wantConn = if ($exp.projects[$p]) { @($exp.projects[$p].connections.Values) } else { @() }
        foreach ($c in $wantConn) { if ($c -and $c -notin $cs) { $issues.Add("missing connection $p/$c") } }
    }
    $sets.connections = $conn
    $rai = @(Vals (Arm "$acc/raiPolicies?api-version=2025-06-01") | ForEach-Object name)
    foreach ($n in $exp.raiPolicies.Values) { if ($n -notin $rai) { $issues.Add("missing RAI policy $n") } }
    $cc = @(Vals (Arm "$acc/costControls?api-version=2026-11-15-preview") | ForEach-Object name)
    foreach ($n in $exp.costControls.Values) { if ($n -notin $cc) { $issues.Add("missing cost control $n") } }
    $pol = @(Vals (Arm "$rg/providers/Microsoft.Authorization/policyAssignments?api-version=2022-06-01") | ForEach-Object name)
    foreach ($n in $exp.policyAssignments.Values) { if ($n -notin $pol) { $issues.Add("missing policy $n") } }
    $cont = @(Vals (Arm "$rg/providers/Microsoft.Storage/storageAccounts/$(Named 'storage')/blobServices/default/containers?api-version=2023-05-01") | ForEach-Object name)
    $sets.containers = @($cont | ForEach-Object { $_ -replace '^foundry-bo-.*', 'foundry-bo-*' } | Sort-Object -Unique)
    foreach ($c in $exp.storageContainers) { if ($c -notin $cont) { $issues.Add("missing container $c") } }
    $fa = Arm "$rg/providers/Microsoft.Web/sites/$(Named 'supportCalls')`?api-version=2024-11-01"
    if ($fa.J.properties.state -ne 'Running') { $issues.Add("function app state $($fa.J.properties.state)") }
    $ca = Arm "$rg/providers/Microsoft.App/containerApps/$(Named 'mcpApp')`?api-version=2024-03-01"
    if ($ca.J.properties.ingress -or $ca.J.properties.configuration.ingress.fqdn) {
        # The MCP container app scales to zero; a cold start can take most of a minute.
        try { $hz = Invoke-WebRequest -Uri "https://$($ca.J.properties.configuration.ingress.fqdn)/healthz" -TimeoutSec 90 -SkipHttpErrorCheck; if ($hz.StatusCode -ne 200) { $issues.Add("mcp-time healthz $($hz.StatusCode)") } } catch { $issues.Add('mcp-time healthz unreachable') }
    }

    # Data plane: Search ----------------------------------------------------------------------------------
    $se = "https://$srchName.search.windows.net"
    $ix = Get "$se/indexes?api-version=2026-10-01&`$select=name" 'search'
    if ($ix.S -eq 200) { $sets.indexes = @($ix.J.value.name) } elseif ($ix.S -in 401, 403) { $unv.Add("search indexes $($ix.S)") } else { $issues.Add("search indexes HTTP $($ix.S)") }
    $kb = Get "$se/knowledgebases?api-version=2026-11-01-preview" 'search'
    if ($kb.S -eq 200) {
        $sets.knowledgeBases = @($kb.J.value.name)
        if (-not $kb.J.value) { $issues.Add('no knowledge base') } else { foreach ($n in $exp.search.knowledgeBases.Values) { if ($n -notin $sets.knowledgeBases) { $issues.Add("missing knowledge base $n") } } }
    } else { $issues.Add("knowledgebases HTTP $($kb.S)") }
    $base = $exp.search.baseline
    $st = Get "$se/indexes('$($base.index)')/search.stats?api-version=2026-10-01" 'search'
    if ($st.S -eq 200) { if ([int]$st.J.documentCount -lt $base.documents) { $issues.Add("baseline index only $($st.J.documentCount) docs") } } else { $issues.Add("baseline stats HTTP $($st.S)") }
    $ixr = Get "$se/indexers?api-version=2026-10-01" 'search'
    foreach ($n in @($ixr.J.value.name)) {
        $s = Get "$se/indexers('$n')/search.status?api-version=2026-10-01" 'search'
        if ($s.S -eq 200 -and $s.J.lastResult.status -notin 'success', 'inProgress') { $issues.Add("indexer $n last $($s.J.lastResult.status)") }
    }

    # Data plane: Foundry (needs a data-plane role such as Foundry User) --------------------------------
    $pe = "https://$($a.J.properties.customSubDomainName).services.ai.azure.com/api/projects"; $agents = @(); $toolboxes = @()
    $probe = Get "$pe/$(@($exp.projects.Keys)[0])/agents?api-version=v1&limit=1" 'foundry' @{ 'Foundry-Features' = 'MicrosoftCopilot=V1Preview' }
    $expected = [ordered]@{}
    if ($probe.S -in 401, 403) { $unv.Add("Foundry data plane $($probe.S): $(if ($probe.S -eq 403) { 'grant yourself Foundry User to check agents' } else { 'token rejected' })") } else {
        foreach ($p in $exp.projects.Keys) { if ($exp.projects[$p]['agents']) { $expected[$p] = @($exp.projects[$p].agents.Values | ForEach-Object name) } } }
    foreach ($p in $expected.Keys) {
        $r = Get "$pe/$p/agents?api-version=v1&limit=100" 'foundry' @{ 'Foundry-Features' = 'MicrosoftCopilot=V1Preview' }
        if ($r.S -ne 200) { $issues.Add("agents $p HTTP $($r.S)"); continue }
        foreach ($x in @($r.J.data)) { $agents += "$p/$($x.name)"; if ($x.versions.latest.status -and $x.versions.latest.status -ne 'active') { $issues.Add("agent $p/$($x.name) $($x.versions.latest.status)") } }
        foreach ($e in $expected[$p]) { if ("$p/$e" -notin $agents) { $issues.Add("missing agent $p/$e") } }
    }
    if ('lab1' -in $expected.Keys) {
        foreach ($route in @(
            'openai/v1/files?limit=1',
            'openai/v1/vector_stores?limit=1',
            'toolboxes?api-version=v1&limit=1'
        )) {
            $headers = if ($route -like 'toolboxes*') { @{ 'Foundry-Features' = 'MicrosoftCopilot=V1Preview' } } else { @{} }
            $r = Get "$pe/lab1/$route" 'foundry' $headers
            if ($r.S -in 401, 403) { $unv.Add("File Search API lab1/$route HTTP $($r.S)") }
            elseif ($r.S -ne 200) { $issues.Add("File Search API lab1/$route HTTP $($r.S)") }
        }
    }
    foreach ($p in $exp.projects.Keys | Where-Object { $expected.Count }) {
        $spec = $exp.projects[$p]
        foreach ($d in @($spec['datasets'].Values | Where-Object { $_ })) {
            $r = Get "$pe/$p/datasets/$($d.name)/versions/$($d.version)?api-version=v1" 'foundry'; if ($r.S -ne 200) { $issues.Add("dataset $p/$($d.name) HTTP $($r.S)") }
        }
        foreach ($t in @($spec['toolboxes'].Values | Where-Object { $_ })) {
            $r = Get "$pe/$p/toolboxes/$t/versions?api-version=v1&limit=100" 'foundry' @{ 'Foundry-Features' = 'MicrosoftCopilot=V1Preview' }
            if ($r.S -ne 200) { $issues.Add("toolbox $p/$t HTTP $($r.S)"); continue }
            $versions = @($r.J.data)
            if (-not $versions.Count) { $issues.Add("missing toolbox $p/$t"); continue }
            $toolboxes += "$p/$t"
            if ($p -eq 'lab3' -and $spec['vectorStores']) {
                $stores = Get "$pe/$p/openai/v1/vector_stores?limit=100" 'foundry'
                $store = @($stores.J.data | Where-Object name -ceq $spec.vectorStores.knowledge) | Select-Object -First 1
                if ($stores.S -ne 200 -or -not $store -or $store.status -ne 'completed') {
                    $issues.Add("vector store $p/$($spec.vectorStores.knowledge) missing or incomplete")
                    continue
                }
                $compatible = @($versions | Where-Object {
                    @($_.tools | Where-Object {
                        $_.type -eq 'file_search' -and $_.vector_store_ids -contains $store.id -and
                        $_.max_num_results -eq 20
                    }).Count -gt 0
                })
                if (-not $compatible.Count) { $issues.Add("toolbox $p/$t not pinned to completed vector store") }
            }
        }
        $rules = @($spec['evaluationRules'].Values | Where-Object { $_ })
        if (-not $rules) { continue }
        $r = Get "$pe/$p/evaluationrules?api-version=v1" 'foundry' @{ 'Foundry-Features' = 'Evaluations=V1Preview' }
        if ($r.S -ne 200) { $issues.Add("evaluationrules HTTP $($r.S)"); continue }
        foreach ($n in $rules.name) {
            $rule = @(@($r.J.value) + @($r.J.data) | Where-Object { $_ -and ("$($_.id)$($_.name)" -like "*$n*") })
            if (-not $rule) { $issues.Add("missing eval rule $n") } elseif ($rule[0].enabled -eq $false) { $issues.Add('eval rule disabled') }
        }
    }
    $sets.agents = $agents
    $sets.toolboxes = $toolboxes

    [pscustomobject]@{ Rg = $lab.resourceGroup; Sub = $lab.subscriptionId; Issues = @($issues); Unverified = @($unv | Sort-Object -Unique); Sets = $sets }
}
foreach ($r in @($swept)) { $byRg["$($r.Sub)/$($r.Rg)"] = $r }
$retry = @(@($swept) | Where-Object { "$($_.Issues) $($_.Unverified)" -match '\b401\b' } | ForEach-Object { "$($_.Sub)/$($_.Rg)" })
$todo = @($labs | Where-Object { "$($_.subscriptionId)/$($_.resourceGroup)" -in $retry })
if ($pass -eq 1 -and $todo) { Write-Host "Rechecking $($todo.Count) labs that got HTTP 401, with fresh tokens" }
}
$results = @($labs | ForEach-Object { $byRg["$($_.subscriptionId)/$($_.resourceGroup)"] })
Write-Host "Swept $(@($results).Count) labs in $([int]$sw.Elapsed.TotalSeconds)s"
$results | ConvertTo-Json -Depth 8 | Set-Content $Out

# Summary: explicit issues by frequency, then deviations from the majority (present in >= 90% of labs).
$n = @($results).Count
Write-Host "`n== Explicit issues (labs affected) =="
$results | ForEach-Object { $r = $_; $_.Issues | ForEach-Object { [pscustomobject]@{ I = ($_ -replace 'rg-labuser-\d+', 'rg-*'); Rg = $r.Rg } } } |
    Group-Object I | Sort-Object Count -Descending | ForEach-Object { '{0,4}  {1}  [{2}]' -f $_.Count, $_.Name, ((@($_.Group.Rg | Select-Object -First 6)) -join ' ') }
Write-Host "`n== Unverified =="
$results | ForEach-Object { $_.Unverified } | Group-Object | ForEach-Object { '{0,4}  {1}' -f $_.Count, $_.Name }
Write-Host "`n== Missing vs majority (item in >=90% of labs, absent here) =="
foreach ($k in 'resources', 'rgDeployments', 'modelDeployments', 'connections', 'containers', 'indexes', 'knowledgeBases', 'agents', 'toolboxes') {
    $freq = $results | ForEach-Object { @($_.Sets[$k]) | Sort-Object -Unique } | Group-Object | Where-Object { $_.Count -ge 0.9 * $n }
    foreach ($f in $freq) {
        $miss = @($results | Where-Object { $f.Name -notin @($_.Sets[$k]) } | ForEach-Object Rg)
        if ($miss.Count) { '{0,4}  {1}: {2}  [{3}]' -f $miss.Count, $k, $f.Name, (($miss | Select-Object -First 6) -join ' ') }
    }
}

