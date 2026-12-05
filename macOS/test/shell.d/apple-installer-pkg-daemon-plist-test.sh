#!/bin/bash

set -euo pipefail

source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"
source "$ROOT/Packaging/identity.conf"
source "$ROOT/Packaging/client-requirement.sh"
helper_id=$INSTALLER_HELPER_IDENTIFIER
app_id=$INSTALLER_APP_IDENTIFIER
team=ABCDE12345
anchored="anchor apple generic and identifier \"$app_id\""
markers=" and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13]"
developer_id="$anchored$markers and certificate leaf[subject.OU] = \"$team\""

test_tmp=$(mktemp -d)
trap 'rm -rf "$test_tmp"' EXIT

pkg_dir=$ROOT/Packaging/pkg
derive=$pkg_dir/derive-daemon-plist

make_app() {
  local app=$1 bundle_program=$2 helper=${3:-Contents/Library/LaunchServices/$helper_id}
  mkdir -p "$app/Contents/Library/LaunchDaemons" "$app/$(dirname "$helper")"
  printf '#!/bin/sh\n' >"$app/$helper"
  python3 - "$app/Contents/Library/LaunchDaemons/$helper_id.plist" "$bundle_program" "$helper_id" "$developer_id" <<'PY'
import plistlib, sys
plistlib.dump({
    "Label": sys.argv[3],
    "BundleProgram": sys.argv[2],
    "MachServices": {sys.argv[3]: True},
    "UserName": "root",
    "KeepAlive": False,
    "EnvironmentVariables": {"OMARCHY_CLIENT_CODE_SIGNING_REQUIREMENT": sys.argv[4]},
}, open(sys.argv[1], "wb"))
PY
}

read_plist() {
  python3 -c 'import plistlib, sys, json; print(json.dumps(plistlib.load(open(sys.argv[1], "rb")), sort_keys=True))' "$1"
}

app="$test_tmp/$INSTALLER_APP_NAME.app"
make_app "$app" Contents/Library/LaunchServices/$helper_id
out=$test_tmp/daemon.plist
helper_copy=$test_tmp/helper-copy
program=$("$derive" "$app" "$out" "$helper_copy")
[[ $program == "/Library/PrivilegedHelperTools/$helper_id" ]] ||
  fail "the derived daemon Program is the helper's copy in /Library/PrivilegedHelperTools" "$program"
derived=$(read_plist "$out")
grep -Fq "\"Program\": \"/Library/PrivilegedHelperTools/$helper_id\"" <<<"$derived" ||
  fail "the derived plist records the absolute Program in /Library/PrivilegedHelperTools"
! grep -Fq '/Applications' <<<"$derived" || fail "the derived plist names nothing under /Applications"
! grep -Fq '"BundleProgram"' <<<"$derived" || fail "the derived plist drops the bundle-relative BundleProgram"
grep -Fq "\"Label\": \"$helper_id\"" <<<"$derived" || fail "the derived plist keeps the Label"
grep -Fq "\"$helper_id\": true" <<<"$derived" || fail "the derived plist keeps the Mach service"
grep -Fq '"UserName": "root"' <<<"$derived" || fail "the derived plist keeps the root UserName"
grep -Fq 'OMARCHY_CLIENT_CODE_SIGNING_REQUIREMENT' <<<"$derived" || fail "the derived plist keeps the client requirement"
installer_client_requirement_form "$(python3 -c 'import plistlib, sys; print(plistlib.load(open(sys.argv[1], "rb"))["EnvironmentVariables"]["OMARCHY_CLIENT_CODE_SIGNING_REQUIREMENT"])' "$out")" "$app_id" >/dev/null ||
  fail "the derived plist keeps a client requirement the helper accepts"
cmp -s "$helper_copy" "$app/Contents/Library/LaunchServices/$helper_id" ||
  fail "the app's helper is copied to the helper output"
[[ $(stat -c %a "$helper_copy" 2>/dev/null || stat -f %Lp "$helper_copy") == 755 ]] ||
  fail "the helper copy is mode 0755"
pass "the system daemon plist runs the helper's copy in /Library/PrivilegedHelperTools"

app_missing="$test_tmp/Missing.app"
make_app "$app_missing" Contents/Library/LaunchServices/$helper_id
rm "$app_missing/Contents/Library/LaunchServices/$helper_id"
if "$derive" "$app_missing" "$test_tmp/missing.plist" "$test_tmp/helper-rejected" >/dev/null 2>&1; then
  fail "derivation rejects a helper that is missing inside the app"
