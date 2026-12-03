#if os(macOS)
  // Source-pinned firmware policy extracted from the retained runtime.
  // Its baseline metadata is pinned as extracted, including the names it
  // carries from before the Aurora name; do not edit it.
  // This table admits backend capability; the signed catalog separately
  // admits the selected public release and model qualification.
  // A firmware entry with a `pin` names one build by size and manifest
  // digest. Its models are the qualified and explicitly experimental boards
  // in scripts/firmware-qualification.json. Experimental admission requires
  // a kernel device tree, a matching restore identity and an owner caution.
  // It does not claim a hardware qualification result.
  enum NativeInspectionPolicySource {
    static let json = #"""
      {
        "baselineMetadata": {
          "os_list": [
            {
              "boot_object": "m1n1.bin",
              "default_os_name": "Omarchy",
              "icon": "omarchy-volume.icns",
              "name": "Omarchy MX Mac",
              "next_object": "m1n1/boot.bin",
              "omarchy_target": "apple-silicon-full-os",
              "package": "omarchy-2026.09.02-aarch64-apple-silicon-asahi-os-package.zip",
              "partitions": [
                {
                  "copy_firmware": true,
                  "copy_installer_data": true,
                  "format": "fat",
                  "name": "EFI",
                  "size": "524288000B",
                  "source": "esp",
                  "type": "EFI",
                  "volume_id": "0x4f4d5801"
                },
                {
                  "image": "boot.img",
                  "name": "Boot",
                  "size": "2147483648B",
                  "type": "Linux"
                },
                {
                  "expand": true,
                  "image": "root.img",
                  "name": "Root",
                  "size": "34359738368B",
                  "type": "Linux"
                }
              ],
              "supported_fw": [
                "13.5",
                "14.8.3"
              ]
            }
          ]
        },
        "chipMinimum": {
          "24576": "12.0",
          "24577": "12.0",
          "24578": "12.3",
          "24608": "13.1",
          "24609": "13.1",
          "24610": "13.4",
          "24624": "14.8.3",
          "24625": "14.8.3",
          "24628": "14.8.3",
          "24626": "26.6",
          "24640": "26.6",
          "24641": "26.6",
          "24656": "27.2",
          "33027": "11.0",
          "33042": "12.4",
          "33058": "14.8.3",
          "33074": "26.6",
          "33088": "26.6",
          "33090": "26.6",
          "33106": "27.0"
        },
        "devices": {
          "j180d": {
            "expert": false,
            "minimum": "13.4"
          },
          "j274": {
            "expert": false,
            "minimum": "11.0"
          },
          "j293": {
            "expert": false,
            "minimum": "11.0"
          },
          "j313": {
            "expert": false,
            "minimum": "11.0"
          },
          "j314c": {
            "expert": false,
            "minimum": "12.0"
          },
          "j314s": {
            "expert": false,
            "minimum": "12.0"
          },
          "j316c": {
            "expert": false,
            "minimum": "12.0"
          },
          "j316s": {
            "expert": false,
            "minimum": "12.0"
          },
          "j375c": {
            "expert": false,
            "minimum": "12.3"
          },
          "j375d": {
            "expert": false,
            "minimum": "12.3"
          },
          "j413": {
            "expert": false,
            "minimum": "12.4"
          },
          "j414c": {
            "expert": false,
            "minimum": "13.2"
          },
          "j414s": {
            "expert": false,
            "minimum": "13.2"
          },
          "j415": {
            "expert": false,
            "minimum": "13.4"
          },
          "j416c": {
            "expert": false,
            "minimum": "13.2"
          },
          "j416s": {
            "expert": false,
            "minimum": "13.2"
          },
          "j433": {
            "expert": false,
            "minimum": "14.8.3"
          },
          "j434": {
            "expert": false,
            "minimum": "14.8.3"
          },
          "j456": {
            "expert": false,
            "minimum": "11.3"
          },
          "j457": {
            "expert": false,
            "minimum": "11.3"
          },
          "j473": {
            "expert": false,
            "minimum": "13.2"
          },
          "j474s": {
            "expert": false,
            "minimum": "13.2"
          },
          "j475c": {
            "expert": false,
            "minimum": "13.4"
          },
          "j475d": {
            "expert": false,
            "minimum": "13.4"
          },
          "j493": {
            "expert": false,
            "minimum": "12.4"
          },
          "j504": {
            "expert": false,
            "minimum": "14.8.3"
          },
          "j514c": {
            "expert": false,
            "minimum": "14.8.3"
          },
          "j514m": {
            "expert": false,
            "minimum": "14.8.3"
          },
          "j514s": {
            "expert": false,
            "minimum": "14.8.3"
          },
          "j516c": {
            "expert": false,
            "minimum": "14.8.3"
          },
          "j516m": {
            "expert": false,
            "minimum": "14.8.3"
          },
          "j516s": {
            "expert": false,
            "minimum": "27.2"
          },
          "j575c": {
            "expert": false,
            "minimum": "26.6.2"
          },
          "j575d": {
            "expert": false,
            "minimum": "26.6.2"
          },
          "j604": {
            "expert": false,
            "minimum": "26.6.2"
          },
          "j613": {
            "expert": false,
            "minimum": "14.8.3"
          },
          "j614c": {
            "expert": false,
            "minimum": "26.6.2"
          },
          "j614s": {
            "expert": false,
            "minimum": "26.6.2"
          },
          "j615": {
            "expert": false,
            "minimum": "14.8.3"
          },
          "j616c": {
            "expert": false,
            "minimum": "26.6.2"
          },
          "j616s": {
            "expert": false,
            "minimum": "26.6.2"
          },
          "j623": {
            "expert": false,
            "minimum": "26.6.2"
          },
          "j624": {
            "expert": false,
            "minimum": "26.6.2"
          },
          "j700": {
            "expert": false,
            "minimum": "26.6"
          },
          "j704": {
            "expert": false,
            "minimum": "27.2"
          },
          "j713": {
            "expert": false,
            "minimum": "26.6.2"
          },
          "j714c": {
            "expert": false,
            "minimum": "27.2"
          },
          "j714s": {
            "expert": false,
            "minimum": "27.2"
          },
          "j715": {
            "expert": false,
            "minimum": "26.6.2"
          },
          "j716c": {
            "expert": false,
            "minimum": "27.2"
          },
          "j716s": {
            "expert": false,
            "minimum": "27.2"
          },
          "j773g": {
            "expert": false,
            "minimum": "26.6.2"
          },
          "j773s": {
            "expert": false,
            "minimum": "26.6.2"
          },
          "j775c": {
            "expert": false,
            "minimum": "27.2"
          },
          "j775d": {
            "expert": false,
            "minimum": "27.2"
          },
          "j804": {
            "expert": false,
            "minimum": "27.2"
          },
          "j813": {
            "expert": false,
            "minimum": "27.2"
          },
          "j815": {
            "expert": false,
            "minimum": "27.2"
          },
          "j833ct": {
            "expert": false,
            "minimum": "27.2"
          },
          "j873g": {
            "expert": false,
            "minimum": "27.0"
          },
          "j873s": {
            "expert": false,
            "minimum": "27.2"
          },
          "k114c": {
            "expert": false,
            "minimum": "27.2"
          },
          "k114s": {
            "expert": false,
            "minimum": "27.2"
          },
          "k116c": {
            "expert": false,
            "minimum": "27.2"
          },
          "k116s": {
            "expert": false,
            "minimum": "27.2"
          }
        },
        "firmware": [
          {
            "expert": false,
            "minimumBoot": "mBoot-18000.161.9",
            "minimumMacOS": "26.0",
            "minimumRecovery": "25.7.72.0.0,0",
            "models": [
              "j700"
            ],
            "sourceURL": "https://updates.cdn-apple.com/2026SummerFCS/fullrestores/140-65618/10445B26-DE2C-43EC-9149-0A831602E74B/UniversalMac_26.6_25G72_Restore.ipsw",
            "version": "26.6"
          },
          {
            "expert": false,
            "minimumBoot": "mBoot-18000.161.10",
            "minimumMacOS": "26.0",
            "minimumRecovery": "25.7.83.0.0,0",
            "models": [
              "j575c",
              "j575d",
              "j604",
              "j614c",
              "j614s",
              "j615",
              "j616c",
              "j616s",
              "j623",
              "j624",
              "j700",
              "j713",
              "j715",
              "j773g",
              "j773s"
            ],
            "sourceURL": "https://updates.cdn-apple.com/2026SummerFCS/fullrestores/140-75212/A2A24B94-1FC1-45A3-93F7-C51B02AF1F4D/UniversalMac_26.6.2_25G83_Restore.ipsw",
            "version": "26.6.2"
          },
          {
            "expert": false,
            "minimumBoot": "mBoot-20457.1.29",
            "minimumMacOS": "27.0",
            "minimumRecovery": "26.1.428.0.0,0",
            "models": [
              "j873g"
            ],
            "sourceURL": "https://updates.cdn-apple.com/2026FallFCS/afcfc88e-bbe6-44bf-a5da-07c56eebc06c/UniversalMac_27.0_26A428_Restore.ipsw",
            "version": "27.0"
          },
          {
            "expert": false,
            "minimumBoot": "mBoot-20457.1.29",
            "minimumMacOS": "27.0",
            "minimumRecovery": "26.2.124.7.0,0",
            "models": [
              "j804",
              "j833ct"
            ],
            "sourceURL": "https://updates.cdn-apple.com/2026FallFCS/04f50f4e-1485-4efb-bd81-f3d743fdff4a/UniversalMac_27.2_26B7124_Restore.ipsw",
            "version": "27.2"
          },
          {
            "expert": false,
            "minimumBoot": "iBoot-13822.120.5",
            "minimumMacOS": "27.0",
            "minimumRecovery": "26.2.125.8.0,0",
            "models": [
              "k114c",
              "k114s",
              "k116c",
              "k116s"
            ],
            "sourceURL": "https://updates.cdn-apple.com/2026FallFCS/b83bb963-ebd8-4608-8b5d-fdc70cb24927/UniversalMac_27.2_26B8125_Restore.ipsw",
            "version": "27.2"
          },
          {
            "expert": false,
            "minimumBoot": "iBoot-7459.101.3",
            "minimumMacOS": "12.1",
            "minimumRecovery": "21.5.258.0.0,0",
            "models": null,
            "sourceURL": "https://updates.cdn-apple.com/2022SpringFCS/fullrestores/002-79219/851BEDF0-19DB-4040-B765-0F4089D1530D/UniversalMac_12.3.1_21E258_Restore.ipsw",
            "version": "12.3.1"
          },
          {
            "expert": false,
            "minimumBoot": "iBoot-7459.101.2",
            "minimumMacOS": "12.1",
            "minimumRecovery": "21.5.230.0.0,0",
            "models": null,
            "sourceURL": "https://updates.cdn-apple.com/2022SpringFCS/fullrestores/071-08757/74A4F2A1-C747-43F9-A22A-C0AD5FB4ECB6/UniversalMac_12.3_21E230_Restore.ipsw",
            "version": "12.3"
          },
          {
            "expert": false,
            "minimumBoot": "iBoot-8422.141.2",
            "minimumMacOS": "13.0",
            "minimumRecovery": "22.7.74.0.0,0",
            "models": null,
            "sourceURL": "https://updates.cdn-apple.com/2023SummerFCS/fullrestores/032-69606/D3E05CDF-E105-434C-A4A1-4E3DC7668DD0/UniversalMac_13.5_22G74_Restore.ipsw",
            "version": "13.5"
          },
          {
            "expert": false,
            "minimumBoot": "iBoot-10151.140.19",
            "minimumMacOS": "14.6",
            "minimumRecovery": "23.10.220.0.0,0",
            "models": [
              "j433",
              "j434",
              "j504",
              "j613",
              "j615",
              "j514s",
              "j514c",
              "j514m",
              "j516c",
              "j516m"
            ],
            "sourceURL": "https://updates.cdn-apple.com/2025FallFCS/patches/089-71124/49AD260A-D47F-4B5E-A793-30446187196E/com_apple_MobileAsset_MacSoftwareUpdate/f6d1ac9149f6a06401ff87fae5b262c420bfc5f7.zip",
            "version": "14.8.3"
          },
          {
            "expert": false,
            "minimumBoot": "mBoot-18000.161.10",
            "minimumMacOS": "26.6.2",
            "minimumRecovery": "25.7.83.0.0,0",
            "models": [
              "j613"
            ],
            "pin": {
              "build": "25G83",
              "manifestSHA256": "sha256:e8ff2cdd3e8ab3a668132bf9453948b70f1863b849a6185914f54a9ec25356d3",
              "sourceBytes": 19772231540
            },
            "sourceURL": "https://updates.cdn-apple.com/2026SummerFCS/fullrestores/140-75212/A2A24B94-1FC1-45A3-93F7-C51B02AF1F4D/UniversalMac_26.6.2_25G83_Restore.ipsw",
            "version": "26.6.2"
          },
          {
            "expert": false,
            "minimumBoot": "mBoot-20457.41.3",
            "minimumMacOS": "27.2",
            "minimumRecovery": "26.2.123.0.0,0",
            "models": [
              "j516s",
              "j704",
              "j714c",
              "j714s",
              "j716c",
              "j716s",
              "j775c",
              "j775d",
              "j813",
              "j815",
              "j873s"
            ],
            "pin": {
              "build": "26B123",
              "manifestSHA256": "sha256:0fbfae04175cde81ef36d273aa280d39ffe5a54eacba8494b45a59daca462510",
              "sourceBytes": 25595669503
            },
            "sourceURL": "https://updates.cdn-apple.com/2026FallFCS/c9671975-52db-4fb5-9af2-00217169ba8d/UniversalMac_27.2_26B123_Restore.ipsw",
            "version": "27.2"
          }
        ],
        "runtimeVersion": "v0.9.2-aurora.14",
        "sourceSHA256": "17d0e11464af7996f45f83f0f535a0cc4e8d8c877a05775d3e1834aa38f16ad8"
      }
      """#
  }
#endif
