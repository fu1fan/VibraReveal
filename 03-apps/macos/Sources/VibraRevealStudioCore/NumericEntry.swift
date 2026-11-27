import Foundation

/// Strict localized entry: no partial parses, grouping separators or nonfinite values.
public enum NumericEntry {
    public static func parse(_ text:String, integer:Bool=false, range:ClosedRange<Double>?=nil,
                             locale:Locale = .current) throws -> Double {
        let trimmed=text.trimmingCharacters(in:.whitespacesAndNewlines)
        let separator=locale.decimalSeparator ?? "."
        let normalized=separator == "." ? trimmed:trimmed.replacingOccurrences(of:separator,with:".")
        guard normalized.range(of:#"^[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)?$"#,options:.regularExpression) != nil,
              let value=Double(normalized),value.isFinite else { throw EntryError("请输入有限数字") }
        if integer {
            guard value.rounded()==value else { throw EntryError("请输入整数") }
            guard value>=Double(Int.min),value<Double(Int.max) else { throw EntryError("超出整数范围") }
        }
        if let range, !range.contains(value) { throw EntryError("范围 \(format(range.lowerBound,digits:0,locale:locale))–\(format(range.upperBound,digits:0,locale:locale))") }
        return value
    }
    public static func format(_ value:Double,digits:Int,locale:Locale = .current)->String {
        let fixed=String(format:"%.*f",min(12,max(0,digits)),value)
        // Float-backed gain values contain insignificant binary roundoff. Retain
        // meaningful extra precision rather than displaying e.g. 0.00 for 0.0049.
        let text: String
        if let rounded=Double(fixed),rounded==value || (Double(Float(value))==value && abs(rounded-value)<=abs(value)*6e-8) { text=fixed }
        else { text=Double(Float(value))==value ? String(Float(value)):String(value) }
        return text.replacingOccurrences(of:".",with:locale.decimalSeparator ?? ".")
    }
    public struct EntryError:Error,CustomStringConvertible {
        public let description:String
        public init(_ message:String){description=message}
    }
}
