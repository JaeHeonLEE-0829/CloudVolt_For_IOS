# `rclone crypt` 데스크톱 호환성 불변식

원본 데스크톱 `CloudVault` (`src/main/setup.ts`)는 다음 설정으로 보관함을 생성합니다. iOS/iPadOS 앱은 이 규격을 1바이트도 어기지 않아야 합니다.

- Drive 원격/폴더: 기본 `gdrive:vault` (`driveRemote = "gdrive"`, `vaultRemote = "gcrypt"`, `vaultFolder = "vault"`).
- Crypt 옵션:
  - `filename_encryption = standard`
  - `directory_name_encryption = true`
  - `filename_encoding = base32` (RFC 4648 소문자, `=` 패딩 제거)
- 키 파생:
  - `scrypt(password, salt=password2, N=16384, r=8, p=1, dkLen=80)`
  - `password2`가 비어 있을 때만 rclone 표준 기본 16B 솔트 사용 (`[0xA8, 0x0D, 0xF4, 0x3A, 0x8F, 0xBD, 0x03, 0x08, 0xA7, 0xCA, 0xB8, 0x3E, 0x58, 0x1F, 0x86, 0xB1]`).
  - `dataKey = dk[0..<32]`, `nameKey = dk[32..<64]`, `nameTweak = dk[64..<80]`.
- 파일명/폴더명 암호화: UTF-8 → PKCS#7(16B) → AES-256-EME(`nameKey`, `nameTweak`) → Base32 소문자 무패딩.
- 파일 내용 암호화:
  - 32B 헤더: `"RCLONE\0\0"` (8B) + `initialNonce` (24B)
  - 64KiB 평문 청크마다 `crypto_secretbox_xsalsa20poly1305` (16B Poly1305 태그 + 최대 65,536B 암호문 = 최대 65,552B)
  - 각 청크 논스는 `initialNonce`를 24B 리틀엔디언 정수로 보고 블록 인덱스 `i`를 더해 계산.
- 빈 보관함 판정(`vaultIsEmpty`): 반드시 crypt 레이어가 아닌 Drive 원본 폴더(`gdrive:vault`)를 직접 조회해야 다른 비밀번호로 암호화된 기존 파일을 덮어쓰는 참사를 막을 수 있음.
- 참고 Swift 구현체: `lithium0003/ccViewer` (`CryptRclone.swift`).
