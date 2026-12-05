#!/bin/zsh
# sign-app.zsh <app>: sign an app built on this Mac with a certificate that stays the same.
# macOS remembers privacy answers (Downloads, Local Network) per signature, and an ad-hoc
# signature changes with every rebuild. The certificate is self-signed, made once per Mac and
# kept in its own keychain file, so the login keychain is never touched. Falls back to an
# ad-hoc signature if anything here fails.
set -u
target="${1:?usage: sign-app.zsh <app>}"
dir="${SW_SIGNING_DIR:-$HOME/Library/Application Support/SolidWorks Maker Signing}"
keychain="$dir/signing.keychain-db"

adhoc() {
  codesign --force --sign - "$target" >/dev/null 2>&1
}
[[ "${SW_ADHOC_SIGNING:-0}" == 1 ]] && { adhoc; exit; }

create_identity() {
  local work password
  mkdir -p "$dir" && chmod 700 "$dir" || return 1
  rm -f -- "$keychain" "$dir/password" "$dir/identity"
  work="$(mktemp -d "$dir/.create.XXXXXX")" || return 1
  {
    password="$(/usr/bin/openssl rand -hex 24)" || return 1
    cat > "$work/req.cnf" <<'CNF'
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = SolidWorks Maker Local Signing
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF
    /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 7300 -config "$work/req.cnf" \
      -keyout "$work/key.pem" -out "$work/cert.pem" >/dev/null 2>&1 || return 1
    /usr/bin/openssl pkcs12 -export -inkey "$work/key.pem" -in "$work/cert.pem" \
      -out "$work/identity.p12" -passout "pass:$password" >/dev/null 2>&1 || return 1
    security create-keychain -p "$password" "$keychain" || return 1
    security set-keychain-settings "$keychain" || return 1
    security unlock-keychain -p "$password" "$keychain" || return 1
    security import "$work/identity.p12" -k "$keychain" -P "$password" -T /usr/bin/codesign >/dev/null || return 1
    # Lets codesign use the key without a keychain access prompt.
    security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$keychain" >/dev/null || return 1
    security find-certificate -Z "$keychain" | awk '/^SHA-1 hash:/ {print $3; exit}' > "$dir/identity" || return 1
    [[ -s "$dir/identity" ]] || return 1
    (umask 077; print -r -- "$password" > "$dir/password")
  } always {
    rm -rf -- "$work"
  }
}

sign_with_identity() {
  local identity password line
  local -a original
  identity="$(<"$dir/identity")" && password="$(<"$dir/password")" || return 1
  security unlock-keychain -p "$password" "$keychain" 2>/dev/null || return 1
  # codesign only finds identities in keychains on the search list; add this one just for
  # the signature, then put the list back as it was.
  security list-keychains -d user | while IFS= read -r line; do
    line="${line#"${line%%[![:space:]]*}"}"; original+=("${line//\"/}")
  done
  (( ${#original} )) || return 1
  {
    security list-keychains -d user -s "${original[@]}" "$keychain" || return 1
    codesign --force --sign "$identity" "$target" >/dev/null 2>&1
  } always {
    security list-keychains -d user -s "${original[@]}"
  }
}

if [[ ! -f "$keychain" || ! -s "$dir/identity" || ! -s "$dir/password" ]]; then
  create_identity 2>/dev/null || { adhoc; exit; }
fi
sign_with_identity 2>/dev/null || adhoc
