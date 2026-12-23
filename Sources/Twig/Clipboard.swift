import AppKit

/// 复制文本的统一入口。自检和测试换成独立的剪贴板，不覆盖用户正在用的内容。
@MainActor
enum Clipboard {
    static var board = NSPasteboard.general

    static func copy(_ text: String) {
        board.clearContents()
        board.setString(text, forType: .string)
    }
}
