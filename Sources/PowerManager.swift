import Foundation
import os

/// Reads the system display-sleep timeout (seconds) from `pmset -g`.
/// The value is in *minutes* in pmset output; converted to seconds.
enum PowerManager {

    /// Parses the `displaysleep <minutes>` line from `pmset -g` output.
    /// Returns seconds, or nil if not found / unparseable. 0 means "never sleep".
    static func parseDisplaysleep(from output: String) -> TimeInterval? {
        for line in output.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.lowercased().hasPrefix("displaysleep") else { continue }
            let parts = trimmed.split(whereSeparator: \.isWhitespace)
            // ["displaysleep", "5"]
            guard parts.count >= 2, let minutes = Double(parts[1]) else { return nil }
            return minutes * 60
        }
        return nil
    }

    /// Runs `pmset -g` and returns the displaysleep value in seconds, or a
    /// 5-minute default on failure (per spec: pmset read failure -> default 300s).
    static func displaySleepSeconds(completion: @escaping (TimeInterval) -> Void) {
        let task = Process()
        task.launchPath = "/usr/bin/pmset"
        task.arguments = ["-g"]
        let pipe = Pipe()
        task.standardOutput = pipe

        do {
            try task.run()
        } catch {
            Logger.attention.error("pmset launch failed: \(error.localizedDescription, privacy: .public)")
            completion(300)
            return
        }

        task.terminationHandler = { _ in
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let output = String(data: data, encoding: .utf8) ?? ""
            if let seconds = parseDisplaysleep(from: output) {
                completion(seconds)
            } else {
                Logger.attention.error("pmset output unparseable, defaulting to 300s")
                completion(300)
            }
        }
    }
}
