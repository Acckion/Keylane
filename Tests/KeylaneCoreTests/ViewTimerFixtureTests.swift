import Foundation
import Darwin
import XCTest
import os
@testable import KeylaneCore

final class ViewTimerFixtureTests: XCTestCase {
    func ticket(_ lease: OSAllocatedUnfairLock<Bool> = .init(initialState: true), grant: Bool = true, claim: Bool = true, mode: RaycastExtensionManifest.Mode = .view) throws -> StoreGuestRunTicket {
        let installation = StoreRuntimeBridge.Installation(id: UUID().uuidString, generation: 1)
        let provenance = StoreRuntimeBridge.Provenance(installation: installation, entry: "src/test.js", projectDigest: String(repeating:"a",count:64), runtimeDigest: String(repeating:"b",count:64))
        let receipt = StoreRuntimeBridge.Receipt(provenance: provenance, artifactDigest: String(repeating:"c",count:64))
        var context = StoreGuestLaunchContext(); context.mode = mode
        let t = StoreGuestRunTicket(id:UUID(),profileID:UUID(),installation:installation,receipt:receipt,commandID:"synthetic",capabilities:grant ? ["view.render",MacOSNoViewCapabilities.timers,"desktop.applications.read"] : ["view.render"],launchContext:context,macOSLease:lease,liveLease:{ lease.withLock { $0 } })
        if claim { XCTAssertTrue(t.consumeForStart()) }; return t
    }

