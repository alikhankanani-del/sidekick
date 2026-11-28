import Foundation

public struct ToolRegistry: Sendable {
    public let tools: [any Tool]

    public init(tools: [any Tool]) { self.tools = tools }

    public static let standard = ToolRegistry(tools: [
        GetFrontmostAppTool(), ListRunningAppsTool(), OpenAppTool(), QuitAppTool(), OpenURLTool(),
        ReadScreenTool(), ListUIElementsTool(), PressElementTool(),
        ClickTool(), TypeTextTool(), PressKeysTool(), ScrollTool(),
        BrowserReadPageTool(), WebSearchTool(), FetchPageTool(), RememberTool(),
        ListFolderTool(), FindFilesTool(), ReadTextFileTool(), WriteTextFileTool(), CreateFolderTool(),
        MoveItemTool(), TrashItemTool(), RunCommandTool(),
        WaitTool(),
    ])

    public func tool(named name: String) -> (any Tool)? { tools.first { $0.name == name } }
    public var schemas: [ToolSchema] { tools.map(\.schema) }
    public var names: [String] { tools.map(\.name) }
}
