#!/bin/bash
# Offline contract: token input, child environment and command-line refusal.
set -euo pipefail
SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SETUP_SCRIPT=${SETUP_SCRIPT:-"$SCRIPT_DIR/../setup.sh"}
TEMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/setup-transport.XXXXXX")
trap 'rm -rf "$TEMP_DIR"' EXIT
FIXTURE=not-a-real-token-transport-fixture
export FIXTURE
mkdir -p "$TEMP_DIR/bin" "$TEMP_DIR/package/deployment/scripts"
fail() { echo "FAIL: $*" >&2; exit 1; }
cat > "$TEMP_DIR/bin/curl" <<'STUB'
#!/bin/bash
set -euo pipefail
: > "$CURL_CALLED"
[[ ! ${CORCO_SETUP_TOKEN+x} ]] || exit 91
[[ "$*" != *"$FIXTURE"* ]] || exit 92
output=""; url=""; config=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        -o) output=$2; shift 2 ;;
        --config) config=$2; shift 2 ;;
        https://*) url=$1; shift ;;
        *) shift ;;
    esac
done
if [ "$config" = - ]; then
    while IFS= read -r line; do
        case "$line" in
            url\ =\ *) url=${line#url = \"}; url=${url%\"} ;;
        esac
    done
fi
[[ "$url" != *"$FIXTURE"* ]] || exit 93
case "$url" in
    */api/download) printf '{"download_url":"https://download.example/release.tar.gz","sha256":"%s","version":"v-test"}' "$RELEASE_SHA" ;;
    */api/client) printf '%s' '{"domain":"example.test","company_name":"Example","consultant_email":"support@example.test"}' ;;
    https://download.example/release.tar.gz) cp "$RELEASE_ARCHIVE" "$output" ;;
    *) exit 94 ;;
esac
STUB
chmod +x "$TEMP_DIR/bin/curl"
cat > "$TEMP_DIR/package/deployment/scripts/setup.sh" <<'STUB'
#!/bin/bash
printf '%s\n' "$@" > "$ARGV_CAPTURE"
printf '%s\n' "${CORCO_SETUP_TOKEN:-}" > "$ENV_CAPTURE"
exit 0
case unused in
    --resume) ;;
esac
STUB
build_release() {
    tar -czf "$TEMP_DIR/release.tar.gz" -C "$TEMP_DIR/package" deployment
    if command -v sha256sum >/dev/null 2>&1; then
        RELEASE_SHA=$(sha256sum "$TEMP_DIR/release.tar.gz" | awk '{print $1}')
    else
        RELEASE_SHA=$(shasum -a 256 "$TEMP_DIR/release.tar.gz" | awk '{print $1}')
    fi
    export RELEASE_SHA
}
export RELEASE_ARCHIVE="$TEMP_DIR/release.tar.gz"
build_release
run_case() {
    local label=$1 route=$2
    shift 2
    mkdir -p "$TEMP_DIR/$label"
    (
        cd "$TEMP_DIR/$label"
        export CURL_CALLED="$TEMP_DIR/$label/curl-called"
        export ARGV_CAPTURE="$TEMP_DIR/$label/argv" ENV_CAPTURE="$TEMP_DIR/$label/env"
        export PATH="$TEMP_DIR/bin:/usr/bin:/bin"
        if [ "$route" = env ]; then
            CORCO_SETUP_TOKEN="$FIXTURE" bash "$SETUP_SCRIPT" "$@" </dev/null
        else
            printf '%s\n' "$FIXTURE" | bash "$SETUP_SCRIPT" "$@"
        fi
    ) > "$TEMP_DIR/$label/output" 2>&1
}
assert_transport() {
    local label=$1
    [ -f "$TEMP_DIR/$label/argv" ] || fail "$label did not launch"
    ! grep -Fq "$FIXTURE" "$TEMP_DIR/$label/argv" || fail "$label leaked token into release argv"
    printf '%s\n' "$FIXTURE" > "$TEMP_DIR/expected-env"
    cmp "$TEMP_DIR/expected-env" "$TEMP_DIR/$label/env" || fail "$label lost token environment"
}
run_case environment env --resume || fail 'environment route failed'
assert_transport environment
printf '%s\n' '--domain=example.test' '--consultant=support@example.test' '--resume' > "$TEMP_DIR/expected-argv"
cmp "$TEMP_DIR/expected-argv" "$TEMP_DIR/environment/argv" || fail 'release arguments changed'
for spelling in equals split; do
    args=("--token=$FIXTURE")
    if [ "$spelling" = split ]; then args=(--token "$FIXTURE"); fi
    if run_case "$spelling" env "${args[@]}"; then fail "$spelling token argument accepted"; fi
    [ ! -e "$TEMP_DIR/$spelling/curl-called" ] || fail "$spelling reached curl"
    grep -Fq CORCO_SETUP_TOKEN "$TEMP_DIR/$spelling/output" || fail 'missing safe input route'
    ! grep -Fq "$FIXTURE" "$TEMP_DIR/$spelling/output" || fail 'refusal printed token'
done
if ( : </dev/tty ) 2>/dev/null; then
    echo 'Skipping pipe case: controlling terminal exists; prompt suite covers it.'
else
    run_case pipe pipe || fail 'pipe route failed'
    assert_transport pipe
fi
printf '%s\n' '#!/bin/bash' ': > "$ARGV_CAPTURE"' > "$TEMP_DIR/package/deployment/scripts/setup.sh"
build_release
if run_case old env --resume; then fail 'old release accepted'; fi
grep -Fq 'Error: downloaded release v-test does not accept the setup token outside argv (CORCO_SETUP_TOKEN).' "$TEMP_DIR/old/output" || fail 'missing old-release refusal'
[ ! -e "$TEMP_DIR/old/argv" ] || fail 'old release launched'
echo 'setup token transport contract test passed'
