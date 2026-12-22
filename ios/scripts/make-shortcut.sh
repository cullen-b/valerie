#!/bin/sh
# Makes "Send Shortcuts to Valerie", the shortcut that the app offers in Settings, VPN: it answers with the names of all shortcuts
# (ios/ValerieKit/Sources/ValerieCore/VPN.swift reads them). Apple signs the file, so that anyone can add it; that needs a Mac that
# is signed in to iCloud. Only needed after a change to what the shortcut does.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
python3 - "$tmp/plain.shortcut" <<'PY'
import plistlib, sys
names = "6E0B7E0C-6A0B-4B0C-9C5B-0D8C2B7F4A11"
actions = [
    ("getmyworkflows", {"UUID": names}),
    ("output", {"WFOutput": {"WFSerializationType": "WFTextTokenString", "Value": {"string": "\ufffc", "attachmentsByRange": {
        "{0, 1}": {"Type": "ActionOutput", "OutputUUID": names, "OutputName": "My Shortcuts"}}}}}),
]
plistlib.dump({
    "WFWorkflowMinimumClientVersion": 900, "WFWorkflowMinimumClientVersionString": "900",
    "WFWorkflowIcon": {"WFWorkflowIconStartColor": 463140863, "WFWorkflowIconGlyphNumber": 59511},
    "WFWorkflowImportQuestions": [], "WFWorkflowTypes": [], "WFWorkflowInputContentItemClasses": [], "WFWorkflowOutputContentItemClasses": [],
    "WFWorkflowActions": [{"WFWorkflowActionIdentifier": "is.workflow.actions." + name, "WFWorkflowActionParameters": p} for name, p in actions],
}, open(sys.argv[1], "wb"), fmt=plistlib.FMT_BINARY)
PY
shortcuts sign --mode anyone --input "$tmp/plain.shortcut" --output "ValerieKit/Sources/ValerieUI/Resources/Send Shortcuts to Valerie.shortcut"
