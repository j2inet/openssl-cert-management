#!/usr/bin/env bash
# =====================================================================
#  make-certs.sh
#  purple door 3 private PKI, using purpledoor3.cnf.
#
#  Usage (in the folder that holds purpledoor3.cnf):
#
#    ./make-certs.sh
#        First-time setup: creates the root CA, the HTTPS server
#        certificate and a generic mutual TLS client certificate.
#
#    ./make-certs.sh person "Jane Doe" jane@purpledoor3.net
#        Issues a mutual TLS client certificate for one person, signed
#        by the existing root CA. Creates jane_purpledoor3.net.key,
#        .crt and .p12 (the .p12 is what you give to that person).
#
#  macOS note: /usr/bin/openssl on macOS is LibreSSL, which does not
#  support "req -section". Install OpenSSL 3 with Homebrew:
#      brew install openssl@3
#  This script finds the Homebrew copy automatically, or you can point
#  it at any OpenSSL 3 binary:  OPENSSL=/path/to/openssl ./make-certs.sh
# =====================================================================
set -euo pipefail

CNF="purpledoor3.cnf"
ORG="purple door 3"

usage() {
    echo "Usage:"
    echo "  $0                                  First-time setup (root CA, server, client)"
    echo "  $0 person \"Full Name\" email@domain   Certificate for one person"
    exit 1
}

# ---------------------------------------------------------------------
#  Find an OpenSSL 3.x binary
# ---------------------------------------------------------------------
find_openssl() {
    if [[ -z "${OPENSSL:-}" ]]; then
        if command -v brew >/dev/null 2>&1 && [[ -x "$(brew --prefix openssl@3 2>/dev/null)/bin/openssl" ]]; then
            OPENSSL="$(brew --prefix openssl@3)/bin/openssl"
        else
            OPENSSL="$(command -v openssl || true)"
        fi
    fi

    if [[ -z "$OPENSSL" ]] || ! "$OPENSSL" version | grep -q '^OpenSSL [3-9]'; then
        echo "OpenSSL 3.0 or later is required (found: $("${OPENSSL:-openssl}" version 2>/dev/null || echo none))." >&2
        echo "Install it with: brew install openssl@3" >&2
        exit 1
    fi

    if [[ ! -f "$CNF" ]]; then
        echo "$CNF not found in $(pwd)." >&2
        exit 1
    fi

    echo "Using $("$OPENSSL" version) at $OPENSSL"
    echo
}

# PKCS#12 bundle for importing into Keychain Access or a browser
# (you will be asked for an export password). 3DES/SHA-1 is used because
# macOS Keychain may not import the OpenSSL 3 default (AES-256) format.
#   $1 = base file name, $2 = friendly name shown in Keychain/browser
make_p12() {
    "$OPENSSL" pkcs12 -export -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 \
        -inkey "$1.key" -in "$1.crt" -certfile root-ca.crt \
        -name "$2" -out "$1.p12"
}

# ---------------------------------------------------------------------
#  First-time setup
# ---------------------------------------------------------------------
full_setup() {
    if [[ -f root-ca.key ]]; then
        echo "root-ca.key already exists. Running setup again would replace your root CA" >&2
        echo "and invalidate every certificate it has issued. Move it away first if" >&2
        echo "that is really what you want." >&2
        exit 1
    fi

    # 1. Root CA -------------------------------------------------------
    # Private key, encrypted with AES-256 (you will be asked for a passphrase).
    "$OPENSSL" genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:4096 -aes-256-cbc -out root-ca.key

    # Self-signed root certificate, valid 10 years.
    "$OPENSSL" req -config "$CNF" -section root_req -new -x509 -key root-ca.key \
        -days 3650 -sha256 -extensions v3_root -out root-ca.crt

    # 2. HTTPS server certificate --------------------------------------
    "$OPENSSL" genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out server.key

    "$OPENSSL" req -config "$CNF" -section server_req -new -key server.key -out server.csr

    # Signed by the root CA. 397 days keeps it within browser/Apple limits.
    "$OPENSSL" x509 -req -in server.csr -CA root-ca.crt -CAkey root-ca.key -CAcreateserial \
        -days 397 -sha256 -extfile "$CNF" -extensions v3_server -out server.crt

    # Certificate chain file for web servers that want leaf + CA together.
    cat server.crt root-ca.crt > server-chain.crt

    # 3. Generic mutual TLS client certificate -------------------------
    "$OPENSSL" genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out client.key

    "$OPENSSL" req -config "$CNF" -section client_req -new -key client.key -out client.csr

    "$OPENSSL" x509 -req -in client.csr -CA root-ca.crt -CAkey root-ca.key -CAserial root-ca.srl \
        -days 365 -sha256 -extfile "$CNF" -extensions v3_client -out client.crt

    make_p12 client "$ORG mTLS Client"

    # Keep private keys readable only by you.
    chmod 600 root-ca.key server.key client.key client.p12

    # 4. Verify --------------------------------------------------------
    "$OPENSSL" verify -CAfile root-ca.crt server.crt client.crt
    "$OPENSSL" x509 -in server.crt -noout -ext subjectAltName,extendedKeyUsage
}

