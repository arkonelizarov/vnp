/// Whether the program was started for Claude.
public enum MCPRequest {
    /// Also with something wrong next to it: then the app must not start instead, because it ends other copies and may connect.
    public static func isIn(_ arguments: [String]) -> Bool { arguments.dropFirst().contains("--mcp") }
    public static func isRight(_ arguments: [String]) -> Bool { arguments.dropFirst().elementsEqual(["--mcp"]) }
}
