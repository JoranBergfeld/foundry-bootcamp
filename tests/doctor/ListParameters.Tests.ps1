BeforeDiscovery {
    $listNames = 'ResourceGroup', 'Only', 'Lab', 'LabSubscriptionId', 'SubscriptionId'
    $scripts = foreach ($file in Get-ChildItem (Join-Path $PSScriptRoot '..\..\.agents\skills\bootcamp-doctor\scripts') -Filter *.ps1) {
        $ast = [Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$null)
        $lists = @($ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -in $listNames -and $_.StaticType -eq [string[]] })
        if ($lists) { @{ Name = $file.Name; Path = $file.FullName; Params = @($lists | ForEach-Object { $_.Name.VariablePath.UserPath }) } }
    }
}

Describe 'Doctor list parameters' {
    # pwsh -File x.ps1 -ResourceGroup a,b binds the single string 'a,b'; validate-labs.ps1 then checked 0 labs.
    It '<Name> splits comma-joined <Params> passed through pwsh -File' -ForEach $scripts {
        $body = Get-Content $Path -Raw
        $body | Should -Match "foreach \(\`$listParam in [^)]*\) \{ if \(\`$PSBoundParameters\.ContainsKey\(\`$listParam\)\) \{ Set-Variable \`$listParam @\(\`$PSBoundParameters\[\`$listParam\] -split ','"
        foreach ($p in $Params) { $body | Should -Match "'$p'" }
    }

    It 'the split turns one comma-joined argument into separate items' {
        $real = Join-Path $PSScriptRoot '..\..\.agents\skills\bootcamp-doctor\scripts\validate-labs.ps1'
        $split = @(Get-Content $real | Where-Object { $_ -like 'foreach ($listParam in*' })[0]
        $stub = Join-Path $TestDrive 'stub.ps1'
        Set-Content $stub "param([string[]]`$ResourceGroup)`n$split`n`$ResourceGroup.Count"
        pwsh -NoProfile -File $stub -ResourceGroup 'rg-a, rg-b' | Should -Be 2
    }
}
