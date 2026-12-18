import Foundation

/// How an answer did: the same shape for every language.
public struct RunResult: Codable, Sendable {
    public struct TestResult: Codable, Sendable, Equatable {
        public var name: String
        public var passed: Bool
        public var expected: String
        public var actual: String
        /// What was raised, if the test didn't get as far as an answer.
        public var error: String?
        /// The line of your code it came from.
        public var line: Int?
    }

    /// A problem that kept the code from running at all.
    public struct BuildError: Codable, Sendable, Equatable {
        /// Which part: "answer" is the user's own code.
        public var part: String
        public var line: Int?
        public var message: String
    }

    public var tests: [TestResult] = []
    public var buildErrors: [BuildError] = []
    public var stop: Sandbox.Stop?
    public var stdout = ""
    public var stderr = ""
    public var seconds = 0.0
    /// How many tests should have reported; fewer means the program ended early.
    public var planned = 0

    public var passed: Bool { buildErrors.isEmpty && stop == nil && planned > 0 && tests.count == planned && tests.allSatisfy(\.passed) }
    public var ran: Bool { buildErrors.isEmpty && stop == nil && tests.count == planned }
}

/// Runs an answer to a spec: its fixed tests, plus cases with random data where the reference gives the expected value.
public protocol PracticeRunner: Sendable {
    var language: PracticeLanguage { get }
    /// Nil when the runner is ready; otherwise what is missing.
    var missing: String? { get }
    func run(_ spec: PracticeSpec, answer: String, seeds: [Int]) throws -> RunResult
}

