import Foundation
import XCTest
@testable import FuYaoKit

final class PointerMotionTests: XCTestCase {
    let home = CGPoint(x:620,y:824), field = CGPoint(x:31,y:74), save = CGPoint(x:1260,y:59)

    func testMovingAgainDuringTheReturnNeverJumpsHome() throws {
        var state = PointerMotion()
        let first = UUID(), second = UUID()
        let out = state.move(first, from:home, presented:nil, to:save, width:26, pace:.even,
                             reversible:false, still:false, now:1)
        XCTAssertEqual(out.wait,0.3)
        let back = try XCTUnwrap(state.depart(presented:nil, home:home, now:2))
        let tick = 2 + back.duration * 0.33
        let position = back.glide.at(0.33)
        XCTAssertGreaterThan(hypot(position.x-home.x,position.y-home.y),600)
        let redirected = state.move(second, from:home, presented:nil, to:field, width:26, pace:.even,
                                    reversible:true, still:false, now:tick)
        XCTAssertEqual(redirected.glide.from.x,position.x,accuracy:0.0001)
        XCTAssertEqual(redirected.glide.from.y,position.y,accuracy:0.0001)
        XCTAssertEqual(redirected.wait,0)
        XCTAssertEqual(state.response(to:first,verified:true,now:tick),.ignore)
        XCTAssertEqual(state.response(to:second,verified:false,now:tick),.dismiss)
        XCTAssertEqual(state.response(to:second,verified:true,now:tick),.ignore)
    }

    func testMatchingFeedbackIsOneUseAndCanNeverPrecedeThePointer() {
        var state = PointerMotion()
        for pace in Pace.allCases {
            for still in [false,true] {
                for reversible in [false,true] {
                    let id = UUID()
                    state = PointerMotion()
                    let move = state.move(id, from:home, presented:nil, to:field, width:26,
                                          pace:pace, reversible:reversible, still:still, now:0)
                    let shouldWait = !still && (pace == .calm || (pace == .even && !reversible))
                    XCTAssertEqual(move.wait,shouldWait ? move.duration : 0)
                    XCTAssertEqual(move.duration == 0,still)
                    XCTAssertEqual(state.response(to:UUID(),verified:true,now:0),.ignore)
                    XCTAssertEqual(state.response(to:id,verified:true,now:0),.mark(after:move.duration))
                    XCTAssertEqual(state.response(to:id,verified:true,now:0.01),.ignore)
                }
            }
        }
        let id = UUID()
        _ = state.move(id, from:home, presented:save, to:field, width:30, pace:.fast,
                       reversible:false, still:false, now:7)
        XCTAssertEqual(state.response(to:id,verified:true,now:12),.mark(after:0))
    }

    func testRetargetBeforeTheFirstRefreshAndAfterTheFirstRefresh() {
        var motion = PointerMotion()
        let a = UUID(), b = UUID()
        _ = motion.move(a, from:home, presented:nil, to:field, width:20, pace:.even,
                        reversible:false, still:false, now:0)
        let immediate = motion.move(b, from:home, presented:nil, to:save, width:20, pace:.fast,
                                    reversible:false, still:false, now:0)
        XCTAssertEqual(immediate.glide.from,home)
        let shown = CGPoint(x:814.5,y:237.2)
        let change = motion.move(UUID(), from:home, presented:shown, to:field, width:28, pace:.even,
                                 reversible:false, still:false, now:0.08)
        XCTAssertEqual(change.glide.from,shown)
        XCTAssertEqual(motion.response(to:b,verified:false,now:0.1),.ignore)
        XCTAssertEqual(change.glide.at(1),field)
    }
}

extension PointerMotionTests {
    func testContinuousTurnsWithBoundedMomentumAndNoAnimationBacklog() throws {
        var track = PointerMotion()
        var last: PointerMotion.Flight?
        var time = 0.0
        for i in 0..<600 {
            let goal = CGPoint(x:Double((i*431)%1439),y:Double((i*283)%899))
            let next = track.move(UUID(), from:home, presented:nil, to:goal, width:26, pace:.even,
                                  reversible:false, still:false, now:time)
            let path = next.glide
            XCTAssertTrue((0...0.3).contains(next.duration))
            let start = path.at(0)
            if let last, last.duration > 0 {
                let phase = (time - last.began) / last.duration
                XCTAssertEqual(start,last.glide.at(phase))
                let before = last.glide.velocity(at:phase), after = path.velocity(at:0)
                if next.duration > 0 {
                    XCTAssertEqual(before.x,after.x,accuracy:0.000001)
                    XCTAssertEqual(before.y,after.y,accuracy:0.000001)
                }
            }
            let frames = path.samples(fps:120)
            XCTAssertEqual(frames.first,start)
            XCTAssertEqual(frames.last,goal)
            XCTAssertEqual(path.velocity(at:1),.zero)
            XCTAssertLessThanOrEqual(frames.count,37)
            let base = Glide(from:start,to:goal,width:26,pace:.even)
            for j in frames.indices {
                let noInertia = base.at(Double(j)/Double(frames.count-1))
                XCTAssertLessThanOrEqual(hypot(frames[j].x-noInertia.x,frames[j].y-noInertia.y),40.01)
            }
            last = next
            time += Double(i%9+1)/120
        }
        let stop = try XCTUnwrap(last)
        XCTAssertEqual(stop.glide.at(2),stop.glide.to)
        XCTAssertEqual(stop.glide.at(-1),stop.glide.from)
        XCTAssertLessThanOrEqual(stop.glide.samples(fps:.infinity).count,73)
    }

