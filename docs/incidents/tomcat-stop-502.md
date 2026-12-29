# Tomcat 중단으로 발생한 Nginx 502

2026-12-16에 WEB VM의 `tomcat.service`만 중단했다. 정상 기준은 관리 VM에서 Nginx를 통해 합성 행 `probe-20261216-502`의 조회가 HTTP `200`이고, WEB에서 Tomcat 루프백으로 같은 행을 직접 읽을 수 있는 상태였다. [정상 서비스 기준선](../services/web-was-db-baseline.md)

## 증상과 원인 식별

| 확인 | 실제 관측 | 해석 |
| --- | --- | --- |
| 관리 VM에서 프록시 응답을 반복 조회 | `200 → 502 → 200` | 장애와 복구가 관리망 HTTP 경로에서 관측됨 |
| WEB에서 Nginx 정적 경로와 프록시 경로 비교 | 중단 중 정적 `200`, 프록시 `502` | 프런트엔드의 리스너와 정적 처리 경로는 동작 |
| `systemctl is-active tomcat` 및 `ss -H -lnt 'sport = :8080'` | `inactive`, 리스너 없음 | 업스트림 프로세스와 수신 소켓이 사라짐 |
| WEB에서 직접 `curl` | 종료 코드 `7` | Tomcat 루프백 연결이 성립하지 않음 |
| `/var/log/nginx/error.log`에서 같은 요청 식별자와 업스트림 확인 | `connect() failed (111: Connection refused) while connecting to upstream`, 업스트림 `127.0.0.1:8080` | HTTP 요청이 Tomcat에 도달하기 전에 TCP 연결이 거부됨 |

초기 구성 때도 502가 발생했지만 그때는 `13: Permission denied`와 SELinux AVC가 근거였다. 이번 실습에서는 `8080` 리스너가 사라졌고 Nginx가 `111: Connection refused`를 남겼다. 동일한 HTTP 상태에서 백엔드 장애 원인을 구분하는 데 소켓 상태와 오류 번호를 사용했다.

## 복구와 재현

[복구를 포함한 실습 스크립트](../../scripts/reproduce-tomcat-502.sh)를 WEB에서 실행한다. 지정한 합성 행을 먼저 조회한 뒤 Tomcat을 중단하며, 검증에서 오류가 나거나 중단 신호를 받으면 종료 처리에서 Tomcat 시작을 시도한다.

```bash
# lab-web
sudo bash reproduce-tomcat-502.sh probe-20261216-502

# lab-mgmt
bash verify-web-was-db.sh read probe-20261216-502
```

다른 환경에서는 먼저 [검증 스크립트](../../scripts/verify-web-was-db.sh)의 `roundtrip`으로 새 합성 행을 저장한 뒤, 그 식별자를 두 명령에 전달한다.

첫 실행에서는 Nginx 로그의 전체 문구를 고정해 둔 검사에 실패했다. 자동 복구가 실행됐고 관리 VM에서 응답이 `200`으로 돌아왔다. 로그 검사는 실제 요청 식별자, 업스트림 주소, 연결 거부 오류 번호로 좁혀 수정했다.

수정한 스크립트를 다시 실행해 종료 코드 `0`을 확인했다. 아래 출력은 진단과 복구에 사용한 행을 발췌한 것이다.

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

복구 뒤 관리 VM에서 동일 식별자를 다시 조회해 HTTP `200`, `X-Lab-Backend: tomcat`과 `found probe-20261216-502`를 확인했다. 관리 VM 검증 명령의 종료 코드도 `0`이었다.

## 자동화 환경 재검증

Ansible로 만든 환경에서도 정적 경로는 `200`을 유지했고, Tomcat의 `8080` 리스너가 사라진 동안 프록시는 `502`를 반환했다. Nginx의 `111: Connection refused`와 기존 행 조회 `200` 복구를 다시 확인했다.

별도의 HTTP 프로브는 의도적으로 미등록 식별자를 조회한다. 정상일 때 Tomcat의 `404`를 받으며, Tomcat 중단 중에는 `502`와 Prometheus 경보 `firing`을 관측했다. Tomcat 시작 후 프로브는 `404`로 돌아가고 경보가 해제됐다. 저장된 행을 조회한 별도 요청은 `200`이었다. [경보 규칙](../../ansible/roles/monitoring/files/lab-alerts.yml) · [자동화 검증 발췌](../verification.md#서비스-장애와-복구)
