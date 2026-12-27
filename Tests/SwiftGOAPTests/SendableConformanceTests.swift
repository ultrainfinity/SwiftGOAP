import XCTest
@testable import SwiftGOAP

/// Sendable conformance is enforced at compile time. The body of this test
/// exists so the file participates in the build — if any public type loses
/// its Sendable conformance, this file stops compiling and the test target
/// fails to build.
final class SendableConformanceTests: XCTestCase {
    func testPublicTypesAreSendable() {
        requireSendable(BooleanWorldState.self)
        requireSendable(RichWorldState<MixedFact>.self)
        requireSendable(StateValue.self)
        requireSendable(StateCondition.self)
        requireSendable(StateEffect.self)
        requireSendable(FactKind.self)
        requireSendable(RichSchema<MixedFact>.self)
        requireSendable(RichConditions<MixedFact>.self)
        requireSendable(RichEffects<MixedFact>.self)
        requireSendable(GOAPGoal<BooleanWorldState>.self)
        requireSendable(GOAPGoal<RichWorldState<MixedFact>>.self)
        requireSendable(GOAPPlanner<BooleanWorldState>.self)
        requireSendable(GOAPPlanner<RichWorldState<MixedFact>>.self)
        requireSendable(BasicAction<BooleanWorldState>.self)
        requireSendable(BasicAction<RichWorldState<MixedFact>>.self)
        requireSendable(GOAPPlan<BasicAction<BooleanWorldState>>.self)
        requireSendable(GOAPPlan<BasicAction<RichWorldState<MixedFact>>>.self)
        requireSendable(GOAPSubPlanner<BasicAction<BooleanWorldState>>.self)
        requireSendable(GOAPSubPlanner<BasicAction<RichWorldState<MixedFact>>>.self)
        requireSendable(GOAPTask<BasicAction<BooleanWorldState>>.self)
        requireSendable(GOAPTask<BasicAction<RichWorldState<MixedFact>>>.self)
        requireSendable(GOAPHierarchicalPlan<BasicAction<BooleanWorldState>>.self)
        requireSendable(GOAPHierarchicalPlan<BasicAction<RichWorldState<MixedFact>>>.self)
        requireSendable(GOAPHierarchyError.self)
        requireSendable(PriorityQueue<Int>.self)
        requireSendable(GOAPHierarchyRecovery.self)
        requireSendable(GOAPSubPlanCache<BasicAction<BooleanWorldState>>.self)
        requireSendable(GOAPSubPlanCache<BasicAction<RichWorldState<MixedFact>>>.self)
        requireSendable(GOAPSubPlanCache<BasicAction<BooleanWorldState>>.Statistics.self)
        requireSendable(GOAPSearchFailure.self)
        requireSendable(GOAPSearchStatistics.self)
        requireSendable(GOAPSearchReport<BasicAction<BooleanWorldState>>.self)
        requireSendable(GOAPSearchReport<BasicAction<RichWorldState<MixedFact>>>.self)
        requireSendable(GOAPAgent<BasicAction<BooleanWorldState>>.self)
        requireSendable(GOAPAgent<BasicAction<RichWorldState<MixedFact>>>.self)
        requireSendable(GOAPAgent<GOAPTask<BasicAction<BooleanWorldState>>>.self)
        requireSendable(GOAPAgentUpdate<BasicAction<BooleanWorldState>>.self)
        requireSendable(GOAPActionEnd<BasicAction<BooleanWorldState>>.self)
        requireSendable(GOAPActionEndReason.self)
        requireSendable(GOAPAgentStatus.self)
        requireSendable(GOAPSearchTrigger.self)
        requireSendable(GOAPAgentPolicy.self)
        requireSendable(GOAPAgentDiagnostics<BasicAction<BooleanWorldState>>.self)
        requireSendable(GOAPGoalFailure<BasicAction<BooleanWorldState>>.self)
        requireSendable(GOAPActionBan.self)
        requireSendable(GOAPPlanPriority.self)
        requireSendable(GOAPPlanWorker.self)
        requireSendable(GOAPPlanScheduler<Int, GOAPSearchReport<BasicAction<BooleanWorldState>>>.self)
        requireSendable(GOAPPlanScheduler<String, GOAPAgentTurn<BasicAction<BooleanWorldState>>>.Completed.self)
        requireSendable(GOAPPlanScheduler<String, Int>.Statistics.self)
        requireSendable(GOAPAgentTurn<BasicAction<BooleanWorldState>>.self)
        requireSendable(GOAPAgentTurn<BasicAction<RichWorldState<MixedFact>>>.self)
    }

    private func requireSendable<T: Sendable>(_: T.Type) {}
}
