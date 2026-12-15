import Foundation

public enum LyricTextConverter {
    public static func toSimplified(_ text: String) -> String {
        text.applyingTransform(.init("Traditional-Simplified"), reverse: false) ?? text
    }
}
