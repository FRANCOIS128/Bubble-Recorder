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
        // During a restart, only the newly spoken words belong to the
        // correction. A stale prefix or a single familiar word cannot rewind.
        let intro = "let us compare both networks our baseline achieved"
        check(intro + " good accuracy", [
            (intro, 7), (intro, nil), ("let us compare", nil), (intro, nil),
            (intro + " let", nil), (intro + " let us", nil),
            (intro + " let us compare", 2), (intro + " let us compare", nil),
            (intro + " let us compare both networks", 4),
            (intro + " let us compare both networks our baseline", 6)
        ])
        check("our research question comes first the method follows", [
            ("our research question comes first the method follows", 7),
            ("<restart>", nil), ("our research", nil), ("our research question", 2),
            ("our research question comes first", 4)
        ])
        let gap = (1...80).map { "point\($0)" }.joined(separator:" ")
        check("first we evaluate " + gap + " next we demonstrate the application", [
            ("first we evaluate", 2), ("first we evaluate next we", nil),
            ("first we evaluate next we demonstrate", 85),
            ("first we evaluate next we demonstrate the application", 87),
            ("<restart>", nil), ("first we evaluate", 2)
        ])
        // Resolve repeated wording only when its continuation is unique.
        check("welcome everyone " + gap + " the results show growth the results show decline", [
            ("welcome everyone", 1), ("welcome everyone the results show", nil),
            ("welcome everyone the results show decline", 89)
        ])
        check("our baseline model processes spectrograms before classification begins", [
            ("our baseline", 1), ("our baseline model processes", 3),
            ("our baseline model processes spectral grams", nil),
            ("our baseline model processes spectral grams before classification", 6),
            ("our baseline model processes spectral grams before classification", nil)
        ])
        // Two sentences may start identically. The next word disambiguates
        // a speaker correcting the previous sentence from a normal continuation.
        check("we compare both models we compare latency and speed", [
            ("we compare both models", 3), ("we compare both models we compare", 5),
            ("we compare both models we compare both", 2),
            ("we compare both models we compare both models", 3)
        ])
        // Recognizer segmentation can differ from the spelling on a slide.
        check("call the API once to identify a CNN", [
            ("call the", 1), ("call the A P I", 2),
            ("call the API once to identify a", 6), ("call the API once to identify a C.N.N.", 7)
        ])
        check("another start " + gap + " first we compare the classifiers", [
            ("another start", 1), ("another start first we um compare", 84)
        ])
        // Background speech containing only function words isn't a cue.
        check("welcome back " + gap + " this is the next demo", [
            ("welcome back", 1), ("welcome back this is the", nil),
            ("welcome back this is the next demo", 86)
        ])
        // A stray common word must not borrow evidence from a previous
        // correctly recognized phrase to skip over several unheard words.
        check("we can now compare random forest accuracy with our baseline", [
            ("we can now compare", 3), ("we can now compare with", nil),
            ("we can now compare random forest", 5)
        ])
        var segmented = ScriptAlignment(words: intro.split(separator: " ").map(String.init), at: 0)
        precondition(segmented.consume(intro, speechStart: 0, speechEnd: 3.7) == 7)
        precondition(segmented.consume("let us compare", speechStart: 0, speechEnd: 1.1) == nil)
        precondition(segmented.consume("", speechStart: nil, speechEnd: nil) == nil)
        precondition(segmented.consume("let us compare", speechStart: 5, speechEnd: 6.1) == 2)

        // The old fixed 50 s boundary cut across a spoken sentence. Prefer a
        // quiet gap and still renew on continuous speech before a full minute.
        var window = SpeechWindow(started: 100)
        window.lastSpeech = 149.8
        precondition(!window.shouldRenew(at: 150))
        precondition(window.shouldRenew(at: 152))
        window.lastSpeech = 153.9
        precondition(window.shouldRenew(at: 154))
        let silent = SpeechWindow(started: 155)
        precondition(!silent.shouldRenew(at: 156) && silent.shouldRenew(at: 200))
        let script = (1...700).map { "word\($0)" }
        var long = ScriptAlignment(words: script, at: 0)
        for n in 1...700 {
            let start = ((n-1) / 125)*125
            if n == start + 1 { long.newUtterance() }
            let final = script[start..<n].joined(separator: " ")
            precondition(long.consume(final) == n - 1 && long.consume(final) == nil)
        }
        print("PASS \(count) alignment cases, pause / renewal boundaries and 700 cumulative partials across 6 utterances")
    }
}
