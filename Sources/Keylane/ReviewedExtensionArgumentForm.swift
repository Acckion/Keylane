import KeylaneCore

/// Converts reviewed extension metadata into the generic launcher form contract.
enum ReviewedExtensionArgumentForm {
    static func search(title: String, command: MacOSReviewedRaycastCommand.Entry,
                       submit: @escaping ([String]) -> Void) -> LauncherAction.ArgumentForm? {
        guard let label = command.argumentLabel else { return nil }
        return .init(title: title, singleValueLabel: command.argumentNames.count > 1 ? nil : label,
                     allowsEmptyValue: command.argumentIsOptional,
                     argumentHint: command.argumentNames.count > 1
                        ? (command.argumentNames.last == "numberOfUUIDsToGenerate" ? label + " 数量（可选，用空格分隔）" : "后缀 UUID（用空格分隔）") : nil,
                     choices: command.argumentChoices.map { .init(value: $0.value, title: $0.title) }, submit: submit)
    }

    static func store(title: String, command: MacOSReviewedRaycastCommand.Entry,
                      submit: @escaping ([String]) -> Void) -> LauncherAction.ArgumentForm? {
        guard command.argumentCount.lowerBound > 0 || !command.argumentChoices.isEmpty else { return nil }
        return .init(title: title, singleValueLabel: command.argumentNames.count == 1 ? command.argumentLabel : nil,
                     argumentHint: command.argumentNames.joined(separator: " "),
                     choices: command.argumentChoices.map { .init(value: $0.value, title: $0.title) }, submit: submit)
    }
}
