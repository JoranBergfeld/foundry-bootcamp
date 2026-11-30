BeforeAll {
    $script:LabAutomation = Join-Path $PSScriptRoot '..\..\labautomation'
    $script:Hook = Join-Path $script:LabAutomation 'global-event-deploy.ps1'
    $script:Subscription = '00000000-0000-0000-0000-000000000001'
    $script:HubGroupId = "/subscriptions/$script:Subscription/resourceGroups/rg-govern-hub"
    $script:GatewayPrincipal = '00000000-0000-0000-0000-0000000000aa'
    $script:Dcr = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/ai_appi_managed/providers/Microsoft.Insights/dataCollectionRules/appi-dcr'

    function Update-MhhToken {}
    function Get-MhhGroupName { param($EventId) }
    function Get-AzContext {}
    function Get-AzResourceProvider { param($ProviderNamespace) }
    function Register-AzResourceProvider { param($ProviderNamespace) }
    function Invoke-AzRestMethod { param($Method, $Path) }
    function Get-AzResourceGroup {}
    function New-AzResourceGroup { param($Name, $Location, $Tag) }
    function Update-AzTag { param($ResourceId, $Tag, $Operation) }
    function Get-AzResource { param($ResourceGroupName) }
    function Get-AzRoleAssignment { param($ObjectId, $Scope) }
    function New-AzRoleAssignment { param($ObjectId, $RoleDefinitionId, $Scope) }
    function New-MhhStablePassword { param($Purpose, $Length, [switch]$AsSecureString) }
    function New-AzResourceGroupDeployment {
        param($Name, $ResourceGroupName, $TemplateFile, $TemplateParameterObject, $Mode, [switch]$AsJob)
    }
    function Get-AzResourceGroupDeployment { [CmdletBinding()] param($ResourceGroupName, $Name) }
    function Get-AzResourceGroupDeploymentOperation { [CmdletBinding()] param($ResourceGroupName, $DeploymentName) }
    function Test-AzResourceGroupDeployment { param($ResourceGroupName, $TemplateFile, $TemplateParameterObject, $Mode) }

    function New-TestParticipant([int]$Index) { '00000000-0000-0000-0000-{0:D12}' -f $Index }
    function New-ArmResponse($Value, [int]$StatusCode = 200) {
        [pscustomobject]@{ StatusCode = $StatusCode; Content = (ConvertTo-Json -InputObject $Value -Depth 20 -Compress) }
    }
    function New-ModelOffer([string]$Name, [string]$Version) {
        @{ kind = 'OpenAI'; model = @{ format = 'OpenAI'; name = $Name; version = $Version; skus = @(@{ name = 'GlobalStandard' }) } }
    }
    function New-Usage([string]$Model, [double]$Limit, [double]$Current = 0) {
        @{ name = @{ value = "OpenAI.GlobalStandard.$Model" }; limit = $Limit; currentValue = $Current }
    }
    function Invoke-GovernHook([hashtable]$Inputs, [string]$Hook = $script:Hook) {
        $output = @(& $Hook @Inputs 3>&1 6>&1)
        @{
            Credentials = @($output | Where-Object { $_ -is [hashtable] })
            Warnings = @($output | Where-Object { $_ -is [Management.Automation.WarningRecord] } | ForEach-Object Message)
            Messages = @($output | Where-Object {
                $_ -is [Management.Automation.WarningRecord] -or $_ -is [Management.Automation.InformationRecord]
            } | ForEach-Object { "$_" })
        }
    }
    # If this hook throws, MicroHack stops the whole event, so a Lab 06 failure must be one warning, no values, and a hub
    # that participants' hooks don't connect projects to.
    function Assert-GovernUnavailable($Result, [string]$Reason) {
        $Result.Credentials | Should -BeNullOrEmpty
        $prefix = 'Lab 06 (Govern it) is unavailable for this event: '
        $unavailable = @($Result.Warnings | Where-Object { $_.StartsWith($prefix) })
        $unavailable.Count | Should -Be 1
        $unavailable[0] | Should -BeLike "$prefix$Reason Labs 01-05 are unaffected.*"
        Should -Invoke Update-AzTag -Times 0 -ParameterFilter { $Tag['govern-hub'] -eq 'ready' }
    }
    # The event hook and the files it reads, without the rest of labautomation.
    function New-GovernHookCopy([string]$Name) {
        $folder = Join-Path $TestDrive $Name
        $null = New-Item -ItemType Directory -Path $folder -Force
        foreach ($file in 'global-event-deploy.ps1', 'govern-deploy.ps1', 'govern-names.ps1', 'govern-catalog.json', 'govern-pii.json') {
            Copy-Item (Join-Path $script:LabAutomation $file) $folder
        }
        $folder
    }
    function New-ArmError([string]$Code, [string]$Message, [object[]]$Details = @()) {
        [pscustomobject]@{ Code = $Code; Message = $Message; Target = $null; Details = [Collections.Generic.List[object]]$Details }
    }
    # Az.Resources serializes -TemplateParameterObject with PSJsonSerializer: it unwraps PSObjects, recurses into
    # dictionaries and collections, and throws for any SecureString or non-string dictionary key. The Az deployment
    # doubles fail the same way, so a parameter that Azure can't receive fails these tests.
    function Assert-ArmSerializable($Value, [string]$Path = 'TemplateParameterObject') {
        if ($null -eq $Value) { return }
        $base = $Value.psobject.BaseObject
        if ($base -is [securestring]) { throw "Unable to serialize secure string value ($Path)" }
        if ($base -is [string] -or $base -is [ValueType]) { return }
        if ($base -is [Collections.IDictionary]) {
            foreach ($entry in $base.GetEnumerator()) {
                if ($entry.Key -isnot [string]) { throw "Non-string key in dictionary ($Path)" }
                Assert-ArmSerializable $entry.Value "$Path.$($entry.Key)"
            }
        } elseif ($base -is [Collections.IEnumerable]) {
            $index = 0
            foreach ($item in $base) { Assert-ArmSerializable $item "$Path[$index]"; $index++ }
        }
    }
    function Get-HubDeployment { $global:GovernTestArm.Deployments | Where-Object { $_.Name -like 'govern-hub-*' } }
    function Get-TestDeployment([string]$Prefix) {
        @($global:GovernTestArm.Deployments | Where-Object { $_.Name -like "$Prefix-*" })[-1]
    }
    function Get-ScriptAst([string]$Path) {
        $tokens = $null
        $errors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
        $errors | Should -BeNullOrEmpty
        $ast
    }
    # The strings a script uses, without its comments.
    function Get-ScriptString([string]$Path) {
        @((Get-ScriptAst $Path).FindAll({ param($node)
            $node -is [Management.Automation.Language.StringConstantExpressionAst] -or
            $node -is [Management.Automation.Language.ExpandableStringExpressionAst]
        }, $true) | ForEach-Object { $_.Value })
    }
    function Get-ScriptCommand([string]$Path) {
        @((Get-ScriptAst $Path).FindAll({ param($node) $node -is [Management.Automation.Language.CommandAst] }, $true))
    }
    function Build-GovernTemplate([string]$Name) {
        $compiled = Join-Path $TestDrive "$Name-$([guid]::NewGuid()).json"
        & az bicep build --file (Join-Path $script:LabAutomation "$Name.bicep") --outfile $compiled --only-show-errors 2>$null
        if ($LASTEXITCODE -ne 0) { throw "Bicep compilation of $Name failed" }
        Get-Content $compiled -Raw | ConvertFrom-Json -AsHashtable
    }
    # Resources of a template and of the modules it inlines.
    function Get-NestedResource($Arm) {
        foreach ($resource in @($Arm.resources)) {
            $resource
            if ($resource.type -eq 'Microsoft.Resources/deployments' -and $resource.properties['template']) {
                Get-NestedResource $resource.properties.template
            }
        }
    }
}

