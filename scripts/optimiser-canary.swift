// Shapes that Swift 6.3 and 6.4 get wrong in optimised builds (#1260).
// check-optimiser.rb builds this with the flags the apps are built with.
// Exits 1 (or crashes) when a result is lost. Not part of any target.

import Darwin

struct Row: Sendable { let number: Int; var titles: [String] }
struct Failed: Error {}

@inline(never) func load(_ number: Int) async throws -> Row {
    await Task.yield()
    if number > 900 { throw Failed() }
    return Row(number: number, titles: ["title"])
}

@inline(never) func name(_ number: Int) async -> String {
    await Task.yield()
    return number > 0 ? "a\(number)" : ""
}

/// Requests > Discover: every row came back under the first key.
@inline(never) func keysFromGroup() async -> Set<Int> {
    await withTaskGroup(of: (Int, Result<Row, Error>).self) { group in
        for number in 1...7 {
            group.addTask {
                do { return (number, .success(try await load(number))) } catch { return (number, .failure(error)) }
            }
        }
        var keys: Set<Int> = []
        for await (key, _) in group { keys.insert(key) }
        return keys
    }
}

/// A position, a value and an error, as the shared lists are looked up.
@inline(never) func positionsFromThrowingGroup() async throws -> Set<Int> {
    try await withThrowingTaskGroup(of: (Int, Row?, Error?).self) { group in
        for number in 1...7 {
            group.addTask {
                do { return (number, try await load(number), nil) } catch { return (number, nil, error) }
            }
        }
        var keys: Set<Int> = []
        for try await (key, _, _) in group { keys.insert(key) }
        return keys
    }
}

/// No tuple and no catch: a result replaced on one branch.
@inline(never) func namesFromTasks() async -> Set<String> {
    var names: Set<String> = []
    for number in 1...7 {
        names.insert(await Task { () async -> String in
            var found = await name(number)
            if found.isEmpty { found = "none" }
            return found
        }.value)
    }
    return names
}

@main struct Canary {
    static func main() async throws {
        let group = await keysFromGroup()
        let throwing = try await positionsFromThrowingGroup()
        print("task group: \(group.count) of 7; throwing group: \(throwing.count) of 7")
        guard group.count == 7, throwing.count == 7 else { exit(1) }
        let names = await namesFromTasks()
        print("tasks: \(names.count) of 7")
        guard names == Set((1...7).map { "a\($0)" }) else { exit(1) }
    }
}
