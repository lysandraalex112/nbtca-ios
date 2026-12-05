import base64
import http.client
import json
import os
from pathlib import Path
import time
import urllib.error
import urllib.request
import xml.etree.ElementTree as ET

VARIANT = os.environ["VARIANT"]
OUT = Path(os.environ["RUNNER_TEMP"]) / "duo"
FAILURES = []


def request(path, data=None, method=None):
    body = json.dumps(data).encode() if data is not None else None
    req = urllib.request.Request(
        "http://127.0.0.1:4723" + path, body, {"Content-Type": "application/json"}, method=method
    )
    try:
        with urllib.request.urlopen(req, timeout=1400) as response:
            return json.load(response)["value"]
    except urllib.error.HTTPError as error:
        raise RuntimeError(error.read().decode()) from error


capabilities = {
    "platformName": "iOS",
    "appium:automationName": "XCUITest",
    "appium:udid": os.environ["UDID"],
    "appium:app": os.environ["SIM_APP"],
    "appium:language": "zh-Hans",
    "appium:locale": "zh_CN",
    "appium:wdaLaunchTimeout": 1100000,
    "appium:newCommandTimeout": 240,
    "appium:showXcodeLog": True,
}
for attempt in range(2):
    try:
        session = request("/session", {"capabilities": {"alwaysMatch": capabilities}})
        break
    except (http.client.RemoteDisconnected, urllib.error.URLError):
        if attempt:
            raise
        time.sleep(10)
ROOT = "/session/" + session["sessionId"]


def mobile(command, *args):
    return request(ROOT + "/execute/sync", {"script": "mobile: " + command, "args": args})


def select_display(display):
    request(ROOT + "/appium/settings", {"settings": {"currentDisplayId": display["id"]}})


def pose(angle):
    mobile("setSimulatedHingeAngle", {"angle": angle})
    time.sleep(4)
    measured = mobile("getSimulatedHingeAngle")
    if isinstance(measured, dict):
        measured = measured["angle"]
    if abs(measured - angle) > 8:
        raise RuntimeError(f"Hinge is {measured}, expected {angle}")
    displays = sorted(mobile("listDisplays"), key=lambda item: item["metrics"]["widthPixels"])
    print(f"Hinge {measured}°, displays {displays}", flush=True)
    select_display(displays[0] if angle == 0 else displays[-1])


def source():
    return request(ROOT + "/source")


def tap(label):
    tree = ET.fromstring(source())
    btn = next((b for b in buttons(tree) if b.get("label") == label and n(b, "y") < 270), None)
    if btn is None:
        raise RuntimeError(f"Button {label} not found")
    x, w = n(btn, "x"), n(btn, "width")
    if x < 0 or x + w > 860:
        raise RuntimeError(f"Button {label} outside viewport (x={x}, w={w})")
    mobile("tap", {"x": x + w / 2, "y": n(btn, "y") + n(btn, "height") / 2})
    time.sleep(1.5)


def n(node, attribute):
    return int(node.get(attribute, "0"))


def buttons(tree):
    return list(tree.iter("XCUIElementTypeButton"))


def selected_tab(tree):
    return next((b for b in buttons(tree) if b.get("value") == "1" and "、" not in b.get("label", "")
                 and n(b, "y") < 270), None)


def article_buttons(tree):
    return [b for b in buttons(tree) if "、" in b.get("label", "") and n(b, "height") >= 68]


def page_at_left(tree):
    pager_pages = [s for s in tree.iter("XCUIElementTypeScrollView")
                   if n(s, "y") >= 150 and n(s, "height") > 250 and article_buttons(s)
                   and len(list(s.iter("XCUIElementTypeScrollView"))) == 1]
    return min(pager_pages, key=lambda s: abs(n(s, "x")), default=None)