public enum PracticeFolders {
    /// `~/Library/Application Support/HoverRead/practice`, or HOVERREAD_PRACTICE_DIR.
    public static var root: URL {
        if let p = ProcessInfo.processInfo.environment["HOVERREAD_PRACTICE_DIR"], !p.isEmpty { return URL(fileURLWithPath: p, isDirectory: true) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("HoverRead/practice", isDirectory: true)
    }

    /// Gives `body` an empty folder that is gone afterwards.
    static func withRunFolder<T>(_ body: (URL) throws -> T) throws -> T {
        let dir = root.appendingPathComponent("runs/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        return try body(dir)
    }

    /// The harness appends one JSON line per test, so the tests before a crash are still known.
    static func results(_ dir: URL) -> [RunResult.TestResult] {
        guard let text = try? String(contentsOf: dir.appendingPathComponent("results.jsonl"), encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { try? JSONDecoder().decode(RunResult.TestResult.self, from: Data($0.utf8)) }
    }
}

// MARK: - Python

/// CPython in its own process. HoverRead keeps a private copy with numpy and pandas (`PythonRunner.install`).
public struct PythonRunner: PracticeRunner {
    public let language = PracticeLanguage.python
    public static let version = "3.13"
    let home: URL

    public init() { home = PracticeFolders.root.appendingPathComponent("python", isDirectory: true) }

    var python: URL { home.appendingPathComponent("venv/bin/python") }
    public var missing: String? { FileManager.default.isExecutableFile(atPath: python.path) ? nil : "HoverRead's Python isn't installed yet." }

    /// Where `uv`'s installers put it.
    public static var uv: URL? {
        let home = NSHomeDirectory()
        return ["\(home)/.local/bin/uv", "/opt/homebrew/bin/uv", "/usr/local/bin/uv", "\(home)/.cargo/bin/uv"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    /// Downloads Python, numpy and pandas into HoverRead's own folder (about 200 MB).
    public func install() throws {
        guard let uv = Self.uv else { throw Sandbox.Failure.cannotStart("uv isn't installed. See https://docs.astral.sh/uv/") }
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        for arguments in [["venv", "--clear", "--managed-python", "--python", Self.version, home.appendingPathComponent("venv").path],
                          ["pip", "install", "--compile-bytecode", "--python", python.path, "numpy", "pandas>=3,<4"]] {
            let p = Process()
            p.executableURL = uv
            p.arguments = ["--no-config", "--quiet"] + arguments
            p.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin", "UV_PYTHON_INSTALL_DIR": home.appendingPathComponent("cpython").path]
            let err = Pipe()
            p.standardError = err
            try p.run()
            let message = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            p.waitUntilExit()
            guard p.terminationStatus == 0 else { throw Sandbox.Failure.cannotStart(message) }
        }
    }

    public func run(_ spec: PracticeSpec, answer: String, seeds: [Int]) throws -> RunResult {
        try PracticeFolders.withRunFolder { dir in
            let job: [String: Any] = [
                "setup": spec.setup, "answer": answer, "reference": spec.reference, "random": spec.randomCase, "function": spec.function, "seeds": seeds,
                "tests": spec.tests.map { ["name": $0.name, "call": $0.call, "expected": $0.expected] },
            ]
            try JSONSerialization.data(withJSONObject: job).write(to: dir.appendingPathComponent("job.json"))
            try Self.harness.write(to: dir.appendingPathComponent("harness.py"), atomically: true, encoding: .utf8)
            let out = try Sandbox.run(python, ["-I", "-B", "-X", "utf8", "harness.py"], in: dir,
                                      environment: ["HOME": dir.path, "TMPDIR": dir.path, "PYTHONHASHSEED": "0", "OPENBLAS_NUM_THREADS": "1"],
                                      rules: .init(readable: [home], writable: [dir]), seconds: 8, megabytes: 512)
            var r = RunResult(stop: out.stop, stdout: out.stdout, stderr: out.stderr, seconds: out.seconds, planned: spec.tests.count + seeds.count)
            if let data = try? Data(contentsOf: dir.appendingPathComponent("build.json")),
               let errors = try? JSONDecoder().decode([RunResult.BuildError].self, from: data) { r.buildErrors = errors }
            r.tests = PracticeFolders.results(dir)
            if r.stop == nil, r.buildErrors.isEmpty, r.tests.count < r.planned { r.stop = .crashed }
            return r
        }
    }

    static let harness = #"""
    import json, math, random, sys, traceback

    job = json.load(open("job.json"))
    results = open("results.jsonl", "w", buffering=1)


    def show(v):
        try:
            s = repr(v)
        except BaseException as e:
            s = f"<can't be shown: {type(e).__name__}>"
        return s if len(s) <= 2000 else s[:2000] + " …"


    def same(a, b):
        pd, np = sys.modules.get("pandas"), sys.modules.get("numpy")
        if pd is not None:
            for kind, check in ((pd.DataFrame, pd.testing.assert_frame_equal), (pd.Series, pd.testing.assert_series_equal)):
                if isinstance(a, kind) or isinstance(b, kind):
                    if not (isinstance(a, kind) and isinstance(b, kind)):
                        return False
                    loose = dict(check_dtype=False, check_names=False, check_freq=False, check_index_type=False, rtol=1e-6, atol=1e-9)
                    if kind is pd.DataFrame:
                        loose["check_column_type"] = False
                    try:
                        check(a, b, **loose)
                        return True
                    except AssertionError:
                        return False
            if isinstance(a, pd.Index) or isinstance(b, pd.Index):
                return isinstance(a, pd.Index) and isinstance(b, pd.Index) and same(list(a), list(b))
            if a is pd.NA or b is pd.NA or a is pd.NaT or b is pd.NaT:
                return a is b
        if np is not None:
            if isinstance(a, np.ndarray) or isinstance(b, np.ndarray):
                return isinstance(a, np.ndarray) and isinstance(b, np.ndarray) and a.shape == b.shape and same(a.tolist(), b.tolist())
            a = a.item() if isinstance(a, np.generic) else a
            b = b.item() if isinstance(b, np.generic) else b
        if isinstance(a, bool) or isinstance(b, bool):
            return isinstance(a, bool) and isinstance(b, bool) and a == b
        if isinstance(a, (int, float)) and isinstance(b, (int, float)):
            if isinstance(a, int) and isinstance(b, int):
                return a == b
            return (math.isnan(a) and math.isnan(b)) or math.isclose(a, b, rel_tol=1e-9, abs_tol=1e-9)
        if isinstance(a, dict) and isinstance(b, dict):
            return a.keys() == b.keys() and all(same(a[k], b[k]) for k in a)
        if type(a) in (list, tuple) and type(a) is type(b):
            return len(a) == len(b) and all(same(x, y) for x, y in zip(a, b))
        return type(a) is type(b) and bool(a == b) or (a is None and b is None) or (not isinstance(a, (list, tuple)) and bool(a == b))


    def raises(fn):
        try:
            fn()
        except Exception as e:
            return type(e).__name__
        return None


    def caught(fn):
        try:
            fn()
        except Exception as e:
            return e
        return None


    def line_of(e):
        if isinstance(e, SyntaxError) and e.filename == "answer.py":
            return e.lineno
        lines = [f.lineno for f in traceback.extract_tb(e.__traceback__) if f.filename == "answer.py"]
        return lines[-1] if lines else None


    parts, errors = {}, []
    for part in ("setup", "answer", "reference", "random"):
        try:
            parts[part] = compile(job[part], part + ".py", "exec")
        except (SyntaxError, ValueError) as e:
            errors.append({"part": part, "line": getattr(e, "lineno", None), "message": f"{type(e).__name__}: {getattr(e, 'msg', e)}"})


    def world(*names):
        """A fresh namespace with these parts run in it, so tests can't affect each other."""
        ns = {"__name__": "exercise", "raises": raises, "caught": caught}
        for n in names:
            exec(parts[n], ns)
        return ns


    if not errors:
        for part, names in (("setup", ["setup"]), ("answer", ["setup", "answer"]), ("reference", ["setup", "reference"]), ("random", ["setup", "random"])):
            try:
                ns = world(*names)
                wanted = {"answer": job["function"], "reference": job["function"], "random": "random_case"}.get(part)
                if wanted and not callable(ns.get(wanted)):
                    errors.append({"part": part, "line": None, "message": f"{wanted} is not defined"})
            except BaseException as e:
                errors.append({"part": part, "line": line_of(e), "message": f"{type(e).__name__}: {e}"})
                break
    if errors:
        json.dump(errors, open("build.json", "w"))
        sys.exit(0)


    def test(name, want, got):
        r = {"name": name, "passed": False, "expected": "", "actual": ""}
        try:
            w = want()
            r["expected"] = show(w)
            g = got()
            r["actual"] = show(g)
            r["passed"] = bool(same(g, w))
        except BaseException as e:
            r["error"], r["line"] = f"{type(e).__name__}: {e}"[:2000], line_of(e)
        results.write(json.dumps(r) + "\n")


    for t in job["tests"]:
        test(t["name"], lambda: eval(t["expected"].strip(), world("setup")), lambda: eval(t["call"].strip(), world("setup", "answer")))
    for seed in job["seeds"]:
        case = lambda: world("setup", "random")["random_case"](random.Random(seed))
        test(f"random data {seed}", lambda: world("setup", "reference")[job["function"]](*case()), lambda: world("setup", "answer")[job["function"]](*case()))
    results.close()
    """#
}

// MARK: - Go

/// The official Go toolchain, when it's installed. Builds and runs in two steps: the compiler has to
/// start other programs, the answer may not.
public struct GoRunner: PracticeRunner {
    public let language = PracticeLanguage.go
    let go: URL?

    public init() {
        go = (["/usr/local/go/bin/go", "/opt/homebrew/bin/go", "/usr/local/bin/go"]
            + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map { "\($0)/go" })
            .first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    public var missing: String? { go == nil ? "Go isn't installed. Get it from https://go.dev/dl/" : nil }

    public func run(_ spec: PracticeSpec, answer: String, seeds: [Int]) throws -> RunResult {
        guard let go else { throw Sandbox.Failure.cannotStart(missing!) }
        let cache = PracticeFolders.root.appendingPathComponent("go-cache", isDirectory: true)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        return try PracticeFolders.withRunFolder { dir in
            var files = ["go.mod": "module exercise\n\ngo 1.24\n", "harness.go": Self.harness, "cases.go": Self.cases(spec, seeds: seeds)]
            files["setup.go"] = Self.file("setup", spec.setup)
            files["answer.go"] = Self.file("answer", answer)
            files["reference.go"] = Self.file("reference", Self.renamed(spec.function, in: spec.reference))
            files["random.go"] = Self.file("random", spec.randomCase)
            for (name, text) in files { try text.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8) }
            let temp = dir.appendingPathComponent("tmp", isDirectory: true) // go refuses a module in the temporary folder itself
            try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
            let root = Sandbox.realPath(go).replacingOccurrences(of: "/bin/go", with: "")
            let environment = ["HOME": dir.path, "TMPDIR": temp.path, "GOCACHE": cache.path, "GOTOOLCHAIN": "local", "GOPROXY": "off", "GOFLAGS": "-mod=mod",
                               "GOENV": "off", "GOWORK": "off", "CGO_ENABLED": "0", "GOTELEMETRY": "off", "PATH": "/usr/bin:/bin"]
            let build = try Sandbox.run(go, ["build", "-o", "program", "."], in: dir, environment: environment,
                                        rules: .init(readable: [URL(fileURLWithPath: root)], writable: [dir, cache], mayStartPrograms: true), seconds: 60, megabytes: 1_500)
            var r = RunResult(stop: build.stop, stderr: build.stderr, seconds: build.seconds, planned: spec.tests.count + seeds.count)
            guard build.stop == nil, build.status == 0 else {
                if build.stop == nil { r.buildErrors = Self.buildErrors(build.stderr) }
                return r
            }
            let out = try Sandbox.run(dir.appendingPathComponent("program"), [], in: dir, environment: ["HOME": dir.path, "TMPDIR": dir.path, "GOMEMLIMIT": "400MiB"],
                                      rules: .init(writable: [dir]), seconds: 5, megabytes: 512)
            r.stop = out.stop
            r.stdout = out.stdout
            r.stderr = out.stderr
            r.seconds += out.seconds
            r.tests = PracticeFolders.results(dir)
            if r.stop == nil, r.tests.count < r.planned { r.stop = .crashed } // a panic in a goroutine, a deadlock, os.Exit
            return r
        }
    }

    // MARK: Files

    /// Standard packages whose import is added when the code uses them.
    static let packages: [String: String] = Dictionary(uniqueKeysWithValues: [
        "bufio", "bytes", "cmp", "context", "errors", "fmt", "io", "iter", "maps", "math", "os", "reflect", "regexp", "slices", "sort", "strconv",
        "strings", "sync", "time", "unicode", "container/heap", "container/list", "container/ring", "encoding/json", "math/big", "math/bits", "math/rand", "sync/atomic",
        "text/tabwriter", "unicode/utf8",
    ].map { ($0.components(separatedBy: "/").last!, "\"\($0)\"") })

    /// The code as a file of the program. Everything added goes on the first line, and `//line` keeps the reader's own line numbers.
    static func file(_ part: String, _ code: String) -> String {
        // Package and import lines move to the first line, leaving empty ones behind, so line numbers stay right.
        var body = code
        var known = packages
        for pattern in [#"(?m)^[ \t]*package[ \t]+\w+[ \t]*$"#, #"(?ms)^[ \t]*import[ \t]*\(.*?\)"#, #"(?m)^[ \t]*import[ \t]+.*$"#] {
            while let r = body.range(of: pattern, options: .regularExpression) {
                for m in body[r].matches(of: #/(?:(\w+)[ \t]+)?"([^"]+)"/#) {
                    let alias = m.1.map(String.init).flatMap { $0 == "import" ? nil : $0 }
                    known[alias ?? m.2.components(separatedBy: "/").last!] = (alias.map { $0 + " \"" } ?? "\"") + m.2 + "\""
                }
                body.replaceSubrange(r, with: String(repeating: "\n", count: body[r].filter { $0 == "\n" }.count))
            }
        }
        // Names in comments and strings aren't uses.
        let bare = body.replacingOccurrences(of: #"//[^\n]*|/\*[\s\S]*?\*/|"(?:\\.|[^"\\\n])*"|`[^`]*`"#, with: " ", options: .regularExpression)
        let used = known.filter { name, _ in bare.range(of: #"(?<![\w.])"# + name + #"\.[A-Z]"#, options: .regularExpression) != nil }
        let imports = used.values.sorted().map { "import \($0); " }.joined()
        return "package main; \(imports)\n//line \(part).go:1\n\(body)\n"
    }

    /// The reference lives next to the answer, so everything it declares (the function, its types, helpers) gets another name.
    /// Text, comments and names from packages (`sort.Interface`) stay as they are.
    static func renamed(_ function: String, in code: String) -> String {
        let declared = Set(code.matches(of: #/(?m)^(?:func|type|var|const)[ \t]+(\w+)/#).map { String($0.1) }).union([function])
        var out = "", last = code.startIndex
        for m in code.matches(of: #/\/\/[^\n]*|\/\*[\s\S]*?\*\/|"(?:\\.|[^"\\\n])*"|`[^`]*`|'(?:\\.|[^'\\\n])+'|(?:(\w+)\.)?\b([A-Za-z_]\w*)/#) {
            guard let name = m.2, declared.contains(String(name)), m.1.map({ packages[String($0)] == nil }) ?? true else { continue }
            out += code[last..<name.endIndex] + "PxReference"
            last = name.endIndex
        }
        return out + code[last...]
    }
    static func reference(_ function: String) -> String { function + "PxReference" }

    static func cases(_ spec: PracticeSpec, seeds: [Int]) -> String {
        let quoted = { (s: String) in "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "\n", with: " ") + "\"" }
        var code = "func pxCases() {\n"
        for t in spec.tests {
            code += "pxTest(\(quoted(t.name)), func() (any, any) { return pxPair(\(t.call.trimmingCharacters(in: .whitespacesAndNewlines)), \(t.expected.trimmingCharacters(in: .whitespacesAndNewlines))) })\n"
        }
        for s in seeds {
            let random = "randomCase(rand.New(rand.NewSource(\(s))))"
            code += "pxTest(\"random data \(s)\", func() (any, any) { return pxPair(pxAll(\(spec.function)(\(random))), pxAll(\(reference(spec.function))(\(random)))) })\n"
        }
        return file("cases", code + "}\n")
    }

    /// "answer.go:3:5: undefined: x" → part, line, message.
    static func buildErrors(_ text: String) -> [RunResult.BuildError] {
        var out: [RunResult.BuildError] = []
        for line in text.split(separator: "\n").map(String.init) where !line.hasPrefix("#") {
            if let m = line.firstMatch(of: #/(\w+)\.go:(\d+)(?::\d+)?: (.*)/#) {
                out.append(.init(part: String(m.1), line: Int(m.2), message: String(m.3)))
            } else if line.hasPrefix("\t"), !out.isEmpty {
                out[out.count - 1].message += " " + line.trimmingCharacters(in: .whitespaces)
            }
        }
        return out.isEmpty ? [.init(part: "program", line: nil, message: text.trimmingCharacters(in: .whitespacesAndNewlines))] : out
    }

    static let harness = #"""
    package main

    import (
        "encoding/json"
        "fmt"
        "math"
        "os"
        "reflect"
        "regexp"
        "runtime/debug"
        "strconv"
        "strings"
    )

    type pxResult struct {
        Name     string `json:"name"`
        Passed   bool   `json:"passed"`
        Expected string `json:"expected"`
        Actual   string `json:"actual"`
        Error    string `json:"error,omitempty"`
        Line     int    `json:"line,omitempty"`
    }

    var pxOut *os.File
    var pxLine = regexp.MustCompile(`answer\.go:(\d+)`)

    func pxShow(v any) string {
        s := ""
        switch x := v.(type) {
        case error:
            s = "error: " + x.Error()
        case pxValues:
            parts := []string{}
            for _, p := range x {
                parts = append(parts, pxShow(p))
            }
            s = strings.Join(parts, ", ")
        default:
            s = strings.ReplaceAll(fmt.Sprintf("%#v", v), "main.", "")
        }
        if len(s) > 2000 {
            s = s[:2000] + " …"
        }
        return s
    }

    type pxValues []any

    func pxAll(v ...any) pxValues { return v }

    func pxPair[T any](got, want T) (any, any) { return got, want }

    func pxTest(name string, f func() (any, any)) {
        r := pxResult{Name: name}
        func() {
            defer func() {
                if e := recover(); e != nil {
                    r.Error = fmt.Sprint("panic: ", e)
                    if m := pxLine.FindStringSubmatch(string(debug.Stack())); m != nil {
                        r.Line, _ = strconv.Atoi(m[1])
                    }
                }
            }()
            got, want := f()
            r.Actual, r.Expected = pxShow(got), pxShow(want)
            r.Passed = pxSame(reflect.ValueOf(got), reflect.ValueOf(want), 0)
        }()
        line, _ := json.Marshal(r)
        pxOut.Write(append(line, '\n'))
    }

    func pxSame(a, b reflect.Value, depth int) bool {
        if !a.IsValid() || !b.IsValid() {
            return a.IsValid() == b.IsValid()
        }
        if a.Type() != b.Type() || depth > 50 {
            return false
        }
        switch a.Kind() {
        case reflect.Float32, reflect.Float64:
            x, y := a.Float(), b.Float()
            return x == y || (math.IsNaN(x) && math.IsNaN(y)) || math.Abs(x-y) <= 1e-9*math.Max(1, math.Max(math.Abs(x), math.Abs(y)))
        case reflect.Slice, reflect.Array:
            if a.Len() != b.Len() {
                return false
            }
            for i := 0; i < a.Len(); i++ {
                if !pxSame(a.Index(i), b.Index(i), depth+1) {
                    return false
                }
            }
            return true
        case reflect.Map:
            if a.Len() != b.Len() {
                return false
            }
            for _, k := range a.MapKeys() {
                if v := b.MapIndex(k); !v.IsValid() || !pxSame(a.MapIndex(k), v, depth+1) {
                    return false
                }
            }
            return true
        case reflect.Struct:
            for i := 0; i < a.NumField(); i++ {
                if !pxSame(a.Field(i), b.Field(i), depth+1) {
                    return false
                }
            }
            return true
        case reflect.Pointer, reflect.Interface:
            if a.IsNil() || b.IsNil() {
                return a.IsNil() == b.IsNil()
            }
            return pxSame(a.Elem(), b.Elem(), depth+1)
        case reflect.Func:
            return a.IsNil() && b.IsNil()
        case reflect.Bool:
            return a.Bool() == b.Bool()
        case reflect.String:
            return a.String() == b.String()
        case reflect.Complex64, reflect.Complex128:
            return a.Complex() == b.Complex()
        case reflect.Chan, reflect.UnsafePointer:
            return a.Pointer() == b.Pointer()
        }
        if a.CanInt() {
            return a.Int() == b.Int()
        }
        return a.CanUint() && a.Uint() == b.Uint()
    }

    func main() {
        pxOut, _ = os.Create("results.jsonl")
        pxCases()
    }
    """#
}
