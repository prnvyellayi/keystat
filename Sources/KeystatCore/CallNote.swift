import Foundation

/// The line that says how much typing happened while the microphone was in use.
public enum CallNote {
    /// `12m of typing was during calls`, or nil when under a second was.
    public static func line(_ totals: Totals) -> String? {
        totals.callSeconds >= 1 ? "\(Format.duration(totals.callSeconds)) of typing was during calls" : nil
    }
}