Describe 'Govern it event hook' {
    BeforeEach {
        $catalog = Get-Content (Join-Path $script:LabAutomation 'govern-catalog.json') -Raw | ConvertFrom-Json -AsHashtable
        $global:GovernTestArm = @{
            EventName = 'mh-lab-0testevent0'
            GatewayLocations = @('Sweden Central', 'West Europe')
            DefaultOffers = @($catalog.models | ForEach-Object { New-ModelOffer $_.model $_.version })
            Offers = @{}
            ModelStatus = @{}
            PiiBlocklistExists = $false
            DefaultUsages = @($catalog.models | ForEach-Object { New-Usage $_.model 1000 })
            Usages = @{}
            HubDeployments = $null
            ComponentStatus = 200
            Component = @{
                OTLPMetricsEndpoint = 'https://otlp.example/v1/metrics'
                OTLPLogsEndpoint = 'https://otlp.example/v1/logs'
                OTLPTracesEndpoint = 'https://otlp.example/v1/traces'
                DataCollectionRuleResourceId = $script:Dcr
            }
            DeploymentState = @{}
            HubOutputs = @{
                gatewayName = 'aigw-govern-971b030d'
                gatewayId = "/subscriptions/$script:Subscription/resourceGroups/rg-govern-hub/providers/Microsoft.ApiManagement/aigateways/aigw-govern-971b030d"
                gatewayLocation = 'swedencentral'
                gatewayUrl = 'https://aigw-govern-971b030d.gateway.example'
                gatewayPrincipalId = $script:GatewayPrincipal
                hubAccountName = 'govern-hub-971b030dedf61'
                platformProjectName = 'platform'
                appInsightsId = "/subscriptions/$script:Subscription/resourceGroups/rg-govern-hub/providers/Microsoft.Insights/components/appi-govern-971b030dedf61"
            }
            Deployments = [Collections.Generic.List[object]]::new()
            Events = [Collections.Generic.List[string]]::new()
            Unexpected = [Collections.Generic.List[string]]::new()
        }
        $script:Inputs = @{
            SubscriptionId = $script:Subscription
            PreferredLocation = @('swedencentral')
            AllowedEntraUserIds = @((New-TestParticipant 2), (New-TestParticipant 3))
        }

        Mock Update-MhhToken {}
        Mock Get-MhhGroupName {
            if (-not $global:GovernTestArm.EventName) { throw 'Neither EventId nor MHH_EVENTID provides an event ID.' }
            [pscustomobject]@{ GroupName = $global:GovernTestArm.EventName; DisplayName = 'MH govern-it-test' }
        }
        Mock Start-Sleep {}
        Mock Get-AzContext { @{ Subscription = @{ Id = '00000000-0000-0000-0000-000000000001' } } }
        Mock Get-AzResourceProvider {
            @{
                ProviderNamespace = $ProviderNamespace
                RegistrationState = 'Registered'
                ResourceTypes = @(@{ ResourceTypeName = 'aigateways'; Locations = @($global:GovernTestArm.GatewayLocations) })
            }
        }
        Mock Register-AzResourceProvider {}
        Mock Get-AzResourceGroup { @() }
        Mock New-AzResourceGroup {
            @{
                ResourceGroupName = $Name
                ResourceId = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/$Name"
                Location = $Location
                Tags = $Tag
            }
        }
        Mock Update-AzTag { $global:GovernTestArm.Events.Add("tag:$($Tag['govern-hub'])") }
        Mock Get-AzResource { @() }
        Mock Get-AzRoleAssignment { @() }
        Mock New-AzRoleAssignment {}
        Mock New-MhhStablePassword {
            $plain = 'Stable0SupportCasesKey0ForTests0'
            if (-not $AsSecureString) { return $plain }
            $key = [securestring]::new()
            foreach ($character in $plain.ToCharArray()) { $key.AppendChar($character) }
            $key
        }
        Mock New-AzResourceGroupDeployment {
            Assert-ArmSerializable $TemplateParameterObject
            $global:GovernTestArm.Events.Add("deploy:$Name")
            $global:GovernTestArm.Deployments.Add(@{
                Name = $Name
                ResourceGroupName = $ResourceGroupName
                TemplateFile = $TemplateFile
                Parameters = $TemplateParameterObject
                Mode = $Mode
            })
            [pscustomobject]@{ State = 'Running'; ChildJobs = @() }
        }
        Mock Get-AzResourceGroupDeployment {
            $arm = $global:GovernTestArm
            $state = 'Succeeded'
            foreach ($prefix in $arm.DeploymentState.Keys) { if ($Name -like "$prefix*") { $state = $arm.DeploymentState[$prefix] } }
            $outputs = @{}
            if ($Name -like 'govern-hub-*') {
                foreach ($key in $arm.HubOutputs.Keys) { $outputs[$key] = @{ Value = $arm.HubOutputs[$key] } }
            }
            @{ ProvisioningState = $state; Outputs = $outputs }
        }
        Mock Get-AzResourceGroupDeploymentOperation { @() }
        Mock Test-AzResourceGroupDeployment { Assert-ArmSerializable $TemplateParameterObject }
        Mock Invoke-AzRestMethod {
            $arm = $global:GovernTestArm
            if ($Path -match '/locations/([^/]+)/models\?') {
                if ($arm.ModelStatus.ContainsKey($Matches[1])) { return New-ArmResponse @{ error = @{ code = 'LocationNotAvailableForResourceType' } } $arm.ModelStatus[$Matches[1]] }
                $offers = if ($arm.Offers.ContainsKey($Matches[1])) { $arm.Offers[$Matches[1]] } else { $arm.DefaultOffers }
                return New-ArmResponse @{ value = @($offers) }
            }
            if ($Path -match '/locations/([^/]+)/usages\?') {
                $usages = if ($arm.Usages.ContainsKey($Matches[1])) { $arm.Usages[$Matches[1]] } else { $arm.DefaultUsages }
                return New-ArmResponse @{ value = @($usages) }
            }
            if ($Path -match '/deletedAccounts\?') { return New-ArmResponse @{ value = @() } }
            if ($Path -match '/accounts/govern-hub-971b030dedf61/raiBlocklists/govern-pii-patterns\?') {
                if ($arm.PiiBlocklistExists) { return New-ArmResponse @{ name = 'govern-pii-patterns' } }
                return New-ArmResponse @{ error = @{ code = 'ResourceNotFound' } } 404
            }
            if ($Path -match '/accounts/govern-hub-971b030dedf61/deployments\?') {
                if ($null -eq $arm.HubDeployments) { return New-ArmResponse @{ error = @{ code = 'ResourceNotFound' } } 404 }
                return New-ArmResponse @{ value = @($arm.HubDeployments) }
            }
            if ($Path -match '/components/appi-govern-971b030dedf61\?') {
                if ($arm.ComponentStatus -ne 200) { return New-ArmResponse @{ error = @{ code = 'InternalServerError' } } $arm.ComponentStatus }
                return New-ArmResponse @{ properties = $arm.Component }
            }
            $arm.Unexpected.Add("$Method $Path")
            New-ArmResponse @{ error = @{ code = 'Unexpected' } } 400
        }
    }

    AfterEach {
        Remove-Variable -Name GovernTestArm -Scope Global -ErrorAction SilentlyContinue
    }

    It 'keeps the MicroHack parameter contract of <File>' -ForEach @(
        @{
            File = 'global-event-deploy.ps1'
            Contract = 'param([Parameter(Mandatory=$true)][string]$SubscriptionId,[Parameter(Mandatory=$true)][string[]]$PreferredLocation=@(),[Parameter(Mandatory=$false)][string[]]$AllowedEntraUserIds=@())'
        }
        @{
            File = 'deploy-lab.ps1'
            Contract = "param([Parameter(Mandatory=`$true)][ValidateSet('subscription','resourcegroup','resourcegroup-with-subscriptionowner')][string]`$DeploymentType,[Parameter(Mandatory=`$true)][string]`$SubscriptionId,[string]`$ResourceGroupName='',[string[]]`$PreferredLocation=@(),[string[]]`$AllowedEntraUserIds=@())"
        }
    ) {
        $tokens = $null
        $errors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $script:LabAutomation $File), [ref]$tokens, [ref]$errors)
        $errors | Should -BeNullOrEmpty
        $ast.ParamBlock.Attributes | Should -BeNullOrEmpty
        ($ast.ParamBlock.Extent.Text -replace '\s', '') | Should -BeExactly $Contract
    }

    It 'warns instead of failing the event on <Problem>, before it changes anything in Azure' -ForEach @(
        @{ Problem = 'regions that are all blank'; Override = @{ PreferredLocation = @(' , ', ' ') }; Message = '*PreferredLocation must contain*' }
        @{ Problem = 'an empty participant list'; Override = @{ AllowedEntraUserIds = @() }; Message = '*AllowedEntraUserIds must contain*' }
        @{ Problem = 'a participant that is not an object ID'; Override = @{ AllowedEntraUserIds = @('someone@contoso.example') }; Message = '*Entra object IDs (GUIDs)*' }
    ) {
        foreach ($key in $Override.Keys) { $script:Inputs[$key] = $Override[$key] }
        Assert-GovernUnavailable (Invoke-GovernHook $script:Inputs) $Message
        Should -Invoke Update-MhhToken -Times 0
        Should -Invoke New-AzResourceGroup -Times 0
    }

    It 'warns before it changes anything in Azure when MicroHack supplies <Problem>' -ForEach @(
        @{ Problem = 'no event'; EventName = $null; Message = '*Neither EventId nor MHH_EVENTID provides an event ID.' }
        @{ Problem = 'an event name unfit for a tag or query'; EventName = "mh-lab-x' or 1 == 1"; Message = '*no usable event group name*' }
    ) {
        $global:GovernTestArm.EventName = $EventName
        Assert-GovernUnavailable (Invoke-GovernHook $script:Inputs) $Message
        Should -Invoke Update-MhhToken -Times 0
        Should -Invoke Update-AzTag -Times 0
        Should -Invoke New-AzResourceGroup -Times 0
    }

    It 'refuses to run in another subscription than the platform context' {
        Mock Get-AzContext { @{ Subscription = @{ Id = '00000000-0000-0000-0000-000000000009' } } }
        Assert-GovernUnavailable (Invoke-GovernHook $script:Inputs) '*authenticated subscription must match*'
        Should -Invoke New-AzResourceGroup -Times 0
        Should -Invoke New-AzResourceGroupDeployment -Times 0
    }

    It 'builds the event''s hub, gives every participant Reader on the hub only, and publishes only public hub values' {
        $global:GovernTestArm.GatewayLocations = @('Sweden Central')
        $script:Inputs.PreferredLocation = @('northeurope', 'swedencentral')

        $result = Invoke-GovernHook $script:Inputs

        @($result.Warnings | Where-Object { $_ -match "Azure AI Gateway isn't available in 'northeurope'" }).Count | Should -Be 1
        # The hub resource group is the only one this hook creates, tagged with the event, and deploying until the hub is
        # complete. Participants' hooks look for it by the event tag.
        Should -Invoke New-AzResourceGroup -Times 1 -Exactly
        Should -Invoke New-AzResourceGroup -Times 1 -Exactly -ParameterFilter {
            $Name -eq 'rg-govern-hub' -and $Location -eq 'swedencentral' -and $Tag['workload'] -eq 'govern-it' -and
            $Tag['govern-event'] -eq 'mh-lab-0testevent0' -and $Tag['govern-hub'] -eq 'deploying'
        }
        Should -Invoke Update-AzTag -Times 1 -Exactly
        Should -Invoke Update-AzTag -Times 1 -Exactly -ParameterFilter {
            $ResourceId -eq $script:HubGroupId -and $Tag['govern-hub'] -eq 'ready' -and
            $Tag['govern-event'] -eq 'mh-lab-0testevent0' -and $Operation -eq 'Merge'
        }
        $global:GovernTestArm.Events[-1] | Should -Be 'tag:ready' -Because 'deploy-lab.ps1 connects projects only to a complete hub'
        # Nothing outside the hub: deploy-lab.ps1 connects the participants' existing dev and prod projects.
        @($global:GovernTestArm.Deployments | ForEach-Object { $_.ResourceGroupName } | Select-Object -Unique) | Should -Be @('rg-govern-hub')
        $hub = Get-TestDeployment 'govern-hub'
        $hub.ResourceGroupName | Should -Be 'rg-govern-hub'
        $hub.Mode | Should -Be 'Incremental'
        $hub.Parameters.location | Should -Be 'swedencentral'
        $hub.Parameters.gatewayName | Should -Be 'aigw-govern-971b030d'
        $hub.Parameters.readerObjectIds | Should -Be @((New-TestParticipant 2), (New-TestParticipant 3))
        $hub.Parameters.capacities['gpt-5-mini'] | Should -Be 30
        $hub.Parameters.capacities['gpt-5.1'] | Should -Be 20
        $hub.Parameters.capacities['gpt-5.4'] | Should -Be 10
        # A plain string: Az.Resources can't serialize a SecureString. The template declares the parameter @secure().
        $hub.Parameters.supportCasesGatewayKey | Should -BeExactly 'Stable0SupportCasesKey0ForTests0'
        $hub.Parameters.supportCasesAppName | Should -Be 'support-cases-971b030dedf61'
        $hub.Parameters.Keys | Should -Not -Contain 'participantObjectIds'
        Should -Invoke New-MhhStablePassword -Times 1 -Exactly -ParameterFilter { -not $AsSecureString -and $Length -ge 16 }
        $result.Messages.Count | Should -BeGreaterThan 0
        ($result.Messages -join "`n") | Should -Not -Match 'Stable0SupportCasesKey'
        # Preflight rejects a guardrail that references a blocklist that doesn't exist yet, so a new hub deploys twice.
        $hubs = @(Get-HubDeployment)
        $hubs.Count | Should -Be 2
        $hubs[0].Name | Should -Match '^govern-hub-\d{14}$'
        $hubs[0].Parameters.attachPiiBlocklist | Should -BeFalse
        $hubs[1].Name | Should -BeExactly "$($hubs[0].Name)-pii"
        $hubs[1].Parameters.attachPiiBlocklist | Should -BeTrue
        Should -Invoke Test-AzResourceGroupDeployment -Times 2 -Exactly -ParameterFilter {
            $TemplateFile -like '*govern-hub.bicep' -and $ResourceGroupName -eq 'rg-govern-hub' -and $Mode -eq 'Incremental'
        }
        Should -Invoke Test-AzResourceGroupDeployment -Times $global:GovernTestArm.Deployments.Count -Exactly

        # The hook itself grants a role to the gateway only; participants get Reader through the hub template.
        Should -Invoke New-AzRoleAssignment -Times 1 -Exactly
        Should -Invoke New-AzRoleAssignment -Times 1 -Exactly -ParameterFilter {
            $ObjectId -eq '00000000-0000-0000-0000-0000000000aa' -and
            $RoleDefinitionId -eq '3913510d-42f4-4e42-8a64-420c390055eb' -and $Scope -like '*/dataCollectionRules/appi-dcr'
        }
        $telemetry = Get-TestDeployment 'govern-telemetry'
        $telemetry.Parameters.metricsEndpoint | Should -Be 'https://otlp.example/v1/metrics'

        $values = [ordered]@{}
        foreach ($credential in $result.Credentials) {
            $credential.HackboxCredential.Keys | Sort-Object | Should -Be @('name', 'note', 'value')
            $values[$credential.HackboxCredential.name] = $credential.HackboxCredential.value
        }
        @($values.Keys) | Should -Be @('GovernGatewayName', 'GovernGatewayUrl', 'GovernHubSubscriptionId', 'GovernHubResourceGroup',
            'GovernCentralFoundryName', 'GovernPlatformProject', 'GovernRegion')
        $values.GovernGatewayUrl | Should -Be 'https://aigw-govern-971b030d.gateway.example'
        $values.GovernHubSubscriptionId | Should -Be $script:Subscription
        $values.GovernHubResourceGroup | Should -Be 'rg-govern-hub'
        $values.GovernPlatformProject | Should -Be 'platform'
        $values.GovernRegion | Should -Be 'swedencentral'
        foreach ($name in $values.Keys) {
            $name | Should -Not -BeIn @('Resource Group Name', 'Subscription ID')
            $name | Should -Not -BeLike 'Entra ID*'
            $name | Should -Not -BeLike 'Portal URL*'
            $values[$name] | Should -BeOfType [string]
            $values[$name] | Should -Not -Match 'Stable0SupportCasesKey'
        }
        $global:GovernTestArm.Unexpected | Should -BeNullOrEmpty
    }

    It 'skips regions without the gateway, the models or enough quota, or that fail to answer, and creates nothing when none fits' {
        $arm = $global:GovernTestArm
        $arm.GatewayLocations = @('regiona', 'regionb', 'regiond')
        $arm.Offers['regiona'] = @(New-ModelOffer 'gpt-5-mini' '2025-08-07')
        $arm.Usages['regionb'] = @(New-Usage 'gpt-5-mini' 20)
        $arm.ModelStatus['regiond'] = 400
        $script:Inputs.PreferredLocation = 'regiona,regionb,regionc,regiond'

        Assert-GovernUnavailable (Invoke-GovernHook $script:Inputs) (
            "*'regiona' doesn't offer gpt-5.1*In 'regionb', gpt-5-mini has quota for 20 of at least 30*isn't available in 'regionc'*'regiond' could not be checked*")
        Should -Invoke New-AzResourceGroup -Times 0
        Should -Invoke New-AzResourceGroupDeployment -Times 0
    }

    It 'sizes central deployments for every event participant within the quota left' {
        $global:GovernTestArm.Usages['swedencentral'] = @(
            New-Usage 'gpt-5-mini' 100 10
            New-Usage 'gpt-5.1' 1000 0
            New-Usage 'gpt-5.4' 1000 0
        )
        $ids = @(2..31 | ForEach-Object { New-TestParticipant $_ })
        $script:Inputs.AllowedEntraUserIds = $ids

        $result = Invoke-GovernHook $script:Inputs

        $hub = Get-TestDeployment 'govern-hub'
        $hub.Parameters.capacities['gpt-5-mini'] | Should -Be 90
        $hub.Parameters.capacities['gpt-5.1'] | Should -Be 60
        $hub.Parameters.capacities['gpt-5.4'] | Should -Be 10
        @($result.Warnings | Where-Object { $_ -match 'gpt-5-mini .* gets 90 capacity units instead of 120' }).Count | Should -Be 1
        $hub.Parameters.readerObjectIds | Should -Be $ids
    }

    It 'keeps an existing hub, its region, quota and Reader grants on rerun, and marks it deploying until it is ready again' {
        $first = @(2..14 | ForEach-Object { New-TestParticipant $_ })
        $script:Inputs.AllowedEntraUserIds = $first
        $null = Invoke-GovernHook $script:Inputs

        Mock Get-AzResourceGroup {
            @(@{
                ResourceGroupName = 'rg-govern-hub'; Location = 'westeurope'; Tags = @{ workload = 'govern-it'; 'govern-hub' = 'ready' }
                ResourceId = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-govern-hub'
            })
        }
        Mock Get-AzResource {
            @(
                @{ ResourceType = 'Microsoft.CognitiveServices/accounts'; Name = 'govern-hub-971b030dedf61'; Location = 'westeurope' }
                @{ ResourceType = 'Microsoft.ApiManagement/aigateways'; Name = 'aigw-govern-971b030d'; Location = 'westeurope' }
            )
        } -ParameterFilter { $ResourceGroupName -eq 'rg-govern-hub' }
        Mock Get-AzRoleAssignment {
            @(@{
                Scope = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-govern-hub'
                ObjectId = '00000000-0000-0000-0000-000000000002'
                RoleDefinitionId = '/subscriptions/00000000-0000-0000-0000-000000000001/providers/Microsoft.Authorization/roleDefinitions/acdd72a7-3385-48ef-bd42-f606fba81ae7'
                Condition = $null
            })
        } -ParameterFilter { $Scope -eq '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-govern-hub' }
        $arm = $global:GovernTestArm
        $arm.HubDeployments = @(
            @{ name = 'gpt-5-mini'; sku = @{ name = 'GlobalStandard'; capacity = 52 } }
            @{ name = 'gpt-5.1'; sku = @{ name = 'GlobalStandard'; capacity = 26 } }
            @{ name = 'gpt-5.4'; sku = @{ name = 'GlobalStandard'; capacity = 10 } }
        )
        # The hub's own deployments use all the quota in its region.
        $arm.Usages['westeurope'] = @(New-Usage 'gpt-5-mini' 52 52; New-Usage 'gpt-5.1' 26 26; New-Usage 'gpt-5.4' 10 10)
        $script:Inputs.AllowedEntraUserIds = @((New-TestParticipant 40)) + @($first | Sort-Object -Descending)
        $arm.PiiBlocklistExists = $true
        $submitted = $arm.Deployments.Count
        $logged = $arm.Events.Count

        $result = Invoke-GovernHook $script:Inputs

        $rerunHubs = @($arm.Deployments | Select-Object -Skip $submitted | Where-Object { $_.Name -like 'govern-hub-*' })
        $rerunHubs.Count | Should -Be 1
        $rerunHubs[0].Parameters.attachPiiBlocklist | Should -BeTrue
        $rerun = @($arm.Events | Select-Object -Skip $logged)
        $rerun[0] | Should -Be 'tag:deploying'
        $rerun[1] | Should -BeLike 'deploy:govern-hub-*'
        $rerun[-1] | Should -Be 'tag:ready'
        Should -Invoke Update-AzTag -Times 1 -Exactly -ParameterFilter {
            $Tag['govern-hub'] -eq 'deploying' -and $Tag['govern-event'] -eq 'mh-lab-0testevent0'
        }

        @($result.Warnings | Where-Object { $_ -match "stays in its existing region 'westeurope'" }).Count | Should -Be 1
        Should -Invoke New-AzResourceGroup -Times 1 -Exactly
        $hub = Get-TestDeployment 'govern-hub'
        $hub.Parameters.location | Should -Be 'westeurope'
        $hub.Parameters.capacities['gpt-5-mini'] | Should -Be 52
        $hub.Parameters.readerObjectIds | Should -Not -Contain (New-TestParticipant 2)
        $hub.Parameters.readerObjectIds | Should -Contain (New-TestParticipant 40)
        ($result.Credentials | Where-Object { $_.HackboxCredential.name -eq 'GovernRegion' }).HackboxCredential.value |
            Should -Be 'westeurope'
    }

    It 'first marks a hub that an earlier event left ready as this event''s and deploying, so a failed run leaves it unused' {
        Mock Get-AzResourceGroup {
            @(@{
                ResourceGroupName = 'rg-govern-hub'; Location = 'swedencentral'
                Tags = @{ workload = 'govern-it'; 'govern-event' = 'mh-lab-0earlierevent0'; 'govern-hub' = 'ready' }
                ResourceId = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-govern-hub'
            })
        }
        Mock Get-AzResourceProvider { throw 'Resource provider lookup failed.' }

        Assert-GovernUnavailable (Invoke-GovernHook $script:Inputs) '*Resource provider lookup failed.'
        Should -Invoke Update-AzTag -Times 1 -Exactly
        Should -Invoke Update-AzTag -Times 1 -Exactly -ParameterFilter {
            $ResourceId -eq $script:HubGroupId -and $Operation -eq 'Merge' -and
            $Tag['govern-event'] -eq 'mh-lab-0testevent0' -and $Tag['govern-hub'] -eq 'deploying'
        }
    }

    It 'chooses the region again when an earlier run left the hub resource group empty' {
        Mock Get-AzResourceGroup {
            @(@{
                ResourceGroupName = 'rg-govern-hub'; Location = 'westeurope'; Tags = @{ workload = 'govern-it' }
                ResourceId = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-govern-hub'
            })
        }

        $result = Invoke-GovernHook $script:Inputs

        (Get-TestDeployment 'govern-hub').Parameters.location | Should -Be 'swedencentral'
        Should -Invoke New-AzResourceGroup -Times 0 -ParameterFilter { $Name -eq 'rg-govern-hub' }
        @($global:GovernTestArm.Events | Where-Object { $_ -like 'tag:*' }) | Should -Be @('tag:deploying', 'tag:ready')
        ($result.Credentials | Where-Object { $_.HackboxCredential.name -eq 'GovernRegion' }).HackboxCredential.value |
            Should -Be 'swedencentral'
    }

    It 'converges in one pass on a hub account and PII blocklist that already exist' {
        # What a failed first run plus a manual blocklist deployment leave behind: the account and the blocklist only.
        Mock Get-AzResourceGroup {
            @(@{
                ResourceGroupName = 'rg-govern-hub'; Location = 'swedencentral'; Tags = @{}
                ResourceId = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-govern-hub'
            })
        }
        Mock Get-AzResource {
            @(@{ ResourceType = 'Microsoft.CognitiveServices/accounts'; Name = 'govern-hub-971b030dedf61'; Location = 'swedencentral' })
        } -ParameterFilter { $ResourceGroupName -eq 'rg-govern-hub' }
        $global:GovernTestArm.PiiBlocklistExists = $true
        $global:GovernTestArm.HubDeployments = @()

        $result = Invoke-GovernHook $script:Inputs

        $hubs = @(Get-HubDeployment)
        $hubs.Count | Should -Be 1
        $hubs[0].Name | Should -Match '^govern-hub-\d{14}$'
        $hubs[0].Parameters.attachPiiBlocklist | Should -BeTrue
        $hubs[0].Parameters.hubAccountName | Should -Be 'govern-hub-971b030dedf61'
        $hubs[0].Parameters.location | Should -Be 'swedencentral'
        Should -Invoke New-AzResourceGroup -Times 0 -ParameterFilter { $Name -eq 'rg-govern-hub' }
        $result.Credentials.Count | Should -Be 7
        $global:GovernTestArm.Unexpected | Should -BeNullOrEmpty
    }

    It 'reports every preflight error with its nested details and submits nothing when validation fails' {
        Mock Test-AzResourceGroupDeployment {
            # Az writes all validation errors as one list object.
            , [Collections.Generic.List[object]]@(
                New-ArmError 'InvalidTemplateDeployment' 'The template deployment is not valid according to the validation procedure.' @(
                    New-ArmError 'BadRequest' 'Resource has invalid blocklist reference: One or more of blocklists referenced in this policy are invalid' @(
                        New-ArmError 'InvalidBlocklist' 'govern-pii-patterns does not exist.'
                    )
                )
            )
        } -ParameterFilter { $TemplateFile -like '*govern-hub.bicep' }
        $result = Invoke-GovernHook $script:Inputs

        Assert-GovernUnavailable $result "*in 'rg-govern-hub' failed preflight validation: InvalidTemplateDeployment: The template deployment is not valid*| > BadRequest: Resource has invalid blocklist reference: One or more of blocklists referenced in this policy are invalid | > > InvalidBlocklist: govern-pii-patterns does not exist."
        Should -Invoke New-AzResourceGroupDeployment -Times 0
    }

    It 'reports the errors from the job error stream when Azure rejects a submitted deployment' {
        # As Az's long-running job records a rejected submission: in its own error stream, with no child jobs or reason.
        Mock New-AzResourceGroupDeployment {
            $errors = [Management.Automation.PSDataCollection[Management.Automation.ErrorRecord]]::new()
            $errors.Add([Management.Automation.ErrorRecord]::new([Exception]::new(
                "Error: Code=InvalidTemplateDeployment; Message=Resource has invalid blocklist reference`r`n"), 'Job', 'InvalidOperation', $null))
            $errors.Add([Management.Automation.ErrorRecord]::new([InvalidOperationException]::new(
                'Template validation failed.'), 'Job', 'InvalidOperation', $null))
            [pscustomobject]@{
                State = 'Failed'
                JobStateInfo = [pscustomobject]@{ State = 'Failed'; Reason = $null }
                Error = $errors
                ChildJobs = [Collections.Generic.List[object]]::new()
            }
        } -ParameterFilter { $TemplateFile -like '*govern-hub.bicep' }
        Mock Get-AzResourceGroupDeployment { throw "Deployment '$Name' could not be found." } -ParameterFilter { $Name -like 'govern-hub-*' }

        Assert-GovernUnavailable (Invoke-GovernHook $script:Inputs) (
            "*in 'rg-govern-hub' was not accepted: Error: Code=InvalidTemplateDeployment; Message=Resource has invalid blocklist reference | Template validation failed.")
    }

    It 'publishes nothing and names the failed operation when the hub deployment fails' {
        $global:GovernTestArm.DeploymentState['govern-hub-'] = 'Failed'
        Mock Get-AzResourceGroupDeploymentOperation {
            @(@{
                ProvisioningState = 'Failed'
                TargetResource = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-govern-hub/providers/Microsoft.ApiManagement/aigateways/aigw-govern-971b030d'
                StatusMessage = 'GatewayQuotaExceeded'
            })
        }
        Assert-GovernUnavailable (Invoke-GovernHook $script:Inputs) '*ended as Failed*aigateways/aigw-govern-971b030d: GatewayQuotaExceeded*'
        @($global:GovernTestArm.Deployments | Where-Object { $_.Name -like 'govern-telemetry-*' }).Count | Should -Be 0
    }

    It 'turns an unexpected error anywhere into the same warning' {
        Mock Get-AzResourceProvider { throw 'Resource provider lookup failed.' }

        Assert-GovernUnavailable (Invoke-GovernHook $script:Inputs) '*Resource provider lookup failed.'
        Should -Invoke New-AzResourceGroup -Times 0
    }

    It 'warns instead of failing the event when govern-deploy.ps1 <Problem>' -ForEach @(
        @{ Problem = 'is missing'; Body = $null; Reason = "*govern-deploy.ps1*" }
        @{ Problem = 'fails after emitting a value'; Body = "@{ HackboxCredential = @{ name = 'GovernGatewayName'; value = 'partial' } }`nthrow 'Telemetry failed.'"; Reason = 'Telemetry failed.' }
        @{ Problem = "doesn't parse"; Body = 'function {'; Reason = '*' }
    ) {
        $folder = New-GovernHookCopy 'broken'
        Remove-Item (Join-Path $folder 'govern-deploy.ps1')
        if ($Body) { Set-Content -LiteralPath (Join-Path $folder 'govern-deploy.ps1') -Value $Body }

        Assert-GovernUnavailable (Invoke-GovernHook $script:Inputs (Join-Path $folder 'global-event-deploy.ps1')) $Reason
    }

    It 'deploys the hub once, without the PII blocklist, when govern-pii.json switches the PII guardrail off' {
        $folder = New-GovernHookCopy 'no-pii'
        $settings = Get-Content (Join-Path $folder 'govern-pii.json') -Raw | ConvertFrom-Json -AsHashtable
        $settings.enabled = $false
        $settings | ConvertTo-Json -Depth 5 | Set-Content (Join-Path $folder 'govern-pii.json')

        $result = Invoke-GovernHook $script:Inputs (Join-Path $folder 'global-event-deploy.ps1')

        $hubs = @(Get-HubDeployment)
        $hubs.Count | Should -Be 1
        $hubs[0].Parameters.attachPiiBlocklist | Should -BeFalse
        Should -Invoke Invoke-AzRestMethod -Times 0 -ParameterFilter { $Path -like '*raiBlocklists*' }
        $result.Credentials.Count | Should -Be 7
        $global:GovernTestArm.Unexpected | Should -BeNullOrEmpty
    }

    It 'makes the Az deployment doubles reject a SecureString anywhere in the parameters, as Az.Resources does' {
        $secret = [securestring]::new()
        $secret.AppendChar('x')
        foreach ($parameters in @(
            @{ supportCasesGatewayKey = $secret }
            @{ supportCasesGatewayKey = [psobject]$secret }
            @{ capacities = [ordered]@{ 'gpt-5-mini' = @(30, [psobject]$secret) } }
            @{ projects = [object[]]@(@{ environmentId = 'dev'; principalId = $secret }) }
        )) {
            { Test-AzResourceGroupDeployment -ResourceGroupName 'rg' -TemplateFile 'x.bicep' -TemplateParameterObject $parameters } |
                Should -Throw 'Unable to serialize secure string value*'
            { New-AzResourceGroupDeployment -Name 'x' -ResourceGroupName 'rg' -TemplateFile 'x.bicep' -TemplateParameterObject $parameters } |
                Should -Throw 'Unable to serialize secure string value*'
        }
        $global:GovernTestArm.Deployments.Count | Should -Be 0
        { Test-AzResourceGroupDeployment -ResourceGroupName 'rg' -TemplateFile 'x.bicep' -TemplateParameterObject @{
            supportCasesGatewayKey = 'plain'; attachPiiBlocklist = $true; capacities = [ordered]@{ 'gpt-5-mini' = 30 }; ids = @('a', 'b')
        } } | Should -Not -Throw
    }

    It 'uses one random plain-string key for both hub passes when the stable password helper is unavailable' {
        Mock New-MhhStablePassword { throw 'New-MhhStablePassword is not available in this hook.' }

        $result = Invoke-GovernHook $script:Inputs

        @($result.Warnings | Where-Object { $_ -match 'stable support cases key is unavailable' }).Count | Should -Be 1
        $hubs = @(Get-HubDeployment)
        $hubs.Count | Should -Be 2
        $key = $hubs[0].Parameters.supportCasesGatewayKey
        $key | Should -BeOfType [string]
        $key | Should -MatchExactly '^[0-9A-F]{48}$'
        $hubs[1].Parameters.supportCasesGatewayKey | Should -BeExactly $key
        ($result.Messages -join "`n") | Should -Not -Match $key
        $result.Credentials.Count | Should -Be 7
    }

    It 'still publishes the hub values when telemetry cannot be configured' {
        $global:GovernTestArm.ComponentStatus = 500

        $result = Invoke-GovernHook $script:Inputs

        $result.Credentials.Count | Should -Be 7
        $global:GovernTestArm.Events[-1] | Should -Be 'tag:ready' -Because 'telemetry is optional'
        @($result.Warnings | Where-Object { $_ -match 'telemetry was not configured' }).Count | Should -Be 1
        Should -Invoke New-AzRoleAssignment -Times 0
        @($global:GovernTestArm.Deployments | Where-Object { $_.Name -like 'govern-telemetry-*' }).Count | Should -Be 0
    }
}


