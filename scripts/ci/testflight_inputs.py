"""Identify the tracked inputs and Xcode settings used by the production archive."""

import hashlib
import json
from pathlib import Path, PurePosixPath
import re
import stat
import subprocess
import xml.etree.ElementTree as ET


from app_signing import DISTRIBUTION_EXCLUSIONS

APP = "app.luis.GameJournal"
PROJECT = "GameJournal.xcodeproj"
SCHEME = "GameJournal"
PROJECT_ROOT_PREFIX = re.compile(r"^\$[({](?:SRCROOT|PROJECT_DIR|SOURCE_ROOT)[)}]/")
# Retain the original recipe for existing checkpoints. The switch from
# direct upload to local export does not change shipping inputs. The actual
# export settings come from nomac_candidate.export_options and the audience
# is bound separately to the catalog selection below.
FINGERPRINT_EXPORT_OPTIONS = {
    "method": "app-store-connect",
    "destination": "upload",
    "manageAppVersionAndBuildNumber": False,
    "testFlightInternalTestingOnly": False,
    "signingStyle": "manual",
    "signingCertificate": "Apple Distribution",
}


def command(*args, cwd=None):
    return subprocess.check_output(args, cwd=cwd, text=True).strip()


def archive_arguments(configuration):
    return [
        "-project", PROJECT, "-scheme", SCHEME, "-configuration", configuration,
        "-destination", "generic/platform=iOS", "-sdk", "iphoneos",
        "-disableAutomaticPackageResolution", "-skipPackageUpdates", DISTRIBUTION_EXCLUSIONS,
    ]


def archive_scheme(root):
    scheme = ET.parse(root / PROJECT / f"xcshareddata/xcschemes/{SCHEME}.xcscheme").getroot()
    build = scheme.find("BuildAction")
    archive = scheme.find("ArchiveAction")
    entries = build.find("BuildActionEntries")
    for entry in list(entries):
        if entry.get("buildForArchiving") != "YES":
            entries.remove(entry)
        else:
            entry.attrib = {"buildForArchiving": "YES"}
    archive.attrib.pop("revealArchiveInOrganizer", None)
    references = entries.findall("BuildActionEntry/BuildableReference")
    if not references or any(ref.get("ReferencedContainer") != f"container:{PROJECT}" for ref in references):
        raise ValueError("The archive scheme must identify targets in the production project.")
    return (
        archive.attrib["buildConfiguration"],
        [ref.attrib["BlueprintIdentifier"] for ref in references],
        [ET.canonicalize(ET.tostring(action), strip_text=True) for action in (build, archive)],
    )


