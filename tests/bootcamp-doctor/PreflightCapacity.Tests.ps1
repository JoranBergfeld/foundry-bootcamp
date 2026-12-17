BeforeAll {
    . (Join-Path $PSScriptRoot '../../.agents/skills/bootcamp-doctor/scripts/preflight-capacity.ps1')

    $script:Config = [pscustomobject]@{
        labsPerSubscription = 10
        modelDeployments    = [pscustomobject]@{
            chat = [pscustomobject]@{ name = 'bootcamp-chat'; model = 'gpt-5.4-mini'; sku = 'GlobalStandard'; capacity = 80 }
        }
    }
    function New-Usage([string]$Name, [double]$Current, [double]$Limit) {
        [pscustomobject]@{ name = [pscustomobject]@{ value = $Name }; currentValue = $Current; limit = $Limit }
    }
    function New-Snapshot([hashtable]$Override = @{}) {
        $s = [ordered]@{
            Subscription = 'sub'; Region = 'swedencentral'
            ModelUsages = @(New-Usage 'OpenAI.GlobalStandard.gpt-5.4-mini' 0 2000)
            SearchUsages = @(New-Usage 'serverless' 0 100)
            AppUsages = @(New-Usage 'ManagedEnvironmentCount' 0 50)
            AcaRegionAvailable = $true; RoleAssignmentCount = 100; Errors = @()
        }
        foreach ($k in $Override.Keys) { $s[$k] = $Override[$k] }
        [pscustomobject]$s
    }
    $script:Req = Get-PreflightRequirement -Config $script:Config
}

Describe 'preflight-capacity management group discovery' {
    It 'reads subscription descendants across pages and ignores nested groups' {
        Mock Invoke-RestMethod {
            if ($Uri -eq 'https://management.azure.com/page2') {
                return @{ value = @(@{ type = 'Microsoft.Management/managementGroups/subscriptions'; name = 'second' }); nextLink = $null }
            }
            @{ value = @(@{ type = 'Microsoft.Management/managementGroups'; name = 'group' },
                         @{ type = 'Microsoft.Management/managementGroups/subscriptions'; name = 'first' })
               nextLink = 'https://management.azure.com/page2' }
        }
        @(Get-PreflightSubscription 'event' 'test') | Should -Be @('first','second')
    }
    It 'never reports successful preflight for an empty group' {
        Mock Invoke-RestMethod { @{ value = @(); nextLink = $null } }
        { Get-PreflightSubscription 'event' 'test' } | Should -Throw '*No subscriptions*'
    }
}

Describe 'preflight-capacity risk computation' {
    It 'reads labs per subscription and per-lab model capacity from the lab config' {
        $script:Req.Labs | Should -Be 10
        $script:Req.Models[0].Usage | Should -Be 'OpenAI.GlobalStandard.gpt-5.4-mini'
        (Get-PreflightRequirement -Config $script:Config -LabsPerSubscription 25).Labs | Should -Be 25
    }

    It 'is OK when every quota has room for all labs' {
        $r = Measure-PreflightCapacity -Snapshot (New-Snapshot) -Requirement $script:Req
        $r.Status | Should -Be 'OK'
        $r.Details | Should -BeNullOrEmpty
    }

    It 'flags model quota below labs x capacity, counting current usage' {
        $r = Measure-PreflightCapacity -Snapshot (New-Snapshot @{ ModelUsages = @(New-Usage 'OpenAI.GlobalStandard.gpt-5.4-mini' 1300 2000) }) -Requirement $script:Req
        $r.Status | Should -Be 'AT-RISK'
        $r.Models | Should -Be 'AT-RISK'
        $r.Details | Should -BeLike '*need 800, free 700*'
    }

    It 'flags a model that the region does not offer' {
        $r = Measure-PreflightCapacity -Snapshot (New-Snapshot @{ ModelUsages = @() }) -Requirement $script:Req
        $r.Models | Should -Be 'AT-RISK'
        $r.Details | Should -BeLike '*not offered in region*'
    }

    It 'flags Search, Container Apps and role assignment shortfalls' {
        $r = Measure-PreflightCapacity -Snapshot (New-Snapshot @{
                SearchUsages = @(New-Usage 'serverless' 95 100); AppUsages = @(New-Usage 'ManagedEnvironmentCount' 45 50)
                AcaRegionAvailable = $false; RoleAssignmentCount = 3500 }) -Requirement $script:Req
        $r.Search, $r.ContainerApps, $r.RoleAssignments | Should -Be 'AT-RISK', 'AT-RISK', 'AT-RISK'
    }

    It 'reports UNKNOWN, not OK, when a call failed' {
        $r = Measure-PreflightCapacity -Snapshot (New-Snapshot @{ SearchUsages = $null; Errors = @('GET usages HTTP 403') }) -Requirement $script:Req
        $r.Status | Should -Be 'UNKNOWN'
        $r.Search | Should -Be 'UNKNOWN'
    }
}
