# 인프라 검증 결과

재구축 코드의 공개 이력 기준은 `a3fd073`이다. `primary` 환경에서 장애 실습을 수행했고, 별도 `rebuild` 환경에서 전체 구성과 전원 재기동을 검증했다. 표의 파일명은 `vagrant/.vagrant/evidence/`에 보존한 **로컬 원본** 기준이다. 아래 발췌는 판정에 사용한 행만 옮겼으며, 호스트 경로·장치 식별자와 중복 출력은 생략했다. 합성 행 식별자와 실습용 내부 IP를 유지했다.

| 항목 | 실행 조건 | 기대 결과 | 실제 관측 | 로컬 원본 파일 |
| --- | --- | --- | --- | --- |
| VM 재구축 | 별도 `rebuild` 프로필, Rocky Box에서 VM 생성 및 첫 전체 적용 | 새 VM 3대와 DB 실습 디스크 2개 생성, Playbook 오류 0 | `rebuild-lab-web`, `rebuild-lab-db`, `rebuild-lab-mgmt` 등록. VDI 2개 생성. DB의 초기 SSH 중단은 해당 VM 재기동 후 부트스트랩 재실행으로 복구. 전체 1회차 3대 모두 실패·접속 불가 0 | `ansible-rebuild-bootstrap.log`, `rebuild-db-nat-recovery.log`, `ansible-rebuild-bootstrap-recovery.log`, `ansible-clean-rebuild-run-1.log` |
| Ansible 멱등성 | 같은 VM·인벤토리·디스크 입력으로 전체 Playbook 재실행 | 세 호스트 변경·실패·접속 불가 0 | 세 호스트 모두 `changed=0`, `failed=0`, `unreachable=0` | `ansible-clean-rebuild-run-2.log` |
| 3계층 통신 | 관리 VM에서 Nginx를 경유해 합성 행 쓰기·읽기 | 저장 `201`, 동일 행 조회 `200`, Tomcat 응답 및 DB 행 확인 | `201 → 200`, 응답에 `backend=tomcat`, DB에서 같은 식별자 확인 | `ansible-services-baseline.log` |
| 접근 제어 | 관리 VM에서 Nginx 및 WEB·DB 직접 포트, DB에서 WEB Exporter 접근 시도 | 관리→Nginx 허용, 관리→Tomcat·MariaDB 및 DB→WEB Exporter 직접 연결 제한 | HTTP `200`, 직접 연결 `8080/tcp`·`3306/tcp` 실패, DB→WEB `9100/tcp`도 실패 | `ansible-services-baseline.log`, `monitoring-access.log` |
| 서비스 장애 | `primary`의 Tomcat만 중단, 경보가 평가될 때까지 관측 | Nginx 정적 `200`, 프록시 `502`, 업스트림 연결 실패와 경보 발생 | 리스너 없음, 직접 curl 종료 코드 `7`, Nginx `111: Connection refused`, 경보 `firing` | `ansible-tomcat-502.log`, `ansible-monitoring-evidence.log` |
| 서비스 복구 | Tomcat을 시작한 뒤 같은 합성 행과 프로브를 조회 | 같은 행 `200`, 경보 해제 | 프록시 `200`, 동일 행 재조회, 프로브 `404`·경보 `clear` | `ansible-tomcat-502.log`, `ansible-monitoring-evidence.log` |
| 지표 수집 | 관리 VM에서 Prometheus 쿼리와 Grafana API 검사 | 3대 타깃 및 주요 시스템 지표, Grafana 데이터 소스 응답 | CPU·메모리·루트 파일시스템·`eth1` 지표 각각 3대, DB XFS 지표, 대시보드 5개 패널 확인 | `ansible-monitoring-evidence.log`, `clean-rebuild-post-reboot.log` |
| RAID1 복구 | XFS에 검증 파일을 둔 상태에서 승인된 멤버 한 개를 제거한 뒤 같은 멤버를 재추가 | 장애 중 `degraded=1`, 이후 `degraded=0`과 `sync=idle` | `0 → 1 → 0`, 최종 `sync=idle`. 동기화 중간 진행률과 소요 시간은 기록하지 않았다. | `ansible-storage-reboot-raid.log` |
| 데이터 정합성 | RAID 정상·장애·복구 시점의 파일과 DB 합성 행 비교 | 파일 SHA-256과 식별자 유지 | 세 시점의 파일 해시와 DB 식별자 일치 | `ansible-storage-reboot-raid.log` |
| 백업 복원 | 관리 VM 수신본의 체크섬을 검증한 후 빈 스키마에 복원 | 원본·복원 행 수와 정렬 해시, 기준 행 일치 | 복원 대상 초기 테이블 0개. 원본·복원 각 1행, 해시와 합성 식별자 일치 | `ansible-backup-restore.log`, `clean-rebuild-post-reboot.log` |
| 전원 재기동 | 재구축 VM 세 대를 전원 재기동하고 부팅 ID 비교 | 새 부팅 ID, 서비스 자동 시작과 기존 데이터·마운트·모니터링 유지 | 3대 부팅 ID 변경. WEB·DB 서비스 활성, RAID `[UU]`, XFS·DB 마운트, 기존 행 조회 `200`, Grafana 3대 지표 확인 | `clean-rebuild-post-reboot.log`, `rebuild-worker-post-reboot.log` |

