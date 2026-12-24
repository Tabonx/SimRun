// Asks the Swift runtime for conformances, prints what it says, and how long 1000 new types take, on stderr.
import CoreGraphics
import Foundation
import Shapes

extension Int: @retroactive Identifiable { public var id: Int { 2 } }
struct Here: Named { var name: String { "of the program" } }
class Cat: Animal { override var name: String { "subclass in the program" } }

func identify(_ value: Any) -> String {
  func id<T: Identifiable>(_ value: T) -> String { "\(value.id)" }
  return (value as? any Identifiable).map { id($0) } ?? "none"
}

let values: [Any] = [Point(), Side.left, Animal(), Dog(), Puppy(), Cat(), Here(), Box(Point()), Box(Box(Side.left)), Box(1), UserDefaults.standard,
                     CGPoint.zero, ComparisonResult.orderedSame, [1, 2], NSObject(), CGSize.zero, 1, "text", { 1 }, (1, 2), Int.self, Date()]
for value in values {
  print(type(of: value), (value as? Named)?.name ?? "-", value is Unused, value is Marked, value is any Hashable, value is any Error)
}
print("ids", identify(1), identify("text"), identify(2.5))
guard dlopen(CommandLine.arguments[1], RTLD_NOW) != nil else {
  fatalError(String(cString: dlerror()))
}
print("ids", identify(1), identify("text"), identify(2.5))
print("C enums", compare(.orderedSame, .orderedSame), AnyHashable(ComparisonResult.orderedSame) == AnyHashable(ComparisonResult.orderedAscending),
      type(of: ComparisonResult.orderedSame.rawValue))
print("error", (NSError(domain: "a", code: 1) as Any) is any Error, (CocoaError(.fileNoSuchFile) as Any) is any Error)

func wrap<T>(_ type: T.Type, _ left: Int) {
  if type is Unused.Type || type is Marked.Type {
    fatalError("\(type) conforms")
  }
  if left > 0 {
    wrap(Box<T>.self, left - 1)
  }
}
func types<T>(_ seed: T.Type) {
  wrap(Box<T>.self, 99)
}
let start = clock()
types(Int.self); types(String.self); types(Point.self); types(Side.self); types(Animal.self); types(Dog.self); types(Here.self); types(Date.self)
types(CGPoint.self); types(URL.self)
FileHandle.standardError.write("CPU \((clock() - start) / 1000) ms\n".data(using: .utf8)!)
