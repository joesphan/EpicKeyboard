import UIKit
import AVFoundation
import AudioToolbox
import CoreFoundation

final class KeyButton: UIButton {
    weak var hitReferenceView: UIView?
    var expandedHitRect: CGRect = .null

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        isMultipleTouchEnabled = true
    }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.55 : 1.0 }
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if super.point(inside: point, with: event) { return true }
        guard let ref = hitReferenceView, !expandedHitRect.isNull else { return false }
        return expandedHitRect.contains(ref.convert(point, from: self))
    }
}

/// Stack view that lets hit-testing reach a key whose expanded tap cell extends into the
/// inter-row gap or the keyboard's outer padding.
final class HitStackView: UIStackView {
    weak var hitReferenceView: UIView?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
    }

    required init(coder: NSCoder) {
        super.init(coder: coder)
        isMultipleTouchEnabled = true
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if super.point(inside: point, with: event) { return true }
        guard let ref = hitReferenceView else { return false }
        let refPoint = ref.convert(point, from: self)
        return containsExpandedKey(at: refPoint)
    }

    fileprivate func containsExpandedKey(at refPoint: CGPoint) -> Bool {
        for sub in subviews {
            if let key = sub as? KeyButton, !key.expandedHitRect.isNull, key.expandedHitRect.contains(refPoint) {
                return true
            }
            if let stack = sub as? HitStackView, stack.containsExpandedKey(at: refPoint) {
                return true
            }
        }
        return false
    }
}

/// Recognizes a swipe once the finger reaches a different key. While it is merely possible,
/// touches keep flowing to the buttons so fast taps are never stolen.
final class SwipeRecognizer: UIGestureRecognizer {
    var startAllowed: ((CGPoint) -> Bool)?
    var shouldStart: ((CGPoint, CGPoint) -> Bool)?

    private(set) var startLocation: CGPoint = .zero
    private(set) var currentLocation: CGPoint = .zero
    private var tracking = false

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        let activeTouches = event.allTouches?.count ?? touches.count
        guard touches.count == 1, activeTouches == 1, let touch = touches.first, let view = view else {
            tracking = false
            state = .failed
            return
        }
        let point = touch.location(in: view)
        guard startAllowed?(point) ?? true else {
            state = .failed
            return
        }
        startLocation = point
        currentLocation = point
        tracking = true
        state = .possible
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        guard tracking, let touch = touches.first, let view = view else { return }
        if (event.allTouches?.count ?? 1) != 1 {
            tracking = false
            state = .failed
            return
        }
        currentLocation = touch.location(in: view)
        switch state {
        case .possible:
            if shouldStart?(startLocation, currentLocation) == true {
                state = .began
            }
        case .began, .changed:
            state = .changed
        default:
            break
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        guard tracking else { return }
        if let touch = touches.first, let view = view {
            currentLocation = touch.location(in: view)
        }
        tracking = false
        state = (state == .possible) ? .failed : .ended
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        tracking = false
        state = (state == .possible) ? .failed : .cancelled
    }

    override func reset() {
        super.reset()
        tracking = false
    }
}

final class KeyboardViewController: UIInputViewController {

    private enum Page { case letters, symbols, symbols2 }
    private enum KeyStyle { case letter, special }

    // MARK: - Palette

