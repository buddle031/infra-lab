# Enterprise Linux Infrastructure Lab

Windows의 VirtualBox에서 Rocky Linux VM 세 대를 구축하고, 전체 환경을 별도 VM 세트에서 다시 만든 개인 실습 프로젝트다. Vagrant로 VM과 내부망을 만들고 Ansible로 Linux 접근 제어, Nginx·Tomcat·MariaDB, RAID1·LVM·XFS, 백업, 모니터링을 구성했다.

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

세 VM의 `eth0`은 패키지 다운로드를 위한 NAT, `eth1`은 게이트웨이 없는 `192.168.77.0/24` 내부망이다. 호스트에서 각 VM으로 가는 초기 접속 포트와 내부망 이름은 Vagrant 프로필별로 분리된다. 내부 관리 SSH는 공개키와 관리 VM 출발지 제한을 사용한다. WEB·DB의 Node Exporter는 관리 IP에서 접근하며, 관리 VM의 Prometheus·Grafana·Node Exporter는 루프백에서 수신한다. 상세 주소와 포트는 [네트워크 기록](docs/network/server-network-baseline.md#자동화-환경)을 참고한다.

## 주요 구현

- [Vagrantfile](vagrant/Vagrantfile)이 Rocky Linux 9.9 Box와 체크섬을 지정하고 VM, 네트워크, DB 실습 디스크를 생성한다. [전체 Playbook](ansible/rebuild.yml)은 공통 설정, 서비스, 스토리지, 백업, 모니터링 순서로 역할을 적용한다.
- Nginx가 Tomcat의 루프백 리스너로 요청을 전달한다. OpenJDK 17과 JDBC를 사용하며, WEB IP용 MariaDB 앱 계정은 합성 테이블에 대한 `INSERT`와 `SELECT` 권한을 갖는다. `firewalld`로 출발지를 제한하고 SELinux Enforcing 상태에서 검증했다.
- DB의 XFS 볼륨을 UUID로 마운트하고 MariaDB 데이터 디렉터리를 바인드 마운트한다. DB의 systemd 타이머가 논리 백업을 만들고 관리 VM이 SSH를 통해 수신해 SHA-256을 검사한다.
- Prometheus는 세 VM의 CPU·메모리·파일시스템·내부망 지표를 수집한다. HTTP 프로브는 Nginx에서 DB까지의 경로를 확인하며 Grafana에서 서버 지표와 HTTP 상태를 조회한다.

## 재현 방법

검증한 조합은 Windows 11 x86_64, VirtualBox 7.2.22, Vagrant 2.4.9, Rocky Linux 9.9, `ansible-core` 2.21.0이다. Windows에서 Git, PowerShell, OpenSSH 클라이언트와 `tar`를 사용한다. 게스트에 총 7 GiB RAM을 할당하므로 호스트 여유분과 Box·동적 디스크 저장공간이 필요하다. 첫 적용에는 패키지와 릴리스 파일을 내려받을 네트워크 연결이 필요하다.

일반 Git 체크아웃으로 준비한다. [`.gitattributes`](.gitattributes)가 Windows의 `core.autocrlf=true` 설정에서도 백업·수신·HTTP 프로브 실행 파일과 `.sh` 파일의 줄바꿈을 LF로 유지한다. 저장소 루트에서 다음 명령으로 별도 실습 VM을 만들고 DB 데이터 디스크를 식별한다.

```powershell
.\scripts\bootstrap-ansible.ps1 -Profile rebuild -Start
.\scripts\inspect-raid-devices.ps1 -Profile rebuild -RequireBlank
```

대상 디스크를 확인한 뒤 관리 VM에서 `ansible-playbook rebuild.yml`을 적용한다. JSON 전달, 두 번째 실행, HTTP 검증 명령은 [구축 및 재현 절차](docs/services/web-was-db-baseline.md#자동화-재현-절차)에 있다.

## 검증 결과

| 검증 | 관측 결과 |
| --- | --- |
| 신규 환경 재구축 | 별도 Rocky Linux VM 세 대에 전체 Playbook 적용. 동일 입력 재실행 시 3대 모두 `changed=0`, `failed=0`, `unreachable=0` |
| 서비스 및 접근 제어 | 관리 VM에서 Nginx 경유 저장 `201`, 동일 행 조회 `200`. Tomcat `8080`과 MariaDB `3306` 직접 연결 차단 |
| 장애 탐지와 복구 | Tomcat 중단 시 프록시 `502`, Prometheus 경보 `firing`. 재기동 후 기존 행 조회 `200`, 경보 해제 |
| 스토리지와 백업 | RAID `degraded=0 → 1 → 0`, 파일 SHA-256과 DB 행 일치. 백업 사본을 빈 스키마에 복원해 원본·복원 각 1행과 정렬 해시 일치 확인 |
| 전원 재기동 | 세 VM의 부팅 ID 변경 후 기존 DB 행, RAID `[UU]`, XFS·DB 마운트, 서비스 자동 기동, Grafana의 3대 지표 확인 |

실행 조건과 로그 발췌는 [검증 기록](docs/verification.md)에 정리했다. [Tomcat 502 장애 기록](docs/incidents/tomcat-stop-502.md), [RAID·데이터 검증](docs/verification.md#raid와-백업-데이터-대조), [백업·복원 절차](docs/services/web-was-db-baseline.md#백업과-복원-확인)에서 확인할 수 있다.

## 검증 범위와 한계

- 로컬 가상화 실습이다. WEB·WAS는 한 VM에 있고 MariaDB와 관리 VM은 각 한 대다. RAID 장애 대응은 한 DB VM에서 가상 디스크 멤버 하나를 제거하고 같은 멤버를 재추가한 범위다.
- WEB·DB 웜 재시작은 VirtualBox 펌웨어 화면에서 멈췄다. 최종 기동·데이터 유지 검증은 전원 재기동으로 수행했다.
- 백업 검증은 합성 데이터 한 행과 같은 MariaDB 인스턴스의 별도 스키마를 사용했다. 물리 호스트 손실, 서비스 계층 장애 조치, 별도 호스트 복구와 RPO·RTO 측정은 검증 범위 밖이다.
