#!/usr/bin/env python3
"""Run academic protocol tests on macOS with two build jobs and no simulator."""
import json
from pathlib import Path
import shutil
import subprocess
import tempfile

repo = Path(__file__).resolve().parent.parent
resolved = repo / "nbtca.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
logto = next(pin for pin in json.loads(resolved.read_text())["pins"] if pin["identity"] == "swift")
with tempfile.TemporaryDirectory(prefix="nbtca-academic-tests-") as folder:
    root = Path(folder)
    sources = root / "Sources" / "nbtca"
    tests = root / "Tests" / "nbtcaTests"
    sources.mkdir(parents=True)
    tests.mkdir(parents=True)
    resources = sources / "Resources"
    resources.mkdir()
    shutil.copy2(repo / "nbtca" / "Resources" / "SchoolCalendar.json", resources / "SchoolCalendar.json")
    shutil.copy2(repo / "nbtca" / "Resources" / "Card" / "card-parser.js", resources / "card-parser.js")
    for name in ("AcademicModels.swift", "CampusClient.swift", "CampusLoginNavigation.swift", "CampusSessionStorage.swift", "DormitoryModels.swift", "CampusWebSession.swift", "AcademicStore.swift", "DormitoryStore.swift", "TimetableSchedule.swift", "TimetableCalendarExport.swift", "TimetableCalendarDiff.swift", "TimetableCache.swift"):
        shutil.copy2(repo / "nbtca" / "Features" / "Academic" / name, sources / name)
    for name in ("Models.swift", "FormDraftStore.swift", "AppStore.swift", "APIClient.swift", "PublicContent.swift"):
        shutil.copy2(repo / "nbtca" / "Core" / name, sources / name)
    for name in ("NewsroomStore.swift", "ArticlePage.swift", "ArticleCache.swift", "RepairStore.swift", "PhotoProcessor.swift"):
        shutil.copy2(repo / "nbtca" / "Features" / name, sources / name)
    for name in ("CardModels.swift", "CardMediaProcessor.swift", "CardClient.swift", "CardOAuth.swift"):
        shutil.copy2(repo / "nbtca" / "Features" / "Card" / name, sources / name)
    for name in ("PublicContentTests.swift", "CardTests.swift", "CardRequestTests.swift", "AcademicTests.swift", "AcademicStoreTests.swift", "OptimizationTests.swift", "nbtcaTests.swift", "NewsroomTests.swift", "TimetableTests.swift", "TimetableCacheTests.swift", "ArticlePageTests.swift", "DormitoryReportTests.swift"):
        shutil.copy2(repo / "nbtcaTests" / name, tests / name)
    (root / "Package.swift").write_text(f'''// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "AcademicProtocolTests",
    platforms: [.macOS(.v14)],
    dependencies: [.package(url: "{logto['location']}", exact: "{logto['state']['version']}")],
    targets: [
        .target(name: "nbtca", dependencies: [.product(name: "LogtoClient", package: "swift")],
                resources: [.process("Resources")]),
        .testTarget(name: "nbtcaTests", dependencies: ["nbtca"]),
    ],
    swiftLanguageModes: [.v5]
)
''')
    result = subprocess.run(["swift", "test", "--jobs", "2", "--package-path", str(root)], check=False)
    raise SystemExit(result.returncode)
