# SPDX-License-Identifier: MIT
"""Select the client key understood by the helper copied from a signed app."""
import plistlib
import sys

KEYS = ("AURORA_CLIENT_CODE_SIGNING_REQUIREMENT", "OMARCHY_CLIENT_CODE_SIGNING_REQUIREMENT")


def client_key(plist):
    environment = plist.get("EnvironmentVariables") if isinstance(plist, dict) else None
    if isinstance(environment, dict):
        keys = [key for key in KEYS if key in environment]
        if len(keys) == 1:
            value = environment[keys[0]]
            if isinstance(value, str) and value.strip():
                return keys[0]
    sys.exit("Expected exactly one nonempty client requirement in the helper plist")


if __name__ == "__main__":
    with open(sys.argv[1], "rb") as handle:
        print(client_key(plistlib.load(handle)))
