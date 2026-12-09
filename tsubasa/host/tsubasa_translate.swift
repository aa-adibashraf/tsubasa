// Translating pages with Apple's on-device Translation (macOS 26+): nothing leaves the Mac. The
// page's text comes from tsubasa_translate.mm (a script in the page); this guesses its language
// and translates it in batches. Translation is weak-linked: on older macOS `available` is NO.

import Foundation
import NaturalLanguage
import Translation

@objc(TsubasaTranslator)
public final class TsubasaTranslator: NSObject {
  @objc public static var available: Bool {
    if #available(macOS 26.0, *) { return true }
    return false
  }

  /// The language most of `text` is in (a code like "fr" or "zh-Hans"), or nil when unsure.
  @objc(languageOf:)
  public static func language(of text: String) -> String? {
    let r = NLLanguageRecognizer()
    r.processString(text)
    guard let l = r.dominantLanguage, l != .undetermined else { return nil }
    return l.rawValue
  }

  /// The language's name in the person's language ("French").
  @objc(nameOfLanguage:)
  public static func name(of code: String) -> String {
    Locale.current.localizedString(forIdentifier: code) ?? code
  }

  /// Whether the Mac can translate between them now: 1 ready, 2 needs its languages downloaded
  /// (System Settings › General › Language & Region › Translation Languages), 0 can't.
  @objc(statusFrom:to:completion:)
  public static func status(from: String, to: String, completion: @escaping (Int) -> Void) {
    guard #available(macOS 26.0, *) else {
      completion(0)
      return
    }
    Task {
      let s = await LanguageAvailability().status(from: Locale.Language(identifier: from), to: Locale.Language(identifier: to))
      switch s {
      case .installed: completion(1)
      case .supported: completion(2)
      default: completion(0)
      }
    }
  }

  /// Translates `texts` in order; `completion` gets them translated (same count) or an error.
  /// Runs off the main thread; completion may too.
  @objc(translate:from:to:completion:)
  public static func translate(_ texts: [String], from: String, to: String, completion: @escaping ([String]?, String?) -> Void) {
    guard #available(macOS 26.0, *) else {
      completion(nil, "Translation needs macOS 26 or later.")
      return
    }
    Task {
      do {
        let session = TranslationSession(installedSource: Locale.Language(identifier: from), target: Locale.Language(identifier: to))
        let requests = texts.enumerated().map { TranslationSession.Request(sourceText: $0.element, clientIdentifier: String($0.offset)) }
        let responses = try await session.translations(from: requests)
        var out = texts
        for r in responses {
          if let id = r.clientIdentifier, let i = Int(id), i < out.count { out[i] = r.targetText }
        }
        completion(out, nil)
      } catch {
        completion(nil, error.localizedDescription)
      }
    }
  }
}
