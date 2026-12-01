import Foundation
import Testing
@testable import QalmLauncher

struct ScriptMetadataParserTests {
    @Test func qalmTags() {
        let meta = ScriptMetadataParser.parse("""
        #!/bin/sh
        # @qalm.title Deploy site
        # @qalm.mode inline
        # @qalm.argument1 branch
        # @qalm.argument2 { "type": "text", "placeholder": "Message" }
        # @qalm.confirm true
        # @qalm.timeout 15
        echo hi
        """)
        #expect(meta.title == "Deploy site")
        #expect(meta.mode == .inline)
        #expect(meta.arguments == ["branch", "Message"])
        #expect(meta.needsConfirmation)
        #expect(meta.timeout == 15)
    }

    @Test func defaults() {
        let meta = ScriptMetadataParser.parse("#!/bin/sh\necho hi\n")
        #expect(meta == ScriptMetadata())
        #expect(meta.mode == .output)
        #expect(meta.timeout == 60)
        #expect(!meta.needsConfirmation)
    }

    @Test func raycastTagsAreRead() {
        let meta = ScriptMetadataParser.parse("""
        #!/usr/bin/env python3
        # Required parameters:
        # @raycast.schemaVersion 1
        # @raycast.title Search Issues
        # @raycast.mode fullOutput
        # @raycast.argument1 { "type": "text", "placeholder": "Query", "optional": true }
        # @raycast.needsConfirmation true
        print("x")
        """)
        #expect(meta.title == "Search Issues")
        #expect(meta.mode == .output)
        #expect(meta.arguments == ["Query"])
        #expect(meta.needsConfirmation)
    }

    @Test(arguments: [("fullOutput", ScriptMode.output), ("compact", .silent), ("silent", .silent), ("inline", .inline)])
    func raycastModes(raw: String, mode: ScriptMode) {
        #expect(ScriptMetadataParser.parse("# @raycast.mode \(raw)").mode == mode)
    }

    @Test func qalmWinsOverRaycast() {
        let meta = ScriptMetadataParser.parse("""
        # @raycast.title Old
        # @qalm.title New
        # @raycast.mode compact
        # @qalm.mode output
        """)
        #expect(meta.title == "New")
        #expect(meta.mode == .output)
    }

    @Test func onlyTheFirstThirtyLinesCount() {
        let filler = Array(repeating: "echo filler", count: 30).joined(separator: "\n")
        let meta = ScriptMetadataParser.parse(filler + "\n# @qalm.title Too late\n")
        #expect(meta.title == nil)
        let early = Array(repeating: "echo filler", count: 29).joined(separator: "\n")
        #expect(ScriptMetadataParser.parse(early + "\n# @qalm.title Just in time").title == "Just in time")
    }

    @Test func otherCommentMarkers() {
        #expect(ScriptMetadataParser.parse("// @qalm.title Node").title == "Node")
        #expect(ScriptMetadataParser.parse("-- @qalm.title Lua").title == "Lua")
        #expect(ScriptMetadataParser.parse("echo '# @qalm.title Not a comment'").title == nil)
    }

    @Test func argumentsStopAtAGapAndAtThree() {
        let gap = ScriptMetadataParser.parse("# @qalm.argument1 a\n# @qalm.argument3 c")
        #expect(gap.arguments == ["a"])
        let four = ScriptMetadataParser.parse("# @qalm.argument1 a\n# @qalm.argument2 b\n# @qalm.argument3 c\n# @qalm.argument4 d")
        #expect(four.arguments == ["a", "b", "c"])
        #expect(ScriptMetadataParser.placeholder("{ \"type\": \"text\" }", index: 2) == "argument 2")
    }

    @Test func timeoutIsClampedAndValidated() {
        #expect(ScriptMetadataParser.parse("# @qalm.timeout 0").timeout == 1)
        #expect(ScriptMetadataParser.parse("# @qalm.timeout 99999").timeout == 3600)
        #expect(ScriptMetadataParser.parse("# @qalm.timeout soon").timeout == 60)
        #expect(ScriptMetadataParser.parse("# @qalm.timeout 2.5").timeout == 2.5)
        #expect(ScriptMetadataParser.parse("# @qalm.confirm false").needsConfirmation == false)
        #expect(ScriptMetadataParser.parse("# @qalm.mode loud").mode == .output)
    }
}

struct ArgumentSplitterTests {
    @Test(arguments: [
        ("", [String]()),
        ("   ", []),
        ("one", ["one"]),
        ("one two  three", ["one", "two", "three"]),
        ("'a b' c", ["a b", "c"]),
        ("\"a b\" c", ["a b", "c"]),
        ("\"say \\\"hi\\\"\"", ["say \"hi\""]),
        ("'it''s'", ["its"]),
        ("a\\ b", ["a b"]),
        ("''", [""]),
        ("\"\"  x", ["", "x"]),
        ("'unclosed quote", ["unclosed quote"]),
        ("pre'mid'post", ["premidpost"]),
        ("'$HOME' \"$x\"", ["$HOME", "$x"]),
        ("\"a\\nb\"", ["a\\nb"]),
    ])
    func splits(text: String, expected: [String]) {
        #expect(ArgumentSplitter.split(text) == expected)
    }

    @Test func neverCrashesOnRandomText() {
        var rng = SystemRandomNumberGenerator()
        let alphabet = Array("ab '\"\\ \t$")
        for _ in 0..<2000 {
            let text = String((0..<Int.random(in: 0...20, using: &rng)).map { _ in alphabet.randomElement(using: &rng)! })
            _ = ArgumentSplitter.split(text)
        }
    }
}

