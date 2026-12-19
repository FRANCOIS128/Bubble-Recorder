// Deterministic alignment tests. No Speech authorization or capture devices.
import Foundation

@main
enum VoiceTest {
    static func main() {
        var count = 0
        func check(_ script: String, at first: Int = 0, _ cases: [(String, Int?)]) {
            var matcher = ScriptAlignment(words: script.split(separator: " ").map(String.init), at: first)
            for (partial, expected) in cases {
                if partial == "<restart>" { matcher.newUtterance(); continue }
                let actual = matcher.consume(partial)
                count += 1
                precondition(expected == actual, "Alignment assertion \(count) expected \(String(describing: expected)), got \(String(describing: actual))")
            }
        }
        check("Welcome to our final project demo", [
            ("", nil), ("WELCOME!", 0), ("Welcome", nil), ("welcome to our", 2),
            ("Welcome to our finance", nil), ("Welcome to our final", 3),
            ("Welcome to", nil), ("Welcome to our final", nil),
            ("Welcome to our final project demo.", 5), ("demo", nil)
        ])
        check("Let's try it again and try it again today", [
            ("Let’s try it", 2), ("Let's try it", nil), ("Let's try it again", 3),
            ("Let's try it again and try", 5), ("Let's try it again and try it again", 7),
            ("Let's try it again and try it again today", 8)
        ])
        check("very very useful for this demo", [
            ("very", 0), ("very", nil), ("very very", 1), ("very very useful", 2),
            ("very very useful useful", nil), ("very very useful useful for this", 4)
        ])
        check("first slide second slide third slide", at: 2, [
            ("first slide", nil), ("second", 2), ("second slide", 3),
            ("<restart>", nil), ("third slide", 5)
        ])
        check("this is a short example about training the neural network model", [
            ("this is", 1), ("this is um", nil), ("this is um short", 3),
            ("this is um short neural network model", 10)
        ])
        check("Now we'll present 2 results from phase three", [
            ("Now we’ll present two", 3), ("Now we'll present 2 results from phase 3", 7)
        ])
        check("a short introduction leads to the first part of our live demonstration here", [
            ("a short", 1), ("the", nil), ("demonstration", nil),
            ("our live demonstration", 11), ("our live demonstration here", 12)
        ])
        check("Today we're just starting the software demo", [
            ("Today we're just", 2), ("<restart>", nil), ("unrelated noise", nil),
            ("starting the software", 5), ("starting the software demo", 6)
        ])
        check("alpha bravo charlie delta echo", [
            ("alpha bravo", 1), ("alpha bravo", nil), ("alpha bravo spelling", nil),
            ("alpha bravo charlie", 2), ("alpha bravo charlie delta echo", 4)
        ])
        check("U S teams scored 3 14 points", [
            ("U.S.", 1), ("U.S. teams scored 3.14", 5), ("U.S. teams scored 3.14 points.", 6)
        ])
        check("we can’t explain it all", [
            ("we can't", 1), ("we can’t explain", 2), ("we can’t explain it all", 4)
        ])
        let script = (1...700).map { "word\($0)" }
        var long = ScriptAlignment(words: script, at: 0)
        for n in 1...700 {
            let start = ((n-1) / 125)*125
            if n == start + 1 { long.newUtterance() }
            let final = script[start..<n].joined(separator: " ")
            precondition(long.consume(final) == n - 1 && long.consume(final) == nil)
        }
        print("PASS \(count) alignment cases and 700 cumulative partials across 6 utterances")
    }
}
