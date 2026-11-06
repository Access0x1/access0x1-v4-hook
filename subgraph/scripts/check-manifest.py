#!/usr/bin/env python3
"""Checks subgraph.yaml against the deployment file and the ABI. Exit 1 on any mismatch. Reads files only.

    python3 -I scripts/check-manifest.py
"""
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
SUB = os.path.dirname(HERE)
dep = json.load(open(os.path.join(SUB, "..", "deployments", "1301.json")))
abi = json.load(open(os.path.join(SUB, "abis", "Access0x1V4Hook.json")))
text = open(os.path.join(SUB, "subgraph.yaml")).read()

def sig(e):
    parts = []
    for i in e["inputs"]:
        parts.append(("indexed " if i["indexed"] else "") + i["type"])
    return e["name"] + "(" + ",".join(parts) + ")"

abi_events = {sig(e) for e in abi if e["type"] == "event"}
bad = []
for name, key in (("Hook", "hook"), ("CowHook", "cowHook")):
    m = re.search(r"name: %s\n.*?address: \"(0x[0-9a-fA-F]{40})\"\n.*?startBlock: (\d+)" % name, text, re.S)
    if not m:
        bad.append("data source %s not found" % name)
        continue
    if m.group(1).lower() != dep[key].lower():
        bad.append("%s address %s != deployments/1301.json %s" % (name, m.group(1), dep[key]))
    if int(m.group(2)) != 67078281:
        bad.append("%s startBlock %s != 67078281" % (name, m.group(2)))
for s in set(re.findall(r"- event: (.+)", text)):
    if s not in abi_events:
        bad.append("event not in ABI: " + s)
if bad:
    sys.exit("\n".join(bad))
print("manifest ok: 2 data sources match deployments/1301.json, %d distinct handled events all in the ABI" % len(set(re.findall(r"- event: (.+)", text))))
