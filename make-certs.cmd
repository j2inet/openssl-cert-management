@echo off
REM =====================================================================
REM  make-certs.cmd
REM  Creates the purple door 3 root CA, HTTPS server certificate and
REM  mutual TLS client certificate using purpledoor3.cnf.
REM
REM  Run from a command prompt in the folder that holds purpledoor3.cnf,
REM  with C:\Program Files\OpenSSL\bin first in your Path.
REM
REM  Usage:
REM    make-certs.cmd                                    First-time setup
REM    make-certs.cmd person "Full Name" email@domain    Certificate for one person
REM
REM  Passphrases and names cannot contain the characters  & ^ | < > " %
REM  Names also cannot contain  / or \
REM =====================================================================
setlocal
for /f %%a in ('echo prompt $E ^| cmd') do set "ESC=%%a"
SET ANSI_RED=%ESC%[31m
SET ANSI_RESET=%ESC%[0m
SET ANSI_GREEN=%ESC%[32m
SET ANSI_PURPLE=%ESC%[35m
SET ANSI_BLUE=%ESC%[36m
set ANSI_WHITE=%ESC%[37m

set "ORG=purple door 3"

REM  %CNF% inside the parentheses would be expanded before the set runs,
REM  so the message prints the name directly.
if defined CNF (
    @echo CNF already set to %CNF%
) else (
    set "CNF=purpledoor3.cnf"
    @echo Setting CNF to purpledoor3.cnf
)

if not exist "%CNF%.cnf" (
    echo %ANSI_RED%The configuration [%CNF%] not found in the current folder.%ANSI_RESET%
    exit /b 1
)

SET "certfolder=certificates-%CNF%"


if /i "%~1"=="person" goto :person
if not "%~1"=="" goto :usage

REM  Don't replace an existing root CA: that would invalidate every
REM  certificate it has issued.
if exist "%certfolder%\root-ca.key" goto :ca_exists

if not exist "%certfolder%\" (
    mkdir "%certfolder%"
) else (
    @echo Sub folder already exists
)

set "rootPhrase="
set "rootPhraseCheck="
echo %ANSI_GREEN%
set /p "rootPhrase=Enter the passphrase to use for the root certificate:%ANSI_WHITE% "
set /p "rootPhraseCheck=%ANSI_GREEN%Enter the passphrase again to validate it:%ANSI_WHITE%            "
echo %ANSI_RESET%
if not defined rootPhrase goto :empty_phrase
if "%rootPhrase%"=="%rootPhraseCheck%" (
    echo Verification passed
) else (
    echo %ANSI_RED% Different passwords were entered. This script is being aborted. Please be careful with your entries. %ANSI_RESET%
    goto :error
)

set "serverPhrase="
set "serverPhraseCheck="
echo %ANSI_BLUE%
set /p "serverPhrase=Enter the passphrase for the server certificate:%ANSI_WHITE% "
set /p "serverPhraseCheck=%ANSI_BLUE%Enter the passphrase again to validate it      :%ANSI_WHITE% "
echo %ANSI_RESET%
if not defined serverPhrase goto :empty_phrase
if "%serverPhrase%"=="%serverPhraseCheck%" (
    echo Server phrase verification passed
) else (
    echo %ANSI_RED% Different phrases were entered. This script is being aborted. Please be careful about entering the same phrase value twice.%ANSI_RESET%
    goto :error
)

REM ---------------------------------------------------------------------
REM  1. Root CA
REM ---------------------------------------------------------------------
REM  Private key, encrypted with AES-256 using the root passphrase.
echo.
@echo Creating root-ca.key (Key)
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:4096 -aes-256-cbc -pass env:rootPhrase -out "%certfolder%\root-ca.key" || goto :error

REM  Self-signed root certificate, valid 10 years.

@echo Creating root-ca.crt (Certificate)
echo %ANSI_BLUE%
openssl req -config "%CNF%.cnf" -section root_req -new -x509 -key "%certfolder%\root-ca.key" -days 3650 -sha256 -extensions v3_root -passin env:rootPhrase -out "%certfolder%\root-ca.crt" || goto :error


REM ---------------------------------------------------------------------
REM  2. HTTPS server certificate
REM ---------------------------------------------------------------------
REM  -aes-256-cbc is what makes -pass encrypt the key. Without a cipher,
REM  genpkey ignores -pass and saves the key unencrypted. Your web server
REM  will need this passphrase (or a decrypted copy of the key) to start.
echo.
@echo %ANSI_GREEN%Creating a server key (%ANSI_BLUE%server.key%ANSI_GREEN%) %ANSI_BLUE%
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -aes-256-cbc -pass env:serverPhrase -out "%certfolder%\server.key" || goto :error
echo %ANSI_GREEN%
openssl req -config "%CNF%.cnf" -section server_req -new -key "%certfolder%\server.key" -passin env:serverPhrase -out "%certfolder%\server.csr" || goto :error
echo %ANSI_RESET%
@echo Signing server certificate for 397 days
REM  Signed by the root CA. 397 days keeps it within browser/Apple limits.
echo %ANSI_BLUE%
openssl x509 -req -in "%certfolder%\server.csr" -CA "%certfolder%\root-ca.crt" -CAkey "%certfolder%\root-ca.key" -CAserial "%certfolder%\root-ca.srl" -CAcreateserial -days 397 -sha256 -extfile "%CNF%.cnf" -extensions v3_server -passin env:rootPhrase -out "%certfolder%\server.crt" || goto :error
echo %ANSI_RESET%
@echo Creating certificate chain
REM  Certificate chain file for web servers that want leaf + CA together.
copy /b "%certfolder%\server.crt" + "%certfolder%\root-ca.crt" "%certfolder%\server-chain.crt" >nul || goto :error

REM ---------------------------------------------------------------------
REM  3. Mutual TLS client certificate
REM ---------------------------------------------------------------------
@echo Making client certificate key
echo %ANSI_BLUE%
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "%certfolder%\client.key" || goto :error
echo %ANSI_RESET%
@echo Making client certificate signing request
echo %ANSI_GREEN%
openssl req -config "%CNF%.cnf" -section client_req -new -key "%certfolder%\client.key" -out "%certfolder%\client.csr" || goto :error
echo %ANSI_RESET%
@echo Signing client certificate for 365 days
echo.
echo %ANSI_BLUE%
openssl x509 -req -in "%certfolder%\client.csr" -CA "%certfolder%\root-ca.crt" -CAkey "%certfolder%\root-ca.key" -CAserial "%certfolder%\root-ca.srl" -days 365 -sha256 -extfile "%CNF%.cnf" -extensions v3_client -passin env:rootPhrase -out "%certfolder%\client.crt" || goto :error
echo %ANSI_RESET%
REM  PKCS#12 bundle for importing into browsers / Windows certificate store
REM  (you will be asked for an export password). 3DES/SHA-1 is used so that
REM  older versions of Windows and other systems can import it.
@echo Bundling client certificate and key
echo %ANSI_GREEN%
openssl pkcs12 -export -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 -inkey "%certfolder%\client.key" -in "%certfolder%\client.crt" -certfile "%certfolder%\root-ca.crt" -name "%ORG% mTLS Client" -out "%certfolder%\client.p12" || goto :error
echo %ANSI_RESET%
REM ---------------------------------------------------------------------
REM  4. Verify
REM ---------------------------------------------------------------------
echo Verifying certificates
echo %ANSI_GREEN%
openssl verify -CAfile "%certfolder%\root-ca.crt" "%certfolder%\server.crt" "%certfolder%\client.crt" || goto :error
@echo %ANSI_RESET% Almost done
echo %ANSI_BLUE%
openssl x509 -in "%certfolder%\server.crt" -noout -ext subjectAltName,extendedKeyUsage

echo.
echo %ANSI_RESET%Done.
echo.
@echo %ANSI_GREEN%Root key file:                  %ANSI_WHITE%%certfolder%\root-ca.key
@echo %ANSI_GREEN%Root self-signed certificate:   %ANSI_WHITE%%certfolder%\root-ca.crt
@echo %ANSI_GREEN%Server key:                     %ANSI_WHITE%%certfolder%\server.key
@echo %ANSI_GREEN%Server signing request:         %ANSI_WHITE%%certfolder%\server.csr
@echo %ANSI_GREEN%Server certificate root signed: %ANSI_WHITE%%certfolder%\server.crt
@echo %ANSI_GREEN%Chained certificate:            %ANSI_WHITE%%certfolder%\server-chain.crt
@echo %ANSI_GREEN%Client certificate key:         %ANSI_WHITE%%certfolder%\client.key
@echo %ANSI_GREEN%Client certificate request:     %ANSI_WHITE%%certfolder%\client.csr
@echo %ANSI_GREEN%Client certificate:             %ANSI_WHITE%%certfolder%\client.crt
@echo %ANSI_GREEN%PKCS#12 bundle for Windows:     %ANSI_WHITE%%certfolder%\client.p12
echo %ANSI_RESET%
goto :eof

:person
set "PNAME=%~2"
set "PEMAIL=%~3"
if "%PNAME%"=="" goto :usage
if "%PEMAIL%"=="" goto :usage
if not "%~4"=="" goto :usage

REM  The email address must contain an @.
if "%PEMAIL:@=%"=="%PEMAIL%" goto :bad_email

if not exist "%certfolder%\root-ca.key" goto :no_ca
if not exist "%certfolder%\root-ca.crt" goto :no_ca

REM  File names come from the email address: jane@purpledoor3.net -> jane_purpledoor3.net
set "BASE=%PEMAIL:@=_%"
if exist "%certfolder%\%BASE%.crt" goto :person_exists
if exist "%certfolder%\%BASE%.key" goto :person_exists

@echo %ANSI_PURPLE%Creating user key%ANSI_RESET%
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "%certfolder%\%BASE%.key" || goto :error
@echo %ANSI_PURPLE%Creating user signing request%ANSI_RESET%
openssl req -config "%CNF%.cnf" -section client_req -new -key "%certfolder%\%BASE%.key" -subj "/O=%ORG%/OU=Clients/CN=%PNAME%/emailAddress=%PEMAIL%" -out "%certfolder%\%BASE%.csr" || goto :error
@echo %ANSI_PURPLE%Creating user certificate (enter the root CA passphrase)%ANSI_RESET%
openssl x509 -req -in "%certfolder%\%BASE%.csr" -CA "%certfolder%\root-ca.crt" -CAkey "%certfolder%\root-ca.key" -CAserial "%certfolder%\root-ca.srl" -CAcreateserial -days 365 -sha256 -extfile "%CNF%.cnf" -extensions v3_client -out "%certfolder%\%BASE%.crt" || goto :error
@echo %ANSI_PURPLE%Creating PKCS#12 bundle (choose an export password)%ANSI_RESET%
openssl pkcs12 -export -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 -inkey "%certfolder%\%BASE%.key" -in "%certfolder%\%BASE%.crt" -certfile "%certfolder%\root-ca.crt" -name "%PNAME%" -out "%certfolder%\%BASE%.p12" || goto :error

openssl verify -CAfile "%certfolder%\root-ca.crt" "%certfolder%\%BASE%.crt" || goto :error

@echo  %ANSI_GREEN%User key file:                    %ANSI_BLUE%"%certfolder%\%BASE%.key"
@echo  %ANSI_GREEN%User certificate signing request: %ANSI_BLUE%"%certfolder%\%BASE%.csr"
@echo  %ANSI_GREEN%User certificate:                 %ANSI_BLUE%"%certfolder%\%BASE%.crt"
@echo  %ANSI_GREEN%User PKCS#12:                     %ANSI_BLUE%"%certfolder%\%BASE%.p12"
@echo %ANSI_RESET%
echo Give %BASE%.p12 and its export password to %PNAME%.

goto :eof

:usage
echo Usage:
echo   make-certs.cmd                                    First-time setup
echo   make-certs.cmd person "Full Name" email@domain    Certificate for one person
exit /b 1

:bad_email
echo %ANSI_RED%"%PEMAIL%" does not look like an email address.%ANSI_RESET%
exit /b 1

:no_ca
echo %ANSI_RED%Root CA not found in %certfolder%. Run make-certs.cmd with no arguments first.%ANSI_RESET%
exit /b 1

:ca_exists
echo %ANSI_RED%%certfolder%\root-ca.key already exists. Running setup again would replace your root CA
echo and invalidate every certificate it has issued. Move it away first if
echo that is really what you want.%ANSI_RESET%
exit /b 1

:person_exists
echo %ANSI_RED%%BASE%.crt or %BASE%.key already exists in %certfolder%. Delete or move them first to reissue.%ANSI_RESET%
exit /b 1

:empty_phrase
echo %ANSI_RED%The passphrase cannot be empty.%ANSI_RESET%
exit /b 1

:error
echo %ANSI_RESET%
echo.
echo %ANSI_RED%A command failed. Stopping.%ANSI_RESET%
exit /b 1

REM =====================================================================
REM  Testing mutual TLS locally (run in two separate command prompts,
REM  from inside the certificates folder):
REM
REM  Server - requires a client certificate signed by the root CA
REM  (asks for the server key passphrase):
REM    openssl s_server -accept 4433 -cert server.crt -key server.key -CAfile root-ca.crt -Verify 1 -www
REM
REM  Client:
REM    openssl s_client -connect 192.168.1.8:4433 -servername www.purpledoor3.net -CAfile root-ca.crt -cert client.crt -key client.key
REM =====================================================================
