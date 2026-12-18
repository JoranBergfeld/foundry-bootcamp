BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\.agents\skills\bootcamp-doctor\scripts\DoctorCommon.psm1') -Force
}

Describe 'Foundry event isolation' {
    BeforeEach {
        Mock Invoke-DoctorArm -ModuleName DoctorCommon {
            @{ Json = @{ name = 'mh-lab-one'; properties = @{
                details = @{ parent = @{ id = '/providers/Microsoft.Management/managementGroups/microhack-hub-active' } }
                children = @(@{ type = '/subscriptions'; name = 'a' }, @{ type = '/subscriptions'; name = 'b' })
            } } }
        }
        Mock Invoke-DoctorResourceGraph -ModuleName DoctorCommon {
            foreach ($sub in 'a','c','d') {
                [pscustomobject]@{ subscriptionId=$sub; resourceGroup='rg-labuser-0001'; account='foundry-bootcamp-abc' }
            }
            [pscustomobject]@{ subscriptionId='b'; resourceGroup='rg-labuser-0002'; account='data-bootcamp-abc' }
        }
    }
    It 'requires one active event, never a pool, for writes' {
        { Get-DoctorLabScope -Fix } | Should -Throw '*ManagementGroup*'
        { Get-DoctorLabScope -Fix -ManagementGroup microhack-hub-active } | Should -Throw '*event*'
        { Get-DoctorLabScope -Fix -ManagementGroup mh-lab-other } | Should -Throw '*active*'
    }
    It 'excludes two other Foundry events and a different workload even when names match' {
        $scope = Get-DoctorLabScope -ManagementGroup mh-lab-one -Fix -ResourceGroup rg-labuser-0001
        $scope.Labs.subscriptionId | Should -Be 'a'
        $rows = foreach ($s in 'a','b','c','d') { [pscustomobject]@{ subscriptionId=$s; resourceGroup='rg-labuser-0001' } }
        ($rows | Select-DoctorLabRow -Scope $scope).subscriptionId | Should -Be 'a'
        { Get-DoctorLabScope -ManagementGroup mh-lab-one -Fix -ResourceGroup rg-labuser-0002 } | Should -Throw '*No matching*'
        { Get-DoctorLabScope -ManagementGroup mh-lab-one -Fix -ResourceGroup '/subscriptions/d/resourceGroups/rg-labuser-0001' } | Should -Throw '*No matching*'
    }
    It 'rejects ambiguous names within one event but accepts a full ID' {
        Mock Invoke-DoctorResourceGraph -ModuleName DoctorCommon {
            foreach ($sub in 'a','b') { [pscustomobject]@{ subscriptionId=$sub; resourceGroup='rg-labuser-0001'; account='foundry-bootcamp-test' } }
        }
        { Get-DoctorLabScope -ManagementGroup mh-lab-one -Fix -ResourceGroup rg-labuser-0001 } | Should -Throw '*ambiguous*'
        (Get-DoctorLabScope -ManagementGroup mh-lab-one -Fix -ResourceGroup '/subscriptions/b/resourceGroups/rg-labuser-0001').Labs.subscriptionId | Should -Be 'b'
    }
}

