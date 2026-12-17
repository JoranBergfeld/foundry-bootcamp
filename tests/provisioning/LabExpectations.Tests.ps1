BeforeAll {
    $script:LabRoot = Join-Path $PSScriptRoot '..\..\labautomation'
    $script:ManifestPath = Join-Path $script:LabRoot 'validation\lab-expectations.json'
    $script:Expect = Get-Content $script:ManifestPath -Raw | ConvertFrom-Json -AsHashtable
    $script:Models = (Get-Content (Join-Path $script:LabRoot $script:Expect.modelConfig) -Raw | ConvertFrom-Json -AsHashtable).modelDeployments
    $script:Bicep = Get-Content (Join-Path $script:LabRoot 'foundry-core.bicep') -Raw
    $script:CheckLabs = Join-Path $PSScriptRoot '..\..\.agents\skills\bootcamp-doctor\scripts\check-labs.ps1'
    $script:Readiness = Join-Path $script:LabRoot 'validation\Readiness.psm1'

    # Provisioning code (not the validators) that can create a lab artifact.
    $script:Provisioning = (Get-ChildItem $script:LabRoot -Recurse -File -Include *.ps1, *.psm1, *.bicep, *.json |
        Where-Object { $_.FullName -notlike '*\validation\*' } | ForEach-Object { Get-Content $_.FullName -Raw }) -join "`n"

    $script:BicepProjects = @([regex]::Matches($script:Bicep, "(?m)^\s+name: '([^']+)'\r?\n\s+enabled: ") | ForEach-Object { $_.Groups[1].Value })
    $script:BicepTracing = @([regex]::Matches($script:Bicep, "tracingConnectionName: '([^']+)'") | ForEach-Object { $_.Groups[1].Value })
    $index = @{}
    foreach ($m in [regex]::Matches($script:Bicep, '(?m)^var (\w+) = (\d+)\s*$')) { $index[$m.Groups[1].Value] = $script:BicepProjects[[int]$m.Groups[2].Value] }
    # Fixed-name project connections: 'parent: projects[<lab>]' followed by a literal name.
    $script:BicepConnections = @([regex]::Matches($script:Bicep, "projects/connections@[^']+' = [^\n]*\{\s*parent: projects\[(\w+)\]\s*name: '([^'`$]+)'") |
        ForEach-Object { "$($index[$_.Groups[1].Value])/$($_.Groups[2].Value)" })
    # Name built from the project: for i in [lab1, lab2] ... name: '${labProjects[i].name}-search'.
    foreach ($m in [regex]::Matches($script:Bicep, "projects/connections@[^']+' = \[for i in \[([\w, ]+)\]: \{\s*parent: projects\[i\]\s*name: '\$\{labProjects\[i\]\.name\}([^']+)'")) {
        foreach ($lab in $m.Groups[1].Value -split ',\s*') { $script:BicepConnections += "$($index[$lab])/$($index[$lab])$($m.Groups[2].Value)" }
    }
    $script:BicepContainers = @([regex]::Matches($script:Bicep, "blobServices/containers@[^']+' = \{\s*parent: \w+\s*name: '([^']+)'") | ForEach-Object { $_.Groups[1].Value })
    $list = [regex]::Match($script:Bicep, "blobServices/containers@[^']+' = \[for name in \[([^\]]+)\]").Groups[1].Value
    $script:BicepContainers += @([regex]::Matches($list, "'([^']+)'") | ForEach-Object { $_.Groups[1].Value })

    function Get-ManifestNames {
        $p = $script:Expect.projects
        @($p.Keys) + @($p.Values | ForEach-Object {
            $_.connections.Values
            if ($_['agents']) { $_.agents.Values.name }
            if ($_['datasets']) { $_.datasets.Values.name }
            if ($_['toolboxes']) { $_.toolboxes.Values }
            if ($_['skills']) { $_.skills }
            if ($_['vectorStores']) { $_.vectorStores.Values }
            if ($_['evaluationRules']) { $_.evaluationRules.Values.name }
        }) + $script:Expect.raiPolicies.Values + $script:Expect.costControls.Values + $script:Expect.policyAssignments.Values +
        $script:Expect.storageContainers + $script:Expect.storageTables.Values + $script:Expect.search.knowledgeBases.Values +
        $script:Expect.search.knowledgeSources.name + $script:Expect.search.baseline.index + $script:Expect.search.baseline.indexer
    }
}

