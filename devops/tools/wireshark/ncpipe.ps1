# ncpipe.ps1 - receive pcap over TCP and feed it to Wireshark via a named pipe
$wireshark = Join-Path $PSScriptRoot 'WiresharkPortable64.exe'
$pipeName  = 'wspipe'
$port      = 9999

$pipe = New-Object System.IO.Pipes.NamedPipeServerStream($pipeName, [System.IO.Pipes.PipeDirection]::Out)
$listener = [System.Net.Sockets.TcpListener]::new([Net.IPAddress]::Any, $port)
$listener.Start()

# Pipe exists now, so launch Wireshark pointed at it
Start-Process $wireshark -ArgumentList '-k', '-i', "\\.\pipe\$pipeName"

Write-Host "Waiting for Wireshark to open \\.\pipe\$pipeName ..."
$pipe.WaitForConnection()

Write-Host "Waiting for TCP connection on $port ..."
$client = $listener.AcceptTcpClient()
Write-Host "Connected from $($client.Client.RemoteEndPoint), streaming..."

try {
    $client.GetStream().CopyTo($pipe)
} finally {
    $pipe.Dispose(); $client.Close(); $listener.Stop()
    Write-Host "Done."
}