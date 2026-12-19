import Foundation

extension MacOSReviewedViewSession {
    package enum FieldValue: Codable, Equatable, Sendable {
        case text(String), toggle(Bool), tags([String])

        package init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            if let flag = try? value.decode(Bool.self) { self = .toggle(flag) }
            else if let text = try? value.decode(String.self) { self = .text(text) }
            else { self = .tags(try value.decode([String].self)) }
        }

        package func encode(to encoder: Encoder) throws {
            var value = encoder.singleValueContainer()
            switch self {
            case .text(let text): try value.encode(text)
            case .toggle(let flag): try value.encode(flag)
            case .tags(let tags): try value.encode(tags)
            }
        }

        var bytes: Int {
            switch self {
            case .text(let value): value.utf8.count
            case .toggle: 1
            case .tags(let ids): ids.reduce(0) { $0 + $1.utf8.count }
            }
        }

        package var text: String { if case .text(let text) = self { text } else { "" } }
    }

    package struct DateField: Decodable, Equatable, Sendable {
        package let type: String
        package let min: String?
        package let max: String?
        package var dayOnly: Bool { type == "date" }
        package func parse(_ value: String) -> Date? {
            guard value.utf8.count <= 32 else { return nil }
            if dayOnly {
                let formatter = DateFormatter()
                formatter.locale = .init(identifier: "en_US_POSIX")
                formatter.calendar = .init(identifier: .gregorian)
                formatter.timeZone = .gmt
                formatter.dateFormat = "yyyy-MM-dd"
                guard let date = formatter.date(from: value), formatter.string(from: date) == value else { return nil }
                return date
            }
            // Foundation may normalize impossible dates or ignore a trailing suffix.
            guard value.wholeMatch(of: #/[0-9]{4}-[0-9]{2}-[0-9]{2}T(?:[01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9](?:\.[0-9]+)?(?:Z|[+-](?:[01][0-9]|2[0-3]):[0-5][0-9])/#) != nil,
                  DateField(type: "date", min: nil, max: nil).parse(String(value.prefix(10))) != nil else { return nil }
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: value) { return date }
            formatter.formatOptions = [.withInternetDateTime]
            return formatter.date(from: value)
        }
        package func string(_ date: Date) -> String {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = dayOnly ? [.withFullDate] : [.withInternetDateTime, .withFractionalSeconds]
            return formatter.string(from: date)
        }
        var valid: Bool {
            guard ["date", "date_time"].contains(type), min == nil || min.flatMap(parse) != nil,
                  max == nil || max.flatMap(parse) != nil else { return false }
            return (min.flatMap(parse) ?? .distantPast) <= (max.flatMap(parse) ?? .distantFuture)
        }
        func accepts(_ value: String) -> Bool {
            if value.isEmpty { return true }
            guard let date = parse(value) else { return false }
            return date >= (min.flatMap(parse) ?? .distantPast) && date <= (max.flatMap(parse) ?? .distantFuture)
        }
    }

    package struct FormSnapshot: Decodable, Equatable, Sendable {
        package struct Field: Decodable, Equatable, Identifiable, Sendable {
            package enum Kind: String, Decodable, Sendable {
                case text, area, password, checkbox, dropdown, tags, date, file, description, separator
            }

            package struct Option: Decodable, Equatable, Identifiable, Sendable {
                package var id: String { value }
                package let value: String
                package let title: String
                package let group: String?
            }

            package let id: String
            package let kind: Kind
            package let title: String?
            package let checkboxGroupTitle: String?
            package let placeholder: String?
            package let info: String?
            package let error: String?
            package let autoFocus: Bool?
            package let focusRequest: Int?
            package let resetRequest: Int?
            package let enableMarkdown: Bool?
            // A trial declaration seeds SecureField only. Native edits are never
            // stored in the generic value snapshot or the form cache.
            package struct SecureInput: Decodable, Equatable, Sendable {
                package let mount: Int
                package let seed: String
                package let controlled: Bool
            }
            package let secure: SecureInput?
            package let value: FieldValue?
            package let options: [Option]?
            package let date: DateField?
            package let link: String?
            package let linkText: String?
            package let observesChange: Bool
            package let observesBlur: Bool
            package let observesFocus: Bool?

            package struct FilePicker: Decodable, Equatable, Sendable {
                package let files: Bool
                package let directories: Bool
                package let multiple: Bool
            }
            package let filePicker: FilePicker?

            package var input: Bool {
                kind == .file ? filePicker != nil : ![.description, .separator].contains(kind)
            }
            package func resetsDraft(after previous: Self?) -> Bool {
                // A reused ID cannot carry pending edits or draft values across the secure-field boundary.
                if let previous, (previous.kind == .password) != (kind == .password) { return true }
                if let previous, previous.secure?.mount != secure?.mount { return true }
                guard let resetRequest else { return false }
                return (previous?.resetRequest ?? 0) < resetRequest
            }

            package var initial: FieldValue {
                if let secure { return .text(secure.seed) }
                return value ?? (kind == .checkbox ? .toggle(false) : [.tags, .file].contains(kind) ? .tags([]) : .text(""))
            }

            func accepts(_ value: FieldValue) -> Bool {
                switch (kind, value) {
                case (.checkbox, .toggle): return true
                case (.file, .tags(let ids)):
                    guard let filePicker else { return false }
                    return ids.count <= (filePicker.multiple ? 16 : 1) && Set(ids).count == ids.count
                        && ids.allSatisfy(MacOSReviewedFileSelection.isToken)
                case (.tags, .tags(let ids)):
                    return ids.count <= 16 && Set(ids).count == ids.count && ids.allSatisfy { id in
                        id.utf8.count <= 128 && options?.contains { $0.value == id } == true
                    }
                case (.dropdown, .text(let option)):
                    return option.isEmpty || options?.contains { $0.value == option } == true
                case (.date, .text(let text)): return date?.accepts(text) == true
                case (.text, .text(let text)), (.area, .text(let text)), (.password, .text(let text)):
                    return text.utf8.count <= (kind == .area ? 4096 : 1024)
                default: return false
                }
            }

            var valid: Bool {
                let choices = options ?? []
                return !id.isEmpty && id.utf8.count <= 96 && (title?.utf8.count ?? 0) <= 256
                    && (checkboxGroupTitle.map { kind == .checkbox && $0.utf8.count <= 256 } ?? true)
                    && (placeholder?.utf8.count ?? 0) <= 256 && (info?.utf8.count ?? 0) <= 4096
                    && (error?.utf8.count ?? 0) <= 1024 && (link?.utf8.count ?? 0) <= 2048
                    && (linkText?.utf8.count ?? 0) <= 256 && (![.password, .file].contains(kind) || value == nil)
                    && (secure.map { kind == .password && $0.mount > 0 && $0.seed.utf8.count <= 1024 } ?? true)
                    && (filePicker.map { kind == .file && ($0.files || $0.directories) } ?? true)
                    && (kind == .date ? date?.valid == true : date == nil)
                    && (focusRequest.map { input && (1...Int(Int32.max)).contains($0) } ?? true)
                    && (resetRequest.map { input && (1...Int(Int32.max)).contains($0) } ?? true)
                    && (enableMarkdown != true || kind == .area)
                    && (value.map(accepts) ?? true) && choices.count <= 80 && Set(choices.map(\.value)).count == choices.count
                    && choices.allSatisfy {
                        !$0.value.isEmpty && $0.value.utf8.count <= 128 && $0.title.utf8.count <= 256 && ($0.group?.utf8.count ?? 0) <= 256
                    }
            }
        }
        package struct LinkAccessory: Decodable, Equatable, Sendable {
            package let target: String
            package let text: String?
            var valid: Bool { target.utf8.count <= 2048 && (text?.utf8.count ?? 0) <= 256 }
        }
        package let fields: [Field]
        package let linkAccessory: LinkAccessory?
        func allowsSecureInputs(for launch: StoreGuestLaunchContext) -> Bool {
            #if KEYLANE_LOCAL_STORE_TEST
            if launch.isLocalTrialCommand && launch.mode == .view && launch.invocation.type == .userInitiated { return true }
            #endif
            return fields.allSatisfy { $0.secure == nil }
        }
        var valid: Bool {
            (linkAccessory?.valid ?? true) && fields.count <= 48 && Set(fields.map(\.id)).count == fields.count && fields.allSatisfy(\.valid)
        }
        func accepts(_ values: [String: FieldValue]) -> Bool {
            let input = fields.filter(\.input)
            return values.count == input.count && values.values.reduce(0, { $0 + $1.bytes }) <= 16 * 1024 && input.allSatisfy { field in values[field.id].map(field.accepts) == true }
        }
    }
}