Describe 'DoctorCommon tokens' {
    BeforeEach {
        Clear-DoctorTokenCache
        $global:DoctorTestTokens = [Collections.Generic.Queue[object]]::new()
        Mock Start-Sleep -ModuleName DoctorCommon {}
        Mock az -ModuleName DoctorCommon {
            $global:LASTEXITCODE = 0
            $next = $global:DoctorTestTokens.Dequeue()
            @{ accessToken = $next.Token; expires_on = $next.ExpiresOn.ToUnixTimeSeconds(); expiresOn = 'ignored' } | ConvertTo-Json
        }
    }

    It 'reuses a cached token while more than 10 minutes remain and refreshes it inside the margin' {
        $global:DoctorTestTokens.Enqueue(@{ Token = 'first'; ExpiresOn = [DateTimeOffset]::UtcNow.AddMinutes(60) })
        Get-DoctorToken arm | Should -Be 'first'
        Get-DoctorToken arm | Should -Be 'first'
        Should -Invoke az -ModuleName DoctorCommon -Times 1 -Exactly

        Clear-DoctorTokenCache
        $global:DoctorTestTokens.Enqueue(@{ Token = 'nearly-expired'; ExpiresOn = [DateTimeOffset]::UtcNow.AddMinutes(9) })
        $global:DoctorTestTokens.Enqueue(@{ Token = 'renewed'; ExpiresOn = [DateTimeOffset]::UtcNow.AddMinutes(60) })
        Get-DoctorToken search | Should -Be 'nearly-expired'
        InModuleScope DoctorCommon { $script:TokenCache['search'].RetryAfter = [DateTimeOffset]::UtcNow.AddSeconds(-1) }
        Get-DoctorToken search | Should -Be 'renewed'
    }

    It 'takes expiry from the CLI expiresOn field when expires_on is absent' {
        Mock az -ModuleName DoctorCommon {
            $global:LASTEXITCODE = 0
            @{ accessToken = 'old-cli'; expiresOn = (Get-Date).AddMinutes(45).ToString('yyyy-MM-dd HH:mm:ss.ffffff') } | ConvertTo-Json
        }
        $info = Get-DoctorTokenInfo foundry
        $info.Token | Should -Be 'old-cli'
        ($info.ExpiresOn - [DateTimeOffset]::UtcNow).TotalMinutes | Should -BeGreaterThan 44
    }

    It 'asks the CLI for Microsoft Graph by resource type' {
        $global:DoctorTestTokens.Enqueue(@{ Token = 'graph'; ExpiresOn = [DateTimeOffset]::UtcNow.AddMinutes(60) })
        Get-DoctorToken graph | Should -Be 'graph'
        Should -Invoke az -ModuleName DoctorCommon -Times 1 -Exactly -ParameterFilter { ($args -join ' ') -match '--resource-type ms-graph' }
    }

    It 'requests canonical audience URLs without a trailing slash' {
        $global:DoctorTestTokens.Enqueue(@{ Token = 'storage'; ExpiresOn = [DateTimeOffset]::UtcNow.AddMinutes(60) })
        Get-DoctorToken storage | Should -Be 'storage'
        Should -Invoke az -ModuleName DoctorCommon -Times 1 -Exactly -ParameterFilter {
            ($args -join ' ') -match '--resource https://storage\.azure\.com(?:\s|$)' -and
            ($args -join ' ') -notmatch 'https://storage\.azure\.com/'
        }
    }
}

