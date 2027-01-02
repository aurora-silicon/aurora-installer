# Machine owner that follows the Linux user (design)

Status: design for review. No code is written for it, and no code will be until this document is approved. It builds on [`macOS/docs/stub-owner.md`](../../macOS/docs/stub-owner.md) (what an owner is, the partial-write rules, flow C) and on the first-boot disk-password hand-over in aurora-platform (`libexec/aurora-firstboot`, `libexec/aurora-password-hook`). Each step below is marked **proven** (done on our Macs, with the evidence named), **built** (code exists, not yet run on hardware for this purpose) or **unproven** (needs a hardware row before anything depends on it).

## Goal

Every Aurora installation stays upgradable: stub firmware, Stage 1 and system firmware updates keep working even after the person deletes macOS. To change a volume group's boot policy, Apple requires the password of an owner of that group. So the Aurora stub needs an owner of its own. Today it borrows the macOS owner, and that owner disappears with macOS.

The person should never manage that owner separately. The installer creates it, the first-boot setup gives it the person's Linux username and password, and later changes to the Linux account carry over to it. `aurora-stub` can make other Linux accounts owners, and can list and remove them.

If a Mac has no usable owner, `aurora-stub` stops with one line ("No machine owner is set up for this Aurora installation; stub and firmware upgrades are not possible.") and does nothing else. There is no recovery path and no workaround.

## What an owner is (summary of what we know)

