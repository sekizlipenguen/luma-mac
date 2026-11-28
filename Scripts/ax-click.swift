import CoreGraphics
import Foundation

let parts = CommandLine.arguments.dropFirst().first?.split(separator: "|") ?? []
guard parts.count == 2, let x = Double(parts[0]), let y = Double(parts[1]) else {
    fputs("usage: ax-click x|y\n", stderr)
    exit(2)
}
let point = CGPoint(x: x, y: y)
let source = CGEventSource(stateID: .hidSystemState)
for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
    CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?
        .post(tap: .cghidEventTap)
    usleep(30_000)
}
