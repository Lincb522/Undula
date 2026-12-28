import Foundation
import XCTest

@testable import Qifu

final class BuildInsightsTests: XCTestCase {
    private func row(
        _ id: Int, _ duration: Double? = 10, status: String = "成功",
        warnings: Int? = 2, errors: Int? = 0, project: String = "Demo", scheme: String = "Demo",
        root: String = "Demo-001", testing: Bool = false, action: String = "构建", configuration: String = "Release"
    ) -> BuildRecord {
        BuildRecord(
            id: URL(fileURLWithPath: "/fixtures/\(root)/Logs/Build/\(id).xcactivitylog"), project: project,
            scheme: scheme, testing: testing,
            date: Date(timeIntervalSinceReferenceDate: Double(id) * 100), duration: duration, warnings: warnings,
            errors: errors, failures: nil, status: status, action: action, configuration: configuration)
    }

    func testManifestDateIsStartAndActivityUsesConfiguration() throws {
        let dir = URL(fileURLWithPath: "/fixtures/Logs/Build")
        var fields: [String: Any] = [
            "fileName": "A.xcactivitylog", "schemeIdentifier-containerName": "Demo project",
            "schemeIdentifier-schemeName": "Demo", "timeStartedRecording": 100.25,
            "timeStoppedRecording": 104.50, "primaryObservable": ["highLevelStatus": "S"],
            "signature": "Building project Demo with scheme Demo and configuration Release",
        ]
        let log = try XCTUnwrap(BuildHistory.parse(fields, directory: dir, testing: false))
        XCTAssertEqual(log.timeRange?.lowerBound.timeIntervalSinceReferenceDate, 100.25)
        XCTAssertEqual(log.timeRange?.upperBound.timeIntervalSinceReferenceDate, 104.50)
        XCTAssertEqual(log.configuration, "Release")
        XCTAssertNil(log.warnings)
        fields["signature"] = "Testing project Demo with scheme Demo"
        fields["timeStoppedRecording"] = 100.25
        let testBuild = try XCTUnwrap(BuildHistory.parse(fields, directory: dir, testing: false))
        XCTAssertEqual(testBuild.kind, "测试构建")
        XCTAssertNil(testBuild.timeRange)
        XCTAssertEqual(BuildHistory.parse(fields, directory: dir, testing: true)?.kind, "测试")
        fields["primaryObservable"] = ["highLevelStatus": "S", "totalNumberOfTestFailures": 1]
        XCTAssertEqual(BuildHistory.parse(fields, directory: dir, testing: true)?.status, "失败")
    }

    func testNoCrossProjectSchemeActionOrConfigurationContamination() {
        let current = row(12, 30)
        let records = [
            row(1, project: "Other"), row(2, scheme: "Different"), row(3, root: "Demo-002"),
            row(4, testing: true), row(5, action: "测试构建"), row(6, configuration: "Debug"),
            row(7, configuration: ""), row(8, 18), row(8, 18), row(9, 22), current,
        ]
        let comparison = BuildInsights(selected: current, records: records)
        XCTAssertEqual(comparison.references.count, 2)
        XCTAssertEqual(comparison.median, 20)
        XCTAssertEqual(comparison.change, 50)
        XCTAssertEqual(comparison.timeline.map(\.id), [row(8).id, row(9).id, current.id])
    }

    func testFailedBuildKeepsDiagnosticsWithoutCallingItFaster() {
        let failed = row(9, 1, status: "失败", warnings: 1, errors: 3)
        let records = [
            row(2, 10), row(3, 18), row(4, 11, warnings: 4), row(5, 2, status: "失败"), row(6, status: "已取消"),
            row(7, status: "未知"),
        ]
        let data = BuildInsights(selected: failed, records: records)
        XCTAssertNil(data.change)
        XCTAssertEqual(data.median, 11)
        XCTAssertEqual(data.difference(\.errors), 3)
        XCTAssertEqual(data.difference(\.warnings), -3)
        XCTAssertNil(data.difference(\.failures))
        XCTAssertEqual(data.timeline.map(\.status), ["成功", "成功", "成功", "失败", "失败"])
    }

    func testNoNewerOrOverlappingRunInBaselineAndLimitTen() {
        var rows = (1...15).map { row($0, Double($0)) }
        rows.append(row(16, 200))
        let current = row(17, 21)
        rows += [row(18, 70), row(19, 70), row(20, 70), row(21, 70)]
        let data = BuildInsights(selected: current, records: rows)
        XCTAssertEqual(data.references.map(\.id), (6...15).reversed().map { row($0).id })
        XCTAssertEqual(data.median, 10.5)
        XCTAssertEqual(data.change, 100)
        XCTAssertEqual(data.timeline.count, 12)
        XCTAssertTrue(data.timeline.contains { $0.id == current.id })
    }

    func testMissingIdentityOrDurationDoesNotFabricateBaseline() {
        let selected = row(20)
        let data = BuildInsights(
            selected: selected, records: [row(1, 0), row(2, nil), row(3, -5), row(4, .nan), row(5, .infinity)])
        XCTAssertTrue(data.references.isEmpty)
        XCTAssertNil(data.median)
        XCTAssertNil(data.change)
        XCTAssertNil(data.difference(\.warnings))
        let unknown = BuildInsights(selected: row(4, scheme: ""), records: [row(3, scheme: "")])
        XCTAssertNil(unknown.median)
    }
}
