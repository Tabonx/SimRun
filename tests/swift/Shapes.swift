// A library with conformances of each kind the Swift compiler writes (tests/checks/conformances.sh).
import Foundation

public protocol Named { var name: String { get } }
public protocol Unused {}
public protocol Marked {}

public struct Point: Named { public init() {}; public var name: String { "struct" } }
public enum Side: Named { case left; public var name: String { "enum" } }
open class Animal: Named { public init() {}; open var name: String { "class" } }
public class Dog: Animal { override public var name: String { "subclass" } }
public class Puppy: Dog, Marked {}
public struct Box<T> { let value: T; public init(_ value: T) { self.value = value } }
extension Box: Named where T: Named { public var name: String { "box of \(value.name)" } }

extension UserDefaults: Named { public var name: String { "Objective-C class" } }   // by its name
extension CGPoint: Named { public var name: String { "C struct" } }
extension ComparisonResult: Named { public var name: String { "C enum" } }
extension Array: Named { public var name: String { "Array" } }   // a type of the shared cache

public func compare(_ a: ComparisonResult, _ b: ComparisonResult) -> Bool { AnyHashable(a) == AnyHashable(b) }
