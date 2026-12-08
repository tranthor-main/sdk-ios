import XCTest
#if SWIFT_PACKAGE
@testable import ExampleModelSupport
#else
@testable import TranthorExample
#endif

@MainActor
final class ExampleInAppModelTests: XCTestCase {
    override func setUp() { super.setUp(); executionTimeAllowance = 15 }

    func testStartsOnTheLocalAPIWithTheExampleKey() {
        let settings = ExampleInAppSettings(environment: [:], savedHost: nil, savedUserId: nil, fallbackKey: "from-main")
        XCTAssertEqual(settings.host, "http://localhost:3001")
        XCTAssertEqual(settings.writeKey, "from-main")
        XCTAssertEqual(settings.userId, "")
        XCTAssertEqual(settings.token, "")
    }

    func testLaunchValuesWinOverSavedOnes() {
        let settings = ExampleInAppSettings(
            environment: ["TRANTHOR_INAPP_HOST": "http://10.0.0.2:3001", "TRANTHOR_INAPP_WRITE_KEY": "Basic launch",
                          "TRANTHOR_INAPP_USER_ID": "sam", "TRANTHOR_INAPP_TOKEN": "a.b.c"],
            savedHost: "http://old:3001", savedUserId: "old", fallbackKey: "from-main")
        XCTAssertEqual(settings.host, "http://10.0.0.2:3001")
        XCTAssertEqual(settings.writeKey, "Basic launch")
        XCTAssertEqual(settings.userId, "sam")
        XCTAssertEqual(settings.token, "a.b.c")
    }

    func testSaysHowARefreshWent() {
        XCTAssertEqual(ExampleInAppModel.describe(.failed(status: 404, code: "in_app_disabled")),
                       "In-app messaging is off for this workspace.")
        XCTAssertEqual(ExampleInAppModel.describe(.failed(status: 401, code: "invalid_write_key")),
                       "Failed: HTTP 401 invalid_write_key")
        XCTAssertEqual(ExampleInAppModel.describe(.failed(status: nil, code: nil)), "Failed: no connection")
        XCTAssertEqual(ExampleInAppModel.describe(.skipped(.identityTokenMissing)),
                       "Skipped: this user ID needs an identity token.")
        XCTAssertEqual(ExampleInAppModel.describe(.unchanged), "Connected: feed unchanged")
    }

    /// Nothing listens on the host, so anything but "needs a token" means the feed was asked for with one.
    func testResettingTheIdentitySignsInWithTheToken() async {
        let defaults = UserDefaults.standard
        let saved = (host: defaults.string(forKey: "inapp.host"), userId: defaults.string(forKey: "inapp.userId"))
        defer { defaults.set(saved.host, forKey: "inapp.host"); defaults.set(saved.userId, forKey: "inapp.userId") }
        // A new user each run: the SDK keeps a user's token between runs.
        let model = ExampleInAppModel(environment: [
            "TRANTHOR_INAPP_HOST": "http://127.0.0.1:1", "TRANTHOR_INAPP_WRITE_KEY": "Basic fixture",
            "TRANTHOR_INAPP_USER_ID": "sam-\(UUID().uuidString)"])
        await model.connect()
        XCTAssertEqual(model.status, "Skipped: this user ID needs an identity token.")
        model.settings.token = "a.b.c"
        await model.resetIdentity()
        await model.refresh()
        XCTAssertTrue(["Failed: no connection", "Skipped: backingOff"].contains(model.status), model.status)
        await model.disconnect()
    }

    func testSaysWhatIsMissing() {
        var settings = ExampleInAppSettings(environment: [:], savedHost: nil, savedUserId: nil, fallbackKey: "")
        XCTAssertEqual(settings.problem, "Enter the write key.")
        settings.writeKey = "Basic k"
        XCTAssertNil(settings.problem)
        XCTAssertNil(settings.warning)
        settings.host = "localhost:3001"
        XCTAssertEqual(settings.problem, "The host is a URL, for example http://localhost:3001.")
        settings.host = "http://localhost:3001"
        settings.userId = "sam"
        XCTAssertEqual(settings.warning, "A user ID needs an identity token: without one nothing is fetched.")
        settings.token = "a.b.c"
        XCTAssertNil(settings.warning)
    }
}
