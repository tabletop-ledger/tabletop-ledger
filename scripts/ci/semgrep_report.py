"""Report baseline Swift scanner coverage without hiding incomplete parses."""
import json
from pathlib import Path
import sys


def main():
    report = json.loads(Path(sys.argv[1]).read_text())
    paths = report["paths"]["scanned"]
    expected = {str(path) for path in Path("GameJournal").rglob("*.swift")}
    if not expected or not expected <= set(paths):
        print("**Scan incomplete: some Swift application files were not scanned.**")
        return 1
    findings = report["results"]
    errors = report["errors"]
    print(f"### Semgrep CE: {len(expected)} Swift files submitted, {len(findings)} finding(s)")
    print(f"Parser/scan warnings: {len(errors)}")
    # Paths are repository-controlled; don't interpolate scanner source text or
    # raw diagnostics into Markdown. Full detail is in the artifact.
    affected = {item.get("path") for item in errors if item.get("path")}
    if errors:
        print(f"Warnings affect {len(affected)} file(s); results are not complete coverage. "
              "Inspect the retained JSON report.")
    # Do not silently accept unrelated scanner errors. Known parser limitations
    # remain visible while the initial rule set is adopted.
    for item in errors:
        kind = item.get("type")
        if not (kind == "Other syntax error" or (isinstance(kind, list)
                                                and kind and kind[0] == "PartialParsing")):
            print("**Unexpected scanner error; inspect the JSON report.**")
            return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