def archive_project(root, configuration, targets):
    project = json.loads(command("plutil", "-convert", "json", "-o", "-", str(root / PROJECT / "project.pbxproj")))
    objects = project["objects"]
    project_id = project["rootObject"]
    project_settings = objects[project_id].copy()
    target_attributes = project_settings.pop("attributes", {}).get("TargetAttributes", {})
    for key in ("mainGroup", "productRefGroup", "packageReferences"):
        project_settings.pop(key, None)
    project_settings["targets"] = targets
    objects[project_id] = project_settings

    parents = {
        child: identifier
        for identifier, obj in objects.items()
        if obj["isa"] in ("PBXGroup", "PBXVariantGroup", "XCVersionGroup")
        for child in obj.get("children", [])
    }

    def relative_path(identifier):
        obj = objects[identifier]
        path = obj.get("path", "")
        tree = obj.get("sourceTree")
        if tree == "<group>" and identifier in parents:
            parent = relative_path(parents[identifier])
            return None if parent is None else parent / path
        if tree in ("<group>", "SOURCE_ROOT", "PROJECT_DIR", "SRCROOT"):
            return PurePosixPath(path)
        return None

    graph = {}
    paths = set()

    def add_path(path):
        path = PROJECT_ROOT_PREFIX.sub("", path)
        if path and "$" not in path and not PurePosixPath(path).is_absolute():
            paths.add(str(PurePosixPath(path)))

    def visit(value):
        if isinstance(value, dict):
            for member in value.values():
                visit(member)
        elif isinstance(value, list):
            for member in value:
                visit(member)
        elif isinstance(value, str) and value in objects and value not in graph:
            obj = objects[value].copy()
            kind = obj["isa"]
            if kind == "XCConfigurationList":
                obj = {"buildConfigurations": [
                    entry for entry in obj["buildConfigurations"] if objects[entry]["name"] == configuration
                ]}
            graph[value] = obj
            if kind in ("PBXFileReference", "PBXFileSystemSynchronizedRootGroup"):
                path = relative_path(value)
                if path is not None and path.parts:
                    obj["path"] = str(path)
                    add_path(str(path))
            if kind == "XCLocalSwiftPackageReference":
                add_path(obj["relativePath"])
            if kind == "PBXShellScriptBuildPhase":
                for path in obj.get("inputPaths", []) + obj.get("inputFileListPaths", []):
                    add_path(path)
            if kind == "XCBuildConfiguration":
                settings = obj["buildSettings"]
                for name in ("INFOPLIST_FILE", "CODE_SIGN_ENTITLEMENTS", "SWIFT_OBJC_BRIDGING_HEADER", "MODULEMAP_FILE", "GCC_PREFIX_HEADER"):
                    if name in settings:
                        add_path(settings[name])
            visit(obj)

    visit(project_id)
    return {
        "graph": graph, "fileFormat": project["objectVersion"],
        "targetAttributes": {key: attrs for key, attrs in target_attributes.items() if key in graph},
    }, paths


def fingerprint(root, tracked, toolchain, team, catalog=None):
    root = root.resolve()
    configuration, targets, scheme = archive_scheme(root)
    project, referenced = archive_project(root, configuration, targets)
    files = set()
    for name in tracked:
        path = PurePosixPath(name)
        if path.name in ("Package.resolved", "Package.swift") and (
            len(path.parts) == 1 or path.parts[0] == PROJECT
        ):
            files.add(name)
        if (name.startswith("GameJournal/") and path.suffix.lower() not in (".md", ".rst")
                and not {"Tests", "docs"}.intersection(path.parts[:-1])):
            files.add(name)
        if any(name == entry or name.startswith(entry + "/") for entry in referenced):
            files.add(name)

    # Xcode settings and build phases can name additional inputs indirectly.
    inventory = set(tracked)
    pending = sorted(files)
    while pending:
        name = pending.pop()
        if not name.endswith((".xcconfig", ".xcfilelist")):
            continue
        path = root / name
        if not path.resolve().is_relative_to(root):
            raise ValueError(f"Archive input escapes checkout: {name}")
        for line in path.read_text().splitlines():
            match = re.match(r'\s*#include\??\s+"([^"]+)"', line)
            entry = match[1] if match else line.strip() if name.endswith(".xcfilelist") else ""
            if not entry:
                continue
            entry, project_relative = PROJECT_ROOT_PREFIX.subn("", entry)
            directory = root if project_relative else path.parent
            candidate = (directory / entry).resolve()
            if candidate.is_relative_to(root):
                key = str(candidate.relative_to(root))
                if key in inventory and key not in files:
                    files.add(key)
                    pending.append(key)

    recipe = [archive_arguments(configuration), FINGERPRINT_EXPORT_OPTIONS, toolchain, team, project, scheme]
    # Bind Firebase configuration and export audience to the shipping fingerprint.
    if catalog:
        recipe.append(catalog)
    digest = hashlib.sha256(json.dumps(recipe, sort_keys=True).encode())
    for name in sorted(files):
        path = root / name
        if not path.resolve().is_relative_to(root):
            raise ValueError(f"Archive input escapes checkout: {name}")
        executable = bool(path.stat().st_mode & (stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH))
        digest.update(name.encode() + b"\0" + bytes([executable]) + hashlib.sha256(path.read_bytes()).digest())
    return digest.hexdigest(), configuration
