# 실기기 검증 체크리스트 (0.2.2)

설치 후 아래 순서로 확인하고, 실패한 항목은 화면 문구·시각과 함께 이슈에 남겨 주세요.
진단 리포트(설정 > 진단)를 함께 첨부하면 원인 특정이 빠릅니다. 복구 키트·비밀번호·토큰은 첨부하지 마세요.

## 설치·업데이트
- [ ] SideStore 소스(`https://github.com/JaeHeonLEE-0829/CloudVolt_For_IOS/releases/latest/download/sidestore-source.json`)를 추가해 설치, 기존 데이터(로그인·보관함 연결) 유지
- [ ] SideStore 단축어 자동화(WireGuard 연결 → 모든 앱 새로고침 → 연결 해제)로 서명이 갱신되는지
- [ ] 앱 버전 표기가 0.2.2인지 확인

## 로그인·연결
- [ ] Google 로그인(Client ID 입력 포함) 성공
- [ ] 기존 보관함 연결(복구 키트/비밀번호) 성공, 잘못된 비밀번호에서 오류 문구 확인

## 탐색기
- [ ] 루트 목록이 빠르게 표시됨
- [ ] 깊은 폴더를 열면 그 폴더 내용이 바로 표시됨 (0.2.1 무한 로딩 수정 확인)
- [ ] 목록 보기에서 사진·동영상 썸네일 표시 (0.2.2 신규)
- [ ] 폴더 생성·이름 변경·이동·복사, 충돌 시 둘 다 유지
- [ ] 끌어당겨 새로고침 후 목록 유지

## 검색·휴지통
- [ ] 이름 검색 결과 표시, 최근 검색어
- [ ] 휴지통 목록 표시(400 오류 없음), 복원·영구 삭제·비우기(보관함 항목만)

## 미디어
- [ ] 사진·동영상·PDF·텍스트 열람, 동영상 재생·탐색
- [ ] "사진 앱에 저장" 실제 저장 확인, 권한 거부 시 문구 확인 (0.2.2 신규)

## 전송·공유
- [ ] 업로드/다운로드 진행·완료, 앱 재실행 후 큐 복원
- [ ] Share Extension으로 파일 공유해 큐 적재
- [ ] 파일 앱(File Provider)에서 보관함 항목 열람

## 안전장치
- [ ] Face ID 잠금, Privacy Blur
- [ ] 구독 알림(Google One 종료일 입력·삭제)
- [ ] 로그아웃 시 목록·썸네일 캐시 비워짐

## SideStore 설치 오류 대응

소스에 CloudVault가 정상 표시되는데 설치·새로고침 때 아래 오류가 나면
소스(JSON) 문제가 아니라 기기 쪽 LocalDevVPN/원격 페어링 문제입니다.

> SideStore is unable to reach the device endpoint: VPN tunnel iface is
> up but tunnel peer IP is not yet reachable — Cause:
> DeviceEndpointNotInitialized

해결 절차 (순서대로):

1. 기기를 재부팅한 뒤 다시 시도합니다. 재부팅 후에는 LocalDevVPN
   (WireGuard) 연결이 먼저 켜져 있는지 확인합니다.
2. SideStore 설정에서 LocalDevVPN 연결 상태를 확인하고, 꺼져 있으면
   연결한 뒤 설치를 다시 시도합니다.
3. 그래도 안 되면 SideStore `Settings > Experimental Features >
   Network Discovery > Local`에서 Remote Pairing 포트를 확인하고,
   그 값을 Connection Config에 입력한 뒤 다시 시도합니다. 포트는
   재부팅·재연결 때마다 바뀔 수 있으니 오류가 재발하면 다시 확인합니다.

## 알려진 제한
- 전체 목록 순회는 앱 실행마다 처음부터 돕니다. 큰 보관함에서는 검색 색인이 늦게 완성될 수 있습니다.
- 사진 썸네일은 원본(48MB 이하)을 내려받아 만듭니다. 사진 많은 폴더 첫 열람 시 데이터 사용량이 큽니다.
- 7z/RAR/XZ 해제, VLCKit 폴백 재생, MEGA 실연동은 미지원입니다.
- 설치 경로는 AltStore에서 SideStore로 바꿨습니다. SideStore 소스는 v0.2.2부터 릴리즈에 붙습니다. 무료 Apple ID는 앱 ID가 7일에 10개로 제한되며, 앱 확장도 하나씩 차지하는지 확인이 필요합니다.
