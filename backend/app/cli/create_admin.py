import argparse
import getpass
import sys

from ..services.analytics_store import analytics_store
from ..services.user_auth_store import DuplicateEmailError, user_auth_store


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Bootstrap an administrator account for CALIO Admin.",
    )
    parser.add_argument("--name", help="Administrator full name")
    parser.add_argument("--email", help="Administrator email address")
    parser.add_argument(
        "--role",
        default="super_admin",
        choices=["super_admin", "admin", "support"],
        help="Administrator role (default: super_admin)",
    )
    args = parser.parse_args()

    name = (args.name or input("Admin Name: ")).strip()
    email = (args.email or input("Admin Email: ")).strip()

    password = getpass.getpass("Admin Password (min 10 chars): ")
    confirm = getpass.getpass("Confirm Password: ")
    if password != confirm:
        print("Error: Passwords do not match.", file=sys.stderr)
        return 1

    try:
        admin = user_auth_store.create_admin(
            name=name,
            email=email,
            password=password,
            role=args.role,
        )
    except DuplicateEmailError:
        print("Error: An administrator account with that email already exists.", file=sys.stderr)
        return 1
    except ValueError as exc:
        print(f"Error: {exc}", file=sys.stderr)
        return 1

    analytics_store.record_audit_log(
        admin_id=admin.id,
        action="admin.bootstrap",
        target_entity=admin.id,
        summary=f"Bootstrapped {admin.role} account ({admin.email})",
        success=True,
    )
    print(f"Created {admin.role} account: id={admin.id}, email={admin.email}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
