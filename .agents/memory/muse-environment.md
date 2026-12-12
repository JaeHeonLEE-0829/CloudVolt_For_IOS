# Meta Muse Code 환경 노하우 (`CloudVolt_For_IOS`)

1. **macOS Seatbelt 샌드박스 & `xcodebuild` 경로**
   - Muse Code의 shell 도구(`bash`)는 macOS Seatbelt 샌드박스 안에서 실행되며 워크스페이스 외부 경로(`~/Library/Developer/Xcode/DerivedData` 등) 쓰기가 차단될 수 있습니다.
   - 항상 `xcodebuild ... -derivedDataPath ./.derived-data` 옵션을 사용해 빌드 캐시를 워크스페이스 내부에 두십시오.

2. **`XcodeGen` 기반 프로젝트 유지**
   - `.xcodeproj`를 직접 수정하면 병렬 에이전트 작업 시 XML/pbxproj 충돌이 발생합니다.
   - 타깃·패키지·빌드 설정 변경은 항상 `project.yml`을 수정한 뒤 `xcodegen generate`로 재생성하십시오.

3. **에이전트 모델 및 병렬 실행**
   - 공개 `aarch64-apple-darwin` Muse Code 빌드에는 V8 Workflow 엔진이 빠져 있을 수 있으므로 `/workflows` 대신 일반 서브에이전트(`subagents`)에 파일 소유권을 나누어 위임하십시오.
   - `.agents/agents/`에 정의된 `swift-architect`, `ios-worker`, `crypto-verifier`, `ui-polisher`를 작업 성격에 맞게 호출하십시오.
