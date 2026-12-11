import Foundation
import Testing
@testable import QalmCore

/// Fixtures are assembled at run time from split prefixes and seeded pseudo-random bodies, so
/// no string in this file looks like a real credential to a secret scanner.
enum SecretFixtures {
    static let lower = "abcdefghijklmnopqrstuvwxyz"
    static let upper = "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
    static let digits = "0123456789"
    static let alnum = lower + upper + digits
    static let base64 = alnum + "+/"
    static let base64url = alnum + "-_"

    /// SplitMix64: deterministic, so a fixture is the same on every run.
    struct Rng {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// `count` characters from `alphabet`, always containing a lower-case letter, an upper-case
    /// letter and a digit when the alphabet has them (real keys virtually always do).
    static func random(_ count: Int, from alphabet: String = alnum, seed: UInt64) -> String {
        let chars = Array(alphabet)
        var rng = Rng(state: seed)
        var out = (0..<count).map { _ in chars[Int(rng.next() % UInt64(chars.count))] }
        let required: [(Character) -> Bool] = [\.isLowercase, \.isUppercase, \.isNumber]
        for (slot, test) in required.enumerated() where count > slot * 7 {
            guard !out.contains(where: test), let pick = chars.first(where: test) else { continue }
            out[slot * 7] = pick
        }
        return String(out)
    }

