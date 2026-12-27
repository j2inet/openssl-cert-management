<#
=====================================================================
 make-certs.ps1
 purple door 3 private PKI, using purpledoor3.cnf.

 Run from a PowerShell window in the folder that holds purpledoor3.cnf,
 with C:\Program Files\OpenSSL\bin first in your Path.

 Usage:

   .\make-certs.ps1
       First-time setup: creates the root CA, the HTTPS server
       certificate and a generic mutual TLS client certificate in
       certificates-<config name>\.

   .\make-certs.ps1 person "Jane Doe" jane@purpledoor3.net
       Issues a mutual TLS client certificate for one person, signed
       by the existing root CA.

 Set $env:CNF first to use a different configuration file.

 If Windows refuses to run the script because of the execution policy:
   powershell -ExecutionPolicy Bypass -File .\make-certs.ps1
=====================================================================
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)][string]$Mode,
    [Parameter(Position = 1)][string]$Name,
    [Parameter(Position = 2)][string]$Email
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------------
#  Colors ([char]27 works in both Windows PowerShell 5.1 and PowerShell 7)
# ---------------------------------------------------------------------
$ESC    = [char]27
$Red    = "$ESC[31m"
$Reset  = "$ESC[0m"
$Green  = "$ESC[32m"
$Purple = "$ESC[35m"
$Blue   = "$ESC[36m"
$White  = "$ESC[37m"

$Org = 'purple door 3'

# ---------------------------------------------------------------------
#  Helpers
# ---------------------------------------------------------------------

# Runs openssl and stops the script if it fails.
function Invoke-OpenSSL {
    & openssl @args
    if ($LASTEXITCODE -ne 0) {
        throw "openssl $($args[0]) failed (exit code $LASTEXITCODE)."
    }
}

