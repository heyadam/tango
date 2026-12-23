import Testing
import simd
@testable import PaperEngine

/// The stand-ins WebAssembly runs scenes on give simd's answers.
@Suite struct PortableSIMDTests {
    private static let turns: [(Float, SIMD3<Float>)] = [
        (0, SIMD3(0, 1, 0)), (0.7, SIMD3(1, 0, 0)), (-2.4, simd_normalize(SIMD3(1, 2, -3))),
        (.pi, SIMD3(1, 0, 0)), (3.1, SIMD3(0, 1, 0)), (-3.1, SIMD3(0, 0, 1)),
    ]

    private func close(_ a: PortableMatrix, _ b: simd_float4x4, _ tolerance: Float = 1e-5) -> Bool {
        (0..<4).allSatisfy { simd_reduce_max(abs(a[$0] - b[$0])) <= tolerance }
    }

    private func pair(_ rows: [SIMD4<Float>]) -> (PortableMatrix, simd_float4x4) {
        (PortableMatrix(rows: rows), simd_float4x4(rows: rows))
    }

    @Test func matricesMultiplyTurnOverAndUndo() {
        let (a, realA) = pair([SIMD4(2, -1, 0.5, 3), SIMD4(0.25, 1.5, 4, -2), SIMD4(-3, 0.75, 1, 0.5), SIMD4(0, 0.1, -0.2, 1)])
        let (b, realB) = pair([SIMD4(1, 2, 3, 4), SIMD4(0, 1, -1, 2), SIMD4(5, 0, 2, 0), SIMD4(0, 0, 0, 1)])
        let v = SIMD4<Float>(0.3, -2, 1.5, 1)
        #expect(close(a, realA) && close(a * b, realA * realB))
        #expect(close(a.transpose, realA.transpose))
        #expect(close(a.inverse, realA.inverse) && close(b.inverse, realB.inverse))
        #expect(abs(a.determinant - realA.determinant) < 1e-4 && abs(b.determinant - realB.determinant) < 1e-4)
        #expect(simd_length(a * v - realA * v) < 1e-5)
        #expect(close(PortableMatrix(diagonal: v), simd_float4x4(diagonal: v)))
        #expect(!PortableMatrix(diagonal: SIMD4(1, 1, 0, 1)).inverse[0].x.isFinite)
    }

    @Test func quaternionsTurnAndBlend() {
        for (angle, axis) in Self.turns {
            let q = PortableQuaternion(angle: angle, axis: axis), real = simd_quatf(angle: angle, axis: axis)
            #expect(close(PortableMatrix(q), simd_float4x4(real)))
            // A matrix's quaternion may come out negated, which is the same turn.
            #expect(close(PortableMatrix(PortableQuaternion(PortableMatrix(q))), simd_float4x4(real)), "\(angle) \(axis)")
            for (otherAngle, otherAxis) in Self.turns {
                let p = PortableQuaternion(angle: otherAngle, axis: otherAxis), realP = simd_quatf(angle: otherAngle, axis: otherAxis)
                #expect(close(PortableMatrix(q * p), simd_float4x4(real * realP)))
                // Half a turn apart there is no one short way.
                guard abs(simd_dot(real.vector, realP.vector)) > 0.01 else { continue }
                #expect(close(PortableMatrix(.slerp(q, p, 0.3)), simd_float4x4(simd_slerp(real, realP, 0.3)), 1e-4), "\(angle) \(otherAngle)")
            }
        }
        let axis = simd_normalize(SIMD3<Double>(1, -2, 0.5)), v = SIMD3<Double>(3, 1, -4)
        #expect(simd_length(PortableQuaternion(angle: 1.1, axis: axis).act(v) - simd_quatd(angle: 1.1, axis: axis).act(v)) < 1e-12)
    }
}
