BeforeAll {
    . (Join-Path $PSScriptRoot '..\..\labautomation\provisioning-http.ps1')
    function Get-AzAccessToken { param($ResourceUrl) }
}

Describe 'Foundry endpoint routing propagation' {
    BeforeEach {
        Mock Get-AzAccessToken { @{ Token = 'test-token' } }
        Mock Start-Sleep {}
        $script:Calls = 0
        $script:Pending = @{
            StatusCode = 404
            Content = '{"error":{"code":"ResourceNotFound","message":"Subdomain does not map to a resource."}}'
        }
        Mock Invoke-WebRequest {
            $script:Calls++
            if ($script:Calls -eq 1) { return $script:Pending }
            @{ StatusCode = 200; Content = '{"id":"dataset-version"}' }
        }
        $script:Request = @{
            Uri = 'https://foundry-example.services.ai.azure.com/api/projects/lab3/datasets/lab03-support-golden-jsonl-v2/versions/1?api-version=v1'
            ResourceUrl = 'https://ai.azure.com/'
        }
    }

    It 'retries an unmapped-subdomain response for <Method>' -ForEach @(
        @{ Method = 'Get'; AcceptStatus = @(404) }
        @{ Method = 'Patch'; AcceptStatus = @() }
        @{ Method = 'Post'; AcceptStatus = @() }
    ) {
        $response = Invoke-ProvisioningRequest @script:Request -Method $Method -AcceptStatus $AcceptStatus
        $response.StatusCode | Should -Be 200
        Should -Invoke Invoke-WebRequest -Times 2 -Exactly
        Should -Invoke Start-Sleep -Times 1 -Exactly
    }

    It 'retries a newly created project that the endpoint does not know yet for <Method>' -ForEach @(
        @{ Method = 'Get'; AcceptStatus = @(404) }
        @{ Method = 'Patch'; AcceptStatus = @() }
    ) {
        $script:Pending.Content = '{"error":{"code":"NotFound","message":"Project not found"}}'
        $response = Invoke-ProvisioningRequest @script:Request -Method $Method -AcceptStatus $AcceptStatus
        $response.StatusCode | Should -Be 200
        Should -Invoke Invoke-WebRequest -Times 2 -Exactly
    }

    It 'never treats a permanently unmapped subdomain as an absent dataset' {
        Mock Invoke-WebRequest { $script:Pending }
        { Invoke-ProvisioningRequest @script:Request -Method Get -AcceptStatus 404 } |
            Should -Throw '*HTTP 404*Subdomain does not map to a resource*'
        Should -Invoke Invoke-WebRequest -Times 61 -Exactly
        Should -Invoke Start-Sleep -Times 60 -Exactly
    }

    It 'preserves normal dataset-not-found handling without retrying' {
        $script:Pending.Content = '{"error":{"code":"ResourceNotFound","message":"Dataset version was not found."}}'
        (Invoke-ProvisioningRequest @script:Request -Method Get -AcceptStatus 404).StatusCode | Should -Be 404
        Should -Invoke Invoke-WebRequest -Times 1 -Exactly
        Should -Invoke Start-Sleep -Times 0
    }

    It 'does not replay ambiguous server-side failures for dataset writes' {
        $script:Pending.StatusCode = 500
        { Invoke-ProvisioningRequest @script:Request -Method Patch } | Should -Throw '*HTTP 500*'
        Should -Invoke Invoke-WebRequest -Times 1 -Exactly
    }

    It 'does not classify a non-Foundry 404 as Foundry routing propagation' {
        $script:Request.Uri = 'https://storage.example/dataset'
        (Invoke-ProvisioningRequest @script:Request -Method Get -AcceptStatus 404).StatusCode | Should -Be 404
        Should -Invoke Start-Sleep -Times 0
    }

    It 'still reports other dataset write 404s immediately' {
        $script:Pending.Content = '{"error":{"code":"ResourceNotFound","message":"Storage connection was not found."}}'
        { Invoke-ProvisioningRequest @script:Request -Method Patch } | Should -Throw '*HTTP 404*Storage connection*'
        Should -Invoke Invoke-WebRequest -Times 1 -Exactly
    }

    It 'does not retry or wait on best-effort HTTP <Status> responses' -ForEach @(
        @{ Status = 403 }
        @{ Status = 429 }
        @{ Status = 500 }
    ) {
        $script:Pending.StatusCode = $Status
        { Invoke-ProvisioningRequest @script:Request -Method Get -NoRetry } | Should -Throw "*HTTP $Status*"
        Should -Invoke Invoke-WebRequest -Times 1 -Exactly -ParameterFilter { $TimeoutSec -eq 15 }
        Should -Invoke Start-Sleep -Times 0
    }

    It 'does not retry a best-effort transport failure' {
        Mock Invoke-WebRequest { throw [System.Net.Http.HttpRequestException]::new('Connection failed') }
        { Invoke-ProvisioningRequest @script:Request -Method Get -NoRetry } | Should -Throw '*Connection failed*'
        Should -Invoke Invoke-WebRequest -Times 1 -Exactly
        Should -Invoke Start-Sleep -Times 0
    }
}
