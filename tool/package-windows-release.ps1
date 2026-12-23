# Run in a Windows SDK developer shell. Never import or export private keys.
[CmdletBinding()]
param(
    [ValidateSet('preflight','sign','verify')][string]$Mode = 'preflight',
    [string]$ExpectedSha256,
    [string]$TimestampUrl
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$version = (Select-String -LiteralPath (Join-Path $root 'pubspec.yaml') -Pattern '^version: (\d+\.\d+\.\d+)\+(\d+)$').Matches
if ($version.Count -ne 1) { throw 'Invalid project version' }
$v = $version[0].Groups[1].Value
$full = "$v.$($version[0].Groups[2].Value)"
$dir = Join-Path $root "build\candidates\$v"
$name = "Tinglan-$full-windows-x64-setup.exe"
$source = Join-Path $dir $name
$dest = Join-Path $dir 'signed'
$target = Join-Path $dest $name
$pin = $env:OPENM_WINDOWS_CERT_SHA256
if (!$pin -or $pin -notmatch '^[a-fA-F0-9]{64}$') { throw 'Set trusted OPENM_WINDOWS_CERT_SHA256' }
$tool = (Get-Command signtool.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
function Fingerprint($cert) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return [BitConverter]::ToString($sha.ComputeHash($cert.RawData)).Replace('-', '') }
    finally { $sha.Dispose() }
}
function Check-File($path, $hash) {
    $file = Get-Item -LiteralPath $path
    if ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Refusing linked installer' }
    if ($file.VersionInfo.FileVersionRaw -ne [version]$full) { throw 'Installer version mismatch' }
    if (!$hash -or $hash -notmatch '^[a-fA-F0-9]{64}$' -or (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $hash) {
        throw 'Expected a trusted installer SHA-256'
    }
}
function Check-Signature($path) {
    & $tool verify /pa /all /tw $path
    if ($LASTEXITCODE -ne 0) { throw 'SignTool verification failed or missing timestamp' }
    $sig = Get-AuthenticodeSignature -LiteralPath $path
    if ($sig.Status -ne 'Valid' -or $sig.SignatureType -ne 'Authenticode' -or !$sig.TimeStamperCertificate -or
        (Fingerprint $sig.SignerCertificate) -ne $pin) { throw 'Invalid signer or timestamp' }
}
if ($Mode -eq 'verify') {
    Check-File $target $ExpectedSha256
    Check-Signature $target
    Write-Output "Verified signed setup SHA-256: $ExpectedSha256"
    return
}
$matchesFound = @(Get-ChildItem Cert:\CurrentUser\My -CodeSigningCert | Where-Object {
    $_.HasPrivateKey -and $_.NotBefore -le (Get-Date) -and $_.NotAfter -gt (Get-Date) -and (Fingerprint $_) -eq $pin
})
if ($matchesFound.Count -ne 1) { throw 'Expected one valid code signing certificate with private key in CurrentUser\My' }
$cert = $matchesFound[0]
if (!$cert.Verify()) { throw 'Certificate chain is not trusted' }
if ($Mode -eq 'preflight') { Write-Output 'SignTool and signing identity available; no files signed'; return }
if (!$TimestampUrl -or $TimestampUrl -notmatch '^https://[^\s]+$') { throw 'Provide the approved HTTPS RFC 3161 timestamp URL' }
if (Test-Path -LiteralPath $target) { throw 'Signed installer already exists' }
[IO.Directory]::CreateDirectory($dest) | Out-Null
$tmp = Join-Path $dest ("{0}.exe" -f [guid]::NewGuid())
try {
    [IO.File]::Copy($source, $tmp, $false)
    Check-File $tmp $ExpectedSha256
    if ((Get-AuthenticodeSignature -LiteralPath $tmp).Status -ne 'NotSigned') { throw 'Expected unsigned CI setup' }
    & $tool sign /s My /sha1 $cert.Thumbprint /fd SHA256 /tr $TimestampUrl /td SHA256 $tmp
    if ($LASTEXITCODE -ne 0) { throw 'SignTool signing failed' }
    Check-Signature $tmp
    [IO.File]::Move($tmp, $target)
    Write-Output "Signed setup SHA-256: $((Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash)"
} finally {
    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force }
}
