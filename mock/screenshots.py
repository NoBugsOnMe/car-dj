"""Copies the pictures of the UI tests out of an .xcresult: screenshots.py result.xcresult folder"""
import json
import os
import re
import shutil
import subprocess
import sys

result, folder = sys.argv[1:3]
os.makedirs(folder, exist_ok=True)
shutil.rmtree("raw", ignore_errors=True)
subprocess.run(["xcrun", "xcresulttool", "export", "attachments", "--path", result, "--output-path", "raw"], check=False)
if not os.path.exists("raw/manifest.json"):
    sys.exit("no attachments")
for test in json.load(open("raw/manifest.json")):
    for a in test.get("attachments", []):
        name = re.sub(r"_\d+_[0-9A-F-]{36}", "", a.get("suggestedHumanReadableName") or a["exportedFileName"])
        name = re.sub(r"[^\w .-]", "", name)
        kind = os.path.splitext(a["exportedFileName"])[1]
        # pictures, and what the tests say was on the screen when something was missing; not Xcode's own logs and recordings
        if kind == ".png" or kind == ".txt" and name.startswith(("missing-", "card-", "tree-")):
            shutil.copy(os.path.join("raw", a["exportedFileName"]), os.path.join(folder, os.path.splitext(name)[0] + kind))
print(sorted(os.listdir(folder)))