def record(tag, expected=None, article=None, columns=None):
    (OUT / (tag + ".png")).write_bytes(base64.b64decode(request(ROOT + "/screenshot")))
    xml = source()
    (OUT / (tag + "-ui.xml")).write_text(xml)
    tree = ET.fromstring(xml)
    tab = selected_tab(tree)
    refresh = next((b for b in buttons(tree) if b.get("label") == "刷新"), None)
    page = page_at_left(tree)
    tab_name = tab.get("label") if tab is not None else None
    print(f"{tag}: tab={tab.attrib if tab is not None else None}", flush=True)
    if page is not None:
        x, width = n(page, "x"), n(page, "width")
        rows = sorted(article_buttons(page), key=lambda b: (n(b, "y"), n(b, "x")))
        first = rows[0]
        first_row = [b for b in rows if abs(n(b, "y") - n(first, "y")) <= 2 and n(b, "x") < width]
        print(f"{tag}: page x={x}, width={width}; first row: {[b.attrib for b in first_row]}", flush=True)
    else:
        print(f"{tag}: no article page in XML", flush=True)
    issues = []
    if expected is not None:
        if tab_name != expected:
            issues.append(f"selected {tab_name}, expected {expected}")
        if page is None:
            issues.append("no article page")
        else:
            if abs(x) > 2:
                issues.append(f"page x={x}")
            if article and not any(article in b.get("label", "") for b in first_row):
                issues.append(f"first row does not contain {article}")
            if columns is not None and len(first_row) != columns:
                issues.append(f"{len(first_row)} columns, expected {columns}")
            if tab is not None and (n(tab, "x") < 0 or n(tab, "x") + n(tab, "width") > width + 2):
                issues.append("selected tab is outside the content viewport")
            if refresh is not None and tab is not None and n(tab, "x") + n(tab, "width") > n(refresh, "x"):
                issues.append("selected tab intersects the refresh control's horizontal bounds")
    if issues:
        print(f"{tag}: {'; '.join(issues)}", flush=True)
        FAILURES.extend(f"{tag}: {issue}" for issue in issues)
    return tree


def drag(from_x, to_x, y):
    mobile("dragFromToForDuration", {"duration": 0.1, "fromX": from_x, "fromY": y,
                                   "toX": to_x, "toY": y})
    time.sleep(1.2)


def swipe_body(left):
    page = page_at_left(ET.fromstring(source()))
    width = n(page, "width")
    y = n(page, "y") + 130
    left_x = width * 0.22
    right_x = width * 0.77
    drag(right_x, left_x, y) if left else drag(left_x, right_x, y)


try:
    pose(180)
    for attempt in range(25):
        try:
            tap("技术")
            tab = selected_tab(ET.fromstring(source()))
            if tab is not None and tab.get("label") == "技术":
                break
        except RuntimeError:
            pass
        time.sleep(2)
    else:
        record("setup-inconclusive")
        raise RuntimeError("Could not select 技术")
    technology = "Go 结构体精要 2"
    record("01-open-before", "技术", technology, 2)
    for tag, angle in [("02-closed", 0), ("03-reopened", 180),
                       ("04-closed-again", 0), ("05-reopened-again", 180)]:
        pose(angle)
        record(tag, "技术", technology, 2 if angle else 1)
    swipe_body(left=True)
    record("06-swipe-left-guide", "指南", "AnimaVN")
    pose(0)
    record("07-guide-closed", "指南", "AnimaVN")
    pose(180)
    record("08-guide-reopened", "指南", "AnimaVN")
    swipe_body(left=False)
    record("09-swipe-right-technology", "技术", technology, 2)
    pose(0)
    record("10-swiped-technology-closed", "技术", technology, 1)
    pose(180)
    record("11-swiped-technology-reopened", "技术", technology, 2)
    tap("全部")
    record("12-all-open", "全部", "AnimaVN")
    pose(0)
    record("13-all-closed", "全部", "AnimaVN")
    pose(180)
    tree = record("14-all-reopened", "全部", "AnimaVN")
    tab = selected_tab(tree)
    tab_y = n(tab, "y") + n(tab, "height") / 2
    tabs = [b for b in buttons(tree) if n(b, "y") == n(tab, "y") and n(b, "height") == n(tab, "height")]
    last = tabs[-1].get("label")
    for attempt in range(5):
        try:
            tap(last)
            break
        except RuntimeError:
            drag(775, 125, tab_y)
    else:
        raise RuntimeError(f"Could not select final category {last}")
    tree = record("15-last-open", last)
    last_article = min(article_buttons(page_at_left(tree)), key=lambda b: (n(b, "y"), n(b, "x"))).get("label").split("、")[1]
    pose(0)
    record("16-last-closed", last, last_article)
    pose(180)
    record("17-last-reopened", last, last_article)
finally:
    try:
        request(ROOT, method="DELETE")
    except (RuntimeError, OSError) as error:
        print(f"Session cleanup: {error}", flush=True)
    (OUT / "checks.txt").write_text("\n".join(FAILURES) or "All checks passed\n")

if FAILURES:
    raise SystemExit("\n".join(FAILURES))
