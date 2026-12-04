"""Choose a stable signing identity for the local Mac preview, without changing Keychain ACLs."""

import os
import re
import subprocess
import sys


def select_identity(output, requested=None):
    identities = re.findall(r'^\s*\d+\) ([0-9A-Fa-f]{40}) "([^"]+)"\s*$', output, re.MULTILINE)
    if requested:
        matches = [(fingerprint, name) for fingerprint, name in identities
                   if requested.lower() == fingerprint.lower() or requested == name]
    else:
        matches = [(fingerprint, name) for fingerprint, name in identities
                   if name.startswith("Apple Development:")]
        if not matches:
            matches = [(fingerprint, name) for fingerprint, name in identities
                       if name.startswith("Developer ID Application:")]
    if len(matches) != 1:
        raise ValueError("A single valid signing identity is required for saved Keychain login. "
                         "Install an Apple Development identity, or set BOTS_MAC_SIGN_IDENTITY "
                         "to its full name or SHA-1 fingerprint. For an unsigned preview only, "
                         "explicitly set BOTS_MAC_SIGN_IDENTITY=- (Keychain prompts may recur).")
    return matches[0][0]


def main():
    output = subprocess.check_output(["security", "find-identity", "-v", "-p", "codesigning"], text=True)
    try:
        print(select_identity(output, os.environ.get("BOTS_MAC_SIGN_IDENTITY")))
    except ValueError as error:
        sys.exit(str(error))


if __name__ == "__main__":
    main()