    func testCaptionsStayOnTheirOwnDisplayAndAvoidTheTarget() {
        let size = CGSize(width:165,height:22)
        for screen in [CGRect(x:0,y:0,width:1440,height:900),CGRect(x:-1550,y:-547,width:1512,height:982)] {
            for x in [screen.minX+12, screen.midX, screen.maxX-12] {
                for y in [screen.minY+12, screen.midY, screen.maxY-12] {
                    let tip = CGPoint(x:x,y:y)
                    let box = CGRect(x:x-48,y:y-15,width:96,height:30)
                    let value = PointerLabel.frame(size:size, tip:tip, target:box, screen:screen)
                    guard let rect = value else { return XCTFail("no label at \(tip)") }
                    XCTAssertTrue(screen.insetBy(dx:6,dy:6).contains(rect))
                    XCTAssertFalse(rect.intersects(box.insetBy(dx:-5,dy:-5)))
                    XCTAssertFalse(rect.intersects(CGRect(x:x-2,y:y-32,width:34,height:34)))
                }
            }
        }
        let tiny = CGRect(x:0,y:0,width:110,height:60)
        XCTAssertNil(PointerLabel.frame(size:size,tip:.zero,target:nil,screen:tiny))
        XCTAssertNil(PointerLabel.frame(size:.zero,tip:.zero,target:tiny,screen:tiny))
    }
}

extension PointerMotionTests {
    func testSelectScreenByCaretTipIncludingNegativeAndStackedCoordinates() throws {
        let l = CGRect(x:-1000,y:-124,width:1000,height:768)
        let r = CGRect(x:0,y:0,width:1440,height:900)
        let upper = CGRect(x:0,y:900,width:1200,height:1000)
        let displays = [l,r,upper]
        let spanning = CGRect(x:-100,y:400,width:600,height:32)
        XCTAssertTrue(r.contains(CGPoint(x:spanning.midX,y:spanning.midY)))
        let write = try XCTUnwrap(PointerPlacement(rect:spanning, typing:true, displays:displays))
        XCTAssertEqual(write.display,0)
        XCTAssertEqual(write.aim,CGPoint(x:926,y:540))
        XCTAssertEqual(write.box,CGRect(x:900,y:524,width:100,height:32))
        XCTAssertEqual(PointerPlacement(rect:spanning,typing:false,displays:displays)?.display,1)
        XCTAssertEqual(PointerPlacement(rect:CGRect(x:20,y:1060,width:500,height:120),typing:true,displays:displays)?.aim,
                       CGPoint(x:46,y:220))
        XCTAssertNil(PointerPlacement(rect:.null,typing:true,displays:displays))
        XCTAssertNil(PointerPlacement(rect:CGRect(x:9300,y:-400,width:64,height:22),typing:true,displays:displays))
        XCTAssertNil(PointerPlacement(rect:spanning,typing:false,displays:[]))
    }
}

extension PointerMotionTests {
    func testKeepArcAndArrowInsideTheOverlayAtEveryEdge() {
        let screen = CGRect(x:0,y:0,width:1440,height:900)
        let corners = [CGPoint(x:4,y:4),CGPoint(x:1436,y:4),
                       CGPoint(x:1436,y:896),CGPoint(x:4,y:896)]
        for point in corners {
            let arrow = PointerArrow(tip:point,screen:screen)
            XCTAssertTrue(screen.contains(arrow.frame))
            let label = PointerLabel.frame(size:CGSize(width:88,height:22),tip:point,target:nil,screen:screen)
            XCTAssertFalse(arrow.frame.intersects(label ?? .infinite))
            for end in corners {
                for v in [CGPoint.zero,CGPoint(x:4500,y:2400),CGPoint(x:-4800,y:-4300)] {
                    let g = Glide(from:point,to:end,width:25,pace:.even,velocity:v,screen:screen)
                    XCTAssertTrue(g.samples().allSatisfy { screen.contains($0) })
                }
            }
        }
    }
}
