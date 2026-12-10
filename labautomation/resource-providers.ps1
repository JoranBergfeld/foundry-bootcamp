# Resource provider preflight shared by deploy-lab.ps1 and ai-platform\deploy-ai-platform.ps1. ARM fails a deployment
# midway when a namespace it needs, even implicitly, is not registered, so each hook registers the namespaces listed in
# resource-providers.json before it changes any resource. Registration is idempotent and changes no resources.

function Get-BootcampRequiredResourceProvider {
    param([Parameter(Mandatory = $true)][ValidateSet('lab', 'aiPlatform')][string]$Deployment)
    $catalog = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'resource-providers.json') -Raw | ConvertFrom-Json
    @($catalog.$Deployment | ForEach-Object { $_.namespace })
}

function Assert-BootcampResourceProvider {
    param(
        [Parameter(Mandatory = $true)][string]$SubscriptionId,
        [Parameter(Mandatory = $true)][string[]]$Namespace,
        [int]$TimeoutMinutes = 15,
        [int]$PollSeconds = 20
    )
    $unchanged = 'No resources were changed.'
    function Get-State([string]$Name) {
        try {
            "$(@(Get-AzResourceProvider -ProviderNamespace $Name -ErrorAction Stop)[0].RegistrationState)"
        } catch {
            throw "The registration of resource provider '$Name' on subscription $SubscriptionId could not be read: $($_.Exception.Message) $unchanged"
        }
    }

    $namespaces = @($Namespace | Sort-Object -Unique)
    $denied = [Collections.Generic.List[string]]::new()
    foreach ($name in $namespaces) {
        $state = Get-State $name
        if ($state -in @('Registered', 'Registering')) { continue }
        Write-Information -MessageData "[providers] Registering $name on subscription $SubscriptionId (was '$state')." -InformationAction Continue
        try {
            $null = Register-AzResourceProvider -ProviderNamespace $name -ErrorAction Stop
        } catch {
            if ("$($_.Exception.Message)" -match 'AuthorizationFailed|Forbidden|\b403\b|does not have authorization') {
                $denied.Add($name)
                continue
            }
            throw "Resource provider '$name' could not be registered on subscription $SubscriptionId`: $($_.Exception.Message) $unchanged"
        }
    }
    if ($denied.Count -gt 0) {
        throw "The provisioner may not register resource providers on subscription $SubscriptionId. An organizer with Owner or Contributor must register $($denied -join ', ') on that subscription, then rerun. $unchanged"
    }

    $attempts = [Math]::Max(1, [int][Math]::Ceiling($TimeoutMinutes * 60 / [Math]::Max(1, $PollSeconds)))
    for ($attempt = 1; ; $attempt++) {
        $pending = @($namespaces | Where-Object { (Get-State $_) -ne 'Registered' })
        if ($pending.Count -eq 0) { return }
        if ($attempt -ge $attempts) {
            throw "Resource providers $($pending -join ', ') are still not registered on subscription $SubscriptionId after $TimeoutMinutes minutes. $unchanged Rerun once they show Registered."
        }
        Start-Sleep -Seconds $PollSeconds
        # The MicroHack runner's credentials can expire during a long wait.
        if (Get-Command Update-MhhToken -ErrorAction SilentlyContinue) { Update-MhhToken | Out-Null }
    }
}
