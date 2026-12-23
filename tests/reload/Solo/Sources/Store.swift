import Observation

@Observable
class Store {
    var count = 0

    func increment() {
        count += 1
    }
}