    static func b64url(_ text: String) -> String {
        Data(text.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static var anthropic: String { "sk-" + "ant-" + "api03-" + random(93, from: base64url, seed: 1) }
    static var openAIProject: String { "sk-" + "proj-" + random(120, from: base64url, seed: 2) }
    static var openAILegacy: String { "sk-" + random(48, seed: 3) }
    static var awsID: String { "AK" + "IA" + random(16, from: upper + digits, seed: 4) }
    static var awsSessionID: String { "AS" + "IA" + random(16, from: upper + digits, seed: 5) }
    static func github(_ prefix: String, seed: UInt64) -> String { prefix + "_" + random(36, seed: seed) }
    static var githubFineGrained: String { "github" + "_pat_" + random(82, from: alnum + "_", seed: 6) }
    static var slack: String { "xox" + "b-" + "2" + random(11, from: digits, seed: 7) + "-" + random(13, from: digits, seed: 8) + "-" + random(24, seed: 9) }
    static var google: String { "AI" + "za" + random(35, from: base64url, seed: 10) }
    static var stripeLive: String { "sk" + "_live_" + random(99, seed: 11) }
    static var stripeRestricted: String { "rk" + "_live_" + random(24, seed: 12) }
    static var stripePublishable: String { "pk" + "_live_" + random(24, seed: 13) }
    static var gitlab: String { "gl" + "pat-" + random(20, from: base64url, seed: 14) }
    static var npm: String { "np" + "m_" + random(36, seed: 15) }
    static var jwt: String {
        b64url(#"{"alg":"HS256","typ":"JWT"}"#) + "." + b64url(#"{"sub":"1234567890","name":"Test User","iat":1516239022}"#)
            + "." + random(43, from: base64url, seed: 16)
    }
    static func pem(_ label: String, seed: UInt64) -> String {
        let body = (0..<6).map { random(64, from: base64, seed: seed &+ UInt64($0)) }.joined(separator: "\n")
        return "-----" + "BEGIN \(label)-----\n" + body + "\n-----" + "END \(label)-----"
    }
    static var randomToken: String { random(40, seed: 17) }
    static var awsSecretLike: String { random(40, from: base64, seed: 18) }
}

@Suite struct SecretDetectorTests {
    typealias F = SecretFixtures

    @Test func knownPrefixesAreRecognised() {
        let cases: [(String, SecretKind)] = [
            (F.anthropic, .anthropicKey),
            (F.openAIProject, .openAIKey),
            (F.openAILegacy, .openAIKey),
            (F.awsID, .awsAccessKeyID),
            (F.awsSessionID, .awsAccessKeyID),
            (F.github("gh" + "p", seed: 20), .githubToken),
            (F.github("gh" + "o", seed: 21), .githubToken),
            (F.github("gh" + "u", seed: 22), .githubToken),
            (F.github("gh" + "s", seed: 23), .githubToken),
            (F.github("gh" + "r", seed: 24), .githubToken),
            (F.githubFineGrained, .githubToken),
            (F.slack, .slackToken),
            (F.google, .googleAPIKey),
            (F.stripeLive, .stripeKey),
            (F.stripeRestricted, .stripeKey),
            (F.stripePublishable, .stripeKey),
            (F.gitlab, .gitlabToken),
            (F.npm, .npmToken),
            ("hf" + "_" + F.random(34, seed: 25), .huggingFaceToken),
            ("AGE-SECRET-" + "KEY-1" + F.random(58, from: F.upper + F.digits, seed: 26), .ageSecretKey),
        ]
        for (token, kind) in cases {
            #expect(SecretDetector.classify(token) == kind, "\(kind)")
            #expect(SecretDetector.looksSecret(token), "\(kind)")
        }
    }

    @Test func secretsInsideOrdinaryTextAreFound() {
        let cases: [(String, SecretKind)] = [
            ("export GITHUB_TOKEN=\(F.github("gh" + "p", seed: 30))", .githubToken),
            ("Authorization: Bearer \(F.jwt)", .jwt),
            (#"{"api_key": "\#(F.anthropic)", "model": "x"}"#, .anthropicKey),
            ("my key is \(F.awsID).", .awsAccessKeyID),
            ("curl -u \(F.stripeLive): https://api.example.com/v1/charges", .stripeKey),
            ("aws_secret_access_key = \(F.awsSecretLike)", .highEntropyToken),
            ("Café 🎉 token: \(F.npm) — done", .npmToken),
            ("https://api.example.com/v1/items?key=\(F.google)&page=2", .googleAPIKey),
        ]
        for (text, kind) in cases {
            #expect(SecretDetector.classify(text) == kind, "\(text)")
        }
    }

    @Test func jwtVariants() {
        #expect(SecretDetector.classify(F.jwt) == .jwt)
        // Unsigned (alg none): header.payload with a trailing dot.
        let parts = F.jwt.split(separator: ".")
        #expect(SecretDetector.classify("\(parts[0]).\(parts[1]).") == .jwt)
        // A sentence-ending period does not break it.
        #expect(SecretDetector.classify("Token is \(F.jwt).") == .jwt)
        // "eyJ" alone or a short dotted word is not a JWT.
        #expect(SecretDetector.classify("eyJ is how base64 JSON starts") == nil)
        #expect(SecretDetector.classify("eyJhbGc.eyJzdWI.sig") == nil)
    }

    @Test func privateKeyBlocks() {
        for label in ["RSA PRIVATE KEY", "OPENSSH PRIVATE KEY", "EC PRIVATE KEY", "PRIVATE KEY",
                      "ENCRYPTED PRIVATE KEY", "PGP PRIVATE KEY BLOCK"] {
            let block = F.pem(label, seed: 40)
            #expect(SecretDetector.classify(block) == .privateKey, "\(label)")
            #expect(SecretDetector.classify("Here it is:\n\(block)\nthanks") == .privateKey, "\(label)")
        }
        // A header alone (END line missing) still counts.
        #expect(SecretDetector.classify("-----" + "BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAA") == .privateKey)
        // Public material does not.
        let cert = "-----" + "BEGIN CERTIFICATE-----\nMIIBszCCAVmgAwIBAgIU\n-----" + "END CERTIFICATE-----"
        #expect(SecretDetector.classify(cert) == nil)
        #expect(SecretDetector.classify("-----" + "BEGIN PUBLIC KEY-----\nMFkwEwYHKoZI\n-----" + "END PUBLIC KEY-----") == nil)
    }

    @Test func highEntropyTokens() {
        #expect(SecretDetector.classify(F.randomToken) == .highEntropyToken)
        #expect(SecretDetector.classify(F.awsSecretLike) == .highEntropyToken)
        #expect(SecretDetector.classify(F.random(32, seed: 50)) == .highEntropyToken)
        #expect(SecretDetector.classify(F.random(64, from: F.base64url, seed: 51)) == .highEntropyToken)
        // Shorter than the minimum: not flagged without a known prefix.
        #expect(SecretDetector.classify(F.random(24, seed: 52)) == nil)
    }

    @Test func ordinaryTextIsNotFlagged() {
        let prose = Data("The quick brown fox jumps over the lazy dog and keeps on running all day".utf8)
            .base64EncodedString()
        let negatives = [
            "Hello, world! This is a perfectly ordinary sentence about clipboard history.",
            "Meeting moved to 3:30pm on Thursday; bring the Q3 numbers and the 2024 roadmap.",
            "https://www.example.com/path/to/some/resource?query=value&other=thing#section-2",
            "https://docs.example.com/v2/Reference/APIs/ClipboardHistory2024Overview/index.html",
            "/Users/someone/Library/Application Support/Qalm/Clipboard/index.json",
            "Sources/QalmClipboard/ClipboardCapturePipeline.swift",
            "~/Projects/qalm2/Tests/QalmCoreTests/SecretDetectorTests.swift",
            UUID().uuidString,
            "550e8400-e29b-41d4-a716-446655440000",
            "3f786850e387550fdab836ed7e6dc881de23001b",                                   // git SHA
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",           // SHA-256
            "Supercalifragilisticexpialidocious",
            "pneumonoultramicroscopicsilicovolcanoconiosis",
            "AbstractSingletonProxyFactoryBean",
            "NSPasteboardTypeStringRepresentation2024",
            "kMDItemContentTypeTreeIdentifier123",
            "ThisIsAVeryLongCamelCaseIdentifierV2",
            "com.markmcguill.strongbox.mac.pro",
            "someone@example.com",
            "12345678901234567890123456789012345678901234567890",
            "let value = try JSONDecoder().decode(ClipboardItem.self, from: data)",
            "sk-learn is a Python library",
            "sk-fix-the-very-long-feature-branch-name-here",
            "AKIA is the prefix of an AWS access key ID",
            "ghp_short",
            prose,
            "",
            "    \n\t ",
        ]
        for text in negatives {
            #expect(SecretDetector.classify(text) == nil, "\(text)")
            #expect(SecretDetector.redact(text) == text, "\(text)")
        }
    }

    @Test func redactReplacesOnlyTheSecrets() {
        let token = F.github("gh" + "p", seed: 60)
        let text = "before \(token) after"
        #expect(SecretDetector.redact(text) == "before [redacted GitHub token] after")

        let mixed = "Key: \(F.anthropic)\nJWT: \(F.jwt)\nCafé 🎉 \(F.awsID).\n\(F.pem("RSA PRIVATE KEY", seed: 61))\nbye"
        let redacted = SecretDetector.redact(mixed)
        #expect(redacted == "Key: [redacted Anthropic API key]\nJWT: [redacted JSON Web Token]\nCafé 🎉 [redacted AWS access key ID].\n[redacted private key]\nbye")
        #expect(!SecretDetector.looksSecret(redacted))
        #expect(SecretDetector.redact(redacted) == redacted)
    }

    @Test func scanReturnsKindsAndStringRanges() {
        let token = F.github("gh" + "p", seed: 62)
        let text = "Café 🎉 \(token) and \(F.awsID)."
        let matches = SecretDetector.scan(text)
        #expect(matches.map(\.kind) == [.githubToken, .awsAccessKeyID])
        #expect(matches.map { String(text[$0.range]) } == [token, F.awsID])
        #expect(SecretDetector.scan("nothing to see here").isEmpty)
        #expect(SecretDetector.version >= 1)
    }

    @Test func redactDropsTextPastTheScanLimit() {
        let tail = F.github("gh" + "p", seed: 70)
        let big = String(repeating: "word ", count: SecretDetector.scanLimit / 5 + 10) + tail
        let redacted = SecretDetector.redact(big)
        #expect(!redacted.contains(tail))
        #expect(redacted.hasSuffix("[… rest not shown: too long to check for secrets]"))
        #expect(redacted.utf8.count <= SecretDetector.scanLimit + 100)
    }

    // MARK: Budget

    /// Thread CPU time of one run of `body`, in milliseconds.
    static func cpuMilliseconds(_ body: () -> Void) -> Double {
        func now() -> Double {
            var ts = timespec()
            clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
            return Double(ts.tv_sec) * 1000 + Double(ts.tv_nsec) / 1_000_000
        }
        let start = now()
        body()
        return now() - start
    }

    /// Fastest-of-`runs` CPU time of `body` divided by the same for `calibration`, with the two
    /// interleaved on this thread at user-interactive QoS (restored afterwards). Core speed, efficiency
    /// cores and load slow both down together, so the ratio holds still where absolute time does not.
    static func cpuRatio(runs: Int = 9, _ body: () -> Void, against calibration: () -> Void) -> Double {
        var previousQoS = QOS_CLASS_UNSPECIFIED
        var previousPriority: Int32 = 0
        pthread_get_qos_class_np(pthread_self(), &previousQoS, &previousPriority)
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
        defer { if previousQoS != QOS_CLASS_UNSPECIFIED { pthread_set_qos_class_self_np(previousQoS, previousPriority) } }
        body(); calibration()   // warm up
        var bestBody = Double.infinity, bestCalibration = Double.infinity
        for _ in 0..<runs {
            bestBody = min(bestBody, cpuMilliseconds(body))
            bestCalibration = min(bestCalibration, cpuMilliseconds(calibration))
        }
        return bestBody / max(bestCalibration, 0.000_1)
    }

    /// A fixed amount of comparable work: one linear pass over 1 MB of text, counting bytes of a few
    /// classes. The result goes through `sink` so it is not optimized away.
    nonisolated(unsafe) static var sink = 0
    static func calibrationWork(_ text: String) {
        var letters = 0, digits = 0, other = 0
        for byte in text.utf8 {
            if byte >= 97 && byte <= 122 { letters += 1 } else if byte >= 48 && byte <= 57 { digits += 1 } else { other += 1 }
        }
        sink &+= letters &* 3 &+ digits &* 5 &+ other
    }

    @Test func oneMegabyteStaysWithinBudget() {
        let paragraph = "Copied from https://www.example.com/docs/v2/Getting-Started at 10:42. The ClipboardCapturePipeline "
            + "hashes 3f786850e387550fdab836ed7e6dc881de23001b off the main actor; see Sources/QalmClipboard/Store.swift "
            + "and NSPasteboardTypeStringRepresentation2024 for details. Lorem ipsum dolor sit amet, consectetur.\n"
        var text = ""
        while text.utf8.count < SecretDetector.scanLimit { text += paragraph }
        var result: SecretKind? = .jwt
        var classified = 0
        // A regression bar relative to a fixed pass over the same text, measured in the same run on
        // the same thread, so core speed and load cancel out.
        let ratio = Self.cpuRatio({ result = SecretDetector.classify(text); classified += 1 },
                                  against: { Self.calibrationWork(text) })
        print("SecretDetector 1 MB ratio: \(ratio)")
        #expect(result == nil)
        #expect(classified > 0)
        // Observed on an idle Mac (3 runs): 3.2 to 3.6x. The bound is about 2x that, so a 2x slowdown fails.
        #expect(ratio < 7.0, "classify of 1 MB cost \(ratio)x the calibration pass")

        // Adversarial shapes: one giant token, and dashes that keep the PEM search busy.
        let giant = String(repeating: "aB3", count: SecretDetector.scanLimit / 3)
        #expect(Self.cpuMilliseconds { _ = SecretDetector.classify(giant) } < 5_000)
        let dashes = String(repeating: "-----BEGIN X-----\n", count: SecretDetector.scanLimit / 18)
        #expect(Self.cpuMilliseconds { _ = SecretDetector.redact(dashes) } < 5_000)
        // Ten megabytes cost no more than the scan limit.
        let huge = String(repeating: text, count: 10)
        #expect(Self.cpuMilliseconds { _ = SecretDetector.classify(huge) } < 5_000)
    }

    @Test func typicalClipboardTextIsFast() {
        let snippet = "func greet(name: String) -> String {\n    \"Hello, \\(name)!\" // https://example.com/greeting\n}\n"
        let duration = Self.cpuMilliseconds {
            for _ in 0..<1_000 { _ = SecretDetector.classify(snippet) }
        }
        // 1,000 calls; well under a millisecond each even in a debug build.
        #expect(duration < 2_000, "1,000 small classifications took \(duration) ms of CPU")
    }
}

@Suite struct PasteboardPrivacyTests {
    @Test func sharedBlockedTypes() {
        for type in ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType",
                     "org.nspasteboard.AutoGeneratedType", "com.agilebits.onepassword"] {
            #expect(PasteboardPrivacy.blockedTypes.contains(type))
            #expect(PasteboardPrivacy.declaresBlockedType(["public.utf8-plain-text", type]))
        }
        #expect(!PasteboardPrivacy.declaresBlockedType(["public.utf8-plain-text", "public.rtf", "public.png"]))
        #expect(!PasteboardPrivacy.declaresBlockedType([String]()))
    }
}
