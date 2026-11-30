// Property tests for `SVGArcSpelling` (#382, 4acd408): CoreSVG misreads arcs
// whose flags run into the next number, so the decoder respells path data
// before CoreSVG sees it. SVG defines both spellings as the same drawing
// only if the respelling keeps every command, number and flag, in order.
//
// The generator builds a path as a list of tokens, then spells it as tightly
// or as loosely as the grammar allows, so the expected answer is known
// without a second parser: the same tokens, one space apart. A failure
// prints its seed and the path.

import Foundation
import Testing

@testable import TurboImageNuke

/// SplitMix64: seedable, and the same on every platform.
private struct Generator {
  var state: UInt64

  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
  mutating func integer(_ range: ClosedRange<Int>) -> Int {
    range.lowerBound + Int(next() % UInt64(range.count))
  }
  mutating func chance(_ percent: Int) -> Bool { integer(0...99) < percent }
  mutating func pick<T>(_ items: [T]) -> T { items[integer(0...items.count - 1)] }
}

private enum Token: Equatable {
  case command(String)
  case number(String)
  case flag(String)

  var text: String {
    switch self {
    case .command(let text), .number(let text), .flag(let text): return text
    }
  }
}

/// Path commands and how many numbers each segment takes. No `e`: it is not
/// a command, and the respelling refuses a stray one.
private let arities: [(letter: String, count: Int)] = [
  ("M", 2), ("L", 2), ("H", 1), ("V", 1), ("C", 6), ("S", 4), ("Q", 4), ("T", 2), ("A", 7),
  ("Z", 0),
]

/// A number in any spelling the grammar allows: "8", "-.5", "8.", "1.5e-2".
private func number(_ gen: inout Generator) -> String {
  let digits = { (gen: inout Generator) in String(gen.integer(0...gen.pick([9, 9, 250, 99999]))) }
  var text = gen.pick(["", "", "-", "+"])
  switch gen.integer(0...3) {
  case 0: text += digits(&gen)
  case 1: text += digits(&gen) + "." + digits(&gen)
  case 2: text += "." + digits(&gen)
  default: text += digits(&gen) + "."
  }
  if gen.chance(15) {
    text += gen.pick(["e", "E"]) + gen.pick(["", "-", "+"]) + String(gen.integer(0...12))
  }
  return text
}

/// A path that starts with a move. Arcs are common, and often repeated
/// under one letter, which is the shape that broke CoreSVG.
private func tokens(_ gen: inout Generator) -> [Token] {
  var out: [Token] = [
    .command(gen.pick(["M", "m"])), .number(number(&gen)), .number(number(&gen)),
  ]
  for _ in 0..<gen.integer(0...6) {
    let (letter, count) = gen.chance(50) ? ("A", 7) : gen.pick(arities)
    out.append(.command(gen.chance(50) ? letter : letter.lowercased()))
    guard count > 0 else { continue }
    for _ in 0..<gen.integer(1...4) {
      for argument in 0..<count {
        let isFlag = count == 7 && (argument == 3 || argument == 4)
        out.append(isFlag ? .flag(gen.pick(["0", "1"])) : .number(number(&gen)))
      }
    }
  }
  return out
}

/// `tokens` as path data, leaving out each separator the grammar lets it.
private func spell(_ tokens: [Token], _ gen: inout Generator) -> String {
  var path = gen.chance(10) ? " " : ""
  var previous: Token?
  for token in tokens {
    defer { previous = token }
    guard let before = previous else {
      path += token.text
      continue
    }
    let needed: Bool
    var comma = true
    switch (before, token) {
    case (.command, _), (_, .command):
      // Nothing is needed around a letter, and a comma is not allowed.
      needed = false
      comma = false
    case (.flag, _):
      // A flag is one digit, so whatever follows starts a new token.
      needed = false
    case (.number, .flag):
      needed = true
    case (.number(let first), .number(let second)):
      // A sign starts a new number; so does a point, once the number before
      // it has used its own point or is past its exponent.
      let closed = first.contains(".") || first.contains("e") || first.contains("E")
      needed =
        !(second.hasPrefix("-") || second.hasPrefix("+")
        || (second.hasPrefix(".") && closed))
    }
    if needed || gen.chance(30) {
      path += gen.pick(comma ? [" ", ",", "  ", " , ", "\n", "\t,"] : [" ", "  ", "\n"])
    }
    path += token.text
  }
  return path + (gen.chance(10) ? " " : "")
}

