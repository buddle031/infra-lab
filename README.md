# Enterprise Linux Infrastructure Lab

Windows·VirtualBox 기반 Rocky Linux VM 3대 구축 및 별도 VM 세트에서 전체 환경 재현. Vagrant로 VM·내부망 구성, Ansible로 접근 제어, Nginx·Tomcat·MariaDB, RAID1·LVM·XFS, 백업·모니터링 구성.

## 아키텍처

| VM | 내부 IP | 역할 | vCPU · RAM |
| --- | --- | --- | --- |
| lab-mgmt | 192.168.77.13 | Ansible 제어, 서비스 검증, 백업 사본 수신, Prometheus·Grafana | 2 · 3 GiB |
| lab-web | 192.168.77.11 | Nginx WEB, 루프백 Tomcat WAS, JDBC 검증용 JSP | 1 · 2 GiB |
| lab-db | 192.168.77.12 | MariaDB, RAID1 데이터 볼륨, 논리 백업 | 1 · 2 GiB |

```mermaid
flowchart LR
    Host["Windows 호스트"] -->|"루프백 SSH 포워딩"| M["lab-mgmt · .13<br/>Ansible · Prometheus · Grafana"]
    subgraph W["lab-web · .11"]
        N["Nginx · TCP 80"] -->|"127.0.0.1:8080"| T["Tomcat · JSP"]
    end
    subgraph D["lab-db · .12"]
        DB["MariaDB · TCP 3306"] --> X["2 × 8 GiB VDI → RAID1 → LVM → XFS"]
    end
    M -->|"HTTP · 관리 IP만 허용"| N
    T -->|"JDBC · WEB IP만 허용"| DB
    M -->|"SSH 관리 · 지표 수집"| W
    M -->|"SSH 관리 · 백업 수신 · 지표 수집"| D
```

- `eth0`은 패키지 다운로드용 NAT, `eth1`은 게이트웨이 없는 `192.168.77.0/24` 내부망.
- Vagrant 프로필별 초기 SSH 포워딩 포트 및 내부망 분리. 내부 관리 SSH는 공개키 인증과 출발지 제한 적용.
- WEB·DB의 Node Exporter는 관리 IP에서만 접근. 관리 VM의 Prometheus·Grafana·Node Exporter는 루프백에서 수신. [주소·포트 상세](docs/network/server-network-baseline.md#자동화-환경)

## 주요 구현

- **프로비저닝** · Rocky Linux 9.9 Box 및 체크섬 고정, VM·네트워크·DB 실습 디스크 생성. Ansible 적용 순서는 공통 설정 → 서비스 → 스토리지 → 백업 → 모니터링. [Vagrantfile](vagrant/Vagrantfile) · [전체 Playbook](ansible/rebuild.yml)
- **서비스와 접근 제어** · Nginx에서 루프백 Tomcat으로 요청 전달. OpenJDK 17과 JDBC 사용. WEB IP용 MariaDB 계정에 합성 테이블 `INSERT`·`SELECT` 권한 부여. `firewalld` 출발지 제한 및 SELinux Enforcing 상태에서 검증.
- **스토리지와 백업** · DB XFS 볼륨을 UUID로 마운트하고 MariaDB 데이터 디렉터리를 바인드 마운트. systemd 타이머로 논리 백업 생성, 관리 VM에서 SSH로 수신 후 SHA-256 검사.
- **모니터링** · Prometheus로 3대의 CPU·메모리·파일시스템·내부망 지표 수집. HTTP 프로브로 Nginx부터 DB까지의 경로 확인. Grafana에서 서버 지표와 HTTP 상태 조회.

## 재현 방법

- **검증 환경** · Windows 11 x86_64, VirtualBox 7.2.22, Vagrant 2.4.9, Rocky Linux 9.9, `ansible-core` 2.21.0.
- **사전 준비** · Windows의 Git·PowerShell·OpenSSH 클라이언트·`tar`, 게스트 RAM 7 GiB와 호스트 여유 메모리, Box·동적 디스크 저장공간. 첫 적용 시 패키지와 릴리스 다운로드용 네트워크 연결 필요.

일반 Git 체크아웃으로 준비. `core.autocrlf=true`에서도 백업·수신·HTTP 프로브 실행 파일과 `.sh` 파일은 LF 유지. 저장소 루트의 PowerShell에서 별도 실습 VM 생성 및 DB 디스크 식별. [`.gitattributes`](.gitattributes)

```powershell
.\scripts\bootstrap-ansible.ps1 -Profile rebuild -Start
.\scripts\inspect-raid-devices.ps1 -Profile rebuild -RequireBlank
```

대상 디스크 확인 후 관리 VM에서 `ansible-playbook rebuild.yml` 적용. JSON 전달, 두 번째 적용, HTTP 검증 명령은 [구축 및 재현 절차](docs/services/web-was-db-baseline.md#자동화-재현-절차) 참고.

## 검증 결과

| 검증 | 관측 결과 |
| --- | --- |
| 신규 환경 재구축 | 별도 Rocky Linux VM 세 대에 전체 Playbook 적용. 동일 입력 재실행 시 3대 모두 `changed=0`, `failed=0`, `unreachable=0` |
| 서비스 및 접근 제어 | 관리 VM에서 Nginx 경유 저장 `201`, 동일 행 조회 `200`. Tomcat `8080`과 MariaDB `3306` 직접 연결 차단 |
| 장애 탐지와 복구 | Tomcat 중단 시 프록시 `502`, Prometheus 경보 `firing`. 재기동 후 기존 행 조회 `200`, 경보 해제 |
| 스토리지와 백업 | RAID `degraded=0 → 1 → 0`, 파일 SHA-256과 DB 행 일치. 백업 사본을 빈 스키마에 복원해 원본·복원 각 1행과 정렬 해시 일치 확인 |
| 전원 재기동 | 세 VM의 부팅 ID 변경 후 기존 DB 행, RAID `[UU]`, XFS·DB 마운트, 서비스 자동 기동, Grafana의 3대 지표 확인 |

[검증 조건과 로그 발췌](docs/verification.md) · [Tomcat 502 장애 기록](docs/incidents/tomcat-stop-502.md) · [RAID·데이터 검증](docs/verification.md#raid와-백업-데이터-대조) · [백업·복원 절차](docs/services/web-was-db-baseline.md#백업과-복원-확인)

## 검증 범위와 한계

- 로컬 가상화 실습. WEB·WAS는 동일 VM에서 실행하고 MariaDB와 관리는 각 1대 구성. RAID 검증 범위는 DB VM의 가상 디스크 멤버 1개 제거 후 동일 멤버 재추가.
- WEB·DB 웜 재시작 중 VirtualBox 펌웨어 화면에서 정지. 전원 재기동으로 서비스 자동 기동과 데이터 유지 검증.
- 백업 검증 범위는 합성 데이터 1행과 동일 MariaDB 인스턴스의 별도 스키마. 물리 호스트 손실, 서비스 계층 장애 조치, 별도 호스트 복구, RPO·RTO는 검증 범위 밖.
