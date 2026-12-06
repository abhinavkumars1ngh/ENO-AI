"""Check the signed shortcut from a built iPhone app against its editable workflow."""
import json
import plistlib
import subprocess
import sys
import tempfile
from pathlib import Path

app = Path(sys.argv[1]).resolve()
source = Path(__file__).resolve().parents[1] / "ios/Shortcuts/Ask ENO AI.plist"
shortcut = app / "Ask ENO AI.shortcut"
data = shortcut.read_bytes()
assert data[:4] == b"AEA1"
cert = plistlib.loads(data[12:12 + int.from_bytes(data[8:12], "little")])["SigningCertificateChain"][0]
with tempfile.TemporaryDirectory() as directory:
    temp = Path(directory)
    key = temp / "public.pem"
    key.write_bytes(subprocess.check_output(["openssl", "x509", "-inform", "DER", "-pubkey", "-noout"], input=cert))
    archive = temp / "signed.aar"
    subprocess.run(["aea", "decrypt", "-i", shortcut, "-sign-pub", key, "-o", archive], check=True)
    subprocess.run(["aa", "extract", "-i", archive, "-d", temp], check=True)
    actions = plistlib.loads((temp / "Shortcut.wflow").read_bytes())["WFWorkflowActions"]
assert actions == plistlib.loads(source.read_bytes())["WFWorkflowActions"]
def read_token(token):
    return token["Value"]["attachmentsByRange"]["{0, 1}"]

ids = [action["WFWorkflowActionIdentifier"].split(".")[-1] for action in actions]
assert ids == [
    "ENOCardEntry", "conditional", "dictatetext", "conditional", "ask", "conditional",
    "ENOImageSource", "conditional", "takephoto", "AskEnoAboutPhoto", "conditional",
    "AskEno", "conditional", "ShowENOBear",
]
params = [action["WFWorkflowActionParameters"] for action in actions]
assert read_token(params[0]["mode"])["Type"] == "ExtensionInput"
for start, middle, end, test, expected in [(1, 3, 5, 0, "voice"), (7, 10, 12, 6, "camera")]:
    assert [params[n]["WFControlFlowMode"] for n in (start, middle, end)] == [0, 1, 2]
    assert len({params[n]["GroupingIdentifier"] for n in (start, middle, end)}) == 1
    assert params[start]["WFConditionalActionString"] == expected
    assert params[start]["WFInput"]["Variable"]["Value"]["OutputUUID"] == params[test]["UUID"]
assert read_token(params[6]["mode"])["OutputUUID"] == params[0]["UUID"]
for index in [6, 9, 11]:
    assert read_token(params[index]["question"])["OutputUUID"] == params[5]["UUID"]
assert params[8]["WFCameraCaptureShowPreview"]
assert params[9]["photo"]["Value"]["OutputUUID"] == params[8]["UUID"]
assert not params[9]["speakAloud"] and not params[11]["speakAloud"]
assert read_token(params[13]["reply"])["OutputUUID"] == params[12]["UUID"]
assert params[13]["ShowWhenRun"]
metadata = json.loads((app / "Metadata.appintents/extract.actionsdata").read_bytes())
assert {"AskEno", "AskEnoAboutPhoto", "ENOCardEntry", "ENOImageSource", "ShowENOBear", "ReadENOCard", "PatENOBear", "ENOBearSnippet"} <= metadata["actions"].keys()
assert (app / "ClassicShortcut/Ask ENO AI.shortcut").is_file()
for frame in ("idle", "happy", "hearts"):
    assert (app / "bear" / (frame + ".png")).read_bytes() == (source.parents[2] / "assets/bear" / (frame + ".png")).read_bytes()
yaml_phrases = app / "Metadata.appintents/root.ssu.yaml"
if yaml_phrases.exists():
    assert "Ask ${+applicationName}" not in yaml_phrases.read_text()
else:
    phrases = {phrase["key"] for shortcut in metadata["autoShortcuts"]
               for phrase in shortcut["phraseTemplates"]}
    assert "Talk to ${applicationName}" in phrases
    assert "Ask ${applicationName}" not in phrases
print("Verified signed workflow, voice/keyboard entry, camera handoff and card-first reply.")
