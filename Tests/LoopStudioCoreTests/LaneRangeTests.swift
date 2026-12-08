import Foundation
import Testing
@testable import LoopStudioCore

@Test func aLimitedTargetMapsItsWholeHeightToTheLimits() {
    let project = Project(name: "R")
    let tempo = project.automationTarget(ParameterAddress(node: project.master.id.rawValue, parameter: ParameterAddress.tempo))!
    let lane = tempo.limited(low: 70, high: 90)
    #expect(lane.min == 70 && lane.max == 90)
    #expect(lane.value(atPosition: 0) == 70 && lane.value(atPosition: 1) == 90)
    #expect(lane.value(atPosition: 0.4) == 78)
    #expect(lane.clamp(120) == 90, "a value outside the limits lands on them")
    // Limits outside the parameter's own range are cut to it; reversed limits are put in order.
    let wide = tempo.limited(low: 500, high: 1)
    #expect(wide.min == tempo.min && wide.max == tempo.max)
    #expect(tempo.limited(low: 80, high: 80) == tempo, "an empty range keeps the whole parameter")
}

@Test func laneRangesSurviveTheProjectFile() throws {
    var project = Project(name: "R")
    let address = ParameterAddress(node: project.master.id.rawValue, parameter: ParameterAddress.tempo)
    project.master.laneRanges = [LaneRange(target: address, low: 70, high: 90)]
    let data = try JSONEncoder().encode(project)
    let back = try JSONDecoder().decode(Project.self, from: data)
    #expect(back.master.laneRanges == [LaneRange(target: address, low: 70, high: 90)])
}