    private static let keyboardBackground = UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 0.10, green: 0.10, blue: 0.11, alpha: 1)
            : UIColor(red: 0.81, green: 0.83, blue: 0.85, alpha: 1)
    }
    private static let keyBackground = UIColor { trait in
        trait.userInterfaceStyle == .dark ? UIColor(white: 0.31, alpha: 1) : .white
    }
    private static let specialKeyBackground = UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(white: 0.20, alpha: 1)
            : UIColor(red: 0.67, green: 0.70, blue: 0.73, alpha: 1)
    }
    private static let barBackground = UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 0.13, green: 0.13, blue: 0.14, alpha: 1)
            : UIColor(red: 0.94, green: 0.94, blue: 0.95, alpha: 1)
    }

    // MARK: - Views

    private let suggestionBar = UIView()
    private let suggestionStack = UIStackView()
    private var suggestionButtons: [UIButton] = []
    private let keysStack = HitStackView()

    private var letterButtons: [(button: UIButton, letter: String)] = []
    private var keyButtons: [KeyButton] = []
    private var shiftButton: KeyButton?
    private var deleteButton: KeyButton?
    private var returnButton: KeyButton?
    private var spaceButton: KeyButton?

    // MARK: - State

    private enum Suggestion {
        case append(String)
        case complete(String)
        case swipeReplace(word: String, previous: String)
        case pinyin(String)

        var display: String {
            switch self {
            case .append(let raw): return raw.trimmingCharacters(in: .whitespaces)
            case .complete(let word): return word
            case .swipeReplace(let word, _): return word
            case .pinyin(let word): return word
            }
        }
    }

    private var page: Page = .letters
    private var shiftOn = true
    private var capsLockOn = false
    private var lastShiftTapTime: TimeInterval = 0
    private var suggestions: [Suggestion] = []
    private let feedback = UIImpactFeedbackGenerator(style: .light)
    private let swipeRecognizer = SwipeRecognizer(target: nil, action: nil)
    private var swipePath: [String] = []
    private var swipeActive = false
    private var swipeTrailPoints: [CGPoint] = []
    private let trailLayer = CAShapeLayer()
    private let trailDotLayer = CAShapeLayer()
    private var highlightedButtons: [UIButton] = []
    private var localTask: Task<Void, Never>?
    private var autocorrectCache: [String: String] = [:]
    private var knownGoodWords: Set<String> = []
    private var lastAutocorrection: (original: String, corrected: String, time: Date)?
    private var protectedWords: Set<String> = []
    private var autocorrectWordInFlight: String?
    private var refreshWork: DispatchWorkItem?
    private var contextSyncWork: DispatchWorkItem?
    private var suggestionsTask: Task<Void, Never>?
    private var postSpaceTask: Task<Void, Never>?
    private var retroTask: Task<Void, Never>?
    private var pendingAppliedCorrection: (original: String, corrected: String)?

    private struct PendingRecheck {
        var original: String
        var committed: String
        var wordsAfter: Int
        var separator: String
        var allowRetro: Bool
    }
    private var pendingRechecks: [PendingRecheck] = []

    private var predictionToken = 0
    private var cachedContext = ""
    private var lastKeystrokeTime: TimeInterval = 0
    private var pinyinMode = false
    private var languageButtons: [UIButton] = []
    private let synthesizer = AVSpeechSynthesizer()
    private var renderedShiftOn: Bool?
    private var renderedCapsLockOn: Bool?
    private var deleteTimer: Timer?

    // MARK: - Lifecycle

    override init(nibName nibNameOrNil: String?, bundle nibBundleOrNil: Bundle?) {
        super.init(nibName: nibNameOrNil, bundle: nibBundleOrNil)
        pinyinMode = KeyboardSettings.pinyinMode
        applyNativeDictationLanguage()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        pinyinMode = KeyboardSettings.pinyinMode
        applyNativeDictationLanguage()
    }

    deinit {
        CFNotificationCenterRemoveObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(),
            nil,
            nil
        )
    }

    override func viewDidLoad() {
        pinyinMode = KeyboardSettings.pinyinMode
        applyNativeDictationLanguage()
        super.viewDidLoad()
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(),
            epicKeyboardLanguageChangedCallback,
            KeyboardSettings.languageChangedDarwinNotification as CFString,
            nil,
            .deliverImmediately
        )
        setupUI()
        buildKeyboard()
        refreshSuggestionsBar()
        refreshModeButtons()
        updateShiftForContext()
        if pinyinMode { applyShiftState(on: false) }
        // Warm the language model off the main thread so the first keystroke never waits on it.
        DispatchQueue.global(qos: .userInitiated).async {
            _ = LanguageModel.shared
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        pinyinMode = KeyboardSettings.pinyinMode
        applyNativeDictationLanguage()
        super.viewWillAppear(animated)
        protectedWords = KeyboardSettings.protectedWords
        refreshModeButtons()
        refreshContextFromProxy()
        updateReturnKey()
        updateShiftForContext()
        if pinyinMode { applyShiftState(on: false) }
        feedback.prepare()
        updateSuggestions()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        applyNativeDictationLanguage()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        cleanup()
    }

    fileprivate func reloadLanguageFromSettings() {
        pinyinMode = KeyboardSettings.pinyinMode
        applyNativeDictationLanguage()
        refreshModeButtons()
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        // Never touch textDocumentProxy here: its IPC runs on the main thread on every keystroke.
        scheduleContextSync()
        scheduleSuggestionRefresh()
    }

    override func selectionDidChange(_ textInput: UITextInput?) {
        super.selectionDidChange(textInput)
        scheduleContextSync()
        scheduleSuggestionRefresh()
    }

    private func cleanup() {
        refreshWork?.cancel()
        refreshWork = nil
        contextSyncWork?.cancel()
        contextSyncWork = nil
        suggestionsTask?.cancel()
        suggestionsTask = nil
        postSpaceTask?.cancel()
        postSpaceTask = nil
        retroTask?.cancel()
        retroTask = nil
        pendingRechecks.removeAll()
        pendingAppliedCorrection = nil
        deleteTimer?.invalidate()
        deleteTimer = nil
        localTask?.cancel()
        localTask = nil
        cachedContext = ""
        renderedShiftOn = nil
        renderedCapsLockOn = nil
        suggestions = []
        swipeActive = false
        swipePath = []
        endTrail()
        lastAutocorrection = nil
        capsLockOn = false
        lastShiftTapTime = 0
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        synthesizer.stopSpeaking(at: .immediate)
    }

    private func applyNativeDictationLanguage() {
        // UIInputViewController.primaryLanguage supersedes Info.plist and must be applied before
        // the keyboard is shown so iOS picks the matching native dictation recognizer.
        // hasDictationKey must remain false so iOS keeps its bottom-right microphone button.
        let language = KeyboardSettings.nativeDictationLanguage(forPinyinMode: pinyinMode)
        primaryLanguage = language
        hasDictationKey = false
    }

    // MARK: - View setup

    private func setupUI() {
        view.backgroundColor = Self.keyboardBackground
        view.isMultipleTouchEnabled = true

        let height = view.heightAnchor.constraint(equalToConstant: 268)
        height.priority = .defaultHigh
        height.isActive = true

        suggestionBar.translatesAutoresizingMaskIntoConstraints = false
        suggestionBar.backgroundColor = Self.barBackground
        view.addSubview(suggestionBar)

        let languageStack = UIStackView()
        languageStack.translatesAutoresizingMaskIntoConstraints = false
        languageStack.axis = .horizontal
        languageStack.spacing = 1
        languageStack.distribution = .fillEqually
        suggestionBar.addSubview(languageStack)
        let languageSpecs: [(title: String, id: String, action: Selector)] = [
            ("EN", "languageEN", #selector(englishModeTapped)),
            ("中", "languageZH", #selector(mandarinModeTapped)),
            ("粵", "languageYUE", #selector(cantoneseModeTapped))
        ]
        for spec in languageSpecs {
            let button = UIButton(type: .system)
            button.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
            button.setTitleColor(.label, for: .normal)
            button.setTitle(spec.title, for: .normal)
            button.accessibilityIdentifier = spec.id
            button.layer.cornerRadius = 6
            button.addTarget(self, action: spec.action, for: .touchUpInside)
            languageStack.addArrangedSubview(button)
            languageButtons.append(button)
        }

        suggestionStack.translatesAutoresizingMaskIntoConstraints = false
        suggestionStack.axis = .horizontal
        suggestionStack.distribution = .fillEqually
        suggestionStack.alignment = .fill
        suggestionStack.spacing = 0
        suggestionBar.addSubview(suggestionStack)

        for _ in 0..<3 {
            let button = UIButton(type: .system)
            button.titleLabel?.font = .systemFont(ofSize: 15, weight: .regular)
            button.titleLabel?.lineBreakMode = .byTruncatingTail
            button.titleLabel?.adjustsFontSizeToFitWidth = true
            button.titleLabel?.minimumScaleFactor = 0.75
            button.setTitleColor(.label, for: .normal)
            button.isHidden = true
            button.addTarget(self, action: #selector(suggestionTapped(_:)), for: .touchUpInside)
            let hold = UILongPressGestureRecognizer(target: self, action: #selector(suggestionLongPressed(_:)))
            hold.minimumPressDuration = 0.45
            button.addGestureRecognizer(hold)
            suggestionStack.addArrangedSubview(button)
            suggestionButtons.append(button)
        }

        keysStack.translatesAutoresizingMaskIntoConstraints = false
        keysStack.axis = .vertical
        keysStack.distribution = .fillEqually
        keysStack.spacing = 8
        keysStack.hitReferenceView = view
        view.addSubview(keysStack)

        swipeRecognizer.cancelsTouchesInView = true
        swipeRecognizer.delaysTouchesBegan = false
        swipeRecognizer.startAllowed = { [weak self] point in
            guard let self else { return false }
            // Swipe only starts a fresh word. If the user has already typed part of a word,
            // rolling taps must never be able to hijack and replace it with a swipe guess.
            return self.page == .letters && KeyboardSettings.swipeEnabled
                && !self.pinyinMode
                && self.currentWord().isEmpty
                && self.letterButtonIncludingExpanded(at: point) != nil
        }
        swipeRecognizer.shouldStart = { [weak self] start, current in
            guard let self else { return false }
            guard self.page == .letters, KeyboardSettings.swipeEnabled, !self.pinyinMode else { return false }
            guard self.currentWord().isEmpty else { return false }
            guard let startKey = self.letterButtonIncludingExpanded(at: start) else { return false }
            let dx = current.x - start.x
            let dy = current.y - start.y
            // Deliberate swipe travel (~55pt) so rolling taps never become swipes.
            guard dx * dx + dy * dy >= 3025 else { return false }
            guard let currentKey = self.letterButton(at: current) else { return false }
            return currentKey.letter != startKey.letter
        }
        swipeRecognizer.addTarget(self, action: #selector(handleSwipe(_:)))
        view.addGestureRecognizer(swipeRecognizer)

        configureTrailLayers()

        NSLayoutConstraint.activate([
            suggestionBar.topAnchor.constraint(equalTo: view.topAnchor),
            suggestionBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            suggestionBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            suggestionBar.heightAnchor.constraint(equalToConstant: 44),

            languageStack.leadingAnchor.constraint(equalTo: suggestionBar.leadingAnchor, constant: 4),
            languageStack.centerYAnchor.constraint(equalTo: suggestionBar.centerYAnchor),
            languageStack.widthAnchor.constraint(equalToConstant: 96),
            languageStack.heightAnchor.constraint(equalToConstant: 36),
            suggestionStack.topAnchor.constraint(equalTo: suggestionBar.topAnchor),
            suggestionStack.leadingAnchor.constraint(equalTo: languageStack.trailingAnchor, constant: 2),
            suggestionStack.trailingAnchor.constraint(equalTo: suggestionBar.trailingAnchor, constant: -4),
            suggestionStack.bottomAnchor.constraint(equalTo: suggestionBar.bottomAnchor),

            keysStack.topAnchor.constraint(equalTo: suggestionBar.bottomAnchor, constant: 6),
            keysStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 5.5),
            keysStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -5.5),
            keysStack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -6)
        ])
    }

    // MARK: - Keyboard construction

    private func buildKeyboard() {
        keysStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        letterButtons.removeAll()
        keyButtons.removeAll()
        shiftButton = nil
        deleteButton = nil
        returnButton = nil
        spaceButton = nil

        renderedShiftOn = nil
        renderedCapsLockOn = nil
        switch page {
        case .letters:
            keysStack.addArrangedSubview(makeEqualRow("qwertyuiop".map { makeLetterKey(String($0)) }))
            keysStack.addArrangedSubview(makeEqualRow("asdfghjkl".map { makeLetterKey(String($0)) }, margins: 20))
            keysStack.addArrangedSubview(makeLettersRow3())
            keysStack.addArrangedSubview(makeBottomRow(leading: makeNumberToggleKey()))
        case .symbols:
            keysStack.addArrangedSubview(makeEqualRow("1234567890".map { makeSymbolKey(String($0)) }))
            keysStack.addArrangedSubview(makeEqualRow(["-", "/", ":", ";", "(", ")", "$", "&", "@", "\""].map { makeSymbolKey($0) }, margins: 4))
            keysStack.addArrangedSubview(makeSymbolsRow3(leadingTitle: "#+=",
                                                         leadingAction: #selector(symbolsPageToggleTapped)))
            keysStack.addArrangedSubview(makeBottomRow(leading: makeLettersToggleKey()))
        case .symbols2:
            keysStack.addArrangedSubview(makeEqualRow(["[", "]", "{", "}", "#", "%", "^", "*", "+", "="].map { makeSymbolKey($0) }))
            keysStack.addArrangedSubview(makeEqualRow(["_", "\\", "|", "~", "<", ">", "€", "£", "¥", "•"].map { makeSymbolKey($0) }, margins: 4))
            keysStack.addArrangedSubview(makeSymbolsRow3(leadingTitle: "123",
                                                         leadingAction: #selector(symbolsPageToggleTapped)))
            keysStack.addArrangedSubview(makeBottomRow(leading: makeLettersToggleKey()))
        }

        updateShiftTitles()
        updateReturnKey()
        if page == .letters { applyShiftState(on: shiftOn) }
    }

    private func makeKey(_ title: String, style: KeyStyle, fontSize: CGFloat = 23) -> KeyButton {
        let button = KeyButton(type: .custom)
        button.isMultipleTouchEnabled = true
        button.setTitle(title, for: .normal)
        button.setTitleColor(.label, for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: fontSize, weight: .regular)
        button.backgroundColor = style == .letter ? Self.keyBackground : Self.specialKeyBackground
        button.layer.cornerRadius = 6
        button.layer.shadowColor = UIColor.black.cgColor
        button.layer.shadowOpacity = 0.22
        button.layer.shadowOffset = CGSize(width: 0, height: 1)
        button.layer.shadowRadius = 0
        button.translatesAutoresizingMaskIntoConstraints = false
        button.hitReferenceView = view
        keyButtons.append(button)
        return button
    }

    private func makeLetterKey(_ letter: String) -> KeyButton {
        let button = makeKey(letter, style: .letter)
        button.addTarget(self, action: #selector(letterTapped(_:)), for: .touchUpInside)
        letterButtons.append((button, letter))
        return button
    }

    private func makeSymbolKey(_ symbol: String) -> KeyButton {
        let button = makeKey(symbol, style: .letter, fontSize: 21)
        button.addTarget(self, action: #selector(symbolTapped(_:)), for: .touchUpInside)
        return button
    }

    private func makeEqualRow(_ keys: [KeyButton], margins: CGFloat = 0) -> UIStackView {
        let row = HitStackView(arrangedSubviews: keys)
        row.hitReferenceView = view
        row.axis = .horizontal
        row.spacing = 5
        row.distribution = .fillEqually
        row.alignment = .fill
        if margins > 0 {
            row.isLayoutMarginsRelativeArrangement = true
            row.layoutMargins = UIEdgeInsets(top: 0, left: margins, bottom: 0, right: margins)
        }
        return row
    }

    private func makeLettersRow3() -> UIStackView {
        let shift = makeKey("⇧", style: .special, fontSize: 20)
        shift.addTarget(self, action: #selector(shiftTapped), for: .touchUpInside)
        shift.widthAnchor.constraint(equalToConstant: 42).isActive = true
        shiftButton = shift

        let delete = makeKey("⌫", style: .special, fontSize: 20)
        delete.addTarget(self, action: #selector(deleteDown), for: .touchDown)
        delete.addTarget(self, action: #selector(deleteUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        delete.widthAnchor.constraint(equalToConstant: 42).isActive = true
        deleteButton = delete

        let letters = HitStackView(arrangedSubviews: "zxcvbnm".map { makeLetterKey(String($0)) })
        letters.hitReferenceView = view
        letters.axis = .horizontal
        letters.spacing = 5
        letters.distribution = .fillEqually

        let row = HitStackView(arrangedSubviews: [shift, letters, delete])
        row.hitReferenceView = view
        row.axis = .horizontal
        row.spacing = 15
        row.alignment = .fill
        row.isLayoutMarginsRelativeArrangement = true
        row.layoutMargins = UIEdgeInsets(top: 0, left: 2.5, bottom: 0, right: 2.5)
        return row
    }

    private func makeSymbolsRow3(leadingTitle: String, leadingAction: Selector) -> UIStackView {
        let leading = makeKey(leadingTitle, style: .special, fontSize: 16)
        leading.addTarget(self, action: leadingAction, for: .touchUpInside)
        leading.widthAnchor.constraint(equalToConstant: 52).isActive = true

        let symbols = HitStackView(arrangedSubviews: [".", ",", "?", "!", "'"].map { makeSymbolKey($0) })
        symbols.hitReferenceView = view
        symbols.axis = .horizontal
        symbols.spacing = 5
        symbols.distribution = .fillEqually

        let delete = makeKey("⌫", style: .special, fontSize: 20)
        delete.addTarget(self, action: #selector(deleteDown), for: .touchDown)
        delete.addTarget(self, action: #selector(deleteUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        delete.widthAnchor.constraint(equalToConstant: 44).isActive = true
        deleteButton = delete

        let row = HitStackView(arrangedSubviews: [leading, symbols, delete])
        row.hitReferenceView = view
        row.axis = .horizontal
        row.spacing = 5
        row.alignment = .fill
        return row
    }

    private func makeNumberToggleKey() -> KeyButton {
        let button = makeKey("123", style: .special, fontSize: 16)
        button.addTarget(self, action: #selector(numberToggleTapped), for: .touchUpInside)
        button.widthAnchor.constraint(equalToConstant: 52).isActive = true
        return button
    }

    private func makeLettersToggleKey() -> KeyButton {
        let button = makeKey("ABC", style: .special, fontSize: 16)
        button.addTarget(self, action: #selector(numberToggleTapped), for: .touchUpInside)
        button.widthAnchor.constraint(equalToConstant: 52).isActive = true
        return button
    }

    private func makeBottomRow(leading: KeyButton) -> UIStackView {
        let space = makeKey("space", style: .letter, fontSize: 16)
        space.addTarget(self, action: #selector(spaceTapped), for: .touchUpInside)
        space.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spaceButton = space

        let ret = makeKey("return", style: .special, fontSize: 16)
        ret.addTarget(self, action: #selector(returnTapped), for: .touchUpInside)
        ret.widthAnchor.constraint(equalToConstant: 84).isActive = true
        returnButton = ret

        let row = HitStackView(arrangedSubviews: [leading, space, ret])
        row.hitReferenceView = view
        row.axis = .horizontal
        row.spacing = 5
        row.alignment = .fill
        return row
    }

    // MARK: - Key actions

    @objc private func letterTapped(_ sender: UIButton) {
        guard let base = sender.currentTitle else { return }
        playHaptic()
        let now = Date().timeIntervalSinceReferenceDate
        if now - lastKeystrokeTime > 0.35 {
            // After a chat app sends and clears its field, its proxy context can be shorter
            // than our cache before the debounced sync runs. Resync at burst starts so the
            // first word of the next message never inherits the previous message.
            if syncContextFromProxyNow(updateUI: false) {
                updateShiftForContext()
            }
        }
        lastKeystrokeTime = now
        lastAutocorrection = nil
        let letter = base.lowercased()
        if pinyinMode {
            textDocumentProxy.insertText(letter)
            appendContext(letter)
            scheduleSuggestionRefresh()
            return
        }
        if shiftOn, !isURLLikeField(), hasBareDomainDot() {
            // "example." followed immediately by a letter is a domain/suffix, not a new sentence.
            setShift(false)
        }
        let text = shiftOn ? letter.uppercased() : letter
        textDocumentProxy.insertText(text)
        appendContext(text)
        if shiftOn && !capsLockOn { setShift(false) }
        scheduleSuggestionRefresh()
    }

    @objc private func symbolTapped(_ sender: UIButton) {
        guard let symbol = sender.currentTitle else { return }
        playHaptic()
        if pinyinMode {
            lastAutocorrection = nil
            textDocumentProxy.insertText(symbol)
            appendContext(symbol)
            scheduleSuggestionRefresh()
            return
        }
        let isPunctuation = ".,!?;:".contains(symbol)
        if isPunctuation {
            syncContextFromProxyNow(updateUI: false)
            let urlMode = isURLLikeField()
            let rawWord = currentWord()
            pendingAppliedCorrection = nil
            let corrected = applyAutocorrectIfNeeded()
            let applied = pendingAppliedCorrection
            let pending = corrected ? nil : postCorrectionParams(for: rawWord)
            textDocumentProxy.insertText(symbol)
            appendContext(symbol)
            if let applied {
                noteWordCommitted(original: applied.original, committed: applied.corrected, separator: symbol)
            } else if !rawWord.isEmpty {
                lastAutocorrection = nil
                noteWordCommitted(original: rawWord, committed: rawWord, separator: symbol)
                if let pending {
                    schedulePostCommitCorrection(word: pending.word, lower: pending.lower,
                                                 contextWords: pending.contextWords,
                                                 cacheKey: pending.cacheKey, suffix: symbol)
                }
            }
            if ".!?".contains(symbol), !capsLockOn {
                setShift(urlMode ? false : autocapitalizationEnabled())
            }
            scheduleSuggestionRefresh()
        } else {
            lastAutocorrection = nil
            textDocumentProxy.insertText(symbol)
            appendContext(symbol)
            scheduleSuggestionRefresh()
        }
    }

    @objc private func spaceTapped() {
        playHaptic()
        syncContextFromProxyNow(updateUI: false)
        if pinyinMode {
            let partial = trailingPinyin()
            if !partial.isEmpty, let first = PinyinEngine.shared.candidates(for: partial, limit: 1).first {
                replacePinyin(partial, with: first)
                return
            }
            textDocumentProxy.insertText(" ")
            appendContext(" ")
            scheduleSuggestionRefresh()
            return
        }
        let rawWord = currentWord()
        pendingAppliedCorrection = nil
        let corrected = applyAutocorrectIfNeeded()
        let applied = pendingAppliedCorrection
        let pending = corrected ? nil : postCorrectionParams(for: rawWord)
        textDocumentProxy.insertText(" ")
        appendContext(" ")
        if let applied {
            noteWordCommitted(original: applied.original, committed: applied.corrected, separator: " ")
        } else if !rawWord.isEmpty {
            lastAutocorrection = nil
            noteWordCommitted(original: rawWord, committed: rawWord, separator: " ")
            if let pending {
                schedulePostCommitCorrection(word: pending.word, lower: pending.lower,
                                             contextWords: pending.contextWords,
                                             cacheKey: pending.cacheKey, suffix: " ")
            }
        } else {
            lastAutocorrection = nil
        }
        updateShiftForSpace()
        scheduleSuggestionRefresh()
    }

    private func addPendingRecheck(original: String, committed: String, separator: String) {
        let isWereCandidate = original.lowercased() == "were" && committed.lowercased() == "were"
        guard !original.isEmpty, !committed.isEmpty,
              original.lowercased() != committed.lowercased() || isWereCandidate else { return }
        pendingRechecks.append(PendingRecheck(original: original, committed: committed,
                                              wordsAfter: 0, separator: separator, allowRetro: true))
        if pendingRechecks.count > 6 {
            pendingRechecks.removeFirst(pendingRechecks.count - 6)
        }
    }

    /// Call after a completed word + separator lands in the document. Older pending words gain
    /// this new word as right context; a newly corrected word is queued for possible recheck.
    private func noteWordCommitted(original: String, committed: String, separator: String) {
        guard !original.isEmpty || !committed.isEmpty else { return }
        for index in pendingRechecks.indices {
            pendingRechecks[index].wordsAfter += 1
        }
        pendingRechecks.removeAll { $0.wordsAfter > 4 }
        addPendingRecheck(original: original, committed: committed, separator: separator)
        scheduleRetroRecheck()
    }

    private func invalidateRetroHistory() {
        retroTask?.cancel()
        retroTask = nil
        pendingRechecks.removeAll()
    }

    private func wordTokens(in text: String) -> [(word: String, range: Range<String.Index>)] {
        var tokens: [(word: String, range: Range<String.Index>)] = []
        var start: String.Index?
        var index = text.startIndex
        while index < text.endIndex {
            let ch = text[index]
            if ch.isLetter || ch == "'" {
                if start == nil { start = index }
            } else if let wordStart = start {
                tokens.append((String(text[wordStart..<index]), wordStart..<index))
                start = nil
            }
            index = text.index(after: index)
        }
        if let wordStart = start {
            tokens.append((String(text[wordStart..<text.endIndex]), wordStart..<text.endIndex))
        }
        return tokens
    }

    /// Re-evaluates recently auto-corrected words once one or more following words exist.
    private func scheduleRetroRecheck() {
        retroTask?.cancel()
        retroTask = nil
        let candidates = pendingRechecks.enumerated().filter {
            guard $0.element.allowRetro, $0.element.wordsAfter <= 4 else { return false }
            let minWords = $0.element.committed.lowercased() == "were" ? 1 : 2
            return $0.element.wordsAfter >= minWords
        }
        guard !candidates.isEmpty else { return }
        let snapshot = cachedContext
        let tokens = wordTokens(in: snapshot)
        var works: [(index: Int, pending: PendingRecheck, left: [String], right: [String])] = []
        for (index, pending) in candidates {
            let targetIndex = tokens.count - 1 - pending.wordsAfter
            guard targetIndex >= 0, targetIndex < tokens.count,
                  tokens[targetIndex].word.lowercased() == pending.committed.lowercased() else { continue }
            let left = tokens[0..<targetIndex].map { $0.word }
            let right = tokens[(targetIndex + 1)...].map { $0.word }
            guard !right.isEmpty else { continue }
            works.append((index, pending, left, right))
        }
        guard !works.isEmpty else { return }
        let extras = Array(protectedWords)
        retroTask = Task.detached(priority: .utility) { [weak self] in
            var chosen: (index: Int, word: String)?
            for work in works {
                if Task.isCancelled { return }
                if let fixed = WordEngine.recheck(original: work.pending.original,
                                                  committed: work.pending.committed,
                                                  leftContext: work.left,
                                                  rightContext: work.right,
                                                  extraWords: extras) {
                    chosen = (work.index, fixed)
                    break
                }
            }
            guard let chosen else { return }
            await MainActor.run {
                guard let self, !Task.isCancelled else { return }
                guard self.cachedContext == snapshot else { return }
                self.applyRetroCorrection(index: chosen.index, newWord: chosen.word, snapshot: snapshot)
            }
        }
    }

    private func applyRetroCorrection(index: Int, newWord: String, snapshot: String) {
        guard index >= 0, index < pendingRechecks.count else { return }
        let pending = pendingRechecks[index]
        let tokens = wordTokens(in: snapshot)
        let targetIndex = tokens.count - 1 - pending.wordsAfter
        guard targetIndex >= 0, targetIndex < tokens.count,
              tokens[targetIndex].word.lowercased() == pending.committed.lowercased() else {
            pendingRechecks.remove(at: index)
            return
        }
        let token = tokens[targetIndex]
        let oldWord = token.word
        let suffix = String(snapshot[token.range.upperBound...])
        guard newWord.lowercased() != oldWord.lowercased() else {
            pendingRechecks.remove(at: index)
            return
        }
        let expectedTail = oldWord + suffix
        guard let live = textDocumentProxy.documentContextBeforeInput, live.hasSuffix(expectedTail) else {
            pendingRechecks.remove(at: index)
            return
        }
        let deleteCount = oldWord.count + suffix.count
        for _ in 0..<deleteCount { textDocumentProxy.deleteBackward() }
        textDocumentProxy.insertText(newWord + suffix)
        deleteLastContext(deleteCount)
        appendContext(newWord)
        appendContext(suffix)
        retroTask?.cancel()
        retroTask = nil
        // Keep the retroactive swap overridable by erasing back to the word.
        let wordsAfter = max(0, tokens.count - 1 - targetIndex)
        pendingRechecks = [PendingRecheck(original: oldWord, committed: newWord,
                                          wordsAfter: wordsAfter, separator: " ",
                                          allowRetro: false)]
        lastAutocorrection = nil
        scheduleSuggestionRefresh()
    }

    private func completedWordCount() -> Int {
        let tokens = wordTokens(in: cachedContext)
        guard let last = cachedContext.last else { return 0 }
        return tokens.count - ((last.isLetter || last == "'") ? 1 : 0)
    }

    private func reconcilePendingCounts(beforeCompleted: Int) {
        let removed = max(0, beforeCompleted - completedWordCount())
        guard removed > 0 else { return }
        for index in pendingRechecks.indices {
            pendingRechecks[index].wordsAfter = max(0, pendingRechecks[index].wordsAfter - removed)
        }
    }

    /// Erasing back to an auto-corrected word restores what the user originally typed and
    /// remembers it as protected, so a correction made several words ago can be overridden.
    private func restoreAutocorrectedWordIfNeeded(wordDelete: Bool) -> Bool {
        if !wordDelete, cachedContext.last?.isWhitespace == true { return false }
        let tokens = wordTokens(in: cachedContext)
        guard let token = tokens.last else { return false }
        let trailing = cachedContext[token.range.upperBound...]
        guard trailing.allSatisfy({ $0.isWhitespace }) else { return false }
        let trailingText = String(trailing)
        let lower = token.word.lowercased()
        var matchIndex: Int?
        for index in pendingRechecks.indices.reversed() {
            let pending = pendingRechecks[index]
            guard pending.wordsAfter == 0 else { continue }
            let committed = pending.committed.lowercased()
            let matches = wordDelete
                ? lower == committed
                : (lower == committed || (lower.count >= 3 && committed.hasPrefix(lower)))
            if matches {
                matchIndex = index
                break
            }
        }
        guard let index = matchIndex else { return false }
        let pending = pendingRechecks[index]
        let deleteCount = token.word.count + trailingText.count
        for _ in 0..<deleteCount { textDocumentProxy.deleteBackward() }
        let restored = pending.original
        textDocumentProxy.insertText(restored + trailingText)
        deleteLastContext(deleteCount)
        appendContext(restored)
        appendContext(trailingText)
        protectWord(restored)
        pendingRechecks.remove(at: index)
        lastAutocorrection = nil
        retroTask?.cancel()
        retroTask = nil
        return true
    }

    private func postCorrectionParams(for rawWord: String)
        -> (word: String, lower: String, contextWords: [String], cacheKey: String)? {
        guard KeyboardSettings.autocorrectEnabled, !isURLLikeField(), rawWord.count >= 2 else { return nil }
        let lower = rawWord.lowercased()
        guard !protectedWords.contains(lower) else { return nil }
        let contextWords = documentWords(excludingCurrent: true)
        let cacheKey = autocorrectCacheKey(lower: lower, contextWords: contextWords)
        guard !knownGoodWords.contains(cacheKey) else { return nil }
        return (rawWord, lower, contextWords, cacheKey)
    }

    /// Keeps the space/punctuation key instant while still correcting fast typists whose
    /// background scan did not finish before commit. Skipped if anything else was typed after.
    private func schedulePostCommitCorrection(word: String, lower: String,
                                              contextWords: [String], cacheKey: String,
                                              suffix: String) {
        postSpaceTask?.cancel()
        let extras = Array(protectedWords)
        let expectedEnd = word + suffix
        let deleteCount = word.count + suffix.count
        postSpaceTask = Task.detached(priority: .userInitiated) { [weak self] in
            let fix = WordEngine.autocorrect(word, contextWords: contextWords, extraWords: extras)
            await MainActor.run {
                guard let self, !Task.isCancelled else { return }
                guard let fix, fix.lowercased() != lower else {
                    self.knownGoodWords.insert(cacheKey)
                    return
                }
                guard self.cachedContext.hasSuffix(expectedEnd),
                      !KeyboardSettings.isSuggestionSuppressed(fix) else { return }
                self.autocorrectCache[cacheKey] = fix
                for _ in 0..<deleteCount { self.textDocumentProxy.deleteBackward() }
                self.textDocumentProxy.insertText(fix + suffix)
                self.deleteLastContext(deleteCount)
                self.appendContext(fix)
                self.appendContext(suffix)
                self.lastAutocorrection = (word, fix, Date())
                self.addPendingRecheck(original: word, committed: fix, separator: suffix)
                self.scheduleRetroRecheck()
                self.scheduleSuggestionRefresh()
            }
        }
    }

    /// Applies a correction computed off the main thread. A cache miss never blocks the space key.
    @discardableResult
    private func applyAutocorrectIfNeeded() -> Bool {
        guard KeyboardSettings.autocorrectEnabled, !isURLLikeField() else { return false }
        let word = currentWord()
        guard word.count >= 2 else { return false }
        let lower = word.lowercased()
        guard !protectedWords.contains(lower) else { return false }
        let contextWords = documentWords(excludingCurrent: true)
        let cacheKey = autocorrectCacheKey(lower: lower, contextWords: contextWords)
        guard let fix = autocorrectCache[cacheKey], fix.lowercased() != lower,
              !KeyboardSettings.isSuggestionSuppressed(fix) else { return false }
        for _ in 0..<word.count { textDocumentProxy.deleteBackward() }
        textDocumentProxy.insertText(fix)
        deleteLastContext(word.count)
        appendContext(fix)
        lastAutocorrection = (word, fix, Date())
        pendingAppliedCorrection = (word, fix)
        return true
    }

    private func protectWord(_ word: String) {
        KeyboardSettings.protectWord(word)
        protectedWords.insert(word.lowercased())
    }

    /// Backspace right after an autocorrection restores the typed spelling and protects it from future corrections.
    private func undoAutocorrectionIfNeeded() -> Bool {
        guard let last = lastAutocorrection, Date().timeIntervalSince(last.time) < 10 else {
            lastAutocorrection = nil
            return false
        }
        // The document ends with the corrected word plus the space/newline we inserted after it.
        for _ in 0..<(last.corrected.count + 1) { textDocumentProxy.deleteBackward() }
        textDocumentProxy.insertText(last.original)
        deleteLastContext(last.corrected.count + 1)
        appendContext(last.original)
        protectWord(last.original)
        lastAutocorrection = nil
        invalidateRetroHistory()
        clearSuggestions()
        scheduleSuggestionRefresh()
        return true
    }

    @objc private func returnTapped() {
        playHaptic()
        syncContextFromProxyNow(updateUI: false)
        if pinyinMode {
            textDocumentProxy.insertText("\n")
            appendContext("\n")
            scheduleSuggestionRefresh()
            return
        }
        let rawWord = currentWord()
        pendingAppliedCorrection = nil
        let corrected = applyAutocorrectIfNeeded()
        let applied = pendingAppliedCorrection
        let pending = corrected ? nil : postCorrectionParams(for: rawWord)
        textDocumentProxy.insertText("\n")
        appendContext("\n")
        if let applied {
            noteWordCommitted(original: applied.original, committed: applied.corrected, separator: "\n")
        } else if !rawWord.isEmpty {
            lastAutocorrection = nil
            noteWordCommitted(original: rawWord, committed: rawWord, separator: "\n")
            if let pending {
                schedulePostCommitCorrection(word: pending.word, lower: pending.lower,
                                             contextWords: pending.contextWords,
                                             cacheKey: pending.cacheKey, suffix: "\n")
            }
        } else {
            lastAutocorrection = nil
        }
        if !capsLockOn { setShift(autocapitalizationEnabled()) }
        scheduleSuggestionRefresh()
    }

    @objc private func shiftTapped() {
        playHaptic()
        let now = Date().timeIntervalSinceReferenceDate
        if now - lastShiftTapTime < 0.35 {
            // Double tap toggles caps lock.
            lastShiftTapTime = 0
            capsLockOn.toggle()
            applyShiftState(on: capsLockOn)
        } else if capsLockOn {
            lastShiftTapTime = 0
            capsLockOn = false
            applyShiftState(on: false)
        } else {
            lastShiftTapTime = now
            applyShiftState(on: !shiftOn)
        }
    }

    @objc private func numberToggleTapped() {
        playHaptic()
        page = page == .letters ? .symbols : .letters
        buildKeyboard()
    }

    @objc private func symbolsPageToggleTapped() {
        playHaptic()
        page = page == .symbols ? .symbols2 : .symbols
        buildKeyboard()
    }

    @objc private func deleteDown() {
        playHaptic()
        if undoAutocorrectionIfNeeded() { return }
        if restoreAutocorrectedWordIfNeeded(wordDelete: false) {
            scheduleSuggestionRefresh()
            return
        }
        let beforeCompleted = completedWordCount()
        textDocumentProxy.deleteBackward()
        deleteLastContext(1)
        reconcilePendingCounts(beforeCompleted: beforeCompleted)
        deleteTimer?.invalidate()
        let timer = Timer(timeInterval: 0.45, repeats: false) { [weak self] _ in
            self?.startWordDeleteRepeat()
        }
        RunLoop.main.add(timer, forMode: .common)
        deleteTimer = timer
    }

    /// Holding delete removes whole words (like Ctrl+Backspace), repeating while held.
    private func startWordDeleteRepeat() {
        deleteTimer?.invalidate()
        if deleteWordBackward() {
            scheduleSuggestionRefresh()
            return
        }
        let timer = Timer(timeInterval: 0.35, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.deleteWordBackward() {
                self.deleteTimer?.invalidate()
                self.deleteTimer = nil
                self.scheduleSuggestionRefresh()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        deleteTimer = timer
    }

    @discardableResult
    private func deleteWordBackward() -> Bool {
        if restoreAutocorrectedWordIfNeeded(wordDelete: true) {
            lastAutocorrection = nil
            return true
        }
        let beforeCompleted = completedWordCount()
        let context = currentContext()
        var count = 0
        var seenWord = false
        for ch in context.reversed() {
            if ch.isWhitespace {
                if seenWord { break }
                count += 1
            } else {
                seenWord = true
                count += 1
            }
            if count >= 200 { break }
        }
        let total = max(1, count)
        for _ in 0..<total { textDocumentProxy.deleteBackward() }
        deleteLastContext(total)
        reconcilePendingCounts(beforeCompleted: beforeCompleted)
        lastAutocorrection = nil
        playHaptic()
        return false
    }

    @objc private func deleteUp() {
        deleteTimer?.invalidate()
        deleteTimer = nil
        scheduleSuggestionRefresh()
    }

    private func trimContext(_ text: String) -> String {
        text.count > 1600 ? String(text.suffix(1400)) : text
    }

    private func appendContext(_ text: String) {
        cachedContext = trimContext(cachedContext + text)
    }

    private func deleteLastContext(_ count: Int) {
        guard count > 0, !cachedContext.isEmpty else { return }
        var remaining = min(count, cachedContext.count)
        while remaining > 0 {
            cachedContext.removeLast()
            remaining -= 1
        }
    }

    /// One IPC read at keyboard presentation; typing updates the cache locally.
    private func refreshContextFromProxy() {
        if let before = textDocumentProxy.documentContextBeforeInput {
            cachedContext = trimContext(before)
        }
    }

    /// Synchronously replaces the cache if the host field changed underneath us (for
    /// example, the previous chat message was sent and the input cleared).
    @discardableResult
    private func syncContextFromProxyNow(updateUI: Bool) -> Bool {
        guard let before = textDocumentProxy.documentContextBeforeInput else { return false }
        let fresh = trimContext(before)
        guard fresh != cachedContext else { return false }
        cachedContext = fresh
        pendingRechecks.removeAll()
        pendingAppliedCorrection = nil
        lastAutocorrection = nil
        postSpaceTask?.cancel()
        postSpaceTask = nil
        retroTask?.cancel()
        retroTask = nil
        if updateUI {
            updateShiftForContext()
            updateSuggestions()
        }
        return true
    }

    /// Resyncs after an app-side edit or pause without putting IPC on the keystroke path.
    private func scheduleContextSync() {
        contextSyncWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.contextSyncWork = nil
            if self.syncContextFromProxyNow(updateUI: false) {
                self.updateShiftForContext()
                self.updateSuggestions()
            }
        }
        contextSyncWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func setShift(_ on: Bool) {
        if !on { capsLockOn = false }
        applyShiftState(on: on)
    }

    private func applyShiftState(on: Bool) {
        if renderedShiftOn == on && renderedCapsLockOn == capsLockOn { return }
        shiftOn = on
        renderedShiftOn = on
        renderedCapsLockOn = capsLockOn
        updateShiftTitles()
        if let shift = shiftButton {
            shift.setTitle(capsLockOn ? "⇪" : "⇧", for: .normal)
            shift.backgroundColor = on ? .systemBlue : Self.specialKeyBackground
            shift.setTitleColor(on ? .white : .label, for: .normal)
        }
    }

    private func updateShiftTitles() {
        for (button, letter) in letterButtons {
            button.setTitle(shiftOn ? letter.uppercased() : letter, for: .normal)
        }
    }

    private func isURLLikeField() -> Bool {
        switch textDocumentProxy.keyboardType {
        case .URL, .emailAddress, .webSearch, .twitter:
            return true
        default:
            break
        }
        let lower = cachedContext.lowercased()
        let trimmed = lower.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") || trimmed.hasPrefix("www.") {
            return true
        }
        guard let rawToken = lower.split(whereSeparator: {
            $0.isWhitespace || ",;()".contains($0)
        }).last else { return false }
        let token = String(rawToken)
        if token.contains("@") { return true }
        if token.hasPrefix("http:") || token.hasPrefix("https:") || token.hasPrefix("www.") { return true }
        if let dot = token.lastIndex(of: "."), dot != token.startIndex {
            let after = token[token.index(after: dot)...]
            if !after.isEmpty,
               after.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "/" || $0 == ":" }) {
                return true
            }
        }
        return false
    }

    private func hasBareDomainDot() -> Bool {
        guard cachedContext.last == "." else { return false }
        let before = cachedContext.dropLast()
        guard let last = before.last, last.isLetter || last.isNumber || last == "-" else { return false }
        let token = before.split(whereSeparator: {
            $0.isWhitespace || ",;()".contains($0)
        }).last ?? ""
        return !token.isEmpty
            && token.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
            && token.contains(where: { $0.isLetter })
    }

    private func autocapitalizationEnabled() -> Bool {
        if isURLLikeField() { return false }
        return textDocumentProxy.autocapitalizationType != .none
    }

    private func updateShiftForContext() {
        if isURLLikeField() { setShift(false); return }
        if capsLockOn { return }
        let trimmed = currentContext().trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            setShift(autocapitalizationEnabled())
        } else if let last = trimmed.last, ".!?".contains(last) {
            setShift(autocapitalizationEnabled())
        } else {
            setShift(false)
        }
    }

    private func updateShiftForSpace() {
        if isURLLikeField() { setShift(false); return }
        if capsLockOn { return }
        let trimmed = currentContext().trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            setShift(autocapitalizationEnabled())
        } else if let last = trimmed.last, ".!?".contains(last) {
            setShift(autocapitalizationEnabled())
        } else {
            setShift(false)
        }
    }

    private func updateReturnKey() {
        let title: String
        switch textDocumentProxy.returnKeyType {
        case .go: title = "go"
        case .join: title = "join"
        case .next: title = "next"
        case .route: title = "route"
        case .search: title = "search"
        case .send: title = "send"
        case .done: title = "done"
        case .emergencyCall: title = "call"
        case .continue: title = "continue"
        default: title = "return"
        }
        returnButton?.setTitle(title, for: .normal)
    }

    // MARK: - Suggestions

    private func currentContext() -> String {
        cachedContext
    }

    /// Words already in the document before the word being typed, oldest first (max 40).
    private func documentWords(excludingCurrent: Bool = true) -> [String] {
        var text = currentContext()
        if text.count > 1500 { text = String(text.suffix(1500)) }
        if excludingCurrent {
            var end = text.endIndex
            while end > text.startIndex {
                let previous = text.index(before: end)
                let ch = text[previous]
                if ch.isLetter || ch == "'" { end = previous } else { break }
            }
            text = String(text[..<end])
        }
        var words: [String] = []
        var current = ""
        for ch in text {
            if ch.isLetter || ch == "'" {
                current.append(ch)
            } else if !current.isEmpty {
                words.append(current.lowercased())
                current = ""
            }
        }
        if !current.isEmpty { words.append(current.lowercased()) }
        if words.count > 160 { words = Array(words.suffix(160)) }
        return words
    }

    /// Local next-word suggestions from the document itself: words that followed the previous
    /// word earlier in the text, then recently used distinct words.
    private func lookbackNextWords(_ words: [String]) -> [String] {
        guard words.count >= 2, let previous = words.last else { return [] }
        var result: [String] = []
        var seen: Set<String> = []
        var index = words.count - 2
        while index >= 1 {
            if words[index - 1] == previous {
                let next = words[index]
                if next != previous, seen.insert(next).inserted {
                    result.append(next)
                    if result.count >= 3 { return result }
                }
            }
            index -= 1
        }
        for word in words.dropLast().reversed() where seen.insert(word).inserted {
            result.append(word)
            if result.count >= 3 { break }
        }
        return result
    }

    private func playHaptic() {
        guard KeyboardSettings.hapticsEnabled else { return }
        feedback.impactOccurred()
    }

    // MARK: - Pinyin and dictation

    private func refreshModeButtons() {
        let cantonese = KeyboardSettings.selectedChineseVariant == "yue"
        let activeIndex = !pinyinMode ? 0 : (cantonese ? 2 : 1)
        let labels = ["English input", "Mandarin input", "Cantonese input"]
        let locales = ["en-US", "zh-CN", "zh-HK"]
        for (index, button) in languageButtons.enumerated() {
            let active = index == activeIndex
            button.isSelected = active
            button.accessibilityLabel = labels[index]
            button.accessibilityValue = locales[index]
            button.backgroundColor = active ? UIColor.systemBlue.withAlphaComponent(0.18) : .clear
            if active {
                button.accessibilityTraits.insert(.selected)
            } else {
                button.accessibilityTraits.remove(.selected)
            }
        }
    }

    @objc private func englishModeTapped() {
        selectLanguage(pinyinMode: false, chineseVariant: nil)
    }

    @objc private func mandarinModeTapped() {
        selectLanguage(pinyinMode: true, chineseVariant: "auto")
    }

    @objc private func cantoneseModeTapped() {
        selectLanguage(pinyinMode: true, chineseVariant: "yue")
    }

    private func selectLanguage(pinyinMode newMode: Bool, chineseVariant: String?) {
        playHaptic()
        pinyinMode = newMode
        KeyboardSettings.setPinyinMode(newMode)
        if let chineseVariant {
            KeyboardSettings.setSelectedChineseVariant(chineseVariant)
        }
        if pinyinMode {
            setShift(false)
        } else {
            updateShiftForContext()
        }
        // Keep native iOS dictation on the same language as the selected keyboard mode.
        applyNativeDictationLanguage()
        refreshModeButtons()
        clearSuggestions()
        scheduleSuggestionRefresh()
    }

    private func trailingPinyin() -> String {
        var chars: [Character] = []
        for ch in cachedContext.reversed() {
            if ch.unicodeScalars.allSatisfy({ $0.value < 128 }) && ch.isLetter {
                chars.append(ch)
            } else {
                break
            }
        }
        return String(chars.reversed())
    }

    private func replacePinyin(_ partial: String, with candidate: String) {
        for _ in 0..<partial.count { textDocumentProxy.deleteBackward() }
        deleteLastContext(partial.count)
        textDocumentProxy.insertText(candidate)
        appendContext(candidate)
        lastAutocorrection = nil
        readBack(candidate)
        scheduleSuggestionRefresh()
    }

    private func readBack(_ text: String) {
        guard KeyboardSettings.readbackEnabled else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let utterance = AVSpeechUtterance(string: trimmed)
        utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        utterance.rate = 0.45
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            try session.setActive(true)
        } catch {}
        synthesizer.stopSpeaking(at: .immediate)
        synthesizer.speak(utterance)
    }

    /// The word currently being typed (letters/apostrophe right before the cursor).
    private func currentWord() -> String {
        currentWord(from: cachedContext)
    }

    private func currentWord(from context: String) -> String {
        var chars: [Character] = []
        for ch in context.reversed() {
            if ch.isLetter || ch == "'" {
                chars.append(ch)
            } else {
                break
            }
        }
        return String(chars.reversed())
    }

    private func matchCase(_ completion: String, like word: String) -> String {
        guard let first = word.first, first.isUppercase else { return completion }
        return completion.prefix(1).uppercased() + completion.dropFirst()
    }

    /// Coalesces rapid keystrokes into one cheap suggestion pass (and keeps key taps instant).
    private func scheduleSuggestionRefresh() {
        refreshWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.refreshWork = nil
            self?.updateSuggestions()
        }
        refreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.012, execute: work)
    }

    /// Local lookback, completions, and autocorrect. No network calls.
    private func updateSuggestions() {
        localTask?.cancel()
        localTask = nil
        suggestionsTask?.cancel()
        suggestionsTask = nil
        predictionToken += 1
        let token = predictionToken

        let word = currentWord()
        let lower = word.lowercased()
        let completionOn = KeyboardSettings.wordCompletionEnabled
        let autocorrectOn = KeyboardSettings.autocorrectEnabled
        if pinyinMode {
            let partial = trailingPinyin()
            let candidates = partial.isEmpty
                ? []
                : PinyinEngine.shared.candidates(for: partial, limit: 3)
            suggestions = candidates.map { .pinyin($0) }
            refreshSuggestionsBar()
            return
        }
        if isURLLikeField() {
            suggestions = []
            refreshSuggestionsBar()
            return
        }
        let docWords = documentWords(excludingCurrent: !word.isEmpty)
        let lookbackReversed = Array(docWords.reversed())

        if !word.isEmpty {
            let cacheKey = autocorrectCacheKey(lower: lower, contextWords: docWords)
            if word.count < 2 {
                suggestions = []
                refreshSuggestionsBar()
                return
            }
            let cachedFix: String? = autocorrectOn && !protectedWords.contains(lower)
                ? autocorrectCache[cacheKey] : nil
            if let fix = cachedFix {
                // Keep the raw spelling one tap away and first in the bar: tapping it
                // adds the word to the custom dictionary instead of accepting the fix.
                suggestions = [.complete(word), .complete(matchCase(fix, like: word))]
                refreshSuggestionsBar()
            }
            let protected = protectedWords
            let extras = Array(protected).sorted()
            let wordForTask = word
            suggestionsTask = Task.detached(priority: .userInitiated) { [weak self] in
                let local: [String] = completionOn
                    ? WordEngine.completions(for: wordForTask, extraWords: extras, lookback: lookbackReversed, limit: 3)
                    : []
                let known = LanguageModel.shared.isKnownWord(lower) || protected.contains(lower)
                await MainActor.run {
                    guard let self, !Task.isCancelled, token == self.predictionToken else { return }
                    guard self.currentWord().lowercased() == lower else { return }
                    var options: [Suggestion] = local.map { .complete(self.matchCase($0, like: wordForTask)) }
                    let protectedNow = self.protectedWords.contains(lower)
                    if let fix = autocorrectOn && !protectedNow
                        ? self.autocorrectCache[cacheKey] : nil {
                        let action = Suggestion.complete(self.matchCase(fix, like: wordForTask))
                        let typed = Suggestion.complete(wordForTask)
                        options.removeAll {
                            $0.display.lowercased() == action.display.lowercased()
                                || $0.display.lowercased() == typed.display.lowercased()
                        }
                        options.insert(contentsOf: [typed, action], at: 0)
                    } else if !known, !protectedNow {
                        // Unknown spelling: offer the raw word first; tapping it saves it
                        // to the custom dictionary and prevents future auto-correction.
                        let typed = Suggestion.complete(wordForTask)
                        options.removeAll { $0.display.lowercased() == typed.display.lowercased() }
                        options.insert(typed, at: 0)
                    }
                    if lower == "were", !protectedNow {
                        let contraction = Suggestion.complete(self.matchCase("we're", like: wordForTask))
                        options.removeAll { $0.display.lowercased() == contraction.display.lowercased() }
                        options.insert(contraction, at: 0)
                    }
                    if options.count > 3 { options = Array(options.prefix(3)) }
                    self.suggestions = Array(options.prefix(3))
                    self.refreshSuggestionsBar()
                }
            }
            scheduleAutocorrect(word: word, lower: lower, contextWords: docWords,
                                cacheKey: cacheKey, token: token, autocorrectOn: autocorrectOn)
            return
        }

        guard KeyboardSettings.predictionsEnabled else {
            suggestions = []
            refreshSuggestionsBar()
            return
        }
        var predicted = WordEngine.predictions(after: docWords, limit: 3)
        var seen = Set(predicted.map { $0.lowercased() })
        for word in lookbackNextWords(docWords) where predicted.count < 3 {
            if seen.insert(word.lowercased()).inserted { predicted.append(word) }
        }
        suggestions = Array(predicted.prefix(3)).map { .append($0) }
        refreshSuggestionsBar()
    }

    private func autocorrectCacheKey(lower: String, contextWords: [String]) -> String {
        var hash: UInt32 = 0x811c9dc5
        for word in contextWords.suffix(40) {
            for b in word.utf8 {
                hash ^= UInt32(b)
                hash = hash &* 16777619
            }
            hash ^= 32
            hash = hash &* 16777619
        }
        return "\(hash)|\(lower)"
    }

    /// Computes autocorrect off the main thread; keypresses never wait on it.
    private func scheduleAutocorrect(word: String, lower: String, contextWords: [String],
                                     cacheKey: String, token: Int, autocorrectOn: Bool) {
        guard autocorrectOn, !isURLLikeField(), word.count >= 2 else { return }
        guard !protectedWords.contains(lower) else { return }
        if let fix = autocorrectCache[cacheKey] {
            prependCorrection(fix, for: word, lower: lower, cacheKey: cacheKey, token: token)
            return
        }
        guard !knownGoodWords.contains(cacheKey), autocorrectWordInFlight != cacheKey else { return }
        autocorrectWordInFlight = cacheKey
        let extras = Array(protectedWords)
        localTask = Task.detached(priority: .utility) { [weak self] in
            let fix = WordEngine.autocorrect(
                word,
                contextWords: contextWords,
                extraWords: extras,
                isCancelled: { Task.isCancelled }
            )
            await MainActor.run {
                guard let self else { return }
                if self.autocorrectWordInFlight == cacheKey { self.autocorrectWordInFlight = nil }
                if let fix {
                    self.autocorrectCache[cacheKey] = fix
                    if self.autocorrectCache.count > 400 { self.autocorrectCache.removeAll() }
                } else {
                    self.knownGoodWords.insert(cacheKey)
                    if self.knownGoodWords.count > 2000 { self.knownGoodWords.removeAll() }
                }
                guard let fix else { return }
                self.prependCorrection(fix, for: word, lower: lower, cacheKey: cacheKey, token: token)
            }
        }
    }

    private func prependCorrection(_ fix: String, for word: String, lower: String,
                                   cacheKey: String, token: Int) {
        guard token == predictionToken, !Task.isCancelled else { return }
        guard currentWord().lowercased() == lower else { return }
        guard autocorrectCacheKey(lower: lower, contextWords: documentWords()) == cacheKey else { return }
        guard !protectedWords.contains(lower) else { return }
        guard !KeyboardSettings.isSuggestionSuppressed(fix) else { return }
        let action = Suggestion.complete(matchCase(fix, like: word))
        let typed = Suggestion.complete(word)
        var current = suggestions
        guard !current.contains(where: { $0.display.lowercased() == action.display.lowercased() }) else { return }
        current.removeAll {
            $0.display.lowercased() == action.display.lowercased()
                || $0.display.lowercased() == typed.display.lowercased()
        }
        // The raw spelling stays first; tapping it adds the word to the dictionary.
        current.insert(contentsOf: [typed, action], at: 0)
        suggestions = Array(current.prefix(3))
        refreshSuggestionsBar()
    }

    private func clearSuggestions() {
        localTask?.cancel()
        localTask = nil
        suggestionsTask?.cancel()
        suggestionsTask = nil
        refreshWork?.cancel()
        refreshWork = nil
        predictionToken += 1
        suggestions = []
        refreshSuggestionsBar()
    }

    private func refreshSuggestionsBar() {
        let visible = suggestions.filter { !KeyboardSettings.isSuggestionSuppressed($0.display) }
        if visible.count != suggestions.count { suggestions = visible }
        for (index, button) in suggestionButtons.enumerated() {
            if index < suggestions.count {
                let title = suggestions[index].display
                if button.title(for: .normal) != title { button.setTitle(title, for: .normal) }
                if button.isHidden { button.isHidden = false }
            } else {
                if !button.isHidden { button.isHidden = true }
                if button.title(for: .normal) != nil { button.setTitle(nil, for: .normal) }
            }
        }
    }

    @objc private func suggestionLongPressed(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began,
              let button = recognizer.view as? UIButton,
              let index = suggestionButtons.firstIndex(of: button),
              index < suggestions.count else { return }
        playHaptic()
        let text = suggestions[index].display.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        KeyboardSettings.forgetSuggestion(text)
        protectedWords.remove(text.lowercased())
        knownGoodWords.removeAll()
        invalidateRetroHistory()
        suggestions.remove(at: index)
        refreshSuggestionsBar()
        UIAccessibility.post(notification: .announcement, argument: "Forgot suggestion \(text)")
    }

    @objc private func suggestionTapped(_ sender: UIButton) {
        guard let index = suggestionButtons.firstIndex(of: sender),
              index < suggestions.count else { return }
        playHaptic()
        let action = suggestions[index]
        if case .pinyin(let text) = action {
            let partial = trailingPinyin()
            if !partial.isEmpty {
                replacePinyin(partial, with: text)
            } else {
                textDocumentProxy.insertText(text)
                appendContext(text)
                readBack(text)
            }
            clearSuggestions()
            scheduleSuggestionRefresh()
            return
        }
        lastAutocorrection = nil
        invalidateRetroHistory()
        let context = currentContext()
        switch action {
        case .append(let raw):
            var text = raw
            // A leading space marks a word boundary; drop it if the document already ends in whitespace.
            if text.hasPrefix(" "), let last = context.last, last.isWhitespace {
                text.removeFirst()
            }
            textDocumentProxy.insertText(text)
            appendContext(text)
            if let last = text.last, !last.isWhitespace {
                textDocumentProxy.insertText(" ")
                appendContext(" ")
            }
            KeyboardSettings.recordAcceptedPrediction(context: context, suggestion: text.trimmingCharacters(in: .whitespaces))
        case .complete(let word):
            let partial = currentWord()
            // Tapping the exact word you typed saves it to the custom dictionary.
            if !partial.isEmpty, word.lowercased() == partial.lowercased() {
                protectWord(word)
            }
            for _ in 0..<partial.count { textDocumentProxy.deleteBackward() }
            deleteLastContext(partial.count)
            textDocumentProxy.insertText(word)
            appendContext(word)
            textDocumentProxy.insertText(" ")
            appendContext(" ")
        case .swipeReplace(let word, let previous):
            for _ in 0..<(previous.count + 1) { textDocumentProxy.deleteBackward() }
            deleteLastContext(previous.count + 1)
            textDocumentProxy.insertText(word)
            appendContext(word)
            textDocumentProxy.insertText(" ")
            appendContext(" ")
        case .pinyin:
            break
        }
        clearSuggestions()
        setShift(false)
        scheduleSuggestionRefresh()
    }

    // MARK: - Swipe typing

    @objc private func handleSwipe(_ gesture: SwipeRecognizer) {
        switch gesture.state {
        case .began:
            swipePath = []
            swipeActive = false
            var path: [String] = []
            if let startLetter = letterKey(at: gesture.startLocation) { path.append(startLetter) }
            if let current = letterKey(at: gesture.currentLocation), path.last != current { path.append(current) }
            swipePath = path
            swipeActive = !path.isEmpty
            beginTrail(at: gesture.startLocation)
            appendTrail(to: gesture.currentLocation)
            if let last = path.last { highlightKey(last) }
        case .changed:
            guard swipeActive else { return }
            appendTrail(to: gesture.currentLocation)
            if let letter = letterKey(at: gesture.currentLocation), swipePath.last != letter {
                swipePath.append(letter)
                highlightKey(letter)
            }
        case .ended:
            guard swipeActive else {
                endTrail()
                return
            }
            if let letter = letterKey(at: gesture.currentLocation), swipePath.last != letter {
                swipePath.append(letter)
            }
            appendTrail(to: gesture.currentLocation)
            let points = swipeTrailPoints
            swipeActive = false
            swipePath = []
            endTrail()
            finishSwipe(points: points)
        case .cancelled, .failed:
            swipeActive = false
            swipePath = []
            endTrail()
        default:
            break
        }
    }

    private func configureTrailLayers() {
        let color = UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor(red: 0.42, green: 0.72, blue: 1.0, alpha: 0.9)
                : UIColor(red: 0.0, green: 0.42, blue: 0.95, alpha: 0.8)
        }
        let resolved = color.resolvedColor(with: traitCollection)
        trailLayer.fillColor = nil
        trailLayer.strokeColor = resolved.cgColor
        trailLayer.lineWidth = 4
        trailLayer.lineCap = .round
        trailLayer.lineJoin = .round
        trailLayer.shadowColor = resolved.cgColor
        trailLayer.shadowOpacity = 0.35
        trailLayer.shadowRadius = 6
        trailLayer.shadowOffset = .zero
        trailLayer.isHidden = true
        trailLayer.zPosition = 100
        trailDotLayer.fillColor = resolved.cgColor
        trailDotLayer.strokeColor = nil
        trailDotLayer.isHidden = true
        trailDotLayer.zPosition = 101
        view.layer.addSublayer(trailLayer)
        view.layer.addSublayer(trailDotLayer)
    }

    private func beginTrail(at point: CGPoint) {
        swipeTrailPoints = [point]
        trailLayer.isHidden = false
        trailDotLayer.isHidden = false
        updateTrail()
    }

    private func appendTrail(to point: CGPoint) {
        if swipeTrailPoints.isEmpty {
            beginTrail(at: point)
            return
        }
        if let last = swipeTrailPoints.last, hypot(point.x - last.x, point.y - last.y) < 2 { return }
        swipeTrailPoints.append(point)
        updateTrail()
    }

    private func updateTrail() {
        guard let first = swipeTrailPoints.first, let last = swipeTrailPoints.last else { return }
        let path = UIBezierPath()
        path.move(to: first)
        for point in swipeTrailPoints.dropFirst() { path.addLine(to: point) }
        if swipeTrailPoints.count == 1 {
            path.addLine(to: CGPoint(x: first.x + 0.01, y: first.y))
        }
        trailLayer.path = path.cgPath
        let radius: CGFloat = 5.5
        trailDotLayer.path = UIBezierPath(
            ovalIn: CGRect(x: last.x - radius, y: last.y - radius, width: radius * 2, height: radius * 2)
        ).cgPath
    }

    private func highlightKey(_ letter: String) {
        for (button, keyLetter) in letterButtons where keyLetter == letter {
            if !highlightedButtons.contains(button) {
                button.backgroundColor = UIColor.systemBlue.withAlphaComponent(0.55)
                highlightedButtons.append(button)
            }
            break
        }
    }

    private func endTrail() {
        swipeTrailPoints = []
        trailLayer.path = nil
        trailDotLayer.path = nil
        trailLayer.isHidden = true
        trailDotLayer.isHidden = true
        for button in highlightedButtons {
            button.backgroundColor = Self.keyBackground
        }
        highlightedButtons.removeAll()
    }

    /// Exact hit-test inside a letter button's visible bounds (unlike the fuzzy letterKey radius).
    private func letterButton(at point: CGPoint) -> (button: UIButton, letter: String)? {
        for (button, letter) in letterButtons where button.window != nil {
            let local = button.convert(point, from: view)
            if button.bounds.contains(local) { return (button, letter) }
        }
        return nil
    }

    /// Letter under a point using the maximized tap cells that also cover gaps and outer margins.
    private func letterButtonIncludingExpanded(at point: CGPoint) -> (button: UIButton, letter: String)? {
        for (button, letter) in letterButtons where button.window != nil {
            if let key = button as? KeyButton, !key.expandedHitRect.isNull {
                if key.expandedHitRect.contains(point) { return (button, letter) }
            } else {
                let local = button.convert(point, from: view)
                if button.bounds.contains(local) { return (button, letter) }
            }
        }
        return nil
    }

    private func letterKey(at point: CGPoint) -> String? {
        var bestLetter: String?
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for (button, letter) in letterButtons {
            guard button.window != nil else { continue }
            let center = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: view)
            let dx = point.x - center.x
            let dy = point.y - center.y
            let distance = dx * dx + dy * dy
            let radius = max(button.bounds.height, 44) * 0.95
            if distance <= radius * radius, distance < bestDistance {
                bestDistance = distance
                bestLetter = letter
            }
        }
        return bestLetter
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateExpandedHitRects()
    }

    /// Apple-style maximized tap target: each key owns the cell out to the midpoint of its
    /// neighbors, row midlines, and the keyboard edge, while its visible background stays inset.
    private func updateExpandedHitRects() {
        let bounds = view.bounds
        guard bounds.width > 1, bounds.height > 1, !keyButtons.isEmpty else { return }
        for button in keyButtons {
            button.hitReferenceView = view
            button.expandedHitRect = .null
        }
        let items: [(button: KeyButton, frame: CGRect)] = keyButtons.compactMap { button in
            guard button.superview != nil, !button.isHidden,
                  button.bounds.width > 1, button.bounds.height > 1 else { return nil }
            return (button, button.convert(button.bounds, to: view))
        }
        guard !items.isEmpty else { return }

        let sorted = items.sorted { $0.frame.midY < $1.frame.midY }
        var rows: [[(button: KeyButton, frame: CGRect)]] = []
        for item in sorted {
            if let lastIndex = rows.indices.last {
                let rowMidY = rows[lastIndex].map { $0.frame.midY }.reduce(0, +) / CGFloat(rows[lastIndex].count)
                if abs(item.frame.midY - rowMidY) < item.frame.height * 0.45 {
                    rows[lastIndex].append(item)
                    continue
                }
            }
            rows.append([item])
        }
        guard !rows.isEmpty else { return }

        let topBoundary = min(suggestionBar.frame.maxY, rows[0].map { $0.frame.minY }.min() ?? suggestionBar.frame.maxY)
        let bottomBoundary = max(bounds.maxY, rows[rows.count - 1].map { $0.frame.maxY }.max() ?? bounds.maxY)

        for (rowIndex, row) in rows.enumerated() {
            let rowTop = row.map { $0.frame.minY }.min() ?? 0
            let rowBottom = row.map { $0.frame.maxY }.max() ?? 0
            let top: CGFloat
            if rowIndex == 0 {
                top = topBoundary
            } else {
                let prevBottom = rows[rowIndex - 1].map { $0.frame.maxY }.max() ?? rowTop
                top = (prevBottom + rowTop) / 2
            }
            let bottom: CGFloat
            if rowIndex == rows.count - 1 {
                bottom = bottomBoundary
            } else {
                let nextTop = rows[rowIndex + 1].map { $0.frame.minY }.min() ?? rowBottom
                bottom = (rowBottom + nextTop) / 2
            }

            let sortedRow = row.sorted { $0.frame.minX < $1.frame.minX }
            for (index, item) in sortedRow.enumerated() {
                let left: CGFloat
                if index == 0 {
                    left = bounds.minX
                } else {
                    let prevRight = sortedRow[index - 1].frame.maxX
                    left = (prevRight + item.frame.minX) / 2
                }
                let right: CGFloat
                if index == sortedRow.count - 1 {
                    right = bounds.maxX
                } else {
                    let nextLeft = sortedRow[index + 1].frame.minX
                    right = (item.frame.maxX + nextLeft) / 2
                }
                item.button.expandedHitRect = CGRect(
                    x: left,
                    y: top,
                    width: max(0, right - left),
                    height: max(0, bottom - top)
                )
            }
        }
        // The spacebar sits directly under B/N with an 8pt gap. Give that gap to the
        // XCVBNM row instead of the spacebar: a tap that lands slightly low on z/x/c/v/b/n/m
        // must still type the letter and must never be stolen by the wide spacebar underneath.
        if let space = spaceButton, !space.expandedHitRect.isNull, space.window != nil,
           let lastRow = rows.last, let previousRow = rows.dropLast().last {
            let previousBottom = previousRow.map { $0.frame.maxY }.max() ?? space.expandedHitRect.minY
            let currentTop = lastRow.map { $0.frame.minY }.min() ?? space.expandedHitRect.maxY
            if previousBottom < currentTop {
                for item in previousRow {
                    let rect = item.button.expandedHitRect
                    guard !rect.isNull else { continue }
                    item.button.expandedHitRect = CGRect(x: rect.minX, y: rect.minY,
                                                         width: rect.width,
                                                         height: max(0, currentTop - rect.minY))
                }
                let bottom = space.expandedHitRect.maxY
                space.expandedHitRect = CGRect(x: space.expandedHitRect.minX,
                                               y: currentTop,
                                               width: space.expandedHitRect.width,
                                               height: max(0, bottom - currentTop))
            }
        }
    }

    private func letterKeyCenters() -> [Character: CGPoint] {
        var centers: [Character: CGPoint] = [:]
        for (button, letter) in letterButtons {
            guard button.window != nil, let ch = letter.lowercased().first else { continue }
            centers[ch] = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: view)
        }
        return centers
    }

    private func finishSwipe(points: [CGPoint]) {
        let contextWords = documentWords(excludingCurrent: true)
        let candidates = WordEngine.decodeSwipe(
            points: points,
            keyCenters: letterKeyCenters(),
            contextWords: contextWords
        )
        guard let word = candidates.first else { return }
        let upper = shiftOn
        func caseWord(_ value: String) -> String {
            guard upper else { return value }
            return value.prefix(1).uppercased() + value.dropFirst()
        }
        let partial = currentWord()
        if !partial.isEmpty {
            for _ in 0..<partial.count { textDocumentProxy.deleteBackward() }
            deleteLastContext(partial.count)
        }
        let inserted = caseWord(word)
        playHaptic()
        lastAutocorrection = nil
        textDocumentProxy.insertText(inserted)
        appendContext(inserted)
        textDocumentProxy.insertText(" ")
        appendContext(" ")
        noteWordCommitted(original: inserted, committed: inserted, separator: " ")
        setShift(false)
        predictionToken += 1
        suggestions = candidates.map { .swipeReplace(word: caseWord($0), previous: inserted) }
        refreshSuggestionsBar()
    }

}

private func epicKeyboardLanguageChangedCallback(
    _ center: CFNotificationCenter?,
    _ observer: UnsafeMutableRawPointer?,
    _ name: CFNotificationName?,
    _ object: UnsafeRawPointer?,
    _ userInfo: CFDictionary?
) {
    guard let observer else { return }
    let controller = Unmanaged<KeyboardViewController>.fromOpaque(observer).takeUnretainedValue()
    DispatchQueue.main.async {
        controller.reloadLanguageFromSettings()
    }
}
