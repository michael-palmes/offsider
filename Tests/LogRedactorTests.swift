import Foundation
import OffsiderCore
import Testing

@Suite("Log redactor")
struct LogRedactorTests {
    @Test("sensitive values are masked and the text keeps its shape", arguments: [
        (#"{"password":"p\"w","user":"ada"}"#, #"{"password":"[redacted]","user":"ada"}"#),
        ("{ password: 'x' }", "{ password: '[redacted]' }"),
        ("POST /login password=abc&next=1", "POST /login password=[redacted]&next=1"),
        ("accessToken: abc.def-123", "accessToken: [redacted]"),
        ("refresh_token=r1 expires_in=3600", "refresh_token=[redacted] expires_in=3600"),
        ("x-api-key: k-123456", "x-api-key: [redacted]"),
        ("apiKey=k-123456", "apiKey=[redacted]"),
        ("Authorization: Basic dXNlcjpwYXNzd29yZA==", "Authorization: [redacted]"),
        ("cookie: sid=1; theme=dark, next", "cookie: [redacted], next"),
        ("sending Bearer abcdefgh12345 now", "sending Bearer [redacted] now"),
        ("jwt eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.sig_nature", "jwt [redacted jwt]"),
        ("signed in as e2e@example.com today", "signed in as [redacted email] today"),
        ("cc a.b@sub.example.co.uk, first+tag@example.com", "cc [redacted email], [redacted email]"),
        ("host user@localhost.local", "host [redacted email]"),
        ("mail a@163.com or b@1und1.de", "mail [redacted email] or [redacted email]"),
        (#"{"email":"e2e@example.com","pin": 1234}"#, #"{"email":"[redacted]","pin": "[redacted]"}"#),
        ("otp=123456 secret: s3cr3t", "otp=[redacted] secret: [redacted]"),
    ])
    func masked(input: String, expected: String) {
        let result = LogRedactor.redact(input)
        #expect(result.text == expected)
        #expect(result.count > 0)
    }

    @Test("ordinary values are left alone", arguments: [
        #"tokenType: "Bearer""#,
        "emailVerified: true",
        "ticketId: 5",
        "react-native@0.81.0 loaded",
        "expo-dev-client@6.0.0-canary.rc",
        "pkg@1.2.3-beta.rc",
        "installed expo-dev-client@6.0.0-canary.rc and @expo/cli@0.24.1-beta.rc2",
        "react-native-reanimated@4.1.0-nightly-20261001.abc",
        "open https://x.com/a@b",
        "token: {expires: 3}",
        "password: null",
        "spinner: on, pinned: yes",
        "Basic auth",
        "nothing to see",
    ])
    func leftAlone(input: String) {
        let result = LogRedactor.redact(input)
        #expect(result.text == input)
        #expect(result.count == 0)
    }

    @Test("JSON with redacted values still parses")
    func jsonStillParses() throws {
        let text = LogRedactor.redact(#"{"pin": 1234, "password": "p\"w", "nested": {"token": 9}}"#).text
        let object = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        #expect(object["pin"] as? String == "[redacted]")
        #expect(object["password"] as? String == "[redacted]")
        #expect((object["nested"] as? [String: Any])?["token"] as? String == "[redacted]")
    }

    @Test("redacting twice changes nothing more and counts nothing more")
    func idempotent() {
        let once = LogRedactor.redact(#"Authorization: Bearer abcdefgh123 {"password":"x","email":"a@b.co"} eyJabcdefghij.eyJabcdefghij.x z@y.io"#)
        let twice = LogRedactor.redact(once.text)
        #expect(twice.text == once.text)
        #expect(twice.count == 0)
    }

    @Test("wallet, card, recovery and identity values are masked", arguments: [
        ("send to 0x52908400098527886E0F7030069857D2E4169EE7 now", "send to [redacted address] now"),
        ("key 0x4c0883a69102937d6231471b5dbb6204fe5129617082792ae468d01a3f362318", "key [redacted address]"),
        ("deposit bc1qar0srrr7xfkvy5l643lydnw9re59gtzzwf5mdq done", "deposit [redacted address] done"),
        ("wallet Gh9ZwEmdLJ8DscKNTkTqPbNwLNNBjuSzaG9Vp2KGtKJr ready", "wallet [redacted address] ready"),
        ("paid with 4111 1111 1111 1111 today", "paid with [redacted card] today"),
        ("card=4111-1111-1111-1111&ok=1", "card=[redacted card]&ok=1"),
        ("amex 378282246310005", "amex [redacted card]"),
        ("cardNumber: 5555 5555 5555 4444", "cardNumber: [redacted card]"),
        ("seed: abandon ability able about above absent absorb abstract absurd abuse access accident", "seed: [redacted phrase]"),
        (#"{"words":"abandon ability able about above absent absorb abstract absurd abuse access accident zoo wrong when"}"#, #"{"words":"[redacted phrase]"}"#),
        ("Your verification code is 482913.", "Your verification code is [redacted]."),
        ("OTP 004211 expires soon", "OTP [redacted] expires soon"),
        ("mnemonic=word privateKey=abc", "mnemonic=[redacted] privateKey=[redacted]"),
        (#"{"recoveryPhrase":"x","seedPhrase":"y","iban":"z","bsb":"062-000","tfn":"1","dob":"2000-01-01"}"#,
         #"{"recoveryPhrase":"[redacted]","seedPhrase":"[redacted]","iban":"[redacted]","bsb":"[redacted]","tfn":"[redacted]","dob":"[redacted]"}"#),
        ("withdrawalAddress=abc depositAddress=def accessCode=ghi routingNumber=jkl", "withdrawalAddress=[redacted] depositAddress=[redacted] accessCode=[redacted] routingNumber=[redacted]"),
        ("cvv: 123, ssn: 1, passport: X1, birthDate: 1990-01-01", "cvv: [redacted], ssn: [redacted], passport: [redacted], birthDate: [redacted]"),
    ])
    func maskedValues(input: String, expected: String) {
        let result = LogRedactor.redact(input)
        #expect(result.text == expected)
        #expect(result.count > 0)
        #expect(LogRedactor.redact(result.text).text == result.text)
        #expect(LogRedactor.redact(result.text).count == 0)
    }

    @Test("numbers, hashes, ids and sentences that only look like secrets are left alone", arguments: [
        "exit code 1",
        "process exited with code 134",
        "HTTP status code 404",
        "commit 3f786850e387550fdab836ed7e6dc881de23001b merged",
        "request aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee done",
        "uuid 3F2504E04F8911D39A0C0305E82C3301",
        "at 1790945238123 ms",
        "2026-10-14 10:22:33.123 started",
        "stamp 20261014102233",
        "card 4111 1111 1111 1112 failed Luhn",
        "the quick brown fox jumps over the lazy dog then runs away fast",
        "the quick brown fox jumps over the lazy dog then runs",
        "isPrivate: true",
        "postcode: 5000",
        "addressLine1: 1 Example Street",
        "address: 1 Example Street",
        "accountId: 42",
        "code: 7",
    ])
    func valuesLeftAlone(input: String) {
        let result = LogRedactor.redact(input)
        #expect(result.text == input)
        #expect(result.count == 0)
    }

    @Test("pairs name a secret only together")
    func pairs() {
        #expect(LogRedactor.isSensitive(key: "recoveryCode"))
        #expect(LogRedactor.isSensitive(key: "sms_code"))
        #expect(LogRedactor.isSensitive(key: "destination-address"))
        #expect(LogRedactor.isSensitive(key: "bankAccountName"))
        #expect(!LogRedactor.isSensitive(key: "code"))
        #expect(!LogRedactor.isSensitive(key: "recoveryMode"))
        #expect(!LogRedactor.isSensitive(key: "accountType"))
        #expect(!LogRedactor.isSensitive(key: "walletAddressId"))
    }

    @Test("keys split into camel, snake, kebab and dot segments")
    func segments() {
        #expect(LogRedactor.isSensitive(key: "user.accessToken"))
        #expect(LogRedactor.isSensitive(key: "X_API_KEY"))
        #expect(LogRedactor.isSensitive(key: "xAPIKey"))
        #expect(!LogRedactor.isSensitive(key: "tokenExpiresAt"))
        #expect(!LogRedactor.isSensitive(key: "apiVersion"))
    }
}

@Suite("Log redactor: structured values and screen text")
struct LogRedactorStructuredTests {
    static let words = ["abandon", "ability", "able", "about", "above", "absent", "absorb", "abstract", "absurd", "abuse", "access", "accident"]

    @Test("a sensitive key's array or object is masked whole, and JSON still parses", arguments: [
        (#"{"mnemonic":["abandon","ability"],"user":"ada"}"#, #"{"mnemonic":"[redacted]","user":"ada"}"#),
        (#"{"privateKey":{"d":"x","n":[1,2]},"ok":true}"#, #"{"privateKey":"[redacted]","ok":true}"#),
        (#"{"seed":["a \"]\" b",{"c":"}"}],"next":1}"#, #"{"seed":"[redacted]","next":1}"#),
    ])
    func structuredValues(input: String, expected: String) throws {
        let result = LogRedactor.redact(input)
        #expect(result.text == expected)
        #expect(result.count == 1)
        _ = try JSONSerialization.jsonObject(with: Data(result.text.utf8))
    }

    @Test("an unquoted key's object is masked to its closing brace, and an unclosed one to the end of the line")
    func unquotedAndUnclosed() {
        #expect(LogRedactor.redact("wallet privateKey: { d: 'x', n: [1, 2] } loaded").text == "wallet privateKey: [redacted] loaded")
        #expect(LogRedactor.redact("privateKey: { d: 'x'\nnext line").text == "privateKey: [redacted]\nnext line")
    }

    @Test("a console.log of a recovery phrase as a quoted list is masked without its key")
    func quotedList() {
        let list = Self.words.map { "'\($0)'" }.joined(separator: ", ")
        let result = LogRedactor.redact("LOG [ \(list) ]")
        #expect(result.text == "LOG [ '[redacted phrase]' ]")
        #expect(LogRedactor.redact(result.text).count == 0)
        let double = Self.words.map { "\"\($0)\"" }.joined(separator: ",")
        #expect(LogRedactor.redactValue("[\(double)]").text == #"["[redacted phrase]"]"#)
    }

    static func quoted(_ words: [String]) -> String {
        words.map { "\"\($0)\"" }.joined(separator: ",")
    }

    static let notPhrases: [String] = [
        quoted(Array(words.dropLast())),
        quoted(["Abandon"] + Array(words.dropFirst())),
        quoted(words + ["actor"]),
    ]

    @Test("a quoted list of the wrong length, or of other words, is left alone", arguments: notPhrases)
    func quotedListLeftAlone(input: String) {
        #expect(LogRedactor.redactValue("[\(input)]").count == 0)
    }

    @Test("redactValue masks codes, addresses, cards and phrases but never by key", arguments: [
        ("Your code is 482913", "Your code is [redacted]"),
        ("0x52908400098527886E0F7030069857D2E4169EE7", "[redacted address]"),
        ("4111 1111 1111 1111", "[redacted card]"),
        ("abandon ability able about above absent absorb abstract absurd abuse access accident", "[redacted phrase]"),
    ])
    func valuePatterns(input: String, expected: String) {
        #expect(LogRedactor.redactValue(input) == (expected, 1))
    }

    @Test("redactValue leaves keys, emails and ordinary text alone", arguments: [
        "password: hunter2", "ada@example.com", "Balance 1,234.56", "Order 123456 shipped", "Sign in",
    ])
    func valueLeftAlone(input: String) {
        #expect(LogRedactor.redactValue(input) == (input, 0))
    }
}

@Suite("Log redactor: tokens in URLs")
struct LogRedactorURLTokenTests {
    static let jwt = "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJwbGF5Z3JvdW5kIn0.ZmFrZS1zaWduYXR1cmU"

    @Test("a JWT is masked wherever it starts: after a plain, percent-encoded or JSON-escaped equals sign, mid-word or after Bearer", arguments: [
        ("GET https://sdk.example.com/feed?auth=\(jwt)&lang=en", "GET https://sdk.example.com/feed?auth=[redacted jwt]&lang=en"),
        ("next=https%3A%2F%2Fexample.com%2Fcb%3Fauth%3D\(jwt)%26lang%3Den", "next=https%3A%2F%2Fexample.com%2Fcb%3Fauth%3D[redacted jwt]%26lang%3Den"),
        (#"{"url":"https:\/\/example.com\/cb?auth\u003d"# + jwt + #"\u0026lang\u003den"}"#, #"{"url":"https:\/\/example.com\/cb?auth\u003d[redacted jwt]\u0026lang\u003den"}"#),
        ("header Authorization%3ABearer%20\(jwt) sent", "header Authorization%3ABearer%20[redacted jwt] sent"),
        ("cached x\(jwt) for later", "cached x[redacted jwt] for later"),
        ("jwe eyJhbGciOiJkaXIiLCJlbmMiOiJBMjU2R0NNIn0..ZmFrZS1pdi0xMjM0.ZmFrZS1jaXBoZXJ0ZXh0.ZmFrZS10YWctMTIzNA done", "jwe [redacted jwt] done"),
    ])
    func jwtAnywhere(input: String, expected: String) {
        let result = LogRedactor.redact(input)
        #expect(result.text == expected)
        #expect(result.count == 1)
        #expect(LogRedactor.redact(result.text) == (result.text, 0))
    }

    @Test("a secret URL parameter's value is masked in a query or fragment, plain, percent-encoded or JSON-escaped", arguments: [
        ("GET /maps?key=AIzaFakeKey000000000000&alt=json", "GET /maps?key=[redacted]&alt=json"),
        ("blob?sv=2026-01-01&sig=ZmFrZS1zaWc%2Bc2ln%3D&se=2026-12-01", "blob?sv=2026-01-01&sig=[redacted]&se=2026-12-01"),
        ("s3?X-Amz-Credential=FAKEKEY%2F20261126&X-Amz-Signature=0f1e2d3c4b5a&X-Amz-Expires=60", "s3?X-Amz-Credential=[redacted]&X-Amz-Signature=[redacted]&X-Amz-Expires=60"),
        ("callback?code=fake-auth-code-123&state=s1", "callback?code=[redacted]&state=s1"),
        ("cb#access_token=fake-access-123&token_type=bearer&expires_in=3600", "cb#access_token=[redacted]&token_type=bearer&expires_in=3600"),
        ("cb#id_token=fake-id-1&refresh_token=fake-refresh-2", "cb#id_token=[redacted]&refresh_token=[redacted]"),
        ("open%3Faccess_token%3Dfake-access-123%26next%3D1", "open%3Faccess_token%3D[redacted]%26next%3D1"),
        ("twice%253Fauth%253Dfake-auth-9%2526next%253D1", "twice%253Fauth%253D[redacted]%2526next%253D1"),
        (#"{"u":"x?a=1\u0026key\u003dfake-key-7\u0026b=2"}"#, #"{"u":"x?a=1\u0026key\u003d[redacted]\u0026b=2"}"#),
        (#"{"u":"x?sig=ab\/cd+ef&b=2"}"#, #"{"u":"x?sig=[redacted]&b=2"}"#),
        ("page;jsessionid=FAKE0SESSION1?x=1&session_id=fake-s-2", "page;jsessionid=[redacted]?x=1&session_id=[redacted]"),
        ("link?a=1&amp;auth=fake-auth-3", "link?a=1&amp;auth=[redacted]"),
    ])
    func secretParameters(input: String, expected: String) {
        let result = LogRedactor.redact(input)
        #expect(result.text == expected)
        #expect(result.count == expected.components(separatedBy: LogRedactor.marker).count - 1)
        #expect(LogRedactor.redact(result.text) == (result.text, 0))
    }

    @Test("ordinary URL parameters and fragments are left alone", arguments: [
        "GET /feed?lang=en&page=2#top",
        "authorize?response_type=code&client_id=playground&code_challenge=abc123",
        "search?q=key&sort=asc",
        "cb#token_type=bearer&expires_in=3600",
        "colour #fff; width=10",
        "?auth=true&key=null",
    ])
    func ordinaryParameters(input: String) {
        #expect(LogRedactor.redact(input) == (input, 0))
    }

    @Test("screen text masks a JWT and a secret URL parameter without a key naming them", arguments: [
        ("Reset link https://example.com/reset?token=fake-reset-55&lang=en", "Reset link https://example.com/reset?token=[redacted]&lang=en"),
        ("Session \(jwt)", "Session [redacted jwt]"),
    ])
    func screenText(input: String, expected: String) {
        #expect(LogRedactor.redactValue(input) == (expected, 1))
    }

    @Test("URL parameter names: secret ones by key or by URL use, never ids, types or challenges")
    func parameterNames() {
        for name in ["auth", "key", "sig", "Signature", "X-Amz-Credential", "sessionId", "session_id", "sid", "code", "access_token", "api_key", "hmac", "access_key", "Subscription-Key"] {
            #expect(LogRedactor.isSecretParameter(name), "\(name)")
        }
        for name in ["client_id", "token_type", "code_challenge", "country_code", "response_type", "keyword", "lang", "Key-Pair-Id", "sort_key", "cache_key"] {
            #expect(!LogRedactor.isSecretParameter(name), "\(name)")
        }
    }
}
