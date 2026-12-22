import Foundation

extension URLComponents {
    /// `queryItems` leaves a `+` in a value as it is, and servers read that as
    /// a space: a search for "Love + War" arrived as "Love   War". Spaces are
    /// written %20 there, so any `+` left is one the value contains.
    mutating func encodePlusSigns() {
        percentEncodedQuery = percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    }
}
