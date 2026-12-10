BeforeAll {
    $script:Automation = Join-Path $PSScriptRoot '..\..\labautomation'
    . (Join-Path $script:Automation 'resource-providers.ps1')
    function Get-AzResourceProvider { param($ProviderNamespace) }
    function Register-AzResourceProvider { param($ProviderNamespace) }
    function Update-MhhToken {}

    $script:Catalog = Get-Content (Join-Path $script:Automation 'resource-providers.json') -Raw | ConvertFrom-Json
    $script:AlwaysRegistered = @($script:Catalog.alwaysRegistered.namespace)

    # Resource-type namespaces of a compiled template, including those of its nested (module) deployments.
    function Get-TemplateNamespace($Template) {
        $resources = if ($Template.resources -is [Collections.IDictionary]) { @($Template.resources.Values) } else { @($Template.resources) }
        foreach ($resource in $resources) {
            ($resource.type -split '/')[0]
            if ($resource.type -eq 'Microsoft.Resources/deployments' -and $resource.properties['template']) {
                Get-TemplateNamespace $resource.properties.template
            }
        }
    }
    function Get-CompiledNamespace([string]$RelativePath) {
        $out = Join-Path $TestDrive "$([guid]::NewGuid()).json"
        & az bicep build --file (Join-Path $script:Automation $RelativePath) --outfile $out --only-show-errors
        if ($LASTEXITCODE -ne 0) { throw "Bicep compilation of $RelativePath failed" }
        $text = Get-Content $out -Raw
        @{ Namespaces = @(Get-TemplateNamespace ($text | ConvertFrom-Json -AsHashtable) | Sort-Object -Unique); Text = $text }
    }
}

Describe 'Resource provider preflight' {
    BeforeEach {
        $global:ProviderStates = @{ 'Microsoft.Search' = 'Registered'; 'Microsoft.Monitor' = 'NotRegistered'; 'Microsoft.Web' = 'Registering' }
        Mock Get-AzResourceProvider { [pscustomobject]@{ RegistrationState = $global:ProviderStates[$ProviderNamespace] } }
        Mock Register-AzResourceProvider { $global:ProviderStates[$ProviderNamespace] = 'Registering' }
        Mock Start-Sleep {}
        Mock Update-MhhToken {}
    }
    AfterEach { Remove-Variable ProviderStates, Polls -Scope Global -ErrorAction SilentlyContinue }

    It 'registers only unregistered providers and waits, refreshing credentials, until all are registered' {
        $global:Polls = 0
        Mock Start-Sleep { if (++$global:Polls -eq 2) { $global:ProviderStates['Microsoft.Monitor'] = 'Registered'; $global:ProviderStates['Microsoft.Web'] = 'Registered' } }

        Assert-BootcampResourceProvider -SubscriptionId 'sub-1' -Namespace 'Microsoft.Search', 'Microsoft.Monitor', 'Microsoft.Web' 6>$null |
            Should -BeNullOrEmpty

        Should -Invoke Register-AzResourceProvider -Times 1 -Exactly
        Should -Invoke Register-AzResourceProvider -Times 1 -Exactly -ParameterFilter { $ProviderNamespace -eq 'Microsoft.Monitor' }
        Should -Invoke Update-MhhToken -Times 2 -Exactly
    }

    It 'names the providers still pending on the subscription after the timeout' {
        { Assert-BootcampResourceProvider -SubscriptionId 'sub-1' -Namespace 'Microsoft.Search', 'Microsoft.Monitor', 'Microsoft.Web' `
                -TimeoutMinutes 1 -PollSeconds 20 6>$null } |
            Should -Throw '*Microsoft.Monitor, Microsoft.Web are still not registered on subscription sub-1 after 1 minutes*No resources were changed*'
        Should -Invoke Start-Sleep -Times 2 -Exactly
    }

    It 'tells the organizer what to register when the provisioner may not register providers' {
        $global:ProviderStates['Microsoft.Insights'] = 'NotRegistered'
        Mock Register-AzResourceProvider { throw "Operation returned an invalid status code 'Forbidden'" }
        { Assert-BootcampResourceProvider -SubscriptionId 'sub-1' -Namespace 'Microsoft.Monitor', 'Microsoft.Insights', 'Microsoft.Search' 6>$null } |
            Should -Throw '*Owner or Contributor must register Microsoft.Insights, Microsoft.Monitor on that subscription*No resources were changed*'
        Should -Invoke Start-Sleep -Times 0 -Exactly
    }

    It 'fails clearly on any other registration error' {
        Mock Register-AzResourceProvider { throw 'The resource namespace is invalid.' }
        { Assert-BootcampResourceProvider -SubscriptionId 'sub-1' -Namespace 'Microsoft.Monitor' 6>$null } |
            Should -Throw "*'Microsoft.Monitor' could not be registered on subscription sub-1: The resource namespace is invalid.*No resources were changed*"
    }
}

Describe 'Required resource providers' {
    It 'lists every namespace foundry-core.bicep deploys, for the participant lab hook' {
        $required = Get-BootcampRequiredResourceProvider -Deployment lab
        foreach ($namespace in (Get-CompiledNamespace 'foundry-core.bicep').Namespaces) {
            if ($namespace -notin $script:AlwaysRegistered) { $namespace | Should -BeIn $required }
        }
    }

    It 'lists every namespace the AI platform templates deploy, for the event hook' {
        $required = Get-BootcampRequiredResourceProvider -Deployment aiPlatform
        foreach ($template in @('ai-platform\ai-platform.bicep', 'ai-platform\ai-platform-telemetry.bicep', 'ai-platform\ai-platform-viewer-role.bicep')) {
            foreach ($namespace in (Get-CompiledNamespace $template).Namespaces) {
                if ($namespace -notin $script:AlwaysRegistered) { $namespace | Should -BeIn $required }
            }
        }
    }

    It 'adds the providers Application Insights needs implicitly wherever <Template> creates it' -ForEach @(
        @{ Template = 'foundry-core.bicep'; Deployment = 'lab' }
        @{ Template = 'ai-platform\ai-platform.bicep'; Deployment = 'aiPlatform' }
    ) {
        (Get-CompiledNamespace $Template).Text | Should -Match 'Microsoft\.Insights/components'
        $required = Get-BootcampRequiredResourceProvider -Deployment $Deployment
        # Missing from the platform subscription on 3 Dec (#75) and 10 Dec 2026 respectively.
        'Microsoft.AlertsManagement' | Should -BeIn $required
        'Microsoft.Monitor' | Should -BeIn $required
    }

    It 'registers the AI platform providers before the event hook changes anything' {
        $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $script:Automation 'ai-platform\deploy-ai-platform.ps1'), [ref]$null, [ref]$null)
        $topLevel = @($ast.EndBlock.Statements | Where-Object { $_ -isnot [Management.Automation.Language.FunctionDefinitionAst] } |
            ForEach-Object { $_.FindAll({ param($a) $a -is [Management.Automation.Language.CommandAst] }, $true) } |
            Sort-Object { $_.Extent.StartOffset } | ForEach-Object { $_.GetCommandName() })
        $preflight = [array]::IndexOf($topLevel, 'Assert-BootcampResourceProvider')
        $preflight | Should -BeGreaterOrEqual 0
        $firstChange = @(0..($topLevel.Count - 1) | Where-Object { $topLevel[$_] -match '^(New|Update|Remove|Set)-Az' })[0]
        $preflight | Should -BeLessThan $firstChange
        $ast.Extent.Text | Should -Match "Get-BootcampRequiredResourceProvider -Deployment aiPlatform"
    }
}
