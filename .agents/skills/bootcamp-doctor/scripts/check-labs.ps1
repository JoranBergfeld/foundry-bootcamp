# Bootcamp doctor, all labs: READ-ONLY check of every Foundry bootcamp lab against what deploy-lab.ps1 provisions. GET calls only,
# one parallel worker per lab (~14 minutes for 376 labs at -Throttle 80). Control plane (resources, every RG deployment, models,
# projects, connections, policies, RAI, cost control, containers, apps), Search (indexes, knowledge base, baseline doc count,
# indexers) and Foundry (agents, datasets, toolboxes, eval rule). Then it lists items most labs have (>= 90%) but some lack.
param([int]$Throttle = 80, [string]$Out = (Join-Path ([IO.Path]::GetTempPath()) "bootcamp-doctor-labs-$([DateTime]::UtcNow.ToString('yyyyMMddHHmmss')).json"), [string[]]$Only)
$ErrorActionPreference = 'Stop'

$q = "resources | where type =~ 'microsoft.cognitiveservices/accounts' and name startswith 'foundry-bootcamp-' and resourceGroup startswith 'rg-labuser-' | project subscriptionId, resourceGroup, account = name"
$labs = @((az graph query -q $q --first 1000 -o json | ConvertFrom-Json).data)
if ($Only) { $Only = @($Only -split ','); $labs = @($labs | Where-Object resourceGroup -in $Only) }
Write-Host "Labs: $($labs.Count)"