fi
app_escape="$test_tmp/Escape.app"
make_app "$app_escape" ../../../usr/bin/true
if "$derive" "$app_escape" "$test_tmp/escape.plist" "$test_tmp/helper-rejected" >/dev/null 2>&1; then
  fail "derivation rejects a BundleProgram that escapes the bundle"
fi
app_absolute="$test_tmp/Absolute.app"
make_app "$app_absolute" /usr/bin/true
if "$derive" "$app_absolute" "$test_tmp/absolute.plist" "$test_tmp/helper-rejected" >/dev/null 2>&1; then
  fail "derivation rejects an absolute BundleProgram"
fi
pass "derivation fails closed on missing, escaping, or absolute helper paths"

! grep -Eq 'launchctl bootstrap system "\$PLIST" 2>/dev/null \|\|' "$pkg_dir/scripts/postinstall" ||
  fail "postinstall no longer hides launchctl bootstrap failures"
grep -Fq 'exit 1' "$pkg_dir/scripts/postinstall" || fail "postinstall fails the package when the daemon cannot load"
for builder in "$pkg_dir/build-pkg.sh" "$ROOT/Packaging/build-developer-pkg.sh" \
  "$ROOT/Packaging/private-test/build-review-pkg.sh"; do
  grep -Fq 'derive-daemon-plist' "$builder" || fail "$(basename "$builder") derives the daemon plist"
  grep -Fq 'Library/PrivilegedHelperTools/$INSTALLER_HELPER_IDENTIFIER' "$builder" ||
    fail "$(basename "$builder") installs the helper into /Library/PrivilegedHelperTools"
  ! grep -Eq 'derive-daemon-plist.*/Applications' "$builder" ||
    fail "$(basename "$builder") does not point the daemon at /Applications"
done
grep -Fq 'daemon Program must be $helper_program' "$pkg_dir/build-pkg.sh" || fail "build-pkg.sh fails on any other daemon Program"
pass "the package builder and postinstall fail closed on an unloadable daemon"
[[ ! -e $test_tmp/helper-rejected ]] || fail "a rejected derivation copies no helper"
make_app "$test_tmp/dir-target.app" Contents/Library/LaunchServices/$helper_id
"$derive" "$test_tmp/dir-target.app" "$test_tmp/ok.plist" "$test_tmp/ok-helper" >/dev/null || fail "the same app derives with a file helper output"
mkdir -p "$test_tmp/a-directory"
if "$derive" "$test_tmp/dir-target.app" "$test_tmp/dir.plist" "$test_tmp/a-directory" >/dev/null 2>&1; then
  fail "derivation rejects a directory as the helper output"
fi
if "$derive" "$test_tmp/dir-target.app" "$test_tmp/rel.plist" relative/helper >/dev/null 2>&1; then
  fail "derivation rejects a relative helper output"
fi
pass "derivation refuses a directory or relative helper output (the old install-location form)"

# check-helper-bom, with lsbom replaced by a stub printing a fixture listing.
bom_check=$pkg_dir/check-helper-bom
printf 'bom' >"$test_tmp/Bom"
cat >"$test_tmp/lsbom" <<'STUB'
#!/bin/bash
[[ $1 == -p && $2 == fmug ]] || exit 9
cat "$BOM_LISTING"
STUB
chmod +x "$test_tmp/lsbom"
bom_with() {
  printf '%b' "$1" >"$test_tmp/listing"
  LSBOM=$test_tmp/lsbom BOM_LISTING=$test_tmp/listing "$bom_check" "$test_tmp/Bom" "$helper_id" >/dev/null 2>&1
}
good_dir='./Library/PrivilegedHelperTools\t40755\t0\t0\n'
good_helper="./Library/PrivilegedHelperTools/$helper_id\t100755\t0\t0\n"
bom_with ".\t40755\t0\t0\n./Library\t40755\t0\t0\n$good_dir$good_helper" ||
  fail "a Bom with a root:wheel 0755 helper passes"
bom_with "$good_dir./Library/PrivilegedHelperTools/$helper_id\t100755\t501\t20\n" &&
  fail "a helper owned by another user fails the Bom check"
bom_with "$good_dir./Library/PrivilegedHelperTools/$helper_id\t100775\t0\t0\n" &&
  fail "a group-writable helper fails the Bom check"
bom_with "$good_dir./Library/PrivilegedHelperTools/$helper_id\t120755\t0\t0\n" &&
  fail "a symlinked helper fails the Bom check"
bom_with "./Library/PrivilegedHelperTools\t40755\t501\t0\n$good_helper" &&
  fail "a helper directory owned by another user fails the Bom check"
