"""Mutation proof for SecretScanner: every protection's test must fail
without it.

    python3 -I scripts/prove-secret-scanner.py [scratch-dir]

Copies RelayCore and the scanner tests into a scratch package (never
touches this checkout), checks every target test is green unmutated, then
for each mutant removes or weakens one protection and requires its target
test to go red (or hang, for the FIFO case). A mutant that does not build
is INCONCLUSIVE, never a kill. Exits 1 unless every mutant is killed."""
import atexit, os, shutil, subprocess, sys, tempfile
SRC = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))  # read only
WORK = sys.argv[1] if len(sys.argv) > 1 else tempfile.mkdtemp(prefix="relay-prove-secrets-")
if len(sys.argv) == 1:
    atexit.register(shutil.rmtree, WORK, True)
os.makedirs(WORK, exist_ok=True)
for sub in ["Sources/RelayCore", "Tests/RelayCoreTests"]:
    shutil.rmtree(os.path.join(WORK, sub), ignore_errors=True)
shutil.copytree(os.path.join(SRC, "Sources/RelayCore"), os.path.join(WORK, "Sources/RelayCore"))
os.makedirs(os.path.join(WORK, "Tests/RelayCoreTests"))
shutil.copy(os.path.join(SRC, "Tests/RelayCoreTests/SecretScannerTests.swift"), os.path.join(WORK, "Tests/RelayCoreTests/"))
open(os.path.join(WORK, "Package.swift"), "w").write('''// swift-tools-version:6.2
import PackageDescription
let package = Package(name: "Scratch", platforms: [.macOS(.v15)],
    targets: [.target(name: "RelayCore"), .testTarget(name: "RelayCoreTests", dependencies: ["RelayCore"])])
''')
SCANNER = "Sources/RelayCore/SecretScanner.swift"
GIT = "Sources/RelayCore/Git.swift"
pristine = {f: open(os.path.join(SRC, f)).read() for f in [SCANNER, GIT]}

MUTANTS = [
    ("no O_NOFOLLOW", SCANNER, "O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC", "O_RDONLY | O_NONBLOCK | O_CLOEXEC", "untrackedFilesAreReadOnlyWhenRegular"),
    ("no O_NONBLOCK", SCANNER, "O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC", "O_RDONLY | O_NOFOLLOW | O_CLOEXEC", "untrackedFilesAreReadOnlyWhenRegular"),
    ("no regular-file check", SCANNER, "(info.st_mode & S_IFMT) == S_IFREG", "true", "untrackedFilesAreReadOnlyWhenRegular"),
    ("no binary skip", SCANNER, "guard !file.data.prefix(8_000).contains(0) else { continue }", "", "workingTreeScanSeesWhatACommitWouldAdd"),
    ("no lockfile rule", SCANNER, "guard !here.lockfile, !excludedName(name)", "guard !excludedName(name)", "lockfiles"),
    ("unquoted code values read", SCANNER, "if group == 4 && here.code { continue }", "", "unquotedValuesInCodeAreVariables"),
    ("no placeholder check", SCANNER, "return placeholderMarks.contains { lower.contains($0) }", "return false", "placeholders"),
    ("no reference check", SCANNER, 'if let first = value.first, "$%{([<".contains(first) { return true }', "return false", "environmentReferences"),
    ("no public-name exclusion", SCANNER, 'return ["public", "publishable", "fingerprint", "gpg", "pgp", "checksum", "digest"].contains { lower.contains($0) }', "return false", "publicValuesAndDigests"),
    ("no digest check", SCANNER, '.contains { lower.hasPrefix($0) }\n    }\n\n    /// Words joined', '.contains { _ in false }\n    }\n\n    /// Words joined', "publicValuesAndDigests"),
    ("no words check", SCANNER, "return !isWords(value) && entropy", "return entropy", "lowEntropyWordsPathsAndNumbers"),
    ("no entropy floor", SCANNER, "return !isWords(value) && entropy(Array(value.utf8)) >= 3.0", "return !isWords(value)", "lowEntropyWordsPathsAndNumbers"),
    ("sk- without mixed case", SCANNER, "return token.contains(where: \\.isNumber) && token.contains(where: \\.isUppercase) && token.contains(where: \\.isLowercase)", "return true", "lowEntropyWordsPathsAndNumbers"),
    ("no word boundary before tokens", SCANNER, "if at > 0, shape.inWord(ns.character(at: at - 1)) { break }", "", "awsAccessKeyIDs"),
    ("no overlap check", SCANNER, "return i > 0 && NSMaxRange(ranges[i - 1]) > range.location", "return false", "githubTokens"),
    ("removed lines read", SCANNER, 'case "-":\n                    oldLeft -= 1', 'case "-":\n                    out.append(AddedLine(file: file, line: newLine, text: raw.dropFirst()))\n                    oldLeft -= 1', "patchesReadOnlyAddedLinesWithNewLineNumbers"),
    ("context lines read", SCANNER, 'case " ", nil:\n                    newLine += 1', 'case " ", nil:\n                    out.append(AddedLine(file: file, line: newLine, text: raw.dropFirst()))\n                    newLine += 1', "patchesReadOnlyAddedLinesWithNewLineNumbers"),
    ("PEM body not checked", SCANNER, "guard body.length > 0, looksLikeKeyBody(ns.substring(with: body))", "guard body.length > 0", "placeholders"),
    ("summary not cleaned", SCANNER, '"\\(UntrustedText.clean($0, multiline: false)):\\(f.line)"', '"\\($0):\\(f.line)"', "summaryIsShortAndMasked"),
    ("scan not capped", SCANNER, "guard utf8.count > maxBytes else { return (text, true) }", "return (text, true)", "maskCoversTextPastTheScanLimit"),
    ("mask reads one chunk only", SCANNER, "rest = Substring(rest.unicodeScalars[chunk.unicodeScalars.endIndex...])", "rest = Substring()", "maskCoversTextPastTheScanLimit"),
    ("git output not bounded", GIT, "if data.count < limit { data.append(chunk.prefix(limit - data.count)) }", "data.append(chunk)", "gitOutputCanBeBounded"),
]

