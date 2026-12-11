# Porting the Java logic to MP3Core

The Android app's logic classes are in `vendor/mp3player/app/src/main/java/de/mp3player/app/`, and their JUnit
tests are in `vendor/mp3player/app/src/test/java/de/mp3player/app/`. Each class is ported to one Swift file here.

## Rules

- **Foundation only.** No UIKit, AVFoundation or Combine. It must build and test on Linux (`swift build`,
  `swift test` in `Core/`).
- **Same behaviour.** Port the logic faithfully, including its edge cases. If a Java test expects it, the Swift
  port does it too. Don't "improve" the logic; a fix needed on both platforms belongs in a note to the Android repo.
- **Same names**, Swift style: a Java `final class Id3` with static methods becomes `public enum Id3` with
  `public static func`; a nested `Library.Track` becomes `Library.Track` (a struct where the Java class is a plain
  value). Methods keep their names in lowerCamelCase.
- **`public`** for anything the app target or another file will call.
- **Android types out**: `Context` / `SharedPreferences` → a `URL` for a file or folder passed in; `org.json` →
  `JSONSerialization` or `Codable` (keep the same JSON shape and keys, because files are shared with Android
  backups); `java.io.File` → `URL` / `FileManager`; `byte[]` → `[UInt8]` or `Data`.
- **Errors**: where Java catches and logs, use `Logs.w(...)` (see `Logs.swift`); where Java throws `IOException`,
  `throws`.
- **Header comment**: the first line of each file is `// Port of <Name>.java.`, then the Java class comment, adapted.
- **Tests**: port every JUnit test of the class to XCTest in `Tests/MP3CoreTests/<Name>Tests.swift`, with the same
  test names (`testSomething`) and the same inputs and expectations. Test helpers (like `TagBuilder.java`) are ported
  too, as `Tests/MP3CoreTests/<Helper>.swift`.
- Only touch the files you were given. If you need something from a class someone else is porting, write it down
  in your report instead of adding it.

## Building

The Swift toolchain for Linux is at `/tmp/claude-1000/s/359474706283/scratchpad/swift/usr/bin/` (put it first in
`PATH`). Use `swift build` and `swift test --filter <Name>Tests`.