bom_with "$good_dir" && fail "a Bom without the helper fails the check"
grep -Fq 'check-helper-bom' "$pkg_dir/build-pkg.sh" || fail "build-pkg.sh checks the helper's Bom entry"
grep -Fq 'check-helper-bom' "$ROOT/Packaging/build-developer-pkg.sh" ||
  fail "build-developer-pkg.sh checks the helper's Bom entry"
grep -Fq 'codesign --verify --strict -R="$helper_requirement" "$root$helper_program"' "$pkg_dir/build-pkg.sh" ||
  fail "build-pkg.sh verifies the staged helper's signature"
grep -Fq 'derive-daemon-plist' "$ROOT/Packaging/private-test/build-tester-pkg.sh" ||
  fail "build-tester-pkg.sh derives its daemon plist so recovery and restore-image requirements survive"
grep -Fq '"$release_dir/Profiles/"*/release.json' "$ROOT/Packaging/private-test/build-adhoc-app.sh" ||
  fail "build-adhoc-app.sh updates profile release descriptors with the private helper requirement"
grep -Fq '"$release_dir/Profiles/"*/release.json' "$ROOT/Packaging/private-test/build-tester-pkg.sh" ||
  fail "build-tester-pkg.sh verifies profile release descriptors match the private helper requirement"
pass "the packages' Bom must install the helper root:wheel 0755"

# The packagers hold the daemon's client requirement to the forms the helper
# accepts (HelperClientRequirement.enforced); any other text, even one that
# compiles, stops the helper at launch and launchd respawns it forever.
hash=$(printf 'a%.0s' {1..40})
form_of() { installer_client_requirement_form "$1" "$app_id"; }
[[ $(form_of "$developer_id") == developer-id ]] || fail "the Developer ID form is accepted"
[[ $(form_of "$anchored and certificate leaf[subject.OU] = \"$team\"") == legacy-team ]] ||
  fail "the team-only form earlier releases wrote is accepted"
for pin in "$hash" "$(printf '0%.0s' {1..40})"; do
  [[ $(form_of "identifier \"$app_id\" and cdhash H\"$pin\"") == cdhash ]] ||
    fail "an exact cdhash pin is accepted: $pin"
done
[[ $(form_of never) == never ]] || fail "the deny-all requirement is accepted"
refused=(
  ""
  "always"
  "anchor apple"
  "anchor apple generic"
  "anchor trusted"
  "identifier \"$app_id\""
  "$anchored"
  "anchor apple generic and certificate leaf[subject.OU] = \"$team\""
  "${developer_id/$app_id/other.app}"
  "anchor apple generic and identifier \"other.app\" and certificate leaf[subject.OU] = \"$team\""
  "identifier \"other.app\" and cdhash H\"$hash\""
  "identifier \"$app_id\" and cdhash H\"$(printf '0%.0s' {1..64})\""
  "$anchored and certificate leaf[field.1.2.840.113635.100.6.1.13] and certificate leaf[subject.OU] = \"$team\""
  "$anchored and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[subject.OU] = \"$team\""
  "${developer_id/$team/abcde12345}"
  "${developer_id/$team/ABCDE1234}"
  "${developer_id/$team/ABCDE12345\" or \"ABCDE12345}"
  "$developer_id or anchor apple"
  "$developer_id or always"
  "always or $developer_id"
  " $developer_id"
  "$developer_id"$'\n'
  "identifier \"$app_id\" and cdhash H\"$hash\" or always"
  "identifier \"$app_id\" and cdhash H\"${hash:1}\""
  "identifier \"$app_id\" and cdhash H\"${hash^^}\""
  "cdhash H\"$hash\""
  "never or always"
)
for requirement in "${refused[@]}"; do
  if form_of "$requirement" >/dev/null; then
    fail "a requirement the helper refuses is refused at package time: '$requirement'"
  fi
done
swift_source=$ROOT/Sources/AuroraAppleInstaller/HelperClientRequirement.swift
for text in 'certificate 1[field.1.2.840.113635.100.6.2.6]' 'certificate leaf[field.1.2.840.113635.100.6.1.13]' \
  'certificate leaf[subject.OU] = \"' 'and cdhash H\"[0-9a-f]{40}\"' '[A-Z0-9]{10}' 'denyAll = "never"'; do
  grep -Fq -- "$text" "$swift_source" || fail "the package check mirrors the helper's accepted forms: $text"
done
grep -Fq 'installer_client_requirement_form "$requirement"' "$pkg_dir/build-pkg.sh" ||
  fail "build-pkg.sh refuses a client requirement the helper refuses"
grep -Fq 'installer_client_requirement_form "$requirement"' "$ROOT/Packaging/build-developer-pkg.sh" ||
  fail "build-developer-pkg.sh checks the exact pin it writes"
pass "packaging accepts exactly the client requirements the helper accepts"
