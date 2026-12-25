// Presses keys and clicks, for mac/look.sh. Coordinates are the screen's, from the top left.
//   input key <code> [cmd]   input type <text>   input click|right <x> <y>
import CoreGraphics
import Foundation

let arguments = Array(CommandLine.arguments.dropFirst())

func press(_ code: CGKeyCode, _ flags: CGEventFlags = []) {
    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
        event?.flags = flags
        event?.post(tap: .cghidEventTap)
        usleep(40_000)
    }
}

switch arguments.first {
case "key":
    press(CGKeyCode(arguments[1])!, arguments.contains("cmd") ? .maskCommand : [])
case "type":
    for character in arguments[1].utf16 {
        for down in [true, false] {
            // The space bar's own code: what is tested is who gets it.
            let event = CGEvent(keyboardEventSource: nil, virtualKey: character == 32 ? 49 : 0, keyDown: down)
            var unit = character
            event?.keyboardSetUnicodeString(stringLength: 1, unicodeString: &unit)
            event?.post(tap: .cghidEventTap)
            usleep(30_000)
        }
    }
case "click", "right":
    let point = CGPoint(x: Double(arguments[1])!, y: Double(arguments[2])!)
    let isRight = arguments[0] == "right"
    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
    usleep(150_000)
    for type in isRight ? [CGEventType.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp] {
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: isRight ? .right : .left)?.post(tap: .cghidEventTap)
        usleep(80_000)
    }
default:
    print("trusted: \(CGPreflightPostEventAccess())")
}
