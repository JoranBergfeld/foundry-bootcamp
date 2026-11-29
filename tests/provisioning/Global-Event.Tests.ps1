BeforeAll {
    $script:LabAutomation = Join-Path $PSScriptRoot '..\..\labautomation'
    $script:Hook = Join-Path $script:LabAutomation 'global-event-deploy.ps1'
    $script:Subscription = '00000000-0000-0000-0000-000000000001'
    $script:GatewayPrincipal = '00000000-0000-0000-0000-0000000000aa'
    $script:Dcr = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/ai_appi_managed/providers/Microsoft.Insights/dataCollectionRules/appi-dcr'

    function Update-MhhToken {}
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
    function Get-MhhLabUser { param([string[]]$UserId) }
    function New-AzResourceGroupDeployment {
        param($Name, $ResourceGroupName, $TemplateFile, $TemplateParameterObject, $Mode, [switch]$AsJob)
    }
    function Get-AzResourceGroupDeployment { [CmdletBinding()] param($ResourceGroupName, $Name) }
    function Get-AzResourceGroupDeploymentOperation { [CmdletBinding()] param($ResourceGroupName, $DeploymentName) }
    function Test-AzResourceGroupDeployment { param($ResourceGroupName, $TemplateFile, $TemplateParameterObject, $Mode) }

    function New-TestParticipant([int]$Index) { '00000000-0000-0000-0000-{0:D12}' -f $Index }
    # The same rule as the Get-MhhLabUser double in Deploy-Lab.Tests.ps1: ...-000000000002 is labuser-0002.
    function New-TestLabUser([string]$UserId) {
        $number = $UserId.Substring($UserId.Length - 4)
        [pscustomobject]@{ Id = $UserId; UserPrincipalName = "labuser-$number@contoso.example"; ShortName = "labuser-$number" }
    }
    function New-ArmResponse($Value, [int]$StatusCode = 200) {
        [pscustomobject]@{ StatusCode = $StatusCode; Content = (ConvertTo-Json -InputObject $Value -Depth 20 -Compress) }
    }
    function New-ModelOffer([string]$Name, [string]$Version) {
        @{ kind = 'OpenAI'; model = @{ format = 'OpenAI'; name = $Name; version = $Version; skus = @(@{ name = 'GlobalStandard' }) } }
    }
    function New-Usage([string]$Model, [double]$Limit, [double]$Current = 0) {
        @{ name = @{ value = "OpenAI.GlobalStandard.$Model" }; limit = $Limit; currentValue = $Current }
    }
    function Invoke-GovernHook([hashtable]$Inputs) {
        $output = @(& $script:Hook @Inputs 3>&1 6>&1)
        @{
            Credentials = @($output | Where-Object { $_ -is [hashtable] })
            Warnings = @($output | Where-Object { $_ -is [Management.Automation.WarningRecord] } | ForEach-Object Message)
            Messages = @($output | Where-Object {
                $_ -is [Management.Automation.WarningRecord] -or $_ -is [Management.Automation.InformationRecord]
            } | ForEach-Object { "$_" })
        }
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
    function Get-SpokePlacement($Deployment) {
        $placement = @{}
        for ($i = 0; $i -lt $Deployment.Parameters.accountNames.Count; $i++) {
            foreach ($participant in @($Deployment.Parameters.buckets[$i])) {
                $placement[$participant.objectId] = $Deployment.Parameters.accountNames[$i]
            }
        }
        $placement
    }
}

Describe 'Govern it global event hook' {
    BeforeEach {
        $catalog = Get-Content (Join-Path $script:LabAutomation 'govern-catalog.json') -Raw | ConvertFrom-Json -AsHashtable
        $global:GovernTestArm = @{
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
                appInsightsId = "/subscriptions/$script:Subscription/resourceGroups/rg-govern-hub/providers/Microsoft.Insights/components/appi-govern-971b030dedf61"
            }
            Deployments = [Collections.Generic.List[object]]::new()
            Unexpected = [Collections.Generic.List[string]]::new()
        }
        $script:Inputs = @{
            SubscriptionId = $script:Subscription
            PreferredLocation = @('swedencentral')
            AllowedEntraUserIds = @((New-TestParticipant 2), (New-TestParticipant 3))
        }

        Mock Update-MhhToken {}
        Mock Start-Sleep {}
        Mock Get-MhhLabUser { New-TestLabUser "$UserId" }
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
        Mock Update-AzTag {}
        Mock Get-AzResource { @() }
        Mock Get-AzRoleAssignment { @() }
        Mock New-AzRoleAssignment {}
        Mock New-MhhStablePassword {
            $plain = 'Stable0HrToolsKey0For0The0Tests0'
            if (-not $AsSecureString) { return $plain }
            $key = [securestring]::new()
            foreach ($character in $plain.ToCharArray()) { $key.AppendChar($character) }
            $key
        }
        Mock New-AzResourceGroupDeployment {
            Assert-ArmSerializable $TemplateParameterObject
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

    It 'rejects <Problem> before it changes anything in Azure' -ForEach @(
        @{ Problem = 'regions that are all blank'; Override = @{ PreferredLocation = @(' , ') }; Message = '*PreferredLocation must contain*' }
        @{ Problem = 'an empty participant list'; Override = @{ AllowedEntraUserIds = @() }; Message = '*AllowedEntraUserIds must contain*' }
        @{ Problem = 'a participant that is not an object ID'; Override = @{ AllowedEntraUserIds = @('someone@contoso.example') }; Message = '*Entra object IDs (GUIDs)*' }
    ) {
        foreach ($key in $Override.Keys) { $script:Inputs[$key] = $Override[$key] }
        { & $script:Hook @script:Inputs 6>$null } | Should -Throw $Message
        Should -Invoke Update-MhhToken -Times 0
        Should -Invoke New-AzResourceGroup -Times 0
    }

    It 'refuses to run in another subscription than the platform context' {
        Mock Get-AzContext { @{ Subscription = @{ Id = '00000000-0000-0000-0000-000000000009' } } }
        { & $script:Hook @script:Inputs 6>$null } | Should -Throw '*authenticated subscription must match*'
        Should -Invoke New-AzResourceGroup -Times 0
        Should -Invoke New-AzResourceGroupDeployment -Times 0
    }

    It 'stops before it deploys anything when a participant''s lab user <Problem>' -ForEach @(
        @{ Problem = "can't be looked up"; Case = 'throws'; Message = '*was not found in Entra ID*' }
        @{ Problem = 'is missing'; Case = 'missing'; Message = "*didn't return exactly one lab user*" }
        @{ Problem = 'has no short name'; Case = 'blank'; Message = '*returned no ShortName*' }
    ) {
        switch ($Case) {
            'throws' {
                Mock Get-MhhLabUser { throw "Lab user $UserId was not found in Entra ID." } -ParameterFilter {
                    $UserId -eq '00000000-0000-0000-0000-000000000003'
                }
            }
            'missing' { Mock Get-MhhLabUser {} -ParameterFilter { $UserId -eq '00000000-0000-0000-0000-000000000003' } }
            'blank' {
                Mock Get-MhhLabUser { [pscustomobject]@{ Id = "$UserId"; UserPrincipalName = 'someone@contoso.example'; ShortName = '' } } -ParameterFilter {
                    $UserId -eq '00000000-0000-0000-0000-000000000003'
                }
            }
        }

        { & $script:Hook @script:Inputs 3>$null 6>$null } |
            Should -Throw ('*The lab user name of participant 00000000-0000-0000-0000-000000000003 could not be resolved*' + $Message)
        Should -Invoke Get-AzResourceProvider -Times 0
        Should -Invoke New-AzResourceGroup -Times 0
        Should -Invoke Test-AzResourceGroupDeployment -Times 0
        Should -Invoke New-AzResourceGroupDeployment -Times 0
    }

    It 'refuses to deploy when two lab users would share projects, and names both' {
        # The same UPN local part in two domains, such as jordan@contoso.example and jordan@fabrikam.example.
        Mock Get-MhhLabUser { [pscustomobject]@{ Id = "$UserId"; UserPrincipalName = 'jordan@contoso.example'; ShortName = 'jordan' } }

        { & $script:Hook @script:Inputs 3>$null 6>$null } |
            Should -Throw '*these lab users would share them: hr-jordan, eng-jordan for jordan (00000000-0000-0000-0000-000000000002) and jordan (00000000-0000-0000-0000-000000000003). Give them distinct lab user names.'
        Should -Invoke Get-AzResourceProvider -Times 0
        Should -Invoke New-AzResourceGroupDeployment -Times 0
    }

    It 'builds the hub and both team projects per participant, then publishes only public hub values' {
        $global:GovernTestArm.GatewayLocations = @('Sweden Central')
        $script:Inputs.PreferredLocation = @('northeurope,swedencentral')

        $result = Invoke-GovernHook $script:Inputs

        @($result.Warnings | Where-Object { $_ -match "Azure AI Gateway isn't available in 'northeurope'" }).Count | Should -Be 1
        Should -Invoke New-AzResourceGroup -Times 1 -Exactly -ParameterFilter {
            $Name -eq 'rg-govern-hub' -and $Location -eq 'swedencentral'
        }
        Should -Invoke New-AzResourceGroup -Times 1 -Exactly -ParameterFilter {
            $Name -eq 'rg-govern-spokes' -and $Location -eq 'swedencentral' -and $Tag['govern-spoke-accounts'] -eq '1'
        }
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
        $hub.Parameters.hrToolsGatewayKey | Should -BeExactly 'Stable0HrToolsKey0For0The0Tests0'
        Should -Invoke New-MhhStablePassword -Times 1 -Exactly -ParameterFilter { -not $AsSecureString -and $Length -ge 16 }
        $result.Messages.Count | Should -BeGreaterThan 0
        ($result.Messages -join "`n") | Should -Not -Match 'Stable0HrToolsKey'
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

        $spokes = Get-TestDeployment 'govern-spokes'
        $spokes.ResourceGroupName | Should -Be 'rg-govern-spokes'
        $spokes.Parameters.gatewayUrl | Should -Be 'https://aigw-govern-971b030d.gateway.example'
        $spokes.Parameters.accountNames | Should -Be @('govern-spoke-00-971b030dedf61')
        $participant = @($spokes.Parameters.buckets[0]) | Where-Object { $_.objectId -eq (New-TestParticipant 2) }
        # Pinned: with the same Get-MhhLabUser double, deploy-lab.ps1 publishes these names to the same participant
        # (Deploy-Lab.Tests.ps1).
        $participant.projects.hr | Should -BeExactly 'hr-labuser-0002'
        $participant.projects.engineering | Should -BeExactly 'eng-labuser-0002'
        $participant.labUserName | Should -BeExactly 'labuser-0002'
        @($spokes.Parameters.buckets[0]).Count | Should -Be 2
        Should -Invoke Get-MhhLabUser -Times 2 -Exactly
        Should -Invoke Get-MhhLabUser -Times 1 -Exactly -ParameterFilter { $UserId -eq '00000000-0000-0000-0000-000000000002' }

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
        @($values.Keys) | Should -Be @('GovernGatewayName', 'GovernGatewayUrl', 'GovernHubSubscriptionId',
            'GovernHubResourceGroup', 'GovernCentralFoundryName', 'GovernRegion')
        $values.GovernGatewayUrl | Should -Be 'https://aigw-govern-971b030d.gateway.example'
        $values.GovernHubResourceGroup | Should -Be 'rg-govern-hub'
        $values.GovernRegion | Should -Be 'swedencentral'
        foreach ($name in $values.Keys) {
            $name | Should -Not -BeIn @('Resource Group Name', 'Subscription ID')
            $name | Should -Not -BeLike 'Entra ID*'
            $name | Should -Not -BeLike 'Portal URL*'
            $values[$name] | Should -BeOfType [string]
            $values[$name] | Should -Not -Match 'Stable0HrToolsKey'
        }
        $global:GovernTestArm.Unexpected | Should -BeNullOrEmpty
    }

    It 'skips regions without the gateway, the models or enough quota, or that fail to answer, and creates nothing when none fits' {
        $arm = $global:GovernTestArm
        $arm.GatewayLocations = @('regiona', 'regionb', 'regiond')
        $arm.Offers['regiona'] = @(New-ModelOffer 'gpt-5-mini' '2025-08-07')
        $arm.Usages['regionb'] = @(New-Usage 'gpt-5-mini' 20)
        $arm.ModelStatus['regiond'] = 400
        $script:Inputs.PreferredLocation = @('regiona', 'regionb', 'regionc', 'regiond')

        { & $script:Hook @script:Inputs 3>$null 6>$null } |
            Should -Throw "*'regiona' doesn't offer gpt-5.1*In 'regionb', gpt-5-mini has quota for 20 of at least 30*isn't available in 'regionc'*'regiond' could not be checked*"
        Should -Invoke New-AzResourceGroup -Times 0
        Should -Invoke New-AzResourceGroupDeployment -Times 0
    }

    It 'sizes central deployments for the room within the quota left and spreads participants over spoke accounts' {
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
        $placement = Get-SpokePlacement (Get-TestDeployment 'govern-spokes')
        @((Get-TestDeployment 'govern-spokes').Parameters.accountNames).Count | Should -Be 3
        @($placement.Keys | Sort-Object) | Should -Be @($ids | Sort-Object)
    }

    It 'keeps an existing hub, its quota, its spoke layout and existing Reader grants on rerun' {
        $first = @(2..14 | ForEach-Object { New-TestParticipant $_ })
        $script:Inputs.AllowedEntraUserIds = $first
        $null = Invoke-GovernHook $script:Inputs
        $before = Get-SpokePlacement (Get-TestDeployment 'govern-spokes')
        @((Get-TestDeployment 'govern-spokes').Parameters.accountNames).Count | Should -Be 2

        Mock Get-AzResourceGroup {
            @(
                @{
                    ResourceGroupName = 'rg-govern-hub'; Location = 'westeurope'; Tags = @{ workload = 'govern-it' }
                    ResourceId = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-govern-hub'
                }
                @{
                    ResourceGroupName = 'rg-govern-spokes'; Location = 'westeurope'
                    Tags = @{ workload = 'govern-it'; 'govern-spoke-accounts' = '2' }
                    ResourceId = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-govern-spokes'
                }
            )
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

        $result = Invoke-GovernHook $script:Inputs

        $rerunHubs = @($arm.Deployments | Select-Object -Skip $submitted | Where-Object { $_.Name -like 'govern-hub-*' })
        $rerunHubs.Count | Should -Be 1
        $rerunHubs[0].Parameters.attachPiiBlocklist | Should -BeTrue

        @($result.Warnings | Where-Object { $_ -match "stays in its existing region 'westeurope'" }).Count | Should -Be 1
        Should -Invoke New-AzResourceGroup -Times 2 -Exactly
        Should -Invoke Update-AzTag -Times 0
        $hub = Get-TestDeployment 'govern-hub'
        $hub.Parameters.location | Should -Be 'westeurope'
        $hub.Parameters.capacities['gpt-5-mini'] | Should -Be 52
        $hub.Parameters.readerObjectIds | Should -Not -Contain (New-TestParticipant 2)
        $hub.Parameters.readerObjectIds | Should -Contain (New-TestParticipant 40)
        $after = Get-SpokePlacement (Get-TestDeployment 'govern-spokes')
        @((Get-TestDeployment 'govern-spokes').Parameters.accountNames).Count | Should -Be 2
        foreach ($id in $first) { $after[$id] | Should -Be $before[$id] -Because "participant $id keeps its spoke account" }
        ($result.Credentials | Where-Object { $_.HackboxCredential.name -eq 'GovernRegion' }).HackboxCredential.value |
            Should -Be 'westeurope'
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
        (Get-TestDeployment 'govern-spokes').Parameters.location | Should -Be 'swedencentral'
        Should -Invoke New-AzResourceGroup -Times 0 -ParameterFilter { $Name -eq 'rg-govern-hub' }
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
        $result.Credentials.Count | Should -Be 6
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
        $published = [Collections.Generic.List[object]]::new()

        { & $script:Hook @script:Inputs 3>$null 6>$null | ForEach-Object { $published.Add($_) } } |
            Should -Throw "*in 'rg-govern-hub' failed preflight validation: InvalidTemplateDeployment: The template deployment is not valid*| > BadRequest: Resource has invalid blocklist reference: One or more of blocklists referenced in this policy are invalid | > > InvalidBlocklist: govern-pii-patterns does not exist."
        Should -Invoke New-AzResourceGroupDeployment -Times 0
        $published.Count | Should -Be 0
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
        $published = [Collections.Generic.List[object]]::new()

        { & $script:Hook @script:Inputs 3>$null 6>$null | ForEach-Object { $published.Add($_) } } |
            Should -Throw "*in 'rg-govern-hub' was not accepted: Error: Code=InvalidTemplateDeployment; Message=Resource has invalid blocklist reference | Template validation failed."
        $published.Count | Should -Be 0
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
        $published = [Collections.Generic.List[object]]::new()

        { & $script:Hook @script:Inputs 3>$null 6>$null | ForEach-Object { $published.Add($_) } } |
            Should -Throw '*ended as Failed*aigateways/aigw-govern-971b030d: GatewayQuotaExceeded*'
        $published.Count | Should -Be 0
        @($global:GovernTestArm.Deployments | Where-Object { $_.Name -like 'govern-spokes-*' }).Count | Should -Be 0
    }

    It 'makes the Az deployment doubles reject a SecureString anywhere in the parameters, as Az.Resources does' {
        $secret = [securestring]::new()
        $secret.AppendChar('x')
        foreach ($parameters in @(
            @{ hrToolsGatewayKey = $secret }
            @{ hrToolsGatewayKey = [psobject]$secret }
            @{ capacities = [ordered]@{ 'gpt-5-mini' = @(30, [psobject]$secret) } }
            @{ buckets = [object[]]@(, [object[]]@(@{ projects = [ordered]@{ hr = $secret } })) }
        )) {
            { Test-AzResourceGroupDeployment -ResourceGroupName 'rg' -TemplateFile 'x.bicep' -TemplateParameterObject $parameters } |
                Should -Throw 'Unable to serialize secure string value*'
            { New-AzResourceGroupDeployment -Name 'x' -ResourceGroupName 'rg' -TemplateFile 'x.bicep' -TemplateParameterObject $parameters } |
                Should -Throw 'Unable to serialize secure string value*'
        }
        $global:GovernTestArm.Deployments.Count | Should -Be 0
        { Test-AzResourceGroupDeployment -ResourceGroupName 'rg' -TemplateFile 'x.bicep' -TemplateParameterObject @{
            hrToolsGatewayKey = 'plain'; attachPiiBlocklist = $true; capacities = [ordered]@{ 'gpt-5-mini' = 30 }; ids = @('a', 'b')
        } } | Should -Not -Throw
    }

    It 'uses one random plain-string key for both hub passes when the stable password helper is unavailable' {
        Mock New-MhhStablePassword { throw 'New-MhhStablePassword is not available in this hook.' }

        $result = Invoke-GovernHook $script:Inputs

        @($result.Warnings | Where-Object { $_ -match 'stable HR tools key is unavailable' }).Count | Should -Be 1
        $hubs = @(Get-HubDeployment)
        $hubs.Count | Should -Be 2
        $key = $hubs[0].Parameters.hrToolsGatewayKey
        $key | Should -BeOfType [string]
        $key | Should -MatchExactly '^[0-9A-F]{48}$'
        $hubs[1].Parameters.hrToolsGatewayKey | Should -BeExactly $key
        ($result.Messages -join "`n") | Should -Not -Match $key
        $result.Credentials.Count | Should -Be 6
    }

    It 'still publishes the hub values when telemetry cannot be configured' {
        $global:GovernTestArm.ComponentStatus = 500

        $result = Invoke-GovernHook $script:Inputs

        $result.Credentials.Count | Should -Be 6
        @($result.Warnings | Where-Object { $_ -match 'telemetry was not configured' }).Count | Should -Be 1
        Should -Invoke New-AzRoleAssignment -Times 0
        @($global:GovernTestArm.Deployments | Where-Object { $_.Name -like 'govern-telemetry-*' }).Count | Should -Be 0
    }
}

Describe 'Govern it templates' {
    BeforeAll {
        $script:Templates = @{}
        foreach ($name in 'govern-hub', 'govern-spoke-account', 'govern-spoke-project', 'govern-gateway-roles', 'govern-telemetry') {
            $compiled = Join-Path $TestDrive "$name.json"
            & az bicep build --file (Join-Path $script:LabAutomation "$name.bicep") --outfile $compiled --only-show-errors 2>$null
            if ($LASTEXITCODE -ne 0) { throw "Bicep compilation of $name failed" }
            $script:Templates[$name] = @{ Text = Get-Content $compiled -Raw; Arm = Get-Content $compiled -Raw | ConvertFrom-Json -AsHashtable }
        }
        $script:Catalog = Get-Content (Join-Path $script:LabAutomation 'govern-catalog.json') -Raw | ConvertFrom-Json -AsHashtable
        function Get-TemplateResource([string]$Template, [string]$Type) {
            @($script:Templates[$Template].Arm.resources | Where-Object { $_.type -eq $Type })
        }
        function Get-GovernRoleGrant([string]$Template) {
            $arm = $script:Templates[$Template].Arm
            foreach ($grant in Get-TemplateResource $Template 'Microsoft.Authorization/roleAssignments') {
                $role = $grant.properties.roleDefinitionId
                if ($role -match "^\[variables\('([^']+)'\)\]$") { $role = $arm.variables[$Matches[1]] }
                [pscustomobject]@{
                    Role = [regex]::Match($role, '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}').Value
                    Principal = $grant.properties.principalId
                    PrincipalType = $grant.properties.principalType
                    Scope = if ($grant.ContainsKey('scope')) { $grant.scope } else { '' }
                    Copy = if ($grant.ContainsKey('copy')) { $grant.copy } else { $null }
                }
            }
        }
    }

    It 'gives participants Reader on the hub and their spoke account and Foundry User on their own projects only' {
        $reader = 'acdd72a7-3385-48ef-bd42-f606fba81ae7'
        $foundryUser = '53ca6127-db72-4b80-b1b0-d745d6d5456d'
        $hubUsers = @(Get-GovernRoleGrant 'govern-hub' | Where-Object PrincipalType -eq 'User')
        $hubUsers.Count | Should -Be 1
        $hubUsers[0].Role | Should -Be $reader
        $hubUsers[0].Scope | Should -BeNullOrEmpty -Because 'Reader applies to the hub resource group'
        $hubUsers[0].Copy['count'] | Should -Match "readerObjectIds"
        $accountUsers = @(Get-GovernRoleGrant 'govern-spoke-account' | Where-Object PrincipalType -eq 'User')
        $accountUsers.Count | Should -Be 1
        $accountUsers[0].Role | Should -Be $reader
        $accountUsers[0].Scope | Should -Match 'Microsoft.CognitiveServices/accounts'
        $projectUsers = @(Get-GovernRoleGrant 'govern-spoke-project' | Where-Object PrincipalType -eq 'User')
        $projectUsers.Count | Should -Be 1
        $projectUsers[0].Role | Should -Be $foundryUser
        $projectUsers[0].Scope | Should -Match 'Microsoft.CognitiveServices/accounts/projects'
        $projectUsers[0].Principal | Should -Match "parameters\('participantObjectId'\)"

        $privileged = @('8e3af657-a8ff-443c-a75c-2fe8c4bcb635', 'b24988ac-6180-42a0-ab88-20f7382dd24c',
            '18d7d88d-d35e-4fb5-a5c3-7773c20a72d9', 'f58310d9-a9f6-439a-9e8d-f62e7b41a168')
        foreach ($template in $script:Templates.Keys) {
            @(Get-GovernRoleGrant $template | Where-Object { $_.Role -in $privileged }).Count | Should -Be 0 -Because $template
        }
        $script:Templates['govern-hub'].Arm.parameters.readerObjectIds.type | Should -Be 'array'
    }

    It 'lets each project identity call only its team aliases and MCP servers' {
        $grants = @(Get-GovernRoleGrant 'govern-gateway-roles')
        $grants.Count | Should -Be 2
        $models = $grants | Where-Object Role -eq 'a6b68e3d-a1f0-4c60-8678-237c050cf4ea'
        $models.Scope | Should -Match 'aigateways/workspaces/aliases'
        $models.Copy['count'] | Should -Match 'aliasNames'
        $tools = $grants | Where-Object Role -eq 'dce03f8d-857f-4e40-a90d-67770fa6ecd2'
        $tools.Scope | Should -Match 'aigateways/workspaces/toolServers'
        $tools.Copy['count'] | Should -Match 'toolServerNames'
        foreach ($grant in $grants) { $grant.PrincipalType | Should -Be 'ServicePrincipal' }

        $aliases = @($script:Catalog.aliases.name)
        $servers = @(Get-TemplateResource 'govern-hub' 'Microsoft.ApiManagement/aigateways/workspaces/toolServers' |
            ForEach-Object { $_.name -replace "^.*'([^']+)'\)\]$", '$1' })
        $servers | Sort-Object | Should -Be @('hr-tools', 'learn')
        foreach ($team in $script:Catalog.teams) {
            $team.aliases | Should -Not -Contain 'premium-chat'
            foreach ($alias in $team.visibleAliases) { $alias | Should -BeIn $aliases }
            foreach ($alias in $team.aliases) { $alias | Should -BeIn $team.visibleAliases }
            foreach ($server in $team.toolServers) { $server | Should -BeIn $servers }
        }
        $engineering = $script:Catalog.teams | Where-Object id -eq 'engineering'
        $engineering.aliases | Should -Not -Contain 'hr-chat'
        $engineering.visibleAliases | Should -Contain 'hr-chat'
        $engineering.toolServers | Should -Not -Contain 'hr-tools'

        $connections = @(Get-TemplateResource 'govern-spoke-project' 'Microsoft.CognitiveServices/accounts/projects/connections')
        $connections.Count | Should -Be 2
        foreach ($connection in $connections) {
            $connection.properties.authType | Should -Be 'ProjectManagedIdentity'
            $connection.properties.Keys | Should -Not -Contain 'credentials'
        }
        ($connections | Where-Object { $_.properties.category -eq 'ApiManagement' }).properties.audience | Should -Be 'https://azure-api.net/aigateway'
        ($connections | Where-Object { $_.properties.category -eq 'RemoteTool' }).properties.audience | Should -Be 'https://ai.gateway.azure.com'
    }

    It 'names each team project connection after its project, so names are unique in a shared Foundry account' {
        # All projects in a Foundry account share one namespace of connection names: a fixed name such as 'ai-gateway'
        # fails for the account's second project. The name formats are read from the compiled template.
        $arm = $script:Templates['govern-spoke-project'].Arm
        $connections = @(Get-TemplateResource 'govern-spoke-project' 'Microsoft.CognitiveServices/accounts/projects/connections')
        $model = @($connections | Where-Object { $_.properties.category -eq 'ApiManagement' })
        $tools = @($connections | Where-Object { $_.properties.category -eq 'RemoteTool' })
        $model[0].name | Should -BeLike "*, variables('modelConnectionName'))]"
        $arm.variables['modelConnectionName'] -match "^\[format\('([^']+)', parameters\('projectName'\)\)\]$" |
            Should -BeTrue -Because 'the model connection name is built from the project name'
        $modelFormat = $Matches[1]
        $tools[0].name -match ", format\('([^']+)', parameters\('projectName'\), variables\('team'\)\.toolServers\[copyIndex\(\)\]\)\)\]$" |
            Should -BeTrue -Because 'each MCP connection name is built from the project name and its server'
        $toolFormat = $Matches[1]

        # Three participants share one spoke account, so their projects' connections share one namespace. One has the
        # longest lab user name used as is, one a long dotted name that falls back.
        . (Join-Path $script:LabAutomation 'govern-names.ps1')
        $participants = @(
            Get-GovernParticipant -ObjectId (New-TestParticipant 2) -LabUserName 'labuser-0002'
            Get-GovernParticipant -ObjectId (New-TestParticipant 3) -LabUserName 'labuser-0015-contoso'
            Get-GovernParticipant -ObjectId (New-TestParticipant 4) -LabUserName 'jordan.alexander.lee-contractor'
        )
        Get-GovernSpokeAccountCount $participants.Count | Should -Be 1
        $names = @(foreach ($participant in $participants) {
            foreach ($team in $script:Catalog.teams) {
                $modelFormat -f $participant.Projects[$team.id]
                foreach ($server in $team.toolServers) { $toolFormat -f $participant.Projects[$team.id], $server }
            }
        })
        # The names participant 2's dashboard values lead to (Deploy-Lab.Tests.ps1 pins hr-labuser-0002 and eng-labuser-0002).
        $names | Should -Contain 'hr-labuser-0002-gateway'
        $names | Should -Contain 'hr-labuser-0002-hr-tools'
        $names | Should -Contain 'eng-labuser-0002-learn'
        $names | Should -Contain 'eng-labuser-0015-contoso-gateway'
        $names | Should -Contain 'hr-labuser-0015-contoso-hr-tools'
        @($names | Sort-Object -Unique).Count | Should -Be $names.Count -Because 'connection names must be unique in the account, ignoring case'
        foreach ($name in $names) {
            # LegacyConnectionName, which the 2025-06-01 and 2025-09-01 connections APIs enforce: 3 to 33 characters.
            $name | Should -MatchExactly '^[a-zA-Z0-9][a-zA-Z0-9_-]{2,32}$'
        }

        # The lab user budget: 33 characters less the longest team prefix and the longest connection suffix.
        $longestPrefix = ($GovernProjectPrefixes.Values | ForEach-Object { "$_-".Length } | Measure-Object -Maximum).Maximum
        $suffixes = @($modelFormat -f '') + @($script:Catalog.teams | ForEach-Object { $_.toolServers } | ForEach-Object { $toolFormat -f '', $_ })
        $longestSuffix = ($suffixes | ForEach-Object { $_.Length } | Measure-Object -Maximum).Maximum
        $longestSuffix | Should -Be '-hr-tools'.Length
        $GovernMaxLabUserLength | Should -BeLessOrEqual (33 - $longestPrefix - $longestSuffix)
    }

    It 'applies the central guardrail and PII blocklist to every central deployment' {
        $deployments = @(Get-TemplateResource 'govern-hub' 'Microsoft.CognitiveServices/accounts/deployments')
        $deployments.Count | Should -Be 1
        $deployments[0].properties.raiPolicyName | Should -Match 'govern-central-guardrail'
        $deployments[0].copy.mode | Should -Be 'serial'
        $deployments[0].copy.batchSize | Should -Be 1
        $guardrail = @(Get-TemplateResource 'govern-hub' 'Microsoft.CognitiveServices/accounts/raiPolicies')[0]
        # The hook's first pass switches the blocklist reference off; every other deployment keeps the default, on.
        $hubArm = $script:Templates['govern-hub'].Arm
        $hubArm.parameters.attachPiiBlocklist.defaultValue | Should -BeTrue
        $guardrail.properties.customBlocklists |
            Should -BeExactly "[if(parameters('attachPiiBlocklist'), variables('piiBlocklists'), createArray())]"
        $hubArm.variables.piiBlocklistName | Should -Be 'govern-pii-patterns'
        $hubArm.variables.piiBlocklists.Count | Should -Be 1
        $hubArm.variables.piiBlocklists[0].blocklistName | Should -Be "[variables('piiBlocklistName')]"
        $hubArm.variables.piiBlocklists[0].blocking | Should -BeTrue
        $hubArm.variables.piiBlocklists[0].source | Should -Be 'Completion'
        $items = @(Get-TemplateResource 'govern-hub' 'Microsoft.CognitiveServices/accounts/raiBlocklists/raiBlocklistItems')[0]
        $items.properties.isRegex | Should -BeTrue
        $patterns = Get-Content (Join-Path $script:LabAutomation 'govern-pii-patterns.json') -Raw | ConvertFrom-Json
        foreach ($sample in 'jordan.lee@contoso.example', '+31 20 555 0134') {
            @($patterns | Where-Object { $sample -match $_.pattern }).Count | Should -Be 1 -Because "$sample is personal data"
        }
        'The leave policy allows 25 days per year.' | Should -Not -Match ($patterns.pattern -join '|')
    }

    It 'blocks the destructive and code-sample tools centrally, keeps the backend key secret and never reads keys' {
        $servers = @(Get-TemplateResource 'govern-hub' 'Microsoft.ApiManagement/aigateways/workspaces/toolServers')
        $hr = $servers | Where-Object { $_.name -match "'hr-tools'" }
        $hr.properties.blockList | Should -Be @('hr_update_salary')
        $hr.properties.endpoints[0].authentication.headers[0].value | Should -Be "[parameters('hrToolsGatewayKey')]"
        $learn = $servers | Where-Object { $_.name -match "'learn'" }
        $learn.properties.blockList | Should -Be @('*code_sample*')
        $script:Templates['govern-hub'].Arm.parameters.hrToolsGatewayKey.type | Should -Be 'securestring'
        $budget = $script:Catalog.aliases | Where-Object name -eq 'budget-chat'
        $budget.costLimit.period | Should -Be 'hour'
        $script:Templates['govern-telemetry'].Arm.resources[0].properties.payloadCapture | Should -BeFalse
        foreach ($template in $script:Templates.Keys) {
            $script:Templates[$template].Text | Should -Not -Match 'listKeys|listSecrets|listCredentials' -Because $template
            ($script:Templates[$template].Arm.outputs | ConvertTo-Json -Depth 10) | Should -Not -Match 'hrToolsGatewayKey'
        }
        $projects = @(Get-TemplateResource 'govern-spoke-account' 'Microsoft.Resources/deployments')
        $projects.Count | Should -Be 1
        $projects[0].copy.mode | Should -Be 'serial'
        $projects[0].copy.batchSize | Should -Be 1
    }
}

Describe 'Govern it project names' {
    BeforeAll {
        . (Join-Path $script:LabAutomation 'govern-names.ps1')
        $script:ObjectId = '00000000-0000-0000-0000-000000000015'
        $script:Code = (Get-GovernHash "govern-it/participant/$script:ObjectId").Substring(0, 4)
    }

    It 'names the projects after a lab user name that is already valid' {
        $participant = Get-GovernParticipant -ObjectId $script:ObjectId -LabUserName 'labuser-0015'
        $participant.Projects.hr | Should -BeExactly 'hr-labuser-0015'
        $participant.Projects.engineering | Should -BeExactly 'eng-labuser-0015'
        $participant.LabUserName | Should -BeExactly 'labuser-0015'
    }

    It 'shortens a lab user name with <Case> to a sanitised prefix and 4 hex characters of the object ID hash' -ForEach @(
        @{ Case = 'dots'; LabUserName = 'jordan.lee'; Part = 'jordan-lee' }
        @{ Case = 'upper case'; LabUserName = 'Labuser-0015'; Part = 'labuser-0015' }
        @{ Case = 'more than 20 characters'; LabUserName = 'labuser-0015-contractor'; Part = 'labuser-0015-co' }
        @{ Case = 'a hyphen where it is cut'; LabUserName = 'maria-josefina-garcia'; Part = 'maria-josefina' }
        @{ Case = 'repeated and edge separators'; LabUserName = '-jordan..lee_'; Part = 'jordan-lee' }
        @{ Case = 'only non-ASCII letters'; LabUserName = "$([char]0xC5)$([char]0xD8)"; Part = 'user' }
        @{ Case = 'a trailing line break'; LabUserName = "labuser-0015`n"; Part = 'labuser-0015' }
    ) {
        $participant = Get-GovernParticipant -ObjectId $script:ObjectId -LabUserName $LabUserName
        $participant.Projects.hr | Should -BeExactly "hr-$Part-$script:Code"
        $participant.Projects.engineering | Should -BeExactly "eng-$Part-$script:Code"
        "$Part-$script:Code".Length | Should -BeLessOrEqual $GovernMaxLabUserLength
        $participant.LabUserName | Should -BeExactly $LabUserName
    }

    It 'keeps a participant in the spoke account their object ID picks, whatever their lab user name' {
        (Get-GovernParticipant -ObjectId $script:ObjectId -LabUserName 'renamed.user').BucketSeed |
            Should -Be (Get-GovernParticipant -ObjectId $script:ObjectId -LabUserName 'labuser-0015').BucketSeed
    }
}