    func testFractionalTimerDelayBounds() throws {
        typealias Op = MacOSReviewedViewSession.Detail.TimerOp
        let op = try JSONDecoder().decode(Op.self, from: Data(#"{"id":1,"delay":15.75}"#.utf8))
        XCTAssertEqual(op.delayNanoseconds, 15_750_000)
        XCTAssertEqual(Op(id: 1, delay: 10.0000001, cancel: nil).delayNanoseconds, 10_000_001)
        XCTAssertEqual(Op(id: 1, delay: 60000, cancel: nil).delayNanoseconds, 60_000_000_000)
        for invalid in [-0.1, 60000.01, Double.infinity, Double.nan] {
            XCTAssertNil(Op(id: 1, delay: invalid, cancel: nil).delayNanoseconds)
        }
    }

    func testActualHelperTimerAndDefaultDisabled() throws {
        let env = ProcessInfo.processInfo.environment
        guard let helper = env["TIMER_HELPER"], let on = env["TIMER_BUNDLE"], let off = env["TIMER_OFF_BUNDLE"] else { throw XCTSkip("synthetic timer fixture required") }
        for (path, enabled, expected) in [(on, true, "fired"), (off, false, "disabled")] {
            let source = try String(contentsOfFile: path, encoding: .utf8)
            let mailbox = MacOSReviewedViewSession.Mailbox(), process = MacOSOwnedHelperProcess()
            let frames = OSAllocatedUnfairLock(initialState: [String]())
            var launch = StoreGuestLaunchContext(); launch.mode = .view
            try MacOSReviewedViewSession.run(helper: URL(fileURLWithPath: helper), source: source, process: process,
                timeout: .seconds(3), capabilities: ["view.render", MacOSNoViewCapabilities.timers], launch: launch, timerTicket: enabled ? try ticket() : nil,
                mailbox: mailbox, isCurrent: { true }, publish: { detail, revision in
                    frames.withLock { $0.append(detail.markdown) }
                    if detail.markdown == expected { _ = mailbox.submit(.finish, revision: revision) }
                })
            let observed = frames.withLock { $0 }
            XCTAssertEqual(observed.last, expected)
            if enabled { XCTAssertEqual(observed, ["waiting", "fired"]) }
            else { XCTAssertEqual(observed, ["disabled"]) }
        }
    }
    func testRejectsNoViewRevokedAndUnapprovedOps() throws {
        guard let helper = ProcessInfo.processInfo.environment["TIMER_HELPER"] else { throw XCTSkip("fixture helper required") }
        let helperURL = URL(fileURLWithPath: helper)
        let forged = #"var __keylaneCommandExports={default:()=>({markdown:'',actions:[],timerOps:[{id:1,delay:10}]}),onEvent:()=>({markdown:'',actions:[]})};"#
        func run(_ launch: StoreGuestLaunchContext, _ enabled: Bool, _ current: Bool) throws {
            try MacOSReviewedViewSession.run(helper: helperURL, source: forged, process: MacOSOwnedHelperProcess(), timeout: .seconds(2), capabilities: ["view.render", MacOSNoViewCapabilities.timers], launch: launch, timerTicket: enabled ? try ticket() : nil, mailbox: .init(), isCurrent: { current }, publish: { _,_ in XCTFail("unexpected publish") })
        }
        XCTAssertThrowsError(try run(.init(), true, true))
        var view = StoreGuestLaunchContext(); view.mode = .view
        XCTAssertThrowsError(try run(view, true, false))
        for denied in [try ticket(grant:false), try ticket(claim:false)] {
            XCTAssertThrowsError(try MacOSReviewedViewSession.run(helper: helperURL, source: forged, process: MacOSOwnedHelperProcess(), timeout: .seconds(2), capabilities: ["view.render", MacOSNoViewCapabilities.timers], launch:view, timerTicket:denied, mailbox:.init(), isCurrent:{true}, publish:{_,_ in XCTFail("unapproved ticket") }))
        }
        XCTAssertThrowsError(try run(view, false, true))
    }
    func testRevocationAfterInitialFramePreventsTimerDelivery() throws {
        let env = ProcessInfo.processInfo.environment
        guard let helper = env["TIMER_HELPER"], let bundle = env["TIMER_BUNDLE"] else { throw XCTSkip("fixture required") }
        let source = try String(contentsOfFile: bundle, encoding: .utf8)
        let live = OSAllocatedUnfairLock(initialState: true), frames = OSAllocatedUnfairLock(initialState: [String]())
        let realTicket = try ticket(live)
        var launch = StoreGuestLaunchContext(); launch.mode = .view
        XCTAssertThrowsError(try MacOSReviewedViewSession.run(helper: URL(fileURLWithPath: helper), source: source,
            process: MacOSOwnedHelperProcess(), timeout: .seconds(2), capabilities: ["view.render", MacOSNoViewCapabilities.timers], launch: launch,
            timerTicket: realTicket, mailbox: .init(), isCurrent: { realTicket.isCurrent() }, publish: { detail, _ in
                frames.withLock { $0.append(detail.markdown) }; Thread.sleep(forTimeInterval: 0.08); live.withLock { $0 = false }
            }))
        XCTAssertEqual(frames.withLock { $0 }, ["waiting"])
    }
    func testRateLimitPreservesRequestedTimerOrder() throws {
        var now: UInt64 = 0
        var gate = ViewTimerGate(enabled: true, now: { now })
        for (id, delay) in [(1, 8.0), (2, 0), (3, 0.75), (4, 0.25), (5, 0)] {
            let op = MacOSReviewedViewSession.Detail.TimerOp(id: UInt32(id), delay: delay, cancel: nil)
            try gate.schedule(id: op.id, delayNanoseconds: XCTUnwrap(op.delayNanoseconds))
        }
        now = 9_999_999
        XCTAssertNil(try gate.peekDue(isCurrent: true, canAdvance: true, hostBusy: false))
        now += 1
        for id: UInt32 in [2, 5, 4, 3, 1] {
            let next = try XCTUnwrap(gate.peekDue(isCurrent: true, canAdvance: true, hostBusy: false))
            XCTAssertEqual(next.id, id)
            XCTAssertTrue(gate.consume(next))
        }
        XCTAssertEqual(gate.pendingCount, 0)
    }

    func testImmediateTimersShareOneCutoffPerPoll() throws {
        var clock: UInt64 = 0
        var gate = ViewTimerGate(enabled: true, now: {
            defer { if clock > 0 { clock += 1 } }
            return clock
        })
        for id in UInt32(1)...2 { try gate.schedule(id: id, delayNanoseconds: 0) }
        // Both become due at 10 ms. Reading once per dictionary entry
        // would admit the second visited timer during the first poll.
        clock = 9_999_999
        XCTAssertNil(try gate.peekDue(isCurrent: true, canAdvance: true, hostBusy: false))
        XCTAssertEqual(clock, 10_000_000)
        for id in UInt32(1)...2 {
            let due = try XCTUnwrap(gate.peekDue(isCurrent: true, canAdvance: true, hostBusy: false))
            XCTAssertEqual(due.id, id)
            XCTAssertTrue(gate.consume(due))
        }
        XCTAssertEqual(gate.pendingCount, 0)
    }

    func testIntervalKeepsPhaseAcrossDelayedRepliesAndSkipsMissedTicks() throws {
        let ms: UInt64 = 1_000_000
        var time: UInt64 = 0
        var gate = ViewTimerGate(enabled: true, now: { time })
        try gate.schedule(id: 1, delayNanoseconds: 50 * ms)
        for (delivery, reply, next) in [(50, 65, 100), (210, 220, 250), (250, 312, 322)] {
            time = UInt64(delivery) * ms
            let timer = try XCTUnwrap(gate.peekDue(isCurrent: true, canAdvance: true, hostBusy: false))
            XCTAssertTrue(gate.consume(timer))
            time = UInt64(reply) * ms
            try gate.schedule(id: 1, delayNanoseconds: 50 * ms)
            time = UInt64(next) * ms - 1
            XCTAssertNil(try gate.peekDue(isCurrent: true, canAdvance: true, hostBusy: false))
            time += 1
            XCTAssertEqual(try gate.peekDue(isCurrent: true, canAdvance: true, hostBusy: false)?.id, 1)
        }
        gate.cancel(id: 1)
        XCTAssertEqual(gate.pendingCount, 0)
    }

    func testGateLimitsAndPriority() throws {
        var now: UInt64 = 1_000_000_000
        var gate = ViewTimerGate(enabled: true, now: { now })
        for id in UInt32(1)...32 { try gate.schedule(id: id, delayNanoseconds: 0) }
        XCTAssertThrowsError(try gate.schedule(id: 33, delayNanoseconds: 0))
        XCTAssertNil(try gate.peekDue(isCurrent: true, canAdvance: true, hostBusy: false))
        now += 10_000_000
        XCTAssertNil(try gate.peekDue(isCurrent: true, canAdvance: true, hostBusy: true))
        XCTAssertNil(try gate.peekDue(isCurrent: true, canAdvance: false, hostBusy: false))
        for round in 0..<3 {
            for id in UInt32(1)...32 {
                let due = try XCTUnwrap(gate.peekDue(isCurrent: true, canAdvance: true, hostBusy: false))
                XCTAssertEqual(due.id,id); XCTAssertTrue(gate.consume(due)); XCTAssertFalse(gate.consume(due))
                if round < 2 { try gate.schedule(id: id, delayNanoseconds: 0) }
            }
            now += 10_000_000
        }
        XCTAssertThrowsError(try gate.schedule(id: 33, delayNanoseconds: 0))
    }
    func testFinishBeatsDueTimerAndOversizedOpsRejected() throws {
        let env = ProcessInfo.processInfo.environment
        guard let helper = env["TIMER_HELPER"], let bundle = env["TIMER_BUNDLE"] else { throw XCTSkip("fixture required") }
        let source = try String(contentsOfFile: bundle, encoding: .utf8), mailbox = MacOSReviewedViewSession.Mailbox()
        let frames = OSAllocatedUnfairLock(initialState: [String]())
        var launch = StoreGuestLaunchContext(); launch.mode = .view
        try MacOSReviewedViewSession.run(helper: URL(fileURLWithPath: helper), source: source,
            process: MacOSOwnedHelperProcess(), timeout: .seconds(2), capabilities: ["view.render", MacOSNoViewCapabilities.timers], launch: launch,
            timerTicket: try ticket(), mailbox: mailbox, isCurrent: { true }, publish: { detail, revision in
                frames.withLock { $0.append(detail.markdown) }; Thread.sleep(forTimeInterval: 0.08)
                XCTAssertTrue(mailbox.submit(.finish, revision: revision))
            })
        XCTAssertEqual(frames.withLock { $0 }, ["waiting"])
        let forged = #"var __keylaneCommandExports={default:()=>({markdown:'',actions:[],timerOps:Array.from({length:65},(_,i)=>({id:i+1,delay:10}))}),onEvent:()=>({markdown:'',actions:[]})};"#
        XCTAssertThrowsError(try MacOSReviewedViewSession.run(helper: URL(fileURLWithPath: helper), source: forged,
            process: MacOSOwnedHelperProcess(), timeout: .seconds(2), capabilities: ["view.render", MacOSNoViewCapabilities.timers], launch: launch,
            timerTicket: try ticket(), mailbox: .init(), isCurrent: { true }, publish: { _,_ in XCTFail("oversized frame published") }))
    }
    func testSevenNodeTimerOperationsAndAliases() throws {
        let env = ProcessInfo.processInfo.environment
        guard let helper = env["TIMER_HELPER"], let bundle = env["TIMER_7_BUNDLE"] else { throw XCTSkip("seven timer fixture required") }
        let source = try String(contentsOfFile: bundle, encoding: .utf8), mailbox = MacOSReviewedViewSession.Mailbox()
        let frames = OSAllocatedUnfairLock(initialState: [String]())
        var launch = StoreGuestLaunchContext(); launch.mode = .view
        try MacOSReviewedViewSession.run(helper: URL(fileURLWithPath: helper), source: source,
            process: MacOSOwnedHelperProcess(), timeout: .seconds(4), capabilities: ["view.render", MacOSNoViewCapabilities.timers], launch: launch,
            timerTicket: try ticket(), mailbox: mailbox, isCurrent: { true }, publish: { detail, revision in
                frames.withLock { $0.append(detail.markdown) }
                if detail.markdown == "seven-ok" { _ = mailbox.submit(.finish, revision: revision) }
            })
        let observed = frames.withLock { $0 }; XCTAssertEqual(observed.first, "waiting"); XCTAssertEqual(observed.last, "seven-ok")
    }
    func testActualViewIntervalStopsAtDeliveryBudget() throws {
        let env = ProcessInfo.processInfo.environment
        guard let helper = env["TIMER_HELPER"], let bundle = env["TIMER_BUDGET_BUNDLE"] else { throw XCTSkip("timer budget fixture required") }
        let source = try String(contentsOfFile: bundle, encoding: .utf8), frames = OSAllocatedUnfairLock(initialState: [String]())
        var launch = StoreGuestLaunchContext(); launch.mode = .view
        XCTAssertThrowsError(try MacOSReviewedViewSession.run(helper: URL(fileURLWithPath: helper), source: source,
            process: MacOSOwnedHelperProcess(), timeout: .seconds(12), capabilities: ["view.render", MacOSNoViewCapabilities.timers], launch: launch,
            timerTicket: try ticket(), mailbox: .init(), isCurrent: { true }, publish: { detail, _ in frames.withLock { $0.append(detail.markdown) } }))
        let observed = frames.withLock { $0 }
        XCTAssertEqual(observed.first, "0"); XCTAssertEqual(observed.count, 96); XCTAssertEqual(observed.last, "95")
    }
    func testSevenTimerImportsWithoutOptInFailClosed() throws {
        let env = ProcessInfo.processInfo.environment
        guard let helper = env["TIMER_HELPER"], let bundle = env["TIMER_7_BUNDLE"] else { throw XCTSkip("seven timer fixture required") }
        let source = try String(contentsOfFile: bundle, encoding: .utf8)
        var launch = StoreGuestLaunchContext(); launch.mode = .view
        XCTAssertThrowsError(try MacOSReviewedViewSession.run(helper: URL(fileURLWithPath: helper), source: source,
            process: MacOSOwnedHelperProcess(), timeout: .seconds(2), capabilities: ["view.render", MacOSNoViewCapabilities.timers], launch: launch,
            mailbox: .init(), isCurrent: { true }, publish: { _,_ in XCTFail("unauthorized timer view published") }))
    }
    func testCompletedBrokerDataBeatsOverdueTimer() throws {
        let env = ProcessInfo.processInfo.environment
        guard let helper = env["TIMER_HELPER"], let bundle = env["TIMER_RACE_BUNDLE"] else { throw XCTSkip("race fixture required") }
        let source = try String(contentsOfFile: bundle, encoding: .utf8), mailbox = MacOSReviewedViewSession.Mailbox()
        let frames = OSAllocatedUnfairLock(initialState: [String]()), t = try ticket()
        let broker = MacOSReviewedDataBroker(transport: nil, authorized: { false }); defer { broker.stop() }
        var launch = StoreGuestLaunchContext(); launch.mode = .view
        try MacOSReviewedViewSession.run(helper: URL(fileURLWithPath: helper), source: source, process: MacOSOwnedHelperProcess(),
            timeout: .seconds(3), capabilities: ["view.render", MacOSNoViewCapabilities.timers,"desktop.applications.read"],
            launch:launch, timerTicket:t, broker:broker, mailbox:mailbox, isCurrent:{t.isCurrent()}, publish: { detail, revision in
                frames.withLock { $0.append(detail.markdown) }
                if let requests = detail.dataRequests, !requests.isEmpty {
                    guard t.allowsEffect("desktop.applications.read") else { throw MacOSReviewedViewSession.Failure.retired }
                    try broker.accept(requests, desktop:{ .init(id:$0.id,status:200,headers:[:],body:Data("[]".utf8),url:"desktop") })
                    Thread.sleep(forTimeInterval:0.08)
                }
                if detail.markdown == "data>timer" { _ = mailbox.submit(.finish,revision:revision) }
            })
        XCTAssertEqual(frames.withLock { $0 }, ["waiting","data","data>timer"])
    }
    @MainActor func testTicketTimerPipeWriteOrderingAndFailures() throws {
        var descriptors:[Int32] = [0,0]; XCTAssertEqual(pipe(&descriptors),0)
        defer { close(descriptors[0]); close(descriptors[1]) }
        XCTAssertEqual(fcntl(descriptors[1],F_SETFL,O_NONBLOCK),0)
        XCTAssertEqual(fcntl(descriptors[1],F_SETNOSIGPIPE,1),0)
        let bytes=Data("timer\n".utf8), lease=OSAllocatedUnfairLock(initialState:true), t=try ticket(lease), process=MacOSOwnedHelperProcess()
        XCTAssertEqual(t.writeTimerFrame(fd:descriptors[1],bytes:bytes,process:process,deadline:.now + .seconds(30)),.sent)
        lease.withLock { $0 = false }
        var committed = 0
        XCTAssertThrowsError(try t.commitMacOSEffects(["view.render"]) { committed += 1 })
        XCTAssertEqual(committed, 0)
        XCTAssertEqual(t.writeTimerFrame(fd:descriptors[1],bytes:bytes,process:process,deadline:.now + .seconds(30)),.retired)
        var buffer=[UInt8](repeating:0,count:64)
        XCTAssertEqual(read(descriptors[0],&buffer,64),bytes.count)
        XCTAssertEqual(Data(buffer.prefix(bytes.count)),bytes)
        let revoked=OSAllocatedUnfairLock(initialState:true), second=try ticket(revoked)
        revoked.withLock { $0=false }
        XCTAssertEqual(second.writeTimerFrame(fd:descriptors[1],bytes:bytes,process:process,deadline:.now + .seconds(30)),.retired)
        XCTAssertEqual(try ticket(grant:false).writeTimerFrame(fd:descriptors[1],bytes:bytes,process:process,deadline:.now + .seconds(30)),.retired)
        XCTAssertEqual(try ticket(claim:false).writeTimerFrame(fd:descriptors[1],bytes:bytes,process:process,deadline:.now + .seconds(30)),.retired)
        XCTAssertEqual(StoreGuestRunTicket.classifyTimerWrite(count:1,expected:bytes.count,error:0),.failed)
        XCTAssertEqual(StoreGuestRunTicket.classifyTimerWrite(count:-1,expected:bytes.count,error:EINTR),.retry)
        let fill=[UInt8](repeating:1,count:1024)
        while fill.withUnsafeBytes({ Darwin.write(descriptors[1],$0.baseAddress!,$0.count) }) > 0 {}
        let live=try ticket()
        XCTAssertEqual(live.writeTimerFrame(fd:descriptors[1],bytes:bytes,process:process,deadline:.now + .seconds(30)),.retry)
        XCTAssertEqual(read(descriptors[0],&buffer,64),64)
        XCTAssertEqual(live.writeTimerFrame(fd:descriptors[1],bytes:bytes,process:process,deadline:.now + .seconds(30)),.sent)
        var large=Data(repeating:1,count:Int(fpathconf(descriptors[1],_PC_PIPE_BUF)));large.append(10)
        XCTAssertEqual(live.writeTimerFrame(fd:descriptors[1],bytes:large,process:process,deadline:.now + .seconds(30)),.failed)
        var closed:[Int32]=[0,0];XCTAssertEqual(pipe(&closed),0);XCTAssertEqual(fcntl(closed[1],F_SETFL,O_NONBLOCK),0);XCTAssertEqual(fcntl(closed[1],F_SETNOSIGPIPE,1),0)
        close(closed[0]);XCTAssertEqual(live.writeTimerFrame(fd:closed[1],bytes:bytes,process:process,deadline:.now + .seconds(30)),.failed);close(closed[1])
        process.cancel()
        XCTAssertEqual(live.writeTimerFrame(fd:descriptors[1],bytes:bytes,process:process,deadline:.now + .seconds(30)),.retired)
        let cancelledFirst=MacOSOwnedHelperProcess();cancelledFirst.cancel()
        XCTAssertEqual(live.writeTimerFrame(fd:descriptors[1],bytes:bytes,process:cancelledFirst,deadline:.now + .seconds(30)),.retired)
    }
    func testTicketTimerPipeConcurrentRevocationLinearizes() throws {
        for _ in 0..<64 {
            var fd:[Int32]=[0,0]; XCTAssertEqual(pipe(&fd),0); XCTAssertEqual(fcntl(fd[0],F_SETFL,O_NONBLOCK),0); XCTAssertEqual(fcntl(fd[1],F_SETFL,O_NONBLOCK),0)
            let readFD=fd[0], writeFD=fd[1], lease=OSAllocatedUnfairLock(initialState:true), t=try ticket(lease), process=MacOSOwnedHelperProcess()
            let outcome=OSAllocatedUnfairLock<StoreGuestRunTicket.TimerWriteResult?>(initialState:nil), start=DispatchSemaphore(value:0), group=DispatchGroup()
            group.enter(); DispatchQueue.global().async { start.wait(); let x=t.writeTimerFrame(fd:writeFD,bytes:Data("x\n".utf8),process:process,deadline:.now + .seconds(30)); outcome.withLock { $0=x }; group.leave() }
            group.enter(); DispatchQueue.global().async { start.wait(); lease.withLock { $0=false }; group.leave() }
            start.signal(); start.signal(); group.wait()
            let result=outcome.withLock { $0 }; var buf=[UInt8](repeating:0,count:4); let count=read(readFD,&buf,4)
            if result == .sent { XCTAssertEqual(count,2); XCTAssertEqual(Array(buf.prefix(2)),[120,10]) }
            else { XCTAssertEqual(result,.retired); XCTAssertEqual(count,-1); XCTAssertEqual(errno,EAGAIN) }
            XCTAssertEqual(t.writeTimerFrame(fd:writeFD,bytes:Data("x\n".utf8),process:process,deadline:.now + .seconds(30)),.retired)
            close(readFD); close(writeFD)
        }
    }
    func testTicketTimerPipeConcurrentCancelLinearizes() throws {
        for _ in 0..<64 {
            var fd:[Int32]=[0,0]; XCTAssertEqual(pipe(&fd),0); XCTAssertEqual(fcntl(fd[0],F_SETFL,O_NONBLOCK),0); XCTAssertEqual(fcntl(fd[1],F_SETFL,O_NONBLOCK),0)
            let readFD=fd[0], writeFD=fd[1], t=try ticket(), process=MacOSOwnedHelperProcess()
            let outcome=OSAllocatedUnfairLock<StoreGuestRunTicket.TimerWriteResult?>(initialState:nil), start=DispatchSemaphore(value:0), group=DispatchGroup()
            group.enter(); DispatchQueue.global().async { start.wait(); let x=t.writeTimerFrame(fd:writeFD,bytes:Data("x\n".utf8),process:process,deadline:.now + .seconds(30)); outcome.withLock { $0=x }; group.leave() }
            group.enter(); DispatchQueue.global().async { start.wait(); process.cancel(); group.leave() }
            start.signal(); start.signal(); group.wait()
            let result=outcome.withLock { $0 }; var buf=[UInt8](repeating:0,count:4); let count=read(readFD,&buf,4)
            if result == .sent { XCTAssertEqual(count,2); XCTAssertEqual(Array(buf.prefix(2)),[120,10]) }
            else { XCTAssertEqual(result,.retired); XCTAssertEqual(count,-1); XCTAssertEqual(errno,EAGAIN) }
            XCTAssertEqual(t.writeTimerFrame(fd:writeFD,bytes:Data("x\n".utf8),process:process,deadline:.now + .seconds(30)),.retired)
            close(readFD); close(writeFD)
        }
    }
    @MainActor func testEffectCommitCanCancelWithoutLockInversion() throws {
        for _ in 0..<64 {
            var fd:[Int32]=[0,0];XCTAssertEqual(pipe(&fd),0);XCTAssertEqual(fcntl(fd[1],F_SETFL,O_NONBLOCK),0)
            let writeFD=fd[1], lease=OSAllocatedUnfairLock(initialState:true), t=try ticket(lease), process=MacOSOwnedHelperProcess(), group=DispatchGroup()
            group.enter();DispatchQueue.global().async { _ = t.writeTimerFrame(fd:writeFD,bytes:Data("x\n".utf8),process:process,deadline:.now + .seconds(30));group.leave() }
            try t.commitMacOSEffects(["view.render"]) { process.cancel() }
            XCTAssertEqual(group.wait(timeout:.now()+2),.success)
            XCTAssertEqual(t.writeTimerFrame(fd:writeFD,bytes:Data("x\n".utf8),process:process,deadline:.now + .seconds(30)),.retired)
            close(fd[0]);close(fd[1])
        }
    }
    func testExpiredDeadlineRejectsGuardedWriteAndStoppedSession() throws {
        var fd:[Int32]=[0,0];XCTAssertEqual(pipe(&fd),0);defer {close(fd[0]);close(fd[1])}
        XCTAssertEqual(fcntl(fd[0],F_SETFL,O_NONBLOCK),0);XCTAssertEqual(fcntl(fd[1],F_SETFL,O_NONBLOCK),0)
        let ticket=try ticket(),process=MacOSOwnedHelperProcess()
        XCTAssertEqual(ticket.writeTimerFrame(fd:fd[1],bytes:Data("x\n".utf8),process:process,deadline:.now - .milliseconds(1)),.retired)
        var buffer=[UInt8](repeating:0,count:8);XCTAssertEqual(read(fd[0],&buffer,8),-1);XCTAssertEqual(errno,EAGAIN)
        let env=ProcessInfo.processInfo.environment
        guard let helper=env["TIMER_HELPER"],let bundle=env["TIMER_DEADLINE_BUNDLE"] else {throw XCTSkip("deadline fixture required")}
        let source=try String(contentsOfFile:bundle,encoding:.utf8),frames=OSAllocatedUnfairLock(initialState:[String]())
        var launch=StoreGuestLaunchContext();launch.mode = .view
        XCTAssertThrowsError(try MacOSReviewedViewSession.run(helper:URL(fileURLWithPath:helper),source:source,process:MacOSOwnedHelperProcess(),timeout:.milliseconds(100),capabilities:["view.render",MacOSNoViewCapabilities.timers],launch:launch,timerTicket:try self.ticket(),mailbox:.init(),isCurrent:{true},publish:{ detail,_ in frames.withLock { $0.append(detail.markdown) } }))
        XCTAssertFalse(frames.withLock { $0.contains("late") })
    }
    func testPendingTimerCannotWriteAfterPollCrossesDeadline() throws {
        let env=ProcessInfo.processInfo.environment
        guard let helper=env["TIMER_HELPER"],let bundle=env["TIMER_BUNDLE"] else {throw XCTSkip("timer fixture required")}
        let source=try String(contentsOfFile:bundle,encoding:.utf8),frames=OSAllocatedUnfairLock(initialState:[String]())
        var launch=StoreGuestLaunchContext();launch.mode = .view
        // The initial helper launch can exceed 300 ms under build load. Cross
        // the deadline inside the poll, after the first frame has been delivered.
        let sessionLimit = Duration.seconds(4)
        let polled = OSAllocatedUnfairLock(initialState: false)
        do {
            try MacOSReviewedViewSession.run(
                helper: URL(fileURLWithPath: helper), source: source, process: MacOSOwnedHelperProcess(),
                timeout: sessionLimit, capabilities: ["view.render", MacOSNoViewCapabilities.timers],
                launch: launch, timerTicket: try ticket(), mailbox: .init(), isCurrent: { true },
                canAdvance: { _ in
                    polled.withLock { $0 = true }
                    Thread.sleep(forTimeInterval: Double(sessionLimit.components.seconds) + 0.1)
                    return true
                }, publish: { detail, _ in frames.withLock { $0.append(detail.markdown) } })
            XCTFail("expired pending frame was sent")
        } catch MacOSExtensionRunAdmission.Failure.retired { }
        catch { XCTFail("expected guarded-write retirement, got \(error)") }
        XCTAssertTrue(polled.withLock { $0 })
        XCTAssertEqual(frames.withLock { $0 },["waiting"])
    }
    func testDriverSelectsOnlyConsumedLiveGrantedViewTicket() throws {
        let approved=try ticket(), selected=MacOSRestrictedNoViewDriver.viewTimerTicket(approved)
        XCTAssertTrue(selected === approved)
        XCTAssertNil(MacOSRestrictedNoViewDriver.viewTimerTicket(try ticket(grant:false)))
        XCTAssertNil(MacOSRestrictedNoViewDriver.viewTimerTicket(try ticket(claim:false)))
        XCTAssertNil(MacOSRestrictedNoViewDriver.viewTimerTicket(try ticket(mode:.menuBar)))
        XCTAssertNil(MacOSRestrictedNoViewDriver.viewTimerTicket(try ticket(mode:.noView)))
        let lease=OSAllocatedUnfairLock(initialState:true), revoked=try ticket(lease)
        lease.withLock { $0=false }
        XCTAssertNil(MacOSRestrictedNoViewDriver.viewTimerTicket(revoked))
    }
    func testAdmissionRejectsTimerMenuButPreservesUnrelatedViews() throws {
        let raw = #"{"author":"fixture","name":"timers","title":"Timers","commands":[{"name":"v","title":"View","mode":"view"},{"name":"m","title":"Menu","mode":"menu-bar"}]}"#
        let manifest = try RaycastExtensionManifest.readStoreManifest(Data(raw.utf8),files:["src/v.tsx","src/m.tsx"])
        let v=try XCTUnwrap(manifest.commands.first(where:{$0.mode == .view})),m=try XCTUnwrap(manifest.commands.first(where:{$0.mode == .menuBar}))
        XCTAssertTrue(MacOSExtensionRunAdmission.supports(command:v,manifest:manifest,capabilities:["view.render",MacOSNoViewCapabilities.timers]))
        XCTAssertFalse(MacOSExtensionRunAdmission.supports(command:m,manifest:manifest,capabilities:["view.render",MacOSNoViewCapabilities.timers]))
        XCTAssertTrue(MacOSExtensionRunAdmission.supports(command:m,manifest:manifest,capabilities:["view.render"]))
    }
}
