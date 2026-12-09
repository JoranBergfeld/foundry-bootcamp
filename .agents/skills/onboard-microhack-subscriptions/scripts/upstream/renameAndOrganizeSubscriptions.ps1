<#
.SYNOPSIS
Automates renaming Azure subscriptions into a management/traininglab scheme and moves the traininglab subscriptions into a dedicated management group.
.PARAMETER managementGroupId
Scopes renaming to a specific management group; when left empty (default) the script iterates over every subscription in the tenant.
.DESCRIPTION
Ensures one subscription is named 'management' and renames the remaining ones
to the pattern 'traininglab-{n}' using the Az PowerShell module.
.EXAMPLE
.\renameSubscriptions.ps1
Runs the script against the currently signed-in Azure tenant.
#>

param(
    [string]$managementGroupId = ""
)

if(-not (Get-Module -ListAvailable -Name Az)) {
    Install-Module -Name Az -AllowClobber -Force
}
Import-Module Az


if(-not (Get-AzContext -ErrorAction SilentlyContinue)) {
    Connect-AzAccount -UseDeviceAuthentication
}

$subscriptionIdFilter = $null
if($managementGroupId -ne "") {
    $subscriptionIdFilter = @{}
    foreach($mg in (Get-AzManagementGroup -GroupName $managementGroupId -Recurse -Expand -ErrorAction Stop | Select-Object -ExpandProperty Children )) {
        if($mg.Type -eq "/subscriptions") {
            $subscriptionIdFilter[$mg.Name.ToLower()] = $true
        }
    }
}


$armUrl = (Get-AzContext).Environment.ResourceManagerUrl
function Rename-Subscription {
    param (
        [string]$SubscriptionId,
        [string]$NewName
    )
    Write-Host "Renaming subscription '$SubscriptionId' to '$NewName'"
    $response = Invoke-AzRest -Uri "$armUrl/subscriptions/$SubscriptionId/providers/Microsoft.Subscription/rename?api-version=2021-10-01" -Method POST -Payload (@{ subscriptionName = $NewName } | ConvertTo-Json) -ErrorAction Stop
    if($response.StatusCode -ne 200) {
        throw "Failed to rename subscription '$SubscriptionId' to '$NewName'. StatusCode: $($response.StatusCode), Content: $($response.Content)"
    }
}


$hasManagement = $false
$maxAssignedNumber = 0
foreach ($sub in Get-AzSubscription) {
    if($null -ne $subscriptionIdFilter) {
        if(-not $subscriptionIdFilter.ContainsKey($sub.Id.ToLower())) {
            continue
        }
    }
    if ($sub.Name -eq "management") {
        $hasManagement = $true
        continue
    }
    if( $sub.Name.ToLower().StartsWith('traininglab-')) {
        try {
            $numberPart = [int]$sub.Name.Substring(12)
            $maxAssignedNumber = [math]::Max($maxAssignedNumber, $numberPart)
        }
        catch { }
    }
}

Write-Host "Max traininglab- number found: $maxAssignedNumber"

