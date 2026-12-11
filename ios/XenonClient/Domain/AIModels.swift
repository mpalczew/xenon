import Foundation

public struct AIItem: Identifiable, Hashable, Sendable {
    public var id: String { "\(displayPath):\(command ?? "")" }
    public let name: String
    public let path: String
    public let displayPath: String
    public let description: String?
    public let command: String?

    public init(
        name: String,
        path: String,
        displayPath: String,
        description: String?,
        command: String?
    ) {
        self.name = name
        self.path = path
        self.displayPath = displayPath
        self.description = description
        self.command = command
    }
}

public struct AIInventory: Hashable, Sendable {
    public let skills: [AIItem]
    public let instructions: [AIItem]
    public let config: [AIItem]
    public let globalSkills: [AIItem]

    public var isEmpty: Bool {
        skills.isEmpty && instructions.isEmpty && config.isEmpty && globalSkills.isEmpty
    }

    public init(
        skills: [AIItem] = [],
        instructions: [AIItem] = [],
        config: [AIItem] = [],
        globalSkills: [AIItem] = []
    ) {
        self.skills = skills
        self.instructions = instructions
        self.config = config
        self.globalSkills = globalSkills
    }
}
