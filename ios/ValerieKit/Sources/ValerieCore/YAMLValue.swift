import Foundation
import Yams

/// A YAML value read leniently: scalars stay as text until something asks for a type.
public indirect enum YAMLValue: Sendable, Equatable {
    case null
    case scalar(String, quoted: Bool)
    case list([YAMLValue])
    case map([String: YAMLValue])

    public init(yaml: String) throws {
        self = try Yams.compose(yaml: yaml).map(YAMLValue.init(node:)) ?? .null
    }

    init(node: Yams.Node) {
        switch node {
        case .scalar(let s):
            let quoted = s.style == .doubleQuoted || s.style == .singleQuoted
            self = !quoted && ["", "~", "null", "Null", "NULL"].contains(s.string) ? .null : .scalar(s.string, quoted: quoted)
        case .sequence(let s):
            self = .list(s.map(YAMLValue.init(node:)))
        case .mapping(let m):
            var out: [String: YAMLValue] = [:]
            for (k, v) in m { if let key = k.scalar?.string { out[key] = YAMLValue(node: v) } }
            self = .map(out)
        case .alias:
            self = .null
        }
    }

    public subscript(_ key: String) -> YAMLValue {
        if case .map(let m) = self { return m[key] ?? .null }
        return .null
    }

    /// `config.at("mobile", "space", "name")`
    public func at(_ path: String...) -> YAMLValue { path.reduce(self) { $0[$1] } }

    public var string: String? { if case .scalar(let s, _) = self { return s }; return nil }
    public var double: Double? { string.flatMap(Double.init) }
    public var list: [YAMLValue]? { if case .list(let l) = self { return l }; return nil }
    public var map: [String: YAMLValue]? { if case .map(let m) = self { return m }; return nil }
    public var strings: [String]? { list?.compactMap(\.string) }
    public var bool: Bool? {
        guard case .scalar(let s, false) = self else { return nil }
        return switch s { case "true", "True", "TRUE": true; case "false", "False", "FALSE": false; default: nil }
    }

    /// The desktop's rule (`merge` in src/config.rs): maps merge key by key, everything else replaces.
    public func merging(_ over: YAMLValue) -> YAMLValue {
        guard case .map(var base) = self, case .map(let top) = over else { return over }
        for (k, v) in top {
            if let old = base[k], case .map = old, case .map = v { base[k] = old.merging(v) } else { base[k] = v }
        }
        return .map(base)
    }
}
