import CoreGraphics
// Compile with Packages/BoazKit/Sources/BoazKit/Model/DuoPosturePolicy.swift; no browser, UI, or wall-clock sleeps.
import Foundation

let slow = DuoPostureGate.Sample(isPartiallyOpen: true, hasFold: true, angle: 90)
let moved = DuoPostureGate.Sample(isPartiallyOpen: true, hasFold: true, angle: 105)
let flat = DuoPostureGate.Sample(isPartiallyOpen: false, hasFold: true, angle: 180)
let noFold = DuoPostureGate.Sample(isPartiallyOpen: true, hasFold: false, angle: 90)

var gate = DuoPostureGate()
precondition(gate.observe(slow, at: .zero) == .seconds(2))
precondition(!gate.canEnter(for: slow, deadline: .seconds(2), at: .milliseconds(1999)))
precondition(gate.canEnter(for: slow, deadline: .seconds(2), at: .seconds(2)))
precondition(gate.observe(moved, at: .seconds(1)) == .seconds(3))
precondition(gate.observe(moved, at: .seconds(2)) == .seconds(3))
precondition(!gate.canEnter(for: slow, deadline: .seconds(2), at: .seconds(2)))
precondition(!gate.canEnter(for: moved, deadline: .seconds(3), at: .milliseconds(2999)))
precondition(gate.canEnter(for: moved, deadline: .seconds(3), at: .seconds(3)))
precondition(gate.observe(slow, at: .seconds(4)) == .seconds(6))
precondition(!gate.canEnter(for: slow, deadline: .seconds(2), at: .seconds(6)))
precondition(gate.observe(flat, at: .seconds(5)) == nil)
precondition(!gate.canEnter(for: slow, deadline: .seconds(6), at: .seconds(6)))
precondition(gate.observe(noFold, at: .seconds(7)) == nil)

let bounds = CGRect(x: 10, y: 20, width: 600, height: 500)
let vertical = CGRect(x: 240, y: 20, width: 20, height: 500)
let horizontal = CGRect(x: 10, y: 300, width: 600, height: 10)
let columns = DuoPaneGeometry.frames(in: bounds, fold: vertical)!
precondition(columns.leading.size == columns.trailing.size)
precondition(columns.leading.maxX == vertical.minX && columns.trailing.minX == vertical.maxX)
let rows = DuoPaneGeometry.frames(in: bounds, fold: horizontal)!
precondition(rows.leading.size == rows.trailing.size)
precondition(rows.leading.maxY == horizontal.minY && rows.trailing.minY == horizontal.maxY)
precondition(DuoPaneGeometry.frames(in: .zero, fold: vertical) == nil)
precondition(DuoPaneGeometry.frames(in: bounds, fold: vertical.offsetBy(dx: 700, dy: 0)) == nil)
print("Duo posture policy: 19 checks passed")
