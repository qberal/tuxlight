import AppKit

/// The Mac cursor for a Linux cursor name. nil: no equivalent, show the PC's own picture.
func macCursor(_ name: String) -> NSCursor? {
    // A few system cursors have no public name.
    func hidden(_ s: String) -> NSCursor? {
        let sel = NSSelectorFromString(s)
        return NSCursor.responds(to: sel) ? NSCursor.perform(sel)?.takeUnretainedValue() as? NSCursor : nil
    }
    func edge(_ p: NSCursor.FrameResizePosition, _ d: NSCursor.FrameResizeDirection.Set = .all) -> NSCursor { .frameResize(position: p, directions: d) }
    switch name {
    case "default", "left_ptr": return .arrow
    case "text", "xterm": return .iBeam
    case "vertical-text": return .iBeamCursorForVerticalLayout
    case "pointer", "hand1", "hand2": return .pointingHand
    case "grab": return .openHand
    case "grabbing", "dnd-move", "dnd-none": return .closedHand
    case "move", "all-scroll", "fleur": return hidden("_moveCursor") ?? .openHand
    case "crosshair", "cell": return .crosshair
    case "col-resize": return .columnResize
    case "row-resize": return .rowResize
    case "ew-resize": return edge(.right)
    case "e-resize": return edge(.right)
    case "w-resize": return edge(.left)
    case "ns-resize": return edge(.bottom)
    case "n-resize": return edge(.top)
    case "s-resize": return edge(.bottom)
    case "nesw-resize", "ne-resize": return edge(.topRight)
    case "sw-resize": return edge(.bottomLeft)
    case "nwse-resize", "se-resize": return edge(.bottomRight)
    case "nw-resize": return edge(.topLeft)
    case "not-allowed", "no-drop": return .operationNotAllowed
    case "copy", "dnd-copy": return .dragCopy
    case "alias", "dnd-link": return .dragLink
    case "context-menu": return .contextualMenu
    case "help": return hidden("_helpCursor") ?? .arrow
    case "progress", "wait": return hidden("busyButClickableCursor") ?? .arrow
    case "zoom-in": return .zoomIn
    case "zoom-out": return .zoomOut
    case "none": return NSCursor(image: NSImage(size: NSSize(width: 1, height: 1)), hotSpot: .zero)
    default: return nil
    }
}