# ---------------------------------------------------------------------
#  Certificate for one person
# ---------------------------------------------------------------------
person_cert() {
    local name="$1" email="$2"

    if [[ -z "$name" || -z "$email" ]]; then
        usage
    fi
    if [[ ! "$email" =~ ^[^@[:space:]/]+@[^@[:space:]/]+\.[^@[:space:]/]+$ ]]; then
        echo "\"$email\" does not look like an email address." >&2
        exit 1
    fi
    if [[ ! -f root-ca.key || ! -f root-ca.crt ]]; then
        echo "Root CA not found. Run $0 with no arguments first." >&2
        exit 1
    fi

    # File names come from the email address: jane@purpledoor3.net -> jane_purpledoor3.net
    local base="${email//@/_}"
    if [[ -e "$base.crt" || -e "$base.key" ]]; then
        echo "$base.crt or $base.key already exists. Delete or move them first to reissue." >&2
        exit 1
    fi

    # "/" and "\" have special meaning inside -subj, so escape them in the name.
    local subj_name="${name//\\/\\\\}"
    subj_name="${subj_name//\//\\/}"

    "$OPENSSL" genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$base.key"

    "$OPENSSL" req -config "$CNF" -section client_req -new -key "$base.key" \
        -subj "/O=$ORG/OU=Clients/CN=$subj_name/emailAddress=$email" -out "$base.csr"

    "$OPENSSL" x509 -req -in "$base.csr" -CA root-ca.crt -CAkey root-ca.key \
        -CAserial root-ca.srl -CAcreateserial \
        -days 365 -sha256 -extfile "$CNF" -extensions v3_client -out "$base.crt"

    make_p12 "$base" "$name"

    chmod 600 "$base.key" "$base.p12"

    "$OPENSSL" verify -CAfile root-ca.crt "$base.crt"
    "$OPENSSL" x509 -in "$base.crt" -noout -subject -ext subjectAltName

    echo
    echo "Give $base.p12 and its export password to $name."
}

# ---------------------------------------------------------------------
#  Main
# ---------------------------------------------------------------------
case "${1:-}" in
    "")
        find_openssl
        full_setup
        ;;
    person)
        [[ $# -eq 3 ]] || usage
        find_openssl
        person_cert "$2" "$3"
        ;;
    *)
        usage
        ;;
esac

echo
echo "Done."

# =====================================================================
#  Trusting the root CA on this Mac (asks for your admin password):
#    sudo security add-trusted-cert -d -r trustRoot \
#        -k /Library/Keychains/System.keychain root-ca.crt
#
#  Testing mutual TLS locally (run in two separate Terminal windows):
#
#  Server - requires a client certificate signed by the root CA:
#    openssl s_server -accept 4433 -cert server.crt -key server.key -CAfile root-ca.crt -Verify 1 -www
#
#  Client (use client.crt/key or a person's, e.g. jane_purpledoor3.net.crt/key):
#    openssl s_client -connect 192.168.1.8:4433 -servername www.purpledoor3.net \
#        -CAfile root-ca.crt -cert client.crt -key client.key
# =====================================================================
