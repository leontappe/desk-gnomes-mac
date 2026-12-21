import Foundation

/// `DeskGnomes --self-test`: checks of the pack file reading that need no screen. Runs without
/// Xcode (the Command Line Tools have no XCTest), which is why it is not a test target.
enum SelfTest {
    private static let sayings = """
        # Sayings.
        all = [
            "moin",
        ]

        [[shared]]
        who = ["@pos"]
        says = [
            "Issue?",
        ]

        [[shared]]
        who = ["all", "!lisa", "!@pos"]
        says = ["Rüdiger", "nicht so tief!"]  # kept as written

        [characters]
        benny = ["eins"]
        lisa = []

          [[shared]]
          who = ["lisa"]
          says = ["ganz unten"]

        """

    /// Prints what failed and returns the exit code.
    static func run() -> Int32 {
        var failed = 0
        func check(_ ok: Bool, _ what: String) {
            if !ok { failed += 1; print("FAILED: \(what)") }
        }
        func pack(groups: String) throws -> SayingsFile {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("desk-gnomes-selftest-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            try sayings.write(to: dir.appendingPathComponent("sayings.toml"), atomically: true, encoding: .utf8)
            try "name = \"t\"\n[groups]\n\(groups)\n".write(to: dir.appendingPathComponent("pack.toml"), atomically: true, encoding: .utf8)
            return try SayingsFile.load(packDir: dir)
        }
        do {
            var f = try pack(groups: "pos = [\"benny\"]")
            check(f.lines(for: "benny") == ["moin", "Issue?", "eins"], "a group's lines reach its members")
            check(f.lines(for: "dave") == ["moin", "Rüdiger", "nicht so tief!"], "\"all\" reaches everyone else")
            check(f.lines(for: "lisa") == ["moin", "ganz unten"], "\"!name\" leaves someone out; an indented block at the end counts")
            check(f.unknownGroups().isEmpty, "known groups are not reported")
            check(f.render() == sayings, "saving leaves the file as it was")
            var mine = SayingsFile()
            mine.characters = ["benny": ["Issue?", "moin", "zwei"]]
            check(f.merge(mine) == 1 && f.characters["benny"] == ["eins", "zwei"],
                  "merge skips lines the pack moved to a group or to all")
            check(try pack(groups: "po = []").unknownGroups() == ["@pos"], "an unknown group is reported")
        } catch {
            check(false, "\(error)")
        }
        for bad in ["[[a]]\nx = 1\n[a]\ny = 2\n", "a = 1\n[[a]]\nx = 1\n", "[[a]]\nx = 1\n[a.b]\nc = 1\n", "[[a]\nx = 1\n"] {
            check((try? TOMLParser.parse(bad)) == nil, "TOML must be refused: \(bad.debugDescription)")
        }
        print(failed == 0 ? "self-test ok" : "self-test: \(failed) failed")
        return failed == 0 ? 0 : 1
    }
}