if(-not $hasManagement) {
    Write-Warning "No subscription named 'management' found. Taking the first subscription, that qualifies."
    $renamed = $false
    foreach($sub in (Get-AzSubscription | Where-Object { (-not $_.Name.ToLower().StartsWith('traininglab-')) -and ($_.Name -ne "management") })) {
        if($null -ne $subscriptionIdFilter) {
            if(-not $subscriptionIdFilter.ContainsKey($sub.Id.ToLower())) {
                continue
            }
        }
        Rename-Subscription -SubscriptionId $sub.Id -NewName "management"
        $renamed = $true

        Write-Host "Registering Resource Providers for '$($sub.Name)'"
        Select-AzSubscription -SubscriptionId $sub.Id  | Out-Null
        $resourceProviders = [ordered]@{
            "Microsoft.Compute"             = @()
            "Microsoft.Network"             = @("AllowBringYourOwnPublicIpAddress")
            "Microsoft.Storage"             = @()
            "Microsoft.Resources"           = @()
            "Microsoft.ContainerRegistry"   = @()
            "Microsoft.ContainerService"    = @()
            "Microsoft.KeyVault"            = @()
            "Microsoft.OperationalInsights" = @()
            "Microsoft.Web"                 = @()
            "Microsoft.CloudShell"          = @()
            "Microsoft.Quota"               = @()
        }
        foreach($rp in $resourceProviders.Keys) {
            foreach($feature in $resourceProviders[$rp]) {
                Write-Host "  Registering feature '$feature' of resource provider '$rp'"
                try {
                    Register-AzProviderFeature -ProviderNamespace $rp -FeatureName $feature -ErrorAction Stop | Out-Null
                }
                catch {
                    Write-Warning "Failed to register feature '$feature' of resource provider '$rp' for subscription '$($sub.Name)': $($_.Exception.Message)"
                }
            }
            # registering the provider after its features makes the features take effect
            Write-Host "  Registering resource provider '$rp'"
            try {
                Register-AzResourceProvider -ProviderNamespace $rp -ErrorAction Stop | Out-Null
            }
            catch {
                Write-Warning "Failed to register resource provider '$rp' for subscription '$($sub.Name)': $($_.Exception.Message)"
            }
            Start-Sleep -Seconds 1
        }

        break
    }
    if(-not $renamed) {
        throw "No subscription found to rename to 'management'."
    }
    Write-Host "Waiting 60 seconds for the rename operation to propagate..."
    Start-Sleep -Seconds 60
}

$subs = Get-AzSubscription
$managementCount = 0
foreach($sub in (Get-AzSubscription | Where-Object { $_.Name -eq "management" })) {
    if($null -ne $subscriptionIdFilter) {
        if(-not $subscriptionIdFilter.ContainsKey($sub.Id.ToLower())) {
            continue
        }
    }
    $managementCount++
}
if($managementCount -ne 1) {
    throw "There should be exactly one subscription named 'management'. Found: $managementCount"
}
foreach($sub in ($subs | Where-Object { (-not $_.Name.ToLower().StartsWith('traininglab-')) -and ($_.Name -ne "management") })) {
    if($null -ne $subscriptionIdFilter) {
        if(-not $subscriptionIdFilter.ContainsKey($sub.Id.ToLower())) {
            continue
        }
    }
    $maxAssignedNumber++
    if($maxAssignedNumber -le 9) {
        Rename-Subscription -SubscriptionId $sub.Id -NewName "traininglab-0$maxAssignedNumber"
    }
    else {
        Rename-Subscription -SubscriptionId $sub.Id -NewName "traininglab-$maxAssignedNumber"
    }
    
}
$subs = $null

if(-not (Get-AzManagementGroup -GroupName "microhack-hub-dirty" -ErrorAction SilentlyContinue)) {
    Write-Host "Creating management group 'microhack-hub-dirty'"
    if($managementGroupId -ne "") {
        New-AzManagementGroup -GroupName "microhack-hub-dirty" -DisplayName "microhack-hub-dirty" -ParentId (Get-AzManagementGroup -GroupName $managementGroupId -ErrorAction Stop).Id
    }
    else {
        New-AzManagementGroup -GroupName "microhack-hub-dirty" -DisplayName "microhack-hub-dirty"
    }
}


$existingSubscriptionIds = @{ }
Get-AzManagementGroup -GroupName "microhack-hub-dirty" -Recurse -Expand | Select-Object -ExpandProperty Children | ForEach-Object {
    if($_.Type -eq "/subscriptions") {
        $existingSubscriptionIds[$_.Name.ToLower()] = $true
    }
}

$subscriptions = Get-AzSubscription

foreach($sub in ($subscriptions  | Where-Object { $_.Name.ToLower().StartsWith('traininglab-')})) {
    if($null -ne $subscriptionIdFilter) {
        if(-not $subscriptionIdFilter.ContainsKey($sub.Id.ToLower())) {
            continue
        }
    }
    if($existingSubscriptionIds.ContainsKey($sub.Id.ToLower())) {
        continue
    }
    Write-Host "Registering Resource Providers for '$($sub.Name)'"


    Write-Host "Adding subscription '$($sub.Name)' to management group 'microhack-hub-dirty'"
    New-AzManagementGroupSubscription -GroupName "microhack-hub-dirty" -SubscriptionId $sub.Id -ErrorAction Stop | Out-Null
}
