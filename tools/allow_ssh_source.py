"""Add one approved SSH peer to Kogasa's saved nftables policy."""

import argparse
import ipaddress
import os
from pathlib import Path
import re
import stat
import subprocess
import tempfile
import time


CONFIG = Path("/etc/nftables.conf")
NFT = "/usr/sbin/nft"
DROP = re.compile(r"^(?P<indent>[ \t]*)tcp dport 22 counter drop[ \t]*$", re.MULTILINE)


def with_approved_peer(policy, peer):
    if getattr(peer, "scope_id", None) is not None:
        raise ValueError("Use an unscoped IPv6 address")
    if len(re.findall(r"^table inet kogasa_ssh_lockdown \{", policy, re.MULTILINE)) != 1:
        raise ValueError("Expected exactly one Kogasa SSH table")
    drops = list(DROP.finditer(policy))
    if len(drops) != 1:
        raise ValueError("Expected exactly one fallback SSH drop rule")
    family = "ip" if peer.version == 4 else "ip6"
    existing_rules = policy[:drops[0].start()].splitlines()
    allow = f"{family} saddr {peer} tcp dport 22 counter accept"
    if any(line.strip() == allow for line in existing_rules):
        return policy
    entry = drops[0]
    return policy[:entry.start()] + entry["indent"] + allow + "\n" + policy[entry.start():]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("peer", type=ipaddress.ip_address, help="Approved SSH client address")
    parser.add_argument("--check", action="store_true", help="Validate the proposed change without saving it")
    args = parser.parse_args()

    meta = CONFIG.lstat()
    if not stat.S_ISREG(meta.st_mode):
        raise ValueError("Expected a regular nftables configuration file")
    original = CONFIG.read_text()
    updated = with_approved_peer(original, args.peer)
    with tempfile.NamedTemporaryFile(mode="w", dir=CONFIG.parent, delete=False) as target:
        temp_path = Path(target.name)
        try:
            target.write(updated)
            target.flush()
            os.fchmod(target.fileno(), stat.S_IMODE(meta.st_mode))
            os.fchown(target.fileno(), meta.st_uid, meta.st_gid)
            os.fsync(target.fileno())
            subprocess.run([NFT, "--check", "--file", temp_path], check=True)
            if args.check or original == updated:
                print("Saved policy check passed")
                return
            if CONFIG.read_text() != original:
                raise RuntimeError("nftables configuration changed during validation")
            backup = CONFIG.with_name(f"nftables.conf.before-ssh-peer-{time.time_ns()}")
            with os.fdopen(os.open(backup, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "wb") as saved:
                saved.write(original.encode())
            temp_path.replace(CONFIG)
            print("Saved SSH policy updated and nftables check passed")
        finally:
            temp_path.unlink(missing_ok=True)


if __name__ == "__main__":
    main()