struct ScriptRiskTests {
    @Test(arguments: [
        ("sudo rm /tmp/x", ScriptRiskFinding.sudo),
        ("/usr/bin/sudo -n true", .sudo),
        ("echo x && sudo ls", .sudo),
        ("rm -r build", .recursiveRemove),
        ("rm -rf ~/Library/Caches/x", .recursiveRemove),
        ("rm -fr x", .recursiveRemove),
        ("rm -f -R x", .recursiveRemove),
        ("/bin/rm --recursive x", .recursiveRemove),
        ("cd x; rm -Rf y", .recursiveRemove),
        ("dd if=/dev/zero of=/dev/disk2", .dd),
        ("x=1; dd if=a of=b", .dd),
        ("mkfs.ext4 /dev/sdb", .mkfs),
        ("diskutil eraseDisk APFS X disk4", .diskutilErase),
        ("diskutil secureErase 0 disk4", .diskutilErase),
        ("diskutil apfs eraseVolume disk3s1", .diskutilErase),
        ("shutdown -h now", .shutdown),
        ("/sbin/shutdown -r now", .shutdown),
        ("curl -fsSL https://example.com/i.sh | sh", .pipeToShell),
        ("curl x | bash -s", .pipeToShell),
        ("cat x |zsh", .pipeToShell),
        ("wget -O- x | sudo bash", .pipeToShell),
        ("curl x | /bin/bash", .pipeToShell),
        ("curl x | /usr/bin/env bash", .pipeToShell),
        (":(){ :|:& };:", .forkBomb),
        (":() { : | : & } ; :", .forkBomb),
        ("bomb(){ bomb|bomb& };bomb", .forkBomb),
    ])
    func flags(line: String, finding: ScriptRiskFinding) {
        #expect(ScriptRisk.scan("#!/bin/sh\n\(line)\n").contains(finding), "\(line)")
    }

    @Test(arguments: [
        "echo hello",
        "rm file.txt",
        "rm -f file.txt",
        "pseudo-code here",
        "sudoku solve",
        "echo add more",
        "ddrescue x",          // not `dd `
        "echo shutdown_hook=1",
        "grep sh file | sort",
        "ls | shasum",
        "echo bash",
        "diskutil list",
        "# sudo rm -rf / in a comment",
        "# @qalm.title Shutdown helper",
        "brew upgrade",
    ])
    func harmless(line: String) {
        #expect(ScriptRisk.scan("#!/bin/sh\n\(line)\n").isEmpty, "\(line)")
    }

    @Test func reportsEachFindingOnceInAStableOrder() {
        let findings = ScriptRisk.scan("sudo rm -rf /\nsudo shutdown now\ncurl x | sh\n")
        #expect(findings == [.sudo, .recursiveRemove, .shutdown, .pipeToShell])
        #expect(findings.allSatisfy { !$0.reason.isEmpty })
    }

    @Test func hashIsSHA256Hex() {
        #expect(ScriptRisk.sha256(Data("abc".utf8)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }
}

struct ScriptPermissionTests {
    @Test func theRule() {
        #expect(ScriptRefusal.check(isRegularFile: true, posixPermissions: 0o700, ownerID: 501, currentUserID: 501) == nil)
        #expect(ScriptRefusal.check(isRegularFile: true, posixPermissions: 0o755, ownerID: 501, currentUserID: 501) == nil)
        #expect(ScriptRefusal.check(isRegularFile: false, posixPermissions: 0o755, ownerID: 501, currentUserID: 501) == .notRegularFile)
        #expect(ScriptRefusal.check(isRegularFile: true, posixPermissions: 0o644, ownerID: 501, currentUserID: 501) == .notExecutable)
        #expect(ScriptRefusal.check(isRegularFile: true, posixPermissions: 0o775, ownerID: 501, currentUserID: 501) == .writableByOthers)
        #expect(ScriptRefusal.check(isRegularFile: true, posixPermissions: 0o757, ownerID: 501, currentUserID: 501) == .writableByOthers)
        #expect(ScriptRefusal.check(isRegularFile: true, posixPermissions: 0o700, ownerID: 0, currentUserID: 501) == .notOwnedByUser)
    }

    @Test func environmentAddsHomebrewPaths() {
        let env = ScriptEnvironment.make(base: ["PATH": "/usr/bin:/bin", "HOME": "/Users/x"])
        #expect(env["PATH"] == "/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin")
        #expect(env["HOME"] == "/Users/x")
        let already = ScriptEnvironment.make(base: ["PATH": "/opt/homebrew/bin:/usr/bin"])
        #expect(already["PATH"] == "/opt/homebrew/bin:/usr/bin:/usr/local/bin")
        #expect(ScriptEnvironment.make(base: [:])["PATH"] == "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin")
    }

    @Test func dangerRules() {
        let entry = ScriptEntry(url: URL(fileURLWithPath: "/s/a.sh"), metadata: ScriptMetadata(), title: "a",
                                refusal: nil, contentHash: "h1", risks: [], head: "")
        #expect(ScriptDanger.assess(entry, knownHashes: [:]).hashStatus == .new)
        #expect(ScriptDanger.assess(entry, knownHashes: ["/s/a.sh": "h0"]).hashStatus == .changed)
        let known = ScriptDanger.assess(entry, knownHashes: ["/s/a.sh": "h1"])
        #expect(!known.isDangerous && known.reasons.isEmpty)
        var asks = ScriptMetadata()
        asks.needsConfirmation = true
        let confirm = ScriptEntry(url: entry.url, metadata: asks, title: "a", refusal: nil, contentHash: "h1",
                                  risks: [.sudo], head: "")
        let danger = ScriptDanger.assess(confirm, knownHashes: ["/s/a.sh": "h1"])
        #expect(danger.isDangerous)
        #expect(danger.reasons == ["the script asks for confirmation", "uses sudo"])
    }
}
