import XCTest

final class KeyboardUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func button(_ app: XCUIApplication, label: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label ==[c] %@", label)).firstMatch
    }

    private func tapKey(_ app: XCUIApplication, _ label: String) {
        let key = button(app, label: label)
        XCTAssertTrue(key.waitForExistence(timeout: 2), "Missing key: \(label)")
        key.tap()
        usleep(180_000)
    }

    private func typeWord(_ app: XCUIApplication, _ word: String) {
        for letter in word {
            tapKey(app, String(letter))
        }
    }

    private func typeText(_ app: XCUIApplication, _ text: String) {
        for ch in text {
            if ch == " " {
                tapKey(app, "space")
            } else {
                tapKey(app, String(ch))
            }
        }
    }

    private func value(_ field: XCUIElement) -> String {
        (field.value as? String) ?? ""
    }

    /// Simulator can be left on Apple's stock keyboard after manual switches; cycle to Epic.
    private func ensureEpicKeyboard(_ app: XCUIApplication) {
        if button(app, label: "q").waitForExistence(timeout: 1) { return }
        let next = app.buttons["Next keyboard"]
        for _ in 0..<4 {
            guard next.waitForExistence(timeout: 2) else { break }
            next.tap()
            if button(app, label: "q").waitForExistence(timeout: 1) { return }
        }
    }

    func testRetroactiveCorrection() throws {
        let app = XCUIApplication()
        app.launch()
        sleep(3)
        let field = app.textViews.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        sleep(2)
        ensureEpicKeyboard(app)

        // "the tht " initially commits a wrong valid word ("the"); two words later
        // ("is good") the right context should rewrite it to "that".
        typeWord(app, "the")
        tapKey(app, "space")
        sleep(1)
        typeWord(app, "tht")
        tapKey(app, "space")
        sleep(1)
        XCTAssertEqual(value(field), "The the ")
        typeWord(app, "is")
        tapKey(app, "space")
        sleep(1)
        typeWord(app, "good")
        tapKey(app, "space")
        sleep(2)
        XCTAssertEqual(value(field), "The that is good ",
                       "right context should retroactively rewrite the earlier wrong correction")
    }

    func testPunctuationAutocorrect() throws {
        let app = XCUIApplication()
        app.launch()
        sleep(3)
        let field = app.textViews.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        sleep(2)
        ensureEpicKeyboard(app)

        typeWord(app, "doesnt")
        tapKey(app, "123")
        sleep(1)
        let dot = button(app, label: ".")
        XCTAssertTrue(dot.waitForExistence(timeout: 2), "period key missing on symbols page")
        dot.tap()
        sleep(2)
        XCTAssertEqual(value(field).lowercased(), "doesn't.", "punctuation should commit the pending autocorrection")
    }

    func testExpandedKeyHitTargets() throws {
        let app = XCUIApplication()
        app.launch()
        sleep(3)
        let field = app.textViews.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        sleep(2)
        ensureEpicKeyboard(app)

        let q = button(app, label: "q")
        let a = button(app, label: "a")
        XCTAssertTrue(q.waitForExistence(timeout: 2), "q key missing")
        XCTAssertTrue(a.waitForExistence(timeout: 2), "a key missing")

        let origin = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
        let qFrame = q.frame
        let aFrame = a.frame

        // 1. Tap in the horizontal gap just right of q's visible border.
        origin.withOffset(CGVector(dx: qFrame.maxX + 1.0, dy: qFrame.midY)).tap()
        sleep(1)
        XCTAssertEqual(value(field).lowercased(), "q", "gap tap right of q should activate q")
        tapKey(app, "⌫")
        sleep(1)
        XCTAssertEqual(value(field), "")

        // 2. Tap in the visual left margin of the inset home row (a starts ~25pt from the edge).
        origin.withOffset(CGVector(dx: max(2.0, aFrame.minX - 12.0), dy: aFrame.midY)).tap()
        sleep(1)
        XCTAssertEqual(value(field), "a", "margin tap left of a should activate a")
        tapKey(app, "⌫")
        sleep(1)
        XCTAssertEqual(value(field), "")

        // 3. Tap in the vertical gap just below a top-row key.
        origin.withOffset(CGVector(dx: qFrame.midX, dy: qFrame.maxY + 1.5)).tap()
        sleep(1)
        XCTAssertEqual(value(field), "q", "vertical gap tap below q should activate q")
    }

    func testSwipeBasic() throws {
        let app = XCUIApplication()
        app.launch()
        sleep(3)
        let field = app.textViews.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        sleep(2)
        ensureEpicKeyboard(app)

        let qKey = button(app, label: "q")
        let aKey = button(app, label: "a")
        let sKey = button(app, label: "s")
        XCTAssertTrue(qKey.waitForExistence(timeout: 2), "q key missing")
        XCTAssertTrue(aKey.waitForExistence(timeout: 2), "a key missing")
        XCTAssertTrue(sKey.waitForExistence(timeout: 2), "s key missing")
        print("Q-FRAME:", qKey.frame)
        print("A-FRAME:", aKey.frame)
        print("S-FRAME:", sKey.frame)
        // Apple layout: all letter keys share the same width; the home row is inset from row 1.
        XCTAssertEqual(qKey.frame.minX, 5.5, accuracy: 3.0, "top row should sit near the keyboard edge")
        XCTAssertEqual(qKey.frame.width, 34.6, accuracy: 2.5, "top row key width should match Apple metrics")
        XCTAssertGreaterThan(aKey.frame.minX, qKey.frame.minX + 15, "home row should be inset")
        XCTAssertEqual(aKey.frame.minX, 25.5, accuracy: 3.0, "a key should match Apple home-row inset")
        XCTAssertEqual(aKey.frame.width, sKey.frame.width, accuracy: 1.0, "home-row keys should be equal width")

        func swipe(_ fromLetter: String, _ toLetter: String) {
            let from = button(app, label: fromLetter).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            let to = button(app, label: toLetter).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            from.press(forDuration: 0.05, thenDragTo: to)
            sleep(2)
        }

        swipe("h", "e")
        print("AFTER-SWIPE-1:", value(field).debugDescription)
        XCTAssertEqual(value(field), "He ", "straight h->e swipe should decode to 'he'")

        let alt = button(app, label: "Here")
        XCTAssertTrue(alt.waitForExistence(timeout: 2), "alternate swipe candidate 'Here' should appear in the bar")
        alt.tap()
        sleep(1)
        XCTAssertEqual(value(field), "Here ", "tapping an alternate swipe candidate should replace the word")

        swipe("h", "e")
        print("AFTER-SWIPE-2:", value(field).debugDescription)
        XCTAssertEqual(value(field), "Here he ")

        swipe("t", "o")
        print("AFTER-SWIPE-3:", value(field).debugDescription)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "swipe-result"
        shot.lifetime = .keepAlways
        add(shot)
        XCTAssertEqual(value(field), "Here he to ")
    }

    func testLayoutCapsLockLookbackAutocorrect() throws {
        let app = XCUIApplication()
        app.launch()
        sleep(3)

        let field = app.textViews.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        sleep(2)
        ensureEpicKeyboard(app)

        // Layout: big spacebar, no globe/mic/gear keys.
        let space = button(app, label: "space")
        XCTAssertTrue(space.waitForExistence(timeout: 2), "space key missing")
        print("SPACE-FRAME:", space.frame)
        XCTAssertGreaterThan(space.frame.width, 220, "spacebar should be wide")
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label ==[c] %@", "globe")).count, 0)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label ==[c] %@", "mic.fill")).count, 0)

        // Double-tap shift -> caps lock; letters stay uppercase until toggled off.
        let shift = button(app, label: "⇧")
        XCTAssertTrue(shift.waitForExistence(timeout: 2), "shift key missing")
        shift.doubleTap()
        sleep(1)
        tapKey(app, "a")
        tapKey(app, "b")
        sleep(1)
        XCTAssertEqual(value(field), "AB", "caps lock should keep letters uppercase")

        let capsShift = button(app, label: "⇪")
        XCTAssertTrue(capsShift.waitForExistence(timeout: 2), "caps shift key missing")
        capsShift.tap()
        sleep(1)
        tapKey(app, "space")

        // Contraction: doesnt -> doesn't (not "does").
        typeWord(app, "doesnt")
        tapKey(app, "space")
        sleep(1)
        print("AFTER-DOESNT:", value(field).debugDescription)
        XCTAssertEqual(value(field), "AB doesn't ")

        // Context/near-key autocorrect across a whole phrase.
        typeWord(app, "hello")
        tapKey(app, "space")
        sleep(1)
        typeWord(app, "hw")
        sleep(1)
        XCTAssertTrue(button(app, label: "how").waitForExistence(timeout: 3),
                      "near-key/context correction 'how' should be offered for 'hw' after 'hello'")
        tapKey(app, "space")
        sleep(1)
        typeWord(app, "ate")
        tapKey(app, "space")
        sleep(1)
        typeWord(app, "you")
        tapKey(app, "space")
        sleep(1)

        let midShot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        midShot.name = "predictions-after-you"
        midShot.lifetime = .keepAlways
        add(midShot)
        XCTAssertTrue(button(app, label: "doing").waitForExistence(timeout: 3),
                      "LM prediction 'doing' should be offered after 'are you'")

        typeWord(app, "dig")
        tapKey(app, "space")
        sleep(1)
        typeWord(app, "today")
        tapKey(app, "space")
        sleep(1)
        let afterPhrase = value(field)
        print("AFTER-PHRASE:", afterPhrase.debugDescription)
        XCTAssertEqual(afterPhrase, "AB doesn't hello how are you doing today ")

        // Lookback typo: "tsing" after "testing" -> testing.
        typeWord(app, "testing")
        tapKey(app, "space")
        sleep(1)
        typeWord(app, "tsing")
        sleep(2)
        XCTAssertTrue(button(app, label: "testing").waitForExistence(timeout: 3),
                      "lookback correction 'testing' should win for 'tsing'")
        tapKey(app, "space")
        sleep(1)
        let afterTsing = value(field)
        print("AFTER-TSING:", afterTsing.debugDescription)
        XCTAssertEqual(afterTsing, "AB doesn't hello how are you doing today testing testing ")

        // Multi-sentence lookback: the repeated word is beyond the old 6-word tail.
        for word in ["one", "two", "six", "ten", "cat", "dog", "sun"] {
            typeWord(app, word)
            tapKey(app, "space")
        }
        sleep(1)
        typeWord(app, "tsing")
        sleep(2)
        XCTAssertTrue(button(app, label: "testing").waitForExistence(timeout: 3),
                      "multi-sentence lookback correction 'testing' should win for 'tsing'")
        tapKey(app, "space")
        sleep(1)
        XCTAssertEqual(value(field),
                       "AB doesn't hello how are you doing today testing testing one two six ten cat dog sun testing ")

        // Unknown word: typed word itself is offered; tapping it saves it.
        typeWord(app, "blarg")
        sleep(2)
        let keep = button(app, label: "blarg")
        XCTAssertTrue(keep.waitForExistence(timeout: 3), "typed word 'blarg' should appear as a suggestion")
        keep.tap()
        sleep(1)
        XCTAssertEqual(value(field),
                       "AB doesn't hello how are you doing today testing testing one two six ten cat dog sun testing blarg ")

        typeWord(app, "blarg")
        tapKey(app, "space")
        sleep(1)
        let second = value(field)
        print("AFTER-SECOND:", second.debugDescription)
        XCTAssertEqual(second,
                       "AB doesn't hello how are you doing today testing testing one two six ten cat dog sun testing blarg blarg ")
    }

    func testSpacebarTopEdgeGap() throws {
        let app = XCUIApplication()
        app.launch()
        sleep(3)
        let field = app.textViews.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        sleep(2)
        ensureEpicKeyboard(app)

        let b = button(app, label: "b")
        let space = button(app, label: "space")
        XCTAssertTrue(b.waitForExistence(timeout: 2), "b key missing")
        XCTAssertTrue(space.waitForExistence(timeout: 2), "space key missing")

        // A thumb landing in the gap just below B belongs to the spacebar, not B.
        let origin = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
        origin.withOffset(CGVector(dx: b.frame.midX, dy: b.frame.midY)).tap()
        sleep(1)
        XCTAssertEqual(value(field), "B", "visible b key should key b")
        tapKey(app, "⌫")
        sleep(1)
        origin.withOffset(CGVector(dx: b.frame.midX, dy: b.frame.maxY + 3.0)).tap()
        sleep(1)
        XCTAssertEqual(value(field), " ", "gap below b should insert a space, not b")
        tapKey(app, "⌫")
        sleep(1)

        // Bottom edge of the ZXCV row must stay on the letter, not get stolen by space.
        let v = button(app, label: "v")
        XCTAssertTrue(v.waitForExistence(timeout: 2), "v key missing")
        origin.withOffset(CGVector(dx: v.frame.midX, dy: v.frame.maxY - 2.0)).tap()
        sleep(1)
        XCTAssertEqual(value(field), "V", "bottom of v key should insert V, not space")
    }

    func testSpecialCharactersPage() throws {
        let app = XCUIApplication()
        app.launch()
        sleep(3)
        let field = app.textViews.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        sleep(2)
        ensureEpicKeyboard(app)

        tapKey(app, "123")
        sleep(1)
        let more = button(app, label: "#+=")
        XCTAssertTrue(more.waitForExistence(timeout: 2), "#+= symbols switch missing")
        more.tap()
        sleep(1)
        let percent = button(app, label: "%")
        XCTAssertTrue(percent.waitForExistence(timeout: 2), "percent key missing on symbols page")
        percent.tap()
        sleep(1)
        XCTAssertEqual(value(field), "%", "tapping % should insert percent")
    }

    func testWereContractionRetro() throws {
        let app = XCUIApplication()
        app.launch()
        sleep(3)
        let field = app.textViews.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        sleep(2)
        ensureEpicKeyboard(app)

        typeWord(app, "were")
        tapKey(app, "space")
        typeWord(app, "going")
        tapKey(app, "space")
        sleep(2)
        XCTAssertEqual(value(field), "We're going ",
                       "sentence-start Were going should become We're going")
    }

    func testPinyinCandidateSelection() throws {
        let app = XCUIApplication()
        app.launch()
        sleep(3)
        let field = app.textViews.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        sleep(2)
        ensureEpicKeyboard(app)

        let target = app.buttons["languageZH"]
        XCTAssertTrue(target.waitForExistence(timeout: 2), "Mandarin switch missing")
        target.tap()
        sleep(1)
        typeWord(app, "nihao")
        sleep(2)
        let candidate = button(app, label: "你好")
        XCTAssertTrue(candidate.waitForExistence(timeout: 3), "nihao should offer 你好")
        candidate.tap()
        sleep(1)
        XCTAssertEqual(value(field), "你好", "tapping the candidate should replace typed pinyin")
    }

    func testURLFieldMode() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-urlKeyboardTest"]
        app.launch()
        sleep(3)
        let field = app.textViews.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        sleep(2)
        ensureEpicKeyboard(app)

        typeWord(app, "example")
        sleep(1)
        XCTAssertEqual(value(field), "example", "URL field should not auto-capitalize first word")
        tapKey(app, "123")
        sleep(1)
        tapKey(app, ".")
        sleep(1)
        tapKey(app, "ABC")
        sleep(1)
        typeWord(app, "com")
        sleep(2)
        XCTAssertEqual(value(field), "example.com", "dot in .com must not capitalize the suffix")

        let v = button(app, label: "v")
        XCTAssertTrue(v.waitForExistence(timeout: 2), "v key missing")
        let origin = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
        origin.withOffset(CGVector(dx: v.frame.midX, dy: v.frame.maxY - 2.0)).tap()
        sleep(1)
        XCTAssertEqual(value(field), "example.comv", "v bottom edge should insert v in URL field, not space")
    }

    func testNativeDictationLanguageSwitch() throws {
        let app = XCUIApplication()
        app.launch()
        sleep(3)
        let field = app.textViews.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        sleep(2)
        ensureEpicKeyboard(app)

        let english = app.buttons["languageEN"]
        let mandarin = app.buttons["languageZH"]
        let cantonese = app.buttons["languageYUE"]
        XCTAssertTrue(english.waitForExistence(timeout: 2), "English switch missing")
        XCTAssertTrue(mandarin.waitForExistence(timeout: 2), "Mandarin switch missing")
        XCTAssertTrue(cantonese.waitForExistence(timeout: 2), "Cantonese switch missing")

        english.tap()
        sleep(1)
        XCTAssertTrue(english.isSelected, "English switch should be selected")
        XCTAssertEqual(english.value as? String, "en-US")

        mandarin.tap()
        sleep(1)
        XCTAssertTrue(mandarin.isSelected, "Mandarin switch should be selected")
        XCTAssertEqual(mandarin.value as? String, "zh-CN")

        cantonese.tap()
        sleep(1)
        XCTAssertTrue(cantonese.isSelected, "Cantonese switch should be selected")
        XCTAssertEqual(cantonese.value as? String, "zh-HK")
    }
}
