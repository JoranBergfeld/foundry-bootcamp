BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\.agents\skills\bootcamp-doctor\scripts\DoctorCommon.psm1') -Force
    . (Join-Path $PSScriptRoot '..\..\.agents\skills\bootcamp-doctor\scripts\test-lab3-dataset.ps1')
}

Describe 'Lab 3 Foundry dataset download check' {
    BeforeEach {
        $script:Lab = @{ resourceGroup = 'rg-labuser-0637'; subscriptionId = 'sub'; account = 'foundry-bootcamp-example' }
        $script:Blob = 'https://stexample.blob.core.windows.net/lab3-evaluation/evals/lab03-support-golden-jsonl-v2.jsonl'
        $script:Text = '{"id":"W1","query":"q","context":"c","ground_truth":"a"}'
        $script:Dataset = [pscustomobject]@{ type = 'uri_file'; connectionName = 'bootcamp-evals-storage'; dataUri = $script:Blob }
        $script:Reference = [pscustomobject]@{ credential = @{ sasUri = "$script:Blob`?sig=SECRET" } }
        Mock Invoke-DoctorRest {
            if ($Method -eq 'POST') {
                return @{ Status = 200; Json = [pscustomobject]@{
                    blobReference = $script:Reference; blobReferenceForConsumption = $script:Reference
                } }
            }
            @{ Status = 200; Json = $script:Dataset }
        }
        Mock Invoke-WebRequest { @{ StatusCode = 200; Content = $script:Text } }
    }

    It 'checks both SAS references but never calls organizer success a healthy portal' {
        $r = Test-Lab3DatasetAccess $script:Lab $script:Text
        $r.DatasetAccess | Should -Be 'ok'
        $r.Status | Should -Be 'skipped'
        $r.PortalPreview | Should -Be 'unverified'
        Should -Invoke Invoke-WebRequest -Times 2 -Exactly -ParameterFilter { $MaximumRedirection -eq 0 }
        Should -Invoke Invoke-DoctorRest -Times 1 -Exactly -ParameterFilter { $Method -eq 'POST' -and $Uri -like '*/credentials?api-version=v1' }
    }

    It 'reports a missing dataset without requesting credentials' {
        Mock Invoke-DoctorRest { @{ Status = 404 } }
        $r = Test-Lab3DatasetAccess $script:Lab $script:Text
        $r.Status | Should -Be 'affected'
        Should -Invoke Invoke-WebRequest -Times 0
    }

    It 'supports a single reference and binary JSONL responses' {
        Mock Invoke-DoctorRest {
            if ($Method -eq 'POST') {
                return @{ Status = 200; Json = [pscustomobject]@{ blobReference = $script:Reference } }
            }
            @{ Status = 200; Json = $script:Dataset }
        }
        Mock Invoke-WebRequest { @{ StatusCode = 200; Content = [Text.Encoding]::UTF8.GetBytes($script:Text) } }
        (Test-Lab3DatasetAccess $script:Lab $script:Text).DatasetAccess | Should -Be 'ok'
        Should -Invoke Invoke-WebRequest -Times 1 -Exactly
    }

    It 'does not classify caller authorization failure as a missing participant dataset' {
        Mock Invoke-DoctorRest { @{ Status = 403 } }
        $r = Test-Lab3DatasetAccess $script:Lab $script:Text
        $r.Status | Should -Be 'error'
        $r.HttpStatus | Should -Be 403
    }

    It 'reports a credential service 500 even when the dataset GET succeeds' {
        Mock Invoke-DoctorRest { @{ Status = 500 } } -ParameterFilter { $Method -eq 'POST' }
        $r = Test-Lab3DatasetAccess $script:Lab $script:Text
        $r.DatasetAccess | Should -Be 'error'
        $r.Stage | Should -Be 'credentials'
        $r.HttpStatus | Should -Be 500
        Should -Invoke Invoke-WebRequest -Times 0
    }

    It 'rejects a wrong backing URI or a mismatched answer key' {
        $script:Dataset.dataUri = 'https://other.blob.core.windows.net/wrong'
        (Test-Lab3DatasetAccess $script:Lab $script:Text).Status | Should -Be 'affected'
        Should -Invoke Invoke-WebRequest -Times 0
        $script:Dataset.dataUri = $script:Blob
        Mock Invoke-WebRequest { @{ StatusCode = 200; Content = 'wrong answer key' } }
        (Test-Lab3DatasetAccess $script:Lab $script:Text).Status | Should -Be 'affected'
    }

    It 'does not follow a credential URL to an unexpected host' {
        $script:Reference.credential.sasUri = 'https://other.example/file?sig=SECRET'
        $r = Test-Lab3DatasetAccess $script:Lab $script:Text
        $r.Status | Should -Be 'error'
        Should -Invoke Invoke-WebRequest -Times 0
    }

    It 'reports a blob denial without leaking response credentials' {
        Mock Invoke-WebRequest { @{ StatusCode = 403; Content = 'sig=SECRET' } }
        $r = Test-Lab3DatasetAccess $script:Lab $script:Text
        $r.Stage | Should -Be 'download'
        $r.HttpStatus | Should -Be 403
        ($r | ConvertTo-Json) | Should -Not -Match 'SECRET'
    }

    It 'redacts transport exceptions containing the SAS URL' {
        Mock Invoke-WebRequest { throw 'Request failed: https://stexample.blob.core.windows.net/file?sig=SECRET' }
        $r = Test-Lab3DatasetAccess $script:Lab $script:Text
        $r.Status | Should -Be 'error'
        ($r | ConvertTo-Json) | Should -Not -Match 'SECRET'
    }
}
