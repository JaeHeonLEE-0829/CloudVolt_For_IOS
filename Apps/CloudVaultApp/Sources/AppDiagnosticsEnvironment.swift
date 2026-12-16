import Foundation
import UIKit
import VaultCore

/// 진단 리포트에 넣을 기기 상태입니다(이슈 #21, #12, #28).
///
/// 메모리·발열·저전력·여유 공간만 담고, 계정이나 파일 정보는 담지 않습니다.
@MainActor
enum AppDiagnosticsEnvironment {
    /// 앱이 지금 쓰는 메모리(phys_footprint, MB)입니다. 읽지 못하면 `nil`입니다.
    static func memoryFootprintMB() -> Int? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size
        )
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { reboundPointer in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), reboundPointer, &count)
            }
        }
        guard result == KERN_SUCCESS else {
            return nil
        }
        return Int(info.phys_footprint / 1_048_576)
    }

    static func thermalStateText() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal:
            "정상"
        case .fair:
            "약간 따뜻함"
        case .serious:
            "뜨거움"
        case .critical:
            "매우 뜨거움"
        @unknown default:
            "알 수 없음"
        }
    }

    static func freeDiskText() -> String {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let bytes = values.volumeAvailableCapacityForImportantUsage
        else {
            return "알 수 없음"
        }
        return "\(bytes / 1_073_741_824)GB"
    }

    /// 어떤 서명으로 설치했는지입니다. SideStore 등은 번들 ID를 바꿔 다시 서명합니다.
    static func installTypeText() -> String {
        #if targetEnvironment(simulator)
            return "시뮬레이터"
        #else
            let isResigned = Bundle.main.bundleIdentifier != "local.cloudvault"
            let hasProfile = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision") != nil
            let hasGroup = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: VaultCoreModule.appGroupIdentifier
            ) != nil
            return (hasProfile ? "개인 서명" : "스토어 또는 서명 정보 없음")
                + (isResigned ? ", 번들 ID 바뀜" : "")
                + (hasGroup ? ", App Group 있음" : ", App Group 없음")
        #endif
    }

    /// 리포트의 "추가 정보"에 넣을 줄입니다.
    static func reportLines() -> [String] {
        let memoryText = memoryFootprintMB().map { "\($0)MB" } ?? "알 수 없음"
        return [
            "설치 형태: \(installTypeText())",
            "이전 실행: \(AppDiagnosticEvents.previousRunText)",
            "앱 메모리 사용량: \(memoryText)",
            "발열 상태: \(thermalStateText())",
            "저전력 모드: \(ProcessInfo.processInfo.isLowPowerModeEnabled ? "켜짐" : "꺼짐")",
            "기기 여유 공간: \(freeDiskText())",
        ]
    }
}