def write(f, text):
    path = os.path.join(WORK, f)
    open(path, "w").write(text)
    os.utime(path, None)

def run(cmd, timeout):
    try:
        p = subprocess.run(cmd, cwd=WORK, capture_output=True, text=True, timeout=timeout)
        return p.returncode, p.stdout + p.stderr, False
    except subprocess.TimeoutExpired as e:
        subprocess.run(["pkill", "-f", os.path.join(WORK, ".build")], capture_output=True)
        return None, "", True

def test(name, timeout=120):
    code, out, hung = run(["swift", "test", "--skip-build", "--filter", f"{name}\\b"], timeout)
    if hung: return "hung"
    if f"✘ Test {name}()" in out: return "red"
    if f"✔ Test {name}()" in out: return "green"
    return "unknown:\n" + out[-800:]

for f, text in pristine.items(): write(f, text)
code, out, _ = run(["swift", "build", "--build-tests", "-Xswiftc", "-warnings-as-errors"], 900)
assert code == 0, out[-2000:]
targets = sorted({m[4] for m in MUTANTS})
for t in targets:
    r = test(t)
    assert r == "green", f"unmutated {t}: {r}"
print(f"unmutated: {len(targets)} target tests green")

results = []
for name, f, old, new, target in MUTANTS:
    for g, text in pristine.items(): write(g, text)
    assert pristine[f].count(old) == 1, f"{name}: pattern found {pristine[f].count(old)} times"
    write(f, pristine[f].replace(old, new))
    code, out, _ = run(["swift", "build", "--build-tests"], 900)
    if code != 0:
        verdict = "INCONCLUSIVE (does not build)"
    else:
        r = test(target, timeout=60)
        verdict = {"red": "KILLED", "hung": "KILLED (hangs)"}.get(r, "SURVIVED: " + r)
    results.append((name, target, verdict))
    print(f"{verdict:30} {name}  [{target}]", flush=True)
for g, text in pristine.items(): write(g, text)
assert len(results) == len(MUTANTS) and len(MUTANTS) > 0
bad = [r for r in results if not r[2].startswith("KILLED")]
print(f"{len(results) - len(bad)}/{len(results)} killed")
sys.exit(1 if bad else 0)