- **Proven (ours):** an owner of a volume group is a user who holds a password-wrapped key-encryption key (KEK) record in that group's Data-volume keybag. `diskutil apfs listUsers` shows them with `VolumeOwner` true. Recovery takes owner names from the group's Preboot `var/db/AdminUserRecoveryInfo.plist`, `AllUsersInfo.plist` and `CryptoUserInfo.plist` (`traces/installer/20261127-owner-record-provenance`, `20261202-oobe-install`).
- **Proven (ours):** the Secure Enclave's owner proof for a boot-policy change takes only the password, that user's KEK record, the container's volume-key record and a session context. Any owner whose KEK unwraps is accepted, whichever group the record comes from (`traces/installer/20261130-linux-owner-proof`). Linux already does this proof itself and commits policies with it (J616s 12-07, J316s 12-14; `aurora-stub policy`).
- **Proven (ours):** a stub our installer makes has no crypto users of its own; its keybag holds only the volume-key record. Its enrolment borrows the macOS owner, and `aurora-stub create --owner-container/--owner-mount` (apfs#81) copies that owner's Preboot records into the new group. The KEK record itself stays on the macOS Data volume, so deleting macOS deletes the owner (the "Aurora Alarm" case in the UPGRADE-FLOW lane: Preboot names an owner, the keybag has no record, the owner-records call returns ENOKEY).
- **Apple (public):** the first user who gets a password on a volume with no secure-token holder normally gets the first token and becomes the first owner. Later users get a token only through an existing token holder. Lowering security and installing a custom kernel are allowed only in the group's own paired recoveryOS (1TR), under an owner's password. Sources at the end.

So what we need is a KEK record for a stub-local account in the stub's own Data keybag, plus matching Preboot records. That account is the "machine owner" below.

## Target state

1. The stub's Data volume is encrypted with a keybag (already true for Linux-made stubs since 12-07, `aurora-stub create --data encrypted`).
2. It holds at least one KEK record for a stub-local account (the machine owner), with `VolumeOwner` true.
3. The stub's Preboot owner records list exactly those accounts, and their usernames match the Linux accounts they follow.
4. The password of each machine owner is the password of its Linux account. No secret other than that password can authorize the owner once first-boot setup is done.
5. A record on the Linux root, `/var/lib/aurora/machine-owners` (root-only, no secrets), maps each Linux UID to its owner's GeneratedUID, so renames and password changes find the right record.

## Lifecycle

```
install (macOS app or Recovery)        first boot (OOBE)              later
  create stub account "aurora-owner"     person creates Linux account    passwd / GNOME / KDE password change
  password = temporary secret T          PAM hands the password over     -> owner password follows (old+new)
  make it a volume owner                 owner renamed + re-passworded   usermod -l / rename
  store T for first boot only            T destroyed                     -> owner name follows
                                                                         aurora-stub owner link/list/unlink
```

### The temporary secret T

- 32 random bytes from the installer's system random source, encoded as 52 base32 characters (a valid APFS passphrase, 256 bits). It is generated once per installation and never written to the install journal: APFS local snapshots on the macOS side could keep a journal copy after it was removed. A resumed install that finds the owner already created but no verified hand-over copy rotates the owner's password to a fresh T (authorized by the macOS owner, flow A) instead of reading an old one back.
- It authorizes exactly one account (the new machine owner), on exactly one Mac. A copy of T is useless on another Mac, because the owner record it unwraps exists only in this stub's keybag. That makes it machine-bound without extra work.
- Single use: first-boot setup uses T once, as the old password in the password change. After that T opens nothing.
- Its copies are deleted right after the hand-over (see "Storage options"). Deletion is not erasure on an SSD or on copy-on-write Btrfs, and old blocks may survive. The guarantee is that T is dead: after the hand-over it no longer unwraps any owner record, so a surviving copy opens nothing.

## Flows

### A. Installed from macOS (existing macOS owner)

1. The macOS app (Stage 2 installer) already asks for the macOS owner's authorization (`MachineOwnerAuthorization`, `NativeSourceOwnerAdmission`). It creates the stub and, as today, copies the macOS owner's Preboot records so the first enrolment can use that owner. **Built.**
2. New: in the stub's Data volume it creates a local account `aurora-owner` (offline directory record, the same code `RecoveryAccountCore` uses for the recovery account), with password T and secure-token grant *allowed* (no `;DisabledTags;SecureToken`). **Built** for the recovery account; T and the token setting are new.
3. New: the account becomes a volume owner under the macOS owner's authorization. Three candidate mechanisms, in order of preference:
   - (a) In the stub's 1TR, during the enrolment visit the person is already making, the enrol runner calls Apple's own tools with the macOS owner password it already asks for (once, same prompt), granting `aurora-owner` a token. Which tool works on a non-booted Data volume from recoveryOS is **unproven**.
   - (b) From Linux, on first boot, with the macOS owner's proof (which Linux already performs, **proven**), ask the enclave to wrap the volume key for the new account and add that KEK record to the stub keybag. Linux writes stub keybags already (**proven** for the volume-key record); adding a user KEK record is **unproven**.
   - (c) Apple's Startup Disk "Authorize Users…" in Recovery, as the current recovery-account flow does. **Built and used** (`RecoveryAccountCore`, `InstallerView` text), but it makes the person type both passwords in Apple's dialog, and T is not something they can type. Only used as a lab fallback, never as the product flow.
4. The enrol visit itself (bputil + kmutil) keeps using the macOS owner, as today. Nothing about the J616s upgrade or today's flows changes.
5. T goes into hand-over storage (below) and the first boot continues with "First boot".

### B. Installed from Recovery with no macOS (no owner anywhere)

1. The Mac is activated (Activate Mac in recoveryOS; Apple requires this before any LocalPolicy can be made).
2. The Recovery installer creates the stub and the `aurora-owner` account with password T, secure-token grant allowed. With no token holder on the volume, this account should receive the first token and become the first owner (`oobe-install` branch, M1 "first-token bootstrap"). **Unproven**: the row in `kits/test/20261202-oobe-install/RUNBOOK.md` on the J615 has not run.
3. The stub's first LocalPolicy and the Stage 1 enrolment are authorized as `aurora-owner`, with the installer supplying T to `bless`/`bputil` itself. The person never sees T. **Unproven** (depends on step 2).
4. T goes into hand-over storage; first boot continues as in flow A.

If step 2 fails on hardware (no first token without Setup Assistant), flow B cannot create an owner, and Aurora-only installs from Recovery stay at "No machine owner" until Apple's model gives us a way. Flow A does not depend on flow B. Until the first-token row passes, the Recovery installer's completion screen says plainly that this installation has no machine owner and won't be able to take stub or firmware upgrades, so nobody finds out on upgrade day.

### C. A Mac that is already installed (migration)

The upgrade tool (`aurora-stub upgrade-stub`, owned by UPGRADE-FLOW) already uses an owner. While macOS still exists, a new `aurora-stub owner adopt` creates the machine owner from the running Linux session, with the person's Linux password as the new owner's password, authorized by the macOS owner's proof (mechanism A.3(b)), then writes the UID map. If macOS is already gone and no stub-local owner exists, it prints the one-line refusal.

## First boot: hand-over to the Linux account

This reuses the disk-password hand-over the first-boot setup already has, generalized so owner hand-over does not depend on disk encryption being enabled. Today `aurora-firstboot` captures the password the person sets in Plasma Setup or GNOME Initial Setup through `pam_exec ... expose_authtok aurora-password-hook` on the greeter's first sign-in (`plasmalogin`, `sddm`, `gdm-password`, with `plasmalogin-autologin` / `sddm-autologin` gated by `--gate`), and `setup_text` (minimal, Arch, Omarchy, NixOS text wizard) already holds the plaintext password in memory. To make the machine owner independent of disk encryption:

- Track owner hand-over with its own marker (`/var/lib/aurora/firstboot/owner-linked`, separate from `disk-rekeyed`).
- Keep `arm_password_hooks` and the autologin `--gate` active whenever *either* disk rekey *or* owner hand-over is pending, including when disk encryption was declined (`phase=declined`) or uses a separate disk password.
- Call `disarm_password_hooks` and `retire_declared_hooks` only after both pending tasks have finished, so a transient owner hand-over failure after a successful disk rekey still retries at the next sign-in.
- In `setup_text`, run the owner hand-over directly alongside `protect_disk` before clearing the password from memory.

Steps on first boot:

1. `aurora/owner-handover` on the ESP carries `esp_serial` (the mounted ESP's FAT volume serial), `stub_group_uuid` (matching `/proc/device-tree/chosen/apfs-preboot-uuid`), `owner_guid` (`aurora-owner`'s GeneratedUID) and `T`. Like `aurora/install-ids`, the initrd logs and ignores a file whose `esp_serial` or `stub_group_uuid` does not match this boot, preventing cross-install or reused-ESP mix-ups. If the root is encrypted, the initrd moves the file into `/var/lib/aurora/firstboot/owner-secret` on the encrypted root (0600, root, SELinux label of the first-boot state), syncs, then deletes the ESP copy. If the person declined encryption (`phase=declined`), it stays on the ESP until the hand-over, because a plaintext Btrfs root is no better than the ESP and moving it would only add a copy. Either way the window ends at the hand-over.
2. When the hook receives the owner's password (first graphical sign-in, or directly in `setup_text`), `aurora-firstboot` runs the owner hand-over before it retires the temporary disk key (if any):
   - check the owner set before changing anything: the stub's own Data-volume keybag must hold **only** `aurora-owner`'s KEK record and no other user KEK records (in flow A the macOS owner's KEK record stays on the macOS Data volume, not in the stub keybag), and the stub's Preboot records must list only the expected accounts (`aurora-owner`, plus the recorded bootstrap macOS owner GUID if flow A has not yet replaced Preboot via `updatePreboot`). Anyone who held T before the hand-over could have authorized an extra owner (Startup Disk "Authorize Users…" in the stub's 1TR, or the enclave call), and that owner would outlive T. Any extra KEK record or Preboot name is treated as tampering: the hand-over stops with one line ("This Mac's owner list was changed before setup finished; Aurora did not link your account. See <doc link>."), T is kept so nothing is lost, and nothing is linked silently.
   - change the owner's password from T to the new password (old T, new password: enclave-mediated rewrap of the KEK record, written from Linux). **Unproven**: Linux has done the owner proof and keybag writes, but not a password change. The step is resumable: before and after the change, it checks which of T or the new password passes the owner proof.
   - rename the owner: rewrite the username in the stub's Preboot records and in the stub Data's directory record, keeping the GeneratedUID. Recovery and `bputil -u` then offer the Linux username. **Unproven** on writes to the stub's Data directory from Linux; Preboot record writes from Linux are **proven** (apfs#81). Once published and verified, this stub-local owner satisfies the same standalone-owner requirement that `MacOSRemoval` currently checks via `RecoveryAccountCore`'s `finalized` phase, replacing the manual "Create Recovery Account…" step.
   - prove the result: the owner proof passes with the new password and fails with T; the Preboot records name the new username; the stub Data keybag still holds only that owner's KEK record.
   - write the UID map and `/var/lib/aurora/firstboot/owner-linked`, then delete T and sync (T is already dead at this point, see above).
3. If the enclave refuses or a write fails, T is kept, `owner-linked` is not written (so the greeter hook stays armed), and the setup reports one line ("Aurora could not link your account to the Mac's owner; it will try again at the next sign-in") and retries at the next sign-in. The disk rekey is independent and is not blocked by this.
4. Fallback if the Linux password change is not possible at all (A.3(b)-style enclave call refused): the next Recovery visit (the next upgrade trip) does it with Apple's own `diskutil apfs changePassphrase <stub Data> -user <GeneratedUID>`, old T (read from hand-over storage the initrd left for Recovery, see options) and the new password typed once in the enrol runner's prompt. T then stays stored until that visit, which is a longer exposure; this fallback needs Ryan's explicit OK.

### Per distribution

All four distributions already wire `pam_aurora_sep_fde.so` (Secure Enclave LUKS password follow) into the PAM password stack right after `pam_unix` succeeds. `pam_aurora_owner.so` must reuse and coordinate with that same mechanism per distribution so both modules compose without colliding on `pam_unix` jump counts:

| distribution | account created by | where the password is captured | hook mechanism | notes |
|---|---|---|---|---|
| Fedora (GNOME / KDE) | GNOME Initial Setup / Plasma Setup | first `gdm-password` / `plasmalogin` / `sddm` sign-in | first boot: existing `pam_exec expose_authtok` in the greeter's PAM file; later changes: add `-password optional pam_aurora_owner.so` inside `fedora-aurora`'s existing `authselect-vendor-local` post-`pam_unix` block in `system-auth`/`password-auth` (`[success=ok default=N]` -> `pam_aurora_sep_fde.so` -> `pam_aurora_owner.so` -> `sufficient pam_permit.so`, bumping `default=` so a `pam_unix` failure skips both). Never place it behind an unmodified `sufficient pam_unix.so` | covers `passwd`, `chpasswd`, greeters and expired-password logins, and survives RPM updates; SELinux: first-boot hook runs in `aurora_firstboot`, while `pam_aurora_owner`'s helper transitions to a dedicated domain following `aurora_sep_fde_t` (`aurora_sep.te`) with access to `/dev/sep-*` and stub metadata only |
| Arch / ALARM / Omarchy | `aurora-firstboot` text wizard (minimal and Omarchy), GNOME Initial Setup, or Plasma Setup | text wizard directly (including Omarchy); else first greeter sign-in | later changes: add `-password optional pam_aurora_owner.so` into the same managed `/etc/pam.d/system-auth` post-`pam_unix` block that `alarm-aurora`'s `sep-fde-pam` pacman hook already maintains (`[success=ok default=N]` -> optional follow modules -> `sufficient pam_permit.so` -> `required pam_deny.so`), never as a second competing rewrite of `system-auth` | `omarchy-aurora` disables `omarchy-firstboot.service` (`docs/boot-contract.txt`) and uses `aurora-firstboot`'s text wizard for the first account, then `greetd` (`omarchy-login`) + Arch's `system-auth` (no changes to sunset `omarchy-mac`) |
| Debian (and Ubuntu derivatives) | GNOME Initial Setup / Plasma Setup / `aurora-firstboot` text wizard (Ubuntu: `oem-config`) | first `gdm-password` / `sddm` sign-in, or text wizard directly | `/usr/share/pam-configs/aurora-owner` with `Password-Type: Additional` (matching `debian-aurora`'s `/usr/share/pam-configs/aurora-sep-fde`), which `pam-auth-update` places in `common-password`'s Additional block—reached only when `pam_unix` in the Primary block succeeds, and composable with `aurora-sep-fde` without editing jump counts | `oem-config` (Ubuntu) sets the password through `chpasswd` (no old password needed): at first boot the old password is T and is known, so this is fine |
| NixOS | `aurora-firstboot` text wizard, or declared in configuration | text wizard directly; with `mutableUsers = false` a declared `hashedPassword` never passes through PAM | NixOS module option `aurora.machineOwner.enable` coordinates with `nixos-aurora/modules/sep-luks.nix` `passwordRules` (`[success=ok default=N]` / `optional` / `pam_permit` / `pam_deny`), computing `default=` from the enabled follow modules instead of two modules colliding via `lib.mkForce` | a declared password change arrives with no plaintext: the module refuses `mutableUsers = false` together with `aurora.machineOwner.enable`, or the owner is linked once by `aurora-stub owner link` interactively |

## After setup: following the account

### Password changes

A small PAM module, `pam_aurora_owner.so` (type `password optional`), runs only after the Linux password has actually changed. A module can't observe whether `pam_unix` succeeded, so this comes from the post-`pam_unix` control-flag blocks above, never from module logic. Each distribution's integration gets a row proving the module runs on success and does not run when the change fails (a password rejected by pwquality, a wrong old password), tested both alone and alongside `pam_aurora_sep_fde.so`. In the `PAM_UPDATE_AUTHTOK` phase it reads `PAM_OLDAUTHTOK` and `PAM_AUTHTOK` and passes both, over a root-only socket with `SO_PEERCRED` checks, to `aurora-ownerd`. The daemon is socket-activated, root-only, and has no network access. It changes the owner's password with the same resumable steps as first boot. It never logs, stores or passes on either password: they stay in locked memory and are cleared after use. `passwd`, GNOME Settings and KDE's user module all go through PAM `chauthtok` for a user changing their own password, so all of them are covered.

Gaps, each with a defined result:
- **Admin reset without the old password** (`passwd user` as root, `chpasswd`, AccountsService "set password" by an admin, `usermod -p`): no old password, so the KEK record cannot be rewrapped. The owner keeps its previous password. The module marks the owner "out of sync" in the UID map, and the person sees one line at their next sign-in and in `aurora-stub owner list`: "Your Mac owner password is still your previous password. Run `aurora-stub owner sync` to update it." `sync` asks for the previous password once. An admin reset often happens because that password was forgotten, so the message also says the way out: "If you don't remember it, another owner can run `aurora-stub owner link` for you; with no other owner, stub and firmware upgrades will not be possible." With another owner, `unlink` and `link` replace the stale owner. With none it is the same dead end as no owner, and the person learns that now, not on upgrade day.
- **Lost both passwords:** that owner is unusable. Another owner, if one exists, still works. Otherwise the result is the one-line refusal; there is no recovery.
- **systemd-homed / LDAP / SSSD accounts:** not supported as machine owners in the first version; `link` refuses them by name.

### Username changes

`usermod -l` and AccountsService renames do not pass through PAM. A systemd path unit on `/etc/passwd` runs `aurora-stub owner sync --names`. The unit also fires for every `useradd` and package-created system user, so `sync --names` touches only UIDs in the UID map, does nothing when their names are unchanged, and is idempotent. If the new name collides with another account on the stub (Recovery lists owners by name), it changes nothing, marks the owner "name conflict" in `owner list` and says so in one line; the old name keeps working. Otherwise it compares each mapped UID with its current name and rewrites the owner's username in the stub's Preboot and directory records (no password needed; the KEK record is keyed by GeneratedUID). A deleted Linux account leaves its owner in place and marks it "orphaned" in `owner list`; only `unlink` removes owners.

### `aurora-stub owner` commands

- `owner list`: each owner with its Linux account (or "macOS", "orphaned", "out of sync"), read-only, no password.
- `owner link <user>`: makes another Linux account an owner. Asks for an existing owner's password (authorization) and the linked account's password (its new owner password), creates the stub account, its KEK record and Preboot records, then proves the new owner. Follows the publish-before-retire rules in `stub-owner.md`.
- `owner unlink <user>`: refuses to remove the last owner that passes the owner proof. Needs an existing owner's password.
- `owner sync`: retries an out-of-sync password change or rename.
- `owner adopt`: migration (flow C).
- Being in `wheel` does not make anyone an owner; ownership is granted explicitly, as `stub-owner.md` already says.

## Storage options for T between install and first boot

| option | readable by | exposure | wipe | verdict |
|---|---|---|---|---|
| ESP file `aurora/owner-handover` | anyone who boots any OS or mounts the ESP; any user on macOS can read a FAT volume | install until first boot (minutes, or until the person boots Linux) | if root is encrypted, initrd moves it to the encrypted root and deletes the ESP copy; if encryption was declined, it stays on the ESP until hand-over; deleted after hand-over (guarantee is that T is dead once rotated, not flash erasure) | **recommended** (same path and timing as `aurora/install-ids`; no new trust in NVRAM) |
| NVRAM variable | any user on macOS (`nvram -p` lists non-system variables); Linux root through the Apple NVRAM driver | same window, but survives disk erasure | delete the variable; NVRAM writes wear flash and need the driver's write path | not recommended |
| Stub Data volume (encrypted) | only the stub's owners and its Recovery | none outside the stub | Linux would need to write the stub's encrypted Data | later option once Linux writes to encrypted Data are proven |
| Inside the Linux root (LUKS) only | the temporary disk key is on `/boot`, so in practice the same as the ESP | install until the disk rekey | removed with the temporary key | not reachable: macOS cannot write ext4/btrfs at install time |

Mitigations that apply to the recommended option: T is 256-bit random and single use; it unwraps only this stub's `aurora-owner` record; `aurora/owner-handover` carries `esp_serial`, `stub_group_uuid` and `owner_guid` alongside T, is written and verified by read-back with a receipt (as `aurora/install-ids`), and the initrd logs and ignores any file whose `esp_serial`/`stub_group_uuid` mismatches or whose owner proof fails; and the first boot rotates `aurora-owner` off T and deletes the file. If the Mac is never booted into Linux, T stays on the ESP; `aurora-stub owner list` from any later Linux boot and the installer's completion screen both say so.

The pre-hand-over window is also why first boot checks the owner set, not just the one owner: whoever holds T can add an owner that outlives T, and the check in "First boot" refuses to link in that case.

Measured boot: T is not measured. Binding it to a Stage 1/2 measurement would need a sealing key at install time, and the macOS app has none. Not proposed for the first version.

## Threat model

| attacker | with T exposed (before first boot) | after hand-over |
|---|---|---|
| Remote attacker on Linux, no root | cannot read the ESP file where the ESP is mounted root-only (`umask=0077`, the default on our images), cannot reach `/dev/sep-*` | cannot change the owner without the person's current password |
| Local root on Linux | can read T and act as owner until the hand-over; root can already capture the person's password at their next `sudo`, so this adds little | cannot authorize policy changes without the password; can capture it at the next password change, as root can already capture any password |
| Physical access, Mac off | reads T from the ESP, boots the stub's 1TR, authorizes a policy change as `aurora-owner` (for example lowering security), or authorizes an extra owner that would outlive T | needs the person's password; an extra owner added before the hand-over is caught by the owner-set check and blocks the link |
| Other macOS user on the same Mac | reads T from the ESP (FAT is world-readable on macOS) | needs the password |
| Another Mac | nothing: T unwraps nothing there | nothing |

The window is from install to first boot. Ryan accepted this exposure on 12-17. The design keeps it as short as the hand-over allows and never extends it except with the Recovery fallback, which needs his separate OK.

What is never done: Linux never stores or transmits a macOS password or an owner password (existing rule, installer#406); passwords never reach logs, the journal, environment dumps or NVRAM; no network service is involved.

## Failure and rollback

- **Install interrupted before the owner exists:** the stub has no stub-local owner; the existing borrowed-owner path still works while macOS exists. A resumed install re-creates `aurora-owner` (same journal step) with a new T.
- **Owner created, T not written to the ESP:** the installer completion check fails (receipt read-back), and the install is not reported complete. T is never stored in the install journal. In flow A, resume rotates or recreates `aurora-owner` to a fresh T under the macOS owner's authorization and writes and verifies `aurora/owner-handover`. In flow B (no macOS owner to re-authorize rotation), `aurora/owner-handover` is written and read back on the ESP before granting the first token; if interrupted before the stub is blessed and the ESP copy is missing or unreadable, System Recovery recreates the stub container with a fresh T.
- **First boot interrupted mid-hand-over:** each step checks which password passes the owner proof (T or the new one) and continues from there; T is destroyed only after the new password is proven. The partial-write invariant of `stub-owner.md` holds: at every point one password works and Recovery lists that owner.
- **Password change interrupted:** same rule; the old record stays until the new password is proven, then the old one is retired.
- **Owner proof refused with status 5:** check the kernel log for the xART guard refusal before treating it as a wrong password (known M2/M3 driver issue); never count it as a failed attempt by the person.
- **Reset/reinstall of Aurora** (installer Reset): keeps the stub and its owners; a new T is not created unless no stub-local owner exists.
- **macOS deleted later:** nothing changes for a stub that has its own owner; `aurora-stub` uses it.
- **No owner at all:** one-line refusal.

## What Apple's owner model makes impossible

- No owner without an owner: on a group with token holders, a new owner needs an existing owner's password. A Mac whose only owners are lost cannot gain one. Erase and reinstall is the only way out.
- Lowering security and installing Stage 1 always need physical presence in the group's own 1TR and an owner password typed there. A machine owner removes the separate password, not the Recovery visit.
- Owner passwords cannot be recovered: there is no Apple ID or recovery key path for a stub's owner, and Linux cannot read a password back from the keybag.
- No remote or unattended authorization: every policy change needs the password at that time. A follow-the-user owner makes it the password the person already knows; it does not make it unnecessary.
- Activation Lock still applies: a Mac locked to someone else's Apple Account cannot make any LocalPolicy, owner or not.
- An admin password reset without the old password cannot carry over to the owner (above).
- First owner on a never-set-up Mac: Apple documents it only through Setup Assistant. Flow B depends on the unproven first-token row.

## Open questions (hardware rows before implementation)

1. A.3(a): which Apple tool in recoveryOS grants a secure token to an account on a non-booted stub Data volume under the macOS owner's password, without Startup Disk's dialog.
2. A.3(b) and first boot step 2: whether the enclave rewraps a KEK record for a new password, and adds a KEK record for a new account, from Linux (the calls next to the proven owner proof).
3. B.2: the M1 first-token row on a DFU-restored Mac (J615 runbook, needs Ryan's yes).
4. Whether Recovery's owner prompt and `bputil -u` find a renamed owner by the Preboot records alone, or also need the stub Data's directory record.
5. Whether `diskutil apfs changePassphrase -user` works on a stub Data volume from the stub's own 1TR (fallback path).

Proposed order once approved: rows 2 and 4 first on a lab stub with a borrowed owner (no change to any live default, no J616s involvement), then the first-boot hand-over behind a payload capability flag (as `install_ids`), then `owner link/list/unlink/sync`, then flow B after row 3.

## Not in scope

- Tonight's J616s upgrade: UPGRADE-FLOW owns it, with the existing macOS owner. Nothing here touches, blocks or changes it.
- System firmware updates themselves (SYSFW lanes). They need an owner; this design provides one.
- Any change to Stage 1, `boot.bin` or LocalPolicy contents.

## Sources

1. Apple Platform Security Guide: "Startup Disk security policy control for a Mac with Apple silicon", "LocalPolicy signing-key creation and management", "Activation Lock security". https://support.apple.com/guide/security/welcome/web
2. Apple Platform Deployment: "Use secure token, bootstrap token, and volume ownership in deployments". https://support.apple.com/guide/deployment/dep24dbdcf9e/web
3. Apple File System Reference, chapter "Encryption". https://developer.apple.com/support/downloads/Apple-File-System-Reference.pdf
4. Our measurements: `traces/installer/20261127-owner-record-provenance`, `20261130-linux-owner-proof`, `20261202-oobe-install`, `20261207-stub-owner-rows` (store paths; untainted READMEs).