Describe 'Govern it templates' {
    BeforeAll {
        $script:Templates = @{}
        foreach ($name in 'govern-hub', 'govern-project-connections', 'govern-environment', 'govern-gateway-roles', 'govern-telemetry') {
            $compiled = Join-Path $TestDrive "$name.json"
            & az bicep build --file (Join-Path $script:LabAutomation "$name.bicep") --outfile $compiled --only-show-errors 2>$null
            if ($LASTEXITCODE -ne 0) { throw "Bicep compilation of $name failed" }
            $script:Templates[$name] = @{ Text = Get-Content $compiled -Raw; Arm = Get-Content $compiled -Raw | ConvertFrom-Json -AsHashtable }
        }
        $script:Catalog = Get-Content (Join-Path $script:LabAutomation 'govern-catalog.json') -Raw | ConvertFrom-Json -AsHashtable
        $script:Environments = @{}
        foreach ($environment in $script:Catalog.environments) { $script:Environments[$environment.id] = $environment }
        function Get-TemplateResource([string]$Template, [string]$Type) {
            @($script:Templates[$Template].Arm.resources | Where-Object { $_.type -eq $Type })
        }
        function Get-RoleGrant($Arm) {
            foreach ($resource in @($Arm.resources)) {
                if ($resource.type -eq 'Microsoft.Authorization/roleAssignments') {
                    $role = $resource.properties.roleDefinitionId
                    if ($role -match "^\[variables\('([^']+)'\)\]$") { $role = $Arm.variables[$Matches[1]] }
                    [pscustomobject]@{
                        Role = [regex]::Match($role, '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}').Value
                        Principal = $resource.properties.principalId
                        PrincipalType = $resource.properties.principalType
                        Scope = if ($resource.ContainsKey('scope')) { $resource.scope } else { '' }
                        Copy = if ($resource.ContainsKey('copy')) { $resource.copy } else { $null }
                    }
                }
                if ($resource.type -eq 'Microsoft.Resources/deployments' -and $resource.properties['template']) {
                    Get-RoleGrant $resource.properties.template
                }
            }
        }
        function Get-GovernRoleGrant([string]$Template) { Get-RoleGrant $script:Templates[$Template].Arm }
    }

    It 'gives participants Reader on the hub resource group only, and project identities only alias- and server-scoped roles' {
        $reader = 'acdd72a7-3385-48ef-bd42-f606fba81ae7'
        $hubUsers = @(Get-GovernRoleGrant 'govern-hub' | Where-Object PrincipalType -eq 'User')
        $hubUsers.Count | Should -Be 1
        $hubUsers[0].Role | Should -Be $reader
        $hubUsers[0].Scope | Should -BeNullOrEmpty -Because 'Reader applies to the hub resource group, not the subscription'
        $hubUsers[0].Copy['count'] | Should -Match 'readerObjectIds'

        # deploy-lab.ps1 gets no participant into the template that connects dev and prod, and it grants no user anything,
        # so no participant gets a role in another participant's resource group or at subscription scope.
        @($script:Templates['govern-environment'].Arm.parameters.Keys | Sort-Object) |
            Should -Be @('gatewayId', 'gatewayLocation', 'gatewayName', 'gatewayUrl', 'hubResourceGroupName', 'hubSubscriptionId', 'projects')
        # The connections stay in the participant's projects; only the role assignments go to the hub, in its subscription.
        $modules = @($script:Templates['govern-environment'].Arm.resources)
        $connectionModules = @($modules | Where-Object { $_.name -like '*govern-connections-*' })
        $connectionModules.Count | Should -Be 1
        $connectionModules[0].Keys | Should -Not -Contain 'subscriptionId'
        $connectionModules[0].Keys | Should -Not -Contain 'resourceGroup'
        $accessModules = @($modules | Where-Object { $_.name -like '*govern-access-*' })
        $accessModules.Count | Should -Be 1
        $accessModules[0].subscriptionId | Should -BeExactly "[parameters('hubSubscriptionId')]"
        $accessModules[0].resourceGroup | Should -BeExactly "[parameters('hubResourceGroupName')]"
        @(Get-GovernRoleGrant 'govern-project-connections').Count | Should -Be 0
        $projectGrants = @(Get-GovernRoleGrant 'govern-environment')
        $projectGrants.Count | Should -Be 2
        foreach ($grant in $projectGrants) {
            $grant.PrincipalType | Should -Be 'ServicePrincipal'
            $grant.Scope | Should -Match 'aigateways/workspaces/(aliases|toolServers)'
        }
        $models = $projectGrants | Where-Object Role -eq 'a6b68e3d-a1f0-4c60-8678-237c050cf4ea'
        $models.Copy['count'] | Should -Match 'aliasNames'
        $tools = $projectGrants | Where-Object Role -eq 'dce03f8d-857f-4e40-a90d-67770fa6ecd2'
        $tools.Copy['count'] | Should -Match 'toolServerNames'
        # The platform project's identity gets the same kind of roles, inside the hub.
        @(Get-GovernRoleGrant 'govern-hub' | Where-Object { $_.Role -in 'a6b68e3d-a1f0-4c60-8678-237c050cf4ea', 'dce03f8d-857f-4e40-a90d-67770fa6ecd2' }).Count |
            Should -Be 2

        $privileged = @('8e3af657-a8ff-443c-a75c-2fe8c4bcb635', 'b24988ac-6180-42a0-ab88-20f7382dd24c',
            '18d7d88d-d35e-4fb5-a5c3-7773c20a72d9', 'f58310d9-a9f6-439a-9e8d-f62e7b41a168', '53ca6127-db72-4b80-b1b0-d745d6d5456d')
        foreach ($template in $script:Templates.Keys) {
            # Foundry User on the hub would let a caller reach the central models without the gateway; only the gateway has it.
            $grants = @(Get-GovernRoleGrant $template | Where-Object { $_.Role -in $privileged })
            if ($template -eq 'govern-hub') {
                $grants.Count | Should -Be 1
                $grants[0].Role | Should -Be '53ca6127-db72-4b80-b1b0-d745d6d5456d'
                $grants[0].Principal | Should -Match 'gateway'
            } else {
                $grants.Count | Should -Be 0 -Because $template
            }
        }
    }

    It 'lets dev and prod call only their own aliases and MCP servers, and keeps the full catalogue to the platform project' {
        $dev = $script:Environments['dev']
        $prod = $script:Environments['prod']
        $platform = $script:Environments['platform']
        $dev.aliases | Should -Be @('dev-chat', 'budget-chat')
        $dev.toolServers | Should -Be @('cases-dev', 'learn')
        $prod.aliases | Should -Be @('prod-chat')
        $prod.toolServers | Should -Be @('cases-prod') -Because 'production gets no external MCP server'
        # Each project sees an alias it can't call, so participants watch the gateway refuse it.
        $dev.visibleAliases | Should -Contain 'prod-chat'
        $prod.visibleAliases | Should -Contain 'premium-chat'
        $aliases = @($script:Catalog.aliases.name)
        $servers = @($script:Catalog.toolServers.name)
        $platform.aliases | Should -Be $aliases
        $platform.toolServers | Should -Be @('cases', 'learn')
        foreach ($environment in $script:Catalog.environments) {
            foreach ($alias in $environment.visibleAliases) { $alias | Should -BeIn $aliases }
            foreach ($alias in $environment.aliases) { $alias | Should -BeIn $environment.visibleAliases }
            foreach ($server in $environment.toolServers) { $server | Should -BeIn $servers }
            if ($environment.id -ne 'platform') {
                $environment.aliases | Should -Not -Contain 'premium-chat'
                $environment.toolServers | Should -Not -Contain 'cases' -Because 'the full catalogue is the platform team''s'
            }
        }

        $blocked = @{}
        foreach ($server in $script:Catalog.toolServers) { $blocked[$server.name] = @($server.blockList) }
        $blocked['cases'] | Should -BeNullOrEmpty
        $blocked['cases-dev'] | Should -Be @('support_export_contacts')
        $blocked['cases-prod'] | Should -Be @('support_get_case_contact', 'support_export_contacts')
        $blocked['learn'] | Should -Be @('*code_sample*')
        $toolServers = @(Get-TemplateResource 'govern-hub' 'Microsoft.ApiManagement/aigateways/workspaces/toolServers')
        $toolServers.Count | Should -Be 2
        foreach ($loop in $toolServers) {
            $loop.properties.allowList | Should -Match "variables\('(learnServers|casesServers)'\)\[copyIndex\(\)\]\.allowList"
            $loop.properties.blockList | Should -Match "variables\('(learnServers|casesServers)'\)\[copyIndex\(\)\]\.blockList"
        }

        $connections = @(Get-TemplateResource 'govern-project-connections' 'Microsoft.CognitiveServices/accounts/projects/connections')
        $connections.Count | Should -Be 2
        foreach ($connection in $connections) {
            $connection.properties.authType | Should -Be 'ProjectManagedIdentity'
            $connection.properties.Keys | Should -Not -Contain 'credentials'
        }
        ($connections | Where-Object { $_.properties.category -eq 'ApiManagement' }).properties.audience | Should -Be 'https://azure-api.net/aigateway'
        ($connections | Where-Object { $_.properties.category -eq 'RemoteTool' }).properties.audience | Should -Be 'https://ai.gateway.azure.com'
    }

    It 'names the gateway connections govern-gateway and govern- plus the server, valid and unique in every connected project' {
        # All projects in a Foundry account share one namespace of connection names. Only one project per account gets
        # these connections, and the bootcamp's own connection names start with bootcamp- or lab5-.
        $arm = $script:Templates['govern-project-connections'].Arm
        $arm.variables.modelConnectionName | Should -Be 'govern-gateway'
        $tools = @(Get-TemplateResource 'govern-project-connections' 'Microsoft.CognitiveServices/accounts/projects/connections' |
            Where-Object { $_.properties.category -eq 'RemoteTool' })
        $tools[0].name.Contains("format('govern-{0}', variables('settings').toolServers[copyIndex()])") | Should -BeTrue
        foreach ($environment in $script:Catalog.environments) {
            $names = @('govern-gateway') + @($environment.toolServers | ForEach-Object { "govern-$_" })
            @($names | Sort-Object -Unique).Count | Should -Be $names.Count
            foreach ($name in $names) {
                # LegacyConnectionName, which the 2025-06-01 and 2025-09-01 connections APIs enforce: 3 to 33 characters.
                $name | Should -MatchExactly '^[a-zA-Z0-9][a-zA-Z0-9_-]{2,32}$'
            }
        }
        $core = Get-Content (Join-Path $script:LabAutomation 'foundry-core.bicep') -Raw
        @([regex]::Matches($core, "(?ms)^resource \w+ 'Microsoft\.CognitiveServices/accounts/projects/connections@[^']+' = [^{]*\{\s*parent: \w+\s*name: '([^']+)'") |
            ForEach-Object { $_.Groups[1].Value }) | Should -Not -BeLike 'govern-*'
    }

    It 'puts dev models behind the standard guardrail and production models behind the production guardrail with the PII switch' {
        $hubArm = $script:Templates['govern-hub'].Arm
        $hubArm.variables.standardGuardrailName | Should -Be 'govern-standard-guardrail'
        $hubArm.variables.productionGuardrailName | Should -Be 'govern-production-guardrail'
        $policies = @(Get-TemplateResource 'govern-hub' 'Microsoft.CognitiveServices/accounts/raiPolicies')
        $policies.Count | Should -Be 2
        $standard = $policies | Where-Object { $_.name -match 'standardGuardrailName' }
        $production = $policies | Where-Object { $_.name -match 'productionGuardrailName' }
        $standard.properties.Keys | Should -Not -Contain 'customBlocklists'
        # One switch: govern-pii.json's "enabled" gates the blocklist, its items and the production guardrail's reference.
        $production.properties.customBlocklists |
            Should -BeExactly "[if(and(variables('pii').enabled, parameters('attachPiiBlocklist')), variables('piiBlocklists'), createArray())]"
        $hubArm.parameters.attachPiiBlocklist.defaultValue | Should -BeTrue
        $blocklistResources = @($hubArm.resources | Where-Object { $_.type -like 'Microsoft.CognitiveServices/accounts/raiBlocklists*' })
        $blocklistResources.Count | Should -Be 2
        foreach ($resource in $blocklistResources) { $resource.condition | Should -BeExactly "[variables('pii').enabled]" }

        $deployments = @(Get-TemplateResource 'govern-hub' 'Microsoft.CognitiveServices/accounts/deployments')
        $deployments.Count | Should -Be 1
        $deployments[0].properties.raiPolicyName |
            Should -BeExactly "[if(equals(variables('catalog').models[copyIndex()].guardrail, 'production'), variables('productionGuardrailName'), variables('standardGuardrailName'))]"
        $deployments[0].copy.mode | Should -Be 'serial'
        $deployments[0].copy.batchSize | Should -Be 1
        $guardrails = @{}
        foreach ($model in $script:Catalog.models) { $guardrails[$model.deployment] = $model.guardrail }
        $guardrails['gpt-5-mini'] | Should -Be 'standard'
        $guardrails['gpt-5.1'] | Should -Be 'production'
        $guardrails['gpt-5.4'] | Should -Be 'production'
        $backends = @{}
        foreach ($alias in $script:Catalog.aliases) { $backends[$alias.name] = $guardrails[$alias.backend] }
        foreach ($alias in $script:Environments['dev'].aliases) { $backends[$alias] | Should -Be 'standard' -Because "$alias is a dev alias" }
        foreach ($alias in $script:Environments['prod'].aliases) { $backends[$alias] | Should -Be 'production' -Because "$alias is a prod alias" }

        $settings = Get-Content (Join-Path $script:LabAutomation 'govern-pii.json') -Raw | ConvertFrom-Json
        $settings.enabled | Should -BeTrue
        $settings.blocklistName | Should -Be 'govern-pii-patterns'
        foreach ($sample in 'alex.morgan@northwind.example', '+31 20 555 0134') {
            @($settings.patterns | Where-Object { $sample -match $_.pattern }).Count | Should -Be 1 -Because "$sample is a contact detail"
        }
        'CASE-4101 is open with priority High; see KB-DEX-006.' | Should -Not -Match ($settings.patterns.pattern -join '|')
    }

    It 'sends the backend key only to the support cases server, keeps it secret and never reads keys' {
        $toolServers = @(Get-TemplateResource 'govern-hub' 'Microsoft.ApiManagement/aigateways/workspaces/toolServers')
        $learn = $toolServers | Where-Object { $_.name -match 'learnServers' }
        $cases = $toolServers | Where-Object { $_.name -match 'casesServers' }
        $learn.properties.endpoints[0].namespace | Should -Be 'learn'
        $learn.properties.endpoints[0].Keys | Should -Not -Contain 'authentication'
        $cases.properties.endpoints[0].namespace | Should -Be 'support'
        $cases.properties.endpoints[0].authentication.headers[0].value | Should -Be "[parameters('supportCasesGatewayKey')]"
        $script:Templates['govern-hub'].Arm.parameters.supportCasesGatewayKey.type | Should -Be 'securestring'
        $budget = $script:Catalog.aliases | Where-Object name -eq 'budget-chat'
        $budget.costLimit.period | Should -Be 'hour'
        $script:Templates['govern-telemetry'].Arm.resources[0].properties.payloadCapture | Should -BeFalse
        foreach ($template in $script:Templates.Keys) {
            $script:Templates[$template].Text | Should -Not -Match 'listKeys|listSecrets|listCredentials' -Because $template
            ($script:Templates[$template].Arm.outputs | ConvertTo-Json -Depth 10) | Should -Not -Match 'supportCasesGatewayKey'
        }
    }
}

