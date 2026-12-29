# Tomcat 중단으로 발생한 Nginx 502

2026-12-16에 WEB VM의 `tomcat.service`만 중단. 정상 기준은 관리 VM에서 Nginx 경유 조회 `200`, WEB에서 Tomcat 루프백 직접 조회 성공. 두 요청 모두 합성 행 `probe-20261216-502` 사용. [정상 서비스 기준선](../services/web-was-db-baseline.md)

## 증상과 원인 식별

| 확인 | 실제 관측 | 해석 |
| --- | --- | --- |
| 관리 VM에서 프록시 응답을 반복 조회 | `200 → 502 → 200` | 관리망 HTTP 경로에서 장애와 복구 확인 |
| WEB에서 Nginx 정적 경로와 프록시 경로 비교 | 중단 중 정적 `200`, 프록시 `502` | 프런트엔드 리스너와 정적 처리 경로 정상 |
| `systemctl is-active tomcat` 및 `ss -H -lnt 'sport = :8080'` | `inactive`, 리스너 없음 | 업스트림 프로세스 중단 및 수신 소켓 소실 |
| WEB에서 직접 `curl` | 종료 코드 `7` | Tomcat 루프백 연결 실패 |
| `/var/log/nginx/error.log`에서 요청 식별자와 업스트림 확인 | `connect() failed (111: Connection refused) while connecting to upstream`, 업스트림 `127.0.0.1:8080` | Tomcat 도달 전 TCP 연결 거부 |

초기 구성의 502는 `13: Permission denied`와 SELinux AVC에서 원인 확인. Tomcat 중단 실습의 502는 `8080` 리스너 소실과 `111: Connection refused`에서 원인 확인. 소켓 상태와 오류 번호로 두 상황 구분.

## 복구와 재현

WEB에서 [복구 스크립트](../../scripts/reproduce-tomcat-502.sh) 실행. 지정한 합성 행을 먼저 조회한 뒤 Tomcat 중단. 검증 오류나 중단 신호 발생 시 종료 처리에서 Tomcat 시작 시도.

```bash
# lab-web
sudo bash reproduce-tomcat-502.sh probe-20261216-502

# lab-mgmt
bash verify-web-was-db.sh read probe-20261216-502
```

다른 환경에서는 [검증 스크립트](../../scripts/verify-web-was-db.sh)의 `roundtrip`으로 합성 행을 먼저 저장. 동일 식별자를 위 두 명령에 전달.

첫 실행에서 Nginx 로그 문구 전체를 기준으로 한 검사 실패. 자동 복구 후 관리 VM 응답 `200` 확인. 로그 검사 기준을 요청 식별자, 업스트림 주소, 연결 거부 오류 번호로 수정.

수정본 재실행에서 종료 코드 `0` 확인. 진단·복구에 사용한 로그 발췌.

```text
before static=200 proxy=200
during tomcat=inactive
during listener=absent
during direct_curl_exit=7
during static=200 proxy=502
111: Connection refused
after listener=LISTEN 0 100 [::ffff:127.0.0.1]:8080 *:*
after static=200 proxy=200
after body=found probe-20261216-502
Stopping Apache Tomcat Web Application Container...
Stopped Apache Tomcat Web Application Container.
Started Apache Tomcat Web Application Container.
INCIDENT_RC=0
```

복구 뒤 관리 VM에서 동일 행 조회 `200`, `X-Lab-Backend: tomcat`, `found probe-20261216-502` 확인. 관리 VM 검증 종료 코드 `0`.

## 자동화 환경 재검증

Ansible 환경에서도 중단 중 정적 응답 `200`, 프록시 `502`, Tomcat `8080` 리스너 소실 확인. Nginx `111: Connection refused` 확인 후 기존 행 조회 `200`으로 복구.

HTTP 프로브는 미등록 식별자를 조회하도록 구성. 정상 상태의 Tomcat `404`, 중단 중 `502`와 Prometheus 경보 `firing`, Tomcat 시작 후 `404` 복귀 및 경보 해제 확인. 저장된 행의 별도 조회는 `200`. [경보 규칙](../../ansible/roles/monitoring/files/lab-alerts.yml) · [자동화 검증 발췌](../verification.md#서비스-장애와-복구)
