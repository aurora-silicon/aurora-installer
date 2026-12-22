#!/bin/bash
set -euo pipefail
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
release="$work/release inputs"
mkdir -p "$release" "$work/bin"
cp "$ROOT/Release/release.json" "$release/"
# Use an invalid key to stop at the real size check before any build or signing.
printf short > "$release/trust-root.ed25519.pub"
cat > "$work/bin/stat" <<'STAT'
#!/bin/bash
[[ $1 == -f && $2 == %z ]] || exit 1
wc -c < "$3"
STAT
chmod +x "$work/bin/stat"

check_guidance() {
  if env -i PATH="$work/bin:$PATH" "$@" bash "$ROOT/Packaging/build-app.sh" \
    "$release" "$work/output" > "$work/out" 2> "$work/err"; then
    fail "an invalid trust root stopped the build"
  fi
  grep -Fq "must contain exactly 32 bytes" "$work/err" || fail "reached trust root check" "$(cat "$work/err")"
  [[ ! -s $work/out && ! -e $work/output ]] || fail "diagnostics stay on stderr and leave no app"
}

check_guidance
grep -Fq "release channels" "$work/err" || fail "bare release explains missing channels"
grep -Fq "prepare-distribution-release.py" "$work/err" || fail "bare release names the preparation tool"
grep -Fq "AURORA_DEVELOPER_BUILD=1" "$work/err" || fail "ad-hoc build explains the developer flag"
grep -Fq "build-developer-pkg.sh" "$work/err" || fail "ad-hoc build explains helper installation"

mkdir -p "$release/Profiles/fedora-gnome"
cp "$release/release.json" "$release/Profiles/fedora-gnome/"
check_guidance
! grep -Fq "release channels" "$work/err" || fail "profile supplied but warning shown"
grep -Fq "build-developer-pkg.sh" "$work/err" || fail "profiles alone cannot install the helper"

check_guidance AURORA_DEVELOPER_BUILD=1
! grep -Fq "AURORA_DEVELOPER_BUILD=1" "$work/err" || fail "developer build advised to rebuild"
grep -Fq "build-developer-pkg.sh" "$work/err" || fail "developer build still needs its package"

check_guidance AURORA_APP_SIGNING_IDENTITY=Local AURORA_TEAM_ID=ABCDEFGHIJ
! grep -Fq "build-developer-pkg.sh" "$work/err" || fail "named identity advised to install developer package"
pass "source builds explain missing profiles and ad-hoc helper requirements independently"

# A 32-byte key that isn't the root compiled into the app stops the build; the
# repository's own passes on to the next check, two exclusive profiles.
root_check() {
  if env -i PATH="$work/bin:$PATH" AURORA_PRIVATE_PLAIN_TEST=1 AURORA_PRIVATE_LIMINE_TEST=1 \
    bash "$ROOT/Packaging/build-app.sh" "$release" "$work/output" > "$work/out" 2> "$work/err"; then
    fail "the build stopped before assembling an app"
  fi
  [[ ! -s $work/out && ! -e $work/output ]] || fail "the refusal stays on stderr and leaves no app"
}
head -c 32 /dev/zero > "$release/trust-root.ed25519.pub"
root_check
grep -Fq "is not the trust root identity.conf names" "$work/err" ||
  fail "another trust root stops the build" "$(cat "$work/err")"
cp "$ROOT/Release/trust-root.ed25519.pub" "$release/trust-root.ed25519.pub"
root_check
grep -Fq "mutually exclusive" "$work/err" || fail "the configured trust root is accepted" "$(cat "$work/err")"
pass "only the trust root compiled into the app can be bundled"
