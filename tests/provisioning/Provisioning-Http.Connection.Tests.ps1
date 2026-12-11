BeforeAll {
    if (-not ('ProvisioningTests.KeepAliveServer' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Collections.Concurrent;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace ProvisioningTests {
    public sealed class KeepAliveServer : IDisposable {
        private readonly TcpListener listener = new TcpListener(IPAddress.Loopback, 0);
        private readonly CancellationTokenSource stop = new CancellationTokenSource();
        private readonly ConcurrentBag<TcpClient> clients = new ConcurrentBag<TcpClient>();
        private readonly Task accepting;
        public string Uri { get; }

        public KeepAliveServer() {
            listener.Start();
            Uri = "http://127.0.0.1:" + ((IPEndPoint)listener.LocalEndpoint).Port;
            accepting = Accept();
        }

        private async Task Accept() {
            try {
                while (!stop.IsCancellationRequested) {
                    var client = await listener.AcceptTcpClientAsync(stop.Token);
                    clients.Add(client);
                    _ = Respond(client);
                }
            } catch (OperationCanceledException) { }
              catch (SocketException) when (stop.IsCancellationRequested) { }
        }

        private async Task Respond(TcpClient client) {
            try {
                using (client)
                using (var stream = client.GetStream())
                using (var reader = new StreamReader(stream, Encoding.ASCII, false, 1024, true)) {
                    string port = ((IPEndPoint)client.Client.RemoteEndPoint).Port.ToString();
                    while (!stop.IsCancellationRequested) {
                        var line = await reader.ReadLineAsync(stop.Token);
                        if (line == null) return;
                        bool conditional = false, mcp = false, refreshed = false;
                        do {
                            line = await reader.ReadLineAsync(stop.Token);
                            if (line == null) return;
                            conditional |= line.StartsWith("If-None-Match:", StringComparison.OrdinalIgnoreCase);
                            mcp |= line.StartsWith("Mcp-Session-Id:", StringComparison.OrdinalIgnoreCase);
                            refreshed |= line.Equals("Authorization: Bearer second-token", StringComparison.OrdinalIgnoreCase);
                        } while (line.Length != 0);
                        var bytes = Encoding.ASCII.GetBytes(
                            "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: " +
                            port.Length + "\r\nConnection: keep-alive\r\nX-Saw-Conditional: " + conditional +
                            "\r\nX-Saw-Mcp: " + mcp + "\r\nX-Refreshed-Token: " + refreshed + "\r\n\r\n" + port);
                        await stream.WriteAsync(bytes, stop.Token);
                    }
                }
            } catch (OperationCanceledException) { }
              catch (IOException) { }
              catch (ObjectDisposedException) when (stop.IsCancellationRequested) { }
        }

        public void Dispose() {
            stop.Cancel();
            listener.Stop();
            foreach (var client in clients) client.Dispose();
            accepting.GetAwaiter().GetResult();
            stop.Dispose();
        }
    }
}
'@
    }
    $script:Server = [ProvisioningTests.KeepAliveServer]::new()
    $script:Helper = (Resolve-Path (Join-Path $PSScriptRoot '..\..\labautomation\provisioning-http.ps1')).Path
}

AfterAll {
    if ($script:Server) { $script:Server.Dispose() }
}

Describe 'Real TCP connection reuse (loopback, no Azure credentials or resources)' {
    It 'shares one connection across child provisioning script stages in the same job' {
        . $script:Helper
        $stage = Join-Path $TestDrive 'stage.ps1'
        @'
param($Helper, $Uri)
. $Helper
function Get-ProvisioningToken { param($ResourceUrl) 'loopback-test-only' }
(Invoke-ProvisioningRequest -Uri $Uri -Method Get -ResourceUrl 'loopback-test').Content
'@ | Set-Content -LiteralPath $stage
        $ports = @(1..10 | ForEach-Object { & $stage $script:Helper "$($script:Server.Uri)/stage/$_" })
        @($ports | Sort-Object -Unique).Count | Should -Be 1
    }

    It 'keeps one connection per timeout mode when NoRetry and retried requests alternate' {
        . $script:Helper
        function Get-ProvisioningToken { param($ResourceUrl) 'loopback-test-only' }
        $ports = @(1..6 | ForEach-Object {
            (Invoke-ProvisioningRequest -Uri "$($script:Server.Uri)/mixed/$_" -Method Get `
                -ResourceUrl 'loopback-mixed' -NoRetry:($_ % 2 -eq 0)).Content
        })
        @($ports | Sort-Object -Unique).Count | Should -Be 2
    }

    It 'refreshes bearer tokens and clears per-request headers without closing the pooled connection' {
        . $script:Helper
        $script:Token = 'first-token'
        function Get-ProvisioningToken { param($ResourceUrl) $script:Token }
        $first = Invoke-ProvisioningRequest -Uri "$($script:Server.Uri)/headers" -Method Get -ResourceUrl 'loopback-test' `
            -Headers @{ 'If-None-Match' = '*'; 'Mcp-Session-Id' = 'test-session' }
        $script:Token = 'second-token'
        $second = Invoke-ProvisioningRequest -Uri "$($script:Server.Uri)/headers" -Method Get -ResourceUrl 'loopback-test'
        $first.Headers['X-Saw-Conditional'][0] | Should -Be 'True'
        $first.Headers['X-Saw-Mcp'][0] | Should -Be 'True'
        $second.Headers['X-Saw-Conditional'][0] | Should -Be 'False'
        $second.Headers['X-Saw-Mcp'][0] | Should -Be 'False'
        $second.Headers['X-Refreshed-Token'][0] | Should -Be 'True'
        $second.Content | Should -Be $first.Content
    }

    It 'reduces source ports for <Workers> worker(s) making <Requests> requests each' -ForEach @(
        @{ Workers = 1; Requests = 40 }
        @{ Workers = 20; Requests = 10 }
    ) {
        $uri = $script:Server.Uri
        $helper = $script:Helper
        $results = @(1..$Workers | ForEach-Object -ThrottleLimit $Workers -Parallel {
            $worker = $_
            $baseline = @(1..$using:Requests | ForEach-Object {
                (Invoke-WebRequest -Uri "$using:uri/baseline/$worker/$_" -TimeoutSec 60 `
                    -OperationTimeoutSeconds 60 -MaximumRetryCount 0 -NoProxy).Content
            })
            . $using:helper
            function Get-ProvisioningToken { param($ResourceUrl) 'loopback-test-only' }
            $pooled = @(1..$using:Requests | ForEach-Object {
                (Invoke-ProvisioningRequest -Uri "$using:uri/pooled/$worker/$_" -Method Get `
                    -ResourceUrl 'loopback-test').Content
            })
            [pscustomobject]@{ Baseline = $baseline; Pooled = $pooled }
        })
        $baselineCount = @($results.Baseline | Sort-Object -Unique).Count
        $pooledCount = @($results.Pooled | Sort-Object -Unique).Count
        $total = $Workers * $Requests
        $baselineCount | Should -Be $total
        $pooledCount | Should -Be $Workers
        Write-Host "TCP source ports: $total requests, $Workers workers; baseline=$baselineCount; pooled=$pooledCount; reduction=$([Math]::Round(100 * (1 - $pooledCount / $baselineCount), 1))%."
    }
}
