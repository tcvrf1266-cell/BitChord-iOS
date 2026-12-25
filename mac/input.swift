// Presses keys and clicks, for mac/look.sh. Coordinates are the screen's, from the top left.
//   input key <code> [cmd]   input type <text>   input click|right <x> <y>
import CoreGraphics
import Foundation

let arguments = Array(CommandLine.arguments.dropFirst())

func post(_ code: CGKeyCode, _ down: Bool, _ flags: CGEventFlags, _ text: UniChar? = nil) {
    let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
    if var text { event?.keyboardSetUnicodeString(stringLength: 1, unicodeString: &text) }
    event?.flags = flags
    event?.post(tap: .cghidEventTap)
    usleep(40_000)
}

/// With the command key really going down and up: left to the flags alone it stays pressed for
/// whatever comes after, and a space then opens Spotlight.
func press(_ code: CGKeyCode, command: Bool) {
    if command { post(55, true, .maskCommand) }
    for down in [true, false] { post(code, down, command ? .maskCommand : []) }
    if command { post(55, false, []) }
}

switch arguments.first {
case "key":
    press(CGKeyCode(arguments[1])!, command: arguments.contains("cmd"))
case "type":
    for character in arguments[1].utf16 {
        // The space bar's own code: what is tested is who gets it.
        for down in [true, false] { post(character == 32 ? 49 : 0, down, [], character) }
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
