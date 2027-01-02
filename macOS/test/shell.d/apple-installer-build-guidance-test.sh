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

# The experimental switches must never reach a distribution build. Stop before
# any compilation, signing or output creation, including sealed developer builds
# paired with a distribution identity.
for flag in AURORA_COMPACT_STUB AURORA_KEEP_IMAGES; do
  for mode in stock distribution; do
    args=("$flag=1")
    if [[ $mode == distribution ]]; then
      args+=(AURORA_DEVELOPER_BUILD=1 AURORA_APP_SIGNING_IDENTITY=Local)
    fi
    if env -i PATH="$work/bin:$PATH" "${args[@]}" bash "$ROOT/Packaging/build-app.sh" \
      "$release" "$work/output" > "$work/out" 2> "$work/err"; then
      fail "experimental feature accepted in $mode build"
    fi
    if [[ $mode == stock ]]; then
      grep -Fq "$flag requires a sealed developer build" "$work/err" || fail "missing developer guard"
    else
      grep -Fq "$flag is not allowed in signed distribution builds" "$work/err" || fail "missing distribution guard"
    fi
    [[ ! -e $work/output ]] || fail "denied build created an app"
  done
  check_guidance AURORA_DEVELOPER_BUILD=1 "$flag=1"
done
pass "experimental installer policies require an ad-hoc developer build"

if env -i PATH="$work/bin:$PATH" AURORA_DEVELOPER_BUILD=1 AURORA_CUSTOM_CAPACITY_POLICY=1 \
  bash "$ROOT/Packaging/build-app.sh" "$release" "$work/output" > "$work/out" 2> "$work/err"; then
  fail "retired unsafe capacity switch accepted"
fi
grep -Fq "the macOS reserve is required" "$work/err" || fail "missing reserve guard"
pass "retired capacity switch fails closed"
