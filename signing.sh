# Code signing for build.sh (sourced). Island, NetSpeed and MacHealth share one certificate,
# "Claude Projects Code Signing", kept in your login keychain. With a fixed certificate the app's
# identity stays the same across rebuilds and updates, so macOS keeps the permissions you gave it.
#
# The first time any of the three is built on a Mac, a certificate is made for that Mac (self-signed:
# it is yours and never leaves the keychain; it isn't sent anywhere and can't sign anything for anyone
# else). macOS then asks once for your Mac's login password so the signing tool may use it: type it
# and click "Always Allow". If you click Deny (or anything goes wrong) the app is signed "ad-hoc"
# instead: it works the same, but macOS may ask for its permissions again after each update.

IDENTITY="Claude Projects Code Signing"
SIGN_KEYCHAIN="${SIGN_KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}"

has_identity() {
    security find-identity -p codesigning "$SIGN_KEYCHAIN" 2>/dev/null | grep -q "\"$IDENTITY\""
}

make_identity() {
    local tmp pass
    tmp=$(mktemp -d) || return 1
    pass=$(openssl rand -hex 16)          # protects the file below only while it's imported
    cat > "$tmp/cert.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $IDENTITY
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CNF
    openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$tmp/cert.cnf" \
            -keyout "$tmp/key.pem" -out "$tmp/cert.pem" 2>/dev/null &&
    openssl pkcs12 -export -inkey "$tmp/key.pem" -in "$tmp/cert.pem" -name "$IDENTITY" \
            -out "$tmp/id.p12" -passout "pass:$pass" &&
    security import "$tmp/id.p12" -k "$SIGN_KEYCHAIN" -P "$pass" -T /usr/bin/codesign >/dev/null
    local ok=$?
    rm -rf "$tmp"                          # the private key now lives only in the keychain
    return $ok
}

# sign_app <path to .app>
sign_app() {
    if ! has_identity; then
        echo "Making the signing certificate \"$IDENTITY\" in your login keychain (once per Mac)."
        echo "If macOS asks for your login password for codesign, type it and click Always Allow."
        make_identity || echo "Couldn't make the certificate; signing ad-hoc instead."
    fi
    if has_identity && codesign --force --keychain "$SIGN_KEYCHAIN" --sign "$IDENTITY" "$1" 2>/dev/null; then
        echo "Signed with \"$IDENTITY\"."
    else
        has_identity && echo "Signing with the certificate wasn't allowed; signing ad-hoc instead."
        codesign --force --sign - "$1"
    fi
}
