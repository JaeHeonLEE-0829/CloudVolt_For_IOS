---
name: rclone-crypt-test-vectors
description: VaultCrypto 구현이 rclone crypt 공식 규격 및 데스크톱 CloudVault 복구 키트와 100% 호환되는지 교차 검증합니다.
---

# `rclone crypt` 교차 검증 절차

`VaultCrypto` 모듈을 구현하거나 수정한 뒤 반드시 아래 항목을 검증하십시오.

1. **키 파생 벡터**:
   - 사용자 입력 `password` + `password2` 조합에 대해 `scrypt(N=16384, r=8, p=1, dkLen=80)` 결과가 `rclone`과 일치하는지 확인.
   - `password2 == ""`일 때 rclone 기본 16B 솔트(`[0xA8, 0x0D, 0xF4, 0x3A, 0x8F, 0xBD, 0x03, 0x08, 0xA7, 0xCA, 0xB8, 0x3E, 0x58, 0x1F, 0x86, 0xB1]`)가 적용되는지 확인.
2. **파일명 / 폴더명 암복호화 벡터**:
   - 영문, 공백, 특수문자, 한글(NFC/NFD), 이모지, 긴 파일명(200자+)의 `AES-256-EME + Base32 lowercase 무패딩` 암복호화 왕복 일치.
   - 잘못된 비밀번호나 손상된 Base32 문자열 입력 시 크래시 없이 명확한 오류 또는 무시 처리 확인.
3. **파일 스트림 및 Range Seek 벡터**:
   - `0B`(헤더 32B만 존재), `1B`, `65,535B`, `65,536B`(정확히 1블록), `65,537B`(2블록), `10MB+` 파일의 암호화 → 복호화 일치.
   - 평문 오프셋 `0`, `65535`, `65536`, `131070..131075` 등 청크 경계를 가로지르는 Range Seek 복호화가 전체 복호화 슬라이스와 바이트 단위로 일치하는지 확인.
   - 변조된 1바이트(헤더 또는 Poly1305 태그/본문) 입력 시 반드시 인증 실패(`authenticationFailed`) 반환 확인.
4. **복구 키트 왕복 테스트**:
   - 데스크톱 `CloudVault-복구키트.txt` 샘플 파싱 → 키 복원 → 파일 복호화 성공 여부 확인.
   - `rclone` CLI가 설치된 환경이면 `rclone cryptdecode` / `rclone copy` 결과와 실제 바이트 비교 테스트 수행.
