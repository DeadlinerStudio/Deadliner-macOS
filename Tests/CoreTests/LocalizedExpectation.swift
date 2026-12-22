import Foundation

/// Expected copy is specified independently for both languages. Never look up the product's translation here.
func localizedExpectation<T>(_ chinese: T, _ english: T) -> T {
    Bundle.main.preferredLocalizations.first?.hasPrefix("en") == true ? english : chinese
}