struct SVGArcSpellingPropertyTests {
  private static let seeds = (0..<2000).map { UInt64($0) &* 0x9E37_79B9_7F4A_7C15 &+ 1 }

  @Test func respellingKeepsEveryTokenInOrderOneSpaceApart() {
    for seed in Self.seeds {
      var gen = Generator(state: seed)
      let tokens = tokens(&gen)
      let path = spell(tokens, &gen)
      let expected = tokens.map(\.text).joined(separator: " ")

      let spaced = SVGArcSpelling.separated(path: path)
      guard spaced == expected else {
        Issue.record(
          "seed \(seed): \(path.debugDescription) -> \(spaced ?? "nil"), not \(expected)")
        return
      }
      // Already spelled out: nothing left to change.
      #expect(SVGArcSpelling.separated(path: expected) == expected, "seed \(seed)")
    }
  }

  /// Only `d` attributes that hold an arc are rewritten, and nothing around
  /// them: the caches keep the served bytes for everything else.
  @Test func onlyArcPathsChangeInADocument() {
    for seed in Self.seeds {
      var gen = Generator(state: seed)
      let first = tokens(&gen)
      let second = tokens(&gen)
      let quote = gen.pick(["\"", "'"])
      let document = { (paths: [String]) in
        "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 20 20\" id=\"a1 1 0 011 1\">"
          + paths.map { "<path fill=\"red\" d=\(quote)\($0)\(quote)/>" }.joined(separator: "\n")
          + "</svg>"
      }
      let served = [spell(first, &gen), spell(second, &gen)]
      let respelled = zip([first, second], served).map { tokens, path in
        let hasArc = tokens.contains(.command("A")) || tokens.contains(.command("a"))
        return hasArc ? tokens.map(\.text).joined(separator: " ") : path
      }

      let out = SVGArcSpelling.separated(Data(document(served).utf8))
      guard String(decoding: out, as: UTF8.self) == document(respelled) else {
        Issue.record("seed \(seed): \(document(served)) -> \(String(decoding: out, as: UTF8.self))")
        return
      }
    }
  }

  /// Path data is untrusted. Whatever arrives, the respelling answers nil
  /// (leave it for CoreSVG to judge) or a spelling it would not change
  /// again, and a document comes back whole.
  @Test func anyBytesAreRespelledStablyOrLeftAlone() {
    let alphabet = Array("aAmMzZlLeE0123456789.-+, \n\"'<>=d/#é")
    for seed in Self.seeds {
      var gen = Generator(state: seed)
      let text = String((0..<gen.integer(0...40)).map { _ in gen.pick(alphabet) })
      if let spaced = SVGArcSpelling.separated(path: text) {
        #expect(SVGArcSpelling.separated(path: spaced) == spaced, "seed \(seed): \(text)")
        // Spacing adds and removes separators only.
        let separators: Set<Character> = [" ", ",", "\t", "\n", "\r"]
        #expect(
          spaced.filter { !separators.contains($0) } == text.filter { !separators.contains($0) },
          "seed \(seed): \(text)")
      }
      let document = Data("<svg><path d=\"\(text)\"/></svg>".utf8)
      let out = SVGArcSpelling.separated(document)
      #expect(SVGArcSpelling.separated(out) == out, "seed \(seed): \(text)")
    }
  }
}