Describe 'Lab expectations manifest matches provisioning' {
    It 'lists the same projects and tracing connections as foundry-core.bicep' {
        @($script:Expect.projects.Keys) | Should -Be $script:BicepProjects
        @($script:Expect.labs.Values | ForEach-Object { $_.projects }) | Should -Be $script:BicepProjects
        @($script:BicepProjects | ForEach-Object { $script:Expect.projects[$_].connections.tracing }) | Should -Be $script:BicepTracing
    }

    It 'expects every model deployment foundry-core.bicep creates, by its lab-config.json key' {
        $deployed = @([regex]::Matches($script:Bicep, 'name: models\.(\w+)\.name') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
        $expected = @($script:Expect.labs.Values | ForEach-Object { $_.models } | Sort-Object -Unique)
        $expected | Should -Be $deployed
        foreach ($key in $expected) { $script:Models.Contains($key) | Should -BeTrue -Because "model '$key' must exist in lab-config.json" }
    }

    It 'expects every project connection foundry-core.bicep creates' {
        $script:BicepConnections.Count | Should -BeGreaterThan 5
        $manifest = @($script:Expect.projects.Keys | ForEach-Object { $p = $_; $script:Expect.projects[$p].connections.Values | ForEach-Object { "$p/$_" } })
        foreach ($connection in $script:BicepConnections) { $manifest | Should -Contain $connection }
    }

    It 'expects exactly the storage containers foundry-core.bicep creates' {
        @($script:Expect.storageContainers | Sort-Object) | Should -Be @($script:BicepContainers | Sort-Object)
    }

    It 'uses the resource name prefixes foundry-core.bicep uses' {
        foreach ($resource in $script:Expect.resources.Values) {
            $script:Bicep | Should -Match ([regex]::Escape("'$($resource.prefix)`${")) -Because "$($resource.type) is named '$($resource.prefix)<suffix>'"
        }
    }

    It 'names only artifacts that some provisioning code creates' {
        $gateway = (Get-Content (Join-Path $script:LabRoot 'ai-platform\ai-platform-catalog.json') -Raw | ConvertFrom-Json -AsHashtable)
        # Bicep builds some names from the project, e.g. '${labProjects[i].name}-search'.
        $derived = @($script:BicepConnections | ForEach-Object { $_.Split('/')[-1] }) + @($gateway.connections.models) + @($gateway.toolServers | ForEach-Object { "$($gateway.connections.toolPrefix)$($_.namespace)" })
        foreach ($rule in $script:Expect.projects.lab5.evaluationRules.Values) {
            # provision-lab5.ps1 names the rule "<agent>-continuous".
            $rule.name | Should -Be "$($script:Expect.projects.lab5.agents[$rule.agent].name)-continuous"
            $derived += $rule.name
        }
        foreach ($project in 'lab4-dev', 'lab4-prod') {
            # provision-lab4.ps1 names each hosted baseline "support-agent-<environment>".
            $script:Expect.projects[$project].agents.baseline.name | Should -Be "support-agent-$($project -replace '^lab4-')"
            $derived += $script:Expect.projects[$project].agents.baseline.name
        }
        foreach ($name in Get-ManifestNames) {
            if ($name -in $derived) { continue }
            $script:Provisioning | Should -Match "['""/]$([regex]::Escape($name))['""/?]" -Because "'$name' must be created by provisioning"
        }
    }

    It 'matches the lab5 knowledge sources and published skills' {
        $sources = [regex]::Matches((Get-Content (Join-Path $script:LabRoot 'lab5\KnowledgeDeployment.psm1') -Raw), "name = '([^']+)'; folder = '[^']+'; container = '([^']+)'") |
            ForEach-Object { "$($_.Groups[1].Value)|$($_.Groups[2].Value)" }
        @($script:Expect.search.knowledgeSources | ForEach-Object { "$($_.name)|$($_.container)" }) | Should -Be @($sources)
        $skills = [regex]::Match((Get-Content (Join-Path $script:LabRoot 'lab5\provision-lab5.ps1') -Raw), "foreach \(\`$name in @\(('servicedesk[^)]+)\)\)").Groups[1].Value
        @($script:Expect.projects.lab5.skills) | Should -Be @([regex]::Matches($skills, "'([^']+)'") | ForEach-Object { $_.Groups[1].Value })
    }

    It 'points at existing agent definitions and dataset answer keys, and dataset connections it declares' {
        foreach ($project in $script:Expect.projects.Keys) {
            $spec = $script:Expect.projects[$project]
            if ($spec['agents']) { foreach ($agent in $spec.agents.Values | Where-Object { $_['definition'] }) { Join-Path $script:LabRoot $agent.definition | Should -Exist } }
            if ($spec['datasets']) {
                foreach ($dataset in $spec.datasets.Values) {
                    Join-Path $script:LabRoot $dataset.answerKey | Should -Exist
                    $spec.connections.Contains($dataset.connection) | Should -BeTrue
                    $dataset.blobPath.Split('/')[0] | Should -BeIn $script:Expect.storageContainers
                }
            }
        }
    }
}

Describe 'Lab expectation consumers' {
    It 'Readiness.psm1 loads the manifest' {
        Import-Module $script:Readiness -Force
        $loaded = InModuleScope Readiness { $script:Expect }
        $loaded.labs.Keys | Should -Be @($script:Expect.labs.Keys)
        $loaded.projects.lab5.agents.hosted.name | Should -Be $script:Expect.projects.lab5.agents.hosted.name
    }

    It '<Name> reads the manifest and hard-codes none of its names' -ForEach @(
        @{ Name = 'check-labs.ps1'; Path = (Join-Path $PSScriptRoot '..\..\.agents\skills\bootcamp-doctor\scripts\check-labs.ps1') }
        @{ Name = 'Readiness.psm1'; Path = (Join-Path $PSScriptRoot '..\..\labautomation\validation\Readiness.psm1') }
    ) {
        $ast = [Management.Automation.Language.Parser]::ParseFile((Resolve-Path $Path), [ref]$null, [ref]$null)
        $literals = @($ast.FindAll({ param($n) ($n -is [Management.Automation.Language.StringConstantExpressionAst] -and $n.StringConstantType -ne 'BareWord') -or
                    $n -is [Management.Automation.Language.ExpandableStringExpressionAst] }, $true) | ForEach-Object Value)
        @($literals | Where-Object { $_ -like '*lab-expectations.json' }).Count | Should -Be 1 -Because 'the consumer must load the shared manifest'
        $names = @(Get-ManifestNames) + @($script:Models.Values.name) +
            @($script:Expect.resources.Values | ForEach-Object { $_.prefix; "$($_.prefix)*" })
        foreach ($name in $names) { $literals -ccontains $name | Should -BeFalse -Because "'$name' belongs in lab-expectations.json" }
    }

    # ConvertFrom-Json -AsHashtable keys are case-sensitive: under StrictMode '$source.Name' on key 'name' throws.
    It '<Name> uses the manifest key casing on items it iterates' -ForEach @(
        @{ Name = 'check-labs.ps1'; Path = (Join-Path $PSScriptRoot '..\..\.agents\skills\bootcamp-doctor\scripts\check-labs.ps1') }
        @{ Name = 'Readiness.psm1'; Path = (Join-Path $PSScriptRoot '..\..\labautomation\validation\Readiness.psm1') }
    ) {
        $keys = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $walk = { param($o) if ($o -is [Collections.IDictionary]) { foreach ($k in $o.Keys) { [void]$keys.Add($k); & $walk $o[$k] } } elseif ($o -is [Collections.IList]) { foreach ($i in $o) { & $walk $i } } }
        & $walk $script:Expect
        $ast = [Management.Automation.Language.Parser]::ParseFile((Resolve-Path $Path), [ref]$null, [ref]$null)
        $loops = $ast.FindAll({ param($n) $n -is [Management.Automation.Language.ForEachStatementAst] -and $n.Condition.Extent.Text -match '\$(script:Expect|exp)\b' }, $true)
        $loops.Count | Should -BeGreaterThan 0
        foreach ($loop in $loops) {
            $var = $loop.Variable.VariablePath.UserPath
            $uses = $loop.Body.FindAll({ param($n) $n -is [Management.Automation.Language.MemberExpressionAst] -and
                    $n.Expression -is [Management.Automation.Language.VariableExpressionAst] -and $n.Expression.VariablePath.UserPath -eq $var -and
                    $n.Member -is [Management.Automation.Language.StringConstantExpressionAst] }, $true)
            foreach ($use in $uses) {
                $member = $use.Member.Value
                if (@($keys | Where-Object { $_ -ieq $member }).Count) { $keys.Contains($member) | Should -BeTrue -Because "line $($use.Extent.StartLineNumber): '`$$var.$member' must match the manifest key's case" }
            }
        }
    }
}
