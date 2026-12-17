import Foundation
import T3Protocol
import Testing
@testable import T3Store

/// `formatSelectedEffort` (threadExecution.test.ts at 6360, #57556) and the subagent hover card's effort.
@Suite struct SubagentEffort6360Tests {
    private func selection(_ id: String, _ value: String, instance: String = "pi", model: String = "pi-model") -> ModelSelection {
        ModelSelection(instanceId: ProviderInstanceId(instance), model: model, options: .array([.object(["id": .string(id), "value": .string(value)])]))
    }
    private let effort = ProviderOptionDescriptor(id: "effort", label: "Effort", type: .select,
                                                  options: [ProviderOptionChoice(id: "xhigh", label: "Extra High")])

    @Test func selectedEffortUsesThePickerLabelAndKeepsUnknownValues() {
        #expect(ThreadRelationships.selectedEffort(selection("effort", "xhigh"), descriptors: [effort]) == "Extra High")
        #expect(ThreadRelationships.selectedEffort(selection("effort", "legacy"), descriptors: [effort]) == "legacy")
        #expect(ThreadRelationships.selectedEffort(selection("thinking", "high")) == "high")
        #expect(ThreadRelationships.selectedEffort(selection("effort", ModelTraits.defaultVariantChoiceId)) == nil)
        #expect(ThreadRelationships.selectedEffort(nil) == nil)
    }

    @Test func subagentEffortNeedsTheSameModelAndInstance() {
        let pi = ServerProvider(instanceId: "pi", driver: "pi",
                                models: [ServerProviderModel(slug: "pi-model", name: "Pi Model", optionDescriptors: [effort])])
        let chosen = selection("effort", "xhigh")
        #expect(ThreadRelationships.subagentEffort(model: "pi-model", selection: chosen, providerInstanceId: "pi", providers: [pi]) == "Extra High")
        // A subagent that reports another model than its selection shows no effort.
        #expect(ThreadRelationships.subagentEffort(model: "other", selection: chosen, providerInstanceId: "pi", providers: [pi]) == nil)
        // Without a catalog the saved value shows as is.
        #expect(ThreadRelationships.subagentEffort(model: nil, selection: chosen, providerInstanceId: "pi", providers: []) == "xhigh")
    }
}
