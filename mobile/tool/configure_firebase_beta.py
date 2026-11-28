"""Build ignored FlutterFire options from the Firebase Console client files."""
import argparse
import json
import os
from pathlib import Path
import plistlib
import re

PROJECT = "christiancompanion-erp"
ANDROID_ID = "com.niyatway.biblecompanion"
IOS_ID = "com.niyatway.biblecompanion"
ROOT = Path(__file__).resolve().parents[1]
DEFAULT_ANDROID = ROOT / "android/app/google-services.json"
DEFAULT_IOS = ROOT / "ios/Runner/GoogleService-Info.plist"


def store(path, contents):
    with os.fdopen(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_NOFOLLOW, 0o600), "w") as target:
        os.fchmod(target.fileno(), 0o600)
        target.write(contents)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--android",
        type=Path,
        default=DEFAULT_ANDROID,
        help="Path to google-services.json (default: android/app/google-services.json)",
    )
    parser.add_argument(
        "--ios",
        nargs="?",
        const=DEFAULT_IOS,
        type=Path,
        help="Path to GoogleService-Info.plist (defaults to ios/Runner/GoogleService-Info.plist when omitted)",
    )
    parser.add_argument("--apple", action="store_true", help="Show Apple sign-in on iOS after console and signing setup")
    args = parser.parse_args()
    if args.apple and not args.ios:
        parser.error("--apple requires --ios")
    if not args.android.is_file():
        parser.error(
            f"Android config not found at {args.android}. "
            "Place google-services.json at android/app/google-services.json or pass --android."
        )
    android = json.loads(args.android.read_text())
    info = android["project_info"]
    if info["project_id"] != PROJECT:
        parser.error(f"Android config must belong to {PROJECT}")
    app = next((c for c in android["client"]
                if c["client_info"]["android_client_info"]["package_name"] == ANDROID_ID), None)
    if not app:
        parser.error(f"Android config is missing {ANDROID_ID}")
    web_client = next((c["client_id"] for c in app.get("oauth_client", []) if c["client_type"] == 3), None)
    if not web_client:
        parser.error("Missing Google Web OAuth client. Enable Google sign-in, add Android SHA fingerprints, and download the file again.")
    options = {
        "FIREBASE_PROJECT_ID": PROJECT,
        "FIREBASE_MESSAGING_SENDER_ID": info["project_number"],
        "FIREBASE_ANDROID_APP_ID": app["client_info"]["mobilesdk_app_id"],
        "FIREBASE_ANDROID_API_KEY": app["api_key"][0]["current_key"],
        "GOOGLE_WEB_CLIENT_ID": web_client,
    }
    if args.ios is not None:
        if not args.ios.is_file():
            parser.error(
                f"iOS config not found at {args.ios}. "
                "Place GoogleService-Info.plist at ios/Runner/GoogleService-Info.plist or pass --ios <path>."
            )
        with args.ios.open("rb") as config:
            ios = plistlib.load(config)
        if ios.get("PROJECT_ID") != PROJECT or ios.get("BUNDLE_ID") != IOS_ID:
            parser.error(f"iOS config must match {PROJECT} and {IOS_ID}")
        if not ios.get("CLIENT_ID") or not re.fullmatch(r"com\.googleusercontent\.apps\.[\w-]+", ios.get("REVERSED_CLIENT_ID", "")):
            parser.error("Missing iOS OAuth client. Enable Google sign-in and download the file again.")
        options.update(FIREBASE_IOS_APP_ID=ios["GOOGLE_APP_ID"], FIREBASE_IOS_API_KEY=ios["API_KEY"],
                       GOOGLE_IOS_CLIENT_ID=ios["CLIENT_ID"], ENABLE_APPLE_SIGN_IN=str(args.apple).lower())
        store(ROOT / "ios/Flutter/FirebaseBeta.xcconfig",
              f"GOOGLE_REVERSED_CLIENT_ID = {ios['REVERSED_CLIENT_ID']}\n")
    store(ROOT / ".env.firebase-beta.json", json.dumps(options, indent=2) + "\n")
    print("Wrote local Firebase beta configuration. No credential values printed.")


if __name__ == "__main__":
    main()
