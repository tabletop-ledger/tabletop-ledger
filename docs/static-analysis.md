# Swift static analysis

Two GitHub-hosted Ubuntu jobs run on PR updates, queued commits before merge,
the weekly schedule, or manual workflow request. They no longer run on every
post-merge push to main. Review findings are available on the PR; the queue
checks the combined commit, and the schedule/manual runs can refresh the main
branch's code-scanning alerts. They do not build the app or rent Macs.
CodeQL continues to scan GitHub Actions on Ubuntu; its Swift/Xcode matrix lane
is retired. XCTest, the combined 70% application coverage gate,
and the required merge checks are unchanged. Neither lint nor the scan is
a replacement for compiler checks, tests, or a comprehensive security review.

- **SwiftLint 0.65.1:** A deliberately small, checked-in correctness rule set
  covers the native application (42 Swift files at adoption): forced casts
  and throws, duplicate imports/conditions/cases/dictionary keys, identical
  operands, unused closure parameters, and trailing newlines. Violations fail
  the job. No automatic formatting changes or compiler-driven analyzer rules.
- **Semgrep CE 1.190.0:** Four checked-in structural Swift rules flag cleartext
  URLs, custom TLS server-trust handling, old cryptographic hashes, and
  always-accessible Keychain values. These are review signals, not proof of an
  exploitable flaw. A finding fails the scan. Each rule has a positive fixture
  and applicable negative examples. No hosted Semgrep service, registry
  rules, login, cloud token, secrets, telemetry, or code upload to Semgrep.
  Scans run with network disabled and the checkout read-only. SARIF and JSON
  are retained for 14 days and SARIF is uploaded to the repository's existing
  GitHub code scanning under the separate `/semgrep:swift` category even if
  findings fail the scan. Fork PRs skip Semgrep's write-scoped job until the
  queued commit; SwiftLint has read-only permissions.

Both tool images are pinned by version and immutable OCI image-index digest
from their official registries. Update the pins deliberately and repeat fixture
and baseline runs. Sources: [SwiftLint](https://github.com/realm/SwiftLint),
[Semgrep CE](https://docs.semgrep.dev/deployment/oss-deployment),
[GitHub SARIF uploads](https://docs.github.com/en/code-security/how-tos/find-and-fix-code-vulnerabilities/integrate-with-existing-tools/upload-sarif-file).

## Baseline and next steps

At main commit `98255d4`, native releases of the pinned versions ran locally:
SwiftLint returned zero violations across 42 app files; Semgrep fixtures passed
4/4 and the app scan returned zero findings, submitting all 42 files. Semgrep
reported three parser warnings (SessionSharing, InvitationExchange and
SettingsView; partial parser support for current Swift syntax). The scanner is
not a complete replacement for CodeQL or Swift compilation. Keep parser
warnings visible in the Actions summary and retained JSON; don't silently
exclude these files. The report step fails on omitted files, missing report,
or unexpected scanner errors. Findings fail the job independently.

After initial Ubuntu runs, review warnings and tighten the rule set with
fixture-tested rules where they help, then decide separately whether to make
these checks branch requirements. Do not change rulesets automatically.