$sw = [Diagnostics.Stopwatch]::StartNew()
# az hands out cached tokens that may expire mid-sweep (a full sweep takes ~14 minutes), which shows up as HTTP 401.
# Pass 2 rechecks only the labs that saw a 401, with freshly fetched tokens.
$byRg = @{}; $todo = $labs
for ($pass = 1; $pass -le 2 -and $todo; $pass++) {
$tok = @{
    arm = (az account get-access-token --resource https://management.azure.com/ -o json | ConvertFrom-Json).accessToken
    search = (az account get-access-token --resource https://search.azure.com -o json | ConvertFrom-Json).accessToken
    ai = (az account get-access-token --resource https://ai.azure.com -o json | ConvertFrom-Json).accessToken
}
$swept = $todo | ForEach-Object -ThrottleLimit $Throttle -Parallel {
    $lab = $_; $tok = $using:tok
    function Get([string]$Uri, [string]$Token, [hashtable]$Extra = @{}) {
        $h = @{ Authorization = "Bearer $Token" } + $Extra
        for ($i = 1; ; $i++) {
            try { $r = Invoke-WebRequest -Uri $Uri -Headers $h -SkipHttpErrorCheck -TimeoutSec 60; $s = [int]$r.StatusCode; $c = "$($r.Content)" } catch { $s = 0; $c = $_.Exception.Message }
            if (($s -in 0, 429 -or $s -ge 500) -and $i -lt 5) { Start-Sleep -Seconds (3 * $i); continue }
            $j = $null; if ($c.TrimStart().StartsWith('{')) { try { $j = $c | ConvertFrom-Json -Depth 30 } catch {} }
            return [pscustomobject]@{ S = $s; J = $j }
        }
    }
    function Arm([string]$Path) { Get "https://management.azure.com$Path" $tok.arm }
    function Vals($r) { if ($r.S -eq 200 -and $r.J -and $r.J.PSObject.Properties['value']) { @($r.J.value) } else { @() } }
    $issues = [Collections.Generic.List[string]]::new(); $unv = [Collections.Generic.List[string]]::new()
    $sets = [ordered]@{}
    $rg = "/subscriptions/$($lab.subscriptionId)/resourceGroups/$($lab.resourceGroup)"
    $acc = "$rg/providers/Microsoft.CognitiveServices/accounts/$($lab.account)"
    $sfx = $lab.account.Substring('foundry-bootcamp-'.Length)

    # Control plane ---------------------------------------------------------------------------------------
    $res = Vals (Arm "$rg/resources?`$expand=provisioningState&api-version=2021-04-01")
    $sets.resources = @($res | ForEach-Object { "$($_.type)|$($_.name -replace [regex]::Escape($sfx), '<sfx>')" })
    foreach ($r in $res | Where-Object { $_.provisioningState -and $_.provisioningState -ne 'Succeeded' }) { $issues.Add("resource $($r.type) $($r.name) $($r.provisioningState)") }
    $expect = @{ 'Microsoft.App/containerApps' = "mcp-time-$sfx"; 'Microsoft.App/managedEnvironments' = "mcp-env-$sfx"; 'Microsoft.Insights/components' = "appi-$sfx"
        'Microsoft.OperationalInsights/workspaces' = "log-$sfx"; 'Microsoft.Search/searchServices' = "srch-$sfx"; 'Microsoft.Storage/storageAccounts' = "st$sfx"
        'Microsoft.Web/sites' = "lab5-support-calls-$sfx"; 'Microsoft.Web/serverFarms' = "plan-lab5-support-calls-$sfx" }
    foreach ($t in $expect.Keys) { if (-not ($res | Where-Object { $_.type -eq $t -and $_.name -like "$($expect[$t])*" })) { $issues.Add("missing resource $t") } }
    # A replacement Search service may carry a suffix (deploy-lab.ps1 reuses the one in the group).
    $srchName = @($res | Where-Object { $_.type -eq 'Microsoft.Search/searchServices' } | ForEach-Object name)[0]
    if (-not $srchName) { $srchName = "srch-$sfx" }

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
    $want = @{ 'bootcamp-chat' = 'gpt-5.4-mini'; 'bootcamp-judge' = 'gpt-5.4-nano'; 'bootcamp-embedding' = 'text-embedding-3-small'; 'bootcamp-chat-test' = 'gpt-6.1-terra' }
    foreach ($n in $want.Keys) {
        $x = $mds | Where-Object name -eq $n
        if (-not $x) { $issues.Add("missing model deployment $n") } elseif ($x.properties.provisioningState -ne 'Succeeded' -or $x.properties.model.name -ne $want[$n]) { $issues.Add("model deployment $n $($x.properties.model.name) $($x.properties.provisioningState)") }
    }
    $projects = Vals (Arm "$acc/projects?api-version=2025-06-01")
    $pn = @($projects | ForEach-Object { $_.name.Split('/')[-1] })
    foreach ($p in 'lab1', 'lab2', 'lab3', 'lab4-dev', 'lab4-prod', 'lab5', 'lab6') { if ($p -notin $pn) { $issues.Add("missing project $p") } }
    foreach ($p in $projects | Where-Object { $_.properties.provisioningState -ne 'Succeeded' }) { $issues.Add("project $($p.name) $($p.properties.provisioningState)") }
    $wantConn = @{ lab1 = 'lab1-tracing', 'lab1-search', 'bootcamp-date-time'; lab2 = 'lab2-tracing', 'lab2-search'; lab3 = 'lab3-tracing', 'bootcamp-evals-storage', 'bootcamp-evals-toolbox'
        'lab4-dev' = , 'lab4-dev-telemetry'; 'lab4-prod' = , 'lab4-prod-telemetry'; lab5 = 'lab5-telemetry', 'lab5-support-calls', 'lab5-support-knowledge', 'lab5-evals-storage'
        lab6 = 'lab6-tracing', 'ai-platform-models', 'ai-platform-learn' }
    $conn = @()
    foreach ($p in $pn) {
        $cs = @(Vals (Arm "$acc/projects/$p/connections?api-version=2025-06-01") | ForEach-Object name)
        $conn += $cs | ForEach-Object { "$p/$_" }
        foreach ($c in $wantConn[$p]) { if ($c -and $c -notin $cs) { $issues.Add("missing connection $p/$c") } }
    }
    $sets.connections = $conn
    $rai = @(Vals (Arm "$acc/raiPolicies?api-version=2025-06-01") | ForEach-Object name)
    if ('customer-support-guardrail' -notin $rai) { $issues.Add('missing RAI policy customer-support-guardrail') }
    $cc = @(Vals (Arm "$acc/costControls?api-version=2026-11-15-preview") | ForEach-Object name)
    if ('bootcamp-project-monthly-15usd' -notin $cc) { $issues.Add('missing cost control bootcamp-project-monthly-15usd') }
    $pol = @(Vals (Arm "$rg/providers/Microsoft.Authorization/policyAssignments?api-version=2022-06-01") | ForEach-Object name)
    foreach ($n in 'foundry-model-eligibility', 'foundry-approved-models') { if ($n -notin $pol) { $issues.Add("missing policy $n") } }
    $cont = @(Vals (Arm "$rg/providers/Microsoft.Storage/storageAccounts/st$sfx/blobServices/default/containers?api-version=2023-05-01") | ForEach-Object name)
    $sets.containers = @($cont | ForEach-Object { $_ -replace '^foundry-bo-.*', 'foundry-bo-*' } | Sort-Object -Unique)
    foreach ($c in 'shared-baseline', 'shared-articles', 'lab3-evaluation', 'lab5-evaluations') { if ($c -notin $cont) { $issues.Add("missing container $c") } }
    $fa = Arm "$rg/providers/Microsoft.Web/sites/lab5-support-calls-$sfx`?api-version=2024-11-01"
    if ($fa.J.properties.state -ne 'Running') { $issues.Add("function app state $($fa.J.properties.state)") }
    $ca = Arm "$rg/providers/Microsoft.App/containerApps/mcp-time-$sfx`?api-version=2024-03-01"
    if ($ca.J.properties.ingress -or $ca.J.properties.configuration.ingress.fqdn) {
        # The MCP container app scales to zero; a cold start can take most of a minute.
        try { $hz = Invoke-WebRequest -Uri "https://$($ca.J.properties.configuration.ingress.fqdn)/healthz" -TimeoutSec 90 -SkipHttpErrorCheck; if ($hz.StatusCode -ne 200) { $issues.Add("mcp-time healthz $($hz.StatusCode)") } } catch { $issues.Add('mcp-time healthz unreachable') }
    }

    # Data plane: Search ----------------------------------------------------------------------------------
    $se = "https://$srchName.search.windows.net"
    $ix = Get "$se/indexes?api-version=2026-10-01&`$select=name" $tok.search
    if ($ix.S -eq 200) { $sets.indexes = @($ix.J.value.name) } elseif ($ix.S -in 401, 403) { $unv.Add("search indexes $($ix.S)") } else { $issues.Add("search indexes HTTP $($ix.S)") }
    $kb = Get "$se/knowledgebases?api-version=2026-11-01-preview" $tok.search
    if ($kb.S -eq 200) { $sets.knowledgeBases = @($kb.J.value.name); if (-not $kb.J.value) { $issues.Add('no knowledge base') } } else { $issues.Add("knowledgebases HTTP $($kb.S)") }
    $st = Get "$se/indexes('bootcamp-baseline-v1')/search.stats?api-version=2026-10-01" $tok.search
    if ($st.S -eq 200) { if ([int]$st.J.documentCount -lt 100000) { $issues.Add("baseline index only $($st.J.documentCount) docs") } } else { $issues.Add("baseline stats HTTP $($st.S)") }
    $ixr = Get "$se/indexers?api-version=2026-10-01" $tok.search
    foreach ($n in @($ixr.J.value.name)) {
        $s = Get "$se/indexers('$n')/search.status?api-version=2026-10-01" $tok.search
        if ($s.S -eq 200 -and $s.J.lastResult.status -notin 'success', 'inProgress') { $issues.Add("indexer $n last $($s.J.lastResult.status)") }
    }

    # Data plane: Foundry (needs a data-plane role such as Foundry User) --------------------------------
    $pe = "https://$($a.J.properties.customSubDomainName).services.ai.azure.com/api/projects"; $agents = @()
    $probe = Get "$pe/lab1/agents?api-version=v1&limit=1" $tok.ai @{ 'Foundry-Features' = 'MicrosoftCopilot=V1Preview' }
    $expected = if ($probe.S -in 401, 403) { $unv.Add("Foundry data plane $($probe.S): $(if ($probe.S -eq 403) { 'grant yourself Foundry User to check agents' } else { 'token rejected' })"); @{} } else {
        @{ lab3 = , 'bootcamp-support-agent'; 'lab4-dev' = , 'support-agent-dev'; 'lab4-prod' = , 'support-agent-prod'; lab5 = 'lab5-support-agent', 'lab5-support-agent-copilot', 'lab5-support-agent-hosted' } }
    foreach ($p in $expected.Keys) {
        $r = Get "$pe/$p/agents?api-version=v1&limit=100" $tok.ai @{ 'Foundry-Features' = 'MicrosoftCopilot=V1Preview' }
        if ($r.S -ne 200) { $issues.Add("agents $p HTTP $($r.S)"); continue }
        foreach ($x in @($r.J.data)) { $agents += "$p/$($x.name)"; if ($x.versions.latest.status -and $x.versions.latest.status -ne 'active') { $issues.Add("agent $p/$($x.name) $($x.versions.latest.status)") } }
        foreach ($e in $expected[$p]) { if ("$p/$e" -notin $agents) { $issues.Add("missing agent $p/$e") } }
    }
    foreach ($d in @(@('lab3', 'lab03-support-golden-jsonl-v2'), @('lab5', 'lab5-support-golden-v2')) | Where-Object { $expected.Count }) {
        $r = Get "$pe/$($d[0])/datasets/$($d[1])/versions/1?api-version=v1" $tok.ai; if ($r.S -ne 200) { $issues.Add("dataset $($d[0])/$($d[1]) HTTP $($r.S)") }
    }
    foreach ($t in @(@('lab3', 'bootcamp-support-evals'), @('lab5', 'support-toolbox'), @('lab5', 'lab5-hosted-support-tools')) | Where-Object { $expected.Count }) {
        $r = Get "$pe/$($t[0])/toolboxes/$($t[1])?api-version=v1" $tok.ai; if ($r.S -ne 200) { $issues.Add("toolbox $($t[0])/$($t[1]) HTTP $($r.S)") }
    }
    $r = if ($expected.Count) { Get "$pe/lab5/evaluationrules?api-version=v1" $tok.ai @{ 'Foundry-Features' = 'Evaluations=V1Preview' } } else { [pscustomobject]@{ S = 0; J = $null } }
    if ($expected.Count -and $r.S -ne 200) { $issues.Add("evaluationrules HTTP $($r.S)") } elseif ($expected.Count) {
        $rule = @(@($r.J.value) + @($r.J.data) | Where-Object { $_ -and ("$($_.id)$($_.name)" -like '*lab5-support-agent-continuous*') })
        if (-not $rule) { $issues.Add('missing eval rule lab5-support-agent-continuous') } elseif ($rule[0].enabled -eq $false) { $issues.Add('eval rule disabled') }
    }
    $sets.agents = $agents

    [pscustomobject]@{ Rg = $lab.resourceGroup; Sub = $lab.subscriptionId; Issues = @($issues); Unverified = @($unv | Sort-Object -Unique); Sets = $sets }
}
foreach ($r in @($swept)) { $byRg[$r.Rg] = $r }
$retry = @(@($swept) | Where-Object { "$($_.Issues) $($_.Unverified)" -match '\b401\b' } | ForEach-Object Rg)
$todo = @($labs | Where-Object resourceGroup -in $retry)
if ($pass -eq 1 -and $todo) { Write-Host "Rechecking $($todo.Count) labs that got HTTP 401, with fresh tokens" }
}
$results = @($labs | ForEach-Object { $byRg[$_.resourceGroup] })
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
foreach ($k in 'resources', 'rgDeployments', 'modelDeployments', 'connections', 'containers', 'indexes', 'knowledgeBases', 'agents') {
    $freq = $results | ForEach-Object { @($_.Sets[$k]) | Sort-Object -Unique } | Group-Object | Where-Object { $_.Count -ge 0.9 * $n }
    foreach ($f in $freq) {
        $miss = @($results | Where-Object { $f.Name -notin @($_.Sets[$k]) } | ForEach-Object Rg)
        if ($miss.Count) { '{0,4}  {1}: {2}  [{3}]' -f $miss.Count, $k, $f.Name, (($miss | Select-Object -First 6) -join ' ') }
    }
}

