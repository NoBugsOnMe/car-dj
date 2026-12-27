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
        if not a["exportedFileName"].endswith(".png"):       # event logs, recordings
            continue
        name = re.sub(r"[^\w .-]", "", name)
        shutil.copy(os.path.join("raw", a["exportedFileName"]), os.path.join(folder, name))
print(sorted(os.listdir(folder)))
