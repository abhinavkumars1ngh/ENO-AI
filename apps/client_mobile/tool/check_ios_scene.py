"""Check the packaged Eno iPhone launch configuration before installation."""

import plistlib
import sys
from pathlib import Path


def main(bundle: Path) -> None:
    with (bundle / "Info.plist").open("rb") as stream:
        info = plistlib.load(stream)
    scenes = info.get("UIApplicationSceneManifest", {}).get("UISceneConfigurations", {})
    for scene in scenes.get("UIWindowSceneSessionRoleApplication", []):
        if (
            scene.get("UISceneDelegateClassName") == "FlutterSceneDelegate"
            and scene.get("UISceneStoryboardFile") == "Main"
            and any(bundle.glob("*.lproj/Main.storyboardc"))
        ):
            return
    raise SystemExit("Missing Flutter application scene or bundled Main storyboard")


if __name__ == "__main__":
    main(Path(sys.argv[1]))
