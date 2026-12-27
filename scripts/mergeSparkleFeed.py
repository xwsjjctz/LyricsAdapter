"""Merge signed Release items into the public Sparkle feed, including prereleases."""

import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

SPARKLE = "http://www.andymatuschak.org/xml-namespaces/sparkle"
ET.register_namespace("sparkle", SPARKLE)


def merge_feed(new, old, version):
    root = ET.fromstring(new)
    channel = root.find("channel")
    item, = channel.findall("item")
    key = f"{{{SPARKLE}}}"
    url = f"https://github.com/xwsjjctz/LyricsAdapter/releases/download/v{version}/LyricsAdapter-{version}-mac-arm64.zip"
    enclosure = item.find("enclosure")
    preview = version.startswith("0.") or "-" in version.split("+")[0]
    if (item.findtext(key + "shortVersionString") != version
            or item.findtext(key + "channel") != ("prerelease" if preview else None)
            or enclosure.get("url") != url.replace("+", "%2B")
            or not re.fullmatch(r"[A-Za-z0-9+/]{86}==", enclosure.get(key + "edSignature", ""))):
        raise ValueError("Unexpected Sparkle release, channel, download URL or signature")
    # Keep both channels. A preview must never displace a stable update.
    if old:
        for prior in ET.fromstring(old).findall("channel/item"):
            if prior.findtext(key + "shortVersionString") != version:
                channel.append(prior)
    return ET.tostring(root, encoding="utf-8", xml_declaration=True)


if __name__ == "__main__":
    fresh, previous, output, tag = sys.argv[1:]
    result = merge_feed(Path(fresh).read_bytes(), Path(previous).read_bytes(), tag.removeprefix("v"))
    Path(output).write_bytes(result)
