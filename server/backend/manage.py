"""Manage who may use the VPN. On the server: sudo cybervpn-user <command>"""
import argparse
import os
import re
import sys

from store import Store
from wg import WireGuard


def main() -> None:
    parser = argparse.ArgumentParser(prog="cybervpn-user")
    sub = parser.add_subparsers(dest="cmd", required=True)
    sub.add_parser("add", help="allow a Google account").add_argument("email")
    sub.add_parser("delete", help="block an account and revoke its devices").add_argument("email")
    sub.add_parser("list", help="list accounts and devices")
    sub.add_parser("revoke", help="remove one device").add_argument("public_key")
    args = parser.parse_args()

    store = Store(os.environ["CYBERVPN_DB"])
    wg = WireGuard(os.environ.get("CYBERVPN_INTERFACE", "wg0"))

    if args.cmd == "list":
        for u in store.users():
            print(u["email"])
            for d in store.devices(u["id"]):
                print(f"  {d['address']:<15} {d['public_key']}  {d['name']}")
    elif args.cmd == "add":
        if not re.fullmatch(r"[^@\s]+@[^@\s]+\.[^@\s]+", args.email):
            sys.exit("That is not an email address.")
        if store.user(args.email) is not None:
            print(f"{args.email} is already allowed.")
            return
        store.add_user(args.email)
        print(f"{args.email} may now sign in.")
    elif args.cmd == "delete":
        user = store.user(args.email)
        if user is None:
            sys.exit("No such account.")
        # Block first, so the account can't register another device meanwhile.
        devices = store.devices(user["id"])
        store.delete_user(args.email)
        for d in devices:
            wg.remove_peer(d["public_key"])
        print(f"Blocked {args.email} and revoked {len(devices)} device(s).")
    elif args.cmd == "revoke":
        if store.device(args.public_key) is None:
            sys.exit("No such device.")
        wg.remove_peer(args.public_key)
        store.delete_device(args.public_key)
        print("Device revoked.")


if __name__ == "__main__":
    main()
