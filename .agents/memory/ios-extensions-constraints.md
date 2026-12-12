# iOS Extensions 및 공유 컨테이너 제약

1. **Extension 메모리 상한 (매우 엄격)**
   - `CloudVaultFileProvider` (`NSFileProviderReplicatedExtension`)는 시스템 상황에 따라 ~15~60MB 선에서 Jetsam 종료될 수 있습니다.
   - `CloudVaultShare`는 약 ~120MB 한계가 적용됩니다.
   - 따라서 두 Extension 타깃에는 **절대 Go/`librclone.xcframework`나 `VLCKit`을 링크하지 마십시오**.
   - Extension 타깃은 순수 Swift로 구현된 `VaultCrypto`, `DriveClient`, 경량 `VaultCore`만 링크하며, 대용량 파일 암복호화는 반드시 64KiB 청크 단위 스트리밍으로 처리해 피크 RAM을 ~10MB 이하로 유지합니다.

2. **App Group 및 공유 Keychain**
   - App Group: `group.local.cloudvault`
   - SQLite(`GRDB.swift`)는 반드시 WAL 모드로 설정하여 메인 앱과 Extension의 동시 읽기/쓰기 경합을 안전하게 처리합니다.
   - OAuth 토큰, `password`, `password2`, 압축 비밀번호 금고는 모두 공유 Keychain Access Group에 저장합니다.

3. **백그라운드 전송**
   - iOS는 앱 백그라운드 진입 시 약 30초 후 일시 중단되므로, 장시간 전송·색인 구축·무결성 검증은 `BGProcessingTask` 및 `URLSessionConfiguration.background`로 연장하고, Live Activity로 사용자에게 진행률을 노출합니다.