Describe 'Govern it hub ownership' {
    # One hub per event. This bootcamp places one lab per subscription, so a hub from a per-subscription or
    # per-participant hook would give every participant a gateway and central models of their own.
    BeforeAll {
        $script:HubOnly = @('govern-hub.bicep', 'govern-telemetry.bicep', 'govern-deploy.ps1', 'global-event-deploy.ps1')
    }

    It 'deploys the hub only from the event hook, once per event' {
        $defaults = Get-Content (Join-Path $script:LabAutomation 'lab-defaults.json') -Raw | ConvertFrom-Json -AsHashtable
        $defaults.estimatedGlobalDeploymentDailyCostsUsd | Should -BeGreaterThan 5 -Because 'MicroHack skips the event hook at 5 or less'
        Get-ScriptString (Join-Path $script:LabAutomation 'global-event-deploy.ps1') | Should -Contain 'govern-deploy.ps1'
        $shared = Join-Path $script:LabAutomation 'shared-deploy-lab.ps1'
        if (Test-Path $shared) {
            $strings = Get-ScriptString $shared
            foreach ($hubOnly in $script:HubOnly) {
                @($strings | Where-Object { $_ -like "*$hubOnly*" }) | Should -BeNullOrEmpty -Because 'the per-subscription hook must not deploy the hub'
            }
        } else {
            $defaults.Keys | Should -Not -Contain 'estimatedSharedDeploymentDailyCostsUsd'
        }
        $body = Join-Path $script:LabAutomation 'govern-deploy.ps1'
        foreach ($template in 'govern-hub.bicep', 'govern-telemetry.bicep') { Get-ScriptString $body | Should -Contain $template }
        @(Get-ScriptCommand $body | ForEach-Object { $_.GetCommandName() }) | Should -Contain 'Get-GovernHubName'
    }

    It 'never deploys hub resources from <File>, which runs per participant' -ForEach @(
        @{ File = 'deploy-lab.ps1' }
        @{ File = 'provision-govern.ps1' }
    ) {
        $strings = Get-ScriptString (Join-Path $script:LabAutomation $File)
        foreach ($hubOnly in $script:HubOnly) {
            @($strings | Where-Object { $_ -like "*$hubOnly*" }) | Should -BeNullOrEmpty -Because "$File must not run $hubOnly"
        }
    }

    It 'only reads the hub when it connects dev and prod, and adds only connections and role assignments' {
        $commands = @(Get-ScriptCommand (Join-Path $script:LabAutomation 'provision-govern.ps1'))
        $names = @($commands | ForEach-Object { $_.GetCommandName() })
        foreach ($writer in 'New-AzResourceGroup', 'Update-AzTag', 'New-AzRoleAssignment', 'Remove-AzRoleAssignment', 'New-AzResource',
            'Set-AzResource', 'Remove-AzResource', 'Remove-AzResourceGroup') {
            $names | Should -Not -Contain $writer
        }
        $rest = @($commands | Where-Object { $_.GetCommandName() -eq 'Invoke-AzRestMethod' } | ForEach-Object {
            $elements = @($_.CommandElements)
            $arguments = @{}
            for ($i = 0; $i -lt $elements.Count - 1; $i++) {
                if ($elements[$i] -is [Management.Automation.Language.CommandParameterAst]) {
                    $arguments[$elements[$i].ParameterName] = $elements[$i + 1].Extent.Text
                }
            }
            [pscustomobject]@{ Method = $arguments['Method']; Path = $arguments['Path'] }
        })
        @($rest | Where-Object Method -eq 'GET').Count | Should -BeGreaterThan 0
        # A Resource Graph query reads, though it is sent as a POST. It is the only call that isn't a GET.
        $others = @($rest | Where-Object Method -ne 'GET')
        $others.Count | Should -Be 1
        $others[0].Method | Should -Be 'POST'
        $others[0].Path | Should -BeExactly "'/providers/Microsoft.ResourceGraph/resources?api-version=2022-10-01'"
        $deployments = @($commands | Where-Object { $_.GetCommandName() -eq 'New-AzResourceGroupDeployment' })
        $deployments.Count | Should -Be 1
        $deployments[0].Extent.Text | Should -Match "'govern-environment\.bicep'"
        $deployments[0].Extent.Text | Should -Match '-ResourceGroupName \$ResourceGroupName'

        $types = @(Get-NestedResource (Build-GovernTemplate 'govern-environment') | ForEach-Object { $_.type } | Sort-Object -Unique)
        $types | Should -Be @('Microsoft.Authorization/roleAssignments', 'Microsoft.CognitiveServices/accounts/projects/connections',
            'Microsoft.Resources/deployments')
    }
}