Describe 'Invoke-DoctorRest' {
    BeforeEach {
        Clear-DoctorTokenCache
        $global:DoctorTestTokenCount = 0
        $global:DoctorTestResponses = [Collections.Generic.Queue[object]]::new()
        Mock Start-Sleep -ModuleName DoctorCommon {}
        Mock az -ModuleName DoctorCommon {
            $global:LASTEXITCODE = 0
            $global:DoctorTestTokenCount++
            @{ accessToken = "token-$global:DoctorTestTokenCount"; expires_on = [DateTimeOffset]::UtcNow.AddMinutes(60).ToUnixTimeSeconds() } | ConvertTo-Json
        }
        Mock Invoke-WebRequest -ModuleName DoctorCommon {
            $next = $global:DoctorTestResponses.Dequeue()
            if ($next -is [Exception]) { throw $next }
            $next
        }
    }

    It 'requires HTTPS and refreshes only once even when a retry is throttled' {
        { Invoke-DoctorRest 'http://management.azure.com/x' } | Should -Throw '*HTTPS*'
        foreach ($code in 401,429,200) { $global:DoctorTestResponses.Enqueue([pscustomobject]@{ StatusCode=$code; Content=''; Headers=@{} }) }
        (Invoke-DoctorRest 'https://management.azure.com/x').Status | Should -Be 200
        $global:DoctorTestTokenCount | Should -Be 2
    }

    It 'refreshes the token once on 401 and retries with the new token' {
        $global:DoctorTestResponses.Enqueue([pscustomobject]@{ StatusCode = 401; Content = ''; Headers = @{} })
        $global:DoctorTestResponses.Enqueue([pscustomobject]@{ StatusCode = 200; Content = '{"ok":true}'; Headers = @{} })
        $r = Invoke-DoctorRest 'https://management.azure.com/subscriptions?api-version=2022-12-01'
        $r.Status | Should -Be 200
        $r.Json.ok | Should -BeTrue
        Should -Invoke Invoke-WebRequest -ModuleName DoctorCommon -Times 1 -Exactly -ParameterFilter { $Headers.Authorization -eq 'Bearer token-1' }
        Should -Invoke Invoke-WebRequest -ModuleName DoctorCommon -Times 1 -Exactly -ParameterFilter { $Headers.Authorization -eq 'Bearer token-2' }
    }

    It 'reports a repeated 401 as Unauthorized after one refresh' {
        1..4 | ForEach-Object { $global:DoctorTestResponses.Enqueue([pscustomobject]@{ StatusCode = 401; Content = ''; Headers = @{} }) }
        (Invoke-DoctorRest 'https://management.azure.com/x').Error | Should -Be 'Unauthorized'
        Should -Invoke Invoke-WebRequest -ModuleName DoctorCommon -Times 2 -Exactly
        { Invoke-DoctorRest 'https://management.azure.com/x' -ThrowOnError } | Should -Throw '*401 Unauthorized*az login --scope https://management.azure.com/.default*'
    }

    It 'never retries a 403 and reports it as Forbidden, distinct from 401' {
        $global:DoctorTestResponses.Enqueue([pscustomobject]@{ StatusCode = 403; Content = 'AuthorizationFailed'; Headers = @{} })
        $r = Invoke-DoctorRest 'https://srch.search.windows.net/indexes?api-version=2026-10-01'
        $r.Status | Should -Be 403
        $r.Error | Should -Be 'Forbidden'
        Should -Invoke Invoke-WebRequest -ModuleName DoctorCommon -Times 1 -Exactly
        Should -Invoke az -ModuleName DoctorCommon -Times 1 -Exactly -ParameterFilter { ($args -join ' ') -match 'https://search.azure.com(?:\s|$)' }
        $global:DoctorTestResponses.Enqueue([pscustomobject]@{ StatusCode = 403; Content = 'AuthorizationFailed'; Headers = @{} })
        { Invoke-DoctorRest 'https://management.azure.com/x' -ThrowOnError } | Should -Throw '*403 Forbidden*RBAC*'
    }

    It 'retries 429 honouring Retry-After, and transport errors without a Response' {
        $global:DoctorTestResponses.Enqueue([pscustomobject]@{ StatusCode = 429; Content = ''; Headers = @{ 'Retry-After' = @('17') } })
        $global:DoctorTestResponses.Enqueue([System.Net.Http.HttpRequestException]::new('No such host is known.'))
        $global:DoctorTestResponses.Enqueue([pscustomobject]@{ StatusCode = 200; Content = '[]'; Headers = @{} })
        (Invoke-DoctorRest 'https://management.azure.com/x' -Method PUT -Body @{ a = 1 }).Status | Should -Be 200
        Should -Invoke Invoke-WebRequest -ModuleName DoctorCommon -Times 3 -Exactly
        Should -Invoke Start-Sleep -ModuleName DoctorCommon -Times 1 -Exactly -ParameterFilter { $Seconds -eq 17 }
        Should -Invoke Start-Sleep -ModuleName DoctorCommon -Times 1 -Exactly -ParameterFilter { $Seconds -eq 10 }
    }

    It 'gives up on persistent 5xx after MaxAttempts' {
        1..3 | ForEach-Object { $global:DoctorTestResponses.Enqueue([pscustomobject]@{ StatusCode = 503; Content = ''; Headers = @{} }) }
        (Invoke-DoctorRest 'https://management.azure.com/x' -MaxAttempts 3).Error | Should -Be 'ServerError'
        Should -Invoke Invoke-WebRequest -ModuleName DoctorCommon -Times 3 -Exactly
    }

    It 'refuses to send a token to an unknown host' {
        { Invoke-DoctorRest 'https://untrusted.example/files' } | Should -Throw '*No token audience*'
        Should -Invoke az -ModuleName DoctorCommon -Times 0 -Exactly
    }
}