## 전체 Ansible 재실행

`ansible-clean-rebuild-run-2.log`의 `PLAY RECAP`이다.

```text
lab-db                     : ok=56   changed=0    unreachable=0    failed=0    skipped=6    rescued=0    ignored=0
lab-mgmt                   : ok=49   changed=0    unreachable=0    failed=0    skipped=7    rescued=0    ignored=0
lab-web                    : ok=41   changed=0    unreachable=0    failed=0    skipped=5    rescued=0    ignored=0
```

`ansible-services-baseline.log`에서 관리 VM의 허용·차단과 HTTP 왕복을 확인했다.

```text
HTTP GET http://192.168.77.11/ -> 200
TCP 192.168.77.11:8080 blocked (exit 1, No route to host)
TCP 192.168.77.12:3306 blocked (exit 1, No route to host)
HTTP POST http://192.168.77.11/lab/probe.jsp?id=auto-20261224-161929 -> 201
HTTP GET http://192.168.77.11/lab/probe.jsp?id=auto-20261224-161929 -> 200
```

## 서비스 장애와 복구

`ansible-monitoring-evidence.log`의 HTTP 프로브와 저장된 행 조회다. 프로브의 `404`는 미등록 식별자에 대한 정상 응답이다. 저장된 행을 읽는 별도 요청의 정상 응답은 `200`이다.

```text
http_status=404 probe_up=1 alert=clear
http_status=502 probe_up=0 alert=firing
http_status=404 probe_up=1 alert=clear
HTTP GET http://192.168.77.11/lab/probe.jsp?id=auto-20261224-161929 -> 200
```

## RAID와 백업 데이터 대조

`ansible-storage-reboot-raid.log`의 스크립트 출력에서 JSON 포장만 제거했다.

```text
before degraded=0 sync=idle probe=auto-20261224-161929 sha256=4ad48e820c3a7605b3b306ab178230a40a3b7da5ad44e375efd02866d2d4c58a
during degraded=1 sync=idle probe=auto-20261224-161929 sha256=4ad48e820c3a7605b3b306ab178230a40a3b7da5ad44e375efd02866d2d4c58a
after degraded=0 sync=idle probe=auto-20261224-161929 sha256=4ad48e820c3a7605b3b306ab178230a40a3b7da5ad44e375efd02866d2d4c58a
```

`clean-rebuild-post-reboot.log`의 재구축 환경 복원 검사다. 복원 검사는 전원 재기동 전에 수행했다.

```text
infra_lab.sql.gz: OK
restore_target=infra_lab_restore_20261227_164426 tables_before=0
source_rows=1 restored_rows=1
source_sha256=6333758b3b83a4d939a853032f13c20c3578512c0840d39774c788ede2ca8707 restored_sha256=6333758b3b83a4d939a853032f13c20c3578512c0840d39774c788ede2ca8707
restored_probe=rebuild-20261227-164339
```

## 전원 재기동 후 확인

WEB·DB의 웜 재시작이 VirtualBox 펌웨어 화면에 머물러 전원 재기동으로 확인했다. `clean-rebuild-post-reboot.log`의 `boot_changed` 세 행 이후에 나온 서비스 검증과 `rebuild-worker-post-reboot.log`의 스토리지 확인 결과를 함께 발췌했다.

```text
boot_changed=web
boot_changed=db
boot_changed=mgmt
HTTP GET http://192.168.77.11/lab/probe.jsp?id=rebuild-20261227-164339 -> 200
node_targets_up=lab-db,lab-mgmt,lab-web
grafana_dashboard=Infra Lab Servers panels=5 datasource=OK
```

```text
/dev/mapper/infra_lab_vg-data xfs
/dev/mapper/infra_lab_vg-data[/mysql] /mysql
      8379392 blocks super 1.2 [2/2] [UU]
```