function ConvertTo-PlainText([securestring]$Secure) {
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Secure)
    try     { [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
}

# Asks for a passphrase twice (typing is hidden) and returns it if both match.
function Read-Passphrase([string]$Prompt, [string]$Color) {
    $first  = ConvertTo-PlainText (Read-Host -AsSecureString -Prompt "$Color$Prompt$White")
    $second = ConvertTo-PlainText (Read-Host -AsSecureString -Prompt "${Color}Enter the passphrase again to validate it$White")
    Write-Host $Reset -NoNewline

    if ($first -cne $second) {
        throw 'Different passphrases were entered. This script is being aborted. Please be careful with your entries.'
    }
    if ($first.Length -lt 4) {
        throw 'The passphrase must be at least 4 characters long.'
    }
    Write-Host "${Green}Passphrase verification passed$Reset"
    return $first
}

function Show-Usage {
    Write-Host 'Usage:'
    Write-Host '  .\make-certs.ps1                                     First-time setup'
    Write-Host '  .\make-certs.ps1 person "Full Name" email@domain     Certificate for one person'
    exit 1
}

function Show-Files([string[][]]$Rows, [string]$ValueColor) {
    foreach ($row in $Rows) {
        Write-Host ("{0}{1,-35}{2}{3}" -f $Green, $row[0], $ValueColor, $row[1])
    }
    Write-Host $Reset
}

# ---------------------------------------------------------------------
#  Configuration
# ---------------------------------------------------------------------
if ($env:CNF) {
    $Cnf = $env:CNF
    Write-Host "CNF already set to $Cnf"
}
else {
    $Cnf = 'purpledoor3.cnf'
    Write-Host "Setting CNF to $Cnf"
}

if (-not (Test-Path -LiteralPath $Cnf -PathType Leaf)) {
    Write-Host "$Red$Cnf not found in $(Get-Location).$Reset"
    exit 1
}

$CertFolder = "certificates-$Cnf"
$RootKey    = Join-Path $CertFolder 'root-ca.key'
$RootCrt    = Join-Path $CertFolder 'root-ca.crt'
$RootSrl    = Join-Path $CertFolder 'root-ca.srl'

# ---------------------------------------------------------------------
#  First-time setup
# ---------------------------------------------------------------------
function Invoke-Setup {
    if (Test-Path -LiteralPath $RootKey) {
        throw ("$RootKey already exists. Running setup again would replace your root CA`n" +
               'and invalidate every certificate it has issued. Move it away first if that is really what you want.')
    }

    if (Test-Path -LiteralPath $CertFolder) {
        Write-Host 'Sub folder already exists'
    }
    else {
        New-Item -ItemType Directory -Path $CertFolder | Out-Null
    }

    $f = @{
        ServerKey   = Join-Path $CertFolder 'server.key'
        ServerCsr   = Join-Path $CertFolder 'server.csr'
        ServerCrt   = Join-Path $CertFolder 'server.crt'
        ServerChain = Join-Path $CertFolder 'server-chain.crt'
        ClientKey   = Join-Path $CertFolder 'client.key'
        ClientCsr   = Join-Path $CertFolder 'client.csr'
        ClientCrt   = Join-Path $CertFolder 'client.crt'
        ClientP12   = Join-Path $CertFolder 'client.p12'
    }

    # Passphrases are handed to openssl through environment variables
    # (env:rootPhrase), so they never appear on a command line.
    Write-Host ''
    $env:rootPhrase   = Read-Passphrase 'Enter the passphrase to use for the root certificate' $Green
    Write-Host ''
    $env:serverPhrase = Read-Passphrase 'Enter the passphrase for the server key' $Blue

    # ------------------------------------------------------------------
    #  1. Root CA
    # ------------------------------------------------------------------
    Write-Host ''
    Write-Host "${Green}Creating root-ca.key (Key)$Blue"
    Invoke-OpenSSL genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:4096 -aes-256-cbc -pass env:rootPhrase -out $RootKey

    # Self-signed root certificate, valid 10 years.
    Write-Host "${Green}Creating root-ca.crt (Certificate)$Blue"
    Invoke-OpenSSL req -config $Cnf -section root_req -new -x509 -key $RootKey -passin env:rootPhrase `
        -days 3650 -sha256 -extensions v3_root -out $RootCrt

    # ------------------------------------------------------------------
    #  2. HTTPS server certificate
    # ------------------------------------------------------------------
    Write-Host ''
    Write-Host "${Green}Creating a server key ($Blue$('server.key')$Green)$Blue"
    Invoke-OpenSSL genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -aes-256-cbc -pass env:serverPhrase -out $f.ServerKey

    Write-Host "${Green}Creating server certificate signing request$Blue"
    Invoke-OpenSSL req -config $Cnf -section server_req -new -key $f.ServerKey -passin env:serverPhrase -out $f.ServerCsr

    # Signed by the root CA. 397 days keeps it within browser/Apple limits.
    Write-Host "${Green}Signing server certificate for 397 days$Blue"
    Invoke-OpenSSL x509 -req -in $f.ServerCsr -CA $RootCrt -CAkey $RootKey -passin env:rootPhrase `
        -CAserial $RootSrl -CAcreateserial -days 397 -sha256 -extfile $Cnf -extensions v3_server -out $f.ServerCrt

    # Certificate chain file for web servers that want leaf + CA together.
    Write-Host "${Green}Creating certificate chain$Reset"
    $chain = (Get-Content -LiteralPath $f.ServerCrt -Raw) + (Get-Content -LiteralPath $RootCrt -Raw)
    [IO.File]::WriteAllText((Join-Path (Get-Location) $f.ServerChain), $chain, [Text.Encoding]::ASCII)

    # ------------------------------------------------------------------
    #  3. Generic mutual TLS client certificate
    # ------------------------------------------------------------------
    Write-Host ''
    Write-Host "${Green}Making client certificate key$Blue"
    Invoke-OpenSSL genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out $f.ClientKey

    Write-Host "${Green}Making client certificate signing request$Blue"
    Invoke-OpenSSL req -config $Cnf -section client_req -new -key $f.ClientKey -out $f.ClientCsr

    Write-Host "${Green}Signing client certificate for 365 days$Blue"
    Invoke-OpenSSL x509 -req -in $f.ClientCsr -CA $RootCrt -CAkey $RootKey -passin env:rootPhrase `
        -CAserial $RootSrl -days 365 -sha256 -extfile $Cnf -extensions v3_client -out $f.ClientCrt

    # PKCS#12 bundle for importing into Windows or a browser (you will be
    # asked for an export password). 3DES/SHA-1 is used so that older
    # versions of Windows and other systems can import it.
    Write-Host "${Green}Bundling client certificate and key (you will be asked for an export password)$Blue"
    Invoke-OpenSSL pkcs12 -export -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 `
        -inkey $f.ClientKey -in $f.ClientCrt -certfile $RootCrt -name "$Org mTLS Client" -out $f.ClientP12

    # ------------------------------------------------------------------
    #  4. Verify
    # ------------------------------------------------------------------
    Write-Host ''
    Write-Host "${Green}Verifying certificates$Blue"
    Invoke-OpenSSL verify -CAfile $RootCrt $f.ServerCrt $f.ClientCrt
    Invoke-OpenSSL x509 -in $f.ServerCrt -noout -ext 'subjectAltName,extendedKeyUsage'

    Write-Host "$Reset"
    Write-Host 'Done.'
    Write-Host ''
    Show-Files @(
        , @('Root key file:',                  $RootKey)
        , @('Root self-signed certificate:',   $RootCrt)
        , @('Server key:',                     $f.ServerKey)
        , @('Server signing request:',         $f.ServerCsr)
        , @('Server certificate root signed:', $f.ServerCrt)
        , @('Chained certificate:',            $f.ServerChain)
        , @('Client certificate key:',         $f.ClientKey)
        , @('Client certificate request:',     $f.ClientCsr)
        , @('Client certificate:',             $f.ClientCrt)
        , @('PKCS#12 bundle for Windows:',     $f.ClientP12)
    ) $White
}

# ---------------------------------------------------------------------
#  Certificate for one person
# ---------------------------------------------------------------------
function Invoke-Person([string]$PersonName, [string]$PersonEmail) {
    if ($PersonEmail -notmatch '^[^@\s/]+@[^@\s/]+\.[^@\s/]+$') {
        throw "`"$PersonEmail`" does not look like an email address."
    }
    if (-not (Test-Path -LiteralPath $RootKey) -or -not (Test-Path -LiteralPath $RootCrt)) {
        throw 'Root CA not found. Run .\make-certs.ps1 with no arguments first.'
    }

    # File names come from the email address: jane@purpledoor3.net -> jane_purpledoor3.net
    $base = Join-Path $CertFolder ($PersonEmail -replace '@', '_')
    $key = "$base.key"; $csr = "$base.csr"; $crt = "$base.crt"; $p12 = "$base.p12"

    if ((Test-Path -LiteralPath $crt) -or (Test-Path -LiteralPath $key)) {
        throw "$crt or $key already exists. Delete or move them first to reissue."
    }

    # "/" and "\" have special meaning inside -subj, so escape them in the name.
    $subjName = $PersonName -replace '\\', '\\' -replace '/', '\/'

    # The root CA passphrase is asked for once and reused for signing.
    $env:rootPhrase = ConvertTo-PlainText (Read-Host -AsSecureString -Prompt "${Purple}Enter the root CA passphrase$White")
    Write-Host $Reset -NoNewline

    # Check the passphrase now, so a typo doesn't leave half-made files behind.
    # (ErrorActionPreference is relaxed here because Windows PowerShell 5.1
    # would otherwise treat openssl's redirected error message as fatal.)
    $ErrorActionPreference = 'Continue'
    & openssl pkey -in $RootKey -passin env:rootPhrase -noout 2>$null
    $ErrorActionPreference = 'Stop'
    if ($LASTEXITCODE -ne 0) {
        throw 'The root CA passphrase is incorrect.'
    }

    Write-Host "${Purple}Creating user key$Reset"
    Invoke-OpenSSL genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out $key

    Write-Host "${Purple}Creating user signing request$Reset"
    Invoke-OpenSSL req -config $Cnf -section client_req -new -key $key `
        -subj "/O=$Org/OU=Clients/CN=$subjName/emailAddress=$PersonEmail" -out $csr

    Write-Host "${Purple}Creating user certificate$Reset"
    Invoke-OpenSSL x509 -req -in $csr -CA $RootCrt -CAkey $RootKey -passin env:rootPhrase `
        -CAserial $RootSrl -CAcreateserial -days 365 -sha256 -extfile $Cnf -extensions v3_client -out $crt

    Write-Host "${Purple}Creating PKCS#12 bundle (you will be asked for an export password)$Reset"
    Invoke-OpenSSL pkcs12 -export -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 `
        -inkey $key -in $crt -certfile $RootCrt -name $PersonName -out $p12

    Invoke-OpenSSL verify -CAfile $RootCrt $crt
    Invoke-OpenSSL x509 -in $crt -noout -subject -ext subjectAltName

    Write-Host ''
    Show-Files @(
        , @('User key file:',                    $key)
        , @('User certificate signing request:', $csr)
        , @('User certificate:',                 $crt)
        , @('User PKCS#12:',                     $p12)
    ) $Blue
    Write-Host "Give $p12 and its export password to $PersonName."
}

# ---------------------------------------------------------------------
#  Main
# ---------------------------------------------------------------------
$exitCode = 0
try {
    if (-not $Mode) {
        Invoke-Setup
    }
    elseif ($Mode -eq 'person') {
        if (-not $Name -or -not $Email) { Show-Usage }
        Invoke-Person $Name $Email
    }
    else {
        Show-Usage
    }
}
catch {
    Write-Host $Reset
    Write-Host "$Red$($_.Exception.Message)$Reset"
    Write-Host 'A command failed. Stopping.'
    $exitCode = 1
}
finally {
    # Don't leave passphrases lying around in the session.
    Remove-Item Env:rootPhrase, Env:serverPhrase -ErrorAction SilentlyContinue
    Write-Host $Reset -NoNewline
}
exit $exitCode

<#
=====================================================================
 Testing mutual TLS locally (run in two separate PowerShell windows,
 from inside the certificates folder):

 Server - requires a client certificate signed by the root CA
 (asks for the server key passphrase):
   openssl s_server -accept 4433 -cert server.crt -key server.key -CAfile root-ca.crt -Verify 1 -www

 Client:
   openssl s_client -connect 192.168.1.8:4433 -servername www.purpledoor3.net -CAfile root-ca.crt -cert client.crt -key client.key
=====================================================================
#>
