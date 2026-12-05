import XCTest
@testable import QModel

/// Issue #167: the lesson artifact's answer registers and textbook / informal answers, all optional.
final class AnswerRegistersDecodeTests: XCTestCase {
    private func exercise(_ extra: String) throws -> ExerciseArtifact {
        let json = "{\"type\":\"type_in\",\"scriptMode\":\"native\",\"prompt\":\"p\",\"answer\":[\"a\",\"b\",\"c\"]\(extra)}"
        return try JSONDecoder().decode(ExerciseArtifact.self, from: Data(json.utf8))
    }

    func testRegistersAndBothAnswersDecode() throws {
        let decoded = try exercise(",\"answerRegisters\":[\"formal\",null,\"informal\"],\"textbookAnswerIndex\":0,\"textbookAnswer\":\"a\",\"informalAnswerIndex\":2,\"informalAnswer\":\"c\",\"promptRegister\":\"formal\"")
        XCTAssertEqual(decoded.promptRegister, "formal")
        XCTAssertEqual(decoded.answerRegisters, ["formal", nil, "informal"])
        XCTAssertEqual(decoded.textbookAnswerIndex, 0)
        XCTAssertEqual(decoded.textbookAnswer, "a")
        XCTAssertEqual(decoded.informalAnswerIndex, 2)
        XCTAssertEqual(decoded.informalAnswer, "c")
    }

    func testExplicitNullsDecodeAsNil() throws {
        let decoded = try exercise(",\"answerRegisters\":null,\"textbookAnswerIndex\":null,\"textbookAnswer\":null,\"informalAnswerIndex\":null,\"informalAnswer\":null,\"promptRegister\":null")
        XCTAssertNil(decoded.promptRegister)
        XCTAssertNil(decoded.answerRegisters)
        XCTAssertNil(decoded.textbookAnswer)
        XCTAssertNil(decoded.informalAnswer)
    }

    func testOlderExerciseWithoutTheFieldsStillDecodes() throws {
        let decoded = try exercise("")
        XCTAssertNil(decoded.answerRegisters)
        XCTAssertNil(decoded.textbookAnswerIndex)
        XCTAssertNil(decoded.textbookAnswer)
        XCTAssertNil(decoded.informalAnswerIndex)
        XCTAssertNil(decoded.informalAnswer)
        XCTAssertNil(decoded.promptRegister)
    }

    func testAnUnknownRegisterValueStillDecodes() throws {
        let decoded = try exercise(",\"answerRegisters\":[\"literal\",\"archaic\"]")
        XCTAssertEqual(decoded.answerRegisters, ["literal", "archaic"])
        XCTAssertEqual(try exercise(",\"promptRegister\":\"archaic\"").promptRegister, "archaic")
    }

    func testRoundTripKeepsTheFields() throws {
        let original = ExerciseArtifact(type: .typeIn, scriptMode: .native, prompt: "p", answer: ["a", "b"], answerRegisters: ["formal", "informal"], textbookAnswerIndex: 0, textbookAnswer: "a", informalAnswerIndex: 1, informalAnswer: "b", promptRegister: "literal")
        let back = try JSONDecoder().decode(ExerciseArtifact.self, from: JSONEncoder().encode(original))
        XCTAssertEqual(back, original)
    }
}
